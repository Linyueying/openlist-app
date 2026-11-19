import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/l10n/app_localizations.dart';
import 'package:openlist_app/src/pages/admin_page.dart';
import 'package:openlist_app/src/providers/app_providers.dart';
import 'package:openlist_app/src/providers/server_task_providers.dart';
import 'package:openlist_app/src/theme/openlist_theme.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:openlist_app/src/utils/app_logger.dart';
import 'package:prism_ui/prism_ui.dart';

/// 回归：管理后台「设置」分页的配置项不能贴到屏幕两边。
///
/// 之前这里的 `CustomScrollView` 没有横向内边距，一行行卡片直接顶到边缘，
/// 和 App 里其他列表（16dp）对不上。
void main() {
  testWidgets('设置分页左右留出 16dp 内边距', (tester) async {
    final logging = appLogger.enabled;
    appLogger.enabled = false;
    addTearDown(() => appLogger.enabled = logging);
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          alistClientProvider.overrideWithValue(
            AlistClient(
              baseUrl: 'https://pan.example.com',
              dio: Dio()..httpClientAdapter = _SettingAdapter(),
            ),
          ),
          activeAccountProvider.overrideWithValue(null),
          serverTaskProvider.overrideWith(_FakeServerTasks.new),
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
          home: const AdminPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    // 找一个已收录的配置项，量它的左右边界
    // 顶部有「重置签名令牌」危险操作卡
    expect(find.text('重置令牌'), findsOneWidget);
    expect(find.text('重置签名令牌'), findsOneWidget);

    final row = find.text('站点名称');
    expect(row, findsOneWidget);

    final screenWidth =
        tester.view.physicalSize.width / tester.view.devicePixelRatio;
    final card = find.ancestor(of: row, matching: find.byType(Container)).first;
    final left = tester.getTopLeft(card).dx;
    final right = screenWidth - tester.getTopRight(card).dx;

    // 页面级 16dp；分组内部的 8dp 是分组自己的内缩，不算在卡片外沿
    expect(left, greaterThanOrEqualTo(16), reason: '左边不能贴屏幕');
    expect(right, greaterThanOrEqualTo(16), reason: '右边不能贴屏幕');
    expect(left, closeTo(right, 1), reason: '左右边距应对称');
  });
}

class _SettingAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final data = switch (options.path) {
      '/api/admin/setting/list' => [
        {
          'key': 'site_title',
          'value': 'OpenList',
          'help': '',
          'type': 'string',
          'options': '',
          'group': 1,
          'flag': 0,
        },
        {
          'key': 'announcement',
          'value': '',
          'help': '站点公告',
          'type': 'text',
          'options': '',
          'group': 1,
          'flag': 0,
        },
      ],
      '/api/public/settings' => <String, dynamic>{},
      _ => null,
    };
    if (data == null) {
      return ResponseBody.fromString(
        jsonEncode({'code': 200, 'message': 'success', 'data': {}}),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    return ResponseBody.fromString(
      jsonEncode({'code': 200, 'message': 'success', 'data': data}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _FakeServerTasks extends ServerTaskNotifier {
  @override
  Future<void> refresh() async {}
}
