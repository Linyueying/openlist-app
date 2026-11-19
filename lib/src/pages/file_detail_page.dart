import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfx/pdfx.dart';
import 'package:prism_ui/prism_ui.dart';

import '../api/alist_client.dart';
import '../icons/app_glyphs.dart';
import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/offline_provider.dart';
import '../providers/transfer_providers.dart';
import '../utils/open_file.dart';
import '../utils/preview_kind.dart';
import '../utils/video_poster.dart';
import '../widgets/app_feedback.dart';
import '../widgets/file_visuals.dart';
import '../widgets/motion.dart';
import 'player_page.dart';
import 'subtitle_picker_page.dart' show parentDirectoryOf;

/// 若该文件已离线就绪，返回本地路径，供预览优先读本地（断网也能看）。
String? _offlineLocalFor(WidgetRef ref, String path) {
  final entry = ref.read(offlineProvider.notifier).entryOf(path);
  if (entry != null && entry.isReady) {
    return entry.localPath;
  }
  return null;
}

/// 文件详情：元信息 + 按类型预览（图片 / 视频 / 音频 / 文本 / PDF）。
///
/// 视频与音频直接打开媒体库的全屏播放器，文本与 PDF 就地渲染。
class FileDetailPage extends ConsumerStatefulWidget {
  const FileDetailPage({super.key, required this.file, required this.path});

  final FsFile file;
  final String path;

  @override
  ConsumerState<FileDetailPage> createState() => _FileDetailPageState();
}

class _FileDetailPageState extends ConsumerState<FileDetailPage> {
  String? _loadingError;
  var _loadingUrl = false;

  /// 「打开方式」正在下载/唤起系统选择器。
  var _opening = false;

