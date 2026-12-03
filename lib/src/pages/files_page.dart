import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show Ticker, TickerCanceled;
import 'package:flutter/services.dart' show PredictiveBackEvent;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../api/alist_client.dart';
import '../icons/app_glyphs.dart';
import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/bookmarks_provider.dart';
import '../providers/file_action_providers.dart';
import '../providers/file_providers.dart';
import '../providers/offline_provider.dart';
import '../providers/recent_provider.dart';
import '../providers/server_task_providers.dart';
import '../providers/transfer_providers.dart';
import '../theme/preferences.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_text_field.dart';
import '../widgets/file_visuals.dart';
import '../widgets/motion.dart';
import '../widgets/refresh_action.dart';
import '../widgets/tab_active_scope.dart';
import 'archive_browse_page.dart';
import 'batch_rename_page.dart';
import 'file_detail_page.dart';
import 'offline_download_page.dart';
import 'search_page.dart';
import 'share_page.dart';

/// 头部（标题行 + 按钮）的固定高度，用于让列表内容避开它。
const double _headerHeight = 64;

/// 预测性返回拖动阶段卡片的最大预览行程（占屏宽比例）。
///
/// Android 系统的 `BackEvent.progress` 通常在手指划过不到半屏时就逼近 1.0，
/// 直接 1:1 映射会让卡片跑得比手指快一倍且拉满即飞出屏幕；叠加缓出阻尼并封顶
/// 在 56% 屏宽，前段贴手、后段渐柔，松手确认后再由弹簧顺滑送出剩余距离。
const double _predictiveMaxProgress = 0.56;

/// 把 Android 预测性返回的原始 `progress`（0..1）映射为卡片预览位移比例。
///
/// `easeOutQuad` 在 0 处斜率为 2，乘以 0.56 后初段斜率约 1.12，贴近手指
/// 真实位移；随着拖动加深斜率平滑趋零，有明确的阻尼托底感而不撞墙。
@visibleForTesting
double mapPredictiveBackProgress(double rawProgress) {
  final p = rawProgress.clamp(0.0, 1.0);
  final curved = 1 - (1 - p) * (1 - p);
  return _predictiveMaxProgress * curved;
}

/// 浮动按钮要为一个悬浮 Dock 让出多少高度。
///
/// [BottomInsetScope] 由 HomeShell 用 `NavigationDock.insetOf(context)` 填充，
/// 内容是「Dock 胶囊高度 + 底部边距」。桌面/宽屏下没有 Dock，这里返回 0，
/// 按钮维持原来的 16。
double _fabDockLift(BuildContext context) {
  final inset = BottomInsetScope.of(context);
  if (inset <= 0) {
    return 0;
  }
  // 已包含 Dock 的底部外边距，再加 8 让按钮与 Dock 之间留出呼吸量
  return inset + 8;
}

/// 某一索引的列表项是否应追加入场（交错淡入）动画。
///
/// 只在 [revealStart] 开启的短窗口内、且属于这一批的前 [limit] 项才动画；
/// 窗口之外（[revealStart] < 0 或索引落在批次外）一律不挂动效。
///
/// 抽成纯函数而不是写死 `index < 24`：Sliver 是懒构建的，滚出屏幕的行会被
/// 销毁、滚回来时重新 initState，若判定只按索引，动画就会重播——这正是
/// 「每滑一下就又触发一次动画」的根源。窗口化后，重挂载的行落在窗口外，直接原样渲染。
@visibleForTesting
bool shouldRevealRow(int index, int revealStart, int limit) {
  return revealStart >= 0 &&
      index >= revealStart &&
      index < revealStart + limit;
}

/// 文件浏览页。
///
/// [previewPath] 非空时进入「预览模式」：只渲染该目录的真实界面，
/// 不接管返回、不响应点击。返回转场里的父目录预览和出场快照都用它绘制。
/// 出场的是同一套 widget，所见即所得。
class FilesPage extends ConsumerStatefulWidget {
  const FilesPage({super.key, this.previewPath, this.previewScrollOffset = 0});

  final String? previewPath;

  /// 幽灵页沿用原页面的滚动位置，转场第一帧才不会「跳回顶部」。
  final double previewScrollOffset;

  @override
  ConsumerState<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends ConsumerState<FilesPage>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final _scrollController = ScrollController(
    initialScrollOffset: widget.previewScrollOffset,
  );

  /// 删除 / 移动后行折叠淡出的时长。
  static const _removalDuration = Duration(milliseconds: 220);

  /// 视图切换淡入用的固定 Tween：始终用同一实例，避免每次 rebuild 换新
  /// Tween 触发重播；只有 key（视图模式）变化时才从 0 重新淡入。
  static final Tween<double> _viewFadeTween = Tween<double>(
    begin: 0.0,
    end: 1.0,
  );

  /// 首屏入场动效只作用于前若干项。
  ///
  /// 大目录（几千项）里如果每一项都挂交错的淡入/上浮，滚动时新滚出来的项还要
  /// 等一段本不该有的延迟才出现，既卡又乱。超出这个范围直接原样渲染。
  static const _entranceLimit = 24;

