import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:jovial_svg/jovial_svg.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/android_avif_decoder.dart';
import '../../services/auth_session.dart';
import '../../services/blob_image_cache.dart';
import '../../services/image_http_cache_policy.dart';
import '../../services/media_geometry_memo.dart';
import '../../services/navigation/app_route_observer.dart';
import '../../services/prepared_svg.dart';
import '../../services/svg_image_cache.dart';
import '../../services/svg_image_cookies.dart';
import '../../services/svg_resvg_service.dart';
import '../../utils/image_format.dart';
import '../../utils/svg_utils.dart';
import 'animated_svg_view.dart';
import 'image_refresh_scope.dart';

/// url → 嗅探/解析产物运行期内存缓存（对齐浏览器 SPA 的 List of available images）。
///
/// - 同一运行期内（同账号、同实际 Cookie 态、未清缓存、未超时）跨帖子直接复用，
///   避免同一作者在多个帖子中的签名徽章反复下载闪白；
/// - `no-store` 仍严格禁止落盘（重启应用即重新拉取），并随主动下拉刷新、账号/Cookie
///   实际变更、内置浏览器/外部验证返回或后台切回前台时静默更新；
/// - 接入系统内存压力回调，压力时清空跨帖共享池并推进 session 缓存代次。
/// 判断在指定桶中是否因已知内存策略代次落后或进程会话变更而必须强制跳过新鲜期重验。
/// 内存尚无策略（`existingPolicy == null`）时返回 `false`，交由
/// `BlobImageCache._readSvgPolicy -> ImageHttpCachePolicy.fromJson()` 按当前进程会话与撤销代次核验：
/// 同进程未撤销缓存直接复用，旧进程或已撤销条目自动失效无条件重拉。
bool _mustRevalidateAfterRevoke(
  String bucket,
  String url,
  int currentUrlRevocation,
) {
  final existingPolicy = BlobImageCache.svgPolicy(bucket, url);
  if (existingPolicy == null) return false;
  return existingPolicy.verifiedSessionId != SvgImageCookies.processSessionId ||
      (currentUrlRevocation > 0 &&
          existingPolicy.verifiedUrlRevocation != currentUrlRevocation);
}

class _SvgContentCache {
  static final Map<String, _SvgEntry> _entries = <String, _SvgEntry>{};
  static const int _capCount = 128;
  static const int _capBytes = 16 << 20;
  static int _bytes = 0;
  static var _sessions = Expando<Map<String, _SvgEntry>>();
  static final _pending = Expando<Map<String, Future<_SvgEntry>>>();
  static final _memoryObserver = _SvgCacheMemoryObserver();
  static bool _memoryObserverRegistered = false;

  static void ensureMemoryObserverRegistered() {
    if (_memoryObserverRegistered) return;
    _memoryObserverRegistered = true;
    WidgetsBinding.instance.addObserver(_memoryObserver);
  }

  static void handleMemoryPressure() {
    _entries.clear();
    _bytes = 0;
    // 直接替换整个 Expando，使后台保活但不再访问的页面 session 映射也能立即被 GC 回收。
    _sessions = Expando<Map<String, _SvgEntry>>();
  }

  static Map<String, _SvgEntry> session(Object token) =>
      _sessions[token] ??= <String, _SvgEntry>{};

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

class _SvgCacheMemoryObserver extends WidgetsBindingObserver {
  @override
  void didHaveMemoryPressure() {
    _SvgContentCache.handleMemoryPressure();
  }
}

/// 同文件内部从 [SvgSniffFallback] 传递到 [DiscourseSvgView] 的已校验嗅探载荷，
/// 携带原始下载时的桶、账号代次、Cookie 代次与外部状态代次（凭据链原子绑定在 [bytes] 上）。
class _SniffedSvgPayload {
  const _SniffedSvgPayload({
    required this.bytes,
    required this.bucket,
    required this.generation,
    required this.cookieRevision,
    required this.externalStateRevision,
    required this.urlRevocation,
  });

  final Uint8List bytes;
  final String bucket;
  final int generation;
  final int cookieRevision;
  final int externalStateRevision;
  final int urlRevocation;
}

class _SvgEntry {
  final String? animatedSource; // 动画 SVG: 已求值主题的源码
  final String? staticResvgSource; // 高复杂度静态 SVG: 交由 Rust resvg 后台光栅化
  final ScalableImage? si; // 轻小静态 SVG / 回退: jovial_svg 解析产物
  final Uint8List? rasterBytes; // 无后缀已知 SVG 地址切回 PNG/位图时的降级渲染字节（不入共享池）
  final int cost;
  final ImageHttpCachePolicy policy;
  final String? sourceBucket;
  final bool shareableGlobally;
  final bool rememberInSession;
  final bool hasSetCookie;
  final String rawSource;
  final int generation;
  int cookieRevision;
  int externalStateRevision;
  List<SvgImageCredentialHop> credentialHops;
  final int refreshRevision;
  final int urlRevocation;
  final double? naturalWidth;
  final double? naturalHeight;

  bool get backedByBlobPolicy => sourceBucket != null;

  bool get isAnonymous =>
      !hasSetCookie &&
      credentialHops.isNotEmpty &&
      credentialHops.every((hop) => hop.isAnonymous);

  DateTime? get earliestCookieValidUntil {
    if (credentialHops.isEmpty) return null;
    DateTime? earliest;
    for (final hop in credentialHops) {
      final until = hop.validUntil;
      if (until == null) return null;
      if (earliest == null || until.isBefore(earliest)) {
        earliest = until;
      }
    }
    return earliest;
  }

  bool isCookieExpired(DateTime now) {
    final earliest = earliestCookieValidUntil;
    return earliest == null || !now.isBefore(earliest);
  }

  _SvgEntry.animated(
    String source,
    this.policy,
    this.rawSource,
    this.refreshRevision, {
    required this.sourceBucket,
    required this.shareableGlobally,
    required this.rememberInSession,
    required this.hasSetCookie,
    required this.generation,
    required this.cookieRevision,
    required this.externalStateRevision,
    required this.credentialHops,
    required this.urlRevocation,
    this.naturalWidth,
    this.naturalHeight,
  }) : animatedSource = source,
       staticResvgSource = null,
       si = null,
       rasterBytes = null,
       cost = (source.length + rawSource.length) * 2;

  _SvgEntry.staticResvg(
    String source,
    this.policy,
    this.rawSource,
    this.refreshRevision, {
    required this.sourceBucket,
    required this.shareableGlobally,
    required this.rememberInSession,
    required this.hasSetCookie,
    required this.generation,
    required this.cookieRevision,
    required this.externalStateRevision,
    required this.credentialHops,
    required this.urlRevocation,
    this.naturalWidth,
    this.naturalHeight,
  }) : animatedSource = null,
       staticResvgSource = source,
       si = null,
       rasterBytes = null,
       cost = (source.length + rawSource.length) * 2;

  _SvgEntry.static_(
    ScalableImage this.si,
    this.policy,
    this.rawSource,
    this.refreshRevision, {
    required this.sourceBucket,
    required this.shareableGlobally,
    required this.rememberInSession,
    required this.hasSetCookie,
    required this.generation,
    required this.cookieRevision,
    required this.externalStateRevision,
    required this.credentialHops,
    required this.urlRevocation,
    this.naturalWidth,
    this.naturalHeight,
  }) : animatedSource = null,
       staticResvgSource = null,
       rasterBytes = null,
       cost = (64 << 10) + rawSource.length * 2;

  _SvgEntry.raster(
    Uint8List this.rasterBytes,
    this.policy,
    this.refreshRevision, {
    required this.hasSetCookie,
    required this.generation,
    required this.cookieRevision,
    required this.externalStateRevision,
    required this.credentialHops,
    required this.urlRevocation,
  }) : animatedSource = null,
       staticResvgSource = null,
       si = null,
       rawSource = '',
       sourceBucket = null,
       shareableGlobally = false,
       rememberInSession = false,
       naturalWidth = null,
       naturalHeight = null,
       cost = rasterBytes.lengthInBytes;
}

/// 已知自然尺寸且无显式宽高的展示/占位盒：与 [AnimatedSvgView] / [StaticSvgView]
/// 保持完全同构的 `Align + ConstrainedBox + AspectRatio` 几何约束，确保从占位到终态
/// 高度变化为 0px，同时在无边界父容器（如 Row）下也拥有有限上限不触发布局断言。
Widget _wrapKnownGeometryBox(
  Widget child, {
  required double naturalW,
  required double naturalH,
  required Alignment alignment,
}) {
  return Align(
    alignment: alignment,
    heightFactor: 1.0,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: naturalW, maxHeight: naturalH),
      child: AspectRatio(aspectRatio: naturalW / naturalH, child: child),
    ),
  );
}

/// 内联 SVG 的主题、动画检测和静态分流与网络图共享预处理。
/// 解析大图时先按根标签预留空间，普通小图继续同步布局。
class InlineSvgView extends StatefulWidget {
  const InlineSvgView({super.key, required this.svgSource});

  final String svgSource;

  @override
  State<InlineSvgView> createState() => _InlineSvgViewState();
}

class _InlineSvgViewState extends State<InlineSvgView> {
  Future<PreparedSvg>? _document;
  bool? _dark;

