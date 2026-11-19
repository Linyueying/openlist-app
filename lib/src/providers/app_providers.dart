import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/alist_client.dart';
import '../theme/preferences.dart';
import '../utils/app_logger.dart';
import '../widgets/subtitle_style.dart';

/// 应用启动时注入的持久化实例。
///
/// 在 `main()` 里通过 `ProviderScope(overrides: [...])` 覆盖，
/// 这样状态层不需要处理“还没加载完”的中间态。
final preferencesStoreProvider = Provider<PreferencesStore>(
  (ref) => throw UnimplementedError('必须在 ProviderScope 中覆盖'),
);

// -----------------------------------------------------------------------------
// 外观偏好
// -----------------------------------------------------------------------------

class PreferencesNotifier extends Notifier<AppPreferences> {
  @override
  AppPreferences build() {
    try {
      return ref.read(preferencesStoreProvider).readPreferences();
    } on Object {
      // 测试 / 预览等没有注入持久化的场景：退化为默认偏好，
      // 而不是让整个 provider 直接抛错、连带把传输/设置页拖垮。
      return const AppPreferences();
    }
  }

  void _commit(AppPreferences next) {
    state = next;
    try {
      unawaited(ref.read(preferencesStoreProvider).writePreferences(next));
    } on Object {
      // 没有持久化时只在内存生效
    }
  }

  void setThemeMode(AppThemeMode mode) =>
      _commit(state.copyWith(themeMode: mode));

  void setViewMode(FileViewMode mode) =>
      _commit(state.copyWith(viewMode: mode));

  void setShowHiddenFiles(bool value) =>
      _commit(state.copyWith(showHiddenFiles: value));

  /// 分页方式：改完由文件页监听，重新加载当前目录让新模式立刻生效。
  void setPaginationType(FilePaginationType type) =>
      _commit(state.copyWith(paginationType: type));

  /// 每页数量：只接受白名单内的值，其他就近归一，避免出现 0 或超大页。
  void setPageSize(int value) =>
      _commit(state.copyWith(pageSize: normalizePageSize(value)));

  void toggleSort(FileSortField field) {
    if (state.sortField == field) {
      _commit(state.copyWith(sortAscending: !state.sortAscending));
    } else {
      _commit(state.copyWith(sortField: field, sortAscending: true));
    }
  }

  /// 直接选字段：不切换方向（否则「重选当前字段」会悄悄反转排序）。
  /// 文件页的排序菜单和设置页共用这一个语义。
  void setSortField(FileSortField field) =>
      _commit(state.copyWith(sortField: field));

  void setSortAscending(bool value) =>
      _commit(state.copyWith(sortAscending: value));

  void setPlayerSpeed(double speed) =>
      _commit(state.copyWith(playerSpeed: speed));

  void setPlayerAutoNext(bool value) =>
      _commit(state.copyWith(playerAutoNext: value));

  void setPlayerResume(bool value) =>
      _commit(state.copyWith(playerResume: value));

  void setPlayerGestures(bool value) =>
      _commit(state.copyWith(playerGestures: value));

  /// 字幕样式：播放器里调完立即写盘，下次打开任何视频都沿用。
  void setSubtitleStyle(SubtitleStyle style) =>
      _commit(state.copyWith(subtitleStyle: style));

  /// 日志开关：偏好与全局日志器一起改，重启后仍生效。
  void setLogEnabled(bool value) {
    appLogger.enabled = value;
    _commit(state.copyWith(logEnabled: value));
  }

  // --- 传输设置 -------------------------------------------------------------

  void setMaxConcurrentDownloads(int value) => _commit(
    state.copyWith(maxConcurrentDownloads: value < 1 ? 1 : (value > 6 ? 6 : value)),
  );

  void setMaxConcurrentUploads(int value) => _commit(
    state.copyWith(maxConcurrentUploads: value < 1 ? 1 : (value > 3 ? 3 : value)),
  );

  void setDownloadLimitKBps(int value) =>
      _commit(state.copyWith(downloadLimitKBps: value < 0 ? 0 : value));

  void setUploadLimitKBps(int value) =>
      _commit(state.copyWith(uploadLimitKBps: value < 0 ? 0 : value));

  void setWifiOnlyTransfer(bool value) =>
      _commit(state.copyWith(wifiOnlyTransfer: value));

  void setDownloadDirectory(String value) =>
      _commit(state.copyWith(downloadDirectory: value.trim()));
}

final preferencesProvider =
    NotifierProvider<PreferencesNotifier, AppPreferences>(
      PreferencesNotifier.new,
    );

// -----------------------------------------------------------------------------
// 账户与客户端
// -----------------------------------------------------------------------------

/// 已保存的站点列表，按最近使用排序。
class AccountsNotifier extends Notifier<List<ServerAccount>> {
  @override
  List<ServerAccount> build() =>
      ref.read(preferencesStoreProvider).readAccounts();