  /// 预测性返回拖动期间的跟手弹簧：65ms 临界阻尼，在高刷屏上抹平系统
  /// `onBackProgressed` 的离散跳变，同时保留实时速度供松手交棒。
  static final _followSpring = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 65),
  );

  /// 确认返回（卡片滑出屏幕）的弹簧：轻微欠阻尼（bounce 0.08）配合
  /// [ArrivingSimulation] 在抵达 1.0 时直接截停——切掉临界阻尼最后 200ms
  /// 肉眼难察的慢爬尾拖，既有饱满惯性又不会锁死点击半秒。
  static final _commitSpring = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 280),
    bounce: 0.08,
  );

  /// 取消返回（卡片弹回原位）的弹簧：严格临界阻尼，绝不过冲出负值撞穿左缘。
  static final _cancelSpring = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 240),
  );

  /// 与 prism_ui 卡片路由对齐思路的落定容差：默认 velocity=1e-3 会把 280ms
  /// 弹簧拖长到近 600ms 才停稳，收紧容差后落定干脆利落。
  static const _backTolerance = Tolerance(distance: 2e-3, velocity: 5e-2);
  static const _tapBackVelocity = 5.5;
  static const _maxReleaseVelocity = 9.0;

  /// 返回转场进度：0 = 还没动，1 = 卡片已经完全滑出。
  late final _backController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
  );

  /// 预测性返回拖动阶段的平滑追赶器：按需创建，预览页与常规浏览零开销。
  _BackProgressFollower? _dragFollower;

  _BackProgressFollower _ensureDragFollower() =>
      _dragFollower ??= _BackProgressFollower(
        vsync: this,
        spring: _followSpring,
        frameInterval: () => frameIntervalOf(context),
        onChanged: (value) {
          if (_dragHeld && !_dragSelecting && !context.disableAnimations) {
            _backController.value = value.clamp(0.0, 1.0);
          }
        },
      );

  /// 转场期间滑出去的那一页（就是刚刚离开的目录）。
  ///
  /// 底下的真实页面在转场开始前就已经退好栈、换成上一级了，
  /// 所以底下永远是「最终要看到的那个页面」，不会出现空白或二次加载。
  String? _outgoingPath;

  /// 幽灵页要沿用的滚动位置。
  var _outgoingScrollOffset = 0.0;

  String? _dragSourcePath;
  String? _dragParentPath;
  bool _dragHeld = false;
  bool _dragSelecting = false;
  double _dragProgress = 0;

  bool get _returning =>
      _outgoingPath != null || _dragParentPath != null || _dragHeld;

  /// 当前 tab 是否在前台，由 HomeShell 的 [TabActiveScope] 提供。
  var _tabActive = true;

  /// 多选模式下的选中路径集合。
  final _selected = <String, FsFile>{};
  bool get _selecting => _selected.isNotEmpty;

  /// 正在播放「移除」动画的路径。
  ///
  /// 删除 / 移动成功后先把它们收进这里，行会折叠淡出，
  /// 动画播完才真正从列表数据里摘掉——否则行会瞬间消失，很突兀。
  final _removing = <String>{};

  /// 各目录上次离开时的滚动偏移。
  ///
  /// 单实例的滚动控制器会在目录间复用，进出目录时把偏移记下来、回来再还原，
  /// 侧滑返回上一级时才不会「啪」地跳回顶部。
  final Map<String, double> _scrollMemory = {};

  /// 待恢复滚动位置的目录。要等这一目录真正铺好内容（非加载态且有列表）
  /// 再跳，否则在加载态里 maxScrollExtent 还是 0，偏移会被夹成 0。
  String? _pendingScrollPath;

  /// 从第几项开始是「这一批新增 / 换页」的内容，供入场动效用；-1 表示无。
  var _revealStart = -1;

  /// 批次令牌：延时清除时用它判断是否已被新批次顶替，避免误清。
  var _revealToken = 0;

  /// 上次记录批次时所在目录，切目录时重置批次。
  String? _revealPath;
  String? _skipEntrancePath;

  /// 新目录首次铺好内容时是否还要补一次入场（每个目录只补一次）。
  var _entrancePending = false;

  /// 上一次 build 看到的内容长度、页码与首尾项，用来派生「追加 / 换页」。
  /// 只看长度不够：末页项数少，翻回首页反而像「追加涨了」，必须核对首尾项。
  var _lastFilesLength = 0;
  var _lastPage = 1;
  String? _lastFirstPath;
  String? _lastTailPath;

  bool get _isPreview => widget.previewPath != null;

  /// 现在按返回键 / 侧滑，能不能退到上一级目录。
  ///
  /// 还要求文件页所在的这条路由在最上层：打开了文件详情 / 搜索页时，
  /// 返回应该交给那些页面自己 pop，不能被目录栈截走。
  bool get _canHandleBack =>
      _tabActive && (ModalRoute.of(context)?.isCurrent ?? true);

  bool get _canGoBackFolder =>
      _canHandleBack && ref.read(navigationStackProvider).length > 1;

  bool get _canStartBackDrag =>
      !_returning && _canHandleBack && (_selecting || _canGoBackFolder);

  @override
  void initState() {
    super.initState();
    if (!_isPreview) {
      _scrollController.addListener(_maybeLoadMore);
      WidgetsBinding.instance.addObserver(this);
    }
  }

  List<FsFile>? _viewSource;
  (bool, FileSortField, bool)? _viewSort;
  List<FsFile> _viewFiles = const [];

  List<FsFile> _visibleFiles(List<FsFile> files, AppPreferences preferences) {
    final sort = (
      preferences.showHiddenFiles,
      preferences.sortField,
      preferences.sortAscending,
    );
    if (!identical(_viewSource, files) || _viewSort != sort) {
      // 刷新指示器、主题或转场重建不应重新排序已经显示的大目录。
      _viewFiles = applyView(files, preferences: preferences);
      _viewSource = files;
      _viewSort = sort;
    }
    return _viewFiles;
  }

  static const _loadAheadExtent = 600.0;
  static const _emptyPagePrefetchLimit = 3;
  var _emptyPagePrefetchCount = 0;

  void _maybeLoadMore() {
    if (_isPreview || _returning || _scrollController.positions.length != 1) {
      return;
    }
    final position = _scrollController.position;
    // Sliver 懒建的行不应在已经开始滚动后才补播入场。
    if (_revealStart >= 0 && position.hasPixels && position.pixels > 8) {
      _revealStart = -1;
      ++_revealToken;
    }
    if (position.hasContentDimensions) {
      _queueLoadMore(position, scrolling: true);
    }
  }

  /// ScrollController 只报告偏移，短列表或视口重新布局时不一定有滚动事件。
  /// 使用正在布局的列表的 metrics，而不是过渡期间可能同时附着两棵子树的 controller。
  void _queueLoadMore(ScrollMetrics? metrics, {bool scrolling = false}) {
    if (_isPreview || !_tabActive || _returning ||
        ref.read(preferencesProvider).paginationType != FilePaginationType.loadMore) {
      return;
    }
    final path = ref.read(currentPathProvider);
    final source = ref.read(directoryProvider(path));
    if (!source.hasMore || source.isLoading || source.isRefreshing ||
        source.isLoadingMore || source.moreFailed) {
      return;
    }
    final visibleCount = _visibleFiles(source.files, ref.read(preferencesProvider)).length;
    final empty = visibleCount == 0;
    if (empty && _emptyPagePrefetchCount >= _emptyPagePrefetchLimit) return;
    if (!empty) {
      if (metrics == null || metrics.viewportDimension <= 0) return;
      // 页脚及安全区也占滚动高度，不用 maxScrollExtent == 0 判断是否填满。
      final limit = scrolling ? _loadAheadExtent : 180 + _fabDockLift(context);
      if (metrics.extentAfter > limit) return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_tabActive || _returning ||
          ref.read(currentPathProvider) != path ||
          !identical(ref.read(directoryProvider(path)), source)) {
        return;
      }
      final notifier = ref.read(directoryProvider(path).notifier);
      if (empty) _emptyPagePrefetchCount++;
      unawaited(notifier.loadMore());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 记住某目录当前的滚动偏移（离开该目录前调用）。
  void _rememberScroll(String path) {
    if (path.isEmpty || _scrollController.positions.length != 1) {
      return;
    }
    _scrollMemory[path] = _scrollController.offset;
  }

  /// 标记「下次这个目录铺好内容后，把滚动位置还原到记忆值」。
  void _requestScrollRestore(String path) {
    _pendingScrollPath = path;
  }

  /// 在 build 里调用：等到目标目录真正就绪（非加载中且已有列表）再还原偏移。
  void _applyPendingScrollRestore(DirectoryState directory) {
    final path = _pendingScrollPath;
    if (path == null || path != directory.path) {
      return;
    }
    if (directory.isLoading) {
      return;
    }
    if (directory.files.isEmpty) {
      // 空目录没什么可还原的，清掉待办即可。
      _pendingScrollPath = null;
      return;
    }
    final target = _scrollMemory[path] ?? 0.0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _pendingScrollPath != path ||
          _scrollController.positions.length != 1 ||
          ref.read(currentPathProvider) != path) {
        return;
      }
      _pendingScrollPath = null;
      final max = _scrollController.position.maxScrollExtent;
      final offset = target.clamp(0.0, max);
      if (_scrollController.offset != offset) {
        _scrollController.jumpTo(offset);
      }
    });
  }

  /// 让从 [start] 开始的项播放一次入场动效，延时后清掉，
  /// 这样之后普通滚动时老项不会反复重播。
  void _markReveal(int start) {
    _revealStart = start;
    final token = ++_revealToken;
    Future<void>.delayed(const Duration(milliseconds: 900), () {
      if (!mounted || token != _revealToken) {
        return;
      }
      _revealStart = -1;
    });
  }

  /// 按需给列表项套入场动效：只在本批「入场窗口」内交错浮现一次。
  ///
  /// 不再用「index < 24 永久挂动画」的判定。原因见 [shouldRevealRow]：懒构建的
  /// Sliver 会销毁/重挂滚出屏幕的行，按索引判定会让动画反复重播。改成只在
  /// [_markReveal] 开启的短窗口内动画，窗口一关，任何（包括被重新挂载的）行都原样渲染。
  Widget _revealItem(int index, Widget child, double offset) {
    // 幽灵页（返回转场的快照层）是一棵新挂载的子树，且被 TickerMode 关掉：
    // 入场动效的控制器不会推进，会永远停在 opacity 0，滑出的卡片列表就成空白。
    // 幽灵本就该呈现「已经落定的最终一帧」，这里直接原样渲染，不挂入场动效。
    if (_isPreview) {
      return child;
    }
    if (!shouldRevealRow(index, _revealStart, _entranceLimit)) {
      return child;
    }
    return StaggeredFadeIn(
      index: index - _revealStart,
      offset: offset,
      child: child,
    );
  }

  /// 分页模式下切页：拉取目标页并把列表滚回顶部。
  Future<void> _changePage(int page) async {
    final path = ref.read(currentPathProvider);
    await ref.read(directoryProvider(path).notifier).goToPage(page);
    if (!mounted || !_scrollController.hasClients) {
      return;
    }
    _scrollController.jumpTo(0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // IndexedStack 里所有 tab 都活着，返回只归前台那一页管。
    _tabActive = TabActiveScope.of(context);
  }

  @override
  void dispose() {
    _dragFollower?.dispose();
    if (!_isPreview) {
      WidgetsBinding.instance.removeObserver(this);
      _backController.dispose();
    }
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _goBack() async {
    if (_returning || !_canGoBackFolder) {
      return;
    }
    if (context.disableAnimations) {
      _popFolder();
      return;
    }
    final source = ref.read(currentPathProvider);
    final offset = _scrollController.positions.length == 1
        ? _scrollController.offset
        : 0.0;
    // 同一帧挂出场页并退栈，避免先画出两个错位的当前目录。
    setState(() {
      _outgoingPath = source;
      _outgoingScrollOffset = offset;
    });
    // 转场期间暂缓网络刷新，防止局域网响应与 JSON 解析砸在动画正中间导致掉帧。
    final parent = _popFolder(deferRefresh: true);
    try {
      await _backController
          .animateWith(
            ArrivingSimulation(
              SpringSimulation(
                _commitSpring,
                0,
                1,
                _tapBackVelocity,
                tolerance: _backTolerance,
                snapToEnd: true,
              ),
              end: 1,
            ),
          )
          .orCancel;
    } on TickerCanceled {
      return;
    }
    if (mounted) {
      setState(() => _outgoingPath = null);
      _backController.value = 0;
      if (parent != null) {
        _refreshParent(parent);
      }
    }
  }

  bool _beginBackDrag() {
    if (!_canStartBackDrag) {
      return false;
    }
    if (_selecting) {
      _dragSelecting = true;
      _dragHeld = true;
      _dragProgress = 0;
      return true;
    }
    final stack = ref.read(navigationStackProvider);
    setState(() {
      _dragSourcePath = stack.last;
      _dragParentPath = stack[stack.length - 2];
      _dragHeld = true;
      _dragProgress = 0;
    });
    return true;
  }

  void _updateBackDrag(double progress) {
    if (!_dragHeld) {
      return;
    }
    _dragProgress = progress.clamp(0.0, 1.0);
    if (!_dragSelecting && !context.disableAnimations) {
      _backController.value = _dragProgress;
    }
  }

  Future<void> _finishBackDrag(bool commit, {double velocity = 0}) async {
    if (!_dragHeld) {
      return;
    }
    _dragHeld = false;
    _dragFollower?.stop();
    if (_dragSelecting) {
      _dragSelecting = false;
      if (commit && _canHandleBack) {
        _exitSelection();
      }
      return;
    }
    final target = commit ? 1.0 : 0.0;
    if (!context.disableAnimations && _backController.value != target) {
      final from = _backController.value;
      final Simulation simulation;
      if (commit) {
        // 系统预测性返回松手或慢拖停顿后速度可能接近 0；按剩余距离给保底推力，
        // 避免先刹一下车再发粘地爬出屏幕。
        final speed = math
            .max(velocity, (1 - from) * 4.0)
            .clamp(0.0, _maxReleaseVelocity);
        simulation = ArrivingSimulation(
          SpringSimulation(
            _commitSpring,
            from,
            1,
            speed,
            tolerance: _backTolerance,
            snapToEnd: true,
          ),
          end: 1,
        );
      } else {
        // 取消时保留轻微正向残速（<=1.5），让卡片顺势收住再柔和弹回左缘，不生硬折返。
        final speed = velocity.clamp(-7.0, 1.5);
        simulation = SpringSimulation(
          _cancelSpring,
          from,
          0,
          speed,
          tolerance: _backTolerance,
          snapToEnd: true,
        );
      }
      try {
        await _backController.animateWith(simulation).orCancel;
      } on TickerCanceled {
        return;
      }
    }
    if (!mounted) {
      return;
    }
    final stack = ref.read(navigationStackProvider);
    if (commit &&
        _canGoBackFolder &&
        stack.last == _dragSourcePath &&
        stack[stack.length - 2] == _dragParentPath) {
      _popFolder();
    }
    setState(() {
      _dragSourcePath = null;
      _dragParentPath = null;
    });
    _backController.value = 0;
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (!_beginBackDrag()) {
      return false;
    }
    final mapped = mapPredictiveBackProgress(backEvent.progress);
    _dragProgress = mapped;
    if (!_dragSelecting && !context.disableAnimations) {
      _ensureDragFollower().jumpTo(mapped);
      _backController.value = mapped;
    }
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!_dragHeld) {
      return;
    }
    final mapped = mapPredictiveBackProgress(backEvent.progress);
    _dragProgress = mapped;
    if (!_dragSelecting && !context.disableAnimations) {
      _ensureDragFollower().animateTo(mapped);
    }
  }

  @override
  void handleCommitBackGesture() {
    final velocity = _dragFollower?.velocity ?? 0;
    _dragFollower?.stop();
    unawaited(_finishBackDrag(true, velocity: velocity));
  }

  @override
  void handleCancelBackGesture() {
    final velocity = _dragFollower?.velocity ?? 0;
    _dragFollower?.stop();
    unawaited(_finishBackDrag(false, velocity: velocity));
  }

  void _refreshParent(String parent) {
    // 后台刷新上一层：状态是常驻的，所以列表不会先空一下再出现，
    // 只是在原列表上原地更新。
    ref
        .read(directoryProvider(parent).notifier)
        .refreshIfStale(maxAge: Duration.zero);
  }

  String? _popFolder({bool deferRefresh = false}) {
    final stack = ref.read(navigationStackProvider);
    final current = stack.isNotEmpty ? stack.last : '/';
    // 离开前先记住当前目录的滚动位置，回来时还原。
    _rememberScroll(current);
    final parent = stack.length > 1 ? stack[stack.length - 2] : null;
    if (parent != null) {
      _skipEntrancePath = parent;
      _requestScrollRestore(parent);
      if (_returning && _scrollController.positions.length == 1) {
        final offset = _scrollMemory[parent] ?? 0.0;
        if (_scrollController.offset != offset) {
          _scrollController.jumpTo(offset);
        }
      }
    }
    ref.read(navigationStackProvider.notifier).pop();
    if (parent != null && !deferRefresh) {
      _refreshParent(parent);
    }
    return parent;
  }

  void _toggleSelection(FsFile file) {
    setState(() {
      if (_selected.remove(file.path) == null) {
        _selected[file.path] = file;
      }
    });
  }

  void _exitSelection() {
    setState(_selected.clear);
  }

  void _openDirectory(String path) {
    _rememberScroll(ref.read(currentPathProvider));
    ref.read(recentProvider.notifier).record(path: path, name: '', isDir: true);
    ref.read(navigationStackProvider.notifier).enter(path);
    // 再次进入老目录时数据可能过期，静默刷新一次（列表不会被清空）
    ref.read(directoryProvider(path).notifier).refreshIfStale();
    // 进过的目录回到上次位置；没进过的默认 0（顶部）。
    _requestScrollRestore(path);
  }

  /// 跳到任意目录（书签入口）。
  void _jumpTo(String path) {
    final target = _normalizePath(path);
    if (target.isEmpty) {
      return;
    }
    _rememberScroll(ref.read(currentPathProvider));
    ref
        .read(recentProvider.notifier)
        .record(path: target, name: '', isDir: true);
    ref.read(navigationStackProvider.notifier).jumpTo(target);
    ref.read(directoryProvider(target).notifier).refreshIfStale();
    _requestScrollRestore(target);
  }

  void _toggleBookmark(String path, String name) {
    final notifier = ref.read(bookmarksProvider.notifier);
    final wasBookmarked = notifier.isBookmarked(path);
    notifier.toggle(path, name);
    banner(wasBookmarked ? '已移出书签' : '已加入书签', level: BannerLevel.success);
  }

  /// 打开「书签」面板：点一下直接跳到收藏的文件夹。
  Future<void> _openBookmarks() async {
    final currentPath = ref.read(currentPathProvider);
    await showSheet<void>(
      context: context,
      props: const SheetProps(detents: [0.62]),
      builder: (sheetContext) => _BookmarksSheet(
        currentPath: currentPath,
        currentName: _basename(currentPath),
        onJump: (path) {
          Navigator.of(sheetContext).pop();
          _jumpTo(path);
        },
      ),
    );
  }

  /// 根目录顶部的快捷区：书签条 + 最近访问条，两者都没有时返回空。
  Widget _rootShortcuts(bool showBookmarks, bool showRecent) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showBookmarks)
          _BookmarksBanner(onJump: _jumpTo, onOpenAll: _openBookmarks),
        if (showBookmarks && showRecent) const SizedBox(height: 8),
        if (showRecent)
          _RecentBanner(
            onJump: _jumpTo,
            onOpenFile: _openFile,
            onClear: _clearRecent,
          ),
      ],
    );
  }

  void _clearRecent() {
    ref.read(recentProvider.notifier).clear();
    banner('已清除最近浏览');
  }

  /// 加密目录：弹出密码框，校验成功后原地刷新。
  Future<void> _unlockDirectory(String path) async {
    final password = await _promptText(
      title: '输入目录密码',
      hint: '该目录已加密',
      obscure: true,
      confirmLabel: '解锁',
    );
    if (password == null || password.isEmpty || !mounted) {
      return;
    }
    final error = await ref
        .read(directoryProvider(path).notifier)
        .unlock(password);
    if (!mounted) {
      return;
    }
    if (error == null) {
      banner('已解锁', level: BannerLevel.success);
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    } else {
      banner(error, level: BannerLevel.error);
    }
  }

  Future<void> _handleBack() async {
    if (_selecting) {
      _exitSelection();
      return;
    }
    await _goBack();
  }

  Future<void> _openFile(FsFile file) async {
    ref
        .read(recentProvider.notifier)
        .record(
          path: file.path,
          name: file.name,
          isDir: false,
          size: file.size,
          type: file.type,
        );
    await Navigator.of(context).push(
      pageRoute<void>(
        (_) => FileDetailPage(file: file, path: file.path),
        name: 'detail',
      ),
    );
  }

  Future<void> _pickUpload() async {
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty) {
      return;
    }
    final files = <File>[
      for (final file in picked)
        if (file.path != null) File(file.path!),
    ];
    if (files.isEmpty) {
      return;
    }
    final directory = ref.read(currentPathProvider);
    final ids = await ref
        .read(transferProvider.notifier)
        .enqueueUploads(files: files, directory: directory);
    if (!mounted || ids.isEmpty) {
      return;
    }
    banner('已加入 ${ids.length} 个上传任务');
  }

  Future<void> _createFolder() async {
    final name = await _promptText(
      title: AppStrings.newFolder,
      hint: AppStrings.folderName,
    );
    if (name == null || name.trim().isEmpty) {
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    final directory = ref.read(currentPathProvider);
    try {
      await client.mkdir(_joinPath(directory, name.trim()));
      ref.read(directoryProvider(directory).notifier).invalidateSelf();
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  /// 通用单行输入对话框。
  Future<String?> _promptText({
    required String title,
    required String hint,
    String initial = '',
    bool obscure = false,
    String confirmLabel = AppStrings.confirm,
  }) {
    final controller = TextEditingController(text: initial);
    return showFloatingDialog<String>(
      context: context,
      child: AlertDialog(
        title: title,
        hasFields: true,
        child: _PromptField(
          controller: controller,
          hint: hint,
          obscure: obscure,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text(AppStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
  }

  /// 长按菜单里「删除」单个文件/文件夹：确认后直接删，不进多选。
  ///
  /// 之前这里先置 `_selecting = true` 再调 `_deleteSelected()`，于是删一个文件
  /// 会整页弹出一排多选框。单删现在走这条独立路径，多选框只由「选择」进入。
  Future<void> _deleteFile(FsFile file) async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: '删除 ${file.name}',
        destructive: true,
        child: Text(AppStrings.deleteConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text(AppStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text(AppStrings.delete),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    final directory = ref.read(currentPathProvider);
    try {
      await client.remove(dir: directory, names: [file.name]);
      if (!mounted) {
        return;
      }
      await _dropPaths([file.path]);
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  Future<void> _deleteSelected() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    final confirmed = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: '删除 ${_selected.length} 个项目',
        destructive: true,
        child: Text(AppStrings.deleteConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text(AppStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text(AppStrings.delete),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    final directory = ref.read(currentPathProvider);
    final paths = _selected.keys.toList();
    final names = {for (final path in paths) _basename(path)}.toList();
    try {
      await client.remove(dir: directory, names: names);
      if (!mounted) {
        return;
      }
      await _dropPaths(paths);
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  /// 让若干行先折叠淡出，再从列表数据里摘掉，最后向服务端对齐。
  ///
  /// 顺序不能反：先摘数据的话行会「啪」地消失，看不到任何过渡；
  /// 先播动画再摘，用户看到的是「东西被收走」。
  Future<void> _dropPaths(List<String> paths) async {
    if (paths.isEmpty) {
      return;
    }
    final directory = ref.read(currentPathProvider);
    // 按列表顺序给每行排一个很小的级联延迟：多行同时 SizeTransition 会在同一帧里
    // 把整张列表一起重排，看起来「嗡」地抖一下；错开几十毫秒就变成依次被收走。
    final files = ref.read(directoryProvider(directory)).files;
    final orderOf = {for (var i = 0; i < files.length; i++) files[i].path: i};
    final ordered = [...paths]
      ..sort((a, b) => (orderOf[a] ?? 0).compareTo(orderOf[b] ?? 0));
    // 级联总时长封顶约 200ms：行多时每步更短，不会拖太久。
    final stepMs = ordered.length <= 1
        ? 0
        : (200 ~/ (ordered.length - 1)).clamp(4, 28).toInt();
    for (var i = 0; i < ordered.length; i++) {
      if (i > 0) {
        await Future<void>.delayed(Duration(milliseconds: stepMs));
      }
      if (!mounted) {
        return;
      }
      setState(() => _removing.add(ordered[i]));
    }
    // 等最后一行的折叠动画真正起步（下一帧 didUpdateWidget 才会 forward），
    // 再按动画时长计时摘数据；否则固定 delay 会少算最早一帧，行会闪一下。
    await WidgetsBinding.instance.endOfFrame;
    await Future<void>.delayed(_removalDuration);
    if (!mounted) {
      return;
    }
    final notifier = ref.read(directoryProvider(directory).notifier);
    notifier.removeLocally(ordered);
    setState(() => _removing.removeAll(ordered));
    _exitSelection();
    // 服务端列表回来对齐（失败也不影响本地已经摘掉的结果）
    notifier.invalidateSelf();
  }

  /// 多选下载：文件进下载队列，目录走打包下载。
  Future<void> _downloadSelected() async {
    final targets = _selected.values.toList();
    if (targets.isEmpty) {
      return;
    }
    final notifier = ref.read(transferProvider.notifier);
    for (final file in targets) {
      if (file.isDir) {
        await notifier.enqueueDirectoryDownload(file);
      } else {
        await notifier.enqueueDownload(file);
      }
    }
    if (!mounted) {
      return;
    }
    banner('已加入下载队列 ${targets.length} 项');
    _exitSelection();
  }

  /// 多选移动 / 复制：先选目标目录，再一次性提交。
  Future<void> _transferSelected({required bool copy}) async {
    final sourceDir = ref.read(currentPathProvider);
    final paths = _selected.keys.toList();
    if (paths.isEmpty) {
      return;
    }
    final target = await Navigator.of(context).push<String>(
      pageRoute<String>(
        (_) => DirectoryTreePicker(
          initialPath: sourceDir,
          title: copy ? AppStrings.copyTo : AppStrings.moveTo,
          disabledPath: copy ? null : sourceDir,
        ),
        name: 'dir-picker',
      ),
    );
    if (target == null || target == sourceDir || !mounted) {
      return;
    }
    final result = await ref
        .read(fileActionsProvider)
        .moveOrCopy(
          copy: copy,
          srcDir: sourceDir,
          dstDir: target,
          names: [for (final path in paths) _basename(path)],
        );
    if (!mounted) {
      return;
    }
    banner(
      result.ok ? '${result.message} → $target' : result.message,
      level: result.ok ? BannerLevel.success : BannerLevel.error,
    );
    if (!result.ok) {
      return;
    }
    if (result.submitTasks) {
      unawaited(ref.read(serverTaskProvider.notifier).refresh());
    }
    if (copy) {
      // 复制不动源目录，刷新一下拿服务端的最新状态即可
      _exitSelection();
      ref.read(directoryProvider(sourceDir).notifier).invalidateSelf();
      return;
    }
    // 移动：源目录里的这些项已经没了，同样播一遍收走动画
    await _dropPaths(paths);
  }

  /// 浏览压缩包内容（不整包下载）。
  void _browseArchive(FsFile file) {
    Navigator.of(context).push(
      pageRoute<void>(
        (_) => ArchiveBrowsePage(path: file.path),
        name: 'archive-browse',
      ),
    );
  }

  /// 多选批量重命名。
  Future<void> _batchRenameSelected() async {
    final dir = ref.read(currentPathProvider);
    final targets = _selected.values.toList();
    if (targets.isEmpty) {
      return;
    }
    final changed = await Navigator.of(context).push<bool>(
      pageRoute<bool>(
        (_) => BatchRenamePage(srcDir: dir, files: targets),
        name: 'batch-rename',
      ),
    );
    if (changed != true || !mounted) {
      return;
    }
    _exitSelection();
    ref.read(directoryProvider(dir).notifier).invalidateSelf();
    banner('已重命名');
  }

  Future<void> _rename(FsFile file) async {
    final name = await _promptText(
      title: AppStrings.rename,
      hint: AppStrings.newName,
      initial: file.name,
    );
    if (name == null || name.trim().isEmpty || name.trim() == file.name) {
      return;
    }
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      await client.rename(path: file.path, name: name.trim());
      ref
          .read(directoryProvider(ref.read(currentPathProvider)).notifier)
          .invalidateSelf();
    } on AlistException catch (error) {
      if (mounted) {
        banner(error.message, level: BannerLevel.error);
      }
    }
  }

  /// 移动 / 复制：先选目标目录，再提交给服务端。
  Future<void> _transferTo(FsFile file, {required bool copy}) async {
    final sourceDir = ref.read(currentPathProvider);
    final target = await Navigator.of(context).push<String>(
      pageRoute<String>(
        (_) => DirectoryTreePicker(
          initialPath: sourceDir,
          title: copy ? AppStrings.copyTo : AppStrings.moveTo,
          disabledPath: copy ? null : sourceDir,
        ),
        name: 'dir-picker',
      ),
    );
    if (target == null || target == sourceDir || !mounted) {
      return;
    }
    final result = await ref
        .read(fileActionsProvider)
        .moveOrCopy(
          copy: copy,
          srcDir: sourceDir,
          dstDir: target,
          names: [file.name],
        );
    if (!mounted) {
      return;
    }
    banner(
      result.ok ? '${result.message} → $target' : result.message,
      level: result.ok ? BannerLevel.success : BannerLevel.error,
    );
    if (result.submitTasks) {
      // 服务端任务已经排上，这里立刻刷新一次任务列表，用户切到任务中心就能看到
      unawaited(ref.read(serverTaskProvider.notifier).refresh());
    } else if (result.ok) {
      // 同步完成：目标目录可能变了，刷新源目录即可
      ref.read(directoryProvider(sourceDir).notifier).invalidateSelf();
    }
  }

  /// 解压压缩包到当前目录（可选密码、可选内层路径）。
  Future<void> _decompress(FsFile file) async {
    final sourceDir = ref.read(currentPathProvider);
    final password = await _promptText(
      title: '解压到当前目录',
      hint: '压缩包有密码时填写，没有可留空',
      obscure: true,
      confirmLabel: '开始解压',
    );
    if (password == null || !mounted) {
      return;
    }
    final result = await ref
        .read(fileActionsProvider)
        .decompress(
          srcDir: sourceDir,
          dstDir: sourceDir,
          name: file.name,
          password: password.trim().isEmpty ? null : password.trim(),
        );
    if (!mounted) {
      return;
    }
    banner(
      result.message,
      level: result.ok ? BannerLevel.success : BannerLevel.error,
    );
    if (result.submitTasks) {
      unawaited(ref.read(serverTaskProvider.notifier).refresh());
      // 解压产物会陆续落盘，稍后自动刷新一次目录
      unawaited(
        Future<void>.delayed(const Duration(seconds: 3), () {
          if (!mounted) {
            return;
          }
          ref.read(directoryProvider(sourceDir).notifier).invalidateSelf();
        }),
      );
    }
  }

  /// 把单个文件/文件夹分享出去：跳到分享页并直接弹创建框。
  void _share(FsFile file) {
    Navigator.of(context).push(
      pageRoute<void>(
        (_) => SharePage(initialFiles: [file.path]),
        name: 'share',
      ),
    );
  }

  /// 打开离线下载页，默认保存到当前目录。
  void _openOfflineDownload() {
    Navigator.of(context).push(
      pageRoute<void>(
        (_) => OfflineDownloadPage(targetPath: ref.read(currentPathProvider)),
        name: 'offline-download',
      ),
    );
  }

  Future<void> _download(FsFile file) async {
    final transfers = ref.read(transferProvider.notifier);
    if (file.isDir) {
      // 服务端没有「目录直出 zip」，这里由客户端递归下载后本地打包
      await transfers.enqueueDirectoryDownload(file);
      if (mounted) {
        banner('已开始打包下载 ${file.name}');
      }
      return;
    }
    await transfers.enqueueDownload(file);
    if (mounted) {
      banner('已开始下载 ${file.name}');
    }
  }

  /// 固定 / 取消固定某个文件的离线副本。
  Future<void> _toggleOffline(FsFile file) async {
    final notifier = ref.read(offlineProvider.notifier);
    final existing = notifier.entryOf(file.path);
    if (existing != null) {
      if (existing.localPath.isNotEmpty) {
        try {
          final local = File(existing.localPath);
          if (await local.exists()) {
            await local.delete();
          }
        } on Object {
          // 本地删不掉不影响移除清单
        }
      }
      notifier.unpin(file.path);
      if (mounted) {
        banner('已取消离线');
      }
      return;
    }
    notifier.pin(
      path: file.path,
      name: file.name,
      size: file.size,
      type: file.type,
    );
    await ref
        .read(transferProvider.notifier)
        .enqueueDownload(file, offline: true);
    if (mounted) {
      banner('已加入离线下载');
    }
  }

  void _showFileMenu(FsFile file) {
    // 菜单行数随文件类型变化（压缩包多「解压」，文件夹多「移动/复制」），
    // 档位按实际行数算：每行 47 + Card 竖向 padding 12 + 外层 24，
    // 否则固定档位会在行数变化后留出大片空白或者反过来被截断。
    final rows = _menuRowCount(file) + 1;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final contentHeight = rows * 47 + 12 + 24.0;
    final fitDetent = (contentHeight / screenHeight).clamp(0.22, 0.9);
    final dirBookmarked =
        file.isDir &&
        ref.read(bookmarksProvider.notifier).isBookmarked(file.path);
    final offlinePinned =
        !file.isDir && ref.read(offlineProvider.notifier).isPinned(file.path);
    showSheet<void>(
      context: context,
      props: SheetProps(detents: [fitDetent]),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SurfaceScope(
            level: SurfaceLevel.floatingOf(context.colorScheme),
            child: Card(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _MenuRow(
                    glyph: AppGlyphs.download,
                    label: file.isDir ? '打包下载' : AppStrings.download,
                    onPressed: () {
                      Navigator.of(sheetContext).pop();
                      _download(file);
                    },
                  ),
                  if (file.isDir)
                    _MenuRow(
                      glyph: dirBookmarked
                          ? AppGlyphs.bookmarkFilled
                          : AppGlyphs.bookmark,
                      label: dirBookmarked ? '移出书签' : '加入书签',
                      onPressed: () {
                        Navigator.of(sheetContext).pop();
                        _toggleBookmark(file.path, file.name);
                      },
                    ),
                  if (!file.isDir)
                    _MenuRow(
                      glyph: AppGlyphs.download,
                      label: offlinePinned ? '取消离线' : '离线可用',
                      onPressed: () {
                        Navigator.of(sheetContext).pop();
                        _toggleOffline(file);
                      },
                    ),
                  _MenuRow(
                    glyph: AppGlyphs.moveTo,
                    label: AppStrings.moveTo,
                    onPressed: () {
                      Navigator.of(sheetContext).pop();
                      _transferTo(file, copy: false);
                    },
                  ),
                  _MenuRow(
                    glyph: AppGlyphs.copyFile,
                    label: AppStrings.copyTo,
                    onPressed: () {
                      Navigator.of(sheetContext).pop();
                      _transferTo(file, copy: true);
                    },
                  ),
                  if (_isArchive(file))
                    _MenuRow(
                      glyph: AppGlyphs.archive,
                      label: '解压',
                      onPressed: () {
                        Navigator.of(sheetContext).pop();
                        _decompress(file);
                      },
                    ),
                  if (_isArchive(file))
                    _MenuRow(
                      glyph: AppGlyphs.folder,
                      label: '浏览内容',
                      onPressed: () {
                        Navigator.of(sheetContext).pop();
                        _browseArchive(file);
                      },
                    ),
                  _MenuRow(
                    glyph: AppGlyphs.externalLink,
                    label: '分享',
                    onPressed: () {
                      Navigator.of(sheetContext).pop();
                      _share(file);
                    },
                  ),
                  _MenuRow(
                    glyph: AppGlyphs.edit,
                    label: AppStrings.rename,
                    onPressed: () {
                      Navigator.of(sheetContext).pop();
                      _rename(file);
                    },
                  ),
                  _MenuRow(
                    glyph: AppGlyphs.listView,
                    label: '选择',
                    onPressed: () {
                      Navigator.of(sheetContext).pop();
                      if (!_selected.containsKey(file.path)) {
                        _toggleSelection(file);
                      }
                    },
                  ),
                  _MenuRow(
                    glyph: AppGlyphs.trash,
                    label: AppStrings.delete,
                    danger: true,
                    onPressed: () {
                      Navigator.of(sheetContext).pop();
                      _deleteFile(file);
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final stack = _isPreview
        ? const <String>[]
        : ref.watch(navigationStackProvider);
    final String path = widget.previewPath ?? ref.watch(currentPathProvider);
    var raw = ref.watch(directoryProvider(path));
    if (_isPreview) {
      // 预览优先用「离开时那一帧」的快照：provider 万一正在重新加载，
      // 底图也不会先闪空目录、等松手时才把数据弹出来。
      final snapshot = ref.watch(directorySnapshotsProvider)[path];
      if (snapshot != null &&
          raw.files.isEmpty &&
          raw.error == null &&
          !raw.needsPassword) {
        raw = snapshot;
      }
    }
    final directory = raw.copyWith(
      files: _visibleFiles(raw.files, ref.watch(preferencesProvider)),
    );
    // 记录「这一批新增 / 换页」的起点，供入场动效只作用于新内容。
    // 用 build 内的字段对比来派生，而不是 ref.listen：reveal 起点必须
    // 在本次 build 渲染前就确定，监听回调与 build 的先后顺序不可依赖。
    if (!_isPreview) {
      // 用未过滤的 raw 计数：隐藏文件开关只影响可见集合，不该触发「追加」动效。
      if (_revealPath != path) {
        _selected.clear();
        _emptyPagePrefetchCount = 0;
        _revealPath = path;
        _revealStart = -1;
        _entrancePending = _skipEntrancePath != path;
        _skipEntrancePath = null;
      } else if (!_returning) {
        final prevLength = _lastFilesLength;
        final appended =
            prevLength > 0 &&
            raw.files.length > prevLength &&
            _lastFirstPath != null &&
            raw.files.first.path == _lastFirstPath &&
            _lastTailPath != null &&
            raw.files[prevLength - 1].path == _lastTailPath;
        // 只有「翻页」（整页替换）才让整页从顶部浮现一次；「加载更多」续页（appended）
        // 把新页静态贴到尾部，不逐项重放入场动画——否则每滚到底续一页就整批交错浮现
        // 一次，还会先把新行停在透明/下移态，看起来既像「又播了一次动画」又像「位置没保持」。
        if (!appended && raw.page != _lastPage) {
          _markReveal(0);
        }
      }
      // 新目录首次铺好内容（非加载中且已有列表）时补一次入场，仅一次；窗口关闭后滚动不再重播。
      if (_entrancePending &&
          !directory.isLoading &&
          directory.files.isNotEmpty) {
        _entrancePending = false;
        _markReveal(0);
      }
      _lastFilesLength = raw.files.length;
      _lastPage = raw.page;
      _lastFirstPath = raw.files.isEmpty ? null : raw.files.first.path;
      _lastTailPath = raw.files.isEmpty ? null : raw.files.last.path;
      if (directory.files.isEmpty && directory.hasMore) {
        _queueLoadMore(null);
      } else if (directory.files.isNotEmpty) {
        _emptyPagePrefetchCount = 0;
      }
      // 分页方式 / 每页数量改了：按新设置重载当前目录，设置立即生效。
      ref.listen(
        preferencesProvider.select((p) => (p.paginationType, p.pageSize)),
        (previous, next) {
          if (previous == next) {
            return;
          }
          _emptyPagePrefetchCount = 0;
          final current = ref.read(currentPathProvider);
          ref.read(directoryProvider(current).notifier).applyPaginationChange();
        },
      );
      // 目录就绪后把上次离开时的滚动位置还原（侧滑返回不再跳回顶部）。
      _applyPendingScrollRestore(directory);
    }
    final colorScheme = context.colorScheme;
    // 幽灵页按自己的路径算层级，不能跟着已经变化的目录栈走，
    // 否则退栈那一刻它的标题会突然变成 APP 名。
    final depth = _isPreview
        ? path.split('/').where((segment) => segment.isNotEmpty).length + 1
        : stack.length;
    final canGoBack = depth > 1;

    final bookmarkedCurrent = ref.watch(
      bookmarksProvider.select(
        (bookmarks) => bookmarks.any((entry) => entry.path == directory.path),
      ),
    );

    // 预览页（返回转场的底页或幽灵页）只负责渲染静态外观：
    // 跳过 AnimatedSize / FadeSwap / RefreshAction / PopupAnchor / _UploadFab /
    // _SelectionBar 这些带 Ticker 和手势状态的壳，压低起手首帧构建耗时。
    final header = _Header(
      title: canGoBack ? _basename(directory.path) : AppStrings.appName,
      subtitle: canGoBack ? directory.path : null,
      leading: canGoBack
          ? (_isPreview
                ? const _StaticCircleIcon(glyph: AppGlyphs.arrowBack)
                : _CircleButton(
                    glyph: AppGlyphs.arrowBack,
                    onPressed: _handleBack,
                  ))
          : null,
      actions: [
        if (_isPreview)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _StaticCircleIcon(
                glyph: bookmarkedCurrent
                    ? AppGlyphs.bookmarkFilled
                    : AppGlyphs.bookmark,
              ),
              const SizedBox(width: 8),
              const _StaticCircleIcon(glyph: AppGlyphs.search),
              const SizedBox(width: 8),
              const _StaticCircleIcon(
                glyph: AppGlyphs.refresh,
                size: 36,
                iconSize: 16,
              ),
              const SizedBox(width: 8),
              const _StaticCircleIcon(glyph: AppGlyphs.more),
            ],
          )
        else
          AnimatedSize(
            duration: context.motionDuration(const Duration(milliseconds: 180)),
            curve: Curves.easeOutCubic,
            alignment: Alignment.centerRight,
            child: FadeSwap(
              key: const ValueKey('files-header-actions'),
              duration: const Duration(milliseconds: 180),
              alignment: Alignment.centerRight,
              child: _selecting
                  ? Row(
                      key: const ValueKey('selection-actions'),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _CircleButton(
                          glyph: AppGlyphs.close,
                          onPressed: _exitSelection,
                        ),
                      ],
                    )
                  : Row(
                      key: const ValueKey('normal-actions'),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _CircleButton(
                          glyph: bookmarkedCurrent
                              ? AppGlyphs.bookmarkFilled
                              : AppGlyphs.bookmark,
                          onPressed: _openBookmarks,
                        ),
                        const SizedBox(width: 8),
                        _CircleButton(
                          glyph: AppGlyphs.search,
                          onPressed: () => Navigator.of(context).push(
                            pageRoute<void>(
                              (_) => const SearchPage(),
                              name: 'search',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        RefreshAction(
                          // 错误页上点刷新也应切回加载动画（和「重试」一致，给以反馈）；
                          // 正常有内容时仍走原来的下拉刷新，不整页闪成 spinner。
                          onRefresh: () => ref
                              .read(directoryProvider(directory.path).notifier)
                              .load(showLoading: directory.error != null),
                        ),
                        const SizedBox(width: 8),
                        _MoreButton(
                          onOfflineDownload:
                              (ref
                                          .watch(
                                            offlineDownloadToolsProvider(
                                              directory.path,
                                            ),
                                          )
                                          .value ??
                                      const [])
                                  .isEmpty
                              ? null
                              : _openOfflineDownload,
                          onOpenShares: () => Navigator.of(context).push(
                            pageRoute<void>(
                              (_) => const SharePage(),
                              name: 'shares',
                            ),
                          ),
                          onCreateFolder: directory.write
                              ? _createFolder
                              : null,
                        ),
                      ],
                    ),
            ),
          ),
      ],
    );

    // FloatingHeaderBody 负责「滚动时头部背后起渐隐遮罩」这件事，
    // 内容从头部下方开始，头部本身永远浮在最上层。
    //
    // 安全区：FloatingHeader 自己不做避让，必须由这里补上，
    // 否则头部会顶到状态栏/挖孔。
    final page = FloatingHeaderBody(
      backgroundColor: SurfaceLevel.page.colorOf(colorScheme),
      header: SafeArea(bottom: false, child: header),
      body: Stack(
        children: [
          _buildAnimatedBody(context, directory),
          // 右下角浮动操作按钮：上传 / 新建
          //
          // 必须抬到悬浮 Dock 之上。Dock 的高度由 NavigationDock 决定
          // （62 的胶囊 + 文字缩放 + 底部安全区），且 HomeShell 已通过
          // BottomInsetScope 把这个数值广播下来；直接写 bottom: 16 会让
          // 按钮压在 Dock 上，既被遮挡又会抢走点击。
          // 上传按钮与多选条常驻，用「淡出 + 缩放 / 上滑」代替条件渲染的硬切：
          // 进入多选时上传按钮缩退、多选条自底部浮起，退出时反向收起。
          if (directory.write)
            Positioned(
              right: 16,
              bottom: 16 + _fabDockLift(context),
              child: _isPreview
                  ? const _UploadFabVisual()
                  : IgnorePointer(
                      ignoring: _selecting,
                      child: AnimatedScale(
                        scale: _selecting ? 0.9 : 1,
                        duration: context.motionDuration(
                          const Duration(milliseconds: 180),
                        ),
                        curve: Curves.easeOutCubic,
                        child: AnimatedOpacity(
                          key: const ValueKey('files-fab-opacity'),
                          opacity: _selecting ? 0 : 1,
                          duration: context.motionDuration(
                            const Duration(milliseconds: 180),
                          ),
                          child: _UploadFab(
                            onUpload: _pickUpload,
                            onCreateFolder: _createFolder,
                            // 站点没配置下载工具时不显示离线下载，避免点进去是死路
                            onOfflineDownload:
                                (ref
                                            .watch(
                                              offlineDownloadToolsProvider(
                                                directory.path,
                                              ),
                                            )
                                            .value ??
                                        const [])
                                    .isEmpty
                                ? null
                                : _openOfflineDownload,
                          ),
                        ),
                      ),
                    ),
            ),
          // 多选工具条：常驻但默认隐藏、不拦截点击；进出多选态时上滑淡入 / 下滑淡出。
          // 同样要让开悬浮 Dock，否则底部的删除/取消按钮会被 Dock 挡住。
          if (!_isPreview)
            PositionedDirectional(
              start: 12,
              end: 12,
              bottom: 12 + _fabDockLift(context),
              child: IgnorePointer(
                ignoring: !_selecting,
                child: AnimatedSlide(
                  offset: _selecting ? Offset.zero : const Offset(0, 0.25),
                  duration: context.motionDuration(
                    const Duration(milliseconds: 180),
                  ),
                  curve: Curves.easeOutCubic,
                  child: AnimatedOpacity(
                    key: const ValueKey('files-selection-bar-opacity'),
                    opacity: _selecting ? 1 : 0,
                    duration: context.motionDuration(
                      const Duration(milliseconds: 180),
                    ),
                    curve: Curves.easeOutCubic,
                    child: _SelectionBar(
                      count: _selected.length,
                      onDownload: _downloadSelected,
                      onMove: () => _transferSelected(copy: false),
                      onCopy: () => _transferSelected(copy: true),
                      onRename: _batchRenameSelected,
                      onDelete: _deleteSelected,
                      onCancel: _exitSelection,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    if (_isPreview) {
      // 预览层只负责「看起来一样」：不吃点击，也不参与返回。
      return IgnorePointer(child: TickerMode(enabled: false, child: page));
    }

    final dragParent = context.disableAnimations ? null : _dragParentPath;
    return PopScope(
      canPop: !(_tabActive && (stack.length > 1 || _selecting || _returning)),
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && _canHandleBack && !_returning) {
          unawaited(_handleBack());
        }
      },
      child: RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        gestures: {
          _FolderBackDragRecognizer:
              GestureRecognizerFactoryWithHandlers<_FolderBackDragRecognizer>(
                _FolderBackDragRecognizer.new,
                (recognizer) {
                  recognizer
                    ..canStart = () {
                      return _canStartBackDrag;
                    }
                    ..onStart = (_) {
                      _beginBackDrag();
                    }
                    ..onUpdate = (details) {
                      final width = context.size?.width ?? 0;
                      if (width > 0) {
                        _updateBackDrag(
                          _dragProgress + details.delta.dx / width,
                        );
                      }
                    }
                    ..onEnd = (details) {
                      final width = context.size?.width ?? 0;
                      final speed = details.primaryVelocity ?? 0;
                      final commit =
                          speed >= 600 ||
                          (speed > -600 && _dragProgress >= 0.33);
                      unawaited(
                        _finishBackDrag(
                          commit,
                          velocity: width > 0 ? speed / width : 0,
                        ),
                      );
                    }
                    ..onCancel = () => unawaited(_finishBackDrag(false));
                },
              ),
        },
        child: _BackTransitionStage(
          animation: _backController,
          outgoingPath: _outgoingPath,
          outgoingScrollOffset: _outgoingScrollOffset,
          dragParentPath: dragParent,
          dragParentScrollOffset: _scrollMemory[dragParent] ?? 0,
          child: page,
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, DirectoryState directory) {
    // 在早退分支之前订阅，保证每次 build 的依赖一致。
    final bookmarks = ref.watch(bookmarksProvider);
    final recent = ref.watch(recentProvider);
    // 在 build 阶段一次性算好「已离线」路径集合，避免在 sliver 的 itemBuilder
    // （布局期）里调用 ref.watch 触发 Riverpod 断言。
    final offlineReady = ref
        .watch(offlineProvider)
        .where((entry) => entry.isReady)
        .map((entry) => entry.path)
        .toSet();
    if (directory.isLoading && directory.files.isEmpty) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ActivityIndicator.page(),
            SizedBox(height: 12),
            Text('正在读取目录首批文件…'),
          ],
        ),
      );
    }
    if (directory.needsPassword) {
      // 加密目录：不是错误，只是少输一次密码。
      // 这里不能走错误页，否则用户看到「失败」会以为是服务器坏了。
      return _LockedDirectory(
        path: directory.path,
        onUnlock: () => _unlockDirectory(directory.path),
      );
    }
    if (directory.unauthorized) {
      // 登录态失效：正回登录页重新认证，目录里不显示「空」也不给「重试」。
      return const Center(child: ActivityIndicator.page());
    }
    if (directory.error != null) {
      return _ErrorState(
        message: directory.error!,
        // 用户主动重试：清掉错误并立刻回到加载动画，给出可见反馈
        onRetry: () => ref
            .read(directoryProvider(directory.path).notifier)
            .load(refresh: false, showLoading: true),
      );
    }
    final preferences = ref.watch(preferencesProvider);
    // 头部浮在内容之上，列表首项要退到它下方，否则会被挡住
    final topInset = MediaQuery.paddingOf(context).top;
    // 底部留白要同时避开「浮动的上传按钮」和「悬浮 Dock」：
    // 原本固定 96 只够让开按钮，Dock 抬高按钮后会压住最后几项。
    final padding = EdgeInsets.only(
      top: topInset + _headerHeight,
      bottom: 96 + _fabDockLift(context),
      left: 16,
      right: 16,
    );

    // OpenList 的目录横幅（header）与说明（readme）原版网页端都会显示，
    // 这里作为列表头部的一个条带渲染，空内容时不占位。
    final banner = _DirectoryBanner(
      header: directory.header,
      readme: directory.readme,
      hasContent: directory.files.isNotEmpty,
    );
    final bannerHeight = banner.preferredHeight(context);

    // 根目录顶部两条快捷条：书签（用户手动收藏）+ 最近访问（自动记录）。
    // 都只在根目录出现，作为辅助入口，不抢文件列表的视觉重心。
    final showBookmarks = directory.path == '/' && bookmarks.isNotEmpty;
    final showRecent = directory.path == '/' && recent.isNotEmpty;
    final showShortcuts = showBookmarks || showRecent;
    // 分页模式下的总页数与是否显示底部翻页条。
    final pageSize = preferences.pageSize;
    final totalPages = pageSize > 0 && directory.total > 0
        ? (directory.total + pageSize - 1) ~/ pageSize
        : null;
    // 只有一页时不显示翻页条：既没用，又会在每个小目录底部占一行。
    final showPager =
        preferences.paginationType == FilePaginationType.pagination &&
        (directory.page > 1 || directory.hasMore);

    Widget wrapSlotSize(Key key, Duration duration, Widget child) {
      if (_isPreview) {
        return child;
      }
      return AnimatedSize(
        key: key,
        duration: context.motionDuration(duration),
        curve: Curves.easeInOutCubic,
        alignment: Alignment.topCenter,
        child: child,
      );
    }

    // 当前页被隐藏过滤光但仍有后页时，用真正的列表和页脚，不报「文件夹为空」。
    if (directory.isEmpty && !directory.hasMore) {
      return ListView(
        controller: _scrollController,
        padding: padding.copyWith(top: padding.top - 0),
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          wrapSlotSize(
            const ValueKey('files-header-strip'),
            const Duration(milliseconds: 220),
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (showShortcuts)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _rootShortcuts(showBookmarks, showRecent),
                  ),
                if (bannerHeight > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 8, bottom: 8),
                    child: banner,
                  ),
              ],
            ),
          ),
          SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.5,
            child: _EmptyState(
              write: directory.write,
              onCreateFolder: _createFolder,
              onUpload: _pickUpload,
            ),
          ),
          _buildFooter(context, directory, showPager, totalPages),
        ],
      );
    }

    final headerStrip = wrapSlotSize(
      const ValueKey('files-header-strip'),
      const Duration(milliseconds: 220),
      Padding(
        padding: EdgeInsets.fromLTRB(16, topInset + _headerHeight, 16, 0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showShortcuts)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _rootShortcuts(showBookmarks, showRecent),
              ),
            if (bannerHeight > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: banner,
              ),
          ],
        ),
      ),
    );
    final footerSlot = wrapSlotSize(
      const ValueKey('files-footer-slot'),
      const Duration(milliseconds: 200),
      _buildFooter(context, directory, showPager, totalPages),
    );

    if (preferences.viewMode == FileViewMode.grid) {
      return CustomScrollView(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(child: headerStrip),
          SliverPadding(
            padding: padding.copyWith(top: 0),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 116,
                mainAxisSpacing: 16,
                crossAxisSpacing: 12,
                childAspectRatio: 0.78,
              ),
              itemCount: directory.files.length,
              itemBuilder: (context, index) {
                final file = directory.files[index];
                final tile = _buildGridTile(file, offlineReady);
                // 用路径做 key：翻页换内容时元素会重建，入场动效才会真正重播；
                // 追加下一页时老项 key 不变，不会跟着重播。
                return KeyedSubtree(
                  key: ValueKey(file.path),
                  child: _revealItem(index, tile, 18),
                );
              },
            ),
          ),
          SliverToBoxAdapter(child: footerSlot),
        ],
      );
    }

    return CustomScrollView(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(child: headerStrip),
        SliverPadding(
          padding: padding.copyWith(top: 0),
          sliver: SliverList.separated(
            itemCount: directory.files.length,
            separatorBuilder: (_, _) => const SizedBox(height: 2),
            itemBuilder: (context, index) {
              final file = directory.files[index];
              final row = _buildFileRow(file, offlineReady);
              // 同网格：路径作 key，翻页重播、续页不重播。
              return KeyedSubtree(
                key: ValueKey(file.path),
                child: _revealItem(index, row, 14),
              );
            },
          ),
        ),
        SliverToBoxAdapter(child: footerSlot),
      ],
    );
  }

  /// 底部「加载更多」与「分页条」共用一个槽位：显隐、互换时
  /// 用 AnimatedSize 平滑收放，列表底部不再突然多出一行 / 少掉一行。
  Widget _buildFooter(
    BuildContext context,
    DirectoryState directory,
    bool showPager,
    int? totalPages,
  ) {
    final bottom = 96 + _fabDockLift(context);
    if (directory.isLoadingMore) {
      return Padding(
        padding: EdgeInsets.fromLTRB(16, 6, 16, bottom),
        child: _LoadingMoreFooter(
          loaded: directory.files.length,
          total: directory.total,
        ),
      );
    }
    if (showPager) {
      return Padding(
        padding: EdgeInsets.fromLTRB(16, 6, 16, bottom),
        child: _PaginationBar(
          page: directory.page,
          totalPages: totalPages,
          total: directory.total,
          busy: directory.isRefreshing || directory.isLoadingMore,
          onPrev: directory.page > 1
              ? () => _changePage(directory.page - 1)
              : null,
          onNext: directory.hasMore
              ? () => _changePage(directory.page + 1)
              : null,
        ),
      );
    }
    if (directory.hasMore && !directory.isRefreshing && !_isPreview) {
      return Padding(
        padding: EdgeInsets.fromLTRB(16, 6, 16, bottom),
        child: Center(
          child: FilledButton(
            onPressed: () => ref
                .read(directoryProvider(directory.path).notifier)
                .loadMore(manual: true),
            child: Text(directory.moreFailed ? '续页失败，重试' : '加载更多'),
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }

  /// 内容区在「加载 / 加密 / 未授权 / 错误 / 空 / 列表」之间切换时淡入淡出，
  /// 不再硬切。用阶段字符串作 key：只有阶段变了才过渡，同阶段（滚动、翻页、
  /// 列表原地更新）沿用同一棵子树，滚动位置与控制器都不受影响。
  String _bodyPhaseKey(DirectoryState directory) {
    // 已有内容时的刷新 / 加载更多不切回 loading，避免列表先闪一下转圈再回来。
    if (directory.isLoading && directory.files.isEmpty) {
      return 'loading';
    }
    if (directory.needsPassword) {
      return 'locked';
    }
    if (directory.unauthorized) {
      return 'auth';
    }
    if (directory.error != null) {
      return 'error';
    }
    if (directory.isEmpty && !directory.hasMore) {
      return 'empty';
    }
    return 'list';
  }

  Widget _buildAnimatedBody(BuildContext context, DirectoryState directory) {
    // 幽灵页只是静态最终帧，跳过一切过渡外壳，压低快照首帧构建成本。
    if (_isPreview) {
      return _buildBody(context, directory);
    }
    final viewMode = ref.read(preferencesProvider).viewMode;
    // 视图模式（列表↔网格）切换时用一次快速淡入代替整块硬重排；
    // key 只跟视图走，滚动 / 翻页 / 选中不会重播。
    return TweenAnimationBuilder<double>(
      key: ValueKey('files-view-${viewMode.name}'),
      tween: _viewFadeTween,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Opacity(opacity: t, child: child),
      child: AnimatedSwitcher(
        duration: _outgoingPath != null
            ? Duration.zero
            : context.motionDuration(const Duration(milliseconds: 200)),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        child: KeyedSubtree(
          key: ValueKey('files-body-${_bodyPhaseKey(directory)}'),
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (notification) {
              if (notification.depth == 0 &&
                  ref.read(currentPathProvider) == directory.path) {
                _queueLoadMore(notification.metrics);
              }
              return false;
            },
            child: _buildBody(context, directory),
          ),
        ),
      ),
    );
  }

  /// 缩略图地址：拼上站点根，私有站点才取得到。
  String? thumbUrl(String thumb) => ref.read(thumbnailUrlProvider)(thumb);

  /// 取缩略图要带的鉴权头；第三方签名直链返回 null。
  Map<String, String>? thumbHeaders(String thumb) =>
      ref.read(thumbnailHeadersProvider)(thumb);

  /// 磁盘缓存 key：站点根 + 文件路径，丢掉签名/时序参数。
  ///
  /// 签名直链每次刷新 URL 都不同，用整条 URL 当 key 会永远 miss、每次都重下；
  /// 不同站点同路径的同名图也要区分，所以把 scheme://authority 一起算进去。
  String? thumbCacheKey(FsFile file) {
    final url = thumbUrl(file.thumb);
    if (url == null) {
      return null;
    }
    final uri = Uri.tryParse(url);
    if (uri == null) {
      return '$url#${file.path}';
    }
    return '${uri.scheme}://${uri.authority}${file.path}';
  }

  Widget _buildGridTile(FsFile file, Set<String> offlineReady) {
    final tile = _GridTile(
      file: file,
      offlineReady: offlineReady.contains(file.path),
      thumbnailUrl: thumbUrl(file.thumb),
      thumbnailHeaders: thumbHeaders(file.thumb),
      cacheKey: thumbCacheKey(file),
      selected: _selected.containsKey(file.path),
      selectionMode: _selecting,
      onTap: () => _selecting
          ? _toggleSelection(file)
          : file.isDir
          ? _openDirectory(file.path)
          : _openFile(file),
      onLongPress: () => _toggleSelection(file),
      onMore: () => _showFileMenu(file),
    );
    // 预览（返回转场的幽灵页）是静态最终帧，不需要逐行的折叠控制器：
    // 省掉一屏 AnimationController/CurvedAnimation 的构建开销（首帧成本）。
    if (_isPreview) {
      return tile;
    }
    return _RemovalBox(removing: _removing.contains(file.path), child: tile);
  }

  Widget _buildFileRow(FsFile file, Set<String> offlineReady) {
    final row = _FileRow(
      file: file,
      offlineReady: offlineReady.contains(file.path),
      thumbnailUrl: thumbUrl(file.thumb),
      thumbnailHeaders: thumbHeaders(file.thumb),
      cacheKey: thumbCacheKey(file),
      selected: _selected.containsKey(file.path),
      selectionMode: _selecting,
      onTap: () => _selecting
          ? _toggleSelection(file)
          : file.isDir
          ? _openDirectory(file.path)
          : _openFile(file),
      onLongPress: () => _toggleSelection(file),
      onMore: () => _showFileMenu(file),
    );
    // 同网格：预览静态帧跳过逐行折叠控制器。
    if (_isPreview) {
      return row;
    }
    return _RemovalBox(removing: _removing.contains(file.path), child: row);
  }
}

/// 常见压缩包扩展名，决定菜单里要不要出现「解压」。
const _archiveExtensions = {
  'zip',
  '7z',
  'rar',
  'tar',
  'gz',
  'bz2',
  'xz',
  'zst',
  'tgz',
  'tbz',
  'txz',
  'iso',
  'lzh',
  'arj',
  'cab',
};

bool _isArchive(FsFile file) =>
    !file.isDir && _archiveExtensions.contains(file.extension);

/// 当前文件的菜单会显示几行，用于算底部面板高度。
int _menuRowCount(FsFile file) {
  var rows = 3; // 下载 / 移动 / 复制
  if (file.isDir) {
    rows++; // 加入书签
  }
  if (_isArchive(file)) {
    rows += 2; // 解压 + 浏览内容
  }
  if (!file.isDir) {
    rows++; // 离线可用
  }
  rows += 4; // 分享 / 重命名 / 选择 / 删除
  return rows;
}

String _basename(String path) {
  final trimmed = path.endsWith('/') && path.length > 1
      ? path.substring(0, path.length - 1)
      : path;
  final index = trimmed.lastIndexOf('/');
  return index <= 0 ? trimmed : trimmed.substring(index + 1);
}

/// 去掉末尾多余的 `/`（根目录 `/` 保留），书签里存的路径统一成这个形态。
String _normalizePath(String path) {
  if (path.length > 1 && path.endsWith('/')) {
    return path.substring(0, path.length - 1);
  }
  return path;
}

String _joinPath(String directory, String name) {
  if (directory.isEmpty || directory == '/') {
    return '/$name';
  }
  return '${directory.endsWith('/') ? directory.substring(0, directory.length - 1) : directory}/$name';
}

// -----------------------------------------------------------------------------
// 头部
// -----------------------------------------------------------------------------

class _Header extends StatelessWidget {
  const _Header({
    required this.title,
    required this.actions,
    this.leading,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final Widget? leading;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 8, 16, 10),
      child: Row(
        children: [
          if (leading != null) ...[leading!, const SizedBox(width: 10)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.pageTitle
                      .of(context)
                      .copyWith(color: colorScheme.onSurface),
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.caption1
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

/// 静态圆形图标底板：预览页直接使用，避免挂 PressRegion 与按压弹簧。
class _StaticCircleIcon extends StatelessWidget {
  const _StaticCircleIcon({
    required this.glyph,
    this.size = 38,
    this.iconSize = 18,
  });

  final Glyph glyph;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: ShapeDecoration(
        color: SurfaceLevel.block.colorOf(colorScheme),
        shape: AppShape.circle,
      ),
      child: GlyphIcon(
        glyph,
        size: iconSize,
        color: colorScheme.onSurfaceVariant,
      ),
    );
  }
}

/// 圆形玻璃按钮：图标与底色都随按压回弹。
class _CircleButton extends StatelessWidget {
  const _CircleButton({required this.glyph, required this.onPressed});

  final Glyph glyph;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return PressRegion(
      onTap: onPressed,
      child: _StaticCircleIcon(glyph: glyph),
    );
  }
}

/// 文件页右上角的「更多」：排序（字段 + 方向）、视图、隐藏文件、分享与离线下载。
///
/// 排序 / 视图 / 隐藏文件直接读写偏好，不再由父页面传回调 ——
/// 菜单要保持打开（`keepsOpen`），父页面的回调闭包拿的是打开时的旧值，
/// 改完不会刷新，勾选看着要「点两次」。
class _MoreButton extends StatelessWidget {
  const _MoreButton({
    this.onCreateFolder,
    this.onOfflineDownload,
    required this.onOpenShares,
  });

  final VoidCallback? onCreateFolder;

  /// 站点启用离线下载工具后才有值。
  final VoidCallback? onOfflineDownload;

  /// 打开分享管理页。
  final VoidCallback onOpenShares;

  @override
  Widget build(BuildContext context) {
    return PopupAnchor(
      targetBuilder: (open) =>
          _CircleButton(glyph: AppGlyphs.more, onPressed: open),
      popupBuilder: _buildPopup,
    );
  }

  /// 菜单只在打开那一刻建一次，之后是一棵独立的路由树。
  ///
  /// 所以菜单里的选项必须**以状态为准**（`checked: …`），点完由偏好变化驱动
  /// 重建。反过来，如果让菜单自己记一份翻转、外层又改一遍状态，两者会各算
  /// 一次，出现「点一次不打勾、点第二次才对」。
  /// 这里每点一次都重建整棵菜单，勾选永远反映真实排序。
  Widget _buildPopup(BuildContext context) {
    return _SortMenu(
      onOpenShares: onOpenShares,
      onOfflineDownload: onOfflineDownload,
      onCreateFolder: onCreateFolder,
    );
  }
}

// -----------------------------------------------------------------------------
// 列表项
// -----------------------------------------------------------------------------

/// 「更多」里的菜单正文：排序（字段 + 方向）、视图、隐藏文件、分享与离线下载。
///
/// 订阅偏好：字段 / 方向 / 视图 / 隐藏文件改了，菜单里的勾立刻跟上。
class _SortMenu extends ConsumerWidget {
  const _SortMenu({
    required this.onOpenShares,
    this.onOfflineDownload,
    this.onCreateFolder,
  });

  final VoidCallback onOpenShares;
  final VoidCallback? onOfflineDownload;
  final VoidCallback? onCreateFolder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 订阅偏好：勾选态直接由真实状态决定，菜单重建一次等于刷新一次。
    // 设计系统那边已按 `label` 记本地翻转（见 prism_ui README-PATCH 补丁 3），
    // 重建换对象也不会丢勾。
    final live = ref.watch(preferencesProvider);
    void set(void Function(PreferencesNotifier notifier) change) =>
        change(ref.read(preferencesProvider.notifier));

    return PopupMenu(
      items: [
        PopupMenuItem(
          label: AppStrings.sortBy,
          glyph: AppGlyphs.sortArrows,
          keepsOpen: true,
          subItems: [
            for (final (field, label) in const [
              (FileSortField.name, AppStrings.sortName),
              (FileSortField.size, AppStrings.sortSize),
              (FileSortField.modified, AppStrings.sortModified),
              (FileSortField.type, AppStrings.sortType),
            ])
              PopupMenuItem(
                label: label,
                // 单选：只有当前字段带勾，其余一律不勾
                checked: live.sortField == field,
                keepsOpen: true,
                onPressed: () => set((n) => n.setSortField(field)),
              ),
            PopupMenuItem(
              label: live.sortAscending ? AppStrings.sortAscending : '降序',
              glyph: AppGlyphs.sort,
              keepsOpen: true,
              onPressed: () =>
                  set((n) => n.setSortAscending(!live.sortAscending)),
            ),
          ],
        ),
        PopupMenuItem(
          label: live.viewMode == FileViewMode.list ? '切换到网格' : '切换到列表',
          glyph: live.viewMode == FileViewMode.list
              ? AppGlyphs.grid
              : AppGlyphs.listView,
          onPressed: () => set(
            (n) => n.setViewMode(
              live.viewMode == FileViewMode.list
                  ? FileViewMode.grid
                  : FileViewMode.list,
            ),
          ),
        ),
        PopupMenuItem(
          label: AppStrings.showHidden,
          glyph: AppGlyphs.eye,
          checked: live.showHiddenFiles,
          onPressed: () =>
              set((n) => n.setShowHiddenFiles(!live.showHiddenFiles)),
        ),
        PopupMenuItem(
          label: '分享管理',
          glyph: AppGlyphs.externalLink,
          section: const PopupMenuSection(),
          onPressed: onOpenShares,
        ),
        if (onOfflineDownload != null)
          PopupMenuItem(
            label: AppStrings.offlineDownload,
            glyph: AppGlyphs.download,
            section: const PopupMenuSection(),
            onPressed: onOfflineDownload,
          ),
        if (onCreateFolder != null)
          PopupMenuItem(
            label: AppStrings.newFolder,
            glyph: AppGlyphs.folderPlus,
            section: const PopupMenuSection(),
            onPressed: onCreateFolder,
          ),
      ],
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({
    required this.file,
    required this.onTap,
    required this.onLongPress,
    required this.onMore,
    required this.selected,
    required this.selectionMode,
    this.offlineReady = false,
    this.thumbnailUrl,
    this.thumbnailHeaders,
    this.cacheKey,
  });

  final FsFile file;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onMore;
  final bool selected;
  final bool selectionMode;
  final bool offlineReady;

  /// 已拼好站点根、可带鉴权头直接下载的缩略图地址。
  final String? thumbnailUrl;
  final Map<String, String>? thumbnailHeaders;
  final String? cacheKey;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    // 和网格一致：选中时既染色又轻微缩一下，两种视图的反馈统一。
    return AnimatedScale(
      scale: selected ? 0.98 : 1,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        decoration: ShapeDecoration(
          color: selected
              ? colorScheme.primary.withValues(alpha: 0.14)
              : Colors.transparent,
          shape: AppShape.md,
        ),
        // PressRegion 只管点按，长按由外层手势识别接管
        child: GestureDetector(
          onLongPress: onLongPress,
          child: PressRegion(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  _Reveal(
                    reveal: selectionMode,
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Checkbox(
                        value: selected,
                        onChanged: (_) => onTap(),
                        isCircle: true,
                      ),
                    ),
                  ),
                  FileTypeIcon(
                    type: file.type,
                    isDir: file.isDir,
                    extension: file.extension,
                    thumbnailUrl: thumbnailUrl,
                    thumbnailHeaders: thumbnailHeaders,
                    cacheKey: cacheKey,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          file.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.listTitleStyle,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _subtitleOf(file),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.listCaptionStyle,
                        ),
                      ],
                    ),
                  ),
                  if (offlineReady) ...[
                    const SizedBox(width: 6),
                    const _OfflineBadge(),
                  ],
                  _Reveal(
                    reveal: !selectionMode,
                    alignment: Alignment.centerRight,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!file.isDir)
                          _IconAction(
                            glyph: AppGlyphs.download,
                            onPressed: onMore,
                          ),
                        _IconAction(glyph: AppGlyphs.more, onPressed: onMore),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _subtitleOf(FsFile file) {
    final type = fileTypeLabel(file.type, file.isDir);
    if (file.isDir) {
      return type;
    }
    final time = formatRelativeTime(file.modified);
    return time.isEmpty
        ? '${formatBytes(file.size)} · $type'
        : '${formatBytes(file.size)} · $time';
  }
}

class _OfflineBadge extends StatelessWidget {
  const _OfflineBadge();

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: ShapeDecoration(
        color: colorScheme.primary.withValues(alpha: 0.12),
        shape: AppShape.full,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GlyphIcon(AppGlyphs.download, size: 10, color: colorScheme.primary),
          const SizedBox(width: 3),
          Text(
            '离线',
            style: AppTextStyle.caption2
                .of(context)
                .copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w600,
                  fontSize: 10,
                ),
          ),
        ],
      ),
    );
  }
}

class _IconAction extends StatelessWidget {
  const _IconAction({
    required this.glyph,
    required this.onPressed,
    this.label,
    this.danger = false,
  });

  final Glyph glyph;
  final VoidCallback onPressed;

  /// 无障碍标签，同时给测试用。
  final String? label;

  /// 危险操作（删除）用错误色，避免和普通动作混在一起。
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Semantics(
      button: true,
      label: label,
      child: PressRegion(
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: GlyphIcon(
            glyph,
            size: 18,
            color: danger ? colorScheme.error : colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

class _GridTile extends StatelessWidget {
  const _GridTile({
    required this.file,
    required this.onTap,
    required this.onLongPress,
    required this.onMore,
    required this.selected,
    required this.selectionMode,
    this.offlineReady = false,
    this.thumbnailUrl,
    this.thumbnailHeaders,
    this.cacheKey,
  });

  final FsFile file;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onMore;
  final bool selected;
  final bool selectionMode;
  final bool offlineReady;
  final String? thumbnailUrl;
  final Map<String, String>? thumbnailHeaders;
  final String? cacheKey;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return AnimatedScale(
      scale: selected ? 0.96 : 1,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      child: GestureDetector(
        onLongPress: onLongPress,
        child: PressRegion(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.all(10),
            decoration: ShapeDecoration(
              color: selected
                  ? colorScheme.primary.withValues(alpha: 0.14)
                  : SurfaceLevel.card.colorOf(colorScheme),
              shape: AppShape.lg,
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Center(
                        child: FileTypeIcon(
                          type: file.type,
                          isDir: file.isDir,
                          size: 52,
                          extension: file.extension,
                          thumbnailUrl: thumbnailUrl,
                          thumbnailHeaders: thumbnailHeaders,
                          cacheKey: cacheKey,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      file.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(color: colorScheme.onSurface),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      file.isDir
                          ? '文件夹'
                          : offlineReady
                          ? formatBytes(file.size) + ' · 离线'
                          : formatBytes(file.size),
                      maxLines: 1,
                      textAlign: TextAlign.center,
                      style: AppTextStyle.caption2
                          .of(context)
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
                Positioned(
                  top: 0,
                  right: 0,
                  child: selectionMode
                      ? Checkbox(
                          value: selected,
                          onChanged: (_) => onTap(),
                          isCircle: true,
                        )
                      : _IconAction(glyph: AppGlyphs.more, onPressed: onMore),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 浮动按钮 / 多选条 / 空状态
// -----------------------------------------------------------------------------

/// 加密目录：提示输入密码，而不是报错。
class _LockedDirectory extends StatelessWidget {
  const _LockedDirectory({required this.path, required this.onUnlock});

  final String path;
  final VoidCallback onUnlock;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: ShapeDecoration(
                color: colorScheme.primary.withValues(alpha: 0.1),
                shape: AppShape.all(26),
              ),
              child: GlyphIcon(
                AppGlyphs.lock,
                size: 36,
                color: colorScheme.primary,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              '该目录已加密',
              style: AppTextStyle.title3
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
            ),
            const SizedBox(height: 6),
            Text(
              '输入目录密码后即可浏览',
              textAlign: TextAlign.center,
              style: context.listSubtitleStyle,
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: 160,
              child: FilledButton(
                onPressed: onUnlock,
                child: const Text('输入密码'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 目录横幅 + 说明。
///
/// OpenList 的 `FsListResp` 带 `header`（目录横幅，站点管理员配置）
/// 与 `readme`（目录说明文件内容）。网页端两者都会显示，
/// 之前这里解析完就丢了，目录上配的提示用户完全看不到。
class _DirectoryBanner extends StatelessWidget {
  const _DirectoryBanner({
    required this.header,
    required this.readme,
    required this.hasContent,
  });

  final String header;
  final String readme;

  /// 目录里有文件时，readme 折叠成两行；空目录则完整展开。
  final bool hasContent;

  bool get _isEmpty => header.trim().isEmpty && readme.trim().isEmpty;

  /// 给父级用：0 表示完全不占高度。
  double preferredHeight(BuildContext context) {
    if (_isEmpty) {
      return 0;
    }
    final scale = MediaQuery.textScalerOf(context).scale(1);
    var height = 24.0;
    if (header.trim().isNotEmpty) {
      height += 22 * scale;
    }
    if (readme.trim().isNotEmpty) {
      height += (hasContent ? 2 : 8) * 20 * scale + 10;
    }
    return height;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    if (_isEmpty) {
      return const SizedBox.shrink();
    }
    final headerText = header.trim();
    final readmeText = readme.trim();
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: colorScheme.primary.withValues(alpha: 0.07),
        shape: AppShape.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (headerText.isNotEmpty)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GlyphIcon(AppGlyphs.text, size: 15, color: colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: SelectableText(
                    headerText,
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: colorScheme.primary),
                  ),
                ),
              ],
            ),
          if (headerText.isNotEmpty && readmeText.isNotEmpty)
            const SizedBox(height: 8),
          if (readmeText.isNotEmpty)
            SelectableText(
              readmeText,
              maxLines: hasContent ? 3 : null,
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: colorScheme.onSurfaceVariant, height: 1.5),
            ),
        ],
      ),
    );
  }
}

class _UploadFab extends StatefulWidget {
  const _UploadFab({
    required this.onUpload,
    required this.onCreateFolder,
    this.onOfflineDownload,
  });

  final VoidCallback onUpload;
  final VoidCallback onCreateFolder;

  /// 站点配置了离线下载工具时才有值，为 null 时不展开该动作。
  final VoidCallback? onOfflineDownload;

  @override
  State<_UploadFab> createState() => _UploadFabState();
}

class _UploadFabState extends State<_UploadFab>
    with SingleTickerProviderStateMixin {
  var _expanded = false;
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _toggle() {
    setState(() => _expanded = !_expanded);
    if (_expanded) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        // 展开的两个动作，逐个滑入
        AnimatedSlide(
          offset: _expanded ? Offset.zero : const Offset(0, 0.3),
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          child: AnimatedOpacity(
            opacity: _expanded ? 1 : 0,
            duration: const Duration(milliseconds: 240),
            child: IgnorePointer(
              ignoring: !_expanded,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  _MiniAction(
                    glyph: AppGlyphs.folderPlus,
                    label: AppStrings.newFolder,
                    onPressed: () {
                      _toggle();
                      widget.onCreateFolder();
                    },
                  ),
                  const SizedBox(height: 10),
                  _MiniAction(
                    glyph: AppGlyphs.upload,
                    label: AppStrings.upload,
                    onPressed: () {
                      _toggle();
                      widget.onUpload();
                    },
                  ),
                  if (widget.onOfflineDownload != null) ...[
                    const SizedBox(height: 10),
                    _MiniAction(
                      glyph: AppGlyphs.download,
                      label: '离线下载',
                      onPressed: () {
                        _toggle();
                        widget.onOfflineDownload!();
                      },
                    ),
                  ],
                  const SizedBox(height: 14),
                ],
              ),
            ),
          ),
        ),
        PressRegion(
          onTap: _toggle,
          child: _UploadFabVisual(
            turns: Tween(begin: 0.0, end: 0.125).animate(
              CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic),
            ),
          ),
        ),
      ],
    );
  }
}

/// 浮动上传按钮的纯视觉外壳：预览页直接渲染静态版本，跳过控制器与展开菜单树。
class _UploadFabVisual extends StatelessWidget {
  const _UploadFabVisual({this.turns});

  final Animation<double>? turns;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final icon = GlyphIcon(
      AppGlyphs.upload,
      size: 24,
      color: colorScheme.onPrimary,
    );
    return Container(
      width: 54,
      height: 54,
      alignment: Alignment.center,
      decoration: ShapeDecoration(
        shape: AppShape.all(19),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          // 只用品牌蓝自身的两个明度档做渐变。
          // 不要混入 tertiary：ColorScheme.fromSeed 会把 tertiary
          // 转到色轮对侧（本项目里是 #8C3D9B，色相 326° 洋红紫），
          // 与 primary 混合后得到 #745EBE 的紫罗兰，在浅蓝界面里
          // 就是一块突兀的紫色。
          colors: [
            Color.lerp(colorScheme.primary, Colors.white, 0.16)!,
            colorScheme.primary,
          ],
        ),
        shadows: [
          BoxShadow(
            color: colorScheme.primary.withValues(alpha: 0.34),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: turns == null
          ? icon
          : RotationTransition(turns: turns!, child: icon),
    );
  }
}

class _MiniAction extends StatelessWidget {
  const _MiniAction({
    required this.glyph,
    required this.label,
    required this.onPressed,
  });

  final Glyph glyph;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: onPressed,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: ShapeDecoration(
          color: SurfaceLevel.floatingOf(colorScheme).colorOf(colorScheme),
          shape: AppShape.full,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            GlyphIcon(glyph, size: 16, color: colorScheme.primary),
            const SizedBox(width: 8),
            Text(
              label,
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
            ),
          ],
        ),
      ),
    );
  }
}

class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.count,
    required this.onDownload,
    required this.onMove,
    required this.onCopy,
    required this.onRename,
    required this.onDelete,
    required this.onCancel,
  });

  final int count;
  final VoidCallback onDownload;
  final VoidCallback onMove;
  final VoidCallback onCopy;
  final VoidCallback onRename;
  final VoidCallback onDelete;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: ShapeDecoration(
        color: SurfaceLevel.floatingOf(colorScheme).colorOf(colorScheme),
        shape: AppShape.full,
        shadows: [
          BoxShadow(
            color: const Color(0x22000000),
            blurRadius: 20,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              AppStrings.selectedCount.replaceAll('{count}', '$count'),
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
            ),
          ),
          const Spacer(),
          // 选中之后能做的事都摆出来，不用再回长按菜单里找
          _IconAction(
            glyph: AppGlyphs.download,
            label: '下载',
            onPressed: onDownload,
          ),
          _IconAction(glyph: AppGlyphs.moveTo, label: '移动', onPressed: onMove),
          _IconAction(
            glyph: AppGlyphs.copyFile,
            label: '复制',
            onPressed: onCopy,
          ),
          _IconAction(glyph: AppGlyphs.edit, label: '重命名', onPressed: onRename),
          _IconAction(
            glyph: AppGlyphs.trash,
            label: '删除',
            danger: true,
            onPressed: onDelete,
          ),
          _IconAction(
            glyph: AppGlyphs.close,
            label: '取消选择',
            onPressed: onCancel,
          ),
        ],
      ),
    );
  }
}

/// 多选态进入 / 退出时，让行首复选框、行尾操作区平滑挤开与收拢。
///
/// 用 `Align(widthFactor / heightFactor)` 收拢占位并同步淡入淡出，避免整行内容瞬间跳变；
/// 只在 `reveal` 翻转时动画，常态静止，不额外消耗。
class _Reveal extends StatelessWidget {
  const _Reveal({
    required this.reveal,
    required this.child,
    this.alignment = Alignment.centerLeft,
  });

  final bool reveal;
  final Widget child;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: reveal ? 1.0 : 0.0, end: reveal ? 1.0 : 0.0),
      duration: context.motionDuration(const Duration(milliseconds: 180)),
      curve: Curves.easeOutCubic,
      child: child,
      builder: (context, t, child) => ClipRect(
        child: Align(
          alignment: alignment,
          widthFactor: t,
          heightFactor: t,
          child: Opacity(opacity: t, child: child),
        ),
      ),
    );
  }
}

