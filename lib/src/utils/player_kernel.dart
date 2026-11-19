import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:fvp/fvp.dart' as fvp;

/// 播放内核的注册入口。
///
/// 为什么换：项目原来直接用 `video_player`，Android 上它落到 ExoPlayer，
/// 解码能力等于「系统支持什么就放什么」—— MKV 的 DTS/TrueHD 音轨、
/// RMVB、WMV、APE、FLAC、TAK 常常黑屏或者干脆没声音。fvp 是
/// `video_player` 的 FFmpeg(libmdk) 实现，注册之后同一个
/// `VideoPlayerController` 改走 FFmpeg 解封装 + 硬解优先，
/// 上面那些容器和音频都能出声出画。
///
/// 只换「用哪个实现」：`VideoPlayerController` 的 API、播放器页的
/// 手势 / 字幕 / 进度逻辑一行都不用动 —— 这是选 fvp 而不是自己写
/// platform plugin 的唯一理由。
class PlayerKernel {
  PlayerKernel._();

  static var _registered = false;
  static var _software = false;

  /// 注册是否已执行（测试断言 / 设置页展示用）。
  static bool get isRegistered => _registered;

  /// 是否已切到纯软解重试。
  static bool get isSoftware => _software;

  /// 实际生效的内核描述。
  static String get label {
    if (!_registered) {
      return 'video_player 系统内核';
    }
    return _software ? 'fvp · FFmpeg 软解' : 'fvp · FFmpeg';
  }

  /// 要接管的平台。Web 上没有 dart:io 平台实现，跳过移动端。
  static List<String> _platforms() => <String>[
    if (!kIsWeb) ...const ['android', 'ios'],
    'windows',
    'macos',
    'linux',
  ];

  /// 在 `main()` 里、创建任何 `VideoPlayerController` 之前调一次。
  ///
  /// - Android / iOS：换成 fvp，这才是「支持更多音频格式」的来源。
  /// - 桌面端：本来没有默认实现，顺手补上，免得 `flutter run -d linux`
  ///   直接抛 UnimplementedError。
  ///
  /// [enabled] 为 false 表示不注册 fvp，`video_player` 会继续用官方实现
  /// （Android 上是 ExoPlayer）。留给「换了内核之后某个片子反而放不了」
  /// 的排查开关，不需要改别处。
  static void install({bool enabled = true}) {
    if (_registered || !enabled) {
      return;
    }
    // 测试环境（flutter test）里没有原生侧，注册之后 fvp 会去 dlopen
    // libfvp.so，直接把用例带崩，所以只在真机上注册。
    if (_isTestBinding) {
      return;
    }
    fvp.registerWith(
      options: {
        'platforms': _platforms(),
        // 硬件解码排在最前、FFmpeg 兜底：AMediaCodec 解不了 DTS/TrueHD，
        // 落到 FFmpeg 就有声音；x265 10bit 这类硬件不支持的也能软解。
        'video.decoders': ['AMediaCodec', 'FFmpeg', 'dav1d'],
        // 网络流：减少起播等待，VOD 场景不丢帧
        'lowLatency': 1,
      },
    );
    _registered = true;
    debugPrint('[播放内核] $label');
  }

  /// 纯软解重试：只保留 FFmpeg，绕开部分机型上「硬件解码器创建成功但首帧
  /// 就报错」的坑（x265/HEVC 10bit、部分 DTS 片源常见）。
  ///
  /// 只有硬件优先的第一次尝试失败时才会调用；切过去之后本会话后续播放都用
  /// 软解（更兼容、更费 CPU），直到进程重启。
  static Future<void> preferSoftwareDecode() async {
    if (!_registered || _software) {
      return;
    }
    if (_isTestBinding) {
      return;
    }
    fvp.registerWith(
      options: {
        'platforms': _platforms(),
        'video.decoders': ['FFmpeg'],
        'lowLatency': 1,
      },
    );
    _software = true;
    debugPrint('[播放内核] 硬件解码失败，已切到纯软解重试');
  }

  static bool get _isTestBinding {
    try {
      // 测试里 WidgetsBinding 是 TestWidgetsFlutterBinding，
      // runtimeType 名字里带 Test 前缀，避免直接依赖 flutter_test。
      final binding = WidgetsBinding.instance.runtimeType.toString();
      return binding.contains('Test');
    } on Object {
      return false;
    }
  }

  @visibleForTesting
  static void resetForTest() {
    _registered = false;
    _software = false;
  }
}