  /// 登录成功后写入或更新站点。
  ///
  /// [passwordHash] 只对本地账号有意义：它是 `alistStaticHash(password)`，
  /// 用于 token 失效后自动重新登录。不保存明文密码。
  Future<ServerAccount> upsert({
    required String baseUrl,
    required String username,
    required String token,
    String siteTitle = '',
    bool isAdmin = false,
    String passwordHash = '',
  }) async {
    final id = baseUrl;
    ServerAccount? previous;
    for (final account in state) {
      if (account.id == id) {
        previous = account;
        break;
      }
    }
    final account = ServerAccount(
      id: id,
      baseUrl: baseUrl,
      username: username,
      token: token,
      siteTitle: siteTitle,
      isAdmin: isAdmin,
      lastUsedAt: DateTime.now().millisecondsSinceEpoch,
      passwordHash: passwordHash.isNotEmpty
          ? passwordHash
          : (previous?.passwordHash ?? ''),
    );
    final next = [...state.where((item) => item.id != id), account];
    state = next;
    await ref.read(preferencesStoreProvider).writeAccounts(next);
    await ref.read(preferencesStoreProvider).writeActiveAccountId(id);
    ref.read(activeAccountIdProvider.notifier).set(id);
    ref.read(sessionExpiredProvider.notifier).clear();
    return account;
  }

  /// 只在本地补齐站点信息，不动 token。
  Future<void> patch(
    String id,
    ServerAccount Function(ServerAccount) update,
  ) async {
    final next = [
      for (final account in state)
        if (account.id == id) update(account) else account,
    ];
    state = next;
    await ref.read(preferencesStoreProvider).writeAccounts(next);
  }

  /// 切换当前站点。
  ///
  /// 真正生效的是 `activeAccountIdProvider`，而 `alistClientProvider`
  /// watch 了它，所以这里一动，整个 App 的请求就换到另一个站点了 ——
  /// 目录状态机、传输队列都会各自重建，不需要手动清缓存。
  Future<void> switchTo(String id) async {
    if (!state.any((account) => account.id == id)) {
      return;
    }
    // 顺便把「最近使用」刷新一下，下次启动默认停在这个站点
    final next = [
      for (final account in state)
        account.id == id
            ? account.copyWith(
                lastUsedAt: DateTime.now().millisecondsSinceEpoch,
              )
            : account,
    ];
    state = next;
    await ref.read(preferencesStoreProvider).writeAccounts(next);
    ref.read(activeAccountIdProvider.notifier).set(id);
    ref.read(sessionExpiredProvider.notifier).clear();
  }

  /// 退出登录 / 移除站点。
  Future<void> remove(String id) async {
    final next = state.where((account) => account.id != id).toList();
    state = next;
    await ref.read(preferencesStoreProvider).writeAccounts(next);
    if (ref.read(activeAccountIdProvider) == id) {
      final fallback = next.isEmpty ? null : next.first.id;
      ref.read(activeAccountIdProvider.notifier).set(fallback);
      await ref.read(preferencesStoreProvider).writeActiveAccountId(fallback);
    }
  }
}

final accountsProvider =
    NotifierProvider<AccountsNotifier, List<ServerAccount>>(
      AccountsNotifier.new,
    );

/// 当前选中的站点 id。
///
/// 注意这里 **不 watch** accountsProvider：账户增删由 [set] 显式驱动，
/// 否则每次账户变化都会重建本 notifier，把刚写入的 id 冲掉。
class ActiveAccountIdNotifier extends Notifier<String?> {
  @override
  String? build() {
    final store = ref.read(preferencesStoreProvider);
    final stored = store.readActiveAccountId();
    final accounts = ref.read(accountsProvider);
    if (stored != null && accounts.any((a) => a.id == stored)) {
      return stored;
    }
    return accounts.isEmpty ? null : accounts.first.id;
  }

  void set(String? id) {
    state = id;
    unawaited(ref.read(preferencesStoreProvider).writeActiveAccountId(id));
  }
}

final activeAccountIdProvider =
    NotifierProvider<ActiveAccountIdNotifier, String?>(
      ActiveAccountIdNotifier.new,
    );

/// token 失效且自动续期也失败时置位，根路由据此回到登录页。
class SessionExpiredNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void mark() {
    if (!state) {
      state = true;
    }
  }

  void clear() {
    if (state) {
      state = false;
    }
  }
}

final sessionExpiredProvider = NotifierProvider<SessionExpiredNotifier, bool>(
  SessionExpiredNotifier.new,
);

/// token 自动续期。
///
/// OpenList 没有 refresh token 接口，token 过期后只能重新走一次登录。
/// 本地账号保存的是 `alistStaticHash(password)`（不是明文），
/// LDAP 账号的明文密码只在本次进程内保留；SSO 没有可续期凭据。
class TokenRefresher {
  TokenRefresher(
    this._ref, {
    AlistClient Function(String baseUrl)? clientFactory,
  }) : _clientFactory =
           clientFactory ?? ((baseUrl) => AlistClient(baseUrl: baseUrl));

  final Ref _ref;
  final AlistClient Function(String baseUrl) _clientFactory;
  final Map<String, Future<String?>> _inflight = {};
  final Map<String, String> _ldapPasswords = {};

