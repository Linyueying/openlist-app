import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/l10n/app_localizations.dart';
import 'package:openlist_app/src/theme/openlist_theme.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:openlist_app/src/widgets/app_text_field.dart';
import 'package:prism_ui/prism_ui.dart';

/// 回归：输入框不能是「白底 + 蓝色椭圆框」。
///
/// 之前各页面自绘 `Container(SurfaceLevel.block) + InputDecoration.collapsed`：
/// 底色是浅色块、圆角各页自己写，聚焦时 Flutter 默认主题再叠一层描边，
/// 叠出来就是个白底蓝圈。现在统一走 [AppTextField] /
/// prism_ui 的 `FilledInputTheme`：底色取凸起表面，聚焦才描主色边。
void main() {
  Future<void> pumpField(
    WidgetTester tester, {
    bool obscure = false,
    String? hint = '输入点东西',
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        child: PrismApp(
          title: 'test',
          theme: OpenListTheme.light(const AppPreferences()),
          darkTheme: OpenListTheme.dark(const AppPreferences()),
          localizationsDelegates: const [
            AppUiLocalizations.delegate,
            DefaultWidgetsLocalizations.delegate,
          ],
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          builder: (context, child) {
            final size = MediaQuery.sizeOf(context);
            return ViewScope(
              size: size,
              isMobile: size.width < 600,
              child: child ?? const SizedBox.shrink(),
            );
          },
          home: Surface(
            color: const Color(0xFFFFFFFF),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: AppTextField(
                controller: TextEditingController(),
                hint: hint,
                obscure: obscure,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('输入框走设计系统的胶囊底色，不是白底方块', (tester) async {
    await pumpField(tester);

    // 外层必须是 FilledInputTheme —— 这是 prism_ui 的输入框规范
    expect(find.byType(FilledInputTheme), findsOneWidget);

    // 填充色来自凸起表面，不等于纯白（白底就是这个 bug 的症状）
    final theme = tester
        .widget<FilledInputTheme>(find.byType(FilledInputTheme))
        .fillColor;
    expect(theme, isNull, reason: '用默认凸起表面色，不要自己指定纯白');

    // 填充开启、失焦无边框、聚焦描主色 —— 这是 FilledInputTheme 的契约
    final decoration = InputDecorationTheme.of(
      tester.element(find.byType(TextField)),
    );
    expect(decoration.filled, isTrue);
    expect(decoration.enabledBorder, isNotNull);
    expect(decoration.focusedBorder, isNotNull);
  });

  testWidgets('聚焦后才出现主色描边，说明框本身不再自带默认边框', (tester) async {
    await pumpField(tester);

    final field = find.byType(TextField);
    final before = InputDecorationTheme.of(tester.element(field));
    // 失焦态：设计系统给的是 BorderSide.none（宽度 0），不画任何框
    expect(before.enabledBorder!.borderSide.width, 0);

    await tester.tap(field);
    await tester.pumpAndSettle();
    final after = InputDecorationTheme.of(tester.element(field));
    expect(after.focusedBorder!.borderSide.width, greaterThanOrEqualTo(1.5));
    expect(
      after.focusedBorder!.borderSide.color,
      isNot(const Color(0x00000000)),
    );
  });
}
