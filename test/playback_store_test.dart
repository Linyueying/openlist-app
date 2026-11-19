import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 本地续播与字幕记忆是这两处修复的核心，锁一下行为：
/// - 续播：任意入口（无 itemId 也行）都能按「路径#集号」记住位置，看完清除；
/// - 字幕：记住上次选的字幕来源，下次进入自动重载；
/// - 默认字幕样式升级为黑底白字（老默认自动迁移）。
void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
  });

  test('本地续播：写入 / 读取 / 看完清除 / 分集互不串', () async {
    final store = PreferencesStore(await SharedPreferences.getInstance());

    expect(store.readResumePosition('/电影/a.mkv', 0), isNull);

    await store.writeResumePosition(
      '/电影/a.mkv',
      0,
      position: 120,
      duration: 600,
      played: false,
    );
    expect(store.readResumePosition('/电影/a.mkv', 0), closeTo(120, 0.001));
    // 不同集互不影响
    expect(store.readResumePosition('/电影/a.mkv', 1), isNull);

    // 看到 95% 以上视为看完，不再续播
    await store.writeResumePosition(
      '/电影/a.mkv',
      0,
      position: 590,
      duration: 600,
      played: false,
    );
    expect(store.readResumePosition('/电影/a.mkv', 0), isNull);
  });

  test('字幕记忆：读写与清除', () async {
    final store = PreferencesStore(await SharedPreferences.getInstance());

    expect(store.readSubtitlePick('/电影/a.mkv', 0), isNull);

    await store.writeSubtitlePick(
      '/电影/a.mkv',
      0,
      type: 'cloud',
      pickPath: '/电影/a.chs.srt',
    );
    final pick = store.readSubtitlePick('/电影/a.mkv', 0);
    expect(pick, isNotNull);
    expect(pick!['type'], 'cloud');
    expect(pick['path'], '/电影/a.chs.srt');

    await store.clearSubtitlePick('/电影/a.mkv', 0);
    expect(store.readSubtitlePick('/电影/a.mkv', 0), isNull);
  });

  test('旧默认字幕样式自动升级为黑底白字', () {
    final legacy = AppPreferences.fromJson(const {
      'subtitleStyle': {
        'fontSize': 16,
        'color': 0xFFFFFFFF,
        'bold': true,
        'outline': true,
        'shadow': true,
        'background': true,
        'backgroundOpacity': 0.55,
        'marginX': 24,
        'bottomOffset': 56,
        'respectSafeArea': true,
        'maxWidthFactor': 1,
        'doubleLine': true,
      },
    });
    final style = legacy.subtitleStyle;
    expect(style.color, const Color(0xFFFFFFFF));
    expect(style.background, isTrue);
    expect(style.backgroundOpacity, closeTo(0.8, 0.001));
    expect(style.outline, isFalse);
    expect(style.shadow, isFalse);
  });

  test('用户自定义过的字幕样式不会被升级覆盖', () {
    final prefs = AppPreferences.fromJson(const {
      'subtitleStyle': {'fontSize': 22, 'outline': true, 'backgroundOpacity': 0.55},
    });
    expect(prefs.subtitleStyle.fontSize, 22);
  });
}
