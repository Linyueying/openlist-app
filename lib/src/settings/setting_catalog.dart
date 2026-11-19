/// 配置项的中文目录。
///
/// OpenList 的 `/api/admin/setting/list` 返回的是**原始 key**
/// （`site_title`、`link_expiration`、`sso_client_secret`…），
/// 直接铺到界面上对中文用户基本不可用。这里做三件事：
///
/// 1. 给已知 key 配上中文名与一句话说明；
/// 2. 按「用户想改什么」分组，而不是按服务端的 group 编号；
/// 3. 指定每项该用什么控件（开关 / 下拉 / 单行 / 多行 / 密码）。
///
/// 没收录的 key 不会被丢掉 —— 它们落到「其它」分组里原样展示，
/// 管理员仍然能改。漏收录只是少了个中文名，不会少一个功能。
library;

import '../api/admin_api.dart';

/// 配置项的控件类型。
enum SettingControl {
  /// `bool`：开关
  toggle,

  /// `number`：数字输入
  number,

  /// `string`：单行文本
  text,

  /// `text`：多行文本
  multiline,

  /// `select`：下拉（选项来自服务端的 `options` 字段）
  select,

  /// 敏感值：显示为密码，编辑时可见
  secret,
}

/// 一条配置项的中文描述。
class SettingSpec {
  const SettingSpec({
    required this.key,
    required this.label,
    required this.group,
    this.help = '',
    this.control,
  });

  final String key;
  final String label;

  /// 所属分组，见 [settingGroups] 的顺序。
  final String group;
  final String help;

  /// 留空时按服务端的 `type` 推断。
  final SettingControl? control;
}

/// 分组顺序：按「多久会去改一次」排，最常用的在最上面。
const List<String> settingGroups = [
  '站点信息',
  '外观与品牌',
  '文件与预览',
  '分享',
  '搜索索引',
  '离线下载',
  '单点登录',
  'LDAP 登录',
  '媒体库',
  '网络与限速',
  '安全',
  '其它',
];

