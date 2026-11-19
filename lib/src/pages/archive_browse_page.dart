import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/alist_client.dart';
import '../api/archive_api.dart';
import '../icons/app_glyphs.dart';
import '../providers/app_providers.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_text_field.dart';
import '../widgets/file_visuals.dart';

/// 压缩包内浏览：不用整包下载就能翻目录、单独取某一个文件。
///
/// 对应 `/api/fs/archive/meta`（拿下载入口 raw_url+sign、判断是否加密）与
/// `/api/fs/archive/list`（按 `inner_path` 列目录）。取单个文件走归档下载链
/// （meta 给的 `/ad`/`/ae` + `inner` + `pass` + `sign`），交浏览器下载。
class ArchiveBrowsePage extends ConsumerStatefulWidget {
  const ArchiveBrowsePage({super.key, required this.path, this.initialPass = ''});

  /// 压缩包在网盘里的虚拟路径。
  final String path;

  /// 之前输过的压缩包密码（可空）。
  final String initialPass;

  @override
  ConsumerState<ArchiveBrowsePage> createState() => _ArchiveBrowsePageState();
}

class _ArchiveBrowsePageState extends ConsumerState<ArchiveBrowsePage> {
  var _innerPath = '/';
  var _archivePass = '';
  var _loading = true;
  var _needPassword = false;
  String? _error;
  ArchiveMeta? _meta;
  List<FsFile> _entries = const [];

  String get _title => _basename(widget.path);

