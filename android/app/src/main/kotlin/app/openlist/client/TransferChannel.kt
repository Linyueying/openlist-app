package app.openlist.client

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Dart ↔ 原生 的传输通知通道。
 *
 * 通道名与 Dart 侧 `transfer_channel.dart` 里的 `MethodChannel` 必须一致：
 * `app.openlist.client/transfers`。
 *
 * Dart 调用方向：
 * - `startFront`  开始前台服务（App 需要处于前台，否则系统可能拒绝）
 * - `update`      更新通知里的标题/文本/进度
 * - `stop`        结束前台服务（取消 START_STICKY，清掉通知）
 * - `finished`    推一条「完成/失败」通知
 * - `notificationsEnabled` / `requestNotificationPermission`
 *
 * 原生调用方向：`cancelAll` —— 用户在通知栏点了「全部取消」。
 */
class TransferChannel private constructor(
  private val context: Context,
  messenger: BinaryMessenger,
) {

  companion object {
    private const val TAG = "TransferChannel"
    const val CHANNEL = "app.openlist.client/transfers"

    /** 应用回到前台后把它接上，onCreate 里没有 Activity 时用 application context。 */
    private var channel: MethodChannel? = null

    /** Activity 引用只是为了申请运行时权限时能拿到它，用完即放。 */
    private var activity: Activity? = null

    /** 引擎重建会换 BinaryMessenger，只记 channel 判空会把新引擎挂到旧通道上。 */
    private var boundMessenger: BinaryMessenger? = null

    /** 没有 Activity（后台服务单独存活）时仍能拿到 application context。 */
    private var appContextRef: Context? = null

    private val mainHandler = Handler(Looper.getMainLooper())

    /** startFront 的回调要等服务真正 startForeground 后再回，见 onForegroundResolved。 */
    private var pendingStartResult: MethodChannel.Result? = null
    private var pendingStartToken = 0

    fun attach(activity: Activity?, messenger: BinaryMessenger) {
      this.activity = activity
      this.appContextRef = activity?.applicationContext ?: appContextRef
      if (channel == null || boundMessenger !== messenger) {
        channel?.setMethodCallHandler(null)
        boundMessenger = messenger
        channel = MethodChannel(messenger, CHANNEL).apply {
          setMethodCallHandler { call, result -> handle(call, result) }
        }
      }
    }

    /** 服务侧 startForeground 成功/失败后回调，避免无条件 success(true)。 */
    fun onForegroundResolved(success: Boolean) {
      val pending = pendingStartResult ?: return
      pendingStartResult = null
      pendingStartToken++
      try {
        pending.success(success)
      } catch (error: Throwable) {
        Log.w(TAG, "report foreground result failed", error)
      }
    }

    fun detachActivity() {
      activity = null
    }

    /** 用户在通知栏点「全部取消」时，把事件回抛给 Dart。 */
    fun cancelAllFromNotification() {
      channel?.invokeMethod("cancelAll", null)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
      val app = appContext()
      if (app == null) {
        result.error("no_context", "no application context", null)
        return
      }
      try {
        when (call.method) {
          "startFront" -> {
            // 服务已在跑就直接读真实状态，别再走一次异步握手。
            val running = TransferService.current()
            if (running != null && running.isForeground()) {
              result.success(true)
              return
            }
            // 前一个等待者不能被丢掉：先回 false，再换成最新结果。
            pendingStartResult?.success(false)
            pendingStartResult = result
            val token = ++pendingStartToken
            val intent = Intent(app, TransferService::class.java).apply {
              action = TransferService.ACTION_START
              applyExtras(this, call)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
              app.startForegroundService(intent)
            } else {
              app.startService(intent)
            }
            // 服务被系统拒绝时可能永远不上报，兜底 1.5s 回 false。
            mainHandler.postDelayed({
              if (pendingStartToken == token && pendingStartResult === result) {
                pendingStartResult = null
                result.success(false)
              }
            }, 1500L)
          }

          "update" -> {
            val service = TransferService.current()
            if (service == null) {
              // 服务还没起来时 update 没有意义，直接返回 false，
              // 让 Dart 侧知道需要先 startFront
              result.success(false)
              return
            }
            val intent = Intent(app, TransferService::class.java).apply {
              action = TransferService.ACTION_UPDATE
              applyExtras(this, call)
            }
            // 通过 startService 把这一帧带给服务，服务里原地刷新通知
            app.startService(intent)
            result.success(true)
          }

          "stop" -> {
            val service = TransferService.current()
            service?.shutdown()
            result.success(true)
          }

          "finished" -> {
            val name = call.argument<String>("name") ?: ""
            val success = call.argument<Boolean>("success") ?: true
            val detail = call.argument<String>("detail") ?: ""
            val service = TransferService.current()
            if (service != null) {
              service.pushFinished(name, success, detail)
            } else {
              // 服务已退出时只发一次性完成通知；用 ACTION_UPDATE 会拉起常驻进度条。
              TransferService.postFinished(app, name, success, detail)
            }
            result.success(true)
          }

          "notificationsEnabled" -> result.success(notificationsEnabled(app))

          "requestNotificationPermission" -> {
            result.success(requestNotificationPermission())
          }

          "foregroundSupported" -> {
            // Android 8 起才有前台服务；minSdk 24 已经覆盖，
            // 但保留这个探测点方便以后调整
            result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
          }

          else -> result.notImplemented()
        }
      } catch (error: Throwable) {
        Log.w(TAG, "method ${call.method} failed", error)
        if (call.method == "startFront" && pendingStartResult === result) {
          pendingStartResult = null
          pendingStartToken++
        }
        result.error("native_error", error.message ?: error.toString(), null)
      }
    }

    private fun appContext(): Context? =
      activity?.applicationContext
        ?: appContextRef
        ?: TransferService.current()?.applicationContext

    private fun applyExtras(intent: Intent, call: MethodCall) {
      intent.putExtra("title", call.argument<String>("title") ?: "正在传输")
      intent.putExtra("text", call.argument<String>("text") ?: "")
      intent.putExtra("progress", call.argument<Int>("progress") ?: -1)
    }

    private fun notificationsEnabled(context: Context): Boolean {
      return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE)
            as? android.app.NotificationManager
        manager?.areNotificationsEnabled() ?: false
      } else {
        true
      }
    }

    /**
     * 申请 POST_NOTIFICATIONS（Android 13+）。
     *
     * 结果不进 MethodChannel 回调 —— Dart 那边是 fire-and-forget，
     * 真正的状态通过 `notificationsEnabled` 复查。
     */
    private fun requestNotificationPermission(): Boolean {
      if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
        return true
      }
      val host = activity ?: return false
      val granted = ContextCompat.checkSelfPermission(
        host,
        "android.permission.POST_NOTIFICATIONS",
      ) == PackageManager.PERMISSION_GRANTED
      if (granted) {
        return true
      }
      host.requestPermissions(
        arrayOf("android.permission.POST_NOTIFICATIONS"),
        REQUEST_CODE,
      )
      return false
    }

    const val REQUEST_CODE = 0x4F10
  }
}
