import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../icons/app_glyphs.dart';

/// 字幕显示样式。
///
/// 为什么单独成类：样式是「跨视频、跨集」都要保持一致的个人偏好，
/// 存进 `AppPreferences` 由偏好层负责持久化；播放器只读这个对象来画字幕，
/// 不关心它是从哪儿来的。全部是不可变值，改一项就 `copyWith` 一份新的。
class SubtitleStyle {
  const SubtitleStyle({
    this.fontSize = 16,
    this.color = const Color(0xFFFFFFFF),
    this.bold = true,
    // 默认「黑底白字」：纯字加实底，最耐看也最好认，不用描边/投影
    this.outline = false,
    this.shadow = false,
    this.background = true,
    this.backgroundOpacity = 0.8,
    this.marginX = 24,
    this.bottomOffset = 56,
    this.respectSafeArea = true,
    this.maxWidthFactor = 1,
    this.doubleLine = true,
  });

  /// 字号（逻辑像素）。10–40：再小看不清，再大一行放不下几个字。
  final double fontSize;

  /// 文字颜色。
  final Color color;

  /// 加粗。
  final bool bold;

  /// 描边：用 4 个方向的偏移阴影模拟，比真实描边省一层 `TextPainter`。
  final bool outline;

  /// 投影：大字号 + 亮画面时描边不够用，投影能补上可读性。
  final bool shadow;

  /// 半透明底衬。
  final bool background;

  /// 底衬不透明度，0–1。
  final double backgroundOpacity;

  /// 左右外边距，0–96。越大一行字越短、换行越多。
  final double marginX;

  /// 距画面底部的距离，0–40%（按屏高换算）。
  final double bottomOffset;

  /// 跟随手势安全区：竖屏时避开刘海与导航条。
  final bool respectSafeArea;

  /// 可用宽度的比例，0.3–1。配合 [marginX] 一起控制「长宽」。
  final double maxWidthFactor;

  /// 最多两行：关掉就压成一行，靠省略号收尾。
  final bool doubleLine;

  /// 是否是「旧版默认样式」（白字 + 半透明黑底 55% + 描边 + 投影）。
  ///
  /// 用来做一次性升级：老用户没动过样式时，直接换成新的「黑底白字」，
  /// 否则他们永远看不到新默认（偏好里还存着旧值）。
  bool get isLegacyDefault =>
      fontSize == 16 &&
      color.toARGB32() == 0xFFFFFFFF &&
      bold &&
      outline &&
      shadow &&
      background &&
      (backgroundOpacity - 0.55).abs() < 0.001 &&
      marginX == 24 &&
      bottomOffset == 56 &&
      respectSafeArea &&
      maxWidthFactor == 1 &&
      doubleLine;

  SubtitleStyle copyWith({
    double? fontSize,
    Color? color,
    bool? bold,
    bool? outline,
    bool? shadow,
    bool? background,
    double? backgroundOpacity,
    double? marginX,
    double? bottomOffset,
    bool? respectSafeArea,
    double? maxWidthFactor,
    bool? doubleLine,
  }) => SubtitleStyle(
    fontSize: fontSize ?? this.fontSize,
    color: color ?? this.color,
    bold: bold ?? this.bold,
    outline: outline ?? this.outline,
    shadow: shadow ?? this.shadow,
    background: background ?? this.background,
    backgroundOpacity: backgroundOpacity ?? this.backgroundOpacity,
    marginX: marginX ?? this.marginX,
    bottomOffset: bottomOffset ?? this.bottomOffset,
    respectSafeArea: respectSafeArea ?? this.respectSafeArea,
    maxWidthFactor: maxWidthFactor ?? this.maxWidthFactor,
    doubleLine: doubleLine ?? this.doubleLine,
  );

  Map<String, dynamic> toJson() => {
    'fontSize': fontSize,
    'color': color.toARGB32(),
    'bold': bold,
    'outline': outline,
    'shadow': shadow,
    'background': background,
    'backgroundOpacity': backgroundOpacity,
    'marginX': marginX,
    'bottomOffset': bottomOffset,
    'respectSafeArea': respectSafeArea,
    'maxWidthFactor': maxWidthFactor,
    'doubleLine': doubleLine,
  };

