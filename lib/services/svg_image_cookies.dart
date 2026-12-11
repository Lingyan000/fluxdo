import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:enhanced_cookie_jar/enhanced_cookie_jar.dart';
import 'package:flutter/widgets.dart';

import '../constants.dart';
import 'auth_session.dart';
import 'network/cookie/app_cookie_manager.dart';
import 'network/cookie/cookie_full_info.dart';
import 'network/cookie/cookie_jar_service.dart';
import 'network/cookie/raw_cookie_writer.dart';
import 'network/flux_request_spec.dart';
import 'network/interceptors/redirect_interceptor.dart';

/// SVG 图片使用应用内浏览器的站点会话。普通位图/CDN 不经过此路径。
/// 读取按 URL 路径合并并短期复用；页面返回、Cookie 变动与主动刷新会失效。
class SvgImageCookies {
  SvgImageCookies._();

  static const requestExtraKey = 'svgImageCookies';
  static const snapshotExtraKey = 'svgImageCookieSnapshot';
  static const originUrlExtraKey = '_svgRevocationOriginUrl';
  static const headRevocationExtraKey = '_svgHeadRevocation';
  static const headPrevRevocationExtraKey = '_svgHeadPrevRevocation';
  static const _cacheDuration = Duration(seconds: 30);
  static final _reads = <String, Future<SvgImageCookieSnapshot>>{};
  static final _expires = <String, DateTime>{};
  static final _traceByBytes = Expando<SvgImageCredentialTrace>(
    'svgCredentialTraceByBytes',
  );
  static final _sessionRandom = math.Random.secure();
  static int _sessionSeq = 0;
  static String _processSessionId = _newSessionId();
  static int _nextUrlRevocation = 0;
  static int _evictedUrlRevocationFloor = 0;
  static final _urlRevocations = <String, int>{};
  static final _knownSvgUrls = <String>{};
  static int revision = 0;

  static String _newSessionId() =>
      '${DateTime.now().microsecondsSinceEpoch}-${++_sessionSeq}-${_sessionRandom.nextInt(1 << 32)}';

  /// 当前进程的唯一运行期会话标识（纯内存、不落盘）。
  /// 绑定到磁盘 `.http.json` 的 `verifiedSessionId`：
  /// - 同一进程内内存策略 LRU 淘汰后从磁盘重读 `.http.json` 可正常复用；
  /// - 进程冷重启后新进程会话标识必然不同，全部上一进程遗留的 SVG 磁盘缓存自动失效并强制
  ///   无条件重拉，从根源消除跨重启复活已撤销缓存以及磁盘满/只读/损坏等持久化账本故障面。
  static String get processSessionId => _processSessionId;

  /// 统一规范化 URL 键（如主机名与协议大小写），确保下载层、撤销映射、已知 SVG 集合
  /// 及展示层 trace 来源比对始终指向同一规范键。
  static String canonicalUrlKey(String url) {
    final parsed = Uri.tryParse(url);
    return parsed?.toString() ?? url;
  }

  /// 记录已知为 SVG 的资源 URL（LRU 上限 512），用于响应头一到达即可识别
  /// 无后缀无 SVG MIME 跨桶请求上的 Set-Cookie 并立即推进撤销代次。
  static void markKnownSvgUrl(String url) {
    final key = canonicalUrlKey(url);
    _knownSvgUrls.remove(key);
    _knownSvgUrls.add(key);
    while (_knownSvgUrls.length > 512) {
      _knownSvgUrls.remove(_knownSvgUrls.first);
    }
  }

  static bool isKnownSvgUrl(String url) =>
      _knownSvgUrls.contains(canonicalUrlKey(url));
  static final ValueNotifier<int> revisionNotifier = ValueNotifier<int>(0);
  static Future<List<CookieFullInfo>> Function(Uri)? _testReader;
  static Future<List<CanonicalCookie>> Function(Uri)? _testMainReader;
  static final _lifecycleObserver = _SvgCookieLifecycleObserver();
  static bool _observing = false;

