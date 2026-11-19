import 'dart:convert';

import 'alist_client.dart';

/// 媒体库 API：`/api/fs/media/*`。
///
/// 这些接口在服务端是「登录态 + 访客都能访问」的，但访客只看到自己的
/// base_path 范围。站点没开启媒体库时，`/api/public/media_status`
/// 会返回 `enabled: false`，界面据此隐藏整个入口。
extension MediaApi on AlistClient {
  /// 媒体库是否开启、支持哪些类型。
  Future<MediaStatus> mediaStatus() async {
    final data = await request('GET', '/api/public/media_status');
    return MediaStatus.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
    );
  }

  /// 媒体列表。
  ///
  /// [mediaType] 取 `video` / `music` / `image` / `book`。
  /// 注意这里是 **GET + query**，不是 POST —— 和 `/api/fs/list` 不一样。
  Future<PagedResult<MediaItem>> listMedia({
    String mediaType = 'video',
    int page = 1,
    int pageSize = 40,
    String orderBy = 'name',
    String orderDir = 'asc',
    String? folderPath,
    String? keyword,
  }) async {
    final data = await request(
      'GET',
      '/api/fs/media/list',
      query: {
        'media_type': mediaType,
        'page': page,
        'page_size': pageSize,
        'order_by': orderBy,
        'order_dir': orderDir,
        if (folderPath != null && folderPath.isNotEmpty)
          'folder_path': folderPath,
        if (keyword != null && keyword.isNotEmpty) 'keyword': keyword,
      },
    );
    return PagedResult.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
      MediaItem.fromJson,
    );
  }

  /// 单条媒体详情：`GET /api/fs/media/item/{id}`。
  Future<MediaItem> getMediaItem(int id) async {
    final data = await request('GET', '/api/fs/media/item/$id');
    return MediaItem.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
    );
  }

  /// 直接按路径取可播放地址（选集、外挂字幕等场景）。
  ///
  /// 返回的 `url` 是带签名的直链，`proxied` 是走站点代理的版本 ——
  /// 前者适合喂给系统播放器，后者在直链被墙或需要 Range 时更稳。
  Future<MediaStreamInfo> mediaStreamUrl({required String path}) async {
    final data = await request(
      'GET',
      '/api/fs/media/stream_url',
      query: {'path': path},
    );
    final map = data is Map
        ? data.cast<String, dynamic>()
        : <String, dynamic>{};
    return MediaStreamInfo(
      url: resolveUrl('${map['url'] ?? ''}'),
      proxied: resolveUrl('${map['proxied'] ?? ''}'),
      path: '${map['path'] ?? path}',
      name: '${map['name'] ?? ''}',
    );
  }

  // ---------------------------------------------------------------------------
  // 专辑 / 艺术家聚合（音乐专用）
  // ---------------------------------------------------------------------------

  /// 专辑列表：`GET /api/fs/media/albums`。
  Future<PagedResult<MediaAlbum>> listAlbums({
    int page = 1,
    int pageSize = 40,
    String? keyword,
    String? albumArtist,
  }) async {
    final data = await request(
      'GET',
      '/api/fs/media/albums',
      query: {
        'page': page,
        'page_size': pageSize,
        if (keyword != null && keyword.isNotEmpty) 'keyword': keyword,
        if (albumArtist != null && albumArtist.isNotEmpty)
          'album_artist': albumArtist,
      },
    );
    return PagedResult.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
      MediaAlbum.fromJson,
    );
  }

  /// 艺术家列表：`GET /api/fs/media/artists`。
  Future<PagedResult<MediaArtist>> listArtists({
    int page = 1,
    int pageSize = 40,
    String? keyword,
  }) async {
    final data = await request(
      'GET',
      '/api/fs/media/artists',
      query: {
        'page': page,
        'page_size': pageSize,
        if (keyword != null && keyword.isNotEmpty) 'keyword': keyword,
      },
    );
    return PagedResult.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
      MediaArtist.fromJson,
    );
  }

  /// 某张专辑的全部曲目：`GET /api/fs/media/album`。
  ///
  /// 返回的是**数组**（不是分页对象），且 `album_name` / `album_artist`
  /// 不能同时为空，否则服务端 400。
  Future<List<MediaItem>> albumTracks({
    String albumName = '',
    String albumArtist = '',
  }) async {
    final data = await request(
      'GET',
      '/api/fs/media/album',
      query: {'album_name': albumName, 'album_artist': albumArtist},
    );
    return data is List
        ? [
            for (final item in data.whereType<Map<dynamic, dynamic>>())
              MediaItem.fromJson(item.cast<String, dynamic>()),
          ]
        : const <MediaItem>[];
  }

  // ---------------------------------------------------------------------------
  // 媒体应用密钥 /api/me/appkey
  // ---------------------------------------------------------------------------
  //
  // 这是给**第三方播放器**用的：Infuse、Symfonium、MoviePilot 这类客户端
  // 走 Emby / Subsonic 协议连 OpenList 时，用这里的 key 代替账号密码。
  // 明文只在创建那一刻返回一次，之后只能看到前缀。

  Future<List<MediaAppKey>> listMediaAppKeys() async {
    final data = await request('GET', '/api/me/appkey/list');
    return data is List
        ? [
            for (final item in data.whereType<Map<dynamic, dynamic>>())
              MediaAppKey.fromJson(item.cast<String, dynamic>()),
          ]
        : const <MediaAppKey>[];
  }

  /// 创建应用密钥。返回的 [MediaAppKey.plainKey] 只此一次可见。
  Future<MediaAppKey> createMediaAppKey({required String name}) async {
    final data = await request(
      'POST',
      '/api/me/appkey/create',
      body: {'name': name},
    );
    return MediaAppKey.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
    );
  }

  Future<void> deleteMediaAppKey(int id) async {
    await request('POST', '/api/me/appkey/delete', query: {'id': id});
  }

  // ---------------------------------------------------------------------------
  // 播放进度 / 收藏（与 Emby、Subsonic 共用同一份用户数据）
  // ---------------------------------------------------------------------------

  /// 读取播放进度。未登录或没看过时返回 null。
  Future<MediaUserData?> mediaProgress({
    required int itemId,
    int episodeIndex = 0,
  }) async {
    final data = await request(
      'GET',
      '/api/fs/media/progress',
      query: {'item_id': itemId, 'episode_index': episodeIndex},
    );
    return data is Map
        ? MediaUserData.fromJson(data.cast<String, dynamic>())
        : null;
  }

  /// 保存播放进度。
  ///
  /// [position] / [duration] 单位是**秒**（服务端内部转 ticks）。
  /// [played] 置 true 表示看完，会从「继续观看」里移除。
  Future<MediaUserData?> saveMediaProgress({
    required int itemId,
    required double position,
    required double duration,
    int episodeIndex = 0,
    bool played = false,
  }) async {
    final data = await request(
      'POST',
      '/api/fs/media/progress',
      body: {
        'item_id': itemId,
        'episode_index': episodeIndex,
        'position': position,
        'duration': duration,
        'played': played,
      },
    );
    return data is Map
        ? MediaUserData.fromJson(data.cast<String, dynamic>())
        : null;
  }

  /// 设置/取消收藏。
  Future<void> setMediaFavorite({
    required int itemId,
    required bool favorite,
    int episodeIndex = 0,
  }) async {
    await request(
      'POST',
      '/api/fs/media/favorite',
      body: {
        'item_id': itemId,
        'episode_index': episodeIndex,
        'favorite': favorite,
      },
    );
  }

  Future<PagedResult<MediaItem>> listMediaFavorites({
    String? mediaType,
    int page = 1,
    int pageSize = 20,
  }) async {
    final data = await request(
      'GET',
      '/api/fs/media/favorites',
      query: {
        if (mediaType != null && mediaType.isNotEmpty) 'media_type': mediaType,
        'page': page,
        'page_size': pageSize,
      },
    );
    return PagedResult.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
      MediaItem.fromJson,
    );
  }

  /// 继续观看：按上次播放位置倒序。
  Future<List<MediaItem>> listMediaResume({
    String? mediaType,
    int limit = 20,
  }) async {
    final data = await request(
      'GET',
      '/api/fs/media/resume',
      query: {
        if (mediaType != null && mediaType.isNotEmpty) 'media_type': mediaType,
        'limit': limit,
      },
    );
    return data is List
        ? [
            for (final item in data.whereType<Map<dynamic, dynamic>>())
              MediaItem.fromJson(item.cast<String, dynamic>()),
          ]
        : const <MediaItem>[];
  }

  /// 批量取用户数据（列表页一次问完，避免每项一个请求）。
  Future<Map<int, MediaUserData>> mediaUserDataBatch(List<int> ids) async {
    if (ids.isEmpty) {
      return const {};
    }
    final data = await request(
      'GET',
      '/api/fs/media/userdata',
      query: {'ids': ids.join(',')},
    );
    final result = <int, MediaUserData>{};
    if (data is List) {
      for (final item in data.whereType<Map<dynamic, dynamic>>()) {
        final row = MediaUserData.fromJson(item.cast<String, dynamic>());
        result[row.itemId] = row;
      }
    }
    return result;
  }
}

