import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../widgets/subtitle_style.dart';

/// 一个已保存的 OpenList 站点。
class ServerAccount {
  const ServerAccount({
    required this.id,
    required this.baseUrl,
    required this.username,
    required this.token,
    this.siteTitle = '',
    this.avatar = '',
    this.isAdmin = false,
    this.lastUsedAt = 0,
    this.passwordHash = '',
  });

  /// 站点 URL 的稳定标识，用作多站点去重的键。
  final String id;
  final String baseUrl;
  final String username;
  final String token;
  final String siteTitle;
  final String avatar;
  final bool isAdmin;
  final int lastUsedAt;

  /// 本地登录时发给服务端的加盐摘要（`alistStaticHash(password)`）。
  ///
  /// 它只用于 token 失效后的自动重新登录，**不保存明文密码**。
  /// LDAP / SSO 账号该字段为空，无法用摘要续期。
  final String passwordHash;

  ServerAccount copyWith({
    String? username,
    String? siteTitle,
    String? avatar,
    String? token,
    bool? isAdmin,
    int? lastUsedAt,
    String? passwordHash,
  }) => ServerAccount(
    id: id,
    baseUrl: baseUrl,
    username: username ?? this.username,
    token: token ?? this.token,
    siteTitle: siteTitle ?? this.siteTitle,
    avatar: avatar ?? this.avatar,
    isAdmin: isAdmin ?? this.isAdmin,
    lastUsedAt: lastUsedAt ?? this.lastUsedAt,
    passwordHash: passwordHash ?? this.passwordHash,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'baseUrl': baseUrl,
    'username': username,
    'token': token,
    'siteTitle': siteTitle,
    'avatar': avatar,
    'isAdmin': isAdmin,
    'lastUsedAt': lastUsedAt,
    'passwordHash': passwordHash,
  };

  factory ServerAccount.fromJson(Map<String, dynamic> json) => ServerAccount(
    id: json['id'] as String? ?? '',
    baseUrl: json['baseUrl'] as String? ?? '',
    username: json['username'] as String? ?? '',
    token: json['token'] as String? ?? '',
    siteTitle: json['siteTitle'] as String? ?? '',
    avatar: json['avatar'] as String? ?? '',
    isAdmin: json['isAdmin'] as bool? ?? false,
    lastUsedAt: (json['lastUsedAt'] as num?)?.toInt() ?? 0,
    passwordHash: json['passwordHash'] as String? ?? '',
  );

  /// 站点 URL 去掉协议与尾斜杠后的展示名。
  String get displayHost {
    final uri = Uri.tryParse(baseUrl);
    if (uri == null) {
      return baseUrl;
    }
    final port = uri.hasPort ? ':${uri.port}' : '';
    return '${uri.host}$port';
  }
}

/// 应用外观偏好。
class AppPreferences {
  const AppPreferences({
    this.themeMode = AppThemeMode.system,
    this.viewMode = FileViewMode.list,
    this.showHiddenFiles = false,
    this.sortField = FileSortField.name,
    this.sortAscending = true,
    this.playerSpeed = 1,
    this.playerAutoNext = true,
    this.playerResume = true,
    this.playerGestures = true,
    this.subtitleStyle = const SubtitleStyle(),
    this.logEnabled = false,
    this.maxConcurrentDownloads = 3,
    this.maxConcurrentUploads = 1,
    this.downloadLimitKBps = 0,
    this.uploadLimitKBps = 0,
    this.wifiOnlyTransfer = false,
    this.downloadDirectory = '',
    this.paginationType = FilePaginationType.loadMore,
    this.pageSize = 30,
  });

  final AppThemeMode themeMode;

  final FileViewMode viewMode;
  final bool showHiddenFiles;
  final FileSortField sortField;
  final bool sortAscending;

  /// 播放器默认倍速，1 表示原速。
  final double playerSpeed;

