import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import 'src/pages/home_shell.dart';
import 'src/pages/login_page.dart';
import 'src/l10n/app_localizations.dart';
import 'src/providers/app_providers.dart';
import 'src/providers/login_providers.dart';
import 'src/providers/transfer_providers.dart';
import 'src/theme/openlist_theme.dart';
import 'src/theme/preferences.dart';
import 'src/utils/app_logger.dart';
import 'src/utils/player_kernel.dart';
import 'src/utils/transfer_channel.dart';
import 'src/widgets/app_feedback.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 播放内核换成 fvp（FFmpeg）：必须在任何 VideoPlayerController 之前注册，
  // 否则第一个打开的视频仍然走系统 ExoPlayer，MKV/RMVB/APE 这些照旧放不出声。
  PlayerKernel.install();

  // 偏好与账户必须在第一帧之前读到，
  // 否则已登录用户会先闪一下登录页。
  final store = await PreferencesStore.load();

  // 日志：默认关闭，按用户偏好恢复；关闭时不绑定也不写任何内容
  appLogger.enabled = store.readPreferences().logEnabled;
  await appLogger.attach();
  appLogger.info('应用', '启动 OpenList v$appVersion');

  // 「最近访问」页签已下线，顺手清掉旧版本留下的记录
  unawaited(
    store.purgeLegacyRecentPaths(
      store.readAccounts().map((account) => account.id),
    ),
  );

  runApp(
    ProviderScope(
      overrides: [preferencesStoreProvider.overrideWithValue(store)],
      child: const OpenListApp(),
    ),
  );
}

/// 应用根：把偏好翻译成 prism_ui 主题，并在登录页 / 主界面之间切换。
class OpenListApp extends ConsumerStatefulWidget {
  const OpenListApp({super.key});

  @override
  ConsumerState<OpenListApp> createState() => _OpenListAppState();
}

class _OpenListAppState extends ConsumerState<OpenListApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 传输队列是「有活就拉前台服务」的，这里只是确保它被实例化，
    // 这样通知栏的「全部取消」即使 App 从后台被唤醒也能被接住
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      ref.read(transferProvider.notifier);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      // 进后台/被系统回收前把队列落盘：done 只在内存里 100ms 合并刷新，
      // 不主动 flush 会让重启后的记录退回上一次状态变更时的字节数。
      unawaited(ref.read(transferProvider.notifier).flushQueue());
      return;
    }
    // 回到前台时补一份通知权限申请：Android 13+ 首次安装时
    // 直接弹权限框会被系统压制，放在这里更可靠
    unawaited(_ensureNotificationPermission());
  }

  Future<void> _ensureNotificationPermission() async {
    final enabled = await transferNotifications.notificationsEnabled();
    if (!enabled) {
      await transferNotifications.requestNotificationPermission();
    }
  }

  @override
  Widget build(BuildContext context) {
    final preferences = ref.watch(preferencesProvider);
    return PrismApp(
      navigatorKey: appNavigatorKey,
      title: 'OpenList',
      theme: OpenListTheme.light(preferences),
      darkTheme: OpenListTheme.dark(preferences),
      themeMode: OpenListTheme.mode(preferences),
      // 液态玻璃是 prism_ui 的招牌效果，Dock 与悬浮头都走它
      liquidGlass: LiquidGlassQuality.standard,
      localizationsDelegates: const [
        AppUiLocalizations.delegate,
        DefaultWidgetsLocalizations.delegate,
      ],
      supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
      locale: const Locale('zh', 'CN'),
      debugShowCheckedModeBanner: false,
      builder: (context, child) {
        final size = MediaQuery.sizeOf(context);
        return ViewScope(
          size: size,
          isMobile: size.width < 600,
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: const _Root(),
    );
  }
}

/// 登录态路由：有账户进主界面，没有进登录页。
class _Root extends ConsumerWidget {
  const _Root();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final signedIn = ref.watch(isSignedInProvider);
    final accounts = ref.watch(accountsProvider);
    ref.listen<bool>(sessionExpiredProvider, (previous, next) {
      if (next) {
        // 会话过期时关掉深层的详情/管理页，别让登录页被压在栈底。
        appNavigatorKey.currentState?.popUntil((route) => route.isFirst);
      }
    });
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 340),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      child: signedIn
          ? const HomeShell(key: ValueKey('home'))
          : LoginPage(
              key: const ValueKey('login'),
              hasSavedAccounts: accounts.isNotEmpty,
            ),
    );
  }
}
