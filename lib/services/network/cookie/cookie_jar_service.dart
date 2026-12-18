import 'dart:async';
import 'dart:io' as io;

import 'package:cookie_jar/cookie_jar.dart';
import 'package:enhanced_cookie_jar/enhanced_cookie_jar.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as path;

import '../../../constants.dart';
import '../../auth_session.dart';
import '../../windows_webview_environment_service.dart';
import 'cookie_logger.dart';
import 'session_cookie_sentinel.dart';
import 'raw_cookie_writer.dart';
import 'cookie_value_codec.dart';
import 'strategy/platform_cookie_strategy.dart';
import 'webview_cookie_priming.dart';

export 'cookie_value_codec.dart';

/// 统一的 Cookie 管理服务。
///
/// CookieJar 是 cookie 的唯一存储：
/// - Dio Set-Cookie 响应直接写入（hostOnly 100% 正确）
/// - WebView 边界同步通过 [BoundarySyncService] 写入
/// - Dio 请求通过 [loadForRequest] 加载
class CookieJarService {
  static final CookieJarService _instance = CookieJarService._internal();
  factory CookieJarService() => _instance;
  CookieJarService._internal();

  CookieJar? _cookieJar;
  bool _initialized = false;
  PlatformCookieStrategy? _strategy;
  RawCookieWriter _rawWriter = RawCookieWriter.instance;

  PlatformCookieStrategy get _effectiveStrategy =>
      _strategy ??= PlatformCookieStrategy.create();

  @visibleForTesting
  void setRawCookieWriterForTesting(RawCookieWriter? writer) {
    _rawWriter = writer ?? RawCookieWriter.instance;
  }

  /// 仅测试用：替换托管 CookieJar 实例以验证真实托管路径与磁盘写入行为。
  @visibleForTesting
  void setCookieJarForTesting(CookieJar? jar) {
    _cookieJar = jar;
    _initialized = jar != null;
  }

  /// Discourse 论坛登录 session(仅 _t / _forum_session)。
  /// 这些是 Discourse 内核约定的 cookie 名,
  /// 用于 boundary_sync_service / webview_login_page / 诊断接口的
  /// "Discourse 登录态"判断, 不应混入其他业务 cookie。
  static const Set<String> sessionCookieNames = {'_t', '_forum_session'};

  /// 登录收口需要同步的核心 cookie 集合。
  ///
  /// 额外由页面脚本/服务端风控产生的 cookie 不在这里按名字维护，
  /// 由 WebViewSessionCookieRefreshService 加载页面后统一同步。
  static const Set<String> authCookieNames = {...sessionCookieNames};

  /// 主域 host-only cookie。
  static const Set<String> hostOnlyCookieNames = {...authCookieNames};

  /// WV 必须保持与 jar 同步的关键 cookie 集合。
  ///
  /// 用于 Priming 重灌 / Sentinel sweep / 反向同步等核心同步路径。
  /// 添加新 cookie 前需评估:
  /// - 该 cookie 是否影响 WV 中用户登录态 / 业务页面渲染
  /// - 该 cookie 是否会出现在主站 (linux.do) 响应中
  ///
  /// 当前条目:
  /// - authCookieNames: Discourse 论坛登录 cookie
  /// - cf_clearance: Cloudflare 反爬虫挑战 token
  /// - linux_do_credit_session_id: LDC 应用 session,主站会读它来显示
  ///   LDC 积分/绑定状态, WV 缺失会导致 LDC 相关 UI 失效
  static Set<String> criticalCookieNames = {
    ...authCookieNames,
    'cf_clearance',
    'linux_do_credit_session_id',
    'linux_do_cdk_session_id',
  };

  CookieManager get webViewCookieManager =>
      WindowsWebViewEnvironmentService.instance.cookieManager;

  /// 获取 CookieJar 实例（用于 Dio CookieManager）
  CookieJar get cookieJar {
    if (_cookieJar == null) {
      throw StateError(
        'CookieJarService not initialized. Call initialize() first.',
      );
    }
    return _cookieJar!;
  }

  bool get isInitialized => _initialized;

  /// 初始化 CookieJar（应用启动时调用）
  Future<void> initialize() async {
    if (_initialized) return;

    try {
      final directory = await getApplicationDocumentsDirectory();
      final cookiePath = path.join(directory.path, '.cookies');

      final cookieDir = io.Directory(cookiePath);
      if (!await cookieDir.exists()) {
        await cookieDir.create(recursive: true);
      }

      _cookieJar = EnhancedPersistCookieJar(
        ignoreExpires: false,
        store: FileCookieStore(cookiePath),
      );

      _initialized = true;
      _strategy ??= PlatformCookieStrategy.create();
      debugPrint('[CookieJar] Initialized with path: $cookiePath');
    } catch (e) {
      debugPrint(
        '[CookieJar] Failed to create persistent storage, using memory: $e',
      );
      _cookieJar = CookieJar();
      _initialized = true;
      _strategy ??= PlatformCookieStrategy.create();
    }

    await _migrateSessionCookiesToHostOnly();
  }

  /// 历史脏数据迁移: 把 authCookieNames 收敛成主域 host-only 单副本。
  ///
  /// 触发原因: 早期版本 boundary_sync 把 WebView 回读的裸 host(无前导点)
  /// 当作 Domain= 直接写入 jar, 导致 _t 等 host-only cookie 变成 domain
  /// cookie 挂到 connect.linux.do / cdk.linux.do 等子域名上；另一些版本会把
  /// `_t` 存成不同 path。这里统一收敛，避免老用户继续受影响。
  Future<void> _migrateSessionCookiesToHostOnly() async {
    await enforceAuthCookiePolicy(reason: 'legacy_migration');
  }