/// 行被「收走」时的折叠淡出。
///
/// 删除 / 移动成功后先让行收起来，再从列表数据里摘掉；
/// 直接摘数据的话行会瞬间消失，看着像没删掉或者界面闪了一下。
class _RemovalBox extends StatefulWidget {
  const _RemovalBox({required this.removing, required this.child});

  final bool removing;
  final Widget child;

  @override
  State<_RemovalBox> createState() => _RemovalBoxState();
}

class _RemovalBoxState extends State<_RemovalBox>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: _FilesPageState._removalDuration,
  );
  late final _curve = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeInOutCubic,
  );

  @override
  void initState() {
    super.initState();
    if (widget.removing) {
      _controller.value = 1;
    }
  }

  @override
  void didUpdateWidget(covariant _RemovalBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.removing == oldWidget.removing) {
      return;
    }
    if (widget.removing) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 收起时高度和透明度一起走，行「被抽走」而不是「突然不见」
    final animation = ReverseAnimation(_curve);
    return SizeTransition(
      sizeFactor: animation,
      axisAlignment: -1,
      child: FadeTransition(opacity: animation, child: widget.child),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.write,
    required this.onCreateFolder,
    required this.onUpload,
  });

  final bool write;
  final VoidCallback onCreateFolder;
  final VoidCallback onUpload;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 88,
            height: 88,
            decoration: ShapeDecoration(
              color: context.colorScheme.primary.withValues(alpha: 0.1),
              shape: AppShape.all(26),
            ),
            child: GlyphIcon(
              AppGlyphs.folder,
              size: 40,
              color: context.colorScheme.primary,
            ),
          ),
          const SizedBox(height: 18),
          Text(
            AppStrings.emptyFolder,
            style: AppTextStyle.title3
                .of(context)
                .copyWith(color: context.colorScheme.onSurface),
          ),
          const SizedBox(height: 6),
          Text(
            write ? AppStrings.emptyFolderHint : AppStrings.noPermission,
            textAlign: TextAlign.center,
            style: context.listSubtitleStyle,
          ),
          if (write) ...[
            const SizedBox(height: 20),
            SizedBox(
              width: 168,
              child: FilledButton(
                onPressed: onUpload,
                child: const Text(AppStrings.upload),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: 168,
              child: OutlinedButton(
                onPressed: onCreateFolder,
                child: const Text(AppStrings.newFolder),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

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
              size: 36,
              color: context.colorScheme.error,
            ),
            const SizedBox(height: 14),
            Text(
              message,
              textAlign: TextAlign.center,
              style: context.listSubtitleStyle,
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: 140,
              child: FilledButton(
                onPressed: onRetry,
                child: const Text(AppStrings.retry),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PromptField extends StatelessWidget {
  const _PromptField({
    required this.controller,
    required this.hint,
    this.obscure = false,
  });

  final TextEditingController controller;
  final String hint;

  /// 密码类输入：遮住内容，并关掉输入法的联想与自动纠正。
  final bool obscure;

  @override
  Widget build(BuildContext context) => AppTextField(
    controller: controller,
    hint: hint,
    autofocus: true,
    obscure: obscure,
  );
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.glyph,
    required this.label,
    required this.onPressed,
    this.danger = false,
  });

  final Glyph glyph;
  final String label;
  final VoidCallback onPressed;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final color = danger ? colorScheme.error : colorScheme.onSurface;
    return PressRegion(
      onTap: onPressed,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            GlyphIcon(glyph, size: 19, color: color),
            const SizedBox(width: 14),
            Text(
              label,
              style: AppTextStyle.body.of(context).copyWith(color: color),
            ),
          ],
        ),
      ),
    );
  }
}

