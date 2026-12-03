import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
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
import 'package:openlist_app/src/widgets/motion.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 目录是页面内的栈，不是路由：系统返回键必须先退一级目录，
/// 不能直接把 APP 退掉；退的时候要播一段像样的转场。

/// 挂载文件页并进入 `/电影/科幻`，返回 provider 容器。
Future<ProviderContainer> _pumpFilesPage(
  WidgetTester tester, {
  _FakeDirectoryAdapter? adapter,
}) async {
  adapter ??= _FakeDirectoryAdapter();
  final logging = appLogger.enabled;
  appLogger.enabled = false;
  addTearDown(() => appLogger.enabled = logging);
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
            dio: Dio()..httpClientAdapter = adapter,
          ),
        ),
        activeAccountProvider.overrideWithValue(null),
        preferencesStoreProvider.overrideWithValue(store),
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
        home: const FilesPage(),
      ),
    ),
  );
  await tester.pump();

  final container = ProviderScope.containerOf(
    tester.element(find.byType(FilesPage).first),
  );
  container.read(navigationStackProvider.notifier).enter('/电影');
  await tester.pump();
  await _settle(tester);
  container.read(navigationStackProvider.notifier).enter('/电影/科幻');
  await tester.pump();
  return container;
}

/// 转场弹簧约 270–295ms 落定，ticker 第一帧才开始计时，
/// 所以推几帧、每帧 80ms，推到弹簧停稳为止。
Future<void> _finishTransition(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
  await tester.pump();
}

/// 向 Flutter 预测性返回平台通道发送事件，端到端覆盖 Android 系统手势链路。
Future<void> _sendBackGesture(
  WidgetTester tester,
  String method, [
  Map<String, Object?>? arguments,
]) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.backGesture.name,
    SystemChannels.backGesture.codec.encodeMethodCall(
      MethodCall(method, arguments),
    ),
    (_) {},
  );
}

