import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/alist_client.dart';
import '../api/media_api.dart';
import '../icons/app_glyphs.dart';
import '../providers/app_providers.dart';
import '../widgets/app_feedback.dart';
import '../widgets/file_visuals.dart';
import '../widgets/motion.dart';
import '../widgets/refresh_action.dart';
import 'image_viewer_page.dart';
import 'player_page.dart';

/// 媒体库首页：视频 / 音乐 / 图片 / 书籍。
///
/// 站点没开启媒体库时这里会显示一句提示 —— `/api/public/media_status`
/// 返回 `enabled: false` 就说明管理员没配。
class MediaPage extends ConsumerStatefulWidget {
  const MediaPage({super.key});

  @override
  ConsumerState<MediaPage> createState() => _MediaPageState();
}

/// 媒体列表排序字段。服务端 `/api/fs/media/list` 认这三个值。
enum MediaSortField {
  name('name', '名称'),
  size('size', '大小'),
  modified('modified', '时间');

  const MediaSortField(this.value, this.label);

  final String value;
  final String label;
}

/// 音乐页的三种视图。
enum _MusicView { albums, tracks, artists }

class _MediaPageState extends ConsumerState<MediaPage> {
  static const _pageSize = 48;

  final _searchController = TextEditingController();
  final _scrollController = ScrollController();
  Timer? _searchDebounce;

  var _type = 'video';
  var _musicView = _MusicView.albums;
  var _sort = MediaSortField.name;
  var _ascending = true;
  var _favoritesOnly = false;
  var _searchOpen = false;
  var _keyword = '';

  List<MediaItem> _items = const [];
  List<MediaItem> _resume = const [];
  List<MediaAlbum> _albums = const [];
  List<MediaArtist> _artists = const [];
  Map<int, MediaUserData> _userData = const {};
  var _page = 1;
  var _total = 0;
  var _hasMore = false;
  var _fetching = false;
  var _loadingMore = false;

  var _loading = true;
  String? _error;
  MediaStatus _status = MediaStatus.disabled;

  /// 服务端视频缩略图缓存：key 是媒体虚拟路径，value 是可直接加载的 URL。
  ///
  /// 媒体库接口本身不返回 `thumb`，但 `/api/fs/list` 与 `/api/fs/get`
  /// 会返回带签名的缩略图地址。按目录批量取一次，比每个条目单独请求省得多。
  Map<String, String> _thumbs = const {};
  final Map<String, Map<String, String>> _folderThumbs = {};
  final Set<String> _loadingFolders = {};
  final Set<String> _loadingFiles = {};
  final Set<String> _thumbMisses = {};
  String? _basePath;

