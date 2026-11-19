import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../icons/app_glyphs.dart';

/// 应用里唯一的单行输入框。
///
/// 之前每个页面各造一个「`Container` 画底色 + `InputDecoration.collapsed`」的
/// 外壳：底色用的是 `SurfaceLevel.block`，圆角各写各的（`sm` / `md`），
/// 聚焦时既没有描边也没有光标强调 —— 视觉上就是一个白底块，
/// 和 prism_ui 的卡片、按钮完全不在一个语汇里。
///
/// 这里改成走设计系统自己的输入框规范 [FilledInputTheme]：
/// - 底色取凸起表面（`raisedSurfaceLevel`），随明暗主题走；
/// - 圆角统一 `AppRadius.full`（胶囊），和 Dock、按钮一致；
/// - 聚焦时由 `AppShape.input` 描一圈主色边，失焦时无边框；
/// - 提示文字用 `onSurfaceVariant`，不再随 Flutter 默认主题变成白色。
///
/// 需要「图标 + 输入 + 尾随按钮」时用 [leading] / [trailing]，
/// 而不是在外面再套一个 Row —— 否则焦点框会被裁成两段。
class AppTextField extends StatelessWidget {
  const AppTextField({
    super.key,
    required this.controller,
    this.hint,
    this.focusNode,
    this.leading,
    this.trailing,
    this.obscure = false,
    this.keyboardType,
    this.textInputAction,
    this.onSubmitted,
    this.onChanged,
    this.maxLines = 1,
    this.minLines,
    this.maxLength,
    this.inputFormatters,
    this.autofocus = false,
    this.readOnly = false,
    this.textAlign = TextAlign.start,
    this.label,
  });

  final TextEditingController controller;
  final String? hint;
  final FocusNode? focusNode;

  /// 左侧图标。
  final Glyph? leading;

  /// 右侧附加控件（清空按钮、显示密码之类）。
  final Widget? trailing;

  final bool obscure;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final int? maxLines;
  final int? minLines;
  final int? maxLength;
  final List<TextInputFormatter>? inputFormatters;
  final bool autofocus;
  final bool readOnly;
  final TextAlign textAlign;

  /// 浮在框上方的小标题；为空时不占位。
  final String? label;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final bodyStyle = AppTextStyle.body
        .of(context)
        .copyWith(color: colorScheme.onSurface);
    final hintStyle = AppTextStyle.body
        .of(context)
        .copyWith(color: colorScheme.onSurfaceVariant);

    final field = FilledInputTheme(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          if (leading != null) ...[
            GlyphIcon(leading!, size: 18, color: colorScheme.onSurfaceVariant),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              autofocus: autofocus,
              readOnly: readOnly,
              obscureText: obscure,
              keyboardType: keyboardType,
              textInputAction: textInputAction,
              maxLines: obscure ? 1 : maxLines,
              minLines: obscure ? 1 : minLines,
              maxLength: maxLength,
              inputFormatters: inputFormatters,
              textAlign: textAlign,
              onSubmitted: onSubmitted,
              onChanged: onChanged,
              style: bodyStyle,
              cursorColor: colorScheme.primary,
              // 边框交给外层 FilledInputTheme：失焦无边框、聚焦描主色边，
              // 这里只管提示文字，别再自己设 border 把规范盖掉。
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: hintStyle,
                isDense: true,
                hintMaxLines: 2,
              ),
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
        ],
      ),
    );

    final labelText = label;
    if (labelText == null || labelText.isEmpty) {
      return field;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 6),
          child: Text(
            labelText,
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ),
        field,
      ],
    );
  }
}
