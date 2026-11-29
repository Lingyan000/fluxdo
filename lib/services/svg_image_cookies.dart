import 'dart:async';
import 'dart:convert';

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
  static const _cacheDuration = Duration(seconds: 30);
  static final _reads = <String, Future<SvgImageCookieSnapshot>>{};
  static final _expires = <String, DateTime>{};
  static int revision = 0;
  static Future<List<CookieFullInfo>> Function(Uri)? _testReader;
  static Future<List<CanonicalCookie>> Function(Uri)? _testMainReader;
  static final _lifecycleObserver = _SvgCookieLifecycleObserver();
  static bool _observing = false;

  static void invalidate() {
    revision++;
    _reads.clear();
    _expires.clear();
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
                expiresMillis:
                    (cookie.maxAge != null
                            ? cookie.creationTime.add(
                                Duration(seconds: cookie.maxAge!),
                              )
                            : cookie.expiresAt)
                        ?.millisecondsSinceEpoch,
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
  // 只保存摘要用于缓存隔离，不把 Cookie 值写入图片元数据或日志。
  late final String cacheKey = header.isEmpty
      ? 'anonymous'
      : sha256.convert(utf8.encode(header)).toString();
}

/// 重定向每一跳重新按目标 URL 取 Cookie，源站 Cookie 不透传。
class SvgImageCookieInterceptor extends Interceptor {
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
    final supplied = options.extra.remove(SvgImageCookies.snapshotExtraKey);
    final snapshot =
        supplied is SvgImageCookieSnapshot && supplied.isValidFor(options.uri)
        ? supplied
        : await SvgImageCookies.forRequest(options.uri);
    // 跳转链无法证明 SameSite 上下文；保守地只允许明确 None 的子资源 Cookie。
    final hops = options.extra[RedirectInterceptor.hopsKey];
    final header = hops is List && hops.isNotEmpty
        ? snapshot.redirectHeader
        : snapshot.header;
    if (snapshot.isValidFor(options.uri) && header.isNotEmpty) {
      options.headers['Cookie'] = header;
    }
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    if (response.requestOptions.extra[SvgImageCookies.requestExtraKey] ==
            true &&
        (response.requestOptions.headers.keys.any(
              (key) => key.toLowerCase() == 'cookie',
            ) ||
            response.headers['set-cookie'] != null)) {
      // 个性化响应只用于当前展示，不进入按 URL 共享的磁盘缓存。
      response.headers.set('cache-control', 'no-store');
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
