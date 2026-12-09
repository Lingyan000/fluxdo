import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:jovial_svg/jovial_svg.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/auth_session.dart';
import '../../services/blob_image_cache.dart';
import '../../services/image_http_cache_policy.dart';
import '../../services/media_geometry_memo.dart';
import '../../services/navigation/app_route_observer.dart';
import '../../services/svg_image_cache.dart';
import '../../services/svg_image_cookies.dart';
import '../../services/svg_resvg_service.dart';
import '../../utils/svg_utils.dart';
import 'animated_svg_view.dart';
import 'image_refresh_scope.dart';

/// url → 嗅探/解析产物缓存，仅在 HTTP 响应仍新鲜时复用。
class _SvgContentCache {
  static final Map<String, _SvgEntry> _entries = <String, _SvgEntry>{};
  static const int _capCount = 24;
  static const int _capBytes = 12 << 20;
  static int _bytes = 0;
  static final _sessions = Expando<Map<String, _SvgEntry>>();
  static final _pending = Expando<Map<String, Future<_SvgEntry>>>();

  static Map<String, _SvgEntry> session(Object token) =>
      _sessions[token] ??= {};
  static Map<String, Future<_SvgEntry>> pending(Object token) =>
      _pending[token] ??= {};

  static void remember(Object token, String key, _SvgEntry entry) {
    final entries = session(token);
    entries.remove(key);
    entries[key] = entry;
    var cost = entries.values.fold(0, (sum, entry) => sum + entry.cost);
    while (entries.length > _capCount || cost > _capBytes) {
      cost -= entries.remove(entries.keys.first)!.cost;
    }
  }

  static _SvgEntry? get(String url) {
    final e = _entries.remove(url);
    if (e != null) _entries[url] = e;
    return e;
  }

  static void put(String url, _SvgEntry e) {
    final old = _entries.remove(url);
    if (old != null) _bytes -= old.cost;
    _entries[url] = e;
    _bytes += e.cost;
    while (_entries.length > _capCount || _bytes > _capBytes) {
      final k = _entries.keys.first;
      _bytes -= _entries.remove(k)!.cost;
    }
  }

  static void remove(String url) {
    final old = _entries.remove(url);
    if (old != null) _bytes -= old.cost;
  }
}

class _SvgEntry {
  final String? animatedSource; // 动画 SVG: 已求值主题的源码
  final String? staticResvgSource; // 高复杂度静态 SVG: 交由 Rust resvg 后台光栅化
  final ScalableImage? si; // 轻小静态 SVG / 回退: jovial_svg 解析产物
  final int cost;
  final ImageHttpCachePolicy policy;
  final String rawSource;
  final int generation = AuthSession().generation;
  final int cookieRevision = SvgImageCookies.revision;
  final DateTime displayedAt;
  final int refreshRevision;

  _SvgEntry.animated(
    String source,
    this.policy,
    this.rawSource,
    this.displayedAt,
    this.refreshRevision,
  ) : animatedSource = source,
      staticResvgSource = null,
      si = null,
      cost = (source.length + rawSource.length) * 2;

  _SvgEntry.staticResvg(
    String source,
    this.policy,
    this.rawSource,
    this.displayedAt,
    this.refreshRevision,
  ) : animatedSource = null,
      staticResvgSource = source,
      si = null,
      cost = (source.length + rawSource.length) * 2;

  _SvgEntry.static_(
    ScalableImage this.si,
    this.policy,
    this.rawSource,
    this.displayedAt,
    this.refreshRevision,
  ) : animatedSource = null,
      staticResvgSource = null,
      cost = (64 << 10) + rawSource.length * 2;
}

/// utf8 解码 + 动画嗅探;顶层函数以便大文件走 compute() 不阻塞 UI isolate。
(bool, String) _sniffSvgTask(Uint8List bytes) {
  final content = SvgUtils.decodeSvgBytes(bytes);
  return (AnimatedSvgView.hasAnimations(content), content);
}

