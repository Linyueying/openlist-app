import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../api/alist_client.dart';
import '../icons/app_glyphs.dart';
import '../providers/app_providers.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_text_field.dart';

/// 分享编辑页：新建与编辑共用（替代原来的弹窗）。
///
/// 为什么做成整页：分享涉及提取码、有效期、访问次数、备注和内容清单，
/// 挤在一列弹窗里既难填也难校对；整页还能把「要分享哪些文件」直接列出来。
/// 新建走 `/api/share/create`，编辑走 `/api/share/update`，成功后 pop 回结果。
class ShareEditorPage extends ConsumerStatefulWidget {
  const ShareEditorPage({super.key, this.initialFiles = const [], this.share});

  /// 新建：要分享的虚拟路径列表（来自文件页）。
  final List<String> initialFiles;

  /// 编辑：现有分享；非空即编辑模式。
  final AlistSharing? share;

  @override
  ConsumerState<ShareEditorPage> createState() => _ShareEditorPageState();
}

class _ShareEditorPageState extends ConsumerState<ShareEditorPage> {
  final _password = TextEditingController();
  final _remark = TextEditingController();

  /// 有效期选择：0=永久，正数=天数，-1=保持当前到期（仅编辑）。
  var _days = 7;
  var _maxAccessed = 0;
  var _saving = false;

  bool get _isEdit => widget.share != null;

  List<String> get _files =>
      _isEdit ? widget.share!.files : widget.initialFiles;

  @override
  void initState() {
    super.initState();
    final share = widget.share;
    if (share != null) {
      _password.text = share.password;
      _remark.text = share.remark;
      // 编辑时默认「保持当前到期」，避免手滑把有效期改掉
      _days = share.expires == null ? 0 : -1;
      _maxAccessed = share.maxAccessed;
    }
  }

  @override
  void dispose() {
    _password.dispose();
    _remark.dispose();
    super.dispose();
  }

  DateTime? _resolveExpires() {
    if (_isEdit && _days == -1) {
      return widget.share!.expires;
    }
    if (_days <= 0) {
      return null;
    }
    return DateTime.now().add(Duration(days: _days));
  }

  Future<void> _save() async {
    if (_saving) {
      return;
    }
    if (_files.isEmpty) {
      banner('没有可分享的内容', level: BannerLevel.error);
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      banner('尚未登录', level: BannerLevel.error);
      return;
    }
    setState(() => _saving = true);
    try {
      final share = widget.share;
      final result = share == null
          ? await client.createSharing(
              files: _files,
              password: _password.text.trim(),
              expires: _resolveExpires(),
              maxAccessed: _maxAccessed,
              remark: _remark.text.trim(),
            )
          : await client.updateSharing(
              id: share.id,
              files: _files,
              password: _password.text.trim(),
              expires: _resolveExpires(),
              maxAccessed: _maxAccessed,
              disabled: share.disabled,
              remark: _remark.text.trim(),
              readme: share.readme,
              header: share.header,
            );
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(result);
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
                  _isEdit ? '编辑分享' : '新建分享',
                  style: AppTextStyle.headline
                      .of(context)
                      .copyWith(color: colorScheme.onSurface),
                ),
                if (_isEdit)
                  Text(
                    '/@s/${widget.share!.id}',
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
                      _isEdit ? '保存' : '创建',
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
    final share = widget.share;
    final expiryOptions = <(int, String)>[
      if (share != null && share.expires != null) (-1, '保持当前'),
      (0, '永久'),
      (1, '1 天'),
      (7, '7 天'),
      (30, '30 天'),
    ];
    final accessOptions = <(int, String)>[
      (0, '不限'),
      (10, '10 次'),
      (100, '100 次'),
      if (!const [0, 10, 100].contains(_maxAccessed))
        (_maxAccessed, '$_maxAccessed 次'),
    ];
    final fileRows = <Widget>[];
    for (var i = 0; i < _files.length; i++) {
      if (i > 0) {
        fileRows.add(const SizedBox(height: 8));
      }
      fileRows.add(
        Row(
          children: [
            GlyphIcon(
              AppGlyphs.file,
              size: 15,
              color: colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _files[i],
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: colorScheme.onSurface),
              ),
            ),
          ],
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 48),
      children: [
        _SectionTitle(title: '分享内容（${_files.length} 项）'),
        const SizedBox(height: 8),
        _Card(
          children: [
            if (_files.isEmpty)
              Text(
                '没有可分享的内容',
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: colorScheme.error),
              )
            else
              ...fileRows,
          ],
        ),
        const SizedBox(height: 18),
        _SectionTitle(title: '访问设置'),
        const SizedBox(height: 8),
        _Card(
          children: [
            AppTextField(
              controller: _password,
              label: '提取码',
              hint: '留空则无需密码',
            ),
            const SizedBox(height: 12),
            AppTextField(
              controller: _remark,
              label: '备注',
              hint: '给自己看的说明（可选）',
            ),
          ],
        ),
        const SizedBox(height: 18),
        _SectionTitle(title: '有效期'),
        const SizedBox(height: 8),
        _Card(
          children: [
            _OptionRow<int>(
              values: expiryOptions,
              selected: _days,
              onSelected: (value) => setState(() => _days = value),
            ),
          ],
        ),
        const SizedBox(height: 18),
        _SectionTitle(title: '访问次数'),
        const SizedBox(height: 8),
        _Card(
          children: [
            _OptionRow<int>(
              values: accessOptions,
              selected: _maxAccessed,
              onSelected: (value) => setState(() => _maxAccessed = value),
            ),
          ],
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

/// 一行可选项（有效期 / 访问次数），选中项高亮。
class _OptionRow<T> extends StatelessWidget {
  const _OptionRow({
    required this.values,
    required this.selected,
    required this.onSelected,
  });

  final List<(T, String)> values;
  final T selected;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final (value, text) in values)
          PressRegion(
            onTap: () => onSelected(value),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: ShapeDecoration(
                color: value == selected
                    ? colorScheme.primary
                    : SurfaceLevel.block.colorOf(colorScheme),
                shape: AppShape.full,
              ),
              child: Text(
                text,
                style: AppTextStyle.caption2.of(context).copyWith(
                  color: value == selected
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
