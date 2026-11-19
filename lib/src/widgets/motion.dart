import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

/// 一组可复用的入场/交互动效。
///
/// 全部尊重系统的「减弱动态效果」：时长经 `context.motionDuration` 归零。
/// 设计原则与 FlClash 一致——动效要轻、要短、要跟着手指走，
/// 不做与内容无关的装饰性位移。

/// 列表项交错淡入 + 上浮。
///
/// [index] 决定延迟，[step] 控制相邻间距。
/// 只在前 [limit] 项延迟，避免长列表末尾等太久。
class StaggeredFadeIn extends StatefulWidget {
  const StaggeredFadeIn({
    super.key,
    required this.index,
    required this.child,
    this.step = const Duration(milliseconds: 34),
    this.limit = 12,
    this.offset = 14,
  });

  final int index;
  final Widget child;
  final Duration step;
  final int limit;
  final double offset;

  @override
  State<StaggeredFadeIn> createState() => _StaggeredFadeInState();
}

class _StaggeredFadeInState extends State<StaggeredFadeIn>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  late final _curve = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
  );

  @override
  void initState() {
    super.initState();
    final delay = widget.step * math.min(widget.index, widget.limit);
    if (delay == Duration.zero) {
      _controller.forward();
    } else {
      Future<void>.delayed(delay, () {
        if (mounted) {
          _controller.forward();
        }
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final duration = context.motionDuration(const Duration(milliseconds: 420));
    if (duration == Duration.zero) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: _curve,
      builder: (context, child) => Opacity(
        opacity: _curve.value.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(0, (1 - _curve.value) * widget.offset),
          child: child,
        ),
      ),
      child: widget.child,
    );
  }
}

/// 按压缩放：手指按下时轻微缩小，松开回弹。
///
/// 比 prism_ui 的 PressRegion 更轻，适合整卡片的点击反馈。
class PressScale extends StatefulWidget {
  const PressScale({
    super.key,
    required this.child,
    this.onTap,
    this.scale = 0.97,
    this.enabled = true,
  });

  final Widget child;
  final VoidCallback? onTap;
  final double scale;
  final bool enabled;

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  var _pressed = false;

  void _set(bool value) {
    if (!widget.enabled || _pressed == value) {
      return;
    }
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _set(true),
      onTapUp: (_) => _set(false),
      onTapCancel: () => _set(false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _pressed ? widget.scale : 1,
        duration: context.motionDuration(const Duration(milliseconds: 140)),
        curve: Curves.easeOutCubic,
        child: widget.child,
      ),
    );
  }
}

/// 切换内容时交叉淡入并轻微缩放，用于数字、徽标、状态文字。
class FadeSwap extends StatelessWidget {
  const FadeSwap({
    super.key,
    required this.child,
    this.duration = const Duration(milliseconds: 240),
    this.alignment = Alignment.centerLeft,
  });

  final Widget child;
  final Duration duration;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: context.motionDuration(duration),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      layoutBuilder: (current, previous) =>
          Stack(alignment: alignment, children: [...previous, ?current]),
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: Tween(begin: 0.94, end: 1.0).animate(animation),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

/// 进度环：从 0 扫入，数值变化时平滑补间。
class ProgressRing extends StatelessWidget {
  const ProgressRing({
    super.key,
    required this.value,
    this.size = 28,
    this.stroke = 3,
    this.color,
    this.track,
  });

  /// 0..1；null 表示不定进度。
  final double? value;
  final double size;
  final double stroke;
  final Color? color;
  final Color? track;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    if (value == null) {
      return SizedBox.square(
        dimension: size,
        child: ActivityIndicator(size: size * 0.8),
      );
    }
    return TweenAnimationBuilder<double>(
      tween: Tween(end: value!.clamp(0.0, 1.0)),
      duration: context.motionDuration(const Duration(milliseconds: 500)),
      curve: Curves.easeOutCubic,
      builder: (context, animated, _) => SizedBox.square(
        dimension: size,
        child: CustomPaint(
          painter: _RingPainter(
            value: animated,
            stroke: stroke,
            color: color ?? colorScheme.primary,
            track: track ?? colorScheme.surfaceContainerHighest,
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.value,
    required this.stroke,
    required this.color,
    required this.track,
  });

  final double value;
  final double stroke;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(
      0,
      0,
      size.width,
      size.height,
    ).deflate(stroke / 2);
    canvas.drawArc(
      rect,
      -math.pi / 2,
      2 * math.pi,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = track,
    );
    if (value <= 0) {
      return;
    }
    canvas.drawArc(
      rect,
      -math.pi / 2,
      2 * math.pi * value,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.value != value || old.color != color || old.track != track;
}

/// 从下方推入并淡出的页面切换容器，用于同一页面内的 tab 内容切换。
class SlideFadeSwitcher extends StatelessWidget {
  const SlideFadeSwitcher({
    super.key,
    required this.index,
    required this.child,
  });

  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: context.motionDuration(const Duration(milliseconds: 260)),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) {
        final offset = Tween(
          begin: const Offset(0, 0.035),
          end: Offset.zero,
        ).animate(animation);
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(position: offset, child: child),
        );
      },
      child: KeyedSubtree(key: ValueKey(index), child: child),
    );
  }
}

/// 表情式强调：弹一下再回落，用于「操作成功」等瞬间反馈。
class PopEmphasis extends StatefulWidget {
  const PopEmphasis({super.key, required this.trigger, required this.child});

  /// 每次值变化触发一次弹动。
  final Object trigger;
  final Widget child;

  @override
  State<PopEmphasis> createState() => _PopEmphasisState();
}

class _PopEmphasisState extends State<PopEmphasis>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 460),
  );

  late final _scale = TweenSequence<double>([
    TweenSequenceItem<double>(
      tween: Tween<double>(begin: 1, end: 1.12),
      weight: 32,
    ),
    TweenSequenceItem<double>(
      tween: Tween<double>(
        begin: 1.12,
        end: 1,
      ).chain(CurveTween(curve: Curves.easeOutBack)),
      weight: 68,
    ),
  ]).animate(_controller);

  @override
  void didUpdateWidget(PopEmphasis old) {
    super.didUpdateWidget(old);
    if (old.trigger != widget.trigger) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ScaleTransition(scale: _scale, child: widget.child);
  }
}
