import 'dart:async';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../api/alist_client.dart';
import '../icons/app_glyphs.dart';
import '../providers/app_providers.dart';
import '../providers/server_task_providers.dart';
import '../widgets/app_feedback.dart';
import '../widgets/file_visuals.dart';
import '../widgets/motion.dart';
import '../widgets/refresh_action.dart';
import 'server_task_content.dart';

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
  String? _kind;
  bool _selecting = false;
  bool _busy = false;
  final _selected = <(String, String)>{};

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
      final notifier = _notifier ?? ref.read(serverTaskProvider.notifier);
      _notifier = notifier;
      notifier?.startPolling();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _notifier?.stopPolling();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(alistClientProvider, (previous, next) {
      if (!identical(previous, next)) {
        setState(() {
          _selected.clear();
          _selecting = false;
          _kind = null;
          _filter = 0;
        });
      }
    });
    final client = ref.watch(alistClientProvider);
    final all = ref.watch(serverTaskProvider);
    final read = ref.watch(serverTaskReadStatusProvider);
    final notifier = ref.read(serverTaskProvider.notifier);
    final tasks = all.where((task) => _kind == null || task.kind == _kind).toList();
    final sorted = tasks..sort((a, b) {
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
      3 => sorted.where((task) => task.isFailed).toList(),
      4 => sorted.where((task) => task.state == TaskState.canceled).toList(),
      _ => sorted,
    };
    final selected = all
        .where((task) => _selected.contains((task.kind, task.id)))
        .toList();

    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          _Header(
            total: tasks.length,
            running: tasks.where((task) => task.isRunning).length,
            done: tasks.where((task) => task.isDone).length,
            failed: tasks.where((task) => task.isFailed).length,
            canceled: tasks.where((task) => task.state == TaskState.canceled).length,
            filter: _filter,
            kind: _kind,
            selecting: _selecting,
            onFilter: (value) => setState(() => _filter = value),
            onKind: () => _chooseKind(all, read.unsupported),
            onSelect: _busy ? null : () => setState(() {
              _selecting = !_selecting;
              _selected.clear();
            }),
            onManage: _busy || client == null || read.unsupported.contains(_kind)
                ? null
                : () => _showManagement(notifier),
            onRefresh: () => notifier.refresh(),
          ),
          if (read.errors.isNotEmpty)
            PressRegion(
              onTap: () => unawaited(_showMessages('任务列表读取失败', read.errors)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(
                  tasks.isEmpty ? '任务列表读取失败 · 查看详情' : '部分任务列表读取失败 · 查看详情',
                  style: TextStyle(color: context.colorScheme.error),
                ),
              ),
            ),
          if (_selecting)
            _selectionActions(notifier, selected, filtered),
          Expanded(
            child: tasks.isEmpty && read.loading
                ? const Center(child: ActivityIndicator.page())
                : tasks.isEmpty && read.errors.isNotEmpty
                ? Center(
                    child: TextButton(
                      onPressed: () => unawaited(notifier.refresh()),
                      child: const Text('重新加载'),
                    ),
                  )
                : read.unsupported.contains(_kind)
                ? Center(child: Text('当前站点未提供此任务类型', style: context.listSubtitleStyle))
                : all.isEmpty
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
                    itemBuilder: (context, index) {
                      final task = filtered[index];
                      final key = (task.kind, task.id);
                      return _TaskCard(
                        key: ValueKey(key),
                        task: task,
                        selected: _selected.contains(key),
                        onSelect: _selecting && !_busy && task.id.isNotEmpty
                            ? () => _toggleSelected(task)
                            : null,
                        selecting: _selecting,
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  void _toggleSelected(AlistTask task) {
    if (_busy) {
      return;
    }
    final key = (task.kind, task.id);
    setState(() {
      if (!_selected.remove(key)) {
        _selected.add(key);
      }
    });
  }

  Widget _selectionActions(
    ServerTaskNotifier notifier,
    List<AlistTask> selected,
    List<AlistTask> visible,
  ) {
    final visibleKeys = {
      for (final task in visible)
        if (task.id.isNotEmpty) (task.kind, task.id),
    };
    final allVisible = visibleKeys.isNotEmpty && visibleKeys.every(_selected.contains);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      child: Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('已选 ${selected.length} 项'),
          TextButton(
            onPressed: _busy || visibleKeys.isEmpty ? null : () => setState(() {
              if (allVisible) {
                _selected.removeAll(visibleKeys);
              } else {
                _selected.addAll(visibleKeys);
              }
            }),
            child: Text(allVisible ? '取消本页全选' : '全选当前结果'),
          ),
          if (selected.any((task) => task.canCancel))
            TextButton(
              onPressed: _busy ? null : () => _runBatch(
                '取消', () => notifier.cancelSelected(selected), confirm: true,
              ),
              child: const Text('取消任务'),
            ),
          if (selected.any((task) => task.canRetry))
            TextButton(
              onPressed: _busy ? null : () => _runBatch(
                '重试', () => notifier.retrySelected(selected),
              ),
              child: const Text('重试失败任务'),
            ),
          if (selected.isNotEmpty)
            TextButton(
              onPressed: _busy ? null : () => _runBatch(
                '删除记录',
                () => notifier.deleteSelected(selected),
                confirm: true,
                note: _taskDeletionNote,
              ),
              child: const Text('删除记录'),
            ),
        ],
      ),
    );
  }

  Future<void> _chooseKind(List<AlistTask> tasks, Set<String> unsupported) async {
    final picked = await showSheet<String>(
      context: context,
      props: const SheetProps(detents: [0.68]),
      builder: (sheetContext) => SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('任务类型', style: AppTextStyle.title3.of(sheetContext)),
            TextButton(
              onPressed: () => Navigator.of(sheetContext).pop(''),
              child: Text('全部类型 · ${tasks.length}'),
            ),
            for (final kind in AlistClient.taskKinds)
              TextButton(
                onPressed: () => Navigator.of(sheetContext).pop(kind),
                child: Text(
                  '${AlistTask.labelForKind(kind)} · ${unsupported.contains(kind)
                      ? '站点未提供'
                      : tasks.where((task) => task.kind == kind).length}',
                ),
              ),
          ],
        ),
      ),
    );
    if (mounted && picked != null) {
      setState(() => _kind = picked.isEmpty ? null : picked);
    }
  }

  Future<void> _showManagement(ServerTaskNotifier notifier) async {
    final client = ref.read(alistClientProvider);
    final kind = _kind;
    final scope = kind == null ? '全部类型' : AlistTask.labelForKind(kind);
    final choice = await showSheet<String>(
      context: context,
      props: const SheetProps(detents: [0.58]),
      builder: (sheetContext) => SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('管理任务 · $scope', style: AppTextStyle.title3.of(sheetContext)),
            for (final (key, label) in [
              if (kind == null || AlistClient.supportsTaskRetry(kind))
                ('retry', '重试服务端全部失败任务'),
              ('cancel', '取消全部可取消任务'),
              ('succeeded', '清理成功记录'),
              ('done', '清理所有已结束记录'),
              ('delete', '批量删除已结束记录'),
            ])
              TextButton(
                onPressed: () => Navigator.of(sheetContext).pop(key),
                child: Text(label),
              ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null ||
        !identical(client, ref.read(alistClientProvider))) {
      return;
    }
    switch (choice) {
      case 'retry':
        await _runBatch(
          '重试全部失败任务',
          () => notifier.retryFailedOnServer(kind: kind),
          confirm: true,
          note: '由服务端查找「$scope」内的失败任务。',
          unit: '个类型',
        );
      case 'cancel':
        await _runBatch(
          '取消全部可取消任务',
          () => notifier.cancelAll(kind: kind),
          confirm: true,
          note: '操作范围：$scope',
        );
      case 'delete':
        await _runBatch(
          '删除记录',
          () => notifier.deleteFinished(kind: kind),
          confirm: true,
          note: '操作范围：$scope',
        );
      case 'succeeded':
      case 'done':
        final label = choice == 'succeeded' ? '清理成功记录' : '清理所有已结束记录';
        if (!await _confirm(label, '操作范围：$scope') || !mounted ||
            !identical(client, ref.read(alistClientProvider))) {
          return;
        }
        setState(() => _busy = true);
        try {
          final error = await (choice == 'succeeded'
              ? notifier.clearSucceeded(kind: kind)
              : notifier.clearDone(kind: kind));
          if (mounted) {
            if (error == null) {
              banner('已提交清理');
            } else {
              await _showMessages('清理结果', [error]);
            }
          }
        } finally {
          if (mounted) {
            setState(() => _busy = false);
          }
        }
    }
  }

  Future<bool> _confirm(String action, String? note) async {
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: action,
        destructive: true,
        child: note == null ? null : Text(note),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('返回'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('确认'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _runBatch(
    String action,
    Future<TaskBatchResult> Function() request, {
    bool confirm = false,
    String? note,
    String unit = '项',
  }) async {
    if (_busy) {
      return;
    }
    final client = ref.read(alistClientProvider);
    if (confirm && !await _confirm(action, note)) {
      return;
    }
    if (!mounted || _busy || !identical(client, ref.read(alistClientProvider))) {
      return;
    }
    setState(() => _busy = true);
    try {
      final result = await request();
      if (!mounted) {
        return;
      }
      if (result.errors.isNotEmpty) {
        await _showMessages(
          '$action结果',
          ['已提交 ${result.accepted} $unit，${result.rejected} $unit失败', ...result.errors],
        );
      } else {
        banner(result.accepted == 0 ? '没有可操作的任务' : '已提交 ${result.accepted} $unit');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _showMessages(String title, List<String> messages) async {
    await showSheet<void>(
      context: context,
      props: const SheetProps(detents: [0.55]),
      builder: (sheetContext) => SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(title, style: AppTextStyle.title3.of(sheetContext)),
            for (final message in messages)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: SelectableText(message),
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
    required this.canceled,
    required this.filter,
    required this.kind,
    required this.selecting,
    required this.onFilter,
    required this.onKind,
    required this.onSelect,
    required this.onManage,
    required this.onRefresh,
  });

  final int total;
  final int running;
  final int done;
  final int failed;
  final int canceled;
  final int filter;
  final String? kind;
  final bool selecting;
  final ValueChanged<int> onFilter;
  final VoidCallback onKind;
  final VoidCallback? onSelect;
  final VoidCallback? onManage;
  final Future<void> Function() onRefresh;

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
              RefreshAction(onRefresh: onRefresh),
              TextButton(
                onPressed: onSelect,
                child: Text(selecting ? '完成' : '多选'),
              ),
              TextButton(onPressed: onManage, child: const Text('管理')),
            ],
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: onKind,
              child: Text(kind == null ? '全部类型' : AlistTask.labelForKind(kind!)),
            ),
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
                const SizedBox(width: 8),
                _FilterChip(
                  label: '已取消',
                  count: canceled,
                  active: filter == 4,
                  onTap: () => onFilter(4),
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
  const _TaskCard({
    super.key,
    required this.task,
    required this.selecting,
    required this.selected,
    required this.onSelect,
  });

  final AlistTask task;
  final bool selecting;
  final bool selected;
  final VoidCallback? onSelect;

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
    final content = ServerTaskContent.fromTask(task);
    final summary = content.subject.isEmpty
        ? '服务端未提供任务内容'
        : content.subject;
    final subtitle = [
      task.state.label,
      if (task.totalBytes > 0) formatBytes(task.totalBytes),
    ].join(' · ');
    final client = ref.read(alistClientProvider);

    return PressRegion(
      onTap: selecting
          ? onSelect
          : client == null || task.id.isEmpty
          ? null
          : () => Navigator.of(context).push<void>(
                pageRoute<void>(
                  (_) => _TaskDetails(initial: task, client: client),
                  name: 'server-task-details',
                ),
              ),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: ShapeDecoration(
          color: selected
              ? colorScheme.primary.withValues(alpha: 0.12)
              : SurfaceLevel.card.colorOf(colorScheme),
          shape: AppShape.lg,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (running)
                  ProgressRing(
                    value: task.hasProgress ? task.progress / 100 : null,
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
                        content.operation ?? task.typeLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.listTitleStyle,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        summary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: context.listSubtitleStyle,
                      ),
                      if (content.destination case final String destination)
                        if (destination.isNotEmpty)
                          Text(
                            '目标 $destination',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.listSubtitleStyle,
                          ),
                      const SizedBox(height: 4),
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
                if (selecting)
                  Checkbox(
                    value: selected,
                    onChanged: onSelect == null ? null : (_) => onSelect!(),
                    isCircle: true,
                  )
                else if (client != null && task.id.isNotEmpty) ...[
                  GlyphIcon(
                    AppGlyphs.chevronForward,
                    size: 14,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  _PillButton(
                    glyph: AppGlyphs.more,
                    onPressed: () => unawaited(_showTaskActions(
                      context, task, notifier, client,
                    )),
                  ),
                ],
              ],
            ),
            if (running && task.hasProgress) ...[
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
                  task.isFailed
                      ? '任务失败 · 点击查看错误'
                      : '服务端报告错误 · 点击查看详情',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: colorScheme.error),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

const _taskDeletionNote = '删除只移除记录。正在运行的任务可能继续执行。';

Future<void> _showTaskActions(
  BuildContext context,
  AlistTask task,
  ServerTaskNotifier notifier,
  AlistClient client, {
  Future<void> Function()? onChanged,
}) async {
  final choice = await showSheet<String>(
    context: context,
    props: const SheetProps(detents: [0.45]),
    builder: (sheetContext) => SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('任务操作', style: AppTextStyle.title3.of(sheetContext)),
          if (task.canCancel)
            TextButton(
              onPressed: () => Navigator.of(sheetContext).pop('cancel'),
              child: const Text('取消任务'),
            ),
          if (task.canRetry)
            TextButton(
              onPressed: () => Navigator.of(sheetContext).pop('retry'),
              child: const Text('重试任务'),
            ),
          TextButton(
            onPressed: () => Navigator.of(sheetContext).pop('delete'),
            child: const Text('删除记录'),
          ),
        ],
      ),
    ),
  );
  if (choice == null || !context.mounted || !notifier.isCurrentSite(client)) {
    return;
  }
  if (choice == 'delete') {
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: '删除任务记录',
        destructive: true,
        child: const Text(_taskDeletionNote),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('返回'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted || !notifier.isCurrentSite(client)) {
      return;
    }
  }
  final error = await (switch (choice) {
    'cancel' => notifier.cancel(task),
    'retry' => notifier.retry(task),
    _ => notifier.delete(task),
  });
  if (!context.mounted || !notifier.isCurrentSite(client)) {
    return;
  }
  if (error != null) {
    banner(error, level: BannerLevel.error);
  } else {
    banner('已提交任务操作');
    await onChanged?.call();
  }
}

final _taskDetailsProvider = FutureProvider.autoDispose
    .family<AlistTask, ({AlistClient client, String kind, String id})>(
      (ref, key) {
        final token = CancelToken();
        ref.onDispose(token.cancel);
        return key.client.taskInfo(key.id, kind: key.kind, cancelToken: token);
      },
      retry: (_, _) => null,
    );

class _TaskDetails extends ConsumerWidget {
  const _TaskDetails({required this.initial, required this.client});

  final AlistTask initial;
  final AlistClient client;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!identical(ref.watch(alistClientProvider), client)) {
      return SafeArea(
        child: Column(
          children: [
            _header(context),
            const Expanded(child: Center(child: Text('当前站点已切换'))),
          ],
        ),
      );
    }
    final detailProvider = _taskDetailsProvider((
      client: client,
      kind: initial.kind,
      id: initial.id,
    ));
    final result = ref.watch(detailProvider);
    final task = result.value ?? initial;
    final content = ServerTaskContent.fromTask(task);
    final creatorRole = switch (task.creatorRole) {
      0 => '普通用户（0）',
      1 => '访客（1）',
      2 => '管理员（2）',
      -1 => '未知（-1）',
      _ => task.creatorRole.toString(),
    };
    final serverName = ServerTaskContent.serverName(task);
    final fields = <(String, String)>[
      ('任务类型', content.operation ?? task.typeLabel),
      ('任务分类标识', task.kind),
      ('任务 ID', task.id),
      ('任务内容', content.subject),
      if (serverName != content.subject) ('服务端名称', serverName),
      ('来源', content.source ?? ''),
      ('目标', content.destination ?? ''),
      ('归档内路径', content.entry ?? ''),
      ('状态', task.state.label),
      if (task.stateCode case final int code) ('服务端状态码', '$code'),
      if (task.hasProgress) ('进度', '${task.reportedProgress ?? task.progress}%'),
      ('服务端状态说明', task.status),
      if (task.hasTotalBytes)
        ('总大小', task.totalBytes > 0
            ? '${formatBytes(task.totalBytes)}（${task.totalBytes} 字节）'
            : '${task.totalBytes} 字节'),
      ('创建者', task.creator),
      if (task.hasCreatorRole) ('创建者角色', creatorRole),
      if (task.startTime case final DateTime time)
        ('开始时间', _dateTime(time)),
      if (task.endTime case final DateTime time)
        ('结束时间', _dateTime(time)),
      (task.isFinished ? '耗时' : '已用时间', task.elapsedLabel),
      ('错误信息', task.error),
    ];
    final failure = result.error;
    return SafeArea(
      child: Column(
        children: [
          _header(
            context,
            onRefresh: () async {
              if (!result.isLoading) {
                await ref.refresh(detailProvider.future);
              }
            },
            onActions: result.isLoading || failure != null ? null : () {
              final notifier = ref.read(serverTaskProvider.notifier);
              unawaited(_showTaskActions(
                context,
                task,
                notifier,
                client,
                onChanged: () async {
                  // 删除后详情接口会返回 404，关闭已被删除的详情。
                  try {
                    await ref.refresh(detailProvider.future);
                  } on AlistException catch (error) {
                    if (error.statusCode == 404 && context.mounted) {
                      Navigator.of(context).pop();
                    }
                  }
                },
              ));
            },
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                if (result.isLoading)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: Text('正在获取服务端详情…'),
                  ),
                if (failure != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      failure is AlistException
                          ? '获取详情失败，显示上次取得的记录。\n${failure.message}'
                          : '获取详情失败，显示上次取得的记录。',
                      style: TextStyle(color: context.colorScheme.error),
                    ),
                  ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  decoration: ShapeDecoration(
                    color: SurfaceLevel.card.colorOf(context.colorScheme),
                    shape: AppShape.lg,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (label, value) in fields)
                        if (value.trim().isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 9),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(label, style: context.listSubtitleStyle),
                                const SizedBox(height: 3),
                                SelectableText(value, style: context.listTitleStyle),
                              ],
                            ),
                          ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(
    BuildContext context, {
    Future<void> Function()? onRefresh,
    VoidCallback? onActions,
  }) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
        child: Row(
          children: [
            _PillButton(
              glyph: AppGlyphs.arrowBack,
              onPressed: () => Navigator.of(context).pop(),
            ),
            const SizedBox(width: 12),
            Expanded(child: Text('任务详情', style: AppTextStyle.pageTitle.of(context))),
            if (onRefresh != null) RefreshAction(onRefresh: onRefresh),
            if (onActions != null)
              _PillButton(glyph: AppGlyphs.more, onPressed: onActions),
          ],
        ),
      );

  static String _dateTime(DateTime time) =>
      time.toLocal().toIso8601String().replaceFirst('T', ' ');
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
