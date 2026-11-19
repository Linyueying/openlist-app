import 'dart:convert';

import 'alist_client.dart';

/// 用户权限位：`model.User.Permission`。
///
/// 每一位为 **1 表示允许**，不是禁止——网页端那张权限勾选表就是这个语义，
/// 位序也不能改，改了会和网页端、服务端三边对不上。
const userPermissions = <UserPermission>[
  UserPermission(bit: 0, label: '查看隐藏文件', hint: '浏览以 . 开头的文件与目录'),
  UserPermission(bit: 1, label: '免密码访问', hint: '访问加密目录时跳过密码'),
  UserPermission(bit: 2, label: '离线下载', hint: '添加离线下载任务'),
  UserPermission(bit: 3, label: '写入', hint: '新建目录、上传文件'),
  UserPermission(bit: 4, label: '重命名', hint: '修改文件与目录名称'),
  UserPermission(bit: 5, label: '移动', hint: '移动到其他目录'),
  UserPermission(bit: 6, label: '复制', hint: '复制到其他目录'),
  UserPermission(bit: 7, label: '删除', hint: '删除文件与目录'),
  UserPermission(bit: 8, label: 'WebDAV 读取', hint: '通过 WebDAV 浏览与下载'),
  UserPermission(bit: 9, label: 'WebDAV 管理', hint: '通过 WebDAV 写入与删除'),
  UserPermission(bit: 10, label: 'FTP/SFTP 读取', hint: '登录 FTP/SFTP 浏览与下载'),
  UserPermission(bit: 11, label: 'FTP/SFTP 管理', hint: '通过 FTP/SFTP 写入与删除'),
  UserPermission(bit: 12, label: '读取压缩包', hint: '在压缩包内浏览'),
  UserPermission(bit: 13, label: '解压', hint: '把压缩包解压到目录'),
  UserPermission(bit: 14, label: '分享', hint: '创建与管理分享'),
  UserPermission(bit: 15, label: '自定义分享 ID', hint: '分享链接使用自定义后缀'),
];

/// 一个权限位的中文名与说明。
class UserPermission {
  const UserPermission({
    required this.bit,
    required this.label,
    required this.hint,
  });

  final int bit;
  final String label;
  final String hint;

  int get mask => 1 << bit;
}

/// 管理后台 API：`/api/admin/*`。
///
/// 全部需要管理员 token；非管理员调用会直接 403，
/// 界面侧用 `/api/me` 的 `role` 判断要不要显示入口。
extension AdminApi on AlistClient {
  // ---------------------------------------------------------------------------
  // 用户 /api/admin/user
  // ---------------------------------------------------------------------------
  //
  // 服务端的更新是**整行覆盖**（`db.Save`），而且角色一旦创建就不能改。
  // 所以这里的 update 必须带齐全部字段，界面也不能给角色下拉框。