/// 复杂静态 SVG 渲染视图：优先通过 Rust `resvg` 在后台线程光栅化为 GPU 纹理，
/// 不支持的特性（如 `<foreignObject>`）或原生库不可用时自动无缝回退到 `jovial_svg`。
class StaticSvgView extends StatefulWidget {
  final String svgSource;
  final double? width;
  final double? height;
  final BoxFit fit;
  final Alignment alignment;
  final bool highResolution;
  final WidgetBuilder? placeholderBuilder;
  final WidgetBuilder? errorBuilder;

  const StaticSvgView({
    super.key,
    required this.svgSource,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.centerLeft,
    this.highResolution = false,
    this.placeholderBuilder,
    this.errorBuilder,
  });

  @override
  State<StaticSvgView> createState() => _StaticSvgViewState();
}

class _StaticSvgViewState extends State<StaticSvgView> {
  ui.Image? _rasterImage;
  double? _intrinsicW;
  double? _intrinsicH;
  ScalableImage? _fallbackSi;
  bool _error = false;
  int _requestId = 0;
  int? _lastBucketW;
  int? _lastBucketH;

  late ({double aspect, double? naturalW, double? naturalH, bool stretch}) _geo;

  @override
  void initState() {
    super.initState();
    _geo = AnimatedSvgView.rootGeometryOf(widget.svgSource);
    _intrinsicW =
        _geo.naturalW ??
        (_geo.naturalH != null ? _geo.naturalH! * _geo.aspect : null);
    _intrinsicH =
        _geo.naturalH ??
        (_geo.naturalW != null ? _geo.naturalW! / _geo.aspect : null);
  }

