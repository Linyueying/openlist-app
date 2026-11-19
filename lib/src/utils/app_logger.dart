import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

/// 日志级别。数值越大越严重，用于按级别过滤。
enum LogLevel {
  debug(0, '调试', 'DEBUG'),
  info(1, '信息', 'INFO'),
  warn(2, '警告', 'WARN'),
  error(3, '错误', 'ERROR');

  const LogLevel(this.severity, this.label, this.tag);

  final int severity;
  final String label;
  final String tag;

  static LogLevel fromName(String? name) {
    for (final level in LogLevel.values) {
      if (level.name == name) {
        return level;
      }
    }
    return LogLevel.info;
  }
}

/// 一条日志记录。
@immutable
class LogEntry {
  const LogEntry({
    required this.time,
    required this.level,
    required this.tag,
    required this.message,
    this.detail,
  });

  final DateTime time;
  final LogLevel level;

  /// 分类标签，如 `HTTP`、`登录`、`目录`。
  final String tag;
  final String message;

  /// 附加内容（响应体、堆栈等），可空。
  final String? detail;

  String get timeLabel {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  String get dateLabel =>
      '${time.year}-${time.month.toString().padLeft(2, '0')}-'
      '${time.day.toString().padLeft(2, '0')}';

  /// 复制/导出用的单行纯文本。
  String toLine() {
    final buffer = StringBuffer()
      ..write('$dateLabel $timeLabel [${level.tag}] [$tag] $message');
    if (detail != null && detail!.isNotEmpty) {
      buffer.write('\n    ${detail!.replaceAll('\n', '\n    ')}');
    }
    return buffer.toString();
  }

  Map<String, Object?> toJson() => {
    't': time.toIso8601String(),
    'l': level.name,
    'g': tag,
    'm': message,
    if (detail != null) 'd': detail,
  };

  factory LogEntry.fromJson(Map<String, dynamic> json) => LogEntry(
    time: DateTime.tryParse(json['t'] as String? ?? '') ?? DateTime.now(),
    level: LogLevel.fromName(json['l'] as String?),
    tag: json['g'] as String? ?? '',
    message: json['m'] as String? ?? '',
    detail: json['d'] as String?,
  );
}

/// 全局日志收集器。
///
/// 设计取舍：
/// - 只在内存保留最近 [capacity] 条，避免长期运行吃内存；
/// - 同时落盘到应用私有目录，便于导出后分析；
/// - 通过 [ChangeNotifier] 通知界面，不依赖 Riverpod 的重建粒度。
class AppLogger extends ChangeNotifier {
  AppLogger({this.capacity = 600});

  final int capacity;

  final _entries = Queue<LogEntry>();
  var _fileSink = '';
  // 默认关闭：日志只在排障时需要，普通使用不该持续写盘。
  // 启动时由 `main()` 按用户偏好恢复。
  var _enabled = false;
  Timer? _flushTimer;
  var _dirty = false;

  /// 日志总开关。关闭后 [log] 直接返回，不做任何记录。
  bool get enabled => _enabled;

  set enabled(bool value) {
    if (_enabled == value) {
      return;
    }
    _enabled = value;
    notifyListeners();
  }

  /// 按时间正序的当前日志。
  List<LogEntry> get entries => List.unmodifiable(_entries);

  /// 新→旧。
  List<LogEntry> get reversed => _entries.toList().reversed.toList();

  void _append(LogEntry entry) {
    _entries.addLast(entry);
    while (_entries.length > capacity) {
      _entries.removeFirst();
    }
    _dirty = true;
    _scheduleFlush();
    notifyListeners();
  }

  void _scheduleFlush() {
    _flushTimer ??= Timer(const Duration(seconds: 2), () {
      _flushTimer = null;
      unawaited(_flush());
    });
  }

  Future<void> _flush() async {
    if (!_dirty || _fileSink.isEmpty) {
      return;
    }
    _dirty = false;
    try {
      // 保留最近 500 行，避免文件无限增长
      final recent = _entries.skip(
        _entries.length > 500 ? _entries.length - 500 : 0,
      );
      await File(_fileSink).writeAsString(
        '${recent.map((e) => e.toLine()).join('\n')}\n',
        flush: false,
      );
    } on Object {
      // 落盘失败不影响主流程，内存里仍有完整记录
    }
  }

  /// 绑定落盘路径（应用启动时调用一次）。
  Future<void> attach() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      _fileSink = '${dir.path}/openlist.log';
    } on Object {
      // 拿不到目录时只保留内存日志
      _fileSink = '';
    }
  }

  /// 日志文件路径，供导出用；未就绪时返回 null。
  String? get filePath => _fileSink.isEmpty ? null : _fileSink;

  // --- 写入 ---------------------------------------------------------------

  void log(LogLevel level, String tag, String message, {String? detail}) {
    if (!_enabled) {
      return;
    }
    _append(
      LogEntry(
        time: DateTime.now(),
        level: level,
        tag: tag,
        message: message,
        detail: detail,
      ),
    );
  }

  void debug(String tag, String message, {String? detail}) =>
      log(LogLevel.debug, tag, message, detail: detail);

  void info(String tag, String message, {String? detail}) =>
      log(LogLevel.info, tag, message, detail: detail);

  void warn(String tag, String message, {String? detail}) =>
      log(LogLevel.warn, tag, message, detail: detail);

  void error(String tag, String message, {String? detail}) =>
      log(LogLevel.error, tag, message, detail: detail);

  // --- 维护 ---------------------------------------------------------------

  void clear() {
    _entries.clear();
    _dirty = true;
    _scheduleFlush();
    notifyListeners();
  }

  /// 导出为纯文本，便于分享或粘贴。
  String exportText({LogLevel minLevel = LogLevel.debug}) => entries
      .where((e) => e.level.severity >= minLevel.severity)
      .map((e) => e.toLine())
      .join('\n');

  String exportJson() =>
      jsonEncode([for (final entry in entries) entry.toJson()]);

  @override
  void dispose() {
    _flushTimer?.cancel();
    super.dispose();
  }
}

/// 全局单例。
///
/// 网络层与 provider 都可能在不持有 WidgetRef 的地方记录日志，
/// 因此这里用进程级单例，而不是每个 scope 各建一个。
final appLogger = AppLogger();

/// 供依赖注入使用的 provider；始终返回同一个 [appLogger]。
final appLoggerProvider = Provider<AppLogger>((ref) => appLogger);
