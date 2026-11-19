import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/media_api.dart';
import '../icons/app_glyphs.dart';
import '../providers/app_providers.dart';
import '../widgets/app_feedback.dart';

/// 图片查看器：左右翻页 + 双指缩放 + 双击放大 + 下滑关闭。
class ImageViewerPage extends ConsumerStatefulWidget {
  const ImageViewerPage({
    super.key,
    required this.items,
    this.initialIndex = 0,
  });

  final List<MediaItem> items;
  final int initialIndex;

  @override
  ConsumerState<ImageViewerPage> createState() => _ImageViewerPageState();
}

class _ImageViewerPageState extends ConsumerState<ImageViewerPage> {
  late final PageController _pageController;
  late int _index;
  var _chromeVisible = true;
  var _dragOffset = 0.0;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex
        .clamp(0, math.max(0, widget.items.length - 1))
        .toInt();
    _pageController = PageController(initialPage: _index);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Map<String, String>? _headersFor(String url) {
    final client = ref.read(alistClientProvider);
    final token = client?.token;
    if (client == null || token == null || token.isEmpty || url.isEmpty) {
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

  String _urlOf(MediaItem item) {
    final raw = item.cover.trim().isNotEmpty ? item.cover : item.playPath;
    return ref.read(alistClientProvider)?.resolveUrl(raw) ?? raw;
  }

  Future<void> _openExternal() async {
    final item = widget.items[_index];
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      final info = await client.mediaStreamUrl(path: item.playPath);
      final uri = Uri.tryParse(info.bestUrl);
      if (uri == null) {
        return;
      }
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        banner('没有可以打开该地址的应用');
      }
    } on Object catch (error) {
      banner('打开失败：$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.items[_index];
    return Surface(
      color: const Color(0xFF000000),
      textStyle: AppTextStyle.subheadline
          .of(context)
          .copyWith(
            color: const Color(0xFFFFFFFF),
            decoration: TextDecoration.none,
          ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            onTap: () => setState(() => _chromeVisible = !_chromeVisible),
            onVerticalDragUpdate: (details) {
              setState(() => _dragOffset += details.delta.dy);
            },
            onVerticalDragEnd: (_) {
              if (_dragOffset.abs() > 90) {
                Navigator.of(context).maybePop();
              } else {
                setState(() => _dragOffset = 0);
              }
            },
            child: Transform.translate(
              offset: Offset(0, _dragOffset * 0.4),
              child: Opacity(
                opacity: (1 - (_dragOffset.abs() / 600))
                    .clamp(0.4, 1.0)
                    .toDouble(),
                child: PageView.builder(
                  controller: _pageController,
                  itemCount: widget.items.length,
                  onPageChanged: (index) => setState(() => _index = index),
                  itemBuilder: (context, index) => _ZoomableImage(
                    key: ValueKey(widget.items[index].id),
                    url: _urlOf(widget.items[index]),
                    headers: _headersFor(_urlOf(widget.items[index])),
                    heroTag: 'media-image-${widget.items[index].id}',
                  ),
                ),
              ),
            ),
          ),
          AnimatedOpacity(
            opacity: _chromeVisible ? 1 : 0,
            duration: const Duration(milliseconds: 200),
            child: IgnorePointer(
              ignoring: !_chromeVisible,
              child: _Chrome(
                item: item,
                index: _index,
                total: widget.items.length,
                onClose: () => Navigator.of(context).maybePop(),
                onExternal: () => unawaited(_openExternal()),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ZoomableImage extends StatefulWidget {
  const _ZoomableImage({
    super.key,
    required this.url,
    required this.headers,
    required this.heroTag,
  });

  final String url;
  final Map<String, String>? headers;
  final String heroTag;

  @override
  State<_ZoomableImage> createState() => _ZoomableImageState();
}

class _ZoomableImageState extends State<_ZoomableImage>
    with SingleTickerProviderStateMixin {
  final _transform = TransformationController();
  late final AnimationController _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  Animation<Matrix4>? _tween;
  Offset? _doubleTapPosition;

  @override
  void initState() {
    super.initState();
    _animation.addListener(() {
      final tween = _tween;
      if (tween != null) {
        _transform.value = tween.value;
      }
    });
  }

  @override
  void dispose() {
    _animation.dispose();
    _transform.dispose();
    super.dispose();
  }

  void _handleDoubleTap() {
    final position = _doubleTapPosition;
    if (position == null) {
      return;
    }
    final current = _transform.value.getMaxScaleOnAxis();
    final target = current > 1.2 ? 1.0 : 2.6;
    final Matrix4 matrix;
    if (target == 1.0) {
      matrix = Matrix4.identity();
    } else {
      matrix = Matrix4.identity()
        ..setEntry(0, 0, target)
        ..setEntry(1, 1, target)
        ..setEntry(2, 2, target)
        ..setEntry(0, 3, -position.dx * (target - 1))
        ..setEntry(1, 3, -position.dy * (target - 1));
    }
    _tween = Matrix4Tween(
      begin: _transform.value,
      end: matrix,
    ).animate(CurvedAnimation(parent: _animation, curve: Curves.easeOutCubic));
    _animation.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onDoubleTapDown: (details) => _doubleTapPosition = details.localPosition,
      onDoubleTap: _handleDoubleTap,
      child: InteractiveViewer(
        transformationController: _transform,
        minScale: 1,
        maxScale: 5,
        clipBehavior: Clip.none,
        child: Center(
          child: Hero(
            tag: widget.heroTag,
            child: Image.network(
              widget.url,
              headers: widget.headers,
              fit: BoxFit.contain,
              loadingBuilder: (context, child, progress) {
                if (progress == null) {
                  return child;
                }
                final total = progress.expectedTotalBytes;
                final value = total == null
                    ? null
                    : progress.cumulativeBytesLoaded / total;
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ActivityIndicator.page(),
                      if (value != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          '${(value * 100).round()}%',
                          style: const TextStyle(
                            color: Color(0x99FFFFFF),
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
              errorBuilder: (_, _, _) => const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GlyphIcon(
                      AppGlyphs.image,
                      size: 40,
                      color: Color(0x66FFFFFF),
                    ),
                    SizedBox(height: 10),
                    Text(
                      '图片加载失败',
                      style: TextStyle(color: Color(0x99FFFFFF), fontSize: 13),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Chrome extends StatelessWidget {
  const _Chrome({
    required this.item,
    required this.index,
    required this.total,
    required this.onClose,
    required this.onExternal,
  });

  final MediaItem item;
  final int index;
  final int total;
  final VoidCallback onClose;
  final VoidCallback onExternal;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xB3000000), Color(0x00000000)],
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 18),
              child: Row(
                children: [
                  _RoundButton(glyph: AppGlyphs.arrowBack, onPressed: onClose),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${index + 1} / $total',
                      style: const TextStyle(
                        color: Color(0xE6FFFFFF),
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  _RoundButton(
                    glyph: AppGlyphs.externalLink,
                    onPressed: onExternal,
                  ),
                ],
              ),
            ),
          ),
        ),
        const Spacer(),
        DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: [Color(0xB3000000), Color(0x00000000)],
            ),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 22, 20, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFFFFFFFF),
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (item.subtitle.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      item.subtitle,
                      style: const TextStyle(
                        color: Color(0x99FFFFFF),
                        fontSize: 11,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.glyph, required this.onPressed});

  final Glyph glyph;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return PressRegion(
      onTap: onPressed,
      child: Container(
        width: 38,
        height: 38,
        alignment: Alignment.center,
        decoration: const ShapeDecoration(
          color: Color(0x4D000000),
          shape: AppShape.full,
        ),
        child: GlyphIcon(glyph, size: 18, color: const Color(0xFFFFFFFF)),
      ),
    );
  }
}
