import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../icons/app_glyphs.dart';
import '../utils/thumbnail_cache.dart';

/// 文件类型图标：一个带渐变的圆角方块，内部是类型 Glyph。
///
/// 用文件在 OpenList 里的 `type` 决定图标与配色，
/// 这样列表一眼扫过去按颜色就能分出文件夹、视频、图片……
class FileTypeIcon extends StatelessWidget {
  const FileTypeIcon({
    super.key,
    required this.type,
    required this.isDir,
    this.size = 40,
    this.thumbnailUrl,
    this.thumbnailHeaders,
    this.cacheKey,
    this.extension = '',
  });

  /// OpenList 类型位：2 视频 / 3 音频 / 4 文本 / 5 图片
  final int type;
  final bool isDir;
  final double size;

  /// 有缩略图时优先显示图片本身。
  final String? thumbnailUrl;

  /// 取缩略图时要带的请求头。
  ///
  /// OpenList 的 `thumb` 指向站内接口（`/p/...`、`/api/...`），
  /// 私有站点不加 `Authorization` 会直接 401，界面上就成一片空白方块。
  final Map<String, String>? thumbnailHeaders;

  /// 缩略图的磁盘缓存 key。
  ///
  /// 签名直链的 query（含 expiry/signature）每次刷新都会变，若直接拿整条 URL
  /// 当 key，每次都会算一次 miss 并重新下载。调用方传「站点根 + 文件路径」进来，
  /// 与签名无关，同一张图始终命中同一条磁盘缓存；不传时退回 URL 本身。
  final String? cacheKey;

  /// 小写扩展名，用于在「未知类型」里再细分压缩包。
  final String extension;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final spec = _specOf(colorScheme);
    final hasThumb = !isDir && (thumbnailUrl?.isNotEmpty ?? false);
    // 缩略图只显示到 size×size，按物理像素解码即可。一张原图动辄几千像素，
    // 一个 2000 张图的目录若按原始分辨率解码会瞬间吃光内存、滚动直接卡死；
    // 这里把解码宽度钉在显示尺寸，内存/显存都降一个数量级。
    final cacheWidth = (size * MediaQuery.devicePixelRatioOf(context)).round();

    // 目录用专门的立体文件夹图标，其余类型走「圆角方块 + 类型 Glyph」
    if (isDir) {
      return FolderIcon(size: size);
    }