  /// 强制登录态 cookie 的站点单例策略。
  ///
  /// `_t` / `_forum_session` 是 Discourse 主站登录态，只应存在一份：
  /// `(hostOnly=true, domain=baseHost, path=/)`。WebView/CDP 回读时经常会把
  /// host-only cookie 表现成 `domain=linux.do`，或者在不同 path/domain 下留下
  /// 副本；这些副本不能进入 jar 的长期状态。
  Future<int> enforceAuthCookiePolicy({
    String reason = 'unknown',
    Iterable<String>? names,
  }) async {
    if (!_initialized) await initialize();

    final jar = _cookieJar;
    if (jar is! EnhancedPersistCookieJar) return 0;

    try {
      final baseUri = Uri.parse(AppConstants.baseUrl);
      final baseHost = baseUri.host.toLowerCase();
      final targetNames = (names ?? hostOnlyCookieNames)
          .where(hostOnlyCookieNames.contains)
          .toSet();
      if (targetNames.isEmpty) return 0;

      final all = await jar.readAllCookies();
      var changed = 0;

      for (final name in targetNames) {
        final candidates = all
            .where(
              (cookie) =>
                  cookie.name == name &&
                  matchesAppHost(cookie.normalizedDomain ?? cookie.domain),
            )
            .toList(growable: false);
        if (candidates.isEmpty) continue;

        final active = candidates
            .where(_isActiveAuthCookieCandidate)
            .toList(growable: false);
        if (active.isEmpty) {
          final removed = await jar.replaceByNameForSite(
            baseUri,
            name,
            const [],
          );
          if (removed > 0) {
            changed++;
            debugPrint(
              '[CookieJar] Auth cookie policy removed $name variants: '
              'reason=$reason removed=$removed',
            );
          }
          continue;
        }

        final winner = _selectBestAuthCookie(active, baseHost);
        final normalized = _normalizeAuthCookie(winner, baseUri);

        if (candidates.length == 1 &&
            _isCanonicalAuthCookie(candidates.single, normalized, baseHost)) {
          continue;
        }

        final removed = await jar.replaceByNameForSite(baseUri, name, [
          normalized,
        ]);
        changed++;
        debugPrint(
          '[CookieJar] Auth cookie policy normalized $name: '
          'reason=$reason candidates=${candidates.length} removed=$removed '
          'domain=${normalized.domain} path=${normalized.path} '
          'hostOnly=${normalized.hostOnly} len=${normalized.value.length}',
        );
      }

      if (changed > 0) {
        WebViewCookiePriming.instance.invalidate();
      }
      return changed;
    } catch (e) {
      debugPrint('[CookieJar] Auth cookie policy failed: $e');
      return 0;
    }
  }

  bool _isActiveAuthCookieCandidate(CanonicalCookie cookie) {
    if (cookie.value.isEmpty || cookie.value == 'del') return false;
    return !cookie.isExpired;
  }

  CanonicalCookie _selectBestAuthCookie(
    List<CanonicalCookie> cookies,
    String baseHost,
  ) {
    final sorted = [...cookies]
      ..sort((a, b) => _compareAuthCookie(a, b, baseHost));
    return sorted.first;
  }

  int _compareAuthCookie(
    CanonicalCookie a,
    CanonicalCookie b,
    String baseHost,
  ) {
    final scoreDiff = _authCookieScore(
      b,
      baseHost,
    ).compareTo(_authCookieScore(a, baseHost));
    if (scoreDiff != 0) return scoreDiff;

    final versionDiff = b.version.compareTo(a.version);
    if (versionDiff != 0) return versionDiff;

    final aExpires = a.expiresAt;
    final bExpires = b.expiresAt;
    if (aExpires != null && bExpires != null && aExpires != bExpires) {
      return bExpires.compareTo(aExpires);
    }
    if (aExpires != null || bExpires != null) {
      return aExpires == null ? 1 : -1;
    }

    final createdDiff = b.creationTime.compareTo(a.creationTime);
    if (createdDiff != 0) return createdDiff;

    return b.value.length.compareTo(a.value.length);
  }

  int _authCookieScore(CanonicalCookie cookie, String baseHost) =>
      authCookieScore(cookie, baseHost);

  static int authCookieScore(CanonicalCookie cookie, String baseHost) {
    var score = 0;
    final normalizedDomain = cookie.normalizedDomain;
    if (normalizedDomain == baseHost) score += 100000;
    if (cookie.hostOnly) score += 50000;
    if (cookie.path == '/') score += 25000;
    if (cookie.secure) score += 5000;
    if (cookie.httpOnly) score += 5000;
    return score;
  }

  /// 判断同 `storageKey` 的新认证 Cookie 候选是否允许就地替换既有条目。
  ///
  /// 防止低优先级作用域（例如 `Domain=linux.do; Path=/`）因与主站根 `hostOnly=true`
  /// 认证 Cookie 共享 `storageKey` 而在策略选优前直接覆盖高优先级既有凭证。
  static bool canReplaceAuthCookieInPlace(
    CanonicalCookie incoming,
    CanonicalCookie existing, {
    Uri? baseUri,
  }) {
    if (!hostOnlyCookieNames.contains(incoming.name)) return true;
    final resolvedBaseUri = baseUri ?? Uri.parse(AppConstants.baseUrl);
    final baseHost = resolvedBaseUri.host.toLowerCase();
    if (!matchesAppHost(existing.normalizedDomain ?? existing.domain)) {
      return true;
    }
    if (existing.isExpired ||
        existing.value.isEmpty ||
        existing.value == 'del') {
      return true;
    }
    if (incoming.isExpired ||
        incoming.value.isEmpty ||
        incoming.value == 'del') {
      return true;
    }
    return authCookieScore(incoming, baseHost) >=
        authCookieScore(existing, baseHost);
  }

  /// 将主站认证 Cookie 规范化为 `(hostOnly=true, domain=baseHost, path=/, rawSetCookie=null)`。
  ///
  /// 供写入前预规范化（[AppCookieManager]）与策略收敛（[enforceAuthCookiePolicy]）共用，
  /// 避免写入带原始 `rawSetCookie` 后紧接着被策略再次覆写触发双次全量写盘。
  static CanonicalCookie normalizeAuthCookie(
    CanonicalCookie source, {
    Uri? baseUri,
  }) {
    final resolvedBaseUri = baseUri ?? Uri.parse(AppConstants.baseUrl);
    final baseHost = resolvedBaseUri.host.toLowerCase();
    return CanonicalCookie(
      name: source.name,
      value: source.value,
      domain: baseHost,
      path: '/',
      expiresAt: source.effectiveExpiresAt,
      maxAge: source.maxAge,
      maxAgeResolved: source.maxAgeResolved || source.maxAge != null,
      secure: source.secure || resolvedBaseUri.scheme == 'https',
      httpOnly: source.httpOnly || authCookieNames.contains(source.name),
      sameSite: source.sameSite,
      hostOnly: true,
      persistent: source.persistent,
      creationTime: source.creationTime,
      lastAccessTime: source.lastAccessTime,
      priority: source.priority,
      sameParty: source.sameParty,
      sourceScheme: source.sourceScheme,
      sourcePort: source.sourcePort,
      partitionKey: source.partitionKey,
      partitioned: source.partitioned,
      originUrl: AppConstants.baseUrl,
      source: source.source,
      version: source.version,
      lastSyncedToWebViewAt: source.lastSyncedToWebViewAt,
      lastSyncedFromWebViewAt: source.lastSyncedFromWebViewAt,
      rawSetCookie: null,
    );
  }

