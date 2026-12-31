import 'dart:async' show unawaited;
import 'dart:ui' show PointerDeviceKind;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show ContentTapTarget, RenderStateSlot;
import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../../services/discourse_cache_manager.dart';
import '../../../../services/image_decode_spec_memo.dart';
import '../../../../services/request_cancellation.dart';
import '../../../../utils/hero_visibility_controller.dart';
import '../../../../utils/idle_task.dart';
import '../../../../utils/image_zoom_cursor.dart';
import '../../../common/animated_image_boundary.dart';
import '../../../common/first_paint_probe.dart';
import '../../../common/hero_image.dart';
import '../../../common/scroll_image_loader.dart';
import '../image_utils.dart';
import '../../svg_view.dart';
import 'image_grid_builder.dart';

/// 轮播单页的展示方式:contain 完整展示(圆角属于轨道 ClipRSuperellipse,不是单图)。
/// 一处给出,同时约束源端与 openViewer 两侧参数(见 ViewerSourceStyle)。
const _slideStyle = ViewerSourceStyle.contain();

int? _galleryIndex(GalleryInfo gallery, GridImageData image) =>
    gallery.findIndex(image.src) ?? gallery.findIndex(image.fullSrc);

/// 构建 Discourse 图片轮播 (d-image-grid mode=carousel)
Widget buildImageCarousel({
  required BuildContext context,
  String? nodeId,
  required FluxThemeData theme,
  required List<GridImageData> images,
  required GalleryInfo galleryInfo,
  Widget? Function(BuildContext context, int index)? linkedImageBuilder,
}) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: _ImageCarousel(
      nodeId: nodeId,
      theme: theme,
      images: images,
      galleryInfo: galleryInfo,
      linkedImageBuilder: linkedImageBuilder,
    ),
  );
}

/// 图片轮播组件
/// 参考 Discourse image-carousel.gjs 实现
class _ImageCarousel extends StatefulWidget {
  final String? nodeId;
  final FluxThemeData theme;
  final List<GridImageData> images;
  final GalleryInfo galleryInfo;
  final Widget? Function(BuildContext context, int index)? linkedImageBuilder;

  const _ImageCarousel({
    required this.nodeId,
    required this.theme,
    required this.images,
    required this.galleryInfo,
    this.linkedImageBuilder,
  });

  @override
  State<_ImageCarousel> createState() => _ImageCarouselState();
}

class _ImageCarouselState extends State<_ImageCarousel> {
  /// 与 Discourse 一致：超过 10 张时用计数器替代圆点
  static const int _maxDots = 10;

  /// 轮播高度
  static const double _carouselHeight = 300.0;

  /// 预加载范围：当前页 ± _preloadRange
  static const int _preloadRange = 1;

  static final _page = RenderStateSlot<int>();
  late final PageController _pageController;
  int _currentIndex = 0;
  int _direction = 1;
  bool _painted = false;
  final _neighbors = <String>{};
  IdleTaskHandle? _idle;
  CancelToken? _prefetch;
  String? _loadingUrl;

  /// 已解析的 URL 缓存 (index -> resolvedUrl)
  final Map<int, String> _resolvedUrls = {};

  @override
  void initState() {
    super.initState();
    final id = widget.nodeId;
    if (id != null && widget.images.isNotEmpty) {
      _currentIndex = (_page.read(context, id) ?? 0).clamp(
        0,
        widget.images.length - 1,
      );
    }
    _pageController = PageController(
      initialPage: _currentIndex,
      keepPage: id == null,
    );
    _initResolvedUrls();
    _resolveUploadUrls();
  }