  @override
  void didUpdateWidget(InlineSvgView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.svgSource != widget.svgSource) _document = null;
  }

  Widget _placeholder() {
    final geo = SvgUtils.rootGeometryOf(widget.svgSource);
    final width =
        geo.naturalW ??
        (geo.naturalH == null ? null : geo.naturalH! * geo.aspect);
    if (width == null) return AspectRatio(aspectRatio: geo.aspect);
    return _wrapKnownGeometryBox(
      const SizedBox.expand(),
      naturalW: width,
      naturalH: geo.naturalH ?? width / geo.aspect,
      alignment: Alignment.centerLeft,
    );
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.svgSource;
    if (source.trim().isEmpty) return const SizedBox.shrink();
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (_document == null || _dark != dark) {
      _dark = dark;
      _document = PreparedSvg.fromSource(
        source,
        usage: SvgUsage.inline,
        dark: dark,
      );
    }
    return FutureBuilder<PreparedSvg>(
      future: _document,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return _placeholder();
        }
        final doc = snapshot.data;
        if (doc == null) return const SizedBox.shrink();
        if (doc.animated) {
          return AnimatedSvgView(
            svgSource: doc.source,
            enableContextMenu: true,
          );
        }
        if (doc.useResvg) return StaticSvgView(svgSource: doc.source);

        // 大文件含 foreignObject 或原生库不可用时也不在构建期解析整棵矢量树。
        if (doc.source.length >= SvgResvgService.complexSourceThreshold) {
          return FutureBuilder<ScalableImage>(
            future: SvgImageCache.load(doc.source),
            builder: (context, vector) =>
                vector.connectionState == ConnectionState.done
                ? _vector(vector.data)
                : _placeholder(),
          );
        }
        try {
          return _vector(SvgImageCache.sync(doc.source));
        } catch (_) {
          return const SizedBox.shrink();
        }
      },
    );
  }

  Widget _vector(ScalableImage? image) {
    if (image == null || image.viewport.isEmpty) return const SizedBox.shrink();
    final aspect = image.viewport.width / image.viewport.height;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width - 32;
        return SizedBox(
          width: width,
          height: width / aspect,
          child: ScalableImageWidget(si: image, fit: BoxFit.contain),
        );
      },
    );
  }
}

/// 复杂静态 SVG 渲染视图：优先通过 Rust `resvg` 在后台线程光栅化为 GPU 纹理，
/// 不支持的特性（如 `<foreignObject>`）或原生库不可用时自动无缝回退到 `jovial_svg`。
class StaticSvgView extends StatefulWidget {
  final String svgSource;
  final String? sourceKey;
  final double? width;
  final double? height;
  final BoxFit fit;
  final Alignment alignment;
  final bool allowStretch;
  final bool highResolution;
  final WidgetBuilder? placeholderBuilder;
  final WidgetBuilder? errorBuilder;

