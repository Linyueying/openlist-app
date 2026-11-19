import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../icons/app_glyphs.dart';
import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/login_providers.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_text_field.dart';

/// 登录页。
///
/// 动效设计参考 FlClash 的入场：标题从下方浮起并淡入，
/// 表单字段逐项延迟进入，主按钮在可用时用弹簧回弹。
class LoginPage extends ConsumerStatefulWidget {
  const LoginPage({
    super.key,
    this.hasSavedAccounts = false,
    this.addingSite = false,
  });

  final bool hasSavedAccounts;

  /// 从「切换站点」里打开：这是「添加站点」而不是首次登录。
  ///
  /// 不预填已有站点、不自动探测，成功后直接返回上一页，
  /// 由 `accountsProvider.upsert` 把新站点写进列表并切过去。
  final bool addingSite;

  @override
  ConsumerState<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends ConsumerState<LoginPage>
    with TickerProviderStateMixin {
  final _urlController = TextEditingController();
  final _userController = TextEditingController();
  final _passwordController = TextEditingController();
  final _otpController = TextEditingController();
  final _urlFocus = FocusNode();
  final _userFocus = FocusNode();
  final _passwordFocus = FocusNode();
  final _otpFocus = FocusNode();

  var _obscure = true;

  late final _entrance = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..forward();

  @override
  void initState() {
    super.initState();
    if (widget.addingSite) {
      // 复用同一个 provider：把上次登录留下的错误 / 两步验证状态清掉。
      // 放到下一帧，避免在构建期间改 provider 触发重建断言。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref.read(loginProvider.notifier).reset();
        }
      });
      return;
    }
    // 有已保存的站点时，预填最近一个地址，减少输入
    final accounts = ref.read(accountsProvider);
    if (accounts.isNotEmpty) {
      _urlController.text = accounts.first.baseUrl;
      _userController.text = accounts.first.username;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(
            ref.read(loginProvider.notifier).probe(accounts.first.baseUrl),
          );
        }
      });
    }
  }

  @override
  void dispose() {
    _entrance.dispose();
    _urlController.dispose();
    _userController.dispose();
    _passwordController.dispose();
    _otpController.dispose();
    _urlFocus.dispose();
    _userFocus.dispose();
    _passwordFocus.dispose();
    _otpFocus.dispose();
    super.dispose();
  }

  /// 交错入场：每一项错开 70ms。
  Animation<double> _stagger(int index, {int total = 6}) {
    final begin = (index / total).clamp(0.0, 0.8);
    return CurvedAnimation(
      parent: _entrance,
      curve: Interval(
        begin,
        math.min(1, begin + 0.6),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    final login = ref.read(loginProvider.notifier);
    final ok = await login.login(
      rawUrl: _urlController.text,
      username: _userController.text,
      password: _passwordController.text,
      otpCode: _otpController.text,
      method: ref.read(loginProvider).method,
    );
    if (!mounted) {
      return;
    }
    if (ok) {
      // 成功时给一次轻震动反馈
      HapticFeedback.mediumImpact();
      if (widget.addingSite && mounted) {
        // 新站点已经写进列表并切换过去了，收起这一页回到设置
        unawaited(Navigator.of(context).maybePop());
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(loginProvider);
    final colorScheme = context.colorScheme;

    return Surface(
      color: SurfaceLevel.page.colorOf(colorScheme),
      child: Stack(
        children: [
          // 顶部柔光：一片模糊的主色光斑，给纯色背景添层次
          const Positioned.fill(child: _AmbientGlow()),
          Positioned.fill(
            child: SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 32, 24, 32),
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _Enter(
                          animation: _stagger(0),
                          child: _Header(
                            siteTitle: state.siteTitle,
                            addingSite: widget.addingSite,
                          ),
                        ),
                        const SizedBox(height: 32),
                        _Enter(
                          animation: _stagger(1),
                          child: _Field(
                            label: AppStrings.serverAddress,
                            hint: AppStrings.serverAddressHint,
                            controller: _urlController,
                            focusNode: _urlFocus,
                            keyboardType: TextInputType.url,
                            leading: AppGlyphs.server,
                            trailing: state.probing
                                ? const ActivityIndicator(size: 16)
                                : state.reachable == null
                                ? null
                                : GlyphIcon(
                                    state.reachable!
                                        ? AppGlyphs.cloudUpload
                                        : AppGlyphs.close,
                                    color: state.reachable!
                                        ? colorScheme.primary
                                        : colorScheme.error,
                                  ),
                            onSubmitted: () => _userFocus.requestFocus(),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        const SizedBox(height: 12),
                        _Enter(
                          animation: _stagger(2),
                          child: _Field(
                            label: AppStrings.username,
                            controller: _userController,
                            focusNode: _userFocus,
                            leading: AppGlyphs.person,
                            textInputAction: TextInputAction.next,
                            onSubmitted: () => _passwordFocus.requestFocus(),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        const SizedBox(height: 12),
                        _Enter(
                          animation: _stagger(3),
                          child: _Field(
                            label: AppStrings.password,
                            controller: _passwordController,
                            focusNode: _passwordFocus,
                            leading: AppGlyphs.lock,
                            obscure: _obscure,
                            trailing: _EyeButton(
                              obscured: _obscure,
                              onPressed: () =>
                                  setState(() => _obscure = !_obscure),
                            ),
                            textInputAction: state.needsOtp
                                ? TextInputAction.next
                                : TextInputAction.done,
                            onSubmitted: () {
                              if (state.needsOtp) {
                                _otpFocus.requestFocus();
                              } else {
                                _submit();
                              }
                            },
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        // 登录方式切换：本地账号 / LDAP
                        _Enter(
                          animation: _stagger(2),
                          child: Padding(
                            padding: const EdgeInsets.only(top: 14),
                            child: SegmentedControl<LoginMethod>(
                              segments: const [
                                (LoginMethod.local, '本地账号'),
                                (LoginMethod.ldap, 'LDAP'),
                              ],
                              value: state.method,
                              onChanged: (value) => ref
                                  .read(loginProvider.notifier)
                                  .setMethod(value),
                            ),
                          ),
                        ),
                        if (state.method == LoginMethod.ldap)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              'LDAP 需要把密码明文交给服务器做认证，'
                              '请确认站点使用 HTTPS。',
                              style: AppTextStyle.caption2
                                  .of(context)
                                  .copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                            ),
                          ),
                        // 两步验证字段：只在服务端要求时出现，并带高度动画
                        AnimatedSize(
                          duration: const Duration(milliseconds: 280),
                          curve: Curves.easeOutCubic,
                          alignment: Alignment.topCenter,
                          child: state.needsOtp
                              ? Padding(
                                  padding: const EdgeInsets.only(top: 12),
                                  child: _Field(
                                    label: AppStrings.otpCode,
                                    hint: AppStrings.otpHint,
                                    controller: _otpController,
                                    focusNode: _otpFocus,
                                    keyboardType: TextInputType.number,
                                    maxLength: 6,
                                    textInputAction: TextInputAction.done,
                                    onSubmitted: _submit,
                                    onChanged: (_) => setState(() {}),
                                  ),
                                )
                              : const SizedBox.shrink(),
                        ),
                        // 错误提示：淡入 + 轻微下滑
                        AnimatedSize(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          alignment: Alignment.topCenter,
                          child: state.error == null
                              ? const SizedBox.shrink()
                              : Padding(
                                  padding: const EdgeInsets.only(top: 14),
                                  child: _ErrorBanner(message: state.error!),
                                ),
                        ),
                        const SizedBox(height: 24),
                        _Enter(
                          animation: _stagger(4),
                          child: _SubmitButton(
                            state: state,
                            enabled: _canSubmit,
                            onPressed: _submit,
                          ),
                        ),
                        const SizedBox(height: 14),
                        // SSO：走外部浏览器 + 深链回跳
                        _Enter(
                          animation: _stagger(5),
                          child: SizedBox(
                            height: 46,
                            child: OutlinedButton.icon(
                              onPressed: state.isSubmitting
                                  ? null
                                  : () async {
                                      FocusScope.of(context).unfocus();
                                      final started = await ref
                                          .read(loginProvider.notifier)
                                          .startSsoLogin(
                                            rawUrl: _urlController.text,
                                          );
                                      if (!mounted || !started) {
                                        return;
                                      }
                                      banner('已打开浏览器，登录完成后会自动回到 App');
                                    },
                              icon: const GlyphIcon(
                                AppGlyphs.externalLink,
                                size: 16,
                              ),
                              label: const Text('用 SSO 登录'),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        _Enter(
                          animation: _stagger(6),
                          child: Center(
                            child: PressRegion(
                              onTap: state.isSubmitting
                                  ? null
                                  : () => ref
                                        .read(loginProvider.notifier)
                                        .diagnose(
                                          rawUrl: _urlController.text,
                                          username: _userController.text,
                                          password: _passwordController.text,
                                        ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                child: Text(
                                  '连接诊断',
                                  style: AppTextStyle.footnote
                                      .of(context)
                                      .copyWith(color: colorScheme.primary),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        _Enter(
                          animation: _stagger(5),
                          child: _Hint(text: '密码在本地做加盐摘要后传输，明文不会离开设备'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          // 返回键放在内容之后：Stack 后画的先命中，否则会被整屏的滚动视图吃掉点击
          if (widget.addingSite)
            Positioned(
              left: 12,
              top: 0,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: _BackButton(
                    key: const ValueKey('login-back'),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  bool get _canSubmit {
    if (!mounted) {
      return false;
    }
    return _urlController.text.trim().isNotEmpty &&
        _userController.text.trim().isNotEmpty;
  }
}

/// 入场包装：透明 + 上移。
class _Enter extends StatelessWidget {
  const _Enter({required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        final value = animation.value;
        return Opacity(
          opacity: value.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, (1 - value) * 18),
            child: child,
          ),
        );
      },
      child: child,
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.siteTitle, this.addingSite = false});

  final String siteTitle;
  final bool addingSite;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final title = addingSite
        ? '添加站点'
        : siteTitle.isNotEmpty
        ? siteTitle
        : AppStrings.appName;
    return Column(
      children: [
        _AppMark(),
        const SizedBox(height: 20),
        Text(
          title,
          textAlign: TextAlign.center,
          style: AppTextStyle.largeTitle
              .of(context)
              .copyWith(color: colorScheme.onSurface),
        ),
        const SizedBox(height: 6),
        Text(
          addingSite ? '登录后加入站点列表，随时一键切换' : AppStrings.loginSubtitle,
          textAlign: TextAlign.center,
          style: AppTextStyle.subheadline
              .of(context)
              .copyWith(color: colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

/// 左上角的圆形返回键（只有「添加站点」模式会出现）。
class _BackButton extends StatelessWidget {
  const _BackButton({super.key, required this.onPressed});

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
        child: GlyphIcon(
          AppGlyphs.arrowBack,
          size: 16,
          color: colorScheme.onSurface,
        ),
      ),
    );
  }
}

/// 应用标记：一个随呼吸缓慢缩放、带主色渐变的圆角方块。
class _AppMark extends StatefulWidget {
  @override
  State<_AppMark> createState() => _AppMarkState();
}

class _AppMarkState extends State<_AppMark>
    with SingleTickerProviderStateMixin {
  late final _breath = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3200),
  )..repeat(reverse: true);

  late final _scale = Tween(
    begin: 0.97,
    end: 1.03,
  ).animate(CurvedAnimation(parent: _breath, curve: Curves.easeInOutSine));

  @override
  void dispose() {
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return ScaleTransition(
      scale: _scale,
      child: Container(
        width: 76,
        height: 76,
        decoration: ShapeDecoration(
          shape: AppShape.all(22),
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
              color: colorScheme.primary.withValues(alpha: 0.28),
              blurRadius: 24,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: GlyphIcon(
          AppGlyphs.folderFilled,
          size: 36,
          color: colorScheme.onPrimary,
        ),
      ),
    );
  }
}

/// 带图标的输入框，沿用 prism_ui 的圆角与表面层级。
class _Field extends StatelessWidget {
  const _Field({
    required this.label,
    this.hint,
    required this.controller,
    this.focusNode,
    this.leading,
    this.trailing,
    this.obscure = false,
    this.keyboardType,
    this.textInputAction,
    this.maxLength,
    this.onSubmitted,
    this.onChanged,
  });

  final String label;
  final String? hint;
  final TextEditingController controller;
  final FocusNode? focusNode;
  final Glyph? leading;
  final Widget? trailing;
  final bool obscure;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final int? maxLength;
  final VoidCallback? onSubmitted;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => AppTextField(
    controller: controller,
    focusNode: focusNode,
    // 登录框比别处高一点，视觉上更像「主操作入口」
    hint: hint ?? label,
    label: label,
    leading: leading,
    trailing: trailing,
    obscure: obscure,
    keyboardType: keyboardType,
    textInputAction: textInputAction,
    maxLength: maxLength,
    onSubmitted: onSubmitted == null ? null : (_) => onSubmitted!.call(),
    onChanged: onChanged,
  );
}

class _EyeButton extends StatelessWidget {
  const _EyeButton({required this.obscured, required this.onPressed});

  final bool obscured;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return PressRegion(
      onTap: onPressed,
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: GlyphIcon(
          obscured ? AppGlyphs.eyeOff : AppGlyphs.eye,
          size: 19,
          color: context.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// 主按钮：可用时从灰底升为填充主色，并用弹簧缩放回应按压。
class _SubmitButton extends StatelessWidget {
  const _SubmitButton({
    required this.state,
    required this.enabled,
    required this.onPressed,
  });

  final LoginState state;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final busy = state.isSubmitting;
    return SizedBox(
      height: 52,
      child: FilledButton(
        onPressed: busy ? null : (enabled ? onPressed : null),
        child: busy
            ? Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ActivityIndicator(size: 18, color: colorScheme.onPrimary),
                  const SizedBox(width: 10),
                  Text(AppStrings.probing),
                ],
              )
            : Text(state.needsOtp ? '验证并登录' : AppStrings.signIn),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: ShapeDecoration(
        color: colorScheme.errorContainer,
        shape: AppShape.sm,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GlyphIcon(
            AppGlyphs.close,
            size: 16,
            color: colorScheme.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: colorScheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        GlyphIcon(
          AppGlyphs.lock,
          size: 13,
          color: colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}

/// 顶部的柔光渐变，纯色背景不至于单调。
class _AmbientGlow extends StatelessWidget {
  const _AmbientGlow();

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0, -0.72),
            radius: 0.9,
            colors: [
              colorScheme.primary.withValues(alpha: 0.16),
              colorScheme.primary.withValues(alpha: 0.0),
            ],
          ),
        ),
      ),
    );
  }
}