/// `/api/public/media_status` 的返回。
class MediaStatus {
  const MediaStatus({
    required this.enabled,
    required this.types,
    required this.version,
  });

  factory MediaStatus.fromJson(Map<String, dynamic> json) {
    final rawTypes = json['types'];
    return MediaStatus(
      enabled: json['enabled'] as bool? ?? false,
      types: rawTypes is List
          ? [for (final item in rawTypes) '$item']
          : const <String>[],
      version: '${json['version'] ?? ''}',
    );
  }

  final bool enabled;

  /// 服务端开启的媒体类型：`video` / `music` / `image` / `book`。
  final List<String> types;
  final String version;

  static const disabled = MediaStatus(
    enabled: false,
    types: <String>[],
    version: '',
  );

  bool supports(String type) => enabled && types.contains(type);
}

/// 专辑聚合：`db.AlbumInfo`。
class MediaAlbum {
  const MediaAlbum({
    required this.albumName,
    required this.albumArtist,
    required this.cover,
    required this.releaseDate,
    required this.trackCount,
  });

  factory MediaAlbum.fromJson(Map<String, dynamic> json) => MediaAlbum(
    albumName: '${json['album_name'] ?? ''}',
    albumArtist: '${json['album_artist'] ?? ''}',
    cover: '${json['cover'] ?? ''}',
    releaseDate: '${json['release_date'] ?? ''}',
    trackCount: (json['track_count'] as num?)?.toInt() ?? 0,
  );