  Future<PagedResult<AdminUser>> listUsers({
    int page = 1,
    int perPage = 0,
  }) async {
    final data = await request(
      'GET',
      '/api/admin/user/list',
      query: {'page': page, 'per_page': perPage},
    );
    return PagedResult.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
      AdminUser.fromJson,
    );
  }

  Future<AdminUser> getUser(int id) async {
    final data = await request('GET', '/api/admin/user/get', query: {'id': id});
    return AdminUser.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
    );
  }

  /// 创建用户：`model.User`。
  ///
  /// 服务端拒绝创建 admin / guest，新用户固定是 GENERAL（role 0），
  /// 所以这里不提供角色参数——网页版也没有。
  Future<void> createUser({
    required String username,
    required String password,
    String basePath = '/',
    int permission = 0,
    bool disabled = false,
    bool allowLdap = true,
  }) async {
    await request(
      'POST',
      '/api/admin/user/create',
      body: {
        'username': username,
        'password': password,
        'role': 0,
        'base_path': basePath,
        'permission': permission,
        'disabled': disabled,
        'allow_ldap': allowLdap,
      },
    );
  }

  /// 更新用户：整行覆盖。
  ///
  /// 必须把 [user] 的全部字段发回去——少传一个，服务端就会把它清空
  /// （`base_path` 变空、权限位归零、SSO 绑定丢失）。
  /// [password] 留空表示不改密码。
  Future<void> updateUser(AdminUser user, {String password = ''}) async {
    await request(
      'POST',
      '/api/admin/user/update',
      body: {
        'id': user.id,
        'username': user.username,
        'password': password,
        'role': user.role,
        'base_path': user.basePath,
        'permission': user.permission,
        'disabled': user.disabled,
        'allow_ldap': user.allowLdap,
        'sso_id': user.ssoId,
      },
    );
  }

  /// 删除用户。服务端只从 query 读 id，放 body 里会被当成没传。
  Future<void> deleteUser(int id) async {
    await request('POST', '/api/admin/user/delete', query: {'id': id});
  }

  /// 取消某用户的两步验证（用户丢了验证器时的唯一出路）。
  Future<void> cancelUser2FA(int id) async {
    await request('POST', '/api/admin/user/cancel_2fa', query: {'id': id});
  }

  /// 清除某个用户的目录缓存。按**用户名**清，不是按 id。
  Future<void> deleteUserCache(String username) async {
    await request(
      'POST',
      '/api/admin/user/del_cache',
      query: {'username': username},
    );
  }

  // ---------------------------------------------------------------------------
  // 用户的 SSH 公钥（管理端）/api/admin/user/sshkey
  // ---------------------------------------------------------------------------

  Future<PagedResult<SshPublicKey>> listUserSshKeys(int uid) async {
    final data = await request(
      'GET',
      '/api/admin/user/sshkey/list',
      query: {'uid': uid},
    );
    return PagedResult.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
      SshPublicKey.fromJson,
    );
  }

  Future<void> deleteUserSshKey(int id) async {
    await request('POST', '/api/admin/user/sshkey/delete', query: {'id': id});
  }

  // ---------------------------------------------------------------------------
  // 存储 /api/admin/storage
  // ---------------------------------------------------------------------------

  Future<PagedResult<AdminStorage>> listStorages({
    int page = 1,
    int perPage = 0,
  }) async {
    final data = await request(
      'GET',
      '/api/admin/storage/list',
      query: {'page': page, 'per_page': perPage},
    );
    return PagedResult.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
      AdminStorage.fromJson,
    );
  }

  /// 单个存储的完整配置（含 `addition` 原始 JSON 与全部代理/排序字段）。
  ///
  /// 列表接口返回的是精简视图，编辑时必须重新拉这一份：
  /// `update` 在服务端是整行覆盖，少传一个字段就会把它清空。
  Future<AdminStorage> getStorage(int id) async {
    final data = await request(
      'GET',
      '/api/admin/storage/get',
      query: {'id': id},
    );
    return AdminStorage.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
    );
  }

  /// 新建存储，返回服务端分配的 id。
  ///
  /// 驱动初始化失败时服务端仍会返回 500 + `data.id`（存储已经入库）。
  /// 这种情况抛 [StorageCreateException]，界面可以切到编辑模式让用户修正，
  /// 而不是让用户以为没创建成功、再点一次新建（挂载路径会冲突）。
  Future<int> createStorage(AdminStorage storage) async {
    try {
      final data = await request(
        'POST',
        '/api/admin/storage/create',
        body: storage.toCreateJson(),
      );
      return data is Map ? (data['id'] as num?)?.toInt() ?? 0 : 0;
    } on AlistException catch (error) {
      final data = error.data;
      final id = data is Map ? (data['id'] as num?)?.toInt() ?? 0 : 0;
      if (id > 0) {
        throw StorageCreateException(
          id,
          error.message,
          statusCode: error.statusCode,
          requestUrl: error.requestUrl,
          responseBody: error.responseBody,
          data: error.data,
        );
      }
      rethrow;
    }
  }

  /// 更新存储。服务端 `db.Save` 是整行覆盖，所以必须传完整模型。
  Future<void> updateStorage(AdminStorage storage) async {
    await request(
      'POST',
      '/api/admin/storage/update',
      body: storage.toUpdateJson(),
    );
  }

  // 注意：enable / disable / delete 的 id 在 **query** 里，不是 JSON body。
  // 按 body 传会得到 400 `strconv.Atoi("")`。
  Future<void> enableStorage(int id) async {
    await request('POST', '/api/admin/storage/enable', query: {'id': id});
  }

  Future<void> disableStorage(int id) async {
    await request('POST', '/api/admin/storage/disable', query: {'id': id});
  }

  Future<void> deleteStorage(int id) async {
    await request('POST', '/api/admin/storage/delete', query: {'id': id});
  }

  /// 重新加载全部存储（改了配置但没生效时用）。
  Future<void> loadAllStorages() async {
    await request('POST', '/api/admin/storage/load_all');
  }

  /// 全部驱动的字段描述：`{driverName: {common, additional, config}}`。
  ///
  /// 新建/编辑存储的动态表单完全由它生成，不在客户端硬编码字段，
  /// 这样服务端新增驱动或字段时不需要发版。
  Future<Map<String, DriverInfo>> listDriverInfo() async {
    final data = await request('GET', '/api/admin/driver/list');
    if (data is! Map) {
      return const {};
    }
    final result = <String, DriverInfo>{};
    for (final entry in data.entries) {
      final value = entry.value;
      if (value is Map) {
        result['${entry.key}'] = DriverInfo.fromJson(
          '${entry.key}',
          value.cast<String, dynamic>(),
        );
      }
    }
    return result;
  }

  /// 单个驱动的字段描述（驱动列表里没有时兜底）。
  Future<DriverInfo?> getDriverInfo(String driver) async {
    final data = await request(
      'GET',
      '/api/admin/driver/info',
      query: {'driver': driver},
    );
    return data is Map
        ? DriverInfo.fromJson(driver, data.cast<String, dynamic>())
        : null;
  }

  // ---------------------------------------------------------------------------
  // 站点设置 /api/admin/setting
  // ---------------------------------------------------------------------------

  /// 全部设置项（`model.SettingItem`）。
  ///
  /// `flag == PRIVATE` 的项服务端会把值打码，这里只用于展示与改名。
  Future<List<SettingItem>> listSettings({List<int>? groups}) async {
    final data = await request(
      'GET',
      '/api/admin/setting/list',
      query: groups == null || groups.isEmpty
          ? null
          : {'groups': groups.join(',')},
    );
    return data is List
        ? [
            for (final item in data.whereType<Map<dynamic, dynamic>>())
              SettingItem.fromJson(item.cast<String, dynamic>()),
          ]
        : const <SettingItem>[];
  }

  /// 保存设置项。服务端按 key 覆盖，未传的项不动。
  Future<void> saveSettings(List<SettingItem> items) async {
    await request(
      'POST',
      '/api/admin/setting/save',
      body: [for (final item in items) item.toJson()],
    );
  }

  /// 重置站点签名 token（会让所有已生成的直链失效）。
  Future<String> resetToken() async {
    final data = await request('POST', '/api/admin/setting/reset_token');
    return data == null ? '' : '$data';
  }

  // ---------------------------------------------------------------------------
  // 搜索索引 /api/admin/index
  // ---------------------------------------------------------------------------

  /// 重建索引（先清空再全量扫）。耗时较长，服务端异步跑。
  Future<void> buildIndex() async {
    await request('POST', '/api/admin/index/build');
  }

  /// 增量更新索引。
  Future<void> updateIndex({
    List<String> paths = const [],
    int maxDepth = 0,
  }) async {
    await request(
      'POST',
      '/api/admin/index/update',
      body: {'paths': paths, 'max_depth': maxDepth},
    );
  }

  Future<void> stopIndex() async {
    await request('POST', '/api/admin/index/stop');
  }

  Future<void> clearIndex() async {
    await request('POST', '/api/admin/index/clear');
  }

  Future<IndexProgress> indexProgress() async {
    final data = await request('GET', '/api/admin/index/progress');
    return IndexProgress.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
    );
  }

  // ---------------------------------------------------------------------------
  // 全站扫描 /api/admin/scan
  // ---------------------------------------------------------------------------

  Future<void> startManualScan({String path = '/', double limit = 0}) async {
    await request(
      'POST',
      '/api/admin/scan/start',
      body: {'path': path, 'limit': limit},
    );
  }

  Future<void> stopManualScan() async {
    await request('POST', '/api/admin/scan/stop');
  }

  Future<ManualScanProgress> manualScanProgress() async {
    final data = await request('GET', '/api/admin/scan/progress');
    return ManualScanProgress.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
    );
  }
}