  /// 一集播完自动接下一集。
  final bool playerAutoNext;

  /// 打开时从上次位置继续。
  final bool playerResume;

  /// 手势：左右拖动进度、右侧上下调音量、左侧上下调暗。
  final bool playerGestures;

  /// 字幕样式：字号、颜色、边距、位置等，跨视频跨集保持一致。
  final SubtitleStyle subtitleStyle;

  /// 是否记录运行日志。
  ///
  /// 默认关闭：日志只为排障存在，普通用户不需要它持续写盘；
  /// 需要反馈问题时在「设置 → 诊断」里打开。
  final bool logEnabled;

  /// 同时下载的文件数（1–6）。
  final int maxConcurrentDownloads;

  /// 同时上传的文件数（1–3）。单文件上传片内已并发，叠加多文件易撞服务端限制。
  final int maxConcurrentUploads;

  /// 客户端下载限速（KB/s），0 表示不限。
  final int downloadLimitKBps;

  /// 客户端上传限速（KB/s），0 表示不限。
  final int uploadLimitKBps;

  /// 仅 WiFi 传输：移动网络下新任务不自动开跑，等回到 WiFi 再继续。
  final bool wifiOnlyTransfer;

  /// 自定义下载目录；空字符串表示使用默认（系统 Download/OpenList）。
  final String downloadDirectory;

  /// 文件列表的分页方式，对齐网页端的三种模式。
  ///
  /// 默认「加载更多」：保持 App 原来滚动到底自动续载的体验，不改变老用户习惯。
  final FilePaginationType paginationType;

  /// 每次向服务端请求的文件条数（仅分页/加载更多模式有效）。
  ///
  /// 取值限定在 [kPageSizeOptions] 内：太小翻页频繁，太大单页首屏变慢。
  final int pageSize;

  AppPreferences copyWith({
    AppThemeMode? themeMode,
    FileViewMode? viewMode,
    bool? showHiddenFiles,
    FileSortField? sortField,
    bool? sortAscending,
    double? playerSpeed,
    bool? playerAutoNext,
    bool? playerResume,
    bool? playerGestures,
    SubtitleStyle? subtitleStyle,
    bool? logEnabled,
    int? maxConcurrentDownloads,
    int? maxConcurrentUploads,
    int? downloadLimitKBps,
    int? uploadLimitKBps,
    bool? wifiOnlyTransfer,
    String? downloadDirectory,
    FilePaginationType? paginationType,
    int? pageSize,
  }) => AppPreferences(
    themeMode: themeMode ?? this.themeMode,
    viewMode: viewMode ?? this.viewMode,
    showHiddenFiles: showHiddenFiles ?? this.showHiddenFiles,
    sortField: sortField ?? this.sortField,
    sortAscending: sortAscending ?? this.sortAscending,
    playerSpeed: playerSpeed ?? this.playerSpeed,
    playerAutoNext: playerAutoNext ?? this.playerAutoNext,
    playerResume: playerResume ?? this.playerResume,
    playerGestures: playerGestures ?? this.playerGestures,
    subtitleStyle: subtitleStyle ?? this.subtitleStyle,
    logEnabled: logEnabled ?? this.logEnabled,
    maxConcurrentDownloads:
        maxConcurrentDownloads ?? this.maxConcurrentDownloads,
    maxConcurrentUploads: maxConcurrentUploads ?? this.maxConcurrentUploads,
    downloadLimitKBps: downloadLimitKBps ?? this.downloadLimitKBps,
    uploadLimitKBps: uploadLimitKBps ?? this.uploadLimitKBps,
    wifiOnlyTransfer: wifiOnlyTransfer ?? this.wifiOnlyTransfer,
    downloadDirectory: downloadDirectory ?? this.downloadDirectory,
    paginationType: paginationType ?? this.paginationType,
    pageSize: pageSize ?? this.pageSize,
  );

