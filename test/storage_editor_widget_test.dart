import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/l10n/app_localizations.dart';
import 'package:openlist_app/src/pages/storage_editor_page.dart';
import 'package:openlist_app/src/providers/app_providers.dart';
import 'package:openlist_app/src/theme/openlist_theme.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:openlist_app/src/utils/app_logger.dart';
import 'package:prism_ui/prism_ui.dart';

void main() {
  Future<_StorageAdapter> pumpEditor(
    WidgetTester tester, {
    int? storageId,
  }) async {
    final logging = appLogger.enabled;
    appLogger.enabled = false;
    addTearDown(() => appLogger.enabled = logging);
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    final adapter = _StorageAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final client = AlistClient(baseUrl: 'https://pan.example.com', dio: dio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [alistClientProvider.overrideWithValue(client)],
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
          home: StorageEditorPage(storageId: storageId),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return adapter;
  }

  testWidgets('编辑存储时按驱动描述生成完整表单', (tester) async {
    await pumpEditor(tester, storageId: 7);

    expect(find.text('编辑存储'), findsOneWidget);
    expect(find.text('S3 对象存储'), findsOneWidget);
    expect(find.text('挂载路径'), findsOneWidget);
    expect(find.text('存储桶'), findsOneWidget);

    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('Secret Key'),
      300,
      scrollable: scrollable,
    );
    expect(find.text('Secret Key'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('使用 HTTPS'),
      300,
      scrollable: scrollable,
    );
    expect(find.text('使用 HTTPS'), findsOneWidget);
    expect(find.text('驱动参数'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('新建存储先要求选择驱动', (tester) async {
    await pumpEditor(tester);

    expect(find.text('新建存储'), findsOneWidget);
    expect(find.text('先选择存储驱动'), findsOneWidget);
    expect(find.text('选择驱动'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('新建时可以从驱动选择器进入动态表单', (tester) async {
    await pumpEditor(tester);

    await tester.tap(find.text('选择驱动'));
    await tester.pumpAndSettle();
    expect(find.text('选择存储驱动'), findsOneWidget);
    expect(find.text('S3 对象存储'), findsOneWidget);

    await tester.tap(find.text('S3 对象存储'));
    await tester.pumpAndSettle();

    expect(find.text('挂载路径'), findsOneWidget);
    expect(find.text('存储桶'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('保存编辑回传完整存储模型', (tester) async {
    final adapter = await pumpEditor(tester, storageId: 7);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final update = adapter.requests.firstWhere(
      (request) => request.path == '/api/admin/storage/update',
    );
    expect(update.body?['id'], 7);
    expect(update.body?['mount_path'], '/cloud');
    expect(update.body?['driver'], 'S3');
    expect(update.body?['status'], 'work');
    final addition = jsonDecode(update.body?['addition'] as String) as Map;
    expect(addition['bucket'], 'media');
    expect(addition['secret_key'], 'secret');
    expect(addition['use_ssl'], isTrue);
    expect(tester.takeException(), isNull);
  });
}

class _RecordedRequest {
  _RecordedRequest(this.path, this.body);

  final String path;
  final Map<String, dynamic>? body;
}

class _StorageAdapter implements HttpClientAdapter {
  final List<_RecordedRequest> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(
      _RecordedRequest(
        options.path,
        options.data is Map
            ? (options.data as Map).cast<String, dynamic>()
            : null,
      ),
    );
    Object? data;
    if (options.path == '/api/admin/driver/list') {
      data = {
        'S3': {
          'name': 'S3',
          'common': [
            {
              'name': 'mount_path',
              'type': 'string',
              'default': '',
              'options': '',
              'required': true,
              'help': 'mount path',
            },
            {
              'name': 'order',
              'type': 'number',
              'default': '0',
              'options': '',
              'required': false,
              'help': '',
            },
            {
              'name': 'remark',
              'type': 'text',
              'default': '',
              'options': '',
              'required': false,
              'help': '',
            },
            {
              'name': 'webdav_policy',
              'type': 'select',
              'default': 'native_proxy',
              'options': '302_redirect,use_proxy_url,native_proxy',
              'required': true,
              'help': '',
            },
          ],
          'additional': [
            {
              'name': 'bucket',
              'type': 'string',
              'default': '',
              'options': '',
              'required': true,
              'help': '',
            },
            {
              'name': 'secret_key',
              'type': 'string',
              'default': '',
              'options': '',
              'required': true,
              'help': '',
            },
            {
              'name': 'use_ssl',
              'type': 'bool',
              'default': 'true',
              'options': '',
              'required': false,
              'help': '',
            },
          ],
          'config': {
            'name': 'S3',
            'local_sort': false,
            'only_proxy': false,
            'no_cache': false,
            'no_upload': false,
            'default_root': '',
            'alert': '',
            'only_indices': false,
            'prefer_proxy': false,
          },
        },
      };
    } else if (options.path == '/api/admin/storage/get') {
      data = {
        'id': 7,
        'mount_path': '/cloud',
        'driver': 'S3',
        'order': 0,
        'cache_expiration': 30,
        'status': 'work',
        'addition': jsonEncode({
          'bucket': 'media',
          'secret_key': 'secret',
          'use_ssl': true,
        }),
        'remark': '',
        'disabled': false,
        'disable_index': false,
        'enable_sign': false,
        'seed_policy': 'inherit',
        'webdav_policy': 'native_proxy',
      };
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
