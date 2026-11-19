import 'package:flutter_test/flutter_test.dart';
import 'package:openlist_app/src/icons/app_glyphs.dart';
import 'package:openlist_app/src/l10n/app_localizations.dart';
import 'package:prism_ui/icons/icons.dart';

/// 导航栏图标语义回归。
///
/// 历史上这里出过两次问题：
/// 1. 「文件」用了房子轮廓（home），28dp 闭合后看起来像向上箭头；
/// 2. 「任务」页签用的时钟必须所有部件都是 line 角色，
///    否则会被 Dock 的 `fill: 1` 填成黑圆。
///
/// 「最近访问」页签已下线，位置让给服务端任务中心。
void main() {
  group('导航图标语义', () {
    test('文件页签用文件夹，不是房子', () {
      expect(identical(AppGlyphs.files, AppGlyphs.home), isFalse);
      expect(AppGlyphs.files.shapes, isNotEmpty);
    });

    test('任务页签用时钟，且所有部件保持 line 角色（不会被 fill 填实）', () {
      final roles = AppGlyphs.clock.shapes.map((s) => s.role).toSet();
      expect(roles, {GlyphRole.line});
    });

    test('传输用双向箭头，不是云', () {
      expect(identical(AppGlyphs.transfers, AppGlyphs.cloudUpload), isFalse);
    });

    test('设置齿轮为线性绘制', () {
      final roles = AppGlyphs.gear.shapes.map((s) => s.role).toSet();
      expect(roles, {GlyphRole.line});
    });

    test('四个页签图标互不相同', () {
      final glyphs = [
        AppGlyphs.files,
        AppGlyphs.clock,
        AppGlyphs.transfers,
        AppGlyphs.gear,
      ];
      for (var i = 0; i < glyphs.length; i++) {
        for (var j = i + 1; j < glyphs.length; j++) {
          expect(
            identical(glyphs[i], glyphs[j]),
            isFalse,
            reason: '页签 $i 与 $j 复用了同一个 Glyph',
          );
        }
      }
    });
  });

  group('页签文案', () {
    test('与设计稿一致', () {
      expect(AppStrings.files, '文件');
      expect(AppStrings.tasks, '任务');
      expect(AppStrings.transfers, '传输');
      expect(AppStrings.settings, '设置');
    });
  });
}
