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
  _CaptureAdapter(this.captured);

  final List<RequestOptions> captured;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    captured.add(options);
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