  /// 读取指定 URL 当前的撤销代次；
  /// 被淘汰条目以单调递增的 [_evictedUrlRevocationFloor] 保底，旧条目绝不因淘汰而复活。
  static int urlRevocationOf(String url) =>
      _urlRevocations[canonicalUrlKey(url)] ?? _evictedUrlRevocationFloor;

  /// 下载层识别到不安全 304/重定向/Set-Cookie 等响应时，在写盘回调完成前立即撤销该 URL
  /// 已有的内存共享与磁盘缓存资格（纯内存 O(1) 同步原子操作，绝不因磁盘故障失败）。
  static int revokeSharedUrl(String url) {
    final key = canonicalUrlKey(url);
    final next = ++_nextUrlRevocation;
    _urlRevocations.remove(key);
    _urlRevocations[key] = next;
    while (_urlRevocations.length > 2048) {
      final oldestKey = _urlRevocations.keys.first;
      final oldestVal = _urlRevocations.remove(oldestKey)!;
      if (oldestVal > _evictedUrlRevocationFloor) {
        _evictedUrlRevocationFloor = oldestVal;
      }
    }
    return next;
  }

  /// 在请求链路（拦截器或响应头阶段）首次观测到 Set-Cookie 等撤销信号时，
  /// 幂等记录撤销前的代次（用于下游 304 精准区分「仅本响应自撤」与「在途已被他桶撤销」）
  /// 并推进撤销代次。
  static int recordHeadRevocation(Map<String, dynamic> extra, String url) {
    final existing = extra[headRevocationExtraKey] as int?;
    if (existing != null) return existing;
    extra[headPrevRevocationExtraKey] = urlRevocationOf(url);
    final next = revokeSharedUrl(url);
    extra[headRevocationExtraKey] = next;
    return next;
  }

  /// 将不可变的逐跳凭据链原子绑定到本次响应的 [Uint8List] 实例，
  /// 并发同 URL 下载与跨 bucket 下载互不覆盖，且随响应字节自然 GC。
  static void attachTraceToBytes(
    Uint8List bytes,
    SvgImageCredentialTrace trace,
  ) {
    _traceByBytes[bytes] = trace;
  }

  static SvgImageCredentialTrace? traceForBytes(Uint8List bytes) =>
      _traceByBytes[bytes];

  static void invalidate() {
    revision++;
    _reads.clear();
    _expires.clear();
    revisionNotifier.value = revision;
  }

  /// 模拟进程冷重启：清零进程内撤销表并切换到全新的进程会话标识。
  @visibleForTesting
  static void debugSimulateColdRestartForTesting() {
    _processSessionId = _newSessionId();
    _urlRevocations.clear();
    _knownSvgUrls.clear();
    _nextUrlRevocation = 0;
    _evictedUrlRevocationFloor = 0;
  }

  @visibleForTesting
  static void debugResetRevocationsForTesting() {
    _processSessionId = _newSessionId();
    _urlRevocations.clear();
    _knownSvgUrls.clear();
    _nextUrlRevocation = 0;
    _evictedUrlRevocationFloor = 0;
  }

  @visibleForTesting
  static void configureForTesting(
    Future<List<CookieFullInfo>> Function(Uri)? reader, {
    Future<List<CanonicalCookie>> Function(Uri)? mainReader,
  }) {
    _testReader = reader;
    _testMainReader = mainReader;
    invalidate();
  }

  static Future<SvgImageCookieSnapshot> forRequest(
    Uri uri, {
    bool refresh = false,
  }) {
    // 不把凭据交给明文、带 userinfo 或无法确认主机身份的目标。
    if (!_eligibleTarget(uri)) {
      return Future.value(SvgImageCookieSnapshot._empty(uri));
    }
    if (!_observing) {
      WidgetsBinding.instance.addObserver(_lifecycleObserver);
      _observing = true;
    }
    final key =
        '${AuthSession().generation}|${uri.replace(query: '', fragment: '')}';
    final expires = _expires[key];
    if (expires != null && (refresh || !DateTime.now().isBefore(expires))) {
      _reads.remove(key);
      _expires.remove(key);
    }
    final current = _reads[key];
    if (current != null) return current;
    final currentRevision = revision;
    final future = _read(uri);
    _reads[key] = future;
    while (_reads.length > 128) {
      final oldest = _reads.keys.first;
      _reads.remove(oldest);
      _expires.remove(oldest);
    }
    unawaited(
      future.then((snapshot) {
        if (currentRevision == revision && identical(_reads[key], future)) {
          _expires[key] = snapshot.validUntil;
        }
      }),
    );
    return future;
  }

