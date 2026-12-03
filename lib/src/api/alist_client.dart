import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart' show compute;

import '../utils/app_logger.dart';

Object? _decodeResponse(String text) {
  if (text.isEmpty) return null;
  try {
    return jsonDecode(text);
  } on FormatException {
    return null;
  }
}

/// OpenList 服务端返回的统一响应包装：
/// `{"code":200,"message":"success","data":{...}}`
class AlistException implements Exception {
  AlistException(
    this.message, {
    this.statusCode,
    this.requestUrl,
    this.responseBody,
    this.data,
  });

  final String message;
  final int? statusCode;

  /// 出错时请求的完整地址，便于定位是路径还是参数问题。
  final String? requestUrl;

  /// 服务端原始响应体（截断后），用于识别 S3 的 XML 错误码等。
  final String? responseBody;

  /// 错误响应里的 `data`。部分接口失败时仍会带回有用信息
  /// （例如存储创建失败但已入库时返回的 `id`）。
  final dynamic data;

  /// 服务端未登录 / token 失效。
  bool get isUnauthorized => statusCode == 401;

  @override
  String toString() => message;
}

/// 一次下载所携带的鉴权策略与文件内容身份。
///
/// 服务端 `FsGetResp` 同时给出 `raw_url`、`sign`、`size`、`hash_info`：
/// 前者决定请求怎么发，后者决定「断点还能不能接上」以及「落盘字节对不对」。
class DownloadSession {
  const DownloadSession({
    required this.url,
    required this.fromRawUrl,
    this.provider = '',
    this.size = 0,
    this.sizeKnown = false,
    this.hashes = const {},
    this.sign = '',
  });

  final String url;

  /// 地址是否来自 `raw_url`（已含签名参数）。
  final bool fromRawUrl;

  /// `handles.FsGetResp.provider`，例如 `local`、`S3`、`OneDrive`。
  final String provider;

  /// 服务端缺少大小时，旧调用仍用 0 表示未知。
  final int size;
  final bool sizeKnown;

  int? get expectedSize => size > 0 || sizeKnown ? size : null;

  /// `FsGetResp.hash_info`：key 为 md5 / sha1 / sha256，值为十六进制。
  final Map<String, String> hashes;

  /// `FsGetResp.sign`：HMAC(path)，回退 `/d/` 时必须拼进 query。
  final String sign;

  /// 内容身份：签名直链每次都会换 sign，但内容没变就不该判成另一次下载。
  /// 服务端 `internal/sign` 在 `link_expiration=0` 时给的是稳定签名。
  String get contentId {
    if (hashes.isEmpty) {
      return 'size=$size';
    }
    final keys = hashes.keys.toList()..sort();
    return [
      'size=$size',
      for (final key in keys) '$key=${hashes[key]}',
    ].join(';');
  }

  /// 优先用最强的一种指纹做字节等价校验。
  MapEntry<String, String>? get verifiableHash {
    for (final key in const ['sha256', 'sha1', 'md5']) {
      final value = hashes[key];
      if (value != null && value.isNotEmpty) {
        return MapEntry(key, value);
      }
    }
    return null;
  }

  /// 判断该地址是否由 OpenList 自身提供。
  ///
  /// 服务端支持子路径部署（`g := e.Group(conf.URL.Path)`），所以要比
  /// scheme + host + port，并先剥掉 base 的部署前缀再判首段。
  bool isOpenListRoute(AlistClient client) {
    final target = Uri.tryParse(url);
    final base = Uri.tryParse(client.baseUrl);
    if (target == null || base == null || !target.hasAuthority) {
      return false;
    }
    if (target.host.isEmpty ||
        target.scheme.toLowerCase() != base.scheme.toLowerCase() ||
        target.host.toLowerCase() != base.host.toLowerCase() ||
        (target.hasPort ? target.port : _defaultPort(target.scheme)) !=
            (base.hasPort ? base.port : _defaultPort(base.scheme))) {
      return false;
    }
    final prefix = base.pathSegments
        .where((segment) => segment.isNotEmpty)
        .map((segment) => segment.toLowerCase())
        .toList();
    final segments = target.pathSegments
        .where((segment) => segment.isNotEmpty)
        .map((segment) => segment.toLowerCase())
        .toList();
    var matched = 0;
    while (matched < prefix.length &&
        matched < segments.length &&
        prefix[matched] == segments[matched]) {
      matched++;
    }
    if (matched < prefix.length || matched >= segments.length) {
      return false;
    }
    const own = {
      'p', 'd', 'api', 'assets', 'ad', 'ap', 'ae', 'sd', 'sad',
    };
    return own.contains(segments[matched]);
  }

  static int _defaultPort(String scheme) =>
      scheme.toLowerCase() == 'http' ? 80 : 443;

  /// 需要附加的 `Authorization` 头；返回 null 表示不带鉴权。
  ///
  /// `/api/` 走 `middlewares.Auth`，只读 header；`/d/`、`/p/` 走
  /// `middlewares.Down`，只认 query 里的 `sign`；第三方签名直链自带签名，
  /// 贴任何 Authorization 都可能触发 `400 InvalidAuthType`。
  String? authorization(AlistClient client) {
    final token = client.token;
    if (token == null || token.isEmpty || !isOpenListRoute(client)) {
      return null;
    }
    final target = Uri.tryParse(url);
    final base = Uri.tryParse(client.baseUrl);
    if (target == null || base == null) {
      return null;
    }
    final prefixLength =
        base.pathSegments.where((segment) => segment.isNotEmpty).length;
    final ownSegments = target.pathSegments
        .where((segment) => segment.isNotEmpty)
        .skip(prefixLength)
        .toList();
    if (ownSegments.isEmpty || ownSegments.first.toLowerCase() != 'api') {
      return null;
    }
    return token;
  }
}

/// 分页响应：OpenList 的 `common.PageResp`
/// `{"content":[...],"total":0}`
class PagedResult<T> {
  const PagedResult({required this.content, required this.total});

  final List<T> content;
  final int total;

  static PagedResult<T> fromJson<T>(
    Map<String, dynamic> json,
    T Function(Map<String, dynamic>) parse,
  ) {
    final raw = json['content'];
    final list = raw is List
        ? raw
              .whereType<Map>()
              .map((e) => parse(e.cast<String, dynamic>()))
              .toList(growable: false)
        : <T>[];
    return PagedResult(
      content: list,
      total: (json['total'] as num?)?.toInt() ?? list.length,
    );
  }
}

/// OpenList HTTP 客户端。
///
/// 所有路径都相对站点根（`workdir` / `conf.URL.Path` 已由 BaseOptions 处理）。
/// 认证方式：`Authorization: <token>` —— 注意 OpenList 不加 `Bearer ` 前缀。
class AlistClient {
  AlistClient({required String baseUrl, Dio? dio})
    : _dio = _createDio(dio, baseUrl);

  /// 日志器；默认用进程级单例，传 null 可关闭。
  final AppLogger? logger = appLogger;

