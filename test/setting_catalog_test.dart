import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/admin_api.dart';
import 'package:openlist_app/src/settings/setting_catalog.dart';

/// 配置项目录：保证「英文 key → 中文名」的映射不退化。
void main() {
  SettingItem item(
    String key, {
    String type = 'string',
    String value = '',
    String help = '',
    String options = '',
  }) => SettingItem(
    key: key,
    value: value,
    type: type,
    group: 0,
    flag: 0,
    help: help,
    options: options,
  );

  group('中文名映射', () {
    test('常见项都有中文名，不会露出原始 key', () {
      for (final key in [
        'site_title',
        'announcement',
        'aria2_uri',
        'ldap_server',
        'media_enabled',
        'token',
        'link_expiration',
      ]) {
        final label = labelOf(item(key));
        expect(label, isNot(key), reason: '$key 还没有中文名');
        expect(label, isNotEmpty);
      }
    });

    test('未收录的 key 退回原始 key，不会被丢掉', () {
      const unknown = 'some_brand_new_setting';
      expect(labelOf(item(unknown)), unknown);
      expect(isCurated(item(unknown)), isFalse);
    });

    test('已收录项标记为 curated', () {
      expect(isCurated(item('site_title')), isTrue);
    });
  });

  group('说明文案', () {
    test('目录里的说明优先于服务端 help', () {
      final spec = settingSpecByKey['link_expiration']!;
      expect(spec.help, isNotEmpty);
      expect(helpOf(item('link_expiration', help: '服务端的英文说明')), spec.help);
    });

    test('目录没写说明时用服务端 help', () {
      // sso_login_platform 在目录里没有 help
      expect(helpOf(item('sso_login_platform', help: '服务端说明')), '服务端说明');
    });
  });

  group('分组归属', () {
    test('每项都归到已声明的分组里', () {
      for (final spec in settingCatalog) {
        expect(
          settingGroups,
          contains(spec.group),
          reason: '${spec.key} 的分组「${spec.group}」不在 settingGroups 里',
        );
      }
    });

    test('分组顺序覆盖了目录里用到的所有分组', () {
      final used = settingCatalog.map((s) => s.group).toSet();
      for (final group in used) {
        expect(settingGroups, contains(group));
      }
    });

    test('未收录项归到「其它」', () {
      expect(groupOf(item('mystery_key')), '其它');
      expect(groupOf(item('site_title')), '站点信息');
    });

    test('「其它」排在最后，技术项不会顶到最前面', () {
      expect(settingGroups.last, '其它');
      expect(settingGroups.first, '站点信息');
    });
  });

  group('控件推断', () {
    test('bool 类型 → 开关', () {
      expect(controlOf(item('k', type: 'bool')), SettingControl.toggle);
    });

    test('number 类型 → 数字输入', () {
      expect(controlOf(item('k', type: 'number')), SettingControl.number);
    });

    test('select 类型 → 下拉', () {
      expect(controlOf(item('k', type: 'select')), SettingControl.select);
    });

    test('text 类型 → 多行', () {
      expect(controlOf(item('k', type: 'text')), SettingControl.multiline);
    });

    test('目录里显式指定的控件优先于类型推断', () {
      // aria2_secret 服务端是 string，但目录里指定为 secret
      expect(
        controlOf(item('aria2_secret', type: 'string')),
        SettingControl.secret,
      );
      // token 同理
      expect(controlOf(item('token', type: 'string')), SettingControl.secret);
    });

    test('未知类型退化成单行文本', () {
      expect(controlOf(item('k', type: 'weird')), SettingControl.text);
    });
  });

  group('目录自身一致性', () {
    test('没有重复的 key', () {
      final keys = settingCatalog.map((s) => s.key).toList();
      expect(keys.length, keys.toSet().length);
    });

    test('每个 spec 的 label 都非空', () {
      for (final spec in settingCatalog) {
        expect(spec.label.trim(), isNotEmpty, reason: spec.key);
      }
    });
  });
}
