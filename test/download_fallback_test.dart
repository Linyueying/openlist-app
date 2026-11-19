import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

/// 复刻 _runDownload 的取数策略：先按 session 给的头请求，
/// 遇到 400/401 且响应体抱怨 Authorization 时去掉头重试。
Future<(int, String)> fetchWithFallback(String url, String? auth) async {
  final dio = Dio(
    BaseOptions(
      followRedirects: true,
      maxRedirects: 5,
      validateStatus: (_) => true,
    ),
  );

  Future<Response<dynamic>> go(String? authorization) => dio.get<dynamic>(
    url,
    options: Options(
      headers: {if (authorization != null) 'Authorization': authorization},
    ),
  );

  var response = await go(auth);
  var status = response.statusCode ?? 0;
  if ((status == 400 || status == 401) && auth != null) {
    final body = '${response.data}';
    final complaint =
        body.contains('InvalidAuthType') ||
        body.toLowerCase().contains('unsupported authorization type') ||
        body.toLowerCase().contains('authorization');
    if (complaint) {
      response = await go(null);
      status = response.statusCode ?? 0;
    }
  }
  return (status, '${response.data}');
}

void main() {
  test('贴了裸 token → 400，自动去头重试后拿回内容', () async {
    var hits = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final auth = req.headers.value('authorization');
      hits.add(auth);
      if (auth != null) {
        req.response.statusCode = 400;
        req.response.headers.contentType = ContentType.parse('application/xml');
        req.response.write(
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<Error><Code>InvalidAuthType</Code>'
          '<Message>Unsupported Authorization Type</Message></Error>',
        );
      } else {
        req.response.headers.contentType = ContentType.binary;
        req.response.add(utf8.encode('PAYLOAD'));
      }
      await req.response.close();
    });
    addTearDown(() => server.close(force: true));

    final url = 'http://127.0.0.1:${server.port}/signed/a.mkv?sign=x';
    final (status, body) = await fetchWithFallback(url, 'rawtoken');
    expect(status, 200);
    expect(body, 'PAYLOAD');
    expect(hits, ['rawtoken', null]);
  });

  test('本来就是匿名请求时不会白跑一次重试', () async {
    var count = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      count++;
      req.response.headers.contentType = ContentType.binary;
      req.response.add(utf8.encode('PAYLOAD'));
      await req.response.close();
    });
    addTearDown(() => server.close(force: true));

    final url = 'http://127.0.0.1:${server.port}/signed/a.mkv';
    final (status, _) = await fetchWithFallback(url, null);
    expect(status, 200);
    expect(count, 1);
  });
}