  static Dio _createDio(Dio? provided, String baseUrl) {
    final options = BaseOptions(
      baseUrl: normalizeBaseUrl(baseUrl),
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
      sendTimeout: const Duration(seconds: 30),
      // 业务错误码一律由我们自己判断，避免 Dio 直接抛异常
      validateStatus: (_) => true,
      followRedirects: true,
      maxRedirects: 5,
    );
    if (provided != null) {
      provided.options = options;
      return provided;
    }
    final dio = Dio(options);
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        // 自建服务常用自签证书；这里不做 CA 校验，
        // 安全性由用户对自建域名的信任承担。
        final client = HttpClient();
        client.badCertificateCallback = (_, _, _) => true;
        client.connectionTimeout = const Duration(seconds: 15);
        return client;
      },
    );
    return dio;
  }

  /// 传输专用 Dio：与 [_dio] 共用 adapter（自签策略一致），但独立超时。
  ///
  /// 服务端 `Complete` 会等驱动写完整条 pipeline 才返回，30s 默认
  /// receiveTimeout 会把正常收尾误判成断线。
  Dio newTransferDio({Duration? receiveTimeout}) {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: receiveTimeout ?? const Duration(minutes: 10),
        sendTimeout: const Duration(minutes: 5),
        followRedirects: true,
        maxRedirects: 5,
        validateStatus: (_) => true,
      ),
    )..httpClientAdapter = _dio.httpClientAdapter;
    return dio;
  }

  final Dio _dio;

  String get baseUrl => _dio.options.baseUrl;

  String? _token;

  /// token 失效（服务端返回 401）时调用。
  ///
  /// 参数是本次请求使用的旧 token；返回新 token 后，原请求会自动重试一次。
  /// 临时客户端（登录页、探测）不设置该回调。
  Future<String?> Function(String? expiredToken)? onTokenExpired;

  String? get token => _token;

  set token(String? value) {
    _token = value;
    if (value == null || value.isEmpty) {
      _dio.options.headers.remove('Authorization');
    } else {
      _dio.options.headers['Authorization'] = value;
    }
  }

  /// 把用户输入的 `example.com`、`example.com:5244`、`https://x/y/` 统一成
  /// 带 scheme、去尾斜杠的根地址。
  static String normalizeBaseUrl(String input) {
    var url = input.trim();
    if (url.isEmpty) {
      return url;
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      url = 'https://$url';
    }
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    return url;
  }

  /// 拼接 `raw_url` 等可能是绝对地址、也可能以 `/` 开头、也可能是完整 URL 的路径。
  String resolveUrl(String rawUrl) {
    final url = rawUrl.trim();
    if (url.isEmpty) {
      return url;
    }
    if (url.startsWith('http://') || url.startsWith('https://')) {
      return url;
    }
    return '$baseUrl${url.startsWith('/') ? '' : '/'}$url';
  }

  Uri uri(String path, [Map<String, dynamic>? query]) {
    final uri = Uri.parse('$baseUrl$path');
    if (query == null || query.isEmpty) {
      return uri;
    }
    final merged = Map<String, String>.from(uri.queryParameters);
    query.forEach((key, value) {
      if (value == null) {
        return;
      }
      merged[key] = value is String ? value : '$value';
    });
    return uri.replace(queryParameters: merged);
  }

  /// 逐段编码远端路径：`File-Path` 头与 `/d/{path}` 都只解一次，
  /// 整串 encode 会把分隔符变成 %2F 反而错。
  static String encodeRemotePath(String path) => path
      .split('/')
      .map((segment) => Uri.encodeComponent(segment))
      .join('/');

  /// `FsGetResp.hash_info` 是 `map[*HashType]string`，序列化后 key 为小写名；
  /// 老版本只给 `hashinfo` 字符串，这里一并兼容。
  static Map<String, String> hashInfoFromDetail(Map<String, dynamic> detail) {
    final out = <String, String>{};
    void add(Object? key, Object? value) {
      if (key == null || value == null) {
        return;
      }
      final name = '$key'.toLowerCase();
      final hex = '$value'.toLowerCase();
      if (const {'md5', 'sha1', 'sha256'}.contains(name) && hex.isNotEmpty) {
        out[name] = hex;
      }
    }

    final raw = detail['hash_info'];
    if (raw is Map) {
      raw.forEach((key, value) => add(key, value));
    }
    if (out.isEmpty) {
      final legacy = detail['hashinfo'];
      if (legacy is String && legacy.isNotEmpty) {
        try {
          final decoded = jsonDecode(legacy);
          if (decoded is Map) {
            decoded.forEach((key, value) => add(key, value));
          }
        } on Object {
          // 老格式坏掉就退化成「无指纹」，只按大小校验
        }
      }
    }
    return out;
  }

  /// 按服务端 hash_info 核对落盘字节；没有指纹时返回 null（不阻断）。
  static Future<String?> verifyHash(
    DownloadSession session,
    File file, {
    CancelToken? cancelToken,
  }) async {
    final expected = session.verifiableHash;
    if (expected == null) {
      return null;
    }
    final hash = switch (expected.key) {
      'md5' => md5,
      'sha1' => sha1,
      _ => sha256,
    };
    var stream = file.openRead();
    if (cancelToken != null) {
      stream = stream.map((chunk) {
        if (cancelToken.isCancelled) {
          throw AlistException('已取消');
        }
        return chunk;
      });
    }
    final digest = (await hash.bind(stream).first).toString();
    return digest == expected.value
        ? null
        : '${expected.key} 不一致（本地 $digest，服务端 ${expected.value}）';
  }

  // ---------------------------------------------------------------------------
  // 底层请求
  // ---------------------------------------------------------------------------

  Future<dynamic> _request(
    String method,
    String path, {
    Map<String, dynamic>? query,
    Object? body,
    /// 流式 body 只能消费一次；401 续期后靠它重建一份再重放。
    Object? Function()? bodyFactory,
    Map<String, dynamic>? headers,
    CancelToken? cancelToken,
    ProgressCallback? onSendProgress,
    ProgressCallback? onReceiveProgress,
    Duration? receiveTimeout,
    bool raw = false,
    bool retried = false,
  }) async {
    final options = Options(
      method: method,
      headers: headers,
      // 一律按纯文本收，随后自己解析 JSON。
      // 若直接要求 JSON，服务端返回 HTML 错误页时 Dio 会在解码阶段抛
      // badResponse，真实状态码与响应体反而看不到了。
      responseType: ResponseType.plain,
      followRedirects: true,
      receiveTimeout: receiveTimeout,
      // 显式声明 JSON：OpenList 用 Gin 的 ShouldBind，它按 Content-Type 选绑定器，
      // 若被当成表单解析（字段只有 json tag），username 必填校验会直接 400。
      contentType: body is Map || body is List ? Headers.jsonContentType : null,
    );
    final url = _urlOf(path);
    final started = DateTime.now();
    late final Response<dynamic> response;
    try {
      response = await _dio.request<dynamic>(
        path,
        queryParameters: query,
        data: body,
        options: options,
        cancelToken: cancelToken,
        onSendProgress: onSendProgress,
        onReceiveProgress: onReceiveProgress,
      );
    } on DioException catch (error) {
      final message = describeDioError(error);
      logger?.error('HTTP', '$method $url 失败', detail: message);
      // 没有 HTTP 响应时给 -1 哨兵：上层靠它区分「网络断」和「业务成功」，
      // 否则分片上传会把超时记成已确认。
      throw AlistException(
        message,
        statusCode: error.response?.statusCode ?? -1,
        requestUrl: url,
      );
    }

    final status = response.statusCode ?? 0;
    final rawText = response.data?.toString() ?? '';
    final cost = DateTime.now().difference(started).inMilliseconds;

    // 请求体里可能含密码摘要，日志中做脱敏
    logger?.debug(
      'HTTP',
      '$method ${_maskUrl(url)} → $status（${cost}ms）',
      detail: body is Map ? _maskBody(body) : (body == null ? null : '<$body>'),
    );

    // 某些驱动不遵守分页，可能一次返回上千项。大响应的 JSON 解码不要阻塞首屏和返回手势。
    final decoded = path == '/api/fs/list' && rawText.length >= 256 * 1024
        ? await compute(_decodeResponse, rawText)
        : _decodeResponse(rawText);

    final canReplayBody = body is! Stream<Object?> || bodyFactory != null;
    if (status == 401 && await _tryRefreshToken(path, retried)) {
      if (!canReplayBody) {
        throw AlistException('登录已续期，请重试本次上传', statusCode: 401, requestUrl: url);
      }
      return _request(
        method,
        path,
        query: query,
        body: bodyFactory != null ? bodyFactory() : body,
        bodyFactory: bodyFactory,
        headers: headers,
        cancelToken: cancelToken,
        onSendProgress: onSendProgress,
        onReceiveProgress: onReceiveProgress,
        receiveTimeout: receiveTimeout,
        raw: raw,
        retried: true,
      );
    }

    if (raw) {
      if (status >= 400) {
        throw AlistException(
          'HTTP $status',
          statusCode: status,
          requestUrl: _urlOf(path),
        );
      }
      return decoded ?? rawText;
    }

    if (decoded is! Map) {
      // 非 JSON：反代 HTML 错误页、S3/MinIO 的 XML 错误、或 /ping 的纯文本
      if (status >= 400) {
        throw AlistException(
          _explainNonJson(status, rawText),
          statusCode: status,
          requestUrl: _urlOf(path),
          responseBody: rawText,
        );
      }
      return decoded ?? rawText;
    }

    final json = decoded.cast<String, dynamic>();
    final code = (json['code'] as num?)?.toInt() ?? status;
    if (code != 200) {
      final message = (json['message'] as String?)?.trim();
      // 把状态码一并带出：400 通常是字段校验失败，401 是登录态问题
      final detail = message == null || message.isEmpty
          ? 'HTTP $code'
          : message;
      final effective = status >= 400 ? status : code;
      if (effective == 401 &&
          status != 401 &&
          await _tryRefreshToken(path, retried)) {
        if (!canReplayBody) {
          throw AlistException(
            '登录已续期，请重试本次上传',
            statusCode: 401,
            requestUrl: url,
          );
        }
        return _request(
          method,
          path,
          query: query,
          body: bodyFactory != null ? bodyFactory() : body,
          bodyFactory: bodyFactory,
          headers: headers,
          cancelToken: cancelToken,
          onSendProgress: onSendProgress,
          onReceiveProgress: onReceiveProgress,
          receiveTimeout: receiveTimeout,
          raw: raw,
          retried: true,
        );
      }
      throw AlistException(
        detail,
        statusCode: effective,
        requestUrl: _urlOf(path),
        data: json['data'],
      );
    }
    return json['data'];
  }

  /// 401 时尝试换一次 token。登录接口自身不触发，避免死循环。
  Future<bool> _tryRefreshToken(String path, bool retried) async {
    if (retried ||
        _isLoginPath(path) ||
        onTokenExpired == null ||
        token == null ||
        token!.isEmpty) {
      return false;
    }
    String? refreshed;
    try {
      refreshed = await onTokenExpired!(token);
    } on Object {
      // 续期回调自身出错时，按原 401 处理，不把回调异常暴露给业务层。
      return false;
    }
    if (refreshed == null || refreshed.isEmpty || refreshed == token) {
      return false;
    }
    token = refreshed;
    return true;
  }

  /// 登录/登出/SSO 自身不触发续期，避免 401 时递归登录。
  static bool _isLoginPath(String path) =>
      path == '/api/auth/login' ||
      path == '/api/auth/login/hash' ||
      path == '/api/auth/login/ldap' ||
      path == '/api/auth/logout' ||
      path.startsWith('/api/auth/sso');

  /// 公共请求入口，供 `admin_api.dart` / `media_api.dart` 等扩展文件复用。
  ///
  /// 直接暴露 `_request` 会让每个新领域都要往这个文件里塞方法，
  /// 很快就没法读了。这里开一个小口子，领域 API 各自成文件。
  Future<dynamic> request(
    String method,
    String path, {
    Map<String, dynamic>? query,
    Object? body,
    Map<String, dynamic>? headers,
  }) => _request(method, path, query: query, body: body, headers: headers);

  /// 把非 JSON 的 4xx/5xx 响应翻译成可操作的建议。
  ///
  /// 常见三种：
  /// - S3/MinIO/COS 的 XML：请求打到了对象存储端点，地址填错或站点在子路径
  /// - HTML：Nginx / 宝塔 / CDN 的拦截页
  /// - 空：网关直接拒绝
  static String _explainNonJson(int status, String body) {
    final text = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    final head = truncate(text, 700);
    final lower = text.toLowerCase();

    if (lower.startsWith('<?xml') || lower.contains('<error>')) {
      // 尝试取出 <Code> 与 <Message>
      String pick(String tag) {
        final m = RegExp(
          '<$tag>(.*?)</$tag>',
          caseSensitive: false,
        ).firstMatch(text);
        return m?.group(1)?.trim() ?? '';
      }

      final code = pick('Code');
      final message = pick('Message');
      final lowerCode = code.toLowerCase();
      if (lowerCode.contains('auth') && lowerCode.contains('invalid')) {
        return '服务器返回 $status。存储端点认为 Authorization 类型不被支持'
            '（$code${message.isEmpty ? '' : ' · $message'}）。'
            '这是把 OpenList 的裸 token 发送到了对象存储的签名直链上，'
            '签名直链本身已自带权限，不应再附加 Authorization。原文：$head';
      }
      final hint = code.isEmpty
          ? '返回的是 XML，通常来自对象存储（S3/MinIO/COS）或 CDN 网关，'
                '说明请求没有到达 OpenList。请确认地址是 OpenList 的站点根地址，'
                '而不是网盘里某个存储的直链域名。'
          : '对象存储/网关拒绝了请求（$code'
                '${message.isEmpty ? '' : ' · $message'}）。'
                '请求没有到达 OpenList，请检查服务器地址是否填成了存储端点。';
      return '服务器返回 $status。$hint 原文：$head';
    }

    if (lower.contains('<html') || lower.contains('<!doctype')) {
      return '服务器返回 $status，内容是 HTML 页面，'
          '多半是 Nginx / 宝塔 / CDN 的拦截或错误页，请求未到达 OpenList。'
          '原文：$head';
    }

    if (text.isEmpty) {
      return '服务器返回 $status，响应为空，可能是网关直接拒绝。';
    }
    return '服务器返回 $status：$head';
  }

  /// 日志里隐藏 token 等查询参数，避免泄露凭据。
  static String _maskUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.queryParameters.isEmpty) {
      return url;
    }
    final sensitive = {'token', 'sign', 'password', 'pwd', 'key'};
    final masked = {
      for (final entry in uri.queryParameters.entries)
        entry.key: sensitive.contains(entry.key.toLowerCase())
            ? '***'
            : entry.value,
    };
    return uri.replace(queryParameters: masked).toString();
  }

  /// 日志里把密码字段替换成固定占位。
  ///
  /// 存储的 `addition` 是一个 JSON 字符串，里面可能同时有密码、密钥、
  /// Cookie；只按顶层 key 脱敏会把它们原样写进日志，所以这里再解析一层。
  static String _maskBody(Map<dynamic, dynamic> body) {
    final copy = <String, Object?>{
      for (final entry in body.entries)
        '${entry.key}': _isSensitiveKey('${entry.key}')
            ? '***'
            : _maskValue(entry.value),
    };
    return jsonEncode(copy);
  }

  static Object? _maskValue(Object? value) {
    if (value is! String) {
      return value;
    }
    final text = value.trim();
    if (!text.startsWith('{')) {
      return value;
    }
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) {
        return value;
      }
      return jsonEncode({
        for (final entry in decoded.entries)
          '${entry.key}': _isSensitiveKey('${entry.key}') ? '***' : entry.value,
      });
    } on FormatException {
      return value;
    }
  }

  static bool _isSensitiveKey(String key) {
    final lower = key.toLowerCase();
    return lower.contains('password') ||
        lower.contains('secret') ||
        lower.contains('token') ||
        lower.contains('cookie') ||
        lower.contains('credential') ||
        lower.contains('private_key') ||
        lower.contains('access_key') ||
        lower == 'pwd' ||
        lower == 'otp_code' ||
        lower == 'key';
  }

  /// 拼接出本次请求的完整地址，用于错误提示。
  String _urlOf(String path) {
    final normalized = path.startsWith('/') ? path : '/$path';
    return '$baseUrl$normalized';
  }

  static String describeDioError(DioException error) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return '连接超时，请检查服务器地址与网络';
      case DioExceptionType.connectionError:
        final cause = error.error;
        if (cause is SocketException) {
          return '无法连接服务器（${cause.osError?.message ?? cause.message}）';
        }
        return '无法连接服务器，请检查地址与协议';
      case DioExceptionType.badCertificate:
        return '服务器证书校验失败';
      case DioExceptionType.cancel:
        return '请求已取消';
      case DioExceptionType.badResponse:
        final response = error.response;
        final code = response?.statusCode;
        final body = response?.data;
        // 把服务端原文截一段出来：HTML 错误页 / 代理返回的提示都靠它判断
        final snippet = switch (body) {
          final String text when text.trim().isNotEmpty => truncate(
            text.trim().replaceAll(RegExp(r'\s+'), ' '),
            160,
          ),
          final Map map => truncate('${map['message'] ?? map}', 160),
          _ => '',
        };
        final url = response?.realUri.toString() ?? '';
        final detail = snippet.isEmpty ? '' : '：$snippet';
        final where = url.isEmpty ? '' : ' | $url';
        return '服务器返回异常（$code）$detail$where';
      case DioExceptionType.transformTimeout:
        return '响应解析超时';
      case DioExceptionType.unknown:
        return error.message ?? '网络请求失败';
    }
  }

  // ---------------------------------------------------------------------------
  // 公共接口 /api/public
  // ---------------------------------------------------------------------------

  /// 站点公开设置。返回一个 `key -> value` 的字符串表，
  /// 含 `site_title`、`logo`、`favicon`、`version` 等。
  Future<Map<String, String>> publicSettings() async {
    final data = await _request('GET', '/api/public/settings');
    if (data is! Map) {
      return const {};
    }
    return data.map(
      (key, value) => MapEntry('$key', value == null ? '' : '$value'),
    );
  }

  /// 服务端把 `multipart_enabled` / `multipart_chunk_size` 标为 PUBLIC，
  /// 客户端据此决定分片大小，避免 init 才发现配置不匹配。
  Future<({bool enabled, int chunkSizeBytes})> multipartCapabilities() async {
    const mb = 1024 * 1024;
    const preferred = 4 * mb;
    try {
      final settings = await publicSettings();
      final flag = settings['multipart_enabled']?.trim().toLowerCase();
      final enabled = flag == null || flag.isEmpty || flag == 'true' || flag == '1';
      final configuredMb = int.tryParse(
        settings['multipart_chunk_size']?.trim() ?? '',
      );
      // 服务端 ceiling 以 MB 计；请求值会被 clamp 到 [1MB, ceiling]。
      final ceilingMb = (configuredMb ?? 10).clamp(1, 64);
      final ceiling = ceilingMb * mb;
      return (
        enabled: enabled,
        chunkSizeBytes: preferred < ceiling ? preferred : ceiling,
      );
    } on Object {
      // 老版本没有这两项 PUBLIC 设置时按默认值继续，交给 init 自己报错
      return (enabled: true, chunkSizeBytes: preferred);
    }
  }

  /// 连通性探测：站点 `/ping` 返回 `pong`。
  Future<bool> ping() async {
    try {
      final response = await _dio.get<dynamic>(
        '/ping',
        options: Options(responseType: ResponseType.plain),
      );
      return (response.data?.toString().trim() ?? '').toLowerCase() == 'pong';
    } on DioException {
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // 认证 /api/auth
  // ---------------------------------------------------------------------------

  /// 登录。
  ///
  /// [passwordHash] 必须是 [alistStaticHash] 的产物，即服务端 `model.StaticHash`
  /// 的加盐摘要；明文密码不会离开设备。
  /// 若账号开启了两步验证，服务端返回 402 并提示需要 [otpCode]。
  Future<LoginResult> loginHash({
    required String username,
    required String passwordHash,
    String? otpCode,
  }) async {
    final body = {
      'username': username,
      'password': passwordHash,
      if (otpCode != null && otpCode.isNotEmpty) 'otp_code': otpCode,
    };
    // 首选 /login/hash（客户端已算好加盐摘要）。
    // 老版本 OpenList 没有该路由，或反向代理会把它改写成 400，
    // 这时退回明文端点 /login —— 服务端会自己做 StaticHash，
    // 效果等价，只是明文会经过网络，需依赖 HTTPS。
    try {
      return _toLoginResult(
        await _request('POST', '/api/auth/login/hash', body: body),
      );
    } on AlistException catch (error) {
      final status = error.statusCode;
      final fallback = status == 400 || status == 404 || status == 405;
      if (!fallback || passwordHash.isEmpty) {
        rethrow;
      }
      final plain = await _request(
        'POST',
        '/api/auth/login',
        body: {
          'username': username,
          'password': _plainPassword ?? '',
          if (otpCode != null && otpCode.isNotEmpty) 'otp_code': otpCode,
        },
      );
      return _toLoginResult(plain);
    }
  }

  /// LDAP 登录：`POST /api/auth/login/ldap`。
  ///
  /// 和本地登录不同，这里必须传**明文**密码 —— LDAP 服务器要拿它去做
  /// bind，没法用 OpenList 的静态盐摘要代替。因此只能在 HTTPS 下用，
  /// 界面上要给用户明确提示。
  Future<LoginResult> loginLdap({
    required String username,
    required String password,
    String? otpCode,
  }) async {
    final data = await _request(
      'POST',
      '/api/auth/login/ldap',
      body: {
        'username': username,
        'password': password,
        if (otpCode != null && otpCode.isNotEmpty) 'otp_code': otpCode,
      },
    );
    return _toLoginResult(data);
  }

  /// 站点是否开启了 SSO 登录：`GET /api/auth/sso` 会 302 到 IdP。
  ///
  /// 这里只发一个**不跟随重定向**的探测，看服务端有没有配 SSO：
  /// - 配了 → 302 且 Location 指向外部 IdP
  /// - 没配 → 直接报错（`sso is not enabled` 之类）
  Future<bool> ssoAvailable() async {
    try {
      final response = await _dio.get<dynamic>(
        '/api/auth/sso',
        options: Options(
          followRedirects: false,
          validateStatus: (_) => true,
          responseType: ResponseType.plain,
        ),
      );
      final status = response.statusCode ?? 0;
      if (status >= 300 && status < 400) {
        return true;
      }
      final body = response.data?.toString() ?? '';
      // 未开启时通常是 JSON 里带 sso 字样
      return !body.toLowerCase().contains('not');
    } on DioException {
      return false;
    }
  }

  /// SSO 登录入口地址。
  ///
  /// 移动端没法走 cookie 回调，所以用「外部浏览器打开 + `openlist://` 深链
  /// 回跳」的方式：把 redirect 指到应用的 scheme，服务端认证完会带着
  /// token 跳回来（需要站点在 SSO 后台把该回调地址加入白名单）。
  String ssoLoginUrl({String redirect = 'openlist://sso'}) =>
      uri('/api/auth/sso', {'redirect': redirect}).toString();

  /// 从 SSO 回跳链接里取 token。
  ///
  /// 服务端可能把 token 放在 query（`?token=`）也可能放在 fragment，
  /// 两种都认。
  static String? tokenFromSsoCallback(Uri uri) {
    final fromQuery = uri.queryParameters['token'];
    if (fromQuery != null && fromQuery.isNotEmpty) {
      return fromQuery;
    }
    if (uri.fragment.isNotEmpty) {
      final frag = Uri.splitQueryString(uri.fragment);
      final fromFragment = frag['token'];
      if (fromFragment != null && fromFragment.isNotEmpty) {
        return fromFragment;
      }
    }
    return null;
  }

  /// 明文密码，仅用于 `/api/auth/login` 的降级路径。
  /// 由上层在登录时临时赋入，登录结束后应置空。
  String? _plainPassword;

  set plainPassword(String? value) => _plainPassword = value;

  LoginResult _toLoginResult(dynamic data) {
    final map = (data as Map).cast<String, dynamic>();
    return LoginResult(
      token: map['token'] as String? ?? '',
      deviceKey: map['device_key'] as String?,
    );
  }

  /// 逐项探测登录链路，返回人类可读的诊断行。
  /// 用于定位「服务器返回 400」这类问题到底卡在哪一步。
  Future<List<String>> diagnose({
    required String username,
    required String password,
  }) async {
    final lines = <String>[];
    Future<void> step(String label, Future<String> Function() run) async {
      try {
        lines.add('$label：${await run()}');
      } on AlistException catch (error) {
        lines.add(
          '$label：失败 → ${error.message}'
          '${error.statusCode == null ? '' : '（${error.statusCode}）'}',
        );
      } on Object catch (error) {
        lines.add('$label：异常 → $error');
      }
    }

    await step('站点地址', () async => baseUrl);
    await step('登录端点', () async => _urlOf('/api/auth/login/hash'));
    await step('GET /ping', () async {
      final ok = await ping();
      return ok ? 'pong' : '非 pong 响应';
    });
    await step('GET /api/public/settings', () async {
      final settings = await publicSettings();
      return settings.isEmpty ? '空' : 'title=${settings['site_title'] ?? '-'}';
    });
    await step('POST 原始响应', () async {
      final response = await _dio.post<dynamic>(
        '/api/auth/login/hash',
        data: {'username': username, 'password': alistStaticHash(password)},
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
        ),
      );
      final text = response.data?.toString() ?? '';
      return 'HTTP ${response.statusCode} · '
          '${truncate(text.replaceAll(RegExp(r'\s+'), ' ').trim(), 400)}';
    });
    await step('POST /api/auth/login/hash', () async {
      final r = await loginHash(
        username: username,
        passwordHash: alistStaticHash(password),
      );
      return r.isSuccess ? '成功，token 长度 ${r.token.length}' : '无 token';
    });
    return lines;
  }

  /// 当前登录用户：`server/handles.UserResp`
  Future<Map<String, dynamic>> currentUser() async {
    final data = await _request('GET', '/api/me');
    return (data as Map).cast<String, dynamic>();
  }

  /// 退出登录（吊销当前 token）。
  Future<void> logout() async {
    await _request('GET', '/api/auth/logout');
  }

  // ---------------------------------------------------------------------------
  // 文件系统 /api/fs
  // ---------------------------------------------------------------------------

  /// 目录列表：`handles.ListReq`
  ///
  /// 注意：OpenList 在 [path] 指向文件时同样返回单元素列表。
  Future<FsListResult> list({
    required String path,
    int page = 1,
    int perPage = 0,
    bool refresh = false,
    String? password,
    Duration? receiveTimeout,
    CancelToken? cancelToken,
  }) async {
    final data = await _request(
      'POST',
      '/api/fs/list',
      body: {
        'path': path,
        'page': page,
        'per_page': perPage,
        'refresh': refresh,
        if (password != null && password.isNotEmpty) 'password': password,
      },
      // 大目录（几千项）在服务端要先整目录枚举再切片，远端的云盘 / WebDAV
      // 枚举一次就可能要几十秒。默认 30s 的收包超时会把「正常但慢」的列目录
      // 误判成断线，所以列目录单独给一个更宽的超时。
      receiveTimeout: receiveTimeout,
      cancelToken: cancelToken,
    );
    if (data is! Map) {
      throw AlistException(
        '服务器返回的目录列表格式无效',
        requestUrl: _urlOf('/api/fs/list'),
      );
    }
    return FsListResult.fromJson(data.cast<String, dynamic>(), parent: path);
  }

  /// 单个对象详情：`handles.FsGetResp`，含 `raw_url`
  Future<Map<String, dynamic>> get({
    required String path,
    String? password,
    CancelToken? cancelToken,
  }) async {
    final data = await _request(
      'POST',
      '/api/fs/get',
      cancelToken: cancelToken,
      body: {
        'path': path,
        if (password != null && password.isNotEmpty) 'password': password,
      },
    );
    return (data as Map).cast<String, dynamic>();
  }

  /// 目录树：`handles.FsDirs`，用于移动/复制目标选择器。
  Future<List<FsFile>> dirs({required String path}) async {
    final data = await _request(
      'POST',
      '/api/fs/dirs',
      body: {'path': path, 'force_root': true},
    );
    final list = data is List ? data : const [];
    return list
        .whereType<Map>()
        .map((e) => FsFile.fromJson(e.cast<String, dynamic>()))
        .toList(growable: false);
  }

  /// 新建文件夹：`handles.MkdirOrLinkReq`
  Future<void> mkdir(String path) async {
    await _request('POST', '/api/fs/mkdir', body: {'path': path});
  }

  /// 重命名：`handles.RenameReq`
  Future<void> rename({
    required String path,
    required String name,
    bool overwrite = false,
  }) async {
    await _request(
      'POST',
      '/api/fs/rename',
      body: {'path': path, 'name': name, 'overwrite': overwrite},
    );
  }

  /// 批量重命名：`handles.BatchRenameReq`（服务端逐条 fs.Rename）。
  ///
  /// [renames] 的 key 是目录内的原名、value 是新名，均为相对文件名（不含路径）。
  Future<void> batchRename({
    required String srcDir,
    required Map<String, String> renames,
  }) async {
    await _request(
      'POST',
      '/api/fs/batch_rename',
      body: {
        'src_dir': srcDir,
        'rename_objects': [
          for (final entry in renames.entries)
            {'src_name': entry.key, 'new_name': entry.value},
        ],
      },
    );
  }

  /// 移动 / 复制：`handles.MoveCopyReq`
  ///
  /// 服务端是**异步**的：能立刻做完时返回
  /// `{"message":"…completed immediately"}`，
  /// 需要后台跑时返回 `{"message":"…N task(s)","tasks":[…]}`。
  /// 返回 [MoveCopyResult] 并把任务信息带出来，
  /// 界面才能提示「已提交 N 个任务」并直接跳去任务中心。
  Future<MoveCopyResult> moveOrCopy({
    required bool copy,
    required String srcDir,
    required String dstDir,
    required List<String> names,
    bool overwrite = false,
    bool skipExisting = false,
    bool merge = false,
  }) async {
    final data = await _request(
      'POST',
      copy ? '/api/fs/copy' : '/api/fs/move',
      body: {
        'src_dir': srcDir,
        'dst_dir': dstDir,
        'names': names,
        'overwrite': overwrite,
        'skip_existing': skipExisting,
        if (copy) 'merge': merge,
      },
    );
    final map = data is Map
        ? data.cast<String, dynamic>()
        : <String, dynamic>{};
    final tasks = map['tasks'];
    return MoveCopyResult(
      message: '${map['message'] ?? ''}',
      tasks: tasks is List
          ? [
              for (final item in tasks.whereType<Map>())
                AlistTask.fromJson(item.cast<String, dynamic>()),
            ]
          : const [],
    );
  }

  /// 删除：`handles.RemoveReq`
  Future<void> remove({
    required String dir,
    required List<String> names,
  }) async {
    await _request(
      'POST',
      '/api/fs/remove',
      body: {'dir': dir, 'names': names},
    );
  }

  /// 解压
  /// 解压：`handles.ArchiveDecompressReq`
  ///
  /// 三个容易写错的地方（对照 `server/handles/archive.go`）：
  /// - 压缩包用的字段是复数的 **`name`**（`Names []string`），不是 `names`，
  ///   而且是**数组** —— 传单个字符串会直接 400。
  /// - 压缩包密码的字段叫 **`archive_pass`**，不是 `password`
  ///   （`password` 是「目录密码」，两者完全无关）。
  /// - 返回值是 `{"task":[...]}`。
  Future<List<AlistTask>> decompress({
    required String srcDir,
    required String dstDir,
    required List<String> names,
    String? innerPath,
    String? archivePass,
    bool putIntoNewDir = false,
    bool cacheFull = false,
    bool overwrite = false,
  }) async {
    final data = await _request(
      'POST',
      '/api/fs/archive/decompress',
      body: {
        'src_dir': srcDir,
        'dst_dir': dstDir,
        'name': names,
        if (innerPath != null && innerPath.isNotEmpty) 'inner_path': innerPath,
        if (archivePass != null && archivePass.isNotEmpty)
          'archive_pass': archivePass,
        'put_into_new_dir': putIntoNewDir,
        'cache_full': cacheFull,
        'overwrite': overwrite,
      },
    );
    final map = data is Map
        ? data.cast<String, dynamic>()
        : <String, dynamic>{};
    final tasks = map['task'];
    return tasks is List
        ? [
            for (final item in tasks.whereType<Map>())
              AlistTask.fromJson(
                item.cast<String, dynamic>(),
                kind: 'decompress',
              ),
          ]
        : const <AlistTask>[];
  }

  // ---------------------------------------------------------------------------
  // 分片上传 /api/fs/multipart
  // ---------------------------------------------------------------------------
  //
  // 会话在服务端。身份判定也交给服务端：init 时带上内容指纹，
  // 由 hashesQualifyResume 决定能否复用同 (user, path, size) 的会话，
  // 避免把另一个同尺寸文件的已缓冲分片混进结果。
  //
  // 请求头约定（对照 server/handles/multipart.go）：
  //   init     File-Path(URL 编码) / X-File-Size / X-Chunk-Size / Overwrite
  //            X-File-Md5 / X-File-Sha1 / X-File-Sha256 / Last-Modified
  //   chunk    X-Upload-Id / X-Chunk-Index
  //   complete X-Upload-Id
  //   status   ?upload_id= 或 ?path=&size=
  //   abort    X-Upload-Id
  // 分片可乱序并发；服务端用固定大小的滑动窗口限流：
  //   429 = 窗口已满（退避重试），409 = 同一片正在另一连接上传输。
  // complete 成功后会话即被删除，不能再按 upload_id 轮询，
  // 成功与否只看 complete 响应里的 state。

  /// 本地文件的内容指纹：服务端用它判定续传身份并写入对象 HashInfo。
  /// 只算 sha256 —— 多算一种就要多读一遍磁盘，收益不抵 I/O。
  static Future<Map<String, String>> hashOfFile(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return {'sha256': digest.toString()};
  }

  /// 初始化或续传一个分片会话。
  ///
  /// [resumed] 来自 init 响应顶层字段，仅用于日志；是否复用会话由服务端
  /// 的 hashesQualifyResume 决定，客户端不再自己按 (path,size) 认领。
  Future<({MultipartSession session, bool resumed})> multipartInit({
    required String path,
    required int size,
    required int chunkSize,
    Map<String, String> hashes = const {},
    int? lastModifiedMs,
    bool overwrite = true,
  }) async {
    final data = await _request(
      'POST',
      '/api/fs/multipart/init',
      headers: {
        'File-Path': Uri.encodeComponent(path),
        'X-File-Size': '$size',
        'X-Chunk-Size': '$chunkSize',
        'Overwrite': overwrite ? 'true' : 'false',
        if (lastModifiedMs != null) 'Last-Modified': '$lastModifiedMs',
        if (hashes['md5'] != null) 'X-File-Md5': hashes['md5']!,
        if (hashes['sha1'] != null) 'X-File-Sha1': hashes['sha1']!,
        if (hashes['sha256'] != null) 'X-File-Sha256': hashes['sha256']!,
      },
    );
    final json = data is Map
        ? data.cast<String, dynamic>()
        : <String, dynamic>{};
    return (
      session: MultipartSession.fromJson(json),
      resumed: json['resumed'] == true,
    );
  }

  /// 上传一个分片。
  ///
  /// [bodyFactory] 让 401 续期后能重放 body；[onSendProgress] 只表示
  /// 「已交给 socket」，不是服务端已确认，进度由返回的快照负责。
  Future<MultipartChunkResult> multipartChunk({
    required String uploadId,
    required int index,
    required Stream<List<int>> Function() bodyFactory,
    required int length,
    CancelToken? cancelToken,
    void Function(int sent)? onSendProgress,
  }) async {
    try {
      final result = await _request(
        'PUT',
        '/api/fs/multipart/chunk',
        body: bodyFactory(),
        bodyFactory: bodyFactory,
        headers: {
          'X-Upload-Id': uploadId,
          'X-Chunk-Index': '$index',
          'Content-Type': 'application/octet-stream',
          'Content-Length': length,
        },
        cancelToken: cancelToken,
        receiveTimeout: const Duration(minutes: 5),
        onSendProgress: (sent, _) => onSendProgress?.call(sent),
      );
      return MultipartChunkResult(
        session: MultipartSession.fromJson(
          result is Map
              ? result.cast<String, dynamic>()
              : <String, dynamic>{},
        ),
      );
    } on AlistException catch (error) {
      // 错误响应里也带 SessionSnapshot（429/409 尤其有用），别丢掉。
      final snapshot = error.data is Map
          ? MultipartSession.fromJson(
              (error.data as Map).cast<String, dynamic>(),
            )
          : MultipartSession.empty;
      return MultipartChunkResult(
        session: snapshot,
        errorCode: error.statusCode ?? -1,
        error: error.message,
      );
    }
  }

  /// 收尾：服务端会等驱动真正写完才返回。
  Future<MultipartSession> multipartComplete(String uploadId) async {
    final data = await _request(
      'POST',
      '/api/fs/multipart/complete',
      headers: {'X-Upload-Id': uploadId},
      // Complete 会等 pipeline 把分片写进驱动，几十 GB 时远超默认 30s
      receiveTimeout: const Duration(minutes: 30),
    );
    return MultipartSession.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
    );
  }

  /// 按 upload_id 查会话；找不到时返回 null（会话已过期或从未创建）。
  Future<MultipartSession?> multipartStatusById(String uploadId) async {
    try {
      final data = await _request(
        'GET',
        '/api/fs/multipart/status',
        query: {'upload_id': uploadId},
      );
      return MultipartSession.fromJson(
        data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
      );
    } on AlistException {
      return null;
    }
  }

  /// 按 (路径, 大小) 找可续传的会话 —— App 重启后靠这个把断点接上。
  Future<MultipartSession?> multipartFindResumable({
    required String path,
    required int size,
  }) async {
    try {
      final data = await _request(
        'GET',
        '/api/fs/multipart/status',
        query: {'path': path, 'size': '$size'},
      );
      return MultipartSession.fromJson(
        data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
      );
    } on AlistException {
      // 服务端没找到会话时会回 404/500，这里视为「没有可续传的」
      return null;
    }
  }

  /// 放弃会话并丢弃已传分片。
  Future<void> multipartAbort(String uploadId) async {
    await _request(
      'POST',
      '/api/fs/multipart/abort',
      headers: {'X-Upload-Id': uploadId},
    );
  }

  /// 流式上传：`PUT /api/fs/put`
  ///
  /// 文件路径放在 `File-Path` 头里，需 URL 编码；
  /// 哈希与修改时间服务端会写进 `stream.FileStream.Obj`（fsup.go:92-101）。
  Future<void> upload({
    required String path,
    required File file,
    required int size,
    bool asTask = false,
    bool overwrite = true,
    Map<String, String> hashes = const {},
    int? lastModifiedMs,
    void Function(int sent, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    await _request(
      'PUT',
      '/api/fs/put',
      body: file.openRead(),
      bodyFactory: file.openRead,
      headers: {
        'File-Path': Uri.encodeComponent(path),
        'Content-Type': 'application/octet-stream',
        'Content-Length': size,
        'As-Task': asTask ? 'true' : 'false',
        'Overwrite': overwrite ? 'true' : 'false',
        if (lastModifiedMs != null) 'Last-Modified': '$lastModifiedMs',
        if (hashes['md5'] != null) 'X-File-Md5': hashes['md5']!,
        if (hashes['sha1'] != null) 'X-File-Sha1': hashes['sha1']!,
        if (hashes['sha256'] != null) 'X-File-Sha256': hashes['sha256']!,
      },
      onSendProgress: onProgress,
      cancelToken: cancelToken,
      receiveTimeout: const Duration(minutes: 10),
    );
  }
  /// 搜索：`handles.SearchReq`（需服务端开启搜索索引）
  Future<PagedResult<FsFile>> search({
    required String parent,
    required String keywords,
    int scope = 0,
    int page = 1,
    int perPage = 100,
    String? password,
  }) async {
    final data = await _request(
      'POST',
      '/api/fs/search',
      body: {
        'parent': parent,
        'keywords': keywords,
        'scope': scope,
        'page': page,
        'per_page': perPage,
        if (password != null && password.isNotEmpty) 'password': password,
      },
    );
    return PagedResult.fromJson(
      (data as Map).cast<String, dynamic>(),
      (item) => FsFile.fromJson(
        item,
        parent: (item['parent'] as String?)?.trim() ?? parent,
      ),
    );
  }

  /// 可用的离线下载工具：`/api/public/offline_download_tools?path=`
  ///
  /// 返回的是**字符串数组**（`tool.Tools.NamesForPath`），不是对象数组：
  /// `["aria2","qBittorrent"]`。
  /// 传 [path] 是因为目标存储可能有「原生工具」（115/PikPak/迅雷等），
  /// 这类工具只有存到对应存储时才会被列出来。
  /// 返回空数组说明站点根本没配置工具 —— 此时不该显示离线下载入口。
  Future<List<String>> offlineDownloadTools({String? path}) async {
    final data = await _request(
      'GET',
      '/api/public/offline_download_tools',
      query: path == null || path.isEmpty ? null : {'path': path},
    );
    if (data is! List) {
      return const [];
    }
    return [
      for (final item in data)
        if ('$item'.trim().isNotEmpty) '$item'.trim(),
    ];
  }

  /// 提交离线下载：`handles.AddOfflineDownloadReq`
  ///
  /// 服务端返回的是 `{"tasks":[...]}`，不是数组；
  /// 每个 URL 生成一个任务。任务在服务端后台跑，
  /// 进度要用 [taskList] 轮询。
  Future<List<AlistTask>> addOfflineDownload({
    required String path,
    required List<String> urls,
    required String tool,
    String deletePolicy = 'delete_on_upload_succeed',
  }) async {
    final data = await _request(
      'POST',
      '/api/fs/add_offline_download',
      body: {
        'path': path,
        'urls': urls,
        'tool': tool,
        'delete_policy': deletePolicy,
      },
    );
    final map = data is Map
        ? data.cast<String, dynamic>()
        : <String, dynamic>{};
    final tasks = map['tasks'];
    return tasks is List
        ? [
            for (final item in tasks.whereType<Map>())
              AlistTask.fromJson(item.cast<String, dynamic>()),
          ]
        : const <AlistTask>[];
  }

  // ---------------------------------------------------------------------------
  // 后台任务 /api/task
  // ---------------------------------------------------------------------------
  //
  // 服务端把任务按来源拆成多个管理器，路由也是多套并列的：
  //   /api/task/upload / task/copy / task/move / task/offline_download
  //   /api/task/offline_download_transfer / task/decompress / task/decompress_upload
  //   /api/task/seed_generate / task/seed_save
  // seed_save 不注册 retry、retry_some、retry_failed。
  // **没有** `/api/task/list` 这种聚合接口 —— 客户端自己多路并发再合并。

  /// 任务分类。全部由服务端 `SetupTaskRoute` 注册，逐类拉取后合并。
  static const taskKinds = [
    'upload',
    'copy',
    'move',
    'offline_download',
    'offline_download_transfer',
    'decompress',
    'decompress_upload',
    'seed_generate',
    'seed_save',
  ];

  /// 每个任务管理器分别提供未结束和已结束的记录。
  Future<List<AlistTask>> taskListSection({
    required String kind,
    required bool finished,
  }) async {
    final section = finished ? 'done' : 'undone';
    final data = await _request('GET', '/api/task/$kind/$section');
    if (data is! List) {
      throw AlistException('服务端返回的任务列表无效');
    }
    final tasks = <AlistTask>[];
    for (final item in data) {
      if (item is! Map || item['id'] is! String || (item['id'] as String).isEmpty) {
        throw AlistException('服务端返回无效的任务记录');
      }
      tasks.add(AlistTask.fromJson(item.cast<String, dynamic>(), kind: kind));
    }
    return tasks;
  }

  /// 详情使用同分类的 TaskInfo，任务 ID 通过 tid 查询参数提交。
  Future<AlistTask> taskInfo(
    String id, {
    required String kind,
    CancelToken? cancelToken,
  }) async {
    final data = await _request(
      'POST',
      '/api/task/$kind/info',
      query: {'tid': id},
      cancelToken: cancelToken,
    );
    if (data is! Map || data['id'] != id) {
      throw AlistException('服务端返回的任务详情无效');
    }
    return AlistTask.fromJson(data.cast<String, dynamic>(), kind: kind);
  }

  /// 取消任务：`POST /api/task/{kind}/cancel?tid=`
  Future<void> cancelTask(String id, {String kind = 'offline_download'}) async {
    await _request('POST', '/api/task/$kind/cancel', query: {'tid': id});
  }

  /// 删除任务记录：`POST /api/task/{kind}/delete?tid=`
  ///
  /// 服务端只移除记录，不会删已经下好的文件。
  Future<void> deleteTask(String id, {String kind = 'offline_download'}) async {
    await _request('POST', '/api/task/$kind/delete', query: {'tid': id});
  }

  /// 重试失败任务：`POST /api/task/{kind}/retry?tid=`
  Future<void> retryTask(String id, {String kind = 'offline_download'}) async {
    _requireTaskRetry(kind);
    await _request('POST', '/api/task/$kind/retry', query: {'tid': id});
  }

  /// 由服务端选出该分类当前全部失败任务。成功响应不包含任务数量。
  Future<void> retryFailedTasks(String kind) async {
    _requireTaskRetry(kind);
    await _request('POST', '/api/task/$kind/retry_failed');
  }

  static bool supportsTaskRetry(String kind) =>
      taskKinds.contains(kind) && kind != 'seed_save';

  static void _requireTaskRetry(String kind) {
    if (!supportsTaskRetry(kind)) {
      throw AlistException('此任务类型不支持重试');
    }
  }

  /// 清空已结束任务：`POST /api/task/{kind}/clear_done`
  Future<void> clearDoneTasks({String kind = 'offline_download'}) async {
    await _request('POST', '/api/task/$kind/clear_done');
  }

  Future<Map<String, String>> cancelTasks(String kind, List<String> tids) =>
      _batchTaskAction(kind, 'cancel_some', tids);

  Future<Map<String, String>> deleteTasks(String kind, List<String> tids) =>
      _batchTaskAction(kind, 'delete_some', tids);

  Future<Map<String, String>> retryTasks(String kind, List<String> tids) async {
    if (tids.isNotEmpty) {
      _requireTaskRetry(kind);
    }
    return _batchTaskAction(kind, 'retry_some', tids);
  }

  /// 验证成功的批量请求仍可能包含按任务 ID 返回的错误。
  Future<Map<String, String>> _batchTaskAction(
    String kind,
    String action,
    List<String> tids,
  ) async {
    if (tids.isEmpty) {
      return const {};
    }
    final data = await _request('POST', '/api/task/$kind/$action', body: tids);
    if (data is! Map || data.values.any((value) => value is! String)) {
      throw AlistException('服务端返回的批量任务结果无效');
    }
    return {
      for (final id in tids)
        if (data[id] case final String error) id: error,
    };
  }

  /// 只清理成功记录：`POST /api/task/{kind}/clear_succeeded`。
  Future<void> clearSucceededTasks(String kind) async {
    await _request('POST', '/api/task/$kind/clear_succeeded');
  }


  /// 把 `FsFile.thumb` 转成可直接给 `Image.network` 的地址。
  ///
  /// OpenList 的 `thumb` 有三种形态：
  /// - 空：没有缩略图
  /// - 站内绝对路径（`/p/xxx`、`/api/...`）：需要拼上站点根，并带鉴权头
  /// - 第三方存储的完整 URL（含签名）：原样使用，不能再贴 token
  String? thumbnailUrlOf(String thumb) {
    final raw = thumb.trim();
    if (raw.isEmpty) {
      return null;
    }
    return resolveUrl(raw);
  }

  /// 取缩略图时应带的请求头。
  ///
  /// 站内接口走裸 token；第三方签名直链一律匿名，否则 S3 系会回
  /// `400 InvalidAuthType`。用 `Image.network(headers: ...)` 直接吃这份表。
  Map<String, String>? thumbnailHeadersOf(String thumb) {
    final url = thumbnailUrlOf(thumb);
    if (url == null) {
      return null;
    }
    final session = DownloadSession(url: url, fromRawUrl: true, provider: '');
    final auth = session.authorization(this);
    return auth == null ? null : {'Authorization': auth};
  }

  // ---------------------------------------------------------------------------
  // 分享 /api/share
  // ---------------------------------------------------------------------------
  //
  // 分享有两套方向：
  // - 管理方向（登录态）：/api/share/{list,get,create,update,delete,enable,disable}
  // - 访问方向（匿名）：/api/fs/list、/api/fs/get 传 `/sid/内层路径` 读，
  //   `/sd/:sid/*path?pwd=` 下载（`share_browse_page.dart` 手工拼 `@s`/`sd`）。

  /// 我的分享列表（管理员能看到全站）。
  Future<PagedResult<AlistSharing>> listSharings({
    int page = 1,
    int perPage = 0,
  }) async {
    final data = await _request(
      'GET',
      '/api/share/list',
      query: {'page': page, 'per_page': perPage},
    );
    return PagedResult.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
      AlistSharing.fromJson,
    );
  }

  /// 创建分享：`handles.UpdateSharingReq`（创建与更新共用同一结构）。
  ///
  /// [files] 是要分享的虚拟路径列表；[id] 留空由服务端生成。
  /// [expires] 为空表示永久有效。
  Future<AlistSharing> createSharing({
    required List<String> files,
    String? id,
    String? password,
    DateTime? expires,
    int maxAccessed = 0,
    String remark = '',
    String readme = '',
    String header = '',
  }) async {
    final data = await _request(
      'POST',
      '/api/share/create',
      body: {
        'files': files,
        if (id != null && id.isNotEmpty) 'id': id,
        if (password != null && password.isNotEmpty) 'pwd': password,
        'expires': expires?.toUtc().toIso8601String(),
        'max_accessed': maxAccessed,
        'remark': remark,
        'readme': readme,
        'header': header,
      },
    );
    return AlistSharing.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
    );
  }

  Future<AlistSharing> updateSharing({
    required String id,
    required List<String> files,
    String? password,
    DateTime? expires,
    int maxAccessed = 0,
    bool disabled = false,
    String remark = '',
    String readme = '',
    String header = '',
  }) async {
    final data = await _request(
      'POST',
      '/api/share/update',
      body: {
        'id': id,
        'files': files,
        'pwd': password ?? '',
        'expires': expires?.toUtc().toIso8601String(),
        'max_accessed': maxAccessed,
        'disabled': disabled,
        'remark': remark,
        'readme': readme,
        'header': header,
      },
    );
    return AlistSharing.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
    );
  }

  Future<void> deleteSharing(String id) async {
    await _request('POST', '/api/share/delete', query: {'id': id});
  }

  /// 启用/停用分享。
  ///
  /// 注意服务端这两个路由的语义是**反的**（`SetEnableSharing(false)`
  /// 挂到 `/disable` 上），客户端这里按直觉命名，内部已翻转。
  Future<void> setShareEnabled(String id, {required bool enabled}) async {
    await _request(
      'POST',
      enabled ? '/api/share/enable' : '/api/share/disable',
      query: {'id': id},
    );
  }

  /// 分享页的浏览器地址（站点根 + `/@s/{id}`，带密码时附 `?pwd=`）。
  ///
  /// OpenList 前端把 `/@s/:id` 当分享页路由；分享出去的链接就是这个形式。
  String sharingWebUrl({required String shareId, String? password}) {
    // 注意别把变量命名成 uri —— 会遮蔽类上的 uri() 方法
    final target = uri('/@s/$shareId');
    if (password == null || password.isEmpty) {
      return target.toString();
    }
    return target.replace(queryParameters: {'pwd': password}).toString();
  }

  /// 为文件取得可直接下载/播放的地址。
  ///
  /// 服务端 `FsGet` 一次给出 `raw_url` / `sign` / `size` / `hash_info`：
  /// 前者决定请求怎么发，后三者决定断点能否接上、落盘字节对不对。
  ///
  /// `sign_all` 默认为 true，`/d/` 与 `/p/` 的凭据是 query 里的 `sign`
  ///（`middlewares/down.go`），`Authorization` 与 `?token=` 都不参与鉴权；
  /// 落空的 raw_url 回退到 /d/ 时必须把 FsGetResp.sign 拼上，否则 401。
  Future<DownloadSession> downloadSession({
    required String path,
    String? password,
    CancelToken? cancelToken,
  }) async {
    final detail = await get(
      path: path, password: password, cancelToken: cancelToken,
    );
    final rawUrl = (detail['raw_url'] as String?)?.trim() ?? '';
    final sign = (detail['sign'] as String?)?.trim() ?? '';
    final rawSize = (detail['size'] as num?)?.toInt();
    final size = rawSize != null && rawSize >= 0 ? rawSize : null;
    final hashes = hashInfoFromDetail(detail);
    late final String url;
    if (rawUrl.isNotEmpty) {
      url = _signedSiteUrl(resolveUrl(rawUrl), sign);
    } else {
      // 逐段编码：整串 encode 会把分隔符变成 %2F，服务端 PathParse 解不开
      final encoded = encodeRemotePath(path.replaceAll(RegExp(r'^/+'), ''));
      final fallback = uri('/d/$encoded');
      url = _signedSiteUrl(fallback.toString(), sign);
    }
    return DownloadSession(
      url: url,
      fromRawUrl: rawUrl.isNotEmpty,
      provider: (detail['provider'] as String?)?.trim() ?? '',
      size: size ?? 0,
      sizeKnown: size != null,
      hashes: hashes,
      sign: sign,
    );
  }

  /// 站点自身的 /d/ /p/ 链缺 sign 时补上 FsGetResp.sign；
  /// 第三方直链自带签名，/api/ 走 header，都不能改。
  String _signedSiteUrl(String url, String sign) {
    if (sign.isEmpty) {
      return url;
    }
    final target = Uri.tryParse(url);
    final base = Uri.tryParse(baseUrl);
    if (target == null || base == null || target.host.isEmpty) {
      return url;
    }
    int port(Uri u) =>
        u.hasPort ? u.port : (u.scheme.toLowerCase() == 'http' ? 80 : 443);
    if (base.scheme.toLowerCase() != target.scheme.toLowerCase() ||
        base.host.toLowerCase() != target.host.toLowerCase() ||
        port(base) != port(target)) {
      return url;
    }
    if (target.queryParameters.containsKey('sign')) {
      return url;
    }
    // 子路径部署时真实下载路由在 /<prefix>/d/，先剥掉部署前缀再判首段
    final prefixLength =
        base.pathSegments.where((segment) => segment.isNotEmpty).length;
    final own = target.pathSegments
        .where((segment) => segment.isNotEmpty)
        .skip(prefixLength)
        .map((segment) => segment.toLowerCase())
        .toList();
    if (own.isEmpty || (own.first != 'd' && own.first != 'p')) {
      return url;
    }
    return target
        .replace(
          queryParameters: {...target.queryParameters, 'sign': sign},
        )
        .toString();
  }

  /// 把文件下载到本地路径（「用其它应用打开」用）。
  ///
  /// 只在 `/api/` 路由上贴 Authorization；`raw_url` 已自带签名，
  /// 第三方直链贴 OpenList 的 JWT 会被对象存储回 400 InvalidAuthType。
  Future<File> downloadToFile({
    required String path,
    required String targetPath,
    String? password,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
  }) async {
    final session = await downloadSession(
      path: path, password: password, cancelToken: cancelToken,
    );
    final auth = session.authorization(this);
    final target = File(targetPath);
    await target.parent.create(recursive: true);
    final staging = await target.parent.createTemp('.openlist-');
    try {
      final temp = File('${staging.path}${Platform.pathSeparator}file');
      final response = await newTransferDio().get<ResponseBody>(
        session.url,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          headers: {
            if (auth != null && auth.isNotEmpty) 'Authorization': auth,
            'Accept-Encoding': 'identity',
          },
        ),
      );
      await requireFullDownload(response);
      final int? expected;
      try {
        expected = fullDownloadSize(response, session);
      } on AlistException {
        await response.data!.stream.listen(null).cancel();
        rethrow;
      }
      var received = 0;
      final sink = temp.openWrite();
      try {
        await sink.addStream(response.data!.stream.map((chunk) {
          received += chunk.length;
          if (expected != null && received > expected) {
            throw AlistException('下载到的文件超过预期大小');
          }
          onReceiveProgress?.call(received, expected ?? -1);
          return chunk;
        }));
      } finally {
        await sink.close();
      }
      final length = await temp.length();
      if ((expected != null && length != expected) ||
          (length == 0 && expected == null && session.verifiableHash == null)) {
        throw AlistException('下载到的文件不完整');
      }
      final mismatch = await verifyHash(session, temp, cancelToken: cancelToken);
      if (mismatch != null) {
        throw AlistException('下载到的文件校验失败：$mismatch');
      }
      if (cancelToken?.isCancelled ?? false) {
        throw AlistException('已取消');
      }
      return await temp.rename(targetPath);
    } finally {
      try {
        await staging.delete(recursive: true);
      } on FileSystemException {
        // 清理失败不覆盖下载结果。
      }
    }
  }

  static Future<void> requireFullDownload(Response<ResponseBody> response) async {
    final status = response.statusCode ?? 0;
    if (status == 200 && response.data != null) {
      return;
    }
    await response.data?.stream.listen(null).cancel();
    throw AlistException('下载失败（HTTP $status）', statusCode: status);
  }

  /// 自动解压时 Content-Length 描述的是传输字节数。
  static int? downloadContentLength(Response<ResponseBody> response) {
    final encoding = response.headers.value('content-encoding')?.toLowerCase();
    if (encoding != null && encoding != 'identity') {
      return null;
    }
    final length = int.tryParse(response.headers.value('content-length') ?? '');
    return length != null && length >= 0 ? length : null;
  }

  static int? fullDownloadSize(
    Response<ResponseBody> response,
    DownloadSession session,
  ) {
    final declared = downloadContentLength(response);
    final expected = session.expectedSize;
    if (expected != null && declared != null && expected != declared) {
      throw AlistException('下载响应大小与文件元数据不一致');
    }
    return expected ?? declared;
  }

  /// 兼容旧调用：只要地址。
  Future<String> downloadUrl({required String path, String? password}) async {
    final session = await downloadSession(path: path, password: password);
    return session.url;
  }

  /// 播放器/内置下载器用的地址。
  ///
  /// 服务端 `middlewares.Auth` 只读 `Authorization` 头，`middlewares.Down`
  /// 只读 query 里的 `sign`；`?token=` 不被任何一条链路认可，
  /// 开启 `forward_direct_link_params` 时还会把凭据转注到第三方直链上。
  /// 因此直接返回 [downloadSession] 组装好的（已带签名的）地址。
  Future<String> playbackUrl({required String path, String? password}) async {
    final session = await downloadSession(path: path, password: password);
    return session.url;
  }

  /// 读取文件原始字节（PDF 预览等需要完整二进制）。
  ///
  /// 先取 `raw_url`（带签名，最可靠），再按二进制下载；
  /// 下载超过 [maxBytes] 时会终止响应流。
  Future<Uint8List> readBytes({
    required String path,
    String? password,
    int maxBytes = 64 * 1024 * 1024,
  }) async {
    final session = await downloadSession(path: path, password: password);
    final auth = session.authorization(this);
    final response = await newTransferDio().get<ResponseBody>(
      session.url,
      options: Options(
        responseType: ResponseType.stream,
        headers: {if (auth != null && auth.isNotEmpty) 'Authorization': auth},
      ),
    );
    await requireFullDownload(response);
    final int? expected;
    try {
      expected = fullDownloadSize(response, session);
      if (expected != null && expected > maxBytes) {
        throw AlistException('文件太大，应用内预览上限为 ${formatBytes(maxBytes)}');
      }
    } on AlistException {
      await response.data!.stream.listen(null).cancel();
      rethrow;
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.data!.stream) {
      if (chunk.length > maxBytes - builder.length) {
        throw AlistException('文件太大，应用内预览上限为 ${formatBytes(maxBytes)}');
      }
      if (expected != null && chunk.length > expected - builder.length) {
        throw AlistException('预览文件超过预期大小');
      }
      builder.add(chunk);
    }
    if (expected != null && builder.length != expected) {
      throw AlistException('预览文件不完整');
    }
    return builder.takeBytes();
  }

  Future<String> readText({
    required String path,
    String? password,
    int maxBytes = 512 * 1024,
  }) async {
    final bytes = await readBytes(
      path: path,
      password: password,
      maxBytes: maxBytes,
    );
    // 编码未知时按 UTF-8 宽松解码，坏字节用替换字符，不让预览直接失败
    var text = utf8.decode(bytes, allowMalformed: true);
    if (text.length > maxBytes) {
      text = '${text.substring(0, maxBytes)}\n\n…（内容过长，已截断）';
    }
    return text;
  }

  void close() {
    _dio.close(force: true);
  }
}