  CanonicalCookie _normalizeAuthCookie(CanonicalCookie source, Uri baseUri) =>
      normalizeAuthCookie(source, baseUri: baseUri);

  bool _isCanonicalAuthCookie(
    CanonicalCookie cookie,
    CanonicalCookie normalized,
    String baseHost,
  ) {
    // 严格保持认证 Cookie 的 rawSetCookie == null 不变量，避免旧原始头属性残留。
    return cookie.value == normalized.value &&
        cookie.hostOnly &&
        cookie.normalizedDomain == baseHost &&
        cookie.path == '/' &&
        cookie.secure == normalized.secure &&
        cookie.httpOnly == normalized.httpOnly &&
        cookie.rawSetCookie == null;
  }

  /// 判断候选认证 Cookie 本身是否已严格属于主站根 host-only 作用域。
  ///
  /// 仅当原本就是主站根 host-only 且无独立分区键时，写入前预规范化才与
  /// “原样落库再走 `enforceAuthCookiePolicy` 选优” 100% 等价；子域、domain 级
  /// 或非根路径候选必须保留原作用域参与评分选优，严禁提前改写覆盖既有主站根凭证。
  static bool isMainHostRootAuthCookie(
    CanonicalCookie cookie, {
    Uri? baseUri,
  }) {
    if (!hostOnlyCookieNames.contains(cookie.name)) return false;
    final resolvedBaseUri = baseUri ?? Uri.parse(AppConstants.baseUrl);
    final baseHost = resolvedBaseUri.host.toLowerCase();
    return cookie.hostOnly &&
        cookie.normalizedDomain == baseHost &&
        cookie.path == '/' &&
        cookie.partitionKey == null;
  }

  // ---------------------------------------------------------------------------
  // 单个 Cookie 操作
  // ---------------------------------------------------------------------------

  /// 获取指定 Cookie 的值
  Future<String?> getCookieValue(String name) async {
    if (!_initialized) await initialize();

    try {
      final uri = Uri.parse(AppConstants.baseUrl);
      final cookies = await _cookieJar!.loadForRequest(uri);

      for (final cookie in cookies) {
        if (cookie.name == name) {
          final value = CookieValueCodec.decode(cookie.value);
          if (value.isNotEmpty) return value;
        }
      }
    } catch (e) {
      debugPrint('[CookieJar] Failed to get cookie $name: $e');
    }
    return null;
  }

  /// 加载指定 URI 的 CanonicalCookie 列表
  Future<List<CanonicalCookie>> loadCanonicalCookiesForRequest(Uri uri) async {
    if (!_initialized) await initialize();
    final jar = _cookieJar;
    if (jar is EnhancedPersistCookieJar) {
      return jar.loadCanonicalForRequest(uri);
    }
    final cookies = await _cookieJar!.loadForRequest(uri);
    return cookies
        .map(
          (cookie) => CanonicalCookie(
            name: cookie.name,
            value: CookieValueCodec.decode(cookie.value),
            domain: cookie.domain,
            path: cookie.path ?? '/',
            expiresAt: cookie.expires?.toUtc(),
            maxAge: cookie.maxAge,
            secure: cookie.secure,
            httpOnly: cookie.httpOnly,
            hostOnly: cookie.domain == null || cookie.domain!.trim().isEmpty,
            persistent: cookie.expires != null || cookie.maxAge != null,
            originUrl: uri.toString(),
          ),
        )
        .toList(growable: false);
  }

  /// 获取指定名称的 CanonicalCookie
  Future<CanonicalCookie?> getCanonicalCookie(String name) async {
    if (!_initialized) await initialize();
    final uri = Uri.parse(AppConstants.baseUrl);
    final cookies = await loadCanonicalCookiesForRequest(uri);

    for (final cookie in cookies) {
      if (cookie.name == name) return cookie;
    }
    return null;
  }

  /// 加载指定 URI 下的 Cookie 诊断信息（不含真实值）
  Future<List<Map<String, dynamic>>> getCookieDiagnosticsForRequest(
    Uri uri, {
    Iterable<String>? names,
  }) async {
    final normalizedNames = names
        ?.map((name) => name.trim())
        .where((name) => name.isNotEmpty)
        .toSet();
    final cookies = await loadCanonicalCookiesForRequest(uri);
    final diagnostics = cookies
        .where(
          (cookie) =>
              normalizedNames == null || normalizedNames.contains(cookie.name),
        )
        .map(
          (cookie) => {
            'name': cookie.name,
            'domain': cookie.domain,
            'normalizedDomain': cookie.normalizedDomain,
            'path': cookie.path,
            'hostOnly': cookie.hostOnly,
            'valueLength': cookie.value.length,
            'secure': cookie.secure,
            'httpOnly': cookie.httpOnly,
            'persistent': cookie.persistent,
            'source': cookie.source.name,
            'originUrl': cookie.originUrl,
            'originHost': Uri.tryParse(cookie.originUrl ?? '')?.host,
          },
        )
        .toList(growable: false);

    diagnostics.sort((a, b) {
      final nameA = a['name']?.toString() ?? '';
      final nameB = b['name']?.toString() ?? '';
      final nameCompare = nameA.compareTo(nameB);
      if (nameCompare != 0) return nameCompare;

      final pathA = a['path']?.toString().length ?? 0;
      final pathB = b['path']?.toString().length ?? 0;
      return pathB.compareTo(pathA);
    });
    return diagnostics;
  }

  /// 加载应用主域下的会话 Cookie 诊断信息
  Future<List<Map<String, dynamic>>> getSessionCookieDiagnosticsForRequest({
    Uri? uri,
  }) {
    return getCookieDiagnosticsForRequest(
      uri ?? Uri.parse(AppConstants.baseUrl),
      names: sessionCookieNames,
    );
  }

  /// 加载应用主域下的登录相关 Cookie 诊断信息。
  Future<List<Map<String, dynamic>>> getAuthCookieDiagnosticsForRequest({
    Uri? uri,
  }) {
    return getCookieDiagnosticsForRequest(
      uri ?? Uri.parse(AppConstants.baseUrl),
      names: authCookieNames,
    );
  }

