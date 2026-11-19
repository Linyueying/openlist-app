import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/api/media_api.dart';
import 'package:openlist_app/src/l10n/app_localizations.dart';
import 'package:openlist_app/src/pages/media_page.dart';
import 'package:openlist_app/src/providers/app_providers.dart';
import 'package:openlist_app/src/theme/openlist_theme.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:openlist_app/src/utils/app_logger.dart';
import 'package:prism_ui/prism_ui.dart';

/// 详情页头部动效：遮罩和标题必须「淡入」，不能在首帧就满不透明地拍在屏幕上。
///
/// 之前头部被 `StaggeredFadeIn` 包着，动画在页面还看不见的时候（转场期间）
/// 就跑完了，卡片一进来遮罩和标题已经全是实心，观感就是突然出现。
void main() {
  const item = MediaItem(
    id: 0,
    mediaType: 'video',
    fileName: 'demo.mkv',
    fileSize: 1024 * 1024,
    mimeType: 'video/x-matroska',
    scrapedName: '',
    description: '',
    cover: '',
    releaseDate: '',
    rating: 0,
    genre: '',
    authors: '',
    plot: '',
    albumName: '',
    albumArtist: '',
    trackNumber: 0,
    duration: 120,
    videoType: '',
    season: 0,
    episode: 0,
    isFolder: false,
    folderPath: '',
    episodes: [],
  );

  testWidgets('详情页遮罩从透明淡入，标题跟着出现', (tester) async {
    // 日志器会挂 2s 批量落盘定时器，测试结束会被判为 Timer 泄漏。
    final logging = appLogger.enabled;
    appLogger.enabled = false;
    addTearDown(() => appLogger.enabled = logging);
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          alistClientProvider.overrideWithValue(
            AlistClient(baseUrl: 'https://pan.example.com'),
          ),
          activeAccountProvider.overrideWithValue(null),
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
          home: const MediaDetailPage(item: item),
        ),
      ),
    );
    await tester.pump();

    double scrim() => tester
        .widget<FadeTransition>(
          find.byKey(const ValueKey('media-detail-scrim')),
        )
        .opacity
        .value;

    // 首帧遮罩还是透明的：画面里只有封面。
    expect(scrim(), lessThan(0.05));

    // 逐帧推进：中间必须经过半透明的过渡态，说明是淡入而不是硬切。
    var sawFade = false;
    for (var i = 0; i < 60 && scrim() < 1; i++) {
      await tester.pump(const Duration(milliseconds: 40));
      final value = scrim();
      if (value > 0.05 && value < 0.95) {
        sawFade = true;
      }
    }
    expect(sawFade, isTrue);
    expect(scrim(), 1.0);
    expect(find.text('demo.mkv'), findsOneWidget);
  });
}