  @override
  void didUpdateWidget(covariant StaticSvgView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.svgSource != widget.svgSource ||
        oldWidget.highResolution != widget.highResolution) {
      _geo = AnimatedSvgView.rootGeometryOf(widget.svgSource);
      _intrinsicW =
          _geo.naturalW ??
          (_geo.naturalH != null ? _geo.naturalH! * _geo.aspect : null);
      _intrinsicH =
          _geo.naturalH ??
          (_geo.naturalW != null ? _geo.naturalW! / _geo.aspect : null);
      _rasterImage?.dispose();
      _rasterImage = null;
      _fallbackSi = null;
      _error = false;
      _lastBucketW = null;
      _lastBucketH = null;
      _requestId++;
    }
  }

  @override
  void dispose() {
    _requestId++;
    _rasterImage?.dispose();
    _rasterImage = null;
    super.dispose();
  }

  double get _effectiveAspect {
    if (_intrinsicW != null && _intrinsicH != null && _intrinsicH! > 0) {
      return _intrinsicW! / _intrinsicH!;
    }
    return _geo.aspect;
  }

  (int, int) _resolveTargetPixels(
    BoxConstraints constraints,
    double dpr,
    Size screenSize,
  ) {
    final aspect = _effectiveAspect;
    final hasBoundedW = constraints.maxWidth.isFinite;
    final hasBoundedH = constraints.maxHeight.isFinite;
    final boundW = hasBoundedW ? constraints.maxWidth : screenSize.width;
    final boundH = hasBoundedH ? constraints.maxHeight : screenSize.height;

    double logicalW;
    double logicalH;

    if (widget.width != null && widget.height != null) {
      logicalW = widget.width!;
      logicalH = widget.height!;
    } else if (widget.width != null) {
      logicalW = widget.width!;
      logicalH = logicalW / aspect;
    } else if (widget.height != null) {
      logicalH = widget.height!;
      logicalW = logicalH * aspect;
    } else if (widget.highResolution) {
      // 查看器缩放模式：按视口 1.5 倍逻辑尺寸等比申请高清纹理，不因自然尺寸小而截糊。
      final viewW = math.max(boundW, screenSize.width * 1.5);
      final viewH = math.max(boundH, screenSize.height * 1.5);
      if (viewW / viewH > aspect) {
        logicalH = viewH;
        logicalW = logicalH * aspect;
      } else {
        logicalW = viewW;
        logicalH = logicalW / aspect;
      }
    } else {
      // 常规正文/预览模式：宽受限于自然宽度与可用宽度，高按真实宽高比推导，
      // 绝不拿 screenSize.height 强行截断超长竖图信息图。
      final natW = _geo.naturalW ?? _intrinsicW;
      logicalW = natW != null ? math.min(natW, boundW) : boundW;
      logicalH = logicalW / aspect;
      if (hasBoundedH && logicalH > boundH) {
        logicalH = boundH;
        logicalW = logicalH * aspect;
      }
    }

    final rawW = (logicalW * dpr).round().clamp(64, 4096);
    final rawH = (logicalH * dpr).round().clamp(64, 4096);
    return (
      SvgResvgService.bucketDimension(
        rawW,
        highResolution: widget.highResolution,
      ),
      SvgResvgService.bucketDimension(
        rawH,
        highResolution: widget.highResolution,
      ),
    );
  }

  Widget _wrapFittedContent(
    Widget content,
    BoxConstraints constraints,
    double aspect, {
    double? naturalW,
    double? naturalH,
  }) {
    if (widget.width != null && widget.height != null) {
      return SizedBox(
        width: widget.width,
        height: widget.height,
        child: content,
      );
    }
    if (widget.width != null) {
      return SizedBox(
        width: widget.width,
        height: widget.width! / aspect,
        child: content,
      );
    }
    if (widget.height != null) {
      return SizedBox(
        width: widget.height! * aspect,
        height: widget.height,
        child: content,
      );
    }
    if (widget.highResolution &&
        constraints.hasBoundedWidth &&
        constraints.hasBoundedHeight) {
      return AspectRatio(aspectRatio: aspect, child: content);
    }
    return Align(
      alignment: widget.alignment,
      heightFactor: 1.0,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: naturalW ?? double.infinity,
          maxHeight: naturalH ?? double.infinity,
        ),
        child: AspectRatio(aspectRatio: aspect, child: content),
      ),
    );
  }

  void _ensureLoaded(int bucketW, int bucketH) {
    if (_fallbackSi != null || _error) return;
    if (_lastBucketW == bucketW && _lastBucketH == bucketH) return;
    _lastBucketW = bucketW;
    _lastBucketH = bucketH;

    // 同步命中内存缓存，避免二次挂载闪烁占位。
    final hit = SvgResvgService.peek(
      widget.svgSource,
      maxWidth: bucketW,
      maxHeight: bucketH,
      highResolution: widget.highResolution,
    );
    if (hit != null) {
      _rasterImage?.dispose();
      _rasterImage = hit.image;
      _intrinsicW = hit.intrinsicWidth;
      _intrinsicH = hit.intrinsicHeight;
      return;
    }

    final reqId = ++_requestId;
    unawaited(_loadAsync(reqId, bucketW, bucketH));
  }

  Future<void> _loadAsync(int reqId, int bucketW, int bucketH) async {
    final result = await SvgResvgService.render(
      widget.svgSource,
      maxWidth: bucketW,
      maxHeight: bucketH,
      highResolution: widget.highResolution,
    );
    if (!mounted || reqId != _requestId) {
      result?.image.dispose();
      return;
    }
    if (result != null) {
      setState(() {
        _rasterImage?.dispose();
        _rasterImage = result.image;
        _intrinsicW = result.intrinsicWidth;
        _intrinsicH = result.intrinsicHeight;
        _fallbackSi = null;
        _error = false;
      });
      return;
    }

    // resvg 不支持或不可用：自动回退到 jovial_svg。
    try {
      final si = await SvgImageCache.load(SvgUtils.sanitize(widget.svgSource));
      if (!mounted || reqId != _requestId) return;
      setState(() {
        _fallbackSi = si;
        _error = false;
      });
    } catch (_) {
      if (!mounted || reqId != _requestId) return;
      setState(() => _error = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final screenSize = MediaQuery.sizeOf(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final (bw, bh) = _resolveTargetPixels(constraints, dpr, screenSize);
        _ensureLoaded(bw, bh);

        if (_rasterImage != null) {
          final raw = RawImage(
            image: _rasterImage,
            fit: _geo.stretch ? BoxFit.fill : widget.fit,
            filterQuality: FilterQuality.medium,
          );
          return _wrapFittedContent(
            raw,
            constraints,
            _effectiveAspect,
            naturalW: _geo.naturalW ?? _intrinsicW,
            naturalH: _geo.naturalH ?? _intrinsicH,
          );
        }

        if (_fallbackSi != null) {
          final vp = _fallbackSi!.viewport;
          final fbAspect = vp.width > 0 && vp.height > 0
              ? vp.width / vp.height
              : _effectiveAspect;
          return _wrapFittedContent(
            ScalableImageWidget(si: _fallbackSi!, fit: widget.fit),
            constraints,
            fbAspect,
            naturalW: vp.width > 0 ? vp.width : null,
            naturalH: vp.height > 0 ? vp.height : null,
          );
        }

        if (_error) {
          if (widget.errorBuilder != null) return widget.errorBuilder!(context);
          return Icon(
            Symbols.broken_image_rounded,
            size: 24,
            color: Theme.of(context).colorScheme.outline,
          );
        }

        if (widget.placeholderBuilder != null) {
          return widget.placeholderBuilder!(context);
        }

        if (widget.width != null || widget.height != null) {
          return SizedBox(
            width: widget.width,
            height: widget.height ?? 100,
            child: const Center(child: LoadingSpinner(size: 20)),
          );
        }
        return Align(
          alignment: widget.alignment,
          heightFactor: 1.0,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: _intrinsicW ?? double.infinity),
            child: AspectRatio(
              aspectRatio: _geo.aspect,
              child: const Center(child: LoadingSpinner(size: 20)),
            ),
          ),
        );
      },
    );
  }
}

