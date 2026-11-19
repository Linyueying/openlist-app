import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/preferences.dart';
import 'app_providers.dart';

/// 「离线可用」：把文件固定到本机私有目录，断网也能打开。按站点分桶。
///
/// 这里只维护一份清单（路径 → 本地副本 + 状态）；真正的下载复用传输队列
/// （enqueueDownload(offline: true) 落到 offline 目录，完成时回调 markReady）。
class OfflineNotifier extends Notifier<List<OfflineEntry>> {
  String? _accountId;

  @override
  List<OfflineEntry> build() {
    _accountId = ref.watch(
      activeAccountProvider.select((account) => account?.id),
    );
    final id = _accountId;
    if (id == null) {
      return const [];
    }
    try {
      return ref.read(preferencesStoreProvider).readOffline(id);
    } on Object {
      return const [];
    }
  }

  void _commit(List<OfflineEntry> next) {
    state = next;
    final id = _accountId;
    if (id != null) {
      try {
        unawaited(ref.read(preferencesStoreProvider).writeOffline(id, next));
      } on Object {
        // 没有持久化时只在内存生效
      }
    }
  }

  bool isPinned(String path) => state.any((entry) => entry.path == path);

  OfflineEntry? entryOf(String path) {
    for (final entry in state) {
      if (entry.path == path) {
        return entry;
      }
    }
    return null;
  }

  /// 固定一个文件（先落一条 pending，等传输完成再 markReady）。
  void pin({
    required String path,
    required String name,
    bool isDir = false,
    int size = 0,
    int type = 0,
  }) {
    if (path.isEmpty) {
      return;
    }
    final existing = entryOf(path);
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    final fallbackName = segments.isEmpty ? path : segments.last;
    final entry = OfflineEntry(
      path: path,
      name: name.isEmpty ? fallbackName : name,
      isDir: isDir,
      size: size,
      type: type,
      localPath: existing?.localPath ?? '',
      status: existing != null && existing.isReady ? 'ready' : 'pending',
      at: DateTime.now().millisecondsSinceEpoch,
    );
    _commit([
      entry,
      for (final item in state)
        if (item.path != path) item,
    ]);
  }

  void markReady(String path, String localPath) {
    if (localPath.isEmpty) {
      return;
    }
    _commit([
      for (final entry in state)
        if (entry.path == path)
          entry.copyWith(localPath: localPath, status: 'ready')
        else
          entry,
    ]);
  }

  void markFailed(String path) {
    _commit([
      for (final entry in state)
        if (entry.path == path) entry.copyWith(status: 'failed') else entry,
    ]);
  }

  void unpin(String path) {
    _commit([
      for (final entry in state)
        if (entry.path != path) entry,
    ]);
  }

  void clear() {
    if (state.isEmpty) {
      return;
    }
    _commit(const []);
  }

  int get totalReadyBytes =>
      state.where((entry) => entry.isReady).fold(0, (sum, entry) => sum + entry.size);

  Set<String> get readyPaths => {
    for (final entry in state)
      if (entry.isReady) entry.path,
  };
}

final offlineProvider = NotifierProvider<OfflineNotifier, List<OfflineEntry>>(
  OfflineNotifier.new,
);
