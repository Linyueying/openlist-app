import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// 缩略图专用磁盘缓存。
///
/// 为什么需要单独配置：cached_network_image 底层用的 DefaultCacheManager
/// 默认只保留 **200** 个缓存对象（maxNrOfCacheObjects 默认值）。一个 2000 张图
/// 的目录滚动一遍，早先下载好的缩略图就会被陆续淘汰；再进目录或往回滚时，这些图
/// 只能重新走一遍网络——这正是「网页端有 HTTP 磁盘缓存所以不慢、App 每次重来」的
/// 根因。
///
/// 这里沿用默认缓存目录名 [cacheKey]（storage_cache_page 就是按 libCachedImageData
/// 这个目录统计和清理「图片缓存」的），只把对象上限放大到 4000、过期设为 30 天，
/// 让大目录二次进入基本零网络，同时清理按钮仍然能把这批缓存一并扫掉。
class ThumbnailCacheManager {
  ThumbnailCacheManager._();

  /// 必须与 storage_cache_page 统计/清理的目录名保持一致。
  static const String cacheKey = 'libCachedImageData';

  static final CacheManager instance = CacheManager(
    Config(
      cacheKey,
      stalePeriod: const Duration(days: 30),
      // 2000 张图的目录，4000 条足够覆盖并留出其它目录的余量。
      maxNrOfCacheObjects: 4000,
    ),
  );
}
