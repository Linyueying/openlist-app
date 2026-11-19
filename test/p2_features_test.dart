import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/admin_api.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/api/media_api.dart';
import 'package:openlist_app/src/api/transcode_api.dart';
import 'package:openlist_app/src/providers/login_providers.dart';

/// P2 契约测试：管理端模型、媒体库解析、SSO 回调。
void main() {
  group('AdminUser 角色枚举', () {
    // model.Role: GENERAL = iota → 0，GUEST → 1，ADMIN → 2。
    // 凭直觉写「0 = 管理员」会把权限判断整个反过来，这里钉死。
    test('ADMIN 是 2，不是 0', () {
      final admin = AdminUser.fromJson({'id': 1, 'username': 'a', 'role': 2});
      expect(admin.isAdmin, isTrue);
      expect(admin.isGuest, isFalse);
      expect(admin.roleLabel, '管理员');
    });

    test('GENERAL 是 0', () {
      final user = AdminUser.fromJson({'id': 2, 'username': 'b', 'role': 0});
      expect(user.isAdmin, isFalse);
      expect(user.roleLabel, '普通用户');
    });

    test('GUEST 是 1', () {
      final guest = AdminUser.fromJson({'id': 3, 'username': 'c', 'role': 1});
      expect(guest.isGuest, isTrue);
      expect(guest.roleLabel, '访客');
    });
  });

  group('权限位（允许位）', () {
    // model.User.Permission 的注释：位为 1 表示**允许**。
    // 写成「禁止位」会把管理员勾掉的权限反过来理解，这里钉死语义。
    test('0 表示一项都不允许', () {
      final user = AdminUser.fromJson({'role': 0, 'permission': 0});
      expect(user.allowedLabels, isEmpty);
      expect(user.can(0), isFalse);
    });

    test('位为 1 表示该操作被允许', () {
      // bit0 = 查看隐藏文件，bit3 = 写入
      final user = AdminUser.fromJson({'role': 0, 'permission': 1 | 8});
      expect(user.allowedLabels, ['查看隐藏文件', '写入']);
      expect(user.can(0), isTrue);
      expect(user.can(1), isFalse);
    });

    test('togglePermission 只改目标位', () {
      final user = AdminUser.fromJson({'role': 0, 'permission': 1});
      expect(user.togglePermission(3, true), 1 | 8);
      expect(user.togglePermission(0, false), 0);
    });

    test('allow_ldap 默认 true，停用与 SSO 一并解析', () {
      final user = AdminUser.fromJson({
        'id': 9,
        'username': 'u',
        'role': 0,
        'disabled': true,
        'sso_id': 'abc',
        'allow_ldap': false,
      });
      expect(user.allowLdap, isFalse);
      expect(user.disabled, isTrue);
      expect(user.ssoId, 'abc');
    });

    test('copyWith 不丢 SSO 绑定与角色', () {
      final user = AdminUser.fromJson({
        'id': 9,
        'username': 'u',
        'role': 2,
        'sso_id': 'abc',
        'allow_ldap': false,
      });
      final next = user.copyWith(username: 'v', permission: 3);
      expect(next.username, 'v');
      expect(next.permission, 3);
      expect(next.role, 2);
      expect(next.ssoId, 'abc');
      expect(next.allowLdap, isFalse);
    });
  });

  group('MediaEpisode 二次解析', () {
    test('episodes 是 JSON 字符串，必须再解一次', () {
      const raw =
          '[{"file_name":"E01.mkv","index":1,"title":"第一集","season":1},'
          '{"file_name":"E02.mkv","index":2,"title":"第二集","season":1}]';
      final list = MediaEpisode.parseList(raw);
      expect(list, hasLength(2));
      expect(list.first.fileName, 'E01.mkv');
      expect(list.first.label, '第一集');
      expect(list.last.index, 2);
      expect(list.first.season, 1);
    });

    test('坏 JSON 不抛异常，退化成空列表', () {
      expect(MediaEpisode.parseList('not json'), isEmpty);
      expect(MediaEpisode.parseList('{"a":1}'), isEmpty);
      expect(MediaEpisode.parseList(''), isEmpty);
    });

    test('title 为空时 label 退回文件名', () {
      const raw = '[{"file_name":"x.mkv","index":0,"title":""}]';
      expect(MediaEpisode.parseList(raw).first.label, 'x.mkv');
    });
  });

  group('MediaItem', () {
    test('标题优先用刮削名，其次去掉扩展名的文件名', () {
      final scraped = MediaItem.fromJson({
        'id': 1,
        'file_name': 'raw.mkv',
        'scraped_name': '正式名称',
      });
      expect(scraped.title, '正式名称');

      final plain = MediaItem.fromJson({'id': 2, 'file_name': 'a.b.mkv'});
      expect(plain.title, 'a.b');
    });

    test('文件夹型媒体的播放路径用 folder_path', () {
      final folder = MediaItem.fromJson({
        'id': 3,
        'is_folder': true,
        'folder_path': '/剧集/某剧',
        'file_name': '某剧',
      });
      expect(folder.playPath, '/剧集/某剧');
    });

    test('单文件媒体拼 folder_path + file_name', () {
      final single = MediaItem.fromJson({
        'id': 4,
        'folder_path': '/电影',
        'file_name': 'x.mkv',
      });
      expect(single.playPath, '/电影/x.mkv');
    });

    test('episodes 字符串会被解析成列表', () {
      final item = MediaItem.fromJson({
        'id': 5,
        'episodes': '[{"file_name":"a.mkv","index":1,"title":"EP1"}]',
      });
      expect(item.hasEpisodes, isTrue);
      expect(item.episodes.single.fileName, 'a.mkv');
    });
  });

  group('MediaUserData 进度', () {
    test('按位置算比例，超过时长会夹在 1', () {
      final data = MediaUserData.fromJson({
        'item_id': 1,
        'position': 120,
        'duration': 600,
      });
      expect(data.ratio, closeTo(0.2, 1e-9));
      expect(data.hasProgress, isTrue);
      expect(data.resumeLabel, '剩余 08:00');
    });

    test('已看完的不算「继续观看」', () {
      final data = MediaUserData.fromJson({
        'item_id': 1,
        'position': 600,
        'duration': 600,
        'played': true,
      });
      expect(data.hasProgress, isFalse);
      expect(data.ratio, 1);
    });

    test('duration 为 0 不除零', () {
      expect(MediaUserData.fromJson({'position': 10, 'duration': 0}).ratio, 0);
    });
  });

  group('时长格式化', () {
    test('小于一小时是 mm:ss，超过是 h:mm:ss', () {
      expect(formatMediaDuration(0), '00:00');
      expect(formatMediaDuration(59), '00:59');
      expect(formatMediaDuration(600), '10:00');
      expect(formatMediaDuration(3661), '1:01:01');
    });
  });

  group('SettingItem', () {
    test('bool 型设置用字符串 "true"/"false" 表示', () {
      final on = SettingItem.fromJson({
        'key': 'k',
        'type': 'bool',
        'value': 'true',
      });
      final off = SettingItem.fromJson({
        'key': 'k',
        'type': 'bool',
        'value': 'false',
      });
      expect(on.boolValue, isTrue);
      expect(off.boolValue, isFalse);
    });

    test('copyWith 只改值，其余字段保留', () {
      final item = SettingItem.fromJson({
        'key': 'k',
        'type': 'bool',
        'value': 'false',
        'group': 3,
        'flag': 1,
      });
      final next = item.copyWith(value: 'true');
      expect(next.value, 'true');
      expect(next.group, 3);
      expect(next.isPrivate, isTrue);
    });

    test('toJson 只带服务端认识的字段', () {
      final json = SettingItem.fromJson({
        'key': 'k',
        'value': 'v',
        'type': 'string',
        'group': 1,
        'flag': 0,
        'help': '说明',
      }).toJson();
      expect(json.keys, containsAll(['key', 'value', 'type', 'group', 'flag']));
      // help / options 是只读元信息，不该回传
      expect(json.containsKey('help'), isFalse);
    });
  });

  group('IndexProgress', () {
    test('解析进度与完成状态', () {
      final progress = IndexProgress.fromJson({
        'obj_count': 1234,
        'is_done': false,
      });
      expect(progress.objCount, 1234);
      expect(progress.isDone, isFalse);
    });

    test('缺字段时按「已完成 0 项」处理，不会卡在加载中', () {
      expect(IndexProgress.fromJson({}).isDone, isTrue);
      expect(IndexProgress.fromJson({}).objCount, 0);
    });
  });

  group('TranscodeResult 语义', () {
    test('需要转码时给出 HLS 地址', () {
      const result = TranscodeResult(
        transcode: true,
        reason: '',
        jobId: 'j1',
        masterUrl: 'https://pan.example.com/tc/j1/tok/master.m3u8',
        profile: '720p',
      );
      expect(result.hasStream, isTrue);
      expect(result.profile, '720p');
      expect(result.isDisabled, isFalse);
    });

    test('站点没开转码：reason=disabled', () {
      const result = TranscodeResult(
        transcode: false,
        reason: 'disabled',
        jobId: '',
        masterUrl: '',
        profile: '',
      );
      expect(result.hasStream, isFalse);
      expect(result.isDisabled, isTrue);
      expect(result.noNeed, isFalse);
    });

    test('文件本来就兼容：reason=no_need', () {
      const result = TranscodeResult(
        transcode: false,
        reason: 'no_need',
        jobId: '',
        masterUrl: '',
        profile: '',
      );
      expect(result.noNeed, isTrue);
      expect(result.isDisabled, isFalse);
    });

    test('transcode=true 但没有 master_url 不算可播', () {
      // 服务端配置异常时可能出现，别让播放器拿到空地址
      const result = TranscodeResult(
        transcode: true,
        reason: '',
        jobId: 'j1',
        masterUrl: '',
        profile: '720p',
      );
      expect(result.hasStream, isFalse);
    });
  });

  group('TranscodeWorker / TranscodeJobInfo', () {
    test('worker 负载展示', () {
      final worker = TranscodeWorker.fromJson({
        'id': 'w1',
        'name': 'node-a',
        'online': true,
        'busy': 2,
        'capacity': 4,
      });
      expect(worker.loadLabel, '2 / 4');
      expect(worker.online, isTrue);
    });

    test('capacity 为 0 时只显示当前占用', () {
      expect(
        TranscodeWorker.fromJson({'busy': 3, 'capacity': 0}).loadLabel,
        '3',
      );
    });

    test('任务名取路径最后一段', () {
      final job = TranscodeJobInfo.fromJson({
        'id': 'j1',
        'path': '/电影/某片.mkv',
        'state': 'running',
        'profile': '1080p',
      });
      expect(job.name, '某片.mkv');
      expect(job.stateLabel, '转码中');
    });

    test('未知状态原样显示', () {
      expect(TranscodeJobInfo.fromJson({'state': 'weird'}).stateLabel, 'weird');
    });
  });

  group('MediaAlbum / MediaArtist 聚合', () {
    test('专辑标题缺名时给兜底文案', () {
      expect(MediaAlbum.fromJson({}).title, '未知专辑');
      expect(MediaAlbum.fromJson({'album_name': '叶惠美'}).title, '叶惠美');
    });

    test('专辑副标题拼艺术家、日期、曲目数', () {
      final album = MediaAlbum.fromJson({
        'album_name': 'a',
        'album_artist': '周杰伦',
        'release_date': '2003-07-31',
        'track_count': 11,
      });
      expect(album.subtitle, '周杰伦 · 2003-07-31 · 11 首');
    });

    test('缺字段的专辑副标题只保留曲目数', () {
      expect(MediaAlbum.fromJson({'track_count': 3}).subtitle, '3 首');
    });

    test('艺术家副标题拼专辑数与曲目数', () {
      final artist = MediaArtist.fromJson({
        'artist': 'x',
        'album_count': 5,
        'track_count': 60,
      });
      expect(artist.subtitle, '5 张专辑 · 60 首');
      expect(MediaArtist.fromJson({}).title, '未知艺术家');
    });
  });

  group('MediaAppKey', () {
    test('创建响应里有明文，list 里没有', () {
      final created = MediaAppKey.fromJson({
        'id': 1,
        'name': 'Infuse',
        'prefix': 'abcd1234',
        'key': 'abcd1234-full-secret',
      });
      expect(created.isFresh, isTrue);
      expect(created.plainKey, 'abcd1234-full-secret');

      final listed = MediaAppKey.fromJson({
        'id': 1,
        'name': 'Infuse',
        'prefix': 'abcd1234',
      });
      expect(listed.isFresh, isFalse);
      expect(listed.plainKey, '');
    });

    test('没起名字时用前缀当标签', () {
      final key = MediaAppKey.fromJson({'prefix': 'zz99'});
      expect(key.label, 'zz99');
    });

    test('last_used_at 为空时显示从未使用', () {
      expect(MediaAppKey.fromJson({}).lastUsedLabel, '从未使用');
    });

    test('最近使用时间按粒度降级显示', () {
      final now = DateTime.now();
      String label(Duration ago) => MediaAppKey.fromJson({
        'last_used_at': now.subtract(ago).toIso8601String(),
      }).lastUsedLabel;

      expect(label(const Duration(minutes: 5)), '5 分钟前用过');
      expect(label(const Duration(hours: 3)), '3 小时前用过');
      expect(label(const Duration(days: 2)), '2 天前用过');
    });
  });

  group('SSO 回调 token 提取', () {
    test('token 在 query 里', () {
      final uri = Uri.parse('openlist://sso?token=abc123');
      expect(AlistClient.tokenFromSsoCallback(uri), 'abc123');
    });

    test('token 在 fragment 里（部分 IdP 会这么回）', () {
      final uri = Uri.parse('openlist://sso#token=xyz789');
      expect(AlistClient.tokenFromSsoCallback(uri), 'xyz789');
    });

    test('没有 token 时返回 null', () {
      expect(
        AlistClient.tokenFromSsoCallback(Uri.parse('openlist://sso?error=x')),
        isNull,
      );
      expect(
        AlistClient.tokenFromSsoCallback(Uri.parse('openlist://sso')),
        isNull,
      );
    });
  });

  group('LoginMethod', () {
    test('两种方式各有标签', () {
      expect(LoginMethod.local.label, '本地账号');
      expect(LoginMethod.ldap.label, 'LDAP');
    });

    test('默认状态用本地登录', () {
      expect(const LoginState().method, LoginMethod.local);
    });
  });
}