  Map<String, dynamic> toJson() => {
    'themeMode': themeMode.name,
    'viewMode': viewMode.name,
    'showHiddenFiles': showHiddenFiles,
    'sortField': sortField.name,
    'sortAscending': sortAscending,
    'playerSpeed': playerSpeed,
    'playerAutoNext': playerAutoNext,
    'playerResume': playerResume,
    'playerGestures': playerGestures,
    'subtitleStyle': subtitleStyle.toJson(),
    'logEnabled': logEnabled,
    'maxConcurrentDownloads': maxConcurrentDownloads,
    'maxConcurrentUploads': maxConcurrentUploads,
    'downloadLimitKBps': downloadLimitKBps,
    'uploadLimitKBps': uploadLimitKBps,
    'wifiOnlyTransfer': wifiOnlyTransfer,
    'downloadDirectory': downloadDirectory,
    'paginationType': paginationType.name,
    'pageSize': pageSize,
  };

  factory AppPreferences.fromJson(Map<String, dynamic> json) => AppPreferences(
    themeMode: _enumByName(
      AppThemeMode.values,
      json['themeMode'],
      AppThemeMode.system,
    ),
    viewMode: _enumByName(
      FileViewMode.values,
      json['viewMode'],
      FileViewMode.list,
    ),
    showHiddenFiles: json['showHiddenFiles'] as bool? ?? false,
    sortField: _enumByName(
      FileSortField.values,
      json['sortField'],
      FileSortField.name,
    ),
    sortAscending: json['sortAscending'] as bool? ?? true,
    playerSpeed: (json['playerSpeed'] as num?)?.toDouble() ?? 1,
    playerAutoNext: json['playerAutoNext'] as bool? ?? true,
    playerResume: json['playerResume'] as bool? ?? true,
    playerGestures: json['playerGestures'] as bool? ?? true,
    subtitleStyle: _decodeSubtitleStyle(json['subtitleStyle']),
    logEnabled: json['logEnabled'] as bool? ?? false,
    maxConcurrentDownloads: _clampedInt(
      json['maxConcurrentDownloads'],
      3,
      1,
      6,
    ),
    maxConcurrentUploads: _clampedInt(json['maxConcurrentUploads'], 1, 1, 3),
    downloadLimitKBps: _clampedInt(json['downloadLimitKBps'], 0, 0, 1048576),
    uploadLimitKBps: _clampedInt(json['uploadLimitKBps'], 0, 0, 1048576),
    wifiOnlyTransfer: json['wifiOnlyTransfer'] as bool? ?? false,
    downloadDirectory: '${json['downloadDirectory'] ?? ''}',
    paginationType: _enumByName(
      FilePaginationType.values,
      json['paginationType'],
      FilePaginationType.loadMore,
    ),
    pageSize: normalizePageSize(json['pageSize']),
  );

  /// 解析字幕样式，并把「从未改过的旧默认」升级成新的黑底白字默认。
  static SubtitleStyle _decodeSubtitleStyle(Object? raw) {
    if (raw is! Map) {
      return const SubtitleStyle();
    }
    final style = SubtitleStyle.fromJson(raw.cast<String, dynamic>());
    return style.isLegacyDefault ? const SubtitleStyle() : style;
  }
}

enum AppThemeMode { system, light, dark }

enum FileViewMode { list, grid }

enum FileSortField { name, size, modified, type }

/// 文件列表分页方式，语义与 OpenList/alist 网页端一致。
///
/// - [loadMore]：滚动到底自动加载下一页（无限流）。
/// - [pagination]：底部翻页条，一次只显示一页。
/// - [all]：进入目录即顺序拉取全部，边拉边显示。
///
/// 名字保留英文以免和界面文案耦合；展示文案见设置页。
enum FilePaginationType { loadMore, pagination, all }

/// 每页数量可选值；设置页与偏好解析共用同一份白名单。
const List<int> kPageSizeOptions = [10, 20, 30, 50, 100, 200, 500];

