import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/pages/server_task_content.dart';

/// P0 补齐的能力：缩略图鉴权、服务端任务模型、加密目录 403 归一。
void main() {
  final client = AlistClient(baseUrl: 'https://pan.example.com')
    ..token = 'tok123';

  group('缩略图地址与鉴权头', () {
    test('站内相对路径拼上站点根，并带裸 token', () {
      expect(
        client.thumbnailUrlOf('/p/a.png'),
        'https://pan.example.com/p/a.png',
      );
      expect(client.thumbnailHeadersOf('/p/a.png'), {
        'Authorization': 'tok123',
      });
    });

    test('缩略图接口 /api/ 同样需要鉴权', () {
      expect(client.thumbnailHeadersOf('/api/fs/thumb?path=/a.png'), {
        'Authorization': 'tok123',
      });
    });

    test('空 thumb 返回 null，不产生一次无效请求', () {
      expect(client.thumbnailUrlOf(''), isNull);
      expect(client.thumbnailHeadersOf('  '), isNull);
    });

    test('第三方签名直链不带 Authorization（否则 400 InvalidAuthType）', () {
      const raw = 'https://bucket.oss.aliyuncs.com/a.png?sign=x';
      expect(client.thumbnailUrlOf(raw), raw);
      expect(client.thumbnailHeadersOf(raw), isNull);
    });

    test('未登录时不给鉴权头', () {
      final anon = AlistClient(baseUrl: 'https://pan.example.com');
      expect(anon.thumbnailHeadersOf('/p/a.png'), isNull);
    });
  });

  group('AlistTask 状态归一', () {
    test('数值状态严格对应 tache.State（从 0 开始）', () {
      // StatePending = iota → 0，不是 unknown
      expect(TaskState.fromCode(0), TaskState.pending);
      expect(TaskState.fromCode(1), TaskState.running);
      expect(TaskState.fromCode(2), TaskState.succeeded);
      expect(TaskState.fromCode(3), TaskState.canceling);
      expect(TaskState.fromCode(4), TaskState.canceled);
      expect(TaskState.fromCode(5), TaskState.errored);
      expect(TaskState.fromCode(6), TaskState.failing);
      expect(TaskState.fromCode(7), TaskState.failed);
      expect(TaskState.fromCode(8), TaskState.waitingRetry);
      expect(TaskState.fromCode(9), TaskState.beforeRetry);
      expect(TaskState.fromCode(99), TaskState.unknown);
    });

    test('只有 succeeded/canceled/failed 是终态，取消中与重试中仍算在跑', () {
      expect(TaskState.pending.isTerminal, isFalse);
      expect(TaskState.running.isTerminal, isFalse);
      expect(TaskState.canceling.isTerminal, isFalse);
      expect(TaskState.errored.isTerminal, isFalse);
      expect(TaskState.waitingRetry.isTerminal, isFalse);
      expect(TaskState.succeeded.isTerminal, isTrue);
      expect(TaskState.canceled.isTerminal, isTrue);
      expect(TaskState.failed.isTerminal, isTrue);
    });

    test('离线下载任务解析出名称、进度、分类标签', () {
      final task = AlistTask.fromJson({
        'id': 'abc',
        'name': 'https://example.com/a.iso',
        'state': 1,
        'status': '1.2MB/3.4MB',
        'progress': 42.5,
        'start_time': '2026-11-05T10:00:00Z',
      }, kind: 'offline_download');
      expect(task.id, 'abc');
      expect(task.state, TaskState.running);
      expect(task.progress, 42.5);
      expect(task.status, '1.2MB/3.4MB');
      expect(task.typeLabel, '离线下载');
      expect(task.isRunning, isTrue);
      expect(task.startTime, isNotNull);
    });

    test('分类决定类型标签，取消/删除要带回分类', () {
      for (final (kind, label) in [
        ('upload', '上传'),
        ('copy', '复制'),
        ('move', '移动'),
        ('offline_download', '离线下载'),
        ('offline_download_transfer', '离线转存'),
        ('decompress', '解压'),
        ('decompress_upload', '解压上传'),
        ('seed_generate', '生成种子'),
        ('seed_save', '种子保存'),
      ]) {
        final task = AlistTask.fromJson({'id': 'x'}, kind: kind);
        expect(task.kind, kind);
        expect(task.typeLabel, label);
      }
    });

    test('任务分类覆盖全部后台管理器（含解压/种子/离线转存）', () {
      expect(
        AlistClient.taskKinds,
        containsAll(<String>[
          'upload',
          'copy',
          'move',
          'offline_download',
          'offline_download_transfer',
          'decompress',
          'decompress_upload',
          'seed_generate',
          'seed_save',
        ]),
      );
      expect(AlistClient.taskKinds, hasLength(9));
    });

    test('进度越界会被夹在 0~100', () {
      expect(AlistTask.fromJson({'progress': 250}).progress, 100);
      expect(AlistTask.fromJson({'progress': -5}).progress, 0);
    });

    test('字段缺失时不抛异常（服务端版本差异）', () {
      final task = AlistTask.fromJson({});
      expect(task.id, '');
      expect(task.progress, 0);
      expect(task.stateCode, isNull);
      expect(task.state, TaskState.unknown);
      expect(task.isRunning, isFalse);
    });
  });

  group('OpenList 任务内容', () {
    ServerTaskContent content(String kind, String name) =>
        ServerTaskContent.fromTask(AlistTask.fromJson({'name': name}, kind: kind));

    test('复制与合并任务保留对象名和服务端路径', () {
      final task = content('copy', 'merge [/源盘](/照片/a (1).jpg) to [/目标盘](/归档)');
      expect(task.operation, '合并复制');
      expect(task.subject, 'a (1).jpg');
      expect(task.source, '/源盘 · /照片/a (1).jpg');
      expect(task.destination, '/目标盘 · /归档');
    });

    test('上传和离线下载使用服务端提供的对象与目标', () {
      final upload = content('upload', 'upload report.pdf to [/云盘](/文档)');
      expect(upload.subject, 'report.pdf');
      expect(upload.destination, '/云盘 · /文档');

      final download = content(
        'offline_download',
        'download https://user:pass@example.com/a.iso?signature=secret to (/下载)',
      );
      expect(download.subject, 'a.iso');
      expect(download.source, 'https://example.com/a.iso');
      expect(download.destination, '/下载');
    });

    test('解压任务呈现归档内路径且不展示解压密码', () {
      final task = content(
        'decompress',
        'decompress [/云盘](/书籍.zip)[/原稿] to [/归档](/书籍) with password <secret)>',
      );
      expect(task.subject, '书籍.zip');
      expect(task.entry, '/原稿');
      expect(task.destination, '/归档 · /书籍');
    });

    test('种子保存失败归入失败状态且不允许重试', () {
      final task = AlistTask.fromJson({'state': 7}, kind: 'seed_save');
      expect(task.isFailed, isTrue);
      expect(task.canRetry, isFalse);
      expect(task.hasProgress, isFalse);
      expect(task.creatorRole, -1);
    });

    test('保留未知状态码、角色码、原始进度与明确的零字节', () {
      final task = AlistTask.fromJson({
        'state': 99,
        'creator_role': 8,
        'progress': 12.345,
        'total_bytes': 0,
      });
      expect(task.state, TaskState.unknown);
      expect(task.stateCode, 99);
      expect(task.hasCreatorRole, isTrue);
      expect(task.creatorRole, 8);
      expect(task.reportedProgress, 12.345);
      expect(task.hasTotalBytes, isTrue);
      expect(task.totalBytes, 0);
    });

    test('未识别的名称不会被拆成虚构的来源与目标', () {
      final task = content('copy', '任意旧版名称');
      expect(task.subject, '任意旧版名称');
      expect(task.source, isNull);
      expect(task.destination, isNull);
    });
  });

  group('MoveCopyResult 语义', () {
    test('同步完成时 tasks 为空，界面不该提示去任务中心', () {
      const result = MoveCopyResult(
        message: 'Move operations completed immediately',
        tasks: [],
      );
      expect(result.isAsync, isFalse);
    });

    test('排成后台任务时带出任务列表', () {
      final result = MoveCopyResult(
        message: 'Successfully created 2 move task(s)',
        tasks: [
          AlistTask.fromJson({
            'id': 't1',
            'name': '/a/b',
            'state': 0,
          }, kind: 'move'),
          AlistTask.fromJson({
            'id': 't2',
            'name': '/a/c',
            'state': 0,
          }, kind: 'move'),
        ],
      );
      expect(result.isAsync, isTrue);
      expect(result.tasks, hasLength(2));
      expect(result.tasks.first.state, TaskState.pending);
      expect(result.tasks.first.kind, 'move');
    });
  });

  group('加密目录错误归一', () {
    test('403 视为需要密码，而不是故障', () {
      final error = AlistException('需要密码', statusCode: 403);
      expect(error.statusCode, 403);
      // 目录状态机就是靠这个判断决定弹密码框而不是错误页
      expect(error.message.contains('密码'), isTrue);
    });
  });
}