  static Future<SvgImageCookieSnapshot> _read(Uri uri) async {
    final generation = AuthSession().generation;
    final cookieRevision = revision;
    final startedAt = DateTime.now();
    try {
      final sameOrigin = uri.origin == Uri.parse(AppConstants.baseUrl).origin;
      final List<CookieFullInfo> cookies;
      if (sameOrigin) {
        // 主站 jar 只服务主站同源请求，不把主站身份扩展到子域或其他端口。
        final jar = CookieJarService();
        final canonical = _testMainReader != null
            ? await _testMainReader!(uri)
            : _testReader == null && jar.isInitialized
            ? await jar.loadCanonicalCookiesForRequest(uri)
            : const <CanonicalCookie>[];
        cookies = [
          for (final cookie in canonical)
            if (!cookie.isExpired && cookie.partitionKey == null)
              CookieFullInfo(
                name: cookie.name,
                value: cookie.value,
                domain: cookie.normalizedDomain,
                path: cookie.path,
                isSecure: cookie.secure,
                sameSite: cookie.sameSite.name,
                isPartitioned: cookie.partitioned,
                expiresMillis: cookie.effectiveExpiresAt?.millisecondsSinceEpoch,
              ),
        ];
      } else {
        cookies =
            await (_testReader?.call(uri) ??
                    RawCookieWriter.instance.getAllCookieInfos(uri.toString()))
                .timeout(const Duration(seconds: 2));
      }
      // 读取过程中登出、切账号或 Cookie 失效，迟到的结果不能继续出站。
      if (generation != AuthSession().generation ||
          cookieRevision != revision) {
        return SvgImageCookieSnapshot._empty(uri);
      }
      return _fromCookies(
        uri,
        cookies,
        sameOrigin: sameOrigin,
        generation: generation,
        cookieRevision: cookieRevision,
        startedAt: startedAt,
      );
    } catch (_) {
      // 浏览器存储不可用时仍显示公开图片，不阻塞整个帖子。
      return SvgImageCookieSnapshot._empty(uri);
    }
  }

  static SvgImageCookieSnapshot _fromCookies(
    Uri uri,
    List<CookieFullInfo> cookies, {
    required bool sameOrigin,
    required int generation,
    required int cookieRevision,
    required DateTime startedAt,
  }) {
    final selected = _selectCookies(uri, cookies, sameOrigin: sameOrigin);
    var expires = startedAt.add(_cacheDuration).millisecondsSinceEpoch;
    for (final cookie in selected) {
      final value = cookie.expiresMillis;
      if (value != null && value < expires) expires = value;
    }
    return SvgImageCookieSnapshot._(
      uri,
      selected.map((cookie) => '${cookie.name}=${cookie.value}').join('; '),
      redirectHeader: selected
          .where((cookie) => cookie.sameSite?.toLowerCase() == 'none')
          .map((cookie) => '${cookie.name}=${cookie.value}')
          .join('; '),
      generation: generation,
      cookieRevision: cookieRevision,
      validUntil: DateTime.fromMillisecondsSinceEpoch(expires),
    );
  }

  static final _hostPattern = RegExp(
    r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*$',
  );
  static final _namePattern = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");
  static final _valuePattern = RegExp(
    r'^[\x21\x23-\x2B\x2D-\x3A\x3C-\x5B\x5D-\x7E]*$',
  );

  static bool _eligibleTarget(Uri uri) =>
      uri.scheme == 'https' &&
      uri.userInfo.isEmpty &&
      uri.host.length <= 253 &&
      _hostPattern.hasMatch(uri.host);

