import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:video_player/video_player.dart';

import '../api/alist_client.dart';
import '../api/media_api.dart';
import '../api/transcode_api.dart';
import '../icons/app_glyphs.dart';
import '../providers/app_providers.dart';
import '../theme/preferences.dart';
import '../utils/app_logger.dart';
import '../utils/free_data.dart';
import '../utils/player_kernel.dart';
import '../utils/subtitle.dart';
import '../widgets/free_data_pill.dart';
import '../widgets/subtitle_style.dart';
import 'subtitle_picker_page.dart';

/// 播放器里的一集 / 一首歌。
///
/// [itemId] + [episodeIndex] 用来读写服务端播放进度：
/// 单文件媒体 `episodeIndex` 恒为 0；文件夹型媒体每一集对应一个 index。
class PlaybackTrack {
  const PlaybackTrack({
    required this.title,
    required this.path,
    this.itemId = 0,
    this.episodeIndex = 0,
    this.subtitle = '',
    this.cover = '',
    this.duration = 0,
    this.directory = '',
  });

  final String title;

  /// 网盘虚拟路径，交给 `/api/fs/media/stream_url` 与转码接口。
  final String path;
  final int itemId;
  final int episodeIndex;

  /// 副标题：专辑名、季集信息等。
  final String subtitle;
  final String cover;

  /// 秒；0 表示未知。
  final int duration;

  /// 所在目录（`/电影/科幻`）。「从云端找同名字幕」要在这里翻目录，
  /// 从文件详情页进来的由调用方补上；拿不到就留空、只允许浏览选。
  final String directory;

  /// 文件名（不含目录），用于匹配同名字幕。
  String get fileName {
    final index = path.lastIndexOf('/');
    return index >= 0 ? path.substring(index + 1) : path;
  }

  /// 目录；[directory] 没给时从 [path] 里推出来。
  String get folder =>
      directory.isNotEmpty ? directory : parentDirectoryOf(path);
}

/// 全屏播放器：视频与音频共用。
///
/// 功能：
/// - 服务端转码优先，失败自动回退直链
/// - 进度续播 / 定时上报 / 看完自动下一集
/// - 拖动进度、双击左右快进快退、右侧上下调音量、左侧上下调暗
/// - 倍速、画面比例、锁定、横屏全屏、选集、外挂字幕（SRT / VTT）
class PlayerPage extends ConsumerStatefulWidget {
  const PlayerPage({
    super.key,
    required this.tracks,
    this.initialIndex = 0,
    this.isAudio = false,
    this.artist = '',
    this.cover = '',
  });

  final List<PlaybackTrack> tracks;
  final int initialIndex;
  final bool isAudio;
  final String artist;
  final String cover;

  @override
  ConsumerState<PlayerPage> createState() => _PlayerPageState();
}

enum _FitMode { contain, cover, fill }

enum _PanMode { none, seek, volume, dim }

