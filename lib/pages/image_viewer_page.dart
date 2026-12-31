import 'dart:async' show Completer, Timer, unawaited;
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart'
    show
        DragStartBehavior,
        PointerDeviceKind,
        SerialTapGestureRecognizer,
        kPrimaryButton,
        kTouchSlop;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:extended_image_lite/extended_image_lite.dart';
import 'package:mime/mime.dart';
import 'package:share_plus/share_plus.dart' show XFile;
import 'package:super_clipboard/super_clipboard.dart';

import '../services/discourse_cache_manager.dart';
import '../services/blob_image_cache.dart' show SvgImageResponse;
import '../services/dynamic_content_suspension_service.dart';
import '../services/image_decode_spec_memo.dart';
import '../services/image_predecode_controller.dart';
import '../services/image_region_decoder.dart';
import '../services/prepared_svg.dart';
import '../utils/double_tap_zoom_controller.dart';
import '../utils/hero_visibility_controller.dart';
import '../utils/image_save_utils.dart';
import '../utils/image_format.dart';
import '../utils/svg_utils.dart';
import '../widgets/content/svg_view.dart';
import '../widgets/content/image_refresh_scope.dart';
import '../services/navigation/app_route_observer.dart';
import '../widgets/layout/immersive_insets_hold.dart';
import '../widgets/media_player/live_photo_playback.dart';
import '../widgets/media_player/live_photo_viewer_overlay.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/shortcut_binding.dart';
import '../providers/image_ocr_provider.dart';
import '../providers/preferences_provider.dart';
import '../providers/shortcut_provider.dart';
import '../providers/theme_provider.dart' show sharedPreferencesProvider;
import '../providers/core_providers.dart';
import '../services/toast_service.dart';
import '../utils/platform_utils.dart';
import '../utils/responsive.dart' show Breakpoints;
import '../utils/share_utils.dart';
import '../widgets/common/app_bottom_sheet.dart';
import '../widgets/common/fading_edge_scroll_view.dart';
import '../widgets/common/hero_image.dart';
import '../widgets/common/image_context_menu.dart';
import '../widgets/common/image_live_overlay.dart';
import '../widgets/common/image_viewer_pill.dart';
import '../widgets/markdown_editor/app_image_editor.dart';
import '../widgets/post/image_reply_scope.dart';
import '../utils/image_tool_bytes.dart';

import 'package:flux_ui/flux_ui.dart';

import '../l10n/s.dart';

part 'image_viewer_memory_source.dart';
part 'image_viewer_gallery_counter.dart';
part 'image_viewer_gallery_grid.dart';
part 'image_viewer_region.dart';

class ImageViewerPage extends ConsumerStatefulWidget {
  final String? imageUrl;
  final Uint8List? imageBytes;
  final ViewerMemoryImage? _prepared;

  /// 由调用方读取图片，查看器不接触 URL、凭据或网络缓存。
  /// 首次打开和用户重试时调用；适用于有独立访问策略的图片来源。
  final Future<Uint8List> Function()? imageLoader;
  final String? heroTag;
  final List<String>? galleryImages;

  /// 按图片地址关联的动态片段；未配对的图片仍使用原有查看流程。
  final Map<String, LivePhotoSource> livePhotos;

  /// 每张图片对应的 Hero tag 列表，用于切换图片后正确返回
  final List<String>? heroTags;
  final int initialIndex;
  final bool enableShare;
  final ValueChanged<String>? onReply;

  /// 缩略图 URL，加载原图时先显示缩略图避免闪烁
  final String? thumbnailUrl;

  /// 点击时源图的实际解码规格，仅用于初始页。相同 URL 可同时有多个尺寸。
  final ImageProvider? thumbnailProvider;

  /// 画廊中每张图片的缩略图 URL 列表
  final List<String>? thumbnailUrls;

  /// 画廊中每张图片的文件名列表
  final List<String?>? filenames;

  /// 源缩略图的 BoxFit(仅 cover 时启用飞行 crossfade:源瓦片是裁剪
  /// 展示,起飞/落地瞬间与查看器的 contain 之间有跳变,飞行层用
  /// cover 纹理短暂淡入淡出盖住差异)。null = 源与查看器同为 contain。
  final BoxFit? heroSourceFit;

  /// 源缩略图的圆角(飞行中插值到 0 / 从 0 恢复)
  final double heroSourceRadius;

  /// 源为圆形裁切(头像):飞行中圆形↔直角连续插值
  final bool heroSourceCircular;

  const ImageViewerPage({
    super.key,
    this.imageUrl,
    this.imageBytes,
    this._prepared,
    this.imageLoader,
    this.heroTag,
    this.galleryImages,
    this.livePhotos = const {},
    this.heroTags,
    this.initialIndex = 0,
    this.enableShare = false,
    this.onReply,
    this.thumbnailUrl,
    this.thumbnailProvider,
    this.thumbnailUrls,
    this.filenames,
    this.heroSourceFit,
    this.heroSourceRadius = 0,
    this.heroSourceCircular = false,
  }) : assert(
         (imageUrl == null ? 0 : 1) +
                 (imageBytes == null ? 0 : 1) +
                 (imageLoader == null ? 0 : 1) +
                 (_prepared == null ? 0 : 1) ==
             1,
       );

  /// 查看器路由的黑底/整页淡入淡出曲线:
  /// - push：前 72%（~180ms）快速立住黑底，干脆利落；
  /// - pop：`reverseCurve` 按 parent 原始值 `t`（1.0→0.0）求值，
  ///   `Interval(0.35, 1.0, easeIn)` 在退场前 65%（`t: 1.0 → 0.35`）平滑淡出归零，
  ///   落地前全透明无白闪。
  ///
  /// 使用 [DirectionalCurvedAnimation] 并由 [_RouteFade] 跨帧持有：
  /// 1. 中途打断（未抵达端点即换向）保持已锁定曲线，避免换向断崖；
  /// 2. Android 预测返回通过直接修改 `controller.value` 退场时，`parent.status` 会误报
  ///    `forward`，标准 [CurvedAnimation] 会被永久锁死在正向曲线导致前段死锁全黑+末帧爆白；
  ///    [DirectionalCurvedAnimation] 按上次静止端点（1.0）准确识别为退场并走 `reverseCurve`。
  static DirectionalCurvedAnimation _buildRouteFade(
    Animation<double> animation,
  ) {
    return DirectionalCurvedAnimation(
      parent: animation,
      curve: const Interval(0.0, 0.72, curve: Curves.easeOut),
      reverseCurve: const Interval(0.35, 1.0, curve: Curves.easeIn),
    );
  }

  /// 飞行期前景工具栏的淡入淡出曲线（与 [_RouteFadeState] 跨帧持有）：
  /// - push：与黑底同步利落淡入，不滞后拖沓；
  /// - pop：退场前 40%（`t: 1.0 → 0.60`）先干净退场，避免缩回途中与底页顶/底栏叠影。
  static DirectionalCurvedAnimation _buildChromeFade(
    Animation<double> animation,
  ) {
    return DirectionalCurvedAnimation(
      parent: animation,
      curve: const Interval(0.0, 0.72, curve: Curves.easeOut),
      reverseCurve: const Interval(0.60, 1.0, curve: Curves.easeOut),
    );
  }

  /// 仅供测试:查看器实际使用的淡入淡出层(黑闪回归防线)。
  /// 走真 widget 而非只取曲线 —— 否则测不到「跨帧持有」这个关键点。
  @visibleForTesting
  static Widget debugRouteFade({
    required Animation<double> animation,
    required Widget child,
  }) => _RouteFade(animation: animation, child: child);

  /// 仅供测试:飞行期前景工具栏实际使用的淡入淡出曲线。
  @visibleForTesting
  static DirectionalCurvedAnimation debugBuildChromeFade(
    Animation<double> animation,
  ) => _buildChromeFade(animation);

  /// 仅供测试:退场飞行起点的发布判据(见 [_ImageViewerPageState.
  /// _publishExitFlightRect])。读真实现,不复刻判据。
  @visibleForTesting
  static bool debugIsDisplacedFromBaseline(Rect? rect, Rect? baseline) =>
      _ImageViewerPageState._isDisplacedFromBaseline(rect, baseline);

  /// 仅供测试:放大态可见窗口的归一化算式(读真实现)。
  @visibleForTesting
  static Rect? visibleFractionOf(Rect imageRect, Size viewport) =>
      _ImageViewerPageState.visibleFractionOf(imageRect, viewport);

  /// 仅供测试:飞行体该用真实进度还是钉在 1。
  ///
  /// 放大态必须用真实进度,否则取景框永不张开 —— contain 源(轮播/正文)
  /// 一直走的就是钉住分支,所以放大后返回全程停在局部视图。
  @visibleForTesting
  static bool debugFlightNeedsProgress({
    required bool coverSource,
    required bool zoomed,
  }) => coverSource || zoomed;

  /// 初始页缩略图选择规则。公开给测试，避免回归成画廊汇总 URL 覆盖
  /// 点击入口实际显示 URL 的旧行为。
  @visibleForTesting
  static String? debugThumbnailUrlForIndex({
    required int index,
    required int initialIndex,
    String? thumbnailUrl,
    List<String>? thumbnailUrls,
  }) {
    if (index == initialIndex && thumbnailUrl != null) return thumbnailUrl;
    if (thumbnailUrls != null && index < thumbnailUrls.length) {
      return thumbnailUrls[index];
    }
    return null;
  }

  /// 使用透明路由打开图片查看器。返回的 Future 在查看器关闭时完成
  /// (调用方可借此恢复被隐藏的浮层等)。
  static Future<void> open(
    BuildContext context,
    String imageUrl, {
    String? heroTag,
    List<String>? galleryImages,
    Map<String, LivePhotoSource> livePhotos = const {},
    List<String>? heroTags,
    int initialIndex = 0,
    bool enableShare = false,
    String? thumbnailUrl,
    ImageProvider? thumbnailProvider,
    List<String>? thumbnailUrls,
    List<String?>? filenames,
    BoxFit? heroSourceFit,
    double heroSourceRadius = 0,
    bool heroSourceCircular = false,
  }) async {
    // Hero 飞行是框架级硬条件:只发生在同一 Navigator 的两个 PageRoute
    // 之间(HeroController._maybeStartHeroTransition 对非 PageRoute 直接
    // 返回)。从弹窗(PopupRoute,如通知页面弹窗/用户卡片)里打开时
    // from 端不是 PageRoute,飞行永远不启动——但查看器拿着 heroTag 会
    // 走"配对 Hero"的开合/退场路径(禁用缩放预览、退场等归位飞行),
    // 表现为闪烁/贴片静止。此时一律退化为纯淡入淡出(缩略图占位仍然
    // 生效,只是不飞)。
    if (ModalRoute.of(context) is! PageRoute) {
      heroTag = null;
      heroTags = null;
    }
    final hasRouteHero =
        heroTag != null || (heroTags?.isNotEmpty ?? false);
    final reply = ImageReplyScope.resolve(context);
    final svgSession = SvgPresentationScope.of(context);
    final svgRevision = SvgPresentationScope.revisionOf(context);
    final route = InteractionPageRouteBuilder<String>(
      settings: RouteSettings(arguments: ImagePresentationRoute()),
      opaque: false,
      barrierColor: FluxSwatches.transparent,
      transitionDuration: const Duration(milliseconds: 250),
      reverseTransitionDuration: const Duration(milliseconds: 190),
      pageBuilder: (context, animation, secondaryAnimation) {
        return SvgPresentationScope(
          session: svgSession,
          revision: svgRevision,
          child: ImageViewerPage(
            imageUrl: imageUrl,
            heroTag: heroTag,
            galleryImages: galleryImages,
            livePhotos: livePhotos,
            heroTags: heroTags,
            initialIndex: initialIndex,
            enableShare: enableShare,
            onReply: reply == null
                ? null
                : (markdown) {
                    if (ModalRoute.of(context)?.isCurrent ?? false) {
                      Navigator.of(context).pop(markdown);
                    }
                  },
            thumbnailUrl: thumbnailUrl,
            thumbnailProvider: thumbnailProvider,
            thumbnailUrls: thumbnailUrls,
            filenames: filenames,
            heroSourceFit: heroSourceFit,
            heroSourceRadius: heroSourceRadius,
            heroSourceCircular: heroSourceCircular,
          ),
        );
      },
      transitionsBuilder: (_, animation, _, child) => _RouteFade(
        animation: animation,
        enableScale: !hasRouteHero,
        child: child,
      ),
    );
    final markdown = await Navigator.push<String>(context, route);
    await route.completed;
    if (markdown != null) reply?.call(markdown);
  }

  /// 打开内存图片查看器
  static Future<void> openBytes(BuildContext context, Uint8List bytes) =>
      _openMemory(context, ImageViewerPage(imageBytes: bytes));

  /// 立即取得独立句柄。来源离屏、重新排版或被编辑都不会影响大图。
  static Future<void> openDecoded(BuildContext context, ui.Image image) =>
      _openPrepared(context, ViewerMemoryImage._decoded(image.clone()));

  /// 只记录一次绘制指令，缩放时由画布按当前倍率绘制。
  static Future<void> openCanvas(
    BuildContext context, {
    required Size size,
    required void Function(Canvas, Size) paint,
    required Future<Uint8List> Function() exportPng,
  }) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..clipRect(Offset.zero & size);
    try {
      paint(canvas, size);
    } catch (_) {
      recorder.endRecording().dispose();
      rethrow;
    }
    return _openPrepared(
      context,
      ViewerMemoryImage._vector(
        (picture: recorder.endRecording(), size: size),
        exportPng,
      ),
    );
  }

  static Future<void> _openPrepared(
    BuildContext context,
    ViewerMemoryImage image,
  ) async {
    try {
      await _openMemory(
        context,
        ImageViewerPage(prepared: image, enableShare: true),
      );
    } finally {
      image._dispose();
    }
  }

  /// 打开受控来源的大图。加载、重试与图片操作均复用同一份内存数据。
  static Future<void> openWithLoader(
    BuildContext context, {
    required Future<Uint8List> Function() loadImage,
    Future<void>? closeWhen,
    bool evictOnClose = false,
  }) async {
    final loaded = <Uint8List>[];
    try {
      await _openMemory(context, ImageViewerPage(imageLoader: () async {
        final bytes = await loadImage();
        if (evictOnClose) loaded.add(bytes);
        return bytes;
      }, enableShare: true), closeWhen: closeWhen);
    } finally {
      for (final bytes in loaded) { await MemoryImage(bytes).evict(); }
    }
  }

  static Future<void> _openMemory(
    BuildContext context,
    ImageViewerPage page, {
    Future<void>? closeWhen,
  }) {
    final navigator = Navigator.of(context);
    final route = InteractionPageRouteBuilder<void>(
      settings: RouteSettings(arguments: ImagePresentationRoute()),
      opaque: false,
      barrierColor: FluxSwatches.transparent,
      transitionDuration: const Duration(milliseconds: 220),
      reverseTransitionDuration: const Duration(milliseconds: 170),
      pageBuilder: (context, animation, secondaryAnimation) {
        return page;
      },
      transitionsBuilder: (_, animation, _, child) =>
          _RouteFade(animation: animation, enableScale: true, child: child),
    );
    if (closeWhen != null) {
      unawaited(
        closeWhen.then((_) {
          if (route.isActive && navigator.mounted) navigator.removeRoute(route);
        }),
      );
    }
    final popped = navigator.push(route);
    // pop 返回时退场动画仍在绘制，必须等路由移除后才能释放像素和画布。
    return page._prepared == null ? popped : route.completed;
  }

  @override
  ConsumerState<ImageViewerPage> createState() => _ImageViewerPageState();
}

/// 承载查看器整页淡入淡出（无 Hero 入口可选叠加轻微缩放）的壳:唯一职责是
/// **跨帧持有那一份 [CurvedAnimation]**,见 [ImageViewerPage._buildRouteFade]。
///
/// 转场树每帧重建,但同一路由的 [animation] 对象恒定,故本 State 只在
/// animation 换了对象时才重建曲线(didUpdateWidget),其余帧一直复用同
/// 一份 —— `_curveDirection` 得以跨帧存活,换向不再断崖。
class _RouteFade extends StatefulWidget {
  const _RouteFade({
    required this.animation,
    required this.child,
    this.enableScale = false,
  });

  final Animation<double> animation;
  final Widget child;
  final bool enableScale;

  @override
  State<_RouteFade> createState() => _RouteFadeState();
}

class _RouteFadeState extends State<_RouteFade> {
  late DirectionalCurvedAnimation _opacity;
  late DirectionalCurvedAnimation _chromeOpacity;
  late DirectionalCurvedAnimation _scaleCurve;
  late Animation<double> _scale;

  void _initAnimations() {
    _opacity = ImageViewerPage._buildRouteFade(widget.animation);
    _chromeOpacity = ImageViewerPage._buildChromeFade(widget.animation);
    _scaleCurve = DirectionalCurvedAnimation(
      parent: widget.animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _scale = Tween<double>(begin: 0.94, end: 1.0).animate(_scaleCurve);
  }

  void _disposeAnimations() {
    _opacity.dispose();
    _chromeOpacity.dispose();
    _scaleCurve.dispose();
  }

  @override
  void initState() {
    super.initState();
    _initAnimations();
  }

  @override
  void didUpdateWidget(_RouteFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.animation, widget.animation)) {
      _disposeAnimations();
      _initAnimations();
    }
  }

  @override
  void dispose() {
    // CurvedAnimation 在 parent 上挂了 status 监听,不摘会一直吊着路由动画
    _disposeAnimations();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final faded = ImageViewerFadeTransition(
      opacity: _opacity,
      child: widget.child,
    );
    if (!widget.enableScale) return faded;
    return ScaleTransition(scale: _scale, child: faded);
  }
}

/// 桌面端顶/底工具栏的轻量分层位移动画（跨帧持有曲线，换向无跳变）。
class _DesktopChromeSlide extends StatefulWidget {
  const _DesktopChromeSlide({
    required this.animation,
    required this.beginOffset,
    required this.child,
  });

