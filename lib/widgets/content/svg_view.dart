import 'package:common_ui/common_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:jovial_svg/jovial_svg.dart';
import 'package:m3e_ui/m3e_ui.dart';

import '../../services/blob_image_cache.dart';
import '../../services/auth_session.dart';
import '../../services/image_http_cache_policy.dart';
import '../../services/media_geometry_memo.dart';
import '../../services/svg_image_cache.dart';
import '../../services/svg_image_cookies.dart';
import '../../utils/svg_utils.dart';
import '../../services/navigation/app_route_observer.dart';
import 'animated_svg_view.dart';
import 'image_refresh_scope.dart';

/// url → 嗅探/解析产物缓存，仅在 HTTP 响应仍新鲜时复用。
/// (ScalableImage 不可变可共享;动画源串交给 AnimatedSvgView,其内部
/// 另有首帧快照的内存 LRU + 磁盘层。)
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
    if (e != null) _entries[url] = e; // LRU 触摸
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
  final String? animatedSource; // 动画 SVG:原始源码
  final ScalableImage? si; // 静态 SVG:解析产物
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
      si = null,
      cost = (source.length + rawSource.length) * 2;

  _SvgEntry.static_(
    ScalableImage this.si,
    this.policy,
    this.rawSource,
    this.displayedAt,
    this.refreshRevision,
  ) : animatedSource = null,
      cost = (64 << 10) + rawSource.length * 2;
}

/// utf8 解码 + 动画嗅探;顶层函数以便大文件走 compute() 不阻塞 UI isolate。
(bool, String) _sniffSvgTask(Uint8List bytes) {
  final content = SvgUtils.decodeSvgBytes(bytes);
  return (AnimatedSvgView.hasAnimations(content), content);
}

/// 网络 SVG 的统一入口:下载 → 按内容嗅探动画 → 路由。
///
/// - 静态 SVG → [SvgUtils.sanitize] + jovial_svg(轻、成熟);
/// - 动画 SVG(CSS @keyframes/SMIL)→ [AnimatedSvgView]
///   (full_svg_flutter,首帧快照缓存 + 点击播放 + 防注入剥离)。
///
/// 所有"URL 形态"的不可信内容 SVG 共用此件:帖内 `<img src="*.svg">`、
/// 用户签名、DiscourseImage、图片查看器 fallback。内联 `<svg>` 源码
/// 已在手,不需要下载,由 FluxdoRenderCallbacks 直接做同样的路由。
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

  /// 动画形态挂载即播(仅查看器等用户主动打开的场景)。
  final bool autoPlayAnimated;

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
    // 首次挂载与主题切换都从这里驱动:prefers-color-scheme 求值结果
    // 随亮暗不同,缓存键含主题,切主题即重载出对应配色。
    final b = Theme.of(context).brightness;
    if (b != _brightness || sessionChanged) {
      _brightness = b;
      _si = null;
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
    // Windows 失焦、系统弹框等会经过 inactive，不代表离开应用。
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
      _restore(displayed); // 滚回时先复用画面，更新响应就绪再替换。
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
      if (isCurrent() && _si == null && _animatedSource == null) {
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

    if (_si != null) {
      // 无显式尺寸时按 viewport 自然尺寸展示(对齐 DiscourseImage 原语义)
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
    // 加载中:优先用尺寸备忘预留精确宽高比(同一张图第二次起加载前
    // 布局即恒定,零跳变);无备忘才退化到固定高占位。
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
///
/// 动态徽章类服务的 SVG 常无 `.svg` 扩展名(如 `/badge?u=...`),按 URL
/// 后缀路由不到 SVG 管线,会流进普通位图解码并失败;此件按**字节内容**
/// 二次判定:是 SVG 则转入 [DiscourseSvgView](静态/动画自动路由),
/// 否则显示调用方的破图占位。优先复用位图入口携带的响应，避免重复下载。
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
  /// url → 嗅探结论(会话级,同图反复失败不重复读盘)。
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
      // 只记住已确认的 SVG；失败或非 SVG 响应可能只是临时错误页。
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
        // 嗅探中(本地读,通常一两帧):中性占位,避免破图闪现
        if (widget.placeholderBuilder != null) {
          return widget.placeholderBuilder!(context);
        }
        return Container(
          width: widget.width,
          height: widget.height,
          decoration: ShapeDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest
                .withValues(alpha: 0.2),
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(8),
            ),
          ),
        );
    }
  }
}
