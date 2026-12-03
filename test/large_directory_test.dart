import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/providers/app_providers.dart';
import 'package:openlist_app/src/providers/file_providers.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:openlist_app/src/utils/app_logger.dart';

const _path = '/large';
final _directory = directoryProvider(_path);

void main() {
  test('显示隐藏文件时，不对空的常量列表或服务端顺序做原地排序', () {
    const preferences = AppPreferences(showHiddenFiles: true);
    expect(applyView(const [], preferences: preferences), isEmpty);
    final raw = FsListResult.fromJson({
      'content': [
        {'name': 'z'},
        {'name': '.a'},
      ],
    }).content;
    expect(applyView(raw, preferences: preferences).map((f) => f.name), [
      '.a',
      'z',
    ]);
    expect(raw.map((f) => f.name), ['z', '.a']);
  });

  test('2,000 项而服务端不返回 total，先显示 30 项，再继续到最后', () async {
    final adapter = _DirectoryAdapter();
    final container = _container(adapter);
    final first = await _waitFor(
      container,
      (state) => !state.isLoading && state.files.isNotEmpty,
    );
    expect(first.files, hasLength(30));
    expect(first.hasMore, isTrue);
    expect(adapter.pages, [1]);

    final notifier = container.read(_directory.notifier);
    for (var page = 2; page <= 67; page++) {
      await notifier.loadMore();
    }
    final complete = container.read(_directory);
    expect(complete.files, hasLength(2000));
    expect(complete.files.map((file) => file.path).toSet(), hasLength(2000));
    expect(complete.hasMore, isFalse);
    expect(adapter.pages, List.generate(67, (i) => i + 1));
  });

  test('切回加载更多时保留已显示文件，直到新首批返回', () async {
    final adapter = _DirectoryAdapter();
    final container = _container(adapter, mode: FilePaginationType.pagination);
    await _waitFor(container, (state) => !state.isLoading);
    final notifier = container.read(_directory.notifier);
    await notifier.goToPage(2);
    expect(container.read(_directory).files.first.name, 'file-30.txt');

    final resume = Completer<void>();
    adapter.pageOne = resume;
    container.read(preferencesProvider.notifier)
        .setPaginationType(FilePaginationType.loadMore);
    notifier.refreshIfStale();
    final waiting = container.read(_directory);
    expect(waiting.isLoading, isFalse);
    expect(waiting.isRefreshing, isTrue);
    expect(waiting.files.first.name, 'file-30.txt');

    resume.complete();
    final first = await _waitFor(container, (state) => !state.isRefreshing);
    expect(first.files.first.name, 'file-0.txt');
    expect(first.hasMore, isTrue);
    expect(adapter.pages, [1, 2, 1]);
  });

  test('全部模式先交付首屏；服务端重复返回同一页时停止', () async {
    final pageTwo = Completer<void>();
    final adapter = _DirectoryAdapter()
      ..repeatFirst = true
      ..pageTwo = pageTwo;
    final container = _container(adapter, mode: FilePaginationType.all);
    final first = await _waitFor(
      container,
      (state) => !state.isLoading && state.files.isNotEmpty,
    );
    expect(first.files, hasLength(30));
    expect(first.isLoadingMore, isTrue);
    pageTwo.complete();

    final loaded = await _waitFor(container, (state) => !state.isLoadingMore);
    expect(loaded.files, hasLength(30));
    expect(loaded.hasMore, isFalse);
    expect(adapter.pages, [1, 2]);
  });

  test('第二页超时不遮住首屏或循环重试，手动重试仍请求第二页', () async {
    final adapter = _DirectoryAdapter()..failPage = 2;
    final container = _container(adapter);
    await _waitFor(container, (state) => !state.isLoading);
    final notifier = container.read(_directory.notifier);
    await notifier.loadMore();
    final failed = container.read(_directory);
    expect(failed.files, hasLength(30));
    expect(failed.moreFailed, isTrue);
    expect(failed.hasMore, isTrue);
    expect(adapter.pages, [1, 2, 2]);

    await notifier.loadMore();
    expect(adapter.pages, [1, 2, 2]);
    adapter.failPage = null;
    await notifier.loadMore(manual: true);
    expect(container.read(_directory).files, hasLength(60));
    expect(container.read(_directory).moreFailed, isFalse);
    expect(adapter.pages, [1, 2, 2, 2]);
  });

  test('旧页全被隐藏时，刷新不等恢复后的第二页才显示新首批', () async {
    final adapter = _DirectoryAdapter()..hidden = true;
    final container = _container(adapter);
    await _waitFor(container, (state) => !state.isLoading);
    final notifier = container.read(_directory.notifier);
    await notifier.loadMore();

    final resume = Completer<void>();
    adapter
      ..hidden = false
      ..pageTwo = resume;
    final refreshed = notifier.load();
    try {
      final first = await _waitFor(
        container,
        (state) => state.files.isNotEmpty &&
            state.files.first.name == 'file-0.txt',
      );
      expect(first.files, hasLength(30));
      expect(first.isLoading, isFalse);
      expect(first.isRefreshing, isTrue);
    } finally {
      resume.complete();
      await refreshed;
    }
    expect(container.read(_directory).files, hasLength(60));
  });

  test('已有两页时重新打开，非强制刷新；网关超时仍保留后续游标', () async {
    final adapter = _DirectoryAdapter();
    final container = _container(adapter);
    await _waitFor(container, (state) => !state.isLoading);
    final notifier = container.read(_directory.notifier);
    await notifier.loadMore();
    adapter.failPage = 1;
    notifier.refreshIfStale(maxAge: const Duration(seconds: -1));
    final preserved = await _waitFor(container, (state) => !state.isRefreshing);
    expect(preserved.files, hasLength(60));
    expect(preserved.error, isNull);
    expect(adapter.refreshFlags, everyElement(isFalse));

    adapter.failPage = null;
    await notifier.loadMore();
    expect(adapter.pages, [1, 2, 1, 1, 3]);
    expect(container.read(_directory).files, hasLength(90));
  });
}

