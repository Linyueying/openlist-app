package app.openlist.client

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * 「用其它应用打开 / 分享」。
 *
 * 为什么需要原生这一层：Android 的 ACTION_VIEW/ACTION_SEND 直接给 http(s)
 * 地址只会落到浏览器，浏览器再按 Content-Disposition 下载。要真正弹系统
 * 选择器 / 分享面板，必须把本地文件包成 `content://`（FileProvider）再交给
 * ACTION_VIEW / ACTION_SEND。
 *
 * Dart 侧负责把文件落到本地，这里只负责授权与唤起。
 */
object OpenFileChannel {
  private const val CHANNEL = "app.openlist.client/open_file"

  fun attach(activity: FlutterActivity, messenger: BinaryMessenger) {
    MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
      val method = call.method
      if (method != "open" && method != "share") {
        result.notImplemented()
        return@setMethodCallHandler
      }
      val path = call.argument<String>("path")
      val mime = call.argument<String>("mime") ?: "*/*"
      if (path.isNullOrBlank()) {
        result.success(false)
        return@setMethodCallHandler
      }
      try {
        val file = File(path)
        if (!file.exists()) {
          result.success(false)
          return@setMethodCallHandler
        }
        val uri = FileProvider.getUriForFile(
          activity,
          "${activity.packageName}.fileprovider",
          file,
        )
        val intent = if (method == "share") {
          // ACTION_SEND：把文件分享给其它应用（微信 / 邮件 / 其它网盘…）
          Intent(Intent.ACTION_SEND).apply {
            type = mime
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
          }
        } else {
          // ACTION_VIEW：弹系统应用选择器打开
          Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mime)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
          }
        }
        // 部分 ROM 不会把 chooser 上的授权传给目标应用，逐个显式授权最稳
        val targets = activity.packageManager.queryIntentActivities(
          intent,
          PackageManager.MATCH_DEFAULT_ONLY,
        )
        for (target in targets) {
          activity.grantUriPermission(
            target.activityInfo.packageName,
            uri,
            Intent.FLAG_GRANT_READ_URI_PERMISSION,
          )
        }
        activity.startActivity(Intent.createChooser(intent, null))
        result.success(true)
      } catch (e: ActivityNotFoundException) {
        // 没有任何应用能处理这个类型
        result.success(false)
      } catch (e: Exception) {
        result.error("${method}_failed", e.message, null)
      }
    }
  }
}
