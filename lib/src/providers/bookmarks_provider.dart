import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/preferences.dart';
import 'app_providers.dart';

/// 文件夹书签，按站点分桶持久化。
///
/// 只做一件事：把用户常去的文件夹固定在「书签」里，点一下直达，
/// 不用每次从头翻目录。站点切换（[activeAccountProvider] 的 id 变化）时
/// 重建，从对应站点的存储里重新读，不会把 A 站点的路径带到 B 站点。
class BookmarksNotifier extends Notifier<List<BookmarkEntry>> {
  static const _maxBookmarks = 50;

  String? _accountId;

  @override
  List<BookmarkEntry> build() {
    _accountId = ref.watch(
      activeAccountProvider.select((account) => account?.id),
    );
    final id = _accountId;
    if (id == null) {
      return const [];
    }
    return ref.read(preferencesStoreProvider).readBookmarks(id);
  }

  void _commit(List<BookmarkEntry> next) {
    state = next;
    final id = _accountId;
    if (id != null) {
      unawaited(ref.read(preferencesStoreProvider).writeBookmarks(id, next));
    }
  }

  bool isBookmarked(String path) =>
      state.any((entry) => entry.path == _normalize(path));

  /// 收藏 / 取消收藏某个文件夹。
  void toggle(String path, String name) {
    final target = _normalize(path);
    if (target.isEmpty || target == '/') {
      return;
    }
    if (isBookmarked(target)) {
      remove(target);
      return;
    }
    final entry = BookmarkEntry(
      path: target,
      name: _displayName(name, target),
      at: DateTime.now().millisecondsSinceEpoch,
    );
    final next = <BookmarkEntry>[entry, ...state];
    _commit(
      next.length > _maxBookmarks ? next.sublist(0, _maxBookmarks) : next,
    );
  }

  void remove(String path) {
    final target = _normalize(path);
    final next = [
      for (final entry in state)
        if (entry.path != target) entry,
    ];
    if (next.length == state.length) {
      return;
    }
    _commit(next);
  }

  static String _normalize(String path) {
    if (path.length > 1 && path.endsWith('/')) {
      return path.substring(0, path.length - 1);
    }
    return path;
  }

  static String _displayName(String name, String path) {
    final trimmed = name.trim();
    if (trimmed.isNotEmpty) {
      return trimmed;
    }
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    return segments.isEmpty ? path : segments.last;
  }
}

final bookmarksProvider =
    NotifierProvider<BookmarksNotifier, List<BookmarkEntry>>(
      BookmarksNotifier.new,
    );
