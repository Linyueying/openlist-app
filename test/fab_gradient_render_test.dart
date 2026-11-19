import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' show Colors;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/theme/openlist_theme.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:prism_ui/hct/hct.dart';
import 'package:prism_ui/prism_ui.dart';

void main() {
  testWidgets('upload FAB 渐变不含紫色', (tester) async {
    final theme = OpenListTheme.light(const AppPreferences());
    final s = theme.colorScheme;

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(size: Size(120, 120)),
          child: Theme(
            data: theme,
            child: Center(
              child: RepaintBoundary(
                key: const ValueKey('fab'),
                child: Container(
                  width: 54,
                  height: 54,
                  decoration: ShapeDecoration(
                    shape: AppShape.all(19),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        Color.lerp(s.primary, const Color(0xFFFFFFFF), 0.16)!,
                        s.primary,
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('fab')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1.0);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File(
        'build/fab_after.png',
      ).writeAsBytes(bytes!.buffer.asUint8List());
    });

    // 逐像素检查色相：全部必须 < 280°
    final data = await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1.0);
      final bd = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return bd!.buffer.asUint8List();
    });
    var purple = 0;
    var sampled = 0;
    for (var i = 0; i + 3 < data!.length; i += 4) {
      final r = data[i], g = data[i + 1], b = data[i + 2], a = data[i + 3];
      if (a < 200) continue;
      sampled++;
      final hct = Hct.fromInt((a << 24) | (r << 16) | (g << 8) | b);
      if (hct.hue >= 280 && hct.hue <= 340) purple++;
    }
    // ignore: avoid_print
    print('FAB sampled=$sampled purple=$purple');
    expect(purple, 0, reason: '渐变里仍有紫色像素');
  });
}