/// `model.User`（管理端视图）。
///
/// 注意 `password` 是空串（服务端不回传哈希），`sso_id` 与 `allow_ldap`
/// 会影响更新时的整行覆盖，必须原样带回去。
class AdminUser {
  const AdminUser({
    required this.id,
    required this.username,
    required this.role,
    required this.basePath,
    required this.permission,
    required this.disabled,
    required this.ssoId,
    required this.allowLdap,
  });

  factory AdminUser.fromJson(Map<String, dynamic> json) => AdminUser(
    id: (json['id'] as num?)?.toInt() ?? 0,
    username: '${json['username'] ?? ''}',
    role: (json['role'] as num?)?.toInt() ?? 0,
    basePath: '${json['base_path'] ?? '/'}',
    permission: (json['permission'] as num?)?.toInt() ?? 0,
    disabled: json['disabled'] as bool? ?? false,
    ssoId: '${json['sso_id'] ?? ''}',
    allowLdap: json['allow_ldap'] as bool? ?? true,
  );

  final int id;
  final String username;

  /// `model.Role`：0 GENERAL（普通）/ 1 GUEST（访客）/ 2 ADMIN（管理员）。
  ///
  /// 注意 iota 是从 0 开始的 GENERAL，管理员是 **2** 不是 0 ——
  /// 凭直觉写成「0 = 管理员」会把权限判断整个反过来。
  final int role;
  final String basePath;

