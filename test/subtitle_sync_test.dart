import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/utils/subtitle.dart';

/// 字幕对不齐的两类成因：
/// 1. 整体差固定几秒 → 用 offset 平移；
/// 2. 越往后差得越多（帧率错位，如 23.976fps 视频配 25fps 字幕）→ 用 scale 缩放。
/// 这里把 `SubtitleTrack.textAt` 的两级校准行为锁死。
void main() {
  group('字幕时间轴校准', () {
    final track = SubtitleTrack.parse(
      '1\n00:00:10,000 --> 00:00:12,000\n你好\n',
      name: 't',
    );

    test('offset 整体平移（正数=提前）', () {
      expect(track.textAt(const Duration(seconds: 5)), '');
      expect(
        track.textAt(const Duration(seconds: 5), offset: const Duration(seconds: 6)),
        '你好',
      );
    });

    test('scale 修帧率错位：贴回原始时间轴再查', () {
      // 字幕按 23.976 排、视频 25fps → ×25/23.976（与 mpv --sub-speed 同义）
      final scale = 25 / 23.976;
      // 视频 10.5s 换算回字幕约 10.07s，命中 [10,12]
      expect(
        track.textAt(const Duration(milliseconds: 10500), scale: scale),
        '你好',
      );
      // 视频 9s 换算回约 8.63s，还没到 10s，不显示
      expect(track.textAt(const Duration(seconds: 9), scale: scale), '');
    });

    test('非法 scale 退回 1.0，不崩', () {
      expect(track.textAt(const Duration(seconds: 11), scale: 0), '你好');
      expect(track.textAt(const Duration(seconds: 11), scale: double.nan), '你好');
      expect(track.textAt(const Duration(seconds: 11), scale: 999), '你好');
    });
  });
}
