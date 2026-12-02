import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../api/alist_client.dart';
import '../icons/app_glyphs.dart';
import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/transfer_providers.dart';
import '../utils/free_data.dart';
import '../utils/open_file.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_text_field.dart';
import '../widgets/file_visuals.dart';
import '../widgets/free_data_pill.dart';
import '../widgets/motion.dart';

/// 传输列表：上传与下载任务，带实时进度。
class TransfersPage extends ConsumerWidget {
  const TransfersPage({super.key, required this.glyph});

  final Glyph glyph;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasks = ref.watch(transferProvider);
    // active 含「排队中 + 运行中」（isActive 的定义），用于暂停/取消的可用性；
    // 但状态行要分开显示「进行中 / 排队中」，否则仅 WiFi 等待会被误报成进行中。
    final active = tasks.where((task) => task.isActive).length;
    final running = tasks
        .where((task) => task.status == TransferStatus.running)
        .length;
    final paused = tasks.where((task) => task.isPaused).length;
    final queued = tasks
        .where((task) => task.status == TransferStatus.queued)
        .length;
    final failed = tasks
        .where((task) => task.status == TransferStatus.failed)
        .length;
    // 只把真正的终态算「已完成」。排队任务不能被算进去，否则「清除已完成」
    // 会把还在等 WiFi / 等并发槽的任务一起清掉。
    final finished = tasks
        .where(
          (task) =>
              task.status == TransferStatus.completed ||
              task.status == TransferStatus.failed ||
              task.status == TransferStatus.canceled,
        )
        .length;
    final prefs = ref.watch(preferencesProvider);

    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          _Header(
            active: active,
            running: running,
            paused: paused,
            queued: queued,
            wifiOnly: prefs.wifiOnlyTransfer,
            finished: finished,
            onClear: finished == 0
                ? null
                : () => ref.read(transferProvider.notifier).clearFinished(),
            // 暂停任务也归「全部取消」管：cancelAllActive 会连 paused 一起清断点。
            onCancelAll: active + paused == 0
                ? null
                : () => _confirmCancelAll(context, ref, active + paused),
            onPauseAll: active == 0
                ? null
                : () {
                    final count = ref
                        .read(transferProvider.notifier)
                        .pauseAllActive();
                    banner('已暂停 $count 个任务');
                  },
            onResumeAll: paused == 0
                ? null
                : () {
                    final count = ref
                        .read(transferProvider.notifier)
                        .resumeAllPaused();
                    banner('已继续 $count 个任务');
                  },
            failed: failed,
            onRetryAll: failed == 0
                ? null
                : () {
                    final count = ref
                        .read(transferProvider.notifier)
                        .retryAllFailed();
                    banner('已重新排队 $count 个任务');
                  },
          ),
          Expanded(
            child: tasks.isEmpty
                ? StaggeredFadeIn(
                    index: 0,
                    child: _EmptyTransfers(glyph: glyph),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
                    itemCount: tasks.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) => StaggeredFadeIn(
                      index: index,
                      child: _TransferCard(task: tasks[index]),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  /// 取消全部：和通知栏那颗「全部取消」走同一个入口，行为保持一致。
  Future<void> _confirmCancelAll(
    BuildContext context,
    WidgetRef ref,
    int count,
  ) async {
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: '取消 $count 个任务',
        destructive: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('再想想'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('全部取消'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    await ref.read(transferProvider.notifier).cancelAllActive();
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.active,
    required this.finished,
    this.running = 0,
    this.paused = 0,
    this.queued = 0,
    this.wifiOnly = false,
    this.onClear,
    this.onCancelAll,
    this.onPauseAll,
    this.onResumeAll,
    this.failed = 0,
    this.onRetryAll,
  });

  final int active;
  final int finished;

  /// 真正在跑的任务数（不含排队），用于状态行显示。
  final int running;

  /// 暂停任务数：决定状态行与「全部继续」是否出现。
  final int paused;

  /// 排队中（尚未开跑）任务数：仅 WiFi 等待或等并发槽时会 > 0。
  final int queued;

  /// 是否开启了「仅 WiFi 传输」，用于状态行解释「等待中」的原因。
  final bool wifiOnly;
  final VoidCallback? onClear;
  final VoidCallback? onCancelAll;
  final VoidCallback? onPauseAll;
  final VoidCallback? onResumeAll;

  /// 失败任务数，决定要不要显示「全部重试」。
  final int failed;
  final VoidCallback? onRetryAll;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final onClear = this.onClear;
    final onPauseAll = this.onPauseAll;
    final onResumeAll = this.onResumeAll;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 16, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  AppStrings.transfers,
                  style: AppTextStyle.pageTitle
                      .of(context)
                      .copyWith(color: colorScheme.onSurface),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    if (running > 0) ...[
                      PulsingDot(color: colorScheme.primary, size: 6),
                      const SizedBox(width: 6),
                    ],
                    Text(
                      running > 0
                          ? '$running 个进行中'
                          : (paused > 0
                              ? '$paused 个已暂停'
                              : (queued > 0
                                  ? (wifiOnly
                                      ? '$queued 个等待中 · 仅 WiFi'
                                      : '$queued 个等待中')
                                  : '空闲')),
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                    if (onPauseAll != null) ...[
                      const SizedBox(width: 10),
                      PressRegion(
                        onTap: onPauseAll,
                        child: Text(
                          AppStrings.pauseAll,
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(
                                color: colorScheme.primary,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                    ],
                    if (onResumeAll != null) ...[
                      const SizedBox(width: 10),
                      PressRegion(
                        onTap: onResumeAll,
                        child: Text(
                          AppStrings.resumeAll,
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(
                                color: colorScheme.primary,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          if (onRetryAll != null) ...[
            PressRegion(
              onTap: onRetryAll,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: ShapeDecoration(
                  color: colorScheme.primary,
                  shape: AppShape.full,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GlyphIcon(
                      AppGlyphs.refresh,
                      size: 13,
                      color: colorScheme.onPrimary,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '全部重试 ($failed)',
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(color: colorScheme.onPrimary),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          if (onCancelAll != null) ...[
            PressRegion(
              onTap: onCancelAll,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: ShapeDecoration(
                  color: colorScheme.error.withValues(alpha: 0.12),
                  shape: AppShape.full,
                ),
                child: Text(
                  '全部取消',
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: colorScheme.error),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          if (onClear != null)
            PressRegion(
              onTap: onClear,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: ShapeDecoration(
                  color: SurfaceLevel.block.colorOf(colorScheme),
                  shape: AppShape.full,
                ),
                child: Text(
                  AppStrings.clearFinished,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _TransferCard extends ConsumerWidget {
  const _TransferCard({required this.task});

  final TransferTask task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final notifier = ref.read(transferProvider.notifier);
    final isUpload = task.direction == TransferDirection.upload;
    final hasDownloadedFile = !isUpload &&
        task.status == TransferStatus.completed &&
        (task.localPath?.isNotEmpty ?? false);
    final progress = task.displayProgress;
    final statusLabel = switch (task.status) {
      TransferStatus.queued => AppStrings.queued,
      TransferStatus.running =>
        isUpload ? AppStrings.uploading : AppStrings.downloading,
      TransferStatus.paused => AppStrings.paused,
      TransferStatus.completed => AppStrings.completed,
      TransferStatus.failed => AppStrings.failed,
      TransferStatus.canceled => AppStrings.canceled,
    };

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
              // 下载进度在横向进度条显示，左侧图标用来辨识任务。
              if (isUpload && task.showsProgress && progress != null)
                ProgressRing(
                  value: progress,
                  size: 36,
                  stroke: 3,
                  color: colorScheme.primary,
                )
              else
                PopEmphasis(
                  trigger: task.status,
                  child: Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: ShapeDecoration(
                      color: task.status == TransferStatus.completed
                          ? colorScheme.primary.withValues(alpha: 0.16)
                          : colorScheme.primary.withValues(alpha: 0.12),
                      shape: AppShape.all(11),
                    ),
                    child: GlyphIcon(
                      task.status == TransferStatus.completed
                          ? AppGlyphs.check
                          : (isUpload ? AppGlyphs.upload : AppGlyphs.download),
                      size: 18,
                      color: colorScheme.primary,
                    ),
                  ),
                ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      task.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.listTitleStyle,
                    ),
                    const SizedBox(height: 2),
                    // 不套 FadeSwap：进度每秒刷十几次，AnimatedSwitcher
                    // 每次换 key 都会从 0 重新淡入/缩放，看起来就是文字在
                    // 不停闪。这里要的是「快而稳」，直接换文本。
                    Text(
                      _subtitleOf(task, statusLabel),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(
                            // 大小/状态是这行唯一的信息，用正文色；失败时用错误色。
                            color: task.error != null
                                ? colorScheme.error
                                : colorScheme.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                  ],
                ),
              ),
              // 下载走移动云盘免流直链并已完成：挂一枚小胶囊提示（可点看落点）
              if (task.status == TransferStatus.completed && task.zeroRated)
                FreeDataPill(
                  report: FreeDataReport(
                    state: FreeDataState.mobileFree,
                    host: task.zeroRatedHost,
                    carrier: '中国移动',
                    onMobile: true,
                  ),
                ),
              if (!hasDownloadedFile) ...[
                const SizedBox(width: 8),
                _CardAction(
                  task: task,
                  onCancel: () => notifier.cancel(task.id),
                  onPause: () => notifier.pause(task.id),
                  onResume: () => notifier.resume(task.id),
                  onRetry: () => notifier.retry(task.id),
                  onRemove: () => notifier.remove(task.id),
                ),
              ],
            ],
          ),
          if (task.showsProgress) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: SlimProgressBar(
                    value: !isUpload && task.status != TransferStatus.running
                        ? progress ?? 0.0
                        : progress,
                  ),
                ),
                if (isUpload || progress != null) ...[
                  const SizedBox(width: 10),
                  SizedBox(
                    width: 44,
                    child: Text(
                      '${task.displayPercent}%',
                      textAlign: TextAlign.end,
                      style: AppTextStyle.subheadline
                          .of(context)
                          .copyWith(
                            color: colorScheme.onSurface,
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                    ),
                  ),
                ],
              ],
            ),
            // 速度 / 剩余时间：只在真正在跑且已测出速度时出现，
            // 排队、暂停、测速前不显示，免得闪一堆 0。
            if (task.status == TransferStatus.running && task.speed >= 1) ...[
              const SizedBox(height: 6),
              Text(
                _speedLine(task),
                style: AppTextStyle.caption2
                    .of(context)
                    .copyWith(color: colorScheme.onSurfaceVariant),
              ),
            ],
          ],
          if (hasDownloadedFile) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _InlineAction(
                  glyph: AppGlyphs.externalLink,
                  label: '打开文件',
                  primary: true,
                  onTap: () => unawaited(_openLocal(context, task)),
                ),
                _InlineAction(
                  glyph: AppGlyphs.share,
                  label: '分享文件',
                  onTap: () => unawaited(_shareFile(context, task)),
                ),
                _InlineAction(
                  glyph: AppGlyphs.more,
                  label: '更多',
                  onTap: () => unawaited(_showFileActions(context, ref, task)),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// 状态行文案：下载中给字节进度，完成后给「已完成 · 大小」。
  String _subtitleOf(TransferTask task, String statusLabel) {
    if (task.showsProgress) {
      if (task.total <= 0) {
        if (task.direction == TransferDirection.download &&
            !task.isDirectory &&
            task.displayDone > 0) {
          return '$statusLabel · 已下载 ${formatBytes(task.displayDone)}';
        }
        return statusLabel;
      }
      // 目录打包：进度按文件数算，用字节数会误导
      return task.isDirectory
          ? '已打包 ${task.displayDone} / ${task.total} 个文件'
          : '${formatBytes(task.displayDone)} / ${formatBytes(task.total)}';
    }
    if (task.error != null) {
      return task.error!;
    }
    if (task.status == TransferStatus.completed && task.total > 0) {
      // 目录打包的 total 是文件数，按字节格式化会变成一串笑话
      return task.isDirectory
          ? '$statusLabel · ${task.total} 个文件'
          : '$statusLabel · ${formatBytes(task.total)}';
    }
    return statusLabel;
  }

  /// 用系统选择器打开已下载的文件。
  ///
  /// 不能用 `launchUrl(Uri.file(...))`：Android 7+ 会抛
  /// FileUriExposedException，必须走 FileProvider 的 content://。
  Future<void> _openLocal(BuildContext context, TransferTask task) async {
    final path = task.localPath;
    if (path == null) {
      return;
    }
    final opened = await openWithSystem(path, mime: mimeTypeOf(task.name));
    if (!opened && context.mounted) {
      banner('没有能打开该文件的应用', level: BannerLevel.error);
    }
  }

  /// 调系统分享面板，把已下载的文件发给其它应用。
  Future<void> _shareFile(BuildContext context, TransferTask task) async {
    final path = task.localPath;
    if (path == null) {
      return;
    }
    final shared = await shareWithSystem(path, mime: mimeTypeOf(task.name));
    if (!shared && context.mounted) {
      banner('没有能分享该文件的应用', level: BannerLevel.error);
    }
  }

  /// 速度 / 剩余时间一行文案；没有剩余时间时只显示速度。
  String _speedLine(TransferTask task) {
    final speed = '${_formatSpeed(task.speed)}/s';
    final eta = task.remaining;
    if (eta == null) {
      return speed;
    }
    return '$speed · 剩余 ${_formatEta(eta)}';
  }

  static String _formatSpeed(double bytesPerSecond) {
    if (bytesPerSecond < 1024) {
      return '${bytesPerSecond.round()} B';
    }
    if (bytesPerSecond < 1024 * 1024) {
      return '${(bytesPerSecond / 1024).toStringAsFixed(1)} KB';
    }
    if (bytesPerSecond < 1024 * 1024 * 1024) {
      return '${(bytesPerSecond / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytesPerSecond / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  static String _formatEta(Duration duration) {
    final total = duration.inSeconds;
    if (total < 60) {
      return '$total 秒';
    }
    final minutes = total ~/ 60;
    final seconds = total % 60;
    if (minutes < 60) {
      return seconds == 0 ? '$minutes 分' : '$minutes 分 $seconds 秒';
    }
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    return rest == 0 ? '$hours 小时' : '$hours 小时 $rest 分';
  }

  /// 文件管理操作集中在「更多」，卡片保留打开和分享。
  Future<void> _showFileActions(
    BuildContext context,
    WidgetRef ref,
    TransferTask task,
  ) async {
    final colorScheme = context.colorScheme;
    final primary = colorScheme.primary;
    final danger = colorScheme.error;
    await showFloatingDialog<void>(
      context: context,
      child: Builder(
        builder: (dialogContext) {
          void close() => Navigator.of(dialogContext).pop();
          Widget tile(
            Glyph glyph,
            String label,
            VoidCallback onTap, {
            bool destructive = false,
          }) {
            return PressRegion(
              onTap: () {
                close();
                onTap();
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 11),
                child: Row(
                  children: [
                    GlyphIcon(
                      glyph,
                      size: 18,
                      color: destructive ? danger : primary,
                    ),
                    const SizedBox(width: 12),
                    Text(
                      label,
                      style: AppTextStyle.body.of(context).copyWith(
                        color: destructive ? danger : null,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          return AlertDialog(
            title: '文件操作',
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                tile(
                  AppGlyphs.file,
                  '文件信息',
                  () => unawaited(_showFileInfo(context, task)),
                ),
                tile(
                  AppGlyphs.edit,
                  '重命名',
                  () => unawaited(_renameFile(context, ref, task)),
                ),
                tile(
                  AppGlyphs.close,
                  '移除下载记录',
                  () => ref.read(transferProvider.notifier).remove(task.id),
                ),
                tile(
                  AppGlyphs.trash,
                  '删除本地文件',
                  () => unawaited(_deleteFile(context, ref, task)),
                  destructive: true,
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _renameFile(
    BuildContext context,
    WidgetRef ref,
    TransferTask task,
  ) async {
    final newName = await showFloatingDialog<String>(
      context: context,
      child: _RenameDialog(initial: task.name),
    );
    if (newName == null || newName.isEmpty || newName == task.name) {
      return;
    }
    final ok = await ref
        .read(transferProvider.notifier)
        .renameCompletedFile(task.id, newName);
    if (!context.mounted) {
      return;
    }
    if (ok) {
      banner('已重命名为 $newName', level: BannerLevel.success);
    } else {
      banner('重命名失败，可能存在同名文件', level: BannerLevel.error);
    }
  }

  Future<void> _deleteFile(
    BuildContext context,
    WidgetRef ref,
    TransferTask task,
  ) async {
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: Builder(
        builder: (dialogContext) {
          return AlertDialog(
            title: '删除本地文件',
            destructive: true,
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('删除'),
              ),
            ],
            child: Text(
              '将从本机删除「${task.name}」，服务器上的原文件不受影响。',
            ),
          );
        },
      ),
    );
    if (confirmed != true) {
      return;
    }
    final ok =
        await ref.read(transferProvider.notifier).deleteCompletedFile(task.id);
    if (!context.mounted) {
      return;
    }
    if (ok) {
      banner('已删除本地文件');
    } else {
      banner('删除失败，请检查文件权限', level: BannerLevel.error);
    }
  }

  Future<void> _showFileInfo(BuildContext context, TransferTask task) async {
    Widget row(String label, String value) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: AppTextStyle.caption2.of(context).copyWith(
              color: context.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          SelectableText(value),
        ],
      );
    }

    await showFloatingDialog<void>(
      context: context,
      child: AlertDialog(
        title: '文件信息',
        actions: [
          if (task.localPath case final String path)
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: path));
                if (context.mounted) {
                  banner('已复制文件路径');
                }
              },
              child: const Text('复制路径'),
            ),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            row('名称', task.name),
            const SizedBox(height: 10),
            row(
              task.isDirectory ? '归档内容' : '大小',
              task.isDirectory ? '${task.total} 个文件' : formatBytes(task.total),
            ),
            const SizedBox(height: 10),
            row('本地位置', task.localPath ?? '—'),
          ],
        ),
      ),
    );
  }
}

/// 卡片底部的一枚文字动作（带小图标）。
class _InlineAction extends StatelessWidget {
  const _InlineAction({
    required this.glyph,
    required this.label,
    required this.onTap,
    this.primary = false,
  });

  final Glyph glyph;
  final String label;
  final VoidCallback onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: primary ? 10 : 4, vertical: 8),
        decoration: primary
            ? ShapeDecoration(
                color: colorScheme.primary.withValues(alpha: 0.12),
                shape: AppShape.full,
              )
            : null,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            GlyphIcon(glyph, size: 14, color: colorScheme.primary),
            const SizedBox(width: 5),
            Text(
              label,
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(
                    color: colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}


/// 「重命名」输入框：只改本地落点文件名，不改服务器上的源文件。
class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.initial});

  final String initial;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: '重命名',
      hasFields: true,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop<String>(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.of(context).pop<String>(_controller.text.trim()),
          child: const Text('确定'),
        ),
      ],
      child: AppTextField(
        controller: _controller,
        hint: '文件名',
        autofocus: true,
        leading: AppGlyphs.edit,
      ),
    );
  }
}

/// 卡片右侧的操作区。
///
/// 失败时给一个**带文字**的「重试」按钮 + 一个删除图标：
/// 原来只有一个不带标签的圆形箭头，用户根本不知道那能重试。
/// 进行中给「暂停 + 取消」，暂停给「继续 + 删除」，两条路径都不复用
/// 取消键——暂停要保住断点，取消要删掉断点，语义不能混。
class _CardAction extends StatelessWidget {
  const _CardAction({
    required this.task,
    required this.onCancel,
    required this.onPause,
    required this.onResume,
    required this.onRetry,
    required this.onRemove,
  });

  final TransferTask task;
  final VoidCallback onCancel;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onRetry;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;

    if (task.status == TransferStatus.failed) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          PressRegion(
            onTap: onRetry,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: ShapeDecoration(
                color: colorScheme.primary,
                shape: AppShape.full,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  GlyphIcon(
                    AppGlyphs.refresh,
                    size: 13,
                    color: colorScheme.onPrimary,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    '重试',
                    style: AppTextStyle.caption1
                        .of(context)
                        .copyWith(color: colorScheme.onPrimary),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 2),
          PressRegion(
            onTap: onRemove,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: GlyphIcon(
                AppGlyphs.trash,
                size: 17,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      );
    }

    if (task.isPaused) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          PressRegion(
            onTap: onResume,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: ShapeDecoration(
                color: colorScheme.primary,
                shape: AppShape.full,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  GlyphIcon(
                    AppGlyphs.play,
                    size: 13,
                    color: colorScheme.onPrimary,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    AppStrings.resume,
                    style: AppTextStyle.caption1
                        .of(context)
                        .copyWith(color: colorScheme.onPrimary),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 2),
          _IconAction(
            label: AppStrings.remove,
            glyph: AppGlyphs.trash,
            onTap: onRemove,
            color: colorScheme.onSurfaceVariant,
          ),
        ],
      );
    }

    if (task.isActive) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _IconAction(
            label: AppStrings.pause,
            glyph: AppGlyphs.pause,
            onTap: onPause,
            color: colorScheme.onSurfaceVariant,
          ),
          _IconAction(
            label: AppStrings.cancel,
            glyph: AppGlyphs.close,
            onTap: onCancel,
            color: colorScheme.onSurfaceVariant,
          ),
        ],
      );
    }

    return _IconAction(
      label: AppStrings.remove,
      glyph: AppGlyphs.trash,
      onTap: onRemove,
      color: colorScheme.onSurfaceVariant,
    );
  }
}

/// 图标按钮统一带语义标签：暂停/继续/取消/删除都是无文字操作，
/// 没有 label 的话无障碍读屏与 widget test 都定位不到。
class _IconAction extends StatelessWidget {
  const _IconAction({
    required this.label,
    required this.glyph,
    required this.onTap,
    required this.color,
  });

  final String label;
  final Glyph glyph;
  final VoidCallback onTap;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: label,
      button: true,
      child: PressRegion(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: GlyphIcon(glyph, size: 17, color: color),
        ),
      ),
    );
  }
}

class _EmptyTransfers extends StatelessWidget {
  const _EmptyTransfers({required this.glyph});

  final Glyph glyph;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Center(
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
            child: GlyphIcon(glyph, size: 40, color: colorScheme.primary),
          ),
          const SizedBox(height: 18),
          Text(
            AppStrings.noTransfers,
            style: AppTextStyle.title3
                .of(context)
                .copyWith(color: colorScheme.onSurface),
          ),
          const SizedBox(height: 6),
          Text(AppStrings.noTransfersHint, style: context.listSubtitleStyle),
        ],
      ),
    );
  }
}