  /// 权限位：见 [userPermissions]，位为 1 表示允许，0 表示一项都不允许。
  final int permission;
  final bool disabled;
  final String ssoId;

  /// 是否允许用 LDAP 登录（服务端默认 true）。
  final bool allowLdap;

  bool get isAdmin => role == 2;
  bool get isGuest => role == 1;

  String get roleLabel => switch (role) {
    2 => '管理员',
    1 => '访客',
    _ => '普通用户',
  };

  /// 某一位是否允许。
  bool can(int bit) => permission & (1 << bit) != 0;

  List<UserPermission> get allowedPermissions => [
    for (final item in userPermissions)
      if (can(item.bit)) item,
  ];

  List<String> get allowedLabels => [
    for (final item in allowedPermissions) item.label,
  ];

  AdminUser copyWith({
    String? username,
    String? basePath,
    int? permission,
    bool? disabled,
    bool? allowLdap,
  }) => AdminUser(
    id: id,
    username: username ?? this.username,
    role: role,
    basePath: basePath ?? this.basePath,
    permission: permission ?? this.permission,
    disabled: disabled ?? this.disabled,
    ssoId: ssoId,
    allowLdap: allowLdap ?? this.allowLdap,
  );

  /// 改单个权限位，返回新的权限位图。
  int togglePermission(int bit, bool allowed) =>
      allowed ? permission | (1 << bit) : permission & ~(1 << bit);
}

/// `model.SSHPublicKey`：只回指纹，不回原始公钥。
class SshPublicKey {
  const SshPublicKey({
    required this.id,
    required this.title,
    required this.fingerprint,
    required this.addedTime,
    required this.lastUsedTime,
  });

  factory SshPublicKey.fromJson(Map<String, dynamic> json) => SshPublicKey(
    id: (json['id'] as num?)?.toInt() ?? 0,
    title: '${json['title'] ?? ''}',
    fingerprint: '${json['fingerprint'] ?? ''}',
    addedTime: DateTime.tryParse('${json['added_time'] ?? ''}'),
    lastUsedTime: DateTime.tryParse('${json['last_used_time'] ?? ''}'),
  );

  final int id;
  final String title;
  final String fingerprint;
  final DateTime? addedTime;
  final DateTime? lastUsedTime;
}

/// 存储已入库，但驱动初始化失败（服务端 500 + `data.id`）。
class StorageCreateException extends AlistException {
  StorageCreateException(
    this.storageId,
    super.message, {
    super.statusCode,
    super.requestUrl,
    super.responseBody,
    super.data,
  });

  final int storageId;
}