class LoginResult {
  const LoginResult({required this.token, this.deviceKey});

  final String token;
  final String? deviceKey;

  bool get isSuccess => token.isNotEmpty;
}

/// `handles.FsListResp`
class FsListResult {
  const FsListResult({
    required this.content,
    required this.total,
    this.hasReportedTotal = true,
    required this.readme,
    required this.header,
    required this.write,
    required this.provider,
  });

  final List<FsFile> content;
  final int total;
  final bool hasReportedTotal;
  final String readme;
  final String header;

  /// 当前用户在该目录是否有写权限 —— 决定是否显示上传/新建按钮。
  final bool write;
  final String provider;

  factory FsListResult.fromJson(
    Map<String, dynamic> json, {
    String parent = '',
  }) {
    final raw = json['content'];
    final content = raw is List
        ? raw
              .whereType<Map>()
              .map(
                (e) =>
                    FsFile.fromJson(e.cast<String, dynamic>(), parent: parent),
              )
              .toList(growable: false)
        : <FsFile>[];
    final rawTotal = json['total'];
    final reportedTotal = switch (rawTotal) {
      num value when value.isFinite => value.toInt(),
      String value => int.tryParse(value.trim()),
      _ => null,
    };
    return FsListResult(
      content: content,
      total: reportedTotal ?? content.length,
      hasReportedTotal: reportedTotal != null &&
          (reportedTotal > 0 || (reportedTotal == 0 && content.isEmpty)),
      readme: json['readme'] as String? ?? '',
      header: json['header'] as String? ?? '',
      write: json['write'] as bool? ?? false,
      provider: json['provider'] as String? ?? '',
    );
  }