    final icon = Container(
      width: size,
      height: size,
      decoration: ShapeDecoration(
        shape: AppShape.all(size * 0.3),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: spec.colors,
        ),
      ),
      child: hasThumb
          ? ClipRRect(
              borderRadius: BorderRadius.circular(size * 0.3),
              // 用 CachedNetworkImage 而不是 Image.network：后者只有内存 ImageCache、
              // 没有磁盘缓存，离开目录或内存淘汰后重进/回看会把整目录重新下载一遍。
              // 这里走磁盘缓存（见 ThumbnailCacheManager），行为才对得上网页端的
              // HTTP 磁盘缓存——这是 2000 张图目录「加载极慢」的主因。
              child: CachedNetworkImage(
                imageUrl: thumbnailUrl!,
                cacheKey: cacheKey ?? thumbnailUrl,
                cacheManager: ThumbnailCacheManager.instance,
                httpHeaders: thumbnailHeaders,
                fit: BoxFit.cover,
                width: size,
                height: size,
                memCacheWidth: cacheWidth,
                maxWidthDiskCache: cacheWidth,
                maxHeightDiskCache: cacheWidth,
                // 缩略图秒开比淡入重要：短淡入即可，避免一帧又一帧空白
                fadeInDuration: const Duration(milliseconds: 120),
                fadeOutDuration: Duration.zero,
                // 加载 / 失败都退回类型 Glyph，2000 张图里破图才不会成片空洞
                placeholder: (_, _) => _glyphIcon(spec, colorScheme),
                errorWidget: (_, _, _) => _glyphIcon(spec, colorScheme),
              ),
            )
          : _glyphIcon(spec, colorScheme),
    );

    return RepaintBoundary(child: icon);
  }

  Widget _glyphIcon(_IconSpec spec, ColorScheme colorScheme) {
    return Center(
      child: GlyphIcon(spec.glyph, size: size * 0.5, color: spec.foreground),
    );
  }

  _IconSpec _specOf(ColorScheme colorScheme) {
    if (isDir) {
      return _IconSpec(
        glyph: AppGlyphs.folderFilled,
        colors: [
          colorScheme.primary,
          Color.lerp(colorScheme.primary, colorScheme.tertiary, 0.5)!,
        ],
        foreground: colorScheme.onPrimary,
      );
    }
    // 统一蓝调：不同文件类型只改明度与饱和度，
    // 保证列表整体仍是「淡蓝白」，不会五颜六色。
    final base = colorScheme.primary;
    Color tint(double toward, [double spread = 0.45]) => Color.lerp(
      base,
      Color.lerp(base, colorScheme.surface, toward)!,
      spread,
    )!;

    return switch (type) {
      2 => _IconSpec(
        glyph: AppGlyphs.video,
        colors: [base, tint(0.28)],
        foreground: colorScheme.onPrimary,
      ),
      3 => _IconSpec(
        glyph: AppGlyphs.audio,
        colors: [Color.lerp(base, colorScheme.tertiary, 0.35)!, tint(0.3)],
        foreground: colorScheme.onPrimary,
      ),
      4 => _IconSpec(
        glyph: AppGlyphs.text,
        colors: [
          colorScheme.surfaceContainerHigh,
          colorScheme.surfaceContainerHighest,
        ],
        foreground: colorScheme.onSurfaceVariant,
      ),
      5 => _IconSpec(
        glyph: AppGlyphs.image,
        colors: [tint(0.12), tint(0.42)],
        foreground: colorScheme.onSurface,
      ),
      _ => _IconSpec(
        glyph: _archiveExtensions.contains(extension)
            ? AppGlyphs.archive
            : AppGlyphs.file,
        colors: [
          colorScheme.surfaceContainerHigh,
          colorScheme.surfaceContainerHighest,
        ],
        foreground: colorScheme.onSurfaceVariant,
      ),
    };
  }

  static const _archiveExtensions = {
    'zip', 'rar', '7z', 'tar', 'gz', 'bz2', 'xz', 'iso', //
  };
}

/// 文件夹图标：双层卡片（后层标签页 + 前层带高光的主体）。
///
/// 之前用单色 Glyph 塞进圆角方块，扁平且和文件图标混在一起；
/// 改成手绘的立体文件夹后，列表里一眼就能分出目录。
class FolderIcon extends StatelessWidget {
  const FolderIcon({super.key, required this.size, this.colors});

  final double size;

  /// 由主题给出的主色对；未传时从 ColorScheme 推导。
  final List<Color>? colors;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final palette = colors ?? _defaultColorsOf(colorScheme);
    return SizedBox.square(
      dimension: size,
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _FolderPainter(
            back: palette.first,
            front: palette.last,
            highlight: colorScheme.surface.withValues(alpha: 0.22),
          ),
        ),
      ),
    );
  }

  static List<Color> _defaultColorsOf(ColorScheme colorScheme) {
    if (colorScheme.brightness == Brightness.dark) {
      return [
        Color.lerp(colorScheme.primary, colorScheme.tertiary, 0.55)!,
        Color.lerp(colorScheme.primary, colorScheme.tertiary, 0.2)!,
      ];
    }
    return [
      // 天蓝 → 柔蓝，和「淡蓝白」主色调一致
      Color.lerp(const Color(0xFF7FB3FF), colorScheme.primary, 0.35)!,
      Color.lerp(const Color(0xFF4F8DF7), colorScheme.primary, 0.2)!,
    ];
  }
}

class _FolderPainter extends CustomPainter {
  _FolderPainter({
    required this.back,
    required this.front,
    required this.highlight,
  });

  final Color back;
  final Color front;
  final Color highlight;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final radius = Radius.circular(w * 0.16);