/// 网络 SVG 的统一入口:下载 → 按内容嗅探动画/复杂度 → 路由。
///
/// - 轻小静态 SVG → [SvgUtils.sanitize] + jovial_svg(轻、矢量锐利);
/// - 复杂静态 SVG(大插画、高图元数、filter/mask 等) → Rust `resvg` 后台线程光栅化
///   ([StaticSvgView]，不支持特性如 `<foreignObject>` 自动回退 jovial_svg);
/// - 动画 SVG(CSS @keyframes/SMIL) → [AnimatedSvgView]
///   (优化后的 full_svg_flutter，原位自动播放 + 多图帧预算调度 + 共享帧环 + 防注入剥离)。
class DiscourseSvgView extends StatefulWidget {
  static bool isKnownSvg(String url) =>
      BlobImageCache.httpUrlExtension(url, '') == 'svg' ||
      BlobImageCache.svgPolicy(BlobImageCache.contentBucket, url) != null ||
      BlobImageCache.svgPolicy(BlobImageCache.originalBucket, url) != null;

  /// 已解析好的图片地址(upload:// 解析、CDN 重写由调用方完成)。
  final String url;
  final double? width;
  final double? height;
  final BoxFit fit;

  /// 动画形态下画面的对齐(帖子流左对齐,查看器居中)。
  final Alignment alignment;

  /// 动画形态强制高优自动播放(用于查看器等用户主动聚焦单图的场景)。
  final bool autoPlayAnimated;

  /// 静态复杂 SVG 高清光栅模式（大图查看器缩放场景传 true）。
  final bool highResolution;

  final WidgetBuilder? placeholderBuilder;
  final WidgetBuilder? errorBuilder;

