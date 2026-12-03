import 'dart:async';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/alist_client.dart';
import '../theme/preferences.dart';
import '../utils/app_logger.dart';
import '../utils/preview_kind.dart';
import 'app_providers.dart';

/// 文件浏览器需要的一份完整目录视图。
class DirectoryState {
  const DirectoryState({
    required this.path,
    this.files = const [],
    this.isLoading = false,
    this.isRefreshing = false,
    this.error,
    this.write = false,
    this.readme = '',
    this.provider = '',
    this.header = '',
    this.needsPassword = false,
    this.unauthorized = false,
    this.loadedAt,
    this.total = 0,
    this.isLoadingMore = false,
    this.moreFailed = false,
    this.hasMore = false,
    this.page = 1,
  });

  /// 当前目录的绝对路径，根目录是 `/`。
  final String path;
  final List<FsFile> files;
  final bool isLoading;
  final bool isRefreshing;
  final String? error;

  /// 用户在当前目录是否有写权限。
  final bool write;
  final String readme;

  /// 目录横幅（`header`），原版网页端会渲染成一条提示条。
  final String header;
  final String provider;

  /// 该目录尚未通过密码校验，需要用户输入密码才能列出内容。
  ///
  /// OpenList 对加密目录返回的是「列不出内容 + 错误信息」，
  /// 状态机把它单独拎出来，页面才能弹出密码输入框而不是报错页。
  final bool needsPassword;

  /// 登录态失效（401）。这种不是「给用户重试」的错误：客户端已经用账号密码
  /// 自动续过 token，续不上就直接回登录页，目录里不该再留一颗「重试」按钮。
  final bool unauthorized;

  /// 上次成功拉到列表的时间。
  ///
  /// 目录状态现在会被缓存住（[DirectoryNotifier] 里 `keepAlive`），
  /// 重新进入同一个目录时要靠它判断数据是不是已经太旧。
  final DateTime? loadedAt;

  /// 服务端报告的本目录总项数（total）。用于「加载中 N/total」进度与判断是否还有下一页。
  final int total;

  /// 是否正在后台补齐剩余分页（首屏已出、后面还在拉）。
  final bool isLoadingMore;

  /// 续页失败后只接受主动重试，避免空视口每帧重发同一页。
  final bool moreFailed;

  /// 服务端还有没拉完的页（`files.length < total`）。滚动到底时据此续页。
  final bool hasMore;

  /// 当前显示的页码（从 1 开始）。仅「分页」模式有实际意义，其余模式记已加载页数。
  final int page;

  bool get isEmpty =>
      !isLoading && error == null && !unauthorized && files.isEmpty;

  /// 面包屑：`/a/b/c` -> `[根目录, a, b, c]`
  List<({String name, String path})> get breadcrumbs {
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    final crumbs = <({String name, String path})>[(name: '根目录', path: '/')];
    var accumulated = '';
    for (final segment in segments) {
      accumulated = '$accumulated/$segment';
      crumbs.add((name: segment, path: accumulated));
    }
    return crumbs;
  }

  DirectoryState copyWith({
    String? path,
    List<FsFile>? files,
    bool? isLoading,
    bool? isRefreshing,
    String? error,
    bool clearError = false,
    bool? write,
    String? readme,
    String? provider,
    String? header,
    bool? needsPassword,
    bool? unauthorized,
    DateTime? loadedAt,
    int? total,
    bool? isLoadingMore,
    bool? moreFailed,
    bool? hasMore,
    int? page,
  }) => DirectoryState(
    path: path ?? this.path,
    files: files ?? this.files,
    isLoading: isLoading ?? this.isLoading,
    isRefreshing: isRefreshing ?? this.isRefreshing,
    error: clearError ? null : (error ?? this.error),
    write: write ?? this.write,
    readme: readme ?? this.readme,
    provider: provider ?? this.provider,
    header: header ?? this.header,
    needsPassword: needsPassword ?? this.needsPassword,
    unauthorized: unauthorized ?? this.unauthorized,
    loadedAt: loadedAt ?? this.loadedAt,
    total: total ?? this.total,
    isLoadingMore: isLoadingMore ?? this.isLoadingMore,
    moreFailed: moreFailed ?? this.moreFailed,
    hasMore: hasMore ?? this.hasMore,
    page: page ?? this.page,
  );
}

/// 排序 + 隐藏文件过滤 + 文件夹优先，转换成最终展示顺序。
List<FsFile> applyView(
  List<FsFile> files, {
  required AppPreferences preferences,
}) {
  final filtered = preferences.showHiddenFiles
      ? [...files]
      : files.where((file) => !file.name.startsWith('.')).toList();

  int compare(FsFile a, FsFile b) {
    // 文件夹永远在前，和 OpenList 网页端一致
    if (a.isDir != b.isDir) {
      return a.isDir ? -1 : 1;
    }
    final result = switch (preferences.sortField) {
      FileSortField.name => a.name.toLowerCase().compareTo(
        b.name.toLowerCase(),
      ),
      FileSortField.size => a.size.compareTo(b.size),
      FileSortField.modified =>
        (a.modified?.millisecondsSinceEpoch ?? 0).compareTo(
          b.modified?.millisecondsSinceEpoch ?? 0,
        ),
      FileSortField.type =>
        a.extension.compareTo(b.extension) != 0
            ? a.extension.compareTo(b.extension)
            : a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    };
    return preferences.sortAscending ? result : -result;
  }

  return filtered..sort(compare);
}

