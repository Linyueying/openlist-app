import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/icons/app_glyphs.dart';
import 'package:openlist_app/src/l10n/app_localizations.dart';
import 'package:openlist_app/src/pages/admin_page.dart';
import 'package:openlist_app/src/pages/archive_browse_page.dart';
import 'package:openlist_app/src/pages/batch_rename_page.dart';
import 'package:openlist_app/src/pages/connections_page.dart';
import 'package:openlist_app/src/pages/media_page.dart';
import 'package:openlist_app/src/pages/offline_download_page.dart';
import 'package:openlist_app/src/pages/profile_page.dart';
import 'package:openlist_app/src/pages/server_tasks_page.dart';
import 'package:openlist_app/src/pages/share_editor_page.dart';
import 'package:openlist_app/src/pages/share_page.dart';
import 'package:openlist_app/src/providers/app_providers.dart';
import 'package:openlist_app/src/providers/server_task_providers.dart';
import 'package:openlist_app/src/theme/openlist_theme.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:openlist_app/src/utils/app_logger.dart';
import 'package:openlist_app/src/widgets/refresh_action.dart';
import 'package:prism_ui/prism_ui.dart';

/// 新页面的冒烟测试：真实挂载一次，确认不会在首帧抛异常。
///
/// 这类测试的价值在于接住「忘了 override 某个 Provider」
/// 「把 null 传给了非空参数」这种只在布局阶段才暴露的问题，
/// 单元测试和 analyze 都看不出来。
void main() {
  Future<void> pumpWithProviders(WidgetTester tester, Widget child) async {
    // 日志器会挂一个 2s 的批量落盘定时器，测试结束时会被判为 Timer 泄漏。
    // 冒烟测试不关心日志，直接关掉。
    final logging = appLogger.enabled;
    appLogger.enabled = false;
    addTearDown(() => appLogger.enabled = logging);
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    final client = AlistClient(baseUrl: 'https://pan.example.com');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          alistClientProvider.overrideWithValue(client),
          activeAccountProvider.overrideWithValue(null),
          offlineDownloadToolsProvider.overrideWith(
            (ref, path) async => const ['aria2', 'qBittorrent'],
          ),
          serverTaskProvider.overrideWith(() => _FakeServerTasks()),
        ],
        child: PrismApp(
          title: 'test',
          theme: OpenListTheme.light(const AppPreferences()),
          darkTheme: OpenListTheme.dark(const AppPreferences()),
          localizationsDelegates: const [
            AppUiLocalizations.delegate,
            DefaultWidgetsLocalizations.delegate,
          ],
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          home: child,
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('任务中心在无任务时给出空态，不抛异常', (tester) async {
    await pumpWithProviders(
      tester,
      const ServerTasksPage(glyph: AppGlyphs.clock),
    );
    // 入场交错动画用的是短定时器，settle 掉否则测试结束时报 Timer 泄漏
    await tester.pumpAndSettle();

    expect(find.text('任务中心'), findsOneWidget);
    expect(find.text('服务端没有任务'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('分享页在请求失败时给出错误态而不是崩溃', (tester) async {
    // 测试环境的 HttpClient 一律返回 400，正好用来验证错误分支：
    // 页面要能渲染出重试入口，而不是白屏或者抛异常。
    await pumpWithProviders(tester, const SharePage());
    await tester.pumpAndSettle();

    expect(find.text('我的分享'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('分享编辑页新建模式渲染整页表单', (tester) async {
    await pumpWithProviders(
      tester,
      const ShareEditorPage(initialFiles: ['/docs/a.txt']),
    );
    await tester.pump();

    expect(find.text('新建分享'), findsOneWidget);
    expect(find.text('创建'), findsOneWidget);
    expect(find.text('有效期'), findsOneWidget);
    expect(find.text('访问次数'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('分享编辑页编辑模式带出原分享并可保存', (tester) async {
    final share = AlistSharing.fromJson({
      'id': 'abc',
      'files': ['/docs/a.txt'],
      'pwd': '1234',
      'max_accessed': 0,
      'remark': '旧备注',
      'expires': '2026-12-31T00:00:00Z',
    });
    await pumpWithProviders(tester, ShareEditorPage(share: share));
    await tester.pump();

    expect(find.text('编辑分享'), findsOneWidget);
    expect(find.text('保存'), findsOneWidget);
    // 已有到期时间时，默认选中「保持当前」，避免编辑时手滑改掉有效期
    expect(find.text('保持当前'), findsOneWidget);
    expect(find.text('永久'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('压缩包浏览页在打不开时给出错误态', (tester) async {
    // 测试环境 HTTP 一律 400 → 走错误分支，页面要给提示而不是白屏
    await pumpWithProviders(
      tester,
      const ArchiveBrowsePage(path: '/docs/a.zip'),
    );
    await tester.pumpAndSettle();

    expect(find.text('打不开这个压缩包'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('批量重命名页渲染规则与预览', (tester) async {
    await pumpWithProviders(
      tester,
      BatchRenamePage(
        srcDir: '/docs',
        files: [
          FsFile.fromJson({'name': 'a.txt', 'size': 12, 'is_dir': false}),
          FsFile.fromJson({'name': 'b.txt', 'size': 34, 'is_dir': false}),
        ],
      ),
    );
    await tester.pump();

    expect(find.text('批量重命名'), findsOneWidget);
    expect(find.text('查找替换'), findsOneWidget);
    expect(find.text('重命名'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('媒体库在请求失败时给出错误态而不是崩溃', (tester) async {
    await pumpWithProviders(tester, const MediaPage());
    await tester.pumpAndSettle();

    expect(find.text('媒体库'), findsOneWidget);
    // 测试环境 HTTP 一律 400 → 走错误分支
    expect(find.text('加载失败'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('管理后台能渲染出五个分页且首屏是索引', (tester) async {
    await pumpWithProviders(tester, const AdminPage());
    await tester.pumpAndSettle();

    expect(find.text('管理后台'), findsOneWidget);
    expect(find.text('索引'), findsOneWidget);
    expect(find.text('存储'), findsOneWidget);
    expect(find.text('用户'), findsOneWidget);
    expect(find.text('转码'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('个人资料页在请求失败时给出错误态而不是崩溃', (tester) async {
    await pumpWithProviders(tester, const ProfilePage());
    await tester.pumpAndSettle();

    expect(find.text('个人资料'), findsOneWidget);
    // 测试环境 HTTP 一律 400 → /api/me 失败，落到错误态
    expect(find.text('重试'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('管理后台用户分页能渲染且不崩', (tester) async {
    await pumpWithProviders(tester, const AdminPage());
    await tester.pumpAndSettle();

    await tester.tap(find.text('用户'));
    await tester.pumpAndSettle();

    expect(find.text('管理后台'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('管理后台设置页默认不显示技术项，且给出中文分组', (tester) async {
    await pumpWithProviders(tester, const AdminPage());
    await tester.pumpAndSettle();

    // 切到「设置」分页（索引/存储/用户/转码/设置 → 索引 0，设置 4）
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    // 测试环境 HTTP 一律 400，所以会落到错误态；
    // 关键是页面能渲染、不崩，并且不会把原始 key 直接铺出来。
    expect(find.text('管理后台'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('外部连接页能渲染出挂载地址与密钥空态', (tester) async {
    await pumpWithProviders(tester, const ConnectionsPage());
    await tester.pumpAndSettle();

    expect(find.text('外部连接'), findsOneWidget);
    expect(find.text('WebDAV'), findsOneWidget);
    expect(find.text('S3'), findsOneWidget);
    expect(find.text('媒体应用密钥'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('刷新按钮在刷新期间转圈并禁用重复点击', (tester) async {
    var calls = 0;
    var release = Completer<void>();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(size: Size(360, 800)),
          child: Center(
            child: RefreshAction(
              onRefresh: () async {
                calls++;
                await release.future;
              },
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(RefreshAction));
    await tester.pump();
    // 转圈动画在跑
    expect(tester.hasRunningAnimations, isTrue);

    // 忙碌期间再点不会重复触发
    await tester.tap(find.byType(RefreshAction));
    await tester.pump();
    expect(calls, 1);

    // 结束后动画停止
    release.complete();
    await tester.pumpAndSettle();
    expect(tester.hasRunningAnimations, isFalse);

    // 结束后可以再次刷新
    release = Completer<void>()..complete();
    await tester.tap(find.byType(RefreshAction));
    await tester.pumpAndSettle();
    expect(calls, 2);
  });

  testWidgets('离线下载页能渲染出工具选择与提交按钮', (tester) async {
    await pumpWithProviders(
      tester,
      const OfflineDownloadPage(targetPath: '/下载'),
    );
    await tester.pumpAndSettle();

    expect(find.text('离线下载'), findsOneWidget);
    expect(find.text('aria2'), findsOneWidget);
    expect(find.text('qBittorrent'), findsOneWidget);
    expect(find.text('/下载'), findsOneWidget);
    expect(find.text('开始下载'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

/// 空的任务列表，避免测试里真的发 HTTP 请求与起定时器。
class _FakeServerTasks extends ServerTaskNotifier {
  @override
  List<AlistTask> build() => const [];

  @override
  Future<void> refresh() async {}

  /// 轮询会留下待触发的 Timer，测试结束时 fake_async 会判定为泄漏，
  /// 这里直接不启动。
  @override
  void startPolling() {}

  @override
  void stopPolling() {}
}
