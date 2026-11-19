import 'package:dio/dio.dart';

import 'network_info.dart';

/// 免流状态（只作提示，不代表运营商账单）。
enum FreeDataState {
  /// WiFi，不涉及免流。
  wifi,

  /// 移动蜂窝 + 落点在移动云盘免流域名 → 可能免流。
  mobileFree,

  /// 移动蜂窝，但落点不是免流域名（走自建服务器/其它 CDN）→ 通用流量。
  mobileGeneral,

  /// 判定不出来（探针失败、非移动卡、无网络）。
  unknown,
}

/// 一次免流探针的完整结果：状态 + 判定所用的具体信息。
///
/// 界面除了显示「移动免流 / 通用流量」，还要能回答「为什么」和「连到了哪」，
/// 所以把落点 host、运营商、网络类型一起带出去，避免胶囊再单独探一次。
class FreeDataReport {
  const FreeDataReport({
    required this.state,
    this.host = '',
    this.link = '',
    this.carrier = '',
    this.onMobile = false,
    this.onWifi = false,
  });

  final FreeDataState state;

  /// 302 落点 host（如 `ykj-eos-dg5-01.eos-dongguan-6.cmecloud.cn`）；
  /// 没探到 / 没跳转时为空。
  final String host;

  /// 302 落点的完整地址（含 path / 查询串）；没探到时为空。
  final String link;

  /// 运营商名，例如「中国移动」。
  final String carrier;

  final bool onMobile;
  final bool onWifi;

  static const unknown = FreeDataReport(state: FreeDataState.unknown);
}

/// 免流判定。
///
/// 依据：中国移动云盘的 302 会跳到移动云 EOS 对象存储的预签名直链，
/// 例如 `https://ykj-eos-dg5-01.eos-dongguan-6.cmecloud.cn/...X-Amz-Signature=...`。
/// 手机直连这个 `*.cmecloud.cn` 域名时走移动免流定向流量。
/// 所以判定就是「302 落点域名 ∈ 免流后缀」× 「移动蜂窝」。
///
/// 注意：这只能说明「落点是移动云域名」，不能证明「计费一定免」，
/// 最终以运营商账单为准；但这是能拿到的最强信号。
class FreeData {
  FreeData._();

  /// 免流域名后缀（小写）。按「根域或子域」匹配。
  ///
  /// - `cmecloud.cn`：移动云 EOS 对象存储，1080p 这类大文件 302 后落到这里。
  /// - `139.com`：移动云盘 web/CDN 的常见域名。
  static const List<String> whitelistSuffixes = <String>[
    'cmecloud.cn',
    '139.com',
  ];

  /// host 是否属于免流域名。`evilcmecloud.cn` 不会被误判。
  static bool matchesWhitelist(String host) {
    final normalized = host.toLowerCase().trim();
    if (normalized.isEmpty) {
      return false;
    }
    for (final suffix in whitelistSuffixes) {
      if (normalized == suffix || normalized.endsWith('.$suffix')) {
        return true;
      }
    }
    return false;
  }

  /// 跟随一次 302，拿到落点 Uri（不下载正文，几乎不耗流量）。
  ///
  /// 不用 HEAD：移动云的预签名直链是按 GET 方法签的，HEAD 会 403。
  /// 这里用 `followRedirects: false` 只读 `Location`，连预签名直链都不真正请求，
  /// 最省流量也最安全；若服务端不跳转（返回 2xx，说明是代理直出），
  /// 落点就是它自己的地址。
  static Future<Uri?> resolveFinalUri(String url, {Dio? dio}) async {
    if (url.isEmpty) {
      return null;
    }
    final client = dio ?? Dio();
    Response<dynamic>? response;
    try {
      response = await client.get<dynamic>(
        url,
        options: Options(
          followRedirects: false,
          responseType: ResponseType.stream,
          validateStatus: (_) => true,
          headers: const <String, dynamic>{'Range': 'bytes=0-0'},
        ),
      );
      final status = response.statusCode ?? 0;
      if (status >= 300 && status < 400) {
        final location =
            response.headers.value('location') ??
            response.headers.value('Location') ??
            '';
        final uri = Uri.tryParse(location);
        return (uri != null && uri.host.isNotEmpty) ? uri : null;
      }
      if (status >= 200 && status < 300) {
        // 没跳转：要么本来就是直链，要么是代理直出，按 server 地址算
        return response.realUri;
      }
      return null;
    } on Object {
      return null;
    } finally {
      // 立刻断开，避免把大文件正文拖下来
      final data = response?.data;
      if (data is ResponseBody) {
        try {
          final sub = data.stream.listen((_) {}, onError: (_) {});
          await sub.cancel();
        } on Object {
          // 忽略
        }
      }
    }
  }

  /// 只要落点 host 时用这个（内部即 [resolveFinalUri]）。
  static Future<String> resolveFinalHost(String url, {Dio? dio}) async =>
      (await resolveFinalUri(url, dio: dio))?.host ?? '';

  /// 综合判定：网络类型 + 运营商 + 302 落点，并把判定依据一并带出。
  static Future<FreeDataReport> diagnose(String url, {Dio? dio}) async {
    final net = await NetworkInfo.current();
    if (!net.onMobile) {
      return FreeDataReport(
        state: net.onWifi ? FreeDataState.wifi : FreeDataState.unknown,
        carrier: net.carrier,
        onWifi: net.onWifi,
      );
    }
    if (!net.isChinaMobile) {
      return FreeDataReport(
        state: FreeDataState.mobileGeneral,
        carrier: net.carrier,
        onMobile: true,
      );
    }
    final target = await resolveFinalUri(url, dio: dio);
    final host = target?.host ?? '';
    if (host.isEmpty) {
      return FreeDataReport(
        state: FreeDataState.unknown,
        carrier: net.carrier,
        onMobile: true,
      );
    }
    return FreeDataReport(
      state: matchesWhitelist(host)
          ? FreeDataState.mobileFree
          : FreeDataState.mobileGeneral,
      host: host,
      link: target?.toString() ?? '',
      carrier: net.carrier,
      onMobile: true,
    );
  }

  /// 只要状态时用这个（内部即 [diagnose]）。
  static Future<FreeDataState> detect(String url, {Dio? dio}) async =>
      (await diagnose(url, dio: dio)).state;

  /// 传输任务用：直接按「落点 host + 当前是否移动蜂窝」判定。
  ///
  /// 传输是通过 Dio `download` 真正跑的，`response.realUri` 已经是跟随 302 后的
  /// 最终地址，不需要再探针。
  static Future<bool> isZeroRatedHost(String host) async {
    if (!matchesWhitelist(host)) {
      return false;
    }
    final net = await NetworkInfo.current();
    return net.onMobile && net.isChinaMobile;
  }
}