  /// 无后缀图片嗅探时已经取得的响应，避免同一次展示重复下载。
  final Uint8List? initialBytes;

  const DiscourseSvgView({
    super.key,
    required this.url,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.centerLeft,
    this.autoPlayAnimated = false,
    this.highResolution = false,
    this.placeholderBuilder,
    this.errorBuilder,
    this.initialBytes,
  });

  @override
  State<DiscourseSvgView> createState() => _DiscourseSvgViewState();
}

class _DiscourseSvgViewState extends State<DiscourseSvgView>
    with WidgetsBindingObserver, RouteAware {
  /// 大文件门槛:utf8 解码+动画嗅探全量扫描挪 isolate。
  static const int _bigFileBytes = 256 << 10;

  ScalableImage? _si;
  String? _staticResvgSource;
  String? _animatedSource;
  bool _error = false;
  Brightness? _brightness;
  PageRoute<dynamic>? _route;
  bool _wasBackgrounded = false;
  int? _refreshRevision;
  int _loadRevision = 0;
  bool _usedInitialBytes = false;
  int _restoreRevision = 0;
  bool _cacheSnapshotToDisk = true;
  Object _session = Object();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AuthSession().generationChanges.addListener(_onSessionChanged);
  }

  void _onSessionChanged() {
    if (!mounted || _brightness == null) return;
    setState(() {
      _si = null;
      _staticResvgSource = null;
      _animatedSource = null;
      _error = false;
    });
    _restoreOrLoad();
  }

  String get _cacheKey =>
      '${widget.url}|${_brightness == Brightness.dark ? 'd' : 'l'}';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final session = SvgPresentationScope.of(context);
    final sessionChanged = !identical(_session, session);
    _session = session;
    final modalRoute = ModalRoute.of(context);
    final route = modalRoute is PageRoute<dynamic> ? modalRoute : null;
    if (_route != route) {
      contentPageRouteObserver.unsubscribe(this);
      _route = route;
      if (route != null) contentPageRouteObserver.subscribe(this, route);
    }
    final revision = SvgPresentationScope.revisionOf(context);
    final refresh = _refreshRevision != null && revision != _refreshRevision;
    _refreshRevision = revision;
    final b = Theme.of(context).brightness;
    if (b != _brightness || sessionChanged) {
      _brightness = b;
      _si = null;
      _staticResvgSource = null;
      _animatedSource = null;
      _error = false;
      _restoreOrLoad();
    } else if (refresh) {
      _load(revalidate: true);
    }
  }

  @override
  void didPopNext() => _restoreOrLoad();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _wasBackgrounded = true;
    }
    if (state == AppLifecycleState.resumed &&
        _wasBackgrounded &&
        (_route?.isCurrent ?? true) &&
        TickerMode.valuesOf(context).enabled) {
      _wasBackgrounded = false;
      _restoreOrLoad();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AuthSession().generationChanges.removeListener(_onSessionChanged);
    contentPageRouteObserver.unsubscribe(this);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant DiscourseSvgView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _usedInitialBytes = false;
      _si = null;
      _staticResvgSource = null;
      _animatedSource = null;
      _error = false;
      _restoreOrLoad();
    } else if (widget.initialBytes != null &&
        !identical(oldWidget.initialBytes, widget.initialBytes)) {
      _load(initialBytes: widget.initialBytes);
    }
  }

  void _restoreOrLoad() async {
    final restoreRevision = ++_restoreRevision;
    final displayed = _SvgContentCache.session(_session)[_cacheKey];
    if (displayed != null &&
        displayed.generation == AuthSession().generation &&
        displayed.cookieRevision == SvgImageCookies.revision &&
        displayed.refreshRevision == _refreshRevision &&
        (displayed.policy.isFresh(DateTime.now()) ||
            DateTime.now().difference(displayed.displayedAt) <
                const Duration(seconds: 30))) {
      _restore(displayed);
      return;
    }
    final otherTheme = _SvgContentCache.session(
      _session,
    )['${widget.url}|${_brightness == Brightness.dark ? 'l' : 'd'}'];
    if (displayed == null &&
        otherTheme != null &&
        otherTheme.generation == AuthSession().generation &&
        otherTheme.cookieRevision == SvgImageCookies.revision &&
        otherTheme.refreshRevision == _refreshRevision &&
        (otherTheme.policy.isFresh(DateTime.now()) ||
            DateTime.now().difference(otherTheme.displayedAt) <
                const Duration(seconds: 30))) {
      _load(sourceEntry: otherTheme);
      return;
    }
    if (displayed != null &&
        displayed.generation == AuthSession().generation &&
        displayed.cookieRevision == SvgImageCookies.revision) {
      _restore(displayed);
    }
    final policy = BlobImageCache.svgPolicy(
      BlobImageCache.contentBucket,
      widget.url,
    );
    if (policy?.isFresh(DateTime.now()) == true) {
      final cookies = await SvgImageCookies.forRequest(Uri.parse(widget.url));
      if (!mounted || restoreRevision != _restoreRevision) return;
      if (policy!.cookieKey != cookies.cacheKey) {
        _SvgContentCache.remove(_cacheKey);
        _load();
        return;
      }
    }
    final cached = policy?.isFresh(DateTime.now()) == true
        ? _SvgContentCache.get(_cacheKey)
        : null;
    if (cached != null &&
        cached.generation == AuthSession().generation &&
        identical(policy, cached.policy)) {
      _restore(cached);
      return;
    }
    _SvgContentCache.remove(_cacheKey);
    final bytes = _usedInitialBytes ? null : widget.initialBytes;
    _usedInitialBytes = true;
    _load(initialBytes: bytes);
  }

  void _restore(_SvgEntry entry) {
    setState(() {
      _error = false;
      _si = entry.si;
      _staticResvgSource = entry.staticResvgSource;
      _animatedSource = entry.animatedSource;
      _cacheSnapshotToDisk = !entry.policy.noStore;
    });
  }

  Future<void> _load({
    bool revalidate = false,
    Uint8List? initialBytes,
    _SvgEntry? sourceEntry,
  }) async {
    _restoreRevision++;
    final url = widget.url;
    final cacheKey = _cacheKey;
    final revision = ++_loadRevision;
    final session = _session;
    final generation = AuthSession().generation;
    final cookieRevision = SvgImageCookies.revision;
    final flights = _SvgContentCache.pending(session);
    final flightKey =
        '$cacheKey|$generation|$cookieRevision|${_refreshRevision ?? 0}|$revalidate';
    bool isCurrent() =>
        mounted &&
        identical(session, _session) &&
        _cacheKey == cacheKey &&
        revision == _loadRevision &&
        generation == AuthSession().generation &&
        cookieRevision == SvgImageCookies.revision;
    final future = flights.putIfAbsent(
      flightKey,
      () => _fetchEntry(
        url,
        dark: _brightness == Brightness.dark,
        revalidate: revalidate,
        initialBytes: initialBytes,
        sourceEntry: sourceEntry,
        refreshRevision: _refreshRevision ?? 0,
      ),
    );
    try {
      final entry = await future;
      if (!isCurrent()) return;
      _SvgContentCache.remember(session, cacheKey, entry);
      if (entry.policy.isFresh(DateTime.now())) {
        _SvgContentCache.put(cacheKey, entry);
      } else {
        _SvgContentCache.remove(cacheKey);
      }
      _restore(entry);
    } catch (_) {
      if (isCurrent() &&
          _si == null &&
          _staticResvgSource == null &&
          _animatedSource == null) {
        setState(() => _error = true);
      }
    } finally {
      if (identical(flights[flightKey], future)) flights.remove(flightKey);
    }
  }

  static Future<_SvgEntry> _fetchEntry(
    String url, {
    required bool dark,
    required bool revalidate,
    Uint8List? initialBytes,
    _SvgEntry? sourceEntry,
    required int refreshRevision,
  }) async {
    if (sourceEntry != null) {
      return _parseEntry(
        url,
        sourceEntry.rawSource,
        sourceEntry.policy,
        dark: dark,
        displayedAt: sourceEntry.displayedAt,
        refreshRevision: refreshRevision,
      );
    }
    final bytes =
        initialBytes ??
        await BlobImageCache.fetch(
          BlobImageCache.contentBucket,
          url,
          revalidate: revalidate,
        );
    final policy =
        BlobImageCache.svgPolicy(BlobImageCache.contentBucket, url) ??
        BlobImageCache.svgPolicy(BlobImageCache.originalBucket, url) ??
        ImageHttpCachePolicy(
          freshUntil: DateTime.now(),
          cacheControl: 'no-store',
        );
    final (animated, rawContent) = bytes.length > _bigFileBytes
        ? await compute(_sniffSvgTask, bytes)
        : _sniffSvgTask(bytes);
    return _parseEntry(
      url,
      rawContent,
      policy,
      dark: dark,
      animated: animated,
      refreshRevision: refreshRevision,
    );
  }

  static Future<_SvgEntry> _parseEntry(
    String url,
    String rawContent,
    ImageHttpCachePolicy policy, {
    required bool dark,
    bool? animated,
    DateTime? displayedAt,
    required int refreshRevision,
  }) async {
    animated ??= AnimatedSvgView.hasAnimations(rawContent);
    displayedAt ??= DateTime.now();
    final content = SvgUtils.resolveColorSchemeMedia(rawContent, dark: dark);
    if (animated) {
      final geo = AnimatedSvgView.rootGeometryOf(content);
      final width = geo.naturalW;
      final height =
          geo.naturalH ?? (width == null ? null : width / geo.aspect);
      if (width != null && height != null) {
        MediaGeometryMemo.remember(url, width, height);
      }
      return _SvgEntry.animated(
        content,
        policy,
        rawContent,
        displayedAt,
        refreshRevision,
      );
    }

    // 高复杂度静态 SVG 交由 Rust resvg 后台光栅化（不经 jovial_svg 矢量树全量解析）。
    if (SvgResvgService.shouldUseResvg(content)) {
      final geo = AnimatedSvgView.rootGeometryOf(content);
      final width = geo.naturalW;
      final height =
          geo.naturalH ?? (width == null ? null : width / geo.aspect);
      if (width != null && height != null) {
        MediaGeometryMemo.remember(url, width, height);
      }
      return _SvgEntry.staticResvg(
        content,
        policy,
        rawContent,
        displayedAt,
        refreshRevision,
      );
    }

    final si = await SvgImageCache.load(SvgUtils.sanitize(content));
    final viewport = si.viewport;
    if (viewport.width > 0 && viewport.height > 0) {
      MediaGeometryMemo.remember(url, viewport.width, viewport.height);
    }
    return _SvgEntry.static_(
      si,
      policy,
      rawContent,
      displayedAt,
      refreshRevision,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_animatedSource != null) {
      final view = AnimatedSvgView(
        svgSource: _animatedSource!,
        sourceUrl: widget.url,
        fit: widget.fit,
        alignment: widget.alignment,
        autoPlay: widget.autoPlayAnimated,
        cacheToDisk: _cacheSnapshotToDisk,
      );
      if (widget.width != null || widget.height != null) {
        return SizedBox(
          width: widget.width,
          height: widget.height,
          child: view,
        );
      }
      return view;
    }

    if (_staticResvgSource != null) {
      return StaticSvgView(
        svgSource: _staticResvgSource!,
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        alignment: widget.alignment,
        highResolution: widget.highResolution,
        placeholderBuilder: widget.placeholderBuilder,
        errorBuilder: widget.errorBuilder,
      );
    }

    if (_si != null) {
      return SizedBox(
        width: widget.width ?? _si!.viewport.width,
        height: widget.height ?? _si!.viewport.height,
        child: ScalableImageWidget(si: _si!, fit: widget.fit),
      );
    }

    if (_error) {
      if (widget.errorBuilder != null) return widget.errorBuilder!(context);
      return Icon(
        Symbols.broken_image_rounded,
        size: 24,
        color: Theme.of(context).colorScheme.outline,
      );
    }

    if (widget.placeholderBuilder != null) {
      return widget.placeholderBuilder!(context);
    }
    final memo = MediaGeometryMemo.peek(widget.url);
    if (memo != null && widget.width == null && widget.height == null) {
      return Align(
        alignment: widget.alignment,
        heightFactor: 1.0,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: memo.$1),
          child: AspectRatio(
            aspectRatio: memo.$1 / memo.$2,
            child: const SizedBox.expand(),
          ),
        ),
      );
    }
    return SizedBox(
      width: widget.width,
      height: widget.height ?? 100,
      child: const Center(child: LoadingSpinner(size: 20)),
    );
  }
}

