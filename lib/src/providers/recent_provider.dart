import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/preferences.dart';
import 'app_providers.dart';

/// 「最近访问」：自动记录的最近打开的目录 / 文件，按站点分桶。
///
/// 和书签的区别：书签是用户手动收藏、不随时间变；最近访问是自动累积、
/// 永远把刚打开的那一项顶到最前。文件页顶部那条「最近」快捷条读的就是它。
class RecentNotifier extends Notifier<List<RecentEntry>> {
  /// 存得多一点，快捷条只展示前若干个；存少了往回翻就没有了。
  static const _max = 30;

  String? _accountId;

  @override
  List<RecentEntry> build() {
    _accountId = ref.watch(
      activeAccountProvider.select((account) => account?.id),
    );
    final id = _accountId;
    if (id == null) {
      return const [];
    }
    try {
      return ref.read(preferencesStoreProvider).readRecent(id);
    } on Object {
      // 测试 / 预览等没有注入持久化的场景退化为空，不影响页面渲染。
      return const [];
    }
  }

  void _commit(List<RecentEntry> next) {
    state = next;
    final id = _accountId;
    if (id != null) {
      try {
        unawaited(ref.read(preferencesStoreProvider).writeRecent(id, next));
      } on Object {
        // 没有持久化时只在内存生效
      }
    }
  }

  /// 记录一次「打开」：同路径去重后顶到最前，超出上限截断。
  void record({
    required String path,
    required String name,
    required bool isDir,
    int size = 0,
    int type = 0,
  }) {
    final target = _normalize(path);
    // 根目录是默认落点，记进去没有意义，还会挤掉真正有用的记录。
    if (target.isEmpty || target == '/') {
      return;
    }
    final entry = RecentEntry(
      path: target,
      name: _displayName(name, target),
      isDir: isDir,
      at: DateTime.now().millisecondsSinceEpoch,
      size: size,
      type: type,
    );
    final next = <RecentEntry>[
      entry,
      for (final item in state)
        if (item.path != target) item,
    ];
    _commit(next.length > _max ? next.sublist(0, _max) : next);
  }

  void remove(String path) {
    final target = _normalize(path);
    final next = [
      for (final item in state)
        if (item.path != target) item,
    ];
    if (next.length == state.length) {
      return;
    }
    _commit(next);
  }

  void clear() {
    if (state.isEmpty) {
      return;
    }
    _commit(const []);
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

final recentProvider = NotifierProvider<RecentNotifier, List<RecentEntry>>(
  RecentNotifier.new,
);
