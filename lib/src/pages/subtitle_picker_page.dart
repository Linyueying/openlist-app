import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../api/alist_client.dart';
import '../icons/app_glyphs.dart';
import '../providers/app_providers.dart';
import '../utils/subtitle.dart';
import '../widgets/app_feedback.dart';
import '../widgets/file_visuals.dart';

/// 播放器「从云端加载字幕」的入口。
///
/// 用户在播放器字幕面板里选「从云端选择」，先弹一个来源选择：
/// - 当前视频同目录（连续剧字幕基本都跟片放一起，这一条最省事）
/// - 上一级目录（合集会话里字幕常放在上一层的 `Subs/`）
/// - 浏览全站目录（走 [RemoteSubtitlePicker] 逐级下钻）
///
/// 选中后直接读字节解析，返回 [SubtitleTrack]；解析不出内容时返回 null，
/// 由调用方给提示。播放器不关心文件怎么来，只关心拿到一条可用的轨。
class SubtitleSourceSheet extends ConsumerWidget {
  const SubtitleSourceSheet({
    super.key,
    required this.directory,
    required this.parentDirectory,
    required this.fileName,
  });

  /// 当前视频所在目录，文件详情页进来的可能为空。
  final String directory;

  /// 上一级目录：用于「别的剧集/别的文件夹」这种最常见的就近取字幕。
  final String parentDirectory;

  /// 当前视频文件名，用来推断同名字幕（`电影.mkv` → `电影.srt`）。
  final String fileName;

