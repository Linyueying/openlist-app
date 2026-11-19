import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/alist_client.dart';
import 'app_providers.dart';

/// 目录树节点：`/api/fs/dirs` 返回的是扁平列表，这里保留原始顺序。
class DirectoryNode {
  const DirectoryNode({required this.path, required this.name});

  final String path;
  final String name;

  /// 末级目录名，用于定位父目录。
  String get parentPath {
    if (path == '/' || path.isEmpty) {
      return '/';
    }
    final trimmed = path.endsWith('/')
        ? path.substring(0, path.length - 1)
        : path;
    final index = trimmed.lastIndexOf('/');
    return index <= 0 ? '/' : trimmed.substring(0, index);
  }
}

final directoryChildrenProvider =
    FutureProvider.family<List<DirectoryNode>, String>((ref, path) async {
      final client = ref.watch(alistClientProvider);
      if (client == null) {
        return const [];
      }
      final dirs = await client.dirs(path: path);
      return [
        for (final dir in dirs)
          DirectoryNode(path: _join(path, dir.name), name: dir.name),
      ];
    });

String _join(String parent, String name) {
  if (parent.isEmpty || parent == '/') {
    return '/$name';
  }
  final base = parent.endsWith('/')
      ? parent.substring(0, parent.length - 1)
      : parent;
  return '$base/$name';
}

/// 把「父目录路径 + 名字列表」拼成完整路径。
String joinVirtualPath(String parent, String name) => _join(parent, name);

/// 一次文件操作的结果。
class FileOperationResult {
  const FileOperationResult({
    this.ok = true,
    this.message = '',
    this.submitTasks = false,
  });

  factory FileOperationResult.ok(String message, {bool submitTasks = false}) =>
      FileOperationResult(ok: true, message: message, submitTasks: submitTasks);

  factory FileOperationResult.failed(String message) =>
      FileOperationResult(ok: false, message: message);

  final bool ok;
  final String message;

  /// 动作是否在服务端排成了后台任务 —— 是则界面顺手刷新任务中心。
  final bool submitTasks;
}

/// 文件操作：移动 / 复制 / 解压。
///
/// 这些动作 OpenList 都在服务端跑，会生成后台任务；
/// 调用方拿到的 `task_ids` 可以直接跳去任务中心看进度。
class FileActions {
  const FileActions(this._client);

  final AlistClient? _client;

  Future<FileOperationResult> moveOrCopy({
    required bool copy,
    required String srcDir,
    required String dstDir,
    required List<String> names,
    bool overwrite = false,
  }) async {
    final client = _client;
    if (client == null) {
      return FileOperationResult.failed('尚未登录');
    }
    if (dstDir == srcDir) {
      return FileOperationResult.failed('目标目录与当前目录相同');
    }
    try {
      final result = await client.moveOrCopy(
        copy: copy,
        srcDir: srcDir,
        dstDir: dstDir,
        names: names,
        overwrite: overwrite,
      );
      // 服务端会区分「立刻做完」与「排成后台任务」，
      // 文案要跟着变，否则用户会跑去任务中心找一条根本不存在的记录
      final verb = copy ? '复制' : '移动';
      if (result.isAsync) {
        return FileOperationResult.ok(
          '已提交 ${result.tasks.length} 个$verb任务',
          submitTasks: true,
        );
      }
      return FileOperationResult.ok('已完成$verb');
    } on AlistException catch (error) {
      return FileOperationResult.failed(error.message);
    }
  }

  Future<FileOperationResult> decompress({
    required String srcDir,
    required String dstDir,
    required String name,
    String? innerPath,
    String? password,
  }) async {
    final client = _client;
    if (client == null) {
      return FileOperationResult.failed('尚未登录');
    }
    try {
      await client.decompress(
        srcDir: srcDir,
        dstDir: dstDir,
        names: [name],
        innerPath: innerPath,
        archivePass: password,
      );
      return FileOperationResult.ok('已提交解压任务', submitTasks: true);
    } on AlistException catch (error) {
      return FileOperationResult.failed(error.message);
    }
  }

  /// 提交离线下载。
  Future<FileOperationResult> addOfflineDownload({
    required String path,
    required List<String> urls,
    required String tool,
    String deletePolicy = 'delete_on_upload_succeed',
  }) async {
    final client = _client;
    if (client == null) {
      return FileOperationResult.failed('尚未登录');
    }
    final cleaned = [
      for (final url in urls) url.trim(),
    ].where((url) => url.isNotEmpty).toList();
    if (cleaned.isEmpty) {
      return FileOperationResult.failed('请至少填写一个链接');
    }
    try {
      final tasks = await client.addOfflineDownload(
        path: path,
        urls: cleaned,
        tool: tool,
        deletePolicy: deletePolicy,
      );
      return FileOperationResult.ok(
        tasks.isEmpty ? '已提交离线下载' : '已提交 ${tasks.length} 个离线下载任务',
        submitTasks: true,
      );
    } on AlistException catch (error) {
      return FileOperationResult.failed(error.message);
    }
  }
}

final fileActionsProvider = Provider<FileActions>(
  (ref) => FileActions(ref.watch(alistClientProvider)),
);
