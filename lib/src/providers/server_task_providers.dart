import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/alist_client.dart';
import '../utils/app_logger.dart';
import 'app_providers.dart';

typedef TaskBatchResult = ({
  int accepted,
  int rejected,
  List<String> errors,
});

typedef _TaskSection = ({String kind, bool finished});

typedef TaskReadStatus = ({
  bool loading,
  List<String> errors,
  Set<String> unsupported,
});

class ServerTaskReadStatus extends Notifier<TaskReadStatus> {
  @override
  TaskReadStatus build() => (
    loading: false,
    errors: const [],
    unsupported: const {},
  );

  void update({
    required bool loading,
    List<String>? errors,
    Set<String>? unsupported,
  }) {
    state = (
      loading: loading,
      errors: errors ?? state.errors,
      unsupported: unsupported ?? state.unsupported,
    );
  }
}

final serverTaskReadStatusProvider =
    NotifierProvider<ServerTaskReadStatus, TaskReadStatus>(
      ServerTaskReadStatus.new,
    );

/// 服务端后台任务中心。
///
/// 与「传输」页签不同：那里的队列跑在 App 进程里，关掉就没了；
/// 这里的任务跑在 OpenList 服务端，App 只是轮询。
/// 服务端把任务按来源拆成多套接口（上传/复制/移动/离线下载/解压/种子…），
/// 这里多路并发拉取后按开始时间合并成一条列表。
class ServerTaskNotifier extends Notifier<List<AlistTask>> {
  Timer? _timer;
  AlistClient? _loadingClient;
  Future<void>? _refreshing;
  bool _refreshIncludesDone = false;
  final _sectionRows = <_TaskSection, List<AlistTask>>{};
  final _sectionErrors = <_TaskSection, AlistException>{};

  @override
  List<AlistTask> build() {
    ref.onDispose(_stopPolling);
    ref.listen(alistClientProvider, (previous, next) {
      if (identical(previous, next)) {
        return;
      }
      _sectionRows.clear();
      _sectionErrors.clear();
      state = const [];
      ref.read(serverTaskReadStatusProvider.notifier).update(
        loading: false,
        errors: const [],
        unsupported: const {},
      );
      unawaited(refresh());
    });
    // 进入页面就拉一次
    Future.microtask(() => refresh());
    return const [];
  }

  /// 正在跑的（等待 / 进行 / 重试中）有多少个。
  int get activeCount => state.where((task) => task.isRunning).length;

  /// 有未结束任务时用短间隔，全部结束就退到长间隔，
  /// 这样空闲时不打请求，下载跑起来时进度又是连贯的。
  bool get _hasActive => state.any((task) => task.isRunning);