/// `model.Storage`（管理端视图）。
///
/// 字段与服务端 `internal/model/storage.go` 一一对应。`addition` 在服务端是
/// **JSON 字符串**（驱动私有配置），这里解析成 Map 方便表单编辑，同时保留
/// 原文用于无法解析时原样回传。
class AdminStorage {
  const AdminStorage({
    required this.id,
    required this.mountPath,
    required this.driver,
    required this.order,
    required this.cacheExpiration,
    required this.customCachePolicies,
    required this.status,
    required this.addition,
    required this.remark,
    required this.disabled,
    required this.disableIndex,
    required this.enableSign,
    required this.seedPolicy,
    required this.orderBy,
    required this.orderDirection,
    required this.extractFolder,
    required this.webProxy,
    required this.webdavPolicy,
    required this.proxyRange,
    required this.downProxyUrl,
    required this.disableProxySign,
    this.modified,
    this.rawAddition = '',
    this.additionParsed = true,
    this.mountDetails,
  });

  factory AdminStorage.empty() => const AdminStorage(
    id: 0,
    mountPath: '',
    driver: '',
    order: 0,
    cacheExpiration: 30,
    customCachePolicies: '',
    status: '',
    addition: {},
    remark: '',
    disabled: false,
    disableIndex: false,
    enableSign: false,
    seedPolicy: 'inherit',
    orderBy: '',
    orderDirection: '',
    extractFolder: '',
    webProxy: false,
    webdavPolicy: 'native_proxy',
    proxyRange: false,
    downProxyUrl: '',
    disableProxySign: false,
  );

  factory AdminStorage.fromJson(Map<String, dynamic> json) {
    final addition = _parseAddition(json['addition']);
    final details = json['mount_details'];
    final seedPolicy = '${json['seed_policy'] ?? ''}';
    return AdminStorage(
      id: (json['id'] as num?)?.toInt() ?? 0,
      mountPath: '${json['mount_path'] ?? ''}',
      driver: '${json['driver'] ?? ''}',
      order: (json['order'] as num?)?.toInt() ?? 0,
      cacheExpiration: (json['cache_expiration'] as num?)?.toInt() ?? 0,
      customCachePolicies: '${json['custom_cache_policies'] ?? ''}',
      status: '${json['status'] ?? ''}',
      addition: addition.value,
      rawAddition: addition.raw,
      additionParsed: addition.parsed,
      remark: '${json['remark'] ?? ''}',
      modified: DateTime.tryParse('${json['modified'] ?? ''}'),
      disabled: json['disabled'] as bool? ?? false,
      disableIndex: json['disable_index'] as bool? ?? false,
      enableSign: json['enable_sign'] as bool? ?? false,
      seedPolicy: seedPolicy.isEmpty ? 'inherit' : seedPolicy,
      orderBy: '${json['order_by'] ?? ''}',
      orderDirection: '${json['order_direction'] ?? ''}',
      extractFolder: '${json['extract_folder'] ?? ''}',
      webProxy: json['web_proxy'] as bool? ?? false,
      webdavPolicy: '${json['webdav_policy'] ?? ''}',
      proxyRange: json['proxy_range'] as bool? ?? false,
      downProxyUrl: '${json['down_proxy_url'] ?? ''}',
      disableProxySign: json['disable_proxy_sign'] as bool? ?? false,
      mountDetails: details is Map
          ? StorageMountDetails.fromJson(details.cast<String, dynamic>())
          : null,
    );
  }

  final int id;
  final String mountPath;
  final String driver;
  final int order;
  final int cacheExpiration;
  final String customCachePolicies;
  final String status;

  /// 驱动私有配置，已从服务端的 JSON 字符串解析出来。
  final Map<String, dynamic> addition;

  /// 原始 `addition` 文本。解析失败时用于原样回传，避免静默丢配置。
  final String rawAddition;
  final bool additionParsed;

  final String remark;
  final DateTime? modified;
  final bool disabled;
  final bool disableIndex;
  final bool enableSign;

  /// `inherit` / `on` / `off`。
  final String seedPolicy;

  final String orderBy;
  final String orderDirection;
  final String extractFolder;
  final bool webProxy;
  final String webdavPolicy;
  final bool proxyRange;
  final String downProxyUrl;
  final bool disableProxySign;
  final StorageMountDetails? mountDetails;