  /// 读旧版本 JSON 时逐项回退到默认值：新增字段不能让老配置整条失效。
  factory SubtitleStyle.fromJson(Map<String, dynamic> json) => SubtitleStyle(
    fontSize: (json['fontSize'] as num?)?.toDouble() ?? 16,
    color: Color((json['color'] as num?)?.toInt() ?? 0xFFFFFFFF),
    bold: json['bold'] as bool? ?? true,
    outline: json['outline'] as bool? ?? false,
    shadow: json['shadow'] as bool? ?? false,
    background: json['background'] as bool? ?? true,
    backgroundOpacity: (json['backgroundOpacity'] as num?)?.toDouble() ?? 0.8,
    marginX: (json['marginX'] as num?)?.toDouble() ?? 24,
    bottomOffset: (json['bottomOffset'] as num?)?.toDouble() ?? 56,
    respectSafeArea: json['respectSafeArea'] as bool? ?? true,
    maxWidthFactor: (json['maxWidthFactor'] as num?)?.toDouble() ?? 1,
    doubleLine: json['doubleLine'] as bool? ?? true,
  );

  /// 可选文字颜色：黑、白、黄、青、粉，覆盖「亮画面 / 暗画面」两类片源。
  static const presetColors = <Color>[
    Color(0xFFFFFFFF),
    Color(0xFF000000),
    Color(0xFFFFE066),
    Color(0xFF7FF3FF),
    Color(0xFFFFB3D1),
    Color(0xFFB6FF9E),
  ];

  /// 实际渲染用的文字样式。
  TextStyle textStyle(BuildContext context) {
    final shadows = <Shadow>[
      if (outline) ...[
        // 四个方向各补一圈，等效 1.5dp 描边
        const Shadow(offset: Offset(-1.5, 0), color: Color(0xE6000000)),
        const Shadow(offset: Offset(1.5, 0), color: Color(0xE6000000)),
        const Shadow(offset: Offset(0, -1.5), color: Color(0xE6000000)),
        const Shadow(offset: Offset(0, 1.5), color: Color(0xE6000000)),
      ],
      if (shadow) const Shadow(blurRadius: 6, color: Color(0xCC000000)),
    ];
    return TextStyle(
      color: color,
      fontSize: fontSize,
      height: 1.3,
      fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
      shadows: shadows.isEmpty ? null : shadows,
    );
  }

  /// 底衬颜色：白字用黑底，其余用中性深色，保证对比度。
  Color get backgroundColor {
    final argb = color.toARGB32();
    final isLight =
        (argb & 0xFF) + ((argb >> 8) & 0xFF) + ((argb >> 16) & 0xFF) > 384;
    // 深色字配浅底，浅色字配深底
    final base = isLight ? const Color(0xFFFFFFFF) : const Color(0xFF000000);
    return base.withValues(alpha: backgroundOpacity.clamp(0.0, 1.0));
  }
}

/// 字幕样式编辑面板。
///
/// 面板里改的每一项都立即回调给播放器重绘，播放器上的字幕就是预览 ——
/// 不给一个假的「示例预览框」，避免所见与最终效果对不上。
/// 面板本身不负责保存，保存由播放器在关闭时写回偏好。
class SubtitleStyleSheet extends StatelessWidget {
  const SubtitleStyleSheet({
    super.key,
    required this.style,
    required this.onChanged,
  });