  static const empty = FsListResult(
    content: [],
    total: 0,
    readme: '',
    header: '',
    write: false,
    provider: '',
  );
}

/// OpenList 文件对象：`handles.ObjLabelResp`
class FsFile {
  const FsFile({
    required this.name,
    required this.path,
    required this.size,
    required this.isDir,
    required this.modified,
    required this.type,
    required this.thumb,
  });

  factory FsFile.fromJson(Map<String, dynamic> json, {String parent = ''}) {
    final name = json['name'] as String? ?? '';
    // 关键：OpenList 的 `path` 是「存储驱动内部路径」（如 /手机视频），
    // 用户在网盘里看到的完整路径在 `virtual_path`（如 /某某/手机视频）。
    // 优先用 virtual_path；没有时用列表所在的父目录 + name 拼出来。
    final virtualPath = (json['virtual_path'] as String?)?.trim() ?? '';
    final jsonParent = (json['parent'] as String?)?.trim() ?? '';
    final dir = parent.isNotEmpty
        ? parent
        : (jsonParent.isNotEmpty ? jsonParent : '');
    final path = virtualPath.isNotEmpty ? virtualPath : _joinPath(dir, name);
    return FsFile(
      name: name,
      path: path,
      size: (json['size'] as num?)?.toInt() ?? 0,
      isDir: json['is_dir'] as bool? ?? false,
      modified: _parseTime(json['modified']),
      type: (json['type'] as num?)?.toInt() ?? 0,
      thumb: json['thumb'] as String? ?? '',
    );
  }