  @override
  void initState() {
    super.initState();
    _archivePass = widget.initialPass;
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
      _needPassword = false;
    });
    try {
      var meta = _meta;
      if (meta == null) {
        meta = await client.archiveMeta(
          path: widget.path,
          archivePass: _archivePass,
        );
        _meta = meta;
      }
      final result = await client.archiveList(
        path: widget.path,
        innerPath: _innerPath,
        archivePass: _archivePass,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _entries = result.content;
        _loading = false;
      });
    } on AlistException catch (error) {
      if (!mounted) {
        return;
      }
      // 202：压缩包加密 / 密码错误 —— 让用户输入密码再试
      if (error.statusCode == 202) {
        setState(() {
          _loading = false;
          _needPassword = true;
          _meta = null;
        });
      } else {
        setState(() {
          _loading = false;
          _error = error.message;
        });
      }
    }
  }

  Future<void> _askPassword() async {
    final pass = await _promptPassword();
    if (pass == null || pass.isEmpty) {
      return;
    }
    setState(() {
      _archivePass = pass;
      _meta = null;
    });
    await _load();
  }

  Future<String?> _promptPassword() {
    final controller = TextEditingController();
    return showFloatingDialog<String>(
      context: context,
      child: AlertDialog(
        title: '压缩包密码',
        hasFields: true,
        child: AppTextField(
          controller: controller,
          hint: '输入压缩包密码',
          obscure: true,
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  void _enterDir(FsFile dir) {
    setState(() {
      _innerPath = _joinInner(_innerPath, dir.name);
    });
    unawaited(_load());
  }

  void _goUp() {
    final parent = _parentOf(_innerPath);
    if (parent == null) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _innerPath = parent);
    unawaited(_load());
  }

  String _entryUrl(String name) {
    final meta = _meta;
    final client = ref.read(alistClientProvider);
    if (meta == null || client == null) {
      return '';
    }
    final base = Uri.tryParse(client.resolveUrl(meta.rawUrl));
    if (base == null) {
      return '';
    }
    return base
        .replace(
          queryParameters: {
            ...base.queryParameters,
            'inner': _joinInner(_innerPath, name),
            if (_archivePass.isNotEmpty) 'pass': _archivePass,
            if (meta.sign.isNotEmpty) 'sign': meta.sign,
          },
        )
        .toString();
  }

  Future<void> _openEntry(FsFile file) async {
    final url = _entryUrl(file.name);
    if (url.isEmpty) {
      banner('暂时拿不到下载地址', level: BannerLevel.error);
      return;
    }
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      if (mounted) {
        banner('无法打开浏览器', level: BannerLevel.error);
      }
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
            _buildHeader(context),
            Expanded(child: _buildBody(context)),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final colorScheme = context.colorScheme;
    final meta = _meta;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 16, 8),
      child: Row(
        children: [
          _CircleAction(
            glyph: _innerPath == '/' ? AppGlyphs.arrowBack : AppGlyphs.chevronBack,
            onPressed: _goUp,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.headline
                      .of(context)
                      .copyWith(color: colorScheme.onSurface),
                ),
                Text(
                  _innerPath == '/' ? '压缩包根目录' : _innerPath,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption2
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          if (meta != null && meta.encrypted)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: GlyphIcon(
                AppGlyphs.lock,
                size: 16,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          _CircleAction(glyph: AppGlyphs.refresh, onPressed: _load),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final colorScheme = context.colorScheme;
    if (_loading) {
      return const Center(child: ActivityIndicator.page());
    }
    if (_needPassword) {
      return _CenterHint(
        glyph: AppGlyphs.lock,
        title: '该压缩包已加密',
        detail: '需要密码才能查看里面的内容。',
        actionLabel: '输入密码',
        onAction: _askPassword,
      );
    }
    final error = _error;
    if (error != null) {
      return _CenterHint(
        glyph: AppGlyphs.close,
        title: '打不开这个压缩包',
        detail: error,
        actionLabel: '重试',
        onAction: _load,
      );
    }
    if (_entries.isEmpty) {
      return const _CenterHint(
        glyph: AppGlyphs.archive,
        title: '这个文件夹是空的',
      );
    }
    final meta = _meta;
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 48),
      itemCount: _entries.length + (meta != null && meta.comment.isNotEmpty ? 1 : 0),
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        if (meta != null && meta.comment.isNotEmpty && index == 0) {
          return Container(
            padding: const EdgeInsets.all(12),
            decoration: ShapeDecoration(
              color: SurfaceLevel.card.colorOf(colorScheme),
              shape: AppShape.lg,
            ),
            child: Text(
              meta.comment,
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: colorScheme.onSurfaceVariant),
            ),
          );
        }
        final i = index - (meta != null && meta.comment.isNotEmpty ? 1 : 0);
        final file = _entries[i];
        return _EntryRow(
          file: file,
          onTap: () {
            if (file.isDir) {
              _enterDir(file);
            } else {
              unawaited(_openEntry(file));
            }
          },
        );
      },
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({required this.file, required this.onTap});

  final FsFile file;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: ShapeDecoration(
          color: SurfaceLevel.card.colorOf(colorScheme),
          shape: AppShape.lg,
        ),
        child: Row(
          children: [
            FileTypeIcon(
              type: file.type,
              isDir: file.isDir,
              size: 34,
              extension: file.extension,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    file.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.listTitleStyle,
                  ),
                  Text(
                    file.isDir ? '文件夹' : formatBytes(file.size),
                    style: AppTextStyle.caption2
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            GlyphIcon(
              file.isDir ? AppGlyphs.chevronForward : AppGlyphs.download,
              size: 16,
              color: colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

class _CenterHint extends StatelessWidget {
  const _CenterHint({
    required this.glyph,
    required this.title,
    this.detail,
    this.actionLabel,
    this.onAction,
  });

  final Glyph glyph;
  final String title;
  final String? detail;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final detailText = detail;
    final label = actionLabel;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 88,
              height: 88,
              decoration: ShapeDecoration(
                color: colorScheme.primary.withValues(alpha: 0.1),
                shape: AppShape.all(26),
              ),
              child: GlyphIcon(glyph, size: 38, color: colorScheme.primary),
            ),
            const SizedBox(height: 18),
            Text(
              title,
              style: AppTextStyle.title3
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
            ),
            if (detailText != null) ...[
              const SizedBox(height: 6),
              Text(
                detailText,
                textAlign: TextAlign.center,
                style: context.listSubtitleStyle,
              ),
            ],
            if (label != null && onAction != null) ...[
              const SizedBox(height: 16),
              SizedBox(
                width: 140,
                child: FilledButton(onPressed: onAction, child: Text(label)),
              ),
            ],
          ],
        ),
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
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          color: SurfaceLevel.block.colorOf(colorScheme),
          shape: AppShape.full,
        ),
        child: GlyphIcon(glyph, size: 16, color: colorScheme.onSurface),
      ),
    );
  }
}

String _basename(String path) {
  final trimmed = path.endsWith('/') && path.length > 1
      ? path.substring(0, path.length - 1)
      : path;
  final index = trimmed.lastIndexOf('/');
  return index <= 0 ? trimmed : trimmed.substring(index + 1);
}

String _joinInner(String base, String name) {
  if (base == '/' || base.isEmpty) {
    return '/$name';
  }
  return base.endsWith('/') ? '$base$name' : '$base/$name';
}

String? _parentOf(String inner) {
  if (inner == '/' || inner.isEmpty) {
    return null;
  }
  final trimmed = inner.endsWith('/') ? inner.substring(0, inner.length - 1) : inner;
  final index = trimmed.lastIndexOf('/');
  return index <= 0 ? '/' : trimmed.substring(0, index);
}
