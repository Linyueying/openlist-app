import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../api/alist_client.dart';
import '../icons/app_glyphs.dart';
import '../providers/app_providers.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_text_field.dart';

/// 批量重命名：一次给多个文件/文件夹按规则改名。
///
/// 对应 `handles.BatchRenameReq`（`POST /api/fs/batch_rename`）：
/// `src_dir` + `rename_objects:[{src_name,new_name}]`，服务端逐条 fs.Rename。
/// 三种规则：查找替换 / 加前后缀 / 序号，前端先算好每一条的最终名字再提交。
class BatchRenamePage extends ConsumerStatefulWidget {
  const BatchRenamePage({
    super.key,
    required this.srcDir,
    required this.files,
  });

  final String srcDir;
  final List<FsFile> files;

  @override
  ConsumerState<BatchRenamePage> createState() => _BatchRenamePageState();
}

class _BatchRenamePageState extends ConsumerState<BatchRenamePage> {
  final _find = TextEditingController();
  final _replace = TextEditingController();
  final _prefix = TextEditingController();
  final _suffix = TextEditingController();
  final _pattern = TextEditingController();
  final _start = TextEditingController(text: '1');

  var _mode = 0;
  var _saving = false;

  static const _modeLabels = ['查找替换', '加前后缀', '序号'];

  @override
  void dispose() {
    _find.dispose();
    _replace.dispose();
    _prefix.dispose();
    _suffix.dispose();
    _pattern.dispose();
    _start.dispose();
    super.dispose();
  }

  /// 拆出主名与扩展名（文件夹不拆）。
  (String, String) _split(FsFile file) {
    if (file.isDir) {
      return (file.name, '');
    }
    final dot = file.name.lastIndexOf('.');
    if (dot <= 0 || dot == file.name.length - 1) {
      return (file.name, '');
    }
    return (file.name.substring(0, dot), file.name.substring(dot));
  }

  String _newName(FsFile file, int index) {
    final (base, ext) = _split(file);
    if (_mode == 0) {
      final find = _find.text;
      final next = find.isEmpty ? base : base.replaceAll(find, _replace.text);
      return '$next$ext';
    }
    if (_mode == 1) {
      return '${_prefix.text}$base${_suffix.text}$ext';
    }
    final head = _pattern.text.isEmpty ? base : _pattern.text;
    final start = int.tryParse(_start.text.trim()) ?? 1;
    final seq = (start + index).toString().padLeft(3, '0');
    return '$head$seq$ext';
  }

  List<String> _errors() {
    final errors = <String>[];
    final targets = <String>[];
    for (var i = 0; i < widget.files.length; i++) {
      final next = _newName(widget.files[i], i).trim();
      if (next.isEmpty) {
        errors.add('「${widget.files[i].name}」改完是空名字');
      }
      if (next.contains('/')) {
        errors.add('「${widget.files[i].name}」的新名字里不能有 /');
      }
      targets.add(next);
    }
    final seen = <String>{};
    for (final name in targets) {
      if (!seen.add(name)) {
        errors.add('有重名：$name');
        break;
      }
    }
    return errors;
  }

