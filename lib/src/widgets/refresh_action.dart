import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../icons/app_glyphs.dart';

/// 带动画的刷新按钮。
///
/// 之前的刷新是「点一下，什么也没有」—— 请求已经在跑，但界面上
/// 没有任何变化，用户会以为没点着，然后连点好几次。
///
/// 这里做三件事：
/// 1. 点击后图标持续旋转，直到 [onRefresh] 的 Future 结束；
/// 2. 旋转期间禁用点击，避免重复请求；
/// 3. 尊重系统「减弱动态效果」：关闭动画时只显示静态图标，
///    但用透明度变化表示忙碌。
class RefreshAction extends StatefulWidget {
  const RefreshAction({
    super.key,
    required this.onRefresh,
    this.size = 36,
    this.iconSize = 16,
    this.tooltip = '刷新',
  });

  /// 实际执行的刷新动作。返回的 Future 结束时停止动画。
  final Future<void> Function() onRefresh;
  final double size;
  final double iconSize;
  final String tooltip;

  @override
  State<RefreshAction> createState() => _RefreshActionState();
}

class _RefreshActionState extends State<RefreshAction>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  var _busy = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _trigger() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    // 转一整圈要 900ms；请求通常更久，所以用 repeat 而不是 forward
    _controller.repeat();
    try {
      await widget.onRefresh();
    } on Object {
      // 刷新失败由调用方自己提示，这里只负责把动画停下来
    } finally {
      if (mounted) {
        _controller.stop();
        _controller.reset();
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final reduceMotion =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;

    final icon = GlyphIcon(
      AppGlyphs.refresh,
      size: widget.iconSize,
      color: _busy ? colorScheme.primary : colorScheme.onSurfaceVariant,
    );

    return Semantics(
      button: true,
      label: widget.tooltip,
      child: PressRegion(
        // 忙碌时 onTap 传 null，PressRegion 会自己忽略点击
        onTap: _busy ? null : () => unawaited(_trigger()),
        child: Container(
          width: widget.size,
          height: widget.size,
          alignment: Alignment.center,
          decoration: ShapeDecoration(
            color: SurfaceLevel.block.colorOf(colorScheme),
            shape: AppShape.full,
          ),
          child: reduceMotion
              // 减弱动效：不转圈，用透明度呼吸表示忙碌
              ? AnimatedOpacity(
                  opacity: _busy ? 0.45 : 1,
                  duration: const Duration(milliseconds: 160),
                  child: icon,
                )
              : RotationTransition(turns: _controller, child: icon),
        ),
      ),
    );
  }
}