/// 预测性返回拖动阶段的一维弹簧跟随器。
///
/// Android 系统 `onBackProgressed` 的回调频率和步进常与高刷屏不同步；
/// 用 65ms 临界阻尼弹簧按 VSync 持续追赶目标值，既能抹平离散抖动，
/// 又能保留瞬时速度在松手时交给收尾弹簧。
class _BackProgressFollower {
  _BackProgressFollower({
    required TickerProvider vsync,
    required SpringDescription spring,
    required Duration Function() frameInterval,
    required ValueChanged<double> onChanged,
  }) : _spring = spring,
       _frameInterval = frameInterval,
       _onChanged = onChanged {
    _ticker = vsync.createTicker(_tick);
  }

  final SpringDescription _spring;
  final Duration Function() _frameInterval;
  final ValueChanged<double> _onChanged;
  late final Ticker _ticker;

  double _value = 0;
  double _velocity = 0;
  SpringSimulation? _simulation;
  Duration _now = Duration.zero;
  Duration _start = Duration.zero;

  double get velocity => _velocity;

  void jumpTo(double value) {
    _ticker.stop();
    _simulation = null;
    _value = value;
    _velocity = 0;
  }

  void animateTo(double target) {
    if ((target - _value).abs() < 1e-4 && _velocity.abs() < 1e-3) {
      _ticker.stop();
      _simulation = null;
      _value = target;
      _velocity = 0;
      _onChanged(_value);
      return;
    }
    _simulation = SpringSimulation(
      _spring,
      _value,
      target,
      _velocity,
      tolerance: const Tolerance(distance: 5e-4, velocity: 1e-2),
      snapToEnd: true,
    );
    if (_ticker.isActive) {
      _start = _now;
    } else {
      _now = Duration.zero;
      _start = Duration.zero;
      _ticker.start();
    }
  }

