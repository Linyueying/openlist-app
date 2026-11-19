import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/utils/free_data.dart';

/// 免流提示的判定只依赖「302 落点域名」，这里把白名单匹配锁死：
/// 移动云 EOS（cmecloud.cn）与移动云盘（139.com）命中，仿冒域名不命中。
void main() {
  group('免流域名匹配', () {
    test('移动云 EOS 子域命中（用户给的 302 落点）', () {
      expect(
        FreeData.matchesWhitelist('ykj-eos-dg5-01.eos-dongguan-6.cmecloud.cn'),
        isTrue,
      );
      expect(FreeData.matchesWhitelist('cmecloud.cn'), isTrue);
    });

    test('移动云盘 139.com 子域命中', () {
      expect(FreeData.matchesWhitelist('pan.139.com'), isTrue);
      expect(FreeData.matchesWhitelist('139.com'), isTrue);
    });

    test('仿冒 / 无关域名不命中', () {
      expect(FreeData.matchesWhitelist('evilcmecloud.cn'), isFalse);
      expect(FreeData.matchesWhitelist('cmecloud.cn.evil.com'), isFalse);
      expect(FreeData.matchesWhitelist('pan.example.com'), isFalse);
      expect(FreeData.matchesWhitelist(''), isFalse);
    });

    test('大小写不敏感', () {
      expect(FreeData.matchesWhitelist('Ykj-Eos.CMECLOUD.CN'), isTrue);
    });
  });
}