  Future<void> _save() async {
    if (_saving) {
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      banner('尚未登录', level: BannerLevel.error);
      return;
    }
    final errors = _errors();
    if (errors.isNotEmpty) {
      banner(errors.first, level: BannerLevel.error);
      return;
    }
    final renames = <String, String>{};
    for (var i = 0; i < widget.files.length; i++) {
      final file = widget.files[i];
      final next = _newName(file, i).trim();
      if (next != file.name) {
        renames[file.name] = next;
      }
    }
    if (renames.isEmpty) {
      banner('没有需要改名的项目');
      return;
    }
    setState(() => _saving = true);
    try {
      await client.batchRename(srcDir: widget.srcDir, renames: renames);
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
    } on AlistException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _saving = false);
      banner(error.message, level: BannerLevel.error);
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 16, 8),
      child: Row(
        children: [
          _CircleAction(
            glyph: AppGlyphs.arrowBack,
            onPressed: () => Navigator.of(context).pop(),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '批量重命名',
                  style: AppTextStyle.headline
                      .of(context)
                      .copyWith(color: colorScheme.onSurface),
                ),
                Text(
                  '共 ${widget.files.length} 项',
                  style: AppTextStyle.caption2
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          PressRegion(
            onTap: _saving ? null : () => unawaited(_save()),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
              decoration: ShapeDecoration(
                color: _saving
                    ? colorScheme.primary.withValues(alpha: 0.45)
                    : colorScheme.primary,
                shape: AppShape.full,
              ),
              child: _saving
                  ? SizedBox.square(
                      dimension: 16,
                      child: ActivityIndicator(
                        size: 16,
                        color: colorScheme.onPrimary,
                      ),
                    )
                  : Text(
                      '重命名',
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(
                            color: colorScheme.onPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final colorScheme = context.colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 48),
      children: [
        _SectionTitle(title: '规则'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (var i = 0; i < _modeLabels.length; i++)
              _Chip(
                label: _modeLabels[i],
                selected: _mode == i,
                onTap: () => setState(() => _mode = i),
              ),
          ],
        ),
        const SizedBox(height: 12),
        _Card(children: _ruleFields(context)),
        const SizedBox(height: 18),
        _SectionTitle(title: '预览'),
        const SizedBox(height: 8),
        _Card(
          children: [
            for (var i = 0; i < widget.files.length; i++) ...[
              if (i > 0) const SizedBox(height: 10),
              _PreviewRow(
                oldName: widget.files[i].name,
                newName: _newName(widget.files[i], i),
              ),
            ],
          ],
        ),
      ],
    );
  }

  List<Widget> _ruleFields(BuildContext context) {
    switch (_mode) {
      case 0:
        return [
          AppTextField(
            controller: _find,
            label: '查找',
            hint: '要替换的文字',
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          AppTextField(
            controller: _replace,
            label: '替换为',
            hint: '留空表示删除',
            onChanged: (_) => setState(() {}),
          ),
        ];
      case 1:
        return [
          AppTextField(
            controller: _prefix,
            label: '前缀',
            hint: '加在原名前面',
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          AppTextField(
            controller: _suffix,
            label: '后缀',
            hint: '加在扩展名前',
            onChanged: (_) => setState(() {}),
          ),
        ];
      default:
        return [
          AppTextField(
            controller: _pattern,
            label: '名称前缀',
            hint: '留空则沿用原名',
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          AppTextField(
            controller: _start,
            label: '起始序号',
            hint: '例如 1',
            keyboardType: TextInputType.number,
            onChanged: (_) => setState(() {}),
          ),
        ];
    }
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: ShapeDecoration(
          color: selected ? colorScheme.primary : SurfaceLevel.block.colorOf(colorScheme),
          shape: AppShape.full,
        ),
        child: Text(
          label,
          style: AppTextStyle.caption2.of(context).copyWith(
            color: selected ? colorScheme.onPrimary : colorScheme.onSurface,
          ),
        ),
      ),
    );
  }
}

class _PreviewRow extends StatelessWidget {
  const _PreviewRow({required this.oldName, required this.newName});

  final String oldName;
  final String newName;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final changed = oldName != newName;
    return Row(
      children: [
        Expanded(
          child: Text(
            oldName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ),
        const SizedBox(width: 6),
        GlyphIcon(
          AppGlyphs.chevronForward,
          size: 14,
          color: colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            newName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.caption1.of(context).copyWith(
              color: changed ? colorScheme.primary : colorScheme.onSurfaceVariant,
              fontWeight: changed ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ],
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

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Text(
      title,
      style: AppTextStyle.caption1.of(context).copyWith(
        color: context.colorScheme.onSurfaceVariant,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(context.colorScheme),
        shape: AppShape.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }
}
