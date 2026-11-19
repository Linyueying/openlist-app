import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../api/alist_client.dart';
import '../icons/app_glyphs.dart';
import '../providers/server_task_providers.dart';
import '../widgets/app_feedback.dart';
import '../widgets/file_visuals.dart';
import '../widgets/motion.dart';
import '../widgets/refresh_action.dart';

/// 任务中心：OpenList 服务端的后台任务。
///
/// 与「传输」页签的区别必须一眼可见：
/// - 传输：跑在手机上，关掉 App 就结束了
/// - 任务：跑在 OpenList 服务端，关掉 App 照样继续，
///   离线下载、服务端复制/移动、As-Task 上传、解压都在这里
class ServerTasksPage extends ConsumerStatefulWidget {
  const ServerTasksPage({super.key, required this.glyph});

  final Glyph glyph;

  @override
  ConsumerState<ServerTasksPage> createState() => _ServerTasksPageState();
}

class _ServerTasksPageState extends ConsumerState<ServerTasksPage>
    with WidgetsBindingObserver {
  /// 在 initState 里就把 notifier 抓住。
  ///
  /// `dispose()` 里不能再 `ref.read` —— 此时 Element 已经 deactivate，
  /// Riverpod 会直接抛「Using "ref" when a widget is about to or has been
  /// unmounted is unsafe」，轻则报错重则轮询定时器泄漏。
  ServerTaskNotifier? _notifier;

  /// 状态筛选：0 全部 / 1 进行中 / 2 已完成 / 3 失败。
  var _filter = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 页面一挂载就开始轮询：服务端任务的进度只能靠拉
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      _notifier = ref.read(serverTaskProvider.notifier);
      _notifier!.startPolling();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notifier?.stopPolling();
    _notifier = null;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 退到后台就停，回到前台立刻刷新并继续轮询，省电也省站点资源
    if (state == AppLifecycleState.resumed) {
      // ref.read 的返回类型在 Riverpod 3 里是可空的，这里显式兜住
      final notifier = _notifier ?? ref.read(serverTaskProvider.notifier)!;
      _notifier = notifier;
      notifier.startPolling();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _notifier?.stopPolling();
    }
  }

  @override
  Widget build(BuildContext context) {
    final tasks = ref.watch(serverTaskProvider);
    final notifier = ref.read(serverTaskProvider.notifier);
    final running = tasks.where((task) => task.isRunning).length;
    final done = tasks.where((task) => task.isDone).length;
    final failed = tasks.where((task) => task.canRetry).length;
    final finished = tasks.where((task) => task.isFinished).length;

    // 排序：进行中的在前，其次按开始时间倒序（新的在上）。
    final sorted = [...tasks]..sort((a, b) {
      if (a.isRunning != b.isRunning) {
        return a.isRunning ? -1 : 1;
      }
      final at = a.startTime?.millisecondsSinceEpoch ?? 0;
      final bt = b.startTime?.millisecondsSinceEpoch ?? 0;
      return bt.compareTo(at);
    });
    final filtered = switch (_filter) {
      1 => sorted.where((task) => task.isRunning).toList(),
      2 => sorted.where((task) => task.isDone).toList(),
      3 => sorted.where((task) => task.canRetry).toList(),
      _ => sorted,
    };

    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          _Header(
            total: tasks.length,
            running: running,
            done: done,
            failed: failed,
            filter: _filter,
            onFilter: (value) => setState(() => _filter = value),
            onCancelAll: running == 0
                ? null
                : () => _confirmCancelAll(context, notifier),
            onRetryAll: failed == 0
                ? null
                : () async {
                    final count = await notifier.retryAllFailed();
                    if (context.mounted) {
                      banner(count == 0 ? '没有可重试的任务' : '已重试 ' + count.toString() + ' 个任务');
                    }
                  },
            onCleanup: finished == 0
                ? null
                : () => _showCleanup(context, notifier),
            onRefresh: () => unawaited(notifier.refresh()),
          ),
          Expanded(
            child: tasks.isEmpty
                ? StaggeredFadeIn(
                    index: 0,
                    child: _EmptyTasks(glyph: widget.glyph),
                  )
                : filtered.isEmpty
                ? Center(
                    child: Text(
                      '该筛选下没有任务',
                      style: context.listSubtitleStyle,
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
                    itemCount: filtered.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) => StaggeredFadeIn(
                      index: index,
                      child: _TaskCard(task: filtered[index]),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmCancelAll(
    BuildContext context,
    ServerTaskNotifier notifier,
  ) async {
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: '取消全部任务',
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
    final count = await notifier.cancelAll();
    if (context.mounted) {
      banner(count == 0 ? '没有可取消的任务' : '已取消 $count 个任务');
    }
  }

  /// 清理 / 删除任务记录：清理成功 / 清理全部已完成 / 删除已完成记录。
  Future<void> _showCleanup(
    BuildContext context,
    ServerTaskNotifier notifier,
  ) async {
    final choice = await showFloatingDialog<String>(
      context: context,
      child: AlertDialog(
        title: '清理任务记录',
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _cleanupRow(context, '清理成功的记录', '保留失败 / 取消的记录', 'succeeded'),
            _cleanupRow(context, '清理全部已完成', '成功 / 失败 / 取消一起清掉', 'done'),
            _cleanupRow(context, '删除已完成记录', '直接删除这些任务记录', 'delete'),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) {
      return;
    }
    String? error;
    if (choice == 'succeeded') {
      error = await notifier.clearSucceeded();
    } else if (choice == 'done') {
      error = await notifier.clearDone();
    } else {
      error = await notifier.deleteFinished();
    }
    if (!mounted) {
      return;
    }
    if (error != null) {
      banner(error, level: BannerLevel.error);
    } else {
      banner('已清理');
    }
  }

  Widget _cleanupRow(
    BuildContext context,
    String title,
    String detail,
    String value,
  ) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: () => Navigator.of(context).pop(value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: AppTextStyle.body
                        .of(context)
                        .copyWith(color: colorScheme.onSurface),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    detail,
                    style: AppTextStyle.caption2
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            GlyphIcon(
              AppGlyphs.chevronForward,
              size: 14,
              color: colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.total,
    required this.running,
    required this.done,
    required this.failed,
    required this.filter,
    required this.onFilter,
    required this.onCancelAll,
    required this.onRetryAll,
    required this.onCleanup,
    required this.onRefresh,
  });

  final int total;
  final int running;
  final int done;
  final int failed;
  final int filter;
  final ValueChanged<int> onFilter;
  final VoidCallback? onCancelAll;
  final VoidCallback? onRetryAll;
  final VoidCallback? onCleanup;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final subtitle = running > 0
        ? running.toString() + ' 个进行中 · 共 ' + total.toString() + ' 个'
        : (total == 0
              ? '服务端暂无任务'
              : '全部结束 · 共 ' + total.toString() + ' 个');
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '任务中心',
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
                          subtitle,
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              RefreshAction(onRefresh: () async => onRefresh()),
              if (onRetryAll != null) ...[
                const SizedBox(width: 8),
                _PillButton(glyph: AppGlyphs.refresh, onPressed: onRetryAll),
              ],
              if (onCleanup != null) ...[
                const SizedBox(width: 8),
                _PillButton(glyph: AppGlyphs.trash, onPressed: onCleanup),
              ],
              if (onCancelAll != null) ...[
                const SizedBox(width: 8),
                _PillButton(
                  glyph: AppGlyphs.close,
                  danger: true,
                  onPressed: onCancelAll,
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 32,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                _FilterChip(
                  label: '全部',
                  count: total,
                  active: filter == 0,
                  onTap: () => onFilter(0),
                ),
                const SizedBox(width: 8),
                _FilterChip(
                  label: '进行中',
                  count: running,
                  active: filter == 1,
                  onTap: () => onFilter(1),
                ),
                const SizedBox(width: 8),
                _FilterChip(
                  label: '已完成',
                  count: done,
                  active: filter == 2,
                  onTap: () => onFilter(2),
                ),
                const SizedBox(width: 8),
                _FilterChip(
                  label: '失败',
                  count: failed,
                  active: filter == 3,
                  danger: true,
                  onTap: () => onFilter(3),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PillButton extends StatelessWidget {
  const _PillButton({
    required this.glyph,
    required this.onPressed,
    this.danger = false,
  });

  final Glyph glyph;
  final VoidCallback? onPressed;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final enabled = onPressed != null;
    return PressRegion(
      onTap: enabled ? onPressed : null,
      child: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          color: SurfaceLevel.block.colorOf(colorScheme),
          shape: AppShape.full,
        ),
        child: Opacity(
          opacity: enabled ? 1 : 0.4,
          child: GlyphIcon(
            glyph,
            size: 16,
            color: danger ? colorScheme.error : colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.count,
    required this.active,
    required this.onTap,
    this.danger = false,
  });

  final String label;
  final int count;
  final bool active;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final accent = danger ? colorScheme.error : colorScheme.primary;
    final fg = active ? colorScheme.onPrimary : colorScheme.onSurfaceVariant;
    return PressRegion(
      onTap: onTap,
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          color: active
              ? accent
              : colorScheme.onSurface.withValues(alpha: 0.06),
          shape: AppShape.full,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: AppTextStyle.caption1.of(context).copyWith(
                fontSize: 12,
                color: fg,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: ShapeDecoration(
                color: active
                    ? colorScheme.onPrimary.withValues(alpha: 0.18)
                    : colorScheme.onSurface.withValues(alpha: 0.08),
                shape: AppShape.full,
              ),
              child: Text(
                count.toString(),
                style: AppTextStyle.caption2.of(context).copyWith(
                  fontSize: 10,
                  color: fg,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TaskCard extends ConsumerWidget {
  const _TaskCard({required this.task});

  final AlistTask task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final notifier = ref.read(serverTaskProvider.notifier);
    final running = task.isRunning;
    final statusColor = switch (task.state) {
      TaskState.succeeded => colorScheme.primary,
      TaskState.failed ||
      TaskState.errored ||
      TaskState.failing => colorScheme.error,
      TaskState.canceled ||
      TaskState.canceling ||
      TaskState.unknown => colorScheme.onSurfaceVariant,
      _ => colorScheme.primary,
    };
    final subtitle = task.error.isNotEmpty && !task.isDone
        ? task.error
        : [
            task.typeLabel,
            task.state.label,
            if (task.status.trim().isNotEmpty) task.status.trim(),
          ].join(' · ');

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
              if (running)
                ProgressRing(
                  value: (task.progress / 100).clamp(0.0, 1.0),
                  size: 36,
                  stroke: 3,
                  color: colorScheme.primary,
                )
              else
                PopEmphasis(
                  trigger: task.state,
                  child: Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: ShapeDecoration(
                      color: statusColor.withValues(alpha: 0.14),
                      shape: AppShape.all(11),
                    ),
                    child: GlyphIcon(
                      switch (task.state) {
                        TaskState.succeeded => AppGlyphs.check,
                        TaskState.failed ||
                        TaskState.errored ||
                        TaskState.failing ||
                        TaskState.canceled => AppGlyphs.close,
                        _ => AppGlyphs.clock,
                      },
                      size: 18,
                      color: statusColor,
                    ),
                  ),
                ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      task.name.isEmpty ? task.typeLabel : task.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.listTitleStyle,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(color: statusColor),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _TaskAction(
                task: task,
                onCancel: () async {
                  final error = await notifier.cancel(task);
                  if (error != null && context.mounted) {
                    banner(error, level: BannerLevel.error);
                  }
                },
                onRetry: () async {
                  final error = await notifier.retry(task);
                  if (error != null && context.mounted) {
                    banner(error, level: BannerLevel.error);
                  }
                },
                onDelete: () => _confirmDelete(context, notifier),
              ),
            ],
          ),
          if (!task.isFinished) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: SlimProgressBar(value: task.progress / 100)),
                const SizedBox(width: 10),
                SizedBox(
                  width: 46,
                  child: RollingNumber(
                    value: '${task.progress.toStringAsFixed(0)}%',
                    style: AppTextStyle.caption2
                        .of(context)
                        .copyWith(
                          color: colorScheme.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                  ),
                ),
              ],
            ),
          ],
          if (task.elapsedLabel.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                if (task.totalBytes > 0) ...[
                  Text(
                    formatBytes(task.totalBytes),
                    style: AppTextStyle.caption2
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '·',
                    style: AppTextStyle.caption2
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                  const SizedBox(width: 8),
                ],
                Text(
                  task.startTime == null
                      ? ''
                      : '${task.isDone ? '耗时' : '已用'} ${task.elapsedLabel}',
                  style: AppTextStyle.caption2
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ],
          if (task.error.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: ShapeDecoration(
                color: colorScheme.error.withValues(alpha: 0.08),
                shape: AppShape.all(10),
              ),
              child: Text(
                task.error,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: colorScheme.error),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _confirmDelete(
    BuildContext context,
    ServerTaskNotifier notifier,
  ) async {
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: '删除任务记录',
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
      ),
    );
    if (confirmed != true) {
      return;
    }
    final error = await notifier.delete(task);
    if (error != null && context.mounted) {
      banner(error, level: BannerLevel.error);
    }
  }
}

class _TaskAction extends StatelessWidget {
  const _TaskAction({
    required this.task,
    required this.onCancel,
    required this.onRetry,
    required this.onDelete,
  });

  final AlistTask task;
  final Future<void> Function() onCancel;
  final Future<void> Function() onRetry;
  final Future<void> Function() onDelete;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    // 进行中 → 取消；失败可重试 → 重试；其余 → 删除记录
    final (glyph, action) = task.isRunning
        ? (AppGlyphs.close, onCancel)
        : task.canRetry
        ? (AppGlyphs.refresh, onRetry)
        : (AppGlyphs.trash, onDelete);
    return PressRegion(
      onTap: () => unawaited(action()),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: GlyphIcon(glyph, size: 17, color: colorScheme.onSurfaceVariant),
      ),
    );
  }
}

class _EmptyTasks extends StatelessWidget {
  const _EmptyTasks({required this.glyph});

  final Glyph glyph;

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
              child: GlyphIcon(glyph, size: 40, color: colorScheme.primary),
            ),
            const SizedBox(height: 18),
            Text(
              '服务端没有任务',
              style: AppTextStyle.title3
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
            ),
            const SizedBox(height: 6),
            Text(
              '离线下载、复制、移动、解压、种子等任务都会在这里显示进度，\n任务在服务器上跑，关掉 App 也不会中断。',
              textAlign: TextAlign.center,
              style: context.listSubtitleStyle,
            ),
          ],
        ),
      ),
    );
  }
}
