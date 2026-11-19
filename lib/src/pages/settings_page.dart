import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../icons/app_glyphs.dart';
import '../l10n/app_localizations.dart';
import '../utils/app_logger.dart';
import '../utils/download_location.dart';
import '../providers/app_providers.dart';
import '../providers/offline_provider.dart';
import '../providers/login_providers.dart';
import '../theme/openlist_theme.dart';
import '../theme/preferences.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_text_field.dart';
import '../widgets/motion.dart';
import 'admin_page.dart';
import 'connections_page.dart';
import 'login_page.dart';
import 'logs_page.dart';
import 'offline_page.dart';
import 'profile_page.dart';
import 'storage_cache_page.dart';

/// 设置页：外观、行为、账户。
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preferences = ref.watch(preferencesProvider);
    final notifier = ref.read(preferencesProvider.notifier);
    final account = ref.watch(activeAccountProvider);
    final accounts = ref.watch(accountsProvider);
    final offlineEntries = ref.watch(offlineProvider);
    final colorScheme = context.colorScheme;
    final isAdmin = account?.isAdmin ?? false;

    // 顶部让开状态栏，底部让开 Dock
    return SafeArea(
      bottom: false,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(0, 10, 0, 110),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
            child: Text(
              AppStrings.settings,
              style: AppTextStyle.pageTitle
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
            ),
          ),

          // --- 账户信息卡 ---
          if (account != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: _AccountCard(account: account),
            ),
          const SizedBox(height: 22),

          // 顺序：账户 → 外观 → 连接 → 诊断 → 关于。
          // 越靠前越常改；诊断与关于是低频项，压到最后。
          // 浏览类（视图 / 排序 / 隐藏文件）、播放行为（下一集 / 续播 / 手势）
          // 与字幕样式都不在这里 —— 它们归文件页和播放器自己管，设置页只保留全局项。
          // index 决定入场错峰，必须与视觉顺序一致。

          // --- 账户 ---
          _SectionHeader(title: AppStrings.account),
          _Group(
            index: 0,
            children: [
              // 个人资料：改用户名 / 密码、绑定两步验证、管理 SSH 公钥
              _ActionRow(
                glyph: AppGlyphs.person,
                label: '个人资料',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      account?.username ?? '未登录',
                      style: AppTextStyle.subheadline
                          .of(context)
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(width: 4),
                    GlyphIcon(
                      AppGlyphs.chevronForward,
                      size: 14,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
                onPressed: () => Navigator.of(context).push(
                  pageRoute<void>((_) => const ProfilePage(), name: 'profile'),
                ),
              ),
              // 管理后台属于「这个账号能做什么」，并进账户组，不再单独占一段
              if (isAdmin) ...[
                _Divider(),
                _ActionRow(
                  glyph: AppGlyphs.server,
                  label: '管理后台',
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '索引 / 存储 / 用户 / 转码',
                        style: AppTextStyle.subheadline
                            .of(context)
                            .copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                      const SizedBox(width: 4),
                      GlyphIcon(
                        AppGlyphs.chevronForward,
                        size: 14,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                  onPressed: () => Navigator.of(context).push(
                    pageRoute<void>((_) => const AdminPage(), name: 'admin'),
                  ),
                ),
              ],
              _Divider(),
              // 多站点切换：登录过的站点都在这里，点一下整体切过去
              _ActionRow(
                glyph: AppGlyphs.server,
                label: '切换站点',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      accounts.length > 1 ? '${accounts.length} 个' : '仅此一个',
                      style: AppTextStyle.subheadline
                          .of(context)
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(width: 4),
                    GlyphIcon(
                      AppGlyphs.chevronForward,
                      size: 14,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
                onPressed: () => _showAccountSwitcher(context, ref, accounts),
              ),
              _Divider(),
              _ActionRow(
                glyph: AppGlyphs.server,
                label: AppStrings.serverAddress,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      account?.displayHost ?? '未连接',
                      style: AppTextStyle.subheadline
                          .of(context)
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(width: 6),
                    GlyphIcon(
                      AppGlyphs.copy,
                      size: 14,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
                onPressed: () {
                  if (account != null) {
                    Clipboard.setData(ClipboardData(text: account.baseUrl));
                    banner(AppStrings.copied);
                  }
                },
              ),
              _Divider(),
              _ActionRow(
                glyph: AppGlyphs.logout,
                label: AppStrings.signOut,
                danger: true,
                onPressed: () async {
                  final confirmed = await showFloatingDialog<bool>(
                    context: context,
                    child: AlertDialog(
                      title: AppStrings.signOut,
                      destructive: true,
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(false),
                          child: const Text(AppStrings.cancel),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.of(context).pop(true),
                          child: const Text(AppStrings.signOut),
                        ),
                      ],
                      child: const Text('将清除本地保存的登录凭据。'),
                    ),
                  );
                  if (confirmed == true) {
                    await ref.read(loginProvider.notifier).logout();
                  }
                },
              ),
            ],
          ),
          const SizedBox(height: 22),

          // --- 外观 ---
          //
          // 这里只留全局外观。浏览类（视图 / 排序 / 隐藏文件）完全归文件页的
          // 「更多」菜单管，设置页不再重复放入口。
          _SectionHeader(title: '外观'),
          _Group(
            index: 1,
            children: [
              _SegmentedRow<AppThemeMode>(
                glyph: AppGlyphs.palette,
                label: AppStrings.themeMode,
                segments: [
                  for (final value in AppThemeMode.values)
                    (value, OpenListTheme.themeModeLabel(value)),
                ],
                value: preferences.themeMode,
                onChanged: notifier.setThemeMode,
              ),
            ],
          ),
          const SizedBox(height: 22),

          // --- 浏览：分页方式 / 每页数量，对齐网页端的文件浏览设置 ---
          _SectionHeader(title: '浏览'),
          _Group(
            index: 2,
            children: [
              _SegmentedRow<FilePaginationType>(
                glyph: AppGlyphs.listView,
                label: '分页方式',
                segments: const [
                  (FilePaginationType.loadMore, '加载更多'),
                  (FilePaginationType.pagination, '分页'),
                  (FilePaginationType.all, '全部'),
                ],
                value: preferences.paginationType,
                onChanged: notifier.setPaginationType,
              ),
              _Divider(),
              _SegmentedRow<int>(
                glyph: AppGlyphs.files,
                label: '每页数量',
                segments: [
                  for (final size in kPageSizeOptions) (size, '$size'),
                ],
                value: preferences.pageSize,
                onChanged: notifier.setPageSize,
              ),
            ],
          ),
          const SizedBox(height: 22),

          // --- 连接：站点对外的入口都收在这里 ---
          _SectionHeader(title: '连接'),
          _Group(
            index: 3,
            children: [
              _ActionRow(
                glyph: AppGlyphs.externalLink,
                label: '挂载与密钥',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'WebDAV / Emby / 密钥',
                      style: AppTextStyle.subheadline
                          .of(context)
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(width: 4),
                    GlyphIcon(
                      AppGlyphs.chevronForward,
                      size: 14,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
                onPressed: () => Navigator.of(context).push(
                  pageRoute<void>(
                    (_) => const ConnectionsPage(),
                    name: 'connections',
                  ),
                ),
              ),
            ],
          ),

          // --- 传输：并发/限速/下载落点项多，收进二级页 ---
          _SectionHeader(title: '传输'),
          _Group(
            index: 4,
            children: [
              _ActionRow(
                glyph: AppGlyphs.transfers,
                label: '传输',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _transferSummary(preferences),
                      style: AppTextStyle.subheadline
                          .of(context)
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(width: 4),
                    GlyphIcon(
                      AppGlyphs.chevronForward,
                      size: 14,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
                onPressed: () => Navigator.of(context).push(
                  pageRoute<void>(
                    (_) => const TransferSettingsPage(),
                    name: 'transfer-settings',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),

          // --- 存储：本地离线文件与缓存，都是「占本机空间」的东西 ---
          _SectionHeader(title: '存储'),
          _Group(
            index: 5,
            children: [
              _ActionRow(
                glyph: AppGlyphs.download,
                label: '离线文件',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      offlineEntries.isEmpty ? '断网也能看' : '${offlineEntries.length} 个',
                      style: AppTextStyle.subheadline
                          .of(context)
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(width: 4),
                    GlyphIcon(
                      AppGlyphs.chevronForward,
                      size: 14,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
                onPressed: () => Navigator.of(context).push(
                  pageRoute<void>(
                    (_) => const OfflinePage(),
                    name: 'offline',
                  ),
                ),
              ),
              _Divider(),
              _ActionRow(
                glyph: AppGlyphs.storage,
                label: '存储与缓存',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '查看占用 / 清理',
                      style: AppTextStyle.subheadline
                          .of(context)
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(width: 4),
                    GlyphIcon(
                      AppGlyphs.chevronForward,
                      size: 14,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
                onPressed: () => Navigator.of(context).push(
                  pageRoute<void>(
                    (_) => const StorageCachePage(),
                    name: 'storage-cache',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),

          // --- 诊断：日志开关与日志入口放在一起 ---
          _SectionHeader(title: '诊断'),
          _Group(
            index: 6,
            children: [
              _SwitchRow(
                glyph: AppGlyphs.text,
                label: '记录运行日志',
                description: '默认关闭。开启后记录请求与操作，便于排查问题',
                value: preferences.logEnabled,
                onChanged: notifier.setLogEnabled,
              ),
              _Divider(),
              _ActionRow(
                glyph: AppGlyphs.clock,
                label: '运行日志',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      // 关闭后旧记录仍在内存里，能看就照实显示条数
                      preferences.logEnabled || appLogger.entries.isNotEmpty
                          ? '${appLogger.entries.length} 条'
                          : '未记录',
                      style: AppTextStyle.subheadline
                          .of(context)
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(width: 4),
                    GlyphIcon(
                      AppGlyphs.chevronForward,
                      size: 14,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
                onPressed: () => Navigator.of(context).push(
                  pageRoute<void>(
                    (_) => LogsPage(logger: appLogger),
                    name: 'logs',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),

          // --- 关于 ---
          _SectionHeader(title: '关于'),
          _Group(
            index: 7,
            children: [
              _ActionRow(
                glyph: AppGlyphs.folder,
                label: AppStrings.appName,
                trailing: const Text(appVersion),
                onPressed: () {},
              ),
              _Divider(),
              _ActionRow(
                glyph: AppGlyphs.palette,
                label: '设计系统',
                trailing: const Text('prism_ui'),
                onPressed: () {
                  Clipboard.setData(
                    const ClipboardData(
                      text: 'https://github.com/chen08209/prism_ui',
                    ),
                  );
                  banner('已复制 prism_ui 仓库地址');
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 站点切换面板：列出所有登录过的站点，点一下切过去。
  ///
  /// 切换是「整个 App 换站」：`alistClientProvider` 重算后，
  /// 目录状态机、任务轮询、传输队列都会各自重建，
  /// 所以不需要在这里手动清理任何缓存。
  Future<void> _showAccountSwitcher(
    BuildContext context,
    WidgetRef ref,
    List<ServerAccount> accounts,
  ) async {
    final activeId = ref.read(activeAccountIdProvider);
    final screenHeight = MediaQuery.sizeOf(context).height;
    // 站点行 + 「添加站点」行
    final rows = accounts.length + 1;
    final fitDetent = ((rows * 64 + 90) / screenHeight).clamp(0.24, 0.9);
    final selected = await showSheet<Object>(
      context: context,
      props: SheetProps(detents: [fitDetent]),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SurfaceScope(
            level: SurfaceLevel.floatingOf(context.colorScheme),
            child: Card(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final account in accounts)
                    _AccountRow(
                      account: account,
                      active: account.id == activeId,
                      onPressed: () =>
                          Navigator.of(sheetContext).pop<Object>(account.id),
                    ),
                  const _Divider(),
                  _AddSiteRow(
                    onPressed: () => Navigator.of(
                      sheetContext,
                    ).pop<Object>(const _AddSiteRequest()),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (selected == null || !context.mounted) {
      return;
    }
    // 添加站点：复用登录页，成功后由 upsert 写入列表并切过去
    if (selected is _AddSiteRequest) {
      await Navigator.of(context).push(
        pageRoute<void>(
          (_) => const LoginPage(addingSite: true),
          name: 'add-site',
        ),
      );
      return;
    }
    final id = selected as String;
    if (id == activeId) {
      return;
    }
    await ref.read(accountsProvider.notifier).switchTo(id);
    final target = accounts.firstWhere((a) => a.id == id);
    banner('已切换到 ${target.displayHost}');
  }
}

/// 「切换站点」面板里「添加站点」的返回值。
class _AddSiteRequest {
  const _AddSiteRequest();
}

/// 面板底部的一行：去登录页添加一个新站点。
class _AddSiteRow extends StatelessWidget {
  const _AddSiteRow({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: onPressed,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: colorScheme.primary.withValues(alpha: 0.1),
                shape: AppShape.all(11),
              ),
              child: GlyphIcon(
                AppGlyphs.server,
                size: 17,
                color: colorScheme.primary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('添加站点', style: context.listTitleStyle),
                  const SizedBox(height: 1),
                  Text(
                    '登录另一个 OpenList 站点',
                    style: AppTextStyle.caption2
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                ],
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

class _AccountRow extends StatelessWidget {
  const _AccountRow({
    required this.account,
    required this.active,
    required this.onPressed,
  });

  final ServerAccount account;
  final bool active;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: active ? null : onPressed,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: colorScheme.primary.withValues(
                  alpha: active ? 0.18 : 0.1,
                ),
                shape: AppShape.all(11),
              ),
              child: GlyphIcon(
                AppGlyphs.server,
                size: 17,
                color: colorScheme.primary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    account.siteTitle.isEmpty
                        ? account.displayHost
                        : account.siteTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.listTitleStyle,
                  ),
                  const SizedBox(height: 1),
                  Text(
                    '${account.username} · ${account.displayHost}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.caption2
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            if (active)
              GlyphIcon(AppGlyphs.check, size: 17, color: colorScheme.primary),
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(30, 0, 20, 8),
      child: Text(
        title.toUpperCase(),
        style: AppTextStyle.caption1
            .of(context)
            .copyWith(
              color: context.colorScheme.onSurfaceVariant,
              letterSpacing: 0.6,
            ),
      ),
    );
  }
}

/// 一组设置项：圆角卡片包裹，内部用分隔线断开。
class _Group extends StatelessWidget {
  const _Group({required this.children, this.index = 0});

  final List<Widget> children;

  /// 入场序号，让各组自上而下依次浮现。
  final int index;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return StaggeredFadeIn(
      index: index,
      step: const Duration(milliseconds: 60),
      offset: 12,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Container(
          decoration: ShapeDecoration(
            color: SurfaceLevel.card.colorOf(colorScheme),
            shape: AppShape.lg,
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(children: children),
        ),
      ),
    );
  }
}

class _Divider extends StatelessWidget {
  const _Divider();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 52),
      child: SizedBox(
        height: 1,
        child: ColoredBox(
          color: context.colorScheme.onSurface.withValues(alpha: 0.06),
        ),
      ),
    );
  }
}

class _RowShell extends StatelessWidget {
  const _RowShell({required this.child, this.onPressed, this.trailing});

  final Widget child;
  final VoidCallback? onPressed;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      child: Row(
        children: [
          Expanded(child: child),
          if (trailing != null) ...[const SizedBox(width: 10), trailing!],
        ],
      ),
    );
    if (onPressed == null) {
      return content;
    }
    return PressRegion(onTap: onPressed, child: content);
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.glyph,
    required this.label,
    required this.value,
    required this.onChanged,
    this.description,
  });

  final Glyph glyph;
  final String label;
  final String? description;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return _RowShell(
      trailing: Switch(value: value, onChanged: onChanged),
      onPressed: () => onChanged(!value),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: context.listTitleStyle),
          if (description != null)
            Text(description!, style: context.listCaptionStyle),
        ],
      ),
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.glyph,
    required this.label,
    required this.onPressed,
    this.trailing,
    this.danger = false,
  });

  final Glyph glyph;
  final String label;
  final VoidCallback onPressed;
  final Widget? trailing;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final color = danger ? colorScheme.error : colorScheme.onSurface;
    return _RowShell(
      onPressed: onPressed,
      trailing: trailing,
      child: Row(
        children: [
          GlyphIcon(
            glyph,
            size: 19,
            color: danger ? color : colorScheme.primary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              style: AppTextStyle.body.of(context).copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// 「标题 + 分段控件」的设置行。
///
/// 用 prism_ui 的 [SegmentedControl]：所有选项都摊在屏幕上，点哪个是哪个，
/// 不用像原来那样反复点着「切到下一个」再回头看文字。
class _SegmentedRow<T> extends StatelessWidget {
  const _SegmentedRow({
    required this.glyph,
    required this.label,
    required this.segments,
    required this.value,
    required this.onChanged,
  });

  final Glyph glyph;
  final String label;
  final List<(T, String)> segments;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              GlyphIcon(glyph, size: 19, color: colorScheme.primary),
              const SizedBox(width: 12),
              Text(label, style: context.listTitleStyle),
            ],
          ),
          const SizedBox(height: 10),
          SegmentedControl<T>(
            segments: segments,
            value: value,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

/// 账户卡：头像 + 用户名 + 站点，右上角状态点。
class _AccountCard extends StatelessWidget {
  const _AccountCard({required this.account});

  final ServerAccount account;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final initial = account.username.isEmpty
        ? '?'
        : account.username.characters.first.toUpperCase();
    // 卡片是主色渐变底，文字一律用 onPrimary，避免深浅色主题下都糊成一片
    final onCard = colorScheme.onPrimary;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: ShapeDecoration(
        shape: AppShape.lg,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            colorScheme.primary,
            Color.lerp(colorScheme.primary, colorScheme.tertiary, 0.65)!,
          ],
        ),
        shadows: [
          BoxShadow(
            color: colorScheme.primary.withValues(alpha: 0.25),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 46,
            height: 46,
            alignment: Alignment.center,
            decoration: ShapeDecoration(
              color: onCard.withValues(alpha: 0.18),
              shape: AppShape.full,
            ),
            child: Text(
              initial,
              style: AppTextStyle.title3
                  .of(context)
                  .copyWith(color: onCard, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        account.username,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.title3
                            .of(context)
                            .copyWith(
                              color: onCard,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                    if (account.isAdmin) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        decoration: ShapeDecoration(
                          color: onCard.withValues(alpha: 0.2),
                          shape: AppShape.full,
                        ),
                        child: Text(
                          '管理员',
                          style: AppTextStyle.caption2
                              .of(context)
                              .copyWith(
                                color: onCard,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  account.siteTitle.isNotEmpty
                      ? account.siteTitle
                      : account.displayHost,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: onCard.withValues(alpha: 0.82)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          // 能进设置页说明这条会话是通的，绿点只表达「已连接」
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: onCard, shape: BoxShape.circle),
          ),
        ],
      ),
    );
  }
}

/// 下载目录编辑对话框：留空 = 使用默认（系统 Download/OpenList）。
class _DownloadDirDialog extends StatefulWidget {
  const _DownloadDirDialog({required this.initial, required this.defaultPath});

  final String initial;
  final String defaultPath;

  @override
  State<_DownloadDirDialog> createState() => _DownloadDirDialogState();
}

class _DownloadDirDialogState extends State<_DownloadDirDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: '下载目录',
      hasFields: true,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop<String>(),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop<String>(''),
          child: const Text('恢复默认'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.of(context).pop<String>(_controller.text.trim()),
          child: const Text('保存'),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppTextField(
            controller: _controller,
            hint: widget.defaultPath,
            autofocus: true,
            leading: AppGlyphs.folder,
          ),
          const SizedBox(height: 8),
          Text(
            '留空使用系统默认：${widget.defaultPath}',
            style: AppTextStyle.caption2
                .of(context)
                .copyWith(color: context.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// 把任意 KB/s 归到限速分段里最接近的一档，保证 SegmentedControl 有选中项。
int _limitSegment(int kb) {
  if (kb >= 5120) {
    return 5120;
  }
  if (kb >= 2048) {
    return 2048;
  }
  if (kb >= 1024) {
    return 1024;
  }
  return 0;
}

/// 传输项的摘要，挂在设置主页「传输」这一行右侧。
String _transferSummary(AppPreferences p) {
  final limit = p.downloadLimitKBps > 0
      ? '限速 ${p.downloadLimitKBps ~/ 1024}MB/s'
      : '不限速';
  return '${p.maxConcurrentDownloads} 并发 · $limit${p.wifiOnlyTransfer ? ' · 仅WiFi' : ''}';
}

/// 子页面统一的返回头：返回箭头 + 标题。
class _SubPageHeader extends StatelessWidget {
  const _SubPageHeader({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 16, 8),
      child: Row(
        children: [
          PressRegion(
            onTap: () => Navigator.of(context).pop(),
            child: Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: SurfaceLevel.block.colorOf(colorScheme),
                shape: AppShape.full,
              ),
              child: GlyphIcon(
                AppGlyphs.arrowBack,
                size: 16,
                color: colorScheme.onSurface,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              title,
              style: AppTextStyle.headline
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
            ),
          ),
        ],
      ),
    );
  }
}

/// 传输设置二级页：并发、限速、下载落点与存储权限。
///
/// 从设置主页拆出来 —— 这些项不常改、条数多，摊在主页会把整页拉得很长。
class TransferSettingsPage extends ConsumerWidget {
  const TransferSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preferences = ref.watch(preferencesProvider);
    final notifier = ref.read(preferencesProvider.notifier);
    final colorScheme = context.colorScheme;
    return SafeArea(
      bottom: false,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(0, 10, 0, 60),
        children: [
          const _SubPageHeader(title: '传输'),
          _Group(
            index: 0,
            children: [
              _ActionRow(
                glyph: AppGlyphs.download,
                label: '下载目录',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 170),
                      child: Text(
                        preferences.downloadDirectory.trim().isEmpty
                            ? '系统 Download/OpenList'
                            : preferences.downloadDirectory,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: AppTextStyle.subheadline
                            .of(context)
                            .copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                    ),
                    const SizedBox(width: 4),
                    GlyphIcon(
                      AppGlyphs.chevronForward,
                      size: 14,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
                onPressed: () =>
                    _editDownloadDirectory(context, ref, preferences),
              ),
              _Divider(),
              _SegmentedRow<int>(
                glyph: AppGlyphs.download,
                label: '同时下载',
                segments: const [(1, '1'), (2, '2'), (3, '3'), (4, '4')],
                value: preferences.maxConcurrentDownloads,
                onChanged: notifier.setMaxConcurrentDownloads,
              ),
              _Divider(),
              _SegmentedRow<int>(
                glyph: AppGlyphs.upload,
                label: '同时上传',
                segments: const [(1, '1'), (2, '2'), (3, '3')],
                value: preferences.maxConcurrentUploads,
                onChanged: notifier.setMaxConcurrentUploads,
              ),
              _Divider(),
              _SegmentedRow<int>(
                glyph: AppGlyphs.speed,
                label: '下载限速',
                segments: const [
                  (0, '不限'),
                  (1024, '1 MB/s'),
                  (2048, '2 MB/s'),
                  (5120, '5 MB/s'),
                ],
                value: _limitSegment(preferences.downloadLimitKBps),
                onChanged: notifier.setDownloadLimitKBps,
              ),
              _Divider(),
              _SegmentedRow<int>(
                glyph: AppGlyphs.speed,
                label: '上传限速',
                segments: const [
                  (0, '不限'),
                  (1024, '1 MB/s'),
                  (2048, '2 MB/s'),
                  (5120, '5 MB/s'),
                ],
                value: _limitSegment(preferences.uploadLimitKBps),
                onChanged: notifier.setUploadLimitKBps,
              ),
              _Divider(),
              _SwitchRow(
                glyph: AppGlyphs.lock,
                label: '仅 WiFi 传输',
                description: '移动网络下不自动开始，等回到 WiFi 继续',
                value: preferences.wifiOnlyTransfer,
                onChanged: notifier.setWifiOnlyTransfer,
              ),
            ],
          ),
          const SizedBox(height: 22),
          _SectionHeader(title: '存储'),
          _Group(
            index: 1,
            children: [
              _ActionRow(
                glyph: AppGlyphs.storage,
                label: '存储权限',
                trailing: Text(
                  '申请 / 检查',
                  style: AppTextStyle.subheadline
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
                onPressed: () => _requestStoragePermission(context),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 编辑下载目录：默认系统 Download/OpenList，也可手填任意路径。
Future<void> _editDownloadDirectory(
  BuildContext context,
  WidgetRef ref,
  AppPreferences preferences,
) async {
  final defaultPath = await DownloadLocation.defaultDirectory();
  if (!context.mounted) {
    return;
  }
  final result = await showFloatingDialog<String>(
    context: context,
    child: _DownloadDirDialog(
      initial: preferences.downloadDirectory,
      defaultPath: defaultPath,
    ),
  );
  if (result == null) {
    return;
  }
  if (result.trim().isEmpty) {
    ref.read(preferencesProvider.notifier).setDownloadDirectory('');
    banner('已恢复默认下载目录');
    return;
  }
  final prepared = await DownloadLocation.prepare(result);
  if (!context.mounted) {
    return;
  }
  if (prepared == null) {
    banner('目录不可写，请先授予存储权限', level: BannerLevel.error);
    return;
  }
  ref.read(preferencesProvider.notifier).setDownloadDirectory(prepared);
  banner('下载目录已更新');
}

/// 显式申请 / 检查存储权限：Android 11+ 会跳到「所有文件访问」。
Future<void> _requestStoragePermission(BuildContext context) async {
  final granted = await DownloadLocation.ensurePermission();
  if (!context.mounted) {
    return;
  }
  banner(granted ? '存储权限已授予' : '存储权限未授予');
}
