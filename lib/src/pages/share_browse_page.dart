import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/alist_client.dart';
import '../icons/app_glyphs.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_text_field.dart';
import '../widgets/file_visuals.dart';
import '../widgets/motion.dart';

/// 游客浏览别人的分享：只读。
///
/// 后端契约：/api/fs/list 与 /api/fs/get 走 FsListSplit / FsGetSplit，
/// 只要 path 以 /@s/ 开头就转给 SharingList / SharingGet（匿名、可带 pwd）。
/// 所以这里用「无 token 的 AlistClient + /@s/<sid> 前缀」就能列目录；
/// 下载直接拼 /sd/<sid>/<path>?pwd= 交给系统浏览器（游客端不内置预览）。
class ShareBrowsePage extends StatefulWidget {
  const ShareBrowsePage({
    super.key,
    required this.baseUrl,
    required this.shareId,
    this.initialPassword = '',
  });

  final String baseUrl;
  final String shareId;
  final String initialPassword;

  @override
  State<ShareBrowsePage> createState() => _ShareBrowsePageState();
}

class _ShareBrowsePageState extends State<ShareBrowsePage> {
  late final AlistClient _client = AlistClient(baseUrl: widget.baseUrl);
  late final TextEditingController _pwdController = TextEditingController(
    text: widget.initialPassword,
  );

  /// 当前所在的子目录栈（相对分享根，根是空串）。
  final _stack = <String>[''];

  List<FsFile> _items = const [];
  var _loading = true;
  var _needsPassword = false;
  String? _error;
  var _password = '';
  var _readme = '';
  var _header = '';
  var _total = 0;

  @override
  void initState() {
    super.initState();
    _password = widget.initialPassword;
    unawaited(_load());
  }

  @override
  void dispose() {
    _pwdController.dispose();
    _client.close();
    super.dispose();
  }

  String get _sub => _stack.last;

  String _apiPath(String sub) => sub.isEmpty
      ? '/@s/' + widget.shareId
      : '/@s/' + widget.shareId + '/' + sub;