  void stop() {
    _ticker.stop();
    _simulation = null;
    _velocity = 0;
  }

  void dispose() {
    _ticker.dispose();
  }

  void _tick(Duration elapsed) {
    if (elapsed == Duration.zero) {
      final step = _frameInterval();
      _start = -(step > Duration.zero
          ? step
          : const Duration(milliseconds: 16));
    }
    _now = elapsed;
    final simulation = _simulation;
    if (simulation == null) {
      _ticker.stop();
      return;
    }
    final time =
        (elapsed - _start).inMicroseconds / Duration.microsecondsPerSecond;
    _value = simulation.x(time);
    _velocity = simulation.dx(time);
    if (simulation.isDone(time)) {
      _velocity = 0;
      _simulation = null;
      _ticker.stop();
    }
    _onChanged(_value);
  }
}

/// 返回上一级的转场舞台。
///
/// 兼顾两种返回链路，且转场期间保证真实页面不重建：
/// - 预测性返回 / 边缘拖动：底层挂载静态拍快照的父目录预览，中层真实页面
///   在拖拽期开启 [SnapshotWidget] 作为卡片随手右移，松手后直接交棒弹簧；
/// - 返回键 / 头部返回键：底层真实页面已先退栈为上一级，顶层挂载幽灵卡片
///   拍成纹理右滑出场。
///
/// 位移、视差、遮罩与左缘投影全部在自定义 `RenderProxyBox` 的 paint 阶段完成，
/// 物理像素对齐且动画期间零 widget 重建、零 layout、零整页重绘。
class _BackTransitionStage extends StatelessWidget {
  const _BackTransitionStage({
    required this.animation,
    required this.outgoingPath,
    required this.outgoingScrollOffset,
    required this.dragParentPath,
    required this.dragParentScrollOffset,
    required this.child,
  });

