import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/alist_client.dart';
import '../utils/app_logger.dart';
import '../utils/download_location.dart';
import '../utils/free_data.dart';
import '../utils/network_info.dart';
import '../utils/transfer_channel.dart';
import 'app_providers.dart';
import 'offline_provider.dart';

/// 超过这个大小才走分片上传（小文件用单次 PUT 更快）。
const int _multipartThreshold = 8 * 1024 * 1024;

enum TransferDirection { upload, download }

enum TransferStatus { queued, running, paused, completed, failed, canceled }

/// 一条传输任务。进度用 0..1 表示，未知大小时为 null。
class TransferTask {
  const TransferTask({
    required this.id,
    required this.name,
    required this.path,
    required this.direction,
    this.total = 0,
    this.done = 0,
    this.status = TransferStatus.queued,
    this.error,
    this.localPath,
    this.isDirectory = false,
    this.zeroRated = false,
    this.zeroRatedHost = '',
    this.inFlight = 0,
    this.offline = false,
    this.speed = 0,
  });

  final String id;
  final String name;

  /// 服务器上的目标路径（上传）或源路径（下载）。
  final String path;
  final TransferDirection direction;
  final int total;
  final int done;

  /// 瞬时速度（字节/秒）。只在 running 时有意义，纯展示，不落盘。
  final double speed;
  final TransferStatus status;
  final String? error;

  /// 上传时的本地文件 / 下载后的本地落点。
  final String? localPath;

  /// 整目录打包下载的任务：`done/total` 表示已打包文件数，不是字节数。
  final bool isDirectory;

  /// 是否为「离线可用」下载：落到私有 offline 目录，完成后写进离线清单。
  final bool offline;

  /// 这次下载是否走了移动云盘免流直链（落点 ∈ 免流域名 + 移动蜂窝）。
  /// 仅作完成后的提示，不参与任何计费判断。
  final bool zeroRated;

  /// 免流直链的实际落点域名；[zeroRated] 为 true 时才有值，供卡片弹窗展示。
  final String zeroRatedHost;

  double? get progress {
    if (total <= 0) {
      return status == TransferStatus.completed ? 1 : null;
    }
    return (done / total).clamp(0.0, 1.0);
  }

  int get percent => ((progress ?? 0) * 100).round();

  bool get isActive =>
      status == TransferStatus.queued || status == TransferStatus.running;

  bool get isPaused => status == TransferStatus.paused;

  /// 暂停后仍要看得见断点，只是不占前台服务与并发槽。
  bool get showsProgress => isActive || isPaused;

  /// 已交给 socket、服务端还没回执的字节：只用于把进度条画平滑，
  /// 不写进 done —— 真值永远是对端确认过的字节。
  final int inFlight;

  int get displayDone => total > 0
      ? math.min(total, done + inFlight)
      : done + inFlight;

  double? get displayProgress {
    if (total <= 0) {
      return progress;
    }
    final shown = (displayDone / total).clamp(0.0, 1.0);
    // 重传时 inFlight 归零不能让进度条倒着走
    return math.max<double>(progress ?? 0.0, shown);
  }

  int get displayPercent => ((displayProgress ?? 0) * 100).round();

  /// 按当前速度估算的剩余时间；总大小未知、还没测出速度或为目录任务时为 null。
  Duration? get remaining {
    if (total <= 0 || isDirectory || speed < 1) {
      return null;
    }
    final left = total - displayDone;
    if (left <= 0) {
      return Duration.zero;
    }
    final seconds = left / speed;
    if (!seconds.isFinite || seconds > 86400) {
      return null;
    }
    return Duration(seconds: seconds.round());
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'path': path,
        'direction': direction.name,
        'total': total,
        'done': done,
        'status': status.name,
        'error': error,
        'localPath': localPath,
        'isDirectory': isDirectory,
        'offline': offline,
        'zeroRated': zeroRated,
        'zeroRatedHost': zeroRatedHost,
      };

  /// 磁盘里的记录可能来自旧版本或被改坏，字段一律兜底，别让一条脏数据
  /// 把整条队列恢复失败。
  factory TransferTask.fromJson(Map<dynamic, dynamic> json) {
    int asInt(Object? value) => value is int
        ? value
        : (value is num
            ? value.toInt()
            : int.tryParse('${value}') ?? 0);
    String? asText(Object? value) =>
        value is String && value.isNotEmpty ? value : null;
    return TransferTask(
      id: asText(json['id']) ?? '',
      name: asText(json['name']) ?? '',
      path: asText(json['path']) ?? '',
      direction: _enumByName(
        TransferDirection.values,
        asText(json['direction']),
        TransferDirection.download,
      ),
      total: asInt(json['total']),
      done: asInt(json['done']),
      status: _enumByName(
        TransferStatus.values,
        asText(json['status']),
        TransferStatus.paused,
      ),
      error: asText(json['error']),
      localPath: asText(json['localPath']),
      isDirectory: json['isDirectory'] == true,
      offline: json['offline'] == true,
      zeroRated: json['zeroRated'] == true,
      zeroRatedHost: asText(json['zeroRatedHost']) ?? '',
    );
  }

  static T _enumByName<T extends Enum>(
    List<T> values,
    String? name,
    T fallback,
  ) {
    if (name != null) {
      for (final value in values) {
        if (value.name == name) {
          return value;
        }
      }
    }
    return fallback;
  }

  TransferTask copyWith({
    String? name,
    int? total,
    int? done,
    TransferStatus? status,
    String? error,
    bool clearError = false,
    String? localPath,
    bool? isDirectory,
    bool? offline,
    bool? zeroRated,
    String? zeroRatedHost,
    int? inFlight,
    double? speed,
  }) => TransferTask(
    id: id,
    name: name ?? this.name,
    path: path,
    direction: direction,
    total: total ?? this.total,
    done: done ?? this.done,
    status: status ?? this.status,
    error: clearError ? null : (error ?? this.error),
    localPath: localPath ?? this.localPath,
    isDirectory: isDirectory ?? this.isDirectory,
    offline: offline ?? this.offline,
    zeroRated: zeroRated ?? this.zeroRated,
    zeroRatedHost: zeroRatedHost ?? this.zeroRatedHost,
    inFlight: inFlight ?? this.inFlight,
    speed: speed ?? this.speed,
  );
}

/// 传输队列。上传与下载共用一条队列：
/// - 下载并行数、上传并行数、限速、仅 WiFi 都由设置里的传输偏好决定；
/// - 单个上传在片内已按 4 路并发，多文件并行再叠加容易撞服务端
///   `max_connections` 或存储端 429，所以上传并行默认仍是 1。
class TransferNotifier extends Notifier<List<TransferTask>> {
  final _jobs = <String, CancelToken>{};
  var _serial = 0;

  /// 下载并行的默认上限（与偏好默认值一致；测试也引用它）。
  static const int maxConcurrentDownloads = 3;

  /// 正在执行的任务总数（上传 + 下载）。
  var _activeCount = 0;

  /// 正在执行的下载数。
  var _activeDownloads = 0;

  /// 正在执行的上传数（并行上限读偏好）。
  var _activeUploads = 0;

  /// 仅 WiFi 模式下「等网络恢复」的轮询计时器。
  Timer? _wifiRecheckTimer;

  int get _maxDownloads {
    final value = ref.read(preferencesProvider).maxConcurrentDownloads;
    return value < 1 ? 1 : (value > 6 ? 6 : value);
  }

  int get _maxUploads {
    final value = ref.read(preferencesProvider).maxConcurrentUploads;
    return value < 1 ? 1 : (value > 3 ? 3 : value);
  }

  /// 防止 `_drain` 重入。
  var _pumping = false;

  /// 队列快照写盘：进程被杀时内存里的 List 会一起消失，断点文件与服务端
  /// 会话都还在，但没有任务记录就没人去接上它们。
  static const String _queueKey = 'openlist.transfer_queue.v1';
  Timer? _persistTimer;
  Future<void> _restored = Future<void>.value();
  bool _restoring = false;

  /// 片内「已交给 socket」的字节，按任务号合并进 100ms 的进度刷新。
  /// 它只喂显示层，不进 done、不写盘。
  final _pendingInFlight = <String, int>{};
  DateTime? _lastProgressPersistAt;

  @override
  List<TransferTask> build() {
    // 通知栏上的「全部取消」：原生侧只能广播一个事件回来，
    // 真正取消由这里执行（CancelToken 都在本类手里）
    final cancelSub = transferNotifications.onCancelAll.listen((_) {
      unawaited(cancelAllActive());
    });
    ref.onDispose(() {
      cancelSub.cancel();
      for (final token in _jobs.values) {
        token.cancel();
      }
      _jobs.clear();
      _progressFlushTimer?.cancel();
      _progressFlushTimer = null;
      _persistTimer?.cancel();
      _persistTimer = null;
      _wifiRecheckTimer?.cancel();
      _wifiRecheckTimer = null;
      // 退出时必须真的停掉：这里不该被「还有任务在跑」挡住
      unawaited(_stopForeground(force: true));
    });
    // 传输偏好变化（并发数 / 仅 WiFi）后补一次排空：调大并发或切回 WiFi
    // 时，原本跑不动的排队任务要能立刻续上，不用等下一次入队。
    ref.listen(preferencesProvider, (previous, next) {
      if (previous == null) {
        return;
      }
      final changed =
          previous.maxConcurrentDownloads != next.maxConcurrentDownloads ||
          previous.maxConcurrentUploads != next.maxConcurrentUploads ||
          previous.wifiOnlyTransfer != next.wifiOnlyTransfer;
      if (changed && _hasQueuedTask) {
        unawaited(_drain());
      }
    });
    _restoring = true;
    _restored = _restoreQueue();
    return const [];
  }

