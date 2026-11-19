import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../utils/free_data.dart';

/// 免流提示胶囊。
///
/// 只做提示：绿色「移动免流」= 落点在移动云盘免流域名且当前是移动蜂窝；
/// 灰色「通用流量」= 移动蜂窝但没走免流域名。WiFi / 判定不出来时不显示。
///
/// 点一下弹说明：为什么判成这个状态、这次实际连到的是哪个域名。
/// 判定只是启发式，弹窗里会写明「以运营商账单为准」。
///
/// 播放器（黑底）用 [onDark]，传输卡片（浅底）用默认配色。
class FreeDataPill extends StatelessWidget {
  const FreeDataPill({super.key, required this.report, this.onDark = false});

  final FreeDataReport report;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final (label, dot, bg) = switch (report.state) {
      FreeDataState.mobileFree => (
        '移动免流',
        const Color(0xFF17C964),
        onDark ? const Color(0x3317C964) : const Color(0x1F17C964),
      ),
      FreeDataState.mobileGeneral => (
        '通用流量',
        onDark ? const Color(0xCCFFFFFF) : const Color(0xFF6B7280),
        onDark ? const Color(0x26FFFFFF) : const Color(0x14000000),
      ),
      _ => ('', const Color(0x00000000), const Color(0x00000000)),
    };
    if (label.isEmpty) {
      return const SizedBox.shrink();
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => unawaited(_explain(context)),
      child: Semantics(
        button: true,
        label: '$label，点击查看说明',
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 4),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: ShapeDecoration(color: bg, shape: AppShape.full),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  color: dot,
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  decoration: TextDecoration.none,
                ),
              ),
              const SizedBox(width: 2),
              // 一个很轻的 › 提示「可点」，不额外引图标依赖
              Text(
                '›',
                style: TextStyle(
                  color: dot.withValues(alpha: 0.7),
                  fontSize: 12,
                  height: 1,
                  fontWeight: FontWeight.w600,
                  decoration: TextDecoration.none,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 弹窗解释：判定依据 + 实际连接的落点地址。
  Future<void> _explain(BuildContext context) {
    final isFree = report.state == FreeDataState.mobileFree;
    final title = isFree ? '为什么显示「移动免流」' : '为什么显示「通用流量」';
    final colorScheme = context.colorScheme;
    final labelStyle = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w600,
      color: colorScheme.onSurface,
    );
    final monoStyle = TextStyle(
      fontSize: 12,
      height: 1.4,
      fontFamily: 'monospace',
      color: colorScheme.onSurface,
    );

    final networkLine = _networkLine();
    final link = report.link.isNotEmpty ? report.link : report.host;

    final reasonText = isFree
        ? '当前是中国移动蜂窝数据，直链经过 302 跳转后落在移动云盘的免流域名'
              '（cmecloud.cn / 139.com）下。手机直连这些域名会走移动免流定向流量，'
              '所以显示「移动免流」。'
        : report.onMobile
        ? '当前是移动蜂窝数据，但没有探到落点在移动云盘免流域名'
              '（cmecloud.cn / 139.com）下，可能走了自建服务器或其它 CDN，'
              '按「通用流量」显示。'
        : '当前不在移动蜂窝网络下，本次不走免流判定。';

    return showFloatingDialog<void>(
      context: context,
      child: AlertDialog(
        title: title,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('当前网络', style: labelStyle),
            const SizedBox(height: 2),
            Text(networkLine),
            const SizedBox(height: 12),
            Text('实际连接的直链落点', style: labelStyle),
            const SizedBox(height: 4),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: ShapeDecoration(
                color: colorScheme.onSurface.withValues(alpha: 0.05),
                shape: AppShape.sm,
              ),
              child: link.isEmpty
                  ? const Text('未取到落点（探针失败或没有跳转）')
                  : SelectableText(link, style: monoStyle),
            ),
            const SizedBox(height: 12),
            Text(reasonText),
            const SizedBox(height: 8),
            Text(
              '这只是能拿到的最强信号，最终是否免流以运营商账单为准。',
              style: TextStyle(
                fontSize: 11,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  String _networkLine() {
    if (report.onWifi) {
      return 'WiFi';
    }
    if (report.onMobile) {
      final carrier = report.carrier.isEmpty ? '移动蜂窝' : report.carrier;
      return '$carrier · 蜂窝数据';
    }
    return '未知网络';
  }
}