  final String albumName;
  final String albumArtist;
  final String cover;
  final String releaseDate;
  final int trackCount;

  String get title => albumName.isEmpty ? '未知专辑' : albumName;

  String get subtitle => [
    if (albumArtist.isNotEmpty) albumArtist,
    if (releaseDate.isNotEmpty) releaseDate,
    '$trackCount 首',
  ].join(' · ');
}

/// 艺术家聚合：`db.ArtistInfo`。
class MediaArtist {
  const MediaArtist({
    required this.artist,
    required this.albumCount,
    required this.trackCount,
    required this.cover,
  });

  factory MediaArtist.fromJson(Map<String, dynamic> json) => MediaArtist(
    artist: '${json['artist'] ?? ''}',
    albumCount: (json['album_count'] as num?)?.toInt() ?? 0,
    trackCount: (json['track_count'] as num?)?.toInt() ?? 0,
    cover: '${json['cover'] ?? ''}',
  );

  final String artist;
  final int albumCount;
  final int trackCount;
  final String cover;

  String get title => artist.isEmpty ? '未知艺术家' : artist;

  String get subtitle => '$albumCount 张专辑 · $trackCount 首';
}

/// 媒体应用密钥：`model.MediaAppKey`。
///
/// 给 Infuse / Symfonium / MoviePilot 这类走 Emby / Subsonic 协议的
/// 第三方客户端用，避免把账号密码填进去。
class MediaAppKey {
  const MediaAppKey({
    required this.id,
    required this.name,
    required this.prefix,
    required this.plainKey,
    required this.lastUsedAt,
  });

  factory MediaAppKey.fromJson(Map<String, dynamic> json) => MediaAppKey(
    id: (json['id'] as num?)?.toInt() ?? 0,
    name: '${json['name'] ?? ''}',
    prefix: '${json['prefix'] ?? ''}',
    // 只有 create 的响应里有 key 字段，list 里没有
    plainKey: '${json['key'] ?? ''}',
    lastUsedAt: DateTime.tryParse('${json['last_used_at'] ?? ''}'),
  );

  final int id;
  final String name;

  /// 明文前缀，用于在列表里认出是哪一把。
  final String prefix;

  /// 明文密钥，仅在创建响应里出现，之后为空。
  final String plainKey;
  final DateTime? lastUsedAt;

  bool get isFresh => plainKey.isNotEmpty;

  String get label => name.isEmpty ? prefix : name;

  String get lastUsedLabel {
    final at = lastUsedAt;
    if (at == null) {
      return '从未使用';
    }
    final diff = DateTime.now().difference(at);
    if (diff.inMinutes < 60) {
      return '${diff.inMinutes} 分钟前用过';
    }
    if (diff.inDays < 1) {
      return '${diff.inHours} 小时前用过';
    }
    return '${diff.inDays} 天前用过';
  }
}

