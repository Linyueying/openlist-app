import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/admin_api.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/pages/storage_editor_page.dart';
import 'package:openlist_app/src/settings/storage_catalog.dart';

void main() {
  group('AdminStorage 解析 / 序列化', () {
    Map<String, dynamic> json() => {
      'id': 7,
      'mount_path': '/云盘',
      'order': 3,
      'driver': 's3',
      'cache_expiration': 15,
      'custom_cache_policies': '/电影:0',
      'status': 'work',
      'addition': jsonEncode({
        'bucket': 'media',
        'secret_key': 's3cr3t',
        'use_ssl': true,
      }),
      'remark': '主存储',
      'modified': '2026-01-02T03:04:05Z',
      'disabled': false,
      'disable_index': true,
      'enable_sign': true,
      'seed_policy': 'off',
      'order_by': 'name',
      'order_direction': 'desc',
      'extract_folder': 'front',
      'web_proxy': true,
      'webdav_policy': '302_redirect',
      'proxy_range': true,
      'down_proxy_url': 'https://proxy.example.com',
      'disable_proxy_sign': true,
      'mount_details': {
        'total_space': 1000,
        'used_space': 250,
        'free_space': 750,
      },
    };

    test('完整字段与 addition 都能解析', () {
      final storage = AdminStorage.fromJson(json());
      expect(storage.id, 7);
      expect(storage.mountPath, '/云盘');
      expect(storage.driver, 's3');
      expect(storage.addition['bucket'], 'media');
      expect(storage.addition['use_ssl'], isTrue);
      expect(storage.disableIndex, isTrue);
      expect(storage.enableSign, isTrue);
      expect(storage.seedPolicy, 'off');
      expect(storage.webdavPolicy, '302_redirect');
      expect(storage.mountDetails?.usedSpace, 250);
      expect(storage.mountDetails?.usedRatio, 0.25);
      expect(storage.isHealthy, isTrue);
    });

    test('更新请求必须带 id 与 status，且包含全部字段', () {
      final body = AdminStorage.fromJson(json()).toUpdateJson();
      expect(body['id'], 7);
      expect(body['status'], 'work');
      expect(body['mount_path'], '/云盘');
      expect(body['disable_index'], isTrue);
      expect(body['enable_sign'], isTrue);
      expect(body['seed_policy'], 'off');
      expect(body['webdav_policy'], '302_redirect');
      final addition = jsonDecode(body['addition'] as String) as Map;
      expect(addition['bucket'], 'media');
    });

    test('新建请求不带 id / status', () {
      final body = AdminStorage.fromJson(json()).toCreateJson();
      expect(body.containsKey('id'), isFalse);
      expect(body.containsKey('status'), isFalse);
      expect(body['driver'], 's3');
    });

    test('非法 addition 原文保留，不会静默清空', () {
      final storage = AdminStorage.fromJson({
        ...json(),
        'addition': '{not-json',
      });
      expect(storage.additionParsed, isFalse);
      expect(storage.additionJson, '{not-json');
    });

    test('停用状态优先显示为已停用', () {
      final storage = AdminStorage.fromJson({
        ...json(),
        'disabled': true,
        'status': 'disabled',
      });
      expect(storage.statusLabel, '已停用');
      expect(storage.isHealthy, isFalse);
    });
  });

  group('DriverInfo 动态表单描述', () {
    test('common / additional / config 全部解析', () {
      final info = DriverInfo.fromJson('s3', {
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
            'name': 'use_ssl',
            'type': 'bool',
            'default': 'true',
            'options': '',
            'required': false,
            'help': 'use https',
          },
          {
            'name': 'bucket',
            'type': 'string',
            'default': '',
            'options': '',
            'required': true,
            'help': '',
          },
        ],
        'config': {
          'name': 'S3',
          'only_proxy': false,
          'no_cache': true,
          'no_upload': false,
          'local_sort': false,
          'prefer_proxy': false,
        },
      });
      expect(info.name, 's3');
      expect(info.config.name, 'S3');
      expect(info.allFields.length, 4);
      expect(info.field('mount_path')?.required, isTrue);
      expect(info.field('use_ssl')?.isBool, isTrue);
      expect(info.field('webdav_policy')?.optionList, [
        '302_redirect',
        'use_proxy_url',
        'native_proxy',
      ]);
      expect(info.config.noCache, isTrue);
    });

    test('options 支持 JSON 数组字符串', () {
      const field = DriverField(
        name: 'x',
        type: 'select',
        defaultValue: '',
        options: '["a","b"]',
        required: false,
        help: '',
      );
      expect(field.optionList, ['a', 'b']);
    });

    test('常见驱动与字段有中文名，未知项回退原文', () {
      expect(driverLabel('s3'), 'S3 对象存储');
      expect(driverLabel('unknown_driver'), 'unknown_driver');
      expect(driverFieldLabel('root_folder_id'), '根目录 ID');
      expect(driverFieldLabel('mystery_field'), 'mystery_field');
      expect(isSecretStorageField('secret_key'), isTrue);
      expect(isSecretStorageField('bucket'), isFalse);
    });
  });

  group('挂载路径规范化', () {
    test('补前导斜杠、合并重复斜杠、去尾斜杠', () {
      expect(normalizeStorageMountPath('foo//bar/'), '/foo/bar');
      expect(normalizeStorageMountPath('/'), '/');
      expect(normalizeStorageMountPath('  /a/b///  '), '/a/b');
      expect(normalizeStorageMountPath(''), '');
    });
  });

  group('存储管理接口约定', () {
    test('enable / disable / delete 的 id 走 query', () async {
      final adapter = _RecordingAdapter();
      final dio = Dio()..httpClientAdapter = adapter;
      final client = AlistClient(baseUrl: 'https://pan.example.com', dio: dio);

      await client.enableStorage(9);
      await client.disableStorage(9);
      await client.deleteStorage(9);

      expect(adapter.requests.map((r) => r.path).toList(), [
        '/api/admin/storage/enable',
        '/api/admin/storage/disable',
        '/api/admin/storage/delete',
      ]);
      for (final request in adapter.requests) {
        expect(request.query['id'], '9');
        expect(request.body, isNull);
      }
    });

    test('创建后驱动初始化失败时抛出带 id 的异常', () async {
      final adapter = _RecordingAdapter(failCreate: true);
      final dio = Dio()..httpClientAdapter = adapter;
      final client = AlistClient(baseUrl: 'https://pan.example.com', dio: dio);

      await expectLater(
        client.createStorage(
          AdminStorage.empty().copyWith(mountPath: '/bad', driver: 'local'),
        ),
        throwsA(
          isA<StorageCreateException>()
              .having((error) => error.storageId, 'storageId', 12)
              .having(
                (error) => error.message,
                'message',
                'driver init failed',
              ),
        ),
      );
    });

    test('create / update 使用完整 JSON body', () async {
      final adapter = _RecordingAdapter();
      final dio = Dio()..httpClientAdapter = adapter;
      final client = AlistClient(baseUrl: 'https://pan.example.com', dio: dio);
      final storage = AdminStorage.empty().copyWith(
        id: 5,
        mountPath: '/test',
        driver: 'local',
        addition: {'root_folder_path': '/data'},
      );

      await client.createStorage(storage);
      await client.updateStorage(storage);

      expect(adapter.requests[0].path, '/api/admin/storage/create');
      expect(adapter.requests[0].body!.containsKey('id'), isFalse);
      expect(adapter.requests[1].path, '/api/admin/storage/update');
      expect(adapter.requests[1].body!['id'], 5);
      expect(
        adapter.requests[1].body!['addition'],
        '{"root_folder_path":"/data"}',
      );
    });
  });
}

class _RecordedRequest {
  _RecordedRequest(this.path, this.query, this.body);

  final String path;
  final Map<String, String> query;
  final Map<String, dynamic>? body;
}

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter({this.failCreate = false});

  final bool failCreate;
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
        options.queryParameters.map(
          (key, value) => MapEntry(key.toString(), value.toString()),
        ),
        options.data is Map
            ? (options.data as Map).cast<String, dynamic>()
            : null,
      ),
    );
    if (failCreate && options.path == '/api/admin/storage/create') {
      return ResponseBody.fromString(
        jsonEncode({
          'code': 500,
          'message': 'driver init failed',
          'data': {'id': 12},
        }),
        500,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    return ResponseBody.fromString(
      jsonEncode({'code': 200, 'message': 'success', 'data': null}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