/// 目录加载用的是零延迟定时器，收尾时多推几帧让它落地。
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('目录首批超时后可重试，等待时只保留原加载动画', (tester) async {
    const path = '/电影/科幻';
    final pending = Completer<void>();
    final adapter = _FakeDirectoryAdapter(
      folders: const {path: ['visible.mkv']},
      fileNames: const {'visible.mkv'},
      paginatedPaths: const {path},
      blockedPath: path,
      blockedResponse: pending.future,
    );
    final container = await _pumpFilesPage(tester, adapter: adapter);
    await _settle(tester);
    expect(adapter.pages[path], [1]);
    expect(find.byType(ActivityIndicator), findsOneWidget);
    expect(find.text('正在读取目录首批文件…'), findsNothing);

    await tester.pump(const Duration(minutes: 2));
    await _settle(tester);
    expect(find.text('读取目录超时，请重试'), findsOneWidget);
    expect(adapter.cancelled, isTrue);
    expect(adapter.pages[path], [1]);

    pending.complete();
    await tester.tap(find.text('重试'));
    await _settle(tester);
    expect(adapter.pages[path], [1, 1]);
    expect(container.read(directoryProvider(path)).error, isNull);
    expect(find.text('visible.mkv'), findsOneWidget);
  });

  testWidgets('加载更多首批被隐藏过滤时自动请求后续可见文件', (tester) async {
    const path = '/电影/科幻';
    final adapter = _FakeDirectoryAdapter(
      folders: {
        path: [
          for (var i = 0; i < 30; i++) '.hidden-$i',
          'visible-movie.mkv',
        ],
      },
      fileNames: const {'visible-movie.mkv'},
      paginatedPaths: const {path},
    );
    final container = await _pumpFilesPage(tester, adapter: adapter);
    await _settle(tester);
    await _settle(tester);
    await _settle(tester);
    expect(adapter.pages[path], [1, 2]);
    expect(container.read(directoryProvider(path)).files, hasLength(31));
    expect(find.text('visible-movie.mkv'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('加载更多首批不足一屏时，布局后续页不依赖用户滑动', (tester) async {
    const path = '/电影/科幻';
    final adapter = _FakeDirectoryAdapter(
      folders: const {path: ['visible-a.mkv', 'visible-b.mkv']},
      fileNames: const {'visible-a.mkv', 'visible-b.mkv'},
      paginatedPaths: const {path},
      pageLimit: 1,
    );
    await _pumpFilesPage(tester, adapter: adapter);
    await _settle(tester);
    await _settle(tester);
    await _settle(tester);
    expect(adapter.pages[path], [1, 2]);
    expect(find.text('visible-b.mkv'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('返回键先退上一级目录，而不是退出 APP', (tester) async {
    final container = await _pumpFilesPage(tester);
    expect(container.read(navigationStackProvider), ['/', '/电影', '/电影/科幻']);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await _finishTransition(tester);
    expect(container.read(navigationStackProvider), ['/', '/电影']);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await _finishTransition(tester);
    expect(container.read(navigationStackProvider), ['/']);

    await _settle(tester);
  });

  testWidgets('转场时底页立刻是上一级，滑出去的是幽灵页', (tester) async {
    final container = await _pumpFilesPage(tester);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    // 退栈在转场开始前就完成了：底下的真实页面已经是上一级，
    // 不需要等动画结束才换内容，也就不会出现空白闪跳。
    expect(container.read(navigationStackProvider), ['/', '/电影']);
    expect(find.text('个人网盘'), findsOneWidget);

    // 滑出去的是「刚离开的那一页」的幽灵副本。
    expect(
      find.byWidgetPredicate(
        (widget) => widget is FilesPage && widget.previewPath == '/电影/科幻',
      ),
      findsOneWidget,
    );

    await _finishTransition(tester);
    // 动画结束后幽灵消失，只剩真实页面。
    expect(
      find.byWidgetPredicate(
        (widget) => widget is FilesPage && widget.previewPath != null,
      ),
      findsNothing,
    );

    await _settle(tester);
  });

  testWidgets('转场期间真实页面不重建，随卡片向左让出视差', (tester) async {
    await _pumpFilesPage(tester);
    // 树序：底层真实页面在前，幽灵页在后。
    final liveHeader = find
        .byType(FloatingHeaderBody, skipOffstage: false)
        .first;
    final anchor = tester.element(liveHeader);
    final restAt = tester.getTopLeft(liveHeader);

    await tester.binding.handlePopRoute();
    await tester.pump();
    // ticker 第一帧只用来对时（elapsed 为 0），再推一帧才真的走。
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump(const Duration(milliseconds: 60));

    expect(
      identical(tester.element(liveHeader), anchor),
      isTrue,
      reason: '转场期间真实页面不能被重新挂载',
    );
    expect(
      tester.getTopLeft(liveHeader).dx,
      lessThan(restAt.dx - 1),
      reason: '和卡片路由一样：下层往左让出 30% 屏宽做视差',
    );

    // 动的是幽灵页：它作为一张卡片离开原位向右滑。
    final ghost = find.byWidgetPredicate(
      (widget) => widget is FilesPage && widget.previewPath != null,
      skipOffstage: false,
    );
    expect(tester.getTopLeft(ghost).dx, greaterThan(restAt.dx + 1));
    // 卡片带圆角裁切：屏幕圆角在测试环境里是 0，但裁切层必须存在。
    expect(
      find.ancestor(
        of: ghost,
        matching: find.byType(ClipRSuperellipse, skipOffstage: false),
      ),
      findsOneWidget,
      reason: '滑出去的是一张卡片，不是一块整屏矩形',
    );

    // 幽灵页必须自带不透明底色：否则滑出去时是半透明的，
    // 底下那页的悬浮头会透上来，看起来就是「控件跟着动」的重影。
    expect(
      find.ancestor(
        of: ghost,
        matching: find.byWidgetPredicate(
          (widget) => widget is ColoredBox && widget.color.a == 1.0,
          skipOffstage: false,
        ),
      ),
      findsWidgets,
      reason: '卡片需要不透明底色，转场期间不能透出底页',
    );

    await _finishTransition(tester);
    // 落定后下层回到原位，不留视差。
    expect(
      tester.getTopLeft(liveHeader).dx,
      moreOrLessEquals(restAt.dx, epsilon: 0.5),
    );
    await _settle(tester);
  });

  testWidgets('转场期间底页列表一直在，不会先闪空状态', (tester) async {
    final adapter = _FakeDirectoryAdapter();
    await _pumpFilesPage(tester, adapter: adapter);
    await _settle(tester);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    // 整个转场过程中，四个文件夹都在底页上，不需要等动画结束。
    expect(find.text('个人网盘'), findsOneWidget);
    expect(find.text('中国移动'), findsOneWidget);

    await _finishTransition(tester);
    expect(find.text('个人网盘'), findsOneWidget);

    await _settle(tester);
  });

  testWidgets('幽灵页直接渲染最终帧，不挂入场动效（TickerMode 关闭时不会停在透明）', (tester) async {
    // 幽灵页挂在两层 TickerMode(enabled:false) 下，若还包着 StaggeredFadeIn，
    // 它的控制器不会推进、首屏行永远停在 opacity 0，滑出的卡片就是空白的。
    final adapter = _FakeDirectoryAdapter(
      folders: const {
        '/电影': ['个人网盘', '中国移动', '阿里云盘', '夸克网盘'],
        '/电影/科幻': ['星际穿越', '盗梦空间'],
      },
    );
    await _pumpFilesPage(tester, adapter: adapter);
    await _settle(tester);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    final ghost = find.byWidgetPredicate(
      (widget) => widget is FilesPage && widget.previewPath == '/电影/科幻',
      skipOffstage: false,
    );
    expect(ghost, findsOneWidget);

    expect(
      find.descendant(
        of: ghost,
        matching: find.byType(StaggeredFadeIn, skipOffstage: false),
        skipOffstage: false,
      ),
      findsNothing,
      reason: '幽灵页不能挂入场动效，否则 TickerMode 关闭时控制器不动、行停在透明',
    );
    // 不只是「没有动画」，内容本身必须在幽灵页里渲染出来。
    expect(
      find.descendant(
        of: ghost,
        matching: find.text('星际穿越'),
        skipOffstage: false,
      ),
      findsOneWidget,
    );

    await _finishTransition(tester);
    await _settle(tester);
  });

  testWidgets('边缘拖动跟手，取消后保留目录，再拖动可退一级', (tester) async {
    final container = await _pumpFilesPage(tester);
    await _settle(tester);
    final liveHeader = find.byType(FloatingHeaderBody).first;
    final liveElement = tester.element(liveHeader);
    final start = tester.getTopLeft(liveHeader);

    final cancelled = await tester.startGesture(const Offset(10, 350));
    await cancelled.moveBy(const Offset(90, 0));
    await tester.pump();

    expect(container.read(currentPathProvider), '/电影/科幻');
    expect(find.text('个人网盘'), findsOneWidget);
    final movedHeader = find.byElementPredicate(
      (element) => identical(element, liveElement),
    );
    expect(tester.getTopLeft(movedHeader).dx, greaterThan(start.dx));

    await cancelled.cancel();
    await _finishTransition(tester);
    expect(container.read(currentPathProvider), '/电影/科幻');
    expect(find.text('个人网盘'), findsNothing);

    final committed = await tester.startGesture(const Offset(10, 350));
    await committed.moveBy(const Offset(160, 0));
    await tester.pump();
    expect(container.read(currentPathProvider), '/电影/科幻');
    await committed.up();
    await _finishTransition(tester);
    expect(container.read(navigationStackProvider), ['/', '/电影']);
    expect(find.text('个人网盘'), findsOneWidget);
    await _settle(tester);
  });

  for (final view in FileViewMode.values) {
    testWidgets('${view.name} 长按可混选文件与文件夹', (tester) async {
      final container = await _pumpFilesPage(
        tester,
        adapter: _FakeDirectoryAdapter(
          folders: const {
            '/电影/科幻': ['待归档', '星际穿越.mkv'],
          },
          fileNames: const {'星际穿越.mkv'},
        ),
      );
      container.read(preferencesProvider.notifier).setViewMode(view);
      await _settle(tester);

      await tester.longPress(find.text('待归档'));
      await _settle(tester);
      expect(find.text('已选 1 项'), findsOneWidget);
      expect(container.read(currentPathProvider), '/电影/科幻');

      await tester.tap(find.text('星际穿越.mkv'));
      await _settle(tester);
      expect(find.text('已选 2 项'), findsOneWidget);
      expect(container.read(currentPathProvider), '/电影/科幻');

      await tester.longPress(find.text('待归档'));
      await _settle(tester);
      expect(find.text('已选 1 项'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(find.text('已选 1 项'), findsNothing);
      expect(container.read(currentPathProvider), '/电影/科幻');
    });
  }

  group('shouldRevealRow：入场只在窗口内一次，滚动重挂载不再重播', () {
    test('窗口关闭（revealStart = -1）时任何 index 都不动画', () {
      for (final i in [0, 1, 12, 23, 24, 100]) {
        expect(shouldRevealRow(i, -1, 24), isFalse, reason: 'index=$i');
      }
    });

    test('窗口内只动画这一批的前 limit 项，批次外 / 超 limit 都不动', () {
      expect(shouldRevealRow(0, 0, 24), isTrue);
      expect(shouldRevealRow(23, 0, 24), isTrue);
      expect(shouldRevealRow(24, 0, 24), isFalse, reason: '超出这一批');
      expect(shouldRevealRow(5, 10, 24), isFalse, reason: '在批次起点之前');
      expect(shouldRevealRow(10, 10, 24), isTrue);
      expect(shouldRevealRow(34, 10, 24), isFalse, reason: '超出 10+24');
    });

    test('废弃「index < 24 永久挂动画」：index=5 但无窗口时不动画', () {
      // 老逻辑 index<24 恒 true，Sliver 把滚出屏幕的行重新挂载时每滑一下就重播；
      // 新逻辑没有入场窗口（revealStart<0）时一律不挂，滚动不再重播。
      expect(shouldRevealRow(5, -1, 24), isFalse);
    });
  });

  group('mapPredictiveBackProgress：预测性返回阻尼曲线', () {
    test('端点夹紧且最大预览行程封顶在 56% 屏宽', () {
      expect(mapPredictiveBackProgress(-0.2), 0.0);
      expect(mapPredictiveBackProgress(0.0), 0.0);
      expect(mapPredictiveBackProgress(1.0), closeTo(0.56, 1e-6));
      expect(mapPredictiveBackProgress(1.5), closeTo(0.56, 1e-6));
    });

    test('单调递增且后段明显减速（上凸阻尼）', () {
      final p25 = mapPredictiveBackProgress(0.25);
      final p50 = mapPredictiveBackProgress(0.50);
      final p75 = mapPredictiveBackProgress(0.75);
      final p100 = mapPredictiveBackProgress(1.00);
      expect(p25, greaterThan(0));
      expect(p50, greaterThan(p25));
      expect(p75, greaterThan(p50));
      expect(p100, greaterThan(p75));
      // 每增 0.25 进度，实际位移增量递减，体现温柔托底阻尼。
      expect(p50 - p25, lessThan(p25));
      expect(p75 - p50, lessThan(p50 - p25));
      expect(p100 - p75, lessThan(p75 - p50));
    });
  });

  testWidgets('Android 预测性返回：阻尼跟手、取消回位且不重建，再次提交可退一级', (tester) async {
    final container = await _pumpFilesPage(tester);
    await _settle(tester);
    final liveHeader = find.byType(FloatingHeaderBody).first;
    final liveElement = tester.element(liveHeader);
    final start = tester.getTopLeft(liveHeader);
    final screenWidth =
        tester.view.physicalSize.width / tester.view.devicePixelRatio;

    await _sendBackGesture(tester, 'startBackGesture', {
      'touchOffset': [10.0, 350.0],
      'progress': 0.0,
      'swipeEdge': 0,
    });
    await tester.pump();
    await _sendBackGesture(tester, 'updateBackGestureProgress', {
      'touchOffset': [180.0, 350.0],
      'progress': 1.0,
      'swipeEdge': 0,
    });
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 24));
    }

    expect(container.read(currentPathProvider), '/电影/科幻');
    expect(find.text('个人网盘'), findsOneWidget);
    final movedHeader = find.byElementPredicate(
      (element) => identical(element, liveElement),
    );
    final movedDx = tester.getTopLeft(movedHeader).dx - start.dx;
    // 拉满 progress=1.0 时卡片停在约 56% 屏宽，不再直接飞出屏幕。
    expect(movedDx, greaterThan(screenWidth * 0.45));
    expect(movedDx, lessThanOrEqualTo(screenWidth * 0.57));

    await _sendBackGesture(tester, 'cancelBackGesture');
    await _finishTransition(tester);
    expect(container.read(currentPathProvider), '/电影/科幻');
    expect(find.text('个人网盘'), findsNothing);
    expect(
      tester.getTopLeft(movedHeader).dx,
      moreOrLessEquals(start.dx, epsilon: 0.5),
    );

    await _sendBackGesture(tester, 'startBackGesture', {
      'touchOffset': [10.0, 350.0],
      'progress': 0.0,
      'swipeEdge': 0,
    });
    await tester.pump();
    await _sendBackGesture(tester, 'updateBackGestureProgress', {
      'touchOffset': [120.0, 350.0],
      'progress': 0.5,
      'swipeEdge': 0,
    });
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 24));
    }
    await _sendBackGesture(tester, 'commitBackGesture');
    await _finishTransition(tester);

    expect(container.read(navigationStackProvider), ['/', '/电影']);
    expect(find.text('个人网盘'), findsOneWidget);
    await _settle(tester);
  });
}

/// 假的目录服务：按路径返回固定内容，并记录请求次数。
class _FakeDirectoryAdapter implements HttpClientAdapter {
  _FakeDirectoryAdapter({
    this.folders = const {
      '/电影': ['个人网盘', '中国移动', '阿里云盘', '夸克网盘'],
    },
    this.fileNames = const {},
    this.paginatedPaths = const {},
    this.pageLimit,
    this.blockedPath,
    this.blockedResponse,
  });

  final Map<String, List<String>> folders;
  final Set<String> fileNames;
  final Set<String> paginatedPaths;
  final int? pageLimit;
  final String? blockedPath;
  final Future<void>? blockedResponse;
  bool cancelled = false;
  final pages = <String, List<int>>{};

  /// `/api/fs/list` 被调用了几次——用来确认转场没有重新拉数据。
  var listCalls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path == '/api/fs/list') {
      listCalls++;
      final data = options.data;
      final path = data is Map ? '${data['path'] ?? '/'}' : '/';
      final allNames = folders[path] ?? const <String>[];
      var names = allNames;
      if (data is Map && paginatedPaths.contains(path)) {
        final page = (data['page'] as int?) ?? 1;
        final limit = pageLimit ?? (data['per_page'] as int?) ?? 30;
        (pages[path] ??= []).add(page);
        names = allNames.skip((page - 1) * limit).take(limit).toList();
      }
      if (path == blockedPath && blockedResponse != null) {
        if (cancelFuture != null) {
          unawaited(cancelFuture.then((_) {
            cancelled = true;
          }));
        }
        await blockedResponse;
      }
      return ResponseBody.fromString(
        jsonEncode({
          'code': 200,
          'message': 'success',
          'data': {
            'content': [
              for (final name in names)
                {
                  'name': name,
                  'is_dir': !fileNames.contains(name),
                  'type': fileNames.contains(name) ? 0 : 1,
                  'size': 0,
                  'modified': '2026-01-01T00:00:00Z',
                  'thumb': '',
                },
            ],
            'total': allNames.length,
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
