import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../icons/app_glyphs.dart';
import '../providers/file_action_providers.dart';
import '../providers/server_task_providers.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_text_field.dart';
import '../widgets/file_visuals.dart';
import '../widgets/motion.dart';
import 'server_tasks_page.dart';

/// 离线下载：把链接交给 OpenList 服务端去下，下完直接落到网盘里。
///
/// 这是 OpenList 的原生能力（`/api/fs/add_offline_download`），
/// 走 aria2 / qBittorrent / Transmission / 115 / 迅雷 等工具。
/// 任务本身在服务端跑，所以提交完就能关 App，
/// 进度要去「任务中心」看。
class OfflineDownloadPage extends ConsumerStatefulWidget {
  const OfflineDownloadPage({super.key, required this.targetPath});

  /// 提交到哪个目录，默认是打开页面时的当前目录。
  final String targetPath;

  @override
  ConsumerState<OfflineDownloadPage> createState() =>
      _OfflineDownloadPageState();
}

class _OfflineDownloadPageState extends ConsumerState<OfflineDownloadPage> {
  final _urlController = TextEditingController();
  late String _target = widget.targetPath;
  String? _tool;
  var _deletePolicy = 'delete_on_upload_succeed';
  var _submitting = false;

  @override
  void initState() {
    super.initState();
    // 剪贴板里如果是链接，直接填进去，省一次复制粘贴
    unawaited(_prefillClipboard());
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _prefillClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text?.trim() ?? '';
      if (text.isEmpty || _urlController.text.isNotEmpty) {
        return;
      }
      // 只接受下载链接类的开头，避免把随便一段文字填进来
      if (text.startsWith('http://') ||
          text.startsWith('https://') ||
          text.startsWith('magnet:') ||
          text.startsWith('ed2k://')) {
        _urlController.text = text;
        if (mounted) {
          setState(() {});
        }
      }
    } on Object {
      // 读剪贴板失败就当没有，不影响主流程
    }
  }

  List<String> get _urls => _urlController.text
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();

  /// 用户真正选中的工具。
  ///
  /// 不在 build 里给 `_tool` 赋值 —— 那等于在渲染过程中改状态，
  /// 目标目录换了导致工具表变化时还会选中一个已不存在的工具。
  /// 这里改成派生：用户选过且仍在列表里就用它，否则回落到第一个。
  String? _effectiveTool(List<String> toolList) {
    final selected = _tool;
    if (selected != null && toolList.contains(selected)) {
      return selected;
    }
    return toolList.isEmpty ? null : toolList.first;
  }

  bool get _canSubmit => _urls.isNotEmpty && !_submitting;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    // 工具列表随目标目录变化：目标存储的原生工具（115/PikPak/迅雷）
    // 只有 path 命中时才会出现
    final tools = ref.watch(offlineDownloadToolsProvider(_target));
    final toolList = tools.value ?? const [];
    final selectedTool = _effectiveTool(toolList);

    return Surface(
      color: SurfaceLevel.page.colorOf(colorScheme),
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _TopBar(
              title: '离线下载',
              onBack: () => Navigator.of(context).pop(),
              onTasks: () => Navigator.of(context).push(
                pageRoute<void>(
                  (_) => const ServerTasksPage(glyph: AppGlyphs.clock),
                  name: 'server-tasks',
                ),
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
                children: [
                  StaggeredFadeIn(index: 0, child: _IntroCard(tools: tools)),
                  const SizedBox(height: 14),
                  StaggeredFadeIn(
                    index: 1,
                    child: _Section(
                      title: '下载链接',
                      hint: '一行一个，支持 http / https / magnet / ed2k',
                      child: _UrlField(
                        controller: _urlController,
                        onChanged: () => setState(() {}),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  StaggeredFadeIn(
                    index: 2,
                    child: _Section(
                      title: '下载工具',
                      hint: '由站点管理员在后台配置',
                      child: tools.isLoading
                          ? const Padding(
                              padding: EdgeInsets.symmetric(vertical: 16),
                              child: Center(child: ActivityIndicator(size: 20)),
                            )
                          : toolList.isEmpty
                          ? _NoToolHint()
                          : _ToolPicker(
                              tools: toolList,
                              selected: selectedTool,
                              onSelected: (name) =>
                                  setState(() => _tool = name),
                            ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  StaggeredFadeIn(
                    index: 3,
                    child: _Section(
                      title: '保存到',
                      hint: '任务完成后文件出现在这个目录',
                      child: _TargetPicker(path: _target, onPick: _pickTarget),
                    ),
                  ),
                  const SizedBox(height: 14),
                  StaggeredFadeIn(
                    index: 4,
                    child: _Section(
                      title: '完成后',
                      hint: '种子任务可让服务端清理临时文件',
                      child: _PolicyPicker(
                        value: _deletePolicy,
                        onChanged: (value) =>
                            setState(() => _deletePolicy = value),
                      ),
                    ),
                  ),
                  const SizedBox(height: 22),
                  StaggeredFadeIn(
                    index: 5,
                    child: _SubmitButton(
                      enabled: _canSubmit,
                      busy: _submitting,
                      count: _urls.length,
                      onPressed: _submit,
                    ),
                  ),
                  const SizedBox(height: 10),
                  StaggeredFadeIn(
                    index: 6,
                    child: Text(
                      '任务提交后在服务端执行，可以退回「任务中心」查看实时进度，'
                      '关闭 App 不影响下载。',
                      textAlign: TextAlign.center,
                      style: AppTextStyle.caption2
                          .of(context)
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickTarget() async {
    final picked = await Navigator.of(context).push<String>(
      pageRoute<String>(
        (_) => DirectoryTreePicker(initialPath: _target, title: '选择保存目录'),
        name: 'dir-picker',
      ),
    );
    if (picked != null && mounted) {
      setState(() => _target = picked);
    }
  }

  Future<void> _submit() async {
    // 用户没点过任何工具时用列表第一个；直接从 provider 读，
    // 避免依赖上一次 build 留下的副本
    final toolList =
        ref.read(offlineDownloadToolsProvider(_target)).value ??
        const <String>[];
    final tool = _effectiveTool(toolList);
    if (tool == null) {
      banner('站点还没有配置离线下载工具', level: BannerLevel.error);
      return;
    }
    setState(() => _submitting = true);
    final result = await ref
        .read(fileActionsProvider)
        .addOfflineDownload(
          path: _target,
          urls: _urls,
          tool: tool,
          deletePolicy: _deletePolicy,
        );
    if (!mounted) {
      return;
    }
    setState(() => _submitting = false);
    if (!result.ok) {
      banner(result.message, level: BannerLevel.error);
      return;
    }
    banner(result.message, level: BannerLevel.success);
    // 立刻拉一次任务列表，让角标与任务中心同步
    unawaited(ref.read(serverTaskProvider.notifier).refresh());
    if (mounted) {
      Navigator.of(context).pop();
    }
  }
}

// -----------------------------------------------------------------------------
// 目录树选择器（移动 / 复制 / 离线下载共用）
// -----------------------------------------------------------------------------

/// 目录树选择器：只选目录，逐级下钻，右上角确认。
class DirectoryTreePicker extends ConsumerStatefulWidget {
  const DirectoryTreePicker({
    super.key,
    required this.initialPath,
    this.title = '选择目录',
    this.disabledPath,
  });

  final String initialPath;
  final String title;

  /// 不允许选择的路径（例如「移动」时排除当前目录），仍可进入查看。
  final String? disabledPath;

  @override
  ConsumerState<DirectoryTreePicker> createState() =>
      _DirectoryTreePickerState();
}

class _DirectoryTreePickerState extends ConsumerState<DirectoryTreePicker> {
  late String _path = widget.initialPath.isEmpty ? '/' : widget.initialPath;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final children = ref.watch(directoryChildrenProvider(_path));
    final disabled =
        widget.disabledPath != null && _path == widget.disabledPath;

    return Surface(
      color: SurfaceLevel.page.colorOf(colorScheme),
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _TopBar(
              title: widget.title,
              onBack: () => Navigator.of(context).pop(),
              trailing: PressRegion(
                onTap: disabled ? null : () => Navigator.of(context).pop(_path),
                child: Opacity(
                  opacity: disabled ? 0.4 : 1,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: ShapeDecoration(
                      color: colorScheme.primary,
                      shape: AppShape.full,
                    ),
                    child: Text(
                      '选这里',
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(color: colorScheme.onPrimary),
                    ),
                  ),
                ),
              ),
            ),
            // 面包屑：每一级都能点，方便往上跳
            SizedBox(
              height: 42,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  for (final crumb in _crumbs(_path))
                    PressRegion(
                      onTap: () => setState(() => _path = crumb.path),
                      child: Container(
                        margin: const EdgeInsets.only(right: 8, top: 6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: ShapeDecoration(
                          color: SurfaceLevel.block.colorOf(colorScheme),
                          shape: AppShape.full,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          crumb.name,
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: children.when(
                loading: () => const Center(child: ActivityIndicator.page()),
                error: (error, _) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      '$error',
                      textAlign: TextAlign.center,
                      style: context.listSubtitleStyle,
                    ),
                  ),
                ),
                data: (nodes) => nodes.isEmpty
                    ? Center(
                        child: Text(
                          '这个目录下没有子目录',
                          style: context.listSubtitleStyle,
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
                        itemCount: nodes.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 2),
                        itemBuilder: (context, index) {
                          final node = nodes[index];
                          return PressRegion(
                            onTap: () => setState(() => _path = node.path),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              child: Row(
                                children: [
                                  const FileTypeIcon(
                                    type: 1,
                                    isDir: true,
                                    size: 34,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text(
                                      node.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: context.listTitleStyle,
                                    ),
                                  ),
                                  GlyphIcon(
                                    AppGlyphs.chevronForward,
                                    size: 14,
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<({String name, String path})> _crumbs(String path) {
    final crumbs = <({String name, String path})>[(name: '根目录', path: '/')];
    var accumulated = '';
    for (final segment in path.split('/').where((s) => s.isNotEmpty)) {
      accumulated = '$accumulated/$segment';
      crumbs.add((name: segment, path: accumulated));
    }
    return crumbs;
  }
}

// -----------------------------------------------------------------------------
// 组件
// -----------------------------------------------------------------------------

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.title,
    required this.onBack,
    this.trailing,
    this.onTasks,
  });

  final String title;
  final VoidCallback onBack;
  final Widget? trailing;
  final VoidCallback? onTasks;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Row(
        children: [
          _CircleAction(glyph: AppGlyphs.arrowBack, onPressed: onBack),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.headline
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
            ),
          ),
          if (onTasks != null) ...[
            _CircleAction(glyph: AppGlyphs.clock, onPressed: onTasks!),
            const SizedBox(width: 8),
          ],
          ?trailing,
        ],
      ),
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
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          color: SurfaceLevel.block.colorOf(colorScheme),
          shape: AppShape.full,
        ),
        child: GlyphIcon(glyph, size: 16, color: colorScheme.onSurface),
      ),
    );
  }
}

class _IntroCard extends StatelessWidget {
  const _IntroCard({required this.tools});

  final AsyncValue<List<String>> tools;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final count = tools.value?.length ?? 0;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: ShapeDecoration(
        color: colorScheme.primary.withValues(alpha: 0.08),
        shape: AppShape.lg,
      ),
      child: Row(
        children: [
          GlyphIcon(AppGlyphs.download, size: 26, color: colorScheme.primary),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('交给服务器去下载', style: context.listTitleStyle),
                const SizedBox(height: 3),
                Text(
                  count > 0 ? '站点已启用 $count 个下载工具' : '站点尚未启用任何下载工具',
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child, this.hint});

  final String title;
  final String? hint;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Row(
            children: [
              Text(
                title,
                style: AppTextStyle.subheadline
                    .of(context)
                    .copyWith(color: colorScheme.onSurface),
              ),
              if (hint != null) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    hint!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.caption2
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                ),
              ],
            ],
          ),
        ),
        child,
      ],
    );
  }
}

class _UrlField extends StatelessWidget {
  const _UrlField({required this.controller, required this.onChanged});

  final TextEditingController controller;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    return AppTextField(
      controller: controller,
      hint: 'https://example.com/file.iso\nmagnet:?xt=urn:btih:…',
      minLines: 4,
      maxLines: 5,
      onChanged: (_) => onChanged(),
    );
  }
}

class _ToolPicker extends StatelessWidget {
  const _ToolPicker({
    required this.tools,
    required this.selected,
    required this.onSelected,
  });

  final List<String> tools;
  final String? selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final tool in tools)
          PressRegion(
            onTap: () => onSelected(tool),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: ShapeDecoration(
                color: tool == selected
                    ? colorScheme.primary
                    : SurfaceLevel.card.colorOf(colorScheme),
                shape: AppShape.full,
              ),
              child: Text(
                tool,
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(
                      color: tool == selected
                          ? colorScheme.onPrimary
                          : colorScheme.onSurface,
                    ),
              ),
            ),
          ),
      ],
    );
  }
}