  @visibleForTesting
  static String headerFor(Uri uri, List<CookieFullInfo> cookies) =>
      _selectCookies(
        uri,
        cookies,
      ).map((cookie) => '${cookie.name}=${cookie.value}').join('; ');

  static List<CookieFullInfo> _selectCookies(
    Uri uri,
    List<CookieFullInfo> cookies, {
    bool sameOrigin = false,
  }) {
    if (!_eligibleTarget(uri)) return const [];
    final now = DateTime.now().millisecondsSinceEpoch;
    return cookies.where((cookie) {
      final domain = cookie.domain?.toLowerCase();
      if (domain == null || domain.isEmpty) return false;
      final host = domain.startsWith('.') ? domain.substring(1) : domain;
      // 各平台没有统一、可靠的 host-only 标记。SVG 桥接只接受精确主机，
      // 即使有前导点也不向子域扩展；不推导父域、公有后缀或兄弟域关系。
      if (uri.host != host) return false;
      final path = cookie.path;
      // 缺失 Path 不能猜成根路径，否则会扩大原 Cookie 的作用范围。
      if (path == null || !path.startsWith('/')) return false;
      final requestPath = uri.path.isEmpty ? '/' : uri.path;
      if (requestPath != path &&
          !(requestPath.startsWith(path) &&
              (path.endsWith('/') ||
                  requestPath.substring(path.length).startsWith('/')))) {
        return false;
      }
      if (cookie.isSecure != true) return false;
      if (cookie.expiresMillis != null && cookie.expiresMillis! <= now) {
        return false;
      }
      // 未知也拒绝：没有顶层分区键就不能重放 CHIPS Cookie。
      if (cookie.isPartitioned != false) return false;
      if (!sameOrigin && cookie.sameSite?.toLowerCase() != 'none') {
        return false;
      }
      if (cookie.name.startsWith('__Host-') &&
          (domain.startsWith('.') || path != '/')) {
        return false;
      }
      return _namePattern.matchAsPrefix(cookie.name)?.end ==
              cookie.name.length &&
          _valuePattern.matchAsPrefix(cookie.value)?.end == cookie.value.length;
    }).toList()..sort(
      (a, b) => (b.path?.length ?? 1).compareTo(a.path?.length ?? 1),
    );
  }
}

class SvgImageCookieSnapshot {
  SvgImageCookieSnapshot._(
    this.uri,
    this.header, {
    required this.redirectHeader,
    required this.generation,
    required this.cookieRevision,
    required this.validUntil,
  });

  factory SvgImageCookieSnapshot._empty(Uri uri) => SvgImageCookieSnapshot._(
    uri,
    '',
    redirectHeader: '',
    generation: AuthSession().generation,
    cookieRevision: SvgImageCookies.revision,
    validUntil: DateTime.now().add(SvgImageCookies._cacheDuration),
  );

  final Uri uri;
  final String header;
  final String redirectHeader;
  final int generation;
  final int cookieRevision;
  final DateTime validUntil;

  /// 查询参数不参与 Cookie 作用域；协议、主机、端口和路径必须完全相同。
  bool isValidFor(Uri target) =>
      uri.replace(query: '', fragment: '') ==
          target.replace(query: '', fragment: '') &&
      generation == AuthSession().generation &&
      cookieRevision == SvgImageCookies.revision &&
      DateTime.now().isBefore(validUntil);
  static const String anonymousCacheKey = 'anonymous';

  static bool isAnonymousKey(String? key) =>
      key == null || key == anonymousCacheKey;

  // 只保存摘要用于缓存隔离，不把 Cookie 值写入图片元数据或日志。
  late final String cacheKey = header.isEmpty
      ? anonymousCacheKey
      : sha256.convert(utf8.encode(header)).toString();

  late final String redirectCacheKey = redirectHeader.isEmpty
      ? anonymousCacheKey
      : sha256.convert(utf8.encode(redirectHeader)).toString();
}

/// 单跳 SVG 请求实际使用的 Cookie 作用域摘要与有效期。
class SvgImageCredentialHop {
  const SvgImageCredentialHop({
    required this.uri,
    required this.isRedirectHop,
    required this.cacheKey,
    required this.validUntil,
  });