  const StaticSvgView({
    super.key,
    required this.svgSource,
    this.sourceKey,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.centerLeft,
    this.allowStretch = true,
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
  bool _pendingSourceUpdate = false;
  bool _error = false;
  int _requestId = 0;
  int? _lastBucketW;
  int? _lastBucketH;

  late ({double aspect, double? naturalW, double? naturalH, bool stretch}) _geo;

  void _disposeRasterSoon(ui.Image? image) {
    if (image == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => image.dispose());
  }

  @override
  void initState() {
    super.initState();
    _geo = SvgUtils.rootGeometryOf(widget.svgSource);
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
    final keyChanged = oldWidget.sourceKey != widget.sourceKey;
    if (keyChanged ||
        oldWidget.svgSource != widget.svgSource ||
        oldWidget.highResolution != widget.highResolution) {
      _geo = SvgUtils.rootGeometryOf(widget.svgSource);
      _intrinsicW =
          _geo.naturalW ??
          (_geo.naturalH != null ? _geo.naturalH! * _geo.aspect : null);
      _intrinsicH =
          _geo.naturalH ??
          (_geo.naturalW != null ? _geo.naturalW! / _geo.aspect : null);
      final keepOldFrame =
          !keyChanged &&
          widget.sourceKey != null &&
          oldWidget.sourceKey == widget.sourceKey;
      if (!keepOldFrame) {
        final oldImage = _rasterImage;
        _rasterImage = null;
        _disposeRasterSoon(oldImage);
        _fallbackSi = null;
        _pendingSourceUpdate = false;
      } else {
        _pendingSourceUpdate = true;
      }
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
      if (widget.fit == BoxFit.cover) {
        logicalW = math.max(logicalW, logicalH * aspect);
        logicalH = math.max(logicalH, logicalW / aspect);
      }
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

    int pixels(double logical) =>
        (logical * dpr).clamp(64, SvgResvgService.maxDimension).round();
    final rawW = pixels(logicalW);
    final rawH = pixels(logicalH);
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
    if ((!_pendingSourceUpdate && _fallbackSi != null) || _error) return;
    if (_lastBucketW == bucketW && _lastBucketH == bucketH) return;
    _lastBucketW = bucketW;
    _lastBucketH = bucketH;

    // 同步命中也作废之前尺寸的异步请求，避免旧结果覆盖新纹理。
    final reqId = ++_requestId;
    final hit = SvgResvgService.peek(
      widget.svgSource,
      maxWidth: bucketW,
      maxHeight: bucketH,
      highResolution: widget.highResolution,
    );
    if (hit != null) {
      final oldImage = _rasterImage;
      _rasterImage = hit.image;
      _disposeRasterSoon(oldImage);
      _fallbackSi = null;
      _pendingSourceUpdate = false;
      _intrinsicW = hit.intrinsicWidth;
      _intrinsicH = hit.intrinsicHeight;
      return;
    }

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
      final oldImage = _rasterImage;
      setState(() {
        _rasterImage = result.image;
        _intrinsicW = result.intrinsicWidth;
        _intrinsicH = result.intrinsicHeight;
        _fallbackSi = null;
        _pendingSourceUpdate = false;
        _error = false;
      });
      _disposeRasterSoon(oldImage);
      return;
    }

    // resvg 不支持或不可用：自动回退到 jovial_svg。
    try {
      final si = await PreparedSvg.fallbackVector(widget.svgSource);
      if (!mounted || reqId != _requestId) return;
      final oldImage = _rasterImage;
      setState(() {
        _rasterImage = null;
        _fallbackSi = si;
        _pendingSourceUpdate = false;
        _error = false;
      });
      _disposeRasterSoon(oldImage);
    } catch (_) {
      if (!mounted || reqId != _requestId) return;
      setState(() {
        _pendingSourceUpdate = false;
        if (_rasterImage == null && _fallbackSi == null) {
          _error = true;
        }
      });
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
            fit: widget.allowStretch && _geo.stretch ? BoxFit.fill : widget.fit,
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

        final natW = _geo.naturalW ?? _intrinsicW;
        final natH = _geo.naturalH ?? _intrinsicH;
        if (widget.placeholderBuilder != null) {
          final placeholder = widget.placeholderBuilder!(context);
          if (widget.width == null &&
              widget.height == null &&
              natW != null &&
              natH != null &&
              natW > 0 &&
              natH > 0) {
            return _wrapKnownGeometryBox(
              placeholder,
              naturalW: natW,
              naturalH: natH,
              alignment: widget.alignment,
            );
          }
          return placeholder;
        }

        if (widget.width != null || widget.height != null) {
          return SizedBox(
            width: widget.width,
            height: widget.height ?? 100,
            child: const Center(child: LoadingSpinner(size: 20)),
          );
        }
        if (natW != null && natH != null && natW > 0 && natH > 0) {
          return _wrapKnownGeometryBox(
            const Center(child: LoadingSpinner(size: 20)),
            naturalW: natW,
            naturalH: natH,
            alignment: widget.alignment,
          );
        }
        return Align(
          alignment: widget.alignment,
          heightFactor: 1.0,
          child: AspectRatio(
            aspectRatio: _geo.aspect,
            child: const Center(child: LoadingSpinner(size: 20)),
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
  static bool isKnownSvg(String url) => BlobImageCache.isKnownSvgUrl(url);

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
  final _SniffedSvgPayload? _sniffedPayload;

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
  }) : _sniffedPayload = null;

  const DiscourseSvgView._withSniffedPayload(
    this._sniffedPayload, {
    required this.url,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.placeholderBuilder,
    this.errorBuilder,
    this.initialBytes,
  }) : alignment = Alignment.centerLeft,
       autoPlayAnimated = false,
       highResolution = false;

  @visibleForTesting
  static int debugParsedEntriesCount = 0;

  /// 测试钩子：允许在多帧位图降级播放的 `codec.getNextFrame()` 处精确设置异步屏障。
  @visibleForTesting
  static Future<ui.FrameInfo> Function(ui.Codec codec)?
  debugGetNextRasterFrameForTesting;

  /// 计算 Android 原生 AVIF 降级解码的 `maxDim`（目标长边上限），
  /// 严格与常规位图 `getTargetSize` 遵守相同的显示宽度×DPR 与高度上限。
  @visibleForTesting
  static int computeRasterAvifMaxDim({
    required int maxWidth,
    required int maxHeight,
    required int maxDisplayDim,
    (int, int)? intrinsicSize,
  }) {
    final safeMaxW = maxWidth.clamp(1, 1 << 16);
    final safeMaxH = maxHeight.clamp(1, 1 << 16);
    final int targetMaxDim;
    if (intrinsicSize != null &&
        intrinsicSize.$1 > 0 &&
        intrinsicSize.$2 > 0) {
      final srcW = intrinsicSize.$1;
      final srcH = intrinsicSize.$2;
      final scale = math.min(1.0, math.min(safeMaxW / srcW, safeMaxH / srcH));
      final targetW = (srcW * scale).round().clamp(1, safeMaxW);
      final targetH = (srcH * scale).round().clamp(1, safeMaxH);
      targetMaxDim = math.max(targetW, targetH);
    } else {
      targetMaxDim = math.min(safeMaxW, safeMaxH);
    }
    return math.min(maxDisplayDim, targetMaxDim).clamp(1, maxDisplayDim);
  }

  @override
  State<DiscourseSvgView> createState() => _DiscourseSvgViewState();
}

enum _RestoreOutcome { restored, stale, cancelled }

class _DiscourseSvgViewState extends State<DiscourseSvgView> with RouteAware {
  /// 与 [DiscourseImage] 保持一致的位图降级解码高度上限（物理像素），避免超长图按原尺寸解码爆显存。
  static const int _kMaxRasterDecodeHeight = 4096;

  ScalableImage? _si;
  String? _staticResvgSource;
  String? _animatedSource;
  ui.Image? _rasterImage;
  double? _rasterNaturalWidth;
  double? _rasterNaturalHeight;
  ui.Codec? _rasterCodec;
  Timer? _rasterFrameTimer;
  Duration? _rasterPendingFrameDuration;
  bool _rasterFrameDecoding = false;
  ui.FrameInfo? _bufferedRasterFrame;
  int _rasterFrameIndex = 0;
  int _rasterCompletedLoops = 0;
  int _rasterAnimGeneration = 0;
  double _decodeDpr = 1.0;
  double? _viewportWidth;
  final List<ui.Image> _pendingDisposeRasters = <ui.Image>[];
  _SvgEntry? _currentEntry;
  bool _error = false;
  Brightness? _brightness;
  PageRoute<dynamic>? _route;
  bool _tickerEnabled = true;
  bool _needsReloadOnVisible = false;
  Timer? _cookieExpiryTimer;
  int? _refreshRevision;
  int _loadRevision = 0;
  bool _usedInitialBytes = false;
  int _restoreRevision = 0;
  bool _cookieCheckScheduled = false;
  bool _cacheSnapshotToDisk = true;
  Object _session = Object();

  @override
  void initState() {
    super.initState();
    _SvgContentCache.ensureMemoryObserverRegistered();
    ensureExternalLifecycleObserverRegistered();
    AuthSession().generationChanges.addListener(_onSessionChanged);
    SvgImageCookies.revisionNotifier.addListener(_onCookieRevisionChanged);
    externalStateRevision.addListener(_onExternalStateRevisionChanged);
  }

  bool get _isCurrentlyVisible =>
      mounted && (_route?.isCurrent ?? true) && _tickerEnabled;

  void _cancelCookieExpiryTimer() {
    _cookieExpiryTimer?.cancel();
    _cookieExpiryTimer = null;
  }

  void _releaseRasterLater(ui.Image? image) {
    if (image == null) return;
    _pendingDisposeRasters.add(image);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pendingDisposeRasters.remove(image)) {
        image.dispose();
      }
    });
  }

  void _cancelRasterFrameTimer() {
    _rasterFrameTimer?.cancel();
    _rasterFrameTimer = null;
  }

  void _disposeRasterCodec() {
    _rasterAnimGeneration++;
    _cancelRasterFrameTimer();
    _rasterFrameDecoding = false;
    _bufferedRasterFrame?.image.dispose();
    _bufferedRasterFrame = null;
    _rasterPendingFrameDuration = null;
    _rasterFrameIndex = 0;
    _rasterCompletedLoops = 0;
    final codec = _rasterCodec;
    _rasterCodec = null;
    codec?.dispose();
  }

  void _clearDisplayedState() {
    _cancelCookieExpiryTimer();
    _disposeRasterCodec();
    final previousRaster = _rasterImage;
    _si = null;
    _staticResvgSource = null;
    _animatedSource = null;
    _rasterImage = null;
    _rasterNaturalWidth = null;
    _rasterNaturalHeight = null;
    _currentEntry = null;
    _error = false;
    _releaseRasterLater(previousRaster);
  }

  void _schedulePrivateCookieExpiry(_SvgEntry entry) {
    _cancelCookieExpiryTimer();
    if (entry.isAnonymous) return;
    final until = entry.earliestCookieValidUntil;
    if (until == null) return;
    final delay = until.difference(DateTime.now());
    final wait = delay.isNegative ? Duration.zero : delay;
    _cookieExpiryTimer = Timer(wait, () {
      _cookieExpiryTimer = null;
      if (!mounted || !identical(_currentEntry, entry)) return;
      unawaited(
        _verifyDisplayedCookieOnChange(
          entry,
          isVisible: _isCurrentlyVisible,
          forceRefreshCookie: true,
        ),
      );
    });
  }

  void _onSessionChanged() {
    if (!mounted || _brightness == null) return;
    // 账号切换后作废尚未消费的旧账号 initialBytes，防止把上一账号内容当成新账号展示。
    _usedInitialBytes = true;
    _needsReloadOnVisible = false;
    setState(_clearDisplayedState);
    if (_isCurrentlyVisible) {
      _restoreOrLoad();
    } else {
      _needsReloadOnVisible = true;
    }
  }

  void _onCookieRevisionChanged() {
    if (!mounted || _brightness == null || _cookieCheckScheduled) return;
    _cookieCheckScheduled = true;
    scheduleMicrotask(() {
      _cookieCheckScheduled = false;
      if (!mounted || _brightness == null) return;
      final entry = _currentEntry;
      if (entry == null) return;
      if (entry.cookieRevision == SvgImageCookies.revision &&
          !entry.isCookieExpired(DateTime.now())) {
        return;
      }
      final isVisible = _isCurrentlyVisible;
      // 非匿名私有图无论当前是否在顶层都立即核验，避免残留上一身份内容；
      // 匿名图仅在当前可见时轻量核验是否新增了该域 Cookie。
      if (!entry.isAnonymous || isVisible) {
        unawaited(_verifyDisplayedCookieOnChange(entry, isVisible: isVisible));
      }
    });
  }

  Future<void> _verifyDisplayedCookieOnChange(
    _SvgEntry entry, {
    required bool isVisible,
    bool forceRefreshCookie = false,
  }) async {
    final restoreRevision = _restoreRevision;
    final session = _session;
    final cacheKey = _cacheKey;
    final otherThemeKey = _otherThemeCacheKey;
    final matches = await _verifyEntryHops(
      entry,
      refresh: forceRefreshCookie,
    );
    if (!mounted ||
        !identical(session, _session) ||
        cacheKey != _cacheKey ||
        !identical(_currentEntry, entry)) {
      return;
    }
    final supersededByNewOperation = restoreRevision != _restoreRevision;
    if (!matches || !_isEntryCurrentForDisplay(entry)) {
      _SvgContentCache.remove(cacheKey);
      _SvgContentCache.remove(otherThemeKey);
      _SvgContentCache.session(session).remove(cacheKey);
      _SvgContentCache.session(session).remove(otherThemeKey);
      // 哪怕已有主动刷新在途，发现当前展示的私有图已过期/换身份也必须立刻撤下，
      // 避免刷新失败后私有旧图继续驻留屏幕。
      if (!entry.isAnonymous || !_isEntryAlive(entry)) {
        setState(_clearDisplayedState);
      }
      if (supersededByNewOperation) return;
      if (isVisible || _isCurrentlyVisible) {
        _needsReloadOnVisible = false;
        _load(revalidate: true);
      } else {
        _needsReloadOnVisible = true;
      }
      return;
    }
    _schedulePrivateCookieExpiry(entry);
    _resumeRasterAnimationIfNeeded();
  }

  void _onExternalStateRevisionChanged() {
    if (!mounted || _brightness == null) return;
    if (_isCurrentlyVisible) {
      _revalidateDynamicInBackground();
    }
  }

  void _reconcileVisibilityResume() {
    if (_needsReloadOnVisible || _currentEntry == null) {
      _needsReloadOnVisible = false;
      _restoreOrLoad();
      return;
    }
    final entry = _currentEntry!;
    if (!_isEntryAlive(entry)) {
      setState(_clearDisplayedState);
      _restoreOrLoad();
      return;
    }
    if (entry.externalStateRevision != externalStateRevision.value) {
      _revalidateDynamicInBackground();
      return;
    }
    if (entry.cookieRevision != SvgImageCookies.revision ||
        entry.isCookieExpired(DateTime.now())) {
      unawaited(
        _verifyDisplayedCookieOnChange(
          entry,
          isVisible: true,
          forceRefreshCookie: entry.isCookieExpired(DateTime.now()),
        ),
      );
      return;
    }
    _resumeRasterAnimationIfNeeded();
  }

  String get _cacheKey =>
      '${widget.url}|${_brightness == Brightness.dark ? 'd' : 'l'}';

  String get _otherThemeCacheKey =>
      '${widget.url}|${_brightness == Brightness.dark ? 'l' : 'd'}';

  static ImageHttpCachePolicy? _policyForBucket(String url, String? bucket) {
    if (bucket == null) return null;
    return BlobImageCache.svgPolicy(bucket, url);
  }

  static ({String bucket, ImageHttpCachePolicy policy})? _matchingBlobPolicy(
    String url,
    String hash, {
    String? preferredBucket,
  }) {
    final buckets = preferredBucket != null
        ? <String>[preferredBucket]
        : const [BlobImageCache.contentBucket, BlobImageCache.originalBucket];
    for (final bucket in buckets) {
      final policy = BlobImageCache.svgPolicy(bucket, url);
      if (policy != null && policy.contentHash == hash) {
        return (bucket: bucket, policy: policy);
      }
    }
    return null;
  }

  bool _isEntryAlive(_SvgEntry entry) {
    if (entry.generation != AuthSession().generation) return false;
    if (entry.urlRevocation != SvgImageCookies.urlRevocationOf(widget.url)) {
      return false;
    }
    if (entry.backedByBlobPolicy) {
      final active = _policyForBucket(widget.url, entry.sourceBucket);
      if (!identical(active, entry.policy)) {
        return false;
      }
    }
    return true;
  }

  bool _isEntryCurrentForDisplay(_SvgEntry entry) =>
      _isEntryAlive(entry) &&
      entry.cookieRevision == SvgImageCookies.revision &&
      !entry.isCookieExpired(DateTime.now());

  /// 整条凭据链的原子核验：核验期间若账号或 Cookie 代次发生变化，
  /// 立即丢弃本轮临时结果并重试，确保最终一次性提交的每跳均属于同一代次且均未过期。
  static Future<bool> _verifyEntryHops(
    _SvgEntry entry, {
    bool refresh = false,
  }) async {
    if (entry.credentialHops.isEmpty) return false;
    for (var attempt = 0; attempt < 3; attempt++) {
      final startGeneration = AuthSession().generation;
      if (entry.generation != startGeneration) return false;
      final startRevision = SvgImageCookies.revision;
      final updatedHops = <SvgImageCredentialHop>[];
      var supersededByRevision = false;
      for (final hop in entry.credentialHops) {
        final snapshot = await SvgImageCookies.forRequest(
          hop.uri,
          refresh: refresh || attempt > 0,
        );
        if (AuthSession().generation != startGeneration) return false;
        if (SvgImageCookies.revision != startRevision) {
          supersededByRevision = true;
          break;
        }
        if (!snapshot.isValidFor(hop.uri) ||
            hop.cacheKeyFrom(snapshot) != hop.cacheKey) {
          return false;
        }
        updatedHops.add(hop.withValidUntil(snapshot.validUntil));
      }
      if (supersededByRevision) continue;
      final now = DateTime.now();
      if (AuthSession().generation != startGeneration ||
          SvgImageCookies.revision != startRevision ||
          updatedHops.any(
            (hop) => hop.validUntil == null || !now.isBefore(hop.validUntil!),
          )) {
        continue;
      }
      entry.credentialHops = List<SvgImageCredentialHop>.unmodifiable(
        updatedHops,
      );
      entry.cookieRevision = startRevision;
      return true;
    }
    return false;
  }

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
    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    final becameVisible = !_tickerEnabled && tickerEnabled;
    _tickerEnabled = tickerEnabled;
    if (!tickerEnabled) {
      _cancelRasterFrameTimer();
    }
    _decodeDpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    _viewportWidth = MediaQuery.maybeSizeOf(context)?.width;

    final revision = SvgPresentationScope.revisionOf(context);
    final refresh = _refreshRevision != null && revision != _refreshRevision;
    _refreshRevision = revision;
    final b = Theme.of(context).brightness;
    if (b != _brightness || sessionChanged) {
      _brightness = b;
      _needsReloadOnVisible = false;
      _clearDisplayedState();
      _restoreOrLoad();
    } else if (refresh) {
      _needsReloadOnVisible = false;
      _load(revalidate: true);
    } else if (becameVisible && (_route?.isCurrent ?? true)) {
      _reconcileVisibilityResume();
    }
  }

