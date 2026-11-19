import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../icons/app_glyphs.dart';
import '../utils/app_logger.dart';
import '../widgets/app_feedback.dart';

/// 日志页：按级别过滤、复制、清空。
class LogsPage extends StatefulWidget {
  const LogsPage({super.key, required this.logger});

  final AppLogger logger;

  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  late final _listenable = widget.logger;
  var _minLevel = LogLevel.debug;
  var _expanded = <int>{};

  @override
  void initState() {
    super.initState();
    _listenable.addListener(_onChanged);
  }

  @override
  void dispose() {
    _listenable.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  List<LogEntry> get _visible => widget.logger.entries
      .where((e) => e.level.severity >= _minLevel.severity)
      .toList()
      .reversed
      .toList();

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final entries = _visible;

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
                      '运行日志',
                      style: AppTextStyle.headline
                          .of(context)
                          .copyWith(color: colorScheme.onSurface),
                    ),
                  ),
                  _CircleAction(
                    glyph: AppGlyphs.copy,
                    onPressed: () async {
                      final text = widget.logger.exportText(
                        minLevel: _minLevel,
                      );
                      if (text.isEmpty) {
                        banner('暂无可复制的日志');
                        return;
                      }
                      await Clipboard.setData(ClipboardData(text: text));
                      if (context.mounted) {
                        banner('已复制 ${entries.length} 条日志');
                      }
                    },
                  ),
                  const SizedBox(width: 8),
                  _CircleAction(
                    glyph: AppGlyphs.trash,
                    onPressed: () {
                      widget.logger.clear();
                      setState(_expanded.clear);
                      banner('日志已清空');
                    },
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: SegmentedControl<LogLevel>(
                segments: [
                  for (final level in LogLevel.values) (level, level.label),
                ],
                value: _minLevel,
                onChanged: (level) => setState(() => _minLevel = level),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Row(
                children: [
                  Text(
                    '共 ${entries.length} 条',
                    style: context.listCaptionStyle,
                  ),
                  const Spacer(),
                  if (widget.logger.filePath != null)
                    Flexible(
                      child: Text(
                        widget.logger.filePath!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: AppTextStyle.caption2
                            .of(context)
                            .copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: entries.isEmpty
                  ? _EmptyLogs(enabled: widget.logger.enabled)
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
                      itemCount: entries.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 6),
                      itemBuilder: (context, index) {
                        final entry = entries[index];
                        final key = entry.time.microsecondsSinceEpoch;
                        return _LogCard(
                          entry: entry,
                          expanded: _expanded.contains(key),
                          onTap: () => setState(() {
                            _expanded.contains(key)
                                ? _expanded.remove(key)
                                : _expanded.add(key);
                          }),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LogCard extends StatelessWidget {
  const _LogCard({
    required this.entry,
    required this.expanded,
    required this.onTap,
  });

  final LogEntry entry;
  final bool expanded;
  final VoidCallback onTap;

  Color _levelColor(ColorScheme colorScheme) => switch (entry.level) {
    LogLevel.debug => colorScheme.onSurfaceVariant,
    LogLevel.info => colorScheme.primary,
    LogLevel.warn => colorScheme.tertiary,
    LogLevel.error => colorScheme.error,
  };

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final accent = _levelColor(colorScheme);
    final hasDetail = entry.detail != null && entry.detail!.isNotEmpty;

    return PressRegion(
      onTap: hasDetail ? onTap : null,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: ShapeDecoration(
          color: SurfaceLevel.card.colorOf(colorScheme),
          shape: AppShape.md,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: ShapeDecoration(
                    color: accent.withValues(alpha: 0.14),
                    shape: AppShape.xs,
                  ),
                  child: Text(
                    entry.level.tag,
                    style: AppTextStyle.caption2
                        .of(context)
                        .copyWith(color: accent, fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  entry.tag,
                  style: AppTextStyle.caption2
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
                const Spacer(),
                Text(
                  entry.timeLabel,
                  style: AppTextStyle.caption2
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              entry.message,
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
            ),
            if (hasDetail && expanded) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: ShapeDecoration(
                  color: SurfaceLevel.inset.colorOf(colorScheme),
                  shape: AppShape.sm,
                ),
                child: SelectableText(
                  entry.detail!,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontFamily: 'monospace',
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

class _EmptyLogs extends StatelessWidget {
  const _EmptyLogs({required this.enabled});

  /// 日志总开关是关的：空态要说清楚「不是没记录，是没开」。
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          GlyphIcon(
            AppGlyphs.text,
            size: 36,
            color: colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 12),
          Text(
            '暂无日志',
            style: AppTextStyle.subheadline
                .of(context)
                .copyWith(color: colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          Text(
            enabled ? '网络请求与操作记录会显示在这里' : '日志记录已关闭，可在「设置 → 诊断」里打开',
            textAlign: TextAlign.center,
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: colorScheme.onSurfaceVariant),
          ),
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
