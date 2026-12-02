import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';

/// 任务批量接口：路径、方法、body（tid 数组）契约。
void main() {
  test('批量取消/删除/重试/清理成功 打到正确路由且 body 为 tid 数组', () async {
    final captured = <RequestOptions>[];
    final client = AlistClient(
      baseUrl: 'https://pan.example.com',
      dio: Dio()..httpClientAdapter = _CaptureAdapter(captured),
    );

    await client.cancelTasks('upload', ['a', 'b']);
    await client.deleteTasks('move', ['c']);
    await client.retryTasks('copy', ['d', 'e']);
    await client.clearSucceededTasks('decompress');

    expect(captured[0].path, '/api/task/upload/cancel_some');
    expect(captured[0].method, 'POST');
    expect(captured[0].data, ['a', 'b']);

    expect(captured[1].path, '/api/task/move/delete_some');
    expect(captured[1].data, ['c']);

    expect(captured[2].path, '/api/task/copy/retry_some');
    expect(captured[2].data, ['d', 'e']);

    expect(captured[3].path, '/api/task/decompress/clear_succeeded');
  });

  test('详情通过 POST 和 tid 查询参数取指定分类的 TaskInfo', () async {
    final captured = <RequestOptions>[];
    final client = AlistClient(
      baseUrl: 'https://pan.example.com',
      dio: Dio()..httpClientAdapter = _CaptureAdapter(captured, data: {
        'id': 'job/1',
        'name': 'copy [/根](/a) to [/盘](/b)',
        'total_bytes': 12,
      }),
    );

    final task = await client.taskInfo('job/1', kind: 'copy');
    expect(captured.single.path, '/api/task/copy/info');
    expect(captured.single.method, 'POST');
    expect(captured.single.queryParameters, {'tid': 'job/1'});
    expect(task.kind, 'copy');
    expect(task.totalBytes, 12);
  });

  test('批量操作保留服务端按任务 ID 返回的错误', () async {
    final client = AlistClient(
      baseUrl: 'https://pan.example.com',
      dio: Dio()..httpClientAdapter = _CaptureAdapter([], data: {
        'b': 'task not found',
      }),
    );
    expect(await client.cancelTasks('copy', ['a', 'b']), {'b': 'task not found'});
  });

  test('分类重试由服务端挑选失败记录，不发送任务 ID', () async {
    final captured = <RequestOptions>[];
    final client = AlistClient(
      baseUrl: 'https://pan.example.com',
      dio: Dio()..httpClientAdapter = _CaptureAdapter(captured),
    );
    await client.retryFailedTasks('seed_generate');
    expect(captured.single.method, 'POST');
    expect(captured.single.path, '/api/task/seed_generate/retry_failed');
    expect(captured.single.data, isNull);
    expect(captured.single.queryParameters, isEmpty);

    await expectLater(client.retryFailedTasks('seed_save'), throwsA(isA<AlistException>()));
    await expectLater(client.retryTask('a', kind: 'seed_save'), throwsA(isA<AlistException>()));
    await expectLater(client.retryTasks('seed_save', ['a']), throwsA(isA<AlistException>()));
    expect(captured, hasLength(1));
  });

  test('按分类分别读取未结束和已结束记录', () async {
    final captured = <RequestOptions>[];
    final client = AlistClient(
      baseUrl: 'https://pan.example.com',
      dio: Dio()..httpClientAdapter = _CaptureAdapter(captured, data: [
        {'id': 'same-id', 'name': '任务', 'state': 1},
      ]),
    );
    final active = await client.taskListSection(kind: 'copy', finished: false);
    final done = await client.taskListSection(kind: 'move', finished: true);
    expect(active.single.kind, 'copy');
    expect(done.single.kind, 'move');
    expect(captured.map((options) => options.method), ['GET', 'GET']);
    expect(captured.map((options) => options.path), [
      '/api/task/copy/undone',
      '/api/task/move/done',
    ]);
  });

  test('空 tid 数组不发请求', () async {
    final captured = <RequestOptions>[];
    final client = AlistClient(
      baseUrl: 'https://pan.example.com',
      dio: Dio()..httpClientAdapter = _CaptureAdapter(captured),
    );
    await client.cancelTasks('upload', const []);
    await client.deleteTasks('move', const []);
    await client.retryTasks('copy', const []);
    expect(captured, isEmpty);
  });
}

class _CaptureAdapter implements HttpClientAdapter {
  _CaptureAdapter(this.captured, {this.data = const <String, String>{}});

  final List<RequestOptions> captured;
  final Object? data;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    captured.add(options);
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