  final Animation<double>? animation;
  final Offset beginOffset;
  final Widget child;

  @override
  State<_DesktopChromeSlide> createState() => _DesktopChromeSlideState();
}

class _DesktopChromeSlideState extends State<_DesktopChromeSlide> {
  CurvedAnimation? _curve;
  Animation<Offset>? _offset;

  void _bind() {
    final parent = widget.animation;
    if (parent == null) {
      _curve = null;
      _offset = null;
      return;
    }
    _curve = CurvedAnimation(
      parent: parent,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _offset = Tween<Offset>(
      begin: widget.beginOffset,
      end: Offset.zero,
    ).animate(_curve!);
  }

  void _unbind() {
    _curve?.dispose();
    _curve = null;
    _offset = null;
  }

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(_DesktopChromeSlide oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.animation, widget.animation) ||
        oldWidget.beginOffset != widget.beginOffset) {
      _unbind();
      _bind();
    }
  }

  @override
  void dispose() {
    _unbind();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final offset = _offset;
    if (offset == null) return widget.child;
    return SlideTransition(position: offset, child: widget.child);
  }
}

class _ImageViewerPageState extends ConsumerState<ImageViewerPage>
    with TickerProviderStateMixin, DoubleTapZoomMixin, WidgetsBindingObserver {
  ViewerMemoryImage? _memoryImage;
  final _memoryRetryKey = GlobalKey();
  bool _memoryLoading = false;
  bool get _usesMemory => widget.imageUrl == null;
  bool get _imageToolsAvailable => !_usesMemory || _memoryImage != null;

  int get _viewerMaxDimension => (View.of(context).physicalSize.longestSide * 3)
      .clamp(2048.0, 8192.0)
      .round();

  Future<void> _loadMemoryImage() async {
    if (_memoryLoading) return;
    setState(() {
      _memoryLoading = true;
      _memoryImage = null;
    });
    try {
      final bytes = await (widget.imageBytes != null
          ? Future.value(widget.imageBytes!)
          : widget.imageLoader!());
      if (!mounted) return;
      final image = await ViewerMemoryImage._prepare(
        bytes,
        _viewerMaxDimension,
      );
      if (!mounted) return;
      setState(() => _memoryImage = image);
      _schedulePassiveOcrIfNeeded();
    } catch (_) {
      // 错误详情由来源的日志系统记录，查看器只呈现统一的失败与重试。
    } finally {
      if (mounted) setState(() => _memoryLoading = false);
    }
  }

  Widget _buildMemoryError() => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppIcon(
          AppIcons.imageBroken,
          color: FluxSwatches.white70,
          size: 48,
        ),
        const SizedBox(height: 12),
        Text(
          S.current.common_imageUnavailable,
          style: const TextStyle(color: FluxSwatches.white70),
        ),
        if (widget.imageLoader != null) ...[
          const SizedBox(height: 12),
          FluxButton(
            variant: FluxButtonVariant.plain,
            key: _memoryRetryKey,
            style: FluxButtonStyle.fixed(foregroundColor: FluxSwatches.white),
            onPressed: _loadMemoryImage,
            icon: AppIcon(AppIcons.reload),
            child: Text(S.current.common_retry),
          ),
        ],
      ],
    ),
  );

  late int currentIndex;
  final _opening = Completer<void>();
  Future<void>? _initialDecodeDelay;
  final _predecoder = ImagePredecodeController();
  final _dismissOffset = ValueNotifier(Offset.zero);
  // 工具栏在页面与飞行层间交接时延续点按显隐动画和按钮焦点。
  final _controlsKey = GlobalKey();
  Timer? _predecodeDelay;
  int _pageDirection = 1;
  bool _predecodePaused = false;
  // 相册允许不同图片分别保存，系统分享面板和桌面文件选择器一次只打开一个。
  final _savingPages = ValueNotifier<Set<int>>(const {});
  final _sharingPage = ValueNotifier<int?>(null);
  bool get _isSaving => PlatformUtils.isDesktop
      ? _savingPages.value.isNotEmpty
      : _savingPages.value.contains(currentIndex);
  final _isEditing = ValueNotifier(false);
  final _toolCancellation = CancelToken();
  Uint8List? _pendingReplyImage;
  String? _pendingReplySource;
  final _showUI = ValueNotifier(true);
  final _alwaysShowChrome = ValueNotifier(true);
  final _useLightStatusBar = ValueNotifier(true);
  final _zoomScale = ValueNotifier<double>(1.0);
  final _liveOverlayMode = ValueNotifier<ImageLiveOverlayMode?>(null);
  final _liveOverlayKey = GlobalKey<ImageLiveOverlayState>();
  final _desktopCanvasKey = GlobalKey();
  static const _thumbSize = 48.0;
  static const _thumbExtent = _thumbSize + 8; // 两侧各 4px 的留白
  static const _thumbInset = 2.0;
  ScrollController? _thumbScrollController;
  final Map<int, int> _pageRotations = {};
  final Map<int, Size> _pageNaturalSizes = {};
  final _naturalSizeNotifier = ValueNotifier<Size?>(null);
  final Set<int> _desktopActivePointers = {};
  int? _desktopBackdropPointer;
  Offset? _desktopBackdropDownGlobal;
  int _liveOverlayPage = 0;
  Offset? _liveOverlayTap;
  VoidCallback? _liveOverlayTapMissed;
  bool _imageLongPressSelecting = false;
  Timer? _passiveOcrTimer;
  bool _passiveOcrArmed = false;
  ImageGestureController? _observedGestureController;
  Timer? _desktopIdleTimer;
  bool _pointerOnChrome = false;

  /// 系统栏是否被本页隐藏(沉浸模式)。退场起点据此提前恢复
  bool _systemUiHidden = false;
  late final DynamicContentSuspensionLease _dynamicContentLease;

  /// 通知所有缓存页面当前活跃的 Hero 页码变化，确保只有当前页有 Hero
  late final ValueNotifier<int> _activeHeroPage;

  /// 画廊翻页控制器。必须是 State 字段:内联在 build 里会导致每次
  /// setState(如 onPageChanged、_toggleUI)都新建 controller,切页
  /// 动画中途换控制器。
  ExtendedPageController? _galleryPageController;

  ExtendedPageController get _ensureGalleryPageController =>
      _galleryPageController ??= ExtendedPageController(
        initialPage: widget.initialIndex,
        pageSpacing: 50,
      );

  /// 手势状态控制器(按页索引;单图/内存图用 0)。生命周期由本 State
  /// 持有 —— loading→completed 等树切换只换绘制载体,手势状态与进行
  /// 中的交互(如下滑关闭)不再随载体销毁。
  final Map<int, ImageGestureController> _gestureControllers = {};

  /// 退场缩放处理。缩放是 RawGestureImage 的画布级变换,Hero 飞行只
  /// 收缩布局盒子,两者叠加会闪烁(飞行中内容乱跳+落地突变),故飞行
  /// 起跳前缩放必须回到 1.0 contain。两条路径:
  /// - 按钮/程序化 pop:reverse 首帧瞬时归位(无进度可跟,跳变弱);
  /// - 预测返回/iOS 拖拽:手势进度驱动**松弛** —— 认领后路由动画值
  ///   即 1-进度,把 scale/offset 按 animation.value 从起始态 lerp 到
  ///   contain。拖越多收越拢;cancel 时动画弹回 1.0,同一 lerp 自动
  ///   恢复原缩放;commit 时残余 snap 到 1.0 再起飞。
  ModalRoute<dynamic>? _route;
  ValueListenable<bool>? _navUserGesture;

  final Map<int, _ViewerRegion> _regions = {};

  double get _defaultMaxScale {
    if (widget._prepared case final image?) {
      return image.vector != null ? 16 : 10;
    }
    return PlatformUtils.isDesktop ? 8 : (_usesMemory ? 5 : 4);
  }

  GestureConfig _viewerConfig(bool inPageView, double maxScale) => GestureConfig(
    minScale: 1,
    initialScale: 1,
    animationMinScale: 0.35,
    doubleTapDragZoom: !PlatformUtils.isDesktop,
    maxScale: maxScale,
    animationMaxScale: maxScale + 0.5,
    inertialSpeed: 500,
    inPageView: inPageView,
    initialAlignment: InitialAlignment.center,
    hitTestBehavior: HitTestBehavior.opaque,
    reverseMousePointerScrollDirection: true,
  );

  ImageGestureController _obtainGestureController(
    int index, {
    required bool inPageView,
  }) {
    final controller = _gestureControllers.putIfAbsent(
      index,
      () => ImageGestureController(
        config: _viewerConfig(inPageView, _defaultMaxScale),
      ),
    );
    // 只有桌面端工具栏需要跟踪缩放百分比，移动端的显隐由单击控制。
    if (PlatformUtils.isDesktop && index == _activePageIndex) {
      _bindObservedGestureController(controller);
    }
    return controller;
  }

  void _bindObservedGestureController(ImageGestureController? controller) {
    if (identical(_observedGestureController, controller)) return;
    _observedGestureController?.removeListener(_onActiveGestureChanged);
    _observedGestureController = controller;
    _observedGestureController?.addListener(_onActiveGestureChanged);
    final nextScale = controller?.details?.totalScale ?? 1.0;
    if ((nextScale - _zoomScale.value).abs() > 0.005) {
      _zoomScale.value = nextScale;
    }
  }

  void _onActiveGestureChanged() {
    final nextScale = _observedGestureController?.details?.totalScale ?? 1.0;
    if ((nextScale - _zoomScale.value).abs() > 0.005) {
      _zoomScale.value = nextScale;
    }
  }

  /// 获取指定索引的 hero tag
  String? _getHeroTagForIndex(int index) {
    if (widget.heroTags != null && index < widget.heroTags!.length) {
      return widget.heroTags![index];
    } else if (index == widget.initialIndex && widget.heroTag != null) {
      return widget.heroTag;
    }
    return null;
  }

  /// 构建查看器侧 Hero(单图/画廊共用)。
  ///
  /// 飞行体一律用 [CoverContainFlightImage](自绘 drawImageRect,画的是干净
  /// 的缩略图位图),**不用查看器的 child**。child 是 `GestureImageView` 的
  /// 绘制层,带画布级变换(缩放/平移),塞进逐帧收缩的飞行盒子里不会重新
  /// 适配,于是画面被裁切 —— 用户所见「轮播尾帧尺寸对了,但图是裁切的」。
  ///
  /// 两种来源的插值口径:
  /// - cover 源(网格瓦片/圆形头像):裁切窗口随 progress 从 cover 张到
  ///   contain,两端与真实内容像素级对齐;
  /// - contain 源(轮播/正文单图):两端都是 contain,只有盒子比例在变,故把
  ///   t 钉在 1(`kAlwaysCompleteAnimation`)—— 恒取全图、按真实比例 contain
  ///   进当前飞行盒子。缩放由 Hero 盒子逐帧收缩承担,故观感是「完整大图随
  ///   Hero 动画连续变小」,不是先跳一下再播。
  ///
  /// push 方向本 shuttle 生效(toHero=查看器优先);pop 方向源端
  /// HeroImage 的 shuttle 生效(带同款裁切插值),双向一致。
  Widget _buildViewerHero({
    required String tag,
    required ImageProvider? thumbnail,
    required Widget child,
  }) {
    final bool coverSource =
        widget.heroSourceFit == BoxFit.cover || widget.heroSourceCircular;
    return Hero(
      tag: tag,
      // Flutter 使用目标端的矩形插值器。打开和返回都要指定直线轨迹，
      // 否则打开时两个对角会沿不同的圆弧移动，图像中心和尺寸一起漂移。
      createRectTween: viewerHeroRectTween,
      // 预测返回是 user gesture 转场,不开这个标记 Hero 不飞
      // (与所有源端 Hero 配对开启,见 hero_image/discourse_image 等)
      transitionOnUserGestures: true,
      // 飞行层接管工具栏，页面端只占位，避免两层半透明渐变叠加。
      placeholderBuilder: (_, size, _) => SizedBox.fromSize(size: size),
      flightShuttleBuilder: ViewerHeroForeground.wrapFlight(
        thumbnail == null
            ? (_, _, _, _, _) => child
            : (flightContext, animation, direction, fromContext, toContext) {
                // animation 为路由原始动画,值语义恒为「0=贴源,1=在查看器」。
                //
                // 何时需要 src 窗口随飞行插值:
                // - cover 源(网格瓦片/圆形头像):源端是裁切展示,窗口要从
                //   cover 张到 contain;
                // - **放大态**(任何源):取景框要从「此刻看得见的那块」张回
                //   完整图。这里若钉在 1,窗口永不张开 ⇒ 飞行全程都是放大态的
                //   局部视图、落地才忽然完整(用户报的症状,contain 源尤其明显
                //   因为它一直走的就是钉住分支)。
                //
                // 其余(contain 源且未放大)钉在 1:两端都是完整图,只有盒子
                // 比例在变,插值反而引入不必要的窗口动画。
                final zoomed =
                    HeroVisibilityController.instance.exitVisibleFraction !=
                    null;
                // 判据抽成 ImageViewerPage.debugFlightNeedsProgress —— 产品
                // 代码与测试读**同一个**实现,避免测试复刻逻辑变成自洽装置。
                final needsProgress = ImageViewerPage.debugFlightNeedsProgress(
                  coverSource: coverSource,
                  zoomed: zoomed,
                );
                // 源端缩略图盒子的固定宽高比:push 时源在 from,pop(divert)时
                // 沿用 push 建的 shuttle 仍是 from。cover 裁窗须按它算,不按飞行
                // 途中变化的画布比例(否则两端完整、中间帧被裁,见
                // CoverContainFlightImage.sourceAspect)。
                final BuildContext srcContext =
                    direction == HeroFlightDirection.pop
                    ? toContext
                    : fromContext;
                double? sourceAspect;
                final ro = srcContext.findRenderObject();
                if (ro is RenderBox && ro.hasSize && ro.size.height > 0) {
                  sourceAspect = ro.size.width / ro.size.height;
                }
                final Widget pushFallback =
                    direction == HeroFlightDirection.push
                    ? (fromContext.widget as Hero).child
                    : child;
                return CoverContainFlightImage(
                  image: thumbnail,
                  animation: needsProgress
                      ? animation
                      : kAlwaysCompleteAnimation,
                  radius: widget.heroSourceRadius,
                  circular: widget.heroSourceCircular,
                  // 贴源端窗口按源端展示方式算:cover 裁切展示时要与源端
                  // Image(fit:cover) 的可见区域对齐,否则落地瞬间「裁切一条」
                  // 突变成完整图(聊天气泡因 clamp 夹高最明显)
                  coverSource: coverSource,
                  sourceAspect: sourceAspect,
                  fallback: pushFallback,
                );
              },
      ),
      child: PlatformUtils.isDesktop
          ? child
          : ViewerHeroForeground(
              foregroundBuilder: _buildHeroControls,
              child: child,
            ),
    );
  }

  /// 预览仍限制在屏幕长边的三倍以内。大图放大后单独解码可见区域。
  ResizeImage _clampedViewerProvider(
    String url, {
    DownloadPriority priority = DownloadPriority.high,
    Future<void>? decodeAfter,
  }) {
    final longestPx = _viewerMaxDimension;
    return ResizeImage(
      discourseImageProvider(
        url,
        bucket: BlobImageCache.originalBucket,
        // 用户主动点开的大图,插到所有预建/预取前面
        priority: priority,
        decodeAfter: decodeAfter,
      ),
      width: longestPx,
      height: longestPx,
      policy: ResizeImagePolicy.fit,
    );
  }

  /// 复用源图的实际 provider，包含头像 bucket、解码尺寸和自定义解码器。
  ImageProvider? _sourceThumbnail(int index) =>
      index == widget.initialIndex ? widget.thumbnailProvider : null;

  ImageProvider _thumbnailProvider(String url) {
    final source = ImageDecodeSpecMemo.peek(url);
    if (source != null) return source;
    if (url.contains('/user_avatar/')) {
      return discourseImageProvider(url, bucket: BlobImageCache.avatarBucket);
    }
    return discourseImageProvider(url);
  }

  /// 正文单图和画廊、手机和桌面共用一次缩略图解析。飞行体与占位层
  /// 使用同一 provider，避免相同地址的其他尺寸覆盖 URL 备忘后重新解码。
  Widget _buildNetworkImage({
    required String url,
    required int index,
    required String? heroTag,
    required bool inPageView,
  }) {
    final desktop = PlatformUtils.isDesktop;
    final thumbUrl = _getThumbnailForIndex(index);
    // 即使缩略图与原图同 URL，缓存分区和解码尺寸也可能不同。
    final thumbnail =
        _sourceThumbnail(index) ??
        (thumbUrl == null
            ? ImageDecodeSpecMemo.peek(url)
            : _thumbnailProvider(thumbUrl));
    final isSvg = DiscourseSvgView.isKnownSvg(url);
    final flightImage =
        heroTag == null || DiscourseSvgView.isKnownSvg(thumbUrl ?? url)
        ? null
        : thumbnail;
    final delayDecode =
        index == widget.initialIndex &&
        !_opening.isCompleted &&
        !isSvg &&
        flightImage != null;
    // 原图立即高优下载。缩略图已解码时，等飞行结束再让原图解码和上传纹理。
    // 命中原图内存缓存时不会调用解码器，仍可同步接管。
    if (delayDecode) {
      _initialDecodeDelay ??= _waitForFlight(flightImage);
    }
    return GestureImageView(
      image: _clampedViewerProvider(
        url,
        decodeAfter: delayDecode ? _initialDecodeDelay : null,
      ),
      contentBuilder: isSvg ? (context, _) => _buildSvgFallback(url) : null,
      placeholder: thumbnail,
      controller: _obtainGestureController(index, inPageView: inPageView),
      fit: BoxFit.contain,
      enableSlideOutPage: !desktop,
      inPageView: inPageView,
      heroBuilder: heroTag == null
          ? null
          : (child) => _buildViewerHero(
              tag: heroTag,
              thumbnail: flightImage,
              child: child,
            ),
      onDoubleTap: (state) => _zoomImage(state, index, url: url),
      onImageLoaded: (info) => _imageReady(index, info, url: url),
      decodeFallbackBuilder: desktop
          ? (context, _, error) => _buildSvgFallback(url, error)
          : null,
      recoveryBuilder: desktop
          ? null
          : (context, recovery) => _buildImageRecovery(url, index, recovery),
      progressBuilder: _buildImageLoadingProgress,
      // 避免飞行期间耗尽本地解码的宽限期，落位时闪出进度环。
      progressDelay:
          GestureImageView.defaultProgressDelay +
          (delayDecode
              ? _route?.transitionDuration ?? Duration.zero
              : Duration.zero),
    );
  }

  Future<void> _waitForFlight(ImageProvider thumbnail) async {
    final status = await thumbnail.obtainCacheStatus(
      configuration: createLocalImageConfiguration(context),
      handleError: (_, _) {},
    );
    // 源图还在下载或缓存已丢失时不等待，避免延迟首张可显示的图片。
    if (status != null && status.tracked && !status.pending) {
      await _opening.future;
    }
  }

  /// 下滑关闭判定:惯性投影终点法。
  ///
  /// projected = 当前位移 + v · k(k = r/(1-r)/1000 ≈ 0.199,r=0.995/ms
  /// 的指数衰减投影系数)—— 用"松手后惯性预测能滑到哪"代替"松手瞬间
  /// 在哪"。慢拖(v≈0)时投影≈位移,与旧的纯位移阈值行为一致;快甩时
  /// 投影提前过阈值,轻扫即可关闭;拖下又反向甩回时投影回落,自然回弹。
  /// 阈值维持 defaultSlideEndHandler 的 1/6 不变。
  bool _slideShouldPop(
    Offset offset,
    ScaleEndDetails details,
    Size pageSize,
    SlideAxis axis,
  ) {
    const double k = 0.199;
    final Offset v = details.velocity.pixelsPerSecond;
    if (axis == SlideAxis.vertical) {
      return (offset.dy + v.dy * k).abs() > pageSize.height / 6;
    }
    // both:向量投影,阈值与 defaultSlideEndHandler both 分支一致
    final Offset projected = offset + v * k;
    return projected.distance >
        Offset(pageSize.width, pageSize.height).distance / 6;
  }

  void _onSlidingPage(ExtendedImageSlidePageState slide) {
    _dismissOffset.value = slide.offset;
    _syncStatusBarBrightness();
  }

  void _syncStatusBarBrightness() {
    final routeAnim = _route?.animation;
    final status = routeAnim?.status;
    final routeValue = routeAnim?.value ?? 1.0;
    final exiting =
        status == AnimationStatus.reverse ||
        status == AnimationStatus.dismissed ||
        (_navUserGesture?.value == true);
    final pageSize = mounted ? MediaQuery.maybeSizeOf(context) : null;
    final slideOpacity = pageSize != null
        ? _dismissOpacity(_dismissOffset.value, pageSize)
        : 1.0;
    // 退场黑底淡出露出底页顶栏，或下拉使背景低于半透明时，提前交还状态栏样式给底页，
    // 避免浅色主题下白色状态栏图标在白底上短暂隐身再突跳。
    final shouldUseLight = (!exiting || routeValue >= 0.72) && slideOpacity >= 0.5;
    if (_useLightStatusBar.value != shouldUseLight) {
      _useLightStatusBar.value = shouldUseLight;
    }
  }

  Widget _wrapStatusBarStyle({required Widget child}) {
    const style = SystemUiOverlayStyle(
      statusBarColor: FluxSwatches.transparent,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
    );
    // 用独立顶层兄弟节点承载 AnnotatedRegion，切换时不增删 child 外层包装，
    // 避免触发 ExtendedImageSlidePage / Overlay 子树 reparent 或重建。
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: 120,
          child: IgnorePointer(
            child: ValueListenableBuilder<bool>(
              valueListenable: _useLightStatusBar,
              builder: (context, useLight, _) => useLight
                  ? const AnnotatedRegion<SystemUiOverlayStyle>(
                      value: style,
                      child: SizedBox.expand(),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ),
      ],
    );
  }

  double _dismissOpacity(Offset offset, Size pageSize) {
    if (pageSize.height <= 0) return 1;
    // 网络图只响应纵向关闭，内存图允许向任意方向拖出。
    final distance = !_usesMemory ? offset.dy.abs() * 2 : offset.distance;
    return (1 - distance / pageSize.height).clamp(0.0, 1.0);
  }

  Color _slideBackground(Offset offset, Size pageSize) =>
      FluxSwatches.black.withValues(alpha: _dismissOpacity(offset, pageSize));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 图片查看器使用透明路由，底层页面仍会保持可见和Ticker活跃。
    // 查看大图期间暂停帖子动态内容，避免SVG动画与大图解码/缩放争抢
    // UI、raster和GPU；关闭查看器后由租约自动恢复。
    _dynamicContentLease = DynamicContentSuspensionService.instance.acquire(
      reason: 'image-viewer',
    );
    currentIndex = widget.initialIndex;
    _activeHeroPage = ValueNotifier(currentIndex);
    _memoryImage = widget._prepared;
    if (widget.imageBytes case final bytes?) {
      // 已有位图立即显示；SVG 需先转换为不含外链资源的本地位图。
      if (!SvgUtils.isSvgBytes(bytes)) {
        _memoryImage = ViewerMemoryImage._bytes(bytes);
      }
    }
    if (_usesMemory && _memoryImage == null) {
      unawaited(_loadMemoryImage());
    }
    // 初始化双击缩放
    initDoubleTapZoom();
    // 必须推迟到首帧 post-frame 再隐藏源端 Hero：
    // Flutter 的 HeroController 在首帧 post-frame 才把飞行体挂进 Overlay；
    // 若在 initState 同步写入 hiddenHeroTag，首帧 fromRoute 因 isCurrent 变化
    // 重建时 HeroImage 会立刻把源图 Opacity 置 0，此时飞行体与查看器都尚未出现，
    // 表现为点开瞬间源图位置闪出一帧黑洞。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _finishOpening();
      final status = _route?.animation?.status;
      if (status == AnimationStatus.reverse ||
          status == AnimationStatus.dismissed) {
        return;
      }
      HeroVisibilityController.instance.setHiddenTag(
        _getHeroTagForIndex(currentIndex),
      );
    });
    _schedulePassiveOcrIfNeeded();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (!identical(route, _route)) {
      _route?.animation?.removeStatusListener(_onRouteAnimationStatus);
      _route?.animation?.removeListener(_syncStatusBarBrightness);
      _route = route;
      _route?.animation?.addStatusListener(_onRouteAnimationStatus);
      _route?.animation?.addListener(_syncStatusBarBrightness);
      _syncStatusBarBrightness();
    }
    final userGesture = route?.navigator?.userGestureInProgressNotifier;
    if (!identical(userGesture, _navUserGesture)) {
      _navUserGesture?.removeListener(_onNavUserGestureChanged);
      _navUserGesture = userGesture;
      _navUserGesture?.addListener(_onNavUserGestureChanged);
    }
    _scheduleAdjacentPredecode();
  }

  /// 退场起点(按钮/程序化 pop):路由动画转 reverse 的第一帧,早于
  /// HeroController 对 to 路由的测量与飞行起跳。
  ///
  /// 这里必须**同时**宣告 startPopping:它原先挂在源端
  /// flightShuttleBuilder 的 pop 分支里,而 push 飞行未跑完就被 pop 打断
  /// 时框架走 divert 且不重建 shuttle,那个监听器根本不会注册 ⇒ 源端
  /// 缩略图 Opacity 锁死在 0 ⇒ 飞行体撤走瞬间是空洞(黑闪)。详见
  /// [HeroVisibilityController.startPopping]。
  void _onRouteAnimationStatus(AnimationStatus status) {
    _syncStatusBarBrightness();
    if (status == AnimationStatus.completed) {
      if (_opening.isCompleted) {
        _scheduleAdjacentPredecode();
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) => _finishOpening());
      }
    }
    if (status != AnimationStatus.reverse) return;
    _cancelPredecode();
    _restoreSystemUIForExit();
    _publishExitFlightRect();
    HeroVisibilityController.instance.startPopping();
  }

  /// 退场起点(预测返回/iOS 拖拽):手势置位即发布飞行矩形(早于
  /// HeroController 测量飞行几何)。手势期不改动缩放 —— 缩放由 Hero
  /// 飞行承载。同样要宣告 startPopping,理由同上。
  void _onNavUserGestureChanged() {
    if (!(_route?.isCurrent ?? false)) return;
    _syncStatusBarBrightness();
    if (_navUserGesture?.value == true) {
      _cancelPredecode();
      _restoreSystemUIForExit();
      _publishExitFlightRect();
      HeroVisibilityController.instance.startPopping();
    } else if (!_showUI.value && !_systemUiHidden) {
      // 手势取消、仍停留在查看器:回到沉浸
      _updateSystemUI();
    }
  }

  /// 退场一开始就恢复系统栏,不等 dispose(退场动画播完才触发)。
  /// 否则整段退场里底下页面都拿着归零的安全区。
  void _restoreSystemUIForExit() {
    if (_systemUiHidden) unawaited(_restoreSystemUI());
  }

  /// 把「当前页图片在屏幕上的可见矩形」发布给源端 Hero 作飞行起点。
  ///
  /// destinationRect 是画布级变换后的目标矩形(含缩放与平移),坐标系为
  /// 查看器绘制层的局部坐标;查看器是全屏路由,局部原点即屏幕原点,可
  /// 直接当全局矩形用。
  ///
  /// **判据必须是「矩形是否偏离 contain 基线」,不能用 totalScale > 1**。
  /// totalScale 的 1.0 不代表"贴合屏幕":双击缩放的智能档位会把小图算出
  /// >1 的比例(`_calculateSmartScale`:正方形图在 1212x758 屏上得
  /// 1212/758 ≈ 1.6),之后即使视觉上看着没放大,totalScale 仍停在 1.6。
  /// 真机实测:500x500 的图、用户没主动放大,却发布了 1212x1212 的矩形
  /// (contain 基线本应是 758x758,且它上下各溢出屏幕 191px)—— 拿它当
  /// 飞行起点,观感就是「大图先跳成另一个尺寸,再从那儿播动画」。
  ///
  /// rawDestinationRect 是缩放前的 contain 基线(见 extended_image_lite
  /// 的 `calculateFinalDestinationRect`),两者近似相等即视为未偏离,
  /// 发布 null 走 Hero 默认的布局盒子几何。
  void _publishExitFlightRect() {
    final details = _gestureControllers[_activePageIndex]?.details;
    var rect = details?.destinationRect;
    final baseline = details?.rawDestinationRect;
    final displaced = _isDisplacedFromBaseline(rect, baseline);
    Size viewportSize = MediaQuery.sizeOf(context);
    Rect? visibleFraction;
    if (displaced && rect != null) {
      if (PlatformUtils.isDesktop) {
        final layout = details?.layoutRect;
        final localRect = (layout != null && !layout.isEmpty)
            ? rect.shift(-layout.topLeft)
            : rect;
        final canvasRo = _desktopCanvasKey.currentContext?.findRenderObject();
        if (canvasRo is RenderBox && canvasRo.hasSize) {
          viewportSize = canvasRo.size;
          visibleFraction = visibleFractionOf(localRect, viewportSize);
          rect = localRect.shift(canvasRo.localToGlobal(Offset.zero));
        } else {
          visibleFraction = visibleFractionOf(localRect, viewportSize);
          rect = localRect;
        }
      } else {
        visibleFraction = visibleFractionOf(rect, viewportSize);
      }
    }
    final ctrl = HeroVisibilityController.instance;
    ctrl.setExitFlightRect(displaced ? rect : null);
    // 一并发布「此刻看得见的那部分图」:只喂盒子不够,飞行体还要靠它把
    // 取景框张回完整图。详见 HeroVisibilityController.exitVisibleFraction。
    ctrl.setExitVisibleFraction(displaced ? visibleFraction : null);
  }

  /// 把「整张图在屏上占据的矩形」与视口求交,换算成**相对全图的归一化窗口**。
  ///
  /// [imageRect] 放大后通常大于屏幕、原点为负;与视口的交集即用户此刻真正
  /// 看得见的那块;再除以 imageRect 自身尺寸得 0~1 比例 —— 飞行体拿它当 src
  /// 窗口起点,无需知道任何像素尺寸或缩放倍率。
  ///
  /// 画面完全落在视口内(未被裁切)时返回 null:此时可见即完整图,飞行体
  /// 维持原有口径。
  @visibleForTesting
  static Rect? visibleFractionOf(Rect imageRect, Size viewport) {
    if (imageRect.isEmpty || !imageRect.isFinite) return null;
    final visible = imageRect.intersect(Offset.zero & viewport);
    if (visible.isEmpty || !visible.isFinite) return null;
    final f = Rect.fromLTRB(
      (visible.left - imageRect.left) / imageRect.width,
      (visible.top - imageRect.top) / imageRect.height,
      (visible.right - imageRect.left) / imageRect.width,
      (visible.bottom - imageRect.top) / imageRect.height,
    );
    // 几乎就是完整图 ⇒ 没被裁切,不必插值
    const eps = 0.01;
    if (f.left <= eps &&
        f.top <= eps &&
        f.right >= 1 - eps &&
        f.bottom >= 1 - eps) {
      return null;
    }
    return f;
  }

  /// 可见矩形是否已偏离 contain 基线(= 用户真的缩放/平移过)。
  /// 容差 1px:浮点与像素对齐带来的微差不算偏离。
  static bool _isDisplacedFromBaseline(Rect? rect, Rect? baseline) {
    if (rect == null || rect.isEmpty || !rect.isFinite) return false;
    // 拿不到基线时保守处理:不发布,退回框架默认几何(旧行为)
    if (baseline == null || baseline.isEmpty || !baseline.isFinite) {
      return false;
    }
    const tolerance = 1.0;
    return (rect.left - baseline.left).abs() > tolerance ||
        (rect.top - baseline.top).abs() > tolerance ||
        (rect.width - baseline.width).abs() > tolerance ||
        (rect.height - baseline.height).abs() > tolerance;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // 打开途中关闭、替换路由也必须放行共享图片流的其他消费者。
    if (!_opening.isCompleted) _opening.complete();
    _desktopIdleTimer?.cancel();
    _passiveOcrTimer?.cancel();
    _observedGestureController?.removeListener(_onActiveGestureChanged);
    _dismissOffset.dispose();
    _showUI.dispose();
    _alwaysShowChrome.dispose();
    _useLightStatusBar.dispose();
    _zoomScale.dispose();
    _liveOverlayMode.dispose();
    _thumbScrollController?.dispose();
    _naturalSizeNotifier.dispose();
    _savingPages.dispose();
    _sharingPage.dispose();
    _isEditing.dispose();
    _toolCancellation.cancel();
    _predecodeDelay?.cancel();
    _predecoder.dispose();
    HeroVisibilityController.instance.setExitFlightRect(null);
    _route?.animation?.removeStatusListener(_onRouteAnimationStatus);
    _route?.animation?.removeListener(_syncStatusBarBrightness);
    _navUserGesture?.removeListener(_onNavUserGestureChanged);
    _dynamicContentLease.release();
    HeroVisibilityController.instance.clear();
    _activeHeroPage.dispose();
    _galleryPageController?.dispose();
    for (final region in _regions.values) {
      region.dispose();
    }
    for (final controller in _gestureControllers.values) {
      controller.dispose();
    }
    _restoreSystemUI();
    disposeDoubleTapZoom();
    super.dispose();
  }

  void _toggleUI() {
    _desktopIdleTimer?.cancel();
    _showUI.value = !_showUI.value;
    _updateSystemUI();
  }

  void _armDesktopIdleTimer() {
    _desktopIdleTimer?.cancel();
    _desktopIdleTimer = null;
    if (!PlatformUtils.isDesktop || _pointerOnChrome) return;
    _desktopIdleTimer = Timer(const Duration(milliseconds: 2200), () {
      _desktopIdleTimer = null;
      if (!mounted || _pointerOnChrome) return;
      if (_liveOverlayKey.currentState?.hasSelection ?? false) return;
      if (_showUI.value) {
        _showUI.value = false;
        _updateSystemUI();
      }
    });
  }

  void _setPointerOnChrome(bool hovering) {
    _pointerOnChrome = hovering;
    if (hovering) {
      _desktopIdleTimer?.cancel();
      _desktopIdleTimer = null;
    } else {
      _armDesktopIdleTimer();
    }
  }

  void _goToPage(int target) {
    final images = widget.galleryImages;
    if (images == null || images.length <= 1) return;
    final clamped = target.clamp(0, images.length - 1);
    if (clamped == currentIndex) return;
    _ensureGalleryPageController.animateToPage(
      clamped,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  // 缩略图可一次跨越多页，直接落在目标页，避免依次加载途经的原图。
  void _jumpToGalleryPage(int target) {
    final controller = _galleryPageController;
    if (target != currentIndex && controller != null && controller.hasClients) {
      controller.jumpToPage(target);
    }
  }

  ImageGestureController? get _activeGestureController =>
      _gestureControllers[_usesMemory ? 0 : currentIndex];

  void _stepZoom(double delta) {
    final controller = _activeGestureController;
    if (controller == null) return;
    final current = controller.details?.totalScale ?? 1.0;
    final next = (current + delta).clamp(1.0, controller.config.maxScale);
    controller.zoomTo(next);
  }

  void _resetZoom() {
    _activeGestureController?.zoomTo(1.0);
  }

  int get _activePageIndex => _usesMemory ? 0 : currentIndex;

  int _rotationForPage(int index) => ((_pageRotations[index] ?? 0) % 4 + 4) % 4;

  void _syncNaturalSizeNotifier(Size? size) {
    if (_naturalSizeNotifier.value == size) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final latest = _pageNaturalSizes[_activePageIndex];
        if (_naturalSizeNotifier.value != latest) {
          _naturalSizeNotifier.value = latest;
        }
      });
    } else {
      _naturalSizeNotifier.value = size;
    }
  }

  void _imageReady(int index, ImageInfo info, {String? url}) {
    final size = Size(info.image.width.toDouble(), info.image.height.toDouble());
    if (url != null) cacheImageSize(url, size);
    _imageSizeReady(index, size, url: url);
  }

  void _imageSizeReady(int index, Size size, {String? url}) {
    _recordNaturalSize(index, size);
    if (widget.livePhotos.containsKey(url)) return;

    // 超长截图即使没有被降采样，也要能双击放大到屏幕宽度。
    final controller = _gestureControllers[index]!;
    final view = View.of(context);
    final screen = view.physicalSize;
    final fit = applyBoxFit(BoxFit.contain, size, screen).destination;
    final fill = (screen.width / fit.width).clamp(1.0, 32.0);
    if (fill > controller.config.maxScale) {
      controller.config = _viewerConfig(controller.config.inPageView, fill);
    }
    if (widget._prepared != null ||
        size.longestSide < _viewerMaxDimension - 1) {
      return;
    }
    final bytes = _memoryImage?.bytes;
    _regions.putIfAbsent(
      index,
      () => _ViewerRegion(
        controller,
        size,
        view.devicePixelRatio,
        url == null
            ? () async => bytes
            : () => BlobImageCache.read(BlobImageCache.originalBucket, url),
      ),
    );
  }

  void _zoomImage(DoubleTapTarget state, int index, {String? url}) {
    final maxScale = _gestureControllers[index]!.config.maxScale;
    final large = _regions.containsKey(index) || maxScale > _defaultMaxScale;
    handleDoubleTapZoom(
      state,
      imageUrl: url,
      imageSize: large ? _pageNaturalSizes[index] : null,
      maxZoomScale: large ? maxScale : 4,
    );
  }

  void _recordNaturalSize(int pageIndex, Size size) {
    if (size.isEmpty) return;
    final prev = _pageNaturalSizes[pageIndex];
    if (prev == size) return;
    _pageNaturalSizes[pageIndex] = size;
    if (PlatformUtils.isDesktop && mounted && pageIndex == _activePageIndex) {
      _syncNaturalSizeNotifier(size);
    }
  }

  bool _hasPreferencesProvider() {
    try {
      ref.read(sharedPreferencesProvider);
      return true;
    } catch (_) {
      return false;
    }
  }

  bool _readDirectTextSelect() {
    if (!_hasPreferencesProvider()) return false;
    return ref.read(preferencesProvider).imageDirectTextSelect;
  }

  AppLocalizations _l10n(BuildContext context) {
    try {
      return context.l10n;
    } catch (_) {
      return t;
    }
  }

  void _rotateBy(int delta) {
    final pageIdx = _activePageIndex;
    final nextTurns = (_rotationForPage(pageIdx) + delta) % 4;
    final normalized = (nextTurns + 4) % 4;
    _activeGestureController?.reset();
    setState(() {
      _pageRotations[pageIdx] = normalized;
      if (normalized != 0 && _liveOverlayMode.value != null) {
        _liveOverlayMode.value = null;
        _liveOverlayTap = null;
        _liveOverlayTapMissed = null;
      }
      if (normalized != 0) {
        _passiveOcrArmed = false;
      }
    });
    _schedulePassiveOcrIfNeeded();
  }

  void _toggleActualSize() {
    final controller = _activeGestureController;
    if (controller == null) return;
    final details = controller.details;
    final rawDest = details?.rawDestinationRect;
    final currentScale = details?.totalScale ?? 1.0;
    final natural = _pageNaturalSizes[_activePageIndex];
    if (rawDest == null || rawDest.isEmpty || natural == null || natural.isEmpty) {
      controller.zoomTo(currentScale > 1.1 ? 1.0 : 2.0);
      return;
    }
    final oddTurn = _rotationForPage(_activePageIndex).isOdd;
    final effW = oddTurn ? natural.height : natural.width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final physicalOneToOne = (effW / dpr) / rawDest.width;
    final logicalOneToOne = effW / rawDest.width;
    final target = (physicalOneToOne > 1.05 ? physicalOneToOne : logicalOneToOne)
        .clamp(1.0, controller.config.maxScale);
    if ((currentScale - target).abs() < 0.08 || target <= 1.05) {
      _resetZoom();
    } else {
      controller.zoomTo(target);
    }
  }

  void _zoomToFitWidth() {
    final controller = _activeGestureController;
    final details = controller?.details;
    final rawDest = details?.rawDestinationRect;
    final layoutRect = details?.layoutRect;
    if (controller == null ||
        rawDest == null ||
        rawDest.isEmpty ||
        layoutRect == null ||
        layoutRect.isEmpty) {
      return;
    }
    final currentScale = details?.totalScale ?? 1.0;
    final target = (layoutRect.width / rawDest.width).clamp(
      1.0,
      controller.config.maxScale,
    );
    if ((currentScale - target).abs() < 0.08 || target <= 1.05) {
      _resetZoom();
    } else {
      // 长图适配宽度时锚定到顶部，方便从头阅读。
      controller.zoomTo(
        target,
        focalPoint: Offset(layoutRect.center.dx, rawDest.top),
      );
    }
  }

  static double _thumbnailOffset(num index, double viewport, double maxExtent) =>
      (_thumbInset + (index + 0.5) * _thumbExtent - viewport / 2)
          .clamp(0.0, maxExtent);

  void _scrollThumbnailTo(int index) {
    final controller = _thumbScrollController;
    if (controller == null || !controller.hasClients) return;
    final position = controller.position;
    final target = _thumbnailOffset(
      index,
      position.viewportDimension,
      position.maxScrollExtent,
    );
    controller.animateTo(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  /// 计算当前图片在 `_desktopCanvasKey` 局部坐标系中的实际渲染矩形。
  ///
  /// 注意：`RenderRawGestureImage` 的 `destinationRect` 与 `layoutRect` 均处于其
  /// 所在 `RepaintBoundary` 坐标系（桌面端顶栏在画布上方时 `layoutRect.topLeft`
  /// 可能非零），必须平移 `-layoutRect.topLeft` 才能与画布局部坐标对齐。
  Rect? _desktopRenderedImageRect(Size canvasSize) {
    final ctrlDetails = _activeGestureController?.details;
    final turns = _rotationForPage(_activePageIndex);
    if (turns == 0 && ctrlDetails != null) {
      final rawDest =
          ctrlDetails.destinationRect ?? ctrlDetails.rawDestinationRect;
      if (rawDest != null && !rawDest.isEmpty) {
        final layout = ctrlDetails.layoutRect;
        return (layout != null && !layout.isEmpty)
            ? rawDest.shift(-layout.topLeft)
            : rawDest;
      }
    }

    final natural = _pageNaturalSizes[_activePageIndex];
    if (natural != null && !natural.isEmpty) {
      final orientedSize = turns.isOdd
          ? Size(natural.height, natural.width)
          : natural;
      final fitted = applyBoxFit(BoxFit.contain, orientedSize, canvasSize);
      final scale = ctrlDetails?.totalScale ?? 1.0;
      return Rect.fromCenter(
        center: canvasSize.center(Offset.zero),
        width: fitted.destination.width * scale,
        height: fitted.destination.height * scale,
      );
    }
    return null;
  }

  bool _isPointInsideDesktopImage(Offset globalPosition) {
    final canvasRo = _desktopCanvasKey.currentContext?.findRenderObject();
    if (canvasRo is! RenderBox || !canvasRo.hasSize) return false;
    final local = canvasRo.globalToLocal(globalPosition);
    final renderedRect = _desktopRenderedImageRect(canvasRo.size);
    return renderedRect != null &&
        !renderedRect.isEmpty &&
        renderedRect.contains(local);
  }

  void _handleDesktopCanvasPointerDown(PointerDownEvent event) {
    _desktopActivePointers.add(event.pointer);
    // 原始指针监听不参与按钮的手势竞争；重试点击不能同时触发暗幕退出。
    final retry = _memoryRetryKey.currentContext?.findRenderObject();
    final onRetry = retry is RenderBox && retry.hasSize &&
        (Offset.zero & retry.size).contains(retry.globalToLocal(event.position));
    if (_desktopActivePointers.length > 1 || onRetry) {
      _desktopBackdropPointer = null;
      _desktopBackdropDownGlobal = null;
      return;
    }
    // 仅主按钮（左键/触控）触发空白暗幕关闭；右键保留给上下文菜单。
    if (event.kind == PointerDeviceKind.mouse &&
        (event.buttons & kPrimaryButton) == 0) {
      _desktopBackdropPointer = null;
      _desktopBackdropDownGlobal = null;
      return;
    }
    if (_isPointInsideDesktopImage(event.position)) {
      _desktopBackdropPointer = null;
      _desktopBackdropDownGlobal = null;
      return;
    }
    _desktopBackdropPointer = event.pointer;
    _desktopBackdropDownGlobal = event.position;
  }

  void _handleDesktopCanvasPointerMove(PointerMoveEvent event) {
    if (event.pointer != _desktopBackdropPointer) return;
    final down = _desktopBackdropDownGlobal;
    if (down == null || (event.position - down).distance > 8.0) {
      _desktopBackdropPointer = null;
      _desktopBackdropDownGlobal = null;
    }
  }

  void _handleDesktopCanvasPointerUp(PointerUpEvent event) {
    _desktopActivePointers.remove(event.pointer);
    if (event.pointer != _desktopBackdropPointer) return;
    final down = _desktopBackdropDownGlobal;
    _desktopBackdropPointer = null;
    _desktopBackdropDownGlobal = null;
    if (down == null || (event.position - down).distance > 8.0) return;
    if (_isPointInsideDesktopImage(event.position)) return;
    if (_liveOverlayKey.currentState?.clearSelectionIfAny() ?? false) return;
    if (_liveOverlayMode.value != null) return;
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) {
      Navigator.of(context).pop();
    }
  }

  void _handleDesktopCanvasPointerCancel(PointerCancelEvent event) {
    _desktopActivePointers.remove(event.pointer);
    if (event.pointer == _desktopBackdropPointer) {
      _desktopBackdropPointer = null;
      _desktopBackdropDownGlobal = null;
    }
  }

  Future<void> _copyActiveContent() async {
    if (await (_liveOverlayKey.currentState?.copySelectionIfAny() ??
        Future.value(false))) {
      return;
    }
    if (_usesMemory) {
      await _copyMemoryImage();
      return;
    }
    try {
      final bytes = await BlobImageCache.fetch(
        BlobImageCache.originalBucket,
        _currentImageUrl,
      );
      if (bytes.isEmpty) return;
      final clipboard = SystemClipboard.instance;
      if (clipboard == null) return;
      final item = DataWriterItem()..add(Formats.png(bytes));
      await clipboard.write([item]);
      if (mounted) ToastService.showSuccess(S.current.image_copied);
    } catch (_) {
      if (mounted) ToastService.showError(S.current.image_copyFailed);
    }
  }

  void _handleEscapeAction() {
    if (_liveOverlayKey.currentState?.clearSelectionIfAny() ?? false) return;
    if (_liveOverlayMode.value != null) {
      _closeLiveOverlay();
      return;
    }
    Navigator.of(context).pop();
  }

  /// 显示图片长按菜单（不含「查看大图」，因为已在查看页内）
  void _showContextMenu(
    BuildContext context, {
    Offset? position,
    Widget? sheetFooter,
  }) {
    if (_isEditing.value) return;
    ImageContextMenu.show(
      context: context,
      imageUrl: _currentImageUrl,
      showViewFullImage: false,
      fileName: _currentFilename,
      position: position,
      onClose: () => Navigator.of(context).pop(),
      onEdit: _isEditing.value ? null : _editCurrentImage,
      onRecognize: _recognizeText,
      onTranslate: _translateImage,
      sheetFooter: sheetFooter,
      editHint: _currentImageMayBeAnimated
          ? S.current.imageViewer_editFrameHint
          : null,
      editLabel: widget.onReply == null
          ? S.current.imageUpload_editImage
          : S.current.imageViewer_editReply,
    );
  }

  void _updateSystemUI() {
    if (_showUI.value) {
      _restoreSystemUI();
    } else {
      // 用 immersiveSticky 而非 manual+overlays:[]。
      // Android 15+ 默认 edge-to-edge，manual 模式会被系统忽略导致隐藏后
      // 无法恢复。immersiveSticky 是专为 fullscreen 设计的模式，Android 15+
      // 仍正常工作，且边缘上滑可临时显示 system bars。
      _systemUiHidden = true;
      ImmersiveInsetsHold.begin(MediaQuery.of(context));
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
  }

  Future<void> _restoreSystemUI() async {
    // 未进入沉浸模式，或已在退场起点恢复时，不再切换系统栏模式。
    // 多余的 manual → edgeToEdge 切换也会触发安全区变化；普通查看时
    // 没有启用安全区冻结，会让底下的聊天输入栏在 dispose 后上下跳动。
    if (!_systemUiHidden) return;
    _systemUiHidden = false;
    ImmersiveInsetsHold.release();
    // Flutter 3.41+ 引擎在 setSystemChromeEnabledSystemUIMode 的 EDGE_TO_EDGE
    // 分支不清除前一个模式（immersiveSticky）设的 SYSTEM_UI_FLAG_FULLSCREEN
    // 和 SYSTEM_UI_FLAG_HIDE_NAVIGATION，导致直接切 edgeToEdge 不能恢复 bars。
    //
    // 解决：先走 manual+all overlays 路径（对应 setSystemChromeEnabledSystemUIOverlays），
    // 该路径会显式清除上述 immersive flags 并显示 bars；然后再切回 edgeToEdge
    // 恢复全局 edge-to-edge 布局。
    await SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.manual,
      overlays: SystemUiOverlay.values,
    );
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  /// Hero 首帧在 offstage 下测量，动画值会暂时为 1，不能据此提前解码。
  void _finishOpening() {
    if (!mounted || _opening.isCompleted || _route?.offstage == true) return;
    final animation = _route?.animation;
    if (animation != null && !animation.isCompleted) return;
    _opening.complete();
    if (_route?.isCurrent == true) _preloadAdjacentImages();
  }

  /// 预加载相邻图片
  void _preloadAdjacentImages() {
    if (_usesMemory || !_opening.isCompleted) return;
    _scheduleAdjacentPredecode();
    final images = widget.galleryImages;
    if (images == null || images.length <= 1) return;

    final preloadUrls = <String>[];
    // 预加载前一张和后一张
    if (currentIndex > 0) {
      preloadUrls.add(images[currentIndex - 1]);
    }
    if (currentIndex < images.length - 1) {
      preloadUrls.add(images[currentIndex + 1]);
    }
    for (final url in preloadUrls) {
      if (DiscourseSvgView.isKnownSvg(url)) continue;
      unawaited(BlobImageCache.precache(BlobImageCache.originalBucket, url));
    }
  }

  void _cancelPredecode() {
    _predecodeDelay?.cancel();
    _predecoder.cancel();
  }

  @override
  void didHaveMemoryPressure() {
    _predecodePaused = true;
    _cancelPredecode();
  }

  void _scheduleAdjacentPredecode() {
    _cancelPredecode();
    if (_usesMemory || !_opening.isCompleted) return;
    final images = widget.galleryImages;
    if (_predecodePaused ||
        images == null ||
        _route?.isCurrent != true ||
        _route?.animation?.status != AnimationStatus.completed) {
      return;
    }
    final next = currentIndex + _pageDirection;
    if (next < 0 || next >= images.length) return;
    if (DiscourseSvgView.isKnownSvg(images[next])) return;
    // 转场结束、翻页停稳后再解码，快速连续翻页只保留最终方向的一张。
    _predecodeDelay = Timer(const Duration(milliseconds: 300), () {
      if (!mounted || _route?.isCurrent != true) return;
      final controller = _galleryPageController;
      if (controller != null &&
          controller.hasClients &&
          controller.position.isScrollingNotifier.value) {
        _scheduleAdjacentPredecode();
        return;
      }
      final provider = _clampedViewerProvider(
        images[next],
        priority: DownloadPriority.normal,
      );
      // 自定义动图/AVIF 解码器不参加静态图预解码。
      final source = provider.imageProvider;
      if (source is! BlobImageProvider) return;
      unawaited(
        _predecoder.prefetch(
          provider: provider,
          loadBytes: () => BlobImageCache.fetch(source.bucket, source.url),
          configuration: createLocalImageConfiguration(context),
        ),
      );
    });
  }

  /// 获取当前显示的图片 URL
  String get _currentImageUrl {
    final images = widget.galleryImages ?? [widget.imageUrl!];
    return images[currentIndex];
  }

  /// 获取当前图片的文件名
  String? get _currentFilename {
    final filenames = widget.filenames;
    if (filenames == null) return null;
    if (currentIndex < filenames.length) return filenames[currentIndex];
    return null;
  }

  Future<Uint8List> _loadOriginal(String? url, CancelToken token) async {
    final bytes = await (_usesMemory
        ? (_memoryImage?.readBytes() ?? (throw StateError('图片尚未加载')))
        : BlobImageCache.fetch(
            BlobImageCache.originalBucket,
            url!,
            cancellation: token,
          ));
    if (token.isCancelled) throw token.cancelError!;
    return bytes;
  }

  Future<Uint8List> _loadOcrImage(String? url, CancelToken token) async =>
      ImageToolBytes.ocrBytes(await _loadOriginal(url, token));

  /// 直接选字是可选能力。模型目录或平台服务暂不可用时保留正常的看图交互。
  Future<bool> _canSelectImageText() async {
    try {
      return await isOcrReady(ref);
    } catch (_) {
      return false;
    }
  }

  void _schedulePassiveOcrIfNeeded() {
    _passiveOcrTimer?.cancel();
    _passiveOcrTimer = null;
    if (!PlatformUtils.isDesktop) return;
    if (!_imageToolsAvailable ||
        _liveOverlayMode.value != null ||
        _currentImageMayBeAnimated ||
        _rotationForPage(_activePageIndex) != 0 ||
        !_readDirectTextSelect()) {
      if (_passiveOcrArmed && mounted) {
        setState(() => _passiveOcrArmed = false);
      }
      return;
    }
    final targetPage = currentIndex;
    _passiveOcrTimer = Timer(const Duration(milliseconds: 260), () async {
      _passiveOcrTimer = null;
      if (!mounted ||
          !_imageToolsAvailable ||
          targetPage != currentIndex ||
          _liveOverlayMode.value != null ||
          _currentImageMayBeAnimated ||
          _rotationForPage(_activePageIndex) != 0 ||
          !_readDirectTextSelect()) {
        return;
      }
      final ready = await _canSelectImageText();
      if (!mounted ||
          !ready ||
          targetPage != currentIndex ||
          _liveOverlayMode.value != null ||
          _rotationForPage(_activePageIndex) != 0 ||
          !_readDirectTextSelect()) {
        return;
      }
      setState(() => _passiveOcrArmed = true);
    });
  }

  Future<void> _handleImageLongPress(
    BuildContext context,
    Offset globalPosition, {
    required bool isMemory,
  }) async {
    if (!_imageToolsAvailable) return;
    final targetPage = currentIndex;
    _imageLongPressSelecting = false;
    void openMenu() {
      if (!mounted ||
          !context.mounted ||
          currentIndex != targetPage ||
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      _imageLongPressSelecting = false;
      if (isMemory) {
        _showBytesContextMenu(context);
      } else {
        _showContextMenu(context);
      }
    }

    // 适屏留白不可能命中文字，不必等识字模型和原图就绪。
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      final image = _activeGestureController?.imageRectIn(box);
      if (image != null && !image.contains(box.globalToLocal(globalPosition))) {
        openMenu();
        return;
      }
    }

    if (!PlatformUtils.isDesktop &&
        _liveOverlayMode.value == ImageLiveOverlayMode.liveText &&
        (_liveOverlayKey.currentState?.selectTextAt(globalPosition) ?? false)) {
      _imageLongPressSelecting = true;
      return;
    }

    if (PlatformUtils.isDesktop ||
        _isEditing.value ||
        _liveOverlayMode.value != null ||
        !_readDirectTextSelect()) {
      openMenu();
      return;
    }

    final ready = await _canSelectImageText();
    if (!mounted ||
        !context.mounted ||
        currentIndex != targetPage ||
        ModalRoute.of(context)?.isCurrent == false ||
        _liveOverlayMode.value != null) {
      return;
    }
    if (!ready) {
      openMenu();
      return;
    }

    HapticFeedback.mediumImpact();
    _imageLongPressSelecting = true;
    _openLiveOverlay(
      ImageLiveOverlayMode.liveText,
      tapPosition: globalPosition,
      onTapMissed: openMenu,
    );
  }

  void _openLiveOverlay(
    ImageLiveOverlayMode mode, {
    Offset? tapPosition,
    VoidCallback? onTapMissed,
  }) {
    if (!_imageToolsAvailable) return;
    _passiveOcrTimer?.cancel();
    final pageIdx = _activePageIndex;
    setState(() {
      if (_liveOverlayMode.value == mode &&
          _liveOverlayPage == currentIndex &&
          tapPosition == null) {
        _liveOverlayMode.value = null;
        _liveOverlayTap = null;
        _liveOverlayTapMissed = null;
      } else {
        if (_rotationForPage(pageIdx) != 0) {
          _pageRotations[pageIdx] = 0;
          _activeGestureController?.reset();
        }
        _liveOverlayPage = currentIndex;
        _liveOverlayTap = tapPosition;
        _liveOverlayTapMissed = onTapMissed;
        _liveOverlayMode.value = mode;
      }
    });
    if (_liveOverlayMode.value == null) {
      _schedulePassiveOcrIfNeeded();
    }
  }

  void _closeLiveOverlay() {
    if (_liveOverlayMode.value == null) return;
    setState(() {
      _liveOverlayMode.value = null;
      _liveOverlayTap = null;
      _liveOverlayTapMissed = null;
    });
    _schedulePassiveOcrIfNeeded();
  }

  void _recognizeText() => _openLiveOverlay(ImageLiveOverlayMode.liveText);

  void _translateImage() => _openLiveOverlay(ImageLiveOverlayMode.translate);

  void _onImageLongPressMoveUpdate(LongPressMoveUpdateDetails details) {
    if (!_imageLongPressSelecting) return;
    _liveOverlayKey.currentState?.updateLongPressSelection(
      details.globalPosition,
    );
  }

  void _onImageLongPressEnd() {
    _imageLongPressSelecting = false;
    _liveOverlayKey.currentState?.endLongPressSelection();
  }

  Future<void> _editCurrentImage() async {
    if (_isEditing.value) return;
    _isEditing.value = true;
    final url = _usesMemory ? null : _currentImageUrl;
    Directory? temporary;
    try {
      Uint8List? edited = _pendingReplySource == url
          ? _pendingReplyImage
          : null;
      if (edited == null) {
        final bytes = await _loadOriginal(url, _toolCancellation);
        if (!mounted) return;
        edited = await showAppImageEditor(context, bytes: bytes);
      }
      if (!mounted || edited == null) return;
      if (widget.onReply == null) {
        await ImageSaveUtils.saveBytes(
          edited,
          fileName: 'edited_${DateTime.now().millisecondsSinceEpoch}.png',
        );
        return;
      }
      // 上传失败保留编辑结果，重试不会丢失已经完成的标注。
      _pendingReplyImage = edited;
      _pendingReplySource = url;
      temporary = await (await getTemporaryDirectory()).createTemp(
        'fluxdo_image_reply_',
      );
      final file = await File(p.join(temporary.path, 'edited.png'))
          .writeAsBytes(edited);
      if (!mounted) return;
      final upload = await ref
          .read(discourseServiceProvider)
          .uploadImage(file.path, cancelToken: _toolCancellation);
      if (!mounted) return;
      _pendingReplyImage = null;
      widget.onReply!(upload.toMarkdown());
    } catch (_) {
      if (mounted) {
        ToastService.showError(
          _pendingReplyImage == null
              ? S.current.imageViewer_editFailed
              : S.current.imageViewer_replyUploadFailed,
        );
      }
    } finally {
      try {
        if (temporary != null) {
          final file = File(p.join(temporary.path, 'edited.png'));
          if (await file.exists()) await file.delete();
          await temporary.delete();
        }
      } catch (error) {
        debugPrint('[ImageViewer] 清理编辑图片临时文件失败 $error');
      }
      if (mounted) _isEditing.value = false;
    }
  }

  /// 保存当前图片（移动端进相册、桌面端另存为文件）
  Future<void> _saveCurrentImage() async {
    if (_isSaving) return;
    final index = currentIndex;
    final imageUrl = _currentImageUrl;
    final filename = _currentFilename;
    _savingPages.value = {..._savingPages.value, index};

    try {
      // 使用缓存管理器获取图片字节（优先从缓存读取）
      final Uint8List imageBytes = await BlobImageCache.fetch(
        BlobImageCache.originalBucket,
        imageUrl,
      );

      if (imageBytes.isEmpty) {
        throw Exception(S.current.image_fetchFailed);
      }

      // 命名与分享同口径（原始文件名优先，回退时间戳）；
      // 落点与提示由 ImageSaveUtils 按平台统一处理。
      final ext = BlobImageCache.httpUrlExtension(imageUrl);
      final name =
          ShareUtils.safeFileBaseName(filename) ??
          'fluxdo_${DateTime.now().millisecondsSinceEpoch}';
      await ImageSaveUtils.saveBytes(
        imageBytes,
        fileName: '$name.$ext',
        galleryPosition: () =>
            mounted && currentIndex != index ? index + 1 : null,
      );
    } catch (e) {
      debugPrint('Save image error: $e');
      if (mounted) {
        ToastService.showError(
          index == currentIndex || PlatformUtils.isDesktop
              ? S.current.imageViewer_saveFailedRetry
              : S.current.imageViewer_gallerySaveFailed(index + 1),
        );
      }
    } finally {
      if (mounted) {
        _savingPages.value = {..._savingPages.value}..remove(index);
      }
    }
  }

  /// 保存内存图片（移动端进相册、桌面端另存为文件）
  Future<void> _saveMemoryImage() async {
    final image = _memoryImage;
    if (_isSaving || image == null) return;
    _savingPages.value = {currentIndex};
    try {
      await ImageSaveUtils.saveBytes(
        await image.readBytes(),
        fileName:
            'fluxdo_${DateTime.now().millisecondsSinceEpoch}.${image.extension}',
      );
    } catch (e) {
      debugPrint('[ImageViewerPage] saveMemoryImage error: $e');
      if (mounted) ToastService.showError(S.current.share_saveFailed);
    } finally {
      if (mounted) _savingPages.value = const {};
    }
  }

  /// 复制内存图片到剪贴板
  Future<void> _copyMemoryImage() async {
    final image = _memoryImage;
    if (image == null) return;
    try {
      final clipboard = SystemClipboard.instance;
      if (clipboard == null) {
        ToastService.showError(S.current.common_clipboardUnavailable);
        return;
      }
      final item = DataWriterItem();
      item.add(Formats.png(await image.clipboardPng()));
      if (!mounted) return;
      await clipboard.write([item]);
      if (mounted) ToastService.showSuccess(S.current.image_copied);
    } catch (e) {
      debugPrint('[ImageViewerPage] copyMemoryImage error: $e');
      if (mounted) ToastService.showError(S.current.image_copyFailed);
    }
  }

  /// 分享内存图片
  Future<void> _shareMemoryImage() async {
    final image = _memoryImage;
    if (image == null || _sharingPage.value != null) return;
    _sharingPage.value = currentIndex;
    try {
      final bytes = await image.readBytes();
      if (!mounted) return;
      final file = await ShareUtils.createOutboxFile(
        'fluxdo_${DateTime.now().millisecondsSinceEpoch}.${image.extension}',
      );
      await file.writeAsBytes(bytes);
      if (!mounted) return;
      await ShareUtils.shareFile(
        XFile(file.path, mimeType: ShareUtils.imageMimeType(image.extension)),
      );
    } catch (e) {
      debugPrint('[ImageViewerPage] shareMemoryImage error: $e');
      if (mounted) ToastService.showError(S.current.common_shareFailed);
    } finally {
      if (mounted) _sharingPage.value = null;
    }
  }

  /// 内存图片的长按 / 右键菜单（编辑 / 识别文字 / 保存 / 复制 / 分享）
  void _showBytesContextMenu(
    BuildContext context, {
    Offset? position,
    Widget? sheetFooter,
  }) {
    if (_memoryImage == null) return;

    if (PlatformUtils.isDesktop && position != null) {
      final overlayRenderObject = Overlay.of(context).context
          .findRenderObject();
      if (overlayRenderObject is RenderBox && overlayRenderObject.hasSize) {
        final relativeRect = RelativeRect.fromRect(
          position & Size.zero,
          Offset.zero & overlayRenderObject.size,
        );
        showFluxMenu<String>(
          context: context,
          position: relativeRect,
          items: [
            if (!_isEditing.value)
              FluxMenuItem(
                value: 'edit',
                child: _BytesMenuRow(
                  icon: AppIcons.compose,
                  label: S.current.imageUpload_editImage,
                ),
              ),
            FluxMenuItem(
              value: 'recognize',
              child: _BytesMenuRow(
                icon: AppIcons.scanText,
                label: S.current.imageViewer_recognizeText,
              ),
            ),
            FluxMenuItem(
              value: 'translate',
              child: _BytesMenuRow(
                icon: AppIcons.translate,
                label: S.current.imageViewer_translateImage,
              ),
            ),
            const FluxMenuDivider(),
            FluxMenuItem(
              value: 'save',
              child: _BytesMenuRow(
                icon: AppIcons.download,
                label: ImageSaveUtils.actionLabel,
              ),
            ),
            FluxMenuItem(
              value: 'copy',
              child: _BytesMenuRow(
                icon: AppIcons.copy,
                label: S.current.image_copyImage,
              ),
            ),
            // Linux 上 share_plus 不支持分享文件,隐藏该项
            if (ShareUtils.canShareFiles)
              FluxMenuItem(
                value: 'share',
                child: _BytesMenuRow(
                  icon: AppIcons.share,
                  label: S.current.common_shareImage,
                ),
              ),
          ],
        ).then((value) {
          switch (value) {
            case 'edit':
              _editCurrentImage();
            case 'recognize':
              _recognizeText();
            case 'translate':
              _translateImage();
            case 'save':
              _saveMemoryImage();
            case 'copy':
              _copyMemoryImage();
            case 'share':
              _shareMemoryImage();
          }
        });
        return;
      }
    }

    AppBottomSheet.show(
      context: context,
      contentPadding: EdgeInsets.zero,
      builder: (ctx) {
        return ListView(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          children: [
            if (!_isEditing.value)
              FluxListRow(
                leading: AppIcon(AppIcons.compose),
                title: Text(S.current.imageUpload_editImage),
                subtitle: _currentImageMayBeAnimated
                    ? Text(S.current.imageViewer_editFrameHint)
                    : null,
                onTap: () {
                  Navigator.pop(ctx);
                  _editCurrentImage();
                },
              ),
            FluxListRow(
              leading: AppIcon(AppIcons.scanText),
              title: Text(S.current.imageViewer_recognizeText),
              onTap: () {
                Navigator.pop(ctx);
                _recognizeText();
              },
            ),
            FluxListRow(
              leading: AppIcon(AppIcons.translate),
              title: Text(S.current.imageViewer_translateImage),
              onTap: () {
                Navigator.pop(ctx);
                _translateImage();
              },
            ),
            FluxListRow(
              leading: AppIcon(AppIcons.download),
              title: Text(ImageSaveUtils.actionLabel),
              onTap: () {
                Navigator.pop(ctx);
                _saveMemoryImage();
              },
            ),
            FluxListRow(
              leading: AppIcon(AppIcons.copy),
              title: Text(S.current.image_copyImage),
              onTap: () {
                Navigator.pop(ctx);
                _copyMemoryImage();
              },
            ),
            if (ShareUtils.canShareFiles)
              FluxListRow(
                leading: AppIcon(AppIcons.share),
                title: Text(S.current.common_shareImage),
                onTap: () {
                  Navigator.pop(ctx);
                  _shareMemoryImage();
                },
              ),
            ?sheetFooter,
          ],
        );
      },
    );
  }

  /// 分享当前图片
  Future<void> _shareImage() async {
    if (_sharingPage.value != null) return;
    final index = currentIndex;
    final imageUrl = _currentImageUrl;
    final filename = _currentFilename;
    _sharingPage.value = index;

    try {
      // 获取缓存文件（如果不存在会自动下载）
      final file = await BlobImageCache.getFile(
        BlobImageCache.originalBucket,
        imageUrl,
      );

      // 复制为可读文件名的临时文件再分享（缓存文件按 md5 寻址）：
      // 原始文件名(接口/cooked) → URL 末段 → 时间戳,逐级回退。
      await ShareUtils.shareImageFile(
        file,
        ext: BlobImageCache.httpUrlExtension(imageUrl),
        fileName: filename,
        urlHint: imageUrl,
      );
    } catch (e) {
      debugPrint('Share image error: $e');
      if (mounted) {
        ToastService.showError(
          index == currentIndex || PlatformUtils.isDesktop
              ? S.current.common_shareFailed
              : S.current.imageViewer_galleryShareFailed(index + 1),
        );
      }
    } finally {
      if (mounted) {
        _sharingPage.value = null;
      }
    }
  }

  /// 桌面端包裹完整快捷键（Esc 逐层退出、左右方向键切图、+/- / 0 / 1 / W 缩放、R / [ / ] 旋转、Space 对比原图、Cmd/Ctrl+C 复制）。
  Widget _wrapDesktopShortcuts(BuildContext context, Widget child) {
    if (!PlatformUtils.isDesktop) return child;
    return Consumer(
      builder: (context, ref, _) {
        final binding = ref
            .read(shortcutProvider.notifier)
            .getBinding(ShortcutAction.closeOverlay);
        final isMac = Platform.isMacOS;
        return CallbackShortcuts(
          bindings: {
            if (binding != null) binding.activator: _handleEscapeAction,
            const SingleActivator(LogicalKeyboardKey.escape):
                _handleEscapeAction,
            const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                _goToPage(currentIndex - 1),
            const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                _goToPage(currentIndex + 1),
            const SingleActivator(LogicalKeyboardKey.pageUp): () =>
                _goToPage(currentIndex - 1),
            const SingleActivator(LogicalKeyboardKey.pageDown): () =>
                _goToPage(currentIndex + 1),
            const SingleActivator(LogicalKeyboardKey.equal): () =>
                _stepZoom(0.5),
            const SingleActivator(LogicalKeyboardKey.add): () => _stepZoom(0.5),
            const SingleActivator(LogicalKeyboardKey.numpadAdd): () =>
                _stepZoom(0.5),
            const SingleActivator(LogicalKeyboardKey.minus): () =>
                _stepZoom(-0.5),
            const SingleActivator(LogicalKeyboardKey.numpadSubtract): () =>
                _stepZoom(-0.5),
            const SingleActivator(LogicalKeyboardKey.digit0): _resetZoom,
            const SingleActivator(LogicalKeyboardKey.numpad0): _resetZoom,
            const SingleActivator(LogicalKeyboardKey.digit1): _toggleActualSize,
            const SingleActivator(LogicalKeyboardKey.numpad1):
                _toggleActualSize,
            const SingleActivator(LogicalKeyboardKey.digit2): _zoomToFitWidth,
            const SingleActivator(LogicalKeyboardKey.keyW): _zoomToFitWidth,
            const SingleActivator(LogicalKeyboardKey.keyR): () => _rotateBy(1),
            const SingleActivator(LogicalKeyboardKey.keyR, shift: true): () =>
                _rotateBy(-1),
            const SingleActivator(LogicalKeyboardKey.bracketRight): () =>
                _rotateBy(1),
            const SingleActivator(LogicalKeyboardKey.bracketLeft): () =>
                _rotateBy(-1),
            const SingleActivator(LogicalKeyboardKey.space): () =>
                _liveOverlayKey.currentState?.toggleOriginalPeek(),
            SingleActivator(
              LogicalKeyboardKey.keyC,
              meta: isMac,
              control: !isMac,
            ): () => unawaited(_copyActiveContent()),
          },
          child: Focus(autofocus: true, child: child),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasPrefs = _hasPreferencesProvider();
    final directTextSelect = hasPrefs
        ? ref.watch(preferencesProvider.select((p) => p.imageDirectTextSelect))
        : false;
    if (hasPrefs) {
      ref.listen<bool>(
        preferencesProvider.select((p) => p.imageDirectTextSelect),
        (prev, next) {
          if (prev == next) return;
          if (next) {
            _schedulePassiveOcrIfNeeded();
          } else {
            _passiveOcrTimer?.cancel();
            if (_passiveOcrArmed && mounted) {
              setState(() => _passiveOcrArmed = false);
            }
          }
        },
      );
    }
    final hasExplicitOverlay = _liveOverlayMode.value != null;
    final hasPassiveOverlay =
        !hasExplicitOverlay &&
        PlatformUtils.isDesktop &&
        directTextSelect &&
        _passiveOcrArmed &&
        !_currentImageMayBeAnimated &&
        _rotationForPage(_activePageIndex) == 0;

    if (PlatformUtils.isDesktop) {
      return _buildDesktopViewer(
        context,
        hasExplicitOverlay: hasExplicitOverlay,
        hasPassiveOverlay: hasPassiveOverlay,
      );
    }

    // 内存图片模式
    if (_usesMemory) {
      return _wrapDesktopShortcuts(
        context,
        _wrapStatusBarStyle(
          child: ExtendedImageSlidePage(
            slideAxis: SlideAxis.both,
            slideType: SlideType.onlyImage,
            slideEndHandler: (offset, {required state, required details}) =>
                _slideShouldPop(
                  offset,
                  details,
                  state.pageSize,
                  SlideAxis.both,
                ),
            slidePageBackgroundHandler: _slideBackground,
            onSlidingPage: _onSlidingPage,
            child: _viewerScaffold(
              body: Stack(
                children: [
                  GestureDetector(
                    onTap: _toggleUI,
                    onLongPressStart: (details) => unawaited(
                      _handleImageLongPress(
                        context,
                        details.globalPosition,
                        isMemory: true,
                      ),
                    ),
                    onLongPressMoveUpdate: _onImageLongPressMoveUpdate,
                    onLongPressEnd: (_) => _onImageLongPressEnd(),
                    onLongPressCancel: _onImageLongPressEnd,
                    onSecondaryTapUp: (details) => _showBytesContextMenu(
                      context,
                      position: details.globalPosition,
                    ),
                    child: _buildMemoryContent(enableSlideOutPage: true),
                  ),
                  if (hasExplicitOverlay || hasPassiveOverlay)
                    _buildActiveLiveOverlay(passive: hasPassiveOverlay),
                  _buildControls(),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final images = widget.galleryImages ?? [widget.imageUrl!];
    final bool isGallery = images.length > 1;
    final heroTag = isGallery
        ? _getHeroTagForIndex(currentIndex)
        : widget.heroTag;

    // 混合画廊翻到无 Hero 的页时也保留同一个 Overlay 和翻页控制器。
    final hasHero =
        widget.heroTag != null ||
        (isGallery && (widget.heroTags?.isNotEmpty ?? false));
    return _wrapDesktopShortcuts(
      context,
      _wrapStatusBarStyle(
        child: ExtendedImageSlidePage(
          slideAxis: SlideAxis.vertical, // 仅垂直滑动关闭，避免与左右切换图片冲突
          slideType: SlideType.onlyImage,
          slideEndHandler: (offset, {required state, required details}) =>
              _slideShouldPop(
                offset,
                details,
                state.pageSize,
                SlideAxis.vertical,
              ),
          slidePageBackgroundHandler: _slideBackground,
          onSlidingPage: _onSlidingPage,
          child: _viewerScaffold(
            hasHero: hasHero,
            body: Stack(
              children: [
                if (!isGallery)
                  // 单图模式：使用最简结构，避免 PageView 带来的空白/手势问题
                  GestureDetector(
                    onTap: _toggleUI,
                    onLongPressStart: (details) => unawaited(
                      _handleImageLongPress(
                        context,
                        details.globalPosition,
                        isMemory: false,
                      ),
                    ),
                    onLongPressMoveUpdate: _onImageLongPressMoveUpdate,
                    onLongPressEnd: (_) => _onImageLongPressEnd(),
                    onLongPressCancel: _onImageLongPressEnd,
                    onSecondaryTapUp: (details) => _showContextMenu(
                      context,
                      position: details.globalPosition,
                    ),
                    child: _buildNetworkImage(
                      url: widget.imageUrl!,
                      index: 0,
                      heroTag: widget.heroTag,
                      inPageView: false,
                    ),
                  )
                else
                  // 画廊模式：使用 ExtendedImageGesturePageView 支持滑动切换
                  GestureDetector(
                    onTap: _toggleUI,
                    onLongPressStart: (details) => unawaited(
                      _handleImageLongPress(
                        context,
                        details.globalPosition,
                        isMemory: false,
                      ),
                    ),
                    onLongPressMoveUpdate: _onImageLongPressMoveUpdate,
                    onLongPressEnd: (_) => _onImageLongPressEnd(),
                    onLongPressCancel: _onImageLongPressEnd,
                    onSecondaryTapUp: (details) => _showContextMenu(
                      context,
                      position: details.globalPosition,
                    ),
                    child: ExtendedImageGesturePageView.builder(
                      itemCount: images.length,
                      physics: const BouncingScrollPhysics(),
                      controller: _ensureGalleryPageController,
                      onPageChanged: (index) {
                        // 离场页重置缩放(与旧行为一致:PageView 不缓存
                        // 离屏页,离页即回初始状态)
                        _gestureControllers[currentIndex]?.reset();
                        _pageDirection = index >= currentIndex ? 1 : -1;
                        _passiveOcrTimer?.cancel();
                        setState(() {
                          currentIndex = index;
                          _passiveOcrArmed = false;
                          if (_liveOverlayMode.value != null) {
                            _liveOverlayMode.value = null;
                            _liveOverlayTap = null;
                            _liveOverlayTapMissed = null;
                          }
                        });
                        _schedulePassiveOcrIfNeeded();
                        _activeHeroPage.value = index;
                        // 更新底层页面应该隐藏的图片
                        final newTag = _getHeroTagForIndex(index);
                        HeroVisibilityController.instance.setHiddenTag(newTag);
                        // 预滚:把源页对应缩略图滚进可视区(黑底全不透明,
                        // 底下滚动无感),保证之后任意 pop 路径 Hero 都能
                        // 飞回当前这张的原位
                        if (newTag != null) {
                          unawaited(
                            HeroVisibilityController.instance
                                .ensureSourceVisible(newTag),
                          );
                        }
                        // 预加载相邻图片
                        _preloadAdjacentImages();
                      },
                      itemBuilder: (context, index) {
                        final url = images[index];

                        // 用 ValueListenableBuilder 监听页码变化
                        // 确保 PageView 缓存的页面在切换时也会重建，移除旧 Hero
                        return ValueListenableBuilder<int>(
                          valueListenable: _activeHeroPage,
                          builder: (context, activePage, _) {
                            final heroTag = index == activePage
                                ? _getHeroTagForIndex(index)
                                : null;

                            return _buildNetworkImage(
                              url: url,
                              index: index,
                              heroTag: heroTag,
                              inPageView: true,
                            );
                          },
                        );
                      },
                    ),
                  ),

                if (hasExplicitOverlay || hasPassiveOverlay)
                  _buildActiveLiveOverlay(passive: hasPassiveOverlay),
                if (_currentLivePhoto != null) _buildLivePhotoOverlay(),
                if (heroTag == null) _buildControls(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 桌面端独立三分区布局：顶部轻量信息/关闭栏 + 中间纯净画布（不遮图、禁用下滑关闭、
  /// 点击图片外空白暗幕关闭）+ 底部常驻工具栏与多图缩略图预览条（放大时依然可见）。
  Widget _buildDesktopViewer(
    BuildContext context, {
    required bool hasExplicitOverlay,
    required bool hasPassiveOverlay,
  }) {
    final isMemory = _usesMemory;
    final images = isMemory
        ? const <String>[]
        : (widget.galleryImages ?? [widget.imageUrl!]);
    final isGallery = !isMemory && images.length > 1;
    final pageCount = isMemory ? 1 : images.length;
    final hasHero =
        !isMemory &&
        (widget.heroTag != null ||
            (isGallery && (widget.heroTags?.isNotEmpty ?? false)));
    final onSave = !_imageToolsAvailable
        ? null
        : isMemory ? _saveMemoryImage : _saveCurrentImage;
    final onShare = _imageToolsAvailable && widget.enableShare && ShareUtils.canShareFiles
        ? isMemory ? _shareMemoryImage : _shareImage
        : null;

    return _wrapDesktopShortcuts(
      context,
      _wrapStatusBarStyle(
        child: _viewerScaffold(
          hasHero: hasHero,
          body: ColoredBox(
            color: const Color(0xEE101216),
            child: Column(
              children: [
                _DesktopChromeSlide(
                  animation: _route?.animation,
                  beginOffset: const Offset(0, -0.14),
                  child: _buildDesktopTopBar(
                    context,
                    pageCount: pageCount,
                    filename: isMemory ? null : _currentFilename,
                  ),
                ),
                Expanded(
                  child: _buildDesktopCanvas(
                    context,
                    isMemory: isMemory,
                    images: images,
                    isGallery: isGallery,
                    hasExplicitOverlay: hasExplicitOverlay,
                    hasPassiveOverlay: hasPassiveOverlay,
                  ),
                ),
                _DesktopChromeSlide(
                  animation: _route?.animation,
                  beginOffset: const Offset(0, 0.14),
                  child: _buildDesktopBottomBar(
                    context,
                    images: images,
                    pageCount: pageCount,
                    onSave: onSave,
                    onShare: onShare,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopTopBar(
    BuildContext context, {
    required int pageCount,
    String? filename,
  }) {
    final l10n = _l10n(context);
    final topPadding = MediaQuery.paddingOf(context).top;
    final hasFilename = filename != null && filename.isNotEmpty;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xFF17191F),
        border: Border(
          bottom: BorderSide(color: FluxSwatches.white.withValues(alpha: 0.08)),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, topPadding + 4, 12, 4),
        child: SizedBox(
          height: 40,
          child: Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    if (pageCount > 1)
                      Container(
                        margin: const EdgeInsets.only(right: 10),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: ShapeDecoration(
                          color: FluxSwatches.white.withValues(alpha: 0.10),
                          shape: RoundedSuperellipseBorder(
                            borderRadius: context.shapes.borderRadius(12),
                          ),
                        ),
                        child: Text(
                          '${currentIndex + 1} / $pageCount',
                          maxLines: 1,
                          style: const TextStyle(
                            color: FluxSwatches.white,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    if (hasFilename)
                      Flexible(
                        child: Text(
                          filename,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: FluxSwatches.white.withValues(alpha: 0.88),
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ValueListenableBuilder<Size?>(
                      valueListenable: _naturalSizeNotifier,
                      builder: (context, naturalSize, _) {
                        if (naturalSize == null || naturalSize.isEmpty) {
                          return const SizedBox.shrink();
                        }
                        return Padding(
                          padding: EdgeInsets.only(left: hasFilename ? 10 : 0),
                          child: Text(
                            '${naturalSize.width.round()} × ${naturalSize.height.round()}',
                            maxLines: 1,
                            style: TextStyle(
                              color: FluxSwatches.white.withValues(alpha: 0.54),
                              fontSize: 12,
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              FluxTooltip(
                message: '${l10n.common_close} (Esc)',
                child: SizedBox.square(
                  dimension: 34,
                  child: FluxIconButton(
                    padding: EdgeInsets.zero,
                    onPressed: _handleEscapeAction,
                    style: FluxButtonStyle.fixed(
                      hoverColor: FluxSwatches.white.withValues(alpha: 0.12),
                      shape: RoundedSuperellipseBorder(
                        borderRadius: context.shapes.borderRadius(10),
                      ),
                    ),
                    icon: AppIcon(
                      AppIcons.close,
                      size: 19,
                      color: FluxSwatches.white,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMemoryContent({required bool enableSlideOutPage}) {
    final image = _memoryImage;
    if (image == null) {
      return _memoryLoading
          ? _buildImageLoadingProgress(context, null)
          : _buildMemoryError();
    }
    final controller = _obtainGestureController(0, inPageView: false);
    final bytes = image.bytes;
    if (image.size case final size?) _imageSizeReady(0, size);
    final content = GestureImageView(
      image: bytes == null
          ? null
          : ResizeImage(
              MemoryImage(bytes),
              width: _viewerMaxDimension,
              height: _viewerMaxDimension,
              policy: ResizeImagePolicy.fit,
            ),
      contentBuilder: bytes != null
          ? null
          : (_, controller) => RawGestureImage(
              controller: controller,
              image: image.decoded,
              picture: image.vector,
              fit: BoxFit.contain,
            ),
      controller: controller,
      enableSlideOutPage: enableSlideOutPage,
      onDoubleTap: (state) => _zoomImage(state, 0),
      onImageLoaded: (info) => _imageReady(0, info),
      failedBuilder: (_, _) => _buildMemoryError(),
      progressBuilder: _buildImageLoadingProgress,
    );
    return enableSlideOutPage
        ? content
        : RotatedBox(quarterTurns: _rotationForPage(0), child: content);
  }

  Widget _buildDesktopCanvas(
    BuildContext context, {
    required bool isMemory,
    required List<String> images,
    required bool isGallery,
    required bool hasExplicitOverlay,
    required bool hasPassiveOverlay,
  }) {
    Widget content;
    if (isMemory) {
      content = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTapUp: (details) =>
            _showBytesContextMenu(context, position: details.globalPosition),
        child: _buildMemoryContent(enableSlideOutPage: false),
      );
    } else if (!isGallery) {
      final url = widget.imageUrl!;
      final turns = _rotationForPage(0);
      content = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTapUp: (details) =>
            _showContextMenu(context, position: details.globalPosition),
        child: RotatedBox(
          quarterTurns: turns,
          child: _buildNetworkImage(
            url: url,
            index: 0,
            heroTag: turns == 0 ? widget.heroTag : null,
            inPageView: false,
          ),
        ),
      );
    } else {
      content = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTapUp: (details) =>
            _showContextMenu(context, position: details.globalPosition),
        child: ExtendedImageGesturePageView.builder(
          itemCount: images.length,
          physics: _liveOverlayMode.value == ImageLiveOverlayMode.liveText
              ? const NeverScrollableScrollPhysics()
              : const BouncingScrollPhysics(),
          controller: _ensureGalleryPageController,
          onPageChanged: (index) {
            _gestureControllers[currentIndex]?.reset();
            _pageDirection = index >= currentIndex ? 1 : -1;
            _passiveOcrTimer?.cancel();
            setState(() {
              currentIndex = index;
              _passiveOcrArmed = false;
              if (_liveOverlayMode.value != null) {
                _liveOverlayMode.value = null;
                _liveOverlayTap = null;
                _liveOverlayTapMissed = null;
              }
            });
            _schedulePassiveOcrIfNeeded();
            _bindObservedGestureController(_gestureControllers[index]);
            _syncNaturalSizeNotifier(_pageNaturalSizes[index]);
            _activeHeroPage.value = index;
            _scrollThumbnailTo(index);
            final newTag = _getHeroTagForIndex(index);
            HeroVisibilityController.instance.setHiddenTag(newTag);
            if (newTag != null) {
              unawaited(
                HeroVisibilityController.instance.ensureSourceVisible(newTag),
              );
            }
            _preloadAdjacentImages();
          },
          itemBuilder: (context, index) {
            final url = images[index];
            return ValueListenableBuilder<int>(
              valueListenable: _activeHeroPage,
              builder: (context, activePage, _) {
                final turns = _rotationForPage(index);
                final heroTag = index == activePage && turns == 0
                    ? _getHeroTagForIndex(index)
                    : null;
                return RotatedBox(
                  quarterTurns: turns,
                  child: _buildNetworkImage(
                    url: url,
                    index: index,
                    heroTag: heroTag,
                    inPageView: true,
                  ),
                );
              },
            );
          },
        ),
      );
    }

    return ClipRect(
      key: _desktopCanvasKey,
      child: RepaintBoundary(
        child: Stack(
          fit: StackFit.expand,
          children: [
            Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: _handleDesktopCanvasPointerDown,
              onPointerMove: _handleDesktopCanvasPointerMove,
              onPointerUp: _handleDesktopCanvasPointerUp,
              onPointerCancel: _handleDesktopCanvasPointerCancel,
              child: content,
            ),
            if (hasExplicitOverlay || hasPassiveOverlay)
              _buildActiveLiveOverlay(passive: hasPassiveOverlay),
            if (_currentLivePhoto != null) _buildLivePhotoOverlay(),
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopBottomBar(
    BuildContext context, {
    required List<String> images,
    required int pageCount,
    required VoidCallback? onSave,
    VoidCallback? onShare,
  }) {
    final l10n = _l10n(context);
    final bottomPadding = MediaQuery.paddingOf(context).bottom;
    final saveTooltip = PlatformUtils.isDesktop
        ? l10n.share_saveImageToFile
        : l10n.share_saveToGallery;

    return ListenableBuilder(
      listenable: _controlChanges,
      builder: (context, _) {
        final mode = _liveOverlayMode.value;
        final zoomPercent = '${(_zoomScale.value * 100).round()}%';

        return DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xFF17191F),
            border: Border(
              top: BorderSide(color: FluxSwatches.white.withValues(alpha: 0.08)),
            ),
          ),
          child: Padding(
            padding: EdgeInsets.only(bottom: bottomPadding),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (pageCount > 1)
                  _buildDesktopThumbnailStrip(context, images),
                SizedBox(
                  height: 48,
                  width: double.infinity,
                  child: Center(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _desktopBarButton(
                            context,
                            icon: AppIcons.copy,
                            tooltip: l10n.image_copyImage,
                            onTap: _imageToolsAvailable ? () => unawaited(_copyActiveContent()) : null,
                          ),
                          _desktopBarButton(
                            context,
                            icon: AppIcons.compose,
                            busy: _isEditing.value,
                            tooltip: widget.onReply == null
                                ? l10n.imageUpload_editImage
                                : l10n.imageViewer_editReply,
                            onTap: _imageToolsAvailable ? _editCurrentImage : null,
                          ),
                          _desktopBarButton(
                            context,
                            icon: AppIcons.scanText,
                            active: mode == ImageLiveOverlayMode.liveText,
                            tooltip: l10n.imageViewer_recognizeText,
                            onTap: _imageToolsAvailable ? _recognizeText : null,
                          ),
                          _desktopBarButton(
                            context,
                            icon: AppIcons.translate,
                            active: mode == ImageLiveOverlayMode.translate,
                            tooltip: l10n.imageViewer_translateImage,
                            onTap: _imageToolsAvailable ? _translateImage : null,
                          ),
                          _desktopBarDivider(),
                          _desktopBarButton(
                            context,
                            icon: AppIcons.rotateLeft,
                            tooltip: l10n.imageViewer_rotateLeft,
                            onTap: () => _rotateBy(-1),
                          ),
                          _desktopBarButton(
                            context,
                            icon: AppIcons.rotateRight,
                            tooltip: l10n.imageViewer_rotateRight,
                            onTap: () => _rotateBy(1),
                          ),
                          _desktopBarDivider(),
                          if (onShare != null)
                            _desktopBarButton(
                              context,
                              icon: AppIcons.share,
                              busy: _sharingPage.value != null,
                              tooltip: l10n.common_shareImage,
                              onTap: onShare,
                            ),
                          _desktopBarButton(
                            context,
                            icon: AppIcons.download,
                            busy: _isSaving,
                            tooltip: saveTooltip,
                            onTap: onSave,
                          ),
                          _desktopBarButton(
                            context,
                            icon: AppIcons.moreVert,
                            tooltip: ControlLocalizations.of(
                              context,
                            ).moreButtonTooltip,
                            onTap: _imageToolsAvailable ? _showTools : null,
                          ),
                          _desktopBarDivider(),
                          _desktopBarButton(
                            context,
                            icon: AppIcons.remove,
                            iconSize: 18,
                            tooltip: l10n.imageViewer_zoomOut,
                            onTap: () => _stepZoom(-0.5),
                          ),
                          _desktopTextPillButton(
                            context,
                            label: zoomPercent,
                            tooltip: l10n.imageViewer_fitWindow,
                            onTap: _resetZoom,
                          ),
                          _desktopBarButton(
                            context,
                            icon: AppIcons.add,
                            iconSize: 18,
                            tooltip: l10n.imageViewer_zoomIn,
                            onTap: () => _stepZoom(0.5),
                          ),
                          const SizedBox(width: 2),
                          _desktopTextPillButton(
                            context,
                            label: '1:1',
                            tooltip: l10n.imageViewer_actualSize,
                            onTap: _toggleActualSize,
                          ),
                          _desktopBarButton(
                            context,
                            icon: AppIcons.fitWidth,
                            iconSize: 18,
                            tooltip: l10n.imageViewer_fitWidth,
                            onTap: _zoomToFitWidth,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildThumbnail(
    int i,
    bool selected,
    double size,
    VoidCallback onTap,
  ) {
    final thumb = _getThumbnailForIndex(i);
    final url = widget.galleryImages![i];
    // 没有独立缩略图时复用原图缓存，限制预览解码大小。
    var provider = _sourceThumbnail(i) ?? ImageDecodeSpecMemo.peek(thumb ?? url);
    if (provider == null && !PlatformUtils.isDesktop) {
      final extent = (size * MediaQuery.devicePixelRatioOf(context)).ceil();
      provider = resizeContentImage(
        thumb == null || thumb == url
            ? discourseImageProvider(url, bucket: BlobImageCache.originalBucket)
            : _thumbnailProvider(thumb),
        width: extent,
        height: extent,
      );
    }
    return _ViewerThumbTile(
      svgUrl: DiscourseSvgView.isKnownSvg(url) ? url : null,
      provider: provider ?? _thumbnailProvider(thumb ?? url),
      selected: selected,
      size: size,
      borderRadius: context.shapes.borderRadius(8),
      onTap: onTap,
    );
  }

  Widget _buildDesktopThumbnailStrip(
    BuildContext context,
    List<String> images,
  ) {
    final navigationLabels = ControlLocalizations.of(context);
    final hasPrev = currentIndex > 0;
    final hasNext = currentIndex < images.length - 1;
    final stripWidth = images.length * _thumbExtent + 2 * _thumbInset;
    return Container(
      height: 60,
      width: double.infinity,
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: FluxSwatches.white.withValues(alpha: 0.06)),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _desktopBarButton(
              context,
              icon: AppIcons.chevronLeft,
              iconSize: 22,
              tooltip: '${navigationLabels.previousPageTooltip} (←)',
              onTap: hasPrev ? () => _goToPage(currentIndex - 1) : null,
            ),
            const SizedBox(width: 4),
            Flexible(
              // 小画廊仍居中，大画廊只构建视口附近的图片。首次布局直接定位
              // 到点击项，避免先加载开头一批缩略图再滚到当前页。
              child: SizedBox(
                width: stripWidth,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final width = constraints.maxWidth;
                    _thumbScrollController ??= ScrollController(
                      initialScrollOffset: _thumbnailOffset(
                        currentIndex,
                        width,
                        stripWidth - width,
                      ),
                    );
                    return ListView.builder(
                      controller: _thumbScrollController,
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: _thumbInset,
                        vertical: 6,
                      ),
                      itemExtent: _thumbExtent,
                      itemCount: images.length,
                      itemBuilder: (context, i) => Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: _buildThumbnail(
                          i,
                          i == currentIndex,
                          _thumbSize,
                          () => _goToPage(i),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(width: 4),
            _desktopBarButton(
              context,
              icon: AppIcons.chevronRight,
              iconSize: 22,
              tooltip: '${navigationLabels.nextPageTooltip} (→)',
              onTap: hasNext ? () => _goToPage(currentIndex + 1) : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _desktopBarDivider() => Container(
    width: 1,
    height: 18,
    margin: const EdgeInsets.symmetric(horizontal: 6),
    color: FluxSwatches.white.withValues(alpha: 0.14),
  );

  Widget _desktopBarButton(
    BuildContext context, {
    required AppIconSpec icon,
    required VoidCallback? onTap,
    String? tooltip,
    bool busy = false,
    bool active = false,
    double iconSize = 19,
  }) {
    final radius = context.shapes.borderRadius(10);
    final enabled = !busy && onTap != null;
    final button = SizedBox.square(
      dimension: 36,
      child: FluxIconButton(
        padding: EdgeInsets.zero,
        onPressed: enabled ? onTap : null,
        style: FluxButtonStyle.fixed(
          backgroundColor: active
              ? FluxSwatches.white.withValues(alpha: 0.18)
              : FluxSwatches.transparent,
          hoverColor: FluxSwatches.white.withValues(alpha: 0.12),
          shape: RoundedSuperellipseBorder(borderRadius: radius),
        ),
        icon: busy
            ? const FluxSpinner(size: 15, color: FluxSwatches.white)
            : AppIcon(
                icon,
                fill: active ? 1 : 0,
                size: iconSize,
                color: FluxSwatches.white.withValues(alpha: enabled ? 1.0 : 0.28),
              ),
      ),
    );
    return tooltip != null ? FluxTooltip(message: tooltip, child: button) : button;
  }

  Widget _desktopTextPillButton(
    BuildContext context, {
    required String label,
    required VoidCallback onTap,
    String? tooltip,
  }) {
    final radius = context.shapes.borderRadius(10);
    final button = FluxPressable(
      onTap: onTap,
      borderRadius: radius,
      hoverColor: FluxSwatches.white.withValues(alpha: 0.12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        child: Text(
          label,
          style: const TextStyle(
            color: FluxSwatches.white,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
    return tooltip != null ? FluxTooltip(message: tooltip, child: button) : button;
  }

  LivePhotoSource? get _currentLivePhoto => !_usesMemory
      ? widget.livePhotos[_currentImageUrl]
      : null;

  Widget _buildLivePhotoOverlay() {
    final padding = MediaQuery.paddingOf(context);
    final desktop = PlatformUtils.isDesktop;
    return ValueListenableBuilder<bool>(
      valueListenable: _isEditing,
      builder: (context, editing, _) => LivePhotoViewerOverlay(
        key: ValueKey('live:$currentIndex:$_currentImageUrl'),
        source: _currentLivePhoto!,
        gestureController: _obtainGestureController(
          _activePageIndex,
          inPageView: (widget.galleryImages?.length ?? 1) > 1,
        ),
        viewportChanges: _galleryPageController,
        dismissOffset: _dismissOffset,
        dismissOpacity: (offset) =>
            _dismissOpacity(offset, MediaQuery.sizeOf(context)),
        chromeVisible: desktop ? _alwaysShowChrome : _showUI,
        quarterTurns: _rotationForPage(_activePageIndex),
        enabled: !editing && _liveOverlayMode.value == null,
        buttonPadding: EdgeInsets.only(
          top: desktop ? 12 : padding.top + 10,
          left: desktop ? 16 : padding.left + 16,
        ),
      ),
    );
  }

  Widget _buildActiveLiveOverlay({required bool passive}) {
    final mode = passive
        ? ImageLiveOverlayMode.liveText
        : _liveOverlayMode.value!;
    final url = _usesMemory ? null : _currentImageUrl;
    final pageIdx = _usesMemory ? 0 : currentIndex;
    final sourceKey = _usesMemory ? 'memory' : '$pageIdx:$url';
    final isDesktop = PlatformUtils.isDesktop;
    return ImageLiveOverlay(
      key: _liveOverlayKey,
      sourceKey: sourceKey,
      mode: mode,
      passive: passive,
      loadImage: (token) => _loadOcrImage(url, token),
      gestureController: _gestureControllers[pageIdx],
      viewportChanges: _galleryPageController,
      chromeVisible: isDesktop ? _alwaysShowChrome : _showUI,
      initialTapGlobalPosition: passive ? null : _liveOverlayTap,
      onInitialTapMissed: passive ? null : _liveOverlayTapMissed,
      onClose: _closeLiveOverlay,
      onModeChanged: (next) => setState(() => _liveOverlayMode.value = next),
      onChromeHoverChanged: isDesktop ? null : _setPointerOnChrome,
      onRequestToggleChrome: isDesktop ? null : _toggleUI,
    );
  }

  Widget _viewerScaffold({required Widget body, bool hasHero = false}) =>
      FluxScaffold(
        backgroundColor: FluxSwatches.transparent,
        body: hasHero ? Overlay.wrap(child: body) : body,
      );

  Widget _buildHeroControls(bool inFlight) {
    // 页面内的工具栏随路由淡入淡出。飞行时前景挂到 Navigator 的 Overlay，
    // 继续用路由持有的工具栏曲线，保证中途换向时透明度连续。
    final controls = FluxSurface(
      kind: FluxSurfaceKind.clear,
      child: _buildControls(),
    );
    final route = _route;
    if (!inFlight || route == null) return controls;
    final opacity =
        context.findAncestorStateOfType<_RouteFadeState>()?._chromeOpacity ??
        kAlwaysCompleteAnimation;
    return RouteInputGate(
      route: route,
      child: ImageViewerFadeTransition(opacity: opacity, child: controls),
    );
  }

  late final _controlChanges = Listenable.merge([
    _showUI,
    _zoomScale,
    _liveOverlayMode,
    _savingPages,
    _sharingPage,
    _isEditing,
    _activeHeroPage,
  ]);

  Widget _buildControls() => ListenableBuilder(
    key: _controlsKey,
    listenable: _controlChanges,
    builder: (context, _) {
      if (_usesMemory) {
        return _buildControlBar(
          onSave: _memoryImage == null ? null : _saveMemoryImage,
          onShare:
              _memoryImage != null &&
                  widget.enableShare &&
                  ShareUtils.canShareFiles
              ? _shareMemoryImage
              : null,
        );
      }
      return _buildControlBar(
        onSave: _saveCurrentImage,
        onShare: widget.enableShare && ShareUtils.canShareFiles
            ? _shareImage
            : null,
        pageCount: widget.galleryImages?.length ?? 1,
        filename: _currentFilename,
      );
    },
  );

  Widget _buildControlBar({
    required VoidCallback? onSave,
    VoidCallback? onShare,
    int pageCount = 1,
    String? filename,
  }) {
    final l10n = _l10n(context);
    final saveTooltip = PlatformUtils.isDesktop
        ? l10n.share_saveImageToFile
        : l10n.share_saveToGallery;
    final padding = MediaQuery.paddingOf(context);
    final pageSize = MediaQuery.sizeOf(context);
    final overlayActive = _liveOverlayMode.value != null;
    final chromeVisible = _showUI.value;
    final showDesktopZoom = PlatformUtils.isDesktop && pageSize.width >= 560;

    final statusBarScrimHeight = padding.top + 32;
    final statusBarMidStop = statusBarScrimHeight > 0
        ? (padding.top / statusBarScrimHeight).clamp(0.45, 0.72)
        : 0.58;

    return ValueListenableBuilder<Offset>(
      valueListenable: _dismissOffset,
      builder: (context, offset, child) {
        final opacity = _dismissOpacity(offset, pageSize);
        return IgnorePointer(
          ignoring: opacity == 0,
          child: Opacity(opacity: opacity, child: child),
        );
      },
      child: Stack(
        children: [
          // 0. 移动端状态栏轻量保护渐隐：仅覆盖状态栏及下方 32px 平滑过渡，
          // 防止白色状态栏文字融进浅色图片，进入沉浸模式时随工具栏淡出。
          if (!PlatformUtils.isDesktop && padding.top > 0)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: statusBarScrimHeight,
              child: IgnorePointer(
                child: AnimatedOpacity(
                  opacity: chromeVisible ? 1 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: DecoratedBox(
                    key: const Key('image_viewer_status_bar_scrim'),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: [0.0, statusBarMidStop, 1.0],
                        colors: [
                          FluxSwatches.black.withValues(alpha: 0.52),
                          FluxSwatches.black.withValues(alpha: 0.22),
                          FluxSwatches.transparent,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          // 横竖屏切换时状态栏渐变可能增删，保留同一份工具栏和展开的缩略图。
          Positioned.fill(
            key: const ValueKey('viewer-chrome'),
            child: IgnorePointer(
              ignoring: !chromeVisible,
              child: AnimatedOpacity(
                opacity: chromeVisible ? 1 : 0,
                duration: const Duration(milliseconds: 180),
                child: Stack(
                  children: [
            // 识字和翻译会替换底栏，仍保留整张图片的操作入口。
            Positioned(
              top: padding.top + 10,
              left: padding.left + 16,
              right: padding.right + 16,
              child: Stack(
                alignment: Alignment.topCenter,
                children: [
                  if (pageCount > 1)
                    _GalleryCounter(
                      index: currentIndex,
                      count: pageCount,
                      chromeVisible: chromeVisible,
                      onJump: _jumpToGalleryPage,
                      thumbnailBuilder: _buildThumbnail,
                    ),
                  if (overlayActive)
                    Positioned(
                      right: FluxSpacing.touchTarget,
                      child: _ViewerCircleButton(
                        icon: AppIcons.moreVert,
                        tooltip: ControlLocalizations.of(context)
                            .moreButtonTooltip,
                        onTap: _showTools,
                      ),
                    ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: MouseRegion(
                      onEnter: (_) => _setPointerOnChrome(true),
                      onExit: (_) => _setPointerOnChrome(false),
                      child: _ViewerCircleButton(
                        icon: AppIcons.close,
                        tooltip: l10n.common_close,
                        onTap: _handleEscapeAction,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // 2. PC 端多图左右悬浮切图按钮
            if (PlatformUtils.isDesktop && pageCount > 1 && !overlayActive) ...[
              if (currentIndex > 0)
                Positioned(
                  left: padding.left + 16,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: MouseRegion(
                      onEnter: (_) => _setPointerOnChrome(true),
                      onExit: (_) => _setPointerOnChrome(false),
                      child: _ViewerCircleButton(
                        icon: AppIcons.chevronLeft,
                        size: 44,
                        iconSize: 26,
                        onTap: () => _goToPage(currentIndex - 1),
                      ),
                    ),
                  ),
                ),
              if (currentIndex < pageCount - 1)
                Positioned(
                  right: padding.right + 16,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: MouseRegion(
                      onEnter: (_) => _setPointerOnChrome(true),
                      onExit: (_) => _setPointerOnChrome(false),
                      child: _ViewerCircleButton(
                        icon: AppIcons.chevronRight,
                        size: 44,
                        iconSize: 26,
                        onTap: () => _goToPage(currentIndex + 1),
                      ),
                    ),
                  ),
                ),
            ],

            // 3. 统一底部操作坞（覆盖模式激活时交由 ImageLiveOverlay 在同位置承接，绝不双层叠压）
            if (!overlayActive)
              Positioned(
                left: padding.left + 16,
                right: padding.right + 16,
                bottom: padding.bottom + 16,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (filename != null && filename.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: IgnorePointer(
                          child: Text(
                            filename,
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: FluxSwatches.white.withValues(alpha: 0.88),
                              fontSize: 12.5,
                              shadows: [
                                Shadow(
                                  color: FluxSwatches.black.withValues(alpha: 0.7),
                                  blurRadius: 6,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    MouseRegion(
                      onEnter: (_) => _setPointerOnChrome(true),
                      onExit: (_) => _setPointerOnChrome(false),
                      child: ImageViewerPill(
                        radius: 24,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          child: ScrollConfiguration(
                            behavior: ScrollConfiguration.of(context)
                                .copyWith(scrollbars: false),
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _dockButton(
                                    AppIcons.compose,
                                    _imageToolsAvailable ? _editCurrentImage : null,
                                    busy: _isEditing.value,
                                    tooltip: widget.onReply == null
                                        ? l10n.imageUpload_editImage
                                        : l10n.imageViewer_editReply,
                                  ),
                                  _dockButton(
                                    AppIcons.scanText,
                                    _imageToolsAvailable ? _recognizeText : null,
                                    tooltip: l10n.imageViewer_recognizeText,
                                  ),
                                  _dockButton(
                                    AppIcons.translate,
                                    _imageToolsAvailable ? _translateImage : null,
                                    tooltip: l10n.imageViewer_translateImage,
                                  ),
                                  if (onShare != null)
                                    _dockButton(
                                      AppIcons.share,
                                      _sharingPage.value == null ? onShare : null,
                                      busy: _sharingPage.value == currentIndex,
                                      tooltip: l10n.common_shareImage,
                                    ),
                                  _dockButton(
                                    AppIcons.download,
                                    onSave,
                                    busy: _isSaving,
                                    tooltip: saveTooltip,
                                  ),
                                  _dockButton(
                                    AppIcons.moreVert,
                                    _imageToolsAvailable ? _showTools : null,
                                    tooltip: ControlLocalizations.of(
                                      context,
                                    ).moreButtonTooltip,
                                  ),
                                  if (showDesktopZoom) ...[
                                    Container(
                                      width: 1,
                                      height: 18,
                                      margin: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                      ),
                                      color: FluxSwatches.white.withValues(alpha: 0.18),
                                    ),
                                    _dockButton(
                                      AppIcons.remove,
                                      () => _stepZoom(-0.5),
                                      iconSize: 18,
                                    ),
                                    FluxPressable(
                                      onTap: _resetZoom,
                                      borderRadius: context.shapes.borderRadius(12),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 8,
                                        ),
                                        child: Text(
                                          '${(_zoomScale.value * 100).round()}%',
                                          style: const TextStyle(
                                            color: FluxSwatches.white,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                    _dockButton(
                                      AppIcons.add,
                                      () => _stepZoom(0.5),
                                      iconSize: 18,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              ],
            ),
          ),
        ),
      ),
    ],
  ),
);
  }

  Widget _dockButton(
    AppIconSpec icon,
    VoidCallback? action, {
    bool busy = false,
    String? tooltip,
    double iconSize = 20,
  }) {
    final button = SizedBox.square(
      dimension: 40,
      child: FluxIconButton(
        padding: EdgeInsets.zero,
        onPressed: busy ? null : action,
        icon: busy
            ? const FluxSpinner(size: 16, color: FluxSwatches.white)
            : AppIcon(
                icon,
                size: iconSize,
                color: action == null ? FluxSwatches.white38 : FluxSwatches.white,
              ),
      ),
    );
    return tooltip != null ? FluxTooltip(message: tooltip, child: button) : button;
  }

  bool get _currentImageMayBeAnimated {
    if (_currentLivePhoto != null) return true;
    final ext = _usesMemory
        ? _memoryImage?.extension
        : BlobImageCache.httpUrlExtension(_currentImageUrl).toLowerCase();
    return ext == 'gif' || ext == 'webp' || ext == 'avif';
  }

  void _showTools() {
    final setting =
        _hasPreferencesProvider() ? _directTextSelectSetting() : null;
    if (!PlatformUtils.isDesktop) {
      // 满屏文字也能直接使用完整图片菜单，不需要临时关闭划词。
      if (_usesMemory) {
        _showBytesContextMenu(context, sheetFooter: setting);
      } else {
        _showContextMenu(context, sheetFooter: setting);
      }
      return;
    }
    AppBottomSheet.show<void>(
      context: context,
      contentPadding: EdgeInsets.zero,
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FluxListRow(
            leading: AppIcon(AppIcons.compose),
            title: Text(
              widget.onReply == null
                  ? S.current.imageUpload_editImage
                  : S.current.imageViewer_editReply,
            ),
            subtitle: _currentImageMayBeAnimated
                ? Text(S.current.imageViewer_editFrameHint)
                : null,
            enabled: !_isEditing.value,
            onTap: () {
              Navigator.pop(ctx);
              _editCurrentImage();
            },
          ),
          FluxListRow(
            leading: AppIcon(AppIcons.scanText),
            title: Text(S.current.imageViewer_recognizeText),
            onTap: () {
              Navigator.pop(ctx);
              _recognizeText();
            },
          ),
          FluxListRow(
            leading: AppIcon(AppIcons.translate),
            title: Text(S.current.imageViewer_translateImage),
            onTap: () {
              Navigator.pop(ctx);
              _translateImage();
            },
          ),
          ?setting,
        ],
      ),
    );
  }

  Widget _directTextSelectSetting() => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const FluxDivider(height: 1),
      Consumer(
        builder: (ctx, ref, _) {
          final enabled = ref.watch(
            preferencesProvider.select((p) => p.imageDirectTextSelect),
          );
          return FluxSwitchRow(
            leading: AppIcon(AppIcons.selectText),
            title: Text(S.current.imageViewer_directTextSelect),
            subtitle: Text(
              PlatformUtils.isDesktop
                  ? S.current.imageViewer_directTextSelectDescDesktop
                  : S.current.imageViewer_directTextSelectDescMobile,
            ),
            value: enabled,
            onChanged: (v) => ref
                .read(preferencesProvider.notifier)
                .setImageDirectTextSelect(v),
          );
        },
      ),
    ],
  );

  /// 原图下载进度：服务端给出 Content-Length 时显示确定进度，否则显示
  /// 不定态波浪环。
  Widget _buildImageLoadingProgress(
    BuildContext context,
    ImageChunkEvent? event,
  ) {
    final total = event?.expectedTotalBytes;
    final value = total != null && total > 0
        ? (event!.cumulativeBytesLoaded / total).clamp(0.0, 1.0)
        : null;
    return Center(
      child: DecoratedBox(
        decoration: const BoxDecoration(
          color: Color(0x66000000),
          shape: BoxShape.circle,
        ),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: FluxCircularProgress(
            value: value,
            size: 32,
            strokeWidth: 3,
            color: FluxSwatches.white,
            trackColor: FluxSwatches.white24,
          ),
        ),
      ),
    );
  }

  /// 获取指定索引的缩略图 URL。
  ///
  /// 初始页必须优先使用点击入口显式传入的 [ImageViewerPage.thumbnailUrl]：
  /// 它是源端当下真正显示的 srcset 档位 URL，且对应位图已在 ImageCache。
  /// [ImageViewerPage.thumbnailUrls] 来自全帖画廊汇总，可能仍是 cooked 的
  /// 默认 src，和当前源端按 DPR 选出的 srcset URL 不同；旧顺序在画廊模式
  /// 会覆盖掉正确 URL，导致查看器重新下载另一个“缩略图”，于是先黑很久，
  /// 下载完才显示缩略图。
  String? _getThumbnailForIndex(int index) =>
      ImageViewerPage.debugThumbnailUrlForIndex(
        index: index,
        initialIndex: widget.initialIndex,
        thumbnailUrl: widget.thumbnailUrl,
        thumbnailUrls: widget.thumbnailUrls,
      );

  Widget _buildImageRecovery(
    String url,
    int index,
    GestureImageRecovery recovery,
  ) {
    Widget message(VoidCallback? retry) => _ImageRetryMessage(
      retry: retry,
      hasThumbnail: recovery.hasPlaceholder,
      chromeVisible: _showUI,
      hasFilename:
          widget.filenames?.elementAtOrNull(index)?.isNotEmpty ?? false,
    );

    if (recovery.retry == null) return message(null);
    if (DiscourseSvgView.isKnownSvg(url) ||
        recovery.error is SvgImageResponse) {
      return _buildSvgFallback(url, recovery.error);
    }
    return _ImageDecodeFallback(
      key: ValueKey(url),
      imageUrl: url,
      onRetry: recovery.retry,
      recoveryBuilder: message,
    );
  }

  /// 构建图片解码 fallback 组件（SVG / AVIF）
  Widget _buildSvgFallback(String imageUrl, [Object? error]) {
    if (DiscourseSvgView.isKnownSvg(imageUrl) || error is SvgImageResponse) {
      return SvgPresentationScope(
        session: SvgPresentationScope.of(context),
        revision: SvgPresentationScope.revisionOf(context),
        child: Center(
          child: DiscourseSvgView(
            url: imageUrl,
            initialBytes: error is SvgImageResponse ? error.bytes : null,
            alignment: Alignment.center,
            autoPlayAnimated: imageUrl == _currentImageUrl,
            highResolution: true,
          ),
        ),
      );
    }
    return _ImageDecodeFallback(imageUrl: imageUrl);
  }
}

/// 保留可看的缩略图，只有连缩略图也没有时才在中央显示加载状态。
class _ImageRetryMessage extends StatelessWidget {
  const _ImageRetryMessage({
    required this.retry,
    required this.hasThumbnail,
    required this.chromeVisible,
    required this.hasFilename,
  });

  final VoidCallback? retry;
  final bool hasThumbnail;
  final ValueListenable<bool> chromeVisible;
  final bool hasFilename;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final message = Semantics(
      liveRegion: true,
      child: ImageViewerPill(
        child: Padding(
          padding: EdgeInsetsDirectional.only(
            start: 16,
            end: retry == null ? 16 : 4,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (retry == null) ...[
                  const FluxSpinner(size: 16, color: FluxSwatches.white),
                  const SizedBox(width: 8),
                ],
                Flexible(
                  child: Text(
                    retry == null
                        ? l.imageViewer_loadingOriginal
                        : l.imageViewer_originalLoadFailed,
                    style: FluxTheme.of(context).textTheme.bodyMedium
                        ?.copyWith(color: FluxSwatches.white),
                  ),
                ),
                if (retry != null) ...[
                  const SizedBox(width: 6),
                  FluxButton(
                    variant: FluxButtonVariant.plain,
                    style: FluxButtonStyle.fixed(
                      foregroundColor: FluxTheme.of(context)
                          .colorScheme
                          .primaryFixedDim,
                    ),
                    onPressed: retry,
                    icon: AppIcon(AppIcons.reload, size: 16),
                    child: Text(l.common_retry),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return SafeArea(
      minimum: const EdgeInsets.symmetric(horizontal: 16),
      child: ValueListenableBuilder<bool>(
        valueListenable: chromeVisible,
        child: message,
        builder: (context, visible, child) {
          if (!hasThumbnail) return Center(child: child);
          final filenameHeight = hasFilename
              ? MediaQuery.textScalerOf(context).scale(12.5) * 1.5 + 8
              : 0.0;
          return Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              // 留出底部操作坞（40 高按钮 + 上下各 3）与文件名的空间。
              padding: EdgeInsets.only(
                bottom: 16 + (visible ? 46 + 12 + filenameHeight : 0),
              ),
              child: child,
            ),
          );
        },
      ),
    );
  }
}

/// 当普通图片解码失败时，依次检测 SVG 和 AVIF 并渲染
class _ImageDecodeFallback extends StatefulWidget {
  final String imageUrl;
  final VoidCallback? onRetry;
  final Widget Function(VoidCallback? retry)? recoveryBuilder;

  const _ImageDecodeFallback({
    super.key,
    required this.imageUrl,
    this.onRetry,
    this.recoveryBuilder,
  });

  @override
  State<_ImageDecodeFallback> createState() => _ImageDecodeFallbackState();
}

class _ImageDecodeFallbackState extends State<_ImageDecodeFallback> {
  Uint8List? _bytes;
  bool _checked = false;
  bool _isSvg = false;
  bool _isAvif = false;
  bool _retrying = false;

  @override
  void initState() {
    super.initState();
    _detectAndDecode();
  }

  Future<void> _detectAndDecode() async {
    try {
      // 仅嗅探已收到的内容，网络失败后由用户明确重试整条加载流程。
      final bytes = widget.onRetry != null
          ? await BlobImageCache.read(
              BlobImageCache.originalBucket,
              widget.imageUrl,
            )
          : await BlobImageCache.fetch(
              BlobImageCache.originalBucket,
              widget.imageUrl,
            );
      if (!mounted || bytes == null || bytes.isEmpty) return;
      _isSvg = SvgUtils.isSvgBytes(bytes);
      _isAvif = bytesLookLikeAvif(bytes);
      if (_isSvg || widget.onRetry != null) _bytes = bytes;
    } catch (_) {
      // 本地嗅探失败也允许用户重试。
    } finally {
      if (mounted) setState(() => _checked = true);
    }
  }

  Future<void> _retry() async {
    if (_retrying || widget.onRetry == null) return;
    setState(() => _retrying = true);
    try {
      if (_bytes case final bytes?) {
        await BlobImageCache.discardFailedBitmap(
          BlobImageCache.originalBucket,
          widget.imageUrl,
          bytes,
        );
      }
    } catch (error) {
      debugPrint('[ImageViewer] 清理失败位图时出错 $error');
    }
    if (mounted) widget.onRetry!();
  }

  @override
  Widget build(BuildContext context) {
    if (_isSvg) {
      return Center(
        child: DiscourseSvgView(
          url: widget.imageUrl,
          initialBytes: _bytes,
          alignment: Alignment.center,
          autoPlayAnimated: true,
          highResolution: true,
        ),
      );
    }
    final recovery = widget.recoveryBuilder;
    if (recovery != null && (!_checked || _retrying)) {
      return _retrying ? recovery(null) : const SizedBox.shrink();
    }
    if (_isAvif) {
      // 使用 AvifImageProvider 解码并渲染，自动支持动画 AVIF
      return Center(
        child: Image(
          // 查看器要原图清晰度,放开帖内默认的 2048 帧上限;bucket 与
          // 本组件嗅探时的 fetch 一致(original),避免同图双份缓存。
          image: AvifImageProvider(
            widget.imageUrl,
            maxDimension: null,
            bucket: BlobImageCache.originalBucket,
          ),
          fit: BoxFit.contain,
          errorBuilder: recovery == null ? null : (_, _, _) => recovery(_retry),
        ),
      );
    }

    if (!_checked) {
      return const Center(child: FluxSpinner());
    }

    if (recovery != null) return recovery(_retry);
    return Center(
      child: AppIcon(
        AppIcons.imageBroken,
        size: 64,
        color: FluxSwatches.white54,
      ),
    );
  }
}

class _BytesMenuRow extends StatelessWidget {
  final AppIconSpec icon;
  final String label;

  const _BytesMenuRow({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [AppIcon(icon, size: 20), const SizedBox(width: 12), Text(label)],
    );
  }
}

/// 查看器圆形按钮（右上角关闭 / PC 左右切图箭头）。
class _ViewerCircleButton extends StatelessWidget {
  const _ViewerCircleButton({
    required this.icon,
    required this.onTap,
    this.tooltip,
    this.size = 40,
    this.iconSize = 20,
  });

  final AppIconSpec icon;
  final VoidCallback onTap;
  final String? tooltip;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final pill = SizedBox.square(
      dimension: size < FluxSpacing.touchTarget ? FluxSpacing.touchTarget : size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          IgnorePointer(
            child: ImageViewerPill(
              radius: size / 2,
              child: SizedBox.square(dimension: size),
            ),
          ),
          Positioned.fill(
            child: FluxIconButton(
              padding: EdgeInsets.zero,
              onPressed: onTap,
              icon: AppIcon(icon, size: iconSize, color: FluxSwatches.white),
            ),
          ),
        ],
      ),
    );
    return tooltip != null ? FluxTooltip(message: tooltip!, child: pill) : pill;
  }
}

/// 画廊缩略图项：选中时白框高亮，非选中微淡，悬停平滑提亮。
class _ViewerThumbTile extends StatefulWidget {
  const _ViewerThumbTile({
    required this.provider,
    required this.size,
    required this.selected,
    required this.borderRadius,
    required this.onTap,
    this.svgUrl,
  });

  final ImageProvider provider;
  final double size;
  final String? svgUrl;
  final bool selected;
  final BorderRadius borderRadius;
  final VoidCallback onTap;

  @override
  State<_ViewerThumbTile> createState() => _ViewerThumbTileState();
}

class _ViewerThumbTileState extends State<_ViewerThumbTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final opacity = widget.selected ? 1.0 : (_hovered ? 0.88 : 0.56);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedOpacity(
          opacity: opacity,
          duration: const Duration(milliseconds: 140),
          child: Container(
            width: widget.size,
            height: widget.size,
            decoration: ShapeDecoration(
              color: FluxSwatches.white.withValues(alpha: 0.06),
              shape: RoundedSuperellipseBorder(
                borderRadius: widget.borderRadius,
                side: BorderSide(
                  color: widget.selected
                      ? FluxSwatches.white
                      : FluxSwatches.white.withValues(alpha: _hovered ? 0.35 : 0.14),
                  width: widget.selected ? 2 : 1,
                ),
              ),
            ),
            child: Padding(
              padding: EdgeInsets.all(widget.selected ? 2 : 1),
              child: ClipRSuperellipse(
                borderRadius: widget.borderRadius,
                child: widget.svgUrl != null
                    ? IgnorePointer(
                        child: DiscourseSvgView(
                          url: widget.svgUrl!,
                          width: widget.size - 4,
                          height: widget.size - 4,
                        ),
                      )
                    : Image(
                        image: widget.provider,
                        fit: BoxFit.cover,
                        filterQuality: FilterQuality.low,
                        errorBuilder: (_, _, _) => Center(
                          child: AppIcon(
                            AppIcons.photo,
                            size: 18,
                            color: FluxSwatches.white38,
                          ),
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