/// 把每页数量收敛到 [kPageSizeOptions]：旧数据或手改值不能产生 0/超大页。
/// 设置页与偏好解析共用这一个入口，避免两处规则漂移。
int normalizePageSize(Object? raw) {
  final value = raw is num
      ? raw.toInt()
      : int.tryParse('${raw ?? ''}') ?? 30;
  var best = kPageSizeOptions.first;
  for (final size in kPageSizeOptions) {
    if ((size - value).abs() < (best - value).abs()) {
      best = size;
    }
  }
  return best;
}

int _clampedInt(Object? raw, int fallback, int min, int max) {
  final value = raw is num
      ? raw.toInt()
      : int.tryParse('${raw ?? ''}') ?? fallback;
  return value < min ? min : (value > max ? max : value);
}

T _enumByName<T extends Enum>(List<T> values, Object? name, T fallback) {
  if (name is! String) {
    return fallback;
  }
  for (final value in values) {
    if (value.name == name) {
      return value;
    }
  }
  return fallback;
}

/// 一个书签条目：用户主动收藏的文件夹。
///
/// [path] 是绝对路径（唯一键），[name] 只用于列表展示（目录名），
/// [at] 是收藏时间戳（毫秒），只用于「最近收藏的在前」排序。
class BookmarkEntry {
  const BookmarkEntry({
    required this.path,
    required this.name,
    required this.at,
  });

  final String path;
  final String name;
  final int at;

  Map<String, dynamic> toJson() => {'path': path, 'name': name, 'at': at};

  factory BookmarkEntry.fromJson(Map<String, dynamic> json) => BookmarkEntry(
    path: json['path'] as String? ?? '',
    name: json['name'] as String? ?? '',
    at: (json['at'] as num?)?.toInt() ?? 0,
  );
}

/// 一条「最近访问」记录：打开的目录或文件。
///
/// 只用于文件页顶部那条「最近」快捷条——和书签不同，它是**自动**记录的，
/// 所以单独一套数据结构（带 isDir/size/type，方便点文件时直接重建预览）。
class RecentEntry {
  const RecentEntry({
    required this.path,
    required this.name,
    required this.isDir,
    required this.at,
    this.size = 0,
    this.type = 0,
  });

  final String path;
  final String name;
  final bool isDir;
  final int at;
  final int size;
  final int type;

  Map<String, dynamic> toJson() => {
    'path': path,
    'name': name,
    'isDir': isDir,
    'at': at,
    'size': size,
    'type': type,
  };

  factory RecentEntry.fromJson(Map<String, dynamic> json) => RecentEntry(
    path: json['path'] as String? ?? '',
    name: json['name'] as String? ?? '',
    isDir: json['isDir'] as bool? ?? false,
    at: (json['at'] as num?)?.toInt() ?? 0,
    size: (json['size'] as num?)?.toInt() ?? 0,
    type: (json['type'] as num?)?.toInt() ?? 0,
  );
}

/// 一条「离线可用」记录：被固定到本机、可离线访问的文件。
class OfflineEntry {
  const OfflineEntry({
    required this.path,
    required this.name,
    required this.isDir,
    required this.size,
    required this.type,
    required this.localPath,
    required this.status,
    required this.at,
  });

  final String path;
  final String name;
  final bool isDir;
  final int size;
  final int type;

  /// 下载完成后的本地绝对路径；未完成时为空。
  final String localPath;

  /// pending / ready / failed。
  final String status;
  final int at;

  bool get isReady => status == 'ready' && localPath.isNotEmpty;

  Map<String, dynamic> toJson() => {
    'path': path,
    'name': name,
    'isDir': isDir,
    'size': size,
    'type': type,
    'localPath': localPath,
    'status': status,
    'at': at,
  };

