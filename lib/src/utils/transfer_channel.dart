import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../utils/app_logger.dart';

/// Dart ↔ 原生 的传输通知桥。
///
/// 原生侧只有 Android 有实现（`TransferService` + `TransferChannel`），
/// 其它平台一律降级成「什么都不做」：调用全部返回成功，
/// 这样上层不用到处写 `if (Platform.isAndroid)`。
///
/// 通道名必须与 `TransferChannel.kt` 里的 `CHANNEL` 一致。
class TransferNotificationBridge {
  TransferNotificationBridge._();

  static final TransferNotificationBridge instance =
      TransferNotificationBridge._();

  static const _channel = MethodChannel('app.openlist.client/transfers');

  /// 原生侧只在 Android 上注册了这个 handler。
  static bool get _supported => Platform.isAndroid;

  /// 用户从通知栏点「全部取消」时触发。
  ///
  /// 通知栏那一侧拿不到 Dart 的对象，只能广播一个事件回来，
  /// 由持有传输队列的一方决定要不要真的取消。
  final _cancelAllController = StreamController<void>.broadcast();

  Stream<void> get onCancelAll => _cancelAllController.stream;

  var _handlerInstalled = false;

  /// 装好反向调用处理器。重复调用是安全的。
  void _ensureHandler() {
    if (_handlerInstalled || !_supported) {
      return;
    }
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'cancelAll') {
        _cancelAllController.add(null);
      }
      return null;
    });
    _handlerInstalled = true;
  }

  Future<T?> _invoke<T>(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    if (!_supported) {
      return null;
    }
    _ensureHandler();
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (error) {
      // 原生层失败不该影响传输本身，只记日志
      appLogger.warn('通知', '$method 失败：${error.message ?? error.code}');
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// 把 App 拉到前台服务状态。
  ///
  /// 必须在 App 处于前台时调用，否则 Android 12+ 会抛
  /// `ForegroundServiceStartNotAllowedException`（原生侧已吞掉，返回 false）。
  Future<bool> startForeground() async {
    final ok = await _invoke<bool>('startFront');
    return ok ?? false;
  }

  /// 刷新通知内容；[progress] 传 null 表示不确定进度（转圈）。
  Future<bool> update({
    required String title,
    required String text,
    int? progress,
  }) async {
    final ok = await _invoke<bool>('update', {
      'title': title,
      'text': text,
      'progress': progress ?? -1,
    });
    return ok ?? false;
  }

  /// 结束前台服务并清掉常驻通知。
  Future<void> stopForeground() async {
    await _invoke<void>('stop');
  }

  /// 推一条「传输完成 / 失败」通知（不依赖前台服务是否还活着）。
  Future<void> notifyFinished({
    required String name,
    required bool success,
    String detail = '',
  }) async {
    await _invoke<void>('finished', {
      'name': name,
      'success': success,
      'detail': detail,
    });
  }

  /// 系统是否允许本应用发通知。用户关掉后，前台服务仍然有效，
  /// 只是看不到进度条 —— 所以这里只用于给出提示，不阻断传输。
  Future<bool> notificationsEnabled() async {
    final enabled = await _invoke<bool>('notificationsEnabled');
    return enabled ?? false;
  }

  /// 申请 POST_NOTIFICATIONS（Android 13+）。返回是否已经拥有权限。
  Future<bool> requestNotificationPermission() async {
    final granted = await _invoke<bool>('requestNotificationPermission');
    return granted ?? false;
  }

  void dispose() {
    _cancelAllController.close();
  }
}

/// 全局单例，供传输队列使用。
final transferNotifications = TransferNotificationBridge.instance;
