import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/account_api.dart';
import 'package:openlist_app/src/api/admin_api.dart';
import 'package:openlist_app/src/api/alist_client.dart';

/// 用户相关接口的契约测试。
///
/// 这些字段/参数与服务端 `server/handles/user.go`、`auth.go` 一一对应：
/// - 删除、取消 2FA、清缓存、删公钥都只从 **query** 读参数；
/// - 更新用户是**整行覆盖**，必须带齐角色、基础目录、权限、停用、LDAP、SSO。
/// 写错一处就会静默清空用户的配置，所以这里逐条钉死。
void main() {
  late _Recorder recorder;
  late AlistClient client;

  setUp(() {
    recorder = _Recorder();
    client = AlistClient(
      baseUrl: 'https://pan.example.com',
      dio: Dio()..httpClientAdapter = recorder,
    );
  });

  AdminUser sampleUser() => const AdminUser(
    id: 7,
    username: 'bob',
    role: 2,
    basePath: '/电影',
    permission: 1 | 8,
    disabled: false,
    ssoId: 'sso-1',
    allowLdap: false,
  );

  group('管理端用户接口', () {
    test('删除用户走 query，不走 body', () async {
      await client.deleteUser(7);
      final request = recorder.last;
      expect(request.path, '/api/admin/user/delete');
      expect(request.queryParameters['id'], 7);
      expect(request.data, isNull);
    });

    test('取消 2FA 走 query', () async {
      await client.cancelUser2FA(7);
      final request = recorder.last;
      expect(request.path, '/api/admin/user/cancel_2fa');
      expect(request.queryParameters['id'], 7);
    });

    test('清缓存按用户名，不是按 id', () async {
      await client.deleteUserCache('bob');
      final request = recorder.last;
      expect(request.path, '/api/admin/user/del_cache');
      expect(request.queryParameters['username'], 'bob');
    });

    test('更新用户带齐整行字段', () async {
      await client.updateUser(sampleUser(), password: 'new-pass');
      final body = recorder.last.data as Map;
      expect(body['id'], 7);
      expect(body['username'], 'bob');
      expect(body['password'], 'new-pass');
      // 角色不能改，但必须原样带回去，否则服务端会拒绝（role can not be changed）
      expect(body['role'], 2);
      expect(body['base_path'], '/电影');
      expect(body['permission'], 1 | 8);
      expect(body['disabled'], isFalse);
      expect(body['allow_ldap'], isFalse);
      expect(body['sso_id'], 'sso-1');
    });

    test('更新用户密码留空表示不改', () async {
      await client.updateUser(sampleUser());
      expect((recorder.last.data as Map)['password'], '');
    });

    test('创建用户固定 GENERAL 角色并带状态字段', () async {
      await client.createUser(
        username: 'alice',
        password: 'pwd',
        basePath: '/备份',
        permission: 8,
        disabled: true,
        allowLdap: false,
      );
      final body = recorder.last.data as Map;
      expect(body['role'], 0);
      expect(body['base_path'], '/备份');
      expect(body['permission'], 8);
      expect(body['disabled'], isTrue);
      expect(body['allow_ldap'], isFalse);
    });

    test('管理端列公钥用 uid 查询', () async {
      await client.listUserSshKeys(3);
      final request = recorder.last;
      expect(request.path, '/api/admin/user/sshkey/list');
      expect(request.queryParameters['uid'], 3);
    });
  });

  group('个人资料接口', () {
    test('/api/me 解析 otp 与权限位', () async {
      recorder.respond(
        jsonEncode({
          'code': 200,
          'data': {
            'id': 2,
            'username': 'bob',
            'role': 0,
            'base_path': '/',
            'permission': 1 | 16,
            'disabled': false,
            'otp': true,
            'sso_id': '',
            'allow_ldap': true,
          },
        }),
      );
      final me = await client.currentUserInfo();
      expect(me.username, 'bob');
      expect(me.otp, isTrue);
      expect(me.can(0), isTrue);
      expect(me.can(4), isTrue);
      expect(me.can(1), isFalse);
      expect(me.isGuest, isFalse);
    });

    test('改资料带 username/password/sso_id', () async {
      await client.updateProfile(
        username: 'bob2',
        password: 'p2',
        ssoId: 'sso-1',
      );
      final request = recorder.last;
      expect(request.path, '/api/me/update');
      expect(request.data, {
        'username': 'bob2',
        'password': 'p2',
        'sso_id': 'sso-1',
      });
    });

    test('两步验证：生成后按 secret + code 确认', () async {
      recorder.respond(
        jsonEncode({
          'code': 200,
          'data': {
            'qr': 'data:image/png;base64,${base64Encode([1, 2, 3])}',
            'secret': 'JBSWY3DPEHPK3PXP',
          },
        }),
      );
      final setup = await client.generate2FA();
      expect(setup.secret, 'JBSWY3DPEHPK3PXP');
      expect(setup.qrBytes, [1, 2, 3]);

      await client.verify2FA(code: '123456', secret: setup.secret);
      final request = recorder.last;
      expect(request.path, '/api/auth/2fa/verify');
      expect(request.data, {'code': '123456', 'secret': 'JBSWY3DPEHPK3PXP'});
    });

    test('两步验证二维码不是 data URL 时退化成 null，不抛异常', () {
      expect(const TwoFaSetup(qr: '', secret: 's').qrBytes, isNull);
      expect(
        const TwoFaSetup(qr: 'data:image/png;base64,@@@', secret: 's').qrBytes,
        isNull,
      );
    });

    test('添加 SSH 公钥带 title 与 key', () async {
      await client.addMySshKey(title: '笔记本', key: 'ssh-ed25519 AAAA');
      expect(recorder.last.path, '/api/me/sshkey/add');
      expect(recorder.last.data, {'title': '笔记本', 'key': 'ssh-ed25519 AAAA'});
    });

    test('删除自己的公钥走 query id', () async {
      await client.deleteMySshKey(11);
      expect(recorder.last.path, '/api/me/sshkey/delete');
      expect(recorder.last.queryParameters['id'], 11);
    });
  });
}

/// 记录请求并按需返回固定 JSON 的假适配器。
class _Recorder implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  String _body = '{"code":200,"data":null}';

  RequestOptions get last => requests.last;

  void respond(String body) => _body = body;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromString(
      _body,
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
