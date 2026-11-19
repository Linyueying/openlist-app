import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/alist_client.dart';
import '../utils/app_logger.dart';
import 'app_providers.dart';

/// 登录方式。
enum LoginMethod {
  /// OpenList 本地账号：密码在设备上先做加盐摘要，明文不出设备。
  local('本地账号'),

  /// LDAP / 域账号：密码必须明文发给服务端做 bind，只能走 HTTPS。
  ldap('LDAP');

  const LoginMethod(this.label);

  final String label;
}

class LoginState {
  const LoginState({
    this.isSubmitting = false,
    this.error,
    this.needsOtp = false,
    this.siteTitle = '',
    this.siteIcon = '',
    this.probing = false,
    this.reachable,
    this.method = LoginMethod.local,
  });

  final bool isSubmitting;
  final String? error;

  /// 服务端要求两步验证。
  final bool needsOtp;

  /// 站点公开信息，用于在登录页展示品牌。
  final String siteTitle;
  final String siteIcon;

  /// 正在探测 `/ping`。
  final bool probing;

  /// null 表示未探测。
  final bool? reachable;

  /// 当前选择的登录方式。
  final LoginMethod method;

  LoginState copyWith({
    bool? isSubmitting,
    String? error,
    bool clearError = false,
    bool? needsOtp,
    String? siteTitle,
    String? siteIcon,
    bool? probing,
    bool? reachable,
    bool clearReachable = false,
    LoginMethod? method,
  }) => LoginState(
    isSubmitting: isSubmitting ?? this.isSubmitting,
    error: clearError ? null : (error ?? this.error),
    needsOtp: needsOtp ?? this.needsOtp,
    siteTitle: siteTitle ?? this.siteTitle,
    siteIcon: siteIcon ?? this.siteIcon,
    probing: probing ?? this.probing,
    reachable: clearReachable ? null : (reachable ?? this.reachable),
    method: method ?? this.method,
  );
}

/// 登录 / 登出流程。
class LoginNotifier extends Notifier<LoginState> {
  @override
  LoginState build() => const LoginState();

  /// 清空上一次的登录结果（错误、两步验证标记等）。
  ///
  /// 「添加站点」复用同一个登录表单，进去时必须是干净的。
  void reset() => state = const LoginState();

  /// 探测服务器是否可达，并读取站点公开信息。
  Future<void> probe(String rawUrl) async {
    final baseUrl = AlistClient.normalizeBaseUrl(rawUrl);
    if (baseUrl.isEmpty) {
      state = const LoginState().copyWith(reachable: null);
      return;
    }
    state = state.copyWith(probing: true, clearError: true);
    final client = AlistClient(baseUrl: baseUrl);
    try {
      final ok = await client.ping();
      if (!ok) {
        state = state.copyWith(probing: false, reachable: false);
        return;
      }
      final settings = await client.publicSettings();
      state = state.copyWith(
        probing: false,
        reachable: true,
        siteTitle: settings['site_title'] ?? '',
        siteIcon: client.resolveUrl(
          settings['logo'] ?? settings['favicon'] ?? '',
        ),
      );
    } on Object {
      // 探测失败只影响品牌展示，不能卡住输入框的加载态
      state = state.copyWith(probing: false);
    } finally {
      client.close();
    }
  }