    // 后层：文件夹的「标签」，略窄且上移
    final backRect = Rect.fromLTWH(w * 0.06, h * 0.14, w * 0.88, h * 0.5);
    final backPath = Path()
      ..addRRect(
        RRect.fromRectAndCorners(backRect, topLeft: radius, topRight: radius),
      );
    canvas.drawPath(
      backPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [back, front],
        ).createShader(backRect),
    );

    // 前层：带圆角的主体
    final frontRect = Rect.fromLTWH(w * 0.04, h * 0.3, w * 0.92, h * 0.56);
    final frontPath = Path()
      ..addRRect(RRect.fromRectAndRadius(frontRect, radius));

    canvas.drawPath(
      frontPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [front, Color.lerp(front, back, 0.45)!],
        ).createShader(frontRect),
    );

    // 顶部高光：一条细窄的亮边，模拟玻璃反光
    final shineRect = Rect.fromLTWH(
      frontRect.left + w * 0.06,
      frontRect.top + h * 0.045,
      frontRect.width - w * 0.12,
      h * 0.1,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(shineRect, Radius.circular(h * 0.05)),
      Paint()..color = highlight,
    );
  }

  @override
  bool shouldRepaint(_FolderPainter old) =>
      old.back != back || old.front != front || old.highlight != highlight;
}

class _IconSpec {
  const _IconSpec({
    required this.glyph,
    required this.colors,
    required this.foreground,
  });

  final Glyph glyph;
  final List<Color> colors;
  final Color foreground;
}

/// 文件类型的展示名。
String fileTypeLabel(int type, bool isDir) {
  if (isDir) {
    return '文件夹';
  }
  return switch (type) {
    2 => '视频',
    3 => '音频',
    4 => '文本',
    5 => '图片',
    _ => '文件',
  };
}

/// 一条滑入式进度条，用于传输卡片。
class SlimProgressBar extends StatelessWidget {
  const SlimProgressBar({super.key, required this.value, this.height = 6});

  /// 0..1；null 表示不定进度（条纹滚动）。
  final double? value;
  final double height;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: SizedBox(
        height: height,
        child: Stack(
          children: [
            Positioned.fill(
              child: ColoredBox(color: colorScheme.surfaceContainerHighest),
            ),
            if (value == null)
              const Positioned.fill(child: _IndeterminateSweep())
            else
              // 数值变化时用 260ms 的缓出补间，避免进度条抖动
              TweenAnimationBuilder<double>(
                tween: Tween(end: value!.clamp(0.0, 1.0)),
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                builder: (context, animated, _) => FractionallySizedBox(
                  alignment: AlignmentDirectional.centerStart,
                  widthFactor: animated,
                  // 必须给 heightFactor：Stack 给的是 0..height 的松约束，
                  // 只写 widthFactor 时填充条会拿到 0 高度，进度条看起来
                  // 只有轨道、永远不动。
                  heightFactor: 1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          colorScheme.primary,
                          Color.lerp(
                            colorScheme.primary,
                            colorScheme.tertiary,
                            0.6,
                          )!,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 不定进度：一条来回扫动的光带。
class _IndeterminateSweep extends StatefulWidget {
  const _IndeterminateSweep();

  @override
  State<_IndeterminateSweep> createState() => _IndeterminateSweepState();
}

class _IndeterminateSweepState extends State<_IndeterminateSweep>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = _controller.value;
        return FractionallySizedBox(
          alignment: AlignmentDirectional(-1 + 2 * t, 0),
          widthFactor: 0.38,
          child: ColoredBox(color: colorScheme.primary),
        );
      },
    );
  }
}

/// 计数数字的滚动切换：数字变化时旧值上移淡出、新值下方升起。
class RollingNumber extends StatelessWidget {
  const RollingNumber({
    super.key,
    required this.value,
    required this.style,
    this.duration = const Duration(milliseconds: 320),
  });

  final String value;
  final TextStyle style;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: AnimatedSwitcher(
        duration: duration,
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) {
          final incoming = child.key == ValueKey(value);
          return SlideTransition(
            position: Tween(
              begin: Offset(0, incoming ? 0.55 : -0.55),
              end: Offset.zero,
            ).animate(animation),
            child: FadeTransition(opacity: animation, child: child),
          );
        },
        child: Text(value, key: ValueKey(value), style: style),
      ),
    );
  }
}