  /// 取消所有排队中 / 运行中的任务（通知栏按钮与界面共用）。
  Future<void> cancelAllActive() async {
    final targets = state
        .where((task) => task.isActive || task.isPaused)
        .toList();
    for (final task in targets) {
      cancel(task.id);
    }
    if (targets.isNotEmpty) {
      appLogger.info('传输', '已取消 ${targets.length} 个任务');
    }
  }

  Iterable<TransferTask> get active => state.where((task) => task.isActive);

  /// 进度回调频率远高于状态变更；逐帧复制整张任务表是 O(条数×帧数)，
  /// 长队列里最贵的就是这里。先攒进缓冲区，100ms 合并成一次重建。
  final _pendingProgress = <String, ({int done, int total})>{};
  Timer? _progressFlushTimer;

  /// 每个任务上一次采样的「已传字节 + 采样时间」，用来算瞬时速度。
  final _speedSamples = <String, ({int done, DateTime at})>{};

  void _patchProgress(String id, {required int done, int? total}) {
    if (!ref.mounted) {
      return;
    }
    final previous = _pendingProgress[id];
    _pendingProgress[id] = (
      done: done,
      total: total ?? previous?.total ?? 0,
    );
    _progressFlushTimer ??= Timer(
      const Duration(milliseconds: 100),
      _flushProgress,
    );
  }

  void _flushProgress() {
    _progressFlushTimer?.cancel();
    _progressFlushTimer = null;
    if ((_pendingProgress.isEmpty && _pendingInFlight.isEmpty) ||
        !ref.mounted) {
      return;
    }
    final pending = Map<String, ({int done, int total})>.of(_pendingProgress);
    final inFlight = Map<String, int>.of(_pendingInFlight);
    _pendingProgress.clear();
    _pendingInFlight.clear();
    final now = DateTime.now();
    state = [
      for (final task in state)
        if (pending.containsKey(task.id) || inFlight.containsKey(task.id))
          _applyProgress(
            task,
            done: pending[task.id]?.done ?? task.done,
            total: (pending[task.id]?.total ?? 0) > 0
                ? pending[task.id]!.total
                : task.total,
            inFlight: inFlight[task.id] ?? task.inFlight,
            now: now,
          )
        else
          task,
    ];
    _notifyProgressThrottled();
    // 纯进度刷新也要偶尔落盘：硬杀进程时生命周期钩子不一定来得及跑。
    // 5 秒一次，_schedulePersist 自己还会再合并 250ms。
    final last = _lastProgressPersistAt;
    if (last == null || now.difference(last) >= const Duration(seconds: 5)) {
      _lastProgressPersistAt = now;
      _schedulePersist();
    }
  }

  /// 合并一次进度，并顺带算瞬时速度（用 displayDone 的增量做指数平滑）。
  TransferTask _applyProgress(
    TransferTask task, {
    required int done,
    required int total,
    required int inFlight,
    required DateTime now,
  }) {
    final next = task.copyWith(done: done, total: total, inFlight: inFlight);
    if (task.status != TransferStatus.running || task.isDirectory) {
      _speedSamples.remove(task.id);
      return next.copyWith(speed: 0);
    }
    final shown = next.displayDone;
    final sample = _speedSamples[task.id];
    var speed = task.speed;
    if (sample == null) {
      _speedSamples[task.id] = (done: shown, at: now);
    } else {
      final dtMs = now.difference(sample.at).inMilliseconds;
      if (dtMs >= 400) {
        final delta = shown - sample.done;
        if (delta >= 0) {
          final instant = delta * 1000 / dtMs;
          speed = task.speed <= 0
              ? instant
              : task.speed * 0.55 + instant * 0.45;
        }
        _speedSamples[task.id] = (done: shown, at: now);
      }
    }
    return next.copyWith(speed: speed);
  }

  void _patch(String id, TransferTask Function(TransferTask) update) {
    // provider 已经销毁（App 退出 / 测试收尾）时，后台任务可能还在回调，
    // 这里直接丢弃，避免 "Ref used after dispose"。
    if (!ref.mounted) {
      return;
    }
    // 状态变更要看得到最新的已完成字节，否则最后一帧进度会被吞掉
    _flushProgress();
    state = [
      for (final task in state)
        if (task.id == id) update(task) else task,
    ];
    _notifyProgressThrottled();
    _schedulePersist();
  }

  /// 冷启动恢复完成前，入队与 _drain 都要等它，避免覆盖磁盘快照。
  Future<void> get queueRestored => _restored;

  /// 状态变更才落盘；250ms 合并一次，进度风暴不会每帧写磁盘。
  void _schedulePersist() {
    if (!ref.mounted || _restoring) {
      return;
    }
    _persistTimer ??= Timer(const Duration(milliseconds: 250), () {
      _persistTimer = null;
      unawaited(flushQueue());
    });
  }