/// 已知配置项。key 与 `internal/conf/const.go` 保持一致。
const List<SettingSpec> settingCatalog = [
  // --- 站点信息 -------------------------------------------------------------
  SettingSpec(
    key: 'site_title',
    label: '站点名称',
    group: '站点信息',
    help: '显示在浏览器标题和 App 里',
  ),
  SettingSpec(
    key: 'announcement',
    label: '站点公告',
    group: '站点信息',
    help: '显示在首页顶部的通知，留空则不显示',
    control: SettingControl.multiline,
  ),
  SettingSpec(
    key: 'robots_txt',
    label: 'robots.txt',
    group: '站点信息',
    help: '给搜索引擎爬虫看的规则',
    control: SettingControl.multiline,
  ),
  SettingSpec(key: 'allow_indexed', label: '允许被搜索引擎收录', group: '站点信息'),
  SettingSpec(key: 'allow_mounted', label: '允许挂载到其它站点', group: '站点信息'),

  // --- 外观与品牌 -----------------------------------------------------------
  SettingSpec(
    key: 'logo',
    label: '站点 Logo',
    group: '外观与品牌',
    help: '一行浅色版、一行深色版；留空用默认',
    control: SettingControl.multiline,
  ),
  SettingSpec(key: 'favicon', label: '站点图标', group: '外观与品牌'),
  SettingSpec(
    key: 'main_color',
    label: '主题色',
    group: '外观与品牌',
    help: '十六进制颜色，例如 #1890ff',
  ),
  SettingSpec(
    key: 'customize_head',
    label: '自定义 head',
    group: '外观与品牌',
    help: '插入到网页 <head> 的额外内容',
    control: SettingControl.multiline,
  ),
  SettingSpec(
    key: 'customize_body',
    label: '自定义 body',
    group: '外观与品牌',
    control: SettingControl.multiline,
  ),
  SettingSpec(key: 'hide_storage_details', label: '对访客隐藏存储详情', group: '外观与品牌'),

  // --- 文件与预览 -----------------------------------------------------------
  SettingSpec(
    key: 'text_types',
    label: '文本文件扩展名',
    group: '文件与预览',
    help: '用逗号分隔，决定哪些文件按文本预览',
    control: SettingControl.multiline,
  ),
  SettingSpec(
    key: 'video_types',
    label: '视频扩展名',
    group: '文件与预览',
    control: SettingControl.multiline,
  ),
  SettingSpec(
    key: 'audio_types',
    label: '音频扩展名',
    group: '文件与预览',
    control: SettingControl.multiline,
  ),
  SettingSpec(
    key: 'image_types',
    label: '图片扩展名',
    group: '文件与预览',
    control: SettingControl.multiline,
  ),
  SettingSpec(
    key: 'proxy_types',
    label: '强制走代理的扩展名',
    group: '文件与预览',
    control: SettingControl.multiline,
  ),
  SettingSpec(key: 'video_autoplay', label: '视频自动播放', group: '文件与预览'),
  SettingSpec(key: 'audio_autoplay', label: '音频自动播放', group: '文件与预览'),
  SettingSpec(
    key: 'readme_autorender',
    label: '自动渲染目录说明',
    group: '文件与预览',
    help: '把目录里的 readme.md 渲染成说明条',
  ),
  SettingSpec(
    key: 'hide_files',
    label: '隐藏文件规则',
    group: '文件与预览',
    help: '按正则隐藏，一行一条',
    control: SettingControl.multiline,
  ),
  SettingSpec(
    key: 'ignore_system_files',
    label: '忽略系统文件',
    group: '文件与预览',
    help: '跳过 .DS_Store、Thumbs.db 这类文件',
  ),
  SettingSpec(
    key: 'link_expiration',
    label: '直链有效期（小时）',
    group: '文件与预览',
    help: '0 表示永不过期',
    control: SettingControl.number,
  ),

  // --- 分享 -----------------------------------------------------------------
  SettingSpec(key: 'share_preview', label: '允许预览分享', group: '分享'),
  SettingSpec(key: 'share_archive_preview', label: '允许预览分享里的压缩包', group: '分享'),
  SettingSpec(
    key: 'share_force_proxy',
    label: '分享强制走代理',
    group: '分享',
    help: '兼容不跟随 302 跳转的客户端',
  ),

  // --- 搜索索引 -------------------------------------------------------------
  SettingSpec(
    key: 'search_index',
    label: '搜索索引路径',
    group: '搜索索引',
    help: '要建索引的目录，一行一个；留空表示全部',
    control: SettingControl.multiline,
  ),
  SettingSpec(key: 'auto_update_index', label: '自动更新索引', group: '搜索索引'),
  SettingSpec(
    key: 'ignore_paths',
    label: '索引排除路径',
    group: '搜索索引',
    control: SettingControl.multiline,
  ),
  SettingSpec(
    key: 'max_index_depth',
    label: '索引最大深度',
    group: '搜索索引',
    help: '0 表示不限',
    control: SettingControl.number,
  ),

  // --- 离线下载 -------------------------------------------------------------
  SettingSpec(
    key: 'aria2_uri',
    label: 'aria2 地址',
    group: '离线下载',
    help: '例如 http://127.0.0.1:6800',
  ),
  SettingSpec(
    key: 'aria2_secret',
    label: 'aria2 密钥',
    group: '离线下载',
    control: SettingControl.secret,
  ),
  SettingSpec(key: 'qbittorrent_url', label: 'qBittorrent 地址', group: '离线下载'),
  SettingSpec(key: 'transmission_uri', label: 'Transmission 地址', group: '离线下载'),
  SettingSpec(key: '115_temp_dir', label: '115 临时目录', group: '离线下载'),
  SettingSpec(key: 'pikpak_temp_dir', label: 'PikPak 临时目录', group: '离线下载'),
  SettingSpec(key: 'thunder_temp_dir', label: '迅雷临时目录', group: '离线下载'),

  // --- 单点登录 -------------------------------------------------------------
  SettingSpec(key: 'sso_login_enabled', label: '启用 SSO 登录', group: '单点登录'),
  SettingSpec(
    key: 'sso_login_platform',
    label: 'SSO 平台',
    group: '单点登录',
    control: SettingControl.select,
  ),
  SettingSpec(key: 'sso_client_id', label: 'Client ID', group: '单点登录'),
  SettingSpec(
    key: 'sso_client_secret',
    label: 'Client Secret',
    group: '单点登录',
    control: SettingControl.secret,
  ),
  SettingSpec(key: 'sso_organization_name', label: '组织名称', group: '单点登录'),
  SettingSpec(key: 'sso_auto_register', label: '首次登录自动注册', group: '单点登录'),

  // --- LDAP ---------------------------------------------------------------
  SettingSpec(key: 'ldap_login_enabled', label: '启用 LDAP 登录', group: 'LDAP 登录'),
  SettingSpec(
    key: 'ldap_server',
    label: 'LDAP 服务器',
    group: 'LDAP 登录',
    help: '例如 ldap://127.0.0.1:389',
  ),
  SettingSpec(
    key: 'ldap_skip_tls_verify',
    label: '跳过证书校验',
    group: 'LDAP 登录',
    help: '仅自签证书的内网环境使用',
  ),
  SettingSpec(key: 'ldap_manager_dn', label: '管理员 DN', group: 'LDAP 登录'),
  SettingSpec(
    key: 'ldap_manager_password',
    label: '管理员密码',
    group: 'LDAP 登录',
    control: SettingControl.secret,
  ),
  SettingSpec(
    key: 'ldap_user_search_base',
    label: '用户搜索基准 DN',
    group: 'LDAP 登录',
  ),
  SettingSpec(
    key: 'ldap_user_search_filter',
    label: '用户搜索过滤器',
    group: 'LDAP 登录',
  ),

  // --- 媒体库 -------------------------------------------------------------
  SettingSpec(
    key: 'media_enabled',
    label: '启用媒体库',
    group: '媒体库',
    help: '关闭后 App 的「媒体」页签会提示未开启',
  ),
  SettingSpec(
    key: 'media_emby_enabled',
    label: '启用 Emby 兼容接口',
    group: '媒体库',
    help: '供 Infuse 等第三方客户端连接',
  ),
  SettingSpec(
    key: 'media_subsonic_enabled',
    label: '启用 Subsonic 接口',
    group: '媒体库',
  ),
  SettingSpec(
    key: 'media_tmdb_key',
    label: 'TMDB API Key',
    group: '媒体库',
    control: SettingControl.secret,
  ),
  SettingSpec(key: 'media_scrape_language', label: '刮削语言', group: '媒体库'),
  SettingSpec(key: 'media_thumbnail_path', label: '缩略图目录', group: '媒体库'),

  // --- 网络与限速 -----------------------------------------------------------
  SettingSpec(
    key: 'max_client_download_speed',
    label: '客户端下载限速',
    group: '网络与限速',
    help: '单位 KB/s，0 表示不限',
    control: SettingControl.number,
  ),
  SettingSpec(
    key: 'max_client_upload_speed',
    label: '客户端上传限速',
    group: '网络与限速',
    control: SettingControl.number,
  ),
  SettingSpec(
    key: 'max_server_download_speed',
    label: '服务端下载限速',
    group: '网络与限速',
    control: SettingControl.number,
  ),
  SettingSpec(
    key: 'max_server_upload_speed',
    label: '服务端上传限速',
    group: '网络与限速',
    control: SettingControl.number,
  ),
  SettingSpec(
    key: 'upload_task_threads_num',
    label: '上传并发数',
    group: '网络与限速',
    control: SettingControl.number,
  ),
  SettingSpec(
    key: 'copy_task_threads_num',
    label: '复制并发数',
    group: '网络与限速',
    control: SettingControl.number,
  ),

  // --- 安全 -----------------------------------------------------------------
  SettingSpec(
    key: 'token',
    label: '站点签名密钥',
    group: '安全',
    help: '重置后所有已生成的直链立即失效',
    control: SettingControl.secret,
  ),
  SettingSpec(key: 'webauthn_login_enabled', label: '启用通行密钥登录', group: '安全'),
  SettingSpec(key: 's3_access_key_id', label: 'S3 Access Key', group: '安全'),
  SettingSpec(
    key: 's3_secret_access_key',
    label: 'S3 Secret Key',
    group: '安全',
    control: SettingControl.secret,
  ),
];