ProviderContainer _container(
  _DirectoryAdapter adapter, {
  FilePaginationType mode = FilePaginationType.loadMore,
}) {
  final wasLogging = appLogger.enabled;
  appLogger.enabled = false;
  addTearDown(() => appLogger.enabled = wasLogging);
  final client = AlistClient(
    baseUrl: 'https://openlist.example',
    dio: Dio()..httpClientAdapter = adapter,
  );
  addTearDown(client.close);
  final container = ProviderContainer(overrides: [
    alistClientProvider.overrideWithValue(client),
    activeAccountProvider.overrideWithValue(null),
  ]);
  addTearDown(container.dispose);
  container.read(preferencesProvider.notifier).setPaginationType(mode);
  return container;
}

Future<DirectoryState> _waitFor(
  ProviderContainer container,
  bool Function(DirectoryState) predicate,
) async {
  final result = Completer<DirectoryState>();
  final sub = container.listen(_directory, (_, state) {
    if (predicate(state) && !result.isCompleted) result.complete(state);
  }, fireImmediately: true);
  try {
    return await result.future.timeout(const Duration(seconds: 5));
  } finally {
    sub.close();
  }
}

class _DirectoryAdapter implements HttpClientAdapter {
  final pages = <int>[];
  final refreshFlags = <bool>[];
  int? failPage;
  bool repeatFirst = false;
  bool hidden = false;
  Completer<void>? pageTwo;
  Completer<void>? pageOne;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final request = options.data as Map;
    final page = request['page'] as int;
    final pageSize = request['per_page'] as int;
    pages.add(page);
    refreshFlags.add(request['refresh'] as bool);
    if (page == failPage) {
      return ResponseBody.fromString(
        jsonEncode({'code': 504, 'message': 'gateway timeout'}),
        504,
      );
    }
    if (page == 1) await pageOne?.future;
    if (page == 2) await pageTwo?.future;
    final start = repeatFirst ? 0 : (page - 1) * pageSize;
    final stop = math.min(start + pageSize, 2000);
    return ResponseBody.fromString(
      jsonEncode({
        'code': 200,
        'data': {
          'content': [
            for (var i = start; i < stop; i++)
              {'name': '${hidden ? '.' : ''}file-$i.txt'},
          ],
        },
      }),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