class _PlayerPageState extends ConsumerState<PlayerPage>
    with WidgetsBindingObserver {
  static const _speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];

  VideoPlayerController? _controller;
  final _fallbackTick = ValueNotifier<int>(0);
  late int _index;
  var _loading = true;
  var _error = '';
  /// 原始异常串（含 ffmpeg/ExoPlayer 的 codec、HTTP 状态），只在错误卡片里
  /// 折行展示，方便把「解码失败」落实到具体原因。
  var _errorDetail = '';
  var _usingTranscode = false;
  var _profile = '';
  var _transcodeHint = '';

  /// 免流提示结果（状态 + 落点域名）；null 表示还没检测出来（或不需要显示）。
  FreeDataReport? _freeData;

  var _speed = 1.0;
  var _volume = 1.0;
  var _dim = 0.0;
  var _fit = _FitMode.contain;
  var _locked = false;
  var _fullscreen = false;
  var _orientationChanged = false;
  var _controlsVisible = true;
  var _autoNext = true;
  var _gestures = true;
  var _resumeEnabled = true;

  Timer? _hideTimer;
  Timer? _saveTimer;
  Timer? _flashTimer;
  String? _flashText;
  Glyph? _flashGlyph;
  var _seeking = 0.0;
  var _seekingActive = false;
  var _switchSeq = 0;
  var _completeGuard = false;

  // 手势状态
  var _panMode = _PanMode.none;
  var _panStartPosition = Duration.zero;
  var _panStartVolume = 1.0;
  var _panStartDim = 0.0;
  var _panAccum = Offset.zero;
  var _panSeekTarget = 0.0;

  // 字幕
  SubtitleTrack? _subtitle;

  /// 字幕显示样式：改完立即重绘，关闭面板时写回偏好。
  late SubtitleStyle _subtitleStyle;
  var _subtitleEnabled = true;
  var _subtitleOffset = Duration.zero;

  /// 字幕时间轴缩放；修「帧率错位」导致的越播越偏（见 SubtitleTrack.textAt）。
  var _subtitleScale = 1.0;
  var _subtitleLoading = false;

  /// 亮度提示条自己的计时器。
  ///
  /// 之前和「快进/音量」共用 `_flashTimer`，亮度到顶（或到底）后继续滑
  /// 手指也不会再触发 `_flash`，旧的计时器早就跑完了，提示条就永久挂在屏上。
  /// 这里改成：每次滑动都重置计时，并且只由亮度这一路负责收尾。
  Timer? _dimHudTimer;
  var _dimHudVisible = false;

  /// 音量提示条同样一套：拖动中常亮，松手 800ms 收。
  Timer? _volumeHudTimer;
  var _volumeHudVisible = false;

  /// 锁定态下解锁按钮的当前位置。锁定后控制条全部隐藏，
  /// 只剩这一个按钮；允许拖动，避免它压住字幕或画面正中的内容。
  var _lockAnchor = 0.42;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _index = widget.initialIndex
        .clamp(0, math.max(0, widget.tracks.length - 1))
        .toInt();
    _client = ref.read(alistClientProvider);
    _store = ref.read(preferencesStoreProvider);
    final prefs = ref.read(preferencesProvider);
    _speed = _normalizeSpeed(prefs.playerSpeed);
    // 自动连播 / 续播 / 手势固定开启：设置页已移除这些开关，不允许关闭。
    _autoNext = true;
    _resumeEnabled = true;
    _gestures = true;
    _subtitleStyle = prefs.subtitleStyle;
    unawaited(_open(_index));
  }

  @override
  void dispose() {
    _switchSeq++;
    WidgetsBinding.instance.removeObserver(this);
    _hideTimer?.cancel();
    _saveTimer?.cancel();
    _flashTimer?.cancel();
    _dimHudTimer?.cancel();
    _volumeHudTimer?.cancel();
    unawaited(_saveProgress(force: true));
    final controller = _controller;
    _controller = null;
    controller?.removeListener(_onControllerTick);
    unawaited(controller?.dispose());
    _fallbackTick.dispose();
    if (_fullscreen || _orientationChanged) {
      unawaited(
        SystemChrome.setPreferredOrientations(DeviceOrientation.values),
      );
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      unawaited(_saveProgress(force: true));
      _controller?.pause();
    }
  }

  /// 客户端在 initState 里取一次存起来。
  ///
  /// `ref` 绑定 BuildContext，widget 已经卸载（页面被 pop 掉、dispose 里
  /// 补存进度）时再读会直接抛 StateError —— 退出播放器时日志里那条
  /// 红字就是它。
  late AlistClient? _client;

  /// 本地续播 / 字幕记忆用的持久化。
  late PreferencesStore _store;

  /// 站内图片才带 token；外部图床不加，避免凭据外泄。
  Map<String, String> _imageHeadersFor(String url) {
    final client = _client;
    final token = client?.token;
    if (client == null || token == null || token.isEmpty || url.isEmpty) {
      return const {};
    }
    final base = Uri.tryParse(client.baseUrl);
    final target = Uri.tryParse(url);
    if (base == null || target == null || target.host.isEmpty) {
      return const {};
    }
    if (base.host.toLowerCase() != target.host.toLowerCase()) {
      return const {};
    }
    return {'Authorization': token};
  }

  double _normalizeSpeed(double value) {
    var best = _speeds.first;
    var distance = double.infinity;
    for (final speed in _speeds) {
      final d = (speed - value).abs();
      if (d < distance) {
        distance = d;
        best = speed;
      }
    }
    return best;
  }

  // ---------------------------------------------------------------------------
  // 打开 / 切换
  // ---------------------------------------------------------------------------

  Future<TranscodeResult?> _requestTranscode(
    AlistClient client,
    String path,
  ) async {
    try {
      return await client.transcodePlay(path: path);
    } on AlistException {
      return null;
    }
  }

  /// 播放地址要带的请求头。
  ///
  /// 判定必须按**真实地址**来，不能凭「有 token 就贴」：`mediaStreamUrl`
  /// 服务端 Auth 中间件只读 Authorization 头（server/middlewares/auth.go:19），
  /// 且只对 /api/ 路由有意义；/d/ /p/ 靠 ?sign=，第三方直链靠自带签名。
  Map<String, String> _headersFor(AlistClient client, String url) {
    if (url.isEmpty || client.token?.isNotEmpty != true) {
      return const {};
    }
    final session = DownloadSession(url: url, fromRawUrl: false);
    final auth = session.authorization(client);
    return auth == null ? const {} : {'Authorization': auth};
  }

  /// /d/ 与 /p/ 的鉴权是 ?sign=（server/middlewares/down.go:34-42），
  /// sign_all 默认 true，缺 sign 会 401；?token= 服务端根本不读。
  Future<String> _withSiteSign(
    AlistClient client,
    String url,
    String path,
  ) async {
    final base = Uri.tryParse(client.baseUrl);
    final uri = Uri.tryParse(url);
    if (base == null || uri == null || uri.host.isEmpty) {
      return url;
    }
    if (base.host.toLowerCase() != uri.host.toLowerCase()) {
      return url;
    }
    if (uri.queryParameters.containsKey('sign')) {
      return url;
    }
    final seg = uri.pathSegments.isNotEmpty
        ? uri.pathSegments.first.toLowerCase()
        : '';
    if (seg != 'd' && seg != 'p') {
      return url;
    }
    try {
      final session = await client.downloadSession(path: path);
      if (session.sign.isEmpty) {
        return url;
      }
      return uri
          .replace(
            queryParameters: {...uri.queryParameters, 'sign': session.sign},
          )
          .toString();
    } on AlistException {
      return url;
    }
  }

  /// 直接播放地址。
  ///
  /// 优先走媒体库的 `stream_url`；站点没开媒体库、或文件不在媒体库里时
  /// （从文件详情页点进来的就是这种），退回通用直链 `/p/`。
  ///
  /// 播放地址一律由服务端签名；?token= 不是服务端认可的凭据。
  Future<({String url, Map<String, String> headers})> _directSource(
    AlistClient client,
    String path,
  ) async {
    try {
      final info = await client.mediaStreamUrl(path: path);
      final raw = info.bestUrl;
      if (raw.isEmpty) {
        final url = await client.playbackUrl(path: path);
        return (url: url, headers: _headersFor(client, url));
      }
      final url = await _withSiteSign(client, raw, path);
      return (url: url, headers: _headersFor(client, url));
    } on AlistException {
      final url = await client.playbackUrl(path: path);
      return (url: url, headers: _headersFor(client, url));
    }
  }

  /// 续播位置：本地记录兜底 + 媒体库服务端进度，取较大者。
  ///
  /// 关键修复：从「文件」页直接打开的片子没有 itemId，以前这里因为
  /// `itemId <= 0` 直接返回 0，导致「每次从头」。现在所有入口都先读本地
  /// 按「路径#集号」记的进度；是媒体库条目时再叠加服务端进度。
  Future<double> _resumeFor(AlistClient client, PlaybackTrack track) async {
    if (!_resumeEnabled) {
      return 0;
    }
    var best = _store.readResumePosition(track.path, track.episodeIndex) ?? 0.0;
    if (track.itemId > 0) {
      try {
        final data = await client.mediaProgress(
          itemId: track.itemId,
          episodeIndex: track.episodeIndex,
        );
        // 只信合理范围（秒）；万一服务端回的是 ticks 这类超大值就忽略，
        // 免得「续播」直接跳到片尾。
        if (data != null &&
            data.hasProgress &&
            data.positionSec > best &&
            data.positionSec < 24 * 3600) {
          best = data.positionSec;
        }
      } on AlistException {
        // 进度拿不到不影响播放
      }
    }
    return best;
  }

  Future<void> _open(int index, {bool forceDirect = false}) async {
    final client = _client;
    if (client == null) {
      setState(() {
        _loading = false;
        _errorDetail = '';
        _error = '尚未登录';
      });
      return;
    }
    if (widget.tracks.isEmpty) {
      setState(() {
        _loading = false;
        _errorDetail = '';
        _error = '没有可播放的条目';
      });
      return;
    }
    final track = widget.tracks[index];
    final seq = ++_switchSeq;
    _completeGuard = false;
    _saveTimer?.cancel();

    final old = _controller;
    _controller = null;
    old?.removeListener(_onControllerTick);
    unawaited(old?.dispose());

    setState(() {
      _index = index;
      _loading = true;
      _error = '';
      _errorDetail = '';
      _usingTranscode = false;
      _profile = '';
      _transcodeHint = '';
      _freeData = null;
      // 换集 / 重开时先清掉上一条字幕，随后按记忆恢复本集字幕
      _subtitle = null;
      _subtitleLoading = false;
      _seekingActive = false;
      _seeking = 0;
      _panMode = _PanMode.none;
    });

    try {
      final resume = await _resumeFor(client, track);
      var url = '';
      var headers = const <String, String>{};
      var transcode = false;
      var profile = '';
      var hint = '';

      if (!forceDirect) {
        final result = await _requestTranscode(client, track.path);
        if (result != null && result.hasStream) {
          url = result.masterUrl;
          transcode = true;
          profile = result.profile;
        } else {
          hint = result?.reason ?? '';
        }
      }

      if (url.isEmpty) {
        final direct = await _directSource(client, track.path);
        url = direct.url;
        headers = direct.headers;
      }
      if (url.isEmpty) {
        throw const FormatException('服务端没有返回可播放地址');
      }

      // 起播放器：先按硬件优先的内核初始化，失败再分级兜底。
      // - 走的是转码流：worker 掉了 / ffmpeg 未就绪，回退直链再试一次；
      // - 直链仍失败：x265/HEVC 10bit、DTS 这类多半是硬件解码器顶不住，
      //   换纯软解（FFmpeg）再试一次，能兜住绝大部分「解码失败」。
      late VideoPlayerController controller;
      try {
        controller = await _createPlayer(url, headers);
      } on Object catch (error) {
        if (transcode) {
          final direct = await _directSource(client, track.path);
          url = direct.url;
          headers = direct.headers;
          transcode = false;
          profile = '';
          try {
            controller = await _createPlayer(url, headers);
          } on Object catch (directError) {
            controller = await _createPlayerWithSoftwareRetry(
              client,
              track.path,
              url,
              headers,
              directError,
            );
          }
        } else {
          controller = await _createPlayerWithSoftwareRetry(
            client,
            track.path,
            url,
            headers,
            error,
          );
        }
      }

      if (seq != _switchSeq || !mounted) {
        await controller.dispose();
        return;
      }

      // 免流提示不阻塞播放：先播，探针在后台跑，出结果再挂胶囊
      unawaited(_detectFreeData(url, seq));
      // 上次为这部片选过的字幕，自动重载，不用再选一次
      unawaited(_restoreSubtitle(client, track, seq));

      await controller.setVolume(_volume);
      await controller.setPlaybackSpeed(_speed);
      await controller.setLooping(false);
      if (resume > 1) {
        final total = controller.value.duration;
        var target = Duration(milliseconds: (resume * 1000).round());
        // 进度可能超出实际时长（换版本/剪辑不同），夹到最后 5 秒之前
        if (total > Duration.zero && target >= total) {
          target = total - const Duration(seconds: 5);
        }
        if (target > Duration.zero) {
          await controller.seekTo(target);
        }
      }
      controller.addListener(_onControllerTick);
      _controller = controller;
      setState(() {
        _loading = false;
        _usingTranscode = transcode;
        _profile = profile;
        _transcodeHint = hint;
      });
      await controller.play();
      _restartSaveTimer();
      _scheduleHide();
    } on Object catch (error) {
      if (seq != _switchSeq || !mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = _friendlyError(error, track: track);
        _errorDetail = _describeError(error);
      });
    }
  }

  /// 创建并初始化一个播放器；初始化失败时自己收拾掉，不把半成品丢给上层。
  Future<VideoPlayerController> _createPlayer(
    String url,
    Map<String, String> headers,
  ) async {
    final controller = VideoPlayerController.networkUrl(
      Uri.parse(url),
      httpHeaders: headers,
    );
    try {
      await controller.initialize();
      return controller;
    } on Object {
      await controller.dispose();
      rethrow;
    }
  }

  /// 首次起播失败后的兜底，按「换解码」→「换传输路径」两级来：
  ///
  /// 1. 硬件解码顶不住（x265 10bit / DTS 常见）→ 切纯软解，同地址再来一次；
  /// 2. 软解也不行，多半不是解码而是取流（代理鉴权、Range、签名）——换通用
  ///    直链 `/p/?sign=` 再试一次，它和媒体库 `stream_url` 是两条独立的链路。
  ///
  /// 全程失败才抛首个错误，保证错误卡片指向真实原因。
  Future<VideoPlayerController> _createPlayerWithSoftwareRetry(
    AlistClient client,
    String path,
    String url,
    Map<String, String> headers,
    Object fallbackError,
  ) async {
    if (PlayerKernel.isRegistered) {
      try {
        await PlayerKernel.preferSoftwareDecode();
        return await _createPlayer(url, headers);
      } on Object {
        // 软解也不成，继续换链路
      }
    }
    try {
      final alt = await client.playbackUrl(path: path);
      if (alt.isNotEmpty && alt != url) {
        return await _createPlayer(alt, const <String, String>{});
      }
    } on Object {
      // 换链路失败，落回原错误
    }
    throw fallbackError;
  }

  /// 文件名里带这些标记的，基本都是系统解码器 / 硬解最头疼的组合。
  bool _looksHeavyCodec(String name) {
    final lower = name.toLowerCase();
    const marks = [
      'x265',
      'h265',
      'hevc',
      'x.265',
      'dts',
      'truehd',
      'dolby',
      '10bit',
    ];
    return marks.any((mark) => lower.contains(mark));
  }

  /// 后台跑一次免流探针，出结果再挂胶囊；失败就当不知道，不影响播放。
  Future<void> _detectFreeData(String url, int seq) async {
    final report = await FreeData.diagnose(url);
    if (!mounted || seq != _switchSeq) {
      return;
    }
    if (_freeData?.state != report.state || _freeData?.host != report.host) {
      setState(() => _freeData = report);
    }
  }

  /// 把异常压成一行可读的原始原因（截断），给错误卡片和日志用。
  String _describeError(Object error) {
    final text = '$error'.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isEmpty) {
      return '';
    }
    return text.length > 300 ? '${text.substring(0, 300)}…' : text;
  }

  String _friendlyError(Object error, {PlaybackTrack? track}) {
    if (error is AlistException) {
      return error.message;
    }
    final text = '$error';
    // 这一层只给用户看话术，真实原因必须落日志：否则「解码失败」四个字
    // 排查时等于没信息，尤其是 ffmpeg 的 codec 名字全被吞掉。
    appLogger.error('播放', '${track?.fileName ?? ''} 播放失败', detail: text);
    final lower = text.toLowerCase();
    final looksDecode = text.contains('Source error') ||
        text.contains('PlatformException') ||
        lower.contains('decoder') ||
        lower.contains('codec') ||
        lower.contains('unsupported');
    if (!looksDecode) {
      return text.replaceFirst('FormatException: ', '');
    }
    final heavy = _looksHeavyCodec(track?.fileName ?? '');
    if (PlayerKernel.isRegistered) {
      // 已经走 FFmpeg（含软解兜底）还失败，就不再是「系统解码器」的问题
      return heavy
          ? '解码失败。该片源是 x265/HEVC + DTS 这类高压缩格式，FFmpeg 软解也没能起播，'
                '请重试；站点开启转码后可用转码流播放。'
          : '解码失败（FFmpeg 内核）。文件编码不被支持或流读取中断，'
                '可尝试“用直链播放”或让站点开启转码。';
    }
    return heavy
        ? '解码失败。该片源是 x265/HEVC + DTS 格式，系统播放器解不了，'
              '需要安装带 FFmpeg 内核（fvp）的版本。'
        : '解码失败。当前系统播放器不支持该文件编码，请尝试开启站点转码。';
  }

  void _onControllerTick() {
    final controller = _controller;
    if (controller == null) {
      return;
    }
    final value = controller.value;
    if (!_completeGuard &&
        value.isInitialized &&
        value.duration > Duration.zero &&
        (value.isCompleted ||
            value.position >=
                value.duration - const Duration(milliseconds: 500))) {
      _completeGuard = true;
      unawaited(_handleCompleted());
    }
  }

  Future<void> _handleCompleted() async {
    await _saveProgress(force: true, played: true);
    if (!mounted) {
      return;
    }
    if (_autoNext && _index + 1 < widget.tracks.length) {
      _flash('即将播放下一集', glyph: AppGlyphs.skipNext);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      if (mounted) {
        await _playIndex(_index + 1, saveCurrent: false);
      }
    } else {
      setState(() => _controlsVisible = true);
    }
  }

  Future<void> _playIndex(int index, {bool saveCurrent = true}) async {
    if (index < 0 || index >= widget.tracks.length) {
      return;
    }
    if (saveCurrent) {
      await _saveProgress(force: true);
    }
    if (!mounted) {
      return;
    }
    await _open(index);
  }

  // ---------------------------------------------------------------------------
  // 进度
  // ---------------------------------------------------------------------------

  void _restartSaveTimer() {
    _saveTimer?.cancel();
    _saveTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      final value = _controller?.value;
      if (value != null && value.isInitialized && value.isPlaying) {
        unawaited(_saveProgress());
      }
    });
  }

  Future<void> _saveProgress({bool force = false, bool played = false}) async {
    final controller = _controller;
    if (controller == null) {
      return;
    }
    final value = controller.value;
    if (!value.isInitialized) {
      return;
    }
    final track = widget.tracks[_index];
    final duration = value.duration.inMilliseconds / 1000;
    if (duration <= 0) {
      return;
    }
    final position = value.position.inMilliseconds / 1000;
    if (!force && position < 3) {
      return;
    }
    final finished = played || position / duration >= 0.95;

    // 本地进度：任何入口都记，保证下次能续播
    await _store.writeResumePosition(
      track.path,
      track.episodeIndex,
      position: position,
      duration: duration,
      played: finished,
    );

    // 媒体库条目另外同步服务端（「继续观看」列表、跨端一致）
    final client = _client;
    if (track.itemId <= 0 || client == null) {
      return;
    }
    try {
      await client.saveMediaProgress(
        itemId: track.itemId,
        position: position,
        duration: duration,
        episodeIndex: track.episodeIndex,
        played: finished,
      );
    } on AlistException {
      // 进度上报失败不打断播放
    }
  }

  // ---------------------------------------------------------------------------
  // 控制
  // ---------------------------------------------------------------------------

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (_locked) {
      return;
    }
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _toggleControls() {
    if (_locked) {
      _flash('屏幕已锁定，点左侧锁按钮解锁');
      return;
    }
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) {
      _scheduleHide();
    } else {
      _hideTimer?.cancel();
    }
  }

  void _flash(String text, {Glyph? glyph}) {
    _flashTimer?.cancel();
    setState(() {
      _flashText = text;
      _flashGlyph = glyph;
    });
    _flashTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) {
        setState(() => _flashText = null);
      }
    });
  }

  Future<void> _togglePlay() async {
    final controller = _controller;
    if (controller == null) {
      return;
    }
    final value = controller.value;
    if (value.isPlaying) {
      await controller.pause();
      unawaited(_saveProgress());
      setState(() => _controlsVisible = true);
      _hideTimer?.cancel();
    } else {
      if (value.isCompleted ||
          (value.duration > Duration.zero &&
              value.position >= value.duration)) {
        await controller.seekTo(Duration.zero);
        _completeGuard = false;
      }
      await controller.play();
      _scheduleHide();
    }
    setState(() {});
  }

  Future<void> _seekTo(Duration position) async {
    final controller = _controller;
    if (controller == null) {
      return;
    }
    final duration = controller.value.duration;
    final clamped = Duration(
      milliseconds: position.inMilliseconds
          .clamp(0, duration.inMilliseconds)
          .toInt(),
    );
    await controller.seekTo(clamped);
    _completeGuard = false;
    setState(() => _controlsVisible = true);
    _scheduleHide();
  }

  void _seekRelative(int seconds) {
    final controller = _controller;
    if (controller == null) {
      return;
    }
    final target = controller.value.position + Duration(seconds: seconds);
    unawaited(_seekTo(target));
    _flash(
      seconds > 0 ? '快进 ${seconds}s' : '快退 ${-seconds}s',
      glyph: seconds > 0 ? AppGlyphs.forward10 : AppGlyphs.replay10,
    );
  }

  Future<void> _setSpeed(double speed) async {
    _speed = speed;
    await _controller?.setPlaybackSpeed(speed);
    ref.read(preferencesProvider.notifier).setPlayerSpeed(speed);
    if (mounted) {
      setState(() {});
      _flash('${_speedLabel(speed)} 倍速', glyph: AppGlyphs.speed);
    }
  }

  /// 倍速弹层：循环点击只能「一格一格跳」，2x 要连点五次。
  /// 这里给出一整排档位直接选，并把选择写回偏好当默认值。
  Future<void> _showSpeedSheet() async {
    final picked = await showSheet<double>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SurfaceScope(
            level: SurfaceLevel.floatingOf(context.colorScheme),
            child: Card(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final speed in _speeds)
                    _SheetRow(
                      glyph: speed == _speed
                          ? AppGlyphs.check
                          : AppGlyphs.speed,
                      label:
                          '${_speedLabel(speed)}x'
                          '${speed == 1.0 ? '（原速）' : ''}',
                      onPressed: () => Navigator.of(sheetContext).pop(speed),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (picked != null) {
      await _setSpeed(picked);
    }
  }

  void _cycleSpeed() {
    final index = _speeds.indexOf(_speed);
    final next = _speeds[(index + 1) % _speeds.length];
    unawaited(_setSpeed(next));
  }

  void _cycleFit() {
    setState(() {
      _fit = _FitMode.values[(_fit.index + 1) % _FitMode.values.length];
    });
    _flash(switch (_fit) {
      _FitMode.contain => '适应屏幕',
      _FitMode.cover => '铺满裁剪',
      _FitMode.fill => '拉伸铺满',
    }, glyph: AppGlyphs.fit);
  }

  Future<void> _toggleFullscreen() async {
    final next = !_fullscreen;
    _orientationChanged = true;
    setState(() => _fullscreen = next);
    if (next) {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    _scheduleHide();
  }

  void _toggleLock() {
    setState(() {
      _locked = !_locked;
      _controlsVisible = !_locked;
    });
    if (_locked) {
      _hideTimer?.cancel();
      _flash('已锁定，点左侧锁按钮解锁');
    } else {
      _scheduleHide();
    }
  }

  // ---------------------------------------------------------------------------
  // 字幕
  // ---------------------------------------------------------------------------

  /// 选字幕：先问来源（云端 / 本地），再各自走流程。
  ///
  /// 单独拆出来是因为改动前这里只能选本地文件，而实际看片时字幕基本
  /// 都躺在网盘里同一目录，再导到手机上纯属折腾。
  Future<void> _chooseSubtitle() async {
    final source = await showSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SurfaceScope(
            level: SurfaceLevel.floatingOf(context.colorScheme),
            child: Card(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: ListView(
                shrinkWrap: true,
                children: [
                  _SheetRow(
                    glyph: AppGlyphs.folder,
                    label: '从云端选择字幕',
                    onPressed: () => Navigator.of(sheetContext).pop('cloud'),
                  ),
                  _SheetRow(
                    glyph: AppGlyphs.file,
                    label: '从本地选择文件',
                    onPressed: () => Navigator.of(sheetContext).pop('local'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (!mounted || source == null) {
      return;
    }
    if (source == 'cloud') {
      await _pickCloudSubtitle();
    } else {
      await _pickSubtitle();
    }
  }

  /// 从网盘里挑一条字幕：同名字幕自动匹配，或逐级浏览选。
  Future<void> _pickCloudSubtitle() async {
    final client = _client;
    if (client == null) {
      _flash('尚未登录，无法读取云端字幕', glyph: AppGlyphs.subtitles);
      return;
    }
    final track = widget.tracks[_index];
    final path = await pickCloudSubtitlePath(
      context,
      ref,
      directory: track.folder,
      fileName: track.fileName,
      onStatus: (text) {
        if (!mounted) {
          return;
        }
        setState(() => _subtitleLoading = text.isNotEmpty);
        if (text.isNotEmpty) {
          _flash(text, glyph: AppGlyphs.subtitles);
        }
      },
    );
    if (!mounted || path == null) {
      return;
    }
    await _loadCloudSubtitle(client, path);
  }

  /// 上次为这部片选过字幕的话，进入时自动重载，省得每次再选一次。
  Future<void> _restoreSubtitle(
    AlistClient client,
    PlaybackTrack track,
    int seq,
  ) async {
    final pick = _store.readSubtitlePick(track.path, track.episodeIndex);
    if (pick == null || seq != _switchSeq) {
      return;
    }
    if (pick['type'] == 'cloud') {
      await _loadCloudSubtitle(
        client,
        pick['path']!,
        silent: true,
        forTrack: track,
        guardSeq: seq,
      );
      return;
    }
    if (pick['type'] != 'local') {
      return;
    }
    try {
      final file = File(pick['path']!);
      if (!await file.exists()) {
        return;
      }
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty || !mounted || seq != _switchSeq) {
        return;
      }
      final name = file.uri.pathSegments.isNotEmpty
          ? file.uri.pathSegments.last
          : '字幕';
      final parsed = SubtitleTrack.parseBytes(bytes, name: name);
      if (parsed.isEmpty || !mounted || seq != _switchSeq) {
        return;
      }
      setState(() {
        _subtitle = parsed;
        _subtitleEnabled = true;
        _subtitleOffset = Duration.zero;
        _subtitleScale = 1.0;
      });
    } on Object {
      // 记住的本地文件不在了 / 读失败：静默放弃，不打扰
    }
  }

  Future<void> _loadCloudSubtitle(
    AlistClient client,
    String path, {
    bool silent = false,
    PlaybackTrack? forTrack,
    int? guardSeq,
  }) async {
    if (!silent) {
      setState(() => _subtitleLoading = true);
    }
    try {
      final track = await loadSubtitleFromCloud(client, path);
      if (!mounted || (guardSeq != null && guardSeq != _switchSeq)) {
        return;
      }
      if (track == null) {
        setState(() => _subtitleLoading = false);
        if (!silent) {
          _flash('没有解析到字幕内容（SRT / VTT / ASS）', glyph: AppGlyphs.subtitles);
        }
        return;
      }
      setState(() {
        _subtitle = track;
        _subtitleEnabled = true;
        _subtitleOffset = Duration.zero;
        _subtitleScale = 1.0;
        _subtitleLoading = false;
      });
      // 记住这次选择，下次进入同一部片自动重载
      final target = forTrack ?? widget.tracks[_index];
      await _store.writeSubtitlePick(
        target.path,
        target.episodeIndex,
        type: 'cloud',
        pickPath: path,
      );
      if (!silent) {
        _flash('已载入字幕 · ${track.cues.length} 条', glyph: AppGlyphs.subtitles);
      }
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _subtitleLoading = false);
      if (!silent) {
        _flash('载入字幕失败：$error', glyph: AppGlyphs.subtitles);
      }
    }
  }

  Future<void> _pickSubtitle() async {
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: '选择字幕文件',
        type: FileType.custom,
        allowedExtensions: const ['srt', 'vtt', 'ass', 'ssa'],
      );
      if (file == null) {
        return;
      }
      var bytes = await file.readAsBytes();
      if (bytes.isEmpty && file.path != null) {
        bytes = await File(file.path!).readAsBytes();
      }
      if (bytes.isEmpty) {
        _flash('读取字幕失败', glyph: AppGlyphs.subtitles);
        return;
      }
      final track = SubtitleTrack.parseBytes(bytes, name: file.name);
      if (track.isEmpty) {
        _flash('没有解析到字幕内容（SRT / VTT / ASS）', glyph: AppGlyphs.subtitles);
        return;
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _subtitle = track;
        _subtitleEnabled = true;
        _subtitleOffset = Duration.zero;
        _subtitleScale = 1.0;
      });
      // 记住本地文件，下次进入同一部片尝试自动重载（文件被删就忽略）
      final localPath = file.path;
      if (localPath != null && localPath.isNotEmpty) {
        final target = widget.tracks[_index];
        await _store.writeSubtitlePick(
          target.path,
          target.episodeIndex,
          type: 'local',
          pickPath: localPath,
        );
      }
      _flash('已载入字幕 · ${track.cues.length} 条', glyph: AppGlyphs.subtitles);
    } on Object catch (error) {
      _flash('载入字幕失败：$error', glyph: AppGlyphs.subtitles);
    }
  }

  Future<void> _showSubtitleSheet() async {
    final action = await showSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SurfaceScope(
            level: SurfaceLevel.floatingOf(context.colorScheme),
            child: Card(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: ListView(
                shrinkWrap: true,
                children: [
                  _SheetRow(
                    glyph: AppGlyphs.subtitles,
                    label: _subtitle == null
                        ? '载入字幕（云端 / 本地）'
                        : '更换字幕（云端 / 本地）',
                    onPressed: () => Navigator.of(sheetContext).pop('pick'),
                  ),
                  if (_subtitle == null)
                    _SheetRow(
                      glyph: AppGlyphs.palette,
                      label: '字幕样式（字号 / 颜色 / 位置）',
                      onPressed: () => Navigator.of(sheetContext).pop('style'),
                    ),
                  if (_subtitle != null) ...[
                    _SheetRow(
                      glyph: AppGlyphs.text,
                      label: '当前字幕：${_subtitle!.name}',
                      onPressed: () => Navigator.of(sheetContext).pop(),
                    ),
                    _SheetRow(
                      glyph: AppGlyphs.check,
                      label: _subtitleEnabled ? '关闭字幕' : '开启字幕',
                      onPressed: () => Navigator.of(sheetContext).pop('toggle'),
                    ),
                    _SheetRow(
                      glyph: AppGlyphs.replay10,
                      label: '字幕延迟 -0.5s（当前 ${_offsetLabel()}）',
                      onPressed: () => Navigator.of(sheetContext).pop('minus'),
                    ),
                    _SheetRow(
                      glyph: AppGlyphs.forward10,
                      label: '字幕提前 +0.5s（当前 ${_offsetLabel()}）',
                      onPressed: () => Navigator.of(sheetContext).pop('plus'),
                    ),
                    _SheetRow(
                      glyph: AppGlyphs.speed,
                      label: '字幕时间轴缩放（当前 ${_scaleLabel()}）',
                      onPressed: () => Navigator.of(sheetContext).pop('scale'),
                    ),
                    _SheetRow(
                      glyph: AppGlyphs.refresh,
                      label: '重置字幕时间轴',
                      onPressed: () => Navigator.of(sheetContext).pop('reset'),
                    ),
                    _SheetRow(
                      glyph: AppGlyphs.palette,
                      label: '字幕样式（字号 / 颜色 / 位置）',
                      onPressed: () => Navigator.of(sheetContext).pop('style'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (!mounted) {
      return;
    }
    switch (action) {
      case 'pick':
        await _chooseSubtitle();
        break;
      case 'toggle':
        setState(() => _subtitleEnabled = !_subtitleEnabled);
        break;
      case 'minus':
        setState(() => _subtitleOffset -= const Duration(milliseconds: 500));
        break;
      case 'plus':
        setState(() => _subtitleOffset += const Duration(milliseconds: 500));
        break;
      case 'reset':
        setState(() {
          _subtitleOffset = Duration.zero;
          _subtitleScale = 1.0;
        });
        break;
      case 'scale':
        await _showSubtitleScaleSheet();
        break;
      case 'style':
        await _editSubtitleStyle();
        break;
    }
  }

  String _offsetLabel() {
    final ms = _subtitleOffset.inMilliseconds;
    if (ms == 0) {
      return '0.0s';
    }
    return '${ms > 0 ? '+' : ''}${(ms / 1000).toStringAsFixed(1)}s';
  }

  String _scaleLabel() {
    if ((_subtitleScale - 1.0).abs() < 0.00005) {
      return '×1.0000（关闭）';
    }
    return '×${_subtitleScale.toStringAsFixed(4)}';
  }

  /// 字幕时间轴缩放。
  ///
  /// 场景：字幕按某个帧率排、视频是另一个帧率，越往后错得越多（固定延迟
  /// 修不了）。这是各播放器通用的做法 —— mpv 的 `--sub-speed`，
  /// 例如「按 23.976 排的字幕放到 25fps 视频」用 `25/23.976`。
  Future<void> _showSubtitleScaleSheet() async {
    final presets = <({String label, double value})>[
      (label: '关闭缩放（×1.0000）', value: 1.0),
      (label: '字幕按 23.976 fps 排 · 视频 25 fps（×1.0427）', value: 25 / 23.976),
      (label: '字幕按 25 fps 排 · 视频 23.976 fps（×0.9590）', value: 23.976 / 25),
      (label: '字幕按 24 fps 排 · 视频 25 fps（×1.0417）', value: 25 / 24),
      (label: '字幕按 25 fps 排 · 视频 24 fps（×0.9600）', value: 24 / 25),
      (label: '字幕按 23.976 fps 排 · 视频 24 fps（×1.0010）', value: 24 / 23.976),
      (label: '字幕按 24 fps 排 · 视频 23.976 fps（×0.9990）', value: 23.976 / 24),
    ];
    final picked = await showSheet<double>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SurfaceScope(
            level: SurfaceLevel.floatingOf(context.colorScheme),
            child: Card(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: ListView(
                shrinkWrap: true,
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(14, 8, 14, 10),
                    child: Text(
                      '越播越偏（前后差得越来越多）是帧率错位，选对应档位即可；'
                      '只是整体差固定几秒，用「字幕延迟/提前」调。',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                  for (final preset in presets)
                    _SheetRow(
                      glyph:
                          ((_subtitleScale - preset.value).abs() < 0.00005)
                          ? AppGlyphs.check
                          : AppGlyphs.speed,
                      label: preset.label,
                      onPressed: () =>
                          Navigator.of(sheetContext).pop(preset.value),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (picked != null && mounted) {
      setState(() => _subtitleScale = picked);
      _flash('字幕缩放 ${_scaleLabel()}', glyph: AppGlyphs.speed);
    }
  }

  // ---------------------------------------------------------------------------
  // 选集
  // ---------------------------------------------------------------------------

  Future<void> _showPlaylist() async {
    if (widget.tracks.length <= 1) {
      return;
    }
    final selected = await showSheet<int>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SurfaceScope(
            level: SurfaceLevel.floatingOf(context.colorScheme),
            child: Card(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: widget.tracks.length,
                separatorBuilder: (_, _) => const SizedBox(height: 1),
                itemBuilder: (context, index) {
                  final track = widget.tracks[index];
                  return PressRegion(
                    onTap: () => Navigator.of(sheetContext).pop(index),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 11,
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 28,
                            child: Text(
                              '${index + 1}',
                              style: AppTextStyle.caption1
                                  .of(context)
                                  .copyWith(
                                    color: index == _index
                                        ? context.colorScheme.primary
                                        : context.colorScheme.onSurfaceVariant,
                                  ),
                            ),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  track.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: context.listTitleStyle,
                                ),
                                if (track.subtitle.isNotEmpty)
                                  Text(
                                    track.subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: context.listCaptionStyle,
                                  ),
                              ],
                            ),
                          ),
                          if (index == _index)
                            GlyphIcon(
                              AppGlyphs.play,
                              size: 15,
                              color: context.colorScheme.primary,
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    if (selected != null && selected != _index && mounted) {
      await _playIndex(selected);
    }
  }

  // ---------------------------------------------------------------------------
  // 手势
  // ---------------------------------------------------------------------------

  void _handleDoubleTap(Size size) {
    if (!_gestures) {
      _toggleControls();
      return;
    }
    final position = _lastDoubleTapPosition;
    if (position == null) {
      return;
    }
    if (position.dx < size.width / 2) {
      _seekRelative(-10);
    } else {
      _seekRelative(10);
    }
  }

  Offset? _lastDoubleTapPosition;

  void _onPanStart(DragStartDetails details) {
    // 锁定时只允许「解锁」一件事：画面上的滑动一律不响应，
    // 免得误触调亮度 / 音量后又盖上一层提示
    if (!_gestures || _locked) {
      return;
    }
    _panMode = _PanMode.none;
    _panAccum = Offset.zero;
    _panStartPosition = _controller?.value.position ?? Duration.zero;
    _panStartVolume = _volume;
    _panStartDim = _dim;
    _panSeekTarget = _panStartPosition.inMilliseconds / 1000;
  }

  void _onPanUpdate(DragUpdateDetails details, Size size) {
    if (!_gestures || _locked) {
      return;
    }
    _panAccum += details.delta;
    if (_panMode == _PanMode.none) {
      if (_panAccum.distance < 10) {
        return;
      }
      if (_panAccum.dx.abs() > _panAccum.dy.abs()) {
        _panMode = _PanMode.seek;
        setState(() => _controlsVisible = true);
      } else {
        _panMode = details.localPosition.dx > size.width / 2
            ? _PanMode.volume
            : _PanMode.dim;
      }
    }
    switch (_panMode) {
      case _PanMode.seek:
        final duration = _controller?.value.duration.inMilliseconds ?? 0;
        if (duration <= 0) {
          return;
        }
        final delta = _panAccum.dx / size.width * duration / 1000;
        final target = (_panStartPosition.inMilliseconds / 1000 + delta).clamp(
          0.0,
          duration / 1000,
        );
        setState(() => _panSeekTarget = target);
      case _PanMode.volume:
        final next = (_panStartVolume - _panAccum.dy / size.height).clamp(
          0.0,
          1.0,
        );
        _volume = next;
        unawaited(_controller?.setVolume(next));
        if (!_volumeHudVisible) {
          _showVolumeHud();
        }
        setState(() {});
      case _PanMode.dim:
        final next = (_panStartDim + _panAccum.dy / size.height).clamp(
          0.0,
          0.75,
        );
        // 每次移动都续命：手指还在滑时提示条必须跟着走
        if (!_dimHudVisible) {
          _showDimHud();
        }
        setState(() => _dim = next);
      case _PanMode.none:
        break;
    }
  }

  void _onPanEnd() {
    if (_panMode == _PanMode.seek) {
      unawaited(
        _seekTo(Duration(milliseconds: (_panSeekTarget * 1000).round())),
      );
    } else if (_panMode == _PanMode.volume) {
      _showVolumeHud();
    }
    if (_panMode == _PanMode.dim) {
      // 松手后再挂一次计时器：最后一下移动可能刚好到顶/到底没触发续命
      _showDimHud();
    }
    _panMode = _PanMode.none;
    setState(() {});
    _scheduleHide();
  }

  /// 亮度提示条显示 / 续命，松手 800ms 后自动收起。
  ///
  /// 单独一条计时器，不复用 `_flash`：两者生命周期不同 ——
  /// 提示条要跟着手指一直亮着，`_flash` 是定长 900ms 的一次性反馈。
  void _showDimHud() {
    _dimHudTimer?.cancel();
    _dimHudVisible = true;
    _dimHudTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted && _dimHudVisible) {
        setState(() => _dimHudVisible = false);
      }
    });
  }

  /// 音量提示条：和亮度同一套生命周期，只是各管各的计时器。
  void _showVolumeHud() {
    _volumeHudTimer?.cancel();
    _volumeHudVisible = true;
    _volumeHudTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted && _volumeHudVisible) {
        setState(() => _volumeHudVisible = false);
      }
    });
  }

  // ---------------------------------------------------------------------------
  // UI
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          unawaited(_saveProgress(force: true));
        }
      },
      child: Surface(
        color: const Color(0xFF000000),
        textStyle: AppTextStyle.subheadline
            .of(context)
            .copyWith(
              color: const Color(0xFFFFFFFF),
              decoration: TextDecoration.none,
            ),
        child: ListenableBuilder(
          listenable: controller ?? _fallbackTick,
          builder: (context, _) => _build(context, controller?.value),
        ),
      ),
    );
  }

  Widget _build(BuildContext context, VideoPlayerValue? value) {
    final size = MediaQuery.sizeOf(context);
    final position = _panMode == _PanMode.seek
        ? Duration(milliseconds: (_panSeekTarget * 1000).round())
        : _seekingActive
        ? Duration(milliseconds: (_seeking * 1000).round())
        : (value?.position ?? Duration.zero);
    final duration = value?.duration ?? Duration.zero;
    final cue = _subtitleEnabled && _subtitle != null
        ? _subtitle!.textAt(
            position,
            offset: _subtitleOffset,
            scale: _subtitleScale,
          )
        : '';

    return Stack(
      fit: StackFit.expand,
      children: [
        _background(value),
        if (_dim > 0)
          Positioned.fill(
            child: IgnorePointer(
              child: ColoredBox(
                color: const Color(0xFF000000).withValues(alpha: _dim),
              ),
            ),
          ),
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _toggleControls,
            onDoubleTapDown: (details) =>
                _lastDoubleTapPosition = details.localPosition,
            onDoubleTap: () => _handleDoubleTap(size),
            onPanStart: _onPanStart,
            onPanUpdate: (details) => _onPanUpdate(details, size),
            onPanEnd: (_) => _onPanEnd(),
            child: const SizedBox.expand(),
          ),
        ),
        if (cue.isNotEmpty && !_locked) _subtitleLayer(cue, value),
        if (_panMode == _PanMode.seek) _seekHud(position, duration),
        if (_volumeHudVisible) _volumeHud(),
        if (_dimHudVisible) _dimHud(),
        if (_loading) _loadingLayer(),
        // 控制层先挂、错误层后挂：播放失败时也必须能锁定 / 解锁，
        // 否则错误浮层会把解锁入口压住，用户只能杀进程退出。
        if (!_locked) _topBar(value),
        if (!_locked && _error.isEmpty) ...[
          _centerPlayButton(value),
          _bottomBar(value, position, duration),
        ],
        if (_error.isNotEmpty) _errorLayer(),
        // 锁按钮放在最后：任何浮层（错误 / 提示）都不能把它压住，
        // 否则锁定态又没有出口。
        _lockButton(),
        if (_flashText != null) _flashLayer(),
      ],
    );
  }

  Widget _background(VideoPlayerValue? value) {
    final controller = _controller;
    if (widget.isAudio) {
      return _audioBackground();
    }
    if (controller == null || value == null || !value.isInitialized) {
      return const ColoredBox(color: Color(0xFF000000));
    }
    final videoSize = value.size;
    final width = videoSize.width > 0 ? videoSize.width : 1920.0;
    final height = videoSize.height > 0 ? videoSize.height : 1080.0;
    final player = SizedBox(
      width: width,
      height: height,
      child: VideoPlayer(controller),
    );
    return switch (_fit) {
      _FitMode.contain => Center(
        child: AspectRatio(
          aspectRatio: value.aspectRatio <= 0 ? 16 / 9 : value.aspectRatio,
          child: VideoPlayer(controller),
        ),
      ),
      _FitMode.cover => SizedBox.expand(
        child: FittedBox(fit: BoxFit.cover, child: player),
      ),
      _FitMode.fill => SizedBox.expand(
        child: FittedBox(fit: BoxFit.fill, child: player),
      ),
    };
  }

  Widget _audioBackground() {
    final cover = widget.cover.isNotEmpty
        ? widget.cover
        : widget.tracks[_index].cover;
    final colorScheme = context.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(colorScheme.primary, const Color(0xFF000000), 0.35)!,
            const Color(0xFF0B0D12),
          ],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 210,
              height: 210,
              decoration: ShapeDecoration(
                color: const Color(0x22FFFFFF),
                shape: AppShape.all(28),
                shadows: const [
                  BoxShadow(
                    color: Color(0x66000000),
                    blurRadius: 36,
                    offset: Offset(0, 16),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: cover.isEmpty
                  ? Center(
                      child: GlyphIcon(
                        AppGlyphs.audio,
                        size: 64,
                        color: const Color(0xCCFFFFFF),
                      ),
                    )
                  : Image.network(
                      cover,
                      headers: _imageHeadersFor(cover),
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Center(
                        child: GlyphIcon(
                          AppGlyphs.audio,
                          size: 64,
                          color: const Color(0xCCFFFFFF),
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 26),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Text(
                widget.tracks[_index].title,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Color(0xFFFFFFFF),
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (widget.artist.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                widget.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Color(0xB3FFFFFF), fontSize: 13),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _topBar(VideoPlayerValue? value) {
    final track = widget.tracks[_index];
    return Positioned(
      left: 0,
      right: 0,
      top: 0,
      child: AnimatedOpacity(
        opacity: _controlsVisible ? 1 : 0,
        duration: const Duration(milliseconds: 200),
        child: IgnorePointer(
          ignoring: !_controlsVisible,
          child: AnimatedSlide(
            offset: _controlsVisible ? Offset.zero : const Offset(0, -0.08),
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            child: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xB3000000), Color(0x00000000)],
                ),
              ),
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 6, 8, 18),
                  child: Row(
                    children: [
                      _PlayerIconButton(
                        glyph: AppGlyphs.arrowBack,
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xFFFFFFFF),
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (track.subtitle.isNotEmpty ||
                                widget.artist.isNotEmpty)
                              Text(
                                track.subtitle.isNotEmpty
                                    ? track.subtitle
                                    : widget.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0x99FFFFFF),
                                  fontSize: 11,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (_freeData != null)
                        FreeDataPill(report: _freeData!, onDark: true),
                      if (_usingTranscode && _profile.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.symmetric(horizontal: 4),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: const ShapeDecoration(
                            color: Color(0x4DFFFFFF),
                            shape: AppShape.full,
                          ),
                          child: Text(
                            '转码 $_profile',
                            style: const TextStyle(
                              color: Color(0xE6FFFFFF),
                              fontSize: 10,
                            ),
                          ),
                        ),
                      if (_subtitle != null || !widget.isAudio)
                        _subtitleLoading
                            ? const SizedBox(
                                width: 34,
                                height: 40,
                                child: Center(
                                  child: ActivityIndicator(size: 16),
                                ),
                              )
                            : _PlayerIconButton(
                                glyph: AppGlyphs.subtitles,
                                active: _subtitleEnabled && _subtitle != null,
                                onPressed: _showSubtitleSheet,
                              ),
                      if (widget.tracks.length > 1)
                        _PlayerIconButton(
                          glyph: AppGlyphs.queue,
                          onPressed: _showPlaylist,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _centerPlayButton(VideoPlayerValue? value) {
    if (value == null ||
        !value.isInitialized ||
        _loading ||
        _error.isNotEmpty) {
      return const SizedBox.shrink();
    }
    final playing = value.isPlaying;
    return Center(
      child: AnimatedOpacity(
        opacity: _controlsVisible ? 1 : 0,
        duration: const Duration(milliseconds: 180),
        child: IgnorePointer(
          ignoring: !_controlsVisible,
          child: PressRegion(
            onTap: () => unawaited(_togglePlay()),
            child: Container(
              width: 72,
              height: 72,
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: const Color(0x66000000),
                shape: AppShape.full,
              ),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                transitionBuilder: (child, animation) => ScaleTransition(
                  scale: animation,
                  child: FadeTransition(opacity: animation, child: child),
                ),
                child: GlyphIcon(
                  playing ? AppGlyphs.pause : AppGlyphs.play,
                  key: ValueKey(playing),
                  size: 30,
                  color: const Color(0xFFFFFFFF),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _bottomBar(
    VideoPlayerValue? value,
    Duration position,
    Duration duration,
  ) {
    final controller = _controller;
    final ready = controller != null && value != null && value.isInitialized;
    final total = duration.inMilliseconds / 1000;
    final current = position.inMilliseconds / 1000;
    final buffered = value?.buffered.isNotEmpty == true
        ? value!.buffered.last.end.inMilliseconds / 1000
        : current;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: AnimatedOpacity(
        opacity: _controlsVisible ? 1 : 0,
        duration: const Duration(milliseconds: 200),
        child: IgnorePointer(
          ignoring: !_controlsVisible,
          child: AnimatedSlide(
            offset: _controlsVisible ? Offset.zero : const Offset(0, 0.08),
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            child: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [Color(0xCC000000), Color(0x00000000)],
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 10),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Text(
                            formatMediaDuration(current.round()),
                            style: _timeStyle,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _SeekBar(
                              position: current,
                              duration: total,
                              buffered: buffered,
                              enabled: ready,
                              onChanged: (seconds) {
                                setState(() {
                                  _seeking = seconds;
                                  _seekingActive = true;
                                });
                              },
                              onChangeEnd: (seconds) {
                                setState(() => _seekingActive = false);
                                unawaited(
                                  _seekTo(
                                    Duration(
                                      milliseconds: (seconds * 1000).round(),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            formatMediaDuration(duration.inSeconds),
                            style: _timeStyle,
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          _PlayerIconButton(
                            glyph: AppGlyphs.skipPrevious,
                            size: 22,
                            onPressed: widget.tracks.length > 1
                                ? () => unawaited(_playIndex(_index - 1))
                                : null,
                          ),
                          _PlayerIconButton(
                            glyph: AppGlyphs.replay10,
                            size: 24,
                            onPressed: ready ? () => _seekRelative(-10) : null,
                          ),
                          _PlayerIconButton(
                            glyph: (value?.isPlaying ?? false)
                                ? AppGlyphs.pause
                                : AppGlyphs.play,
                            size: 30,
                            onPressed: ready
                                ? () => unawaited(_togglePlay())
                                : null,
                          ),
                          _PlayerIconButton(
                            glyph: AppGlyphs.forward10,
                            size: 24,
                            onPressed: ready ? () => _seekRelative(10) : null,
                          ),
                          _PlayerIconButton(
                            glyph: AppGlyphs.skipNext,
                            size: 22,
                            onPressed: widget.tracks.length > 1
                                ? () => unawaited(_playIndex(_index + 1))
                                : null,
                          ),
                          const Spacer(),
                          _PlayerTextButton(
                            label: '${_speedLabel(_speed)}x',
                            onPressed: _cycleSpeed,
                            onLongPress: _showSpeedSheet,
                          ),
                          if (!widget.isAudio)
                            _PlayerIconButton(
                              glyph: AppGlyphs.fit,
                              size: 20,
                              onPressed: _cycleFit,
                            ),
                          if (!widget.isAudio)
                            _PlayerIconButton(
                              glyph: _fullscreen
                                  ? AppGlyphs.fullscreenExit
                                  : AppGlyphs.fullscreen,
                              size: 20,
                              onPressed: () => unawaited(_toggleFullscreen()),
                            ),
                          if (widget.isAudio)
                            _PlayerIconButton(
                              glyph: _volume == 0
                                  ? AppGlyphs.volumeMute
                                  : AppGlyphs.volume,
                              size: 20,
                              onPressed: () {
                                setState(() {
                                  _volume = _volume == 0 ? 1 : 0;
                                });
                                unawaited(_controller?.setVolume(_volume));
                              },
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 侧边锁定 / 解锁按钮。
  ///
  /// 只挂一个锁图标是「点一下就锁」，但锁上之后它跟着控制条一起隐藏，
  /// 全屏又没别的可点 —— 用户就卡死在锁定态里了（改动前的实际表现）。
  /// 现在：
  /// - 锁定态常驻显示、带底色，和画面区分开，点它就是解锁；
  /// - 可以上下拖动换位置，不压字幕；
  /// - 未锁定时随控制条一起显隐，点一下即锁定。
  Widget _lockButton() {
    final visible = _locked || _controlsVisible;
    // 用 Align 直接挂在 Stack 上，不要包 Positioned.fill：
    // 满屏的锚点会把整块画面变成「可点区域」，把底下拖进度的手势全吃掉。
    return Align(
      alignment: Alignment(-0.92, _lockAnchor * 2 - 1),
      child: IgnorePointer(
        // 未锁定时跟着控制条一起淡出；锁定后常亮
        ignoring: !visible,
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: const Duration(milliseconds: 200),
          child: _LockHandle(
            locked: _locked,
            onTap: _toggleLock,
            onDrag: (dy) {
              setState(() {
                _lockAnchor = (_lockAnchor + dy).clamp(0.10, 0.90);
              });
            },
          ),
        ),
      ),
    );
  }

  Widget _loadingLayer() {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ActivityIndicator.page(),
          SizedBox(height: 12),
          Text(
            '正在准备播放…',
            style: TextStyle(color: Color(0xCCFFFFFF), fontSize: 13),
          ),
        ],
      ),
    );
  }

  Widget _errorLayer() {
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 32),
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 18),
        decoration: ShapeDecoration(
          color: const Color(0xCC1A1C22),
          shape: AppShape.all(20),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const GlyphIcon(
              AppGlyphs.close,
              size: 30,
              color: Color(0xFFFF7A7A),
            ),
            const SizedBox(height: 12),
            const Text(
              '播放失败',
              style: TextStyle(
                color: Color(0xFFFFFFFF),
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _error,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xB3FFFFFF), fontSize: 12),
            ),
            if (_errorDetail.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                _errorDetail,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0x66FFFFFF), fontSize: 10),
              ),
            ],
            if (!_usingTranscode && _transcodeHint.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                _transcodeHint == 'disabled'
                    ? '站点未开启转码'
                    : '转码提示：$_transcodeHint',
                style: const TextStyle(color: Color(0x80FFFFFF), fontSize: 11),
              ),
            ],
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                FilledButton(
                  onPressed: () => unawaited(_open(_index, forceDirect: true)),
                  child: const Text('用直链播放'),
                ),
                const SizedBox(width: 10),
                TextButton(
                  onPressed: () => unawaited(_open(_index)),
                  child: const Text('重试'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 按用户样式画一条字幕。
  ///
  /// 几个换算关系写清楚，避免以后调参数时踩回来：
  /// - 左右边距 = 用户设的 `marginX`，同时叠加安全区（竖屏刘海）；
  /// - 最大宽度 = 屏宽 × `maxWidthFactor`，再减去边距；
  /// - 距底部按屏高百分比存，控制条出现时自动上抬，免得被进度条压住。
  Widget _subtitleLayer(String cue, VideoPlayerValue? value) {
    final style = _subtitleStyle;
    final size = MediaQuery.sizeOf(context);
    final safe = style.respectSafeArea ? MediaQuery.paddingOf(context) : null;
    final horizontal = style.marginX + (safe?.left ?? 0) + (safe?.right ?? 0);
    final maxWidth = math.max(
      40.0,
      size.width * style.maxWidthFactor - horizontal,
    );
    // 控制条占了底部约 120dp，显示时把字幕抬上去，否则会被进度条切掉
    final lift = _controlsVisible ? 76.0 : 0.0;
    final bottom = style.bottomOffset + lift + (safe?.bottom ?? 0);

    return Positioned(
      left: style.marginX + (safe?.left ?? 0),
      right: style.marginX + (safe?.right ?? 0),
      bottom: bottom,
      child: IgnorePointer(
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Container(
              padding: style.background
                  ? const EdgeInsets.symmetric(horizontal: 10, vertical: 5)
                  : EdgeInsets.zero,
              decoration: style.background
                  ? ShapeDecoration(
                      color: style.backgroundColor,
                      shape: AppShape.all(8),
                    )
                  : null,
              child: Text(
                cue,
                textAlign: TextAlign.center,
                maxLines: style.doubleLine ? 2 : 1,
                overflow: TextOverflow.ellipsis,
                style: style.textStyle(context),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 字幕面板里的「字幕样式」入口：改一项重绘一次，关闭时存盘。
  Future<void> _editSubtitleStyle() async {
    final original = _subtitleStyle;
    await showSheet<void>(
      context: context,
      // 面板自己不持有状态：改样式就是改播放器状态（画面即预览），
      // 再用 notifySheet 让面板重建，避免两份真值打架。
      builder: (sheetContext) {
        late StateSetter notifySheet;
        return StatefulBuilder(
          builder: (innerContext, setSheetState) {
            notifySheet = setSheetState;
            return SubtitleStyleSheet(
              style: _subtitleStyle,
              onChanged: (next) {
                setState(() => _subtitleStyle = next);
                notifySheet(() {});
              },
            );
          },
        );
      },
    );
    if (!mounted) {
      return;
    }
    if (_subtitleStyle != original) {
      ref.read(preferencesProvider.notifier).setSubtitleStyle(_subtitleStyle);
      _flash('字幕样式已保存', glyph: AppGlyphs.subtitles);
    }
  }

  Widget _seekHud(Duration position, Duration duration) {
    return Center(
      child: _Hud(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              formatMediaDuration(position.inSeconds),
              style: const TextStyle(
                color: Color(0xFFFFFFFF),
                fontSize: 18,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                '/',
                style: TextStyle(color: Color(0x66FFFFFF), fontSize: 14),
              ),
            ),
            Text(
              formatMediaDuration(duration.inSeconds),
              style: const TextStyle(color: Color(0xB3FFFFFF), fontSize: 14),
            ),
          ],
        ),
      ),
    );
  }

  Widget _volumeHud() {
    return Center(
      child: _Hud(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GlyphIcon(
              _volume == 0 ? AppGlyphs.volumeMute : AppGlyphs.volume,
              size: 24,
              color: const Color(0xFFFFFFFF),
            ),
            const SizedBox(height: 8),
            SizedBox(width: 120, child: _HudBar(fraction: _volume)),
          ],
        ),
      ),
    );
  }

  Widget _dimHud() {
    return Center(
      child: _Hud(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const GlyphIcon(
              AppGlyphs.brightness,
              size: 24,
              color: Color(0xFFFFFFFF),
            ),
            const SizedBox(height: 8),
            SizedBox(width: 120, child: _HudBar(fraction: 1 - _dim / 0.75)),
          ],
        ),
      ),
    );
  }

  Widget _flashLayer() {
    return IgnorePointer(
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          decoration: ShapeDecoration(
            color: const Color(0xB3000000),
            shape: AppShape.full,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_flashGlyph != null) ...[
                GlyphIcon(
                  _flashGlyph!,
                  size: 18,
                  color: const Color(0xFFFFFFFF),
                ),
                const SizedBox(width: 8),
              ],
              Text(
                _flashText ?? '',
                style: const TextStyle(
                  color: Color(0xFFFFFFFF),
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static const _timeStyle = TextStyle(
    color: Color(0xCCFFFFFF),
    fontSize: 11,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  String _speedLabel(double speed) {
    if (speed == speed.roundToDouble()) {
      return speed.toStringAsFixed(1);
    }
    return speed.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');
  }
}

// -----------------------------------------------------------------------------
// 小部件
// -----------------------------------------------------------------------------

/// 锁定态的解锁手柄。
///
/// 手指按下时不算「点了」，只有没怎么移动就抬手才算点击 —— 否则
/// 想把它往下拖的时候会先触发一次解锁。锁定态可以拖；
/// 未锁定时拖动没有意义，直接透传点击。
class _LockHandle extends StatefulWidget {
  const _LockHandle({
    required this.locked,
    required this.onTap,
    required this.onDrag,
  });

  final bool locked;
  final VoidCallback onTap;

  /// 参数是相对屏幕高度的位移比例。
  final ValueChanged<double> onDrag;

  @override
  State<_LockHandle> createState() => _LockHandleState();
}

class _LockHandleState extends State<_LockHandle> {
  /// 本次按压累计位移（像素）。超过阈值就当成拖动，不再触发点击。
  var _travel = 0.0;
  var _dragging = false;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final height = math.max(1.0, constraints.maxHeight);
        final colorScheme = context.colorScheme;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) {
            _travel = 0;
            _dragging = false;
          },
          onTapUp: (_) {
            if (!_dragging) {
              widget.onTap();
            }
          },
          onTapCancel: () => _dragging = false,
          onPanUpdate: (details) {
            _travel += details.delta.distance;
            // 8dp 以内是手抖，超过就该按拖动处理
            if (!_dragging && _travel < 8) {
              return;
            }
            _dragging = true;
            if (widget.locked) {
              widget.onDrag(details.delta.dy / height);
            }
          },
          child: Container(
            width: 46,
            height: 46,
            margin: const EdgeInsets.symmetric(horizontal: 6),
            decoration: ShapeDecoration(
              color: widget.locked
                  ? const Color(0x99000000)
                  : const Color(0x40000000),
              shape: AppShape.circle,
            ),
            child: Center(
              child: GlyphIcon(
                AppGlyphs.lock,
                size: 22,
                color: widget.locked
                    ? colorScheme.primary
                    : const Color(0xCCFFFFFF),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PlayerIconButton extends StatelessWidget {
  const _PlayerIconButton({
    required this.glyph,
    this.onPressed,
    this.size = 20,
    this.active = false,
  });

  final Glyph glyph;
  final VoidCallback? onPressed;
  final double size;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final color = !enabled
        ? const Color(0x40FFFFFF)
        : active
        ? context.colorScheme.primary
        : const Color(0xE6FFFFFF);
    return PressRegion(
      onTap: onPressed,
      child: SizedBox(
        width: 34,
        height: 40,
        child: Center(
          child: GlyphIcon(glyph, size: size, color: color),
        ),
      ),
    );
  }
}

class _PlayerTextButton extends StatelessWidget {
  const _PlayerTextButton({
    required this.label,
    required this.onPressed,
    this.onLongPress,
  });

  final String label;
  final VoidCallback onPressed;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      // PressRegion 只有 onTap；倍速需要「点=循环、长按=选档」，
      // 长按交给外层，短按仍然走 PressRegion 的按压反馈。
      onLongPress: onLongPress,
      child: PressRegion(
        onTap: onPressed,
        child: Container(
          height: 32,
          constraints: const BoxConstraints(minWidth: 44),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(
            label,
            style: const TextStyle(
              color: Color(0xE6FFFFFF),
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

class _SeekBar extends StatefulWidget {
  const _SeekBar({
    required this.position,
    required this.duration,
    required this.buffered,
    required this.enabled,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final double position;
  final double duration;
  final double buffered;
  final bool enabled;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  State<_SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<_SeekBar> {
  var _dragging = false;
  var _dragValue = 0.0;

  double get _value =>
      _dragging ? _dragValue : (widget.duration <= 0 ? 0 : widget.position);

  double _secondsAt(double dx, double width) {
    if (width <= 0 || widget.duration <= 0) {
      return 0;
    }
    return (dx / width).clamp(0.0, 1.0) * widget.duration;
  }

  void _update(double dx, double width) {
    final seconds = _secondsAt(dx, width);
    setState(() {
      _dragging = true;
      _dragValue = seconds;
    });
    widget.onChanged(seconds);
  }

  @override
  Widget build(BuildContext context) {
    final accent = context.colorScheme.primary;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final fraction = widget.duration <= 0
            ? 0.0
            : (_value / widget.duration).clamp(0.0, 1.0);
        final buffered = widget.duration <= 0
            ? 0.0
            : (widget.buffered / widget.duration).clamp(0.0, 1.0);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: widget.enabled
              ? (details) {
                  _update(details.localPosition.dx, width);
                  widget.onChangeEnd(_dragValue);
                  setState(() => _dragging = false);
                }
              : null,
          onHorizontalDragStart: widget.enabled
              ? (details) => _update(details.localPosition.dx, width)
              : null,
          onHorizontalDragUpdate: widget.enabled
              ? (details) => _update(details.localPosition.dx, width)
              : null,
          onHorizontalDragEnd: widget.enabled
              ? (_) {
                  widget.onChangeEnd(_dragValue);
                  setState(() => _dragging = false);
                }
              : null,
          onHorizontalDragCancel: widget.enabled
              ? () => setState(() => _dragging = false)
              : null,
          child: SizedBox(
            height: 28,
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                Container(
                  height: 3,
                  decoration: BoxDecoration(
                    color: const Color(0x33FFFFFF),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                FractionallySizedBox(
                  widthFactor: buffered,
                  child: Container(
                    height: 3,
                    decoration: BoxDecoration(
                      color: const Color(0x66FFFFFF),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                FractionallySizedBox(
                  widthFactor: fraction,
                  child: Container(
                    height: 3,
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Positioned(
                  left: (fraction * width - (_dragging ? 8 : 6))
                      .clamp(0.0, math.max(0.0, width - 12))
                      .toDouble(),
                  child: Container(
                    width: _dragging ? 16 : 12,
                    height: _dragging ? 16 : 12,
                    decoration: BoxDecoration(
                      color: accent,
                      shape: BoxShape.circle,
                      boxShadow: const [
                        BoxShadow(color: Color(0x66000000), blurRadius: 4),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Hud extends StatelessWidget {
  const _Hud({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        decoration: ShapeDecoration(
          color: const Color(0xCC000000),
          shape: AppShape.all(14),
        ),
        child: child,
      ),
    );
  }
}

class _HudBar extends StatelessWidget {
  const _HudBar({required this.fraction});

  final double fraction;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 4,
      decoration: BoxDecoration(
        color: const Color(0x33FFFFFF),
        borderRadius: BorderRadius.circular(2),
      ),
      child: FractionallySizedBox(
        alignment: Alignment.centerLeft,
        widthFactor: fraction.clamp(0.0, 1.0),
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFFFFFFFF),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    );
  }
}

class _SheetRow extends StatelessWidget {
  const _SheetRow({
    required this.glyph,
    required this.label,
    required this.onPressed,
  });

  final Glyph glyph;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return PressRegion(
      onTap: onPressed,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            GlyphIcon(glyph, size: 18, color: context.colorScheme.primary),
            const SizedBox(width: 12),
            Expanded(child: Text(label, style: context.listTitleStyle)),
          ],
        ),
      ),
    );
  }
}
