/// 存储驱动的中文目录。
///
/// OpenList 的 `/api/admin/driver/list` 只返回英文驱动名与英文字段名
/// （`mount_path`、`root_folder_id`…）。这里给常见驱动/字段补中文名，
/// 未收录的驱动仍然原样显示并正常编辑 —— 漏翻译只是少个标题，不会少功能。
library;

/// 驱动名 → 中文名。
const Map<String, String> driverLabels = {
  'local': '本地存储',
  's3': 'S3 对象存储',
  'webdav': 'WebDAV',
  'ftp': 'FTP',
  'sftp': 'SFTP',
  'smb': 'SMB / Windows 共享',
  'alias': '别名',
  'crypt': '加密存储',
  'chunk': '分片存储',
  'virtual': '虚拟目录',
  'strm': 'STRM 文件',
  'url_tree': 'URL 树',
  'autoindex': '自动索引',
  'template': '模板目录',
  'openlist': 'OpenList',
  'openlist_share': 'OpenList 分享',
  'alist_v3': 'AList V3',
  'onedrive': 'OneDrive',
  'onedrive_app': 'OneDrive 应用',
  'onedrive_sharelink': 'OneDrive 分享链接',
  'google_drive': 'Google Drive',
  'google_photo': 'Google 相册',
  'dropbox': 'Dropbox',
  'mega': 'MEGA',
  'pikpak': 'PikPak',
  'pikpak_share': 'PikPak 分享',
  'aliyundrive': '阿里云盘',
  'aliyundrive_open': '阿里云盘 Open',
  'aliyundrive_share': '阿里云盘分享',
  'baidu_netdisk': '百度网盘',
  'baidu_photo': '百度相册',
  '115': '115 网盘',
  '115_open': '115 网盘 Open',
  '115_share': '115 分享',
  '123': '123 云盘',
  '123_open': '123 云盘 Open',
  '123_link': '123 云盘直链',
  '123_share': '123 分享',
  '139': '移动云盘',
  '139yun': '移动云盘',
  '189': '天翼云盘',
  '189pc': '天翼云盘 PC',
  '189_tv': '天翼云盘 TV',
  '189tv': '天翼云盘 TV',
  'quark_open': '夸克网盘 Open',
  'quark_uc': '夸克 / UC 网盘',
  'quark_uc_tv': '夸克 / UC TV',
  'thunder': '迅雷',
  'thunder_browser': '迅雷浏览器',
  'thunderx': '迅雷 X',
  'lanzou': '蓝奏云',
  'ilanzou': '蓝奏云（旧）',
  'weiyun': '腾讯微云',
  'wopan': '联通沃盘',
  'wps': 'WPS 云文档',
  'ctfile': '城通网盘',
  'mopan': '移动和彩云',
  'guangyapan': '光雅盘',
  'halalcloud': '清真云',
  'halalcloud_open': '清真云 Open',
  'terabox': 'TeraBox',
  'yandex_disk': 'Yandex Disk',
  'proton_drive': 'Proton Drive',
  'mediafire': 'MediaFire',
  'degoo': 'Degoo',
  'febbox': 'FebBox',
  'github': 'GitHub',
  'github_releases': 'GitHub Releases',
  'cnb_releases': 'CNB Releases',
  'gitlab': 'GitLab',
  'gitee': 'Gitee',
  'kodbox': '可道云',
  'cloudreve': 'Cloudreve',
  'cloudreve_v4': 'Cloudreve V4',
  'seafile': 'Seafile',
  'emby': 'Emby',
  'azure_blob': 'Azure Blob',
  'bunny_storage': 'Bunny Storage',
  'cloudflare_imgbed': 'Cloudflare 图床',
  'ipfs_api': 'IPFS',
  'misskey': 'Misskey',
  'netease_music': '网易云音乐',
  'teldrive': 'TelDrive',
  'uss': 'USS',
  'chaoxing': '超星',
  'doubao': '豆包',
  'doubao_new': '豆包（新）',
  'doubao_share': '豆包分享',
  'mediatrack': 'MediaTrack',
  'lenovonas_share': '联想 NAS 分享',
  'base': '基础驱动',
};

String driverLabel(String name) {
  final direct = driverLabels[name] ?? driverLabels[name.toLowerCase()];
  if (direct != null) {
    return direct;
  }
  // 服务端注册名常是 `115Open` / `GoogleDrive`，目录里按 `115_open` 写；
  // 去掉下划线、空格、大小写后再比一次。
  final normalized = _normalizeDriverKey(name);
  for (final entry in driverLabels.entries) {
    if (_normalizeDriverKey(entry.key) == normalized) {
      return entry.value;
    }
  }
  return name;
}

String _normalizeDriverKey(String value) =>
    value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

