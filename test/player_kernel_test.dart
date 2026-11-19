import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/utils/player_kernel.dart';

/// 播放内核的回归：
///
/// 1. `main()` 必须在任何 `VideoPlayerController` 之前注册 fvp。之前的版本
///    直接吃 `video_player` 的系统实现，MKV 的 DTS 音轨、RMVB、APE 全是
///    黑屏 / 没声音；注册一旦被挪到播放器页里，第一个打开的视频又走回
///    ExoPlayer，所以这条锁在源码上而不是运行时。
/// 2. 直链鉴权不能被新内核带偏：fvp 能吃 `httpHeaders` 之后，很容易顺手
///    把裸 token 贴到所有直链上，S3 / R2 会回 `400 InvalidAuthType`。
/// 带 token 的客户端；[AlistClient] 的构造参数里没有 token，要走 setter。
AlistClient _clientWithToken(String token) {
  final client = AlistClient(baseUrl: 'https://pan.example.com', dio: Dio());
  client.token = token;
  return client;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('播放内核注册', () {
    test('main() 在 runApp 之前注册内核', () {
      final source = File('lib/main.dart').readAsStringSync();
      final install = source.indexOf('PlayerKernel.install()');
      final runApp = source.indexOf('runApp(');
      expect(install, greaterThan(0), reason: 'main.dart 里没有注册播放内核');
      expect(
        install,
        lessThan(runApp),
        reason: '内核注册必须在 runApp 之前，否则首屏建的播放器仍走系统内核',
      );
    });

    test('内核依赖声明为直接依赖', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(
        RegExp(r'^\s+fvp:\s*\^', multiLine: true).hasMatch(pubspec),
        isTrue,
        reason: 'Flutter 3.27+ 要求 fvp 是 app 的直接依赖，否则不会注册插件',
      );
    });

    test('测试环境不注册（没有原生 libfvp.so）', () {
      PlayerKernel.resetForTest();
      expect(PlayerKernel.isRegistered, isFalse);
      PlayerKernel.install();
      expect(PlayerKernel.isRegistered, isFalse);
      expect(PlayerKernel.label, contains('video_player'));
    });

    test('开关关掉时保持系统内核', () {
      PlayerKernel.resetForTest();
      PlayerKernel.install(enabled: false);
      expect(PlayerKernel.isRegistered, isFalse);
    });
  });

  group('直链鉴权', () {
    test('/api/ 路由带裸 token', () {
      final client = _clientWithToken('tok-123');
      final session = DownloadSession(
        url: 'https://pan.example.com/api/fs/get',
        fromRawUrl: false,
      );
      expect(session.authorization(client), 'tok-123');
    });

    test('/p/ 与第三方签名直链都匿名（?sign= 才是服务端凭据）', () {
      final client = _clientWithToken('tok-123');
      final proxied = DownloadSession(
        url: 'https://pan.example.com/p/movie/dts.mkv?sign=abc',
        fromRawUrl: false,
      );
      expect(proxied.authorization(client), isNull);

      final s3 = DownloadSession(
        url: 'https://s3.amazonaws.com/bucket/a.mkv?X-Amz-Signature=x',
        fromRawUrl: true,
        provider: 'S3',
      );
      expect(s3.authorization(client), isNull);

      final onedrive = DownloadSession(
        url: 'https://storage.example.net/signed/a.mkv',
        fromRawUrl: true,
        provider: 'OneDrive',
      );
      expect(onedrive.authorization(client), isNull);
    });
  });
}
