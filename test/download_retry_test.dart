import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';

/// 模拟“raw_url 指向对象存储签名直链”的服务端：
/// 只要带了 Authorization 就回 400 InvalidAuthType。
Future<HttpServer> startFake() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    final res = req.response;
    if (req.uri.path == '/api/fs/get' ||
        req.uri.path == '/openlist/api/fs/get') {
      final body = await utf8.decodeStream(req);
      // 只有 movie.mkv 走对象存储签名直链，其余走 OpenList 自己的 /d/ 路由
      final isSigned = body.contains('movie.mkv');
      res.headers.contentType = ContentType.json;
      final port = server.port;
      res.write(
        jsonEncode({
          'code': 200,
          'message': 'success',
          'data': {
            'name': 'movie.mkv',
            'size': 4,
            'is_dir': false,
            'provider': isSigned ? 'AliyundriveOpen' : 'local',
            'sign': 'srv-sign',
            'raw_url': isSigned
                ? 'http://127.0.0.1:$port/signed/movie.mkv?sign=abc'
                : '',
          },
        }),
      );
      await res.close();
      return;
    }
    if (req.uri.path.startsWith('/d/')) {
      res.headers.contentType = ContentType.binary;
      res.add(utf8.encode('DATA'));
      await res.close();
      return;
    }
    if (req.uri.path.startsWith('/signed/')) {
      if (req.headers.value('authorization') != null) {
        res.statusCode = HttpStatus.badRequest;
        res.headers.contentType = ContentType.parse('application/xml');
        res.write(
          '<?xml version="1.0" encoding="UTF-8"?><Error>'
          '<Code>InvalidAuthType</Code>'
          '<Message>Unsupported Authorization Type</Message></Error>',
        );
        await res.close();
        return;
      }
      res.headers.contentType = ContentType.binary;
      res.add(utf8.encode('DATA'));
      await res.close();
      return;
    }
    res.statusCode = 404;
    await res.close();
  });
  return server;
}

void main() {
  test('签名直链：不带 Authorization 可直接取到内容', () async {
    final server = await startFake();
    addTearDown(() => server.close(force: true));
    final client = AlistClient(baseUrl: 'http://127.0.0.1:${server.port}')
      ..token = 'rawtoken';
    final session = await client.downloadSession(path: '/movie.mkv');
    expect(session.authorization(client), isNull);

    final dio = Dio(BaseOptions(validateStatus: (_) => true));
    final ok = await dio.get<dynamic>(session.url);
    expect(ok.statusCode, 200);
  });

  test('复现旧行为：贴裸 token 到签名直链 → 400 InvalidAuthType', () async {
    final server = await startFake();
    addTearDown(() => server.close(force: true));
    final client = AlistClient(baseUrl: 'http://127.0.0.1:${server.port}')
      ..token = 'rawtoken';
    final session = await client.downloadSession(path: '/movie.mkv');

    final dio = Dio(BaseOptions(validateStatus: (_) => true));
    final bad = await dio.get<dynamic>(
      session.url,
      options: Options(headers: {'Authorization': 'rawtoken'}),
    );
    expect(bad.statusCode, 400);
    expect('${bad.data}'.contains('InvalidAuthType'), isTrue);
  });

  test('playbackUrl：签名直链原样返回，/d/ 回退拼 ?sign= 而非 ?token=', () async {
    final server = await startFake();
    addTearDown(() => server.close(force: true));
    final client = AlistClient(baseUrl: 'http://127.0.0.1:${server.port}')
      ..token = 'rawtoken';

    final signed = await client.playbackUrl(path: '/movie.mkv');
    expect(signed.contains('token='), isFalse);

    final proxied = await client.playbackUrl(path: '/another.mkv');
    expect(proxied, contains('/d/another.mkv'));
    expect(proxied, contains('sign=srv-sign'));
    expect(proxied.contains('token='), isFalse);
  });

  test('子路径部署：/d/ 回退仍按部署前缀拼 ?sign=', () async {
    final server = await startFake();
    addTearDown(() => server.close(force: true));
    final client = AlistClient(baseUrl: 'http://127.0.0.1:${server.port}/openlist')
      ..token = 'rawtoken';

    final url = await client.playbackUrl(path: '/another.mkv');
    expect(url, contains('/openlist/d/another.mkv'));
    expect(url, contains('sign=srv-sign'));
    expect(url.contains('token='), isFalse);
  });
}
