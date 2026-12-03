import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

/// 应用版本号，与 pubspec 的 `version` 保持一致。
///
/// 单独放在这里供日志与设置页引用，避免各处硬编码。
const appVersion = '1.0.5';
const appVersionCode = 45;

/// 全局根导航器 key。
///
/// 状态层（如传输完成、请求失败）需要在不持有 BuildContext 的地方弹提示，
/// 有了它就能定位到 `BannerHostState`。
final appNavigatorKey = GlobalKey<NavigatorState>();

/// 轻量提示：iOS 通知横幅样式，3 秒后自动消失。
///
/// 与 FlClash 的做法一致 —— 所有非阻塞反馈都走 banner，
/// 只有需要用户决策的才用对话框。
void banner(
  String text, {
  BannerLevel level = BannerLevel.info,
  VoidCallback? onTap,
}) {
  if (text.isEmpty) {
    return;
  }
  final context = appNavigatorKey.currentContext;
  if (context == null) {
    return;
  }
  BannerHost.maybeOf(context)?.show(text, level: level, onTap: onTap);
}

/// 统一的页面路由：使用 prism_ui 的卡片式转场（圆角展开 + 淡入）。
CardPageRoute<T> pageRoute<T>(WidgetBuilder builder, {String? name}) =>
    CardPageRoute<T>(
      settings: RouteSettings(name: name),
      builder: builder,
    );
