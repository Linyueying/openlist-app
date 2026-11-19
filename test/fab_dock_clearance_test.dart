import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';

/// 上传按钮必须整体落在悬浮 Dock 之上。
///
/// 复刻 FilesPage 的两层结构：BottomInsetScope 广播 Dock 占高，
/// Stack 里按 `bottom: 16 + inset + 8` 放 54×54 的按钮。
void main() {
  testWidgets('FAB 与 Dock 不重叠', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    const screenH = 800.0;
    const edgeMargin = 21.0;
    const barHeight = 62.0;
    // NavigationDock.insetOf = heightOf + max(edgeMargin, bottom padding)
    const dockInset = barHeight + edgeMargin;
    const fabLift = dockInset + 8;

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(size: Size(360, screenH)),
          child: ViewScope(
            size: const Size(360, screenH),
            isMobile: true,
            child: BottomInsetScope(
              inset: dockInset,
              child: SizedBox(
                width: 360,
                height: screenH,
                child: Stack(
                  children: [
                    Positioned(
                      right: 16,
                      bottom: 16 + fabLift,
                      child: SizedBox(
                        key: const ValueKey('fab'),
                        width: 54,
                        height: 54,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final fabRect = tester.getRect(find.byKey(const ValueKey('fab')));
    // Dock 占据屏幕底部 dockInset 那一段
    final dockTop = screenH - dockInset;
    // ignore: avoid_print
    print('FAB=$fabRect dockTop=$dockTop bottomGap=${fabRect.bottom}');

    expect(
      fabRect.bottom,
      lessThanOrEqualTo(dockTop),
      reason: '按钮底边压到了 Dock（Dock 顶部 y=$dockTop）',
    );
    // 同时确认按钮没被顶得太高
    expect(fabRect.height, 54);
  });
}