  /// 把 [name] 拼到 [directory] 末尾，统一成 `/a/b` 形态。
  static String _joinPath(String directory, String name) {
    if (name.isEmpty) {
      return directory.isEmpty ? '/' : directory;
    }
    if (directory.isEmpty || directory == '/') {
      return '/$name';
    }
    final base = directory.endsWith('/')
        ? directory.substring(0, directory.length - 1)
        : directory;
    return '$base/$name';
  }

  final String name;
  final String path;
  final int size;
  final bool isDir;
  final DateTime? modified;

  /// OpenList 文件类型位：
  /// 0 未知 / 1 文件夹 / 2 视频 / 3 音频 / 4 文本 / 5 图片 / 6 未知
  final int type;

  /// 服务端缩略图地址，可能为空。
  final String thumb;

  bool get isVideo => type == 2;
  bool get isAudio => type == 3;
  bool get isText => type == 4;
  bool get isImage => type == 5;

  /// 文件名的小写扩展名（不含点）。
  String get extension {
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) {
      return '';
    }
    return name.substring(dot + 1).toLowerCase();
  }

  static DateTime? _parseTime(Object? value) {
    if (value is! String || value.isEmpty) {
      return null;
    }
    return DateTime.tryParse(value)?.toLocal();
  }
}

/// 把字节数格式化成 `1.2 GB` 这样的可读形式。
String formatBytes(int bytes, {int decimals = 1}) {
  if (bytes <= 0) {
    return '0 B';
  }
  const units = ['B', 'KB', 'MB', 'GB', 'TB', 'PB'];
  final exponent = math.min(
    (math.log(bytes) / math.log(1024)).floor(),
    units.length - 1,
  );
  final value = bytes / math.pow(1024, exponent);
  final digits = exponent == 0 ? 0 : decimals;
  return '${value.toStringAsFixed(digits)} ${units[exponent]}';
}

