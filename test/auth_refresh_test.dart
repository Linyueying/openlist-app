import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/providers/app_providers.dart';
import 'package:openlist_app/src/providers/login_providers.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AlistClient 401 自动续期', () {
    test('收到 401 后换 token 并重试原请求', () async {
      final adapter = _AuthAdapter();
      final dio = Dio()..httpClientAdapter = adapter;
      final client = AlistClient(baseUrl: 'https://pan.example.com', dio: dio)
        ..token = 'old-token';
      var refreshes = 0;
      client.onTokenExpired = (expired) async {
        refreshes++;
        expect(expired, 'old-token');
        return 'new-token';
      };

      final me = await client.currentUser();

      expect(me['username'], 'alice');
      expect(refreshes, 1);
      expect(client.token, 'new-token');
      expect(adapter.meCalls, 2);
      expect(adapter.authorizations, ['old-token', 'new-token']);
    });

    test('登录接口 401 不触发续期，避免死循环', () async {
      final adapter = _AuthAdapter(failLogin: true);
      final dio = Dio()..httpClientAdapter = adapter;
      final client = AlistClient(baseUrl: 'https://pan.example.com', dio: dio)
        ..token = 'old-token';
      var refreshes = 0;
      client.onTokenExpired = (_) async {
        refreshes++;
        return 'new-token';
      };

      await expectLater(
        client.loginHash(username: 'alice', passwordHash: 'hash'),
        throwsA(isA<AlistException>()),
      );
      expect(refreshes, 0);
    });

    test('上传流遇到 401 会换 token 并用新流重放', () async {
      final adapter = _AuthAdapter();
      final dio = Dio()..httpClientAdapter = adapter;
      final client = AlistClient(baseUrl: 'https://pan.example.com', dio: dio)
        ..token = 'old-token';
      client.onTokenExpired = (_) async => 'new-token';
      final directory = await Directory.systemTemp.createTemp('openlist-auth');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/a.txt')..writeAsStringSync('abc');

      // bodyFactory 让 401 续期后能重建 Stream，不再要求用户手动重试
      await client.upload(path: '/a.txt', file: file, size: 3);

      expect(adapter.putCalls, 2);
      expect(client.token, 'new-token');
    });

    test('回调返回相同 token 时不重试', () async {
      final adapter = _AuthAdapter();
      final dio = Dio()..httpClientAdapter = adapter;
      final client = AlistClient(baseUrl: 'https://pan.example.com', dio: dio)
        ..token = 'old-token';
      var refreshes = 0;
      client.onTokenExpired = (_) async {
        refreshes++;
        return 'old-token';
      };

      await expectLater(client.currentUser(), throwsA(isA<AlistException>()));
      expect(refreshes, 1);
      expect(adapter.meCalls, 1);
    });
  });

  group('账号凭据持久化', () {
    test('passwordHash 能往返 JSON，且不会写明文密码', () {
      const account = ServerAccount(
        id: 'https://pan.example.com',
        baseUrl: 'https://pan.example.com',
        username: 'alice',
        token: 't',
        passwordHash: 'hash-value',
      );
      final json = account.toJson();
      expect(json['passwordHash'], 'hash-value');
      expect(json.containsKey('password'), isFalse);
      expect(ServerAccount.fromJson(json).passwordHash, 'hash-value');
    });

    test('upsert 保存本地摘要，后续 SSO 更新不会清空它', () async {
      SharedPreferences.setMockInitialValues({});
      final store = PreferencesStore(await SharedPreferences.getInstance());
      final container = ProviderContainer(
        overrides: [preferencesStoreProvider.overrideWithValue(store)],
      );
      addTearDown(container.dispose);
      const baseUrl = 'https://pan.example.com';

      await container
          .read(accountsProvider.notifier)
          .upsert(
            baseUrl: baseUrl,
            username: 'alice',
            token: 'token-1',
            passwordHash: 'hash-value',
          );
      expect(
        container.read(accountsProvider).single.passwordHash,
        'hash-value',
      );

      // SSO 登录没有摘要，不能把之前本地登录留下的摘要冲掉。
      await container
          .read(accountsProvider.notifier)
          .upsert(baseUrl: baseUrl, username: 'alice', token: 'token-2');
      expect(
        container.read(accountsProvider).single.passwordHash,
        'hash-value',
      );
    });

    test('旧版本没有 passwordHash 时安全退化为空', () {
      final account = ServerAccount.fromJson({
        'id': 'https://pan.example.com',
        'baseUrl': 'https://pan.example.com',
        'username': 'alice',
        'token': 't',
      });
      expect(account.passwordHash, isEmpty);
    });
  });

  group('TokenRefresher 自动重新登录', () {
    test('用保存的摘要换新 token，并写回账号', () async {
      final fake = _FakeRefreshClient();
      final container = await _containerWith(fake);
      addTearDown(container.dispose);
      const baseUrl = 'https://pan.example.com';
      await container
          .read(accountsProvider.notifier)
          .upsert(
            baseUrl: baseUrl,
            username: 'alice',
            token: 'old-token',
            passwordHash: 'saved-hash',
          );

      final token = await container
          .read(tokenRefreshProvider)
          .refresh(baseUrl, 'old-token');

      expect(token, 'fresh-token');
      expect(fake.loginCalls, 1);
      expect(fake.lastPasswordHash, 'saved-hash');
      expect(container.read(accountsProvider).single.token, 'fresh-token');
      expect(container.read(sessionExpiredProvider), isFalse);
    });

    test('并发 401 只发一次登录请求', () async {
      final fake = _FakeRefreshClient()..gate = Completer<void>();
      final container = await _containerWith(fake);
      addTearDown(container.dispose);
      const baseUrl = 'https://pan.example.com';
      await container
          .read(accountsProvider.notifier)
          .upsert(
            baseUrl: baseUrl,
            username: 'alice',
            token: 'old-token',
            passwordHash: 'saved-hash',
          );

      final first = container
          .read(tokenRefreshProvider)
          .refresh(baseUrl, 'old-token');
      final second = container
          .read(tokenRefreshProvider)
          .refresh(baseUrl, 'old-token');
      await Future<void>.delayed(Duration.zero);
      expect(fake.loginCalls, 1);

      fake.gate!.complete();
      expect(await first, 'fresh-token');
      expect(await second, 'fresh-token');
      expect(fake.loginCalls, 1);
    });

    test('需要两步验证时回登录页，而不是静默失败', () async {
      final fake = _FakeRefreshClient()
        ..error = AlistException('需要两步验证', statusCode: 402);
      final container = await _containerWith(fake);
      addTearDown(container.dispose);
      const baseUrl = 'https://pan.example.com';
      await container
          .read(accountsProvider.notifier)
          .upsert(
            baseUrl: baseUrl,
            username: 'alice',
            token: 'old-token',
            passwordHash: 'saved-hash',
          );

      final token = await container
          .read(tokenRefreshProvider)
          .refresh(baseUrl, 'old-token');

      expect(token, isNull);
      expect(container.read(sessionExpiredProvider), isTrue);
      expect(container.read(isSignedInProvider), isFalse);
    });
  });

  group('客户端生命周期', () {
    test('token 更新时复用同一个 client，不打断进行中的重试', () async {
      SharedPreferences.setMockInitialValues({});
      final store = PreferencesStore(await SharedPreferences.getInstance());
      final container = ProviderContainer(
        overrides: [preferencesStoreProvider.overrideWithValue(store)],
      );
      addTearDown(container.dispose);

      const baseUrl = 'https://pan.example.com';
      await container
          .read(accountsProvider.notifier)
          .upsert(
            baseUrl: baseUrl,
            username: 'alice',
            token: 'old-token',
            passwordHash: 'hash',
          );
      final first = container.read(alistClientProvider);
      expect(first, isNotNull);
      expect(first!.token, 'old-token');

      await container
          .read(accountsProvider.notifier)
          .patch(baseUrl, (account) => account.copyWith(token: 'new-token'));
      await Future<void>.delayed(Duration.zero);

      final second = container.read(alistClientProvider);
      expect(identical(first, second), isTrue);
      expect(second!.token, 'new-token');
    });

    test('sessionExpired 会切回登录态，但保留已保存账号', () async {
      SharedPreferences.setMockInitialValues({});
      final store = PreferencesStore(await SharedPreferences.getInstance());
      final container = ProviderContainer(
        overrides: [preferencesStoreProvider.overrideWithValue(store)],
      );
      addTearDown(container.dispose);

      await container
          .read(accountsProvider.notifier)
          .upsert(
            baseUrl: 'https://pan.example.com',
            username: 'alice',
            token: 'token',
            passwordHash: 'hash',
          );
      expect(container.read(isSignedInProvider), isTrue);

      container.read(sessionExpiredProvider.notifier).mark();
      expect(container.read(isSignedInProvider), isFalse);
      expect(container.read(accountsProvider), hasLength(1));

      container.read(sessionExpiredProvider.notifier).clear();
      expect(container.read(isSignedInProvider), isTrue);
    });
  });
}

