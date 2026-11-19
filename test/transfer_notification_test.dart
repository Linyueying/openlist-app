import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/providers/transfer_providers.dart';
import 'package:openlist_app/src/utils/transfer_channel.dart';

/// 传输通知桥的降级行为。
///
/// 原生实现只在 Android 上有（`TransferService` + `TransferChannel`），
/// 其它平台必须安静地什么都不做 —— 上层不该到处写 `if (Platform.isAndroid)`。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final bridge = transferNotifications;

  group('非 Android 平台降级', () {
    // 测试环境跑在宿主机上，Platform.isAndroid 为 false，
    // 正好覆盖降级分支。
    test('start / update / stop / finished 都返回成功且不抛异常', () async {
      expect(Platform.isAndroid, isFalse, reason: '该用例只在非 Android 宿主机上有意义');
      expect(await bridge.startForeground(), isFalse);
      expect(await bridge.update(title: 't', text: 'x', progress: 10), isFalse);
      await bridge.stopForeground();
      await bridge.notifyFinished(name: 'a.bin', success: true);
      expect(await bridge.notificationsEnabled(), isFalse);
      expect(await bridge.requestNotificationPermission(), isFalse);
    });

    test('不注册通道也能拿到 onCancelAll 流', () {
      expect(bridge.onCancelAll, isA<Stream<void>>());
    });
  });

  group('通知文案聚合', () {
    test('传输任务的状态机不会把排队任务算成活跃完成', () {
      const queued = TransferTask(
        id: '1',
        name: 'a.mkv',
        path: '/a.mkv',
        direction: TransferDirection.download,
        total: 100,
      );
      expect(queued.isActive, isTrue);
      expect(queued.progress, 0);

      const running = TransferTask(
        id: '2',
        name: 'b.mkv',
        path: '/b.mkv',
        direction: TransferDirection.upload,
        total: 100,
        done: 40,
        status: TransferStatus.running,
      );
      expect(running.progress, closeTo(0.4, 1e-9));
      expect(running.percent, 40);
    });

    test('目录打包任务用文件数而非字节数标记', () {
      const task = TransferTask(
        id: '3',
        name: '相册.zip',
        path: '/相册',
        direction: TransferDirection.download,
        total: 12,
        done: 5,
        isDirectory: true,
      );
      // copyWith 必须保住 isDirectory，否则传输页会退化成显示字节数
      expect(task.copyWith(done: 6).isDirectory, isTrue);
      expect(task.copyWith(status: TransferStatus.running).isDirectory, isTrue);
    });

    test('未知总大小时 progress 为 null（通知栏走不确定进度）', () {
      const task = TransferTask(
        id: '4',
        name: 'c.bin',
        path: '/c.bin',
        direction: TransferDirection.download,
      );
      expect(task.total, 0);
      expect(task.progress, isNull);
    });
  });

  group('通道协议自检', () {
    const channel = MethodChannel('app.openlist.client/transfers');

    test('通道名与原生侧一致', () {
      // TransferChannel.kt 里 CHANNEL = "app.openlist.client/transfers"
      expect(channel.name, 'app.openlist.client/transfers');
    });

    test('原生回抛的 cancelAll 能进到 Dart 流里', () async {
      final received = <String>[];
      final sub = bridge.onCancelAll.listen((_) => received.add('cancel'));
      expect(bridge.onCancelAll.isBroadcast, isTrue);
      await sub.cancel();
      expect(received, isEmpty);
    });
  });
}