/// 目录视图的状态机。
///
/// 使用 `family` 让每个路径独立缓存，返回上一级时能立刻显示旧数据，
/// 同时在后台刷新 —— 这是 FlClash 页面保持“秒开”的做法。
class DirectoryNotifier extends Notifier<DirectoryState> {
  DirectoryNotifier(this.path);

  /// 这个实例负责的目录路径。
  final String path;

  int _requestSerial = 0;

  /// 已经加载到第几页（从 1 开始）。首屏只拉第 1 页，其余页滚动到底再按需补拉。
  int _loadedPage = 0;

  /// 「分页」模式下当前所在页；切页时由 [goToPage] 改写。
  int _currentPage = 1;

  (FilePaginationType, int)? _loadedPagination;

  /// 单页条数：跟随设置页的「默认每页数量」，不再写死。
  ///
  /// 用 getter 读偏好，切换设置后不必重建 notifier 就能立即生效。
  int get _pageSize => ref.read(preferencesProvider).pageSize;

  /// 列目录的收包超时。
  ///
  /// OpenList 的 `/api/fs/list` 是「先把整个目录枚举出来，再按 page/per_page 切片」，
  /// 所以在远端云盘 / WebDAV 上枚举一个几千项的目录可能要几十秒。默认 30s 会把
  /// 「正常但慢」的列目录误判成断线（用户看到的「超时」），这里单独放宽。
  static const Duration _listTimeout = Duration(minutes: 2);

  /// 已通过校验的目录密码。
  ///
  /// 只活在本次进程内：OpenList 本身也不把密码写进 token，
  /// 重启 App 后需要重新输入，和网页端行为一致。
  String? _password;

  String? get password => _password;

  @override
  DirectoryState build() {
    // 目录状态常驻：离开目录后不要丢列表。
    //
    // 预测性返回的底图就是这个状态——如果不保活，侧滑时 provider 会被
    // 重新构建，界面先闪一次「加载中 / 空目录」，松手瞬间数据才落下来，
    // 看起来就是「空状态插画突然变成文件夹列表」。
    ref.keepAlive();
    // 账号 token 变化（自动续期成功 / 重新登录）时，如果这个目录正卡在
    // 「登录失效」或上一次报错上，自动补拉一次，否则会一直停在旧错误上。
    ref.listen(activeAccountProvider.select((account) => account?.token), (
      previous,
      next,
    ) {
      if (next == null || next == previous) {
        return;
      }
      if (state.unauthorized || state.error != null) {
        unawaited(load());
      }
    });
    // 构建立即发起加载；不 await，让 UI 先渲染骨架
    Future.microtask(() => load(refresh: false));
    return DirectoryState(path: path, isLoading: true);
  }

  /// 数据超过 [maxAge] 就重新拉一次，用于重新进入目录时静默更新。
  ///
  /// 只在已有数据时才刷新：`load()` 对非空列表只会把状态标成 isRefreshing，
  /// 列表本身不会被清空，所以不会闪。
  void refreshIfStale({Duration maxAge = const Duration(seconds: 30)}) {
    final prefs = ref.read(preferencesProvider);
    final loadedPagination = _loadedPagination;
    if (loadedPagination != null &&
        loadedPagination != (prefs.paginationType, prefs.pageSize)) {
      // 其他目录的保活状态没收到当前页的设置监听，回访时不能沿用旧游标。
      applyPaginationChange();
      return;
    }
    final loadedAt = state.loadedAt;
    if (loadedAt == null ||
        state.files.isEmpty ||
        state.isRefreshing ||
        state.isLoading ||
        state.isLoadingMore ||
        state.moreFailed) {
      return;
    }
    if (DateTime.now().difference(loadedAt) > maxAge) {
      // 静默回访优先使用服务端缓存，不强制重扫远端整目录。
      unawaited(load(refresh: false, retainLoaded: true));
    }
  }

  /// 记住并校验密码，成功后重新拉取目录。
  ///
  /// 返回 null 表示成功；否则返回给用户看的错误信息。
  Future<String?> unlock(String password) async {
    final candidate = password.trim();
    if (candidate.isEmpty) {
      return '请输入目录密码';
    }
    _password = candidate;
    await load(refresh: true);
    // load() 已经把「需要密码」的情形归一成 needsPassword=true + error=null，
    // 只要它不再要求密码，就算解锁成功
    if (state.needsPassword || state.error != null) {
      // 密码不对时不要把错误密码留在内存里，避免后续请求全部带上错的密码
      _password = null;
      return state.error ?? '密码错误';
    }
    return null;
  }

