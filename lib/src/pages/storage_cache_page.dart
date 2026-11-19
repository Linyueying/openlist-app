import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:prism_ui/prism_ui.dart';

import '../api/alist_client.dart' show formatBytes;
import '../icons/app_glyphs.dart';
import '../providers/app_providers.dart';
import '../utils/download_location.dart';
import '../utils/thumbnail_cache.dart';
import '../widgets/app_feedback.dart';

/// 存储与缓存：把「这台手机上，这个 App 到底占了哪几份空间」摊开给用户看。
///
/// 为什么单独做一页：云盘最核心的空间心智是「我还剩多少 / 什么在吃空间」，
/// 但在这之前 App 里既没有缓存占用展示，也没有清理入口——图片缓存、视频封面、
/// 「打开方式」的临时文件只增不减，用户只能看着手机越来越满却找不到源头。
///
/// 边界：
/// - 只统计**本机派生缓存**（可随时重建），不代表网盘容量（那以服务端为准）。
/// - 一键清理只删图片缓存 / 视频封面 / 打开方式临时文件；
///   `.part` 断点、离线固定文件、已下载内容都属于「用户资产」，绝不在这里清。
/// - 「已下载文件」只展示占用，清理交给传输页，避免误删用户下好的东西。
class StorageCachePage extends ConsumerStatefulWidget {
  const StorageCachePage({super.key});

  @override
  ConsumerState<StorageCachePage> createState() => _StorageCachePageState();
}

class _StorageCachePageState extends ConsumerState<StorageCachePage> {
  bool _loading = true;
  bool _clearing = false;
  _StorageBreakdown _data = const _StorageBreakdown();

  @override
  void initState() {
    super.initState();
    // 放到首帧后再读 provider，避免在 initState 里触碰尚未挂载的 ref。
    Future.microtask(_refresh);
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    final data = await _compute();
    if (!mounted) {
      return;
    }
    setState(() {
      _data = data;
      _loading = false;
    });
  }

  Future<_StorageBreakdown> _compute() async {
    // 清得出、可重建的缓存：图片 / 视频封面 / 打开方式临时文件。
    // Android 上 getTemporaryDirectory 与 getApplicationCacheDirectory 常常
    // 指向同一个 cacheDir，这里按路径去重，避免重复统计。
    final roots = <String>{};
    try {
      roots.add((await getTemporaryDirectory()).path);
    } on Object {
      // 取不到就跳过这一份，不让整个页面失败
    }
    try {
      roots.add((await getApplicationCacheDirectory()).path);
    } on Object {
      // 同上
    }

    var image = 0;
    var posters = 0;
    var open = 0;
    var rootTotal = 0;
    for (final rootPath in roots) {
      final rootDir = Directory(rootPath);
      rootTotal += await _dirSize(rootDir);
      image += await _dirSize(Directory(p.join(rootPath, 'libCachedImageData')));
      posters += await _dirSize(Directory(p.join(rootPath, 'video_posters')));
      open += await _dirSize(Directory(p.join(rootPath, 'open')));
    }
    final clearable = image + posters + open;
    final other = math.max(0, rootTotal - clearable);

    // 已下载文件：仅统计，不清理（属于用户资产）。
    var downloads = 0;
    var downloadsFound = false;
    for (final dir in await _downloadDirs()) {
      if (await dir.exists()) {
        downloadsFound = true;
        downloads += await _dirSize(dir);
      }
    }

    return _StorageBreakdown(
      image: image,
      posters: posters,
      open: open,
      other: other,
      clearable: clearable,
      downloads: downloads,
      downloadsFound: downloadsFound,
    );
  }

  Future<List<Directory>> _downloadDirs() async {
    final out = <String>{};
    // 自定义下载目录 / 默认的系统 Download/OpenList（新落点在这里）
    final custom = ref.read(preferencesProvider).downloadDirectory.trim();
    if (custom.isNotEmpty) {
      out.add(custom);
    }
    try {
      out.add(await DownloadLocation.defaultDirectory());
    } on Object {
      // 忽略
    }
    try {
      final roots = await getExternalStorageDirectories(
        type: StorageDirectory.downloads,
      );
      if (roots != null && roots.isNotEmpty) {
        out.add(p.join(roots.first.path, 'OpenList'));
      }
    } on Object {
      // 桌面 / 受限环境没有这套目录
    }
    try {
      final ext = await getExternalStorageDirectory();
      if (ext != null) {
        out.add(p.join(ext.path, 'OpenList'));
      }
    } on Object {
      // 继续兜底
    }
    try {
      final docs = await getApplicationDocumentsDirectory();
      out.add(p.join(docs.path, 'OpenList'));
    } on Object {
      // 继续兜底
    }
    return [for (final path in out) Directory(path)];
  }

