import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/icons/app_glyphs.dart';
import 'package:openlist_app/src/l10n/app_localizations.dart';
import 'package:openlist_app/src/pages/player_page.dart';
import 'package:openlist_app/src/pages/subtitle_picker_page.dart';
import 'package:openlist_app/src/providers/app_providers.dart';
import 'package:openlist_app/src/theme/openlist_theme.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:openlist_app/src/utils/app_logger.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 播放器的两条回归：
/// 1. 锁定后必须还能解锁（改动前锁上就出不来）；
/// 2. 左滑调亮度后提示条必须自己消失（改动前会一直挂着）。
///
/// 播放器拿不到真实视频源也没关系：这些交互都在 `_error` 层兜底之前渲染，
/// 这里刻意让 `_open` 失败，只验证与控制层无关的 UI 行为。

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late bool loggingEnabled;

  setUp(() {
    loggingEnabled = appLogger.enabled;
    appLogger.enabled = false;
  });

  tearDown(() {
    appLogger.enabled = loggingEnabled;
  });

  Future<void> pumpPlayer(
    WidgetTester tester, {
    bool audio = false,
    String path = '/剧集/S01E01.mkv',
  }) async {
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
              dio: Dio()..httpClientAdapter = _OfflineAdapter(),
            ),
          ),
          activeAccountProvider.overrideWithValue(null),
          preferencesStoreProvider.overrideWithValue(store),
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
          home: PlayerPage(
            tracks: [PlaybackTrack(title: '第一集', path: path, directory: '/剧集')],
            isAudio: audio,
          ),
        ),
      ),
    );
    // 初始化走一遍网络（这里必然失败），等它落到错误层
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 1));
  }

  /// 左半屏（调亮度区域）竖直下拉。
  ///
  /// 必须分步推帧：手势识别器要先判定这是竖直拖动，`_panMode` 才会从
  /// 「还没定」切到「调亮度」，一次性 drag 抽不到中间那一帧。
  Future<void> dragLeftSide(WidgetTester tester) async {
    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    final gesture = await tester.startGesture(
      Offset(size.width * 0.25, size.height * 0.5),
    );
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(0, 20));
      await tester.pump();
    }
    await gesture.up();
    await tester.pump();
  }

  Finder lockIcons() => find.byWidgetPredicate(
    (widget) =>
        widget is GlyphIcon &&
        widget.glyph == AppGlyphs.lock &&
        widget.color != const Color(0x40FFFFFF),
    skipOffstage: false,
  );

  testWidgets('锁定后解锁按钮仍在，点一下就解锁', (tester) async {
    await pumpPlayer(tester);

    // 画面侧边只有一个锁按钮
    expect(lockIcons(), findsOneWidget);
    expect(find.text('第一集'), findsOneWidget);

    await tester.tap(lockIcons());
    await tester.pump();

    // 锁上之后控制条整块从树上摘掉，但解锁按钮必须留下
    expect(find.text('第一集'), findsNothing, reason: '锁定时顶部控制条整体隐藏');
    expect(lockIcons(), findsOneWidget, reason: '锁定态必须有解锁入口');

    // 再点一次就是解锁：控制条回来，按钮也回到未锁定样式
    await tester.tap(lockIcons());
    await tester.pump();
    expect(find.text('第一集'), findsOneWidget);
    expect(lockIcons(), findsOneWidget);
  });

  testWidgets('左侧下滑调亮度后提示条自动消失', (tester) async {
    // 用音频模式：没有视频控制器，但手势层与控制层照常渲染
    await pumpPlayer(tester, audio: true);
    // 音频源同样会请求失败并盖上「播放失败」浮层；那层是模态的，
    // 真实使用中用户点「重试」才回到可操作状态。这里先把它点掉。
    if (find.text('播放失败').evaluate().isNotEmpty) {
      await tester.tap(find.text('重试'));
      await tester.pump();
    }

    await dragLeftSide(tester);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is GlyphIcon && widget.glyph == AppGlyphs.brightness,
        skipOffstage: false,
      ),
      findsOneWidget,
      reason: '拖动中要能看到亮度提示条',
    );

    // 松手 800ms 后收起
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byWidgetPredicate(
        (widget) => widget is GlyphIcon && widget.glyph == AppGlyphs.brightness,
        skipOffstage: false,
      ),
      findsNothing,
      reason: '亮度提示条不能一直挂在屏幕上',
    );
  });

  pickSubtitleTests();
}

/// 所有请求都返回 404：播放器会走到「播放失败」层，控制层照常渲染。
class _OfflineAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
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

/// 挑同名字幕的纯函数测试：不联网就能定死匹配优先级。
void pickSubtitleTests() {
  group('pickSubtitlePath', () {
    FsFile file(String name, {bool isDir = false}) => FsFile(
      name: name,
      path: isDir ? '/剧集/$name' : '/剧集/$name',
      size: 1024,
      isDir: isDir,
      modified: null,
      type: 0,
      thumb: '',
    );

    test('优先同名字幕', () {
      final picked = pickSubtitlePath([
        file('S01E02.chs.srt'),
        file('S01E01.srt'),
        file('S01E01.mkv'),
      ], fileName: 'S01E01.mkv');
      expect(picked?.name, 'S01E01.srt');
    });

    test('没有同名字幕时退到同前缀', () {
      final picked = pickSubtitlePath([
        file('S01E01.chs.ass'),
        file('S01E02.srt'),
      ], fileName: 'S01E01.mkv');
      expect(picked?.name, 'S01E01.chs.ass');
    });

    test('完全不匹配时优先中文标记', () {
      final picked = pickSubtitlePath([
        file('random.eng.srt'),
        file('random.chi.srt'),
      ], fileName: 'movie.mkv');
      expect(picked?.name, 'random.chi.srt');
    });

    test('目录和非字幕文件不参与匹配', () {
      final picked = pickSubtitlePath([
        file('Subs', isDir: true),
        file('readme.txt'),
        file('a.vtt'),
      ], fileName: 'movie.mkv');
      expect(picked?.name, 'a.vtt');
      expect(pickSubtitlePath([file('readme.txt')], fileName: 'a.mkv'), isNull);
    });
  });

  group('subtitleStemOf / parentDirectoryOf', () {
    test('去掉扩展名', () {
      expect(subtitleStemOf('S01E01.mkv'), 'S01E01');
      expect(subtitleStemOf('无扩展名'), '无扩展名');
    });

    test('目录上一级', () {
      expect(parentDirectoryOf('/剧集/S01'), '/剧集');
      expect(parentDirectoryOf('/剧集'), '/');
      expect(parentDirectoryOf('/'), '');
      expect(parentDirectoryOf(''), '');
    });
  });
}