/// 把相对时间格式化成“3 分钟前”“昨天”这类文案。
String formatRelativeTime(DateTime? time) {
  if (time == null) {
    return '';
  }
  final now = DateTime.now();
  final diff = now.difference(time);
  if (diff.inSeconds < 60) {
    return '刚刚';
  }
  if (diff.inMinutes < 60) {
    return '${diff.inMinutes} 分钟前';
  }
  if (diff.inHours < 24) {
    return '${diff.inHours} 小时前';
  }
  if (diff.inDays < 30) {
    return '${diff.inDays} 天前';
  }
  return '${time.year}-${_two(time.month)}-${_two(time.day)}';
}

String _two(int value) => value.toString().padLeft(2, '0');

/// `sha256(明文)` 的十六进制小写串。
String sha256HexOfString(String input) =>
    sha256.convert(utf8.encode(input)).toString();

/// OpenList 服务端的固定盐：`internal/model/user.go` 的 `StaticHashSalt`。
const alistStaticHashSalt = 'https://github.com/alist-org/alist';

/// 复刻服务端的 `model.StaticHash`：
/// `hex(sha256("$password-$StaticHashSalt"))`
///
/// `/api/auth/login/hash` 期望的就是这个值，不是裸 sha256。
/// 明文密码因此不会离开设备，服务端也只能拿到这个加盐摘要。
String alistStaticHash(String password) =>
    sha256HexOfString('$password-$alistStaticHashSalt');

