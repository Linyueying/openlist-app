import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/icons/app_glyphs.dart';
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

/// 回归：文件页「更多 → 排序」菜单点**一次**就该打勾。
///
/// 曾经的 bug 有两层原因，缺一不可：
/// 1. `prism_ui` 的 `keepsOpen` 项在外层已给 `checked` 时又翻转一次本地状态；
/// 2. 菜单是一棵独立路由树，只在打开时建一次，读的是父页面传来的偏好快照。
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
          // 弹出菜单依赖 ViewScope 判断移动端布局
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
    await tester.pump(const Duration(milliseconds: 50));
    return ProviderScope.containerOf(
      tester.element(find.byType(FilesPage).first),
    );
  }

  /// 菜单里某一行的勾：`_isChecked` 为真才画 check 图标。
  Finder checkIn(String label) {
    // 每一行的结构是 Row[icon, Expanded(label), 勾]，所以取该文字所在的
    // 最内层 Row，再在它下面找勾。
    final rows = find.ancestor(
      of: find.text(label),
      matching: find.byType(Row),
    );
    return find.descendant(
      of: rows.first,
      matching: find.byWidgetPredicate(
        (widget) => widget is GlyphIcon && widget.glyph == AppGlyphs.check,
      ),
    );
  }

  Future<void> openSortMenu(WidgetTester tester) async {
    // 顶部「更多」按钮：取位置最靠上的那个（行内也有同名图标）
    final moreIcons = find.byWidgetPredicate(
      (widget) => widget is GlyphIcon && widget.glyph == AppGlyphs.more,
    );
    var topmost = tester.getTopLeft(moreIcons.first);
    var target = moreIcons.first;
    for (final element in moreIcons.evaluate()) {
      final finder = find.byElementPredicate((e) => identical(e, element));
      final origin = tester.getTopLeft(finder);
      if (origin.dy < topmost.dy) {
        topmost = origin;
        target = finder;
      }
    }
    await tester.tap(target);
    await tester.pumpAndSettle();
    await tester.tap(find.text(AppStrings.sortBy));
    await tester.pumpAndSettle();
  }

  testWidgets('排序菜单点一次就打勾，且只勾一项', (tester) async {
    final container = await pumpFiles(tester);

    await openSortMenu(tester);

    // ① 同一份打开着的菜单里连续换字段
    await tester.tap(find.text(AppStrings.sortSize).last);
    await tester.pump(const Duration(milliseconds: 16));
    expect(container.read(preferencesProvider).sortField.name, 'size');
    expect(checkIn(AppStrings.sortSize), findsOneWidget, reason: '点一次就得打勾');
    expect(checkIn(AppStrings.sortName), findsNothing, reason: '旧的勾要摘掉');

    await tester.tap(find.text(AppStrings.sortModified).last);
    await tester.pump(const Duration(milliseconds: 16));
    expect(container.read(preferencesProvider).sortField.name, 'modified');
    expect(checkIn(AppStrings.sortModified), findsOneWidget);
    expect(checkIn(AppStrings.sortSize), findsNothing);

    // ② 关掉菜单再打开：勾选要落在新字段上
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    await openSortMenu(tester);
    expect(checkIn(AppStrings.sortModified), findsOneWidget);
    expect(checkIn(AppStrings.sortName), findsNothing);
    await tester.pumpAndSettle();
  });
}

class _FolderAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path == '/api/fs/list') {
      return ResponseBody.fromString(
        jsonEncode({
          'code': 200,
          'message': 'success',
          'data': {
            'content': [
              {
                'name': 'a.mp4',
                'is_dir': false,
                'type': 2,
                'size': 1024,
                'modified': '2026-01-01T00:00:00Z',
                'thumb': '',
              },
              {
                'name': 'b.zip',
                'is_dir': false,
                'type': 0,
                'size': 2048,
                'modified': '2026-02-01T00:00:00Z',
                'thumb': '',
              },
            ],
            'total': 2,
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
      jsonEncode({'code': 404, 'message': 'not found', 'data': null}),
      404,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
