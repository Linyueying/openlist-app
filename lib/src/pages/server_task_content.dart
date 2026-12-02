import '../api/alist_client.dart';

/// OpenList 在 TaskInfo.name 中拼接任务内容。只有匹配上游 GetName 格式时
/// 才把名称拆成来源和目标，旧版本或其他格式保留原有内容。
class ServerTaskContent {
  const ServerTaskContent(
    this.subject, {
    this.source,
    this.destination,
    this.entry,
    this.operation,
  });

  final String subject;
  final String? source;
  final String? destination;
  final String? entry;
  final String? operation;

  static final _transfer = RegExp(
    r'^(copy|move|merge|transfer) \[([^\]]*)\]\((.*?)\) to \[([^\]]*)\]\((.*)\)$',
    dotAll: true,
  );
  static final _upload = RegExp(
    r'^upload (.+) to \[([^\]]*)\]\((.*)\)$',
    dotAll: true,
  );
  static final _streamUpload = RegExp(
    r'^upload \[([^\]]*)\]\((.*?)\) to \[([^\]]*)\]\((.*)\)$',
    dotAll: true,
  );
  static final _download = RegExp(r'^download (.+) to \((.*)\)$', dotAll: true);
  static final _archive = RegExp(
    r'^decompress \[([^\]]*)\]\((.*?)\)\[([^\]]*)\] to \[([^\]]*)\]\((.*)\)$',
    dotAll: true,
  );
  static final _seedCount = RegExp(r'^(\d+) files$');

  factory ServerTaskContent.fromTask(AlistTask task) {
    final name = task.name.trim();
    switch (task.kind) {
      case 'copy':
      case 'move':
      case 'offline_download_transfer':
        final transfer = _transfer.firstMatch(name);
        if (transfer != null) {
          return ServerTaskContent(
            _basename(transfer[3]!) ?? transfer[2]!,
            source: _location(transfer[2]!, transfer[3]!),
            destination: _location(transfer[4]!, transfer[5]!),
            operation: transfer[1] == 'merge' ? '合并复制' : null,
          );
        }
        if (task.kind == 'offline_download_transfer') {
          final upload = _streamUpload.firstMatch(name);
          if (upload != null) {
            return ServerTaskContent(
              _basename(upload[1]!) ?? upload[1]!,
              source: _safeSource(upload[2]!),
              destination: _location(upload[3]!, upload[4]!),
            );
          }
        }
      case 'upload':
      case 'decompress_upload':
        final upload = _upload.firstMatch(name);
        if (upload != null) {
          return ServerTaskContent(
            upload[1]!,
            destination: _location(upload[2]!, upload[3]!),
          );
        }
      case 'offline_download':
        final download = _download.firstMatch(name);
        final source = download?[1] ?? name;
        if (download != null || _isDownloadUrl(source)) {
          return ServerTaskContent(
            _downloadSubject(source),
            source: _safeSource(source),
            destination: download?[2],
          );
        }
      case 'decompress':
        final archive = _archive.firstMatch(_safeName(task));
        if (archive != null) {
          return ServerTaskContent(
            _basename(archive[2]!) ?? archive[1]!,
            source: _location(archive[1]!, archive[2]!),
            destination: _location(archive[4]!, archive[5]!),
            entry: archive[3],
          );
        }
      case 'seed_generate':
        const prefix = 'generate seed for ';
        if (name.startsWith(prefix)) {
          final subject = name.substring(prefix.length);
          final count = _seedCount.firstMatch(subject);
          return ServerTaskContent(count == null ? subject : '${count[1]} 个文件');
        }
    }
    return ServerTaskContent(_safeName(task));
  }

  /// 原始名称里的解压密码、签名和访问凭据不进入详情展示。
  static String serverName(AlistTask task) {
    final name = _safeName(task);
    if (task.kind == 'offline_download') {
      final download = _download.firstMatch(name);
      if (download != null) {
        return 'download ${_safeSource(download[1]!)} to (${download[2]})';
      }
      if (_isDownloadUrl(name)) {
        return _safeSource(name);
      }
    }
    if (task.kind == 'offline_download_transfer') {
      final upload = _streamUpload.firstMatch(name);
      if (upload != null) {
        return 'upload [${upload[1]}](${_safeSource(upload[2]!)}) '
            'to [${upload[3]}](${upload[4]})';
      }
    }
    return name;
  }

  static String _safeName(AlistTask task) {
    final name = task.name.trim();
    if (task.kind == 'decompress') {
      final password = name.indexOf(' with password <');
      return password < 0 ? name : name.substring(0, password);
    }
    return name;
  }

  static String _location(String mount, String path) =>
      [if (mount.isNotEmpty) mount, if (path.isNotEmpty) path].join(' · ');

  static String? _basename(String path) {
    final parts = path.split('/').where((part) => part.isNotEmpty);
    return parts.isEmpty ? null : parts.last;
  }

  static bool _isDownloadUrl(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
        (uri.scheme == 'magnet' || (uri.hasScheme && uri.host.isNotEmpty));
  }

  static String _downloadSubject(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null) {
      return '';
    }
    if (uri.scheme == 'magnet') {
      return uri.queryParameters['dn']?.trim().isNotEmpty == true
          ? uri.queryParameters['dn']!
          : '磁力链接';
    }
    if (uri.host.isEmpty) {
      return '';
    }
    return _basename(uri.pathSegments.join('/')) ?? uri.host;
  }

  static String _safeSource(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null) {
      return value;
    }
    if (uri.scheme == 'magnet') {
      return [
        '磁力链接',
        if (uri.queryParameters['xt'] case final String topic) topic,
      ].join(' · ');
    }
    if (uri.host.isEmpty) {
      return value;
    }
    // 签名和访问凭据通常在 query、fragment 或 userInfo 中。
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      pathSegments: uri.pathSegments,
    ).toString();
  }
}