/// 可播放地址。
class MediaStreamInfo {
  const MediaStreamInfo({
    required this.url,
    required this.proxied,
    required this.path,
    required this.name,
  });

  /// 签名直链。
  final String url;

  /// 走站点代理的地址（支持 Range，鉴权随 cookie/token 走）。
  final String proxied;
  final String path;
  final String name;

  /// 优先直链，拿不到再退回代理。
  String get bestUrl => url.isNotEmpty ? url : proxied;
}

/// `model.MediaItem`（这里只取 App 用得到的字段）。
class MediaItem {
  const MediaItem({
    required this.id,
    required this.mediaType,
    required this.fileName,
    required this.fileSize,
    required this.mimeType,
    required this.scrapedName,
    required this.description,
    required this.cover,
    required this.releaseDate,
    required this.rating,
    required this.genre,
    required this.authors,
    required this.plot,
    required this.albumName,
    required this.albumArtist,
    required this.trackNumber,
    required this.duration,
    required this.videoType,
    required this.season,
    required this.episode,
    required this.isFolder,
    required this.folderPath,
    required this.episodes,
    this.createdAt,
    this.updatedAt,
    this.scrapedAt,
    this.reviews = '',
    this.externalId = '',
    this.publisher = '',
    this.isbn = '',
    this.lyrics = '',
    this.scanPathId = 0,
  });

  factory MediaItem.fromJson(Map<String, dynamic> json) {
    final rawEpisodes = json['episodes'];
    return MediaItem(
      id: (json['id'] as num?)?.toInt() ?? 0,
      mediaType: '${json['media_type'] ?? ''}',
      fileName: '${json['file_name'] ?? ''}',
      fileSize: (json['file_size'] as num?)?.toInt() ?? 0,
      mimeType: '${json['mime_type'] ?? ''}',
      scrapedName: '${json['scraped_name'] ?? ''}',
      description: '${json['description'] ?? ''}',
      cover: '${json['cover'] ?? ''}',
      releaseDate: '${json['release_date'] ?? ''}',
      rating: (json['rating'] as num?)?.toDouble() ?? 0,
      genre: '${json['genre'] ?? ''}',
      authors: '${json['authors'] ?? ''}',
      plot: '${json['plot'] ?? ''}',
      albumName: '${json['album_name'] ?? ''}',
      albumArtist: '${json['album_artist'] ?? ''}',
      trackNumber: (json['track_number'] as num?)?.toInt() ?? 0,
      duration: (json['duration'] as num?)?.toInt() ?? 0,
      videoType: '${json['video_type'] ?? ''}',
      season: (json['season'] as num?)?.toInt() ?? 0,
      episode: (json['episode'] as num?)?.toInt() ?? 0,
      isFolder: json['is_folder'] as bool? ?? false,
      folderPath: '${json['folder_path'] ?? ''}',
      episodes: rawEpisodes is String && rawEpisodes.isNotEmpty
          ? MediaEpisode.parseList(rawEpisodes)
          : const <MediaEpisode>[],
      createdAt: DateTime.tryParse('${json['created_at'] ?? ''}'),
      updatedAt: DateTime.tryParse('${json['updated_at'] ?? ''}'),
      scrapedAt: DateTime.tryParse('${json['scraped_at'] ?? ''}'),
      reviews: '${json['reviews'] ?? ''}',
      externalId: '${json['external_id'] ?? ''}',
      publisher: '${json['publisher'] ?? ''}',
      isbn: '${json['isbn'] ?? ''}',
      lyrics: '${json['lyrics'] ?? ''}',
      scanPathId: (json['scan_path_id'] as num?)?.toInt() ?? 0,
    );
  }

  final int id;

  /// `video` / `music` / `image` / `book`
  final String mediaType;
  final String fileName;
  final int fileSize;
  final String mimeType;
  final String scrapedName;
  final String description;
  final String cover;
  final String releaseDate;
  final double rating;
  final String genre;
  final String authors;
  final String plot;
  final String albumName;
  final String albumArtist;
  final int trackNumber;
  final int duration;
  final String videoType;
  final int season;
  final int episode;
  final bool isFolder;
  final String folderPath;
  final List<MediaEpisode> episodes;

  /// 入库时间 / 最近更新时间 / 最近刮削时间。
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? scrapedAt;