/// 把 JSON 安全地转成 `Map<String, dynamic>`。
Map<String, dynamic> asJsonMap(Object? value) =>
    value is Map ? value.cast<String, dynamic>() : <String, dynamic>{};

/// 便于日志：截断超长字符串。
String truncate(String value, [int max = 200]) =>
    value.length <= max ? value : '${value.substring(0, max)}…';

/// 供调试：把任意对象转成一行 JSON。
String jsonLine(Object? value) {
  try {
    return jsonEncode(value);
  } on Object {
    return '$value';
  }
}

/// 服务端 `SessionSnapshot.Received` 是 `[起, 止]` 闭区间数组。
/// 大文件的 completed 快照会给 `[[0, total-1]]`，展开成 Set 是 O(片数) 的
/// 内存与 CPU 浪费，所以这里原样保留区间，用二分判断某片是否已收。
typedef ChunkRange = ({int from, int to});

/// 分片会话快照：`multipart.SessionSnapshot`。
class MultipartSession {
  const MultipartSession({
    required this.id,
    required this.state,
    required this.attempt,
    required this.path,
    required this.size,
    required this.chunkSize,
    required this.totalChunks,
    required this.receivedRanges,
    required this.receivedBytes,
    required this.frontier,
    required this.storageProgress,
    required this.error,
    this.resumed = false,
  });

  factory MultipartSession.fromJson(
    Map<String, dynamic> json, {
    bool resumed = false,
  }) {
    final rawReceived = json['received'];
    final ranges = <ChunkRange>[];
    if (rawReceived is List) {
      for (final range in rawReceived) {
        if (range is List && range.length >= 2) {
          final from = (range[0] as num?)?.toInt() ?? 0;
          final to = (range[1] as num?)?.toInt() ?? from;
          if (from >= 0 && to >= from) {
            ranges.add((from: from, to: to));
          }
        }
      }
    }
    ranges.sort((a, b) => a.from.compareTo(b.from));
    return MultipartSession(
      id: '${json['upload_id'] ?? ''}',
      state: '${json['state'] ?? ''}',
      attempt: (json['attempt'] as num?)?.toInt() ?? 0,
      path: '${json['path'] ?? ''}',
      size: (json['size'] as num?)?.toInt() ?? 0,
      chunkSize: (json['chunk_size'] as num?)?.toInt() ?? 0,
      totalChunks: (json['total_chunks'] as num?)?.toInt() ?? 0,
      receivedRanges: List<ChunkRange>.unmodifiable(ranges),
      receivedBytes: (json['received_bytes'] as num?)?.toInt() ?? 0,
      frontier: (json['frontier'] as num?)?.toInt() ?? 0,
      storageProgress: (json['storage_progress'] as num?)?.toDouble() ?? 0,
      error: '${json['error'] ?? ''}',
      resumed: resumed,
    );
  }

  static MultipartSession get empty => const MultipartSession(
    id: '',
    state: '',
    attempt: 0,
    path: '',
    size: 0,
    chunkSize: 0,
    totalChunks: 0,
    receivedRanges: <ChunkRange>[],
    receivedBytes: 0,
    frontier: 0,
    storageProgress: 0,
    error: '',
  );

  final String id;

  /// `receiving` / `completed` / `failed_retriable` /
  /// `failed_permanent` / `aborted`
  final String state;
  final int attempt;
  final String path;
  final int size;
  final int chunkSize;
  final int totalChunks;

  /// 已收到分片的闭区间（升序）。
  final List<ChunkRange> receivedRanges;
  final int receivedBytes;

  /// 连续接收到的前缀位置，用于展示。
  final int frontier;

  /// 驱动侧的写入进度（0~100），传输全部到齐后才开始动。
  final double storageProgress;
  final String error;

  /// init 响应顶层的 `resumed`：服务端确认这是同一个文件内容的续传。
  final bool resumed;

  /// 兼容旧读法：需要完整索引集合时才展开。
  Set<int> get received => <int>{
    for (final range in receivedRanges)
      for (var i = range.from; i <= range.to; i++) i,
  };

  bool hasChunk(int index) {
    var low = 0;
    var high = receivedRanges.length - 1;
    while (low <= high) {
      final mid = low + (high - low) ~/ 2;
      final range = receivedRanges[mid];
      if (index < range.from) {
        high = mid - 1;
      } else if (index > range.to) {
        low = mid + 1;
      } else {
        return true;
      }
    }
    return false;
  }