Future<ProviderContainer> _containerWith(_FakeRefreshClient fake) async {
  SharedPreferences.setMockInitialValues({});
  final store = PreferencesStore(await SharedPreferences.getInstance());
  return ProviderContainer(
    overrides: [
      preferencesStoreProvider.overrideWithValue(store),
      tokenRefreshProvider.overrideWith(
        (ref) => TokenRefresher(ref, clientFactory: (_) => fake),
      ),
    ],
  );
}

class _FakeRefreshClient extends AlistClient {
  _FakeRefreshClient() : super(baseUrl: 'https://pan.example.com');

  var loginCalls = 0;
  String? lastPasswordHash;
  AlistException? error;
  Completer<void>? gate;

  @override
  Future<LoginResult> loginHash({
    required String username,
    required String passwordHash,
    String? otpCode,
  }) async {
    loginCalls++;
    lastPasswordHash = passwordHash;
    final wait = gate;
    if (wait != null) {
      await wait.future;
    }
    final failure = error;
    if (failure != null) {
      throw failure;
    }
    return const LoginResult(token: 'fresh-token');
  }
}

class _AuthAdapter implements HttpClientAdapter {
  _AuthAdapter({this.failLogin = false});

  final bool failLogin;
  final List<String?> authorizations = [];
  var meCalls = 0;
  var putCalls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path == '/api/me') {
      meCalls++;
      authorizations.add(options.headers['Authorization'] as String?);
      if (options.headers['Authorization'] == 'new-token') {
        return _json({
          'code': 200,
          'message': 'success',
          'data': {
            'username': 'alice',
            'role': [2],
          },
        });
      }
      return _json({
        'code': 401,
        'message': 'token is invalidated',
        'data': null,
      }, status: 401);
    }
    if (options.path == '/api/fs/put') {
      putCalls++;
      if (options.headers['Authorization'] == 'new-token') {
        return _json({'code': 200, 'message': 'success', 'data': null});
      }
      return _json({
        'code': 401,
        'message': 'token is invalidated',
        'data': null,
      }, status: 401);
    }
    if (options.path == '/api/auth/login/hash') {
      if (failLogin) {
        return _json({
          'code': 401,
          'message': 'password is incorrect',
          'data': null,
        }, status: 401);
      }
      return _json({
        'code': 200,
        'message': 'success',
        'data': {'token': 'new-token'},
      });
    }
    return _json({'code': 404, 'message': 'not found', 'data': null});
  }

  ResponseBody _json(Object body, {int status = 200}) =>
      ResponseBody.fromString(
        jsonEncode(body),
        status,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );

  @override
  void close({bool force = false}) {}
}
