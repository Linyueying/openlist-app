import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/providers/transfer_providers.dart';
import 'package:openlist_app/src/utils/app_logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 队列快照、暂停状态机、4MB 分片的显示平滑。
/// 核心不变式：done 只记服务端回执，inFlight 只喂进度条。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late bool logging;
  setUp(() {
    logging = appLogger.enabled;
    appLogger.enabled = false;
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => appLogger.enabled = logging);

  test('任务快照往返不丢字段，inFlight 不落盘', () {
    const task = TransferTask(
      id: 't1',
      name: '整目录.zip',
      path: '/整目录',
      direction: TransferDirection.upload,
      total: 12345,
      done: 6789,
      status: TransferStatus.paused,
      error: '断网',
      localPath: '/tmp/a.bin',
      isDirectory: true,
      zeroRated: true,
      zeroRatedHost: 'pan.example.com',
      inFlight: 4096,
    );
    final json = task.toJson();
    expect(json.containsKey('inFlight'), isFalse);
    final restored = TransferTask.fromJson(json);
    expect(restored.id, 't1');
    expect(restored.name, '整目录.zip');
    expect(restored.path, '/整目录');
    expect(restored.direction, TransferDirection.upload);
    expect(restored.total, 12345);
    expect(restored.done, 6789);
    expect(restored.status, TransferStatus.paused);
    expect(restored.error, '断网');
    expect(restored.localPath, '/tmp/a.bin');
    expect(restored.isDirectory, isTrue);
    expect(restored.zeroRated, isTrue);
    expect(restored.zeroRatedHost, 'pan.example.com');
    // socket 里的字节不该被当成已确认字节写进磁盘
    expect(restored.inFlight, 0);
  });

  test('脏快照逐字段兜底，未知状态一律降为暂停', () {
    final task = TransferTask.fromJson(<String, dynamic>{
      'id': 'x',
      'name': 'n',
      'path': '/n',
      'direction': '火星语',
      'status': '火星语',
      'total': '42',
      'done': null,
      'isDirectory': 'true',
      'error': '',
      'localPath': '',
    });
    expect(task.direction, TransferDirection.download);
    expect(task.status, TransferStatus.paused);
    expect(task.total, 42);
    expect(task.done, 0);
    expect(task.isDirectory, isFalse);
    expect(task.error, isNull);
    expect(task.localPath, isNull);
  });

  test('4MB 分片内按 inFlight 平滑，真值 done 不动', () {
    const size = 8 * 1024 * 1024;
    const task = TransferTask(
      id: 't',
      name: 'big.iso',
      path: '/big.iso',
      direction: TransferDirection.upload,
      total: size,
      done: 4 * 1024 * 1024,
      status: TransferStatus.running,
      inFlight: 2 * 1024 * 1024,
    );
    expect(task.done, 4 * 1024 * 1024);
    expect(task.progress, 0.5);
    expect(task.displayDone, 6 * 1024 * 1024);
    expect(task.displayProgress, closeTo(0.75, 0.0001));
    expect(task.displayPercent, 75);

    // 分片回执后 inFlight 归零、done 跳到真实值，显示值连续不回退
    final confirmed = task.copyWith(done: size, inFlight: 0);
    expect(confirmed.displayProgress, 1.0);
    expect(confirmed.displayPercent, 100);
  });

  test('冷启动恢复：running/queued 降为暂停，断点映射回写，源丢失标失败',
      () async {
    final dir = await Directory.systemTemp.createTemp('openlist_persist_');
    addTearDown(() async {
      await dir.delete(recursive: true);
    });
    final source = File('${dir.path}/big.iso');
    await source.writeAsBytes(<int>[1, 2, 3]);

    SharedPreferences.setMockInitialValues(<String, Object>{
      'openlist.transfer_queue.v1': jsonEncode(<String, dynamic>{
        'version': 1,
        'tasks': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'u1',
            'name': 'big.iso',
            'path': '/big.iso',
            'direction': 'upload',
            'total': 100,
            'done': 48,
            'status': 'running',
            'localPath': source.path,
          },
          <String, dynamic>{
            'id': 'u2',
            'name': 'gone.iso',
            'path': '/gone.iso',
            'direction': 'upload',
            'total': 100,
            'done': 10,
            'status': 'queued',
            'localPath': '${dir.path}/gone.iso',
          },
          <String, dynamic>{
            'id': 'd1',
            'name': 'm.mkv',
            'path': '/m.mkv',
            'direction': 'download',
            'total': 200,
            'done': 20,
            'status': 'running',
          },
          <String, dynamic>{
            'id': 'f1',
            'name': 'x.txt',
            'path': '/x.txt',
            'direction': 'download',
            'status': 'failed',
            'error': '断网',
          },
        ],
        'artifacts': <String, String>{'d1': '/tmp/m.mkv'},
      }),
    });

    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(transferProvider.notifier);
    await notifier.queueRestored;

    final tasks = container.read(transferProvider);
    expect(tasks.length, 4);
    TransferTask byId(String id) => tasks.firstWhere((t) => t.id == id);
    expect(byId('u1').status, TransferStatus.paused);
    expect(byId('u1').done, 48);
    expect(byId('u2').status, TransferStatus.failed);
    expect(byId('u2').error, '本地文件已被移除');
    expect(byId('d1').status, TransferStatus.paused);
    expect(byId('d1').done, 20);
    expect(byId('f1').status, TransferStatus.failed);
    expect(byId('f1').error, '断网');

    // .part 映射不在任务字段里，重启后仍要能 remove 掉半成品
    await notifier.flushQueue();
    final prefs = await SharedPreferences.getInstance();
    final saved = jsonDecode(
      prefs.getString('openlist.transfer_queue.v1')!,
    ) as Map;
    expect((saved['artifacts'] as Map)['d1'], '/tmp/m.mkv');
    expect((saved['tasks'] as List).length, 4);
  });

  test('暂停全部只动活跃任务，继续全部重新排队', () async {
    final container = ProviderContainer(
      overrides: [
        transferProvider.overrideWith(
          () => _SeededTransfers(<TransferTask>[
            TransferTask(
              id: 'a',
              name: 'a',
              path: '/a',
              direction: TransferDirection.download,
              total: 10,
              status: TransferStatus.running,
            ),
            TransferTask(
              id: 'b',
              name: 'b',
              path: '/b',
              direction: TransferDirection.upload,
              total: 10,
              status: TransferStatus.queued,
            ),
            TransferTask(
              id: 'c',
              name: 'c',
              path: '/c',
              direction: TransferDirection.download,
              total: 10,
              status: TransferStatus.completed,
            ),
          ]),
        ),
      ],
    );
    addTearDown(container.dispose);
    final notifier = container.read(transferProvider.notifier);

    expect(notifier.pauseAllActive(), 2);
    var tasks = container.read(transferProvider);
    TransferTask byId(String id) => tasks.firstWhere((t) => t.id == id);
    expect(byId('a').status, TransferStatus.paused);
    expect(byId('b').status, TransferStatus.paused);
    expect(byId('c').status, TransferStatus.completed);

    expect(notifier.resumeAllPaused(), 2);
    tasks = container.read(transferProvider);
    expect(tasks.firstWhere((t) => t.id == 'a').status, TransferStatus.queued);
    expect(tasks.firstWhere((t) => t.id == 'b').status, TransferStatus.queued);
    // 让 _drain 的微任务跑完，别等容器 dispose 后才访问 ref
    await Future<void>.delayed(const Duration(milliseconds: 20));
    notifier.cancel('a');
    notifier.cancel('b');
  });
}

/// 覆写 build 绕开磁盘恢复，覆写 flushQueue 免得测试碰平台通道。
class _SeededTransfers extends TransferNotifier {
  _SeededTransfers(this.tasks);

  final List<TransferTask> tasks;

  @override
  List<TransferTask> build() => tasks;

  @override
  Future<void> flushQueue() async {}
}
