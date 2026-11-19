package app.openlist.client

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.PowerManager
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import java.util.concurrent.atomic.AtomicInteger

/**
 * 传输前台服务。
 *
 * 为什么需要它：Dart 侧的传输队列跑在 Flutter 引擎里，App 退到后台以后
 * 进程随时可能被系统回收 —— 上传会话虽然在服务端有兜底，但下载和打包
 * 就真的中断了。前台服务把进程钉在「用户可见的前台状态」，
 * 同时在通知栏给出可读的进度。
 *
 * 这个服务**不自己传文件**，只负责：
 * 1. 让进程活着（`startForeground` + 常驻通知）；
 * 2. 把 Dart 报上来的进度画进通知；
 * 3. 把通知上的「全部取消」按钮回抛给 Dart。
 *
 * 真正的传输状态以 Dart 侧 `TransferNotifier` 为准，这里是纯展示层，
 * 所以哪怕通知偶尔丢一帧也不会影响数据。
 */
class TransferService : Service() {

  companion object {
    private const val TAG = "TransferService"

    /** 与 Dart 侧 `transfer_channel.dart` 里的常量保持一致。 */
    const val CHANNEL_ID = "app.openlist.client.transfers.active"
    const val CHANNEL_ID_DONE = "app.openlist.client.transfers.done"
    private const val NOTIFICATION_ID = 0x0F11

    const val ACTION_START = "app.openlist.client.transfers.START"
    const val ACTION_UPDATE = "app.openlist.client.transfers.UPDATE"
    const val ACTION_STOP = "app.openlist.client.transfers.STOP"
    const val ACTION_CANCEL_ALL = "app.openlist.client.transfers.CANCEL_ALL"

    private var instance: TransferService? = null

    /** 完成通知用递增 id，hashCode 只有 256 个槽会互相覆盖。 */
    private val finishedIdSeed = AtomicInteger(0x1000)

    /** 当前正在跑的服务实例；Dart 侧取消按钮靠它回到前台。 */
    fun current(): TransferService? = instance

    /** 服务没起来时也能发一次性完成通知，不用拉起常驻进度条。 */
    fun postFinished(
      context: Context,
      taskName: String,
      success: Boolean,
      detail: String,
    ) {
      ensureChannels(context)
      val builder = NotificationCompat.Builder(context, CHANNEL_ID_DONE)
          .setSmallIcon(
            if (success) android.R.drawable.stat_sys_download_done
            else android.R.drawable.stat_notify_error
          )
          .setContentTitle(if (success) "传输完成" else "传输失败")
          .setContentText(if (detail.isEmpty()) taskName else "$taskName · $detail")
          .setAutoCancel(true)
          .setStyle(NotificationCompat.BigTextStyle().bigText(taskName))
          .setPriority(NotificationCompat.PRIORITY_DEFAULT)
      contentIntentFor(context)?.let { builder.setContentIntent(it) }
      try {
        NotificationManagerCompat.from(context).notify(
          finishedIdSeed.getAndIncrement(),
          builder.build(),
        )
      } catch (error: Throwable) {
        Log.w(TAG, "postFinished failed", error)
      }
    }

    fun ensureChannels(context: Context) {
      if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
        return
      }
      val manager = context.getSystemService(Context.NOTIFICATION_SERVICE)
          as? NotificationManager ?: return
      if (manager.getNotificationChannel(CHANNEL_ID) == null) {
        manager.createNotificationChannel(
          NotificationChannel(
            CHANNEL_ID,
            "传输进行中",
            NotificationManager.IMPORTANCE_LOW,
          ).apply {
            description = "上传、下载、目录打包的实时进度"
            setShowBadge(false)
            enableVibration(false)
            setSound(null, null)
          },
        )
      }
      if (manager.getNotificationChannel(CHANNEL_ID_DONE) == null) {
        manager.createNotificationChannel(
          NotificationChannel(
            CHANNEL_ID_DONE,
            "传输完成",
            NotificationManager.IMPORTANCE_DEFAULT,
          ).apply {
            description = "文件传输结束时的提醒"
            setShowBadge(true)
          },
        )
      }
    }

