import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../api/alist_client.dart';
import '../icons/app_glyphs.dart';
import '../providers/offline_provider.dart';
import '../providers/transfer_providers.dart';
import '../theme/preferences.dart';
import '../utils/open_file.dart';
import '../widgets/app_feedback.dart';
import '../widgets/file_visuals.dart';
import '../widgets/motion.dart';

/// 离线文件：被固定到本机、断网也能打开的内容。
///
/// 清单由 [offlineProvider] 维护；下载复用传输队列（offline 落私有目录）。
/// 这里只做「看占用 / 打开 / 重新下载 / 删除」。
class OfflinePage extends ConsumerWidget {
  const OfflinePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = ref.watch(offlineProvider);
    final colorScheme = context.colorScheme;
    final totalBytes = entries
        .where((entry) => entry.isReady)
        .fold<int>(0, (sum, entry) => sum + entry.size);
    final ready = entries.where((entry) => entry.isReady).length;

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
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '离线文件',
                          style: AppTextStyle.headline
                              .of(context)
                              .copyWith(color: colorScheme.onSurface),
                        ),
                        Text(
                          entries.isEmpty
                              ? '把文件固定到本机，断网也能打开'
                              : '已就绪 ' +
                                    ready.toString() +
                                    ' / ' +
                                    entries.length.toString() +
                                    ' 个 · ' +
                                    formatBytes(totalBytes),
                          style: AppTextStyle.caption2
                              .of(context)
                              .copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  if (entries.isNotEmpty)
                    _CircleAction(
                      glyph: AppGlyphs.trash,
                      onPressed: () => _confirmClear(context, ref),
                    ),
                ],
              ),
            ),
            Expanded(
              child: entries.isEmpty
                  ? StaggeredFadeIn(
                      index: 0,
                      child: const _EmptyOffline(),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
                      itemCount: entries.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (context, index) => StaggeredFadeIn(
                        index: index,
                        child: _OfflineCard(
                          entry: entries[index],
                          onOpen: () => _open(context, entries[index]),
                          onRetry: () => _retry(context, ref, entries[index]),
                          onDelete: () =>
                              _delete(context, ref, entries[index]),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _open(BuildContext context, OfflineEntry entry) async {
    if (!entry.isReady) {
      banner('还没下载完成', level: BannerLevel.error);
      return;
    }
    final opened = await openWithSystem(
      entry.localPath,
      mime: mimeTypeOf(entry.name),
    );
    if (!opened && context.mounted) {
      banner('没有能打开该文件的应用', level: BannerLevel.error);
    }
  }

  Future<void> _retry(
    BuildContext context,
    WidgetRef ref,
    OfflineEntry entry,
  ) async {
    final file = FsFile(
      name: entry.name,
      path: entry.path,
      size: entry.size,
      isDir: false,
      modified: null,
      type: entry.type,
      thumb: '',
    );
    ref.read(offlineProvider.notifier).pin(
      path: entry.path,
      name: entry.name,
      size: entry.size,
      type: entry.type,
    );
    await ref.read(transferProvider.notifier).enqueueDownload(file, offline: true);
    if (context.mounted) {
      banner('已重新加入离线下载');
    }
  }

  Future<void> _delete(
    BuildContext context,
    WidgetRef ref,
    OfflineEntry entry,
  ) async {
    ref.read(offlineProvider.notifier).unpin(entry.path);
    if (entry.localPath.isNotEmpty) {
      try {
        final file = File(entry.localPath);
        if (await file.exists()) {
          await file.delete();
        }
      } on Object {
        // 本地删不掉不影响移除清单
      }
    }
    if (context.mounted) {
      banner('已移除离线文件');
    }
  }

  Future<void> _confirmClear(BuildContext context, WidgetRef ref) async {
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: '清空离线文件',
        destructive: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清空'),
          ),
        ],
        child: const Text('会移除清单并删除本机副本，网盘上的原文件不受影响。'),
      ),
    );
    if (confirmed != true) {
      return;
    }
    final entries = ref.read(offlineProvider).toList();
    ref.read(offlineProvider.notifier).clear();
    for (final entry in entries) {
      if (entry.localPath.isEmpty) {
        continue;
      }
      try {
        final file = File(entry.localPath);
        if (await file.exists()) {
          await file.delete();
        }
      } on Object {
        // 忽略单个删除失败
      }
    }
    if (context.mounted) {
      banner('已清空离线文件');
    }
  }
}

class _OfflineCard extends StatelessWidget {
  const _OfflineCard({
    required this.entry,
    required this.onOpen,
    required this.onRetry,
    required this.onDelete,
  });

  final OfflineEntry entry;
  final VoidCallback onOpen;
  final VoidCallback onRetry;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final status = switch (entry.status) {
      'ready' => '已离线',
      'failed' => '下载失败',
      _ => '下载中',
    };
    final statusColor = switch (entry.status) {
      'ready' => colorScheme.primary,
      'failed' => colorScheme.error,
      _ => colorScheme.onSurfaceVariant,
    };
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(colorScheme),
        shape: AppShape.lg,
      ),
      child: Row(
        children: [
          FileTypeIcon(type: entry.type, isDir: false, size: 40),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.listTitleStyle,
                ),
                const SizedBox(height: 2),
                Text(
                  status +
                      ' · ' +
                      formatBytes(entry.size) +
                      (entry.isReady ? ' · 断网可看' : ''),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: statusColor),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          if (entry.isReady)
            _MiniAction(glyph: AppGlyphs.play, onTap: onOpen)
          else
            _MiniAction(glyph: AppGlyphs.refresh, onTap: onRetry),
          _MiniAction(glyph: AppGlyphs.trash, onTap: onDelete),
        ],
      ),
    );
  }
}

class _MiniAction extends StatelessWidget {
  const _MiniAction({required this.glyph, required this.onTap});

  final Glyph glyph;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return PressRegion(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: GlyphIcon(
          glyph,
          size: 18,
          color: context.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _EmptyOffline extends StatelessWidget {
  const _EmptyOffline();

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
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
              child: GlyphIcon(
                AppGlyphs.download,
                size: 40,
                color: colorScheme.primary,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              '还没有离线文件',
              style: AppTextStyle.title3
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
            ),
            const SizedBox(height: 6),
            Text(
              '在文件长按菜单里选「离线可用」，\n下载完成后断网也能打开。',
              textAlign: TextAlign.center,
              style: context.listSubtitleStyle,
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
