import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';

/// 服务端契约：server/middlewares/auth.go:19 只读 Authorization 头，
/// server/middlewares/down.go:34-42 的 /d/ /p/ 只认 ?sign=。
void main() {
  final client = AlistClient(baseUrl: 'https://pan.example.com')
    ..token = 'tok123';

  group('DownloadSession.authorization', () {
    test('/api/ 路由带裸 token', () {
      const s = DownloadSession(
        url: 'https://pan.example.com/api/fs/get',
        fromRawUrl: false,
      );
      expect(s.authorization(client), 'tok123');
    });

    test('子路径部署下的 /api/ 同样带 token', () {
      final sub = AlistClient(baseUrl: 'https://pan.example.com/openlist')
        ..token = 'tok123';
      const s = DownloadSession(
        url: 'https://pan.example.com/openlist/api/fs/get',
        fromRawUrl: false,
      );
      expect(s.isOpenListRoute(sub), isTrue);
      expect(s.authorization(sub), 'tok123');
    });

    test('/p/ 代理靠 ?sign=，不再贴 Authorization', () {
      const s = DownloadSession(
        url: 'https://pan.example.com/p/path/a.mkv?sign=abc',
        fromRawUrl: true,
      );
      expect(s.authorization(client), isNull);
    });

    test('/d/ 直链靠 ?sign=，不再贴 Authorization', () {
      const s = DownloadSession(
        url: 'https://pan.example.com/d/a.mkv?sign=abc',
        fromRawUrl: false,
      );
      expect(s.authorization(client), isNull);
    });

    test('第三方存储签名直链不带 Authorization（避免 InvalidAuthType）', () {
      const s = DownloadSession(
        url: 'https://bucket.oss-cn-shanghai.aliyuncs.com/a.mkv?sign=x',
        fromRawUrl: true,
        provider: 'AliyundriveOpen',
      );
      expect(s.authorization(client), isNull);
    });

    test('S3 / R2 一律匿名：OpenList JWT 对第三方是错误凭据', () {
      const s = DownloadSession(
        url: 'https://acc.r2.cloudflarestorage.com/b/a.mkv?X-Amz-Signature=x',
        fromRawUrl: true,
        provider: 'S3',
      );
      expect(s.authorization(client), isNull);
    });

    test('不同主机的 raw_url 即使形状像 /p/ 也不贴裸 token', () {
      const s = DownloadSession(
        url: 'https://cdn.other.com/p/a.mkv',
        fromRawUrl: true,
      );
      expect(s.authorization(client), isNull);
    });

    test('同主机不同端口不算站点自身路由', () {
      const s = DownloadSession(
        url: 'https://pan.example.com:8443/api/fs/get',
        fromRawUrl: true,
      );
      expect(s.isOpenListRoute(client), isFalse);
      expect(s.authorization(client), isNull);
    });

    test('无 token 时 /api/ 也返回 null', () {
      final anon = AlistClient(baseUrl: 'https://pan.example.com');
      const s = DownloadSession(
        url: 'https://pan.example.com/api/fs/get',
        fromRawUrl: false,
      );
      expect(s.authorization(anon), isNull);
    });
  });

  group('DownloadSession 内容身份', () {
    test('有哈希时 contentId 与 URL 无关，签名直链更换仍可续传', () {
      const a = DownloadSession(
        url: 'https://cdn.example.com/a?sign=1',
        fromRawUrl: true,
        size: 100,
        hashes: {'sha256': 'AA'},
      );
      const b = DownloadSession(
        url: 'https://cdn.example.com/a?sign=2',
        fromRawUrl: true,
        size: 100,
        hashes: {'sha256': 'aa'},
      );
      expect(a.contentId, b.contentId);
      expect(a.contentId, 'size=100;sha256=aa');
    });

    test('无哈希时退化为 size', () {
      const s = DownloadSession(url: 'https://x/a', fromRawUrl: true, size: 7);
      expect(s.contentId, 'size=7');
      expect(s.verifiableHash, isNull);
    });

    test('校验哈希按 sha256 > sha1 > md5 取优先级', () {
      const s = DownloadSession(
        url: 'https://x/a',
        fromRawUrl: true,
        hashes: {'md5': 'm', 'sha1': 's1', 'sha256': 's256'},
      );
      expect(s.verifiableHash?.key, 'sha256');
      expect(s.verifiableHash?.value, 's256');
    });
  });
}