  @override
  void dispose() {
    _idle?.cancel();
    _prefetch?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  /// 初始化：将非 upload:// 的 URL 和已缓存的 upload:// URL 直接填入
  void _initResolvedUrls() {
    for (int i = 0; i < widget.images.length; i++) {
      final src = widget.images[i].src;
      if (DiscourseImageUtils.isUploadUrl(src)) {
        final cached = DiscourseImageUtils.getCachedUploadUrl(src);
        if (cached != null) _resolvedUrls[i] = cached;
      } else {
        _resolvedUrls[i] = src;
      }
    }
  }

  /// 异步批量解析 upload:// 短链接，优先解析当前页附近的
  Future<void> _resolveUploadUrls() async {
    // 收集需要解析的索引
    final pending = <int>[];
    for (int i = 0; i < widget.images.length; i++) {
      if (!_resolvedUrls.containsKey(i)) {
        pending.add(i);
      }
    }
    if (pending.isEmpty) return;

    // 按距当前页的距离排序，优先解析近的
    pending.sort(
      (a, b) => (a - _currentIndex).abs().compareTo((b - _currentIndex).abs()),
    );

    for (final i in pending) {
      if (!mounted) return;
      final src = widget.images[i].src;
      final resolved = await DiscourseImageUtils.resolveUploadUrl(src);
      if (resolved != null && mounted) {
        setState(() => _resolvedUrls[i] = resolved);
        // 当前页或相邻页解析完成后，触发预加载
        if ((i - _currentIndex).abs() <= _preloadRange) {
          _preloadAdjacent();
        }
      }
    }
  }

  // 当前页由 Image 自己加载。轮播首次入屏后才按翻页方向串行预取邻页，
  // 切到正在下载的那页时保留原请求，避免接手前取消导致重下。
  void _preloadAdjacent() {
    if (!_painted || _isSingle) return;
    final current = _resolvedUrls[_currentIndex];
    _neighbors.clear();
    for (int step = 1; step <= _preloadRange; step++) {
      for (final d in [_direction, -_direction]) {
        final url = _resolvedUrls[_currentIndex + d * step];
        if (url != null &&
            url != current &&
            !DiscourseSvgView.isKnownSvg(url)) {
          _neighbors.add(url);
        }
      }
    }
    if (!_neighbors.remove(_loadingUrl) && _loadingUrl != current) {
      _prefetch?.cancel();
    }
    _scheduleNeighbor();
  }

  void _scheduleNeighbor() {
    if (_neighbors.isEmpty || _prefetch != null || _idle != null) return;
    _idle = scheduleIdleTask(() {
      _idle = null;
      if (_neighbors.isEmpty) return;
      final url = _loadingUrl = _neighbors.first;
      _neighbors.remove(url);
      final token = _prefetch = CancelToken();
      unawaited(
        BlobImageCache.precache(
          BlobImageCache.contentBucket,
          url,
          cancellation: token,
        ).whenComplete(() {
          _loadingUrl = null;
          _prefetch = null;
          if (mounted) _scheduleNeighbor();
        }),
      );
    });
  }

  bool get _isSingle => widget.images.length < 2;
  bool get _showDots => widget.images.length <= _maxDots;

  void _goToPage(int index) {
    if (index < 0 || index >= widget.images.length) return;
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
    );
  }

  void _onPageChanged(int index) {
    if (index != _currentIndex) _direction = (index - _currentIndex).sign;
    setState(() => _currentIndex = index);
    final id = widget.nodeId;
    if (id != null) _page.write(context, id, index);
    _preloadAdjacent();
  }

