import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../api/admin_api.dart';
import '../api/alist_client.dart';
import '../icons/app_glyphs.dart';
import '../providers/app_providers.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_text_field.dart';
import 'offline_download_page.dart' show DirectoryTreePicker;

/// 用户编辑页：新建 / 编辑都走这一页。
///
/// 字段与网页版 `manage/users/AddOrEdit` 一一对应：用户名、密码、基础目录、
/// 16 个权限位、停用、允许 LDAP。**没有角色下拉框**——服务端的
/// `UpdateUser` 明确拒绝改角色，新建也只能是普通用户。
class UserEditorPage extends ConsumerStatefulWidget {
  const UserEditorPage({super.key, this.userId});

  /// 为空表示新建。
  final int? userId;

  @override
  ConsumerState<UserEditorPage> createState() => _UserEditorPageState();
}

class _UserEditorPageState extends ConsumerState<UserEditorPage> {
  final _username = TextEditingController();
  final _password = TextEditingController();

  AdminUser? _original;
  var _basePath = '/';
  var _permission = 0;
  var _disabled = false;
  var _allowLdap = true;
  var _loading = true;
  var _saving = false;
  String? _error;
  List<SshPublicKey> _sshKeys = const [];

  bool get _isNew => widget.userId == null;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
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
    if (_isNew) {
      setState(() => _loading = false);
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final user = await client.getUser(widget.userId!);
      var keys = const <SshPublicKey>[];
      if (!user.isGuest) {
        final result = await client.listUserSshKeys(user.id);
        keys = result.content;
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _original = user;
        _username.text = user.username;
        _basePath = user.basePath.isEmpty ? '/' : user.basePath;
        _permission = user.permission;
        _disabled = user.disabled;
        _allowLdap = user.allowLdap;
        _sshKeys = keys;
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

  Future<void> _pickBasePath() async {
    final picked = await Navigator.of(context).push<String>(
      pageRoute<String>(
        (_) => DirectoryTreePicker(initialPath: _basePath, title: '选择基础目录'),
        name: 'dir-picker',
      ),
    );
    if (picked != null && mounted) {
      setState(() => _basePath = picked);
    }
  }

  Future<void> _save() async {
    final client = ref.read(alistClientProvider);
    if (client == null || _saving) {
      return;
    }
    final username = _username.text.trim();
    if (username.isEmpty) {
      banner('用户名不能为空', level: BannerLevel.error);
      return;
    }
    final password = _password.text;
    if (_isNew && password.isEmpty) {
      banner('新建用户必须设置密码', level: BannerLevel.error);
      return;
    }
    setState(() => _saving = true);
    try {
      if (_isNew) {
        await client.createUser(
          username: username,
          password: password,
          basePath: _basePath,
          permission: _permission,
          disabled: _disabled,
          allowLdap: _allowLdap,
        );
      } else {
        // 整行覆盖：用户名、基础目录、权限、停用、LDAP、SSO 都要原样带回，
        // 少一个服务端就会把它清空。
        final original = _original!;
        await client.updateUser(
          original.copyWith(
            username: username,
            basePath: _basePath,
            permission: _permission,
            disabled: _disabled,
            allowLdap: _allowLdap,
          ),
          password: password,
        );
      }
      if (!mounted) {
        return;
      }
      // 改的是自己：本地保存的账号名 / 登录摘要要跟着变，
      // 否则设置页还显示旧名字，token 失效后也会用旧密码自动续期。
      await _syncSelf(username, password);
      if (!mounted) {
        return;
      }
      banner(_isNew ? '用户已创建' : '已保存', level: BannerLevel.success);
      Navigator.of(context).pop(true);
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  /// 如果编辑的是当前登录账号，同步本地的用户名与密码摘要。
  Future<void> _syncSelf(String username, String password) async {
    final original = _original;
    final account = ref.read(activeAccountProvider);
    if (original == null || account == null) {
      return;
    }
    if (account.username != original.username) {
      return;
    }
    await ref
        .read(accountsProvider.notifier)
        .patch(
          account.id,
          (old) => old.copyWith(
            username: username,
            passwordHash: password.isEmpty
                ? old.passwordHash
                : alistStaticHash(password),
          ),
        );
  }

  Future<void> _deleteKey(SshPublicKey key) async {
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: '删除公钥',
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
        child: Text('删除「${key.title}」后，用它登录 SFTP 的客户端会立刻失效。'),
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
      await client.deleteUserSshKey(key.id);
      if (!mounted) {
        return;
      }
      setState(() {
        _sshKeys = [
          for (final item in _sshKeys)
            if (item.id != key.id) item,
        ];
      });
      banner('已删除', level: BannerLevel.success);
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Surface(
      color: SurfaceLevel.page.colorOf(colorScheme),
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _buildHeader(context),
            Expanded(child: _buildBody(context)),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 16, 8),
      child: Row(
        children: [
          _CircleAction(
            glyph: AppGlyphs.arrowBack,
            onPressed: () => Navigator.of(context).pop(),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _isNew ? '新建用户' : '编辑用户',
                  style: AppTextStyle.headline
                      .of(context)
                      .copyWith(color: colorScheme.onSurface),
                ),
                if (_original != null)
                  Text(
                    '${_original!.roleLabel} · ID ${_original!.id}',
                    style: AppTextStyle.caption2
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
          PressRegion(
            onTap: _saving ? null : () => unawaited(_save()),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
              decoration: ShapeDecoration(
                color: _saving
                    ? colorScheme.primary.withValues(alpha: 0.45)
                    : colorScheme.primary,
                shape: AppShape.full,
              ),
              child: _saving
                  ? SizedBox.square(
                      dimension: 16,
                      child: ActivityIndicator(
                        size: 16,
                        color: colorScheme.onPrimary,
                      ),
                    )
                  : Text(
                      '保存',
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
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const Center(child: ActivityIndicator.page());
    }
    final error = _error;
    if (error != null) {
      return _ErrorBlock(message: error, onRetry: _load);
    }
    final original = _original;
    final guest = original?.isGuest ?? false;
    final admin = original?.isAdmin ?? false;
    final colorScheme = context.colorScheme;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 48),
      children: [
        _SectionTitle(title: '基本信息'),
        const SizedBox(height: 8),
        _Card(
          children: [
            if (!guest) ...[
              AppTextField(controller: _username, hint: '登录名', label: '用户名'),
              const SizedBox(height: 12),
              AppTextField(
                controller: _password,
                label: _isNew ? '密码' : '新密码',
                hint: _isNew ? '必填' : '不修改',
                obscure: true,
              ),
              const SizedBox(height: 12),
            ],
            _Field(
              label: '基础目录',
              hint: '用户只能看到这个目录及其子目录',
              child: PressRegion(
                onTap: _pickBasePath,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _basePath,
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
            ),
            const SizedBox(height: 12),
            _Field(
              label: '角色',
              hint: guest ? '访客只能浏览，不能改资料' : '角色创建后不可修改',
              child: Text(
                original?.roleLabel ?? '普通用户',
                style: AppTextStyle.body
                    .of(context)
                    .copyWith(color: colorScheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        _SectionTitle(title: '状态'),
        const SizedBox(height: 8),
        _Card(
          children: [
            _SwitchField(
              label: '停用账号',
              hint: admin ? '管理员账号不能停用' : '停用后无法登录，数据保留',
              value: _disabled,
              onChanged: admin
                  ? null
                  : (value) => setState(() => _disabled = value),
            ),
            const SizedBox(height: 4),
            _SwitchField(
              label: '允许 LDAP 登录',
              hint: '关闭后该账号只能用本地密码登录',
              value: _allowLdap,
              onChanged: (value) => setState(() => _allowLdap = value),
            ),
          ],
        ),
        const SizedBox(height: 18),
        _SectionTitle(title: '权限'),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            '打开 = 允许。全部关闭时，用户只能浏览和下载。',
            style: context.listCaptionStyle,
          ),
        ),
        const SizedBox(height: 8),
        _Card(
          children: [
            for (var i = 0; i < userPermissions.length; i++) ...[
              if (i > 0) const SizedBox(height: 4),
              _SwitchField(
                label: userPermissions[i].label,
                hint: userPermissions[i].hint,
                value: _permission & userPermissions[i].mask != 0,
                onChanged: (value) => setState(() {
                  _permission = value
                      ? _permission | userPermissions[i].mask
                      : _permission & ~userPermissions[i].mask;
                }),
              ),
            ],
          ],
        ),
        if (!_isNew && !guest) ...[
          const SizedBox(height: 18),
          _SectionTitle(title: 'SSH 公钥'),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '公钥由用户本人在「个人资料」里添加，管理员只能查看和删除。',
              style: context.listCaptionStyle,
            ),
          ),
          const SizedBox(height: 8),
          _Card(
            children: [
              if (_sshKeys.isEmpty)
                Text('这个用户还没有添加公钥', style: context.listCaptionStyle)
              else
                for (var i = 0; i < _sshKeys.length; i++) ...[
                  if (i > 0) const SizedBox(height: 10),
                  _KeyRow(
                    item: _sshKeys[i],
                    onDelete: () => unawaited(_deleteKey(_sshKeys[i])),
                  ),
                ],
            ],
          ),
        ],
      ],
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(context.colorScheme),
        shape: AppShape.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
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

class _Field extends StatelessWidget {
  const _Field({required this.label, required this.child, this.hint});

  final String label;
  final String? hint;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: AppTextStyle.caption1
              .of(context)
              .copyWith(color: colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 6),
        Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          alignment: Alignment.centerLeft,
          decoration: ShapeDecoration(
            color: SurfaceLevel.block.colorOf(colorScheme),
            shape: AppShape.sm,
          ),
          child: child,
        ),
        if (hint != null) ...[
          const SizedBox(height: 4),
          Text(hint!, style: context.listCaptionStyle),
        ],
      ],
    );
  }
}

class _SwitchField extends StatelessWidget {
  const _SwitchField({
    required this.label,
    required this.value,
    required this.onChanged,
    this.hint,
  });

  final String label;
  final String? hint;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    return PressRegion(
      onTap: enabled ? () => onChanged!(!value) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: context.listTitleStyle.copyWith(
                      color: enabled
                          ? context.colorScheme.onSurface
                          : context.colorScheme.onSurface.withValues(
                              alpha: 0.4,
                            ),
                    ),
                  ),
                  if (hint != null)
                    Text(hint!, style: context.listCaptionStyle),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Switch(value: value, onChanged: enabled ? onChanged : null),
          ],
        ),
      ),
    );
  }
}

class _KeyRow extends StatelessWidget {
  const _KeyRow({required this.item, required this.onDelete});

  final SshPublicKey item;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(item.title, style: context.listTitleStyle),
              Text(
                item.fingerprint,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.caption2
                    .of(context)
                    .copyWith(color: colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        PressRegion(
          onTap: onDelete,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: GlyphIcon(
              AppGlyphs.close,
              size: 16,
              color: colorScheme.error,
            ),
          ),
        ),
      ],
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