  Future<void> _load() async {
    setState(() {
      _loading = _items.isEmpty;
      _error = null;
    });
    try {
      final res = await _client.list(
        path: _apiPath(_sub),
        password: _password,
        perPage: 200,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _items = res.content;
        _total = res.total;
        _readme = res.readme;
        _header = res.header;
        _loading = false;
        _needsPassword = false;
        _error = null;
      });
    } on AlistException catch (error) {
      if (!mounted) {
        return;
      }
      final pwd = error.statusCode == 403 ||
          error.message.contains('password') ||
          error.message.contains('密码') ||
          error.message.contains('pwd');
      setState(() {
        _loading = false;
        _needsPassword = pwd;
        _error = pwd ? null : error.message;
      });
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '加载分享失败：' + error.toString();
      });
    }
  }

  void _enter(String name) {
    setState(() {
      _stack.add(_sub.isEmpty ? name : _sub + '/' + name);
      _items = const [];
    });
    unawaited(_load());
  }

  void _back() {
    if (_stack.length > 1) {
      setState(() {
        _stack.removeLast();
        _items = const [];
      });
      unawaited(_load());
    } else {
      Navigator.of(context).pop();
    }
  }

  String _downloadUrl(String relative) {
    final encoded = relative
        .split('/')
        .where((s) => s.isNotEmpty)
        .map(Uri.encodeComponent)
        .join('/');
    var url = _client.baseUrl + '/sd/' + Uri.encodeComponent(widget.shareId);
    if (encoded.isNotEmpty) {
      url = url + '/' + encoded;
    }
    if (_password.isNotEmpty) {
      url = url + '?pwd=' + Uri.encodeComponent(_password);
    }
    return url;
  }

  Future<void> _openFile(FsFile file) async {
    final relative = _sub.isEmpty ? file.name : _sub + '/' + file.name;
    final url = _downloadUrl(relative);
    final action = await showFloatingDialog<String>(
      context: context,
      child: AlertDialog(
        title: file.name,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop('copy'),
            child: const Text('复制链接'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop('open'),
            child: const Text('浏览器打开'),
          ),
        ],
        child: const Text('游客身份下不内置预览，可通过浏览器下载或播放。'),
      ),
    );
    if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: url));
      if (mounted) {
        banner('链接已复制', level: BannerLevel.success);
      }
    } else if (action == 'open') {
      final uri = Uri.tryParse(url);
      if (uri != null &&
          await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        return;
      }
      if (mounted) {
        banner('无法打开浏览器', level: BannerLevel.error);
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
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 16, 8),
              child: Row(
                children: [
                  _CircleAction(glyph: AppGlyphs.arrowBack, onPressed: _back),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '分享浏览',
                          style: AppTextStyle.headline.of(context).copyWith(
                            color: colorScheme.onSurface,
                          ),
                        ),
                        Text(
                          _total > 0
                              ? '游客 · 共 ' + _total.toString() + ' 项'
                              : '游客 · 只读',
                          style: AppTextStyle.caption2.of(context).copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  _CircleAction(
                    glyph: AppGlyphs.refresh,
                    onPressed: () => unawaited(_load()),
                  ),
                ],
              ),
            ),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_needsPassword && _items.isEmpty) {
      return _PasswordGate(
        controller: _pwdController,
        onSubmit: (value) {
          _password = value;
          unawaited(_load());
        },
      );
    }
    if (_loading) {
      return const Center(child: ActivityIndicator.page());
    }
    final error = _error;
    if (error != null) {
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
              Text(error, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              SizedBox(
                width: 120,
                child: FilledButton(
                  onPressed: () => unawaited(_load()),
                  child: const Text('重试'),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: Text('这个分享是空的', style: context.listSubtitleStyle),
      );
    }
    final hasBanner = _header.isNotEmpty || _readme.isNotEmpty;
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
      itemCount: _items.length + (hasBanner ? 1 : 0),
      separatorBuilder: (_, _) => const SizedBox(height: 2),
      itemBuilder: (context, index) {
        if (hasBanner && index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: ShapeDecoration(
                color: SurfaceLevel.card.colorOf(context.colorScheme),
                shape: AppShape.lg,
              ),
              child: Text(
                _readme.isNotEmpty ? _readme : _header,
                style: context.listCaptionStyle,
              ),
            ),
          );
        }
        final file = _items[hasBanner ? index - 1 : index];
        return StaggeredFadeIn(
          index: index,
          child: PressRegion(
            onTap: () => file.isDir ? _enter(file.name) : _openFile(file),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
              child: Row(
                children: [
                  FileTypeIcon(
                    type: file.type,
                    isDir: file.isDir,
                    size: 38,
                    extension: file.extension,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          file.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.listTitleStyle,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          file.isDir ? '文件夹' : formatBytes(file.size),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.listCaptionStyle,
                        ),
                      ],
                    ),
                  ),
                  if (file.isDir)
                    GlyphIcon(
                      AppGlyphs.chevronForward,
                      size: 15,
                      color: context.colorScheme.onSurfaceVariant,
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PasswordGate extends StatelessWidget {
  const _PasswordGate({required this.controller, required this.onSubmit});

  final TextEditingController controller;
  final ValueChanged<String> onSubmit;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: colorScheme.primary.withValues(alpha: 0.1),
                shape: AppShape.full,
              ),
              child: GlyphIcon(
                AppGlyphs.lock,
                size: 28,
                color: colorScheme.primary,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              '需要提取码',
              style: AppTextStyle.title3
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
            ),
            const SizedBox(height: 6),
            Text(
              '这个分享设置了提取码，输入后继续浏览',
              textAlign: TextAlign.center,
              style: context.listSubtitleStyle,
            ),
            const SizedBox(height: 16),
            AppTextField(
              controller: controller,
              hint: '提取码',
              obscure: true,
              leading: AppGlyphs.lock,
              textInputAction: TextInputAction.done,
              onSubmitted: onSubmit,
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () => onSubmit(controller.text.trim()),
                child: const Text('解锁'),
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
