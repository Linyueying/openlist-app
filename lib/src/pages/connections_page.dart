import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../api/alist_client.dart';
import '../api/media_api.dart';
import '../icons/app_glyphs.dart';
import '../providers/app_providers.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_text_field.dart';
import '../widgets/motion.dart';
import '../widgets/refresh_action.dart';

/// 外部播放器 / 挂载中心。
///
/// 三件事放一起，因为它们回答的是同一个问题：
/// 「怎么让别的 App 用上我这个 OpenList？」
///
/// 1. **媒体应用密钥** —— Infuse、Symfonium、MoviePilot 走 Emby / Subsonic
///    协议连 OpenList 时，用这里签发的 key 代替账号密码。
///    这也是 Emby / Subsonic 网关在**客户端侧**的真实落点：
///    网关本身跑在服务端，客户端能做的是签发与撤销凭据。
/// 2. **WebDAV** —— 系统文件管理器 / 播放器挂载用。
/// 3. **S3** —— 少数工具支持，一并给出。
///
/// 这些地址都不是 API 查询出来的，而是站点根 + 固定路径，
/// 所以这里直接拼给用户看，不额外打请求。
class ConnectionsPage extends ConsumerStatefulWidget {
  const ConnectionsPage({super.key});

  @override
  ConsumerState<ConnectionsPage> createState() => _ConnectionsPageState();
}

class _ConnectionsPageState extends ConsumerState<ConnectionsPage> {
  List<MediaAppKey> _keys = const [];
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
      final keys = await client.listMediaAppKeys();
      if (!mounted) {
        return;
      }
      setState(() {
        _keys = keys;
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

  Future<void> _create() async {
    final controller = TextEditingController();
    final name = await showFloatingDialog<String>(
      context: context,
      child: AlertDialog(
        title: '新建应用密钥',
        hasFields: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('创建'),
          ),
        ],
        child: AppTextField(controller: controller, hint: '备注名，例如 Infuse'),
      ),
    );
    if (name == null || !mounted) {
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      final created = await client.createMediaAppKey(
        name: name.trim().isEmpty ? 'Media Key' : name.trim(),
      );
      await _load();
      if (!mounted) {
        return;
      }
      if (created.isFresh) {
        await _showPlainKey(created);
      }
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  /// 明文密钥只此一次可见，必须让用户看到并复制走。
  Future<void> _showPlainKey(MediaAppKey key) async {
    await showFloatingDialog<void>(
      context: context,
      child: AlertDialog(
        title: '密钥已创建',
        actions: [
          Builder(
            builder: (dialogContext) => TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: key.plainKey));
                if (dialogContext.mounted) {
                  Navigator.of(dialogContext).pop();
                }
                banner('密钥已复制');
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            SelectableText(
              key.plainKey,
              style: AppTextStyle.footnote.of(context),
            ),
            const SizedBox(height: 10),
            Text(
              '关闭后无法再次查看，只能重新创建。',
              style: AppTextStyle.caption2
                  .of(context)
                  .copyWith(color: context.colorScheme.error),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _delete(MediaAppKey key) async {
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: '删除密钥',
        destructive: true,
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
        child: Text(
          '用 ${key.label} 的客户端会立即失效。',
          style: AppTextStyle.footnote.of(context),
        ),
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      await client.deleteMediaAppKey(key.id);
      await _load();
      if (mounted) {
        banner('已删除');
      }
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  Future<void> _copy(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      banner('$label 已复制');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final client = ref.read(alistClientProvider);
    final base = client?.baseUrl ?? '';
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
                      '外部连接',
                      style: AppTextStyle.headline
                          .of(context)
                          .copyWith(color: colorScheme.onSurface),
                    ),
                  ),
                  RefreshAction(onRefresh: _load),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
                children: [
                  _SectionTitle(title: '挂载地址'),
                  _InfoRow(
                    label: 'WebDAV',
                    value: base.isEmpty ? '—' : '$base/dav',
                    onCopy: base.isEmpty
                        ? null
                        : () => _copy('$base/dav', 'WebDAV 地址'),
                  ),
                  _InfoRow(
                    label: 'S3',
                    value: base.isEmpty ? '—' : '$base/s3',
                    onCopy: base.isEmpty
                        ? null
                        : () => _copy('$base/s3', 'S3 地址'),
                  ),
                  _InfoRow(
                    label: 'Emby / Subsonic',
                    value: base.isEmpty ? '—' : base,
                    onCopy: base.isEmpty ? null : () => _copy(base, '服务器地址'),
                  ),
                  const SizedBox(height: 6),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      'WebDAV / S3 用 OpenList 的账号密码登录；'
                      'Emby / Subsonic 用下面签发的应用密钥。'
                      '这两类入口需要在服务端后台开启。',
                      style: AppTextStyle.caption2
                          .of(context)
                          .copyWith(
                            color: colorScheme.onSurfaceVariant,
                            height: 1.5,
                          ),
                    ),
                  ),
                  const SizedBox(height: 22),
                  Row(
                    children: [
                      Expanded(child: _SectionTitle(title: '媒体应用密钥')),
                      PressRegion(
                        onTap: _create,
                        child: Text(
                          '新建',
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(color: colorScheme.primary),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ..._buildKeys(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildKeys() {
    final colorScheme = context.colorScheme;
    if (_loading) {
      return const [
        Padding(
          padding: EdgeInsets.symmetric(vertical: 24),
          child: Center(child: ActivityIndicator.page()),
        ),
      ];
    }
    final error = _error;
    if (error != null) {
      return [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: ShapeDecoration(
            color: SurfaceLevel.card.colorOf(colorScheme),
            shape: AppShape.lg,
          ),
          child: Text(
            error,
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: colorScheme.error),
          ),
        ),
      ];
    }
    if (_keys.isEmpty) {
      return [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: ShapeDecoration(
            color: SurfaceLevel.card.colorOf(colorScheme),
            shape: AppShape.lg,
          ),
          child: Text(
            '还没有密钥。Infuse、Symfonium、MoviePilot 这类客户端'
            '可以用密钥代替账号密码。',
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: colorScheme.onSurfaceVariant, height: 1.5),
          ),
        ),
      ];
    }
    return [
      for (final (index, key) in _keys.indexed)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: StaggeredFadeIn(
            index: index,
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: ShapeDecoration(
                color: SurfaceLevel.card.colorOf(colorScheme),
                shape: AppShape.md,
              ),
              child: Row(
                children: [
                  GlyphIcon(
                    AppGlyphs.lock,
                    size: 17,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          key.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: colorScheme.onSurface),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${key.prefix}… · ${key.lastUsedLabel}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.caption2
                              .of(context)
                              .copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  PressRegion(
                    onTap: () => _delete(key),
                    child: Text(
                      '删除',
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(color: colorScheme.error),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
    ];
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 4),
      child: Text(
        title,
        style: AppTextStyle.subheadline
            .of(context)
            .copyWith(color: context.colorScheme.onSurface),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value, this.onCopy});

  final String label;
  final String value;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: ShapeDecoration(
          color: SurfaceLevel.card.colorOf(colorScheme),
          shape: AppShape.md,
        ),
        child: Row(
          children: [
            SizedBox(
              width: 108,
              child: Text(
                label,
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: colorScheme.onSurfaceVariant),
              ),
            ),
            Expanded(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: colorScheme.onSurface),
              ),
            ),
            if (onCopy != null)
              PressRegion(
                onTap: onCopy,
                child: Padding(
                  padding: const EdgeInsets.only(left: 8),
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