  /// 加载所有 CanonicalCookie。
  Future<List<CanonicalCookie>> loadAllCanonicalCookies() async {
    if (!_initialized) await initialize();
    final jar = _cookieJar;
    if (jar is EnhancedPersistCookieJar) {
      return jar.readAllCookies();
    }
    if (jar is DefaultCookieJar) return canonicalCookiesFromMemoryJar(jar);
    return const [];
  }

  /// 持久化初始化失败时，内存 jar 也保留全部 domain/path 作用域。
  @visibleForTesting
  static List<CanonicalCookie> canonicalCookiesFromMemoryJar(
    DefaultCookieJar jar,
  ) {
    final result = <CanonicalCookie>[];
    for (final (hostOnly, domains) in [
      (true, jar.hostCookies),
      (false, jar.domainCookies),
    ]) {
      for (final domain in domains.entries) {
        for (final path in domain.value.entries) {
          for (final stored in path.value.values) {
            if (!jar.ignoreExpires && stored.isExpired()) continue;
            final cookie = stored.cookie;
            result.add(
              CanonicalCookie(
                name: cookie.name,
                value: CookieValueCodec.decode(cookie.value),
                domain: domain.key,
                path: path.key,
                hostOnly: hostOnly,
                expiresAt: cookie.expires?.toUtc(),
                maxAge: cookie.maxAge,
                creationTime: DateTime.fromMillisecondsSinceEpoch(
                  stored.createTimeStamp * 1000,
                  isUtc: true,
                ),
                secure: cookie.secure,
                httpOnly: cookie.httpOnly,
                persistent: cookie.expires != null || cookie.maxAge != null,
              ),
            );
          }
        }
      }
    }
    return result;
  }

  /// 设置 Cookie
  Future<void> setCookie(
    String name,
    String value, {
    String? url,
    String? domain,
    String? path,
    DateTime? expires,
    bool secure = true,
    bool httpOnly = false,
    bool trusted = false,
  }) async {
    if (!_initialized) await initialize();

    try {
      final baseUri = Uri.parse(AppConstants.baseUrl);
      final baseHost = baseUri.host.toLowerCase();
      final uri = Uri.tryParse(url ?? AppConstants.baseUrl) ?? baseUri;
      final normalizedDomain = domain?.trim();
      final effectivePath = path ?? '/';
      // 仅当调用方传入的本来就是主站根 host-only 作用域时才一步补齐安全标志避免双写；
      // 子域、domain 级或非根路径候选必须保留原作用域，交给 enforceAuthCookiePolicy 评分选优。
      final isExactMainHostRootAuth =
          hostOnlyCookieNames.contains(name) &&
          (normalizedDomain == null || normalizedDomain.isEmpty) &&
          uri.host.toLowerCase() == baseHost &&
          effectivePath == '/';
      final cookie = io.Cookie(name, value)
        ..path = effectivePath
        ..secure = isExactMainHostRootAuth
            ? (secure || baseUri.scheme == 'https')
            : secure
        ..httpOnly = isExactMainHostRootAuth ? true : httpOnly;

      if (normalizedDomain != null && normalizedDomain.isNotEmpty) {
        cookie.domain = normalizedDomain;
      }
      if (expires != null) {
        cookie.expires = expires;
      }

      final jar = _cookieJar;
      if (jar is EnhancedPersistCookieJar) {
        await jar.saveFromResponseTrusted(
          uri,
          [cookie],
          trusted: trusted,
          canReplace: canReplaceAuthCookieInPlace,
        );
      } else {
        await _cookieJar!.saveFromResponse(uri, [cookie]);
      }
      if (hostOnlyCookieNames.contains(name)) {
        await enforceAuthCookiePolicy(reason: 'setCookie', names: {name});
      }
      WebViewCookiePriming.instance.invalidate();
    } catch (e) {
      debugPrint('[CookieJar] Failed to set cookie $name: $e');
    }
  }

  /// 删除指定 Cookie。
  ///
  /// [throwOnError] 为 true 时传播持久化写入失败；底层 [EnhancedPersistCookieJar]
  /// 在串行临界区内先完成落盘再提交内存缓存，失败时不会向并发后续操作暴露脏缓存。
  Future<void> deleteCookie(String name, {bool throwOnError = false}) async {
    if (!_initialized) await initialize();

    try {
      final uri = Uri.parse(AppConstants.baseUrl);
      final jar = _cookieJar;
      if (jar is EnhancedPersistCookieJar) {
        // 显式删除走 deleteByName，绕过新鲜度仲裁。
        // 旧实现写"已过期同名 cookie"，会被 isFresherThan 判定为旧值而
        // 静默跳过，对未过期的持久 cookie（如 cf_clearance）是 no-op。
        await jar.deleteByName(uri, name);
      } else {
        // 内存 jar fallback：写过期 cookie 让 DefaultCookieJar 自行清除
        final expired = DateTime.now().subtract(const Duration(days: 1));
        final hosts = await getKnownHostsForDomain(uri.host);

        for (final host in hosts) {
          final hostUri = Uri.parse('https://$host');
          final cookies = await _cookieJar!.loadForRequest(hostUri);

          final expiredCookies = <io.Cookie>[];
          for (final cookie in cookies) {
            if (cookie.name == name) {
              final expired0 = io.Cookie(name, '')
                ..path = cookie.path ?? '/'
                ..expires = expired;
              if (cookie.domain != null) {
                expired0.domain = cookie.domain;
              }
              expiredCookies.add(expired0);
            }
          }

          if (expiredCookies.isNotEmpty) {
            await _cookieJar!.saveFromResponse(hostUri, expiredCookies);
          }
        }
      }

      WebViewCookiePriming.instance.invalidate();
      CookieLogger.delete(name: name, source: 'deleteCookie');
    } catch (e) {
      debugPrint('[CookieJar] Failed to delete cookie $name: $e');
      if (throwOnError) rethrow;
    }
  }