/// key → 描述，方便查表。
final Map<String, SettingSpec> settingSpecByKey = {
  for (final spec in settingCatalog) spec.key: spec,
};

/// 推断某个配置项该用什么控件。
///
/// 目录里显式指定的优先；否则按服务端的 `type` 走。
SettingControl controlOf(SettingItem item) {
  final spec = settingSpecByKey[item.key];
  if (spec?.control != null) {
    return spec!.control!;
  }
  return switch (item.type) {
    'bool' => SettingControl.toggle,
    'number' => SettingControl.number,
    'text' => SettingControl.multiline,
    'select' => SettingControl.select,
    _ => SettingControl.text,
  };
}

/// 配置项在界面上显示的中文名。未收录时退回原始 key。
String labelOf(SettingItem item) =>
    settingSpecByKey[item.key]?.label ?? item.key;

/// 配置项的说明。优先用目录里的，其次用服务端给的 help。
String helpOf(SettingItem item) {
  final spec = settingSpecByKey[item.key];
  if (spec != null && spec.help.isNotEmpty) {
    return spec.help;
  }
  return item.help;
}

/// 配置项所属分组。未收录的归到「其它」。
String groupOf(SettingItem item) => settingSpecByKey[item.key]?.group ?? '其它';

/// 是否是「已翻译」的常用项。
bool isCurated(SettingItem item) => settingSpecByKey.containsKey(item.key);