  factory OfflineEntry.fromJson(Map<String, dynamic> json) => OfflineEntry(
    path: json['path'] as String? ?? '',
    name: json['name'] as String? ?? '',
    isDir: json['isDir'] as bool? ?? false,
    size: (json['size'] as num?)?.toInt() ?? 0,
    type: (json['type'] as num?)?.toInt() ?? 0,
    localPath: json['localPath'] as String? ?? '',
    status: json['status'] as String? ?? 'pending',
    at: (json['at'] as num?)?.toInt() ?? 0,
  );

  OfflineEntry copyWith({
    String? localPath,
    String? status,
  }) => OfflineEntry(
    path: path,
    name: name,
    isDir: isDir,
    size: size,
    type: type,
    localPath: localPath ?? this.localPath,
    status: status ?? this.status,
    at: at,
  );
}

/// 本地持久化。所有数据都在 `SharedPreferences` 里，键名带 `openlist.` 前缀。
class PreferencesStore {
  PreferencesStore(this._prefs);

  final SharedPreferences _prefs;

  static const _accountsKey = 'openlist.accounts';
  static const _activeAccountKey = 'openlist.active_account';
  static const _preferencesKey = 'openlist.preferences';
  static const _resumeKey = 'openlist.resume_positions';
  static const _subtitlePickKey = 'openlist.subtitle_picks';
  static const _bookmarksPrefix = 'openlist.bookmarks.';
  static const _legacyQuickAccessPrefix = 'openlist.quick_access.';
  static const _recentPrefix = 'openlist.recent_items.';
  static const _searchHistoryKey = 'openlist.search_history';
  static const _offlinePrefix = 'openlist.offline.';

  static Future<PreferencesStore> load() async =>
      PreferencesStore(await SharedPreferences.getInstance());

  // --- 账户 ---------------------------------------------------------------