  /// 从磁盘重载持久 cookie（保留内存中的 session cookie）。
  ///
  /// iOS 后台轮询任务在独立 isolate 写同一 cookie 文件，主 isolate 的
  /// 内存缓存不会感知；回前台时调用本方法吸收后台写入的新值，避免之后
  /// 用旧缓存全量覆盖文件、丢掉后台轮换的 token。
  Future<void> reloadPersistedCookies() async {
    if (!_initialized) return;
    final jar = _cookieJar;
    if (jar is! EnhancedPersistCookieJar) return;
    try {
      await jar.reloadPersistedCookies();
      WebViewCookiePriming.instance.invalidate();
    } catch (e) {
      debugPrint('[CookieJar] Failed to reload cookies from disk: $e');
    }
  }

  /// 清除所有 Cookie（包括 WebView cookie store）
  Future<void> clearAll() async {
    if (!_initialized) await initialize();

    try {
      // 先扫描已知域名（必须在 deleteAll 之前，否则 jar 已空扫不到）
      final baseHost = Uri.parse(AppConstants.baseUrl).host;
      final knownHosts = await getKnownHostsForDomain(baseHost);

      await SessionCookieSentinel.instance.cancelAllSweeps();
      WebViewCookiePriming.instance.invalidate();
      await _cookieJar!.deleteAll();
      await SessionCookieSentinel.instance.drain();

      // 直接清理平台存储也必须使在途快照失效。
      _rawWriter.invalidateReads();
      try {
        await _effectiveStrategy.clearWebViewCookies(
          webViewCookieManager,
          knownHosts,
        );
        for (final name in authCookieNames) {
          await _deleteWebViewCookieVariants(
            name,
            knownHosts,
            baseHost: baseHost,
          );
        }
      } finally {
        _rawWriter.invalidateReads();
        WebViewCookiePriming.instance.invalidate();
      }

      CookieLogger.delete(name: '*', source: 'clearAll');
    } catch (e) {
      debugPrint('[CookieJar] Failed to clear cookies: $e');
    }
  }

  /// 从 WebView cookie store 删除指定名称的 cookie。
  ///
  /// 优先通过 [RawCookieWriter.nukeAllVariants] 清理：
  /// - Android 会覆盖 `Secure` / `SameSite=None` / `Partitioned` 等属性变体并
  ///   多轮 `flush()`，避免插件 `deleteCookie` 删不掉 `cf_clearance`；
  /// - iOS / macOS 枚举真实 `WKHTTPCookieStore` 对象并同步清理
  ///   `HTTPCookieStorage.shared`；
  /// - Windows / Linux 先按真实 cookie 精确删，再兜底穷举候选域/路径。
  Future<void> deleteWebViewCookie(String name) async {
    if (!_initialized) await initialize();

    try {
      final baseHost = Uri.parse(AppConstants.baseUrl).host;
      final hosts = await getKnownHostsForDomain(baseHost);
      await _deleteWebViewCookieVariants(name, hosts, baseHost: baseHost);
      WebViewCookiePriming.instance.invalidate();
    } catch (e) {
      debugPrint('[CookieJar] Failed to delete WebView cookie $name: $e');
    }
  }