  Future<void> _openViewer(
    BuildContext context,
    int imageIndex,
    String resolvedFullUrl,
    ImageProvider provider,
  ) async {
    final imageData = widget.images[imageIndex];
    final galleryImages = widget.galleryInfo.images;
    final heroTags = widget.galleryInfo.heroTags;
    final globalIndex = _galleryIndex(widget.galleryInfo, imageData) ?? -1;

    final heroTag = globalIndex >= 0 && globalIndex < heroTags.length
        ? heroTags[globalIndex]
        : 'carousel_${imageData.src.hashCode}';

    final resolvedGalleryImages = galleryImages
        .map((url) => DiscourseImageUtils.getOriginalUrl(url))
        .toList();
    if (globalIndex >= 0 && globalIndex < resolvedGalleryImages.length) {
      resolvedGalleryImages[globalIndex] = DiscourseImageUtils.getOriginalUrl(
        resolvedFullUrl,
      );
    }

    // 未挂载的远端页没有 Hero 可供 ensureVisible 定位。只在本轮查看期间
    // 跟随画廊页码，确保关闭时目标页已经恢复，平时无需保留整条轮播。
    final visibility = HeroVisibilityController.instance;
    void syncPage() {
      final tag = visibility.hiddenHeroTag;
      if (tag == null ||
          visibility.isPopping ||
          !mounted ||
          !_pageController.hasClients) {
        return;
      }
      final galleryIndex = heroTags.indexOf(tag);
      if (galleryIndex < 0) return;
      final target = widget.images.indexWhere(
        (image) => _galleryIndex(widget.galleryInfo, image) == galleryIndex,
      );
      if (target < 0 || target == _currentIndex) return;
      _pageController.jumpToPage(target);
    }

    visibility.addListener(syncPage);
    try {
      await DiscourseImageUtils.openViewer(
        context: context,
        imageUrl: DiscourseImageUtils.getOriginalUrl(resolvedFullUrl),
        heroTag: heroTag,
        thumbnailUrl: resolvedFullUrl,
        thumbnailProvider: provider,
        galleryImages: resolvedGalleryImages,
        thumbnailUrls: galleryImages,
        heroTags: heroTags,
        initialIndex: globalIndex >= 0 ? globalIndex : 0,
        filenames: widget.galleryInfo.filenames,
        // 与源端同源:contain 源的 fit 为 null(传了会让飞行体做多余的
        // cover→contain 窗口插值),圆角/圆形也一并由 style 给出
        heroSourceFit: _slideStyle.openViewerArgs.fit,
        heroSourceRadius: _slideStyle.openViewerArgs.radius,
        heroSourceCircular: _slideStyle.openViewerArgs.circular,
      );
    } finally {
      visibility.removeListener(syncPage);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 轮播轨道
        SizedBox(
          height: _carouselHeight,
          child: ClipRSuperellipse(
            borderRadius: context.shapes.borderRadius(8),
            child: Stack(
              children: [
                // 背景色
                Positioned.fill(
                  child: Container(
                    color: widget.theme.colorScheme.surfaceContainerHighest,
                  ),
                ),
                // PageView(桌面端补鼠标/触控板拖拽:默认 ScrollBehavior
                // 的 dragDevices 不含 mouse,鼠标按住拖没反应)
                ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context).copyWith(
                    scrollbars: false,
                    dragDevices: {
                      PointerDeviceKind.touch,
                      PointerDeviceKind.mouse,
                      PointerDeviceKind.trackpad,
                      PointerDeviceKind.stylus,
                    },
                  ),
                  child: FirstPaintProbe(
                    onFirstPaint: () {
                      _painted = true;
                      _preloadAdjacent();
                    },
                    child: DirectionalPageView.builder(
                      controller: _pageController,
                      itemCount: widget.images.length,
                      onPageChanged: _onPageChanged,
                      itemBuilder: (context, index) {
                        return _CarouselSlide(
                          index: index,
                          keepAlive:
                              (index - _currentIndex).abs() <= _preloadRange,
                          resolvedUrl: _resolvedUrls[index],
                          imageData: widget.images[index],
                          galleryInfo: widget.galleryInfo,
                          carouselHeight: _carouselHeight,
                          theme: widget.theme,
                          onTap: _openViewer,
                          linkedImageBuilder: widget.linkedImageBuilder,
                        );
                      },
                    ),
                  ),
                ),
                // 导航按钮（仅多张图片时显示）
                if (!_isSingle) ...[
                  // 上一张
                  Positioned(
                    left: 8,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: _NavButton(
                        icon: AppIcons.chevronLeft,
                        onTap: _currentIndex > 0
                            ? () => _goToPage(_currentIndex - 1)
                            : null,
                      ),
                    ),
                  ),
                  // 下一张
                  Positioned(
                    right: 8,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: _NavButton(
                        icon: AppIcons.chevronRight,
                        onTap: _currentIndex < widget.images.length - 1
                            ? () => _goToPage(_currentIndex + 1)
                            : null,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        // 指示器（仅多张图片时显示）
        if (!_isSingle) ...[
          const SizedBox(height: 8),
          if (_showDots)
            _DotsIndicator(
              count: widget.images.length,
              currentIndex: _currentIndex,
              onTap: _goToPage,
            )
          else
            Text(
              '${_currentIndex + 1} / ${widget.images.length}',
              style: widget.theme.textTheme.bodySmall?.copyWith(
                color: widget.theme.colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ],
    );
  }
}

/// 只在当前页附近保留轮播页，远端图片流随页面释放。
class _CarouselSlide extends StatefulWidget {
  final int index;
  final bool keepAlive;
  final String? resolvedUrl;
  final GridImageData imageData;
  final GalleryInfo galleryInfo;
  final double carouselHeight;
  final FluxThemeData theme;
  final Widget? Function(BuildContext context, int index)? linkedImageBuilder;
  final void Function(
    BuildContext context,
    int imageIndex,
    String resolvedFullUrl,
    ImageProvider provider,
  )
  onTap;

  const _CarouselSlide({
    required this.index,
    required this.keepAlive,
    required this.resolvedUrl,
    required this.imageData,
    required this.galleryInfo,
    required this.carouselHeight,
    required this.theme,
    required this.onTap,
    this.linkedImageBuilder,
  });

  @override
  State<_CarouselSlide> createState() => _CarouselSlideState();
}

class _CarouselSlideState extends State<_CarouselSlide>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => widget.keepAlive;

  @override
  void didUpdateWidget(_CarouselSlide oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.keepAlive != widget.keepAlive) updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    final linkedImage = widget.linkedImageBuilder?.call(context, widget.index);
    if (linkedImage != null) {
      // 链接图片复用正文的 SVG、加载占位和点击处理；尺寸仍按轮播槽位收拢。
      final aspect = _imageAspect;
      return aspect == null
          ? SizedBox.expand(child: linkedImage)
          : Center(child: AspectRatio(aspectRatio: aspect, child: linkedImage));
    }

    final url = widget.resolvedUrl;
    if (url == null) {
      // URL 还在解析中
      return const Center(child: FluxSpinner(size: 24));
    }

    final globalIndex =
        _galleryIndex(widget.galleryInfo, widget.imageData) ?? -1;
    final images = widget.galleryInfo.images;
    final heroTag = globalIndex >= 0 && globalIndex < images.length
        ? DiscourseImageUtils.generateGalleryHeroTag(images, globalIndex)
        : 'carousel_${widget.imageData.src.hashCode}';

    // 解码尺寸双向 cap(decode-time ResizeImage,engine 下采样，支持 Flutter 解码的静态格式)。不要走 CachedNetworkImageProvider 的 maxWidth/maxHeight ——
    // 那是 flutter_cache_manager 的 resize 路径:webp 不在
    // supportedFileNames 里直接原图返回(等于没约束);jpg/png 则解码后
    // PNG 重编码再写第二份磁盘缓存,首次加载反而多付几百 ms。
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cacheWidth = (MediaQuery.sizeOf(context).width * dpr).round();
    final cacheHeight = (widget.carouselHeight * dpr).round();
    // 登记解码参数:查看器缩略图占位同参重建 → 同 key 命中缓存
    final provider = ImageDecodeSpecMemo.remember(
      url,
      resizeContentImage(
        discourseImageProvider(url),
        width: cacheWidth,
        height: cacheHeight,
      ),
    );

    final aspect = _imageAspect;

    // HeroImage 统一件:盒子收拢、飞行起点、源端隐藏/占位都由它保证;
    // _slideStyle 同时约束 openViewer 侧参数(见 ViewerSourceStyle)。
    //
    // aspectRatio 是关键:轮播的 Image 原本 width:infinity,Hero 盒子会等于
    // 整条槽位(实测 768x300 槽位里画面仅 300x300),于是尾帧铺满槽位、
    // Hero 撤走才缩成小图 —— 两段突变。按图片真实比例收拢后盒子 ≡ 画面。
    // 宽高缺失时 aspect 为 null,退回铺满槽位(无从得知比例)。
    return HeroImage(
      heroTag: heroTag,
      style: _slideStyle,
      aspectRatio: aspect,
      flightImage: provider,
      onTap: () => widget.onTap(context, widget.index, url, provider),
      child: MouseRegion(
        cursor: imageZoomCursor,
        child: AnimatedImageBoundary.wrap(
          _buildImage(provider, fillSlot: aspect == null),
        ),
      ),
    );
  }

  /// 图片原始宽高比;宽高缺失或非法时返回 null(退回旧结构)
  double? get _imageAspect {
    final w = widget.imageData.width;
    final h = widget.imageData.height;
    if (w == null || h == null || w <= 0 || h <= 0) return null;
    return w / h;
  }

  Image _buildImage(ImageProvider provider, {required bool fillSlot}) {
    return Image(
      image: provider,
      frameBuilder: ScrollImageLoader.frame,
      // 盒子已由 AspectRatio 收成图片比例,此时 contain 与 fill 等效。
      // 但**必须用 contain**:AspectRatio 用的是 <img> 声明的宽高,而
      // Discourse 那个值偶尔与实际文件不符 —— 用 fill 会拉伸变形,
      // contain 顶多留一点白。宁可留白也不要变形。
      fit: BoxFit.contain,
      width: fillSlot ? double.infinity : null,
      height: fillSlot ? widget.carouselHeight : null,
      loadingBuilder: (context, child, loadingProgress) {
        if (loadingProgress == null) return child;
        final total = loadingProgress.expectedTotalBytes;
        // 无总长 = 不定态用 FluxSpinner;有进度走 wavy 圆环
        return Center(
          child: total != null
              ? FluxCircularProgress(
                  value: loadingProgress.cumulativeBytesLoaded / total,
                  size: 24,
                  strokeWidth: 2,
                )
              : const FluxSpinner(size: 24),
        );
      },
      errorBuilder: (context, error, stackTrace) {
        return Center(
          child: AppIcon(
            AppIcons.imageBroken,
            color: widget.theme.colorScheme.outline,
          ),
        );
      },
    );
  }
}

/// 导航按钮
class _NavButton extends StatelessWidget {
  final AppIconSpec icon;
  final VoidCallback? onTap;

  const _NavButton({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return ContentTapTarget(
      onTap: onTap,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 200),
        opacity: onTap != null ? 1.0 : 0.3,
        child: Container(
          width: 32,
          height: 32,
          decoration: ShapeDecoration(
            color: theme.colorScheme.surface.withValues(alpha: 0.8),
            shadows: [
              BoxShadow(
                color: FluxSwatches.black.withValues(alpha: 0.1),
                blurRadius: 4,
              ),
            ],
            shape: context.shapes.circle(),
          ),
          child: AppIcon(icon, size: 20, color: theme.colorScheme.onSurface),
        ),
      ),
    );
  }
}

/// 圆点指示器
/// 与 Discourse 一致：活跃的圆点更宽（胶囊状）
class _DotsIndicator extends StatelessWidget {
  final int count;
  final int currentIndex;
  final ValueChanged<int> onTap;

  const _DotsIndicator({
    required this.count,
    required this.currentIndex,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: List.generate(count, (index) {
        final isActive = index == currentIndex;
        return ContentTapTarget(
          onTap: () => onTap(index),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            margin: const EdgeInsets.symmetric(horizontal: 3),
            width: isActive ? 20.0 : 8.0,
            height: 8.0,
            decoration: ShapeDecoration(
              color: isActive
                  ? theme.colorScheme.primary
                  : theme.colorScheme.outlineVariant,
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(4),
              ),
            ),
          ),
        );
      }),
    );
  }
}
