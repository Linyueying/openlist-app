import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/alist_client.dart';
import '../icons/app_glyphs.dart';
import '../providers/app_providers.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_text_field.dart';
import '../widgets/file_visuals.dart';
import '../widgets/motion.dart';
import '../widgets/refresh_action.dart';
import 'share_browse_page.dart';
import 'share_editor_page.dart';

/// 分享管理页：列出、创建、启停、删除分享。
///
/// 对应 `/api/share/*`。管理员能看全站，普通用户只看自己的 ——
/// 这个分流在服务端做，客户端不需要判断。
class SharePage extends ConsumerStatefulWidget {
  const SharePage({super.key, this.initialFiles = const []});

  /// 从文件页带过来的要分享的路径，非空时进来直接弹创建框。
  final List<String> initialFiles;

  @override
  ConsumerState<SharePage> createState() => _SharePageState();
}

class _SharePageState extends ConsumerState<SharePage> {
  List<AlistSharing> _shares = const [];
  var _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    if (widget.initialFiles.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_create(widget.initialFiles));
        }
      });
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
      final result = await client.listSharings(perPage: 0);
      if (!mounted) {
        return;
      }
      setState(() {
        _shares = result.content;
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

  Future<void> _create(List<String> files) async {
    final share = await Navigator.of(context).push<AlistSharing>(
      pageRoute<AlistSharing>(
        (_) => ShareEditorPage(initialFiles: files),
        name: 'share-editor',
      ),
    );
    if (share == null || !mounted) {
      return;
    }
    banner('分享已创建');
    await _load();
    if (mounted) {
      await _showResult(share);
    }
  }

  Future<void> _edit(AlistSharing share) async {
    final updated = await Navigator.of(context).push<AlistSharing>(
      pageRoute<AlistSharing>(
        (_) => ShareEditorPage(share: share),
        name: 'share-editor',
      ),
    );
    if (updated == null || !mounted) {
      return;
    }
    banner('分享已更新');
    await _load();
  }

  Future<void> _showResult(AlistSharing share) async {
    if (!mounted) {
      return;
    }
    final client = ref.read(alistClientProvider);
    final url =
        client?.sharingWebUrl(shareId: share.id, password: share.password) ??
        share.id;
    await showFloatingDialog<void>(
      context: context,
      child: AlertDialog(
        title: '分享已创建',
        child: SelectableText(url, style: AppTextStyle.footnote.of(context)),
        actions: [
          Builder(
            builder: (dialogContext) => TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: url));
                // 用对话框自己的 context 收尾，避开「跨 await 用旧 context」
                if (dialogContext.mounted) {
                  Navigator.of(dialogContext).pop();
                }
                banner('链接已复制');
              },
              child: const Text('复制'),
            ),
          ),
          Builder(
            builder: (dialogContext) => FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('完成'),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _toggle(AlistSharing share) async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      await client.setShareEnabled(share.id, enabled: share.disabled);
      await _load();
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  Future<void> _delete(AlistSharing share) async {
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: '删除分享',
        destructive: true,
        child: const Text('删除后这个链接立即失效，网盘里的文件不受影响。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      await client.deleteSharing(share.id);
      await _load();
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  Future<void> _copyLink(AlistSharing share) async {
    final client = ref.read(alistClientProvider);
    final url =
        client?.sharingWebUrl(shareId: share.id, password: share.password) ??
        share.id;
    await Clipboard.setData(ClipboardData(text: url));
    if (mounted) {
      banner('链接已复制');
    }
  }

  Future<void> _openLink(AlistSharing share) async {
    final client = ref.read(alistClientProvider);
    final url =
        client?.sharingWebUrl(shareId: share.id, password: share.password) ??
        share.id;
    final uri = Uri.tryParse(url);
    if (uri == null) {
      return;
    }
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication) &&
        mounted) {
      banner('无法打开浏览器');
    }
  }

  /// 粘贴别人的分享链接，在 App 内以游客身份浏览（只读）。
  Future<void> _openShareByLink() async {
    final input = await showFloatingDialog<String>(
      context: context,
      child: const _OpenShareDialog(),
    );
    if (input == null || input.trim().isEmpty) {
      return;
    }
    final parsed = _parseShareLink(input);
    if (parsed == null) {
      banner(
        '链接格式不对，示例：https://站点/@s/分享ID?pwd=提取码',
        level: BannerLevel.error,
      );
      return;
    }
    if (!mounted) {
      return;
    }
    await Navigator.of(context).push(
      pageRoute<void>(
        (_) => ShareBrowsePage(
          baseUrl: parsed.baseUrl,
          shareId: parsed.shareId,
          initialPassword: parsed.password,
        ),
        name: 'share-browse',
      ),
    );
  }

  /// 解析分享链接：站点/@s/分享ID?pwd=提取码（老链接的 /s/ 也兼容）。
  /// 站点可能部署在子路径下，所以 baseUrl 要带上 /@s/ 之前的路径前缀。
  ({String baseUrl, String shareId, String password})? _parseShareLink(
    String input,
  ) {
    final uri = Uri.tryParse(input.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return null;
    }
    final segments = uri.pathSegments;
    // OpenList 现在的分享路由是 /@s/{id}；老链接仍是 /s/{id}，两种都认。
    var idIndex = segments.indexOf('@s');
    if (idIndex < 0) {
      idIndex = segments.indexOf('s');
    }
    if (idIndex < 0 || idIndex >= segments.length - 1) {
      return null;
    }
    final shareId = segments[idIndex + 1];
    if (shareId.isEmpty) {
      return null;
    }
    final prefix = segments.sublist(0, idIndex);
    var baseUrl = uri.scheme + '://' + uri.authority;
    if (prefix.isNotEmpty) {
      baseUrl = baseUrl + '/' + prefix.join('/');
    }
    final password =
        uri.queryParameters['pwd'] ?? uri.queryParameters['password'] ?? '';
    return (baseUrl: baseUrl, shareId: shareId, password: password);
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
                      '我的分享',
                      style: AppTextStyle.headline
                          .of(context)
                          .copyWith(color: colorScheme.onSurface),
                    ),
                  ),
                  _CircleAction(
                    glyph: AppGlyphs.externalLink,
                    onPressed: _openShareByLink,
                  ),
                  const SizedBox(width: 8),
                  RefreshAction(onRefresh: _load),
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
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              GlyphIcon(
                AppGlyphs.close,
                size: 34,
                color: context.colorScheme.error,
              ),
              const SizedBox(height: 12),
              Text(
                error,
                textAlign: TextAlign.center,
                style: context.listSubtitleStyle,
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: 120,
                child: FilledButton(onPressed: _load, child: const Text('重试')),
              ),
            ],
          ),
        ),
      );
    }
    if (_shares.isEmpty) {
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
                  color: context.colorScheme.primary.withValues(alpha: 0.1),
                  shape: AppShape.all(26),
                ),
                child: GlyphIcon(
                  AppGlyphs.externalLink,
                  size: 38,
                  color: context.colorScheme.primary,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                '还没有分享',
                style: AppTextStyle.title3
                    .of(context)
                    .copyWith(color: context.colorScheme.onSurface),
              ),
              const SizedBox(height: 6),
              Text(
                '在文件页长按任意文件或文件夹，\n选择「分享」即可生成链接。',
                textAlign: TextAlign.center,
                style: context.listSubtitleStyle,
              ),
            ],
          ),
        ),
      );
    }
    // prism_ui 没有下拉刷新组件，项目也关掉了 material，
    // 刷新入口就是右上角那颗按钮。
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
      itemCount: _shares.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) => StaggeredFadeIn(
        index: index,
        child: _ShareCard(
          share: _shares[index],
          onToggle: () => _toggle(_shares[index]),
          onCopy: () => _copyLink(_shares[index]),
          onOpen: () => _openLink(_shares[index]),
          onEdit: () => _edit(_shares[index]),
          onDelete: () => _delete(_shares[index]),
        ),
      ),
    );
  }
}

