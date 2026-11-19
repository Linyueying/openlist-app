import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../api/alist_client.dart' show FsFile;
import '../icons/app_glyphs.dart';
import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/file_providers.dart';
import '../providers/recent_provider.dart';
import '../widgets/app_feedback.dart';
import '../widgets/file_visuals.dart';
import '../widgets/motion.dart';
import 'admin_page.dart';
import 'file_detail_page.dart';

/// 搜索页：输入即搜（防抖 350ms）。
///
/// 相比最初版本，这里补了三件事：
/// - **最近搜索**：没输入时不再是一张空白提示，而是把搜过的词铺成胶囊，点一下重搜；
/// - **类型过滤**：图片 / 视频 / 音频 / 文档 / 其它，纯本地筛选，不重复打网络；
/// - **路径范围**：全站（默认）/ 仅当前目录，一键切换。
class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key});

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool _isAdmin() {
    try {
      return ref.read(activeAccountProvider)?.isAdmin ?? false;
    } on Object {
      return false;
    }
  }

  void _submit(String value) {
    ref.read(searchProvider.notifier).refresh();
    ref.read(searchHistoryProvider.notifier).add(value);
  }

  void _useHistory(String query) {
    _controller.text = query;
    _controller.selection = TextSelection.fromPosition(
      TextPosition(offset: query.length),
    );
    ref.read(searchProvider.notifier).type(query);
    ref.read(searchHistoryProvider.notifier).add(query);
  }

  Future<void> _openResult(FsFile file, String query) async {
    ref.read(searchHistoryProvider.notifier).add(query);
    if (file.isDir) {
      ref
          .read(recentProvider.notifier)
          .record(path: file.path, name: file.name, isDir: true);
      ref.read(navigationStackProvider.notifier).jumpTo(file.path);
      ref
          .read(directoryProvider(file.path).notifier)
          .refreshIfStale(maxAge: Duration.zero);
      ref.read(searchProvider.notifier).clear();
      if (mounted) {
        Navigator.of(context).pop();
      }
      return;
    }
    ref.read(recentProvider.notifier).record(
      path: file.path,
      name: file.name,
      isDir: false,
      size: file.size,
      type: file.type,
    );
    await Navigator.of(context).push(
      pageRoute<void>(
        (_) => FileDetailPage(file: file, path: file.path),
        name: 'detail',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(searchProvider);
    final notifier = ref.read(searchProvider.notifier);
    final colorScheme = context.colorScheme;

    return Surface(
      color: SurfaceLevel.page.colorOf(colorScheme),
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Row(
                children: [
                  _CircleAction(
                    glyph: AppGlyphs.arrowBack,
                    onPressed: () {
                      notifier.clear();
                      Navigator.of(context).pop();
                    },
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SearchField(
                      controller: _controller,
                      autofocus: true,
                      hintText: AppStrings.searchHint,
                      glyph: AppGlyphs.search,
                      onChanged: notifier.type,
                      onSubmitted: () => _submit(_controller.text),
                    ),
                  ),
                ],
              ),
            ),
            if (state.hasQuery)
              _FilterBar(state: state, notifier: notifier),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                child: _buildBody(context, state, notifier),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    SearchState state,
    SearchNotifier notifier,
  ) {
    if (!state.hasQuery) {
      return _SearchLanding(onPick: _useHistory);
    }
    if (state.isLoading && state.results.isEmpty) {
      return const Center(child: ActivityIndicator.page());
    }
    if (state.error != null) {
      return _SearchError(
        message: state.error!,
        onRetry: notifier.refresh,
        onOpenAdmin: () => Navigator.of(context).push(
          pageRoute<void>((_) => const AdminPage(), name: 'admin'),
        ),
        isAdmin: _isAdmin(),
      );
    }
    if (state.isEmpty) {
      return NullStatus(
        label: AppStrings.emptySearch,
        description: AppStrings.emptySearchHint,
        illustration: Illustration.search,
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
      itemCount: state.results.length,
      separatorBuilder: (_, _) => const SizedBox(height: 2),
      itemBuilder: (context, index) {
        final file = state.results[index];
        return StaggeredFadeIn(
          index: index,
          child: PressRegion(
            onTap: () => _openResult(file, state.query),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
              child: Row(
                children: [
                  FileTypeIcon(
                    type: file.type,
                    isDir: file.isDir,
                    size: 38,
                    extension: file.extension,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          file.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.listTitleStyle,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          file.path,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.listCaptionStyle,
                        ),
                      ],
                    ),
                  ),
                  if (file.isDir)
                    GlyphIcon(
                      AppGlyphs.chevronForward,
                      size: 15,
                      color: context.colorScheme.onSurfaceVariant,
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 结果类型过滤的选项：0 全部 / 1 图片 / 2 视频 / 3 音频 / 4 文档 / 5 其它。
const _kindOptions = <(int, String)>[
  (0, '全部'),
  (1, '图片'),
  (2, '视频'),
  (3, '音频'),
  (4, '文档'),
  (5, '其它'),
];

/// 搜索框下方的一条过滤带：范围（全部/文件夹/文件）+ 路径范围 + 类型。
class _FilterBar extends StatelessWidget {
  const _FilterBar({required this.state, required this.notifier});

  final SearchState state;
  final SearchNotifier notifier;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: SegmentedControl<int>(
            segments: const [(0, '全部'), (1, '文件夹'), (2, '文件')],
            value: state.scope,
            onChanged: notifier.setScope,
          ),
        ),
        SizedBox(
          height: 34,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              // 路径范围：全站 / 仅当前目录
              _KindChip(
                label: state.currentDirOnly ? '当前目录' : '全站',
                glyph: state.currentDirOnly
                    ? AppGlyphs.folder
                    : AppGlyphs.storage,
                active: state.currentDirOnly,
                activeColor: context.colorScheme.tertiary,
                onTap: () =>
                    notifier.setCurrentDirOnly(!state.currentDirOnly),
              ),
              // 文件夹范围下，类型过滤没有意义，隐藏
              if (state.scope != 1) ...[
                const SizedBox(width: 10),
                const _VDivider(),
                const SizedBox(width: 10),
                for (final (kind, label) in _kindOptions) ...[
                  _KindChip(
                    label: label,
                    active: state.kind == kind,
                    onTap: () => notifier.setKind(kind),
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// 一颗过滤胶囊：选中时用强调色实底，未选中是中性底。
class _KindChip extends StatelessWidget {
  const _KindChip({
    required this.label,
    required this.active,
    required this.onTap,
    this.glyph,
    this.activeColor,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;
  final Glyph? glyph;
  final Color? activeColor;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final accent = activeColor ?? colorScheme.primary;
    final fg = active ? colorScheme.onPrimary : colorScheme.onSurfaceVariant;
    return PressRegion(
      onTap: onTap,
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          color: active
              ? accent
              : colorScheme.onSurface.withValues(alpha: 0.06),
          shape: AppShape.full,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (glyph != null) ...[
              GlyphIcon(glyph!, size: 13, color: fg),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: AppTextStyle.caption1.of(context).copyWith(
                fontSize: 12,
                color: fg,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VDivider extends StatelessWidget {
  const _VDivider();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        width: 1,
        height: 16,
        color: context.colorScheme.onSurface.withValues(alpha: 0.12),
      ),
    );
  }
}

/// 还没输入时的落地页：最近搜索 + 引导提示。
class _SearchLanding extends ConsumerWidget {
  const _SearchLanding({required this.onPick});

  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(searchHistoryProvider);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 32),
      children: [
        if (history.isNotEmpty)
          StaggeredFadeIn(
            index: 0,
            child: _HistoryCard(
              history: history,
              onPick: onPick,
              onClear: () => ref.read(searchHistoryProvider.notifier).clear(),
            ),
          ),
        SizedBox(height: history.isNotEmpty ? 48 : 96),
        const _SearchHint(),
      ],
    );
  }
}

/// 「最近搜索」卡：一屏胶囊，点一下即回填重搜。
class _HistoryCard extends StatelessWidget {
  const _HistoryCard({
    required this.history,
    required this.onPick,
    required this.onClear,
  });

  final List<String> history;
  final ValueChanged<String> onPick;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 16),
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(colorScheme),
        shape: AppShape.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              GlyphIcon(
                AppGlyphs.history,
                size: 16,
                color: colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Text(
                '最近搜索',
                style: AppTextStyle.subheadline
                    .of(context)
                    .copyWith(
                      color: colorScheme.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
              ),
              const Spacer(),
              PressRegion(
                onTap: onClear,
                child: Container(
                  height: 26,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  alignment: Alignment.center,
                  decoration: ShapeDecoration(
                    color: colorScheme.onSurface.withValues(alpha: 0.05),
                    shape: AppShape.full,
                  ),
                  child: Text(
                    '清除',
                    style: AppTextStyle.caption1.of(context).copyWith(
                      fontSize: 11,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in history)
                _HistoryChip(label: item, onTap: () => onPick(item)),
            ],
          ),
        ],
      ),
    );
  }
}

class _HistoryChip extends StatelessWidget {
  const _HistoryChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: onTap,
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: ShapeDecoration(
          color: colorScheme.primary.withValues(alpha: 0.08),
          shape: AppShape.full,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            GlyphIcon(
              AppGlyphs.search,
              size: 12,
              color: colorScheme.primary,
            ),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 180),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.caption1.of(context).copyWith(
                  fontSize: 12,
                  color: colorScheme.onSurface,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 搜索出错：先给重试，再点出「多半是没建索引」和自助入口。
class _SearchError extends StatelessWidget {
  const _SearchError({
    required this.message,
    required this.onRetry,
    required this.onOpenAdmin,
    required this.isAdmin,
  });

  final String message;
  final VoidCallback onRetry;
  final VoidCallback onOpenAdmin;
  final bool isAdmin;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: colorScheme.error.withValues(alpha: 0.1),
                shape: AppShape.full,
              ),
              child: GlyphIcon(
                AppGlyphs.close,
                size: 26,
                color: colorScheme.error,
              ),
            ),
            const SizedBox(height: 16),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(
              '站点可能尚未建立搜索索引。',
              textAlign: TextAlign.center,
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: 150,
              child: FilledButton(
                onPressed: onRetry,
                child: const Text(AppStrings.retry),
              ),
            ),
            if (isAdmin) ...[
              const SizedBox(height: 4),
              PressRegion(
                onTap: onOpenAdmin,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: Text(
                    '去管理后台重建索引',
                    style: AppTextStyle.caption1.of(context).copyWith(
                      color: colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SearchHint extends StatelessWidget {
  const _SearchHint();

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 64,
          height: 64,
          alignment: Alignment.center,
          decoration: ShapeDecoration(
            color: colorScheme.primary.withValues(alpha: 0.08),
            shape: AppShape.full,
          ),
          child: GlyphIcon(
            AppGlyphs.search,
            size: 28,
            color: colorScheme.primary,
          ),
        ),
        const SizedBox(height: 14),
        Text(
          '搜索你的网盘',
          style: AppTextStyle.headline
              .of(context)
              .copyWith(color: colorScheme.onSurface),
        ),
        const SizedBox(height: 6),
        Text(
          '输入文件名或文件夹名，可切换全站 / 当前目录',
          style: AppTextStyle.caption1
              .of(context)
              .copyWith(color: colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _CircleAction extends StatelessWidget {
  const _CircleAction({required this.glyph, required this.onPressed});

  final Glyph glyph;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: onPressed,
      child: Container(
        width: 38,
        height: 38,
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          color: SurfaceLevel.block.colorOf(colorScheme),
          shape: AppShape.circle,
        ),
        child: GlyphIcon(glyph, size: 18, color: colorScheme.onSurfaceVariant),
      ),
    );
  }
}