  /// 字幕扩展名白名单，和文件详情页里的文本类预览保持一致。
  static const extensions = {'srt', 'vtt', 'ass', 'ssa'};

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final here = directory.isEmpty ? '/' : directory;
    final guess = _guessNames(fileName);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: SurfaceScope(
          level: SurfaceLevel.floatingOf(colorScheme),
          child: Card(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: ListView(
              shrinkWrap: true,
              children: [
                _SourceRow(
                  glyph: AppGlyphs.subtitles,
                  label: '当前目录的字幕',
                  hint: here,
                  onPressed: () => Navigator.of(context).pop('here'),
                ),
                if (parentDirectory.isNotEmpty)
                  _SourceRow(
                    glyph: AppGlyphs.folder,
                    label: '上一级目录找同名字幕',
                    hint: '$parentDirectory · ${guess.join('、')}',
                    onPressed: () => Navigator.of(context).pop('parent'),
                  ),
                _SourceRow(
                  glyph: AppGlyphs.files,
                  label: '浏览网盘目录',
                  hint: '逐级进入，只显示 SRT / VTT / ASS / SSA',
                  onPressed: () => Navigator.of(context).pop('browse'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 同名字幕的候选名：`x.mkv` → `x.srt` / `x.chi.srt` / `x.zh-CN.ass` 等。
  static List<String> _guessNames(String fileName) {
    final stem = subtitleStemOf(fileName);
    if (stem.isEmpty) {
      return const [];
    }
    return [for (final ext in extensions) '$stem.$ext'];
  }
}

/// 从视频文件名取去掉扩展名的部分。
String subtitleStemOf(String fileName) {
  final dot = fileName.lastIndexOf('.');
  return dot > 0 ? fileName.substring(0, dot) : fileName;
}

/// 在一个目录里找同名字幕；找不到就退而求其次取「最像」的一条。
///
/// 返回 null 表示这个目录里没有可用字幕，调用方自己给提示。
Future<String?> findSubtitleIn(
  AlistClient client, {
  required String directory,
  required String fileName,
}) async {
  try {
    final result = await client.list(path: directory);
    final chosen = pickSubtitlePath([
      for (final file in result.content)
        if (!file.isDir) file,
    ], fileName: fileName);
    return chosen?.path;
  } on AlistException {
    return null;
  }
}

/// 从目录里挑一条最可能是这部片子字幕的文件。
///
/// 顺序：同名字幕 → 同前缀（`剧集01.chs.srt`）→ 中文标记 → 第一个。
/// 单独抽成纯函数，脱离网络就能测。
FsFile? pickSubtitlePath(List<FsFile> files, {required String fileName}) {
  final subtitles = files
      .where(
        (file) =>
            !file.isDir &&
            SubtitleSourceSheet.extensions.contains(_extensionOf(file.name)),
      )
      .toList();
  if (subtitles.isEmpty) {
    return null;
  }
  final stem = subtitleStemOf(fileName);
  if (stem.isNotEmpty) {
    for (final file in subtitles) {
      if (subtitleStemOf(file.name) == stem) {
        return file;
      }
    }
    for (final file in subtitles) {
      if (subtitleStemOf(file.name).startsWith(stem)) {
        return file;
      }
    }
  }
  for (final file in subtitles) {
    final lower = file.name.toLowerCase();
    if (lower.contains('chs') ||
        lower.contains('chi') ||
        lower.contains('zh') ||
        file.name.contains('中')) {
      return file;
    }
  }
  return subtitles.first;
}

/// 读云端字幕文件并解析成轨。
///
/// 云端的字幕动辄只有几十 KB，但接口没有 content-length 时 `readBytes`
/// 会一直读下去，所以给一个宽松上限兜底。
Future<SubtitleTrack?> loadSubtitleFromCloud(
  AlistClient client,
  String path,
) async {
  final bytes = await client.readBytes(path: path, maxBytes: 4 * 1024 * 1024);
  if (bytes.isEmpty) {
    return null;
  }
  final track = SubtitleTrack.parseBytes(bytes, name: _baseName(path));
  return track.isEmpty ? null : track;
}

/// 云端字幕选择页：逐级浏览，只列目录和字幕文件。
///
/// 没有复用 [DirectoryTreePicker]：那个只列目录、靠「选这里」返回目录路径，
/// 而这里要能点文件。但两者的外壳交互必须一致（面包屑、返回键先退一级、
/// 请求带序号防陈旧响应），所以布局照抄，只是把列表项换成「目录 + 文件」。
class RemoteSubtitlePicker extends ConsumerStatefulWidget {
  const RemoteSubtitlePicker({
    super.key,
    required this.initialPath,
    this.title = '选择云端字幕',
  });

  final String initialPath;
  final String title;

  @override
  ConsumerState<RemoteSubtitlePicker> createState() =>
      _RemoteSubtitlePickerState();
}

class _RemoteSubtitlePickerState extends ConsumerState<RemoteSubtitlePicker> {
  late String _path = widget.initialPath.isEmpty ? '/' : widget.initialPath;
  var _loading = false;
  var _error = '';
  var _entries = const <FsFile>[];

  /// 请求序号：快速连点目录时，先发的响应可能后到，用它丢弃陈旧结果。
  var _seq = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load(_path));
  }

  Future<void> _load(String path) async {
    final client = ref.read(alistClientProvider);
    final seq = ++_seq;
    setState(() {
      _path = path;
      _loading = true;
      _error = '';
    });
    if (client == null) {
      setState(() {
        _loading = false;
        _error = '尚未登录';
      });
      return;
    }
    try {
      final result = await client.list(path: path);
      if (seq != _seq || !mounted) {
        return;
      }
      final entries =
          [
            for (final file in result.content)
              if (file.isDir ||
                  SubtitleSourceSheet.extensions.contains(
                    _extensionOf(file.name),
                  ))
                file,
          ]..sort((a, b) {
            // 目录在前，各自按名字排，和文件页的顺序习惯一致
            if (a.isDir != b.isDir) {
              return a.isDir ? -1 : 1;
            }
            return a.name.toLowerCase().compareTo(b.name.toLowerCase());
          });
      setState(() {
        _entries = entries;
        _loading = false;
      });
    } on AlistException catch (error) {
      if (seq != _seq || !mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  /// 返回键 / 侧滑：先退一级目录，根目录才真正退出。
  Future<void> _back() async {
    if (_path == '/' || _path.isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    await _load(parentDirectoryOf(_path));
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PopScope(
      canPop: _path == '/' || _path.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          unawaited(_back());
        }
      },
      child: Surface(
        color: SurfaceLevel.page.colorOf(colorScheme),
        child: SafeArea(
          bottom: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 10, 12, 8),
                child: Row(
                  children: [
                    PressRegion(
                      onTap: () => unawaited(_back()),
                      child: Container(
                        width: 38,
                        height: 38,
                        alignment: Alignment.center,
                        decoration: ShapeDecoration(
                          color: SurfaceLevel.block.colorOf(colorScheme),
                          shape: AppShape.circle,
                        ),
                        child: GlyphIcon(
                          AppGlyphs.arrowBack,
                          size: 18,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.headline
                            .of(context)
                            .copyWith(color: colorScheme.onSurface),
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: 42,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: [
                    for (final crumb in _crumbs(_path))
                      PressRegion(
                        onTap: () => unawaited(_load(crumb.path)),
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
              Expanded(child: _body(colorScheme)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(ColorScheme colorScheme) {
    if (_loading) {
      return const Center(child: ActivityIndicator.page());
    }
    if (_error.isNotEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            _error,
            textAlign: TextAlign.center,
            style: context.listSubtitleStyle,
          ),
        ),
      );
    }
    if (_entries.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            '这个目录里没有字幕文件（SRT / VTT / ASS / SSA）',
            textAlign: TextAlign.center,
            style: context.listSubtitleStyle,
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
      itemCount: _entries.length,
      separatorBuilder: (_, _) => const SizedBox(height: 2),
      itemBuilder: (context, index) {
        final entry = _entries[index];
        return PressRegion(
          onTap: () => entry.isDir
              ? unawaited(_load(entry.path))
              : Navigator.of(context).pop(entry.path),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                FileTypeIcon(
                  type: entry.type,
                  isDir: entry.isDir,
                  size: 34,
                  extension: _extensionOf(entry.name),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.listTitleStyle,
                      ),
                      if (!entry.isDir)
                        Text(
                          _sizeLabel(entry.size),
                          style: context.listCaptionStyle,
                        ),
                    ],
                  ),
                ),
                GlyphIcon(
                  entry.isDir ? AppGlyphs.chevronForward : AppGlyphs.download,
                  size: 14,
                  color: colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  static List<({String name, String path})> _crumbs(String path) {
    final crumbs = <({String name, String path})>[(name: '根目录', path: '/')];
    var accumulated = '';
    for (final segment in path.split('/').where((s) => s.isNotEmpty)) {
      accumulated = '$accumulated/$segment';
      crumbs.add((name: segment, path: accumulated));
    }
    return crumbs;
  }
}

/// 播放器字幕面板里「从云端选择」的完整流程，返回选中的字幕路径。
///
/// [onStatus] 用来给播放器同步进度文案（「正在查找同名字幕…」这种），
/// 否则用户点完后要盯着黑屏等一秒多，不知道在干什么。
Future<String?> pickCloudSubtitlePath(
  BuildContext context,
  WidgetRef ref, {
  required String directory,
  required String fileName,
  ValueChanged<String>? onStatus,
}) async {
  final client = ref.read(alistClientProvider);
  if (client == null) {
    return null;
  }
  final parent = directory.isEmpty ? '' : parentDirectoryOf(directory);
  final choice = await showSheet<String>(
    context: context,
    builder: (_) => SubtitleSourceSheet(
      directory: directory,
      parentDirectory: parent,
      fileName: fileName,
    ),
  );
  if (!context.mounted || choice == null) {
    return null;
  }
  switch (choice) {
    case 'here':
      onStatus?.call('正在查找同名字幕…');
      final found = await findSubtitleIn(
        client,
        directory: directory,
        fileName: fileName,
      );
      onStatus?.call('');
      return found;
    case 'parent':
      onStatus?.call('正在查找同名字幕…');
      final found = await findSubtitleIn(
        client,
        directory: parent,
        fileName: fileName,
      );
      onStatus?.call('');
      if (found != null) {
        return found;
      }
      // 上一级也没有，就把选择器停在上一级让用户自己翻
      if (!context.mounted) {
        return null;
      }
      return _browse(context, parent);
    default:
      return _browse(context, directory);
  }
}

Future<String?> _browse(BuildContext context, String path) {
  return Navigator.of(context).push(
    pageRoute<String>(
      (_) => RemoteSubtitlePicker(initialPath: path),
      name: 'cloud-subtitle',
    ),
  );
}

/// 目录的上一级；根目录返回空串。
String parentDirectoryOf(String path) {
  if (path.isEmpty || path == '/') {
    return '';
  }
  final trimmed = path.endsWith('/')
      ? path.substring(0, path.length - 1)
      : path;
  final index = trimmed.lastIndexOf('/');
  return index <= 0 ? '/' : trimmed.substring(0, index);
}

String _extensionOf(String name) {
  final dot = name.lastIndexOf('.');
  return dot > 0 && dot < name.length - 1
      ? name.substring(dot + 1).toLowerCase()
      : '';
}

String _baseName(String path) {
  final index = path.lastIndexOf('/');
  return index >= 0 ? path.substring(index + 1) : path;
}

String _sizeLabel(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

class _SourceRow extends StatelessWidget {
  const _SourceRow({
    required this.glyph,
    required this.label,
    required this.onPressed,
    this.hint = '',
  });

  final Glyph glyph;
  final String label;
  final String hint;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: onPressed,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            GlyphIcon(glyph, size: 18, color: colorScheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: context.listTitleStyle),
                  if (hint.isNotEmpty)
                    Text(
                      hint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.listCaptionStyle,
                    ),
                ],
              ),
            ),
            GlyphIcon(
              AppGlyphs.chevronForward,
              size: 13,
              color: colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}