  Future<void> load({
    bool refresh = true,
    bool retriedAuth = false,
    bool showLoading = false,
    bool retainLoaded = false,
  }) async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      state = DirectoryState(path: path, error: '尚未登录');
      return;
    }

    // 序号用于丢弃过期响应：快速切目录时旧请求可能后到
    final serial = ++_requestSerial;
    // 关键：自动重载（下拉刷新 / token 续期 / 切目录）**不清除已有 error**。
    // 以前这里 clearError:true，重试时一清空错误、files 又是空的，isEmpty 立刻
    // 成立，页面就闪成「文件夹是空的」；服务器连接失败/超时越久，这个假空目录
    // 停留越久。所以自动重载保留上一轮错误，直到这次请求真正成功（用新的
    // loaded 状态整体替换）。
    // 但用户点「重试」是明确要求再试一次：必须清掉错误、立刻切回加载动画，
    // 否则重试按钮点了画面毫无变化（一直停在错误页），用户会以为没反应。
    // 用 showLoading 区分这两种入口：只有用户主动重试才清错并进入加载态。
    state = state.copyWith(
      isLoading: showLoading || (state.files.isEmpty && state.error == null),
      isRefreshing: showLoading ? false : state.files.isNotEmpty,
      clearError: showLoading,
      isLoadingMore: false,
      moreFailed: false,
      needsPassword: showLoading ? false : state.needsPassword,
      unauthorized: false,
    );

    // OpenList 的 `/api/fs/list` 是「先把整个目录枚举出来，再按 page/per_page
    // 切片」——一次请求的代价约等于枚举一遍整个目录，翻页并不会让服务端少干活。
    // 老实现为了本地全量排序，把 2000 项拆成 10 次请求顺序打完，等于把同一份
    // 枚举重复 10 遍，首屏等很久、某一页还容易撞上 30s 收包超时。改成：首屏只
    // 拉第 1 页立刻出内容，其余页交给滚动到底时的 `loadMore()` 按需补。
    // 刷新（下拉 / 删除改名后 invalidate）时保留「已经滚出来的那几页」，
    // 避免列表从几千项瞬间缩回一页、滚动位置乱跳；冷加载则只拉第 1 页。
    final previousPage = _loadedPage;
    final keepPages = (refresh || retainLoaded) && state.files.isNotEmpty
        ? previousPage
        : 1;
    final prefs = ref.read(preferencesProvider);
    final pageSize = prefs.pageSize;
    final pagination = prefs.paginationType;
    // 只有分页模式沿用当前页码，其余模式一律从第 1 页起。
    final requestedPage = pagination == FilePaginationType.pagination
        ? (_currentPage < 1 ? 1 : _currentPage)
        : 1;
    try {
      final first = await _listWithRetry(
        client,
        refresh: refresh,
        page: requestedPage,
      );
      if (serial != _requestSerial) {
        return;
      }
      _loadedPagination = (pagination, pageSize);
      final total = first.hasReportedTotal ? first.total : 0;
      final seen = <String>{};
      final files = [
        for (final file in first.content)
          if (seen.add(file.path)) file,
      ];
      var hasMore = _hasNext(first, files.length, pageSize) ||
          (pagination == FilePaginationType.loadMore &&
              requestedPage == 1 && files.isEmpty && total > 0);
      _loadedPage = requestedPage;
      appLogger.debug(
        '目录',
        '加载 $path：第 $requestedPage 页 ${first.content.length}/$total 项',
      );

      // 「全部」模式：先把第一页铺出来，再逐页补齐，并把每页进度推给界面，
      // 这样大目录能边拉边看，而不是等整份枚举完才出第一屏。
      if (pagination == FilePaginationType.all) {
        state = DirectoryState(
          path: path,
          files: [...files],
          write: first.write,
          readme: first.readme,
          header: first.header,
          provider: first.provider,
          loadedAt: DateTime.now(),
          total: total,
          isRefreshing: state.isRefreshing,
          page: requestedPage,
          isLoadingMore: hasMore,
          hasMore: hasMore,
        );
        ref.read(directorySnapshotsProvider.notifier).record(state);
        var moreFailed = false;
        while (serial == _requestSerial && hasMore) {
          final page = _loadedPage + 1;
          try {
            final more = await _listWithRetry(client, refresh: false, page: page);
            if (serial != _requestSerial) return;
            final added = _appendNew(files, seen, more.content);
            _loadedPage = page;
            hasMore = added > 0 &&
                _hasNext(more, files.length, pageSize, fallbackTotal: state.total);
            state = state.copyWith(
              files: [...files],
              total: more.hasReportedTotal && more.total > 0
                  ? more.total
                  : state.total,
              page: page,
              isLoadingMore: hasMore,
              hasMore: hasMore,
            );
          } on Object catch (error) {
            if (serial != _requestSerial) return;
            appLogger.warn('目录', '全部模式第 $page 页失败，保留已加载内容：$error');
            moreFailed = true;
            break;
          }
        }
        state = state.copyWith(
          isLoading: false,
          isRefreshing: false,
          isLoadingMore: false,
          moreFailed: moreFailed,
          hasMore: hasMore,
        );
        ref.read(directorySnapshotsProvider.notifier).record(state);
        return;
      }

      // 「分页」模式：一次只显示一页，翻页交给底部翻页条，不在这里补齐。
      if (pagination == FilePaginationType.pagination) {
        final totalPages = total > 0 ? (total + pageSize - 1) ~/ pageSize : 1;
        var displayPage = requestedPage;
        var pageFiles = files;
        var pageResult = first;
        var hitEmptyPage = false;
        // 页码越界（删除后 total 变小、或状态过期）时夹到最后一页并重拉，
        // 否则会停在空列表、翻页条也不显示，用户退不回上一页。
        if (total > 0 && requestedPage > totalPages) {
          displayPage = totalPages;
          _currentPage = totalPages;
          final clamped = await _listWithRetry(
            client,
            refresh: false,
            page: displayPage,
          );
          if (serial != _requestSerial) {
            return;
          }
          pageFiles = [...clamped.content];
          pageResult = clamped;
        }
        // 服务端没给 total（0）时无从算总页数，翻过头会拿到空页；退一页兜底，
        // 避免停在空列表、连翻页条都不显示的死角。
        if (pageFiles.isEmpty && displayPage > 1) {
          hitEmptyPage = true;
          displayPage -= 1;
          _currentPage = displayPage;
          final prev = await _listWithRetry(
            client,
            refresh: false,
            page: displayPage,
          );
          if (serial != _requestSerial) {
            return;
          }
          pageFiles = [...prev.content];
          pageResult = prev;
        }
        _loadedPage = displayPage;
        final next = DirectoryState(
          path: path,
          files: pageFiles,
          write: first.write,
          readme: first.readme,
          header: first.header,
          provider: first.provider,
          loadedAt: DateTime.now(),
          total: total,
          page: displayPage,
          isLoadingMore: false,
          hasMore: !hitEmptyPage &&
              (total > 0
                  ? displayPage < totalPages &&
                      pageResult.content.isNotEmpty &&
                      pageResult.content.length < total
                  : _hasNext(pageResult, pageFiles.length, pageSize)),
        );
        state = next;
        ref.read(directorySnapshotsProvider.notifier).record(next);
        return;
      }

      // 恢复旧页不能拦住首屏；旧列表已有可见文件时则不缩短它，避免滚动跳回。
      if (hasMore && _loadedPage < keepPages) {
        final old = state;
        final hasVisibleFiles = prefs.showHiddenFiles ||
            old.files.any((file) => !file.name.startsWith('.'));
        state = DirectoryState(
          path: path,
          files: hasVisibleFiles ? old.files : [...files],
          write: first.write,
          readme: first.readme,
          header: first.header,
          provider: first.provider,
          loadedAt: DateTime.now(),
          total: total,
          page: hasVisibleFiles ? old.page : requestedPage,
          isRefreshing: true,
          hasMore: hasMore,
        );
      }

      // 「加载更多」模式（默认）：首屏只出第 1 页，滚动到底再由 loadMore 续页；
      // 刷新时把之前已经滚出来的页数补齐，但绝不超过旧列表长度。
      // total 已知时以它为准判断是否到底；只有 total 未知才用「本页是否满员」，
      // 否则服务端若把单页条数压得比设置小，会被误判成「已经到底」。
      var moreFailed = false;
      var reportedTotal = total;
      while (hasMore && _loadedPage < keepPages) {
        final page = _loadedPage + 1;
        try {
          final more = await _listWithRetry(client, refresh: false, page: page);
          if (serial != _requestSerial) return;
          final added = _appendNew(files, seen, more.content);
          _loadedPage = page;
          if (more.hasReportedTotal && more.total > 0) {
            reportedTotal = more.total;
          }
          hasMore = added > 0 &&
              _hasNext(more, files.length, pageSize, fallbackTotal: reportedTotal);
        } on Object catch (error) {
          if (serial != _requestSerial) return;
          appLogger.warn('目录', '刷新续页失败，保留已加载内容：$error');
          moreFailed = true;
          break;
        }
      }

      final next = DirectoryState(
        path: path,
        files: files,
        write: first.write,
        readme: first.readme,
        header: first.header,
        provider: first.provider,
        loadedAt: DateTime.now(),
        total: reportedTotal,
        page: _loadedPage,
        moreFailed: moreFailed,
        hasMore: hasMore,
      );
      state = next;
      ref.read(directorySnapshotsProvider.notifier).record(next);
    } on AlistException catch (error) {
      if (serial != _requestSerial) {
        return;
      }
      if (error.isUnauthorized) {
        await _handleUnauthorized(
          serial: serial,
          client: client,
          allowRelogin: !retriedAuth,
        );
        return;
      }
      // OpenList 对未解密的目录返回 403 + 「需要密码」类提示。
      // 这不是故障，而是需要用户补一步输入，单独标记出来。
      final needsPassword =
          error.statusCode == 403 ||
          error.message.contains('password') ||
          error.message.contains('密码');
      appLogger.error('目录', '加载 $path 失败：${error.message}');
      if (!needsPassword && state.files.isNotEmpty && _isTransient(error)) {
        _loadedPage = previousPage;
        _currentPage = state.page;
        state = state.copyWith(
          isLoading: false,
          isRefreshing: false,
          clearError: true,
        );
        return;
      }
      state = state.copyWith(
        isLoading: false,
        isRefreshing: false,
        error: needsPassword ? null : error.message,
        clearError: needsPassword,
        needsPassword: needsPassword,
        unauthorized: false,
      );
    } on Object catch (error) {
      if (serial != _requestSerial) {
        return;
      }
      // 解析 / 平台等未预期异常也必须落到错误态。否则 error 为空、files 为空，
      // isEmpty 又会成立，界面继续骗用户说「目录是空的」。
      final message = '$error'.replaceAll(RegExp(r'\s+'), ' ').trim();
      appLogger.error('目录', '加载 $path 失败（未预期）：$message');
      state = state.copyWith(
        isLoading: false,
        isRefreshing: false,
        error: message.isEmpty ? '加载目录失败，请重试' : '加载目录失败：$message',
        unauthorized: false,
      );
    }
  }

  static bool _isTransient(AlistException error) {
    final status = error.statusCode;
    return status == -1 || status == 408 || (status != null && status >= 500);
  }

  static bool _hasNext(
    FsListResult result,
    int loaded,
    int pageSize, {
    int fallbackTotal = 0,
  }) {
    if (result.content.isEmpty) return false;
    final total = result.hasReportedTotal ? result.total : fallbackTotal;
    // 未提供总数时，一整页可能还有后续；超额返回的驱动通常忽略了分页。
    return total > 0 ? loaded < total : result.content.length == pageSize;
  }

  static int _appendNew(
    List<FsFile> files,
    Set<String> seen,
    List<FsFile> incoming,
  ) {
    final before = files.length;
    files.addAll(incoming.where((file) => seen.add(file.path)));
    return files.length - before;
  }

  /// 拉一页目录，对「连响应都没拿到 / 网关抖动」这类瞬时错误自动重试一次。
  ///
  /// 大目录枚举偶尔会跨过一个网络抖动，重试一次比直接甩给用户「超时」体验好；
  /// 401/403/404 这类业务错误照常抛出，交给 [load] 的状态机处理。
  Future<FsListResult> _listWithRetry(
    AlistClient client, {
    required bool refresh,
    required int page,
    int? perPage,
  }) {
    final cancelToken = CancelToken();
    final pageSize = perPage ?? _pageSize;
    final password = _password;

    Future<FsListResult> request() async {
      for (var attempt = 1; ; attempt++) {
        try {
          return await client.list(
            path: path,
            refresh: refresh,
            page: page,
            perPage: pageSize,
            password: password,
            receiveTimeout: _listTimeout,
            cancelToken: cancelToken,
          );
        } on AlistException catch (error) {
          if (cancelToken.isCancelled || !_isTransient(error) || attempt >= 2) {
            rethrow;
          }
          appLogger.warn('目录', '加载 $path 第 $page 页失败，重试一次：${error.message}');
          await Future<void>.delayed(const Duration(milliseconds: 600));
          if (cancelToken.isCancelled) rethrow;
        }
      }
    }

    // 收包超时只限制两段数据之间的间隔；慢响应和自动重试共用一次总时限。
    return request().timeout(
      _listTimeout,
      onTimeout: () {
        cancelToken.cancel('directory page deadline');
        throw AlistException('读取目录超时，请重试', statusCode: 408);
      },
    );
  }

  /// 滚动到底时补拉下一页。
  ///
  /// 失败后保留已经显示的文件，等待用户在底部显式重试。
  Future<void> loadMore({bool manual = false}) async {
    final mode = ref.read(preferencesProvider).paginationType;
    if (mode == FilePaginationType.pagination ||
        (!manual && (mode != FilePaginationType.loadMore || state.moreFailed))) {
      return;
    }
    if (!state.hasMore ||
        state.isLoading ||
        state.isRefreshing ||
        state.isLoadingMore) {
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    final serial = _requestSerial;
    final nextPage = _loadedPage + 1;
    state = state.copyWith(isLoadingMore: true, moreFailed: false);
    try {
      final result = await _listWithRetry(
        client,
        refresh: false,
        page: nextPage,
      );
      if (serial != _requestSerial) {
        return;
      }
      _loadedPage = nextPage;
      final merged = [...state.files];
      final seen = state.files.map((file) => file.path).toSet();
      final added = _appendNew(merged, seen, result.content);
      final total = result.hasReportedTotal && result.total > 0
          ? result.total
          : state.total;
      state = state.copyWith(
        files: merged,
        total: total,
        isLoadingMore: false,
        hasMore: added > 0 &&
            _hasNext(result, merged.length, _pageSize, fallbackTotal: total),
        page: nextPage,
      );
      ref.read(directorySnapshotsProvider.notifier).record(state);
      appLogger.debug(
        '目录',
        '加载 $path：第 $nextPage 页，累计 ${state.files.length} 项',
      );
    } on AlistException catch (error) {
      if (serial != _requestSerial) {
        return;
      }
      appLogger.warn('目录', '加载下一页失败：${error.message}');
      state = state.copyWith(isLoadingMore: false, moreFailed: true);
    } on Object catch (error) {
      if (serial != _requestSerial) {
        return;
      }
      appLogger.warn('目录', '加载下一页失败（未预期）：$error');
      state = state.copyWith(isLoadingMore: false, moreFailed: true);
    }
  }

  /// 「分页」模式下跳到指定页（从 1 开始），并重新拉该页。
  Future<void> goToPage(int page) async {
    if (ref.read(preferencesProvider).paginationType !=
        FilePaginationType.pagination) {
      return;
    }
    _currentPage = page < 1 ? 1 : page;
    await load(refresh: false);
  }

  /// 分页方式 / 每页数量变化后调用：回到第 1 页重新加载，让新设置立即生效。
  void applyPaginationChange() {
    _currentPage = 1;
    unawaited(load(refresh: false, showLoading: state.files.isEmpty));
  }

  /// 处理 401：token 失效不该变成一个「让用户点重试」的错误。
  ///
  /// 客户端的 `_request` 已经用账号密码自动续过一次 token；还走到这里说明那次
  /// 续期没成。这里再显式续一次（覆盖 token 为空等没触发续期的情况）：
  /// - 续上了 → 换 token 后补拉一次；
  /// - 仍失败但凭据没被判失效（网络 / 临时问题）→ 按普通错误展示，允许重试；
  /// - 凭据确实失效 → 标记会话过期，根路由回登录页重新认证，目录里不留重试。
  Future<void> _handleUnauthorized({
    required int serial,
    required AlistClient client,
    required bool allowRelogin,
  }) async {
    if (allowRelogin) {
      final account = ref.read(activeAccountProvider);
      if (account != null) {
        final refreshed = await ref
            .read(tokenRefreshProvider)
            .refresh(account.id, client.token);
        if (serial != _requestSerial) {
          return;
        }
        if (refreshed != null &&
            refreshed.isNotEmpty &&
            refreshed != client.token) {
          client.token = refreshed;
          await load(refresh: true, retriedAuth: true);
          return;
        }
      }
    }

    if (ref.read(sessionExpiredProvider)) {
      // 凭据失效：根路由马上切登录页。这里只给加载态，绝不给「重试」。
      state = state.copyWith(
        isLoading: true,
        isRefreshing: false,
        clearError: true,
        unauthorized: true,
      );
      return;
    }

    // 没被判成凭据问题，多半是网络 / 临时故障：按普通错误展示，可重试。
    state = state.copyWith(
      isLoading: false,
      isRefreshing: false,
      error: '登录状态校验失败，请检查网络后重试',
      unauthorized: false,
    );
  }

  /// 本地立即摘掉若干项，不等重新拉列表。
  ///
  /// 删除 / 移动成功后先用它把行去掉（配合页面的折叠动画），
  /// 再调 [invalidateSelf] 让服务端列表回来对齐。
  void removeLocally(Iterable<String> paths) {
    final targets = paths.toSet();
    if (targets.isEmpty) {
      return;
    }
    state = state.copyWith(
      files: [
        for (final file in state.files)
          if (!targets.contains(file.path)) file,
      ],
    );
  }

  /// 上传 / 删除 / 改名后重新拉取，避免整页闪烁。
  void invalidateSelf() {
    unawaited(load());
  }
}

