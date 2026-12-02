import 'dart:io';

import 'package:dio/dio.dart' show ProgressCallback;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../api/alist_client.dart';

/// 「用其它应用打开」：把文件交给系统选择器，而不是丢给浏览器。
///
/// 为什么不能直接把 http 地址交给 `url_launcher`：Android 上 `ACTION_VIEW`
/// 遇到 http(s) 只会落到浏览器，浏览器再按 `Content-Disposition` 下载，
/// 于是「打开方式」变成了「浏览器下载」——这正是要修的 bug。
/// 正确做法是先把文件落到本地，再用 `content://`（FileProvider）+ MIME
/// 交给系统，由系统弹出「用什么打开」。
const _channel = MethodChannel('app.openlist.client/open_file');

/// 调用原生打开文件。返回 false 表示没有能处理该类型的应用。
Future<bool> openWithSystem(String path, {String mime = '*/*'}) async {
  try {
    final opened = await _channel.invokeMethod<bool>('open', {
      'path': path,
      'mime': mime,
    });
    return opened ?? false;
  } on MissingPluginException {
    // 桌面 / 测试环境没有这条通道
    return false;
  } on PlatformException {
    return false;
  }
}

/// 调用原生分享（ACTION_SEND）。返回 false 表示没有能接收该类型的应用。
Future<bool> shareWithSystem(String path, {String mime = '*/*'}) async {
  try {
    final shared = await _channel.invokeMethod<bool>('share', {
      'path': path,
      'mime': mime,
    });
    return shared ?? false;
  } on MissingPluginException {
    // 桌面 / 测试环境没有这条通道
    return false;
  } on PlatformException {
    return false;
  }
}

/// 按扩展名推断 MIME。
///
/// 只覆盖常见类型：推断不出来时退回 `*/*`，让系统列出全部应用，
/// 总比猜错导致「没有可打开的应用」好。
String mimeTypeOf(String fileName) {
  final dot = fileName.lastIndexOf('.');
  if (dot < 0 || dot == fileName.length - 1) {
    return '*/*';
  }
  return _mimeTypes[fileName.substring(dot + 1).toLowerCase()] ?? '*/*';
}

const _mimeTypes = <String, String>{
  // 文档
  'pdf': 'application/pdf',
  'txt': 'text/plain',
  'log': 'text/plain',
  'md': 'text/markdown',
  'csv': 'text/csv',
  'json': 'application/json',
  'xml': 'application/xml',
  'html': 'text/html',
  'htm': 'text/html',
  'epub': 'application/epub+zip',
  'mobi': 'application/x-mobipocket-ebook',
  'azw3': 'application/vnd.amazon.ebook',
  'doc': 'application/msword',
  'docx':
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xls': 'application/vnd.ms-excel',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'ppt': 'application/vnd.ms-powerpoint',
  'pptx':
      'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  // 压缩包
  'zip': 'application/zip',
  'rar': 'application/vnd.rar',
  '7z': 'application/x-7z-compressed',
  'tar': 'application/x-tar',
  'gz': 'application/gzip',
  // 视频
  'mp4': 'video/mp4',
  'm4v': 'video/mp4',
  'mkv': 'video/x-matroska',
  'webm': 'video/webm',
  'avi': 'video/x-msvideo',
  'mov': 'video/quicktime',
  'ts': 'video/mp2t',
  // 音频
  'mp3': 'audio/mpeg',
  'flac': 'audio/flac',
  'wav': 'audio/wav',
  'm4a': 'audio/mp4',
  'aac': 'audio/aac',
  'ogg': 'audio/ogg',
  // 图片
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'gif': 'image/gif',
  'webp': 'image/webp',
  'bmp': 'image/bmp',
  'svg': 'image/svg+xml',
  'heic': 'image/heic',
  // 安装包
  'apk': 'application/vnd.android.package-archive',
};

/// 下载到缓存目录，返回可直接交给系统打开的本地文件。
///
/// 文件名会做一次清洗：远端名字里的 `/`、`:` 之类不能出现在本地路径里。
/// [directory] 只为测试注入，正常调用走系统的临时目录。
Future<File> prepareForExternalOpen(
  AlistClient client, {
  required String remotePath,
  required String name,
  Directory? directory,
  ProgressCallback? onProgress,
}) async {
  final dir = directory ?? await getTemporaryDirectory();
  final root = await Directory(p.join(dir.path, 'open')).create(recursive: true);
  final entry = await root.createTemp('file-');
  try {
    return await client.downloadToFile(
      path: remotePath,
      targetPath: p.join(entry.path, _safeFileName(name)),
      onReceiveProgress: onProgress,
    );
  } on Object {
    try {
      await entry.delete(recursive: true);
    } on FileSystemException {
      // 保留原始下载错误。
    }
    rethrow;
  }
}

/// 「用其它应用打开」的完整流程：先下载，再交给系统选择器。
///
/// 返回 false 表示没有应用能处理这个类型（不是下载失败——下载失败会抛）。
Future<bool> openRemotely(
  AlistClient client, {
  required String remotePath,
  required String name,
  Directory? directory,
  ProgressCallback? onProgress,
}) async {
  final file = await prepareForExternalOpen(
    client,
    remotePath: remotePath,
    name: name,
    directory: directory,
    onProgress: onProgress,
  );
  return openWithSystem(file.path, mime: mimeTypeOf(name));
}

String _safeFileName(String name) {
  final cleaned = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  return cleaned.isEmpty ? 'openlist_file' : cleaned;
}
