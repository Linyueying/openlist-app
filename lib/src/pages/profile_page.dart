import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../api/account_api.dart';
import '../api/admin_api.dart';
import '../api/alist_client.dart';
import '../icons/app_glyphs.dart';
import '../providers/app_providers.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_text_field.dart';

/// 个人资料：改用户名 / 改密码 / 绑定两步验证 / 管理 SSH 公钥。
///
/// 对应网页版 `manage/users/Profile` 与 `manage/users/2fa`。
/// 这里只有「自己的」东西，管理员管理别人的入口在管理后台 → 用户。
class ProfilePage extends ConsumerStatefulWidget {
  const ProfilePage({super.key});

  @override
  ConsumerState<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends ConsumerState<ProfilePage> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();

  CurrentUser? _me;
  List<SshPublicKey> _keys = const [];
  var _loading = true;
  var _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    _confirm.dispose();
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
      final me = await client.currentUserInfo();
      var keys = const <SshPublicKey>[];
      // 访客没有个人资料，也没有公钥可管；服务端会直接 401。
      if (!me.isGuest) {
        final result = await client.listMySshKeys();
        keys = result.content;
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _me = me;
        _keys = keys;
        _username.text = me.username;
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

  Future<void> _save() async {
    final client = ref.read(alistClientProvider);
    final me = _me;
    if (client == null || me == null || _saving) {
      return;
    }
    final username = _username.text.trim();
    if (username.isEmpty) {
      banner('用户名不能为空', level: BannerLevel.error);
      return;
    }
    final password = _password.text;
    if (password.isNotEmpty && password != _confirm.text) {
      banner('两次输入的密码不一致', level: BannerLevel.error);
      return;
    }
    setState(() => _saving = true);
    try {
      await client.updateProfile(
        username: username,
        password: password,
        ssoId: me.ssoId,
      );
      if (!mounted) {
        return;
      }
      // 本地保存的账号也要跟着改：用户名用于展示，
      // 密码摘要用于 token 失效后的自动续期，两者都不能留旧值。
      final account = ref.read(activeAccountProvider);
      if (account != null) {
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
      if (!mounted) {
        return;
      }
      setState(() {
        _me = CurrentUser(
          id: me.id,
          username: username,
          role: me.role,
          basePath: me.basePath,
          permission: me.permission,
          disabled: me.disabled,
          otp: me.otp,
          ssoId: me.ssoId,
          allowLdap: me.allowLdap,
        );
        _password.clear();
        _confirm.clear();
      });
      banner('个人资料已更新', level: BannerLevel.success);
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

  Future<void> _enable2FA() async {
    final client = ref.read(alistClientProvider);
    final me = _me;
    if (client == null || me == null) {
      return;
    }
    try {
      final setup = await client.generate2FA();
      if (!mounted) {
        return;
      }
      final ok = await showFloatingDialog<bool>(
        context: context,
        child: _TwoFactorDialog(
          setup: setup,
          onVerify: (code) =>
              client.verify2FA(code: code, secret: setup.secret),
        ),
      );
      if (ok == true && mounted) {
        setState(() {
          _me = CurrentUser(
            id: me.id,
            username: me.username,
            role: me.role,
            basePath: me.basePath,
            permission: me.permission,
            disabled: me.disabled,
            otp: true,
            ssoId: me.ssoId,
            allowLdap: me.allowLdap,
          );
        });
        banner('两步验证已开启', level: BannerLevel.success);
      }
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  Future<void> _addKey() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    final draft = await showFloatingDialog<({String title, String key})>(
      context: context,
      child: const _AddKeyDialog(),
    );
    if (draft == null || !mounted) {
      return;
    }
    try {
      await client.addMySshKey(title: draft.title, key: draft.key);
      await _load();
      if (mounted) {
        banner('公钥已添加', level: BannerLevel.success);
      }
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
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
      await client.deleteMySshKey(key.id);
      await _load();
      if (mounted) {
        banner('已删除', level: BannerLevel.success);
      }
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
    final editable = (_me?.isGuest ?? true) == false;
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
                  '个人资料',
                  style: AppTextStyle.headline
                      .of(context)
                      .copyWith(color: colorScheme.onSurface),
                ),
                if (_me != null)
                  Text(
                    '${_me!.roleLabel} · ${_me!.username}',
                    style: AppTextStyle.caption2
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
          if (editable)
            PressRegion(
              onTap: _saving ? null : () => unawaited(_save()),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 9,
                ),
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
    final me = _me!;
    final colorScheme = context.colorScheme;

    if (me.isGuest) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 48),
        children: const [
          _Card(
            children: [
              Text('当前是访客账号'),
              SizedBox(height: 6),
              Text('访客只能浏览，不能修改资料、绑定两步验证或管理公钥。'),
            ],
          ),
        ],
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 48),
      children: [
        _SectionTitle(title: '账号'),
        const SizedBox(height: 8),
        _Card(
          children: [
            AppTextField(controller: _username, hint: '登录名', label: '用户名'),
            const SizedBox(height: 12),
            AppTextField(
              controller: _password,
              label: '新密码',
              hint: '不修改',
              obscure: true,
            ),
            const SizedBox(height: 6),
            Text('留空表示不修改', style: context.listCaptionStyle),
            const SizedBox(height: 12),
            AppTextField(
              controller: _confirm,
              label: '确认新密码',
              hint: '再输一次',
              obscure: true,
            ),
            const SizedBox(height: 10),
            Text(
              '改密码后，本地保存的登录摘要会一起更新；'
              'LDAP / SSO 账号请用对应的入口改密码。',
              style: context.listCaptionStyle,
            ),
          ],
        ),
        const SizedBox(height: 18),
        _SectionTitle(title: '安全'),
        const SizedBox(height: 8),
        _Card(
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('两步验证', style: context.listTitleStyle),
                      const SizedBox(height: 2),
                      Text(
                        me.otp ? '已开启，登录时需要验证器上的 6 位码' : '未开启，建议绑定验证器',
                        style: context.listCaptionStyle,
                      ),
                    ],
                  ),
                ),
                if (!me.otp)
                  PressRegion(
                    onTap: () => unawaited(_enable2FA()),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: ShapeDecoration(
                        color: colorScheme.primary.withValues(alpha: 0.12),
                        shape: AppShape.full,
                      ),
                      child: Text(
                        '开启',
                        style: AppTextStyle.caption1
                            .of(context)
                            .copyWith(
                              color: colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                  )
                else
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: ShapeDecoration(
                      color: colorScheme.primary.withValues(alpha: 0.12),
                      shape: AppShape.full,
                    ),
                    child: Text(
                      '已开启',
                      style: AppTextStyle.caption2
                          .of(context)
                          .copyWith(
                            color: colorScheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                  ),
              ],
            ),
            if (me.otp) ...[
              const SizedBox(height: 8),
              Text(
                '验证器丢失时，请让管理员在「管理后台 → 用户」里取消两步验证。',
                style: context.listCaptionStyle,
              ),
            ],
          ],
        ),
        const SizedBox(height: 18),
        _SectionTitle(title: '权限'),
        const SizedBox(height: 8),
        _Card(
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final item in userPermissions)
                  _PermissionChip(label: item.label, allowed: me.can(item.bit)),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              '权限由管理员分配，这里只读。'
              '「基础目录」决定了你能看到的范围：${me.basePath}',
              style: context.listCaptionStyle,
            ),
          ],
        ),
        const SizedBox(height: 18),
        _SectionTitle(title: 'SSH 公钥'),
        const SizedBox(height: 8),
        _Card(
          children: [
            if (_keys.isEmpty)
              Text('还没有公钥。SFTP 可以用公钥登录，不必输密码。', style: context.listCaptionStyle)
            else
              for (var i = 0; i < _keys.length; i++) ...[
                if (i > 0) const SizedBox(height: 10),
                _KeyRow(
                  item: _keys[i],
                  onDelete: () => unawaited(_deleteKey(_keys[i])),
                ),
              ],
            const SizedBox(height: 12),
            PressRegion(
              onTap: () => unawaited(_addKey()),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                decoration: ShapeDecoration(
                  color: SurfaceLevel.block.colorOf(colorScheme),
                  shape: AppShape.full,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GlyphIcon(
                      AppGlyphs.person,
                      size: 14,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '添加公钥',
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(
                            color: colorScheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// 绑定两步验证：显示二维码 + 密钥，输入 6 位码确认。
class _TwoFactorDialog extends StatefulWidget {
  const _TwoFactorDialog({required this.setup, required this.onVerify});

  final TwoFaSetup setup;
  final Future<void> Function(String code) onVerify;

  @override
  State<_TwoFactorDialog> createState() => _TwoFactorDialogState();
}

class _TwoFactorDialogState extends State<_TwoFactorDialog> {
  final _code = TextEditingController();
  var _submitting = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final code = _code.text.trim();
    if (code.isEmpty || _submitting) {
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.onVerify(code);
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } on AlistException catch (error) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = error.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final bytes = widget.setup.qrBytes;
    return AlertDialog(
      title: '绑定两步验证',
      hasFields: true,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _submitting ? null : () => unawaited(_submit()),
          child: const Text('确认绑定'),
        ),
      ],
      // 二维码 + 密钥 + 输入框在矮屏上会顶到弹窗边缘，放进可滚动容器里。
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (bytes != null)
              Center(
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFFFFF),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Image.memory(bytes, width: 160, height: 160),
                ),
              ),
            const SizedBox(height: 10),
            Text('用验证器扫码，或手动输入密钥：', style: context.listCaptionStyle),
            const SizedBox(height: 4),
            PressRegion(
              onTap: () {
                Clipboard.setData(ClipboardData(text: widget.setup.secret));
                banner('密钥已复制');
              },
              child: Text(
                widget.setup.secret,
                style: AppTextStyle.body
                    .of(context)
                    .copyWith(color: colorScheme.primary, letterSpacing: 1.2),
              ),
            ),
            const SizedBox(height: 12),
            Container(
              child: AppTextField(
                controller: _code,
                hint: '6 位验证码',
                keyboardType: TextInputType.number,
                onSubmitted: (_) => unawaited(_submit()),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 添加 SSH 公钥：标题 + 公钥正文。
class _AddKeyDialog extends StatefulWidget {
  const _AddKeyDialog();

  @override
  State<_AddKeyDialog> createState() => _AddKeyDialogState();
}

class _AddKeyDialogState extends State<_AddKeyDialog> {
  final _title = TextEditingController();
  final _key = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _key.dispose();
    super.dispose();
  }

  void _submit() {
    final title = _title.text.trim();
    final key = _key.text.trim();
    if (title.isEmpty || key.isEmpty) {
      setState(() => _error = '标题和公钥都要填');
      return;
    }
    Navigator.of(context).pop((title: title, key: key));
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return AlertDialog(
      title: '添加 SSH 公钥',
      hasFields: true,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('添加')),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppTextField(controller: _title, hint: '标题，例如「笔记本」'),
          const SizedBox(height: 10),
          AppTextField(
            controller: _key,
            hint: 'ssh-ed25519 AAAA... 粘贴整行',
            minLines: 3,
            maxLines: 6,
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: colorScheme.error),
            ),
          ],
        ],
      ),
    );
  }
}

class _PermissionChip extends StatelessWidget {
  const _PermissionChip({required this.label, required this.allowed});

  final String label;
  final bool allowed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final color = allowed ? colorScheme.primary : colorScheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: ShapeDecoration(
        color: allowed
            ? colorScheme.primary.withValues(alpha: 0.12)
            : colorScheme.onSurface.withValues(alpha: 0.06),
        shape: AppShape.full,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GlyphIcon(
            allowed ? AppGlyphs.check : AppGlyphs.close,
            size: 11,
            color: color,
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: AppTextStyle.caption2.of(context).copyWith(color: color),
          ),
        ],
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
              AppGlyphs.trash,
              size: 16,
              color: colorScheme.error,
            ),
          ),
        ),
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