final directoryProvider =
    NotifierProvider.family<DirectoryNotifier, DirectoryState, String>(
      DirectoryNotifier.new,
    );

/// 每个目录最近一次成功加载的结果。
///
/// 预测性返回的底图用它兜底：即使 provider 因为某种原因重新进入加载态
/// （进程刚起、被回收、正在刷新），预览也永远画「离开时的样子」，
/// 而不是先闪一个空目录 / 加载中，再把手势松开时才把数据弹出来。
class DirectorySnapshotsNotifier extends Notifier<Map<String, DirectoryState>> {
  static const _limit = 20;

  @override
  Map<String, DirectoryState> build() => const {};

  void record(DirectoryState directory) {
    if (directory.files.isEmpty ||
        directory.error != null ||
        directory.needsPassword) {
      return;
    }
    final next = {...state, directory.path: directory};
    // 超过上限就丢掉最早写入的那一页，避免长时间使用后无限增长。
    while (next.length > _limit) {
      next.remove(next.keys.first);
    }
    state = next;
  }
}

final directorySnapshotsProvider =
    NotifierProvider<DirectorySnapshotsNotifier, Map<String, DirectoryState>>(
      DirectorySnapshotsNotifier.new,
    );

/// 当前浏览的路径栈，最后一项是当前目录。
class NavigationStackNotifier extends Notifier<List<String>> {
  @override
  List<String> build() => const ['/'];

