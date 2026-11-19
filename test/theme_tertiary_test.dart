import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/theme/openlist_theme.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:prism_ui/hct/hct.dart';

/// 品牌配色回归：tertiary 必须与 primary 同色系。
///
/// 历史问题：Material 3 的 fromSeed 会把 tertiary 转到色轮对侧
/// （#8C3D9B，326° 洋红紫），而多处 UI 用 primary/tertiary 插值做渐变，
/// 混出 272°–304° 的紫罗兰，表现为首页右下角那块「莫名其妙的紫色」。
void main() {
  String hex(Color c) =>
      '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  for (final brightness in ['light', 'dark']) {
    test('$brightness: tertiary 与 primary 同色相（不跑进紫色区间）', () {
      final theme = brightness == 'light'
          ? OpenListTheme.light(const AppPreferences())
          : OpenListTheme.dark(const AppPreferences());
      final s = theme.colorScheme;

      final pHue = Hct.fromInt(s.primary.toARGB32()).hue;
      final tHue = Hct.fromInt(s.tertiary.toARGB32()).hue;
      // ignore: avoid_print
      print(
        '$brightness primary=${hex(s.primary)}(${pHue.toStringAsFixed(0)}°) '
        'tertiary=${hex(s.tertiary)}(${tHue.toStringAsFixed(0)}°)',
      );

      // 色相差必须很小；Material 默认会有 ~63° 的偏移
      expect(
        (tHue - pHue).abs(),
        lessThan(12),
        reason: 'tertiary 色相偏离 primary 过多，说明又跑回色轮对侧',
      );
    });

    test('$brightness: 任意比例的 primary/tertiary 插值都不落在紫罗兰区', () {
      final theme = brightness == 'light'
          ? OpenListTheme.light(const AppPreferences())
          : OpenListTheme.dark(const AppPreferences());
      final s = theme.colorScheme;

      for (final t in [0.2, 0.35, 0.5, 0.55, 0.6, 0.65, 0.7, 1.0]) {
        final mixed = Color.lerp(s.primary, s.tertiary, t)!;
        final hue = Hct.fromInt(mixed.toARGB32()).hue;
        // 洋红/紫 = 280°–340°。蓝色种子约 263°，允许一定偏差但不许越过 280°
        expect(
          hue,
          lessThan(280.0),
          reason:
              'lerp t=$t 得到 ${hex(mixed)}，色相 ${hue.toStringAsFixed(0)}° '
              '已进入紫色区间',
        );
      }
    });
  }
}