  /// LDAP 登录成功后记住明文密码，供本次运行内自动续期。
  void rememberPassword(String accountId, String password) {
    if (password.isNotEmpty) {
      _ldapPasswords[accountId] = password;
    }
  }

  void forget(String accountId) {
    _ldapPasswords.remove(accountId);
  }

  /// 同一个站点的并发 401 只触发一次登录请求。
  Future<String?> refresh(String accountId, String? expiredToken) {
    final existing = _inflight[accountId];
    if (existing != null) {
      return existing;
    }
    final future = _refresh(accountId, expiredToken);
    _inflight[accountId] = future;
    unawaited(
      future.whenComplete(() {
        _inflight.remove(accountId);
      }),
    );
    return future;
  }

  Future<String?> _refresh(String accountId, String? expiredToken) async {
    ServerAccount? account;
    for (final item in _ref.read(accountsProvider)) {
      if (item.id == accountId) {
        account = item;
        break;
      }
    }
    if (account == null) {
      return null;
    }
    // 另一个并发请求已经换好了 token，直接用新的。
    if (account.token.isNotEmpty && account.token != expiredToken) {
      return account.token;
    }

    final passwordHash = account.passwordHash;
    final ldapPassword = _ldapPasswords[accountId];
    if (passwordHash.isEmpty &&
        (ldapPassword == null || ldapPassword.isEmpty)) {
      _ref.read(sessionExpiredProvider.notifier).mark();
      appLogger.warn('登录', 'token 已失效，且没有可用的自动续期凭据');
      return null;
    }

    final client = _clientFactory(account.baseUrl);
    try {
      final LoginResult result;
      if (passwordHash.isNotEmpty) {
        result = await client.loginHash(
          username: account.username,
          passwordHash: passwordHash,
        );
      } else {
        result = await client.loginLdap(
          username: account.username,
          password: ldapPassword!,
        );
      }
      await _ref
          .read(accountsProvider.notifier)
          .patch(account.id, (old) => old.copyWith(token: result.token));
      _ref.read(sessionExpiredProvider.notifier).clear();
      appLogger.info('登录', 'token 已失效，已自动续期：${account.baseUrl}');
      return result.token;
    } on AlistException catch (error) {
      appLogger.warn('登录', '自动续期失败：${error.message}', detail: error.requestUrl);
      // 网络超时/断网不强制踢回登录页；账号或密码被拒才需要重新登录。
      final code = error.statusCode;
      if (code == 400 || code == 401 || code == 402 || code == 403) {
        _ref.read(sessionExpiredProvider.notifier).mark();
      }
      return null;
    } on Object catch (error) {
      appLogger.warn('登录', '自动续期异常：$error');
      return null;
    } finally {
      client.close();
    }
  }
}

final tokenRefreshProvider = Provider<TokenRefresher>(
  (ref) => TokenRefresher(ref),
);

/// 当前站点；未登录时为 null。
///
/// 同时监听账户列表与选中 id：登录写入账户后即使 id 未被显式更新，
/// 这里也能立刻算出正确站点，避免界面停在登录页。
final activeAccountProvider = Provider<ServerAccount?>((ref) {
  final accounts = ref.watch(accountsProvider);
  final id = ref.watch(activeAccountIdProvider);
  if (accounts.isEmpty) {
    return null;
  }
  if (id != null) {
    for (final account in accounts) {
      if (account.id == id) {
        return account;
      }
    }
  }
  // id 尚未落盘或指向已删除站点时，退回最近使用的一个
  return accounts.first;
});

/// 每个站点一个客户端实例。
///
/// 这里只 watch 站点 id，不 watch token：token 续期时通过 `ref.listen`
/// 原地更新同一个 client，避免正在重试的请求被 provider 重建打断。
final alistClientProvider = Provider<AlistClient?>((ref) {
  final accountId = ref.watch(
    activeAccountProvider.select((account) => account?.id),
  );
  if (accountId == null) {
    return null;
  }
  ServerAccount? account;
  for (final item in ref.read(accountsProvider)) {
    if (item.id == accountId) {
      account = item;
      break;
    }
  }
  if (account == null) {
    return null;
  }
  final client = AlistClient(baseUrl: account.baseUrl)..token = account.token;
  ref.listen(accountsProvider, (previous, next) {
    for (final updated in next) {
      if (updated.id == accountId) {
        if (client.token != updated.token) {
          client.token = updated.token;
        }
        break;
      }
    }
  });
  client.onTokenExpired = (expiredToken) =>
      ref.read(tokenRefreshProvider).refresh(accountId, expiredToken);
  ref.onDispose(client.close);
  return client;
});

// -----------------------------------------------------------------------------
// 站点公开信息
// -----------------------------------------------------------------------------

/// 站点的 `site_title` / `logo` 等公开设置，用于登录页与标题。
final siteSettingsProvider = FutureProvider<Map<String, String>>((ref) async {
  final client = ref.watch(alistClientProvider);
  if (client == null) {
    return const {};
  }
  return client.publicSettings();
});