  String get current => state.isEmpty ? '/' : state.last;

  void enter(String path) {
    if (state.contains(path)) {
      // 回退到已存在的层级，而不是无限叠加
      state = state.sublist(0, state.indexOf(path) + 1);
      return;
    }
    state = [...state, path];
  }

  /// 返回上一级；已经在根目录时返回 false，交给系统返回键处理。
  bool pop() {
    if (state.length <= 1) {
      return false;
    }
    state = state.sublist(0, state.length - 1);
    return true;
  }

  /// 直接跳到任意目录，并把栈补成完整层级。
  ///
  /// 书签可能指向一个和当前栈毫无关系的深层目录，用 [enter]
  /// 会把它当成「当前目录的子级」追加，返回时会跳回原来那层，很怪。
  /// 这里按路径重新铺一遍祖先链，返回键就能一层层正常退。
  void jumpTo(String path) {
    if (path.isEmpty || path == '/') {
      state = const ['/'];
      return;
    }
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    final stack = <String>['/'];
    var accumulated = '';
    for (final segment in segments) {
      accumulated = '$accumulated/$segment';
      stack.add(accumulated);
    }
    state = stack;
  }

  void reset(String path) =>
      state = ['/', if (path != '/' && path.isNotEmpty) path];
}

/// 把 `FsFile.thumb` 变成 `Image.network` 能直接用的 URL（带鉴权头）。
///
/// 之前页面直接把 `file.thumb` 丢给 `Image.network`：私有站点上
/// 这些路径要 `Authorization` 才能取到，结果网格里全是没有图的灰块。
final thumbnailUrlProvider = Provider<String? Function(String thumb)>((ref) {
  final client = ref.watch(alistClientProvider);
  if (client == null) {
    return (thumb) => thumb.trim().isEmpty ? null : thumb;
  }
  return client.thumbnailUrlOf;
});

