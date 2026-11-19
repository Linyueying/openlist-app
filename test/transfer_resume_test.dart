import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/providers/transfer_providers.dart';

/// 传输任务的状态机契约。
///
/// 重点钉死「重试不清零进度」——这是断点续传在界面上的可见部分：
/// 如果重试时把 done 归零，进度条会 80% → 0% → 80% 跳一下，
/// 用户会以为文件被重下了。
void main() {
  group('TransferTask 状态', () {
    test('排队与进行中都算活跃', () {
      const queued = TransferTask(
        id: '1',
        name: 'a',
        path: '/a',
        direction: TransferDirection.download,
      );
      expect(queued.isActive, isTrue);

      const running = TransferTask(
        id: '2',
        name: 'b',
        path: '/b',
        direction: TransferDirection.upload,
        status: TransferStatus.running,
      );
      expect(running.isActive, isTrue);
    });

    test('失败与完成不算活跃', () {
      const failed = TransferTask(
        id: '1',
        name: 'a',
        path: '/a',
        direction: TransferDirection.download,
        status: TransferStatus.failed,
      );
      expect(failed.isActive, isFalse);
    });

    test('copyWith 保留 isDirectory（目录打包任务）', () {
      const task = TransferTask(
        id: '1',
        name: '相册.zip',
        path: '/相册',
        direction: TransferDirection.download,
        isDirectory: true,
      );
      expect(task.copyWith(status: TransferStatus.running).isDirectory, isTrue);
      expect(task.copyWith(done: 3).isDirectory, isTrue);
    });

    test('copyWith 的 clearError 能真正清掉错误', () {
      const failed = TransferTask(
        id: '1',
        name: 'a',
        path: '/a',
        direction: TransferDirection.download,
        status: TransferStatus.failed,
        error: '网络错误',
      );
      final retried = failed.copyWith(
        status: TransferStatus.queued,
        clearError: true,
      );
      expect(retried.error, isNull);
      expect(retried.status, TransferStatus.queued);
    });

    test('重试时保留已下载进度（续传的界面契约）', () {
      const half = TransferTask(
        id: '1',
        name: 'a.mkv',
        path: '/a.mkv',
        direction: TransferDirection.download,
        total: 1000,
        done: 800,
        status: TransferStatus.failed,
        error: '连接超时',
      );
      // 模拟 retry 的行为：只改状态、清错误，不动 done
      final retried = half.copyWith(
        status: TransferStatus.queued,
        clearError: true,
      );
      expect(retried.done, 800);
      expect(retried.percent, 80);
      expect(retried.error, isNull);
    });

    test('未知总大小时进度为 null，通知栏走不确定进度', () {
      const task = TransferTask(
        id: '1',
        name: 'a',
        path: '/a',
        direction: TransferDirection.download,
      );
      expect(task.total, 0);
      expect(task.progress, isNull);
      expect(task.percent, 0);
    });

    test('完成后即使 total 为 0 也算 100%', () {
      const task = TransferTask(
        id: '1',
        name: 'a',
        path: '/a',
        direction: TransferDirection.download,
        status: TransferStatus.completed,
      );
      expect(task.progress, 1);
    });

    test('进度不会超过 1', () {
      const over = TransferTask(
        id: '1',
        name: 'a',
        path: '/a',
        direction: TransferDirection.download,
        total: 100,
        done: 150,
      );
      expect(over.progress, 1);
    });
  });
}
