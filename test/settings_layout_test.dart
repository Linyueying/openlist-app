import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/l10n/app_localizations.dart';
import 'package:openlist_app/src/pages/settings_page.dart';
import 'package:openlist_app/src/providers/app_providers.dart';
import 'package:openlist_app/src/theme/openlist_theme.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:openlist_app/src/utils/app_logger.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 设置页的分区顺序与日志开关。
void main() {
  late PreferencesStore store;
  late bool logging;

  setUp(() async {
    logging = appLogger.enabled;
    appLogger.enabled = false;
    SharedPreferences.setMockInitialValues({});
    store = PreferencesStore(await SharedPreferences.getInstance());
  });

  tearDown(() => appLogger.enabled = logging);

  Future<void> pumpSettings(
    WidgetTester tester, {
    ServerAccount? account,
    Widget home = const SettingsPage(),
  }) async {
    // 整页一次性布局出来，才好在测试里比较各分区的纵向位置；
    // 默认视口只有 800dp 高，ListView 会把下半页当懒加载丢掉。
    // 测试字体是方块字（Ahem），中文比真机宽得多，所以横向给足空间，
    // 免得被字宽造成的溢出打断。
    // 设置页新增了「传输」分区，视口再高一些，保证「关于」也能一次布局出来。
    tester.view.physicalSize = const Size(3000, 9600);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          preferencesStoreProvider.overrideWithValue(store),
          activeAccountProvider.overrideWithValue(account),
        ],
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
          home: home,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('分区自上而下：账户 → 外观 → 连接 → 诊断 → 关于', (tester) async {
    await pumpSettings(tester);

    const order = ['账户', '外观', '连接', '诊断', '关于'];
    final positions = [
      for (final title in order) tester.getTopLeft(find.text(title)).dy,
    ];
    for (var i = 1; i < positions.length; i++) {
      expect(
        positions[i],
        greaterThan(positions[i - 1]),
        reason: '${order[i]} 应排在 ${order[i - 1]} 之后',
      );
    }
    // 浏览类、播放行为、字幕样式都从设置页移除了（分别归文件页/播放器）
    expect(find.text('列表显示与排序'), findsNothing);
    expect(find.text('自动播放下一集'), findsNothing);
    expect(find.text('续播'), findsNothing);
    expect(find.text('播放手势'), findsNothing);
    expect(find.text('字幕样式'), findsNothing);
    expect(find.text('显示隐藏文件'), findsNothing);
    expect(find.text('显示方式'), findsNothing);
    // 日志开关在诊断里，默认关闭
    expect(find.text('记录运行日志'), findsOneWidget);
    expect(find.text('未记录'), findsOneWidget);
  });

  testWidgets('浏览与倍速选项不再出现在设置页，只留全局项', (tester) async {
    await pumpSettings(tester);

    // 视图 / 排序 / 方向 / 隐藏文件 / 默认倍速都归各自的页面管
    for (final label in ['显示方式', '排序方式', '排序方向', '显示隐藏文件', '默认倍速']) {
      expect(find.text(label), findsNothing, reason: '$label 不该再出现在设置页');
    }
    // 主题这种全局项仍然在
    expect(find.text('主题模式'), findsOneWidget);
  });

  testWidgets('管理后台并进账户组，不再单独成段', (tester) async {
    await pumpSettings(
      tester,
      account: const ServerAccount(
        id: 'https://pan.example.com',
        baseUrl: 'https://pan.example.com',
        username: 'admin',
        token: 'token',
        isAdmin: true,
      ),
    );

    expect(find.text('管理后台'), findsOneWidget);
    // 不再有独立的「管理」分段
    expect(find.text('管理'), findsNothing);

    final accountY = tester.getTopLeft(find.text('账户')).dy;
    final adminY = tester.getTopLeft(find.text('管理后台')).dy;
    final appearanceY = tester.getTopLeft(find.text('外观')).dy;
    expect(adminY, greaterThan(accountY), reason: '应排在「账户」标题之下');
    expect(adminY, lessThan(appearanceY), reason: '应留在账户组里，不另起一段');
  });

  testWidgets('传输收进二级页：主页不堆并发控件，子页才有', (tester) async {
    await pumpSettings(tester);
    // 主页不再直接展开并发 / 限速控件
    expect(find.text('同时下载'), findsNothing);
    expect(find.text('同时上传'), findsNothing);
    expect(find.text('仅 WiFi 传输'), findsNothing);
    // 有「传输」二级入口（分区标题 + 行标签）
    expect(find.text('传输'), findsWidgets);

    await pumpSettings(tester, home: const TransferSettingsPage());
    expect(find.text('同时下载'), findsOneWidget);
    expect(find.text('同时上传'), findsOneWidget);
    expect(find.text('仅 WiFi 传输'), findsOneWidget);
  });

  testWidgets('打开日志开关会持久化并启动日志器', (tester) async {
    await pumpSettings(tester);
    expect(find.text('未记录'), findsOneWidget);

    // 设置页现在只剩「记录运行日志」一个开关
    await tester.tap(find.byType(Switch).last);
    await tester.pumpAndSettle();

    expect(appLogger.enabled, isTrue);
    expect(store.readPreferences().logEnabled, isTrue);
    expect(find.text('0 条'), findsOneWidget);

    // 再关一次：状态与偏好一起回退
    await tester.tap(find.byType(Switch).last);
    await tester.pumpAndSettle();
    expect(appLogger.enabled, isFalse);
    expect(store.readPreferences().logEnabled, isFalse);
    expect(find.text('未记录'), findsOneWidget);
  });

  test('日志默认关闭，关闭时不记录任何内容', () {
    final logger = AppLogger();
    addTearDown(logger.dispose);
    expect(logger.enabled, isFalse);
    logger.info('测试', '不会进队列');
    expect(logger.entries, isEmpty);

    logger.enabled = true;
    logger.info('测试', '进队列');
    expect(logger.entries, hasLength(1));
  });

  test('偏好 JSON 默认不记录日志，老数据也能安全读', () {
    expect(const AppPreferences().logEnabled, isFalse);
    final restored = AppPreferences.fromJson(const {
      'themeMode': 'dark',
      'viewMode': 'grid',
    });
    expect(restored.logEnabled, isFalse);
    expect(
      AppPreferences.fromJson(const {'logEnabled': true}).logEnabled,
      isTrue,
    );
  });
}