/// 取缩略图所需的请求头。
final thumbnailHeadersProvider =
    Provider<Map<String, String>? Function(String thumb)>((ref) {
      final client = ref.watch(alistClientProvider);
      if (client == null) {
        return (_) => null;
      }
      return client.thumbnailHeadersOf;
    });

final navigationStackProvider =
    NotifierProvider<NavigationStackNotifier, List<String>>(
      NavigationStackNotifier.new,
    );

/// 当前目录地址。
final currentPathProvider = Provider<String>(
  (ref) => ref.watch(navigationStackProvider).lastOrNull ?? '/',
);

/// 当前目录的数据，已排序。
final currentDirectoryProvider = Provider<DirectoryState>((ref) {
  final path = ref.watch(currentPathProvider);
  final raw = ref.watch(directoryProvider(path));
  final preferences = ref.watch(preferencesProvider);
  return raw.copyWith(files: applyView(raw.files, preferences: preferences));
});

// -----------------------------------------------------------------------------
// 搜索
// -----------------------------------------------------------------------------

class SearchState {
  const SearchState({
    this.query = '',
    this.results = const [],
    this.isLoading = false,
    this.error,
    this.scope = 0,
    this.kind = 0,
    this.currentDirOnly = false,
  });

  final String query;
  final List<FsFile> results;
  final bool isLoading;
  final String? error;

