import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../icons/app_glyphs.dart';
import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/login_providers.dart';
import '../theme/openlist_theme.dart';
import '../widgets/motion.dart';
import '../widgets/tab_active_scope.dart';
import 'files_page.dart';
import 'login_page.dart';
import 'media_page.dart';
import 'server_tasks_page.dart';
import 'settings_page.dart';
import 'transfers_page.dart';

/// 应用根。选择登录页 / 主界面，并把主题偏好喂给 prism_ui。
class OpenListApp extends ConsumerWidget {
  const OpenListApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preferences = ref.watch(preferencesProvider);
    return PrismApp(
      title: AppStrings.appName,
      theme: OpenListTheme.light(preferences),
      darkTheme: OpenListTheme.dark(preferences),
      themeMode: OpenListTheme.mode(preferences),
      // 液态玻璃：prism_ui 的招牌效果，Dock 与工具栏走它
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

class _Root extends ConsumerWidget {
  const _Root();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final signedIn = ref.watch(isSignedInProvider);
    final accounts = ref.watch(accountsProvider);
    // 有账户时说明持久化已经就绪
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 320),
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

/// 主壳层：内容区 + 悬浮玻璃 Dock，完全照搬 FlClash 的页面结构。
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  var _index = 0;

  /// 四个页签的图标与文案。
  ///
  /// 图标语义必须一眼可读，不要复用别处的图标：
  /// - 文件 → 文件夹（不是房子，房子在 28dp 闭合后像向上箭头）
  /// - 任务 → 时钟（服务端后台任务，「最近访问」已下线，这个位置让给任务中心）
  /// - 传输 → 上下双向箭头（不是云，云是存储而不是传输）
  /// - 设置 → 齿轮
  ///
  /// 「最近访问」页签已移除：它只是本地记录的目录历史，
  /// 信息密度低、和文件页重复，占用一个主入口不划算。
  /// 现在简化为文件页的「书签」（不再自动记录访问历史）。
  static const _destinations = [
    (glyph: AppGlyphs.files, label: AppStrings.files),
    (glyph: AppGlyphs.video, label: '媒体'),
    (glyph: AppGlyphs.clock, label: '任务'),
    (glyph: AppGlyphs.transfers, label: AppStrings.transfers),
    (glyph: AppGlyphs.gear, label: AppStrings.settings),
  ];

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final isMobile = ViewScope.isMobileOf(context);
    final pages = [
      const FilesPage(),
      const MediaPage(),
      ServerTasksPage(glyph: _destinations[2].glyph),
      TransfersPage(glyph: _destinations[3].glyph),
      const SettingsPage(),
    ];

    return Surface(
      color: SurfaceLevel.page.colorOf(colorScheme),
      child: Stack(
        children: [
          Positioned.fill(
            child: BottomInsetScope(
              inset: isMobile ? NavigationDock.insetOf(context) : 0,
              // KeepScope 保住每个 tab 的滚动位置与状态，
              // 和 FlClash 切页不重置的做法一致
              child: KeepScope(
                child: TickerMode(
                  enabled: true,
                  child: _AnimatedIndexedStack(
                    index: _index,
                    duration: context.motionDuration(
                      const Duration(milliseconds: 160),
                    ),
                    children: [
                      for (final (i, page) in pages.indexed)
                        _PageLayer(active: i == _index, child: page),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (isMobile)
            PositionedDirectional(
              start: 0,
              end: 0,
              bottom: 0,
              child: _Dock(
                destinations: _destinations,
                selectedIndex: _index,
                onSelected: (index) => setState(() => _index = index),
              ),
            ),
        ],
      ),
    );
  }
}

/// 切换页签时做一次「淡出—换页—淡入」，避免 IndexedStack 瞬间硬切。
///
/// 仍用单实例 IndexedStack 承载全部子页（保持各 tab 的滚动位置与状态），
/// 过渡只改整块内容的透明度/缩放，不重建子树、也不引入第二份页面。
class _AnimatedIndexedStack extends StatefulWidget {
  const _AnimatedIndexedStack({
    required this.index,
    required this.children,
    required this.duration,
  });

  final int index;
  final List<Widget> children;
  final Duration duration;

  @override
  State<_AnimatedIndexedStack> createState() => _AnimatedIndexedStackState();
}

class _AnimatedIndexedStackState extends State<_AnimatedIndexedStack>
    with SingleTickerProviderStateMixin {
  late int _shownIndex = widget.index;
  late final _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
    value: 1,
  );
  var _token = 0;

  @override
  void didUpdateWidget(covariant _AnimatedIndexedStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index != _shownIndex) {
      _run();
    }
  }

  Future<void> _run() async {
    final token = ++_token;
    try {
      await _controller
          .animateTo(0, duration: widget.duration, curve: Curves.easeInCubic)
          .orCancel;
    } catch (_) {
      return;
    }
    if (!mounted || token != _token) {
      return;
    }
    // 淡出期间用户可能又点了别的页签，这里以最新的 widget.index 为准。
    if (widget.index != _shownIndex) {
      setState(() => _shownIndex = widget.index);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || token != _token) {
        return;
      }
    }
    try {
      await _controller
          .animateTo(1, duration: widget.duration, curve: Curves.easeOutCubic)
          .orCancel;
    } catch (_) {
      return;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _controller,
      child: ScaleTransition(
        // 极轻微缩放入场，掩盖淡出到淡入之间的空档，不喧宾夺主。
        scale: Tween<double>(begin: 0.985, end: 1).animate(_controller),
        child: IndexedStack(index: _shownIndex, children: widget.children),
      ),
    );
  }
}

/// 非激活的 tab 保持构建，但不跟随键盘焦点。
class _PageLayer extends StatelessWidget {
  const _PageLayer({required this.active, required this.child});

  final bool active;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TabActiveScope(
      active: active,
      child: ExcludeFocus(excluding: !active, child: child),
    );
  }
}

/// 玻璃 Dock。带按压缩放。
class _Dock extends StatelessWidget {
  const _Dock({
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
  });

  final List<({Glyph glyph, String label})> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          NavigationDock(
            destinations: [
              for (final destination in destinations)
                NavigationDockDestination(
                  glyph: destination.glyph,
                  label: destination.label,
                ),
            ],
            selectedIndex: selectedIndex,
            onSelected: onSelected,
          ),
        ],
      ),
    );
  }
}
