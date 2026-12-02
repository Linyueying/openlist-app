import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/icons/app_glyphs.dart';
import 'package:openlist_app/src/l10n/app_localizations.dart';
import 'package:openlist_app/src/pages/transfers_page.dart';
import 'package:openlist_app/src/providers/transfer_providers.dart';
import 'package:openlist_app/src/theme/openlist_theme.dart';
import 'package:openlist_app/src/theme/preferences.dart';
import 'package:openlist_app/src/widgets/file_visuals.dart';
import 'package:openlist_app/src/widgets/motion.dart';
import 'package:prism_ui/prism_ui.dart';

/// 传输卡片的显示：进度条真的会填、百分比是静态数字、
/// 完成后不铺英文路径而是给可点的动作。
void main() {
  Future<void> pump(
    WidgetTester tester,
    List<TransferTask> tasks, {
    TransferNotifier? notifier,
  }) async {
    // bySemanticsLabel 要等语义树生成；这里统一开一个 handle
    final semantics = tester.ensureSemantics();
    addTearDown(semantics.dispose);
    tester.view.physicalSize = const Size(3000, 6300);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          transferProvider.overrideWith(() => notifier ?? _FakeTransfers(tasks)),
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
          home: const TransfersPage(glyph: AppGlyphs.transfers),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('进度条填充有高度（不是只有轨道）', (tester) async {
    await pump(tester, [_running(50, 100)]);

    final fill = find.descendant(
      of: find.byType(SlimProgressBar),
      matching: find.byType(FractionallySizedBox),
    );
    final size = tester.getSize(fill);
    expect(size.height, greaterThan(0), reason: '填充条必须真的画出来');
    expect(size.width, greaterThan(0));
  });

  testWidgets('下载中只用进度条显示字节进度与百分比', (tester) async {
    await pump(tester, [_running(1536, 2048)]);

    expect(find.text('1.5 KB / 2.0 KB'), findsOneWidget);
    expect(find.text('75%'), findsOneWidget);
    expect(find.byType(SlimProgressBar), findsOneWidget);
    expect(find.byType(ProgressRing), findsNothing);
  });

  testWidgets('未知下载大小时不显示虚假的百分比', (tester) async {
    await pump(tester, [_running(1536, 0)]);

    expect(find.byType(SlimProgressBar), findsOneWidget);
    expect(find.byType(ProgressRing), findsNothing);
    expect(find.textContaining('已下载 1.5 KB'), findsOneWidget);
    expect(find.text('0%'), findsNothing);
  });

  testWidgets('运行中的任务给暂停键，点它走 notifier.pause', (tester) async {
    final fake = _RecordingTransfers(<TransferTask>[_running(50, 100)]);
    await pump(tester, <TransferTask>[_running(50, 100)], notifier: fake);

    // 外层 Semantics 与 PressRegion 内层的语义注解可能合并成多个候选节点，
    // 只断言至少有一个，点第一个即可。
    final pauseButton = find.bySemanticsLabel(AppStrings.pause);
    expect(pauseButton, findsWidgets);
    expect(find.bySemanticsLabel(AppStrings.cancel), findsWidgets);
    await tester.tap(pauseButton.first);
    await tester.pump();
    expect(fake.paused, <String>['t1']);
  });

  testWidgets('已暂停仍显示断点与继续键，点它走 notifier.resume', (tester) async {
    final task = TransferTask(
      id: 't3',
      name: '电影.mkv',
      path: '/电影/电影.mkv',
      direction: TransferDirection.download,
      status: TransferStatus.paused,
    );
    final fake = _RecordingTransfers(<TransferTask>[task]);
    await pump(tester, <TransferTask>[task], notifier: fake);

    expect(find.text(AppStrings.paused), findsOneWidget);
    expect(find.byType(SlimProgressBar), findsOneWidget);
    expect(find.bySemanticsLabel(AppStrings.pause), findsNothing);
    expect(find.bySemanticsLabel(AppStrings.remove), findsWidgets);
    expect(find.text(AppStrings.resume), findsOneWidget);
    await tester.tap(find.text(AppStrings.resume).first);
    await tester.pump();
    expect(fake.resumed, <String>['t3']);
  });

  testWidgets('完成后优先显示打开与分享', (tester) async {
    await pump(tester, [
      const TransferTask(
        id: 't2',
        name: '电影.mkv',
        path: '/电影/电影.mkv',
        direction: TransferDirection.download,
        total: 2048,
        done: 2048,
        status: TransferStatus.completed,
        localPath: '/storage/emulated/0/Download/OpenList/电影.mkv',
      ),
    ]);

    expect(find.text('已完成 · 2.0 KB'), findsOneWidget);
    expect(find.textContaining('/storage/emulated/0'), findsNothing);
    expect(find.text('打开文件'), findsOneWidget);
    expect(find.text('分享文件'), findsOneWidget);
    expect(find.text('更多'), findsOneWidget);
    expect(find.text('复制路径'), findsNothing);
    expect(find.byType(SlimProgressBar), findsNothing);
  });
}

TransferTask _running(int done, int total) => TransferTask(
  id: 't1',
  name: '大文件.iso',
  path: '/大文件.iso',
  direction: TransferDirection.download,
  total: total,
  done: done,
  status: TransferStatus.running,
);

class _FakeTransfers extends TransferNotifier {
  _FakeTransfers(this.tasks);

  final List<TransferTask> tasks;

  @override
  List<TransferTask> build() => tasks;

  @override
  Future<void> flushQueue() async {}
}

/// 只记录按钮是否连到正确的方法，不真的拉起 _drain。
class _RecordingTransfers extends _FakeTransfers {
  _RecordingTransfers(super.tasks);

  final paused = <String>[];
  final resumed = <String>[];

  @override
  void pause(String id) {
    paused.add(id);
  }

  @override
  void resume(String id) {
    resumed.add(id);
  }
}
