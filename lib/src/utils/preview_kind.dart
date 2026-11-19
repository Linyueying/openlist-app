import '../api/alist_client.dart';

/// 文件详情页用哪种预览器。
enum PreviewKind {
  image,
  video,
  audio,
  pdf,
  text,

  /// 没有内置预览，交给「打开方式」。
  other,
}

/// 文本类扩展名。
///
/// 参照 OpenList 网页版的 text / markdown 预览：网页端按 MIME 与扩展名
/// 判断，这里把常见的代码、配置、日志、字幕都算进来——它们都是 UTF-8 文本，
/// 用同一个只读预览器看就够了。
const textExtensions = <String>{
  // 纯文本 / 文档
  'txt', 'text', 'md', 'markdown', 'rst', 'log', 'csv', 'tsv', 'org',
  // 结构化
  'json', 'jsonc', 'json5', 'xml', 'yaml', 'yml', 'toml', 'ini', 'conf',
  'cfg', 'properties', 'env', 'plist', 'lock',
  // 脚本 / 代码
  'sh', 'bash', 'zsh', 'fish', 'bat', 'cmd', 'ps1',
  'py', 'pyw', 'js', 'mjs', 'cjs', 'ts', 'tsx', 'jsx', 'dart',
  'go', 'java', 'kt', 'kts', 'c', 'h', 'cc', 'cpp', 'cxx', 'hpp', 'cs',
  'rs', 'rb', 'php', 'pl', 'lua', 'swift', 'm', 'mm', 'scala', 'groovy',
  // 前端
  'html', 'htm', 'css', 'scss', 'sass', 'less', 'vue', 'svelte',
  // 构建 / 数据
  'sql', 'gradle', 'cmake', 'mk', 'makefile', 'dockerfile', 'proto',
  'graphql', 'gql', 'tex', 'diff', 'patch',
  // 字幕
  'srt', 'vtt', 'ass', 'ssa', 'lrc',
};

const _imageExtensions = <String>{
  'jpg',
  'jpeg',
  'png',
  'gif',
  'webp',
  'bmp',
  'svg',
  'heic',
  'heif',
  'avif',
  'ico',
  'tif',
  'tiff',
};

const _videoExtensions = <String>{
  'mp4',
  'mkv',
  'webm',
  'avi',
  'mov',
  'm4v',
  'ts',
  'm2ts',
  'flv',
  'wmv',
  '3gp',
  'mpeg',
  'mpg',
  'ogv',
  'rmvb',
  'rm',
};

const _audioExtensions = <String>{
  'mp3',
  'flac',
  'wav',
  'm4a',
  'aac',
  'ogg',
  'oga',
  'opus',
  'wma',
  'ape',
  'alac',
  'aiff',
  'dsf',
  'dff',
};

/// 判断预览类型。
///
/// 服务端给的类型（`type`）优先，缺失时按扩展名兜底——很多存储驱动
/// 只回 `type: 0`，全靠扩展名才认得出是什么。
PreviewKind previewKindOf(FsFile file) {
  if (file.isDir) {
    return PreviewKind.other;
  }
  final ext = file.extension;
  if (file.isImage || _imageExtensions.contains(ext)) {
    return PreviewKind.image;
  }
  if (file.isVideo || _videoExtensions.contains(ext)) {
    return PreviewKind.video;
  }
  if (file.isAudio || _audioExtensions.contains(ext)) {
    return PreviewKind.audio;
  }
  if (ext == 'pdf') {
    return PreviewKind.pdf;
  }
  if (file.isText || textExtensions.contains(ext)) {
    return PreviewKind.text;
  }
  return PreviewKind.other;
}
