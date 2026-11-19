import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/utils/open_file.dart';

/// 「用其它应用打开」：MIME 推断、下载落盘、原生通道调用。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('app.openlist.client/open_file');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  group('mimeTypeOf', () {
    test('常见扩展名有确定的 MIME', () {
      expect(mimeTypeOf('报告.pdf'), 'application/pdf');
      expect(mimeTypeOf('a.MP4'), 'video/mp4');
      expect(mimeTypeOf('book.epub'), 'application/epub+zip');
      expect(mimeTypeOf('photo.jpeg'), 'image/jpeg');
      expect(mimeTypeOf('archive.7z'), 'application/x-7z-compressed');
    });

    test('没有扩展名或未知扩展名退回 */*', () {
      expect(mimeTypeOf('README'), '*/*');
      expect(mimeTypeOf('file.'), '*/*');
      expect(mimeTypeOf('data.unknownext'), '*/*');
    });
  });

  group('openWithSystem', () {
    test('把路径与 MIME 交给原生', () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(channel, (call) async {
        received = call;
        return true;
      });

      final opened = await openWithSystem(
        '/tmp/a.pdf',
        mime: 'application/pdf',
      );
      expect(opened, isTrue);
      expect(received!.method, 'open');
      expect(received!.arguments, {
        'path': '/tmp/a.pdf',
        'mime': 'application/pdf',
      });
    });

    test('原生返回 false 时如实上报（没有可用的应用）', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => false);
      expect(await openWithSystem('/tmp/a.bin'), isFalse);
    });

    test('没有原生实现时退化为 false，而不是抛异常', () async {
      // 不注册 handler：模拟桌面 / 测试环境
      expect(await openWithSystem('/tmp/a.bin'), isFalse);
    });
  });

  group('downloadToFile', () {
    late Directory temp;
    late _Adapter adapter;
    late AlistClient client;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('openlist_open_test');
      adapter = _Adapter();
      client = AlistClient(
        baseUrl: 'https://pan.example.com',
        dio: Dio()..httpClientAdapter = adapter,
      );
      client.token = 'token-1';
    });

    tearDown(() async {
      if (await temp.exists()) {
        await temp.delete(recursive: true);
      }
    });

    test('/d/ 回退靠 ?sign=，不贴 Authorization，文件落到目标路径', () async {
      adapter.rawUrl = 'https://pan.example.com/d/电影/a.mkv';
      final target = '${temp.path}/a.mkv';

      final file = await client.downloadToFile(
        path: '/电影/a.mkv',
        targetPath: target,
      );

      expect(await file.exists(), isTrue);
      expect(await file.readAsString(), 'payload');
      expect(adapter.downloadAuth, isNull);
      expect(adapter.downloadUrl, contains('sign=srv-sign'));
    });

    test('第三方签名直链不贴裸 token（避免 InvalidAuthType）', () async {
      adapter.rawUrl = 'https://bucket.example.com/a.mkv?sign=abc';
      adapter.provider = 'OneDrive';

      final file = await client.downloadToFile(
        path: '/a.mkv',
        targetPath: '${temp.path}/a.mkv',
      );

      expect(await file.exists(), isTrue);
      expect(adapter.downloadAuth, isNull);
    });

    test('S3 / R2 也不贴 OpenList 凭据', () async {
      adapter.rawUrl = 'https://bucket.example.com/a.mkv?sign=abc';
      adapter.provider = 'S3';

      await client.downloadToFile(
        path: '/a.mkv',
        targetPath: '${temp.path}/a.mkv',
      );

      expect(adapter.downloadAuth, isNull);
    });

    test('openRemotely 下载后把本地路径与 MIME 交给系统', () async {
      adapter.rawUrl = 'https://pan.example.com/d/报告.pdf';
      MethodCall? received;
      messenger.setMockMethodCallHandler(channel, (call) async {
        received = call;
        return true;
      });

      final opened = await openRemotely(
        client,
        remotePath: '/报告.pdf',
        name: '报告.pdf',
        directory: temp,
      );

      expect(opened, isTrue);
      final path = received!.arguments['path'] as String;
      expect(path, contains('报告.pdf'));
      expect(await File(path).readAsString(), 'payload');
      expect(received!.arguments['mime'], 'application/pdf');
    });

    test('openRemotely 在没有可用应用时返回 false', () async {
      adapter.rawUrl = 'https://pan.example.com/d/a.unknownext';
      messenger.setMockMethodCallHandler(channel, (call) async => false);

      final opened = await openRemotely(
        client,
        remotePath: '/a.unknownext',
        name: 'a.unknownext',
        directory: temp,
      );
      expect(opened, isFalse);
    });

    test('长度与 /api/fs/get 的 size 不符时删文件并报错', () async {
      adapter.remoteSize = 99;
      final target = '${temp.path}/size-mismatch.mkv';

      await expectLater(
        client.downloadToFile(path: '/a.mkv', targetPath: target),
        throwsA(isA<AlistException>()),
      );
      expect(await File(target).exists(), isFalse);
    });

    test('hash_info 不匹配时删文件并报错', () async {
      adapter.hashInfo = {'sha256': 'deadbeef'};
      final target = '${temp.path}/hash-mismatch.mkv';

      await expectLater(
        client.downloadToFile(path: '/a.mkv', targetPath: target),
        throwsA(isA<AlistException>()),
      );
      expect(await File(target).exists(), isFalse);
    });

    test('HTTP 失败时抛错并删掉半截文件', () async {
      adapter.rawUrl = 'https://pan.example.com/d/a.mkv';
      adapter.downloadStatus = 404;
      final target = '${temp.path}/a.mkv';

      await expectLater(
        client.downloadToFile(path: '/a.mkv', targetPath: target),
        throwsA(isA<AlistException>()),
      );
      expect(await File(target).exists(), isFalse);
    });
  });
}

class _Adapter implements HttpClientAdapter {
  String rawUrl = 'https://pan.example.com/d/a.mkv';
  String provider = 'local';
  int downloadStatus = 200;
  int remoteSize = 7;
  Map<String, dynamic> hashInfo = const {};
  String? downloadAuth;
  String downloadUrl = '';

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path == '/api/fs/get') {
      return ResponseBody.fromString(
        jsonEncode({
          'code': 200,
          'data': {
            'name': 'a.mkv',
            'size': remoteSize,
            'is_dir': false,
            'raw_url': rawUrl,
            'provider': provider,
            'sign': 'srv-sign',
            'hash_info': hashInfo,
          },
        }),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    // 真正的文件下载：记下 Authorization 与最终 URL，返回固定内容
    downloadAuth = options.headers['Authorization'] as String?;
    downloadUrl = options.uri.toString();
    return ResponseBody.fromString(
      'payload',
      downloadStatus,
      headers: {
        Headers.contentTypeHeader: ['application/octet-stream'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