  final Animation<double> animation;
  final String? outgoingPath;
  final double outgoingScrollOffset;
  final String? dragParentPath;
  final double dragParentScrollOffset;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final path = outgoingPath;
    final parent = dragParentPath;
    return IgnorePointer(
      ignoring: path != null || parent != null,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: parent == null
                ? const SizedBox.shrink()
                : RepaintBoundary(
                    child: _CoveredPage(
                      animation: animation,
                      active: true,
                      child: ExcludeSemantics(
                        child: _FrozenPreviewPage(
                          key: ValueKey(parent),
                          path: parent,
                          scrollOffset: dragParentScrollOffset,
                        ),
                      ),
                    ),
                  ),
          ),
          // 常驻真实页面，父节点链恒定：静止直通，拖拽时自动拍纹理随手右移，
          // 取消返回后零重建保留当前目录和滚动位置。
          Positioned.fill(
            child: RepaintBoundary(
              child: _CoveredPage(
                animation: animation,
                active: path != null,
                child: _DraggableLiveCard(
                  animation: animation,
                  dragging: parent != null,
                  child: child,
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: path == null
                ? const SizedBox.shrink()
                : RepaintBoundary(
                    child: ExcludeSemantics(
                      child: _OutgoingCard(
                        animation: animation,
                        path: path,
                        scrollOffset: outgoingScrollOffset,
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// 预测性返回 / 侧滑时的父目录底层预览：挂载即固化为 GPU 纹理，拖动期零重绘。
class _FrozenPreviewPage extends StatefulWidget {
  const _FrozenPreviewPage({
    super.key,
    required this.path,
    required this.scrollOffset,
  });

  final String path;
  final double scrollOffset;

  @override
  State<_FrozenPreviewPage> createState() => _FrozenPreviewPageState();
}

class _FrozenPreviewPageState extends State<_FrozenPreviewPage> {
  final _snapshot = SnapshotController(allowSnapshotting: true);

  @override
  void dispose() {
    _snapshot.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SnapshotWidget(
      controller: _snapshot,
      mode: SnapshotMode.permissive,
      autoresize: false,
      child: RepaintBoundary(
        child: ColoredBox(
          color: SurfaceLevel.page.colorOf(context.colorScheme),
          child: FilesPage(
            previewPath: widget.path,
            previewScrollOffset: widget.scrollOffset,
          ),
        ),
      ),
    );
  }
}

/// 常驻前景真实页面的卡片外壳：静止态直通，进入拖拽/预测性返回时开启纹理快照。
class _DraggableLiveCard extends StatefulWidget {
  const _DraggableLiveCard({
    required this.animation,
    required this.dragging,
    required this.child,
  });

  final Animation<double> animation;
  final bool dragging;
  final Widget child;

  @override
  State<_DraggableLiveCard> createState() => _DraggableLiveCardState();
}

class _DraggableLiveCardState extends State<_DraggableLiveCard> {
  late final _snapshot = SnapshotController(allowSnapshotting: widget.dragging);

  @override
  void didUpdateWidget(covariant _DraggableLiveCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.dragging != widget.dragging) {
      _snapshot.allowSnapshotting = widget.dragging;
    }
  }

  @override
  void dispose() {
    _snapshot.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _CardSlideLayer(
      animation: widget.animation,
      active: widget.dragging,
      radius: displayRadiusOf(context),
      shadow: context.colorScheme.brightness == Brightness.light,
      child: SnapshotWidget(
        controller: _snapshot,
        mode: SnapshotMode.permissive,
        autoresize: false,
        child: RepaintBoundary(
          child: ColoredBox(
            color: SurfaceLevel.page.colorOf(context.colorScheme),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

class _FolderBackDragRecognizer extends HorizontalDragGestureRecognizer {
  _FolderBackDragRecognizer() {
    dragStartBehavior = DragStartBehavior.down;
    onlyAcceptDragOnThreshold = true;
  }

  bool Function()? canStart;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      event.localPosition.dx <= 24 &&
      (canStart?.call() ?? false) &&
      super.isPointerAllowed(event);
}

/// 被卡片盖住的那一层：向左让出 30% 屏宽，并压一层 10% 黑。
///
/// 直接在单层 `RenderProxyBox` 里完成物理像素对齐平移和压暗绘制，
/// 静止态零额外图层，运动态省掉 `Stack` / `FadeTransition` 的 `OpacityLayer`。
class _CoveredPage extends SingleChildRenderObjectWidget {
  const _CoveredPage({
    required this.animation,
    required this.active,
    super.child,
  });

  final Animation<double> animation;

  /// 没有盖层时下层必须停在终点：`animation.value == 0` 在「静止」和
  /// 「刚起步」两种状态下一样，只能靠这个标志区分。
  final bool active;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderCoveredPage(
    animation: animation,
    active: active,
    devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
    textDirection: Directionality.of(context),
  );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderCoveredPage renderObject,
  ) {
    renderObject
      ..animation = animation
      ..active = active
      ..devicePixelRatio = MediaQuery.devicePixelRatioOf(context)
      ..textDirection = Directionality.of(context);
  }
}

class _RenderCoveredPage extends RenderProxyBox {
  _RenderCoveredPage({
    required Animation<double> animation,
    required bool active,
    required double devicePixelRatio,
    required TextDirection textDirection,
  }) : _animation = animation,
       _active = active,
       _devicePixelRatio = devicePixelRatio,
       _textDirection = textDirection;

  static const _parallax = 0.3;

  Animation<double> _animation;
  set animation(Animation<double> value) {
    if (identical(value, _animation)) {
      return;
    }
    if (attached && _active) {
      _animation.removeListener(markNeedsPaint);
      value.addListener(markNeedsPaint);
    }
    _animation = value;
    if (_active) {
      markNeedsPaint();
    }
  }

  bool _active;
  set active(bool value) {
    if (value == _active) {
      return;
    }
    if (attached) {
      if (value) {
        _animation.addListener(markNeedsPaint);
      } else {
        _animation.removeListener(markNeedsPaint);
      }
    }
    _active = value;
    markNeedsPaint();
  }

  double _devicePixelRatio;
  set devicePixelRatio(double value) {
    if (value == _devicePixelRatio) {
      return;
    }
    _devicePixelRatio = value;
    if (_active) {
      markNeedsPaint();
    }
  }

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) {
      return;
    }
    _textDirection = value;
    if (_active) {
      markNeedsPaint();
    }
  }

  double get _dx {
    if (!_active) {
      return 0;
    }
    final raw = -_parallax * (1 - _animation.value) * size.width;
    final snapped =
        (raw * _devicePixelRatio).roundToDouble() / _devicePixelRatio;
    return _textDirection == TextDirection.rtl ? -snapped : snapped;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    if (_active) {
      _animation.addListener(markNeedsPaint);
    }
  }

  @override
  void detach() {
    if (_active) {
      _animation.removeListener(markNeedsPaint);
    }
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) {
      return;
    }
    if (!_active) {
      context.paintChild(child, offset);
      return;
    }
    context.paintChild(child, offset + Offset(_dx, 0));
    final alpha = 0.1 * (1 - _animation.value).clamp(0.0, 1.0);
    if (alpha > 0) {
      context.canvas.drawRect(
        offset & size,
        Paint()..color = Color.from(alpha: alpha, red: 0, green: 0, blue: 0),
      );
    }
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (_active) {
      transform.multiply(Matrix4.translationValues(_dx, 0, 0));
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final child = this.child;
    if (child == null) {
      return false;
    }
    return result.addWithPaintTransform(
      transform: _active ? Matrix4.translationValues(_dx, 0, 0) : null,
      position: position,
      hitTest: (result, position) => child.hitTest(result, position: position),
    );
  }
}

/// 卡片右滑层：在 paint 阶段做物理像素对齐平移、屏幕圆角裁切和左缘渐变投影。
class _CardSlideLayer extends SingleChildRenderObjectWidget {
  const _CardSlideLayer({
    required this.animation,
    required this.active,
    required this.radius,
    required this.shadow,
    this.clipCorners = true,
    super.child,
  });

  final Animation<double> animation;
  final bool active;
  final BorderRadius radius;
  final bool shadow;
  final bool clipCorners;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCardSlideLayer(
        animation: animation,
        active: active,
        radius: radius,
        shadow: shadow,
        clipCorners: clipCorners,
        devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
        textDirection: Directionality.of(context),
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderCardSlideLayer renderObject,
  ) {
    renderObject
      ..animation = animation
      ..active = active
      ..radius = radius
      ..shadow = shadow
      ..clipCorners = clipCorners
      ..devicePixelRatio = MediaQuery.devicePixelRatioOf(context)
      ..textDirection = Directionality.of(context);
  }
}

class _RenderCardSlideLayer extends RenderProxyBox {
  _RenderCardSlideLayer({
    required Animation<double> animation,
    required bool active,
    required BorderRadius radius,
    required bool shadow,
    required bool clipCorners,
    required double devicePixelRatio,
    required TextDirection textDirection,
  }) : _animation = animation,
       _active = active,
       _radius = radius,
       _shadow = shadow,
       _clipCorners = clipCorners,
       _devicePixelRatio = devicePixelRatio,
       _textDirection = textDirection;

  final _clipLayer = LayerHandle<ClipRSuperellipseLayer>();

  Animation<double> _animation;
  set animation(Animation<double> value) {
    if (identical(value, _animation)) {
      return;
    }
    if (attached && _active) {
      _animation.removeListener(markNeedsPaint);
      value.addListener(markNeedsPaint);
    }
    _animation = value;
    if (_active) {
      markNeedsPaint();
    }
  }

  bool _active;
  set active(bool value) {
    if (value == _active) {
      return;
    }
    if (attached) {
      if (value) {
        _animation.addListener(markNeedsPaint);
      } else {
        _animation.removeListener(markNeedsPaint);
      }
    }
    _active = value;
    markNeedsPaint();
  }

  BorderRadius _radius;
  set radius(BorderRadius value) {
    if (value == _radius) {
      return;
    }
    _radius = value;
    if (_active) {
      markNeedsPaint();
    }
  }

  bool _shadow;
  set shadow(bool value) {
    if (value == _shadow) {
      return;
    }
    _shadow = value;
    if (_active) {
      markNeedsPaint();
    }
  }

  bool _clipCorners;
  set clipCorners(bool value) {
    if (value == _clipCorners) {
      return;
    }
    _clipCorners = value;
    if (_active) {
      markNeedsPaint();
    }
  }

  double _devicePixelRatio;
  set devicePixelRatio(double value) {
    if (value == _devicePixelRatio) {
      return;
    }
    _devicePixelRatio = value;
    if (_active) {
      markNeedsPaint();
    }
  }

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) {
      return;
    }
    _textDirection = value;
    if (_active) {
      markNeedsPaint();
    }
  }

  double get _dx {
    if (!_active) {
      return 0;
    }
    final raw = _animation.value * size.width;
    final snapped =
        (raw * _devicePixelRatio).roundToDouble() / _devicePixelRatio;
    return _textDirection == TextDirection.rtl ? -snapped : snapped;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    if (_active) {
      _animation.addListener(markNeedsPaint);
    }
  }

  @override
  void detach() {
    if (_active) {
      _animation.removeListener(markNeedsPaint);
    }
    super.detach();
  }

  @override
  void dispose() {
    _clipLayer.layer = null;
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) {
      return;
    }
    if (!_active) {
      _clipLayer.layer = null;
      context.paintChild(child, offset);
      return;
    }
    final dx = _dx;
    final card = (Offset.zero & size).shift(Offset(dx, 0));
    if (_shadow && dx.abs() > 0) {
      _paintShadow(context.canvas, card.shift(offset));
    }
    void paintCard(PaintingContext context, Offset offset) {
      context.paintChild(child, offset + Offset(dx, 0));
    }

    if (!_clipCorners || _radius == BorderRadius.zero) {
      _clipLayer.layer = null;
      paintCard(context, offset);
    } else {
      _clipLayer.layer = context.pushClipRSuperellipse(
        needsCompositing,
        offset,
        card,
        _radius.toRSuperellipse(card),
        paintCard,
        oldLayer: _clipLayer.layer,
      );
    }
  }

  void _paintShadow(Canvas canvas, Rect card) {
    final rtl = _textDirection == TextDirection.rtl;
    final edge = rtl ? card.right : card.left;
    final end = edge + (rtl ? _cardShadowWidth : -_cardShadowWidth);
    final top = card.top + (rtl ? _radius.topRight.y : _radius.topLeft.y);
    final bottom =
        card.bottom - (rtl ? _radius.bottomRight.y : _radius.bottomLeft.y);
    if (bottom <= top) {
      return;
    }
    canvas.drawRect(
      Rect.fromLTRB(math.min(edge, end), top, math.max(edge, end), bottom),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(edge, 0),
          Offset(end, 0),
          _cardShadowColors,
          _cardShadowStops,
        ),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (_active) {
      transform.multiply(Matrix4.translationValues(_dx, 0, 0));
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final child = this.child;
    if (child == null) {
      return false;
    }
    return result.addWithPaintTransform(
      transform: _active ? Matrix4.translationValues(_dx, 0, 0) : null,
      position: position,
      hitTest: (result, position) => child.hitTest(result, position: position),
    );
  }
}

/// 滑出去的卡片：整屏右移，圆角取屏幕圆角。
///
/// 圆角在快照之前裁好，滑动时只是把一张纹理像素对齐平移出去；
/// 左缘投影由 [_CardSlideLayer] 用预采样高斯线性渐变单次绘制，避免每帧模糊整屏。
class _OutgoingCard extends StatefulWidget {
  const _OutgoingCard({
    required this.animation,
    required this.path,
    required this.scrollOffset,
  });

  final Animation<double> animation;
  final String path;
  final double scrollOffset;

  @override
  State<_OutgoingCard> createState() => _OutgoingCardState();
}

class _OutgoingCardState extends State<_OutgoingCard> {
  /// 幽灵页只在转场期间存在，所以一挂载就允许拍快照。
  final _snapshot = SnapshotController(allowSnapshotting: true);

  @override
  void dispose() {
    _snapshot.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final radius = displayRadiusOf(context);
    // 深色主题下 4% 黑看不出来，白留一层合成开销
    final shadow = context.colorScheme.brightness == Brightness.light;
    return _CardSlideLayer(
      animation: widget.animation,
      active: true,
      radius: radius,
      shadow: shadow,
      // 圆角已在快照前裁好，外层不再重复 push ClipRSuperellipseLayer。
      clipCorners: false,
      child: SnapshotWidget(
        controller: _snapshot,
        // 遇到平台视图等无法快照的内容时退回正常绘制，不抛异常
        mode: SnapshotMode.permissive,
        // 卡片尺寸在转场里固定，关闭自动重拍，避免首帧之后的二次栅格化。
        autoresize: false,
        child: RepaintBoundary(
          child: ClipRSuperellipse(
            borderRadius: radius,
            child: ColoredBox(
              // 幽灵页必须自带不透明底色。FilesPage 自己是没有背景的
              // （靠主壳的 Surface 兜底），少了这一层，滑出去时就是半透明，
              // 底下那页连同它的悬浮头一起透上来，再叠上 0.9 alpha 的头部
              // 遮罩，看起来就是「控件跟着动、两层重影」。
              color: SurfaceLevel.page.colorOf(context.colorScheme),
              child: TickerMode(
                enabled: false,
                child: FilesPage(
                  previewPath: widget.path,
                  previewScrollOffset: widget.scrollOffset,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 卡片左缘投影的宽度：3σ，σ = 12。
const _cardShadowWidth = 36.0;

/// 4% 黑高斯在 0/σ/2σ/3σ 处的采样值，和 prism_ui 卡片路由一致。
final _cardShadowColors = <Color>[
  for (final share in const [0.5, 0.3085, 0.1587, 0.0668, 0.0228, 0.0])
    Color.from(alpha: 0.04 * share, red: 0, green: 0, blue: 0),
];
const _cardShadowStops = <double>[0.0, 1 / 6, 1 / 3, 1 / 2, 2 / 3, 1.0];

// -----------------------------------------------------------------------------
// 书签
// -----------------------------------------------------------------------------

/// 根目录顶部的一条「书签」快捷条：常去的文件夹横排摆开，点一下直达。
///
/// 刻意做成单行、紧凑的高度（44）：书签是辅助入口，不该抢走文件列表的
/// 视觉重心，也不该因为收藏多了就撑高。放不下的部分横向滚动，「管理」进面板。
class _BookmarksBanner extends ConsumerWidget {
  const _BookmarksBanner({required this.onJump, required this.onOpenAll});

  final ValueChanged<String> onJump;
  final VoidCallback onOpenAll;

  static const _barHeight = 44.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bookmarks = ref.watch(bookmarksProvider);
    if (bookmarks.isEmpty) {
      return const SizedBox.shrink();
    }
    final colorScheme = context.colorScheme;
    return Container(
      height: _barHeight,
      padding: const EdgeInsets.fromLTRB(12, 0, 6, 0),
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(colorScheme),
        shape: AppShape.lg,
      ),
      child: Row(
        children: [
          GlyphIcon(
            AppGlyphs.bookmarkFilled,
            size: 15,
            color: colorScheme.primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.zero,
              itemCount: bookmarks.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (context, index) {
                final entry = bookmarks[index];
                return Center(
                  child: _BookmarkChip(
                    entry: entry,
                    onTap: () => onJump(entry.path),
                  ),
                );
              },
            ),
          ),
          const SizedBox(width: 4),
          Center(child: _ManageButton(onTap: onOpenAll)),
        ],
      ),
    );
  }
}

/// 根目录书签条里的一颗小胶囊：文件夹名，点一下直达。
class _BookmarkChip extends StatelessWidget {
  const _BookmarkChip({required this.entry, required this.onTap});

  final BookmarkEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: onTap,
      child: Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 9),
        decoration: ShapeDecoration(
          color: colorScheme.primary.withValues(alpha: 0.09),
          shape: AppShape.full,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            GlyphIcon(AppGlyphs.folder, size: 13, color: colorScheme.primary),
            const SizedBox(width: 5),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 150),
              child: Text(
                entry.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(
                      fontSize: 11,
                      color: colorScheme.onSurface,
                      fontWeight: FontWeight.w500,
                    ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 书签条尾部的小号「管理」按钮，比常规 TextButton 矮一档，保持整条紧凑。
class _ManageButton extends StatelessWidget {
  const _ManageButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: onTap,
      child: Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: ShapeDecoration(
          color: colorScheme.onSurface.withValues(alpha: 0.05),
          shape: AppShape.full,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '管理',
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(
                    fontSize: 11,
                    color: colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w500,
                  ),
            ),
            const SizedBox(width: 2),
            GlyphIcon(
              AppGlyphs.chevronForward,
              size: 12,
              color: colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

/// 分页模式底部的翻页条：上一页 / 页码 / 下一页。
///
/// 与网页端的分页器一致；翻页时按钮置灰（[busy]），避免连点把请求打乱。
class _PaginationBar extends StatelessWidget {
  const _PaginationBar({
    required this.page,
    required this.totalPages,
    required this.total,
    required this.onPrev,
    required this.onNext,
    this.busy = false,
  });

  final int page;
  final int? totalPages;
  final int total;
  final VoidCallback? onPrev;
  final VoidCallback? onNext;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final caption = AppTextStyle.caption1.of(context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _button(context, AppGlyphs.chevronBack, busy ? null : onPrev),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 切页请求可能等几秒，先给个转圈；避免按钮置灰却毫无反馈。
              if (busy)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: ActivityIndicator(
                    size: 14,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              Text(
                totalPages == null ? '第 $page 页' : '第 $page / $totalPages 页',
                style: caption,
              ),
              if (total > 0)
                Text(
                  '共 $total 项',
                  style: caption.copyWith(color: colorScheme.onSurfaceVariant),
                ),
            ],
          ),
        ),
        _button(context, AppGlyphs.chevronForward, busy ? null : onNext),
      ],
    );
  }

  Widget _button(BuildContext context, Glyph glyph, VoidCallback? onTap) {
    final colorScheme = context.colorScheme;
    return Opacity(
      opacity: onTap == null ? 0.35 : 1,
      child: PressRegion(
        onTap: onTap,
        shape: AppShape.circle,
        child: Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: ShapeDecoration(
            color: SurfaceLevel.block.colorOf(colorScheme),
            shape: AppShape.circle,
          ),
          child: GlyphIcon(
            glyph,
            size: 20,
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// 目录分页的加载进度条：首屏已出、后台还在补页时显示在列表底部。
class _LoadingMoreFooter extends StatelessWidget {
  const _LoadingMoreFooter({required this.loaded, required this.total});

  final int loaded;
  final int total;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final label = total > 0 ? '加载中 $loaded / $total' : '加载中…';
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        ActivityIndicator(size: 14, color: colorScheme.onSurfaceVariant),
        const SizedBox(width: 8),
        Text(
          label,
          style: AppTextStyle.caption1
              .of(context)
              .copyWith(color: colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

/// 根目录顶部的「最近访问」快捷条：自动记录的目录 / 文件横排摆开，点一下直达。
///
/// 视觉上和书签条同一族（同高 44、同一套胶囊），但用 tertiary 强调色区分——
/// 「最近」是自动的、「书签」是手动的，配色一眼能分开。
class _RecentBanner extends ConsumerWidget {
  const _RecentBanner({
    required this.onJump,
    required this.onOpenFile,
    required this.onClear,
  });

  final ValueChanged<String> onJump;
  final ValueChanged<FsFile> onOpenFile;
  final VoidCallback onClear;

  static const _visible = 12;
  static const _barHeight = 44.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recent = ref.watch(recentProvider);
    if (recent.isEmpty) {
      return const SizedBox.shrink();
    }
    final colorScheme = context.colorScheme;
    final accent = colorScheme.tertiary;
    final items = recent.take(_visible).toList();
    return Container(
      height: _barHeight,
      padding: const EdgeInsets.fromLTRB(12, 0, 6, 0),
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(colorScheme),
        shape: AppShape.lg,
      ),
      child: Row(
        children: [
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: ShapeDecoration(
              color: accent.withValues(alpha: 0.12),
              shape: AppShape.full,
            ),
            child: GlyphIcon(AppGlyphs.history, size: 14, color: accent),
          ),
          const SizedBox(width: 8),
          Text(
            '最近',
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: accent,
                ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.zero,
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (context, index) {
                final entry = items[index];
                return Center(
                  child: _RecentChip(
                    entry: entry,
                    accent: accent,
                    onTap: () {
                      if (entry.isDir) {
                        onJump(entry.path);
                      } else {
                        onOpenFile(
                          FsFile(
                            name: entry.name,
                            path: entry.path,
                            size: entry.size,
                            isDir: false,
                            modified: null,
                            type: entry.type,
                            thumb: '',
                          ),
                        );
                      }
                    },
                  ),
                );
              },
            ),
          ),
          const SizedBox(width: 4),
          Center(
            child: PressRegion(
              onTap: onClear,
              child: Container(
                height: 28,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: ShapeDecoration(
                  color: colorScheme.onSurface.withValues(alpha: 0.05),
                  shape: AppShape.full,
                ),
                alignment: Alignment.center,
                child: Text(
                  '清除',
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(
                        fontSize: 11,
                        color: colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w500,
                      ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 最近访问条里的一颗胶囊：类型图标 + 名字。
class _RecentChip extends StatelessWidget {
  const _RecentChip({
    required this.entry,
    required this.accent,
    required this.onTap,
  });

  final RecentEntry entry;
  final Color accent;
  final VoidCallback onTap;

  Glyph get _glyph {
    if (entry.isDir) {
      return AppGlyphs.folder;
    }
    return switch (entry.type) {
      2 => AppGlyphs.video,
      3 => AppGlyphs.audio,
      5 => AppGlyphs.image,
      _ => AppGlyphs.file,
    };
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: onTap,
      child: Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 9),
        decoration: ShapeDecoration(
          color: accent.withValues(alpha: 0.10),
          shape: AppShape.full,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            GlyphIcon(_glyph, size: 13, color: accent),
            const SizedBox(width: 5),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: Text(
                entry.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(
                      fontSize: 11,
                      color: colorScheme.onSurface,
                      fontWeight: FontWeight.w500,
                    ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 「书签」面板：列出收藏的文件夹，点行即跳，行尾可移出。
class _BookmarksSheet extends ConsumerWidget {
  const _BookmarksSheet({
    required this.currentPath,
    required this.currentName,
    required this.onJump,
  });

  final String currentPath;
  final String currentName;
  final ValueChanged<String> onJump;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bookmarks = ref.watch(bookmarksProvider);
    final colorScheme = context.colorScheme;
    final notifier = ref.read(bookmarksProvider.notifier);
    final bookmarked = bookmarks.any((entry) => entry.path == currentPath);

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
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '书签',
                              style: AppTextStyle.title3
                                  .of(context)
                                  .copyWith(color: colorScheme.onSurface),
                            ),
                            Text(
                              '收藏的文件夹，点一下直达',
                              style: AppTextStyle.caption1
                                  .of(context)
                                  .copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: currentPath == '/'
                            ? null
                            : () => notifier.toggle(currentPath, currentName),
                        child: Text(bookmarked ? '取消收藏' : '收藏当前'),
                      ),
                    ],
                  ),
                ),
                const Divider(),
                if (bookmarks.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 24,
                    ),
                    child: Text(
                      '还没有书签。进入一个文件夹后，点右上角的书签按钮或长按文件夹即可收藏。',
                      style: AppTextStyle.body
                          .of(context)
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                  ),
                if (bookmarks.isNotEmpty)
                  for (final entry in bookmarks)
                    _QuickRow(
                      glyph: AppGlyphs.bookmark,
                      title: entry.name,
                      subtitle: entry.path,
                      onTap: () => onJump(entry.path),
                      onRemove: () => notifier.remove(entry.path),
                    ),
                const SizedBox(height: 6),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 书签里的一行：图标 + 目录名 + 路径，可选一个「移出」按钮。
class _QuickRow extends StatelessWidget {
  const _QuickRow({
    required this.glyph,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.onRemove,
  });

  final Glyph glyph;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Row(
      children: [
        Expanded(
          child: PressRegion(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
              child: Row(
                children: [
                  GlyphIcon(
                    glyph,
                    size: 18,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.body
                              .of(context)
                              .copyWith(color: colorScheme.onSurface),
                        ),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (onRemove != null)
          PressRegion(
            onTap: onRemove!,
            child: SizedBox(
              width: 40,
              height: 40,
              child: Center(
                child: GlyphIcon(
                  AppGlyphs.close,
                  size: 16,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