  final Uri uri;
  final bool isRedirectHop;
  final String cacheKey;
  final DateTime? validUntil;

  bool get isAnonymous => SvgImageCookieSnapshot.isAnonymousKey(cacheKey);

  String cacheKeyFrom(SvgImageCookieSnapshot snapshot) =>
      isRedirectHop ? snapshot.redirectCacheKey : snapshot.cacheKey;

  SvgImageCredentialHop withValidUntil(DateTime? nextValidUntil) =>
      SvgImageCredentialHop(
        uri: uri,
        isRedirectHop: isRedirectHop,
        cacheKey: cacheKey,
        validUntil: nextValidUntil,
      );
}

/// 一次 SVG 网络请求从入口到最终响应的完整不可变凭据链摘要。
class SvgImageCredentialTrace {
  const SvgImageCredentialTrace({
    required this.originUrl,
    required this.hops,
    required this.hasSetCookie,
    required this.generation,
    required this.cookieRevision,
    this.contentHash,
    this.isIncomplete = false,
    this.responseSeq,
    this.urlRevocation,
  });

  const SvgImageCredentialTrace.incomplete({
    required this.originUrl,
    required this.hasSetCookie,
    required this.generation,
    required this.cookieRevision,
    this.contentHash,
    this.responseSeq,
    this.urlRevocation,
  }) : hops = const <SvgImageCredentialHop>[],
       isIncomplete = true;

  final String originUrl;
  final List<SvgImageCredentialHop> hops;
  final bool hasSetCookie;
  final int generation;
  final int cookieRevision;
  final String? contentHash;

  /// 标记该响应来自网络但无法还原完整逐跳凭据链（例如多跳无后缀 CDN 重定向或主域直连无后缀）。
  /// 上层据此严格区分「不完整网络响应」与「磁盘缓存公开图」，绝不提升为跨帖匿名共享条目。
  final bool isIncomplete;

  /// 与本次 HTTP 响应写入 `ImageHttpCachePolicy` 一致的单调序号，
  /// 用于校验字节实例上的 trace 是否仍对应本次最新策略（防止不安全 304 复用待写旧 200 的 trace）。
  final int? responseSeq;

  /// 本次响应完成时的 URL 共享撤销代次，用于同步校验该响应是否已被后续不安全响应撤销。
  final int? urlRevocation;

  bool get hasRedirect => hops.length > 1;
  bool get anyHopSentCookie => hops.any((hop) => !hop.isAnonymous);
  bool get anyRedirectHopSentCookie =>
      hops.any((hop) => hop.isRedirectHop && !hop.isAnonymous);

  SvgImageCredentialTrace withContentHash(String hash) =>
      SvgImageCredentialTrace(
        originUrl: originUrl,
        hops: hops,
        hasSetCookie: hasSetCookie,
        generation: generation,
        cookieRevision: cookieRevision,
        contentHash: hash,
        isIncomplete: isIncomplete,
        responseSeq: responseSeq,
        urlRevocation: urlRevocation,
      );
}

/// 重定向每一跳重新按目标 URL 取 Cookie，源站 Cookie 不透传。
class SvgImageCookieInterceptor extends Interceptor {
  static const traceExtraKey = '_svgCookieCredentialTrace';
  static const _originUrlKey = '_svgCookieOriginUrl';
  static const _originGenerationKey = '_svgCookieOriginGeneration';
  static const _originCookieRevisionKey = '_svgCookieOriginCookieRevision';
  static const _credentialHopsKey = '_svgCookieCredentialHops';
  static const _sawSetCookieKey = '_svgCookieSawSetCookie';