  Future<void> _deleteWebViewCookieVariants(
    String name,
    Set<String> hosts, {
    String? baseHost,
  }) async {
    final effectiveBaseHost =
        (baseHost ?? Uri.parse(AppConstants.baseUrl).host).toLowerCase();
    final useRawWriter = _rawWriter.isSupported;
    for (final rawHost in hosts) {
      final host = rawHost.toLowerCase();
      final url = 'https://$host';
      final domainCandidates = <String?>{
        null,
        host,
        '.$host',
        if (effectiveBaseHost.isNotEmpty && effectiveBaseHost != host) ...[
          effectiveBaseHost,
          '.$effectiveBaseHost',
        ],
      };
      if (useRawWriter) {
        try {
          await _rawWriter.nukeAllVariants(
            url: url,
            name: name,
            domainCandidates: domainCandidates.toList(growable: false),
            pathCandidates: const ['/'],
          );
          continue;
        } catch (e) {
          debugPrint(
            '[CookieJar] RawCookieWriter.nukeAllVariants failed for '
            '$name @ $host, fallback to CookieManager.deleteCookie: $e',
          );
        }
      }
      final webUri = WebUri(url);
      for (final domain in domainCandidates) {
        try {
          await webViewCookieManager.deleteCookie(
            url: webUri,
            name: name,
            domain: domain,
            path: '/',
          );
        } catch (e) {
          debugPrint(
            '[CookieJar] Failed to delete WebView cookie $name for host=$host domain=$domain: $e',
          );
        }
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 便捷方法
  // ---------------------------------------------------------------------------

  /// 获取 _t token
  Future<String?> getTToken() => getCookieValue('_t');

  /// 采纳 / 恢复 `_t` 时拿不到服务端给的过期时间，按 Discourse 默认
  /// `maximum_session_age`（60 天）兜底。
  ///
  /// jar 只把带过期时间的 cookie 落盘，会话 cookie 只留在内存；而 WebView
  /// 会把会话 cookie 跨重启保留。采纳 WebView 的 `_t` 或恢复上一枚值时若
  /// 丢了过期时间，这枚值就只活在内存里：下次冷启动 jar 里没有 `_t`，
  /// 登录态检查直接判未登录——刚救回来的会话一重启又掉。
  static const Duration sessionTokenFallbackLifetime = Duration(days: 60);

  /// 为可信写入的 `_t` 决定过期时间：候选值自带的 → jar 里原值的 →
  /// 兜底 [sessionTokenFallbackLifetime]。只接受仍在未来的时间，已过期的
  /// 一律视为缺失。纯函数，便于测试。
  static DateTime resolveSessionTokenExpiry({
    DateTime? candidate,
    DateTime? existing,
    DateTime? now,
  }) {
    final base = now ?? DateTime.now();
    if (candidate != null && candidate.isAfter(base)) return candidate;
    if (existing != null && existing.isAfter(base)) return existing;
    return base.add(sessionTokenFallbackLifetime);
  }

  /// 读出 jar 里当前 `_t` 的过期时间后调用 [resolveSessionTokenExpiry]。
  Future<DateTime> resolveSessionTokenExpiryFor(DateTime? candidate) async {
    DateTime? existing;
    try {
      existing = (await getCanonicalCookie('_t'))?.effectiveExpiresAt;
    } catch (e) {
      debugPrint('[CookieJar] 读取 _t 过期时间失败: $e');
    }
    return resolveSessionTokenExpiry(candidate: candidate, existing: existing);
  }

  /// 可信写入 `_t`，并保证它带过期时间（能落盘）。
  ///
  /// 「采纳 / 恢复」路径写 `_t` 都应走这里，不要直接 [setCookie]：后者不带
  /// [expires] 时写出的是会话 cookie，不会落盘。
  Future<void> setSessionTokenTrusted(String value, {DateTime? expires}) async {
    final resolved = await resolveSessionTokenExpiryFor(expires);
    await setCookie(
      '_t',
      value,
      httpOnly: true,
      trusted: true,
      expires: resolved,
    );
  }

  /// 获取 _t 的诊断信息
  Future<Map<String, dynamic>> getTTokenDiagnostics() async {
    if (!_initialized) await initialize();
    try {
      final uri = Uri.parse(AppConstants.baseUrl);
      final cookies = await _cookieJar!.loadForRequest(uri);
      final tCookies = cookies.where((c) => c.name == '_t').toList();
      return {
        'count': tCookies.length,
        'variants': tCookies
            .map(
              (c) => {
                'domain': c.domain,
                'path': c.path,
                'len': c.value.length,
                'hasPrefix': c.value.startsWith(CookieValueCodec.prefix),
              },
            )
            .toList(),
      };
    } catch (e) {
      return {'error': e.toString()};
    }
  }

  /// 获取 cf_clearance
  Future<String?> getCfClearance() => getCookieValue('cf_clearance');

  /// 获取 cf_clearance 的原始 Cookie 对象
  Future<io.Cookie?> getCfClearanceCookie() async {
    if (!_initialized) await initialize();
    try {
      final uri = Uri.parse(AppConstants.baseUrl);
      final cookies = await _cookieJar!.loadForRequest(uri);
      for (final cookie in cookies) {
        if (cookie.name == 'cf_clearance') return cookie;
      }
    } catch (e) {
      debugPrint('[CookieJar] Failed to get cf_clearance cookie: $e');
    }
    return null;
  }

  /// 恢复 cf_clearance（退出登录后保留 CF 通行证）
  Future<void> restoreCfClearance(io.Cookie cookie) async {
    if (!_initialized) await initialize();
    try {
      final uri = Uri.parse(AppConstants.baseUrl);
      await _cookieJar!.saveFromResponse(uri, [cookie]);
      WebViewCookiePriming.instance.invalidate();
    } catch (e) {
      debugPrint('[CookieJar] Failed to restore cf_clearance: $e');
    }
  }

  /// 获取所有 Cookie 的字符串形式（用于请求头诊断）
  Future<String?> getCookieHeader() async {
    return getCookieHeaderForRequest(Uri.parse(AppConstants.baseUrl));
  }

  /// 获取指定 URI 可见 Cookie 的字符串形式（用于 retry 等手工补 Header）。
  Future<String?> getCookieHeaderForRequest(Uri uri) async {
    if (!_initialized) await initialize();

    try {
      final cookies = await _cookieJar!.loadForRequest(uri);
      return buildCookieHeaderForRequest(cookies, uri);
    } catch (e) {
      debugPrint('[CookieJar] Failed to get cookie header for $uri: $e');
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // 工具方法
  // ---------------------------------------------------------------------------

  @visibleForTesting
  static String? buildCookieHeaderForRequest(List<io.Cookie> cookies, Uri uri) {
    if (cookies.isEmpty) return null;
    final header = _selectCookiesForHeader(
      cookies,
      uri,
    ).map((c) => '${c.name}=${CookieValueCodec.decode(c.value)}').join('; ');
    return header.isEmpty ? null : header;
  }

  static List<io.Cookie> _selectCookiesForHeader(
    List<io.Cookie> cookies,
    Uri uri,
  ) {
    final requestHost = uri.host.toLowerCase();
    final selected = <String, io.Cookie>{};
    for (final cookie in cookies) {
      final isHostOnlyAuth = hostOnlyCookieNames.contains(cookie.name);
      if (isHostOnlyAuth && requestHost != appBaseHost) continue;
      final key = isHostOnlyAuth
          ? cookie.name
          : '${cookie.name}|${cookie.path ?? '/'}';
      final existing = selected[key];
      if (existing == null ||
          _compareHeaderCookiePriority(cookie, existing, requestHost) > 0) {
        selected[key] = cookie;
      }
    }
    return selected.values.toList()..sort((a, b) {
      final pathCompare = (b.path?.length ?? 0).compareTo(a.path?.length ?? 0);
      if (pathCompare != 0) return pathCompare;
      return _compareHeaderCookiePriority(b, a, requestHost);
    });
  }

  static int _compareHeaderCookiePriority(
    io.Cookie candidate,
    io.Cookie existing,
    String requestHost,
  ) {
    final scoreDiff =
        _headerCookiePriorityScore(candidate, requestHost) -
        _headerCookiePriorityScore(existing, requestHost);
    if (scoreDiff != 0) return scoreDiff;

    // 同分时按过期时间取最新("取新"兜底,同 AppCookieManager):同名多枚时
    // 后签发的过期更晚、即当前有效那枚。
    final candidateExpires = candidate.expires;
    final existingExpires = existing.expires;
    if (candidateExpires != null &&
        existingExpires != null &&
        candidateExpires != existingExpires) {
      return candidateExpires.compareTo(existingExpires);
    }
    if ((candidateExpires == null) != (existingExpires == null)) {
      return candidateExpires != null ? 1 : -1;
    }
    return candidate.value.length.compareTo(existing.value.length);
  }

  static int _headerCookiePriorityScore(io.Cookie cookie, String requestHost) {
    final normalizedDomain = cookie.domain?.trim().toLowerCase().replaceFirst(
      RegExp(r'^\.'),
      '',
    );
    final isHostOnlyAuth = hostOnlyCookieNames.contains(cookie.name);
    final isRootPath = cookie.path == null || cookie.path == '/';

    var score = 0;
    if (normalizedDomain == null || normalizedDomain.isEmpty) {
      score = 10000;
    } else if (normalizedDomain == requestHost) {
      score = 9000 + normalizedDomain.length;
    } else if (requestHost.endsWith('.$normalizedDomain')) {
      score = 1000 + normalizedDomain.length;
    } else {
      score = normalizedDomain.length;
    }

    if (isHostOnlyAuth) {
      if (requestHost == appBaseHost) score += 2000;
      if (isRootPath) score += 1500;
      if (cookie.httpOnly) score += 250;
      if (cookie.secure) score += 250;
    }
    return score;
  }

  /// 从 jar 中扫描已知的相关域名
  Future<Set<String>> getKnownHostsForDomain(String baseDomain) async {
    if (!_initialized) await initialize();
    final hosts = <String>{baseDomain};

    final jar = _cookieJar;
    if (jar is EnhancedPersistCookieJar) {
      try {
        final cookies = await jar.readAllCookies();
        for (final cookie in cookies) {
          final d = cookie.normalizedDomain;
          if (d != null &&
              d.isNotEmpty &&
              (d == baseDomain || d.endsWith('.$baseDomain'))) {
            hosts.add(d);
          }
        }
      } catch (e) {
        debugPrint('[CookieJar] Failed to scan related hosts: $e');
      }
    }

    return hosts;
  }

  /// 标准化 WebView cookie domain
  static String? normalizeWebViewCookieDomain(String? rawDomain) {
    final trimmed = rawDomain?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed.startsWith('.') ? trimmed.substring(1) : trimmed;
  }

  /// flutter_inappwebview 的 expires 兼容处理
  static DateTime? parseWebViewCookieExpires(int? rawExpiresDate) {
    if (rawExpiresDate == null || rawExpiresDate <= 0) return null;
    final normalizedMillis = rawExpiresDate < 100000000000
        ? rawExpiresDate * 1000
        : rawExpiresDate;
    return DateTime.fromMillisecondsSinceEpoch(normalizedMillis);
  }

  /// 是否是关键 cookie
  static bool isCriticalCookie(String name) =>
      criticalCookieNames.contains(name);

  /// 应用主站 host。
  static String get appBaseHost =>
      Uri.parse(AppConstants.baseUrl).host.toLowerCase();

  /// 检查 domain 是否匹配应用主域
  static bool matchesAppHost(String? domain) {
    final baseHost = appBaseHost;
    final normalized = domain?.trim().replaceFirst(RegExp(r'^\.'), '');
    if (normalized == null || normalized.isEmpty) return true;
    final lower = normalized.toLowerCase();
    return lower == baseHost || lower.endsWith('.$baseHost');
  }

  /// Windows：通过页面级 controller 的 CDP 读取实时 cookie 值。
  Future<Set<String>> readCookieValuesFromController(
    InAppWebViewController controller,
    String name, {
    String? currentUrl,
  }) async {
    final cookies = await _readWindowsCookiesFromController(
      controller,
      currentUrl: currentUrl,
    );
    return {
      for (final cookie in cookies)
        if (cookie['name'] == name &&
            (cookie['value']?.toString().isNotEmpty ?? false))
          CookieValueCodec.decode(cookie['value'].toString()),
    };
  }

  /// Windows：读取单个候选值，失败时由调用方决定回退行为。
  Future<String?> readCookieValueFromController(
    InAppWebViewController controller,
    String name, {
    String? currentUrl,
  }) async {
    if (!io.Platform.isWindows) return null;

    try {
      final rawCookies = await _readWindowsCookiesFromController(
        controller,
        currentUrl: currentUrl,
      );
      String? fallback;
      for (final raw in rawCookies) {
        final cookieName = raw['name']?.toString();
        final value = raw['value']?.toString() ?? '';
        final domain = raw['domain']?.toString();
        if (cookieName != name || value.isEmpty) continue;
        if (matchesAppHost(domain)) {
          return value;
        }
        fallback ??= value;
      }
      return fallback;
    } catch (e) {
      debugPrint('[CookieJar][Windows] Failed to read live cookie $name: $e');
      return null;
    }
  }

  /// Windows：通过页面级 controller 的 CDP 将关键 cookie 直接写入 CookieJar。
  ///
  /// 若传入 [verifiedAuthNames]，仅在对应认证 Cookie 实际落库完成后才记入其名称，
  /// 供调用方区分“仅同步了非认证 Cookie”与“已核实并同步认证 Cookie”。
  Future<int> syncCriticalCookiesFromController(
    InAppWebViewController controller, {
    String? currentUrl,
    Set<String>? cookieNames,
    Set<String>? excludeCookieNames,
    Map<String, String>? acceptValues,
    int? requestGeneration,
    bool Function()? isCancelled,
    Future<void>? cancelFuture,
    Duration readTimeout = const Duration(seconds: 5),
    bool trusted = false,
    bool trustAuthCookies = false,
    bool throwOnError = false,
    Set<String>? verifiedAuthNames,
    required Future<bool> Function(String name, String value) shouldSyncCookie,
  }) async {
    if (!io.Platform.isWindows) return 0;
    if (!_initialized) await initialize();

    bool isStaleOrCancelled() =>
        (requestGeneration != null &&
            !AuthSession().isValid(requestGeneration)) ||
        (isCancelled?.call() ?? false);

    try {
      if (isStaleOrCancelled()) return 0;
      final uri =
          Uri.tryParse(currentUrl ?? AppConstants.baseUrl) ??
          Uri.parse(AppConstants.baseUrl);
      final readFuture = _readWindowsCookiesFromController(
        controller,
        currentUrl: currentUrl,
      );
      unawaited(readFuture.then<void>((_) {}, onError: (Object _) {}));
      final rawCookies = await _awaitCdpReadWithCancelAndTimeout(
        readFuture,
        cancelFuture: cancelFuture,
        timeout: readTimeout,
      );
      if (rawCookies == null || isStaleOrCancelled()) return 0;
      final filtered = <Map<String, dynamic>>[];
      for (final raw in rawCookies) {
        final name = raw['name']?.toString();
        final value = raw['value']?.toString() ?? '';
        if (name == null || value.isEmpty) continue;
        if (cookieNames != null && !cookieNames.contains(name)) continue;
        if (excludeCookieNames != null && excludeCookieNames.contains(name)) {
          continue;
        }
        final onlyValue = acceptValues?[name];
        if (onlyValue != null &&
            CookieValueCodec.decode(value) != CookieValueCodec.decode(onlyValue)) {
          continue;
        }
        if (!matchesAppHost(raw['domain']?.toString())) continue;
        // CDP 快路径也必须经过边界同步的在位值判定，不能直接绕过闸门。
        if (!await shouldSyncCookie(name, value)) {
          continue;
        }
        filtered.add(raw);
      }

      if (filtered.isEmpty) return 0;
      if (isStaleOrCancelled()) return 0;

      final jar = _cookieJar;
      if (jar is EnhancedPersistCookieJar) {
        final remaining = [...filtered];
        if (trusted && acceptValues?['cf_clearance'] != null) {
          final verified = filtered
              .where((raw) => raw['name'] == 'cf_clearance')
              .map(
                (raw) => CdpCookieParser.parse(raw, originUrl: uri.toString()),
              )
              .whereType<CanonicalCookie>()
              .toList();
          if (verified.isNotEmpty) {
            if (isStaleOrCancelled()) return 0;
            // 新旧值可能属于不同 CHIPS 分区，不能仅按 storageKey 更新，
            // 否则请求选优仍可能挑中 expires 更晚的旧副本。
            await jar.replaceByNameForSite(uri, 'cf_clearance', verified);
            remaining.removeWhere((raw) => raw['name'] == 'cf_clearance');
          }
        }
        if (isStaleOrCancelled()) return 0;
        if (trustAuthCookies && !trusted) {
          final authCdp = <Map<String, dynamic>>[];
          final otherCdp = <Map<String, dynamic>>[];
          for (final raw in remaining) {
            final name = raw['name']?.toString();
            if (name != null && authCookieNames.contains(name)) {
              authCdp.add(raw);
            } else {
              otherCdp.add(raw);
            }
          }
          var saved = 0;
          if (otherCdp.isNotEmpty) {
            await jar.saveFromCdpCookies(uri, otherCdp, trusted: false);
            saved += otherCdp.length;
          }
          if (authCdp.isNotEmpty) {
            if (isStaleOrCancelled()) return saved;
            await jar.saveFromCdpCookies(uri, authCdp, trusted: true);
            saved += authCdp.length;
            verifiedAuthNames?.addAll(
              authCdp.map((raw) => raw['name']?.toString()).whereType<String>(),
            );
          }
        } else if (remaining.isNotEmpty) {
          await jar.saveFromCdpCookies(uri, remaining, trusted: trusted);
          verifiedAuthNames?.addAll(
            remaining
                .map((raw) => raw['name']?.toString())
                .whereType<String>()
                .where(authCookieNames.contains),
          );
        }
        final authNames = filtered
            .map((raw) => raw['name']?.toString())
            .whereType<String>()
            .where(hostOnlyCookieNames.contains)
            .toSet();
        if (authNames.isNotEmpty) {
          await enforceAuthCookiePolicy(
            reason: 'windows_cdp_sync',
            names: authNames,
          );
        }
        WebViewCookiePriming.instance.invalidate();
        return filtered.length;
      }

      final toSave = <io.Cookie>[];
      for (final raw in filtered) {
        final name = raw['name']?.toString();
        final value = raw['value']?.toString() ?? '';
        if (name == null || value.isEmpty) continue;

        io.Cookie cookie;
        try {
          cookie = io.Cookie(name, value);
        } catch (_) {
          cookie = io.Cookie(name, CookieValueCodec.encode(value));
        }

        final domain = raw['domain']?.toString();
        final path = raw['path']?.toString();
        final secure = raw['secure'] == true;
        final httpOnly = raw['httpOnly'] == true;
        final expires = raw['expires'];

        if (domain != null && domain.trim().isNotEmpty) {
          cookie.domain = domain;
        }
        cookie
          ..path = path == null || path.isEmpty ? '/' : path
          ..secure = secure
          ..httpOnly = httpOnly;
        if (expires is num && expires > 0) {
          cookie.expires = DateTime.fromMillisecondsSinceEpoch(
            (expires * 1000).round(),
          );
        }
        toSave.add(cookie);
      }

      if (toSave.isEmpty) return 0;
      if (isStaleOrCancelled()) return 0;
      await _cookieJar!.saveFromResponse(uri, toSave);
      verifiedAuthNames?.addAll(
        toSave
            .map((cookie) => cookie.name)
            .where(authCookieNames.contains),
      );
      final authNames = toSave
          .map((cookie) => cookie.name)
          .where(hostOnlyCookieNames.contains)
          .toSet();
      if (authNames.isNotEmpty) {
        await enforceAuthCookiePolicy(
          reason: 'windows_controller_sync',
          names: authNames,
        );
      }
      WebViewCookiePriming.instance.invalidate();
      return toSave.length;
    } catch (e) {
      debugPrint('[CookieJar][Windows] Failed to sync live cookies: $e');
      if (throwOnError) rethrow;
      return 0;
    }
  }

  Future<T?> _awaitCdpReadWithCancelAndTimeout<T>(
    Future<T> pending, {
    Future<void>? cancelFuture,
    required Duration timeout,
  }) {
    final timed = pending.timeout(timeout);
    if (cancelFuture == null) return timed;
    Completer<T?>? active = Completer<T?>();
    final future = active.future;
    void finishValue(T? value) {
      final completer = active;
      active = null;
      if (completer != null && !completer.isCompleted) {
        completer.complete(value);
      }
    }

    void finishError(Object error, StackTrace stackTrace) {
      final completer = active;
      active = null;
      if (completer != null && !completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    }

    timed.then(finishValue, onError: finishError);
    cancelFuture.then<void>(
      (_) => finishValue(null),
      onError: (Object _) => finishValue(null),
    );
    return future;
  }

  Future<List<Map<String, dynamic>>> _readWindowsCookiesFromController(
    InAppWebViewController controller, {
    String? currentUrl,
  }) async {
    final baseUri = Uri.parse(AppConstants.baseUrl);
    final hosts = await getKnownHostsForDomain(baseUri.host);
    final currentHost = Uri.tryParse(currentUrl ?? '')?.host;
    if (currentHost != null &&
        currentHost.isNotEmpty &&
        matchesAppHost(currentHost)) {
      hosts.add(currentHost);
    }

    final urls = <String>{
      AppConstants.baseUrl,
      '${AppConstants.baseUrl}/',
      if (currentUrl != null && currentUrl.isNotEmpty) currentUrl,
      for (final host in hosts) 'https://$host',
      for (final host in hosts) 'https://$host/',
    }.toList(growable: false);

    final result = await controller.callDevToolsProtocolMethod(
      methodName: 'Network.getCookies',
      parameters: {'urls': urls},
    );
    final rawCookies = result is Map<String, dynamic>
        ? result['cookies']
        : null;
    if (rawCookies is! List) return const [];

    return rawCookies
        .whereType<Map>()
        .map((raw) => raw.map((key, value) => MapEntry(key.toString(), value)))
        .cast<Map<String, dynamic>>()
        .where((raw) => matchesAppHost(raw['domain']?.toString()))
        .toList(growable: false);
  }
}