    fun contentIntentFor(context: Context): PendingIntent? {
      val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
          ?: return null
      launch.flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
      val flags = PendingIntent.FLAG_UPDATE_CURRENT or
          if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
      return PendingIntent.getActivity(context, 0, launch, flags)
    }
  }

  private var notificationManager: NotificationManagerCompat? = null

  /** 息屏后 CPU 休眠会掐断下载，Manifest 声明了 WAKE_LOCK 就必须真的持有。 */
  private var wakeLock: PowerManager.WakeLock? = null
  private var wifiLock: WifiManager.WifiLock? = null

  /** 服务是否已经进入前台状态，避免重复 startForeground 崩溃。 */
  private var foregroundStarted = false

  override fun onBind(intent: Intent?): IBinder? = null

  override fun onCreate() {
    super.onCreate()
    instance = this
    notificationManager = NotificationManagerCompat.from(this)
    ensureChannels()
    acquireLocks()
  }

  override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
    when (intent?.action) {
      ACTION_CANCEL_ALL -> {
        // 通知栏上的「全部取消」：转给 Dart，由它真正去取消任务。
        TransferChannel.cancelAllFromNotification()
      }
      ACTION_STOP -> {
        stopSelfSafely()
        return START_NOT_STICKY
      }
      else -> {
        // START / UPDATE 都要确保已经进入前台
        startForegroundSafely(buildNotification(intent))
        if (intent?.action == ACTION_UPDATE) {
          // 通知更新不能只靠 startForeground 里的那次，
          // 后面每次都是原地刷新同一条通知
          updateNotification(intent)
        }
      }
    }
    // 不要 STICKY：被系统杀掉后由 Dart 侧重新入队时再拉起来，
    // 否则会出现一个「服务活着但没任务」的幽灵通知。
    return START_NOT_STICKY
  }

  private fun startForegroundSafely(notification: Notification) {
    if (foregroundStarted) {
      return
    }
    try {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
        startForeground(
          NOTIFICATION_ID,
          notification,
          ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
        )
      } else {
        startForeground(NOTIFICATION_ID, notification)
      }
      foregroundStarted = true
    } catch (error: Throwable) {
      // Android 12+ 在后台被拉起时可能直接抛 ForegroundServiceStartNotAllowed，
      // 这时不能崩，只需要放弃这次前台化（Dart 侧会收到失败并在前台重试）。
      Log.w(TAG, "startForeground failed", error)
    }
    TransferChannel.onForegroundResolved(foregroundStarted)
  }

  fun isForeground(): Boolean = foregroundStarted

  private fun acquireLocks() {
    if (wakeLock == null) {
      val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
      wakeLock = pm?.newWakeLock(
        PowerManager.PARTIAL_WAKE_LOCK,
        "openlist:transfer",
      )?.apply {
        setReferenceCounted(false)
        acquire(6 * 60 * 60 * 1000L)
      }
    }
    if (wifiLock == null) {
      val wm = applicationContext.getSystemService(Context.WIFI_SERVICE)
          as? WifiManager
      wifiLock = wm?.createWifiLock(
        WifiManager.WIFI_MODE_FULL_HIGH_PERF,
        "openlist:transfer",
      )?.apply {
        setReferenceCounted(false)
        acquire()
      }
    }
  }

  private fun releaseLocks() {
    try {
      if (wakeLock?.isHeld == true) wakeLock?.release()
      if (wifiLock?.isHeld == true) wifiLock?.release()
    } catch (error: Throwable) {
      Log.w(TAG, "release locks failed", error)
    }
    wakeLock = null
    wifiLock = null
  }

  private fun updateNotification(intent: Intent) {
    val notification = buildNotification(intent)
    try {
      notificationManager?.notify(NOTIFICATION_ID, notification)
    } catch (error: Throwable) {
      // 通知权限被撤销时 notify 会抛 SecurityException，忽略即可
      Log.w(TAG, "update notification failed", error)
    }
  }

  private fun buildNotification(intent: Intent?): Notification {
    val title = intent?.getStringExtra("title") ?: "正在传输"
    val text = intent?.getStringExtra("text") ?: ""
    val progress = intent?.getIntExtra("progress", -1) ?: -1
    val indeterminate = progress < 0 || progress > 100

    val builder = NotificationCompat.Builder(this, CHANNEL_ID)
        .setSmallIcon(android.R.drawable.stat_sys_download)
        .setContentTitle(title)
        .setContentText(text)
        .setOngoing(true)
        .setOnlyAlertOnce(true)
        .setPriority(NotificationCompat.PRIORITY_LOW)
        .setCategory(NotificationCompat.CATEGORY_PROGRESS)
        .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
        .setShowWhen(false)

    if (indeterminate) {
      builder.setProgress(0, 0, true)
    } else {
      builder.setProgress(100, progress, false)
    }

    contentIntent()?.let { builder.setContentIntent(it) }
    cancelAllIntent()?.let {
      builder.addAction(android.R.drawable.ic_menu_close_clear_cancel, "全部取消", it)
    }

    return builder.build()
  }

  private fun contentIntent(): PendingIntent? = contentIntentFor(this)

  private fun cancelAllIntent(): PendingIntent? {
    val intent = Intent(this, TransferService::class.java).apply {
      action = ACTION_CANCEL_ALL
    }
    val flags = PendingIntent.FLAG_UPDATE_CURRENT or
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
    return PendingIntent.getService(this, 1, intent, flags)
  }

  private fun ensureChannels() = ensureChannels(this)

  /**
   * 发一条「已完成」通知。
   *
   * 完成通知不挂在服务上，所以任务结束、服务退出之后它还能留着，
   * 用户点开就知道刚下好的是什么。
   */
  fun notifyFinished(taskName: String, success: Boolean, detail: String) =
    postFinished(this, taskName, success, detail)

  private fun stopSelfSafely() {
    try {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
        stopForeground(STOP_FOREGROUND_REMOVE)
      } else {
        @Suppress("DEPRECATION")
        stopForeground(true)
      }
    } catch (error: Throwable) {
      Log.w(TAG, "stopForeground failed", error)
    }
    foregroundStarted = false
    releaseLocks()
    stopSelf()
  }

  override fun onDestroy() {
    if (instance === this) {
      instance = null
    }
    releaseLocks()
    super.onDestroy()
  }

  /** 供 Dart 侧调用：让服务退出前台并结束。 */
  fun shutdown() {
    stopSelfSafely()
  }

  /** 供 Dart 侧直接推一条完成通知。 */
  fun pushFinished(taskName: String, success: Boolean, detail: String) {
    notifyFinished(taskName, success, detail)
  }
}