  final SubtitleStyle style;
  final ValueChanged<SubtitleStyle> onChanged;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: SurfaceScope(
          level: SurfaceLevel.floatingOf(colorScheme),
          child: Card(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: ListView(
              shrinkWrap: true,
              children: [
                _header(context, '字幕样式'),
                const SizedBox(height: 6),
                _slider(
                  context,
                  label: '字号',
                  value: '${style.fontSize.round()}',
                  value01: (style.fontSize - 10) / 30,
                  onChanged: (v) =>
                      onChanged(style.copyWith(fontSize: 10 + v * 30)),
                ),
                const SizedBox(height: 2),
                _colorRow(context),
                const SizedBox(height: 10),
                _slider(
                  context,
                  label: '左右边距',
                  value: '${style.marginX.round()}',
                  value01: style.marginX / 96,
                  onChanged: (v) => onChanged(style.copyWith(marginX: v * 96)),
                ),
                _slider(
                  context,
                  label: '最大宽度',
                  value: '${(style.maxWidthFactor * 100).round()}%',
                  value01: (style.maxWidthFactor - 0.3) / 0.7,
                  onChanged: (v) =>
                      onChanged(style.copyWith(maxWidthFactor: 0.3 + v * 0.7)),
                ),
                _slider(
                  context,
                  label: '距底部',
                  value: '${style.bottomOffset.round()}',
                  value01: style.bottomOffset / 240,
                  onChanged: (v) =>
                      onChanged(style.copyWith(bottomOffset: v * 240)),
                ),
                if (style.background)
                  _slider(
                    context,
                    label: '底衬透明度',
                    value: '${(style.backgroundOpacity * 100).round()}%',
                    value01: style.backgroundOpacity,
                    onChanged: (v) =>
                        onChanged(style.copyWith(backgroundOpacity: v)),
                  ),
                const SizedBox(height: 4),
                _toggle(
                  context,
                  glyph: AppGlyphs.text,
                  label: '显示底衬',
                  value: style.background,
                  onChanged: (v) => onChanged(style.copyWith(background: v)),
                ),
                _toggle(
                  context,
                  glyph: AppGlyphs.edit,
                  label: '加粗',
                  value: style.bold,
                  onChanged: (v) => onChanged(style.copyWith(bold: v)),
                ),
                _toggle(
                  context,
                  glyph: AppGlyphs.palette,
                  label: '描边',
                  value: style.outline,
                  onChanged: (v) => onChanged(style.copyWith(outline: v)),
                ),
                _toggle(
                  context,
                  glyph: AppGlyphs.moon,
                  label: '投影',
                  value: style.shadow,
                  onChanged: (v) => onChanged(style.copyWith(shadow: v)),
                ),
                _toggle(
                  context,
                  glyph: AppGlyphs.listView,
                  label: '最多两行',
                  value: style.doubleLine,
                  onChanged: (v) => onChanged(style.copyWith(doubleLine: v)),
                ),
                _toggle(
                  context,
                  glyph: AppGlyphs.fit,
                  label: '避开刘海与导航条',
                  value: style.respectSafeArea,
                  onChanged: (v) =>
                      onChanged(style.copyWith(respectSafeArea: v)),
                ),
                const SizedBox(height: 6),
                _resetRow(context),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context, String text) {
    return Text(
      text,
      style: AppTextStyle.headline
          .of(context)
          .copyWith(color: context.colorScheme.onSurface),
    );
  }

  Widget _slider(
    BuildContext context, {
    required String label,
    required String value,
    required double value01,
    required ValueChanged<double> onChanged,
  }) {
    final colorScheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 84,
            child: Text(
              label,
              style: AppTextStyle.subheadline
                  .of(context)
                  .copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Slider(value: value01.clamp(0.0, 1.0), onChanged: onChanged),
          ),
          SizedBox(
            width: 46,
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
            ),
          ),
        ],
      ),
    );
  }

  Widget _colorRow(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Row(
      children: [
        SizedBox(
          width: 84,
          child: Text(
            '颜色',
            style: AppTextStyle.subheadline
                .of(context)
                .copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ),
        for (final color in SubtitleStyle.presetColors)
          PressRegion(
            onTap: () => onChanged(style.copyWith(color: color)),
            child: Container(
              width: 30,
              height: 30,
              margin: const EdgeInsets.only(right: 8),
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(
                  color: style.color == color
                      ? colorScheme.primary
                      : const Color(0x33000000),
                  width: style.color == color ? 2.5 : 1,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _toggle(
    BuildContext context, {
    required Glyph glyph,
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return PressRegion(
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            GlyphIcon(glyph, size: 17, color: context.colorScheme.primary),
            const SizedBox(width: 12),
            Expanded(child: Text(label, style: context.listTitleStyle)),
            GlyphIcon(
              value ? AppGlyphs.check : AppGlyphs.close,
              size: 15,
              color: value
                  ? context.colorScheme.primary
                  : context.colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }

  Widget _resetRow(BuildContext context) {
    return PressRegion(
      onTap: () => onChanged(const SubtitleStyle()),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            GlyphIcon(
              AppGlyphs.refresh,
              size: 16,
              color: context.colorScheme.primary,
            ),
            const SizedBox(width: 12),
            Text(
              '恢复默认样式',
              style: context.listTitleStyle.copyWith(
                color: context.colorScheme.primary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