/// 从 0 数到目标值的数字动画，用于仪表盘首次进入。
class CountUpText extends StatelessWidget {
  const CountUpText({
    super.key,
    required this.value,
    required this.format,
    required this.style,
    this.duration = const Duration(milliseconds: 900),
  });

  final double value;
  final String Function(double) format;
  final TextStyle style;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: value),
      duration: context.motionDuration(duration),
      curve: Curves.easeOutCubic,
      builder: (context, animated, _) => Text(format(animated), style: style),
    );
  }
}

/// 一个会呼吸的圆点，表示“在线 / 已连接”。
class PulsingDot extends StatefulWidget {
  const PulsingDot({super.key, required this.color, this.size = 8});

  final Color color;
  final double size;

  @override
  State<PulsingDot> createState() => _PulsingDotState();
}

class _PulsingDotState extends State<PulsingDot>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: widget.size * 2.6,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = _controller.value;
          // 扩散环：0→1 放大同时淡出
          final ringScale = 1 + t * 1.5;
          final ringAlpha = (1 - t).clamp(0.0, 1.0) * 0.5;
          return Stack(
            alignment: Alignment.center,
            children: [
              Transform.scale(
                scale: ringScale,
                child: Container(
                  width: widget.size,
                  height: widget.size,
                  decoration: ShapeDecoration(
                    color: widget.color.withValues(alpha: ringAlpha),
                    shape: AppShape.circle,
                  ),
                ),
              ),
              Container(
                width: widget.size,
                height: widget.size,
                decoration: ShapeDecoration(
                  color: widget.color,
                  shape: AppShape.circle,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 存储环形图：进度弧从 0 扫到目标值，中心显示已用容量。
class StorageRing extends StatelessWidget {
  const StorageRing({
    super.key,
    required this.fraction,
    required this.label,
    required this.caption,
    this.size = 132,
  });

  final double fraction;
  final String label;
  final String caption;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: fraction.clamp(0.0, 1.0)),
      duration: context.motionDuration(const Duration(milliseconds: 1100)),
      curve: Curves.easeOutCubic,
      builder: (context, animated, _) => SizedBox.square(
        dimension: size,
        child: CustomPaint(
          painter: _RingPainter(
            fraction: animated,
            track: colorScheme.surfaceContainerHighest,
            gradient: [
              colorScheme.primary,
              Color.lerp(colorScheme.primary, colorScheme.tertiary, 0.7)!,
            ],
          ),
          child: Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  label,
                  style: AppTextStyle.title2
                      .of(context)
                      .copyWith(color: colorScheme.onSurface),
                ),
                const SizedBox(height: 2),
                Text(
                  caption,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.fraction,
    required this.track,
    required this.gradient,
  });

  final double fraction;
  final Color track;
  final List<Color> gradient;

  static const _stroke = 11.0;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(0, 0, size.width, size.height);
    final arcRect = rect.deflate(_stroke / 2);

    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.round
      ..color = track;

    final foreground = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.round
      ..shader = SweepGradient(
        startAngle: -math.pi / 2,
        endAngle: 3 * math.pi / 2,
        colors: [...gradient, gradient.first],
        transform: const GradientRotation(-math.pi / 2),
      ).createShader(arcRect);

    // 从 12 点方向开始
    canvas.drawArc(arcRect, -math.pi / 2, 2 * math.pi, false, trackPaint);
    if (fraction > 0) {
      canvas.drawArc(
        arcRect,
        -math.pi / 2,
        2 * math.pi * fraction,
        false,
        foreground,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.fraction != fraction ||
      old.track != track ||
      old.gradient != gradient;
}