  Future<bool> login({
    required String rawUrl,
    required String username,
    required String password,
    String? otpCode,
    LoginMethod method = LoginMethod.local,
  }) async {
    final baseUrl = AlistClient.normalizeBaseUrl(rawUrl);
    if (baseUrl.isEmpty) {
      state = state.copyWith(error: '请填写服务器地址');
      return false;
    }
    if (username.trim().isEmpty) {
      state = state.copyWith(error: '请填写用户名');
      return false;
    }

    appLogger.info('登录', '开始登录 $baseUrl（用户 $username，方式 ${method.label}）');
    state = state.copyWith(
      isSubmitting: true,
      clearError: true,
      method: method,
    );
    final client = AlistClient(baseUrl: baseUrl);
    // 本地账号保存加盐摘要，token 失效时用它自动重新登录；
    // LDAP 必须把明文交给服务端 bind，摘要无法代替。
    final passwordHash = method == LoginMethod.local
        ? alistStaticHash(password)
        : '';
    // 降级到明文端点时服务端需要原始密码，仅在本次请求内保留
    client.plainPassword = password;
    try {
      final result = switch (method) {
        // LDAP 必须把明文交给服务端做 bind，没法用本地摘要代替
        LoginMethod.ldap => await client.loginLdap(
          username: username.trim(),
          password: password,
          otpCode: otpCode,
        ),
        LoginMethod.local => await client.loginHash(
          username: username.trim(),
          // 服务端只接受加盐摘要，明文不出设备
          passwordHash: passwordHash,
          otpCode: otpCode,
        ),
      };
      client.token = result.token;

      final me = await client.currentUser();
      // OpenList 的 `role` 是角色 id 数组（[]int），不是字符串表。
      // GENERAL=0 / GUEST=1 / ADMIN=2（见 model/user.go 的 iota 定义）。
      final isAdmin = isAdminRole(me['role']);

      final account = await ref
          .read(accountsProvider.notifier)
          .upsert(
            baseUrl: baseUrl,
            username: me['username'] as String? ?? username.trim(),
            token: result.token,
            siteTitle: state.siteTitle,
            isAdmin: isAdmin,
            passwordHash: passwordHash,
          );
      final refresher = ref.read(tokenRefreshProvider);
      if (method == LoginMethod.ldap) {
        // 同一站点从本地账号切到 LDAP 时，不能继续沿用旧的本地摘要。
        await ref
            .read(accountsProvider.notifier)
            .patch(account.id, (old) => old.copyWith(passwordHash: ''));
        // 只保留在内存里，App 进程结束后不再可用于自动续期。
        refresher.rememberPassword(baseUrl, password);
      } else {
        refresher.forget(baseUrl);
      }
      ref.read(sessionExpiredProvider.notifier).clear();
      appLogger.info('登录', '登录成功：$baseUrl');
      state = state.copyWith(isSubmitting: false, needsOtp: false);
      return true;
    } on AlistException catch (error) {
      // 402 是 OpenList 表示「需要两步验证」的状态码
      final needsOtp = error.statusCode == 402;
      final tooMany = error.statusCode == 429;
      // 失败时把请求地址一起显示，便于判断是账号问题还是路径问题
      final detail = error.requestUrl == null
          ? error.message
          : '${error.message}\n${error.requestUrl}';
      appLogger.warn('登录', '登录失败：${error.message}', detail: error.requestUrl);
      state = state.copyWith(
        isSubmitting: false,
        needsOtp: needsOtp,
        error: tooMany
            ? '尝试次数过多，服务端已临时锁定登录。请等待几分钟后再试。'
            : (needsOtp ? '请输入两步验证码' : detail),
      );
      return false;
    } on Object catch (error) {
      // 兜底：任何未预期异常都必须复位 isSubmitting，
      // 否则界面会永远停在「正在连接」。
      state = state.copyWith(isSubmitting: false, error: '登录失败：$error');
      return false;
    } finally {
      client.plainPassword = null;
      client.close();
    }
  }

  /// 正在等 SSO 回跳。
  var _awaitingSso = false;

  StreamSubscription<Uri>? _ssoSubscription;

  bool get awaitingSso => _awaitingSso;

  /// 发起 SSO 登录：外部浏览器打开 IdP，等 `openlist://sso?token=...` 回跳。
  ///
  /// 为什么走外部浏览器而不是内置 WebView：OIDC 的 IdP 常常带
  /// 「不安全的浏览器」检测，WebView 会被拒；而且密码该由系统浏览器
  /// 负责，App 不该碰。代价是回跳必须靠深链，所以要装 app_links。
  ///
  /// 需要站点管理员在 SSO 后台把 `openlist://sso` 加进允许的回调地址，
  /// 否则 IdP 会拒绝。
  Future<bool> startSsoLogin({required String rawUrl}) async {
    final baseUrl = AlistClient.normalizeBaseUrl(rawUrl);
    if (baseUrl.isEmpty) {
      state = state.copyWith(error: '请先填写服务器地址');
      return false;
    }
    final probe = AlistClient(baseUrl: baseUrl);
    // 先把地址算出来再关客户端，别在 close 之后还用它的成员
    final url = probe.ssoLoginUrl();
    try {
      final available = await probe.ssoAvailable();
      if (!available) {
        state = state.copyWith(error: '站点未开启 SSO 登录');
        return false;
      }
    } on Object {
      // 探测失败也继续尝试，可能只是 302 被代理改写了
    } finally {
      probe.close();
    }

    final uri = Uri.tryParse(url);
    if (uri == null) {
      state = state.copyWith(error: 'SSO 地址无效');
      return false;
    }
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      state = state.copyWith(error: '无法打开浏览器');
      return false;
    }