/// 光栅解码失败后的内容嗅探兜底。
class SvgSniffFallback extends StatefulWidget {
  final String url;
  final Uint8List? initialBytes;
  final double? width;
  final double? height;
  final BoxFit fit;

  /// 判定非 SVG 时的破图占位。
  final WidgetBuilder brokenBuilder;

  /// 嗅探中/转入 SVG 管线加载中的占位;不传用默认中性色块。
  final WidgetBuilder? placeholderBuilder;

  const SvgSniffFallback({
    super.key,
    required this.url,
    this.initialBytes,
    required this.brokenBuilder,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.placeholderBuilder,
  });

  @override
  State<SvgSniffFallback> createState() => _SvgSniffFallbackState();
}

class _SvgSniffFallbackState extends State<SvgSniffFallback> {
  static final Map<String, bool> _verdicts = <String, bool>{};

  bool? _isSvg;
  Uint8List? _initialBytes;

  @override
  void initState() {
    super.initState();
    _restoreOrSniff();
  }

  @override
  void didUpdateWidget(covariant SvgSniffFallback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url ||
        !identical(oldWidget.initialBytes, widget.initialBytes)) {
      _restoreOrSniff();
    }
  }

  void _restoreOrSniff() {
    _initialBytes = widget.initialBytes;
    _isSvg = _initialBytes == null
        ? _verdicts[widget.url]
        : SvgUtils.isSvgBytes(_initialBytes!);
    if (_isSvg == null) _sniff();
  }

  Future<void> _sniff() async {
    final url = widget.url;
    try {
      final bytes = await BlobImageCache.fetch(
        BlobImageCache.contentBucket,
        url,
      );
      final verdict = SvgUtils.isSvgBytes(bytes);
      if (verdict) {
        _verdicts[url] = true;
        while (_verdicts.length > 256) {
          _verdicts.remove(_verdicts.keys.first);
        }
      }
      if (mounted && widget.url == url) {
        setState(() {
          _isSvg = verdict;
          _initialBytes = verdict ? bytes : null;
        });
      }
    } catch (_) {
      if (mounted && widget.url == url) setState(() => _isSvg = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    switch (_isSvg) {
      case true:
        return DiscourseSvgView(
          url: widget.url,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          placeholderBuilder: widget.placeholderBuilder,
          errorBuilder: widget.brokenBuilder,
          initialBytes: _initialBytes,
        );
      case false:
        return widget.brokenBuilder(context);
      case null:
        if (widget.placeholderBuilder != null) {
          return widget.placeholderBuilder!(context);
        }
        return Container(
          width: widget.width,
          height: widget.height,
          decoration: ShapeDecoration(
            color: Theme.of(
              context,
            ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.2),
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(8),
            ),
          ),
        );
    }
  }
}
