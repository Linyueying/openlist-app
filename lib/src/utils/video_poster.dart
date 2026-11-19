import 'package:flutter/services.dart';

/// 视频封面（缩略图）通道。
///
/// 走系统 `MediaMetadataRetriever`（Android 上相册/播放器生成缩略图的同一套
/// 原生 API），在代表性时间点抽一帧、缩到合理宽度后落到本地缓存。
///
/// 与 `android/.../ThumbnailChannel.kt` 的通道名保持一致。
///
/// 非 Android 平台 / 测试环境没有原生实现，`MissingPluginException` 会退化成
/// `null`，由调用方回退到服务端 `thumb` 或占位图。
class VideoPoster {
  VideoPoster._();

  static const MethodChannel _channel = MethodChannel(
    'app.openlist.client/thumbnail',
  );

  /// 取 [url] 的封面帧，返回本地缓存图片路径；失败返回 null。
  ///
  /// [cacheKey] 用稳定的文件路径，保证同一视频只生成一次；
  /// [maxWidth] 限制解码后位图宽度，避免大视频撑爆内存。
  static Future<String?> framePath({
    required String url,
    required String cacheKey,
    int maxWidth = 720,
  }) async {
    if (url.isEmpty) {
      return null;
    }
    try {
      final path = await _channel.invokeMethod<String>('videoFrame', {
        'url': url,
        'cacheKey': cacheKey,
        'maxWidth': maxWidth,
      });
      if (path == null || path.isEmpty) {
        return null;
      }
      return path;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on Object {
      return null;
    }
  }
}
