import 'package:flutter/services.dart';

/// 当前网络快照，只服务于「免流提示」这一件事。
class NetworkStatus {
  const NetworkStatus({
    required this.onWifi,
    required this.onMobile,
    required this.carrier,
    required this.isChinaMobile,
  });

  final bool onWifi;
  final bool onMobile;

  /// 运营商名，例如「中国移动」。
  final String carrier;

  /// 是否中国移动（按运营商名 / MCC-MNC 判定）。
  final bool isChinaMobile;

  static const unknown = NetworkStatus(
    onWifi: false,
    onMobile: false,
    carrier: '',
    isChinaMobile: false,
  );
}

/// 原生网络信息通道的 Dart 包装。
///
/// 只读，不申请新权限：网络类型来自 ConnectivityManager，
/// 运营商名来自 TelephonyManager.networkOperatorName（免 READ_PHONE_STATE）。
class NetworkInfo {
  NetworkInfo._();

  static const MethodChannel _channel = MethodChannel(
    'app.openlist.client/network',
  );

  /// 读取当前网络；任何异常都退化成 [NetworkStatus.unknown]，绝不影响播放。
  static Future<NetworkStatus> current() async {
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>('current');
      if (map == null) {
        return NetworkStatus.unknown;
      }
      return NetworkStatus(
        onWifi: map['onWifi'] == true,
        onMobile: map['onMobile'] == true,
        carrier: '${map['carrier'] ?? ''}',
        isChinaMobile: map['isChinaMobile'] == true,
      );
    } on Object {
      return NetworkStatus.unknown;
    }
  }
}