  /// 用户评论 / 外部 ID / 出版方 / ISBN / 歌词，OpenList 元数据里可能为空。
  final String reviews;
  final String externalId;
  final String publisher;
  final String isbn;
  final String lyrics;
  final int scanPathId;

  /// 是否有可展示的剧情简介。
  bool get hasSynopsis =>
      plot.trim().isNotEmpty ||
      description.trim().isNotEmpty ||
      reviews.trim().isNotEmpty;

  /// 类型标签：优先用刮削的 `video_type`（电影 / 电视剧 / 节目）。
  String get typeLabel {
    if (videoType.trim().isNotEmpty) {
      return videoType.trim();
    }
    return switch (mediaType) {
      'video' => '视频',
      'music' => '音乐',
      'image' => '图片',
      'book' => '书籍',
      _ => mediaType.isEmpty ? '媒体' : mediaType,
    };
  }

  /// 展示用标题：刮削名优先，其次文件名去掉扩展名。
  String get title {
    if (scrapedName.trim().isNotEmpty) {
      return scrapedName.trim();
    }
    final dot = fileName.lastIndexOf('.');
    return dot > 0 ? fileName.substring(0, dot) : fileName;
  }

  String get subtitle {
    final parts = <String>[
      if (albumArtist.isNotEmpty) albumArtist,
      if (season > 0) '第 $season 季',
      if (episode > 0) '第 $episode 集',
      if (duration > 0) formatMediaDuration(duration),
      if (releaseDate.isNotEmpty) releaseDate,
    ];
    return parts.join(' · ');
  }

  bool get hasEpisodes => episodes.isNotEmpty;

  /// 播放所需的虚拟路径：文件夹型媒体用 folder_path，否则拼出来。
  String get playPath {
    if (isFolder && folderPath.isNotEmpty) {
      return folderPath;
    }
    return folderPath.isEmpty ? fileName : '$folderPath/$fileName';
  }
}

/// 文件夹型媒体的一集：`model.EpisodeInfo`。
class MediaEpisode {
  const MediaEpisode({
    required this.fileName,
    required this.index,
    required this.title,
    required this.season,
  });

  final String fileName;
  final int index;
  final String title;
  final int season;

  /// 服务端把 `episodes` 存成 JSON **字符串**（不是数组），
  /// 所以要二次解析 —— 直接当数组读会永远拿到空列表。
  static List<MediaEpisode> parseList(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const [];
      }
      return [
        for (final item in decoded.whereType<Map<dynamic, dynamic>>())
          MediaEpisode(
            fileName: '${item['file_name'] ?? ''}',
            index: (item['index'] as num?)?.toInt() ?? 0,
            title: '${item['title'] ?? ''}',
            season: (item['season'] as num?)?.toInt() ?? 0,
          ),
      ];
    } on Object {
      return const [];
    }
  }

  String get label => title.isNotEmpty ? title : fileName;
}

/// `model.MediaUserData`。
class MediaUserData {
  const MediaUserData({
    required this.itemId,
    required this.episodeIndex,
    required this.positionSec,
    required this.durationSec,
    required this.played,
    required this.favorite,
  });

  factory MediaUserData.fromJson(Map<String, dynamic> json) => MediaUserData(
    itemId: (json['item_id'] as num?)?.toInt() ?? 0,
    episodeIndex: (json['episode_index'] as num?)?.toInt() ?? 0,
    positionSec: (json['position'] as num?)?.toDouble() ?? 0,
    durationSec: (json['duration'] as num?)?.toDouble() ?? 0,
    played: json['played'] as bool? ?? false,
    favorite: json['favorite'] as bool? ?? false,
  );

  final int itemId;
  final int episodeIndex;
  final double positionSec;
  final double durationSec;
  final bool played;
  final bool favorite;

  /// 0~1 的观看进度。
  double get ratio =>
      durationSec <= 0 ? 0 : (positionSec / durationSec).clamp(0.0, 1.0);

  bool get hasProgress => positionSec > 0 && !played;

  /// 「再看 12:34」这类文案。
  String get resumeLabel {
    if (!hasProgress) {
      return '';
    }
    final remain = (durationSec - positionSec).clamp(0, double.infinity);
    return '剩余 ${formatMediaDuration(remain.round())}';
  }
}

/// `mm:ss` / `h:mm:ss`。
String formatMediaDuration(int seconds) {
  if (seconds <= 0) {
    return '00:00';
  }
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final s = seconds % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}