  Future<int> _dirSize(Directory dir) async {
    try {
      if (!await dir.exists()) {
        return 0;
      }
      var total = 0;
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) {
          try {
            total += await entity.length();
          } on Object {
            // 单个文件读不到长度就跳过，不影响整体
          }
        }
      }
      return total;
    } on Object {
      return 0;
    }
  }

  Future<void> _clearAll() async {
    if (_clearing || _data.clearable == 0) {
      return;
    }
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: '清理缓存',
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清理'),
          ),
        ],
        child: Text(
          '将清除图片缓存、视频封面与「打开方式」临时文件，约 '
          '${formatBytes(_data.clearable)}。\n\n'
          '正在传输的断点（.part）、已下载文件和离线固定内容都会保留。',
        ),
      ),
    );
    if (confirmed != true) {
      return;
    }
    setState(() => _clearing = true);
    final roots = <String>{};
    try {
      roots.add((await getTemporaryDirectory()).path);
    } on Object {
      // 忽略
    }
    try {
      roots.add((await getApplicationCacheDirectory()).path);
    } on Object {
      // 忽略
    }
    for (final rootPath in roots) {
      await _clearDir(Directory(p.join(rootPath, 'libCachedImageData')));
      await _clearDir(Directory(p.join(rootPath, 'video_posters')));
      await _clearDir(Directory(p.join(rootPath, 'open')));
    }
    // 光删目录，缓存管理器的数据库里还留着「文件已在」的记录，下次会读到空文件；
    // 把缩略图缓存的索引一起清掉，按钮点下去才是真的从零开始。
    try {
      await ThumbnailCacheManager.instance.emptyCache();
    } on Object {
      // 清不掉就退化为只删目录，下次访问会按 miss 重新下载
    }
    // 内存里的图片缓存也放掉，否则清完立刻又从内存画回来，看不到效果。
    // imageCache 在 PaintingBinding 上，WidgetsBinding 新版不再直接混入，取 painting 实例。
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    if (!mounted) {
      return;
    }
    setState(() => _clearing = false);
    banner('已清理缓存');
    await _refresh();
  }

  Future<void> _clearDir(Directory dir) async {
    try {
      if (!await dir.exists()) {
        return;
      }
      await for (final entity in dir.list(followLinks: false)) {
        try {
          await entity.delete(recursive: true);
        } on Object {
          // 单个文件被占用就跳过，下次再来
        }
      }
    } on Object {
      // 整目录不可读就算了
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
                  _CircleAction(
                    glyph: AppGlyphs.arrowBack,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '存储与缓存',
                      style: AppTextStyle.headline
                          .of(context)
                          .copyWith(color: colorScheme.onSurface),
                    ),
                  ),
                  _CircleAction(
                    glyph: AppGlyphs.refresh,
                    onPressed: _loading ? () {} : _refresh,
                  ),
                ],
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: ActivityIndicator())
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                      children: [
                        _HeroCard(data: _data),
                        const SizedBox(height: 16),
                        _SectionTitle('本机缓存'),
                        _Group(
                          children: [
                            _SizeRow(
                              glyph: AppGlyphs.image,
                              label: '图片缓存',
                              caption: '列表 / 封面加载后留下的图片',
                              bytes: _data.image,
                            ),
                            _Divider(),
                            _SizeRow(
                              glyph: AppGlyphs.video,
                              label: '视频封面',
                              caption: '系统在本地抽取的封面帧',
                              bytes: _data.posters,
                            ),
                            _Divider(),
                            _SizeRow(
                              glyph: AppGlyphs.externalLink,
                              label: '打开方式临时文件',
                              caption: '交给其它应用打开前下载的副本',
                              bytes: _data.open,
                            ),
                            _Divider(),
                            _SizeRow(
                              glyph: AppGlyphs.storage,
                              label: '其它系统缓存',
                              caption: '由系统与插件自行管理，不在此清理',
                              bytes: _data.other,
                              muted: true,
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            onPressed: _data.clearable > 0 && !_clearing
                                ? _clearAll
                                : null,
                            child: Text(
                              _clearing
                                  ? '清理中…'
                                  : '清理缓存 · ${formatBytes(_data.clearable)}',
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: Text(
                            '只清除可重建的派生缓存。传输断点、已下载文件、'
                            '离线固定内容都不在这里清理。',
                            style: AppTextStyle.caption2
                                .of(context)
                                .copyWith(color: colorScheme.onSurfaceVariant),
                          ),
                        ),
                        const SizedBox(height: 22),
                        _SectionTitle('已下载文件'),
                        _Group(
                          children: [
                            _SizeRow(
                              glyph: AppGlyphs.download,
                              label: 'OpenList 下载目录',
                              caption: _data.downloadsFound
                                  ? '请到「传输」页管理，这里不清理'
                                  : '还没有下载过文件',
                              bytes: _data.downloads,
                              muted: true,
                            ),
                          ],
                        ),
                        const SizedBox(height: 22),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: Text(
                            '说明：网盘自身的容量以服务端为准，本页只统计这台手机上'
                            'App 产生的缓存与已下载文件。',
                            style: AppTextStyle.caption2
                                .of(context)
                                .copyWith(color: colorScheme.onSurfaceVariant),
                          ),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 一次统计的结果快照。
class _StorageBreakdown {
  const _StorageBreakdown({
    this.image = 0,
    this.posters = 0,
    this.open = 0,
    this.other = 0,
    this.clearable = 0,
    this.downloads = 0,
    this.downloadsFound = false,
  });

  final int image;
  final int posters;
  final int open;
  final int other;
  final int clearable;
  final int downloads;
  final bool downloadsFound;
}

class _HeroCard extends StatelessWidget {
  const _HeroCard({required this.data});

  final _StorageBreakdown data;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final onCard = colorScheme.onPrimary;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      decoration: ShapeDecoration(
        shape: AppShape.lg,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            colorScheme.primary,
            Color.lerp(colorScheme.primary, colorScheme.tertiary, 0.65)!,
          ],
        ),
        shadows: [
          BoxShadow(
            color: colorScheme.primary.withValues(alpha: 0.25),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '可清理缓存',
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: onCard.withValues(alpha: 0.82)),
          ),
          const SizedBox(height: 6),
          Text(
            formatBytes(data.clearable),
            style: AppTextStyle.title1
                .of(context)
                .copyWith(color: onCard, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _MiniStat(label: '缓存', value: formatBytes(data.clearable + data.other)),
              const SizedBox(width: 24),
              _MiniStat(label: '已下载', value: formatBytes(data.downloads)),
            ],
          ),
        ],
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  const _MiniStat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final onCard = context.colorScheme.onPrimary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: AppTextStyle.caption2
              .of(context)
              .copyWith(color: onCard.withValues(alpha: 0.72)),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: AppTextStyle.subheadline
              .of(context)
              .copyWith(color: onCard, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
      child: Text(
        title.toUpperCase(),
        style: AppTextStyle.caption1.of(context).copyWith(
          color: context.colorScheme.onSurfaceVariant,
          letterSpacing: 0.6,
        ),
      ),
    );
  }
}

class _Group extends StatelessWidget {
  const _Group({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Container(
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(colorScheme),
        shape: AppShape.lg,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }
}

class _Divider extends StatelessWidget {
  const _Divider();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 52),
      child: SizedBox(
        height: 1,
        child: ColoredBox(
          color: context.colorScheme.onSurface.withValues(alpha: 0.06),
        ),
      ),
    );
  }
}

class _SizeRow extends StatelessWidget {
  const _SizeRow({
    required this.glyph,
    required this.label,
    required this.caption,
    required this.bytes,
    this.muted = false,
  });

  final Glyph glyph;
  final String label;
  final String caption;
  final int bytes;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final accent = muted ? colorScheme.onSurfaceVariant : colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      child: Row(
        children: [
          GlyphIcon(glyph, size: 19, color: accent),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: context.listTitleStyle),
                const SizedBox(height: 1),
                Text(caption, style: context.listCaptionStyle),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text(
            formatBytes(bytes),
            style: AppTextStyle.subheadline
                .of(context)
                .copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _CircleAction extends StatelessWidget {
  const _CircleAction({required this.glyph, required this.onPressed});

  final Glyph glyph;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: onPressed,
      child: Container(
        width: 38,
        height: 38,
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          color: SurfaceLevel.block.colorOf(colorScheme),
          shape: AppShape.circle,
        ),
        child: GlyphIcon(glyph, size: 18, color: colorScheme.onSurfaceVariant),
      ),
    );
  }
}
