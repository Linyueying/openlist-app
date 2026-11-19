import 'alist_client.dart';

/// 服务端转码：`/api/fs/transcode/play` 与 `/tc/{job}/{token}/*`。
///
/// 为什么需要它：`video_player` 在 Android 上走 ExoPlayer，
/// MKV 容器、HEVC 编码、DTS/AC3 音轨都可能直接黑屏或没声音。
/// 服务端转码会把源文件实时切成 HLS（m3u8 + ts 分片），
/// 客户端只要把 `master_url` 丢给播放器就行 —— ExoPlayer 原生支持 HLS。
///
/// 判断「要不要转」的逻辑在服务端（`transcode.Decide`，看文件名与大小），
/// 客户端不要自己猜：先问一次，`transcode: false` 就走直链，
/// 这样服务端调了策略客户端不用跟着改。
extension TranscodeApi on AlistClient {
  /// 申请播放：服务端决定直出还是转码。
  ///
  /// - `transcode: true` → 用 [TranscodeResult.masterUrl] 播放
  /// - `transcode: false` → 用直链播放（`reason` 说明原因：
  ///   `disabled` 表示站点没开转码，`no_need` 表示文件本来就兼容）
  Future<TranscodeResult> transcodePlay({required String path}) async {
    final data = await request(
      'POST',
      '/api/fs/transcode/play',
      body: {'path': path},
    );
    final map = data is Map
        ? data.cast<String, dynamic>()
        : <String, dynamic>{};
    final needTranscode = map['transcode'] as bool? ?? false;
    final rawMaster = '${map['master_url'] ?? ''}';
    return TranscodeResult(
      transcode: needTranscode,
      reason: '${map['reason'] ?? ''}',
      jobId: '${map['job_id'] ?? ''}',
      // master_url 是服务端拼好的绝对地址（跟随请求 Host），
      // 但反代改写过 Host 时可能是相对路径，这里统一过一遍 resolveUrl
      masterUrl: rawMaster.isEmpty ? '' : resolveUrl(rawMaster),
      profile: '${map['profile'] ?? ''}',
    );
  }

  /// 转码队列里的 worker 列表（管理员）。
  Future<List<TranscodeWorker>> listTranscodeWorkers() async {
    final data = await request('GET', '/api/admin/transcode/workers');
    return data is List
        ? [
            for (final item in data.whereType<Map<dynamic, dynamic>>())
              TranscodeWorker.fromJson(item.cast<String, dynamic>()),
          ]
        : const <TranscodeWorker>[];
  }

  /// 转码任务列表（管理员）。
  Future<List<TranscodeJobInfo>> listTranscodeJobs() async {
    final data = await request('GET', '/api/admin/transcode/jobs');
    return data is List
        ? [
            for (final item in data.whereType<Map<dynamic, dynamic>>())
              TranscodeJobInfo.fromJson(item.cast<String, dynamic>()),
          ]
        : const <TranscodeJobInfo>[];
  }

  /// 取消一个转码任务（管理员）。
  Future<void> cancelTranscodeJob(String jobId) async {
    await request('POST', '/api/admin/transcode/cancel', body: {'job_id': jobId});
  }
}

/// `transcode/play` 的返回。
class TranscodeResult {
  const TranscodeResult({
    required this.transcode,
    required this.reason,
    required this.jobId,
    required this.masterUrl,
    required this.profile,
  });

  final bool transcode;

  /// `disabled` / `no_need` / 其它服务端说明。
  final String reason;
  final String jobId;

  /// HLS master playlist 地址，`transcode == true` 时才有值。
  final String masterUrl;

  /// 选中的转码档位名，例如 `720p`。
  final String profile;

  /// 可以交给播放器的 HLS 地址。
  bool get hasStream => transcode && masterUrl.isNotEmpty;

  /// 站点没开启转码。
  bool get isDisabled => !transcode && reason == 'disabled';

  /// 文件本来就兼容，不需要转。
  bool get noNeed => !transcode && reason == 'no_need';

  static const unavailable = TranscodeResult(
    transcode: false,
    reason: 'disabled',
    jobId: '',
    masterUrl: '',
    profile: '',
  );
}

/// 转码 worker 节点。
class TranscodeWorker {
  const TranscodeWorker({
    required this.id,
    required this.name,
    required this.online,
    required this.busy,
    required this.capacity,
  });

  factory TranscodeWorker.fromJson(Map<String, dynamic> json) =>
      TranscodeWorker(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? json['id'] ?? ''}',
        online: json['online'] as bool? ?? false,
        busy: (json['busy'] as num?)?.toInt() ?? 0,
        capacity: (json['capacity'] as num?)?.toInt() ?? 0,
      );

  final String id;
  final String name;
  final bool online;
  final int busy;
  final int capacity;

  String get loadLabel => capacity > 0 ? '$busy / $capacity' : '$busy';
}

/// 一个转码任务。
class TranscodeJobInfo {
  const TranscodeJobInfo({
    required this.id,
    required this.path,
    required this.state,
    required this.profile,
    required this.owner,
  });

  factory TranscodeJobInfo.fromJson(Map<String, dynamic> json) =>
      TranscodeJobInfo(
        id: '${json['id'] ?? json['job_id'] ?? ''}',
        path: '${json['path'] ?? ''}',
        state: '${json['state'] ?? ''}',
        profile: '${json['profile'] ?? ''}',
        owner: '${json['owner'] ?? json['owner_id'] ?? ''}',
      );

  final String id;
  final String path;
  final String state;
  final String profile;
  final String owner;

  String get name {
    final parts = path.split('/').where((s) => s.isNotEmpty);
    return parts.isEmpty ? path : parts.last;
  }

  String get stateLabel => switch (state) {
    'running' => '转码中',
    'queued' => '排队中',
    'done' || 'completed' => '已完成',
    'canceled' => '已取消',
    'failed' => '失败',
    _ => state,
  };
}
