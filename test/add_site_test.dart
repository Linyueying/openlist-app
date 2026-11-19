import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/l10n/app_localizations.dart';
import 'package:openlist_app/src/pages/login_page.dart';
import 'package:openlist_app/src/pages/settings_page.dart';
import 'package:openlist_app/src/providers/app_providers.dart';
import 'package:openlist_app/src/theme/openlist_theme.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:openlist_app/src/utils/app_logger.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 「切换站点」面板里的「添加站点」。
void main() {
  late PreferencesStore store;
  late bool logging;

  setUp(() async {
    logging = appLogger.enabled;
    appLogger.enabled = false;
    SharedPreferences.setMockInitialValues({});
    store = PreferencesStore(await SharedPreferences.getInstance());
    await store.writeAccounts(const [
      ServerAccount(
        id: 'https://pan.example.com',
        baseUrl: 'https://pan.example.com',
        username: 'bob',
        token: 'token-1',
      ),
    ]);
    await store.writeActiveAccountId('https://pan.example.com');
  });

  tearDown(() => appLogger.enabled = logging);

  Future<void> pump(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(3000, 6300);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [preferencesStoreProvider.overrideWithValue(store)],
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
          // showSheet 需要 ViewScope 判断移动/桌面布局，主入口也是这样包的
          builder: (context, child) {
            final size = MediaQuery.sizeOf(context);
            return ViewScope(
              size: size,
              isMobile: size.width < 600,
              child: child ?? const SizedBox.shrink(),
            );
          },
          home: home,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// 登录页有常驻呼吸动画，不能用 pumpAndSettle。
  Future<void> settleRoute(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('切换站点面板底部有「添加站点」，点进去是干净的登录表单', (tester) async {
    await pump(tester, const SettingsPage());

    await tester.tap(find.text('切换站点'));
    await tester.pumpAndSettle();

    expect(find.text('bob · pan.example.com'), findsOneWidget);
    expect(find.text('添加站点'), findsOneWidget);

    await tester.tap(find.text('添加站点'));
    await settleRoute(tester);
    await settleRoute(tester);

    // 已进入登录页的「添加站点」模式
    expect(find.byType(LoginPage), findsOneWidget);
    expect(find.text('添加站点'), findsOneWidget);
    expect(find.text('登录后加入站点列表，随时一键切换'), findsOneWidget);

    // 不预填已有站点：地址框是空的
    final fields = tester
        .widgetList<EditableText>(find.byType(EditableText))
        .toList();
    expect(fields.first.controller.text, isEmpty);
    expect(fields[1].controller.text, isEmpty);

    // 左上角返回键可用（它压在整屏滚动视图之上，不能被吃掉点击）
    await tester.tap(find.byKey(const ValueKey('login-back')));
    await settleRoute(tester);
    await settleRoute(tester);
    expect(find.byType(LoginPage), findsNothing);
    expect(find.text('切换站点'), findsOneWidget);
  });

  testWidgets('首次登录页仍会预填最近使用的站点', (tester) async {
    await pump(tester, const LoginPage(hasSavedAccounts: true));
    await settleRoute(tester);

    final fields = tester
        .widgetList<EditableText>(find.byType(EditableText))
        .toList();
    expect(fields.first.controller.text, 'https://pan.example.com');
    expect(fields[1].controller.text, 'bob');
    // 添加站点模式才有的返回键不该出现
    expect(find.text('登录后加入站点列表，随时一键切换'), findsNothing);
  });
}
