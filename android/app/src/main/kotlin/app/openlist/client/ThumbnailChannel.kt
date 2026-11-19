package app.openlist.client

import android.content.Context
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * 视频封面缩略图。
 *
 * 详情页不再拿列表里的低清 `thumb`，也不再起一个播放器去渲染首帧——那是
 * 「用播放器做封面的土办法」。这里走系统自带的 `MediaMetadataRetriever`
 * （Android 上就是相册/播放器生成缩略图的同一套 API），在**代表性时间点**
 * 抽一帧（默认视频 10% 处，避开开头的黑场/台标），缩到合理宽度后落缓存，
 * 只生成一次。Dart 侧拿到的是本地图片路径，用 `Image.file` 显示即可。
 *
 * 通道名与 Dart 侧 `video_poster.dart` 保持一致：`app.openlist.client/thumbnail`。
 */
object ThumbnailChannel {
  private const val CHANNEL = "app.openlist.client/thumbnail"
  private val executor = Executors.newFixedThreadPool(2)
  private val mainHandler = Handler(Looper.getMainLooper())
  private var channel: MethodChannel? = null

  fun attach(context: Context, messenger: BinaryMessenger) {
    if (channel != null) return
    val app = context.applicationContext
    channel = MethodChannel(messenger, CHANNEL).apply {
      setMethodCallHandler { call, result -> handle(app, call, result) }
    }
  }

  private fun handle(context: Context, call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      "videoFrame" -> videoFrame(context, call, result)
      else -> result.notImplemented()
    }
  }

  private fun videoFrame(context: Context, call: MethodCall, result: MethodChannel.Result) {
    val rawUrl = call.argument<String>("url")
    val maxWidth = call.argument<Int>("maxWidth") ?: 720
    if (rawUrl.isNullOrBlank()) {
      result.success(null)
      return
    }
    val url: String = rawUrl ?: ""
    val cacheKey: String =
      call.argument<String>("cacheKey")?.takeIf { it.isNotEmpty() } ?: url
    executor.execute {
      var retriever: MediaMetadataRetriever? = null
      try {
        val dir = File(context.cacheDir, "video_posters").apply { mkdirs() }
        val file = File(dir, md5(cacheKey) + ".jpg")
        if (file.exists() && file.length() > 0) {
          val cached = file.absolutePath
          mainHandler.post { result.success(cached) }
          return@execute
        }
        retriever = MediaMetadataRetriever()
        // setDataSource 支持 http(s)；token 已在 playbackUrl 里拼进查询串，无需额外头
        retriever.setDataSource(url, HashMap<String, String>())
        val durationMs = retriever
          .extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
          ?.toLongOrNull() ?: 0L
        // 取 10% 处（夹在 1s~10s），避开片头黑场；取不到时长就退回第一帧
        val atUs = if (durationMs > 0) {
          val targetMs = (durationMs / 10).coerceIn(1000L, 10000L).coerceAtMost(durationMs)
          targetMs * 1000L
        } else {
          0L
        }
        var bitmap = retriever.getFrameAtTime(atUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
          ?: retriever.getFrameAtTime()
        if (bitmap == null) {
          mainHandler.post { result.success(null) }
          return@execute
        }
        val width = bitmap.width
        val height = bitmap.height
        if (width > maxWidth && width > 0) {
          val scale = maxWidth.toFloat() / width
          val scaled = Bitmap.createScaledBitmap(
            bitmap,
            maxWidth,
            (height * scale).toInt().coerceAtLeast(1),
            true,
          )
          if (scaled !== bitmap) bitmap.recycle()
          bitmap = scaled
        }
        FileOutputStream(file).use { out ->
          bitmap.compress(Bitmap.CompressFormat.JPEG, 85, out)
        }
        bitmap.recycle()
        val path = file.absolutePath
        mainHandler.post { result.success(path) }
      } catch (e: Throwable) {
        // 解不出来就交给 Dart 侧退回 thumb / 占位图，封面失败不影响详情页
        mainHandler.post { result.success(null) }
      } finally {
        try {
          retriever?.release()
        } catch (_: Throwable) {
        }
      }
    }
  }

  private fun md5(text: String): String {
    val digest = MessageDigest.getInstance("MD5").digest(text.toByteArray())
    return digest.joinToString("") { "%02x".format(it.toInt() and 0xff) }
  }
}