  /// 末片按实际余量计（window.go 的 ChunkLen），一律记满 chunkSize 会让进度虚高。
  int chunkLen(int index) {
    if (chunkSize <= 0 || index < 0 || index >= totalChunks) {
      return 0;
    }
    final end = (index + 1) * chunkSize;
    return end > size && size > 0 ? size - index * chunkSize : chunkSize;
  }

  bool get isCompleted => state == 'completed';
  bool get isAborted => state == 'aborted';
  bool get isFailedPermanent => state == 'failed_permanent';

  /// 传输阶段的完成比例 0~1（按已收字节算）。
  double get transferProgress =>
      size <= 0 ? 0 : (receivedBytes / size).clamp(0.0, 1.0);

  /// 还有哪些分片没传（按索引升序）。
  List<int> get missingChunks => [
    for (var i = 0; i < totalChunks; i++)
      if (!hasChunk(i)) i,
  ];
}

/// 一片的上传结果。`errorCode` 非 0 表示要重试这一片。
class MultipartChunkResult {
  const MultipartChunkResult({
    required this.session,
    this.errorCode = 0,
    this.error = '',
  });

  final MultipartSession session;

  /// -1 = 无 HTTP 响应（断网/超时/取消）；429 窗口满；409 同片在途。
  final int errorCode;
  final String error;

  /// 只有「拿到成功响应且没有错误信息」才算确认，避免把静默异常当成功。
  bool get ok => errorCode == 0 && error.isEmpty;

  /// 429/409 是流控；-1/408/5xx 是暂时性故障，都值得退避重发。
  bool get isRetriable =>
      errorCode == -1 ||
      errorCode == 408 ||
      errorCode == 409 ||
      errorCode == 429 ||
      errorCode >= 500;
}

/// 一条分享：`model.Sharing` + `handles.SharingResp` 包裹的 `creator`。
class AlistSharing {
  const AlistSharing({
    required this.id,
    required this.files,
    required this.expires,
    required this.password,
    required this.accessed,
    required this.maxAccessed,
    required this.disabled,
    required this.remark,
    required this.readme,
    required this.header,
    required this.creator,
    required this.creatorRole,
  });

  factory AlistSharing.fromJson(Map<String, dynamic> json) {
    final rawFiles = json['files'];
    return AlistSharing(
      id: '${json['id'] ?? ''}',
      files: rawFiles is List
          ? [for (final item in rawFiles) '$item']
          : const <String>[],
      expires: AlistTask._parseTaskTime(json['expires']),
      password: '${json['pwd'] ?? ''}',
      accessed: (json['accessed'] as num?)?.toInt() ?? 0,
      maxAccessed: (json['max_accessed'] as num?)?.toInt() ?? 0,
      disabled: json['disabled'] as bool? ?? false,
      remark: '${json['remark'] ?? ''}',
      readme: '${json['readme'] ?? ''}',
      header: '${json['header'] ?? ''}',
      creator: '${json['creator'] ?? ''}',
      creatorRole: (json['creator_role'] as num?)?.toInt() ?? 0,
    );
  }

  final String id;
  final List<String> files;

  /// null 表示永久有效。
  final DateTime? expires;

  /// 提取码；空串表示不需要。
  final String password;
  final int accessed;

  /// 0 表示不限次数。
  final int maxAccessed;
  final bool disabled;
  final String remark;
  final String readme;
  final String header;
  final String creator;
  final int creatorRole;

  /// 是否已过期。
  bool get isExpired {
    final expires = this.expires;
    return expires != null && expires.isBefore(DateTime.now());
  }

  /// 是否还在生效（未停用、未过期、未用尽次数）。
  bool get isUsable {
    if (disabled || isExpired || files.isEmpty) {
      return false;
    }
    return maxAccessed <= 0 || accessed < maxAccessed;
  }

  /// 生效状态的短标签，用于列表右侧。
  String get stateLabel {
    if (disabled) {
      return '已停用';
    }
    if (isExpired) {
      return '已过期';
    }
    if (maxAccessed > 0 && accessed >= maxAccessed) {
      return '次数用尽';
    }
    return '分享中';
  }

  /// 到期时间的可读文案。
  String get expiresLabel {
    final expires = this.expires;
    if (expires == null) {
      return '永久有效';
    }
    final diff = expires.difference(DateTime.now());
    if (diff.isNegative) {
      return '已于 ${_two(expires.month)}-${_two(expires.day)} 过期';
    }
    if (diff.inDays >= 1) {
      return '${diff.inDays} 天后到期';
    }
    if (diff.inHours >= 1) {
      return '${diff.inHours} 小时后到期';
    }
    return '${diff.inMinutes} 分钟后到期';
  }

  /// 分享内容的标题：单文件用文件名，多文件用「N 个文件」。
  String get title {
    if (files.isEmpty) {
      return '（空分享）';
    }
    if (files.length == 1) {
      final parts = files.first.split('/').where((s) => s.isNotEmpty);
      return parts.isEmpty ? files.first : parts.last;
    }
    return '${files.length} 个文件';
  }
}

/// 移动 / 复制的返回：可能是「已即时完成」，也可能是一批后台任务。
class MoveCopyResult {
  const MoveCopyResult({required this.message, required this.tasks});

  /// 服务端原文，例如 `Successfully created 3 move task(s)`。
  final String message;

  /// 需要后台执行的任务；为空说明是同步做完的。
  final List<AlistTask> tasks;

  bool get isAsync => tasks.isNotEmpty;
}

/// 服务端后台任务：`handles.TaskInfo`（来自 `internal/task`）。
///
/// 由 `getTaskInfo()` 序列化，字段固定为
/// `id / name / creator / creator_role / state / status /
///  progress / start_time / end_time / total_bytes / error`。
class AlistTask {
  const AlistTask({
    required this.id,
    required this.name,
    required this.state,
    this.stateCode,
    required this.status,
    required this.progress,
    this.hasProgress = true,
    this.reportedProgress,
    required this.error,
    required this.startTime,
    required this.endTime,
    required this.creator,
    required this.creatorRole,
    this.hasCreatorRole = true,
    required this.kind,
    required this.totalBytes,
    this.hasTotalBytes = true,
  });

  factory AlistTask.fromJson(Map<String, dynamic> json, {String kind = ''}) {
    final stateCode = json['state'] is num ? (json['state'] as num).toInt() : null;
    final progress = json['progress'] is num
        ? (json['progress'] as num).toDouble()
        : null;
    final role = json['creator_role'] is num ? (json['creator_role'] as num).toInt() : null;
    final bytes = json['total_bytes'] is num ? (json['total_bytes'] as num).toInt() : null;
    return AlistTask(
      id: '${json['id'] ?? ''}',
      name: '${json['name'] ?? ''}',
      state: TaskState.fromCode(stateCode ?? -1),
      stateCode: stateCode,
      status: '${json['status'] ?? ''}',
      // 服务端把 NaN 归一成 100，这里再兜一次 0~100
      progress: (progress ?? 0.0).clamp(0.0, 100.0),
      hasProgress: progress != null,
      reportedProgress: progress,
      error: '${json['error'] ?? ''}',
      startTime: _parseTaskTime(json['start_time']),
      endTime: _parseTaskTime(json['end_time']),
      creator: '${json['creator'] ?? ''}',
      creatorRole: role ?? -1,
      hasCreatorRole: role != null,
      kind: kind,
      totalBytes: bytes ?? 0,
      hasTotalBytes: bytes != null,
    );
  }

  final String id;
  final String name;
  final TaskState state;
  final int? stateCode;

  /// 服务端给的人类可读进度描述（例如 `1.2MB/3.4MB`），可能为空。
  final String status;
  final double progress;
  final bool hasProgress;
  final double? reportedProgress;
  final String error;
  final DateTime? startTime;
  final DateTime? endTime;
  final String creator;
  final int creatorRole;
  final bool hasCreatorRole;

  /// 任务来源分类：`upload` / `copy` / `move` / `offline_download` /
  /// `offline_download_transfer` / `decompress` / `decompress_upload` /
  /// `seed_generate` / `seed_save`。
  ///
  /// 取消、删除、重试都要带回这个分类，因为服务端的路由是按分类分开的。
  final String kind;
  final int totalBytes;
  final bool hasTotalBytes;

  bool get isRunning => !isFinished && state != TaskState.unknown;

  bool get isFinished => state.isTerminal;
  bool get isDone => state == TaskState.succeeded;
  bool get isFailed => state == TaskState.failed;

  bool get canCancel =>
      isRunning && state != TaskState.canceling && state != TaskState.failing;

  /// OpenList 给种子保存管理器关闭了 retry 和 retry_some。
  bool get canRetry => isFailed && AlistClient.supportsTaskRetry(kind);

  String get typeLabel => labelForKind(kind);

  static String labelForKind(String kind) => switch (kind) {
    'upload' => '上传',
    'copy' => '复制',
    'move' => '移动',
    'offline_download' => '离线下载',
    'offline_download_transfer' => '离线转存',
    'decompress' => '解压',
    'decompress_upload' => '解压上传',
    'seed_generate' => '生成种子',
    'seed_save' => '种子保存',
    _ => '任务',
  };

  /// 耗时文案。
  String get elapsedLabel {
    final start = startTime;
    if (start == null) {
      return '';
    }
    final end = endTime ?? (isRunning ? DateTime.now() : null);
    if (end == null) {
      return '';
    }
    final seconds = end.difference(start).inSeconds;
    if (seconds < 0) {
      return '';
    }
    if (seconds < 60) {
      return '$seconds 秒';
    }
    if (seconds < 3600) {
      return '${seconds ~/ 60} 分 ${seconds % 60} 秒';
    }
    return '${seconds ~/ 3600} 时 ${(seconds % 3600) ~/ 60} 分';
  }

  static DateTime? _parseTaskTime(Object? value) {
    if (value is! String || value.trim().isEmpty) {
      return null;
    }
    final parsed = DateTime.tryParse(value);
    return parsed == null || parsed.year <= 1 ? null : parsed.toLocal();
  }
}

/// 任务状态，严格对应 `github.com/OpenListTeam/tache` 的 `State`。
///
/// **从 0 开始**：`StatePending = iota` 就是 0，早先把 0 当「未知」
/// 会让整个状态表偏移一位，取消中显示成等待中、成功显示成进行中。
enum TaskState {
  pending('等待中'),
  running('进行中'),
  succeeded('已完成'),
  canceling('取消中'),
  canceled('已取消'),
  errored('出错待重试'),
  failing('正在失败'),
  failed('已失败'),
  waitingRetry('等待重试'),
  beforeRetry('准备重试'),
  unknown('未知');

  const TaskState(this.label);

  final String label;

  static TaskState fromCode(int code) => switch (code) {
    0 => TaskState.pending,
    1 => TaskState.running,
    2 => TaskState.succeeded,
    3 => TaskState.canceling,
    4 => TaskState.canceled,
    5 => TaskState.errored,
    6 => TaskState.failing,
    7 => TaskState.failed,
    8 => TaskState.waitingRetry,
    9 => TaskState.beforeRetry,
    _ => TaskState.unknown,
  };

  /// 不会再变化的状态。
  bool get isTerminal => switch (this) {
    TaskState.succeeded || TaskState.canceled || TaskState.failed => true,
    _ => false,
  };
}