  /// 立刻写盘。App 退到后台、被系统回收前由生命周期钩子调用。
  Future<void> flushQueue() async {
    _persistTimer?.cancel();
    _persistTimer = null;
    if (_restoring) {
      // 后台钩子可能比冷启动恢复更早触发，等恢复完再写，别把空队列盖上去
      await _restored;
    }
    if (!ref.mounted) {
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _queueKey,
        jsonEncode(<String, dynamic>{
          'version': 2,
          'legacyArtifacts': <String, String>{..._legacyArtifacts},
          'tasks': [for (final task in state) task.toJson()],
          // .part 路径不在任务字段里，remove 时要用它清残留
          'artifacts': <String, String>{..._artifacts},
        }),
      );
    } on Object catch (error) {
      appLogger.warn('传输', '队列保存跳过：$error');
    }
  }

  /// running/queued 一律降成 paused：进程被杀时没有 CancelToken、前台服务和
  /// Dio 流在跑，自动续跑只会让用户莫名其妙重下/重传；交给「继续」显式接上
  /// .part.meta 与服务端分片会话。
  Future<void> _restoreQueue() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_queueKey);
      if (raw == null || raw.isEmpty) {
        return;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return;
      }
      final artifacts = decoded['artifacts'];
      if (artifacts is Map) {
        for (final entry in artifacts.entries) {
          if (entry.key is String && entry.value is String) {
            _artifacts[entry.key as String] = entry.value as String;
          }
        }
      }
      final legacy = decoded['version'] == 1 ? artifacts : decoded['legacyArtifacts'];
      if (legacy is Map) {
        for (final entry in legacy.entries) {
          if (entry.key is String && entry.value is String) {
            _legacyArtifacts[entry.key as String] = entry.value as String;
          }
        }
      }
      final list = decoded['tasks'];
      if (list is! List) {
        return;
      }
      final restored = <TransferTask>[];
      for (final item in list) {
        if (item is! Map) {
          continue;
        }
        final task = TransferTask.fromJson(item);
        if (task.id.isEmpty || task.name.isEmpty) {
          continue;
        }
        var next = task.isActive
            ? task.copyWith(status: TransferStatus.paused)
            : task;
        final local = next.localPath;
        if (next.isPaused && _downloadPublished(next) && local != null &&
            await File(local).exists()) {
          next = next.copyWith(status: TransferStatus.completed);
          if (next.offline && ref.mounted) {
            ref.read(offlineProvider.notifier).markReady(next.path, local);
          }
        }
        // 上传源文件常被系统清缓存，直接标失败，别等点了继续才报错
        if (next.isPaused &&
            next.direction == TransferDirection.upload &&
            next.localPath != null &&
            next.localPath!.isNotEmpty &&
            !await File(next.localPath!).exists()) {
          next = next.copyWith(
            status: TransferStatus.failed,
            error: '本地文件已被移除',
          );
        }
        restored.add(next);
      }
      if (!ref.mounted || restored.isEmpty) {
        return;
      }
      // 恢复期间可能已有新入队，按 id 合并，绝不覆盖新任务
      final existing = <String>{for (final task in state) task.id};
      state = [
        ...state,
        for (final task in restored)
          if (!existing.contains(task.id)) task,
      ];
      _notifyProgressThrottled();
    } on Object catch (error) {
      appLogger.warn('传输', '队列恢复跳过：$error');
    } finally {
      _restoring = false;
      _schedulePersist();
    }
  }

  /// 暂停：先落状态再取消 token，runner 抛出的取消异常不会盖掉 paused。
  void pause(String id) {
    final task = _findById(id);
    if (task == null || !task.isActive || _downloadPublished(task)) {
      return;
    }
    _speedSamples.remove(id);
    _patch(
      id,
      (t) => t.copyWith(
        status: TransferStatus.paused,
        clearError: true,
        inFlight: 0,
        speed: 0,
      ),
    );
    _pendingInFlight.remove(id);
    _jobs[id]?.cancel();
    unawaited(_stopForeground());
  }

  /// 继续：回到 queued 交给 _drain 补位；done 不清零，runner 会按
  /// .part.meta / 服务端快照重新确认真实起点。
  void resume(String id) {
    final task = _findById(id);
    if (task == null || !task.isPaused) {
      return;
    }
    _speedSamples.remove(id);
    _patch(
      id,
      (t) => t.copyWith(
        status: TransferStatus.queued,
        clearError: true,
        inFlight: 0,
        speed: 0,
      ),
    );
    unawaited(_drain());
  }

  int pauseAllActive() {
    final ids = state
        .where((task) => task.isActive)
        .map((task) => task.id)
        .toList();
    for (final id in ids) {
      pause(id);
    }
    return ids.length;
  }

  int resumeAllPaused() {
    final ids = state
        .where((task) => task.isPaused)
        .map((task) => task.id)
        .toList();
    for (final id in ids) {
      resume(id);
    }
    return ids.length;
  }

  TransferTask? _findById(String id) {
    for (final task in state) {
      if (task.id == id) {
        return task;
      }
    }
    return null;
  }

  /// 已交给 socket、还没回执的字节只改 inFlight，不碰 done 这个真值。
  void _patchInFlight(String id, int bytes) {
    if (!ref.mounted) {
      return;
    }
    final task = _findById(id);
    if (task == null || task.isPaused || !task.isActive) {
      _pendingInFlight.remove(id);
      return;
    }
    _pendingInFlight[id] = bytes < 0 ? 0 : bytes;
    _progressFlushTimer ??= Timer(
      const Duration(milliseconds: 100),
      _flushProgress,
    );
  }

  String _nextId() => '${DateTime.now().microsecondsSinceEpoch}-${_serial++}';

  /// 下载到应用的下载目录。返回落盘路径。
  ///
  /// [offline] 为 true 时落进私有 offline 目录，并在完成后写进离线清单。
  Future<String?> enqueueDownload(FsFile file, {bool offline = false}) async {
    await queueRestored;
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return null;
    }
    final id = _nextId();
    state = [
      TransferTask(
        id: id,
        name: file.name,
        path: file.path,
        direction: TransferDirection.download,
        total: file.size,
        offline: offline,
      ),
      ...state,
    ];
    _schedulePersist();
    unawaited(_drain());
    return id;
  }

  /// 下载整个目录：客户端递归拉取后本地打包成 zip。
  ///
  /// OpenList 没有「目录直出 zip」的接口（`/ad/` 只解压**已有**压缩包），
  /// 所以这里在手机上边下边写 zip：内存只占当前文件的一块，
  /// 不会因为目录有几个 G 就炸掉。
  Future<String?> enqueueDirectoryDownload(FsFile folder) async {
    await queueRestored;
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return null;
    }
    final id = _nextId();
    state = [
      TransferTask(
        id: id,
        name: '${folder.name.isEmpty ? '根目录' : folder.name}.zip',
        path: folder.path,
        direction: TransferDirection.download,
        isDirectory: true,
      ),
      ...state,
    ];
    _schedulePersist();
    unawaited(_drain());
    return id;
  }

  /// 上传一批本地文件到 [directory]。返回新建任务的 id 列表。
  Future<List<String>> enqueueUploads({
    required List<File> files,
    required String directory,
  }) async {
    await queueRestored;
    final ids = <String>[];
    final additions = <TransferTask>[];
    for (final file in files) {
      final name = p.basename(file.path);
      final size = await file.length();
      final id = _nextId();
      ids.add(id);
      additions.add(
        TransferTask(
          id: id,
          name: name,
          path: p.posix.join(directory, name),
          direction: TransferDirection.upload,
          total: size,
          localPath: file.path,
        ),
      );
    }
    state = [...additions, ...state];
    _schedulePersist();
    unawaited(_drain());
    return ids;
  }

  /// 任务 → 落盘目标基名，用于移除任务时把 .part 一起清掉。
  final _artifacts = <String, String>{};
  final _removedTransfers = <String>{};
  final _legacyArtifacts = <String, String>{};

  bool _downloadPublished(TransferTask task) =>
      task.direction == TransferDirection.download && task.localPath != null;

  void cancel(String id) {
    final task = _findById(id);
    if (task == null || _downloadPublished(task)) {
      return;
    }
    _jobs[id]?.cancel();
    _pendingInFlight.remove(id);
    _speedSamples.remove(id);
    _patch(
      id,
      (task) => task.copyWith(
        status: TransferStatus.canceled,
        inFlight: 0,
        speed: 0,
      ),
    );
  }

  void remove(String id) {
    _jobs[id]?.cancel();
    _pendingProgress.remove(id);
    _pendingInFlight.remove(id);
    _speedSamples.remove(id);
    if (_jobs.containsKey(id)) {
      _removedTransfers.add(id);
    } else {
      unawaited(_clearArtifacts(id));
    }
    state = state.where((task) => task.id != id).toList();
    _schedulePersist();
  }

  Future<void> _clearArtifacts(String id) async {
    final target = _artifacts[id];
    if (target == null && !_legacyArtifacts.containsKey(id)) {
      return;
    }
    if (target != null) {
      try {
        await _stagingDirectory(target, id).delete(recursive: true);
      } on FileSystemException {
        // 临时目录可能还没有创建。
      }
    }
    final legacy = _legacyArtifacts.remove(id);
    if (legacy != null && !_legacyArtifacts.containsValue(legacy)) {
      await _discard(File('$legacy.part'));
      await _discard(File('$legacy.part.meta'));
      final legacyEntry = RegExp(
        '^${RegExp.escape(p.basename(legacy))}\\.part\\.\\d+\\.part\$',
      );
      try {
        await for (final entity in Directory(p.dirname(legacy)).list()) {
          if (entity is File && legacyEntry.hasMatch(p.basename(entity.path))) {
            await _discard(entity);
          }
        }
      } on FileSystemException {
        // 目录不可读时仍已尝试清理主断点。
      }
    }
    _artifacts.remove(id);
    _schedulePersist();
  }

  /// 重命名已完成下载的本地文件。成功 true；同名已存在/无权限/路径缺失 false。
  ///
  /// 只改本地落点与展示名，服务器上的源文件不受影响（下载任务不写回服务器）。
  Future<bool> renameCompletedFile(String id, String newName) async {
    final task = _findById(id);
    final oldPath = task?.localPath;
    if (task == null || oldPath == null || oldPath.isEmpty) {
      return false;
    }
    final cleaned = _sanitizeLocalName(newName);
    if (cleaned.isEmpty) {
      return false;
    }
    final target = p.join(p.dirname(oldPath), cleaned);
    if (target == oldPath) {
      return true;
    }
    if (await File(target).exists()) {
      return false;
    }
    try {
      final renamed = await File(oldPath).rename(target);
      _patch(
        id,
        (t) =>
            t.copyWith(name: p.basename(renamed.path), localPath: renamed.path),
      );
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// 删除已完成下载的本地文件并把任务从队列移除（服务器上的文件不动）。
  Future<bool> deleteCompletedFile(String id) async {
    final task = _findById(id);
    if (task == null) {
      return false;
    }
    final path = task.localPath;
    var ok = true;
    if (path != null && path.isNotEmpty) {
      try {
        final file = File(path);
        if (await file.exists()) {
          await file.delete();
        }
      } on FileSystemException {
        ok = false;
      }
    }
    // 离线固定：文件没了要把清单里的记录一起摘掉，避免离线页点到空路径
    if (task.offline) {
      ref.read(offlineProvider.notifier).unpin(task.path);
    }
    remove(id);
    return ok;
  }

  String _sanitizeLocalName(String name) =>
      name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();

  void clearFinished() {
    final finished = state
        .where((task) => !task.isActive && !task.isPaused)
        .map((task) => task.id)
        .toList();
    state = state.where((task) => task.isActive || task.isPaused).toList();
    for (final id in finished) {
      if (_jobs.containsKey(id)) {
        _removedTransfers.add(id);
      } else {
        unawaited(_clearArtifacts(id));
      }
    }
    _schedulePersist();
  }

  /// 重试所有失败任务。
  ///
  /// 下载会接着 `.part` 续传，上传会接着服务端分片会话续传，
  /// 所以「全部重试」不会白跑一遍已传完的部分。
  int retryAllFailed() {
    final failed = state
        .where((task) => task.status == TransferStatus.failed)
        .toList();
    if (failed.isEmpty) {
      return 0;
    }
    state = [
      for (final task in state)
        if (task.status == TransferStatus.failed)
          task.copyWith(status: TransferStatus.queued, clearError: true)
        else
          task,
    ];
    _schedulePersist();
    unawaited(_drain());
    return failed.length;
  }

  /// 重试单个任务。
  ///
  /// **不清零 `done`**：下载会从 `.part` 续、上传会从服务端分片会话续，
  /// 真正的起点由 runner 算完再 patch 回来。
  /// 这里若先归零，进度条会「80% → 0% → 80%」跳一下，纯属视觉噪音。
  void retry(String id) {
    final task = _findById(id);
    if (task == null || (task.status != TransferStatus.failed &&
        task.status != TransferStatus.canceled)) {
      return;
    }
    _patch(
      id,
      (task) => task.copyWith(status: TransferStatus.queued, clearError: true),
    );
    unawaited(_drain());
  }

  // ---------------------------------------------------------------------------
  // 后台传输 / 通知栏
  // ---------------------------------------------------------------------------

  /// 前台服务是否已经拉起。
  var _foregroundActive = false;

  /// 正在拉起中的 Future。
  ///
  /// `_ensureForeground` 跨了 await，连续两次 enqueue（用户连点两下）
  /// 会同时走到这里，各自调一次 startForegroundService —— 服务被重复拉起，
  /// 通知会被两条不同的 startId 覆盖。这里用 Future 去重：谁先来谁去启动，
  /// 后来的直接等同一个结果。
  Future<void>? _foregroundPending;

  /// 上一次推送通知的时间，用于限流。
  DateTime? _lastNotifyAt;

  Timer? _notifyTimer;

  /// 通知刷新节流：进度可能每秒变几十次，但通知栏不需要那么勤。
  static const _notifyInterval = Duration(milliseconds: 700);

  /// 拉起前台服务，让进程在后台也不会被回收。
  ///
  /// 失败不阻断传输：可能是用户拒绝了通知权限，或者系统在后台
  /// 不允许启动前台服务。这时照常传输，只是没有常驻通知。
  Future<void> _ensureForeground() {
    if (_foregroundActive) {
      return Future<void>.value();
    }
    final pending = _foregroundPending;
    if (pending != null) {
      return pending;
    }
    final future = _startForegroundOnce();
    _foregroundPending = future;
    return future.whenComplete(() => _foregroundPending = null);
  }

  Future<void> _startForegroundOnce() async {
    final ok = await transferNotifications.startForeground();
    _foregroundActive = ok;
    if (!ok) {
      appLogger.warn('传输', '前台服务未能启动，后台传输可能被系统中断');
      return;
    }
    // 首次进入前台时，用户可能还没给通知权限（Android 13+）
    final enabled = await transferNotifications.notificationsEnabled();
    if (!enabled) {
      await transferNotifications.requestNotificationPermission();
    }
  }

  Future<void> _stopForeground({bool force = false}) async {
    // 刚有任务被拉起时不能停：`_drain` 收尾与下一次入队可能交错，
    // 停了会让新任务失去前台保护。退出流程传 force: true 跳过这道检查。
    if (!force &&
        (_activeCount > 0 ||
            (ref.mounted && state.any((task) => task.isActive)))) {
      return;
    }
    _notifyTimer?.cancel();
    _notifyTimer = null;
    if (!_foregroundActive) {
      return;
    }
    _foregroundActive = false;
    await transferNotifications.stopForeground();
  }

  /// 把当前队列状态压成一行通知文案。
  ///
  /// 只显示「正在跑的那个 + 排队数」，比罗列全部任务更好读。
  ({String title, String text, int? progress}) _composeNotification() {
    final running = state.where(
      (task) => task.status == TransferStatus.running,
    );
    final queued = state
        .where((task) => task.status == TransferStatus.queued)
        .length;
    final paused = state.where((task) => task.isPaused).length;

    if (running.isEmpty) {
      return (
        title: paused > 0 ? '传输已暂停' : '准备传输',
        text: paused > 0
            ? '$paused 个任务已暂停'
            : (queued > 0 ? '$queued 个任务排队中' : '正在收尾…'),
        progress: null,
      );
    }

    final current = running.first;
    final isUpload = current.direction == TransferDirection.upload;
    final verb = isUpload ? '上传' : (current.isDirectory ? '打包下载' : '下载');
    final other = running.length - 1;

    final detail = current.total > 0
        ? (current.isDirectory
              ? '${current.done}/${current.total} 个文件'
              : '${formatBytes(current.done)} / ${formatBytes(current.total)}')
        : '';

    final suffix = [
      if (queued > 0) '另有 $queued 个排队',
      if (other > 0) '$other 个同时进行',
      if (paused > 0) '$paused 个已暂停',
    ].join('，');

    return (
      title: '$verb ${current.name}',
      text: [detail, suffix].where((e) => e.isNotEmpty).join(' · '),
      progress: current.displayProgress == null
          ? null
          : (current.displayProgress! * 100).round().clamp(0, 100),
    );
  }

  /// 节流地把进度推给通知栏。
  void _notifyProgressThrottled() {
    if (!_foregroundActive) {
      return;
    }
    final now = DateTime.now();
    final last = _lastNotifyAt;
    if (last == null || now.difference(last) >= _notifyInterval) {
      _lastNotifyAt = now;
      unawaited(_pushNotification());
      return;
    }
    // 距离上次太近：排一次「补发」，保证最后那一帧不会被吞掉
    _notifyTimer?.cancel();
    _notifyTimer = Timer(_notifyInterval, () {
      _lastNotifyAt = DateTime.now();
      unawaited(_pushNotification());
    });
  }

  Future<void> _pushNotification() async {
    if (!_foregroundActive) {
      return;
    }
    final payload = _composeNotification();
    final ok = await transferNotifications.update(
      title: payload.title,
      text: payload.text,
      progress: payload.progress,
    );
    if (ok) {
      return;
    }
    // 原生侧说「服务不在」：进程被系统回收过，Dart 侧的状态已经失真。
    // 重新拉一次前台服务，别让通知悄悄消失。
    _foregroundActive = false;
    await _ensureForeground();
    if (_foregroundActive) {
      await transferNotifications.update(
        title: payload.title,
        text: payload.text,
        progress: payload.progress,
      );
    }
  }

  /// 消费队列：下载并行、上传按偏好并行。
  ///
  /// 这里只负责「补位」——把还能开的任务丢给 [_start]，不等它跑完。
  /// 任务结束后会在 `whenComplete` 里再调一次，把空出来的槽位填上。
  Future<void> _drain() async {
    if (_pumping || !ref.mounted) {
      return;
    }
    _pumping = true;
    // 冷启动恢复还没合并完时别拉起空队列，也别抢在 paused 任务前跑
    await queueRestored;
    if (!ref.mounted) {
      _pumping = false;
      return;
    }
    try {
      // 仅 WiFi：移动网络下不拉前台、不占并发槽，等回到 WiFi 由定时器再拉起。
      if (_hasQueuedTask && !await _networkAllowsTransfer()) {
        _scheduleWifiRecheck();
        return;
      }
      // 队列一开跑就把进程挂到前台：等真正进入后台再拉服务就晚了，
      // Android 12+ 会直接拒绝。
      await _ensureForeground();
      if (!ref.mounted) {
        return;
      }
      while (true) {
        final task = _nextRunnable();
        if (task == null) {
          break;
        }
        _start(task);
      }
    } finally {
      _pumping = false;
    }
    if (_activeCount == 0) {
      // 队列跑空 → 退出前台，通知跟着清掉
      await _stopForeground();
    }
  }

  bool get _hasQueuedTask =>
      state.any((task) => task.status == TransferStatus.queued);

  /// 当前网络是否允许开跑。只有明确在移动网络时才拦；读数失败不阻塞。
  Future<bool> _networkAllowsTransfer() async {
    if (!ref.read(preferencesProvider).wifiOnlyTransfer) {
      return true;
    }
    final status = await NetworkInfo.current();
    if (status.onWifi) {
      return true;
    }
    return !status.onMobile;
  }

  /// 网络被「仅 WiFi」挡住时，每 8 秒探一次；回到 WiFi 自动续跑。
  void _scheduleWifiRecheck() {
    _wifiRecheckTimer?.cancel();
    _wifiRecheckTimer = Timer(const Duration(seconds: 8), () {
      _wifiRecheckTimer = null;
      if (!ref.mounted) {
        return;
      }
      if (ref.read(preferencesProvider).wifiOnlyTransfer && _hasQueuedTask) {
        unawaited(_drain());
      }
    });
  }

  /// 按入队顺序挑一个能立刻开跑的任务。
  ///
  /// 前面卡着上传时，后面的下载可以超车——并行下载不该被串行上传堵住。
  TransferTask? _nextRunnable() {
    // state 是「新的在前」，倒序遍历才是入队顺序
    for (final task in state.reversed) {
      if (task.status != TransferStatus.queued || _jobs.containsKey(task.id)) {
        continue;
      }
      if (task.direction == TransferDirection.download) {
        if (_activeDownloads < _maxDownloads) {
          return task;
        }
      } else if (_activeUploads < _maxUploads) {
        return task;
      }
    }
    return null;
  }

  /// 起跑一个任务，并在结束时回收槽位、补下一个。
  void _start(TransferTask task) {
    final isDownload = task.direction == TransferDirection.download;
    _activeCount++;
    if (isDownload) {
      _activeDownloads++;
    } else {
      _activeUploads++;
    }
    // 先标 running 再起跑：_nextRunnable 靠状态判断，否则同一个任务
    // 会在本轮循环里被再挑一次。
    _patch(task.id, (t) => t.copyWith(status: TransferStatus.running));
    unawaited(
      _execute(task)
          .catchError((Object error, StackTrace stack) {
            // _execute 内部只兜了已知异常，这里接住剩下的，避免
            // 一个任务把整条队列卡死（槽位永远不归还）。
            _failTask(task, '$error', detail: '$stack');
          })
          .whenComplete(() {
            _activeCount--;
            if (isDownload) {
              _activeDownloads--;
            } else {
              _activeUploads--;
            }
            unawaited(_drain());
          }),
    );
  }

  /// 统一失败出口：写状态 + 通知栏提醒 + 日志。
  ///
  /// 分散在各 catch 里写 `_patch(failed)` 容易漏掉通知，
  /// 所以收成一个方法，所有失败路径都走它。
  void _failTask(TransferTask task, String message, {Object? detail}) {
    if (!ref.mounted) {
      return;
    }
    // 用户已取消 / 已移除时，runner 抛出的错误不该覆盖状态或再发失败通知
    for (final current in state) {
      if (current.id != task.id) {
        continue;
      }
      if (current.status == TransferStatus.canceled ||
          current.status == TransferStatus.paused) {
        return;
      }
      break;
    }
    if (state.every((current) => current.id != task.id)) {
      return;
    }
    _speedSamples.remove(task.id);
    _patch(
      task.id,
      (t) => t.copyWith(
        status: TransferStatus.failed,
        error: message,
        inFlight: 0,
        speed: 0,
      ),
    );
    if (task.direction == TransferDirection.download && task.offline) {
      ref.read(offlineProvider.notifier).markFailed(task.path);
    }
    unawaited(
      transferNotifications.notifyFinished(
        name: task.name,
        success: false,
        detail: message,
      ),
    );
    appLogger.error(
      '传输',
      '${task.direction == TransferDirection.upload ? '上传' : '下载'}失败：${task.name}',
      detail: detail == null ? message : '$message\n$detail',
    );
  }

  Future<void> _execute(TransferTask task) async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      _failTask(task, '尚未登录');
      return;
    }

    final cancelToken = CancelToken();
    _jobs[task.id] = cancelToken;
    _speedSamples.remove(task.id);
    _patch(
      task.id,
      (t) => t.copyWith(status: TransferStatus.running, speed: 0),
    );

    try {
      var zeroRatedHost = '';
      if (task.direction == TransferDirection.upload) {
        await _runUpload(client, task, cancelToken);
      } else {
        zeroRatedHost = await _runDownload(client, task, cancelToken);
      }
      // 暂停/取消可能在最后一个 await 之后落下来，别把 finished 盖回去
      final current = ref.mounted ? _findById(task.id) : null;
      if (!ref.mounted || current == null ||
          cancelToken.isCancelled || current.isPaused ||
          current.status == TransferStatus.canceled) {
        return;
      }
      _speedSamples.remove(task.id);
      _patch(
        task.id,
        (t) => t.copyWith(
          status: TransferStatus.completed,
          done: t.total,
          zeroRated: zeroRatedHost.isNotEmpty,
          zeroRatedHost: zeroRatedHost,
          inFlight: 0,
          speed: 0,
        ),
      );
      // 离线固定：把远端路径 ↔ 本地路径写进离线清单。
      if (task.direction == TransferDirection.download && task.offline) {
        final latest = _findById(task.id);
        final local = latest?.localPath ?? '';
        if (local.isNotEmpty) {
          ref.read(offlineProvider.notifier).markReady(task.path, local);
        }
      }
      unawaited(
        transferNotifications.notifyFinished(
          name: task.name,
          success: true,
          detail: task.direction == TransferDirection.upload ? '已上传' : '已保存到本地',
        ),
      );
    } on DioException catch (error) {
      if (CancelToken.isCancel(error) || cancelToken.isCancelled) {
        return;
      }
      final message = AlistClient.describeDioError(error);
      _failTask(task, message);
    } on AlistException catch (error) {
      // 暂停时 token 取消会让 Dio 以 AlistException 形态冒泡，别标失败
      if (cancelToken.isCancelled) {
        return;
      }
      _failTask(task, error.message);
    } on FileSystemException catch (error) {
      if (cancelToken.isCancelled) {
        return;
      }
      _failTask(task, error.message, detail: error.path);
    } on Object catch (error, stack) {
      if (!cancelToken.isCancelled) {
        _failTask(task, '$error', detail: '$stack');
      }
    } finally {
      _jobs.remove(task.id);
      if (_removedTransfers.remove(task.id)) {
        await _clearArtifacts(task.id);
      }
    }
  }

  Future<void> _runUpload(
    AlistClient client,
    TransferTask task,
    CancelToken cancelToken,
  ) async {
    final localPath = task.localPath;
    if (localPath == null) {
      throw AlistException('本地文件不存在');
    }
    final file = File(localPath);
    if (!await file.exists()) {
      throw AlistException('本地文件已被移除');
    }
    final size = await file.length();
    _patch(task.id, (t) => t.copyWith(total: size));

    // 大文件走分片：会话在服务端，断了还能续传；
    // 小文件走单次 PUT，省掉 3 次往返。
    if (size >= _multipartThreshold) {
      await _runMultipartUpload(client, task, file, size, cancelToken);
      return;
    }

    await _putWholeFile(client, task, file, size, cancelToken);
  }

  Future<void> _putWholeFile(
    AlistClient client,
    TransferTask task,
    File file,
    int size,
    CancelToken cancelToken,
  ) async {
    // fsup.go 把 hash 头写进 Object.HashInfo，/api/fs/get 才能回传 hash_info
    // 供下载侧做字节等价校验；Last-Modified 也按服务端要求的毫秒时间戳传。
    final hashes = await AlistClient.hashOfFile(file);
    final lastModifiedMs = (await file.stat()).modified.millisecondsSinceEpoch;
    await client.upload(
      path: task.path,
      file: file,
      size: size,
      hashes: hashes,
      lastModifiedMs: lastModifiedMs,
      cancelToken: cancelToken,
      onProgress: (sent, total) => _patchProgress(
        task.id,
        done: sent,
        total: total > 0 ? total : size,
      ),
    );
  }

  /// 分片上传：init 带内容指纹，让服务端自己判定「同一个文件能不能续」。
  ///
  /// session.go 的 hashesQualifyResume 只认 hash；(path,size) 相同但内容不同的
  /// 文件会被 terminate 掉另起会话，避免把别的文件的分片混进结果。
  Future<void> _runMultipartUpload(
    AlistClient client,
    TransferTask task,
    File file,
    int size,
    CancelToken cancelToken,
  ) async {
    final capabilities = await client.multipartCapabilities();
    if (!capabilities.enabled) {
      // 服务端关掉 multipart 时退回单次 PUT；As-Task 会把落盘变成后台任务，
      // 客户端没有可轮询的 task 上下文，反而会把「已排队」误当成「已完成」。
      await _putWholeFile(client, task, file, size, cancelToken);
      return;
    }
    final hashes = await AlistClient.hashOfFile(file);
    final lastModifiedMs = (await file.stat()).modified.millisecondsSinceEpoch;

    for (var round = 0; round < 2; round++) {
      final init = await client.multipartInit(
        path: task.path,
        size: size,
        chunkSize: capabilities.chunkSizeBytes,
        hashes: hashes,
        lastModifiedMs: lastModifiedMs,
      );
      final session = init.session;
      if (session.id.isEmpty ||
          session.chunkSize <= 0 ||
          session.totalChunks <= 0) {
        throw AlistException('分片会话初始化失败，请确认服务端已启用分片上传');
      }
      if (session.isAborted || session.isFailedPermanent) {
        throw AlistException('分片会话已终止：${session.error}');
      }
      _patch(task.id, (t) => t.copyWith(total: size));
      if (init.resumed || session.receivedBytes > 0) {
        appLogger.info(
          '传输',
          '续传 ${task.name}：已有 ${formatBytes(session.receivedBytes)} / ${formatBytes(size)}',
        );
      }
      final restart = await _pumpMultipartChunks(
        client, task, file, size, cancelToken, session,
      );
      if (restart) {
        appLogger.warn('传输', '服务端要求从第 0 片重传：${task.name}');
        continue;
      }
      final done = await client.multipartComplete(session.id);
      // Complete 会等 pipeline 落盘，只有 state=completed 才是真的成功
      if (!done.isCompleted) {
        throw AlistException(
          '合并分片失败：${done.error.isEmpty ? done.state : done.error}',
        );
      }
      _patchProgress(task.id, done: size, total: size);
      appLogger.info('传输', '分片上传完成 ${task.name}（${formatBytes(size)}）');
      return;
    }
    throw AlistException('分片上传多次需要重传，请稍后重试');
  }

  /// 返回 true 表示服务端进入 failed_retriable，需 re-init 从第 0 片重来。
  Future<bool> _pumpMultipartChunks(
    AlistClient client,
    TransferTask task,
    File file,
    int size,
    CancelToken cancelToken,
    MultipartSession session,
  ) async {
    // 进度只有一个真值来源：服务端快照里已确认收到的字节数。
    // 用列表按分片索引记账，并发下累加 done 会互相覆盖。
    final confirmed = List<int>.filled(session.totalChunks, 0);
    void applySnapshot(MultipartSession snap) {
      for (final range in snap.receivedRanges) {
        for (var i = range.from; i <= range.to && i < confirmed.length; i++) {
          confirmed[i] = session.chunkLen(i);
        }
      }
    }

    // 4 个 worker 各自在途的字节：只喂显示层，done 仍只认服务端回执。
    // 分片确认时 confirmed += length、inFlight -= length，总和连续，
    // 进度条于是不再「每 4MB 跳一格」。
    final inFlight = <int, int>{};
    int inflightBytes() =>
        inFlight.values.fold<int>(0, (sum, value) => sum + value);

    applySnapshot(session);
    void publishProgress() {
      final received = confirmed.fold<int>(0, (sum, value) => sum + value);
      _patchProgress(task.id, done: received.clamp(0, size), total: size);
      _patchInFlight(task.id, inflightBytes());
    }

    publishProgress();

    // 待传分片用一个队列消费：取任务是同步完成的，
    // 4 个 worker 之间不会拿到同一片（Dart 单线程 + 同步取号）。
    final pending = Queue<int>.of(session.missingChunks);
    // 服务端默认 8 槽窗口，4 并发留一半余量
    const concurrency = 4;
    final random = math.Random();
    Object? failure;
    var restart = false;

    Future<void> worker() async {
      while (pending.isNotEmpty) {
        if (cancelToken.isCancelled) {
          throw AlistException('已取消');
        }
        if (failure != null || restart) {
          return;
        }
        final index = pending.removeFirst();
        final start = index * session.chunkSize;
        final length = session.chunkLen(index);
        if (length <= 0) {
          continue;
        }

        var attempts = 0;
        while (true) {
          if (cancelToken.isCancelled) {
            throw AlistException('已取消');
          }
          final result = await client.multipartChunk(
            uploadId: session.id,
            index: index,
            // 每次重试都重新切一段流，Stream 只能消费一次；流里自己
            // 报读出的字节，不依赖 Dio adapter 对 Stream body 的进度回调
            bodyFactory: () => _fileRange(
              file,
              start,
              length,
              bytesPerSecond: _uploadChunkBytesPerSecond(),
              onProgress: (sent) {
                inFlight[index] = sent.clamp(0, length);
                _patchInFlight(task.id, inflightBytes());
              },
            ),
            length: length,
            cancelToken: cancelToken,
          );
          if (result.ok) {
            // 服务端回 SuccessResp 才算对端确认；发送进度不算
            inFlight.remove(index);
            confirmed[index] = length;
            publishProgress();
            break;
          }
          if (cancelToken.isCancelled) {
            throw AlistException('已取消');
          }
          if (result.session.state == 'failed_retriable') {
            restart = true;
            return;
          }
          inFlight.remove(index);
          confirmed[index] = 0;
          if (result.session.id.isNotEmpty) {
            applySnapshot(result.session);
          }
          publishProgress();
          attempts++;
          if (result.isRetriable && attempts <= 8) {
            // 429 窗口满 / 409 同片在途：加抖动，避免多 worker 同步重试
            final jitter = random.nextInt(80);
            await Future<void>.delayed(
              Duration(milliseconds: 120 * attempts + jitter),
            );
            continue;
          }
          failure = AlistException(
            '分片 $index 上传失败（${result.errorCode}）：${result.error}',
          );
          return;
        }
      }
    }

    await Future.wait([for (var i = 0; i < concurrency; i++) worker()]);
    inFlight.clear();
    _patchInFlight(task.id, 0);
    if (failure != null) {
      throw failure!;
    }
    return restart;
  }

  /// 从本地文件切出 [start, start+length) 的一段流。
  ///
  /// 不用 `file.openRead(start, end)` 是因为重试时需要一个**新的** Stream；
  /// 这里每次调用都新建 reader，天然可重入。
  Stream<List<int>> _fileRange(
    File file,
    int start,
    int length, {
    void Function(int sent)? onProgress,
    int bytesPerSecond = 0,
  }) async* {
    final raf = await file.open();
    final clock = Stopwatch()..start();
    try {
      await raf.setPosition(start);
      var remaining = length;
      var sent = 0;
      const bufferSize = 256 * 1024;
      while (remaining > 0) {
        final chunk = await raf.read(
          remaining < bufferSize ? remaining : bufferSize,
        );
        if (chunk.isEmpty) {
          break;
        }
        remaining -= chunk.length;
        sent += chunk.length;
        // 256KB 一报：4MB 分片内部有 16 帧，进度条连续且写盘仍是节流的
        onProgress?.call(sent);
        if (bytesPerSecond > 0) {
          final targetMs = sent * 1000 / bytesPerSecond;
          final ahead = targetMs - clock.elapsedMilliseconds;
          if (ahead > 1) {
            await Future<void>.delayed(Duration(milliseconds: ahead.round()));
          }
        }
        yield chunk;
      }
    } finally {
      await raf.close();
    }
  }

  Future<String> _runDownload(
    AlistClient client,
    TransferTask task,
    CancelToken cancelToken,
  ) async {
    if (task.isDirectory) {
      await _runDirectoryDownload(client, task, cancelToken);
      return '';
    }
    final session = await client.downloadSession(
      path: task.path, cancelToken: cancelToken,
    );
    _checkDownloadActive(cancelToken);
    final existing = _artifacts[task.id];
    final directory = existing != null
        ? p.dirname(existing)
        : task.offline
            ? await _offlineDirectory()
            : await _downloadDirectory();
    _checkDownloadActive(cancelToken);
    final target = await _reserveTarget(task.id, directory, task.name);
    _checkDownloadActive(cancelToken);
    final staging = _stagingDirectory(target, task.id);
    await staging.create(recursive: true);
    final partial = File(p.join(staging.path, 'file.part'));
    final meta = File('${partial.path}.meta');
    await _migrateLegacyPartial(client, task, session, partial, meta);
    _patch(task.id, (t) => t.copyWith(total: session.expectedSize ?? 0));
    final result = await _downloadFile(
      client,
      client.newTransferDio(),
      session,
      task.path,
      partial,
      cancelToken,
      onProgress: (received, total) =>
          _patchProgress(task.id, done: received, total: total),
    );
    final saved = await _publishDownload(task, target, partial, cancelToken);
    _patch(
      task.id,
      (t) => t.copyWith(localPath: saved, done: result.size, total: result.size),
    );
    await _clearArtifacts(task.id);
    appLogger.info('传输', '下载完成 $saved（${formatBytes(result.size)}）');
    try {
      if (result.host.isNotEmpty && await FreeData.isZeroRatedHost(result.host)) {
        return result.host;
      }
    } on Object {
      // 运营商判定失败不影响下载。
    }
    return '';
  }

  void _checkDownloadActive(CancelToken token) {
    if (token.isCancelled) {
      throw AlistException('已取消');
    }
  }

  Future<({int size, String host, bool reusable})> _downloadFile(
    AlistClient client,
    Dio dio,
    DownloadSession session,
    String remotePath,
    File partial,
    CancelToken token, {
    void Function(int received, int total)? onProgress,
    bool allowResume = true,
  }) async {
    _checkDownloadActive(token);
    final metaFile = File('${partial.path}.meta');
    final contentId = jsonEncode([client.baseUrl, remotePath, session.contentId]);
    // ETag 仅在原资源有效。摘要避免把签名直链写进断点文件。
    final resource = sha256.convert(utf8.encode(session.url)).toString();
    final expected = session.expectedSize;
    final hash = session.verifiableHash;
    final meta = allowResume ? await _readResumeMeta(metaFile) : null;
    final length = await partial.exists() ? await partial.length() : null;
    final sameContent = meta?.contentId == contentId;
    final storedTotal = sameContent && meta != null && meta.total >= 0
        ? meta.total
        : null;
    if (sameContent &&
        hash != null &&
        length != null &&
        (expected ?? storedTotal ?? length) == length &&
        await AlistClient.verifyHash(session, partial, cancelToken: token) == null) {
      onProgress?.call(length, length);
      return (size: length, host: '', reusable: true);
    }
    final etag = sameContent && meta != null && meta.resource.startsWith('$resource:')
        ? _strongEtag(meta.etag)
        : '';

    String responseResource(Response<ResponseBody> response) {
      final resolved = sha256.convert(utf8.encode(response.realUri.toString()));
      return '$resource:$resolved';
    }

    final knownTotal = expected ?? storedTotal;
    final validateCached = etag.isNotEmpty &&
        length != null && length == storedTotal && length == knownTotal;
    var offset = sameContent &&
            (hash != null || etag.isNotEmpty) &&
            length != null && length > 0 &&
            (knownTotal == null || length < knownTotal)
        ? length
        : 0;

    var auth = session.authorization(client);
    Future<Response<ResponseBody>> fetch(
      String? authorization,
      int from, {
      bool conditional = false,
    }) {
      _checkDownloadActive(token);
      return dio.get<ResponseBody>(
        session.url,
        cancelToken: token,
        options: Options(
          responseType: ResponseType.stream,
          headers: {
            if (authorization != null && authorization.isNotEmpty)
              'Authorization': authorization,
            'Accept-Encoding': 'identity',
            if (conditional) 'If-None-Match': etag,
            if (from > 0) 'Range': 'bytes=$from-',
            if (from > 0 && etag.isNotEmpty) 'If-Range': etag,
          },
        ),
      );
    }

    var response = await fetch(auth, offset, conditional: validateCached);
    var status = response.statusCode ?? 0;
    var errorSnippet = '';
    if ((status == 400 || status == 401) && auth != null) {
      errorSnippet = await _bodySnippet(response);
      final lower = errorSnippet.toLowerCase();
      if (lower.contains('invalidauthtype') || lower.contains('authorization')) {
        auth = null;
        response = await fetch(auth, offset, conditional: validateCached);
        status = response.statusCode ?? 0;
        errorSnippet = '';
      }
    }

    if (validateCached && status == 304 && length != null) {
      await response.data?.stream.listen(null).cancel();
      if (meta?.resource == responseResource(response) &&
          _strongEtag(response.headers.value('etag') ?? '') == etag &&
          (hash == null ||
              await AlistClient.verifyHash(session, partial, cancelToken: token) == null)) {
        onProgress?.call(length, length);
        return (size: length, host: response.realUri.host, reusable: true);
      }
      response = await fetch(auth, 0);
      status = response.statusCode ?? 0;
    }

    int? total;
    if (offset > 0 && status == 206) {
      if (hash != null || meta?.resource == responseResource(response)) {
        total = _resumeTotal(response, offset, knownTotal, etag);
      }
    }
    if (offset > 0 && (status == 416 || (status == 206 && total == null))) {
      await response.data?.stream.listen(null).cancel();
      offset = 0;
      response = await fetch(auth, 0);
      status = response.statusCode ?? 0;
      errorSnippet = '';
    }
    if (status != 200 && (status != 206 || offset == 0 || total == null)) {
      final snippet = errorSnippet.isNotEmpty
          ? errorSnippet
          : await _bodySnippet(response);
      throw AlistException(
        '下载失败（HTTP $status）${snippet.isEmpty ? '' : '：$snippet'}',
        statusCode: status,
      );
    }
    if (status == 200) {
      offset = 0;
      try {
        total = AlistClient.fullDownloadSize(response, session);
      } on AlistException {
        await response.data?.stream.listen(null).cancel();
        rethrow;
      }
    }
    final encoding = response.headers.value('content-encoding')?.toLowerCase();
    final responseEtag = encoding == null || encoding == 'identity'
        ? _strongEtag(response.headers.value('etag') ?? '')
        : '';
    try {
      _checkDownloadActive(token);
      if (offset == 0) {
        // 先清掉旧内容，避免中途退出时旧文件配上新元数据。
        if (await metaFile.exists()) {
          await metaFile.delete();
        }
        await partial.writeAsBytes(const <int>[]);
      }
      await _writeResumeMeta(
        metaFile,
        contentId: contentId,
        etag: responseEtag,
        resource: responseResource(response),
        total: total ?? -1,
      );
    } on Object {
      await response.data?.stream.listen(null).cancel();
      rethrow;
    }
    onProgress?.call(offset, total ?? 0);
    final received = await _streamToFile(
      response,
      partial,
      append: offset > 0,
      token: token,
      maxBytes: total == null ? null : total - offset,
      bytesPerSecond: _downloadBytesPerSecond(),
      onProgress: (received) => onProgress?.call(offset + received, total ?? 0),
    );
    final realSize = await partial.length();
    if (realSize != offset + received ||
        (total != null && realSize != total) ||
        (realSize == 0 && total == null && hash == null)) {
      throw AlistException('下载到的文件不完整（本地 $realSize 字节）');
    }
    _checkDownloadActive(token);
    final mismatch = await AlistClient.verifyHash(
      session, partial, cancelToken: token,
    );
    if (mismatch != null) {
      await _discard(partial);
      await _discard(metaFile);
      if (offset > 0) {
        // 旧断点与本次内容不一致，从头校验一次。
        return _downloadFile(
          client, dio, session, remotePath, partial, token,
          onProgress: onProgress,
          allowResume: false,
        );
      }
      throw AlistException('下载到的文件校验失败：$mismatch');
    }
    return (
      size: realSize,
      host: response.realUri.host,
      reusable: hash != null || (responseEtag.isNotEmpty && total != null),
    );
  }

  String _strongEtag(String value) {
    final tag = value.trim();
    return RegExp(r'^"[^"]*"$').hasMatch(tag) ? tag : '';
  }

  int? _resumeTotal(
    Response<ResponseBody> response,
    int offset,
    int? expected,
    String etag,
  ) {
    final encoding = response.headers.value('content-encoding')?.toLowerCase();
    if (encoding != null && encoding != 'identity') {
      return null;
    }
    final range = response.headers.value('content-range') ?? '';
    final match = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(range.trim());
    final start = int.tryParse(match?.group(1) ?? '');
    final end = int.tryParse(match?.group(2) ?? '');
    final total = int.tryParse(match?.group(3) ?? '');
    if (start != offset || end == null || total == null ||
        end != total - 1 || end < offset ||
        (expected != null && total != expected)) {
      return null;
    }
    final declared = AlistClient.downloadContentLength(response);
    if (declared != null && declared != total - offset) {
      return null;
    }
    if (etag.isNotEmpty && _strongEtag(response.headers.value('etag') ?? '') != etag) {
      return null;
    }
    return total;
  }

  Future<int> _streamToFile(
    Response<ResponseBody> response,
    File target, {
    required bool append,
    required CancelToken token,
    required int? maxBytes,
    void Function(int received)? onProgress,
    int bytesPerSecond = 0,
  }) async {
    final body = response.data;
    if (body == null) {
      throw AlistException('下载响应为空');
    }
    final sink = target.openWrite(
      mode: append ? FileMode.append : FileMode.write,
    );
    final clock = Stopwatch()..start();
    Timer? throttleTimer;
    Completer<void>? throttleWait;
    if (bytesPerSecond > 0) {
      unawaited(token.whenCancel.then<void>((_) {
        throttleTimer?.cancel();
        throttleWait?.complete();
        throttleWait = null;
      }));
    }
    var received = 0;
    try {
      await sink.addStream(body.stream.asyncMap((chunk) async {
        _checkDownloadActive(token);
        if (maxBytes != null && chunk.length > maxBytes - received) {
          throw AlistException('下载到的文件超过预期大小');
        }
        received += chunk.length;
        if (bytesPerSecond > 0) {
          final ahead = received * 1000 / bytesPerSecond - clock.elapsedMilliseconds;
          if (ahead > 1) {
            final wait = Completer<void>();
            throttleWait = wait;
            throttleTimer = Timer(Duration(milliseconds: ahead.round()), () {
              throttleWait = null;
              wait.complete();
            });
            await wait.future;
            _checkDownloadActive(token);
          }
        }
        onProgress?.call(received);
        return chunk;
      }));
    } finally {
      await sink.close();
    }
    return received;
  }

  Future<String> _bodySnippet(Response<ResponseBody> response) async {
    final body = response.data;
    if (body == null) {
      return '';
    }
    final bytes = <int>[];
    final reader = StreamIterator(body.stream);
    final clock = Stopwatch()..start();
    try {
      while (bytes.length < 300) {
        final remaining = const Duration(seconds: 3) - clock.elapsed;
        if (remaining <= Duration.zero ||
            !await reader.moveNext().timeout(remaining)) {
          break;
        }
        bytes.addAll(reader.current.take(300 - bytes.length));
      }
    } on Object {
      // 连接中断时仍可显示已收到的文本。
    } finally {
      await reader.cancel();
    }
    return utf8.decode(bytes, allowMalformed: true)
        .replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// 读续传元信息。文件损坏时返回 null（当作没有断点）。
  Future<_ResumeMeta?> _readResumeMeta(File file) async {
    try {
      final raw = await file.readAsString();
      final map = jsonDecode(raw);
      if (map is! Map) {
        return null;
      }
      return _ResumeMeta(
        contentId: '${map['contentId'] ?? map['url'] ?? ''}',
        etag: '${map['etag'] ?? ''}',
        resource: '${map['resource'] ?? ''}',
        total: (map['total'] as num?)?.toInt() ?? -1,
      );
    } on Object {
      return null;
    }
  }

  /// 写续传元信息，供下次重试判断能不能接上。
  Future<void> _writeResumeMeta(
    File file, {
    required String contentId,
    required String etag,
    required String resource,
    required int total,
  }) async {
    final pending = File('${file.path}.tmp');
    try {
      await pending.writeAsString(jsonEncode({
        'contentId': contentId,
        'etag': etag,
        'resource': resource,
        'total': total,
      }));
      await pending.rename(file.path);
    } on FileSystemException {
      await _discard(pending);
    }
  }

  Future<void> _runDirectoryDownload(
    AlistClient client,
    TransferTask task,
    CancelToken cancelToken,
  ) async {
    final existing = _artifacts[task.id];
    final directory = existing == null
        ? await _downloadDirectory()
        : p.dirname(existing);
    _checkDownloadActive(cancelToken);
    final target = await _reserveTarget(task.id, directory, task.name);
    _checkDownloadActive(cancelToken);
    final staging = _stagingDirectory(target, task.id);
    await staging.create(recursive: true);
    final partial = File(p.join(staging.path, 'archive.part'));

    final entries = <({String remotePath, String archivePath})>[];
    await _collectFiles(
      client,
      remote: task.path,
      prefix: '',
      out: entries,
      cancelToken: cancelToken,
      depth: 0,
    );
    _checkDownloadActive(cancelToken);
    if (entries.isEmpty) {
      throw AlistException('目录是空的，没有可打包的内容');
    }
    _patch(task.id, (t) => t.copyWith(total: entries.length, done: 0));

    final entryFiles = [
      for (final entry in entries)
        '${sha256.convert(utf8.encode(entry.remotePath))}.part',
    ];
    final retainedNames = {
      for (final name in entryFiles) ...[name, '$name.meta'],
    };
    await for (final entity in staging.list(followLinks: false)) {
      _checkDownloadActive(cancelToken);
      if (entity is File && !retainedNames.contains(p.basename(entity.path))) {
        await _discard(entity);
      }
    }

    // 保留可校验条目，限制重建 ZIP 时额外占用的空间。
    const cacheLimit = 256 * 1024 * 1024;
    var cachedBytes = 0;
    final encoder = ZipFileEncoder();
    encoder.create(partial.path);
    final dio = client.newTransferDio();
    var packed = false;
    try {
      for (var i = 0; i < entries.length; i++) {
        _checkDownloadActive(cancelToken);
        final entry = entries[i];
        final temp = File(p.join(staging.path, entryFiles[i]));
        final session = await client.downloadSession(
          path: entry.remotePath, cancelToken: cancelToken,
        );
        final result = await _downloadFile(
          client, dio, session, entry.remotePath, temp, cancelToken,
        );
        _checkDownloadActive(cancelToken);
        await encoder.addFile(temp, entry.archivePath, ZipFileEncoder.STORE);
        if (result.reusable && result.size <= cacheLimit - cachedBytes) {
          cachedBytes += result.size;
        } else {
          await _discard(temp);
          await _discard(File('${temp.path}.meta'));
        }
        _patchProgress(task.id, done: i + 1, total: entries.length);
      }
      packed = true;
    } finally {
      try {
        await encoder.close();
      } on Object {
        await _discard(partial);
        if (packed) {
          rethrow;
        }
      }
      if (!packed) {
        await _discard(partial);
      }
    }

    final size = await partial.length();
    final saved = await _publishDownload(task, target, partial, cancelToken);
    _patch(task.id, (t) => t.copyWith(localPath: saved, done: entries.length));
    await _clearArtifacts(task.id);
    appLogger.info(
      '传输',
      '目录打包完成 $saved（${entries.length} 个文件，${formatBytes(size)}）',
    );
  }

  /// 递归收集 [remote] 下的所有文件，[prefix] 是它们在压缩包里的相对路径。
  Future<void> _collectFiles(
    AlistClient client, {
    required String remote,
    required String prefix,
    required List<({String remotePath, String archivePath})> out,
    required CancelToken cancelToken,
    required int depth,
  }) async {
    // 防御：某些驱动会给出循环引用
    if (depth > 32) {
      throw AlistException('目录层级过深：$remote');
    }
    // per_page=0 会被服务端 PageReq.Validate 规范化成 MaxInt，一次返回全量；
    // 分页能把单个巨型目录的响应体积压住。
    const pageSize = 200;
    final seen = <String>{};
    for (var page = 1;; page++) {
      _checkDownloadActive(cancelToken);
      final listing = await client.list(
        path: remote,
        page: page,
        perPage: pageSize,
        cancelToken: cancelToken,
      );
      for (final file in listing.content) {
        _checkDownloadActive(cancelToken);
        if (file.name == '.' || file.name == '..') {
          continue;
        }
        if (file.name.isEmpty || RegExp(r'[/\\:\x00-\x1f]').hasMatch(file.name)) {
          throw AlistException('目录包含无法安全打包的条目：${file.name}');
        }
        if (!seen.add(file.name)) {
          throw AlistException('目录列表在下载时发生变化：$remote');
        }
        final archivePath =
            prefix.isEmpty ? file.name : '$prefix/${file.name}';
        if (file.isDir) {
          await _collectFiles(
            client,
            remote: file.path,
            prefix: archivePath,
            out: out,
            cancelToken: cancelToken,
            depth: depth + 1,
          );
        } else {
          out.add((remotePath: file.path, archivePath: archivePath));
        }
      }
      if (listing.content.length < pageSize) {
        if ((page - 1) * pageSize + listing.content.length < listing.total) {
          throw AlistException('目录列表不完整：$remote');
        }
        return;
      }
      if (listing.total > 0 && page * pageSize >= listing.total) {
        return;
      }
      if (page >= 1000) {
        throw AlistException('目录条目超过打包上限：$remote');
      }
    }
  }

  /// 删掉临时文件，失败忽略。
  Future<void> _discard(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on Object {
      // 忽略
    }
  }

  Directory _stagingDirectory(String target, String id) {
    final key = sha256.convert(utf8.encode(id));
    return Directory(p.join(p.dirname(target), '.openlist-transfer-$key'));
  }

  Future<String> _reserveTarget(String id, String directory, String name) async {
    final previous = _artifacts[id];
    final base = _sanitizeLocalName(name).replaceFirst(RegExp(r'^\.+'), '').trim();
    final safeName = base.isEmpty ? 'unnamed' : base;
    final ext = p.extension(safeName);
    final stem = safeName.substring(0, safeName.length - ext.length);
    for (var i = previous == null ? 1 : 0;; i++) {
      final candidate = i == 0
          ? previous!
          : p.join(directory, i == 1 ? safeName : '$stem ($i)$ext');
      if (await FileSystemEntity.type(candidate, followLinks: false) !=
          FileSystemEntityType.notFound) {
        continue;
      }
      if (_artifacts.entries.any((entry) =>
          entry.key != id && entry.value == candidate)) {
        continue;
      }
      _artifacts[id] = candidate;
      if (candidate != previous) {
        await flushQueue();
      }
      return candidate;
    }
  }

  Future<String> _publishDownload(
    TransferTask task,
    String target,
    File partial,
    CancelToken cancelToken,
  ) async {
    while (true) {
      _checkDownloadActive(cancelToken);
      if (FileSystemEntity.typeSync(target, followLinks: false) ==
          FileSystemEntityType.notFound) {
        // 保持取消检查与提交连续，避免暂停后仍把半成品发布。
        partial.renameSync(target);
        return target;
      }
      target = await _reserveTarget(task.id, p.dirname(target), task.name);
    }
  }

  Future<void> _migrateLegacyPartial(
    AlistClient client,
    TransferTask task,
    DownloadSession session,
    File partial,
    File meta,
  ) async {
    final oldTarget = _legacyArtifacts[task.id];
    if (oldTarget == null ||
        session.verifiableHash == null ||
        _legacyArtifacts.entries.any((entry) =>
            entry.key != task.id && entry.value == oldTarget) ||
        await partial.exists()) {
      return;
    }
    final oldPartial = File('$oldTarget.part');
    final oldMeta = await _readResumeMeta(File('$oldTarget.part.meta'));
    if (oldMeta?.contentId != '${task.path}|${session.contentId}' ||
        !await oldPartial.exists()) {
      return;
    }
    await oldPartial.rename(partial.path);
    await _writeResumeMeta(
      meta,
      contentId: jsonEncode([client.baseUrl, task.path, session.contentId]),
      etag: '',
      resource: '',
      total: session.expectedSize ?? -1,
    );
  }

  /// 解析本次下载的落点：自定义目录 → 系统默认 Download/OpenList。
  ///
  /// `DownloadLocation.prepare` 内部负责「不可写就申请权限（Android 11+
  /// 是『所有文件访问』）」，成功返回可写路径；彻底不可写才回退到应用目录，
  /// 保证「权限被拒时下载不至于直接失败」。
  Future<String> _downloadDirectory() async {
    final prefs = ref.read(preferencesProvider);
    final custom = prefs.downloadDirectory.trim();
    final desired = custom.isNotEmpty
        ? custom
        : await DownloadLocation.defaultDirectory();
    final prepared = await DownloadLocation.prepare(desired);
    if (prepared != null) {
      return prepared;
    }
    appLogger.warn('传输', '下载目录不可写，回退应用目录：$desired');
    try {
      final dir = await getExternalStorageDirectory();
      if (dir != null) {
        final fallback = p.join(dir.path, 'OpenList');
        await Directory(fallback).create(recursive: true);
        return fallback;
      }
    } on Object {
      // 继续兜底
    }
    try {
      final docs = await getApplicationDocumentsDirectory();
      final fallback = p.join(docs.path, 'OpenList');
      await Directory(fallback).create(recursive: true);
      return fallback;
    } on Object {
      // 最后兜底：系统临时目录，保证任务不会因为「没有可用目录」直接失败
      final fallback = p.join(Directory.systemTemp.path, 'OpenList');
      await Directory(fallback).create(recursive: true);
      return fallback;
    }
  }

  /// 离线固定的私有目录：应用支持目录下的 offline/，重装才失效、系统清缓存不动它。
  Future<String> _offlineDirectory() async {
    final base = await getApplicationSupportDirectory();
    final dir = p.join(base.path, 'offline');
    await Directory(dir).create(recursive: true);
    return dir;
  }

  /// 下载限速（字节/秒），0 = 不限。
  int _downloadBytesPerSecond() {
    final kbps = ref.read(preferencesProvider).downloadLimitKBps;
    return kbps <= 0 ? 0 : kbps * 1024;
  }

  /// 上传限速按分片 worker 数（4 路）均分，近似成整条上传的总速率。
  int _uploadChunkBytesPerSecond() {
    final total = ref.read(preferencesProvider).uploadLimitKBps;
    if (total <= 0) {
      return 0;
    }
    final per = (total * 1024) ~/ 4;
    return per < 1 ? 1 : per;
  }

}

/// 断点续传的元信息：判断「能不能接上」的依据。
class _ResumeMeta {
  const _ResumeMeta({
    required this.contentId,
    required this.etag,
    required this.resource,
    required this.total,
  });

  /// 内容身份（size + 服务端 hash），不是每次都会变的签名直链。
  final String contentId;

  /// 服务端 ETag，配合 If-Range 用。
  final String etag;

  final String resource;

  /// 文件总大小；-1 表示未知。
  final int total;
}

final transferProvider = NotifierProvider<TransferNotifier, List<TransferTask>>(
  TransferNotifier.new,
);

/// 正在进行的任务数，用于导航栏角标。
final activeTransferCountProvider = Provider<int>(
  (ref) => ref.watch(transferProvider).where((task) => task.isActive).length,
);