/// 字段名 → 中文名。
const Map<String, String> driverFieldLabels = {
  'mount_path': '挂载路径',
  'order': '排序',
  'remark': '备注',
  'cache_expiration': '缓存过期（分钟）',
  'custom_cache_policies': '自定义缓存策略',
  'web_proxy': 'Web 代理',
  'webdav_policy': 'WebDAV 策略',
  'proxy_range': '代理 Range 请求',
  'down_proxy_url': '下载代理地址',
  'disable_proxy_sign': '禁用代理签名',
  'order_by': '排序字段',
  'order_direction': '排序方向',
  'extract_folder': '解压目录位置',
  'disable_index': '禁用索引',
  'enable_sign': '启用签名',
  'seed_policy': '种子策略',
  'root_folder_id': '根目录 ID',
  'root_folder_path': '根目录路径',
  'bucket': '存储桶',
  'endpoint': '端点地址',
  'access_key': 'Access Key',
  'access_key_id': 'Access Key ID',
  'secret_key': 'Secret Key',
  'secret_access_key': 'Secret Access Key',
  'session_token': 'Session Token',
  'region': '区域',
  'custom_host': '自定义域名',
  'use_ssl': '使用 HTTPS',
  'path_style': 'Path Style',
  'force_path_style': '强制 Path Style',
  'enable_custom_host_presign': '自定义域名预签名',
  'sign_url_expire': '签名有效期（小时）',
  'placeholder': '占位文件',
  'list_object_version': '列表 API 版本',
  'remove_bucket': '从路径移除 Bucket',
  'add_filename_to_disposition': '响应头带文件名',
  'enable_direct_upload': '启用客户端直传',
  'direct_upload_host': '直传域名',
  'user_agent': 'User-Agent',
  'directory_size': '统计目录大小',
  'thumbnail': '生成缩略图',
  'pdf_thumbnail': 'PDF 缩略图',
  'thumb_cache_folder': '缩略图缓存目录',
  'thumb_concurrency': '缩略图并发数',
  'video_thumb_pos': '视频缩略图位置',
  'show_hidden': '显示隐藏文件',
  'mkdir_perm': '新建目录权限',
  'recycle_bin_path': '回收站路径',
  'list_object_type': '列表对象类型',
  'username': '用户名',
  'password': '密码',
  'url': '地址',
  'base_url': '基础地址',
  'token': '令牌',
  'refresh_token': '刷新令牌',
  'client_id': '客户端 ID',
  'client_secret': '客户端密钥',
  'redirect_uri': '回调地址',
  'site_url': '站点地址',
  'root': '根目录',
  'share_id': '分享 ID',
  'share_pwd': '分享密码',
  'cookie': 'Cookie',
  'api_url': 'API 地址',
  'api_key': 'API Key',
  'chunk_size': '分片大小',
  'upload_threads': '上传线程数',
  'download_threads': '下载线程数',
  'only_list': '仅列出',
  'no_cache': '不使用缓存',
  'webdav_url': 'WebDAV 地址',
  'vendor': '服务商',
  'access_token': 'Access Token',
  'tenant_id': '租户 ID',
  'drive_id': '驱动器 ID',
  'root_folder': '根文件夹',
};

String driverFieldLabel(String name) => driverFieldLabels[name] ?? name;

/// 常见字段的中文说明；服务端自带的 help 优先展示在后面。
const Map<String, String> driverFieldHelps = {
  'mount_path': '必须唯一，以 / 开头；这是文件列表里看到的路径',
  'order': '数字越小越靠前',
  'remark': '只用于管理端识别，不影响挂载',
  'cache_expiration': '目录列表缓存时间，0 表示不缓存',
  'custom_cache_policies': '按路径覆盖缓存时间的规则，留空使用全局设置',
  'web_proxy': '浏览器播放/下载时是否走服务端代理，关闭则跳转直链',
  'webdav_policy': 'WebDAV 客户端拿到的地址类型',
  'proxy_range': '播放器拖动进度时由服务端转发 Range 请求',
  'down_proxy_url': '下载时替换成的代理前缀，留空则不替换',
  'disable_proxy_sign': '代理地址不带签名参数（仅在内网可信时使用）',
  'order_by': '本地排序使用的字段',
  'order_direction': '升序或降序',
  'extract_folder': '解压时新建目录放在压缩包前面还是后面',
  'disable_index': '该存储不参与全站搜索索引',
  'enable_sign': '为直链生成签名，防止被外部盗链',
  'seed_policy': '是否自动为媒体文件生成 .strm 种子文件',
  'root_folder_id': '网盘里的起始目录 ID，留空表示根目录',
  'root_folder_path': '网盘里的起始路径，留空表示根目录',
  'bucket': '对象存储的 Bucket 名称',
  'endpoint': '例如 https://s3.us-east-1.amazonaws.com',
  'access_key': '对象存储的 Access Key',
  'access_key_id': '对象存储的 Access Key ID',
  'secret_key': '对象存储的 Secret Key',
  'secret_access_key': '对象存储的 Secret Access Key',
  'region': '对象存储区域，例如 us-east-1',
  'username': '登录网盘/服务器的账号',
  'password': '登录密码或应用密码',
  'url': '服务地址，通常需要带 http(s)://',
  'token': '访问令牌；过期后需要重新获取',
  'cookie': '网页端登录后的 Cookie，注意有效期',
  'share_id': '分享链接里的 ID',
  'share_pwd': '分享链接的提取码',
  'chunk_size': '分片上传时每片的大小（字节）',
  'upload_threads': '并发上传线程数',
  'download_threads': '并发下载线程数',
};

String driverFieldHelp(String name) => driverFieldHelps[name] ?? '';

/// 下拉选项的中文名。
const Map<String, String> driverOptionLabels = {
  'native_proxy': '本机代理',
  '302_redirect': '302 跳转',
  'use_proxy_url': '使用代理地址',
  'asc': '升序',
  'desc': '降序',
  'name': '名称',
  'size': '大小',
  'modified': '修改时间',
  'front': '放在前面',
  'back': '放在后面',
  'inherit': '跟随全局',
  'on': '开启',
  'off': '关闭',
  'true': '开启',
  'false': '关闭',
};

String driverOptionLabel(String value) => driverOptionLabels[value] ?? value;

/// 判断字段是否属于敏感信息（密码、密钥、Cookie…），用于默认打码。
bool isSecretStorageField(String name) {
  final lower = name.toLowerCase();
  return lower.contains('password') ||
      lower.contains('secret') ||
      lower.contains('token') ||
      lower.contains('cookie') ||
      lower.contains('credential') ||
      lower.contains('private_key') ||
      lower.contains('access_key') ||
      lower == 'key';
}