  Future<void> refresh({bool includeDone = true, bool afterCurrent = false}) async {
    if (!ref.mounted) {
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    final pending = identical(client, _loadingClient) ? _refreshing : null;
    if (pending != null) {
      final needsFull = includeDone && !_refreshIncludesDone;
      await pending;
      if ((afterCurrent || needsFull) && isCurrentSite(client)) {
        await refresh(includeDone: includeDone);
      }
      return;
    }
    _loadingClient = client;
    _refreshIncludesDone = includeDone;
    final operation = _loadSections(client, includeDone: includeDone);
    _refreshing = operation;
    try {
      await operation;
    } finally {
      if (identical(_refreshing, operation)) {
        _refreshing = null;
        _loadingClient = null;
      }
    }
  }

  bool isCurrentSite(AlistClient client) =>
      ref.mounted && identical(client, ref.read(alistClientProvider));

  Future<void> _loadSections(AlistClient client, {required bool includeDone}) async {
    final read = ref.read(serverTaskReadStatusProvider.notifier);
    if (_sectionRows.isEmpty) {
      read.update(loading: true);
    }
    await Future.wait([
      for (final kind in AlistClient.taskKinds) _loadKind(client, kind, includeDone),
    ]);
    if (!isCurrentSite(client)) {
      return;
    }
    final merged = <(String, String), AlistTask>{};
    for (final finished in [false, true]) {
      for (final kind in AlistClient.taskKinds) {
        final rows = _sectionRows[(kind: kind, finished: finished)] ?? const [];
        for (final task in rows) {
          final key = (kind, task.id);
          // 快轮询时旧的 done 记录不能盖掉刚重试、已经回到 undone 的任务。
          if (!finished ||
              !merged.containsKey(key) ||
              (includeDone && !_sectionErrors.containsKey((kind: kind, finished: true)))) {
            merged[key] = task;
          }
        }
      }
    }
    state = merged.values.toList(growable: false);
    final unsupported = AlistClient.taskKinds.where(_isUnsupported).toSet();
    final errors = [
      for (final entry in _sectionErrors.entries)
        if (!unsupported.contains(entry.key.kind))
          '${AlistTask.labelForKind(entry.key.kind)}'
          '${entry.key.finished ? ' · 已结束' : ' · 未结束'}：${entry.value.message}',
    ];
    if (_sectionRows.isEmpty && errors.isEmpty && _sectionErrors.isNotEmpty) {
      errors.add('当前站点未返回可用的任务列表');
    }
    read.update(loading: false, errors: errors, unsupported: unsupported);
  }

  bool _isUnsupported(String kind) => [false, true].every((finished) {
    final section = (kind: kind, finished: finished);
    return _sectionErrors[section]?.statusCode == 404 &&
        !_sectionRows.containsKey(section);
  });

  Future<void> _loadKind(AlistClient client, String kind, bool includeDone) async {
    final activeKey = (kind: kind, finished: false);
    final oldActive = _sectionRows[activeKey];
    for (final finished in [false, if (includeDone) true]) {
      if (!isCurrentSite(client)) {
        return;
      }
      final key = (kind: kind, finished: finished);
      try {
        final tasks = await client.taskListSection(kind: kind, finished: finished);
        if (!isCurrentSite(client)) {
          return;
        }
        _sectionRows[key] = tasks;
        _sectionErrors.remove(key);
      } on AlistException catch (error) {
        if (isCurrentSite(client)) {
          _sectionErrors[key] = error;
        }
      }
    }
    if (!isCurrentSite(client)) {
      return;
    }
    final doneKey = (kind: kind, finished: true);
    final active = _sectionRows[activeKey] ?? const <AlistTask>[];
    if (includeDone && !_sectionErrors.containsKey(doneKey)) {
      // 同一任务可能在两次请求之间完成。旧的进行中记录不能在下一轮回弹。
      final finished = {
        for (final task in _sectionRows[doneKey] ?? const <AlistTask>[]) task.id,
      };
      if (_sectionRows.containsKey(activeKey)) {
        _sectionRows[activeKey] = active
            .where((task) => !finished.contains(task.id))
            .toList(growable: false);
      }
    } else if (oldActive != null) {
      final rows = {
        for (final task in oldActive) task.id: task,
        for (final task in active) task.id: task,
      };
      _sectionRows[activeKey] = rows.values.toList(growable: false);
    }
  }

  /// 开始轮询：固定节拍，但没活跃任务时跳过请求。
  void startPolling() {
    _stopPolling();
    unawaited(refresh());
    _timer = Timer.periodic(const Duration(milliseconds: 1500), (_) {
      if (!_hasActive) {
        // 全部结束：降频，每 8 个节拍（12s）才复查一次
        _idleTicks++;
        if (_idleTicks < 8) {
          return;
        }
        _idleTicks = 0;
      }
      // 有任务在跑时，快节拍只拉未结束的（省一半请求）；
      // 每 5 拍（约 7.5s）或空闲时做一次全量，补齐刚结束的任务。
      _tick++;
      final includeDone = !_hasActive || _tick % 5 == 0;
      unawaited(refresh(includeDone: includeDone));
    });
  }

  var _idleTicks = 0;
  var _tick = 0;

  void _stopPolling() {
    _timer?.cancel();
    _timer = null;
    _idleTicks = 0;
  }

  /// 页面不可见 / 销毁时停掉轮询。
  void stopPolling() => _stopPolling();

  Future<String?> cancel(AlistTask task) async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return '尚未登录';
    }
    try {
      await client.cancelTask(task.id, kind: task.kind);
      await refresh(afterCurrent: true);
      return null;
    } on AlistException catch (error) {
      return error.message;
    }
  }

  Future<String?> delete(AlistTask task) async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return '尚未登录';
    }
    try {
      await client.deleteTask(task.id, kind: task.kind);
      if (isCurrentSite(client)) {
        final key = {(task.kind, task.id)};
        _removeConfirmed(key);
        await refresh(afterCurrent: true);
        if (isCurrentSite(client)) {
          _removeConfirmed(key);
        }
      }
      return null;
    } on AlistException catch (error) {
      return error.message;
    }
  }

  Future<String?> retry(AlistTask task) async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return '尚未登录';
    }
    try {
      await client.retryTask(task.id, kind: task.kind);
      await refresh(afterCurrent: true);
      return null;
    } on AlistException catch (error) {
      return error.message;
    }
  }

  Future<String?> clearDone({String? kind}) => _clearTasks(
    (client, target) => client.clearDoneTasks(kind: target),
    kind: kind,
  );

  Future<String?> clearSucceeded({String? kind}) => _clearTasks(
    (client, target) => client.clearSucceededTasks(target),
    kind: kind,
  );

  Future<TaskBatchResult> retryFailedOnServer({String? kind}) => _applyByKind(
    (client, target) => client.retryFailedTasks(target),
    kind: kind,
    retryOnly: true,
  );

  Future<String?> _clearTasks(
    Future<void> Function(AlistClient, String) action, {
    String? kind,
  }) async {
    final result = await _applyByKind(action, kind: kind);
    return result.errors.isEmpty ? null : result.errors.join('\n');
  }

  Future<TaskBatchResult> _applyByKind(
    Future<void> Function(AlistClient, String) action, {
    String? kind,
    bool retryOnly = false,
  }) async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return (accepted: 0, rejected: 1, errors: const ['尚未登录']);
    }
    final kinds = kind == null ? AlistClient.taskKinds : [kind];
    final errors = <String>[];
    var accepted = 0;
    for (final target in kinds) {
      if (!isCurrentSite(client)) {
        errors.add('当前站点已切换');
        break;
      }
      if (retryOnly && !AlistClient.supportsTaskRetry(target)) {
        continue;
      }
      if (kind == null && _isUnsupported(target)) {
        continue;
      }
      try {
        await action(client, target);
        accepted++;
      } on AlistException catch (error) {
        errors.add('${AlistTask.labelForKind(target)}：${error.message}');
      }
    }
    if (isCurrentSite(client)) {
      await refresh(afterCurrent: true);
    }
    return (accepted: accepted, rejected: errors.length, errors: errors);
  }

  Future<TaskBatchResult> deleteFinished({String? kind}) => deleteSelected(
    state.where((task) => task.isFinished && (kind == null || task.kind == kind)),
  );

  Future<TaskBatchResult> cancelAll({String? kind}) => cancelSelected(
    state.where((task) => kind == null || task.kind == kind),
  );

  Future<TaskBatchResult> cancelSelected(Iterable<AlistTask> tasks) => _applyBatch(
    tasks.where((task) => task.canCancel),
    (client, kind, ids) => client.cancelTasks(kind, ids),
  );

  Future<TaskBatchResult> retrySelected(Iterable<AlistTask> tasks) => _applyBatch(
    tasks.where((task) => task.canRetry),
    (client, kind, ids) => client.retryTasks(kind, ids),
  );

  Future<TaskBatchResult> deleteSelected(Iterable<AlistTask> tasks) => _applyBatch(
    tasks,
    (client, kind, ids) => client.deleteTasks(kind, ids),
    removeAccepted: true,
  );

  void _removeConfirmed(Set<(String, String)> keys) {
    bool keep(AlistTask task) => !keys.contains((task.kind, task.id));
    _sectionRows.updateAll((_, tasks) => tasks.where(keep).toList(growable: false));
    state = state.where(keep).toList(growable: false);
  }

  Future<TaskBatchResult> _applyBatch(
    Iterable<AlistTask> tasks,
    Future<Map<String, String>> Function(AlistClient, String, List<String>) action, {
    bool removeAccepted = false,
  }) async {
    final groups = <String, Set<String>>{};
    for (final task in tasks) {
      if (task.id.isNotEmpty) {
        (groups[task.kind] ??= {}).add(task.id);
      }
    }
    final total = groups.values.fold<int>(0, (sum, ids) => sum + ids.length);
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return (accepted: 0, rejected: total, errors: const ['尚未登录']);
    }
    var accepted = 0;
    final deleted = <(String, String)>{};
    final errors = <String>[];
    for (final entry in groups.entries) {
      if (!isCurrentSite(client)) {
        errors.add('当前站点已切换');
        break;
      }
      final label = AlistTask.labelForKind(entry.key);
      try {
        final failures = await action(client, entry.key, entry.value.toList());
        accepted += entry.value.length - failures.length;
        if (removeAccepted) {
          deleted.addAll([
            for (final id in entry.value)
              if (!failures.containsKey(id)) (entry.key, id),
          ]);
        }
        for (final failure in failures.entries) {
          errors.add('$label · ${failure.key}：${failure.value}');
        }
      } on AlistException catch (error) {
        errors.add('$label：${error.message}');
      }
    }
    if (isCurrentSite(client)) {
      await refresh(afterCurrent: true);
      if (deleted.isNotEmpty && isCurrentSite(client)) {
        _removeConfirmed(deleted);
      }
    }
    return (accepted: accepted, rejected: total - accepted, errors: errors);
  }
}

final serverTaskProvider =
    NotifierProvider<ServerTaskNotifier, List<AlistTask>>(
      ServerTaskNotifier.new,
    );

/// 站点可用的离线下载工具名（`["aria2","qBittorrent",…]`）。
///
/// 空列表表示服务端没配置任何工具，页面据此隐藏「离线下载」入口。
/// 带上目标目录：目标存储的原生工具（115 / PikPak / 迅雷）要靠 path 才会列出来。
final offlineDownloadToolsProvider =
    FutureProvider.family<List<String>, String>((ref, path) async {
      final client = ref.watch(alistClientProvider);
      if (client == null) {
        return const [];
      }
      try {
        return await client.offlineDownloadTools(path: path);
      } on AlistException catch (error) {
        appLogger.error('离线下载', '工具列表获取失败：${error.message}');
        return const [];
      }
    });