  bool get isWorking => status == 'work';

  bool get isHealthy => isWorking && !disabled;

  String get statusLabel {
    if (disabled) {
      return '已停用';
    }
    return switch (status) {
      'work' => '正常',
      'init' => '初始化中',
      '' => '未知',
      _ => status,
    };
  }

  /// 序列化驱动配置：能解析时按 Map 编码；原本不是合法 JSON 对象时保留原文。
  String get additionJson {
    if (!additionParsed && addition.isEmpty && rawAddition.trim().isNotEmpty) {
      return rawAddition;
    }
    return jsonEncode(addition);
  }

  /// 新建时不需要 id / status / modified，服务端会自己生成。
  Map<String, dynamic> toCreateJson() => {
    'mount_path': mountPath,
    'order': order,
    'driver': driver,
    'cache_expiration': cacheExpiration,
    'custom_cache_policies': customCachePolicies,
    'addition': additionJson,
    'remark': remark,
    'disabled': disabled,
    'disable_index': disableIndex,
    'enable_sign': enableSign,
    'seed_policy': seedPolicy,
    'order_by': orderBy,
    'order_direction': orderDirection,
    'extract_folder': extractFolder,
    'web_proxy': webProxy,
    'webdav_policy': webdavPolicy,
    'proxy_range': proxyRange,
    'down_proxy_url': downProxyUrl,
    'disable_proxy_sign': disableProxySign,
  };

  /// 更新时服务端是整行覆盖，必须带上 id 与 status。
  Map<String, dynamic> toUpdateJson() => {
    'id': id,
    ...toCreateJson(),
    'status': status,
  };

  AdminStorage copyWith({
    int? id,
    String? mountPath,
    String? driver,
    int? order,
    int? cacheExpiration,
    String? customCachePolicies,
    String? status,
    Map<String, dynamic>? addition,
    String? rawAddition,
    bool? additionParsed,
    String? remark,
    DateTime? modified,
    bool? disabled,
    bool? disableIndex,
    bool? enableSign,
    String? seedPolicy,
    String? orderBy,
    String? orderDirection,
    String? extractFolder,
    bool? webProxy,
    String? webdavPolicy,
    bool? proxyRange,
    String? downProxyUrl,
    bool? disableProxySign,
    StorageMountDetails? mountDetails,
  }) => AdminStorage(
    id: id ?? this.id,
    mountPath: mountPath ?? this.mountPath,
    driver: driver ?? this.driver,
    order: order ?? this.order,
    cacheExpiration: cacheExpiration ?? this.cacheExpiration,
    customCachePolicies: customCachePolicies ?? this.customCachePolicies,
    status: status ?? this.status,
    addition: addition ?? this.addition,
    rawAddition: rawAddition ?? this.rawAddition,
    additionParsed: additionParsed ?? this.additionParsed,
    remark: remark ?? this.remark,
    modified: modified ?? this.modified,
    disabled: disabled ?? this.disabled,
    disableIndex: disableIndex ?? this.disableIndex,
    enableSign: enableSign ?? this.enableSign,
    seedPolicy: seedPolicy ?? this.seedPolicy,
    orderBy: orderBy ?? this.orderBy,
    orderDirection: orderDirection ?? this.orderDirection,
    extractFolder: extractFolder ?? this.extractFolder,
    webProxy: webProxy ?? this.webProxy,
    webdavPolicy: webdavPolicy ?? this.webdavPolicy,
    proxyRange: proxyRange ?? this.proxyRange,
    downProxyUrl: downProxyUrl ?? this.downProxyUrl,
    disableProxySign: disableProxySign ?? this.disableProxySign,
    mountDetails: mountDetails ?? this.mountDetails,
  );
}

/// `model.StorageDetails`（部分驱动才返回）。
class StorageMountDetails {
  const StorageMountDetails({
    required this.totalSpace,
    required this.usedSpace,
    required this.freeSpace,
  });

  factory StorageMountDetails.fromJson(Map<String, dynamic> json) =>
      StorageMountDetails(
        totalSpace: (json['total_space'] as num?)?.toInt() ?? 0,
        usedSpace: (json['used_space'] as num?)?.toInt() ?? 0,
        freeSpace: (json['free_space'] as num?)?.toInt() ?? 0,
      );