  @override
  void onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    if (options.extra[SvgImageCookies.requestExtraKey] != true) {
      handler.next(options);
      return;
    }
    options.headers.removeWhere(
      (name, _) =>
          name.toLowerCase() == 'cookie' || name.toLowerCase() == 'cookie2',
    );
    options.followRedirects = false;
    options.extra[AppCookieManager.skipCookieManagerExtraKey] = true;
    options.extra[FluxRequestKeys.skipCsrf] = true;
    options.extra[FluxRequestKeys.skipWebViewAdapter] = true;
    // 在跳 0 发起时锁定账号代次与 Cookie 代次，避免响应结束时读到后续变更后的全局值。
    options.extra.putIfAbsent(_originUrlKey, () => options.uri.toString());
    options.extra.putIfAbsent(
      _originGenerationKey,
      () => AuthSession().generation,
    );
    options.extra.putIfAbsent(
      _originCookieRevisionKey,
      () => SvgImageCookies.revision,
    );
    final supplied = options.extra.remove(SvgImageCookies.snapshotExtraKey);
    final snapshot =
        supplied is SvgImageCookieSnapshot && supplied.isValidFor(options.uri)
        ? supplied
        : await SvgImageCookies.forRequest(options.uri);
    // 跳转链无法证明 SameSite 上下文；保守地只允许明确 None 的子资源 Cookie。
    final hops = options.extra[RedirectInterceptor.hopsKey];
    final isRedirectHop = hops is List && hops.isNotEmpty;
    final header = isRedirectHop ? snapshot.redirectHeader : snapshot.header;
    final sent = snapshot.isValidFor(options.uri) && header.isNotEmpty;
    if (sent) {
      options.headers['Cookie'] = header;
    }
    final prevHops =
        options.extra[_credentialHopsKey] as List<SvgImageCredentialHop>? ??
        const <SvgImageCredentialHop>[];
    options.extra[_credentialHopsKey] = <SvgImageCredentialHop>[
      ...prevHops,
      SvgImageCredentialHop(
        uri: options.uri,
        isRedirectHop: isRedirectHop,
        cacheKey: sent
            ? (isRedirectHop ? snapshot.redirectCacheKey : snapshot.cacheKey)
            : SvgImageCookieSnapshot.anonymousCacheKey,
        validUntil: snapshot.validUntil,
      ),
    ];
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    final extra = response.requestOptions.extra;
    if (extra[SvgImageCookies.requestExtraKey] == true) {
      final hasSetCookie = response.headers['set-cookie'] != null;
      if (hasSetCookie) {
        extra[_sawSetCookieKey] = true;
        final revokeOrigin =
            extra[SvgImageCookies.originUrlExtraKey] as String? ??
            extra[_originUrlKey] as String? ??
            response.requestOptions.uri.toString();
        SvgImageCookies.recordHeadRevocation(extra, revokeOrigin);
      }
      final status = response.statusCode;
      final isRedirectResponse =
          const [301, 302, 303, 307, 308].contains(status) &&
          response.headers.value('location') != null;
      final hops =
          extra[_credentialHopsKey] as List<SvgImageCredentialHop>? ??
          const <SvgImageCredentialHop>[];
      final sawSetCookie =
          hasSetCookie ||
          extra[_sawSetCookieKey] == true ||
          extra[RedirectInterceptor.sawSetCookieKey] == true;
      final anyHopSentCookie =
          hops.any((hop) => !hop.isAnonymous) ||
          response.requestOptions.headers.keys.any(
            (key) => key.toLowerCase() == 'cookie',
          );
      if (anyHopSentCookie || sawSetCookie) {
        // 个性化响应只用于当前展示，不进入按 URL 共享的磁盘缓存。
        response.headers.set('cache-control', 'no-store');
      }
      if (!isRedirectResponse && response.extra[traceExtraKey] == null) {
        final originUrl =
            extra[_originUrlKey] as String? ??
            response.requestOptions.uri.toString();
        final originGeneration =
            extra[_originGenerationKey] as int? ?? AuthSession().generation;
        final originCookieRevision =
            extra[_originCookieRevisionKey] as int? ?? SvgImageCookies.revision;
        response.extra[traceExtraKey] = SvgImageCredentialTrace(
          originUrl: originUrl,
          hops: List<SvgImageCredentialHop>.unmodifiable(hops),
          hasSetCookie: sawSetCookie,
          generation: originGeneration,
          cookieRevision: originCookieRevision,
        );
      }
    }
    handler.next(response);
  }
}

class _SvgCookieLifecycleObserver extends WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      SvgImageCookies.invalidate();
    }
  }
}
