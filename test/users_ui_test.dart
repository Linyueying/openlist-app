import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/l10n/app_localizations.dart';
import 'package:openlist_app/src/pages/admin_page.dart';
import 'package:openlist_app/src/pages/user_editor_page.dart';
import 'package:openlist_app/src/providers/app_providers.dart';
import 'package:openlist_app/src/providers/server_task_providers.dart';
import 'package:openlist_app/src/theme/openlist_theme.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:openlist_app/src/utils/app_logger.dart';
import 'package:prism_ui/prism_ui.dart';

/// 用户管理 / 用户编辑页的界面测试：真的把页面挂起来，
/// 验证列表字段、权限开关数量，以及保存时发出去的整行载荷。
void main() {
  Future<ProviderContainer> pump(WidgetTester tester, Widget child) async {
    final logging = appLogger.enabled;
    appLogger.enabled = false;
    addTearDown(() => appLogger.enabled = logging);
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    final adapter = _UserAdapter();
    addTearDown(() => adapter.requests.clear());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          alistClientProvider.overrideWithValue(
            AlistClient(
              baseUrl: 'https://pan.example.com',
              dio: Dio()..httpClientAdapter = adapter,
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
          home: child,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(tester.element(find.byType(PrismApp)));
  }

  testWidgets('用户列表展示角色、基础目录与权限计数', (tester) async {
    await pump(tester, const AdminPage());
    await tester.tap(find.text('用户'));
    await tester.pumpAndSettle();

    expect(find.text('bob'), findsOneWidget);
    expect(find.text('管理员'), findsOneWidget);
    expect(find.textContaining('/电影'), findsOneWidget);
    // bob: 允许 2 项；alice: 一项都不允许
    expect(find.text('2 / 16 项权限'), findsOneWidget);
    expect(find.text('0 / 16 项权限'), findsOneWidget);
    expect(find.text('已停用'), findsNothing);
  });

  testWidgets('编辑用户：16 个权限开关，保存时带齐整行字段', (tester) async {
    await pump(tester, const UserEditorPage(userId: 7));

    expect(find.text('编辑用户'), findsOneWidget);
    expect(find.text('bob'), findsOneWidget);
    // 2 个状态开关 + 16 个权限位
    expect(find.byType(Switch), findsNWidgets(18));

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final body = _UserAdapter.lastUpdate;
    expect(body, isNotNull);
    expect(body!['id'], 7);
    expect(body['username'], 'bob');
    expect(body['role'], 2, reason: '角色必须原样带回，否则服务端拒绝更新');
    expect(body['base_path'], '/电影');
    expect(body['permission'], 1 | 8);
    expect(body['allow_ldap'], isFalse);
    expect(body['sso_id'], 'sso-1');
    expect(body['password'], '', reason: '密码留空表示不修改');
  });

  testWidgets('新建用户：校验必填并固定普通用户角色', (tester) async {
    await pump(tester, const UserEditorPage());

    expect(find.text('新建用户'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    // 用户名为空时不发请求
    expect(_UserAdapter.created, isNull);

    await tester.enterText(find.byType(TextField).first, 'alice');
    await tester.enterText(find.byType(TextField).at(1), 'pwd-123');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final body = _UserAdapter.created;
    expect(body, isNotNull);
    expect(body!['username'], 'alice');
    expect(body['password'], 'pwd-123');
    expect(body['role'], 0);
    expect(body['base_path'], '/');
    expect(body['permission'], 0);
  });
}

class _FakeServerTasks extends ServerTaskNotifier {
  @override
  Future<void> refresh() async {}
}

/// 固定两个用户的管理端假服务。
class _UserAdapter implements HttpClientAdapter {
  static Map<String, dynamic>? created;
  static Map<String, dynamic>? lastUpdate;

  final requests = <RequestOptions>[];

  static const _users = [
    {
      'id': 7,
      'username': 'bob',
      'role': 2,
      'base_path': '/电影',
      'permission': 1 | 8,
      'disabled': false,
      'sso_id': 'sso-1',
      'allow_ldap': false,
    },
    {
      'id': 8,
      'username': 'alice',
      'role': 0,
      'base_path': '/',
      'permission': 0,
      'disabled': false,
      'sso_id': '',
      'allow_ldap': true,
    },
  ];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final path = options.path;
    if (path == '/api/admin/user/list') {
      return _json({
        'code': 200,
        'data': {'content': _users, 'total': _users.length},
      });
    }
    if (path == '/api/admin/user/get') {
      return _json({'code': 200, 'data': _users.first});
    }
    if (path == '/api/admin/user/create') {
      created = (options.data as Map).cast<String, dynamic>();
      return _json({'code': 200, 'data': null});
    }
    if (path == '/api/admin/user/update') {
      lastUpdate = (options.data as Map).cast<String, dynamic>();
      return _json({'code': 200, 'data': null});
    }
    if (path == '/api/admin/user/sshkey/list') {
      return _json({
        'code': 200,
        'data': {'content': <Object>[], 'total': 0},
      });
    }
    return _json({'code': 200, 'data': null});
  }

  ResponseBody _json(Map<String, dynamic> body) => ResponseBody.fromString(
    jsonEncode(body),
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  @override
  void close({bool force = false}) {}
}