  @override
  void didPushNext() {
    _cancelRasterFrameTimer();
  }

  @override
  void didPopNext() {
    if (!_tickerEnabled) return;
    _reconcileVisibilityResume();
  }

  @override
  void dispose() {
    _cancelCookieExpiryTimer();
    _disposeRasterCodec();
    AuthSession().generationChanges.removeListener(_onSessionChanged);
    SvgImageCookies.revisionNotifier.removeListener(_onCookieRevisionChanged);
    externalStateRevision.removeListener(_onExternalStateRevisionChanged);
    contentPageRouteObserver.unsubscribe(this);
    super.dispose();
    _rasterImage?.dispose();
    _rasterImage = null;
    for (final img in _pendingDisposeRasters) {
      img.dispose();
    }
    _pendingDisposeRasters.clear();
  }

  @override
  void didUpdateWidget(covariant DiscourseSvgView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _usedInitialBytes = false;
      _needsReloadOnVisible = false;
      _clearDisplayedState();
      _restoreOrLoad();
    } else if ((widget._sniffedPayload != null &&
            !identical(oldWidget._sniffedPayload, widget._sniffedPayload)) ||
        (widget.initialBytes != null &&
            !identical(oldWidget.initialBytes, widget.initialBytes))) {
      _usedInitialBytes = true;
      _needsReloadOnVisible = false;
      _load(
        initialBytes: widget.initialBytes,
        sniffedPayload: widget._sniffedPayload,
      );
    }
  }

  Future<_RestoreOutcome> _verifyEntryCookieAndRestore(
    _SvgEntry entry, {
    required int restoreRevision,
    required Object session,
    required String cacheKey,
    required String otherThemeKey,
    required bool isOtherTheme,
  }) async {
    if (_isEntryCurrentForDisplay(entry)) {
      if (isOtherTheme) {
        _load(sourceEntry: entry);
      } else {
        _restore(entry);
      }
      return _RestoreOutcome.restored;
    }

    // 匿名公共图可先同步展示旧画面避免闪白，再异步核对是否新增了该域 Cookie。
    if (!isOtherTheme && entry.isAnonymous && _isEntryAlive(entry)) {
      _restore(entry);
    }
    final matches = await _verifyEntryHops(
      entry,
      refresh: entry.isCookieExpired(DateTime.now()),
    );
    // 仅视图卸载或被更新的加载/恢复取代才返回 cancelled；
    // 候选条目自身死亡（清缓存或策略替换）必须返回 stale 以允许调用方继续重拉。
    if (!mounted ||
        restoreRevision != _restoreRevision ||
        !identical(session, _session) ||
        cacheKey != _cacheKey) {
      return _RestoreOutcome.cancelled;
    }
    if (!matches || !_isEntryCurrentForDisplay(entry)) {
      _SvgContentCache.remove(cacheKey);
      _SvgContentCache.remove(otherThemeKey);
      _SvgContentCache.session(session).remove(cacheKey);
      _SvgContentCache.session(session).remove(otherThemeKey);
      if (identical(_currentEntry, entry)) {
        setState(_clearDisplayedState);
      }
      return _RestoreOutcome.stale;
    }

    if (isOtherTheme) {
      _load(sourceEntry: entry);
    } else if (!identical(_currentEntry, entry)) {
      _restore(entry);
    } else {
      _schedulePrivateCookieExpiry(entry);
    }
    return _RestoreOutcome.restored;
  }

  void _restoreOrLoad() async {
    final restoreRevision = ++_restoreRevision;
    final session = _session;
    final cacheKey = _cacheKey;
    final otherThemeKey = _otherThemeCacheKey;
    final sessionEntries = _SvgContentCache.session(session);
    final refreshRev = _refreshRevision ?? 0;

    // 显式传入的未消费载荷优先于同 URL 旧缓存，避免传入新 initialBytes 被历史条目吞掉。
    if (!_usedInitialBytes &&
        (widget._sniffedPayload != null || widget.initialBytes != null)) {
      final payload = widget._sniffedPayload;
      final bytes = widget.initialBytes;
      _usedInitialBytes = true;
      _load(
        revalidate: refreshRev > 0,
        initialBytes: bytes,
        sniffedPayload: payload,
      );
      return;
    }

    bool isStillCurrent() =>
        mounted &&
        restoreRevision == _restoreRevision &&
        identical(session, _session) &&
        cacheKey == _cacheKey;

    final displayed = sessionEntries[cacheKey];
    if (displayed != null &&
        displayed.refreshRevision == refreshRev &&
        _isEntryAlive(displayed)) {
      final outcome = await _verifyEntryCookieAndRestore(
        displayed,
        restoreRevision: restoreRevision,
        session: session,
        cacheKey: cacheKey,
        otherThemeKey: otherThemeKey,
        isOtherTheme: false,
      );
      if (outcome == _RestoreOutcome.cancelled) return;
      if (outcome == _RestoreOutcome.restored) {
        if (displayed.externalStateRevision != externalStateRevision.value &&
            !displayed.policy.isFresh(DateTime.now())) {
          _load(revalidate: true);
        } else {
          displayed.externalStateRevision = externalStateRevision.value;
        }
        return;
      }
    }

    // 若当前页面未触发过主动刷新，可直接复用全局运行期内存池（跨帖秒开同一签名）。
    if (refreshRev == 0) {
      final global = _SvgContentCache.get(cacheKey);
      if (global != null) {
        if (!global.shareableGlobally || !_isEntryAlive(global)) {
          _SvgContentCache.remove(cacheKey);
        } else {
          final outcome = await _verifyEntryCookieAndRestore(
            global,
            restoreRevision: restoreRevision,
            session: session,
            cacheKey: cacheKey,
            otherThemeKey: otherThemeKey,
            isOtherTheme: false,
          );
          if (outcome == _RestoreOutcome.cancelled) return;
          if (outcome == _RestoreOutcome.restored) {
            if (!isStillCurrent() || !_isEntryCurrentForDisplay(global)) return;
            _SvgContentCache.remember(session, cacheKey, global);
            if (global.externalStateRevision != externalStateRevision.value &&
                !global.policy.isFresh(DateTime.now())) {
              _load(revalidate: true);
            } else {
              global.externalStateRevision = externalStateRevision.value;
            }
            return;
          }
        }
      }
    }

    final sessionOther = sessionEntries[otherThemeKey];
    _SvgEntry? otherTheme;
    if (sessionOther != null &&
        sessionOther.refreshRevision == refreshRev &&
        _isEntryAlive(sessionOther)) {
      otherTheme = sessionOther;
    } else if (refreshRev == 0) {
      final candidate = _SvgContentCache.get(otherThemeKey);
      if (candidate != null) {
        if (!candidate.shareableGlobally || !_isEntryAlive(candidate)) {
          _SvgContentCache.remove(otherThemeKey);
        } else {
          otherTheme = candidate;
        }
      }
    }
    if (otherTheme != null) {
      final outcome = await _verifyEntryCookieAndRestore(
        otherTheme,
        restoreRevision: restoreRevision,
        session: session,
        cacheKey: cacheKey,
        otherThemeKey: otherThemeKey,
        isOtherTheme: true,
      );
      if (outcome == _RestoreOutcome.cancelled) return;
      if (outcome == _RestoreOutcome.restored) {
        return;
      }
    }

    if (!isStillCurrent()) return;

    // 本页触发主动刷新后，刚滚入视口的旧条目在仍存活且匿名时先保留原画面防闪白，再校验更新。
    if (displayed != null && _isEntryAlive(displayed) && displayed.isAnonymous) {
      _restore(displayed);
    } else if (refreshRev > 0) {
      final global = _SvgContentCache.get(cacheKey);
      if (global != null && _isEntryAlive(global) && global.isAnonymous) {
        _restore(global);
      }
    }

    final payload = _usedInitialBytes ? null : widget._sniffedPayload;
    final bytes = _usedInitialBytes ? null : widget.initialBytes;
    _usedInitialBytes = true;
    _load(
      revalidate: refreshRev > 0,
      initialBytes: bytes,
      sniffedPayload: payload,
    );
  }

  /// 从内置浏览器/登录页/CF 验证返回或从后台切回前台时的静默后台更新：
  /// - 仍在 HTTP 有效期内且 Cookie 未变的静态图直接跳过；
  /// - 非新鲜动态图（如 `no-store` / `max-age=0`）保留现有画面不闪白，后台拉取后无缝替换；
  /// - 带 Cookie 私有图若任意一跳实际 Cookie 已变化，先清旧图再重拉避免短暂展示旧身份内容。
  void _revalidateDynamicInBackground() async {
    final entry = _currentEntry;
    if (entry == null) {
      _restoreOrLoad();
      return;
    }
    if (!_isEntryAlive(entry)) {
      setState(_clearDisplayedState);
      _restoreOrLoad();
      return;
    }

    final restoreRevision = ++_restoreRevision;
    final session = _session;
    final cacheKey = _cacheKey;
    final otherThemeKey = _otherThemeCacheKey;
    final targetExternalRev = externalStateRevision.value;
    final matches = await _verifyEntryHops(entry, refresh: true);
    if (!mounted ||
        restoreRevision != _restoreRevision ||
        !identical(session, _session) ||
        cacheKey != _cacheKey) {
      return;
    }

    if (!matches || !_isEntryCurrentForDisplay(entry)) {
      _SvgContentCache.remove(cacheKey);
      _SvgContentCache.remove(otherThemeKey);
      _SvgContentCache.session(session).remove(cacheKey);
      _SvgContentCache.session(session).remove(otherThemeKey);
      if (!entry.isAnonymous || !_isEntryAlive(entry)) {
        setState(_clearDisplayedState);
      }
      _load(revalidate: true);
      return;
    }

    _schedulePrivateCookieExpiry(entry);
    if (entry.policy.isFresh(DateTime.now())) {
      entry.externalStateRevision = targetExternalRev;
      _resumeRasterAnimationIfNeeded();
      return;
    }
    _load(revalidate: true);
  }

  static Duration _normalizeRasterFrameDuration(Duration duration) =>
      duration <= Duration.zero
      ? const Duration(milliseconds: 100)
      : duration;

  /// 本地解码非 SVG 位图降级响应（不进入全局 `ImageCache`）：
  /// - 按显示宽度×DPR 与 4096 物理像素高度上限等比缩小解码（与 [DiscourseImage] 对齐）；
  /// - 静态图立即释放 codec，多帧动图（GIF/动画 WebP/APNG）保留 codec 交由状态机逐帧播放。
  static Future<
    ({
      ui.Image image,
      ui.Codec? animatedCodec,
      Duration firstFrameDuration,
      double naturalWidth,
      double naturalHeight,
    })
  >
  _decodeRasterBytes(
    Uint8List bytes, {
    required int maxWidth,
    required int maxHeight,
  }) async {
    ui.Codec? codec;
    double? intrinsicWidth;
    double? intrinsicHeight;
    var keepCodec = false;
    try {
      if (bytesLookLikeAvif(bytes) && AndroidAvifDecoder.isAvailable) {
        final avifSize = avifIntrinsicSize(bytes);
        if (avifSize != null) {
          intrinsicWidth = avifSize.$1.toDouble();
          intrinsicHeight = avifSize.$2.toDouble();
        }
        final avifMaxDim = DiscourseSvgView.computeRasterAvifMaxDim(
          maxWidth: maxWidth,
          maxHeight: maxHeight,
          maxDisplayDim: AndroidAvifDecoder.maxDisplayDim,
          intrinsicSize: avifSize,
        );
        codec = await AndroidAvifDecoder.instantiateCodec(
          bytes,
          maxDim: avifMaxDim,
        );
      }
      if (codec == null) {
        final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
        // instantiateImageCodecWithSize 内部负责消费并释放 buffer，调用方只需释放 codec。
        codec = await PaintingBinding.instance.instantiateImageCodecWithSize(
          buffer,
          getTargetSize: (int srcW, int srcH) {
            if (srcW > 0 && srcH > 0) {
              intrinsicWidth = srcW.toDouble();
              intrinsicHeight = srcH.toDouble();
              if (srcW <= maxWidth && srcH <= maxHeight) {
                return ui.TargetImageSize(width: srcW, height: srcH);
              }
              final scale = math.min(maxWidth / srcW, maxHeight / srcH);
              return ui.TargetImageSize(
                width: (srcW * scale).round().clamp(1, maxWidth),
                height: (srcH * scale).round().clamp(1, maxHeight),
              );
            }
            return const ui.TargetImageSize();
          },
        );
      }
      final frame = await codec.getNextFrame();
      final isMultiFrame = codec.frameCount > 1;
      keepCodec = isMultiFrame;
      return (
        image: frame.image,
        animatedCodec: isMultiFrame ? codec : null,
        firstFrameDuration: frame.duration,
        naturalWidth: intrinsicWidth ?? frame.image.width.toDouble(),
        naturalHeight: intrinsicHeight ?? frame.image.height.toDouble(),
      );
    } finally {
      if (!keepCodec) {
        codec?.dispose();
      }
    }
  }

  void _commitRasterFrame(ui.Codec codec, ui.FrameInfo nextFrame) {
    final previousRaster = _rasterImage;
    setState(() {
      _rasterImage = nextFrame.image;
    });
    if (!identical(previousRaster, nextFrame.image)) {
      _releaseRasterLater(previousRaster);
    }
    _rasterFrameIndex = (_rasterFrameIndex + 1) % codec.frameCount;
    if (_rasterFrameIndex == codec.frameCount - 1) {
      _rasterCompletedLoops++;
      if (codec.repetitionCount >= 0 &&
          _rasterCompletedLoops > codec.repetitionCount) {
        _disposeRasterCodec();
        return;
      }
    }
    _rasterPendingFrameDuration = nextFrame.duration;
    _scheduleNextRasterFrame();
  }

  void _resumeRasterAnimationIfNeeded() {
    if (!_isCurrentlyVisible || _rasterCodec == null) return;
    final buffered = _bufferedRasterFrame;
    if (buffered != null) {
      _bufferedRasterFrame = null;
      final entry = _currentEntry;
      if (entry == null || !_isEntryCurrentForDisplay(entry)) {
        buffered.image.dispose();
        if (entry != null) {
          unawaited(
            _verifyDisplayedCookieOnChange(
              entry,
              isVisible: true,
              forceRefreshCookie: entry.isCookieExpired(DateTime.now()),
            ),
          );
        }
        return;
      }
      _commitRasterFrame(_rasterCodec!, buffered);
      return;
    }
    if (_rasterFrameTimer != null || _rasterFrameDecoding) return;
    _scheduleNextRasterFrame();
  }

  void _scheduleNextRasterFrame() {
    _cancelRasterFrameTimer();
    final codec = _rasterCodec;
    if (!_isCurrentlyVisible ||
        codec == null ||
        codec.frameCount <= 1 ||
        _rasterFrameDecoding) {
      return;
    }
    final delay = _normalizeRasterFrameDuration(
      _rasterPendingFrameDuration ?? const Duration(milliseconds: 100),
    );
    final animGen = _rasterAnimGeneration;
    _rasterFrameTimer = Timer(delay, () {
      _rasterFrameTimer = null;
      unawaited(_advanceRasterFrame(animGen, codec));
    });
  }

  Future<void> _advanceRasterFrame(int animGen, ui.Codec codec) async {
    if (!mounted ||
        animGen != _rasterAnimGeneration ||
        !identical(_rasterCodec, codec) ||
        !_isCurrentlyVisible ||
        _rasterFrameDecoding) {
      return;
    }
    final entry = _currentEntry;
    if (entry == null || !_isEntryCurrentForDisplay(entry)) {
      if (entry != null) {
        unawaited(
          _verifyDisplayedCookieOnChange(
            entry,
            isVisible: true,
            forceRefreshCookie: entry.isCookieExpired(DateTime.now()),
          ),
        );
      }
      return;
    }
    _rasterFrameDecoding = true;
    final ui.FrameInfo nextFrame;
    try {
      final hook = DiscourseSvgView.debugGetNextRasterFrameForTesting;
      nextFrame = hook != null ? await hook(codec) : await codec.getNextFrame();
    } catch (_) {
      if (mounted &&
          animGen == _rasterAnimGeneration &&
          identical(_rasterCodec, codec)) {
        _disposeRasterCodec();
      }
      return;
    } finally {
      if (animGen == _rasterAnimGeneration) {
        _rasterFrameDecoding = false;
      }
    }
    if (!mounted ||
        animGen != _rasterAnimGeneration ||
        !identical(_rasterCodec, codec)) {
      nextFrame.image.dispose();
      return;
    }
    if (!identical(_currentEntry, entry) || !_isEntryCurrentForDisplay(entry)) {
      nextFrame.image.dispose();
      unawaited(
        _verifyDisplayedCookieOnChange(
          entry,
          isVisible: _isCurrentlyVisible,
          forceRefreshCookie: entry.isCookieExpired(DateTime.now()),
        ),
      );
      return;
    }
    if (!_isCurrentlyVisible) {
      // 解码等待期间页面被隐藏或 TickerMode 关闭：不提交帧也不推进循环计数，
      // 暂存已解出帧待恢复可见时复核提交（销毁/切号时由 _disposeRasterCodec 释放）。
      _bufferedRasterFrame?.image.dispose();
      _bufferedRasterFrame = nextFrame;
      return;
    }
    _commitRasterFrame(codec, nextFrame);
  }

  void _restore(
    _SvgEntry entry, {
    ui.Image? rasterImage,
    ui.Codec? rasterCodec,
    Duration? firstRasterFrameDuration,
    double? rasterNaturalWidth,
    double? rasterNaturalHeight,
  }) {
    _needsReloadOnVisible = false;
    _disposeRasterCodec();
    final previousRaster = _rasterImage;
    _rasterCodec = rasterCodec;
    _rasterFrameIndex = 0;
    _rasterCompletedLoops = 0;
    _rasterPendingFrameDuration = firstRasterFrameDuration;
    setState(() {
      _error = false;
      _currentEntry = entry;
      _si = entry.si;
      _staticResvgSource = entry.staticResvgSource;
      _animatedSource = entry.animatedSource;
      _rasterImage = rasterImage;
      _rasterNaturalWidth = rasterNaturalWidth;
      _rasterNaturalHeight = rasterNaturalHeight;
      _cacheSnapshotToDisk = !entry.policy.noStore && entry.backedByBlobPolicy;
    });
    if (!identical(previousRaster, rasterImage)) {
      _releaseRasterLater(previousRaster);
    }
    _schedulePrivateCookieExpiry(entry);
    if (rasterCodec != null) {
      _scheduleNextRasterFrame();
    }
  }

  Future<void> _load({
    bool revalidate = false,
    Uint8List? initialBytes,
    _SniffedSvgPayload? sniffedPayload,
    _SvgEntry? sourceEntry,
    bool allowRetryOnDead = true,
  }) async {
    _restoreRevision++;
    final url = widget.url;
    final cacheKey = _cacheKey;
    final otherThemeKey = _otherThemeCacheKey;
    final revision = ++_loadRevision;
    final session = _session;
    final generation = AuthSession().generation;
    final cookieRevision = SvgImageCookies.revision;

    // 区分网络加载、主题重解析与嗅探载荷各自的合并键；
    // 外部传入的 initialBytes 与失效降级重试不跨视图合并，避免搭便车或复用到刚判死的 Future。
    final bool useFlightSharing = initialBytes == null && allowRetryOnDead;
    final flights = _SvgContentCache.pending(session);
    final String? flightKey;
    if (!useFlightSharing) {
      flightKey = null;
    } else if (sourceEntry != null) {
      flightKey =
          'theme|${identityHashCode(sourceEntry)}|$cacheKey|$generation|$cookieRevision';
    } else if (sniffedPayload != null) {
      flightKey =
          'sniff|${identityHashCode(sniffedPayload)}|$cacheKey|$generation|$cookieRevision';
    } else {
      flightKey =
          'net|$cacheKey|$generation|$cookieRevision|${externalStateRevision.value}|${_refreshRevision ?? 0}|$revalidate';
    }

    bool isCurrent() =>
        mounted &&
        identical(session, _session) &&
        _cacheKey == cacheKey &&
        revision == _loadRevision &&
        generation == AuthSession().generation;

    Future<_SvgEntry> runFetch() => _fetchEntry(
      url,
      dark: _brightness == Brightness.dark,
      revalidate: revalidate,
      initialBytes: initialBytes,
      sniffedPayload: sniffedPayload,
      sourceEntry: sourceEntry,
      refreshRevision: _refreshRevision ?? 0,
    );

    final future = flightKey != null
        ? flights.putIfAbsent(flightKey, runFetch)
        : runFetch();
    void handleDeadOrUnverifiedEntry() {
      if (flightKey != null && identical(flights[flightKey], future)) {
        flights.remove(flightKey);
      }
      if (allowRetryOnDead) {
        _load(revalidate: true, allowRetryOnDead: false);
        return;
      }
      final existing = _currentEntry;
      if (existing != null &&
          !existing.isAnonymous &&
          !_isEntryCurrentForDisplay(existing)) {
        setState(() {
          _clearDisplayedState();
          _error = true;
        });
        return;
      }
      if (_si == null &&
          _staticResvgSource == null &&
          _animatedSource == null &&
          _rasterImage == null) {
        setState(() => _error = true);
      }
    }

    try {
      final entry = await future;
      if (!isCurrent()) return;
      if (!_isEntryAlive(entry)) {
        // 并发同 URL no-store 楼层乱序完成时，若其他楼层已将更新且仍存活的同主题条目
        // 写入会话或全局池（非主动刷新且非外部显式 initialBytes），直接核验复用避免互相踢死重拉。
        if (!revalidate && initialBytes == null && sourceEntry == null) {
          final minRev = _refreshRevision ?? 0;
          final sessionHit = _SvgContentCache.session(session)[cacheKey];
          final globalHit = minRev == 0 ? _SvgContentCache.get(cacheKey) : null;
          final replacement =
              (sessionHit != null &&
                  sessionHit.refreshRevision >= minRev &&
                  _isEntryAlive(sessionHit))
              ? sessionHit
              : (globalHit != null &&
                    globalHit.shareableGlobally &&
                    _isEntryAlive(globalHit))
              ? globalHit
              : null;
          if (replacement != null) {
            final ready =
                _isEntryCurrentForDisplay(replacement) ||
                await _verifyEntryHops(
                  replacement,
                  refresh: replacement.isCookieExpired(DateTime.now()),
                );
            if (!isCurrent()) return;
            if (ready && _isEntryCurrentForDisplay(replacement)) {
              if (replacement.rememberInSession) {
                _SvgContentCache.remember(session, cacheKey, replacement);
              }
              if (replacement.naturalWidth != null &&
                  replacement.naturalHeight != null) {
                MediaGeometryMemo.remember(
                  url,
                  replacement.naturalWidth!,
                  replacement.naturalHeight!,
                );
              }
              _restore(replacement);
              return;
            }
          }
        }
        // 无论原本来自嗅探、initialBytes、跨主题重解析还是普通下载，
        // 条目在解析/交付前已失效时先清理旧在途句柄并降级重试一次干净网络拉取；
        // 重试耗尽且无可展示内容时切入错误态，避免永久卡在占位。
        handleDeadOrUnverifiedEntry();
        return;
      }
      if (!_isEntryCurrentForDisplay(entry)) {
        final matches = await _verifyEntryHops(
          entry,
          refresh: entry.isCookieExpired(DateTime.now()),
        );
        if (!isCurrent()) return;
        if (!matches || !_isEntryCurrentForDisplay(entry)) {
          handleDeadOrUnverifiedEntry();
          return;
        }
      }
      ({
        ui.Image image,
        ui.Codec? animatedCodec,
        Duration firstFrameDuration,
        double naturalWidth,
        double naturalHeight,
      })?
      decodedRaster;
      if (entry.rasterBytes != null) {
        // 同 URL 首次从 SVG 切为位图/动图：清除旧 SVG 内存共享缓存，
        // 按正文宽度与 4096 高度上限本地解码（不进入全局 ImageCache），并复核解码期间未失效。
        _SvgContentCache.remove(cacheKey);
        _SvgContentCache.remove(otherThemeKey);
        _SvgContentCache.session(session).remove(cacheKey);
        _SvgContentCache.session(session).remove(otherThemeKey);
        final logicalWidth = widget.width ?? _viewportWidth;
        final maxWidth = logicalWidth != null && logicalWidth > 0
            ? (logicalWidth * _decodeDpr).round().clamp(1, 1 << 16)
            : (1 << 16);
        final maxHeight = widget.height != null && widget.height! > 0
            ? (widget.height! * _decodeDpr)
                  .round()
                  .clamp(1, _kMaxRasterDecodeHeight)
            : _kMaxRasterDecodeHeight;
        decodedRaster = await _decodeRasterBytes(
          entry.rasterBytes!,
          maxWidth: maxWidth,
          maxHeight: maxHeight,
        );
        if (!isCurrent()) {
          decodedRaster.image.dispose();
          decodedRaster.animatedCodec?.dispose();
          return;
        }
        if (!_isEntryAlive(entry) || !_isEntryCurrentForDisplay(entry)) {
          decodedRaster.image.dispose();
          decodedRaster.animatedCodec?.dispose();
          handleDeadOrUnverifiedEntry();
          return;
        }
      }
      if (entry.rememberInSession) {
        _SvgContentCache.remember(session, cacheKey, entry);
        if (sourceEntry == null) {
          _SvgContentCache.session(session).remove(otherThemeKey);
        }
      }
      if (sourceEntry == null && entry.shareableGlobally) {
        _SvgContentCache.remove(otherThemeKey);
      }
      if (entry.shareableGlobally) {
        _SvgContentCache.put(cacheKey, entry);
      }
      // 仅在条目通过存活与凭据核验正式接受交付后写入共享几何备忘，
      // 防止乱序完成的旧响应覆写新响应的记忆尺寸。
      if (decodedRaster != null &&
          decodedRaster.naturalWidth > 0 &&
          decodedRaster.naturalHeight > 0) {
        MediaGeometryMemo.remember(
          url,
          decodedRaster.naturalWidth,
          decodedRaster.naturalHeight,
        );
      } else if (entry.naturalWidth != null && entry.naturalHeight != null) {
        MediaGeometryMemo.remember(url, entry.naturalWidth!, entry.naturalHeight!);
      }
      _restore(
        entry,
        rasterImage: decodedRaster?.image,
        rasterCodec: decodedRaster?.animatedCodec,
        firstRasterFrameDuration: decodedRaster?.firstFrameDuration,
        rasterNaturalWidth: decodedRaster?.naturalWidth,
        rasterNaturalHeight: decodedRaster?.naturalHeight,
      );
      if (sourceEntry != null) {
        // 跨主题重解析先展示目标主题画面防闪白，同时补做与同主题命中一致的外部代次过期检查：
        // 若外部操作已推进代次且 HTTP 策略已过期，保留当前画面并在后台重验更新。
        if (entry.externalStateRevision != externalStateRevision.value &&
            !entry.policy.isFresh(DateTime.now())) {
          _load(revalidate: true);
        } else {
          entry.externalStateRevision = externalStateRevision.value;
        }
      }
    } catch (_) {
      if (!isCurrent()) return;
      final existing = _currentEntry;
      if (existing != null && !existing.isAnonymous) {
        // 刷新失败时检查保留的私有旧图是否仍有效；已失效则立即撤图，仍有效则确保到期 Timer 存活。
        if (!_isEntryCurrentForDisplay(existing)) {
          setState(() {
            _clearDisplayedState();
            _error = true;
          });
          return;
        }
        if (_cookieExpiryTimer == null) {
          _schedulePrivateCookieExpiry(existing);
        }
      }
      if (_si == null &&
          _staticResvgSource == null &&
          _animatedSource == null &&
          _rasterImage == null) {
        setState(() => _error = true);
      }
    } finally {
      if (flightKey != null && identical(flights[flightKey], future)) {
        flights.remove(flightKey);
      }
    }
  }

  static Future<_SvgEntry> _fetchEntry(
    String url, {
    required bool dark,
    required bool revalidate,
    Uint8List? initialBytes,
    _SniffedSvgPayload? sniffedPayload,
    _SvgEntry? sourceEntry,
    required int refreshRevision,
  }) async {
    if (sourceEntry != null) {
      final document = await PreparedSvg.fromSource(
        sourceEntry.rawSource,
        usage: SvgUsage.content,
        dark: dark,
      );
      return _parseEntry(
        document,
        sourceEntry.policy,
        sourceBucket: sourceEntry.sourceBucket,
        shareableGlobally: sourceEntry.shareableGlobally,
        rememberInSession: sourceEntry.rememberInSession,
        hasSetCookie: sourceEntry.hasSetCookie,
        generation: sourceEntry.generation,
        cookieRevision: sourceEntry.cookieRevision,
        externalStateRevision: sourceEntry.externalStateRevision,
        credentialHops: sourceEntry.credentialHops,
        refreshRevision: refreshRevision,
        urlRevocation: sourceEntry.urlRevocation,
      );
    }

    final int fallbackGeneration;
    final int fallbackCookieRevision;
    final int requestExternalRev;
    final int preFetchUrlRevocation;
    final String? preferredBucket;
    final Uint8List bytes;
    final bool isExternalInitialBytes =
        sniffedPayload == null && initialBytes != null;

    if (sniffedPayload != null) {
      fallbackGeneration = sniffedPayload.generation;
      fallbackCookieRevision = sniffedPayload.cookieRevision;
      requestExternalRev = sniffedPayload.externalStateRevision;
      preFetchUrlRevocation = sniffedPayload.urlRevocation;
      preferredBucket = sniffedPayload.bucket;
      bytes = sniffedPayload.bytes;
    } else if (initialBytes != null) {
      fallbackGeneration = AuthSession().generation;
      fallbackCookieRevision = SvgImageCookies.revision;
      requestExternalRev = externalStateRevision.value;
      preFetchUrlRevocation = SvgImageCookies.urlRevocationOf(url);
      preferredBucket = null;
      bytes = initialBytes;
    } else {
      fallbackGeneration = AuthSession().generation;
      fallbackCookieRevision = SvgImageCookies.revision;
      requestExternalRev = externalStateRevision.value;
      preFetchUrlRevocation = SvgImageCookies.urlRevocationOf(url);
      preferredBucket = BlobImageCache.contentBucket;
      final mustRevalidateAfterRevoke = _mustRevalidateAfterRevoke(
        BlobImageCache.contentBucket,
        url,
        preFetchUrlRevocation,
      );
      bytes = await BlobImageCache.fetch(
        BlobImageCache.contentBucket,
        url,
        revalidate: revalidate || mustRevalidateAfterRevoke,
      );
    }
    final postFetchUrlRevocation = SvgImageCookies.urlRevocationOf(url);

    final bytesHash = await ImageHttpCachePolicy.contentDigest(bytes);
    final matched = _matchingBlobPolicy(
      url,
      bytesHash,
      preferredBucket: preferredBucket,
    );
    // 从响应字节实例本身取出原子绑定的逐跳凭据链（并发同 URL/跨桶绝不串扰）。
    // 所有经网络下载的 SVG 字节均必带 trace（要么完整，要么显式标记 isIncomplete）；
    // 同时核对 responseSeq，阻断不安全 304 复用后台待写旧 200 字节上残留的旧匿名 trace。
    final attachedTrace = SvgImageCookies.traceForBytes(bytes);
    final policyResponseSeq = matched?.policy.responseSeq;
    final traceMatchesPolicySeq =
        policyResponseSeq == null ||
        attachedTrace?.responseSeq == policyResponseSeq;
    final traceMatchesOriginAndBody =
        attachedTrace != null &&
        SvgImageCookies.canonicalUrlKey(attachedTrace.originUrl) ==
            SvgImageCookies.canonicalUrlKey(url) &&
        attachedTrace.contentHash == bytesHash &&
        attachedTrace.hops.isNotEmpty &&
        traceMatchesPolicySeq;
    final hasCompleteTrace =
        traceMatchesOriginAndBody && !attachedTrace.isIncomplete;

    final ImageHttpCachePolicy policy;
    final String? sourceBucket;
    final bool shareableGlobally;
    final bool rememberInSession;
    final bool hasSetCookie;
    final int entryGeneration;
    final int entryCookieRevision;
    final int entryUrlRevocation;
    final List<SvgImageCredentialHop> credentialHops;

    if (hasCompleteTrace) {
      entryGeneration = attachedTrace.generation;
      entryCookieRevision = attachedTrace.cookieRevision;
      entryUrlRevocation =
          attachedTrace.urlRevocation ?? preFetchUrlRevocation;
      hasSetCookie = attachedTrace.hasSetCookie;
      credentialHops = attachedTrace.hops;

      if (matched != null) {
        sourceBucket = matched.bucket;
        final basePolicy = matched.policy;
        final mustNoStore =
            basePolicy.noStore ||
            hasSetCookie ||
            attachedTrace.anyHopSentCookie;
        policy = mustNoStore && !basePolicy.noStore
            ? ImageHttpCachePolicy(
                freshUntil: DateTime.now(),
                cacheControl: 'no-store',
                contentHash: basePolicy.contentHash,
                cookieKey: basePolicy.cookieKey,
              )
            : basePolicy;
        // 外部传入的 initialBytes 仅允许在匿名且无 set-cookie 时共享；网络/嗅探只要无 set-cookie 即可共享。
        shareableGlobally =
            !hasSetCookie &&
            (!isExternalInitialBytes || !attachedTrace.anyHopSentCookie);
        rememberInSession = !isExternalInitialBytes || shareableGlobally;
      } else {
        sourceBucket = null;
        shareableGlobally = false;
        rememberInSession = false;
        policy = ImageHttpCachePolicy(
          freshUntil: DateTime.now(),
          cacheControl: 'no-store',
          contentHash: bytesHash,
        );
      }
    } else if (!isExternalInitialBytes &&
        matched != null &&
        !matched.policy.noStore &&
        matched.policy.isFresh(DateTime.now()) &&
        matched.policy.verifiedSingleHopAnonymous &&
        (matched.policy.verifiedUrlRevocation ?? 0) == postFetchUrlRevocation &&
        SvgImageCookieSnapshot.isAnonymousKey(matched.policy.cookieKey) &&
        (attachedTrace == null ||
            (policyResponseSeq != null &&
                attachedTrace.responseSeq != policyResponseSeq))) {
      // 确认来自已验证单跳公开磁盘缓存或安全单跳匿名 304 续期：
      // 仅当验证该策略时的撤销代次与当前 URL 撤销代次一致才恢复共享资格，
      // 杜绝另一桶触发撤销后旧磁盘条目重新获得当前撤销代次进入全局共享池。
      final snap = await SvgImageCookies.forRequest(Uri.parse(url));
      entryGeneration = fallbackGeneration;
      entryCookieRevision = fallbackCookieRevision;
      entryUrlRevocation = matched.policy.verifiedUrlRevocation ?? 0;
      hasSetCookie = false;
      sourceBucket = matched.bucket;
      policy = matched.policy;
      credentialHops = <SvgImageCredentialHop>[
        SvgImageCredentialHop(
          uri: Uri.parse(url),
          isRedirectHop: false,
          cacheKey: SvgImageCookieSnapshot.anonymousCacheKey,
          validUntil: snap.validUntil,
        ),
      ];
      final stillAnonymous = SvgImageCookieSnapshot.isAnonymousKey(
        snap.cacheKey,
      );
      shareableGlobally = stillAnonymous;
      rememberInSession = stillAnonymous;
    } else {
      // 缺少完整凭据链（不完整网络响应 isIncomplete、来源不明的外部 initialBytes、
      // 无 trace 的过期/no-store 响应或读盘期间被其他桶撤销的旧磁盘副本）：
      // 严禁合成匿名共享条目；且对来自旧磁盘/无 trace 非外部字节保留旧撤销代次，
      // 确保读盘期间发生撤销时 _isEntryAlive 精准判死并重发网络重验，绝不展示旧磁盘图。
      final snap = await SvgImageCookies.forRequest(Uri.parse(url));
      entryGeneration = attachedTrace?.generation ?? fallbackGeneration;
      entryCookieRevision =
          attachedTrace?.cookieRevision ?? fallbackCookieRevision;
      entryUrlRevocation = attachedTrace != null
          ? (attachedTrace.urlRevocation ?? preFetchUrlRevocation)
          : (!isExternalInitialBytes && matched != null)
          ? (matched.policy.verifiedUrlRevocation ?? 0)
          : (!isExternalInitialBytes
                ? preFetchUrlRevocation
                : postFetchUrlRevocation);
      hasSetCookie = attachedTrace?.hasSetCookie ?? false;
      sourceBucket = null;
      shareableGlobally = false;
      rememberInSession = false;
      policy = ImageHttpCachePolicy(
        freshUntil: DateTime.now(),
        cacheControl: 'no-store',
        cookieKey: traceMatchesOriginAndBody
            ? attachedTrace.hops.first.cacheKey
            : snap.cacheKey,
      );
      // 即使响应因 isIncomplete 禁止跨帖共享，只要来源、内容哈希与响应序号均核对通过
      // 且携带实际逐跳凭据链，仍保留真实 hops 供展示层安排目标跳短期 Cookie 的到期核验。
      credentialHops = traceMatchesOriginAndBody
          ? attachedTrace.hops
          : <SvgImageCredentialHop>[
              SvgImageCredentialHop(
                uri: Uri.parse(url),
                isRedirectHop: false,
                cacheKey: snap.cacheKey,
                validUntil: snap.validUntil,
              ),
            ];
    }

    // 此前按 SVG 路由进来的动态地址本次实际返回 PNG/JPEG/WebP/GIF/AVIF 等有效位图：
    // 直接交付给本地光栅降级分支渲染（不入共享池、不进全局 ImageCache），避免当前挂载破图；
    // HTML 错页等非位图非 SVG 正文仍进入解析报错分支展示破图。
    if (!SvgUtils.isSvgBytes(bytes) && SvgUtils.hasKnownRasterMagic(bytes)) {
      return _SvgEntry.raster(
        bytes,
        policy,
        refreshRevision,
        hasSetCookie: hasSetCookie,
        generation: entryGeneration,
        cookieRevision: entryCookieRevision,
        externalStateRevision: requestExternalRev,
        credentialHops: credentialHops,
        urlRevocation: entryUrlRevocation,
      );
    }

    final document = await PreparedSvg.fromBytes(
      bytes,
      usage: SvgUsage.content,
      dark: dark,
    );
    return _parseEntry(
      document,
      policy,
      sourceBucket: sourceBucket,
      shareableGlobally: shareableGlobally,
      rememberInSession: rememberInSession,
      hasSetCookie: hasSetCookie,
      generation: entryGeneration,
      cookieRevision: entryCookieRevision,
      externalStateRevision: requestExternalRev,
      credentialHops: credentialHops,
      refreshRevision: refreshRevision,
      urlRevocation: entryUrlRevocation,
    );
  }

  static Future<_SvgEntry> _parseEntry(
    PreparedSvg document,
    ImageHttpCachePolicy policy, {
    required String? sourceBucket,
    required bool shareableGlobally,
    required bool rememberInSession,
    required bool hasSetCookie,
    required int generation,
    required int cookieRevision,
    required int externalStateRevision,
    required List<SvgImageCredentialHop> credentialHops,
    required int refreshRevision,
    required int urlRevocation,
  }) async {
    DiscourseSvgView.debugParsedEntriesCount++;
    final rawContent = document.raw;
    final content = document.source;
    if (document.animated) {
      final geo = SvgUtils.rootGeometryOf(content);
      final width = geo.naturalW;
      final height =
          geo.naturalH ?? (width == null ? null : width / geo.aspect);
      return _SvgEntry.animated(
        content,
        policy,
        rawContent,
        refreshRevision,
        sourceBucket: sourceBucket,
        shareableGlobally: shareableGlobally,
        rememberInSession: rememberInSession,
        hasSetCookie: hasSetCookie,
        generation: generation,
        cookieRevision: cookieRevision,
        externalStateRevision: externalStateRevision,
        credentialHops: credentialHops,
        urlRevocation: urlRevocation,
        naturalWidth: (width != null && height != null && width > 0 && height > 0)
            ? width
            : null,
        naturalHeight: (width != null && height != null && width > 0 && height > 0)
            ? height
            : null,
      );
    }

    // 高复杂度静态 SVG 交由 Rust resvg 后台光栅化（不经 jovial_svg 矢量树全量解析）。
    if (document.useResvg) {
      final geo = SvgUtils.rootGeometryOf(content);
      final width = geo.naturalW;
      final height =
          geo.naturalH ?? (width == null ? null : width / geo.aspect);
      return _SvgEntry.staticResvg(
        content,
        policy,
        rawContent,
        refreshRevision,
        sourceBucket: sourceBucket,
        shareableGlobally: shareableGlobally,
        rememberInSession: rememberInSession,
        hasSetCookie: hasSetCookie,
        generation: generation,
        cookieRevision: cookieRevision,
        externalStateRevision: externalStateRevision,
        credentialHops: credentialHops,
        urlRevocation: urlRevocation,
        naturalWidth: (width != null && height != null && width > 0 && height > 0)
            ? width
            : null,
        naturalHeight: (width != null && height != null && width > 0 && height > 0)
            ? height
            : null,
      );
    }

    final si = await SvgImageCache.load(content);
    final viewport = si.viewport;
    return _SvgEntry.static_(
      si,
      policy,
      rawContent,
      refreshRevision,
      sourceBucket: sourceBucket,
      shareableGlobally: shareableGlobally,
      rememberInSession: rememberInSession,
      hasSetCookie: hasSetCookie,
      generation: generation,
      cookieRevision: cookieRevision,
      externalStateRevision: externalStateRevision,
      credentialHops: credentialHops,
      urlRevocation: urlRevocation,
      naturalWidth: viewport.width > 0 && viewport.height > 0
          ? viewport.width
          : null,
      naturalHeight: viewport.width > 0 && viewport.height > 0
          ? viewport.height
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_rasterImage != null) {
      final raw = RawImage(
        image: _rasterImage,
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        alignment: widget.alignment,
      );
      final naturalW = _rasterNaturalWidth ?? _rasterImage!.width.toDouble();
      final naturalH = _rasterNaturalHeight ?? _rasterImage!.height.toDouble();
      if (widget.width == null &&
          widget.height == null &&
          naturalW > 0 &&
          naturalH > 0) {
        return _wrapKnownGeometryBox(
          raw,
          naturalW: naturalW,
          naturalH: naturalH,
          alignment: widget.alignment,
        );
      }
      return raw;
    }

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
        sourceKey: widget.url,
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
      final vp = _si!.viewport;
      if (widget.width == null &&
          widget.height == null &&
          vp.width > 0 &&
          vp.height > 0) {
        return _wrapKnownGeometryBox(
          ScalableImageWidget(si: _si!, fit: widget.fit),
          naturalW: vp.width,
          naturalH: vp.height,
          alignment: widget.alignment,
        );
      }
      return SizedBox(
        width: widget.width ?? vp.width,
        height: widget.height ?? vp.height,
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

    final memo = widget.width == null && widget.height == null
        ? MediaGeometryMemo.peek(widget.url)
        : null;
    if (widget.placeholderBuilder != null) {
      final placeholder = widget.placeholderBuilder!(context);
      if (memo != null && memo.$1 > 0 && memo.$2 > 0) {
        return _wrapKnownGeometryBox(
          placeholder,
          naturalW: memo.$1,
          naturalH: memo.$2,
          alignment: widget.alignment,
        );
      }
      return placeholder;
    }
    if (memo != null && memo.$1 > 0 && memo.$2 > 0) {
      return _wrapKnownGeometryBox(
        const SizedBox.expand(),
        naturalW: memo.$1,
        naturalH: memo.$2,
        alignment: widget.alignment,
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
  static int _nextUrlVerdictRevision = 0;
  static int _evictedUrlVerdictFloor = 0;
  static final Map<String, int> _urlVerdictRevisions = <String, int>{};

  static int _urlVerdictRevisionOf(String url) =>
      _urlVerdictRevisions[url] ?? _evictedUrlVerdictFloor;

  static void _bumpUrlVerdictRevision(String url) {
    final next = ++_nextUrlVerdictRevision;
    _urlVerdictRevisions.remove(url);
    _urlVerdictRevisions[url] = next;
    while (_urlVerdictRevisions.length > 256) {
      final oldestKey = _urlVerdictRevisions.keys.first;
      final oldestVal = _urlVerdictRevisions.remove(oldestKey)!;
      if (oldestVal > _evictedUrlVerdictFloor) {
        _evictedUrlVerdictFloor = oldestVal;
      }
    }
  }

  bool? _isSvg;
  Uint8List? _initialBytes;
  _SniffedSvgPayload? _sniffedPayload;
  int _sniffRevision = 0;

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
    final sniffRev = ++_sniffRevision;
    _initialBytes = widget.initialBytes;
    _sniffedPayload = null;
    if (_initialBytes == null) {
      _isSvg = _verdicts[widget.url];
    } else {
      // 显示层内容嗅探仅校验真实字节正文，不受 HTTP image/svg+xml MIME 错页标记影响。
      final verdict = SvgUtils.isSvgContentBytes(_initialBytes!);
      _isSvg = verdict;
      if (verdict) {
        final trace = SvgImageCookies.traceForBytes(_initialBytes!);
        if (trace != null && trace.originUrl == widget.url) {
          _verdicts.remove(widget.url);
          _verdicts[widget.url] = true;
          while (_verdicts.length > 256) {
            _verdicts.remove(_verdicts.keys.first);
          }
        }
      } else {
        // 显式新字节已证实非 SVG：清除旧肯定记录并推进同 URL 共享嗅探版本，
        // 阻断其他同 URL 在途旧嗅探乱序写回过时的肯定判定。
        _verdicts.remove(widget.url);
        _bumpUrlVerdictRevision(widget.url);
      }
    }
    if (_isSvg == null) _sniff(sniffRev);
  }

  Future<void> _sniff(int sniffRev) async {
    final url = widget.url;
    final generation = AuthSession().generation;
    final cookieRevision = SvgImageCookies.revision;
    final externalRev = externalStateRevision.value;
    final preSniffUrlRevocation = SvgImageCookies.urlRevocationOf(url);
    final urlVerdictRev = _urlVerdictRevisionOf(url);
    final mustRevalidateAfterRevoke = _mustRevalidateAfterRevoke(
      BlobImageCache.contentBucket,
      url,
      preSniffUrlRevocation,
    );
    try {
      final bytes = await BlobImageCache.fetch(
        BlobImageCache.contentBucket,
        url,
        revalidate: mustRevalidateAfterRevoke,
      );
      if (!mounted || widget.url != url || sniffRev != _sniffRevision) return;
      // 同 URL 在途期间已被其他实例的显式非 SVG 字节作废：禁止写回全局 verdict。
      if (urlVerdictRev != _urlVerdictRevisionOf(url)) {
        setState(() {
          _isSvg = false;
          _initialBytes = null;
          _sniffedPayload = null;
        });
        return;
      }
      final verdict = SvgUtils.isSvgContentBytes(bytes);
      if (verdict) {
        _verdicts[url] = true;
        while (_verdicts.length > 256) {
          _verdicts.remove(_verdicts.keys.first);
        }
      }
      setState(() {
        _isSvg = verdict;
        _initialBytes = null;
        _sniffedPayload = verdict && generation == AuthSession().generation
            ? _SniffedSvgPayload(
                bytes: bytes,
                bucket: BlobImageCache.contentBucket,
                generation: generation,
                cookieRevision: cookieRevision,
                externalStateRevision: externalRev,
                urlRevocation: preSniffUrlRevocation,
              )
            : null;
      });
    } catch (_) {
      if (mounted && widget.url == url && sniffRev == _sniffRevision) {
        setState(() => _isSvg = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    switch (_isSvg) {
      case true:
        return DiscourseSvgView._withSniffedPayload(
          _sniffedPayload,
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
        final placeholder = widget.placeholderBuilder != null
            ? widget.placeholderBuilder!(context)
            : Container(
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
        final memo = widget.width == null && widget.height == null
            ? MediaGeometryMemo.peek(widget.url)
            : null;
        if (memo != null && memo.$1 > 0 && memo.$2 > 0) {
          return _wrapKnownGeometryBox(
            placeholder,
            naturalW: memo.$1,
            naturalH: memo.$2,
            alignment: Alignment.centerLeft,
          );
        }
        return placeholder;
    }
  }
}