  /// 「打开方式」：下载到缓存后交给系统选择器。
  ///
  /// 之前直接把 http 地址交给 `url_launcher`，Android 会把它交给浏览器，
  /// 浏览器再按 Content-Disposition 下载——「打开方式」于是变成了
  /// 「跳浏览器下载」。这里改成先落盘，再用 FileProvider 的 content://
  /// 唤起 ACTION_VIEW，系统才会弹出「用什么应用打开」。
  Future<void> _openExternally() async {
    final client = ref.read(alistClientProvider);
    final file = widget.file;
    if (client == null || _opening) {
      return;
    }
    // 大文件先问一句：缓存目录装不下几个 G，下载本身也很慢
    const confirmBytes = 80 * 1024 * 1024;
    if (file.size > confirmBytes) {
      final confirmed = await showFloatingDialog<bool>(
        context: context,
        child: AlertDialog(
          title: '先下载再打开',
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('继续'),
            ),
          ],
          child: Text(
            '${formatBytes(file.size)} 的文件需要先下载到本地，'
            '才能交给其它应用打开。',
          ),
        ),
      );
      if (confirmed != true || !mounted) {
        return;
      }
    }
    setState(() => _opening = true);
    try {
      final opened = await openRemotely(
        client,
        remotePath: file.path,
        name: file.name,
      );
      if (!mounted) {
        return;
      }
      if (!opened) {
        banner('没有能打开该文件的应用', level: BannerLevel.error);
      }
    } on Object catch (error) {
      if (mounted) {
        banner('打开失败：$error', level: BannerLevel.error);
      }
    } finally {
      if (mounted) {
        setState(() => _opening = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final file = widget.file;
    final colorScheme = context.colorScheme;
    final isOffline = ref
        .watch(offlineProvider)
        .any((entry) => entry.isReady && entry.path == file.path);

    return Surface(
      color: SurfaceLevel.page.colorOf(colorScheme),
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            // 顶部返回 + 文件名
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
                      file.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.headline
                          .of(context)
                          .copyWith(color: colorScheme.onSurface),
                    ),
                  ),
                  if (isOffline) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: ShapeDecoration(
                        color: colorScheme.primary.withValues(alpha: 0.12),
                        shape: AppShape.full,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          GlyphIcon(
                            AppGlyphs.download,
                            size: 12,
                            color: colorScheme.primary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '已离线',
                            style: AppTextStyle.caption2.of(context).copyWith(
                              color: colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
                children: [
                  // 预览区
                  StaggeredFadeIn(
                    index: 0,
                    offset: 10,
                    child: _Preview(
                      file: file,
                      onError: (message) =>
                          setState(() => _loadingError = message),
                    ),
                  ),
                  const SizedBox(height: 18),
                  // 元信息
                  StaggeredFadeIn(
                    index: 1,
                    offset: 12,
                    child: _InfoCard(file: file),
                  ),
                  const SizedBox(height: 16),
                  // 操作
                  StaggeredFadeIn(
                    index: 2,
                    offset: 12,
                    child: Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: _loadingUrl
                                ? null
                                : () async {
                                    setState(() => _loadingUrl = true);
                                    await ref
                                        .read(transferProvider.notifier)
                                        .enqueueDownload(file);
                                    if (context.mounted) {
                                      setState(() => _loadingUrl = false);
                                      banner(
                                        '已开始下载 ${file.name}',
                                        level: BannerLevel.success,
                                      );
                                    }
                                  },
                            icon: const GlyphIcon(AppGlyphs.download, size: 17),
                            label: const Text(AppStrings.download),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _opening
                                ? null
                                : () => unawaited(_openExternally()),
                            icon: _opening
                                ? const SizedBox.square(
                                    dimension: 16,
                                    child: ActivityIndicator(size: 16),
                                  )
                                : const GlyphIcon(
                                    AppGlyphs.externalLink,
                                    size: 17,
                                  ),
                            label: Text(
                              _opening ? '准备中…' : AppStrings.openWith,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_loadingError != null) ...[
                    const SizedBox(height: 14),
                    Text(
                      _loadingError!,
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(color: colorScheme.error),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 按文件类型选择合适的预览。
///
/// 视频 / 音频直接复用媒体库的全屏播放器（[PlayerPage]），
/// 文本与 PDF 在页面内就地渲染，其余交给「打开方式」。
class _Preview extends ConsumerWidget {
  const _Preview({required this.file, required this.onError});

  final FsFile file;
  final ValueChanged<String> onError;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final kind = previewKindOf(file);
    final content = switch (kind) {
      PreviewKind.image => _ImagePreview(file: file),
      PreviewKind.video => _VideoPreview(file: file),
      PreviewKind.audio => _AudioPreview(file: file),
      PreviewKind.text => _TextPreview(file: file, onError: onError),
      PreviewKind.pdf => _PdfPreview(file: file, onError: onError),
      PreviewKind.other => _GenericPreview(file: file),
    };
    // 文本 / PDF 需要更高的可视区域，其余按固定比例
    final ratio = switch (kind) {
      PreviewKind.audio => 2.2,
      PreviewKind.text || PreviewKind.pdf => null,
      _ => 1.35,
    };
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: ColoredBox(
        color: SurfaceLevel.card.colorOf(colorScheme),
        child: ratio == null
            ? SizedBox(height: 380, child: content)
            : AspectRatio(aspectRatio: ratio, child: content),
      ),
    );
  }
}

class _ImagePreview extends ConsumerStatefulWidget {
  const _ImagePreview({required this.file});

  final FsFile file;

  @override
  ConsumerState<_ImagePreview> createState() => _ImagePreviewState();
}

class _ImagePreviewState extends ConsumerState<_ImagePreview> {
  String? _url;
  String? _localPath;
  var _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    // 已离线：直接读本地原图，断网也能看。
    final local = _offlineLocalFor(ref, widget.file.path);
    if (local != null) {
      if (mounted) {
        setState(() => _localPath = local);
      }
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      if (mounted) {
        setState(() => _failed = true);
      }
      return;
    }
    try {
      // 详情页用**原图**。文件列表里的 `thumb` 是为网格缩略图生成的低清图，
      // 拿来铺满详情页、再双指放大就会糊成一片。
      final url = await client.playbackUrl(path: widget.file.path);
      if (!mounted) {
        return;
      }
      if (url.isEmpty) {
        setState(() => _failed = true);
        return;
      }
      setState(() => _url = url);
    } on Object {
      if (mounted) {
        setState(() => _failed = true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final localPath = _localPath;
    if (localPath != null) {
      return InteractiveViewer(
        maxScale: 4,
        child: Image.file(
          File(localPath),
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => const _FallbackPreview(
            glyph: AppGlyphs.image,
            label: '本地图片加载失败',
          ),
        ),
      );
    }
    final url = _url;
    return InteractiveViewer(
      maxScale: 4,
      child: url == null
          ? Center(
              child: _failed
                  ? const _FallbackPreview(
                      glyph: AppGlyphs.image,
                      label: '原图加载失败',
                    )
                  : ActivityIndicator(size: 22, color: colorScheme.primary),
            )
          : Image.network(
              url,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => const _FallbackPreview(
                glyph: AppGlyphs.image,
                label: '图片加载失败',
              ),
              loadingBuilder: (context, child, progress) => progress == null
                  ? child
                  : Center(
                      child: ActivityIndicator(
                        size: 22,
                        color: colorScheme.primary,
                      ),
                    ),
            ),
    );
  }
}

/// 视频：封面取视频自身的第一帧（原分辨率），点开进媒体库的全屏播放器。
class _VideoPreview extends ConsumerWidget {
  const _VideoPreview({required this.file});

  final FsFile file;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return _PlayCard(
      file: file,
      poster: _VideoPoster(file: file),
      icon: AppGlyphs.play,
      label: '用内置播放器播放',
      onTap: () => Navigator.of(context).push(
        pageRoute<void>(
          (_) => PlayerPage(
            tracks: [
              PlaybackTrack(
                title: file.name,
                path: file.path,
                directory: parentDirectoryOf(file.path),
              ),
            ],
          ),
          name: 'player',
        ),
      ),
    );
  }
}

/// 音频：同样交给全屏播放器（它有封面、倍速、进度条）。
class _AudioPreview extends ConsumerWidget {
  const _AudioPreview({required this.file});

  final FsFile file;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final client = ref.watch(alistClientProvider);
    final raw = file.thumb;
    final thumbUrl = raw.isNotEmpty ? client?.resolveUrl(raw) ?? raw : null;
    return _PlayCard(
      file: file,
      poster: thumbUrl == null
          ? null
          : Image.network(
              thumbUrl,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => _MediaPoster(file: file),
            ),
      icon: AppGlyphs.audio,
      label: '用内置播放器播放',
      onTap: () => Navigator.of(context).push(
        pageRoute<void>(
          (_) => PlayerPage(
            tracks: [
              PlaybackTrack(
                title: file.name,
                path: file.path,
                directory: parentDirectoryOf(file.path),
              ),
            ],
            isAudio: true,
          ),
          name: 'player',
        ),
      ),
    );
  }
}

/// 视频封面：交给系统缩略图 API（`MediaMetadataRetriever`）在代表性时间点抽帧，
/// 生成的图片落到本地缓存后显示。
///
/// 这是相册 / 播放器处理「视频没有海报」时的常规做法：由系统生成一张缓存缩略图，
/// 而不是起一个播放器去渲染首帧（首帧常是黑场，也白白占一个解码器）。
/// 生成失败（容器/编码不支持、非 Android 环境）时退回占位底图。
class _VideoPoster extends ConsumerStatefulWidget {
  const _VideoPoster({required this.file});

  final FsFile file;

  @override
  ConsumerState<_VideoPoster> createState() => _VideoPosterState();
}

class _VideoPosterState extends ConsumerState<_VideoPoster> {
  String? _posterPath;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      final url = await client.playbackUrl(path: widget.file.path);
      if (!mounted || url.isEmpty) {
        return;
      }
      // 原生侧按 cacheKey 落缓存，同一视频只生成一次缩略图。
      final path = await VideoPoster.framePath(
        url: url,
        cacheKey: widget.file.path,
      );
      if (!mounted || path == null || path.isEmpty) {
        return;
      }
      setState(() => _posterPath = path);
    } on Object {
      // 封面失败不影响详情页，保留占位底图即可。
    }
  }

  @override
  Widget build(BuildContext context) {
    final path = _posterPath;
    if (path == null) {
      return _MediaPoster(file: widget.file);
    }
    return Image.file(
      File(path),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => _MediaPoster(file: widget.file),
    );
  }
}

/// 视频 / 音频没有可用封面时的占位底图。
class _MediaPoster extends StatelessWidget {
  const _MediaPoster({required this.file});

  final FsFile file;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return ColoredBox(
      color: colorScheme.primary.withValues(alpha: 0.08),
      child: Center(
        child: GlyphIcon(
          file.isVideo ? AppGlyphs.video : AppGlyphs.audio,
          size: 42,
          color: colorScheme.primary.withValues(alpha: 0.5),
        ),
      ),
    );
  }
}

/// 视频 / 音频共用的「封面 + 播放」卡片。
class _PlayCard extends StatelessWidget {
  const _PlayCard({
    required this.file,
    required this.icon,
    required this.label,
    required this.onTap,
    this.poster,
  });

  final FsFile file;

  /// 自定义封面（视频用视频首帧、音频用封面图）；为空时退回占位底图。
  final Widget? poster;
  final Glyph icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final posterWidget = poster ?? _MediaPoster(file: file);
    return PressRegion(
      onTap: onTap,
      child: Stack(
        fit: StackFit.expand,
        children: [
          posterWidget,
          // 底部压一层黑，保证文字在亮色封面上也读得清
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x00000000), Color(0x99000000)],
                stops: [0.55, 1],
              ),
            ),
          ),
          Center(
            child: Container(
              width: 58,
              height: 58,
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: const Color(0x66000000),
                shape: AppShape.circle,
              ),
              child: GlyphIcon(icon, size: 26, color: const Color(0xFFFFFFFF)),
            ),
          ),
          Positioned(
            left: 14,
            right: 14,
            bottom: 12,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(
                    color: colorScheme.onPrimary,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 文本 / 代码预览：只读、等宽、可选中复制。
class _TextPreview extends ConsumerStatefulWidget {
  const _TextPreview({required this.file, required this.onError});

  final FsFile file;
  final ValueChanged<String> onError;

  @override
  ConsumerState<_TextPreview> createState() => _TextPreviewState();
}

class _TextPreviewState extends ConsumerState<_TextPreview> {
  /// 只读前 256KB：再大就不是「预览」了，而且会把内存和滚动条拖死。
  static const _maxBytes = 256 * 1024;

  String? _text;
  var _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final local = _offlineLocalFor(ref, widget.file.path);
    if (local != null) {
      try {
        final bytes = await File(local).readAsBytes();
        final slice = bytes.length > _maxBytes
            ? bytes.sublist(0, _maxBytes)
            : bytes;
        if (mounted) {
          setState(() => _text = utf8.decode(slice, allowMalformed: true));
        }
      } on Object catch (error) {
        if (mounted) {
          setState(() => _failed = true);
          widget.onError('文本读取失败：$error');
        }
      }
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      final text = await client.readText(
        path: widget.file.path,
        maxBytes: _maxBytes,
      );
      if (mounted) {
        setState(() => _text = text);
      }
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _failed = true);
      widget.onError('文本读取失败：$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    if (_failed) {
      return const _FallbackPreview(glyph: AppGlyphs.text, label: '无法读取文本内容');
    }
    final text = _text;
    if (text == null) {
      return Center(
        child: ActivityIndicator(size: 22, color: colorScheme.primary),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 6, 4),
          child: Row(
            children: [
              GlyphIcon(
                AppGlyphs.text,
                size: 15,
                color: colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '文本预览',
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ),
              PressRegion(
                onTap: () {
                  Clipboard.setData(ClipboardData(text: text));
                  banner('已复制文本内容');
                },
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: GlyphIcon(
                    AppGlyphs.copy,
                    size: 15,
                    color: colorScheme.primary,
                  ),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 1,
          child: ColoredBox(
            color: colorScheme.onSurface.withValues(alpha: 0.06),
          ),
        ),
        Expanded(
          // 只做纵向滚动：SelectableText 在无界宽度里算不出尺寸，
          // 长行自动折行即可（预览以读为主，不做横向拖拽）
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: SelectableText(
              text,
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(
                    fontFamily: 'monospace',
                    height: 1.5,
                    color: colorScheme.onSurface,
                  ),
            ),
          ),
        ),
      ],
    );
  }
}

/// PDF 预览：用 pdfx 在页面内翻页，不跳出 App。
class _PdfPreview extends ConsumerStatefulWidget {
  const _PdfPreview({required this.file, required this.onError});

  final FsFile file;
  final ValueChanged<String> onError;

  @override
  ConsumerState<_PdfPreview> createState() => _PdfPreviewState();
}

class _PdfPreviewState extends ConsumerState<_PdfPreview> {
  PdfControllerPinch? _controller;
  var _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final local = _offlineLocalFor(ref, widget.file.path);
    if (local != null) {
      try {
        final localBytes = await File(local).readAsBytes();
        if (!mounted) {
          return;
        }
        setState(() {
          _controller = PdfControllerPinch(
            document: PdfDocument.openData(localBytes),
          );
        });
      } on Object catch (error) {
        if (mounted) {
          setState(() => _failed = true);
          widget.onError('PDF 读取失败：$error');
        }
      }
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      final bytes = await client.readBytes(path: widget.file.path);
      if (!mounted) {
        return;
      }
      setState(() {
        _controller = PdfControllerPinch(document: PdfDocument.openData(bytes));
      });
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _failed = true);
      widget.onError('PDF 读取失败：$error');
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (_failed) {
      return const _FallbackPreview(
        glyph: AppGlyphs.file,
        label: 'PDF 加载失败，试试「打开方式」',
      );
    }
    if (controller == null) {
      return Center(
        child: ActivityIndicator(size: 22, color: context.colorScheme.primary),
      );
    }
    return PdfViewPinch(
      controller: controller,
      onDocumentError: (error) {
        if (mounted) {
          setState(() => _failed = true);
          widget.onError('PDF 渲染失败：$error');
        }
      },
      builders: PdfViewPinchBuilders<DefaultBuilderOptions>(
        options: const DefaultBuilderOptions(),
        documentLoaderBuilder: (_) =>
            const Center(child: ActivityIndicator(size: 22)),
        pageLoaderBuilder: (_) =>
            const Center(child: ActivityIndicator(size: 18)),
        errorBuilder: (_, _) => const _FallbackPreview(
          glyph: AppGlyphs.file,
          label: 'PDF 渲染失败，试试「打开方式」',
        ),
      ),
    );
  }
}

class _GenericPreview extends StatelessWidget {
  const _GenericPreview({required this.file});

  final FsFile file;

  @override
  Widget build(BuildContext context) {
    return _FallbackPreview(
      glyph: AppGlyphs.file,
      label: AppStrings.cannotPreview,
    );
  }
}

class _FallbackPreview extends StatelessWidget {
  const _FallbackPreview({required this.glyph, required this.label});

  final Glyph glyph;
  final String label;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          GlyphIcon(glyph, size: 36, color: colorScheme.onSurfaceVariant),
          const SizedBox(height: 10),
          Text(
            label,
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// 元信息表：大小、类型、修改时间、路径。
class _InfoCard extends StatelessWidget {
  const _InfoCard({required this.file});

  final FsFile file;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final rows = <(String, String)>[
      (AppStrings.size, file.isDir ? '—' : formatBytes(file.size)),
      ('类型', fileTypeLabel(file.type, file.isDir)),
      if (file.modified != null)
        (AppStrings.modifiedAt, formatRelativeTime(file.modified)),
      (AppStrings.path, file.path),
    ];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(colorScheme),
        shape: AppShape.lg,
      ),
      child: Column(
        children: [
          for (final (index, row) in rows.indexed) ...[
            if (index > 0)
              SizedBox(
                height: 1,
                child: ColoredBox(
                  color: colorScheme.onSurface.withValues(alpha: 0.06),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 82,
                    child: Text(row.$1, style: context.listCaptionStyle),
                  ),
                  Expanded(
                    child: Text(
                      row.$2,
                      style: AppTextStyle.subheadline
                          .of(context)
                          .copyWith(color: colorScheme.onSurface),
                    ),
                  ),
                  if (row.$1 == AppStrings.path)
                    PressRegion(
                      onTap: () {
                        banner(AppStrings.copied);
                      },
                      child: Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: GlyphIcon(
                          AppGlyphs.copyFile,
                          size: 16,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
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