  final int totalSpace;
  final int usedSpace;
  final int freeSpace;

  bool get hasSpace => totalSpace > 0;

  double get usedRatio =>
      totalSpace <= 0 ? 0 : (usedSpace / totalSpace).clamp(0.0, 1.0);
}

/// `/api/admin/driver/list` 里的 `driver.Info`。
class DriverInfo {
  const DriverInfo({
    required this.name,
    required this.common,
    required this.additional,
    required this.config,
  });

  factory DriverInfo.fromJson(String name, Map<String, dynamic> json) {
    final config = json['config'];
    return DriverInfo(
      // 这里的 name 必须是 `/driver/list` 的 map key（驱动注册名，如 `S3`），
      // update 时服务端会按它校验 `driver cannot be changed`。
      name: name,
      common: _driverItems(json['common']),
      additional: _driverItems(json['additional']),
      config: DriverConfig.fromJson(
        config is Map ? config.cast<String, dynamic>() : const {},
      ),
    );
  }

  final String name;
  final List<DriverField> common;
  final List<DriverField> additional;
  final DriverConfig config;

  List<DriverField> get allFields => [...common, ...additional];

  DriverField? field(String name) {
    for (final item in allFields) {
      if (item.name == name) {
        return item;
      }
    }
    return null;
  }
}

/// `driver.Config` 里前端需要展示的部分。
class DriverConfig {
  const DriverConfig({
    required this.name,
    required this.localSort,
    required this.onlyProxy,
    required this.noCache,
    required this.noUpload,
    required this.defaultRoot,
    required this.alert,
    required this.onlyIndices,
    required this.preferProxy,
  });

  factory DriverConfig.fromJson(Map<String, dynamic> json) => DriverConfig(
    name: '${json['name'] ?? ''}',
    localSort: json['local_sort'] as bool? ?? false,
    onlyProxy: json['only_proxy'] as bool? ?? false,
    noCache: json['no_cache'] as bool? ?? false,
    noUpload: json['no_upload'] as bool? ?? false,
    defaultRoot: '${json['default_root'] ?? ''}',
    alert: '${json['alert'] ?? ''}',
    onlyIndices: json['only_indices'] as bool? ?? false,
    preferProxy: json['prefer_proxy'] as bool? ?? false,
  );

  final String name;
  final bool localSort;
  final bool onlyProxy;
  final bool noCache;
  final bool noUpload;
  final String defaultRoot;

  /// 驱动自带的提示（如「需要 Cookie」「仅支持只读」）。
  final String alert;
  final bool onlyIndices;
  final bool preferProxy;
}

/// `driver.Item`：一个可由用户填写的字段。
class DriverField {
  const DriverField({
    required this.name,
    required this.type,
    required this.defaultValue,
    required this.options,
    required this.required,
    required this.help,
  });

  factory DriverField.fromJson(Map<String, dynamic> json) => DriverField(
    name: '${json['name'] ?? ''}',
    type: '${json['type'] ?? 'string'}',
    defaultValue: '${json['default'] ?? ''}',
    options: '${json['options'] ?? ''}',
    required: json['required'] as bool? ?? false,
    help: '${json['help'] ?? ''}',
  );

  final String name;
  final String type;
  final String defaultValue;
  final String options;
  final bool required;
  final String help;

  bool get isBool => type == 'bool';

  /// OpenList 的 `type:"number"` 对应 Go 整型；浮点字段会显式标 `float`。
  bool get isInteger => const {
    'number',
    'int',
    'int32',
    'int64',
    'uint',
    'uint32',
    'uint64',
  }.contains(type);

  bool get isFloat =>
      const {'float', 'float32', 'float64', 'double'}.contains(type);

  bool get isNumber => isInteger || isFloat;

  bool get isSelect => type == 'select';

  bool get isMultiline => type == 'text';

