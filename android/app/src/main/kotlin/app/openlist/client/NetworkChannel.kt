package app.openlist.client

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.telephony.TelephonyManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Dart ↔ 原生 的网络信息通道（只读，用来判断「当前是不是移动蜂窝」）。
 *
 * 通道名与 Dart 侧 `network_info.dart` 保持一致：`app.openlist.client/network`。
 *
 * 只暴露一个方法 `current`，返回：
 * - onWifi / onMobile：当前活动网络类型
 * - carrier：运营商名（TelephonyManager.networkOperatorName）
 * - isChinaMobile：是否中国移动（按运营商名或 MCC-MNC 46000/02/04/07/08 判断）
 *
 * 这些都不需要新增危险权限：ACCESS_NETWORK_STATE 已在 Manifest，
 * networkOperatorName 不要求 READ_PHONE_STATE。
 */
class NetworkChannel private constructor(
  private val context: Context,
  messenger: BinaryMessenger,
) {

  companion object {
    const val CHANNEL = "app.openlist.client/network"

    private var channel: MethodChannel? = null

    fun attach(context: Context, messenger: BinaryMessenger) {
      if (channel == null) {
        val app = context.applicationContext
        channel = MethodChannel(messenger, CHANNEL).apply {
          setMethodCallHandler { call, result -> handle(app, call, result) }
        }
      }
    }

    private fun handle(context: Context, call: MethodCall, result: MethodChannel.Result) {
      when (call.method) {
        "current" -> result.success(current(context))
        else -> result.notImplemented()
      }
    }

    private fun current(context: Context): Map<String, Any> {
      var onWifi = false
      var onMobile = false
      try {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val network = cm.activeNetwork
        val caps = if (network != null) cm.getNetworkCapabilities(network) else null
        if (caps != null) {
          onWifi = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
          onMobile = caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)
        }
      } catch (_: Throwable) {
        // 拿不到就当未知，告警功能不能影响主流程
      }

      var carrier = ""
      var isChinaMobile = false
      try {
        val tm = context.getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
        carrier = tm.networkOperatorName ?: ""
        val mccMnc = tm.networkOperator ?: ""
        val upper = carrier.uppercase()
        isChinaMobile = carrier.contains("移动") ||
          upper.contains("CMCC") ||
          carrier.contains("China Mobile") ||
          mccMnc.startsWith("46000") ||
          mccMnc.startsWith("46002") ||
          mccMnc.startsWith("46004") ||
          mccMnc.startsWith("46007") ||
          mccMnc.startsWith("46008")
      } catch (_: Throwable) {
        // 双卡/无卡/无权限时兜底为空
      }

      return mapOf(
        "onWifi" to onWifi,
        "onMobile" to onMobile,
        "carrier" to carrier,
        "isChinaMobile" to isChinaMobile,
      )
    }
  }
}