  /// 0 全部 / 1 仅文件夹 / 2 仅文件
  final int scope;

  /// 结果类型过滤：0 全部 / 1 图片 / 2 视频 / 3 音频 / 4 文档 / 5 其它。
  /// 只在客户端对已拿到的结果过滤，不再打一次网络。
  final int kind;

  /// 只搜当前目录（true）还是全站（false，默认）。
  final bool currentDirOnly;

  bool get hasQuery => query.trim().isNotEmpty;
  bool get isEmpty =>
      hasQuery && !isLoading && error == null && results.isEmpty;

  SearchState copyWith({
    String? query,
    List<FsFile>? results,
    bool? isLoading,
    String? error,
    bool clearError = false,
    int? scope,
    int? kind,
    bool? currentDirOnly,
  }) => SearchState(
    query: query ?? this.query,
    results: results ?? this.results,
    isLoading: isLoading ?? this.isLoading,
    error: clearError ? null : (error ?? this.error),
    scope: scope ?? this.scope,
    kind: kind ?? this.kind,
    currentDirOnly: currentDirOnly ?? this.currentDirOnly,
  );
}

class SearchNotifier extends Notifier<SearchState> {
  Timer? _debounce;
  int _serial = 0;

  /// 最近一次请求拿到的原始结果。切换「类型过滤」时只在本地重筛，
  /// 不再往返一次网络——否则每点一下筛选都要转圈。
  List<FsFile> _raw = const [];