  bool get _isMusic => _type == 'music';
  bool get _supportsResume => _type == 'video' || _type == 'music';

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    unawaited(_load());
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 600) {
      unawaited(_loadMore());
    }
  }

  Future<void> _load() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      setState(() {
        _loading = false;
        _error = '尚未登录';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final status = await client.mediaStatus();
      if (!status.enabled) {
        if (mounted) {
          setState(() {
            _status = status;
            _loading = false;
          });
        }
        return;
      }
      final type = status.types.contains(_type)
          ? _type
          : (status.types.isEmpty ? 'video' : status.types.first);
      if (!mounted) {
        return;
      }
      setState(() {
        _status = status;
        _type = type;
        _albums = const [];
        _artists = const [];
      });
      await _fetch(reset: true);
      if (_isMusic) {
        await _loadMusicCollection();
      }
    } on AlistException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  Future<void> _fetch({required bool reset, bool quiet = false}) async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    if (_fetching) {
      if (!reset) {
        return;
      }
      // 搜索 / 切类型可能在上一轮请求还没回来时触发，等它结束再发新请求，
      // 避免 `_loading` 永远停在 true。
      for (var i = 0; i < 40 && _fetching; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (_fetching) {
        return;
      }
    }
    _fetching = true;
    if (!reset) {
      setState(() => _loadingMore = true);
    }
    final page = reset ? 1 : _page + 1;
    try {
      final PagedResult<MediaItem> result;
      if (_favoritesOnly) {
        result = await client.listMediaFavorites(
          mediaType: _type,
          page: page,
          pageSize: _pageSize,
        );
      } else {
        result = await client.listMedia(
          mediaType: _type,
          page: page,
          pageSize: _pageSize,
          orderBy: _sort.value,
          orderDir: _ascending ? 'asc' : 'desc',
          keyword: _keyword.isEmpty ? null : _keyword,
        );
      }
      final nextItems = reset ? result.content : [..._items, ...result.content];
      final resume = reset && _supportsResume && !_favoritesOnly
          ? await client.listMediaResume(mediaType: _type, limit: 20)
          : (reset ? const <MediaItem>[] : _resume);
      final ids = <int>{
        ...nextItems.take(200).map((item) => item.id),
        ...resume.map((item) => item.id),
      }.toList();
      final userData = ids.isEmpty
          ? const <int, MediaUserData>{}
          : await client.mediaUserDataBatch(ids);
      if (!mounted) {
        return;
      }
      setState(() {
        _items = nextItems;
        _resume = resume;
        _userData = userData;
        _page = page;
        _total = result.total;
        _hasMore = nextItems.length < result.total;
        _loadingMore = false;
        if (reset) {
          _loading = false;
          _error = null;
        }
      });
      unawaited(_resolveThumbs([...nextItems, ...resume]));
    } on AlistException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loadingMore = false;
        if (reset) {
          _loading = false;
          _error = error.message;
        } else {
          banner(error.message, level: BannerLevel.error);
        }
      });
    } finally {
      _fetching = false;
      if (quiet && mounted) {
        setState(() {});
      }
    }
  }

  Future<void> _loadMore() async {
    if (_fetching || !_hasMore || _loadingMore || _loading) {
      return;
    }
    await _fetch(reset: false);
  }

  Future<void> _loadMusicCollection() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    final needAlbums = _musicView == _MusicView.albums && _albums.isEmpty;
    final needArtists = _musicView == _MusicView.artists && _artists.isEmpty;
    if (!needAlbums && !needArtists) {
      return;
    }
    if (mounted) {
      setState(() => _loading = true);
    }
    try {
      if (needAlbums) {
        final albums = await client.listAlbums(pageSize: 100);
        if (mounted) {
          setState(() => _albums = albums.content);
        }
      } else if (needArtists) {
        final artists = await client.listArtists(pageSize: 100);
        if (mounted) {
          setState(() => _artists = artists.content);
        }
      }
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _switchType(String type) async {
    if (type == _type) {
      return;
    }
    setState(() {
      _type = type;
      _items = const [];
      _resume = const [];
      _albums = const [];
      _artists = const [];
      _userData = const {};
      _favoritesOnly = false;
      _page = 1;
      _hasMore = false;
      _loading = true;
      _error = null;
    });
    await _fetch(reset: true);
    if (_isMusic) {
      await _loadMusicCollection();
    }
  }

  Future<void> _setMusicView(_MusicView view) async {
    if (view == _musicView) {
      return;
    }
    setState(() => _musicView = view);
    await _loadMusicCollection();
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      final keyword = value.trim();
      if (keyword == _keyword) {
        return;
      }
      setState(() {
        _keyword = keyword;
        _loading = true;
      });
      unawaited(_fetch(reset: true));
    });
  }

  Future<void> _toggleFavorites() async {
    setState(() {
      _favoritesOnly = !_favoritesOnly;
      _items = const [];
      _resume = const [];
      _page = 1;
      _hasMore = false;
      _loading = true;
    });
    await _fetch(reset: true);
  }

  Future<void> _changeSort(MediaSortField field, {bool? ascending}) async {
    final nextAscending = ascending ?? (field == _sort ? !_ascending : true);
    if (field == _sort && nextAscending == _ascending) {
      return;
    }
    setState(() {
      _sort = field;
      _ascending = nextAscending;
      _loading = true;
    });
    await _fetch(reset: true);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '媒体库',
                    style: AppTextStyle.pageTitle
                        .of(context)
                        .copyWith(color: colorScheme.onSurface),
                  ),
                ),
                _CircleButton(
                  glyph: _searchOpen ? AppGlyphs.close : AppGlyphs.search,
                  active: _searchOpen,
                  onPressed: () {
                    setState(() => _searchOpen = !_searchOpen);
                    if (!_searchOpen && _keyword.isNotEmpty) {
                      _searchController.clear();
                      _keyword = '';
                      unawaited(_fetch(reset: true));
                    }
                  },
                ),
                const SizedBox(width: 4),
                _SortButton(
                  sort: _sort,
                  ascending: _ascending,
                  onSelected: (field, ascending) =>
                      unawaited(_changeSort(field, ascending: ascending)),
                ),
                const SizedBox(width: 4),
                _CircleButton(
                  glyph: _favoritesOnly
                      ? AppGlyphs.heartFilled
                      : AppGlyphs.heart,
                  active: _favoritesOnly,
                  onPressed: () => unawaited(_toggleFavorites()),
                ),
                const SizedBox(width: 2),
                RefreshAction(onRefresh: _load),
              ],
            ),
          ),
          if (_searchOpen)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: SearchField(
                controller: _searchController,
                hintText: '搜索媒体库',
                onChanged: _onSearchChanged,
              ),
            ),
          if (_status.enabled && _status.types.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: SegmentedControl<String>(
                segments: [
                  for (final type in _status.types)
                    (type, _mediaTypeLabel(type)),
                ],
                value: _type,
                onChanged: (value) => unawaited(_switchType(value)),
              ),
            ),
          if (_isMusic && !_favoritesOnly)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: SegmentedControl<_MusicView>(
                segments: const [
                  (_MusicView.albums, '专辑'),
                  (_MusicView.tracks, '全部曲目'),
                  (_MusicView.artists, '艺术家'),
                ],
                value: _musicView,
                onChanged: (value) => unawaited(_setMusicView(value)),
              ),
            ),
          if (_favoritesOnly)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Row(
                children: [
                  GlyphIcon(
                    AppGlyphs.heartFilled,
                    size: 14,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '我的收藏',
                    style: AppTextStyle.caption1
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                  const Spacer(),
                  if (_total > 0)
                    Text(
                      '共 $_total 项',
                      style: AppTextStyle.caption2
                          .of(context)
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                ],
              ),
            ),
          Expanded(
            child: SlideFadeSwitcher(index: _bodyKey, child: _buildBody()),
          ),
        ],
      ),
    );
  }

  int get _bodyKey => Object.hash(
    _loading,
    _error,
    _type,
    _musicView,
    _favoritesOnly,
    _items.isEmpty,
    _resume.isEmpty,
    _albums.length,
    _artists.length,
  );

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: ActivityIndicator.page());
    }
    final error = _error;
    if (error != null) {
      return _Centered(
        glyph: AppGlyphs.close,
        title: '加载失败',
        detail: error,
        onRetry: _load,
      );
    }
    if (!_status.enabled) {
      return const _Centered(
        glyph: AppGlyphs.video,
        title: '媒体库未开启',
        detail: '需要站点管理员在 OpenList 后台的「媒体库」里\n启用并完成一次扫描。',
      );
    }

    if (_isMusic && !_favoritesOnly) {
      if (_musicView == _MusicView.albums) {
        if (_albums.isEmpty) {
          return const _Centered(
            glyph: AppGlyphs.audio,
            title: '还没有专辑',
            detail: '音乐文件需要带专辑标签，扫描后才会聚合。',
          );
        }
        return _AlbumGrid(albums: _albums, onOpen: _openAlbum);
      }
      if (_musicView == _MusicView.artists) {
        if (_artists.isEmpty) {
          return const _Centered(
            glyph: AppGlyphs.person,
            title: '还没有艺术家',
            detail: '音乐文件需要带艺术家标签，扫描后才会聚合。',
          );
        }
        return _ArtistGrid(artists: _artists, onOpen: _openArtist);
      }
    }

    if (_items.isEmpty && _resume.isEmpty) {
      return _Centered(
        glyph: _favoritesOnly ? AppGlyphs.heart : AppGlyphs.video,
        title: _favoritesOnly
            ? '还没有收藏'
            : _keyword.isEmpty
            ? '这里还没有内容'
            : '没有匹配的媒体',
        detail: _favoritesOnly
            ? '在媒体详情页点一下爱心，就会出现在这里。'
            : _keyword.isEmpty
            ? '管理员需要先在后台配置扫描路径并执行一次扫描。'
            : '换个关键词试试。',
      );
    }

    return CustomScrollView(
      controller: _scrollController,
      slivers: [
        if (_resume.isNotEmpty && !_favoritesOnly)
          SliverToBoxAdapter(
            child: _ResumeSection(
              items: _resume,
              userData: _userData,
              coverOf: _coverOf,
              onOpen: _openItem,
            ),
          ),
        if (_items.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 150,
                mainAxisSpacing: 16,
                crossAxisSpacing: 12,
                childAspectRatio: 0.64,
              ),
              itemCount: _items.length,
              itemBuilder: (context, index) {
                final item = _items[index];
                return StaggeredFadeIn(
                  key: ValueKey('media-${item.id}-$_type-$_sort'),
                  index: index,
                  offset: 14,
                  child: _MediaTile(
                    item: item,
                    userData: _userData[item.id],
                    coverUrl: _coverOf(item),
                    onTap: () => _openItemAt(index),
                  ),
                );
              },
            ),
          ),
        SliverToBoxAdapter(
          child: _Footer(
            loading: _loadingMore,
            hasMore: _hasMore,
            total: _total,
          ),
        ),
      ],
    );
  }

  /// 把站点路径转换成当前账号可见的路径。
  ///
  /// 管理员 `base_path` 是 `/`，直接用绝对路径；访客 / 受限账号的
  /// `base_path` 可能是 `/主盘`，这时 `/api/fs/list` 需要去掉前缀。
  Future<String> _apiPath(String path) async {
    if (path.isEmpty) {
      return path;
    }
    var base = _basePath;
    if (base == null) {
      try {
        final me = await ref.read(alistClientProvider)?.currentUser();
        base = '${me?['base_path'] ?? '/'}';
      } on Object {
        base = '/';
      }
      _basePath = base;
    }
    if (base.isEmpty || base == '/') {
      return path;
    }
    final prefix = base.endsWith('/')
        ? base.substring(0, base.length - 1)
        : base;
    if (path == prefix) {
      return '/';
    }
    if (path.startsWith('$prefix/')) {
      return path.substring(prefix.length);
    }
    return path;
  }

  /// 媒体条目封面：优先刮削封面，其次服务端视频缩略图。
  String _coverOf(MediaItem item) {
    final scraped = item.cover.trim();
    if (scraped.isNotEmpty) {
      return ref.read(alistClientProvider)?.resolveUrl(scraped) ?? scraped;
    }
    return _thumbs[item.playPath] ?? '';
  }

  /// 批量补视频缩略图。
  ///
  /// 同一目录只请求一次 `/api/fs/list`，返回的 `thumb` 是带签名的 CDN
  /// 地址（139 云等存储会直接给视频首帧），比逐条 `/api/fs/get` 快很多；
  /// 目录里找不到时再按单文件兜底。
  Future<void> _resolveThumbs(Iterable<MediaItem> source) async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    final items = source
        .where((item) => item.cover.trim().isEmpty)
        .toList(growable: false);
    if (items.isEmpty) {
      return;
    }
    final folders = <String>{
      for (final item in items)
        if (item.folderPath.isNotEmpty) item.folderPath,
    };
    for (final folder in folders) {
      if (_folderThumbs.containsKey(folder) || !_loadingFolders.add(folder)) {
        continue;
      }
      try {
        final result = await client.list(
          path: await _apiPath(folder),
          perPage: 0,
        );
        _folderThumbs[folder] = {
          for (final file in result.content) file.name: file.thumb,
        };
      } on Object {
        _folderThumbs[folder] = const {};
      } finally {
        _loadingFolders.remove(folder);
      }
      _applyFolderThumbs(items);
    }

    for (final item in items) {
      if (item.isFolder ||
          _thumbs.containsKey(item.playPath) ||
          _thumbMisses.contains(item.playPath)) {
        continue;
      }
      final fromFolder = _folderThumbs[item.folderPath]?[item.fileName] ?? '';
      if (fromFolder.isNotEmpty || !_loadingFiles.add(item.playPath)) {
        continue;
      }
      try {
        final data = await client.get(path: await _apiPath(item.playPath));
        final thumb = '${data['thumb'] ?? ''}';
        if (thumb.isNotEmpty) {
          final url = client.thumbnailUrlOf(thumb) ?? thumb;
          _thumbs = {..._thumbs, item.playPath: url};
        } else {
          _thumbMisses.add(item.playPath);
        }
      } on Object {
        // 取不到缩略图就保持占位封面
      } finally {
        _loadingFiles.remove(item.playPath);
      }
      if (mounted) {
        setState(() {});
      }
    }
  }

  void _applyFolderThumbs(Iterable<MediaItem> items) {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    var changed = false;
    final next = <String, String>{..._thumbs};
    for (final item in items) {
      if (item.cover.trim().isNotEmpty) {
        continue;
      }
      final name = item.isFolder && item.episodes.isNotEmpty
          ? item.episodes.first.fileName
          : item.fileName;
      final thumb = _folderThumbs[item.folderPath]?[name] ?? '';
      if (thumb.isEmpty) {
        continue;
      }
      final url = client.thumbnailUrlOf(thumb) ?? thumb;
      if (next[item.playPath] != url) {
        next[item.playPath] = url;
        changed = true;
      }
    }
    if (changed && mounted) {
      setState(() => _thumbs = next);
    }
  }

  Future<void> _openAlbum(MediaAlbum album) async {
    await Navigator.of(
      context,
    ).push(pageRoute<void>((_) => AlbumPage(album: album), name: 'album'));
    if (mounted) {
      unawaited(_load());
    }
  }

  Future<void> _openArtist(MediaArtist artist) async {
    await Navigator.of(
      context,
    ).push(pageRoute<void>((_) => ArtistPage(artist: artist), name: 'artist'));
  }

  /// 网格项点击：图片直接进查看器；音乐直接开播放队列；其余进详情。
  Future<void> _openItemAt(int index) async {
    final item = _items[index];
    if (_type == 'image') {
      final images = _items.where((e) => e.mediaType == 'image').toList();
      final initial = images.indexWhere((e) => e.id == item.id);
      await Navigator.of(context).push(
        pageRoute<void>(
          (_) => ImageViewerPage(
            items: images.isEmpty ? [item] : images,
            initialIndex: math.max(0, initial),
          ),
          name: 'image-viewer',
        ),
      );
      return;
    }
    if (_type == 'music') {
      await _playMusicFrom(index);
      return;
    }
    await _openItem(item);
  }

  Future<void> _openItem(MediaItem item) async {
    if (item.mediaType == 'music') {
      final index = _items.indexWhere((e) => e.id == item.id);
      if (index >= 0) {
        await _playMusicFrom(index);
        return;
      }
    }
    if (item.mediaType == 'image') {
      await Navigator.of(context).push(
        pageRoute<void>(
          (_) => ImageViewerPage(items: [item]),
          name: 'image-viewer',
        ),
      );
      return;
    }
    await Navigator.of(context).push(
      pageRoute<void>(
        (_) =>
            MediaDetailPage(item: item, thumbUrl: _thumbs[item.playPath] ?? ''),
        name: 'media-detail',
      ),
    );
    if (mounted) {
      unawaited(_fetch(reset: true, quiet: true));
    }
  }

  Future<void> _playMusicFrom(int index) async {
    final tracks = [
      for (final item in _items)
        PlaybackTrack(
          title: item.title,
          path: item.playPath,
          itemId: item.id,
          subtitle: [
            item.albumName,
            item.albumArtist,
          ].where((e) => e.isNotEmpty).join(' · '),
          cover: _coverOf(item),
          duration: item.duration,
        ),
    ];
    final initial = _items[index];
    await Navigator.of(context).push(
      pageRoute<void>(
        (_) => PlayerPage(
          tracks: tracks,
          initialIndex: index,
          isAudio: true,
          artist: initial.albumArtist,
          cover: _coverOf(initial),
        ),
        name: 'music-player',
      ),
    );
    if (mounted) {
      unawaited(_fetch(reset: true, quiet: true));
    }
  }
}

