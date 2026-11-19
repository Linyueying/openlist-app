import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../api/admin_api.dart';
import '../api/alist_client.dart';
import '../api/transcode_api.dart';
import '../icons/app_glyphs.dart';
import '../providers/app_providers.dart';
import '../settings/setting_catalog.dart';
import '../settings/storage_catalog.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_text_field.dart';
import '../widgets/file_visuals.dart';
import '../widgets/motion.dart';
import '../widgets/refresh_action.dart';
import 'storage_editor_page.dart';
import 'user_editor_page.dart';

/// 管理后台。
///
/// 只对 `role == 2` 的管理员显示入口。五个分页按「最常用来救火」排序：
/// 1. 索引 —— 搜索报错时来这里重建，是用户最需要自助的地方
/// 2. 存储 —— 看哪个挂载点挂了、临时停用
/// 3. 用户 —— 新建/编辑/删除、权限位、取消 2FA、清缓存、公钥
/// 4. 设置 —— 只读浏览 + 少量可改项
class AdminPage extends ConsumerStatefulWidget {
  const AdminPage({super.key});

  @override
  ConsumerState<AdminPage> createState() => _AdminPageState();
}

class _AdminPageState extends ConsumerState<AdminPage> {
  var _tab = 0;

  /// 递增后各分页会在 `didUpdateWidget` 里重新加载。
  /// 用一个 token 而不是 GlobalKey：分页是 IndexedStack 里的常驻子树，
  /// 直接持有它们的 State 会把结构耦死。
  var _reloadToken = 0;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Surface(
      color: SurfaceLevel.page.colorOf(colorScheme),
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 16, 8),
              child: Row(
                children: [
                  _CircleAction(
                    glyph: AppGlyphs.arrowBack,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '管理后台',
                      style: AppTextStyle.headline
                          .of(context)
                          .copyWith(color: colorScheme.onSurface),
                    ),
                  ),
                  RefreshAction(
                    onRefresh: () async {
                      setState(() => _reloadToken++);
                      // 给各分页一点时间把请求跑完，动画才不会一闪而过
                      await Future<void>.delayed(
                        const Duration(milliseconds: 350),
                      );
                    },
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: SegmentedControl<int>(
                segments: const [
                  (0, '索引'),
                  (1, '存储'),
                  (2, '用户'),
                  (3, '转码'),
                  (4, '设置'),
                ],
                value: _tab,
                onChanged: (value) => setState(() => _tab = value),
              ),
            ),
            Expanded(
              child: IndexedStack(
                index: _tab,
                children: [
                  _IndexTab(reloadToken: _reloadToken),
                  _StorageTab(reloadToken: _reloadToken),
                  _UserTab(reloadToken: _reloadToken),
                  _TranscodeTab(reloadToken: _reloadToken),
                  _SettingTab(reloadToken: _reloadToken),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 索引
// -----------------------------------------------------------------------------

class _IndexTab extends ConsumerStatefulWidget {
  const _IndexTab({required this.reloadToken});

  /// 父级递增时重新加载。
  final int reloadToken;

  @override
  ConsumerState<_IndexTab> createState() => _IndexTabState();
}

class _IndexTabState extends ConsumerState<_IndexTab> {
  @override
  void didUpdateWidget(covariant _IndexTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reloadToken != widget.reloadToken) {
      unawaited(_refresh());
    }
  }

  IndexProgress _progress = IndexProgress.empty;
  ManualScanProgress? _scan;
  var _loading = true;
  String? _error;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    // 建索引可能跑几分钟，2s 轮询一次看进度
    _timer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted && !_progress.isDone) {
        unawaited(_refresh());
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      setState(() {
        _loading = false;
        _error = '尚未登录';
      });
      return;
    }
    try {
      final progress = await client.indexProgress();
      final scan = await client.manualScanProgress();
      if (!mounted) {
        return;
      }
      setState(() {
        _progress = progress;
        _scan = scan;
        _loading = false;
        _error = null;
      });
    } on AlistException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  Future<void> _run(
    Future<void> Function(AlistClient client) action,
    String okMessage,
  ) async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      await action(client);
      if (mounted) {
        banner(okMessage, level: BannerLevel.success);
      }
      await _refresh();
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    if (_loading) {
      return const Center(child: ActivityIndicator.page());
    }
    final error = _error;
    if (error != null) {
      return _ErrorBlock(message: error, onRetry: _refresh);
    }

    final scanning = _scan != null && !_scan!.isDone;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: ShapeDecoration(
            color: colorScheme.primary.withValues(alpha: 0.08),
            shape: AppShape.lg,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  GlyphIcon(
                    AppGlyphs.search,
                    size: 20,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 10),
                  Text('搜索索引', style: context.listTitleStyle),
                  const Spacer(),
                  if (!_progress.isDone)
                    PulsingDot(color: colorScheme.primary, size: 6)
                  else
                    Text(
                      '就绪',
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(color: colorScheme.primary),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                '已索引 ${_progress.objCount} 个对象',
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: colorScheme.onSurfaceVariant),
              ),
              if (!_progress.isDone) ...[
                const SizedBox(height: 10),
                const LinearProgressIndicator(),
                const SizedBox(height: 6),
                Text(
                  '正在建立索引，期间搜索可能不准',
                  style: AppTextStyle.caption2
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        _AdminAction(
          glyph: AppGlyphs.refresh,
          label: '重建索引',
          description: '先清空再全量扫描，耗时最长但最彻底',
          onPressed: _progress.isDone
              ? () => _run((c) => c.buildIndex(), '已开始重建索引')
              : null,
        ),
        _AdminAction(
          glyph: AppGlyphs.sortArrows,
          label: '增量更新',
          description: '只扫有变化的目录，日常维护用这个',
          onPressed: _progress.isDone
              ? () => _run((c) => c.updateIndex(), '已开始增量更新')
              : null,
        ),
        _AdminAction(
          glyph: AppGlyphs.close,
          label: '停止索引',
          description: '中断当前正在跑的索引任务',
          danger: true,
          onPressed: _progress.isDone
              ? null
              : () => _run((c) => c.stopIndex(), '已请求停止'),
        ),
        _AdminAction(
          glyph: AppGlyphs.trash,
          label: '清空索引',
          description: '搜索会完全不可用，直到重新建立',
          danger: true,
          onPressed: _progress.isDone
              ? () => _run((c) => c.clearIndex(), '索引已清空')
              : null,
        ),
        const SizedBox(height: 22),
        Text(
          '全站扫描',
          style: AppTextStyle.subheadline
              .of(context)
              .copyWith(color: colorScheme.onSurface),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: ShapeDecoration(
            color: SurfaceLevel.card.colorOf(colorScheme),
            shape: AppShape.lg,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (scanning) ...[
                    PulsingDot(color: colorScheme.primary, size: 6),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    scanning ? '扫描中 · 已处理 ${_scan!.objCount} 个' : '空闲',
                    style: AppTextStyle.caption1
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                  const Spacer(),
                  PressRegion(
                    onTap: scanning
                        ? () => _run((c) => c.stopManualScan(), '已请求停止扫描')
                        : () => _run((c) => c.startManualScan(), '已开始全站扫描'),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      decoration: ShapeDecoration(
                        color: scanning
                            ? colorScheme.error.withValues(alpha: 0.12)
                            : colorScheme.primary,
                        shape: AppShape.full,
                      ),
                      child: Text(
                        scanning ? '停止' : '开始扫描',
                        style: AppTextStyle.caption1
                            .of(context)
                            .copyWith(
                              color: scanning
                                  ? colorScheme.error
                                  : colorScheme.onPrimary,
                            ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '让服务端重新遍历所有存储，用于刷新缓存与元信息',
                style: AppTextStyle.caption2
                    .of(context)
                    .copyWith(color: colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// 存储
// -----------------------------------------------------------------------------

class _StorageTab extends ConsumerStatefulWidget {
  const _StorageTab({required this.reloadToken});

  /// 父级递增时重新加载。
  final int reloadToken;

  @override
  ConsumerState<_StorageTab> createState() => _StorageTabState();
}

class _StorageTabState extends ConsumerState<_StorageTab> {
  @override
  void didUpdateWidget(covariant _StorageTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reloadToken != widget.reloadToken) {
      unawaited(_load());
    }
  }

  List<AdminStorage> _storages = const [];
  var _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      setState(() {
        _loading = false;
        _error = '尚未登录';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await client.listStorages(perPage: 0);
      if (!mounted) {
        return;
      }
      setState(() {
        _storages = result.content;
        _loading = false;
      });
    } on AlistException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  Future<void> _openEditor([AdminStorage? storage]) async {
    await Navigator.of(context).push<bool>(
      pageRoute(
        (_) => StorageEditorPage(storageId: storage?.id),
        name: storage == null ? 'storage-create' : 'storage-edit',
      ),
    );
    // 即使编辑器返回 null 也刷新：创建可能已经入库、只是驱动初始化失败。
    if (mounted) {
      await _load();
    }
  }

  Future<void> _toggle(AdminStorage storage) async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      if (storage.disabled) {
        await client.enableStorage(storage.id);
      } else {
        await client.disableStorage(storage.id);
      }
      await _load();
      if (mounted) {
        banner(storage.disabled ? '已启用' : '已停用');
      }
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  Future<void> _delete(AdminStorage storage) async {
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: '删除 ${storage.mountPath}？',
        destructive: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      await client.deleteStorage(storage.id);
      await _load();
      if (mounted) {
        banner('已删除 ${storage.mountPath}', level: BannerLevel.success);
      }
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  Future<void> _loadAll() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      await client.loadAllStorages();
      await _load();
      if (mounted) {
        banner('已重新加载全部存储', level: BannerLevel.success);
      }
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: ActivityIndicator.page());
    }
    final error = _error;
    if (error != null) {
      return _ErrorBlock(message: error, onRetry: _load);
    }
    final colorScheme = context.colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
      children: [
        Row(
          children: [
            Text(
              '存储节点 · ${_storages.length} 个',
              style: AppTextStyle.subheadline
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
            ),
            const Spacer(),
            PressRegion(
              onTap: () => unawaited(_openEditor()),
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
                  '新建',
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(
                        color: colorScheme.onPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_storages.isEmpty)
          Container(
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 24),
            decoration: ShapeDecoration(
              color: SurfaceLevel.card.colorOf(colorScheme),
              shape: AppShape.lg,
            ),
            child: Column(
              children: [
                GlyphIcon(
                  AppGlyphs.storage,
                  size: 34,
                  color: colorScheme.primary,
                ),
                const SizedBox(height: 12),
                Text(
                  '还没有配置存储',
                  style: AppTextStyle.subheadline
                      .of(context)
                      .copyWith(color: colorScheme.onSurface),
                ),
                const SizedBox(height: 4),
                Text(
                  '选一个驱动，填入挂载路径和参数，就能把网盘挂到站点上。',
                  textAlign: TextAlign.center,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(
                        color: colorScheme.onSurfaceVariant,
                        height: 1.5,
                      ),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => unawaited(_openEditor()),
                  child: const Text('新建存储'),
                ),
              ],
            ),
          )
        else
          for (var index = 0; index < _storages.length; index++)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: StaggeredFadeIn(
                index: index,
                child: _StorageCard(
                  storage: _storages[index],
                  onEdit: () => unawaited(_openEditor(_storages[index])),
                  onToggle: () => unawaited(_toggle(_storages[index])),
                  onDelete: () => unawaited(_delete(_storages[index])),
                ),
              ),
            ),
        const SizedBox(height: 8),
        _AdminAction(
          glyph: AppGlyphs.refresh,
          label: '重新加载全部存储',
          description: '改了配置但没生效时点这里',
          onPressed: () => unawaited(_loadAll()),
        ),
      ],
    );
  }
}

/// 单个存储节点卡片。
class _StorageCard extends StatelessWidget {
  const _StorageCard({
    required this.storage,
    required this.onEdit,
    required this.onToggle,
    required this.onDelete,
  });

  final AdminStorage storage;
  final VoidCallback onEdit;
  final VoidCallback onToggle;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final healthy = storage.isHealthy;
    final tint = healthy
        ? colorScheme.primary
        : (storage.disabled ? colorScheme.onSurfaceVariant : colorScheme.error);
    final details = storage.mountDetails;
    final hasDetails = details != null && details.hasSpace;
    final status = storage.statusLabel;
    final subtitle = [
      driverLabel(storage.driver),
      if (storage.disabled) '已停用' else status,
      if (storage.disableIndex) '不索引',
      if (storage.enableSign) '签名',
    ].join(' · ');

    return Container(
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(colorScheme),
        shape: AppShape.lg,
      ),
      child: Column(
        children: [
          PressRegion(
            onTap: onEdit,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    alignment: Alignment.center,
                    decoration: ShapeDecoration(
                      color: tint.withValues(alpha: 0.12),
                      shape: AppShape.all(12),
                    ),
                    child: GlyphIcon(AppGlyphs.storage, size: 19, color: tint),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          storage.mountPath,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.listTitleStyle,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(
                                color: healthy
                                    ? colorScheme.onSurfaceVariant
                                    : tint,
                              ),
                        ),
                        if (storage.remark.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            storage.remark,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyle.caption2
                                .of(context)
                                .copyWith(color: colorScheme.onSurfaceVariant),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  GlyphIcon(
                    AppGlyphs.chevronForward,
                    size: 15,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          if (hasDetails)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
              child: Column(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      value: details.usedRatio,
                      minHeight: 4,
                      backgroundColor: colorScheme.surfaceContainerHighest,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '${formatBytes(details.usedSpace)} / '
                      '${formatBytes(details.totalSpace)}',
                      style: AppTextStyle.caption2
                          .of(context)
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
          Container(
            height: 1,
            color: colorScheme.outlineVariant.withValues(alpha: 0.4),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              children: [
                _StorageAction(
                  label: '编辑',
                  color: colorScheme.primary,
                  onTap: onEdit,
                ),
                _StorageAction(
                  label: storage.disabled ? '启用' : '停用',
                  color: colorScheme.onSurfaceVariant,
                  onTap: onToggle,
                ),
                const Spacer(),
                _StorageAction(
                  label: '删除',
                  color: colorScheme.error,
                  onTap: onDelete,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StorageAction extends StatelessWidget {
  const _StorageAction({
    required this.label,
    required this.color,
    required this.onTap,
  });

  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return PressRegion(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        child: Text(
          label,
          style: AppTextStyle.caption1.of(context).copyWith(color: color),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 用户
// -----------------------------------------------------------------------------

/// 用户管理：列表 + 新建 / 编辑 / 删除 / 取消 2FA / 清缓存。
///
/// 字段与网页版 `manage/users` 对齐；角色只读（服务端拒绝改角色），
/// 权限位是「允许位」，界面按 16 个开关展示。
class _UserTab extends ConsumerStatefulWidget {
  const _UserTab({required this.reloadToken});

  /// 父级递增时重新加载。
  final int reloadToken;

  @override
  ConsumerState<_UserTab> createState() => _UserTabState();
}

class _UserTabState extends ConsumerState<_UserTab> {
  @override
  void didUpdateWidget(covariant _UserTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reloadToken != widget.reloadToken) {
      unawaited(_load());
    }
  }

  List<AdminUser> _users = const [];
  var _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      setState(() {
        _loading = false;
        _error = '尚未登录';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await client.listUsers(perPage: 0);
      if (!mounted) {
        return;
      }
      setState(() {
        _users = result.content;
        _loading = false;
      });
    } on AlistException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  Future<void> _openEditor([AdminUser? user]) async {
    final changed = await Navigator.of(context).push<bool>(
      pageRoute<bool>(
        (_) => UserEditorPage(userId: user?.id),
        name: 'user-editor',
      ),
    );
    if (changed == true) {
      unawaited(_load());
    }
  }

  /// 二次确认后执行一个只改单个用户的操作，成功即刷新列表。
  Future<void> _run(
    AdminUser user, {
    required String title,
    required String message,
    required String confirm,
    required Future<void> Function(AlistClient client) action,
    required String done,
    bool destructive = false,
  }) async {
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: title,
        destructive: destructive,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(confirm),
          ),
        ],
        child: Text(message),
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      await action(client);
      await _load();
      if (mounted) {
        banner(done, level: BannerLevel.success);
      }
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  void _showUserMenu(AdminUser user) {
    // 行数固定 3~4 行，档位按实际行数算，避免底部留白。
    final rows = user.isAdmin || user.isGuest ? 1 : 3;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final contentHeight = rows * 47 + 12 + 24.0;
    final fitDetent = (contentHeight / screenHeight).clamp(0.22, 0.9);
    showSheet<void>(
      context: context,
      props: SheetProps(detents: [fitDetent]),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SurfaceScope(
            level: SurfaceLevel.floatingOf(context.colorScheme),
            child: Card(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _MenuRow(
                    glyph: AppGlyphs.person,
                    label: '编辑用户',
                    onPressed: () {
                      Navigator.of(sheetContext).pop();
                      unawaited(_openEditor(user));
                    },
                  ),
                  if (!user.isAdmin && !user.isGuest) ...[
                    _MenuRow(
                      glyph: AppGlyphs.clock,
                      label: '取消两步验证',
                      onPressed: () {
                        Navigator.of(sheetContext).pop();
                        unawaited(
                          _run(
                            user,
                            title: '取消两步验证',
                            message:
                                '用户丢失验证器时，这是唯一的出路。'
                                '取消后下次登录只用密码。',
                            confirm: '确认取消',
                            action: (client) => client.cancelUser2FA(user.id),
                            done: '已取消两步验证',
                          ),
                        );
                      },
                    ),
                    _MenuRow(
                      glyph: AppGlyphs.refresh,
                      label: '清除目录缓存',
                      onPressed: () {
                        Navigator.of(sheetContext).pop();
                        unawaited(
                          _run(
                            user,
                            title: '清除缓存',
                            message:
                                '清掉「${user.username}」的目录缓存，'
                                '下次访问会重新向存储拉取。',
                            confirm: '清除',
                            action: (client) =>
                                client.deleteUserCache(user.username),
                            done: '缓存已清除',
                          ),
                        );
                      },
                    ),
                    _MenuRow(
                      glyph: AppGlyphs.trash,
                      label: '删除用户',
                      danger: true,
                      onPressed: () {
                        Navigator.of(sheetContext).pop();
                        unawaited(
                          _run(
                            user,
                            title: '删除 ${user.username}',
                            message: '账号和它的分享会一起删除，这个操作不可撤销。',
                            confirm: '删除',
                            destructive: true,
                            action: (client) => client.deleteUser(user.id),
                            done: '用户已删除',
                          ),
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: ActivityIndicator.page());
    }
    final error = _error;
    if (error != null) {
      return _ErrorBlock(message: error, onRetry: _load);
    }
    final colorScheme = context.colorScheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '共 ${_users.length} 个账号 · 权限位打开即为允许',
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ),
              PressRegion(
                onTap: () => unawaited(_openEditor()),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: ShapeDecoration(
                    color: colorScheme.primary,
                    shape: AppShape.full,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      GlyphIcon(
                        AppGlyphs.person,
                        size: 14,
                        color: colorScheme.onPrimary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '新增',
                        style: AppTextStyle.caption1
                            .of(context)
                            .copyWith(
                              color: colorScheme.onPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
            itemCount: _users.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final user = _users[index];
              return StaggeredFadeIn(
                index: index,
                child: PressRegion(
                  onTap: () => unawaited(_openEditor(user)),
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: ShapeDecoration(
                      color: SurfaceLevel.card.colorOf(colorScheme),
                      shape: AppShape.lg,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 34,
                              height: 34,
                              alignment: Alignment.center,
                              decoration: ShapeDecoration(
                                color: colorScheme.primary.withValues(
                                  alpha: 0.1,
                                ),
                                shape: AppShape.all(11),
                              ),
                              child: GlyphIcon(
                                AppGlyphs.person,
                                size: 17,
                                color: colorScheme.primary,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          user.username,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: context.listTitleStyle,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      _RoleChip(user: user),
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    [
                                      user.basePath,
                                      if (user.disabled) '已停用',
                                      if (user.ssoId.isNotEmpty) 'SSO 已绑定',
                                      if (!user.allowLdap) '禁用 LDAP',
                                    ].join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTextStyle.caption1
                                        .of(context)
                                        .copyWith(
                                          color: user.disabled
                                              ? colorScheme.error
                                              : colorScheme.onSurfaceVariant,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 6),
                            PressRegion(
                              onTap: () => _showUserMenu(user),
                              child: Padding(
                                padding: const EdgeInsets.all(6),
                                child: GlyphIcon(
                                  AppGlyphs.more,
                                  size: 18,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        _PermissionDots(user: user),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// 角色徽标：普通 / 访客 / 管理员。
class _RoleChip extends StatelessWidget {
  const _RoleChip({required this.user});

  final AdminUser user;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final color = user.isAdmin
        ? colorScheme.primary
        : user.isGuest
        ? colorScheme.onSurfaceVariant
        : colorScheme.tertiary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: ShapeDecoration(
        color: color.withValues(alpha: 0.12),
        shape: AppShape.full,
      ),
      child: Text(
        user.roleLabel,
        style: AppTextStyle.caption2
            .of(context)
            .copyWith(color: color, fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// 16 个权限位的小圆点：亮 = 允许，暗 = 不允许。
class _PermissionDots extends StatelessWidget {
  const _PermissionDots({required this.user});

  final AdminUser user;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final allowed = user.allowedPermissions.length;
    return Row(
      children: [
        for (final item in userPermissions)
          Container(
            width: 6,
            height: 6,
            margin: const EdgeInsets.only(right: 4),
            decoration: BoxDecoration(
              color: user.can(item.bit)
                  ? colorScheme.primary
                  : colorScheme.onSurface.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
          ),
        const Spacer(),
        Text(
          '$allowed / ${userPermissions.length} 项权限',
          style: AppTextStyle.caption2
              .of(context)
              .copyWith(color: colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

/// 管理页里的菜单行。
class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.glyph,
    required this.label,
    required this.onPressed,
    this.danger = false,
  });

  final Glyph glyph;
  final String label;
  final VoidCallback onPressed;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final color = danger ? colorScheme.error : colorScheme.onSurface;
    return PressRegion(
      onTap: onPressed,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            GlyphIcon(glyph, size: 19, color: color),
            const SizedBox(width: 14),
            Text(
              label,
              style: AppTextStyle.body.of(context).copyWith(color: color),
            ),
          ],
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 转码
// -----------------------------------------------------------------------------

/// 转码队列：worker 节点 + 在跑的任务。
///
/// 这一页解决的是「播放黑屏到底怪谁」—— 能看到 ffmpeg 有没有就绪、
/// 队列是不是卡住了、某个任务是不是一直在转。
class _TranscodeTab extends ConsumerStatefulWidget {
  const _TranscodeTab({required this.reloadToken});

  /// 父级递增时重新加载。
  final int reloadToken;

  @override
  ConsumerState<_TranscodeTab> createState() => _TranscodeTabState();
}

class _TranscodeTabState extends ConsumerState<_TranscodeTab> {
  @override
  void didUpdateWidget(covariant _TranscodeTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reloadToken != widget.reloadToken) {
      unawaited(_load());
    }
  }

  List<TranscodeWorker> _workers = const [];
  List<TranscodeJobInfo> _jobs = const [];
  var _loading = true;
  String? _error;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    // 转码是动态的，3s 刷一次
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (mounted) {
        unawaited(_load(silent: true));
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      setState(() {
        _loading = false;
        _error = '尚未登录';
      });
      return;
    }
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final workers = await client.listTranscodeWorkers();
      final jobs = await client.listTranscodeJobs();
      if (!mounted) {
        return;
      }
      setState(() {
        _workers = workers;
        _jobs = jobs;
        _loading = false;
        _error = null;
      });
    } on AlistException catch (error) {
      if (!mounted) {
        return;
      }
      // 轮询失败不要反复闪错误页，保留上一帧
      if (!silent) {
        setState(() {
          _loading = false;
          _error = error.message;
        });
      }
    }
  }

  Future<void> _cancel(TranscodeJobInfo job) async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      await client.cancelTranscodeJob(job.id);
      await _load();
      if (mounted) {
        banner('已取消转码任务');
      }
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: ActivityIndicator.page());
    }
    final error = _error;
    if (error != null) {
      return _ErrorBlock(message: error, onRetry: _load);
    }
    final colorScheme = context.colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
      children: [
        Text(
          'Worker 节点 · ${_workers.length} 个',
          style: AppTextStyle.subheadline
              .of(context)
              .copyWith(color: colorScheme.onSurface),
        ),
        const SizedBox(height: 8),
        if (_workers.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: ShapeDecoration(
              color: SurfaceLevel.card.colorOf(colorScheme),
              shape: AppShape.lg,
            ),
            child: Text(
              '没有在线的转码节点。站点需要在后台开启转码并配置 ffmpeg，'
              '否则 MKV / HEVC / DTS 这类文件仍然播不了。',
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: colorScheme.onSurfaceVariant, height: 1.5),
            ),
          )
        else
          for (final worker in _workers)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: ShapeDecoration(
                  color: SurfaceLevel.card.colorOf(colorScheme),
                  shape: AppShape.md,
                ),
                child: Row(
                  children: [
                    GlyphIcon(
                      AppGlyphs.server,
                      size: 17,
                      color: worker.online
                          ? colorScheme.primary
                          : colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        worker.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: colorScheme.onSurface),
                      ),
                    ),
                    Text(
                      worker.online ? '负载 ${worker.loadLabel}' : '离线',
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(
                            color: worker.online
                                ? colorScheme.onSurfaceVariant
                                : colorScheme.error,
                          ),
                    ),
                  ],
                ),
              ),
            ),
        const SizedBox(height: 18),
        Text(
          '转码任务 · ${_jobs.length} 个',
          style: AppTextStyle.subheadline
              .of(context)
              .copyWith(color: colorScheme.onSurface),
        ),
        const SizedBox(height: 8),
        if (_jobs.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: ShapeDecoration(
              color: SurfaceLevel.card.colorOf(colorScheme),
              shape: AppShape.lg,
            ),
            child: Text(
              '当前没有转码任务',
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: colorScheme.onSurfaceVariant),
            ),
          )
        else
          for (final job in _jobs)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: ShapeDecoration(
                  color: SurfaceLevel.card.colorOf(colorScheme),
                  shape: AppShape.md,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            job.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyle.footnote
                                .of(context)
                                .copyWith(color: colorScheme.onSurface),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            [
                              job.stateLabel,
                              if (job.profile.isNotEmpty) job.profile,
                              if (job.owner.isNotEmpty) job.owner,
                            ].join(' · '),
                            style: AppTextStyle.caption2
                                .of(context)
                                .copyWith(color: colorScheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                    PressRegion(
                      onTap: () => _cancel(job),
                      child: Text(
                        '取消',
                        style: AppTextStyle.caption1
                            .of(context)
                            .copyWith(color: colorScheme.error),
                      ),
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// 设置
// -----------------------------------------------------------------------------

/// 设置页：把服务端返回的原始 key 翻译成中文分组。
///
/// 之前这里是一张 `site_title = xxx` 的平铺列表，对中文用户基本不可用。
/// 现在：按「想改什么」分组、可折叠、每项有中文名与说明，
/// 控件按类型自动选（开关 / 下拉 / 数字 / 单行 / 多行 / 密码）。
///
/// 没收录的 key 不丢弃 —— 折叠在「其它」里原样展示，
/// 管理员需要时仍能改。
class _SettingTab extends ConsumerStatefulWidget {
  const _SettingTab({required this.reloadToken});

  /// 父级递增时重新加载。
  final int reloadToken;

  @override
  ConsumerState<_SettingTab> createState() => _SettingTabState();
}

class _SettingTabState extends ConsumerState<_SettingTab> {
  @override
  void didUpdateWidget(covariant _SettingTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reloadToken != widget.reloadToken) {
      unawaited(_load());
    }
  }

  List<SettingItem> _items = const [];
  var _loading = true;
  String? _error;
  var _showAdvanced = false;
  var _query = '';
  final _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      setState(() {
        _loading = false;
        _error = '尚未登录';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await client.listSettings();
      if (!mounted) {
        return;
      }
      setState(() {
        _items = items;
        _loading = false;
      });
    } on AlistException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  /// 保存单项。只回传改动的这一条，避免覆盖别的字段。
  Future<void> _save(SettingItem item, String value) async {
    if (value == item.value) {
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    final next = item.copyWith(value: value);
    // 乐观更新：先改界面，失败再回滚
    setState(() {
      _items = [
        for (final row in _items)
          if (row.key == item.key) next else row,
      ];
    });
    try {
      await client.saveSettings([next]);
      if (mounted) {
        banner('${labelOf(item)} 已保存', level: BannerLevel.success);
      }
    } on AlistException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _items = [
          for (final row in _items)
            if (row.key == item.key) item else row,
        ];
      });
      banner(error.message, level: BannerLevel.error);
    }
  }

  Future<void> _editText(SettingItem item, SettingControl control) async {
    final controller = TextEditingController(text: item.value);
    final result = await showFloatingDialog<String>(
      context: context,
      child: AlertDialog(
        title: labelOf(item),
        hasFields: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('保存'),
          ),
        ],
        child: Container(
          constraints: BoxConstraints(
            minHeight: 44,
            maxHeight: control == SettingControl.multiline ? 220 : 44,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: ShapeDecoration(
            color: SurfaceLevel.block.colorOf(context.colorScheme),
            shape: AppShape.sm,
          ),
          alignment: Alignment.topLeft,
          child: AppTextField(
            controller: controller,
            autofocus: true,
            maxLines: control == SettingControl.multiline ? 6 : 1,
            minLines: control == SettingControl.multiline ? 4 : 1,
            obscure: control == SettingControl.secret,
            hint: item.value.isEmpty ? '未设置' : item.value,
          ),
        ),
      ),
    );
    if (result == null || !mounted) {
      return;
    }
    await _save(item, result);
  }

  Future<void> _editSelect(SettingItem item) async {
    // 服务端把选项放在 options 里，可能是逗号分隔也可能是 JSON
    final options = item.options
        .split(RegExp(r'[,\n]'))
        .map(
          (s) => s
              .trim()
              .replaceAll('"', '')
              .replaceAll('[', '')
              .replaceAll(']', ''),
        )
        .where((s) => s.isNotEmpty)
        .toList();
    if (options.isEmpty) {
      await _editText(item, SettingControl.text);
      return;
    }
    final picked = await showFloatingDialog<String>(
      context: context,
      child: AlertDialog(
        title: labelOf(item),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final option in options)
              PressRegion(
                onTap: () => Navigator.of(context).pop(option),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          option,
                          style: AppTextStyle.body
                              .of(context)
                              .copyWith(
                                color: option == item.value
                                    ? context.colorScheme.primary
                                    : context.colorScheme.onSurface,
                              ),
                        ),
                      ),
                      if (option == item.value)
                        GlyphIcon(
                          AppGlyphs.check,
                          size: 15,
                          color: context.colorScheme.primary,
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) {
      return;
    }
    await _save(item, picked);
  }

  /// 重置站点签名令牌（危险操作：旧直链全部失效，登录不受影响）。
  Future<void> _resetToken() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: '重置签名令牌',
        destructive: true,
        child: const Text(
          '会重新生成站点签名密钥，所有旧的下载 / 播放直链立即失效（需重新获取）；登录状态不受影响。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('重置'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    try {
      final token = await client.resetToken();
      if (!mounted) {
        return;
      }
      banner('令牌已重置', level: BannerLevel.success);
      if (token.isEmpty) {
        return;
      }
      await showFloatingDialog<void>(
        context: context,
        child: AlertDialog(
          title: '新令牌',
          child: SelectableText(
            token,
            style: AppTextStyle.footnote.of(context),
          ),
          actions: [
            Builder(
              builder: (dialogContext) => TextButton(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: token));
                  if (dialogContext.mounted) {
                    Navigator.of(dialogContext).pop();
                  }
                  banner('已复制');
                },
                child: const Text('复制'),
              ),
            ),
            Builder(
              builder: (dialogContext) => FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('完成'),
              ),
            ),
          ],
        ),
      );
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  /// 过滤 + 分组。
  Map<String, List<SettingItem>> _grouped() {
    final keyword = _query.trim().toLowerCase();
    final result = <String, List<SettingItem>>{};
    for (final item in _items) {
      final curated = isCurated(item);
      // 「其它」默认折叠起来，除非用户开了高级项或正在搜索
      if (!curated && !_showAdvanced && keyword.isEmpty) {
        continue;
      }
      if (keyword.isNotEmpty) {
        final haystack = [
          item.key,
          labelOf(item),
          helpOf(item),
        ].join(' ').toLowerCase();
        if (!haystack.contains(keyword)) {
          continue;
        }
      }
      final group = groupOf(item);
      (result[group] ??= []).add(item);
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: ActivityIndicator.page());
    }
    final error = _error;
    if (error != null) {
      return _ErrorBlock(message: error, onRetry: _load);
    }
    final colorScheme = context.colorScheme;
    final grouped = _grouped();
    // 按 settingGroups 的顺序输出，未知分组排在最后
    final orderedGroups = [
      for (final name in settingGroups)
        if (grouped.containsKey(name)) name,
      for (final name in grouped.keys)
        if (!settingGroups.contains(name)) name,
    ];
    final total = grouped.values.fold<int>(0, (sum, list) => sum + list.length);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: SearchField(
            controller: _searchController,
            hintText: '搜索配置项',
            glyph: AppGlyphs.search,
            onChanged: (value) => setState(() => _query = value),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              Text(
                '共 $total 项',
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: colorScheme.onSurfaceVariant),
              ),
              const Spacer(),
              PressRegion(
                onTap: () => setState(() => _showAdvanced = !_showAdvanced),
                child: Text(
                  _showAdvanced ? '隐藏技术项' : '显示技术项',
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: colorScheme.primary),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          // 和文件页 / 媒体库保持同一套边距：16dp 左右留白。
          // 之前没有 SliverPadding，卡片直接贴到屏幕两侧，一片顶天立地。
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                sliver: SliverToBoxAdapter(
                  child: _ResetTokenCard(onReset: _resetToken),
                ),
              ),
              for (final group in orderedGroups)
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverCollapsibleSection(
                    key: ValueKey('setting-group-$group'),
                    label: group,
                    // 「其它」默认收起：技术项不该一上来就糊在脸上
                    initiallyExpanded: group != '其它',
                    itemCount: grouped[group]!.length,
                    itemBuilder: (context, index) => _SettingRow(
                      item: grouped[group]![index],
                      onChanged: _save,
                      onEditText: _editText,
                      onEditSelect: _editSelect,
                    ),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 40)),
            ],
          ),
        ),
      ],
    );
  }
}

/// 一行配置项：中文名 + 说明 + 控件。
class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.item,
    required this.onChanged,
    required this.onEditText,
    required this.onEditSelect,
  });

  final SettingItem item;
  final Future<void> Function(SettingItem item, String value) onChanged;
  final Future<void> Function(SettingItem item, SettingControl control)
  onEditText;
  final Future<void> Function(SettingItem item) onEditSelect;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final control = controlOf(item);
    final label = labelOf(item);
    final help = helpOf(item);
    // 未收录的项把原始 key 放在副标题，方便对照服务端文档
    final rawKey = isCurated(item) ? '' : item.key;

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(colorScheme),
        shape: AppShape.md,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: colorScheme.onSurface),
                ),
                if (help.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    help,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.caption2
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                ],
                if (rawKey.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    rawKey,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.caption2
                        .of(context)
                        .copyWith(
                          color: colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.6,
                          ),
                        ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          switch (control) {
            SettingControl.toggle => Switch(
              value: item.boolValue,
              onChanged: (value) => onChanged(item, value ? 'true' : 'false'),
            ),
            SettingControl.select => PressRegion(
              onTap: () => onEditSelect(item),
              child: _ValueChip(text: item.value.isEmpty ? '未设置' : item.value),
            ),
            SettingControl.secret => PressRegion(
              onTap: () => onEditText(item, control),
              child: _ValueChip(
                text: item.value.isEmpty ? '未设置' : '••••••',
                editable: true,
              ),
            ),
            _ => PressRegion(
              onTap: () => onEditText(item, control),
              child: _ValueChip(
                text: item.value.isEmpty ? '未设置' : item.value,
                editable: true,
              ),
            ),
          },
        ],
      ),
    );
  }
}

class _ValueChip extends StatelessWidget {
  const _ValueChip({required this.text, this.editable = false});

  final String text;
  final bool editable;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Container(
      constraints: const BoxConstraints(maxWidth: 130),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: ShapeDecoration(
        color: SurfaceLevel.block.colorOf(colorScheme),
        shape: AppShape.full,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ),
          if (editable) ...[
            const SizedBox(width: 4),
            GlyphIcon(
              AppGlyphs.edit,
              size: 11,
              color: colorScheme.onSurfaceVariant,
            ),
          ],
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 公共小件
// -----------------------------------------------------------------------------

class _AdminAction extends StatelessWidget {
  const _AdminAction({
    required this.glyph,
    required this.label,
    required this.description,
    this.onPressed,
    this.danger = false,
  });

  final Glyph glyph;
  final String label;
  final String description;
  final VoidCallback? onPressed;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final enabled = onPressed != null;
    final tint = danger ? colorScheme.error : colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: PressRegion(
        onTap: onPressed,
        child: Opacity(
          opacity: enabled ? 1 : 0.45,
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: ShapeDecoration(
              color: SurfaceLevel.card.colorOf(colorScheme),
              shape: AppShape.md,
            ),
            child: Row(
              children: [
                GlyphIcon(glyph, size: 17, color: tint),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: colorScheme.onSurface),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.caption2
                            .of(context)
                            .copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ErrorBlock extends StatelessWidget {
  const _ErrorBlock({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GlyphIcon(
              AppGlyphs.close,
              size: 34,
              color: context.colorScheme.error,
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: context.listSubtitleStyle,
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: 120,
              child: FilledButton(
                onPressed: () => unawaited(onRetry()),
                child: const Text('重试'),
              ),
            ),
          ],
        ),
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

/// 设置页顶部的「重置签名令牌」危险操作卡。
class _ResetTokenCard extends StatelessWidget {
  const _ResetTokenCard({required this.onReset});

  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(colorScheme),
        shape: AppShape.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              GlyphIcon(AppGlyphs.lock, size: 16, color: colorScheme.error),
              const SizedBox(width: 8),
              Text(
                '重置签名令牌',
                style: AppTextStyle.footnote.of(context).copyWith(
                  color: colorScheme.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '应急用：让所有旧的下载 / 播放直链立即失效，登录状态不受影响。',
            style: AppTextStyle.caption2
                .of(context)
                .copyWith(color: colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 10),
          PressRegion(
            onTap: onReset,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: ShapeDecoration(
                color: colorScheme.error.withValues(alpha: 0.12),
                shape: AppShape.full,
              ),
              child: Text(
                '重置令牌',
                style: AppTextStyle.caption1.of(context).copyWith(
                  color: colorScheme.error,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
