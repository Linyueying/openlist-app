import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/media_api.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:openlist_app/src/widgets/subtitle_style.dart';
import 'package:openlist_app/src/utils/subtitle.dart';

void main() {
  group('SubtitleTrack', () {
    test('解析 SRT 并去掉样式标签', () {
      const raw = '''
1
00:00:01,000 --> 00:00:03,500
<i>你好</i>，世界

2
00:00:04,000 --> 00:00:06,000
第二句
\\N换行
''';
      final track = SubtitleTrack.parse(raw);
      expect(track.cues, hasLength(2));
      expect(track.cues.first.start, const Duration(seconds: 1));
      expect(track.cues.first.end, const Duration(milliseconds: 3500));
      expect(track.cues.first.text, '你好，世界');
      expect(track.cues[1].text, contains('换行'));
    });

    test('解析 WebVTT，毫秒用点分隔', () {
      const raw = '''
WEBVTT

00:00:00.500 --> 00:00:02.000
Hello

00:00:02.100 --> 00:00:04.250 align:start
World
''';
      final track = SubtitleTrack.parse(raw);
      expect(track.cues, hasLength(2));
      expect(track.cues.first.start, const Duration(milliseconds: 500));
      expect(track.cues.last.end, const Duration(milliseconds: 4250));
      expect(track.textAt(const Duration(seconds: 1)), 'Hello');
    });

    test('按时间取字幕，支持延迟偏移', () {
      final track = SubtitleTrack.parse('''
1
00:00:10,000 --> 00:00:12,000
台词
''');
      expect(track.textAt(const Duration(seconds: 11)), '台词');
      expect(track.textAt(const Duration(seconds: 9)), '');
      // 字幕整体延后 2 秒：12.5 秒时第一条已经结束
      expect(
        track.textAt(
          const Duration(milliseconds: 12500),
          offset: const Duration(seconds: 2),
        ),
        '',
      );
      expect(
        track.textAt(
          const Duration(seconds: 8),
          offset: const Duration(seconds: 2),
        ),
        '台词',
      );
    });

    test('解析 ASS：按 Format 字段顺序取起止与文本', () {
      const raw = '''
[Script Info]
ScriptType: v4.00+

[V4+ Styles]
Format: Name, Fontname, Fontsize
Style: Default,Arial,20

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:01.00,0:00:03.50,Default,,0,0,0,,{\\pos(960,1080)}第一句
Dialogue: 0,0:00:04.00,0:00:06.00,Default,,0,0,0,,第二句, 带逗号\\N换行
Comment: 0,0:00:07.00,0:00:08.00,Default,,0,0,0,,这是注释，不该出现
''';
      final track = SubtitleTrack.parse(raw);
      expect(track.cues, hasLength(2));
      expect(track.cues.first.start, const Duration(seconds: 1));
      expect(track.cues.first.end, const Duration(milliseconds: 3500));
      // 样式块 {\pos(...)} 要去掉
      expect(track.cues.first.text, '第一句');
      // Text 字段里的逗号不能被当成分隔符截断
      expect(track.cues[1].text, contains('第二句, 带逗号'));
      expect(track.cues[1].text, contains('换行'));
      expect(track.textAt(const Duration(seconds: 2)), '第一句');
    });

    test('ASS 的 Format 字段顺序变了也能解析', () {
      const raw = '''
[Events]
Format: Start, End, Style, Text
Dialogue: 0:00:02.00,0:00:05.00,Default,调换顺序
''';
      final track = SubtitleTrack.parse(raw);
      expect(track.cues, hasLength(1));
      expect(track.cues.first.start, const Duration(seconds: 2));
      expect(track.cues.first.text, '调换顺序');
    });

    test('GBK 编码的字幕能正确解码（不显示问号）', () {
      // '你好，世界' 的 GBK 编码
      final gbkBytes = [
        0xC4,
        0xE3,
        0xBA,
        0xC3,
        0xA3,
        0xAC,
        0xCA,
        0xC0,
        0xBD,
        0xE7,
      ];
      expect(SubtitleTrack.decodeBytes(gbkBytes), '你好，世界');

      final srt = [
        ...utf8.encode('1\n00:00:01,000 --> 00:00:03,000\n'),
        ...gbkBytes,
        ...utf8.encode('\n'),
      ];
      final track = SubtitleTrack.parseBytes(srt);
      expect(track.cues, hasLength(1));
      expect(track.cues.first.text, '你好，世界');
    });

    test('UTF-8 字幕优先按 UTF-8 解，不会被 GBK 表误伤', () {
      const raw = '1\n00:00:01,000 --> 00:00:02,000\n简体中文 \u{1F3AC}\n';
      final track = SubtitleTrack.parseBytes(utf8.encode(raw));
      expect(track.cues.single.text, contains('简体中文'));
      expect(track.cues.single.text, contains('🎬'));
    });

    test('空内容 / 乱码返回空轨而不是抛异常', () {
      expect(SubtitleTrack.parse('').isEmpty, isTrue);
      expect(SubtitleTrack.parse('随便写点东西').isEmpty, isTrue);
      expect(
        SubtitleTrack.parseBytes([0xFF, 0xFE, 0x41, 0x00]).isEmpty,
        isTrue,
      );
    });
  });

  group('MediaItem', () {
    test('episodes 是 JSON 字符串时需要二次解析', () {
      final item = MediaItem.fromJson({
        'id': 7,
        'media_type': 'video',
        'file_name': 'Show',
        'is_folder': true,
        'folder_path': '/media/Show',
        'episodes':
            '[{"file_name":"E01.mkv","index":0,"title":"第一集","season":1},'
            '{"file_name":"E02.mkv","index":1,"title":"第二集","season":1}]',
      });
      expect(item.hasEpisodes, isTrue);
      expect(item.episodes, hasLength(2));
      expect(item.episodes.first.label, '第一集');
      expect(item.playPath, '/media/Show');
    });

    test('解析 OpenList 元数据字段并生成简介摘要', () {
      final item = MediaItem.fromJson({
        'id': 9,
        'media_type': 'video',
        'file_name': 'movie.mkv',
        'scraped_name': '电影名',
        'plot': '一个关于鼓手的故事。',
        'reviews': '节奏极强。',
        'genre': '剧情',
        'release_date': '2014-10-10',
        'rating': 8.6,
        'duration': 6420,
        'video_type': '电影',
        'publisher': 'Sony',
        'external_id': 'tt2582802',
        'scraped_at': '2026-11-05T21:06:24+08:00',
      });
      expect(item.hasSynopsis, isTrue);
      expect(item.typeLabel, '电影');
      expect(item.reviews, '节奏极强。');
      expect(item.publisher, 'Sony');
      expect(item.externalId, 'tt2582802');
      expect(item.scrapedAt, isNotNull);
    });

    test('没有刮削元数据时 typeLabel 回退到媒体类型', () {
      final item = MediaItem.fromJson({
        'id': 10,
        'media_type': 'video',
        'file_name': 'a.mp4',
      });
      expect(item.hasSynopsis, isFalse);
      expect(item.typeLabel, '视频');
      expect(item.scrapedAt, isNull);
    });

    test('标题优先取刮削名，否则去掉扩展名', () {
      const base = {'id': 1, 'media_type': 'video', 'file_name': 'movie.mkv'};
      expect(MediaItem.fromJson(base).title, 'movie');
      expect(
        MediaItem.fromJson({...base, 'scraped_name': '刮削后的名字'}).title,
        '刮削后的名字',
      );
    });

    test('UserData 进度与剩余时间', () {
      final data = MediaUserData.fromJson({
        'item_id': 1,
        'position': 30.0,
        'duration': 120.0,
        'played': false,
      });
      expect(data.ratio, closeTo(0.25, 0.001));
      expect(data.hasProgress, isTrue);
      expect(data.resumeLabel, '剩余 01:30');
    });

    test('时长格式化', () {
      expect(formatMediaDuration(0), '00:00');
      expect(formatMediaDuration(65), '01:05');
      expect(formatMediaDuration(3661), '1:01:01');
    });
  });

  group('AppPreferences', () {
    test('播放偏好可以往返 JSON', () {
      const prefs = AppPreferences(
        playerSpeed: 1.25,
        playerAutoNext: false,
        playerResume: false,
        playerGestures: false,
      );
      final restored = AppPreferences.fromJson(prefs.toJson());
      expect(restored.playerSpeed, 1.25);
      expect(restored.playerAutoNext, isFalse);
      expect(restored.playerResume, isFalse);
      expect(restored.playerGestures, isFalse);
    });

    test('字幕样式能往返 JSON，老配置逐项回退默认值', () {
      const style = SubtitleStyle(
        fontSize: 22,
        color: const Color(0xFFFFE066),
        bold: false,
        background: false,
        marginX: 40,
        bottomOffset: 120,
        maxWidthFactor: 0.6,
        doubleLine: false,
      );
      final restored = AppPreferences.fromJson(
        AppPreferences(subtitleStyle: style).toJson(),
      );
      expect(restored.subtitleStyle.fontSize, 22);
      expect(restored.subtitleStyle.color, const Color(0xFFFFE066));
      expect(restored.subtitleStyle.bold, isFalse);
      expect(restored.subtitleStyle.background, isFalse);
      expect(restored.subtitleStyle.bottomOffset, 120);
      expect(restored.subtitleStyle.maxWidthFactor, 0.6);
      expect(restored.subtitleStyle.doubleLine, isFalse);

      // 老版本没有 subtitleStyle 字段：整块回退默认值而不是崩
      final legacy = AppPreferences.fromJson(const {'playerSpeed': 1.5});
      expect(legacy.subtitleStyle.fontSize, 16);
      expect(legacy.subtitleStyle.maxWidthFactor, 1);
    });

    test('旧版本 JSON 缺少播放字段时使用默认值', () {
      final restored = AppPreferences.fromJson(const {
        'themeMode': 'dark',
        'viewMode': 'grid',
      });
      expect(restored.playerSpeed, 1);
      expect(restored.playerAutoNext, isTrue);
      expect(restored.playerResume, isTrue);
      expect(restored.playerGestures, isTrue);
    });
  });
}