    _awaitingSso = true;
    unawaited(_ssoSubscription?.cancel());
    _ssoSubscription = AppLinks().uriLinkStream.listen((incoming) async {
      if (!_awaitingSso || incoming.scheme != 'openlist') {
        return;
      }
      final token = AlistClient.tokenFromSsoCallback(incoming);
      _awaitingSso = false;
      await _ssoSubscription?.cancel();
      _ssoSubscription = null;
      if (token == null || token.isEmpty) {
        state = state.copyWith(error: 'SSO 回调里没有 token');
        return;
      }
      await loginWithToken(rawUrl: baseUrl, token: token);
    });
    return true;
  }

  /// 取消等待 SSO 回跳。
  Future<void> cancelSso() async {
    _awaitingSso = false;
    await _ssoSubscription?.cancel();
    _ssoSubscription = null;
  }

  /// 切换登录方式。
  void setMethod(LoginMethod method) {
    state = state.copyWith(method: method, clearError: true);
  }

  /// SSO 回跳后用拿到的 token 直接登录。
  ///
  /// 这条路径没有经过密码校验，token 由 IdP 侧担保；
  /// 这里只需要补一次 `/api/me` 把用户名与角色带回来。
  Future<bool> loginWithToken({
    required String rawUrl,
    required String token,
  }) async {
    final baseUrl = AlistClient.normalizeBaseUrl(rawUrl);
    if (baseUrl.isEmpty || token.isEmpty) {
      state = state.copyWith(error: 'SSO 回调信息不完整');
      return false;
    }
    state = state.copyWith(isSubmitting: true, clearError: true);
    final client = AlistClient(baseUrl: baseUrl)..token = token;
    try {
      final me = await client.currentUser();
      final username = me['username'] as String? ?? '';
      if (username.isEmpty) {
        state = state.copyWith(
          isSubmitting: false,
          error: 'SSO 返回的 token 无法识别用户',
        );
        return false;
      }
      await ref
          .read(accountsProvider.notifier)
          .upsert(
            baseUrl: baseUrl,
            username: username,
            token: token,
            siteTitle: state.siteTitle,
            isAdmin: isAdminRole(me['role']),
          );
      ref.read(sessionExpiredProvider.notifier).clear();
      appLogger.info('登录', 'SSO 登录成功：$baseUrl');
      state = state.copyWith(isSubmitting: false);
      return true;
    } on AlistException catch (error) {
      state = state.copyWith(isSubmitting: false, error: error.message);
      return false;
    } on Object catch (error) {
      state = state.copyWith(isSubmitting: false, error: 'SSO 登录失败：$error');
      return false;
    } finally {
      client.close();
    }
  }

  /// 跑一遍登录链路并把结果写进 error 区，方便直接看到卡在哪一步。
  Future<void> diagnose({
    required String rawUrl,
    required String username,
    required String password,
  }) async {
    final baseUrl = AlistClient.normalizeBaseUrl(rawUrl);
    if (baseUrl.isEmpty) {
      state = state.copyWith(error: '请先填写服务器地址');
      return;
    }
    state = state.copyWith(isSubmitting: true, clearError: true);
    final client = AlistClient(baseUrl: baseUrl);
    try {
      final lines = await client.diagnose(
        username: username,
        password: password,
      );
      state = state.copyWith(isSubmitting: false, error: lines.join('\n'));
    } finally {
      client.close();
    }
  }

  Future<void> logout() async {
    final client = ref.read(alistClientProvider);
    final account = ref.read(activeAccountProvider);
    try {
      await client?.logout();
    } on AlistException {
      // token 可能已失效，本地照常清理
    }
    if (account != null) {
      ref.read(tokenRefreshProvider).forget(account.id);
      await ref.read(accountsProvider.notifier).remove(account.id);
    }
    ref.read(sessionExpiredProvider.notifier).clear();
    state = const LoginState();
  }
}

final loginProvider = NotifierProvider<LoginNotifier, LoginState>(
  LoginNotifier.new,
);

/// 解析 `/api/me` 的 `role` 字段，判断是否管理员。
///
/// 正常形态是 `[0]` / `[2]` 这样的角色 id 数组；
/// 这里同时容忍字符串与对象形态，避免服务端版本差异导致登录中断。
bool isAdminRole(Object? role) {
  const adminId = 2;
  if (role is List) {
    for (final item in role) {
      if (item is num && item.toInt() == adminId) {
        return true;
      }
      if (item is Map && '${item['id']}' == '$adminId') {
        return true;
      }
    }
    return false;
  }
  if (role is num) {
    return role.toInt() == adminId;
  }
  return false;
}

/// 应用是否处于「已登录」状态 —— 决定显示登录页还是主界面。
///
/// 自动续期失败时 `sessionExpiredProvider` 会置位，即使账号还在本地，
/// 也先回登录页让用户重新输入密码；账号本身不删除。
final isSignedInProvider = Provider<bool>((ref) {
  if (ref.watch(sessionExpiredProvider)) {
    return false;
  }
  return ref.watch(activeAccountProvider) != null;
});