  @override
  SearchState build() {
    ref.onDispose(() => _debounce?.cancel());
    return const SearchState();
  }

  /// 输入防抖 350ms，避免每次按键都打请求。
  void type(String query) {
    _debounce?.cancel();
    if (query.trim().isEmpty) {
      _raw = const [];
      state = state.copyWith(
        query: query,
        clearError: true,
        results: const [],
        isLoading: false,
      );
      return;
    }
    // 立刻进入加载态：避免「刚敲第一个字、结果还是空」时闪一下无结果。
    state = state.copyWith(query: query, clearError: true, isLoading: true);
    _debounce = Timer(const Duration(milliseconds: 350), () => _run());
  }

  void setScope(int scope) {
    state = state.copyWith(scope: scope);
    if (state.hasQuery) {
      unawaited(_run());
    }
  }

  /// 类型过滤：纯本地重筛，不触发网络。
  void setKind(int kind) {
    state = state.copyWith(kind: kind, results: _applyKind(_raw, kind));
  }

  /// 仅当前目录 / 全站：需要重新请求（parent 变了）。
  void setCurrentDirOnly(bool value) {
    if (state.currentDirOnly == value) {
      return;
    }
    state = state.copyWith(currentDirOnly: value);
    if (state.hasQuery) {
      unawaited(_run());
    }
  }

  List<FsFile> _applyKind(List<FsFile> input, int kind) {
    // 只看文件夹时没有「类型」可言，直接返回，避免把文件夹过滤成空。
    if (kind == 0 || state.scope == 1) {
      return input;
    }
    return [
      for (final file in input)
        if (!file.isDir && _matchesKind(file, kind)) file,
    ];
  }

  bool _matchesKind(FsFile file, int kind) {
    final preview = previewKindOf(file);
    return switch (kind) {
      1 => preview == PreviewKind.image,
      2 => preview == PreviewKind.video,
      3 => preview == PreviewKind.audio,
      4 => preview == PreviewKind.pdf || preview == PreviewKind.text,
      5 => preview == PreviewKind.other,
      _ => true,
    };
  }

  Future<void> refresh() async {
    if (state.hasQuery) {
      await _run();
    }
  }

  Future<void> _run() async {
    final client = ref.read(alistClientProvider);
    final query = state.query.trim();
    if (client == null || query.isEmpty) {
      return;
    }
    final serial = ++_serial;
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final result = await client.search(
        // 「仅当前目录」时把 parent 收窄到当前目录；否则全站从根搜。
        parent: state.currentDirOnly ? ref.read(currentPathProvider) : '/',
        keywords: query,
        scope: state.scope,
        perPage: 100,
      );
      if (serial != _serial) {
        return;
      }
      _raw = result.content;
      state = state.copyWith(
        results: _applyKind(_raw, state.kind),
        isLoading: false,
      );
    } on AlistException catch (error) {
      if (serial != _serial) {
        return;
      }
      state = state.copyWith(isLoading: false, error: error.message);
    }
  }

  void clear() {
    _debounce?.cancel();
    _serial++;
    _raw = const [];
    state = const SearchState();
  }
}

final searchProvider = NotifierProvider<SearchNotifier, SearchState>(
  SearchNotifier.new,
);

// -----------------------------------------------------------------------------
// 搜索历史
// -----------------------------------------------------------------------------

/// 最近搜索过的关键词，全局共享（不按站点分）。
///
/// 只存关键词，不存结果；点一下回填输入框重新搜，省得每次重敲。
class SearchHistoryNotifier extends Notifier<List<String>> {
  static const _max = 10;

  @override
  List<String> build() {
    try {
      return ref.read(preferencesStoreProvider).readSearchHistory();
    } on Object {
      return const [];
    }
  }

  void _commit(List<String> next) {
    state = next;
    try {
      unawaited(
        ref.read(preferencesStoreProvider).writeSearchHistory(next),
      );
    } on Object {
      // 没有持久化时只在内存生效
    }
  }

  void add(String query) {
    final value = query.trim();
    if (value.isEmpty) {
      return;
    }
    final next = <String>[
      value,
      for (final item in state)
        if (item != value) item,
    ];
    _commit(next.length > _max ? next.sublist(0, _max) : next);
  }

  void clear() {
    if (state.isEmpty) {
      return;
    }
    _commit(const []);
  }
}

final searchHistoryProvider =
    NotifierProvider<SearchHistoryNotifier, List<String>>(
      SearchHistoryNotifier.new,
    );