class _ShareCard extends StatelessWidget {
  const _ShareCard({
    required this.share,
    required this.onToggle,
    required this.onCopy,
    required this.onOpen,
    required this.onEdit,
    required this.onDelete,
  });

  final AlistSharing share;
  final VoidCallback onToggle;
  final VoidCallback onCopy;
  final VoidCallback onOpen;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final usable = share.isUsable;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(colorScheme),
        shape: AppShape.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              FileTypeIcon(
                type:
                    share.files.length == 1 && !share.files.first.endsWith('/')
                    ? 0
                    : 1,
                isDir: share.files.length > 1,
                size: 38,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      share.remark.isEmpty ? share.title : share.remark,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.listTitleStyle,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        share.stateLabel,
                        share.expiresLabel,
                        if (share.password.isNotEmpty) '有提取码',
                        share.maxAccessed > 0
                            ? '已访问 ' +
                                  share.accessed.toString() +
                                  ' / ' +
                                  share.maxAccessed.toString()
                            : share.accessed.toString() + ' 次访问',
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(
                            color: usable
                                ? colorScheme.onSurfaceVariant
                                : colorScheme.error,
                          ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              _MiniIcon(
                glyph: AppGlyphs.copy,
                onPressed: onCopy,
                tooltip: '复制链接',
              ),
              _MiniIcon(
                glyph: AppGlyphs.externalLink,
                onPressed: onOpen,
                tooltip: '打开',
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  '/@s/${share.id}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption2
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ),
              PressRegion(
                onTap: onEdit,
                child: Text(
                  '编辑',
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: colorScheme.primary),
                ),
              ),
              const SizedBox(width: 16),
              PressRegion(
                onTap: onToggle,
                child: Text(
                  share.disabled ? '启用' : '停用',
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: colorScheme.primary),
                ),
              ),
              const SizedBox(width: 16),
              PressRegion(
                onTap: onDelete,
                child: Text(
                  '删除',
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: colorScheme.error),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MiniIcon extends StatelessWidget {
  const _MiniIcon({required this.glyph, required this.onPressed, this.tooltip});

  final Glyph glyph;
  final VoidCallback onPressed;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    return PressRegion(
      onTap: onPressed,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: GlyphIcon(
          glyph,
          size: 17,
          color: context.colorScheme.onSurfaceVariant,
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

/// 「打开分享链接」输入框：粘贴别人的分享链接。
class _OpenShareDialog extends StatefulWidget {
  const _OpenShareDialog();

  @override
  State<_OpenShareDialog> createState() => _OpenShareDialogState();
}

class _OpenShareDialogState extends State<_OpenShareDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: '打开分享链接',
      hasFields: true,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop<String>(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.of(context).pop<String>(_controller.text.trim()),
          child: const Text('打开'),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppTextField(
            controller: _controller,
            hint: 'https://站点/@s/分享ID?pwd=提取码',
            autofocus: true,
            leading: AppGlyphs.externalLink,
          ),
          const SizedBox(height: 8),
          Text(
            '支持粘贴别人发来的 OpenList 分享链接',
            style: AppTextStyle.caption2
                .of(context)
                .copyWith(color: context.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