  /// 服务端 `options` 可能是逗号分隔，也可能是 JSON 数组字符串。
  List<String> get optionList {
    final text = options.trim();
    if (text.isEmpty) {
      return const [];
    }
    if (text.startsWith('[')) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is List) {
          return [
            for (final item in decoded)
              if ('$item'.trim().isNotEmpty) '$item'.trim(),
          ];
        }
      } on FormatException {
        // 退化成按分隔符切
      }
    }
    return [
      for (final part in text.split(RegExp(r'[,\n]')))
        if (part
            .trim()
            .replaceAll('"', '')
            .replaceAll('[', '')
            .replaceAll(']', '')
            .isNotEmpty)
          part
              .trim()
              .replaceAll('"', '')
              .replaceAll('[', '')
              .replaceAll(']', ''),
    ];
  }
}

class _ParsedAddition {
  const _ParsedAddition(this.value, this.raw, this.parsed);

  final Map<String, dynamic> value;
  final String raw;
  final bool parsed;
}

_ParsedAddition _parseAddition(Object? raw) {
  if (raw is Map) {
    return _ParsedAddition(
      raw.map((key, value) => MapEntry('$key', value)),
      jsonEncode(raw),
      true,
    );
  }
  final text = raw == null ? '' : '$raw';
  if (text.trim().isEmpty) {
    return const _ParsedAddition({}, '', true);
  }
  try {
    final decoded = jsonDecode(text);
    if (decoded is Map) {
      return _ParsedAddition(
        decoded.map((key, value) => MapEntry('$key', value)),
        text,
        true,
      );
    }
  } on FormatException {
    // 原样保留
  }
  return _ParsedAddition(const {}, text, false);
}

List<DriverField> _driverItems(Object? raw) {
  if (raw is! List) {
    return const [];
  }
  return [
    for (final item in raw)
      if (item is Map) DriverField.fromJson(item.cast<String, dynamic>()),
  ];
}

/// `model.SettingItem`。
class SettingItem {
  const SettingItem({
    required this.key,
    required this.value,
    required this.type,
    required this.group,
    required this.flag,
    this.help = '',
    this.options = '',
  });

  factory SettingItem.fromJson(Map<String, dynamic> json) => SettingItem(
    key: '${json['key'] ?? ''}',
    value: '${json['value'] ?? ''}',
    type: '${json['type'] ?? ''}',
    group: (json['group'] as num?)?.toInt() ?? 0,
    flag: (json['flag'] as num?)?.toInt() ?? 0,
    help: '${json['help'] ?? ''}',
    options: '${json['options'] ?? ''}',
  );

  final String key;
  final String value;

  /// `string` / `number` / `bool` / `select` / `text`
  final String type;
  final int group;

  /// 0 公开 / 1 私有 / 2 只读
  final int flag;
  final String help;
  final String options;

  bool get isBool => type == 'bool';
  bool get isNumber => type == 'number';
  bool get isPrivate => flag == 1;

  /// bool 型设置的值是字符串 `"true"` / `"false"`。
  bool get boolValue => value == 'true';

  SettingItem copyWith({String? value}) => SettingItem(
    key: key,
    value: value ?? this.value,
    type: type,
    group: group,
    flag: flag,
    help: help,
    options: options,
  );

  Map<String, dynamic> toJson() => {
    'key': key,
    'value': value,
    'type': type,
    'group': group,
    'flag': flag,
  };
}

/// `model.IndexProgress`。
class IndexProgress {
  const IndexProgress({
    required this.objCount,
    required this.isDone,
    required this.lastDoneTime,
  });

  factory IndexProgress.fromJson(Map<String, dynamic> json) => IndexProgress(
    objCount: (json['obj_count'] as num?)?.toInt() ?? 0,
    isDone: json['is_done'] as bool? ?? true,
    lastDoneTime: DateTime.tryParse('${json['last_done_time'] ?? ''}'),
  );

  final int objCount;
  final bool isDone;
  final DateTime? lastDoneTime;

  static const empty = IndexProgress(
    objCount: 0,
    isDone: true,
    lastDoneTime: null,
  );
}

/// 手动扫描进度：`handles.ManualScanResp`。
class ManualScanProgress {
  const ManualScanProgress({required this.objCount, required this.isDone});

  factory ManualScanProgress.fromJson(Map<String, dynamic> json) =>
      ManualScanProgress(
        objCount: (json['obj_count'] as num?)?.toInt() ?? 0,
        isDone: json['is_done'] as bool? ?? true,
      );

  final int objCount;
  final bool isDone;
}
