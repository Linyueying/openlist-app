import 'package:flutter/widgets.dart';
import 'package:prism_ui/hct/hct.dart';
import 'package:prism_ui/prism_ui.dart';

import 'preferences.dart';

/// 把本地偏好翻译成 prism_ui 的主题对象。
///
/// prism_ui 的 `ColorScheme.fromSeed` 用一颗种子色生成整套配色，
/// 四种 [ColorStyle] 决定它如何铺开 —— 这是 FlClash 观感的来源。
abstract final class OpenListTheme {
  /// 品牌种子色：清爽的天蓝，作为整套配色的起点。
  ///
  /// 配色不再允许用户自选——统一成「淡蓝白」，
  /// 保证列表、卡片、玻璃层之间始终是同一套协调的蓝调。
  static const seed = Color(0xFF5B9BFF);

  /// 浅色模式下的页面底色：极淡的蓝白，比纯白更有层次。
  static const pageLight = Color(0xFFF7FAFF);

  /// 深色模式下的页面底色：偏蓝的深调，避免死黑。
  static const pageDark = Color(0xFF0D1117);

  /// 固定使用 tinted：背景会带上主色的味道，正是「淡蓝白」的观感。
  static ColorStyle get _style => ColorStyle.tinted;

  static ThemeMode _modeOf(AppThemeMode mode) => switch (mode) {
    AppThemeMode.system => ThemeMode.system,
    AppThemeMode.light => ThemeMode.light,
    AppThemeMode.dark => ThemeMode.dark,
  };

  /// 把 `tertiary` 拉回品牌色系。
  ///
  /// Material 3 的 `ColorScheme.fromSeed` 会把 tertiary 转到色轮对侧
  /// （本项目里是 #8C3D9B，色相 326° 洋红紫）。而多处 UI 用
  /// `Color.lerp(primary, tertiary, t)` 做渐变装饰，混出来的颜色会落在
  /// 272°–304° 的紫罗兰区间 —— 首页右下角的浮动上传按钮就是典型，
  /// 在整体浅蓝界面里显示为一块突兀的紫色。
  ///
  /// 这里用品牌种子色重算同色相的 tertiary：色相完全取自 seed，
  /// 只降低彩度并微调明度，保证它与 primary 是「同一支蓝的深浅两档」，
  /// 任何比例的 lerp 都只会得到更浅或更深的蓝，不会跑出紫色。
  static ColorScheme _harmonize(ColorScheme scheme) {
    final seedHct = Hct.fromInt(seed.toARGB32());
    final tertiaryHct = Hct.from(
      seedHct.hue,
      seedHct.chroma * 0.62,
      scheme.brightness == Brightness.dark ? 78 : 46,
    );
    return scheme.copyWith(
      tertiary: Color(tertiaryHct.toInt()),
      tertiaryContainer: Color(
        Hct.from(
          seedHct.hue,
          seedHct.chroma * 0.42,
          scheme.brightness == Brightness.dark ? 32 : 92,
        ).toInt(),
      ),
    );
  }

  static ThemeData light(AppPreferences preferences) {
    final scheme = _harmonize(
      ColorScheme.fromSeed(
        seedColor: seed,
        brightness: Brightness.light,
        style: _style,
      ),
    );
    return ThemeData(colorScheme: scheme, scaffoldBackgroundColor: pageLight);
  }

  static ThemeData dark(AppPreferences preferences) {
    final scheme = _harmonize(
      ColorScheme.fromSeed(
        seedColor: seed,
        brightness: Brightness.dark,
        style: _style,
      ),
    );
    return ThemeData(
      colorScheme: scheme,
      scaffoldBackgroundColor: pageDark,
      // 暗色下弹层比页面高一层，这是 prism_ui 约定的表面层级
      elevatedColorScheme: scheme.elevated,
    );
  }

  static ThemeMode mode(AppPreferences preferences) =>
      _modeOf(preferences.themeMode);

  static String themeModeLabel(AppThemeMode mode) => switch (mode) {
    AppThemeMode.system => '跟随系统',
    AppThemeMode.light => '浅色',
    AppThemeMode.dark => '深色',
  };
}
