import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';

/// P1 新增能力的契约测试：分享模型、分片会话、解压请求结构。
void main() {
  group('AlistSharing 状态归一', () {
    AlistSharing build({
      String? expires,
      bool disabled = false,
      int accessed = 0,
      int maxAccessed = 0,
      List<String> files = const ['/a/b.txt'],
    }) => AlistSharing.fromJson({
      'id': 'abc',
      'files': files,
      'expires': expires,
      'pwd': '8888',
      'accessed': accessed,
      'max_accessed': maxAccessed,
      'disabled': disabled,
      'creator': 'admin',
    });

    test('永久分享：expires 为 null，永不判定过期', () {
      final share = build();
      expect(share.expires, isNull);
      expect(share.isExpired, isFalse);
      expect(share.expiresLabel, '永久有效');
      expect(share.isUsable, isTrue);
    });

    test('已过期分享不可用，标签显示已过期', () {
      final share = build(
        expires: DateTime.now()
            .subtract(const Duration(days: 1))
            .toUtc()
            .toIso8601String(),
      );
      expect(share.isExpired, isTrue);
      expect(share.isUsable, isFalse);
      expect(share.stateLabel, '已过期');
    });

    test('停用优先级高于过期', () {
      final share = build(
        disabled: true,
        expires: DateTime.now()
            .subtract(const Duration(days: 1))
            .toUtc()
            .toIso8601String(),
      );
      expect(share.stateLabel, '已停用');
    });

    test('次数用尽判定', () {
      final share = build(accessed: 10, maxAccessed: 10);
      expect(share.isUsable, isFalse);
      expect(share.stateLabel, '次数用尽');
    });

    test('max_accessed=0 表示不限次数', () {
      expect(build(accessed: 9999, maxAccessed: 0).isUsable, isTrue);
    });

    test('标题：单文件取文件名，多文件显示数量', () {
      expect(build(files: ['/a/b/c.mkv']).title, 'c.mkv');
      expect(build(files: ['/a', '/b', '/c']).title, '3 个文件');
      expect(build(files: const []).title, '（空分享）');
    });

    test('字段缺失不抛异常', () {
      final share = AlistSharing.fromJson({});
      expect(share.id, '');
      expect(share.files, isEmpty);
      expect(share.isUsable, isFalse);
    });
  });

  group('MultipartSession 快照解析', () {
    test('received 是闭区间数组，展开成索引集合', () {
      final session = MultipartSession.fromJson({
        'upload_id': 'u1',
        'state': 'receiving',
        'size': 1000,
        'chunk_size': 100,
        'total_chunks': 10,
        'received': [
          [0, 2],
          [5, 5],
        ],
        'received_bytes': 400,
      });
      expect(session.received, {0, 1, 2, 5});
      expect(session.missingChunks, [3, 4, 6, 7, 8, 9]);
      expect(session.transferProgress, closeTo(0.4, 1e-9));
    });

    test('全部收到时 missingChunks 为空', () {
      final session = MultipartSession.fromJson({
        'upload_id': 'u1',
        'state': 'completed',
        'size': 300,
        'chunk_size': 100,
        'total_chunks': 3,
        'received': [
          [0, 2],
        ],
        'received_bytes': 300,
      });
      expect(session.missingChunks, isEmpty);
      expect(session.isCompleted, isTrue);
      expect(session.transferProgress, 1);
    });

    test('size 为 0 时进度不会除零', () {
      expect(MultipartSession.empty.transferProgress, 0);
      expect(MultipartSession.empty.missingChunks, isEmpty);
    });

    test('renewable 状态标记', () {
      expect(MultipartSession.fromJson({'state': 'aborted'}).isAborted, isTrue);
      expect(
        MultipartSession.fromJson({
          'state': 'failed_permanent',
        }).isFailedPermanent,
        isTrue,
      );
    });

    test('末片按实际余量计长，进度不会虚高', () {
      final session = MultipartSession.fromJson({
        'upload_id': 'u2',
        'state': 'receiving',
        'size': 250,
        'chunk_size': 100,
        'total_chunks': 3,
        'received': [
          [0, 2],
        ],
        'received_bytes': 250,
      });
      expect(session.chunkLen(0), 100);
      expect(session.chunkLen(2), 50);
      expect(session.chunkLen(3), 0);
      expect(session.hasChunk(1), isTrue);
      expect(session.received, {0, 1, 2});
    });

    test('网络层错误用 -1 且可重试，空错误体不算成功', () {
      final broken = MultipartChunkResult(
        session: MultipartSession.empty,
        errorCode: -1,
        error: 'SocketException',
      );
      expect(broken.isRetriable, isTrue);
      expect(broken.ok, isFalse);
      expect(
        MultipartChunkResult(
          session: MultipartSession.empty,
          errorCode: 0,
          error: '连接中断',
        ).ok,
        isFalse,
      );
    });

    test('分片错误码决定是否重试', () {
      // 429 窗口满 / 409 同片在途 → 退避重发
      expect(
        const MultipartChunkResult(
          session: MultipartSession(
            id: 'x',
            state: 'receiving',
            attempt: 0,
            path: '/a',
            size: 1,
            chunkSize: 1,
            totalChunks: 1,
            receivedRanges: <ChunkRange>[],
            receivedBytes: 0,
            frontier: 0,
            storageProgress: 0,
            error: '',
          ),
          errorCode: 429,
        ).isRetriable,
        isTrue,
      );
      expect(
        const MultipartChunkResult(
          session: MultipartSession(
            id: 'x',
            state: 'receiving',
            attempt: 0,
            path: '/a',
            size: 1,
            chunkSize: 1,
            totalChunks: 1,
            receivedRanges: <ChunkRange>[],
            receivedBytes: 0,
            frontier: 0,
            storageProgress: 0,
            error: '',
          ),
          errorCode: 404,
        ).isRetriable,
        isFalse,
      );
    });
  });
}
