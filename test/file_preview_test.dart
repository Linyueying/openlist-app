import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/api/alist_client.dart';
import 'package:openlist_app/src/l10n/app_localizations.dart';
import 'package:openlist_app/src/pages/file_detail_page.dart';
import 'package:openlist_app/src/providers/app_providers.dart';
import 'package:openlist_app/src/theme/openlist_theme.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:openlist_app/src/utils/app_logger.dart';
import 'package:openlist_app/src/utils/preview_kind.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 预览类型判定 + 文本预览的真实渲染。
void main() {
  FsFile file(String name, {int type = 0, bool isDir = false}) => FsFile(
    name: name,
    path: '/$name',
    size: 11,
    isDir: isDir,
    modified: null,
    type: type,
    thumb: '',
  );

  group('previewKindOf', () {
    test('服务端类型优先', () {
      expect(previewKindOf(file('a.bin', type: 5)), PreviewKind.image);
      expect(previewKindOf(file('a.bin', type: 2)), PreviewKind.video);
      expect(previewKindOf(file('a.bin', type: 3)), PreviewKind.audio);
      expect(previewKindOf(file('a.bin', type: 4)), PreviewKind.text);
    });

    test('type 为 0 时按扩展名兜底', () {
      expect(previewKindOf(file('movie.MKV')), PreviewKind.video);
      expect(previewKindOf(file('song.flac')), PreviewKind.audio);
      expect(previewKindOf(file('cover.HEIC')), PreviewKind.image);
      expect(previewKindOf(file('report.pdf')), PreviewKind.pdf);
      expect(previewKindOf(file('notes.md')), PreviewKind.text);
      expect(previewKindOf(file('main.dart')), PreviewKind.text);
      expect(previewKindOf(file('config.yaml')), PreviewKind.text);
      expect(previewKindOf(file('subtitle.srt')), PreviewKind.text);
      expect(previewKindOf(file('archive.7z')), PreviewKind.other);
    });

    test('目录永远不预览', () {
      expect(
        previewKindOf(file('folder.txt', type: 4, isDir: true)),
        PreviewKind.other,
      );
    });
  });

  group('文件详情页', () {
    late bool logging;

    setUp(() {
      logging = appLogger.enabled;
      appLogger.enabled = false;
    });

    tearDown(() => appLogger.enabled = logging);

    Future<void> pump(WidgetTester tester, FsFile target) async {
      SharedPreferences.setMockInitialValues({});
      final store = PreferencesStore(await SharedPreferences.getInstance());
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            preferencesStoreProvider.overrideWithValue(store),
            alistClientProvider.overrideWithValue(
              AlistClient(
                baseUrl: 'https://pan.example.com',
                dio: Dio()..httpClientAdapter = _TextAdapter(),
              ),
            ),
          ],
          child: PrismApp(
            title: 'test',
            theme: OpenListTheme.light(const AppPreferences()),
            darkTheme: OpenListTheme.dark(const AppPreferences()),
            localizationsDelegates: const [
              AppUiLocalizations.delegate,
              DefaultWidgetsLocalizations.delegate,
            ],
            supportedLocales: const [Locale('zh', 'CN')],
            locale: const Locale('zh', 'CN'),
            home: FileDetailPage(file: target, path: target.path),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('文本文件就地渲染内容', (tester) async {
      await pump(tester, file('notes.txt'));

      final selectable = tester.widget<SelectableText>(
        find.byType(SelectableText).first,
      );
      expect(selectable.data, contains('hello openlist'));
    });

    testWidgets('视频文件给出播放卡片而不是内嵌播放器', (tester) async {
      await pump(tester, file('movie.mkv'));

      expect(find.text('用内置播放器播放'), findsOneWidget);
    });
  });
}

/// `/api/fs/get` + 文本下载的假服务。
class _TextAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path == '/api/fs/get') {
      return ResponseBody.fromString(
        jsonEncode({
          'code': 200,
          'data': {
            'name': 'notes.txt',
            'size': 14,
            'is_dir': false,
            'raw_url': 'https://pan.example.com/d/notes.txt',
            'provider': 'local',
          },
        }),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    return ResponseBody.fromString(
      'hello openlist',
      200,
      headers: {
        Headers.contentTypeHeader: ['text/plain; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
