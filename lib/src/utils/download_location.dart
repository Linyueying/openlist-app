import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

/// 下载落点与存储权限的统一入口。
///
/// 为什么要把「目录 + 权限」收成一层：
/// - 默认落点从「应用专属目录」改成 **系统公共 Download/OpenList**，
///   用户能在文件管理器/相册里直接看到下载的内容，而不是埋在
///   `Android/data/<pkg>/...` 里重装即失效；
/// - Android 11+ 写公共目录需要「所有文件访问」权限（10 及以下用普通存储权限），
///   这套差异集中在这里，传输层只认「给我一个可写目录」。
///
/// 边界：只负责「准备目录 + 申请权限」，不决定业务语义；真正落盘仍在传输队列。
class DownloadLocation {
  DownloadLocation._();

  /// 系统 Download 下的默认子目录，避免和用户其它下载混在一起。
  static const String subDir = 'OpenList';

  static bool _storageGranted = false;
  static Future<bool>? _permissionInflight;
  static String? _cachedDefault;

  /// 默认下载目录：系统公共 `Download/OpenList`。
  static Future<String> defaultDirectory() async {
    final cached = _cachedDefault;
    if (cached != null) {
      return cached;
    }
    final root = await _publicStorageRoot();
    final resolved = p.join(root, 'Download', subDir);
    _cachedDefault = resolved;
    return resolved;
  }

  /// 从应用专属外部目录反推公共存储根：`/storage/emulated/0/Android/data/<pkg>/files`
  /// → `/storage/emulated/0`。取不到时退回最常见的 `/storage/emulated/0`。
  static Future<String> _publicStorageRoot() async {
    try {
      final ext = await getExternalStorageDirectory();
      if (ext != null) {
        const marker = '/Android/';
        final idx = ext.path.indexOf(marker);
        if (idx > 0) {
          return ext.path.substring(0, idx);
        }
      }
    } on Object {
      // 取不到就退回常见路径
    }
    return '/storage/emulated/0';
  }

  /// 申请存储权限（Android 11+ 用「所有文件访问」，10 及以下用普通存储权限）。
  /// 非 Android 直接视为已授权。
  static Future<bool> ensurePermission() async {
    if (!Platform.isAndroid) {
      return true;
    }
    if (_storageGranted) {
      return true;
    }
    final existing = _permissionInflight;
    if (existing != null) {
      return existing;
    }
    final future = _requestPermission();
    _permissionInflight = future;
    try {
      final granted = await future;
      _storageGranted = granted;
      return granted;
    } finally {
      _permissionInflight = null;
    }
  }

  static Future<bool> _requestPermission() async {
    try {
      final sdk = (await DeviceInfoPlugin().androidInfo).version.sdkInt;
      if (sdk >= 30) {
        var status = await Permission.manageExternalStorage.status;
        if (!status.isGranted) {
          status = await Permission.manageExternalStorage.request();
        }
        return status.isGranted;
      }
      var status = await Permission.storage.status;
      if (!status.isGranted) {
        status = await Permission.storage.request();
      }
      return status.isGranted;
    } on Object {
      return false;
    }
  }

  /// 准备（创建 + 试写）目标目录；不可写时先申请权限再试一次。
  /// 返回真正可写的目录路径；彻底不可写返回 null。
  static Future<String?> prepare(String path) async {
    final target = path.trim();
    if (target.isEmpty) {
      return null;
    }
    if (await _tryPrepare(target)) {
      return target;
    }
    final granted = await ensurePermission();
    if (!granted) {
      return null;
    }
    return (await _tryPrepare(target)) ? target : null;
  }

  static int _probeSeq = 0;

  static Future<bool> _tryPrepare(String path) async {
    try {
      final dir = Directory(path);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      // 真正试写一次，确认权限足够（部分机型目录存在但不可写）。
      // 探测文件名带序号：多个下载并发 prepare 时不会互相踩同一个临时文件。
      final probe = File(p.join(path, '.openlist_write_probe_${_probeSeq++}'));
      await probe.writeAsString('ok');
      await probe.delete();
      return true;
    } on Object {
      return false;
    }
  }
}
