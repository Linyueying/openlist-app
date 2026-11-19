import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/alist_client.dart';
import '../utils/app_logger.dart';
import 'app_providers.dart';

/// 服务端后台任务中心。
///
/// 与「传输」页签不同：那里的队列跑在 App 进程里，关掉就没了；
/// 这里的任务跑在 OpenList 服务端，App 只是轮询。
/// 服务端把任务按来源拆成多套接口（上传/复制/移动/离线下载/解压/种子…），
/// 这里多路并发拉取后按开始时间合并成一条列表。
class ServerTaskNotifier extends Notifier<List<AlistTask>> {
  Timer? _timer;
  var _loading = false;

  @override
  List<AlistTask> build() {
    ref.onDispose(_stopPolling);
    // 进入页面就拉一次
    Future.microtask(() => refresh());
    return const [];
  }

  /// 正在跑的（等待 / 进行 / 重试中）有多少个。
  int get activeCount => state.where((task) => task.isRunning).length;

  /// 有未结束任务时用短间隔，全部结束就退到长间隔，
  /// 这样空闲时不打请求，下载跑起来时进度又是连贯的。
  bool get _hasActive => state.any((task) => !task.isFinished);

  /// 刷新一次；失败只记日志，不打断界面。
  ///
  /// [includeDone] 为 false 时只拉「未结束」任务，省掉一半请求；
  /// 上一轮已知的已结束行先保留，等下一次全量刷新再校正。
  Future<void> refresh({bool includeDone = true}) async {
    if (_loading) {
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    _loading = true;
    try {
      final tasks = await client.allTasks(includeDone: includeDone);
      if (!ref.mounted) {
        return;
      }
      if (includeDone) {
        state = tasks;
      } else {
        // 保留上一轮已结束的行，再并上本次未结束的行，避免完成的任务突然消失
        final merged = <String, AlistTask>{
          for (final task in state)
            if (task.isFinished) _taskKey(task): task,
        };
        for (final task in tasks) {
          merged[_taskKey(task)] = task;
        }
        state = merged.values.toList()
          ..sort((a, b) {
            final at = a.startTime?.millisecondsSinceEpoch ?? 0;
            final bt = b.startTime?.millisecondsSinceEpoch ?? 0;
            return bt.compareTo(at);
          });
      }
    } on AlistException catch (error) {
      appLogger.error('任务', '拉取任务失败：${error.message}');
    } finally {
      _loading = false;
    }
  }

  static String _taskKey(AlistTask task) => '${task.kind}:${task.id}';

  /// 开始轮询：固定节拍，但没活跃任务时跳过请求。
  void startPolling() {
    _stopPolling();
    unawaited(refresh());
    _timer = Timer.periodic(const Duration(milliseconds: 1500), (_) {
      if (!_hasActive && state.isNotEmpty) {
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
      await refresh();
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
      state = state
          .where((item) => !(item.id == task.id && item.kind == task.kind))
          .toList(growable: false);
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
      await refresh();
      return null;
    } on AlistException catch (error) {
      return error.message;
    }
  }

  Future<String?> clearDone() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return '尚未登录';
    }
    try {
      await client.clearAllDoneTasks();
      await refresh();
      return null;
    } on AlistException catch (error) {
      return error.message;
    }
  }

  /// 只清理「成功」记录（保留失败/取消）。`clear_succeeded`。
  Future<String?> clearSucceeded() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return '尚未登录';
    }
    try {
      for (final kind in AlistClient.taskKinds) {
        await client.clearSucceededTasks(kind);
      }
      await refresh();
      return null;
    } on AlistException catch (error) {
      return error.message;
    }
  }

  /// 删除已结束的任务记录（`delete_some`，按分类批量）。
  Future<String?> deleteFinished() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return '尚未登录';
    }
    final groups = <String, List<String>>{};
    for (final task in state.where((task) => task.isFinished)) {
      (groups[task.kind] ??= []).add(task.id);
    }
    if (groups.isEmpty) {
      return null;
    }
    try {
      for (final entry in groups.entries) {
        await client.deleteTasks(entry.key, entry.value);
      }
      await refresh();
      return null;
    } on AlistException catch (error) {
      return error.message;
    }
  }

  /// 重试所有可重试的失败任务：按分类走 `retry_some` 批量提交。
  Future<int> retryAllFailed() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return 0;
    }
    final groups = <String, List<String>>{};
    for (final task in state.where((task) => task.canRetry)) {
      (groups[task.kind] ??= []).add(task.id);
    }
    var done = 0;
    for (final entry in groups.entries) {
      try {
        await client.retryTasks(entry.key, entry.value);
        done += entry.value.length;
      } on AlistException catch (error) {
        appLogger.error('任务', '批量重试 ${entry.key} 失败：${error.message}');
      }
    }
    await refresh();
    return done;
  }

  /// 取消所有未结束任务：按分类走 `cancel_some` 批量提交。
  Future<int> cancelAll() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return 0;
    }
    final groups = <String, List<String>>{};
    for (final task in state.where((task) => task.isRunning)) {
      (groups[task.kind] ??= []).add(task.id);
    }
    var done = 0;
    for (final entry in groups.entries) {
      try {
        await client.cancelTasks(entry.key, entry.value);
        done += entry.value.length;
      } on AlistException catch (error) {
        appLogger.error('任务', '批量取消 ${entry.key} 失败：${error.message}');
      }
    }
    await refresh();
    return done;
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
