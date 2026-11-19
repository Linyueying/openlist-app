import 'dart:convert';
import 'dart:typed_data';

import 'admin_api.dart';
import 'alist_client.dart';

/// 当前登录用户：`/api/me` 的 `server/handles.UserResp`。
///
/// 比管理端的 [AdminUser] 多一个 `otp`：只有这个接口会告诉客户端
/// 「两步验证开没开」，`/api/admin/user/get` 不会回传 `otp_secret`。
class CurrentUser {
  const CurrentUser({
    required this.id,
    required this.username,
    required this.role,
    required this.basePath,
    required this.permission,
    required this.disabled,
    required this.otp,
    required this.ssoId,
    required this.allowLdap,
  });

  factory CurrentUser.fromJson(Map<String, dynamic> json) => CurrentUser(
    id: (json['id'] as num?)?.toInt() ?? 0,
    username: '${json['username'] ?? ''}',
    role: (json['role'] as num?)?.toInt() ?? 0,
    basePath: '${json['base_path'] ?? '/'}',
    permission: (json['permission'] as num?)?.toInt() ?? 0,
    disabled: json['disabled'] as bool? ?? false,
    otp: json['otp'] as bool? ?? false,
    ssoId: '${json['sso_id'] ?? ''}',
    allowLdap: json['allow_ldap'] as bool? ?? true,
  );

  final int id;
  final String username;

  /// 0 普通 / 1 访客 / 2 管理员（`model.Role` 的 iota 顺序）。
  final int role;
  final String basePath;
  final int permission;
  final bool disabled;

  /// 是否已绑定两步验证。
  final bool otp;
  final String ssoId;
  final bool allowLdap;

  bool get isAdmin => role == 2;
  bool get isGuest => role == 1;

  String get roleLabel => switch (role) {
    2 => '管理员',
    1 => '访客',
    _ => '普通用户',
  };

  bool can(int bit) => permission & (1 << bit) != 0;

  List<UserPermission> get allowedPermissions => [
    for (final item in userPermissions)
      if (can(item.bit)) item,
  ];
}

/// 两步验证绑定的材料：二维码是 data URL，[secret] 用于手动输入。
class TwoFaSetup {
  const TwoFaSetup({required this.qr, required this.secret});

  factory TwoFaSetup.fromJson(Map<String, dynamic> json) =>
      TwoFaSetup(qr: '${json['qr'] ?? ''}', secret: '${json['secret'] ?? ''}');

  final String qr;
  final String secret;

  /// 把 `data:image/png;base64,...` 解成可以直接喂给 `Image.memory` 的字节。
  Uint8List? get qrBytes {
    final comma = qr.indexOf(',');
    if (comma < 0) {
      return null;
    }
    try {
      return base64Decode(qr.substring(comma + 1));
    } on FormatException {
      return null;
    }
  }
}

/// 个人资料、两步验证、SSH 公钥：`/api/me*` 与 `/api/auth/2fa*`。
///
/// 这些接口只要登录态（访客除外），不要求管理员。
extension AccountApi on AlistClient {
  Future<CurrentUser> currentUserInfo() async {
    final data = await request('GET', '/api/me');
    return CurrentUser.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
    );
  }

  /// 修改自己的用户名 / 密码。`username` 是必填项，服务端用它做整体覆盖。
  ///
  /// [ssoId] 传空表示解除绑定；保持原值则不动绑定关系。
  Future<void> updateProfile({
    required String username,
    String password = '',
    String ssoId = '',
  }) async {
    await request(
      'POST',
      '/api/me/update',
      body: {'username': username, 'password': password, 'sso_id': ssoId},
    );
  }

  /// 生成两步验证密钥与二维码（此时还没生效，要再调 [verify2FA]）。
  Future<TwoFaSetup> generate2FA() async {
    final data = await request('POST', '/api/auth/2fa/generate');
    return TwoFaSetup.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
    );
  }

  /// 用验证器算出的 6 位码确认绑定。
  Future<void> verify2FA({required String code, required String secret}) async {
    await request(
      'POST',
      '/api/auth/2fa/verify',
      body: {'code': code, 'secret': secret},
    );
  }

  Future<PagedResult<SshPublicKey>> listMySshKeys() async {
    final data = await request('GET', '/api/me/sshkey/list');
    return PagedResult.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
      SshPublicKey.fromJson,
    );
  }

  /// 添加 SSH 公钥。服务端会自己解析并算指纹，格式不对直接 400。
  Future<void> addMySshKey({required String title, required String key}) async {
    await request(
      'POST',
      '/api/me/sshkey/add',
      body: {'title': title, 'key': key},
    );
  }

  Future<void> deleteMySshKey(int id) async {
    await request('POST', '/api/me/sshkey/delete', query: {'id': id});
  }
}