class _NoToolHint extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(colorScheme),
        shape: AppShape.lg,
      ),
      child: Row(
        children: [
          GlyphIcon(
            AppGlyphs.lock,
            size: 18,
            color: colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '站点没有配置 aria2 / qBittorrent / Transmission 等工具，'
              '需要管理员在 OpenList 后台开启后才能使用。',
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

class _TargetPicker extends StatelessWidget {
  const _TargetPicker({required this.path, required this.onPick});

  final String path;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: onPick,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        decoration: ShapeDecoration(
          color: SurfaceLevel.card.colorOf(colorScheme),
          shape: AppShape.lg,
        ),
        child: Row(
          children: [
            const FileTypeIcon(type: 1, isDir: true, size: 30),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                path,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.body
                    .of(context)
                    .copyWith(color: colorScheme.onSurface),
              ),
            ),
            GlyphIcon(
              AppGlyphs.chevronForward,
              size: 14,
              color: colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

class _PolicyPicker extends StatelessWidget {
  const _PolicyPicker({required this.value, required this.onChanged});

  final String value;
  final ValueChanged<String> onChanged;

  /// OpenList 的 `DeletePolicy` 字符串值。
  static const _options = [
    ('delete_on_upload_succeed', '成功后清理'),
    ('delete_never', '全部保留'),
  ];

  @override
  Widget build(BuildContext context) {
    return SegmentedControl<String>(
      segments: _options,
      value: value,
      onChanged: onChanged,
    );
  }
}

class _SubmitButton extends StatelessWidget {
  const _SubmitButton({
    required this.enabled,
    required this.busy,
    required this.count,
    required this.onPressed,
  });

  final bool enabled;
  final bool busy;
  final int count;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 50,
      child: FilledButton(
        onPressed: enabled && !busy ? onPressed : null,
        child: busy
            ? const ActivityIndicator(size: 18)
            : Text(count == 0 ? '开始下载' : '开始下载（$count 个链接）'),
      ),
    );
  }
}
