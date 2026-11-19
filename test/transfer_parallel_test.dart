import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/providers/app_providers.dart';
import 'package:openlist_app/src/providers/transfer_providers.dart';
import 'package:openlist_app/src/utils/app_logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 多文件并行下载：下载最多 3 个同时跑，上传保持串行。
void main() {
  late bool logging;

  setUp(() {
    logging = appLogger.enabled;
    appLogger.enabled = false;
    // build() 会异步读队列快照，先给平台通道一份空的 mock 值
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() => appLogger.enabled = logging);

  ProviderContainer makeContainer(HttpClientAdapter adapter) {
    final container = ProviderContainer(
      overrides: [
        alistClientProvider.overrideWithValue(
          AlistClient(
            baseUrl: 'https://pan.example.com',
            dio: Dio()..httpClientAdapter = adapter,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  FsFile file(String name) => FsFile(
    name: name,
    path: '/$name',
    size: 1024,
    isDir: false,
    modified: null,
    type: 0,
    thumb: '',
  );

  Future<void> settle([int turns = 12]) async {
    for (var i = 0; i < turns; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  test('同时最多跑 3 个下载，其余排队', () async {
    final adapter = _HangingAdapter();
    final container = makeContainer(adapter);
    final notifier = container.read(transferProvider.notifier);

    for (var i = 0; i < 4; i++) {
      await notifier.enqueueDownload(file('f$i.bin'));
    }
    await settle();

    final tasks = container.read(transferProvider);
    final running = tasks
        .where((t) => t.status == TransferStatus.running)
        .length;
    final queued = tasks.where((t) => t.status == TransferStatus.queued).length;
    expect(running, TransferNotifier.maxConcurrentDownloads);
    expect(queued, 1);
    // 真的发出了 3 个下载请求
    expect(adapter.started, 3);
  });

  test('一个任务结束后槽位会被下一个补上', () async {
    final adapter = _FailingAdapter();
    final container = makeContainer(adapter);
    final notifier = container.read(transferProvider.notifier);

    for (var i = 0; i < 5; i++) {
      await notifier.enqueueDownload(file('f$i.bin'));
    }
    // 每个任务都会在 /api/fs/get 处失败 → 释放槽位 → 下一个补上
    for (var i = 0; i < 40 && adapter.started < 5; i++) {
      await settle(4);
    }
    await settle();

    final tasks = container.read(transferProvider);
    expect(tasks.where((t) => t.status == TransferStatus.failed).length, 5);
    expect(adapter.started, 5);
  });

  test('上传不会被并行下载抢成多个', () async {
    final adapter = _HangingAdapter();
    final container = makeContainer(adapter);
    final notifier = container.read(transferProvider.notifier);

    // 两个下载先占住槽位
    await notifier.enqueueDownload(file('a.bin'));
    await notifier.enqueueDownload(file('b.bin'));
    await settle();
    expect(adapter.started, 2);

    // 再压两个上传：上传是串行的，只会有一个进入 running
    final temp = await _tempFiles(2);
    addTearDown(() async {
      for (final f in temp) {
        if (await f.exists()) await f.delete();
      }
      await temp.first.parent.delete(recursive: true);
    });
    await notifier.enqueueUploads(files: temp, directory: '/');
    await settle();

    final uploads = container
        .read(transferProvider)
        .where((t) => t.direction == TransferDirection.upload);
    expect(
      uploads.where((t) => t.status == TransferStatus.running).length,
      1,
      reason: '上传必须串行',
    );
  });
}

Future<List<File>> _tempFiles(int count) async {
  final dir = await Directory.systemTemp.createTemp('openlist_parallel');
  return [
    for (var i = 0; i < count; i++)
      await File('${dir.path}/up$i.bin').writeAsBytes([1, 2, 3, 4]),
  ];
}

/// `/api/fs/get` 永不返回：任务停在 running，用来观察并发槽位。
class _HangingAdapter implements HttpClientAdapter {
  var started = 0;
  final _pending = <Completer<ResponseBody>>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    if (options.path == '/api/fs/get') {
      started++;
      final completer = Completer<ResponseBody>();
      _pending.add(completer);
      return completer.future;
    }
    // 上传等其它请求：同样挂住
    final completer = Completer<ResponseBody>();
    _pending.add(completer);
    return completer.future;
  }

  @override
  void close({bool force = false}) {}
}

/// `/api/fs/get` 立刻报错：任务快速失败，用来验证槽位回收。
class _FailingAdapter implements HttpClientAdapter {
  var started = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path == '/api/fs/get') {
      started++;
      return ResponseBody.fromString(
        jsonEncode({'code': 500, 'message': 'boom', 'data': null}),
        500,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    return ResponseBody.fromString('', 200);
  }

  @override
  void close({bool force = false}) {}
}