String _mediaTypeLabel(String type) => switch (type) {
  'video' => '视频',
  'music' => '音乐',
  'image' => '图片',
  'book' => '书籍',
  _ => type,
};

// -----------------------------------------------------------------------------
// 列表组件
// -----------------------------------------------------------------------------

class _ResumeSection extends StatelessWidget {
  const _ResumeSection({
    required this.items,
    required this.userData,
    required this.coverOf,
    required this.onOpen,
  });

  final List<MediaItem> items;
  final Map<int, MediaUserData> userData;
  final String Function(MediaItem item) coverOf;
  final ValueChanged<MediaItem> onOpen;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
          child: Row(
            children: [
              Text(
                '继续观看',
                style: AppTextStyle.subheadline
                    .of(context)
                    .copyWith(color: colorScheme.onSurface),
              ),
              const Spacer(),
              Text(
                '${items.length} 项',
                style: AppTextStyle.caption2
                    .of(context)
                    .copyWith(color: colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 158,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (context, index) {
              final item = items[index];
              return _ResumeCard(
                item: item,
                data: userData[item.id],
                coverUrl: coverOf(item),
                onTap: () => onOpen(item),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ResumeCard extends StatelessWidget {
  const _ResumeCard({
    required this.item,
    required this.data,
    required this.coverUrl,
    required this.onTap,
  });

  final MediaItem item;
  final MediaUserData? data;
  final String coverUrl;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final ratio = data?.ratio ?? 0;
    return PressScale(
      onTap: onTap,
      scale: 0.96,
      child: SizedBox(
        width: 132,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _Cover(
                    url: coverUrl,
                    glyph: AppGlyphs.play,
                    radius: 14,
                    label: item.title,
                  ),
                  Positioned(
                    left: 8,
                    right: 8,
                    bottom: 8,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: SizedBox(
                        height: 3,
                        child: LinearProgressIndicator(value: ratio),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
            ),
            Text(
              data?.resumeLabel.isNotEmpty == true
                  ? data!.resumeLabel
                  : item.subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.caption2
                  .of(context)
                  .copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class _MediaTile extends StatelessWidget {
  const _MediaTile({
    required this.item,
    required this.userData,
    required this.coverUrl,
    required this.onTap,
  });

  final MediaItem item;
  final MediaUserData? userData;
  final String coverUrl;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final data = userData;
    final progress = data?.ratio ?? 0;
    final showProgress = progress > 0 && progress < 0.95;
    return PressScale(
      onTap: onTap,
      scale: 0.96,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                Hero(
                  tag: 'media-image-${item.id}',
                  child: _Cover(
                    url: coverUrl,
                    glyph: _glyphFor(item.mediaType),
                    radius: 14,
                    label: item.title,
                  ),
                ),
                if (item.duration > 0)
                  Positioned(
                    right: 6,
                    top: 6,
                    child: _Badge(label: formatMediaDuration(item.duration)),
                  ),
                if (item.hasEpisodes)
                  Positioned(
                    left: 6,
                    top: 6,
                    child: _Badge(label: '${item.episodes.length} 集'),
                  ),
                if (data?.favorite == true)
                  Positioned(
                    right: 6,
                    bottom: showProgress ? 12 : 6,
                    child: GlyphIcon(
                      AppGlyphs.heartFilled,
                      size: 14,
                      color: colorScheme.error,
                    ),
                  ),
                if (showProgress)
                  Positioned(
                    left: 8,
                    right: 8,
                    bottom: 6,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: SizedBox(
                        height: 3,
                        child: LinearProgressIndicator(value: progress),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            item.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: colorScheme.onSurface),
          ),
          if (item.subtitle.isNotEmpty)
            Text(
              item.subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.caption2
                  .of(context)
                  .copyWith(color: colorScheme.onSurfaceVariant),
            ),
        ],
      ),
    );
  }
}

class _AlbumGrid extends StatelessWidget {
  const _AlbumGrid({required this.albums, required this.onOpen});

  final List<MediaAlbum> albums;
  final ValueChanged<MediaAlbum> onOpen;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 160,
        mainAxisSpacing: 16,
        crossAxisSpacing: 12,
        childAspectRatio: 0.68,
      ),
      itemCount: albums.length,
      itemBuilder: (context, index) {
        final album = albums[index];
        return StaggeredFadeIn(
          index: index,
          offset: 14,
          child: PressScale(
            onTap: () => onOpen(album),
            scale: 0.96,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _Cover(
                    url: _resolveCover(context, null, raw: album.cover),
                    glyph: AppGlyphs.audio,
                    radius: 16,
                    label: album.title,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  album.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: colorScheme.onSurface),
                ),
                Text(
                  album.albumArtist.isEmpty
                      ? '${album.trackCount} 首'
                      : album.albumArtist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption2
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ArtistGrid extends StatelessWidget {
  const _ArtistGrid({required this.artists, required this.onOpen});

  final List<MediaArtist> artists;
  final ValueChanged<MediaArtist> onOpen;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 160,
        mainAxisSpacing: 16,
        crossAxisSpacing: 12,
        childAspectRatio: 0.72,
      ),
      itemCount: artists.length,
      itemBuilder: (context, index) {
        final artist = artists[index];
        return StaggeredFadeIn(
          index: index,
          offset: 14,
          child: PressScale(
            onTap: () => onOpen(artist),
            scale: 0.96,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _Cover(
                    url: _resolveCover(context, null, raw: artist.cover),
                    glyph: AppGlyphs.person,
                    radius: 999,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  artist.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: colorScheme.onSurface),
                ),
                Text(
                  artist.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption2
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Footer extends StatelessWidget {
  const _Footer({
    required this.loading,
    required this.hasMore,
    required this.total,
  });

  final bool loading;
  final bool hasMore;
  final int total;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 22),
        child: Center(child: ActivityIndicator.page()),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 110),
      child: Center(
        child: Text(
          hasMore ? '继续上滑加载更多 · 共 $total 项' : (total > 0 ? '共 $total 项' : ''),
          style: AppTextStyle.caption2
              .of(context)
              .copyWith(color: context.colorScheme.onSurfaceVariant),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 专辑 / 艺术家
// -----------------------------------------------------------------------------

/// 专辑详情：曲目列表，点一首直接播，或「播放全部」。
class AlbumPage extends ConsumerStatefulWidget {
  const AlbumPage({super.key, required this.album});

  final MediaAlbum album;

  @override
  ConsumerState<AlbumPage> createState() => _AlbumPageState();
}

class _AlbumPageState extends ConsumerState<AlbumPage> {
  List<MediaItem> _tracks = const [];
  var _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      setState(() {
        _loading = false;
        _error = '尚未登录';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final tracks = await client.albumTracks(
        albumName: widget.album.albumName,
        albumArtist: widget.album.albumArtist,
      );
      if (!mounted) {
        return;
      }
      tracks.sort((a, b) {
        if (a.trackNumber != b.trackNumber) {
          return a.trackNumber.compareTo(b.trackNumber);
        }
        return a.fileName.compareTo(b.fileName);
      });
      setState(() {
        _tracks = tracks;
        _loading = false;
      });
    } on AlistException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  String _coverOf(MediaItem item) {
    final raw = item.cover.trim().isNotEmpty ? item.cover : widget.album.cover;
    if (raw.trim().isEmpty) {
      return '';
    }
    return ref.read(alistClientProvider)?.resolveUrl(raw) ?? raw;
  }

  Future<void> _play(int index) async {
    final tracks = [
      for (final track in _tracks)
        PlaybackTrack(
          title: track.title,
          path: track.playPath,
          itemId: track.id,
          subtitle: [
            track.albumName,
            track.albumArtist,
          ].where((e) => e.isNotEmpty).join(' · '),
          cover: _coverOf(track),
          duration: track.duration,
        ),
    ];
    await Navigator.of(context).push(
      pageRoute<void>(
        (_) => PlayerPage(
          tracks: tracks,
          initialIndex: index,
          isAudio: true,
          artist: widget.album.albumArtist,
          cover: _coverOf(_tracks[index]),
        ),
        name: 'music-player',
      ),
    );
    if (mounted) {
      unawaited(_load());
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Surface(
      color: SurfaceLevel.page.colorOf(colorScheme),
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 16, 8),
              child: Row(
                children: [
                  _CircleButton(
                    glyph: AppGlyphs.arrowBack,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.album.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.headline
                              .of(context)
                              .copyWith(color: colorScheme.onSurface),
                        ),
                        Text(
                          widget.album.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  if (_tracks.isNotEmpty)
                    _CircleButton(
                      glyph: AppGlyphs.play,
                      active: true,
                      onPressed: () => unawaited(_play(0)),
                    ),
                ],
              ),
            ),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: ActivityIndicator.page());
    }
    final error = _error;
    if (error != null) {
      return _Centered(
        glyph: AppGlyphs.close,
        title: '加载失败',
        detail: error,
        onRetry: _load,
      );
    }
    if (_tracks.isEmpty) {
      return const _Centered(
        glyph: AppGlyphs.audio,
        title: '这张专辑没有曲目',
        detail: '可能是扫描时元信息没识别出来。',
      );
    }
    final colorScheme = context.colorScheme;
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
      itemCount: _tracks.length + 1,
      separatorBuilder: (_, _) => const SizedBox(height: 2),
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () => unawaited(_play(0)),
                child: const Text('播放全部'),
              ),
            ),
          );
        }
        final trackIndex = index - 1;
        final track = _tracks[trackIndex];
        return StaggeredFadeIn(
          index: trackIndex,
          child: PressRegion(
            onTap: () => unawaited(_play(trackIndex)),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 9),
              child: Row(
                children: [
                  SizedBox(
                    width: 28,
                    child: Text(
                      track.trackNumber > 0 ? '${track.trackNumber}' : '·',
                      textAlign: TextAlign.center,
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: colorScheme.onSurface),
                        ),
                        if (track.duration > 0)
                          Text(
                            formatMediaDuration(track.duration),
                            style: AppTextStyle.caption2
                                .of(context)
                                .copyWith(color: colorScheme.onSurfaceVariant),
                          ),
                      ],
                    ),
                  ),
                  GlyphIcon(
                    AppGlyphs.play,
                    size: 15,
                    color: colorScheme.primary,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 艺术家页：这个艺术家的专辑列表。
class ArtistPage extends ConsumerStatefulWidget {
  const ArtistPage({super.key, required this.artist});

  final MediaArtist artist;

  @override
  ConsumerState<ArtistPage> createState() => _ArtistPageState();
}

class _ArtistPageState extends ConsumerState<ArtistPage> {
  List<MediaAlbum> _albums = const [];
  var _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      setState(() {
        _loading = false;
        _error = '尚未登录';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final albums = await client.listAlbums(
        albumArtist: widget.artist.artist,
        pageSize: 100,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _albums = albums.content;
        _loading = false;
      });
    } on AlistException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Surface(
      color: SurfaceLevel.page.colorOf(colorScheme),
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 16, 8),
              child: Row(
                children: [
                  _CircleButton(
                    glyph: AppGlyphs.arrowBack,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.artist.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.headline
                              .of(context)
                              .copyWith(color: colorScheme.onSurface),
                        ),
                        Text(
                          widget.artist.subtitle,
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: ActivityIndicator.page())
                  : _error != null
                  ? _Centered(
                      glyph: AppGlyphs.close,
                      title: '加载失败',
                      detail: _error!,
                      onRetry: _load,
                    )
                  : _albums.isEmpty
                  ? const _Centered(
                      glyph: AppGlyphs.audio,
                      title: '没有找到专辑',
                      detail: '这位艺术家的作品可能没有写专辑标签。',
                    )
                  : _AlbumGrid(
                      albums: _albums,
                      onOpen: (album) => Navigator.of(context).push(
                        pageRoute<void>(
                          (_) => AlbumPage(album: album),
                          name: 'album',
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 详情 / 播放
// -----------------------------------------------------------------------------

/// 媒体详情：封面、简介、选集、收藏。
class MediaDetailPage extends ConsumerStatefulWidget {
  const MediaDetailPage({super.key, required this.item, this.thumbUrl = ''});

  final MediaItem item;

  /// 列表页已经取到的视频缩略图；刮削封面为空时用它。
  final String thumbUrl;

  @override
  ConsumerState<MediaDetailPage> createState() => _MediaDetailPageState();
}

class _MediaDetailPageState extends ConsumerState<MediaDetailPage> {
  MediaUserData? _userData;
  MediaItem? _detail;
  var _favorite = false;

  /// 列表数据可能缺字段 / 过期，详情接口返回完整元数据后优先用它。
  MediaItem get _item => _detail ?? widget.item;

  @override
  void initState() {
    super.initState();
    unawaited(_loadProgress());
    unawaited(_loadDetail());
  }

  Future<void> _loadDetail() async {
    if (widget.item.id <= 0) {
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      final item = await client.getMediaItem(widget.item.id);
      if (!mounted) {
        return;
      }
      setState(() => _detail = item);
    } on AlistException {
      // 详情接口失败时继续用列表数据
    }
  }

  Future<void> _loadProgress() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      final data = await client.mediaProgress(itemId: _item.id);
      if (!mounted) {
        return;
      }
      setState(() {
        _userData = data;
        _favorite = data?.favorite ?? false;
      });
    } on AlistException {
      // 进度拿不到不影响详情展示
    }
  }

  Future<void> _toggleFavorite() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    final next = !_favorite;
    setState(() => _favorite = next);
    try {
      await client.setMediaFavorite(itemId: _item.id, favorite: next);
      if (mounted) {
        banner(next ? '已收藏' : '已取消收藏');
      }
    } on AlistException catch (error) {
      if (mounted) {
        setState(() => _favorite = !next);
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  List<PlaybackTrack> _tracks() {
    final item = _item;
    if (item.hasEpisodes) {
      return [
        for (final (index, episode) in item.episodes.indexed)
          PlaybackTrack(
            title: episode.label,
            path: item.folderPath.isEmpty
                ? episode.fileName
                : '${item.folderPath}/${episode.fileName}',
            itemId: item.id,
            episodeIndex: index,
            subtitle: episode.season > 0 ? '第 ${episode.season} 季' : item.title,
            cover: _coverUrl(),
            duration: 0,
            // 云端字幕默认在剧集目录里找同名字幕，目录必须一起带过去
            directory: item.folderPath,
          ),
      ];
    }
    return [
      PlaybackTrack(
        title: item.title,
        path: item.playPath,
        itemId: item.id,
        subtitle: item.subtitle,
        cover: _coverUrl(),
        duration: item.duration,
        directory: item.folderPath,
      ),
    ];
  }

  String _coverUrl() {
    final raw = _item.cover.trim();
    if (raw.isEmpty) {
      return widget.thumbUrl;
    }
    return ref.read(alistClientProvider)?.resolveUrl(raw) ?? raw;
  }

  Future<void> _play() async {
    final tracks = _tracks();
    if (tracks.isEmpty) {
      return;
    }
    final initial = (_item.hasEpisodes ? (_userData?.episodeIndex ?? 0) : 0)
        .clamp(0, tracks.length - 1)
        .toInt();
    await Navigator.of(context).push(
      pageRoute<void>(
        (_) => PlayerPage(
          tracks: tracks,
          initialIndex: initial,
          isAudio: _item.mediaType == 'music',
          artist: _item.albumArtist,
          cover: _coverUrl(),
        ),
        name: 'player',
      ),
    );
    if (mounted) {
      unawaited(_loadProgress());
    }
  }

  Future<void> _openBook() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      final info = await client.mediaStreamUrl(path: _item.playPath);
      final uri = Uri.tryParse(info.bestUrl);
      if (uri == null) {
        return;
      }
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        banner('没有可以打开该文件的应用');
      }
    } on Object catch (error) {
      banner('打开失败：$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = _item;
    final colorScheme = context.colorScheme;
    final cover = _coverUrl();
    final progress = _userData;
    final playLabel = progress?.hasProgress == true
        ? '继续播放 · ${progress!.resumeLabel}'
        : '播放';
    return Surface(
      color: SurfaceLevel.page.colorOf(colorScheme),
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: _DetailHeader(
              item: item,
              cover: cover,
              onBack: () => Navigator.of(context).pop(),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
            sliver: SliverToBoxAdapter(
              child: StaggeredFadeIn(
                index: 1,
                offset: 16,
                // 接在头部遮罩淡入之后，整页只讲一个入场故事。
                step: const Duration(milliseconds: 260),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 46,
                            child: FilledButton(
                              onPressed: () => unawaited(
                                item.mediaType == 'book'
                                    ? _openBook()
                                    : _play(),
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  GlyphIcon(
                                    item.mediaType == 'book'
                                        ? AppGlyphs.externalLink
                                        : AppGlyphs.play,
                                    size: 17,
                                    color: colorScheme.onPrimary,
                                  ),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      item.mediaType == 'book'
                                          ? '用外部应用打开'
                                          : playLabel,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        PopEmphasis(
                          trigger: _favorite,
                          child: _CircleButton(
                            glyph: _favorite
                                ? AppGlyphs.heartFilled
                                : AppGlyphs.heart,
                            active: _favorite,
                            size: 46,
                            onPressed: () => unawaited(_toggleFavorite()),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _MetaChip(label: item.typeLabel, accent: true),
                        if (item.releaseDate.isNotEmpty)
                          _MetaChip(label: item.releaseDate),
                        if (item.rating > 0)
                          _MetaChip(
                            label: '评分 ${item.rating.toStringAsFixed(1)}',
                            accent: true,
                          ),
                        if (item.duration > 0)
                          _MetaChip(label: formatMediaDuration(item.duration)),
                        if (item.fileSize > 0)
                          _MetaChip(label: formatBytes(item.fileSize)),
                        if (item.season > 0)
                          _MetaChip(label: '第 ${item.season} 季'),
                        if (item.hasEpisodes)
                          _MetaChip(label: '共 ${item.episodes.length} 集'),
                        if (item.genre.isNotEmpty) _MetaChip(label: item.genre),
                        if (item.authors.isNotEmpty)
                          _MetaChip(label: item.authors),
                      ],
                    ),
                    if (progress != null && progress.hasProgress) ...[
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: SlimProgressBar(value: progress.ratio),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            progress.resumeLabel,
                            style: AppTextStyle.caption2
                                .of(context)
                                .copyWith(color: colorScheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (item.hasEpisodes) ...[
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 22, 20, 10),
              sliver: SliverToBoxAdapter(
                child: Row(
                  children: [
                    Text(
                      '选集 · ${item.episodes.length} 集',
                      style: AppTextStyle.subheadline
                          .of(context)
                          .copyWith(color: colorScheme.onSurface),
                    ),
                    const Spacer(),
                    if (progress != null && progress.hasProgress)
                      Text(
                        '上次看到第 ${progress.episodeIndex + 1} 集',
                        style: AppTextStyle.caption2
                            .of(context)
                            .copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              sliver: SliverToBoxAdapter(
                child: _EpisodePicker(
                  episodes: item.episodes,
                  selected: progress?.episodeIndex ?? 0,
                  onSelected: (index) => unawaited(_playEpisode(index)),
                ),
              ),
            ),
          ],
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
            sliver: SliverToBoxAdapter(
              child: _InfoCard(item: item, userData: _userData),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _playEpisode(int index) async {
    final tracks = _tracks();
    if (tracks.isEmpty) {
      return;
    }
    await Navigator.of(context).push(
      pageRoute<void>(
        (_) => PlayerPage(
          tracks: tracks,
          initialIndex: index.clamp(0, tracks.length - 1).toInt(),
          cover: _coverUrl(),
        ),
        name: 'player',
      ),
    );
    if (mounted) {
      unawaited(_loadProgress());
    }
  }
}

/// 详情页头部：封面 + 遮罩 + 标题。
///
/// 入场动效挂在路由转场上：卡片展开时只露出封面，
/// 转场停稳之后遮罩、返回键、标题再依次淡入，
/// 不会出现「画面还在动，遮罩和标题已经糊在脸上」的突兀感。
class _DetailHeader extends StatefulWidget {
  const _DetailHeader({
    required this.item,
    required this.cover,
    required this.onBack,
  });

  final MediaItem item;
  final String cover;
  final VoidCallback onBack;

  @override
  State<_DetailHeader> createState() => _DetailHeaderState();
}

class _DetailHeaderState extends State<_DetailHeader>
    with SingleTickerProviderStateMixin {
  static const _duration = Duration(milliseconds: 520);

  late final _controller = AnimationController(
    vsync: this,
    duration: _duration,
  );
  late final _scrim = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0, 0.7, curve: Curves.easeOut),
  );
  late final _title = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0.25, 1, curve: Curves.easeOutCubic),
  );
  late final _bar = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0, 0.6, curve: Curves.easeOutCubic),
  );

  Animation<double>? _routeAnimation;
  var _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = ModalRoute.of(context)?.animation;
    if (!identical(animation, _routeAnimation)) {
      _routeAnimation?.removeStatusListener(_handleRouteStatus);
      _routeAnimation = animation?..addStatusListener(_handleRouteStatus);
    }
    _startWhenSettled();
  }

  void _handleRouteStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _startWhenSettled();
    }
  }

  /// 等卡片转场停下来再开始，否则动效会在页面还看不见的时候就跑完了。
  void _startWhenSettled() {
    if (_started) {
      return;
    }
    final animation = _routeAnimation;
    if (animation != null && !animation.isCompleted) {
      return;
    }
    _started = true;
    if (context.motionDuration(_duration) == Duration.zero) {
      _controller.value = 1;
      return;
    }
    Future<void>.delayed(const Duration(milliseconds: 40), () {
      if (mounted) {
        _controller.forward();
      }
    });
  }

  @override
  void dispose() {
    _routeAnimation?.removeStatusListener(_handleRouteStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final item = widget.item;
    return SizedBox(
      height: 300,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Hero(
            tag: 'media-image-${item.id}',
            child: _Cover(
              url: widget.cover,
              glyph: _glyphFor(item.mediaType),
              radius: 0,
            ),
          ),
          FadeTransition(
            key: const ValueKey('media-detail-scrim'),
            opacity: _scrim,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    colorScheme.surface.withValues(alpha: 0.25),
                    colorScheme.surface.withValues(alpha: 0.72),
                    colorScheme.surface,
                  ],
                  stops: const [0, 0.55, 1],
                ),
              ),
            ),
          ),
          SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Align(
                alignment: Alignment.topLeft,
                child: AnimatedBuilder(
                  animation: _bar,
                  builder: (context, child) => Opacity(
                    opacity: _bar.value.clamp(0.0, 1.0),
                    child: Transform.translate(
                      offset: Offset(0, (1 - _bar.value) * -10),
                      child: child,
                    ),
                  ),
                  child: _CircleButton(
                    glyph: AppGlyphs.arrowBack,
                    onPressed: widget.onBack,
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: 20,
            right: 20,
            bottom: 16,
            child: AnimatedBuilder(
              animation: _title,
              builder: (context, child) => Opacity(
                opacity: _title.value.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(0, (1 - _title.value) * 18),
                  child: child,
                ),
              ),
              // 详情接口回来后标题可能补全，交叉淡入而不是硬切。
              child: AnimatedSwitcher(
                duration: context.motionDuration(
                  const Duration(milliseconds: 260),
                ),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                layoutBuilder: (current, previous) => Stack(
                  alignment: Alignment.bottomLeft,
                  children: [...previous, ?current],
                ),
                child: Column(
                  key: ValueKey('${item.title}|${item.subtitle}'),
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.title1
                          .of(context)
                          .copyWith(
                            color: colorScheme.onSurface,
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                    if (item.subtitle.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        item.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.caption1
                            .of(context)
                            .copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EpisodePicker extends StatelessWidget {
  const _EpisodePicker({
    required this.episodes,
    required this.selected,
    required this.onSelected,
  });

  final List<MediaEpisode> episodes;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final (index, episode) in episodes.indexed)
          PressScale(
            onTap: () => onSelected(index),
            scale: 0.94,
            child: Container(
              constraints: const BoxConstraints(minWidth: 48),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: ShapeDecoration(
                color: index == selected
                    ? colorScheme.primary
                    : SurfaceLevel.card.colorOf(colorScheme),
                shape: AppShape.full,
              ),
              child: Text(
                episode.title.isNotEmpty && episodes.length <= 40
                    ? episode.label
                    : '${index + 1}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(
                      color: index == selected
                          ? colorScheme.onPrimary
                          : colorScheme.onSurface,
                    ),
              ),
            ),
          ),
      ],
    );
  }
}

class _InfoCard extends StatelessWidget {
  const _InfoCard({required this.item, required this.userData});

  final MediaItem item;
  final MediaUserData? userData;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final plot = item.plot.trim();
    final description = item.description.trim();
    final reviews = item.reviews.trim();
    final synopsis = plot.isNotEmpty
        ? plot
        : description.isNotEmpty
        ? description
        : '';
    final autoSummary = _autoSummary(item);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (userData != null && userData!.hasProgress) ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: ShapeDecoration(
              color: SurfaceLevel.card.colorOf(colorScheme),
              shape: AppShape.lg,
            ),
            child: Row(
              children: [
                Expanded(child: SlimProgressBar(value: userData!.ratio)),
                const SizedBox(width: 10),
                Text(
                  userData!.resumeLabel,
                  style: AppTextStyle.caption2
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(18),
          decoration: ShapeDecoration(
            color: SurfaceLevel.card.colorOf(colorScheme),
            shape: AppShape.lg,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SectionTitle(
                glyph: AppGlyphs.text,
                title: '简介',
                trailing: item.scrapedAt == null ? '未刮削' : '已刮削',
              ),
              const SizedBox(height: 10),
              if (synopsis.isNotEmpty)
                Text(
                  synopsis,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: colorScheme.onSurface, height: 1.65),
                )
              else ...[
                Text(
                  autoSummary,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: colorScheme.onSurface, height: 1.6),
                ),
                const SizedBox(height: 10),
                Text(
                  'OpenList 的媒体刮削还没有为这个条目写入剧情简介。'
                  '管理员可以在 OpenList 后台的「媒体库」里补全封面、简介和上映日期后重新扫描。',
                  style: AppTextStyle.caption2
                      .of(context)
                      .copyWith(
                        color: colorScheme.onSurfaceVariant,
                        height: 1.55,
                      ),
                ),
              ],
              if (reviews.isNotEmpty) ...[
                const SizedBox(height: 16),
                _SectionTitle(glyph: AppGlyphs.more, title: '评论'),
                const SizedBox(height: 8),
                Text(
                  reviews,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: colorScheme.onSurface, height: 1.65),
                ),
              ],
              if (item.lyrics.isNotEmpty) ...[
                const SizedBox(height: 16),
                _SectionTitle(glyph: AppGlyphs.audio, title: '歌词'),
                const SizedBox(height: 8),
                Text(
                  item.lyrics,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(
                        color: colorScheme.onSurfaceVariant,
                        height: 1.65,
                      ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
          decoration: ShapeDecoration(
            color: SurfaceLevel.card.colorOf(colorScheme),
            shape: AppShape.lg,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SectionTitle(glyph: AppGlyphs.file, title: '媒体信息'),
              const SizedBox(height: 8),
              for (final row in _metadataRows(item)) _MetaRow(row: row),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ],
    );
  }

  static String _autoSummary(MediaItem item) {
    final parts = <String>[
      item.typeLabel,
      if (item.releaseDate.isNotEmpty) item.releaseDate,
      if (item.genre.isNotEmpty) item.genre,
      if (item.duration > 0) formatMediaDuration(item.duration),
      if (item.fileSize > 0) formatBytes(item.fileSize),
      if (item.season > 0) '第 ${item.season} 季',
      if (item.hasEpisodes) '共 ${item.episodes.length} 集',
    ];
    return '《${item.title}》${parts.isEmpty ? '' : ' · ${parts.join(' · ')}'}';
  }

  static List<(String, String)> _metadataRows(MediaItem item) {
    final rows = <(String, String)>[
      ('类型', item.typeLabel),
      ('文件名', item.fileName),
      if (item.fileSize > 0) ('大小', formatBytes(item.fileSize)),
      if (item.duration > 0) ('时长', formatMediaDuration(item.duration)),
      if (item.rating > 0) ('评分', item.rating.toStringAsFixed(1)),
      if (item.releaseDate.isNotEmpty) ('上映', item.releaseDate),
      if (item.genre.isNotEmpty) ('题材', item.genre),
      if (item.authors.isNotEmpty) ('作者', item.authors),
      if (item.albumName.isNotEmpty) ('专辑', item.albumName),
      if (item.albumArtist.isNotEmpty) ('艺术家', item.albumArtist),
      if (item.trackNumber > 0) ('音轨', '${item.trackNumber}'),
      if (item.season > 0 || item.episode > 0)
        (
          '季集',
          [
            if (item.season > 0) '第 ${item.season} 季',
            if (item.episode > 0) '第 ${item.episode} 集',
          ].join(' · '),
        ),
      if (item.hasEpisodes) ('集数', '共 ${item.episodes.length} 集'),
      if (item.publisher.isNotEmpty) ('出版方', item.publisher),
      if (item.externalId.isNotEmpty) ('外部 ID', item.externalId),
      if (item.isbn.isNotEmpty) ('ISBN', item.isbn),
      if (item.folderPath.isNotEmpty) ('目录', item.folderPath),
      if (item.createdAt != null) ('加入时间', _formatTime(item.createdAt)),
      ('刮削时间', item.scrapedAt == null ? '未刮削' : _formatTime(item.scrapedAt)),
    ];
    return rows;
  }

  static String _formatTime(DateTime? value) {
    if (value == null) {
      return '';
    }
    final time = value.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({
    required this.glyph,
    required this.title,
    this.trailing = '',
  });

  final Glyph glyph;
  final String title;
  final String trailing;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Row(
      children: [
        GlyphIcon(glyph, size: 16, color: colorScheme.primary),
        const SizedBox(width: 8),
        Text(
          title,
          style: AppTextStyle.subheadline
              .of(context)
              .copyWith(
                color: colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
        ),
        const Spacer(),
        if (trailing.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: ShapeDecoration(
              color: colorScheme.primary.withValues(alpha: 0.1),
              shape: AppShape.full,
            ),
            child: Text(
              trailing,
              style: AppTextStyle.caption2
                  .of(context)
                  .copyWith(color: colorScheme.primary),
            ),
          ),
      ],
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({required this.row});

  final (String, String) row;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 76,
            child: Text(
              row.$1,
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Text(
              row.$2,
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: colorScheme.onSurface, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 通用小组件
// -----------------------------------------------------------------------------

class _SortButton extends StatefulWidget {
  const _SortButton({
    required this.sort,
    required this.ascending,
    required this.onSelected,
  });

  final MediaSortField sort;
  final bool ascending;
  final void Function(MediaSortField field, bool ascending) onSelected;

  @override
  State<_SortButton> createState() => _SortButtonState();
}

class _SortButtonState extends State<_SortButton> {
  /// 菜单打开后是独立路由树，只在打开那一刻建一次。
  /// 勾选态走这里的 State（而不是 widget 快照），点完当场刷新，
  /// 不依赖外层 rebuild —— 媒体库的排序是本地状态，不像文件页有偏好层。
  late var _sort = widget.sort;
  late var _ascending = widget.ascending;

  @override
  void didUpdateWidget(_SortButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 外部改了排序（例如切了收藏视图）时同步过来
    if (oldWidget.sort != widget.sort ||
        oldWidget.ascending != widget.ascending) {
      _sort = widget.sort;
      _ascending = widget.ascending;
    }
  }

  void _select(MediaSortField field, bool ascending) {
    setState(() {
      _sort = field;
      _ascending = ascending;
    });
    widget.onSelected(field, ascending);
  }

  @override
  Widget build(BuildContext context) {
    return PopupAnchor(
      targetBuilder: (open) =>
          _CircleButton(glyph: AppGlyphs.sortArrows, onPressed: open),
      // 菜单读取的是构建时的值，点完由菜单自己翻转；
      // 这里不再套 StatefulBuilder 二次重建，避免和翻转叠加成"点两次才生效"。
      popupBuilder: (_) {
        final sort = _sort;
        final ascending = _ascending;
        return PopupMenu(
          items: [
            for (final field in MediaSortField.values)
              PopupMenuItem(
                label: '按${field.label}',
                checked: field == sort,
                keepsOpen: true,
                onPressed: () => _select(field, ascending),
              ),
            PopupMenuItem(
              label: ascending ? '升序（点击切降序）' : '降序（点击切升序）',
              glyph: AppGlyphs.sortArrows,
              section: const PopupMenuSection(),
              keepsOpen: true,
              onPressed: () => _select(sort, !ascending),
            ),
          ],
        );
      },
    );
  }
}

class _CircleButton extends StatelessWidget {
  const _CircleButton({
    required this.glyph,
    required this.onPressed,
    this.active = false,
    this.size = 36,
  });

  final Glyph glyph;
  final VoidCallback onPressed;
  final bool active;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: onPressed,
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          color: active
              ? colorScheme.primary.withValues(alpha: 0.16)
              : SurfaceLevel.block.colorOf(colorScheme),
          shape: AppShape.full,
        ),
        child: GlyphIcon(
          glyph,
          size: size * 0.44,
          color: active ? colorScheme.primary : colorScheme.onSurface,
        ),
      ),
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({
    required this.url,
    required this.glyph,
    required this.radius,
    this.label = '',
  });

  final String url;
  final Glyph glyph;
  final double radius;
  final String label;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final headers = _headersForUrl(context, url);
    final fallback = _PosterFallback(
      glyph: glyph,
      radius: radius,
      label: label,
    );
    return Container(
      width: double.infinity,
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(colorScheme),
        shape: radius >= 100 ? AppShape.full : AppShape.all(radius),
      ),
      clipBehavior: Clip.antiAlias,
      child: url.isEmpty
          ? fallback
          : Image.network(
              url,
              headers: headers,
              fit: BoxFit.cover,
              // 详情接口补全封面后 URL 会变，留住旧帧避免闪一下。
              gaplessPlayback: true,
              frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
                if (wasSynchronouslyLoaded) {
                  return child;
                }
                return AnimatedOpacity(
                  opacity: frame == null ? 0 : 1,
                  duration: const Duration(milliseconds: 320),
                  curve: Curves.easeOutCubic,
                  child: child,
                );
              },
              loadingBuilder: (context, child, progress) =>
                  progress == null ? child : fallback,
              errorBuilder: (_, _, _) => fallback,
            ),
    );
  }
}

/// 没有封面 / 封面加载失败时的占位海报。
///
/// 不是一块空白：用主色渐变 + 类型图标 + 标题，视频墙看起来仍然完整。
class _PosterFallback extends StatelessWidget {
  const _PosterFallback({
    required this.glyph,
    required this.radius,
    this.label = '',
  });

  final Glyph glyph;
  final double radius;
  final String label;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final base = colorScheme.primary;
    final shape = radius >= 100 ? AppShape.full : AppShape.all(radius);
    return DecoratedBox(
      decoration: ShapeDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(base, colorScheme.surface, 0.25)!,
            Color.lerp(base, colorScheme.surface, 0.72)!,
          ],
        ),
        shape: shape,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            right: -18,
            bottom: -22,
            child: GlyphIcon(
              glyph,
              size: 96,
              color: colorScheme.onPrimary.withValues(alpha: 0.14),
            ),
          ),
          Center(
            child: GlyphIcon(
              glyph,
              size: 30,
              color: colorScheme.onPrimary.withValues(alpha: 0.9),
            ),
          ),
          if (label.isNotEmpty && radius < 100)
            Positioned(
              left: 8,
              right: 8,
              bottom: 8,
              child: Text(
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.caption2
                    .of(context)
                    .copyWith(
                      color: colorScheme.onPrimary.withValues(alpha: 0.9),
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 只有站内图片才附带 token，避免把凭据发给第三方图床。
Map<String, String>? _headersForUrl(BuildContext context, String url) {
  if (url.isEmpty) {
    return null;
  }
  final container = ProviderScope.containerOf(context, listen: false);
  final client = container.read(alistClientProvider);
  final token = client?.token;
  if (client == null || token == null || token.isEmpty) {
    return null;
  }
  final base = Uri.tryParse(client.baseUrl);
  final target = Uri.tryParse(url);
  if (base == null || target == null || target.host.isEmpty) {
    return null;
  }
  if (base.host.toLowerCase() != target.host.toLowerCase()) {
    return null;
  }
  return {'Authorization': token};
}

/// 从 Provider 里解析封面地址；[raw] 用于专辑 / 艺术家这类非 MediaItem 数据。
String _resolveCover(BuildContext context, MediaItem? item, {String? raw}) {
  final source = raw ?? item?.cover ?? '';
  final value = source.trim();
  if (value.isEmpty) {
    return '';
  }
  final container = ProviderScope.containerOf(context, listen: false);
  return container.read(alistClientProvider)?.resolveUrl(value) ?? value;
}

Glyph _glyphFor(String mediaType) => switch (mediaType) {
  'video' => AppGlyphs.video,
  'music' => AppGlyphs.audio,
  'image' => AppGlyphs.image,
  'book' => AppGlyphs.text,
  _ => AppGlyphs.file,
};

class _Badge extends StatelessWidget {
  const _Badge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: ShapeDecoration(
        color: const Color(0x99000000),
        shape: AppShape.all(6),
      ),
      child: Text(
        label,
        style: const TextStyle(
          color: Color(0xFFFFFFFF),
          fontSize: 9,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _MetaChip extends StatelessWidget {
  const _MetaChip({required this.label, this.accent = false});

  final String label;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: ShapeDecoration(
        color: accent
            ? colorScheme.primary.withValues(alpha: 0.14)
            : SurfaceLevel.block.colorOf(colorScheme),
        shape: AppShape.full,
      ),
      child: Text(
        label,
        style: AppTextStyle.caption2
            .of(context)
            .copyWith(
              color: accent
                  ? colorScheme.primary
                  : colorScheme.onSurfaceVariant,
            ),
      ),
    );
  }
}

class _Centered extends StatelessWidget {
  const _Centered({
    required this.glyph,
    required this.title,
    required this.detail,
    this.onRetry,
  });

  final Glyph glyph;
  final String title;
  final String detail;
  final Future<void> Function()? onRetry;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: ShapeDecoration(
                color: colorScheme.primary.withValues(alpha: 0.1),
                shape: AppShape.all(26),
              ),
              child: GlyphIcon(glyph, size: 36, color: colorScheme.primary),
            ),
            const SizedBox(height: 18),
            Text(
              title,
              style: AppTextStyle.title3
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
            ),
            const SizedBox(height: 6),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: context.listSubtitleStyle,
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 18),
              SizedBox(
                width: 140,
                child: FilledButton(
                  onPressed: () => unawaited(onRetry!()),
                  child: const Text('重试'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
