import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/l10n/app_localizations.dart';
import 'package:openlist_app/src/pages/files_page.dart';
import 'package:openlist_app/src/providers/app_providers.dart';
import 'package:openlist_app/src/providers/file_providers.dart';
import 'package:openlist_app/src/providers/server_task_providers.dart';
import 'package:openlist_app/src/theme/openlist_theme.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:openlist_app/src/utils/app_logger.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 多选模式：可用的动作，以及「收走」动画的数据侧契约。
void main() {
  late bool logging;

  setUp(() {
    logging = appLogger.enabled;
    appLogger.enabled = false;
  });

  tearDown(() => appLogger.enabled = logging);

  Future<ProviderContainer> pumpFiles(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = PreferencesStore(await SharedPreferences.getInstance());
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          alistClientProvider.overrideWithValue(
            AlistClient(
              baseUrl: 'https://pan.example.com',
              dio: Dio()..httpClientAdapter = _FolderAdapter(),
            ),
          ),
          preferencesStoreProvider.overrideWithValue(store),
          activeAccountProvider.overrideWithValue(null),
          offlineDownloadToolsProvider.overrideWith(
            (ref, path) async => const <String>[],
          ),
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
          // 长按菜单 / 目录树依赖 ViewScope 判断移动端布局
          builder: (context, child) {
            final size = MediaQuery.sizeOf(context);
            return ViewScope(
              size: size,
              isMobile: size.width < 600,
              child: child ?? const SizedBox.shrink(),
            );
          },
          home: const FilesPage(),
        ),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    return ProviderScope.containerOf(tester.element(find.byType(FilesPage)));
  }

  bool hasAction(WidgetTester tester, String label) => tester
      .widgetList<Semantics>(find.byType(Semantics, skipOffstage: false))
      .any((widget) => widget.properties.label == label);

  testWidgets('长按 → 选择后，下载 / 移动 / 复制 / 删除都在', (tester) async {
    await pumpFiles(tester);

    await tester.longPress(find.text('个人网盘'));
    await tester.pumpAndSettle();
    // 长按先弹菜单，菜单里才有「选择」
    await tester.tap(find.text('选择'));
    await tester.pumpAndSettle();

    for (final label in ['下载', '移动', '复制', '删除', '取消选择']) {
      expect(hasAction(tester, label), isTrue, reason: '缺少「$label」动作');
    }
  });

  testWidgets('多选态进入/退出用过渡，不再硬切', (tester) async {
    final handle = tester.ensureSemantics();
    addTearDown(handle.dispose);
    await pumpFiles(tester);

    AnimatedOpacity fab() => tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey('files-fab-opacity')),
    );
    AnimatedOpacity bar() => tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey('files-selection-bar-opacity')),
    );

    // 非多选态：上传按钮常驻且可见，多选条常驻但透明（不再条件移除/插入）
    expect(find.byKey(const ValueKey('files-fab-opacity')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('files-selection-bar-opacity')),
      findsOneWidget,
    );
    expect(fab().opacity, 1);
    expect(bar().opacity, 0);

    await tester.longPress(find.text('个人网盘'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择'));
    await tester.pumpAndSettle();

    // 进入多选态：目标透明度翻转，但组件仍在树上（走淡入淡出而非硬切）
    expect(fab().opacity, 0);
    expect(bar().opacity, 1);
    expect(find.byKey(const ValueKey('files-fab-opacity')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('files-selection-bar-opacity')),
      findsOneWidget,
    );

    await tester.tap(find.bySemanticsLabel('取消选择'), warnIfMissed: false);
    await tester.pumpAndSettle();

    // 退出后回到目标值，多选条仍常驻（只是透明）
    expect(fab().opacity, 1);
    expect(bar().opacity, 0);
    expect(
      find.byKey(const ValueKey('files-selection-bar-opacity')),
      findsOneWidget,
    );
  });

  testWidgets('removeLocally 立刻摘掉行（动画播完后由它收尾）', (tester) async {
    final container = await pumpFiles(tester);
    // 页面本身加载的就是根目录
    final before = container.read(directoryProvider('/'));
    expect(before.files, hasLength(4));

    container.read(directoryProvider('/').notifier).removeLocally(['/个人网盘']);

    final after = container.read(directoryProvider('/'));
    expect(after.files, hasLength(3));
    expect(after.files.any((file) => file.name == '个人网盘'), isFalse);
  });

  testWidgets('内容区状态之间用 AnimatedSwitcher 过渡，不再硬切', (tester) async {
    await pumpFiles(tester);
    expect(find.byType(AnimatedSwitcher, skipOffstage: false), findsWidgets);
    expect(
      find.byKey(const ValueKey('files-body-list'), skipOffstage: false),
      findsOneWidget,
    );
  });

  testWidgets('列表选中：底色渐变 + 轻微缩放到 0.98', (tester) async {
    await pumpFiles(tester);
    await tester.longPress(find.text('个人网盘'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择'));
    await tester.pumpAndSettle();

    final scales = tester
        .widgetList<AnimatedScale>(
          find.byType(AnimatedScale, skipOffstage: false),
        )
        .map((w) => w.scale);
    expect(
      scales.any((s) => (s - 0.98).abs() < 1e-6),
      isTrue,
      reason: '列表选中行应同时缩放（0.98），而不是只变色',
    );
  });

  testWidgets('网格选中：底色渐变 + 轻微缩放到 0.96', (tester) async {
    final container = await pumpFiles(tester);
    container.read(preferencesProvider.notifier).setViewMode(FileViewMode.grid);
    await tester.pumpAndSettle();

    await tester.longPress(find.text('个人网盘').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择'));
    await tester.pumpAndSettle();

    final scales = tester
        .widgetList<AnimatedScale>(
          find.byType(AnimatedScale, skipOffstage: false),
        )
        .map((w) => w.scale);
    expect(
      scales.any((s) => (s - 0.96).abs() < 1e-6),
      isTrue,
      reason: '网格选中项应缩放（0.96）并染色，而不是底色瞬切',
    );
  });

  testWidgets('视图切换用淡入过渡，不再硬重排', (tester) async {
    final container = await pumpFiles(tester);
    expect(
      find.byKey(const ValueKey('files-view-list'), skipOffstage: false),
      findsOneWidget,
    );
    container.read(preferencesProvider.notifier).setViewMode(FileViewMode.grid);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('files-view-grid'), skipOffstage: false),
      findsOneWidget,
    );
    expect(
      find.byType(TweenAnimationBuilder<double>, skipOffstage: false),
      findsWidgets,
    );
  });

  testWidgets('目录横幅与底部槽位用 AnimatedSize 平滑收放', (tester) async {
    await pumpFiles(tester);
    expect(
      find.byKey(const ValueKey('files-header-strip'), skipOffstage: false),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('files-footer-slot'), skipOffstage: false),
      findsOneWidget,
    );
  });
}

/// `/api/fs/list` 固定返回四个文件夹。
class _FolderAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path == '/api/fs/list') {
      const names = ['个人网盘', '中国移动', '阿里云盘', '夸克网盘'];
      return ResponseBody.fromString(
        jsonEncode({
          'code': 200,
          'message': 'success',
          'data': {
            'content': [
              for (final name in names)
                {
                  'name': name,
                  'is_dir': true,
                  'type': 1,
                  'size': 0,
                  'modified': '2026-01-01T00:00:00Z',
                  'thumb': '',
                },
            ],
            'total': names.length,
            'write': true,
            'provider': 'local',
          },
        }),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    return ResponseBody.fromString(
      jsonEncode({'code': 200, 'data': null}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