  List<ServerAccount> readAccounts() {
    final raw = _prefs.getString(_accountsKey);
    if (raw == null || raw.isEmpty) {
      return const [];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const [];
      }
      final accounts = decoded
          .whereType<Map>()
          .map((e) => ServerAccount.fromJson(e.cast<String, dynamic>()))
          .where((a) => a.baseUrl.isNotEmpty && a.token.isNotEmpty)
          .toList();
      accounts.sort((a, b) => b.lastUsedAt.compareTo(a.lastUsedAt));
      return accounts;
    } on FormatException {
      return const [];
    }
  }

  Future<void> writeAccounts(List<ServerAccount> accounts) async {
    final raw = jsonEncode([for (final a in accounts) a.toJson()]);
    await _prefs.setString(_accountsKey, raw);
  }

  String? readActiveAccountId() => _prefs.getString(_activeAccountKey);

  Future<void> writeActiveAccountId(String? id) async {
    if (id == null) {
      await _prefs.remove(_activeAccountKey);
    } else {
      await _prefs.setString(_activeAccountKey, id);
    }
  }

  // --- 外观与行为 ---------------------------------------------------------

  AppPreferences readPreferences() {
    final raw = _prefs.getString(_preferencesKey);
    if (raw == null || raw.isEmpty) {
      return const AppPreferences();
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return const AppPreferences();
      }
      return AppPreferences.fromJson(decoded.cast<String, dynamic>());
    } on FormatException {
      return const AppPreferences();
    }
  }

  Future<void> writePreferences(AppPreferences preferences) async {
    await _prefs.setString(_preferencesKey, jsonEncode(preferences.toJson()));
  }

  // --- 书签（按站点分桶）-------------------------------------------------
  //
  // 不同站点的目录树不一样，键名用站点 id（baseUrl）分开存。
  // 旧版「快捷访问」把书签和最近访问存在同一个 map 里，这里只迁移书签，
  // 最近访问（visits）不再保留。

  List<BookmarkEntry> readBookmarks(String accountId) {
    final raw = _prefs.getString('$_bookmarksPrefix$accountId');
    if (raw != null && raw.isNotEmpty) {
      return _parseBookmarkJson(raw);
    }
    // 迁移旧数据：openlist.quick_access.<id> 里的 bookmarks 字段
    final legacy = _prefs.getString('$_legacyQuickAccessPrefix$accountId');
    if (legacy == null || legacy.isEmpty) {
      return const [];
    }
    try {
      final decoded = jsonDecode(legacy);
      if (decoded is! Map) {
        return const [];
      }
      return _parseBookmarkList(decoded['bookmarks']);
    } on FormatException {
      return const [];
    }
  }

  Future<void> writeBookmarks(
    String accountId,
    List<BookmarkEntry> bookmarks,
  ) async {
    await _prefs.setString(
      '$_bookmarksPrefix$accountId',
      jsonEncode([for (final entry in bookmarks) entry.toJson()]),
    );
  }

  // --- 最近访问（按站点分桶）---------------------------------------------
  //
  // 和书签不同：最近访问是自动记录的，切换站点时各看各的，不会串。

  List<RecentEntry> readRecent(String accountId) {
    final raw = _prefs.getString('$_recentPrefix$accountId');
    if (raw == null || raw.isEmpty) {
      return const [];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const [];
      }
      return [
        for (final item in decoded)
          if (item is Map) RecentEntry.fromJson(item.cast<String, dynamic>()),
      ].where((entry) => entry.path.isNotEmpty).toList();
    } on FormatException {
      return const [];
    }
  }

  Future<void> writeRecent(String accountId, List<RecentEntry> items) async {
    await _prefs.setString(
      '$_recentPrefix$accountId',
      jsonEncode([for (final entry in items) entry.toJson()]),
    );
  }

  // --- 搜索历史（全局，不按站点分）---------------------------------------

  List<String> readSearchHistory() {
    final raw = _prefs.getString(_searchHistoryKey);
    if (raw == null || raw.isEmpty) {
      return const [];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const [];
      }
      return decoded
          .whereType<String>()
          .where((s) => s.trim().isNotEmpty)
          .toList();
    } on FormatException {
      return const [];
    }
  }

  Future<void> writeSearchHistory(List<String> items) async {
    await _prefs.setString(_searchHistoryKey, jsonEncode(items));
  }

  // --- 离线可用（按站点分桶）---------------------------------------------

  List<OfflineEntry> readOffline(String accountId) {
    final raw = _prefs.getString('$_offlinePrefix$accountId');
    if (raw == null || raw.isEmpty) {
      return const [];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const [];
      }
      return [
        for (final item in decoded)
          if (item is Map) OfflineEntry.fromJson(item.cast<String, dynamic>()),
      ].where((entry) => entry.path.isNotEmpty).toList();
    } on FormatException {
      return const [];
    }
  }

  Future<void> writeOffline(
    String accountId,
    List<OfflineEntry> items,
  ) async {
    await _prefs.setString(
      '$_offlinePrefix$accountId',
      jsonEncode([for (final entry in items) entry.toJson()]),
    );
  }

  List<BookmarkEntry> _parseBookmarkJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const [];
      }
      return _parseBookmarkList(decoded);
    } on FormatException {
      return const [];
    }
  }

  List<BookmarkEntry> _parseBookmarkList(Object? raw) {
    if (raw is! List) {
      return const [];
    }
    return [
      for (final item in raw)
        if (item is Map)
          BookmarkEntry.fromJson(item.cast<String, dynamic>())
        else
          null,
    ].whereType<BookmarkEntry>().where((entry) => entry.path.isNotEmpty).toList();
  }

  // --- 本地续播 / 字幕记忆 -------------------------------------------------
  //
  // 续播不再只依赖服务端 media/progress：从「文件」页直接打开的片子没有
  // itemId（不是媒体库条目），以前直接不记进度、每次从头。这里统一在本地
  // 按「路径#集号」记一份，任何入口都能续播；有 itemId 时再叠加服务端进度。

  String _resumeEntryKey(String path, int episodeIndex) => '$path#$episodeIndex';

  Map<String, dynamic> _readJsonMap(String key) {
    final raw = _prefs.getString(key);
    if (raw == null || raw.isEmpty) {
      return <String, dynamic>{};
    }
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map
          ? decoded.cast<String, dynamic>()
          : <String, dynamic>{};
    } on FormatException {
      return <String, dynamic>{};
    }
  }

  Future<void> _writeJsonMap(String key, Map<String, dynamic> map) =>
      _prefs.setString(key, jsonEncode(map));

  /// 读取本地续播位置（秒）；没有 / 已看完 / 快到头则返回 null。
  double? readResumePosition(String path, int episodeIndex) {
    final entry = _readJsonMap(_resumeKey)[_resumeEntryKey(path, episodeIndex)];
    if (entry is! Map) {
      return null;
    }
    final position = (entry['position'] as num?)?.toDouble() ?? 0;
    final duration = (entry['duration'] as num?)?.toDouble() ?? 0;
    if (entry['played'] == true || position <= 1) {
      return null;
    }
    // 看到 95% 以上视为看完，不再「续播」到片尾
    if (duration > 0 && position / duration >= 0.95) {
      return null;
    }
    return position;
  }

  Future<void> writeResumePosition(
    String path,
    int episodeIndex, {
    required double position,
    required double duration,
    required bool played,
  }) async {
    final map = _readJsonMap(_resumeKey);
    final key = _resumeEntryKey(path, episodeIndex);
    final finished = played || (duration > 0 && position / duration >= 0.95);
    if (position <= 1 || finished) {
      map.remove(key);
    } else {
      map[key] = {
        'position': position,
        'duration': duration,
        'played': false,
        'at': DateTime.now().millisecondsSinceEpoch,
      };
    }
    await _writeJsonMap(_resumeKey, map);
  }

  Future<void> clearResumePosition(String path, int episodeIndex) async {
    final map = _readJsonMap(_resumeKey);
    if (map.remove(_resumeEntryKey(path, episodeIndex)) != null) {
      await _writeJsonMap(_resumeKey, map);
    }
  }

  /// 记住某条视频选过的字幕来源，下次进入自动重载。
  Map<String, String>? readSubtitlePick(String path, int episodeIndex) {
    final entry = _readJsonMap(_subtitlePickKey)[_resumeEntryKey(
      path,
      episodeIndex,
    )];
    if (entry is! Map) {
      return null;
    }
    final type = '${entry['type'] ?? ''}';
    final pickPath = '${entry['path'] ?? ''}';
    if (type.isEmpty || pickPath.isEmpty) {
      return null;
    }
    return {'type': type, 'path': pickPath};
  }

  Future<void> writeSubtitlePick(
    String path,
    int episodeIndex, {
    required String type,
    required String pickPath,
  }) async {
    final map = _readJsonMap(_subtitlePickKey);
    map[_resumeEntryKey(path, episodeIndex)] = {
      'type': type,
      'path': pickPath,
    };
    await _writeJsonMap(_subtitlePickKey, map);
  }

  Future<void> clearSubtitlePick(String path, int episodeIndex) async {
    final map = _readJsonMap(_subtitlePickKey);
    if (map.remove(_resumeEntryKey(path, episodeIndex)) != null) {
      await _writeJsonMap(_subtitlePickKey, map);
    }
  }

  /// 清掉旧版本遗留的「最近访问」记录。
  ///
  /// 页签已经下线，这些 key 继续留在盘上只是垃圾数据。
  /// 幂等，启动时调一次即可，失败也不影响主流程。
  Future<void> purgeLegacyRecentPaths(Iterable<String> accountIds) async {
    for (final id in accountIds) {
      try {
        await _prefs.remove('openlist.recent_paths.$id');
      } on Object {
        // 清理失败无需处理，下次启动还会再试
      }
    }
  }
}
