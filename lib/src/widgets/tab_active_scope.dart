import 'package:flutter/widgets.dart';

/// 告诉页面「当前这个 tab 是不是正在前台」。
///
/// 首页用 `IndexedStack` 保活所有 tab，非激活的页面依然挂载着。
/// 页面级的返回处理（`PopScope`、预测性返回手势）必须知道自己有没有在显示，
/// 否则在设置页按返回键，被弹掉的是文件页的目录栈。
class TabActiveScope extends InheritedWidget {
  const TabActiveScope({super.key, required this.active, required super.child});

  final bool active;

  /// 没有外壳包裹时（单页测试、独立打开）默认视为前台。
  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TabActiveScope>()?.active ??
      true;

  @override
  bool updateShouldNotify(TabActiveScope oldWidget) =>
      active != oldWidget.active;
}
