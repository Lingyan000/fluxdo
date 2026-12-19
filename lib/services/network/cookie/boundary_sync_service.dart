import 'dart:async';
import 'dart:io' as io;

import 'package:enhanced_cookie_jar/enhanced_cookie_jar.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:synchronized/synchronized.dart';

import '../../../constants.dart';
import '../../auth_session.dart';
import '../../log/log_writer.dart';
import '../../cf_clearance_authority.dart';
import 'cookie_jar_service.dart';
import 'cookie_logger.dart';
import 'raw_cookie_writer.dart';
import 'strategy/platform_cookie_strategy.dart';
import 'webview_cookie_priming.dart';

/// 边界同步服务：在登录成功、CF 验证成功等关键时机，
/// 从 WebView CookieManager 读取 cookie 写入 CookieJar。
///
/// 只在边界时机调用，不做常态同步。
class BoundarySyncService {
  BoundarySyncService._internal();

  static final BoundarySyncService instance = BoundarySyncService._internal();

  final CookieJarService _jar = CookieJarService();
  final PlatformCookieStrategy _strategy = PlatformCookieStrategy.create();

  // 读取快照、判定在位值、写入必须串行：否则两个同步都在 jar 空时放行，
  // 较慢的旧快照仍会在新值落库后覆盖它。CDP 与 CookieManager 共用此锁。
  final Lock _syncLock = Lock();

  /// 平台 Cookie 读取单次上限；与 RawCookieWriter 一致，避免平台回调挂起永久锁死 _syncLock。
  static const Duration defaultReadTimeout = Duration(seconds: 5);

  @visibleForTesting
  Duration readTimeoutForTesting = defaultReadTimeout;

  /// 已记录过的良性双变体签名（会话级，防同一对变体随轮询反复刷日志）。
  final Set<String> _loggedBenignDuplicateSignatures = <String>{};
  static const int _maxBenignDuplicateSignatures = 32;

  /// 记录验证前可见的全部同名值，包括 WebView 中并存的旧副本。
  /// 只读取，不修改 jar；用于区分本轮新值与删除后仍残留的分区 Cookie。
  Future<Set<String>> readCookieValuesFromWebView({
    required String name,
    String? currentUrl,
    InAppWebViewController? controller,
  }) async {
    try {
      final cookies = await _strategy.readCookiesFromWebView(
        _jar.webViewCookieManager,
        currentUrl ?? AppConstants.baseUrl,
      );
      final values = {
        for (final cookie in cookies)
          if (cookie.name == name && cookie.value.isNotEmpty)
            CookieValueCodec.decode(cookie.value),
      };
      // 优先读取共享存储，避免验证页关闭后继续依赖已销毁的控制器。
      if (values.isNotEmpty || !io.Platform.isWindows || controller == null) {
        return values;
      }
    } catch (_) {
      if (!io.Platform.isWindows || controller == null) rethrow;
    }
    return _jar.readCookieValuesFromController(
      controller,
      name,
      currentUrl: currentUrl,
    );
  }

  /// 从 WebView 读取一个 cookie 值，但不写入 CookieJar。
  ///
  /// 用于 auth 恢复时把 WebView session 当作候选值先验证，避免未验证的
  /// session cookie 覆盖 native canonical cookie。
  Future<String?> readCookieValueFromWebView({
    String? currentUrl,
    InAppWebViewController? controller,
    required String name,
    bool allowLowConfidenceSessionCookies = false,
  }) async {
    final url = currentUrl ?? AppConstants.baseUrl;
    final uri = Uri.parse(url);
    final host = uri.host;

    if (io.Platform.isWindows && controller != null) {
      return _jar.readCookieValueFromController(
        controller,
        name,
        currentUrl: url,
      );
    }

    final webViewCookies = await _strategy.readCookiesFromWebView(
      _jar.webViewCookieManager,
      url,
    );
    final matches = <Cookie>[];
    for (final cookie in webViewCookies) {
      final value = cookie.value?.toString() ?? '';
      if (cookie.name != name || value.isEmpty) continue;
      if (CookieJarService.sessionCookieNames.contains(cookie.name) &&
          _isLowConfidenceWebViewCookie(cookie) &&
          !allowLowConfidenceSessionCookies) {
        continue;
      }
      matches.add(cookie);
    }
    if (matches.isEmpty) return null;

    final selected = CookieJarService.sessionCookieNames.contains(name)
        ? _selectBestSessionCookie(matches, host)
        : matches.first;
    return selected?.value?.toString();
  }

  /// 从 WebView 读 cookie 写入 jar。
  ///
  /// [currentUrl] 当前页面 URL，用于确定读取哪个域名的 cookie。
  /// [cookieNames] 只同步指定的 cookie 名；null 表示同步所有。
  /// [excludeCookieNames] 排除指定 cookie；用于 CF/预登录流程避免写回 session。
  /// [trusted] 标记为权威写入（CF challenge 确认后），让写入升 version 盖过旧值。
  /// [acceptValues] cookie 名 → 只接受的值；用于 challenge 场景按确认的 fresh 值
  ///   过滤，排除 WebView 中可能残留的旧变体。与 trusted 同用时，确认的
  ///   cf_clearance 可替换验证期间被普通同步抢先写回的副本。
  /// [throwOnError] 关键同步保留失败信息，避免完成日志把异常误报为成功。
  /// [requireAuthCookies] 要求本次同步必须从浏览器实际核实到 `_t` 认证 Cookie
  /// （包含值已与 Jar 一致的情况）；若读取为空或仅同步了非认证 Cookie，则抛出异常。
  Future<void> syncFromWebView({
    String? currentUrl,
    InAppWebViewController? controller,
    Set<String>? cookieNames,
    Set<String>? excludeCookieNames,
    bool allowLowConfidenceSessionCookies = false,
    int? requestGeneration,
    bool Function()? isCancelled,
    Future<void>? cancelFuture,
    bool trusted = false,
    bool trustAuthCookies = false,
    Map<String, String>? acceptValues,
    bool throwOnError = false,
    bool requireAuthCookies = false,
  }) => _syncLock.synchronized(
    () => _syncFromWebView(
      currentUrl: currentUrl,
      controller: controller,
      cookieNames: cookieNames,
      excludeCookieNames: excludeCookieNames,
      allowLowConfidenceSessionCookies: allowLowConfidenceSessionCookies,
      requestGeneration: requestGeneration,
      isCancelled: isCancelled,
      cancelFuture: cancelFuture,
      trusted: trusted,
      trustAuthCookies: trustAuthCookies,
      acceptValues: acceptValues,
      throwOnError: throwOnError,
      requireAuthCookies: requireAuthCookies,
    ),
  );

  Future<void> _syncFromWebView({
    String? currentUrl,
    InAppWebViewController? controller,
    Set<String>? cookieNames,
    Set<String>? excludeCookieNames,
    bool allowLowConfidenceSessionCookies = false,
    int? requestGeneration,
    bool Function()? isCancelled,
    Future<void>? cancelFuture,
    bool trusted = false,
    bool trustAuthCookies = false,
    Map<String, String>? acceptValues,
    bool throwOnError = false,
    bool requireAuthCookies = false,
  }) async {
    final url = currentUrl ?? AppConstants.baseUrl;
    final uri = Uri.parse(url);
    final host = uri.host;

    bool isStaleOrCancelled() =>
        (requestGeneration != null &&
            !AuthSession().isValid(requestGeneration)) ||
        (isCancelled?.call() ?? false);

    Future<void>? effectiveCancelFuture;
    if (cancelFuture != null || requestGeneration != null) {
      effectiveCancelFuture = Future.any<void>([
        ?cancelFuture,
        if (requestGeneration != null)
          AuthSession().cancelToken.whenCancel.then<void>((_) {}),
      ]);
      unawaited(
        effectiveCancelFuture.then<void>((_) {}, onError: (Object _) {}),
      );
    }

    try {
      if (isStaleOrCancelled()) {
        debugPrint(
          '[BoundarySync] 跳过过期或已取消的同步: '
          'gen=$requestGeneration current=${AuthSession().generation}',
        );
        return;
      }

      if (io.Platform.isWindows && controller != null) {
        final cdpVerifiedAuthNames = <String>{};
        final synced = await _jar.syncCriticalCookiesFromController(
          controller,
          currentUrl: url,
          cookieNames: cookieNames,
          excludeCookieNames: excludeCookieNames,
          requestGeneration: requestGeneration,
          isCancelled: isCancelled,
          cancelFuture: effectiveCancelFuture,
          readTimeout: readTimeoutForTesting,
          trusted: trusted,
          trustAuthCookies: trustAuthCookies,
          acceptValues: acceptValues,
          throwOnError: throwOnError,
          verifiedAuthNames: cdpVerifiedAuthNames,
          shouldSyncCookie: (name, value) => _shouldSyncCookie(
            name,
            value,
            url: url,
            trusted: trusted,
            acceptValues: acceptValues,
          ),
        );
        if (isStaleOrCancelled()) return;
        final hasVerifiedAuth = cdpVerifiedAuthNames.contains('_t');
        if (synced > 0) {
          if ((trustAuthCookies || trusted) && hasVerifiedAuth) {
            WebViewCookiePriming.instance.clearAuthForwardSyncBlock(
              requestGeneration ?? AuthSession().generation,
            );
          }
          final syncedDetails = await _jar.getCookieDiagnosticsForRequest(
            uri,
            names: cookieNames,
          );
          CookieLogger.sync(
            direction: 'WebView(CDP) → CookieJar',
            count: synced,
            names: cookieNames?.toList() ?? const [],
            source: 'boundary_sync',
            url: url,
            cookieDetails: syncedDetails,
          );
          if (!requireAuthCookies || hasVerifiedAuth) {
            return;
          }
        }
        if (isStaleOrCancelled()) return;
      }

      // 通过 strategy 读取（Linux 用 getAllCookies 兜底），同时受取消信号和读取超时约束，
      // 防止平台回调永久挂起时锁死全局 _syncLock。
      final readFuture = _strategy.readCookiesFromWebView(
        _jar.webViewCookieManager,
        url,
      );
      unawaited(readFuture.then<void>((_) {}, onError: (Object _) {}));
      final webViewCookies = await _awaitReadWithCancelAndTimeout(
        readFuture,
        cancelFuture: effectiveCancelFuture,
        timeout: readTimeoutForTesting,
      );
      if (webViewCookies == null || isStaleOrCancelled()) {
        debugPrint(
          '[BoundarySync] 读取阶段已取消或会话失效，放弃本次同步: '
          'gen=$requestGeneration current=${AuthSession().generation}',
        );
        return;
      }
      final cookiesToPersist = <Cookie>[];
      final cookieGroups = <String, List<Cookie>>{};

      for (final wc in webViewCookies) {
        final value = wc.value?.toString() ?? '';
        if (value.isEmpty) continue;
        if (cookieNames != null && !cookieNames.contains(wc.name)) continue;
        if (excludeCookieNames != null &&
            excludeCookieNames.contains(wc.name)) {
          continue;
        }
        // challenge 场景：只接受确认的 fresh 值，排除 WebView 残留的旧变体。
        final onlyValue = acceptValues?[wc.name];
        if (onlyValue != null &&
            CookieValueCodec.decode(value) !=
                CookieValueCodec.decode(onlyValue)) {
          continue;
        }

        cookieGroups.putIfAbsent(wc.name, () => <Cookie>[]).add(wc);
      }

      for (final entry in cookieGroups.entries) {
        final isSessionCookie = CookieJarService.sessionCookieNames.contains(
          entry.key,
        );
        final selected = isSessionCookie
            ? _selectBestSessionCookie(entry.value, host)
            : _selectBestWebViewCookie(entry.value, host);
        if (selected == null) continue;

        if (entry.value.length > 1) {
          // 日志为 best-effort,不阻塞同步主流程
          unawaited(
            _logDuplicateWebViewCookies(
              url: url,
              host: host,
              name: entry.key,
              cookies: entry.value,
              selected: selected,
              isSessionCookie: isSessionCookie,
            ),
          );
        }
        cookiesToPersist.add(selected);
      }

      final toSave = <io.Cookie>[];
      final verifiedAuthNames = <String>{};
      final pendingAuthNames = <String>{};
      final forcedHostOnlySessionCookies = <Map<String, dynamic>>[];

      for (final wc in cookiesToPersist) {
        final value = wc.value?.toString() ?? '';
        final isSessionCookie = CookieJarService.sessionCookieNames.contains(
          wc.name,
        );
        final isHostOnlyCookie = CookieJarService.hostOnlyCookieNames.contains(
          wc.name,
        );
        final lowConfidenceSnapshot = _isLowConfidenceWebViewCookie(wc);
        final acceptLowConfidenceSession =
            allowLowConfidenceSessionCookies || trustAuthCookies;
        if (isSessionCookie &&
            lowConfidenceSnapshot &&
            !acceptLowConfidenceSession) {
          debugPrint('[BoundarySync] ${wc.name}: 跳过低置信度会话 Cookie 快照');
          continue;
        }

        if (!await _shouldSyncCookie(
          wc.name,
          value,
          url: url,
          trusted: trusted,
          acceptValues: acceptValues,
        )) {
          continue;
        }

        // 旧 Android 等低置信度快照缺少 path/secure/httpOnly/expiresDate 时，
        // 先读取 jar 中已有的权威条目，保留既有作用域与持久化有效期，
        // 避免接受轮换新值时把持久化 _t 退化为内存会话 Cookie。
        CanonicalCookie? existingCanonical;
        if (isSessionCookie &&
            (wc.path == null ||
                wc.isSecure == null ||
                wc.isHttpOnly == null ||
                wc.expiresDate == null)) {
          existingCanonical = await _jar.getCanonicalCookie(wc.name);
        }

        // domain 处理：优先用平台返回值，旧 Android 兜底
        String? domain;
        final rawDomain = wc.domain?.trim();
        final shouldForceSessionHostOnly = isHostOnlyCookie;
        if (shouldForceSessionHostOnly) {
          domain = null;
          if (rawDomain != null && rawDomain.isNotEmpty) {
            forcedHostOnlySessionCookies.add({
              'name': wc.name,
              'webViewDomain': wc.domain,
              'path': wc.path,
              'valueLength': value.length,
            });
          }
        } else if (rawDomain != null && rawDomain.startsWith('.')) {
          // 浏览器约定: 前导点表示真 domain cookie(原始 Set-Cookie 带 Domain=)
          domain = rawDomain;
        } else if (rawDomain != null && rawDomain.isNotEmpty) {
          // 无前导点表示 host-only(WebView 回读时对 host-only cookie
          // 会回填裸 host 到 domain 字段, 这里必须当 host-only 处理,
          // 否则 _t 等会话 cookie 会被写成 domain cookie 挂到子域名上)
          domain = null;
        } else if (isHostOnlyCookie) {
          // 主域 host-only Cookie 缺失 domain 时，保持 host-only 语义，
          // 不再放大到子域名。
          domain = null;
        } else {
          // 旧 Android（GET_COOKIE_INFO 不支持）：domain 为 null
          // 优先继承 jar 中已有的 domain
          final existing = await _jar.getCanonicalCookie(wc.name);
          if (existing != null &&
              existing.domain != null &&
              existing.domain!.trim().isNotEmpty) {
            domain = existing.domain;
            debugPrint(
              '[BoundarySync] ${wc.name}: domain=null, 继承 jar 已有 domain=${existing.domain}',
            );
          } else {
            // jar 也没有 → 兜底为 .{host}（domain cookie）
            // 宁可多发到子域名，不能因为 host-only 导致子域名拿不到关键 cookie
            domain = '.$host';
            debugPrint('[BoundarySync] ${wc.name}: domain=null, 兜底为 .$host');
          }
        }

        io.Cookie cookie;
        try {
          cookie = io.Cookie(wc.name, value);
        } catch (_) {
          // value 含 RFC 不允许的字符（如 { } " 等），编码后存储
          cookie = io.Cookie(wc.name, CookieValueCodec.encode(value));
        }
        cookie
          ..path = wc.path ?? existingCanonical?.path ?? '/'
          ..secure =
              wc.isSecure ??
              existingCanonical?.secure ??
              (isSessionCookie ? uri.scheme == 'https' : false)
          ..httpOnly =
              wc.isHttpOnly ??
              existingCanonical?.httpOnly ??
              (isSessionCookie && acceptLowConfidenceSession);
        if (domain != null && domain.trim().isNotEmpty) {
          cookie.domain = domain;
        }

        final parsedExpires = CookieJarService.parseWebViewCookieExpires(
          wc.expiresDate,
        );
        if (parsedExpires != null) {
          cookie.expires = parsedExpires;
        } else if (isSessionCookie &&
            lowConfidenceSnapshot &&
            existingCanonical != null &&
            !existingCanonical.isExpired &&
            existingCanonical.effectiveExpiresAt != null) {
          cookie.expires = existingCanonical.effectiveExpiresAt;
        } else if ((trusted || trustAuthCookies) && wc.name == '_t') {
          // jar 里原来没有（或已过期）的 `_t`，WebView 又没给过期时间：
          // 可信写回时按 60 天兜底，否则写出的是不落盘的会话 cookie，
          // 刚救回来的会话下次冷启动又丢
          cookie.expires = await _jar.resolveSessionTokenExpiryFor(null);
        }

        if (isSessionCookie &&
            await _isSameSessionCookieAlreadyInJar(
              name: wc.name,
              value: value,
              domain: domain,
              path: cookie.path ?? '/',
              requestHost: host,
              requirePersistentToken: wc.name == '_t' && cookie.expires != null,
            )) {
          if (CookieJarService.authCookieNames.contains(wc.name)) {
            verifiedAuthNames.add(wc.name);
          }
          continue;
        }

        toSave.add(cookie);
        if (CookieJarService.authCookieNames.contains(wc.name)) {
          pendingAuthNames.add(wc.name);
        }
      }

      if (toSave.isEmpty) {
        if (isStaleOrCancelled()) return;
        final hasVerifiedAuth = verifiedAuthNames.contains('_t');
        if ((trustAuthCookies || trusted) && hasVerifiedAuth) {
          WebViewCookiePriming.instance.clearAuthForwardSyncBlock(
            requestGeneration ?? AuthSession().generation,
          );
        }
        if (requireAuthCookies && !hasVerifiedAuth) {
          throw StateError('未从 WebView 读取到有效认证 Cookie (_t)');
        }
        debugPrint(
          hasVerifiedAuth
              ? '[BoundarySync] WebView 认证 Cookie 已与 Jar 一致: url=$url'
              : '[BoundarySync] 未从 WebView 读取到有效 cookie: url=$url',
        );
        return;
      }

      if (isStaleOrCancelled()) {
        debugPrint(
          '[BoundarySync] 跳过过期或已取消的写入: '
          'gen=$requestGeneration current=${AuthSession().generation}',
        );
        return;
      }

      if (!_jar.isInitialized) await _jar.initialize();
      final jar = _jar.cookieJar;
      if (jar is EnhancedPersistCookieJar && (trusted || trustAuthCookies)) {
        final remaining = [...toSave];
        if (trusted && acceptValues?['cf_clearance'] != null) {
          final verified = toSave
              .where((cookie) => cookie.name == 'cf_clearance')
              .map((cookie) => SetCookieParser.fromIoCookie(cookie, uri: uri))
              .toList();
          if (verified.isNotEmpty) {
            if (isStaleOrCancelled()) return;
            // 旧分区副本的 expires 可能更晚。确认值落库时原子替换所有
            // 同名变体，避免请求选优再次选中旧值；不向 WebView 回灌。
            await jar.replaceByNameForSite(uri, 'cf_clearance', verified);
            remaining.removeWhere((cookie) => cookie.name == 'cf_clearance');
          }
        }
        if (isStaleOrCancelled()) return;
        if (trusted) {
          if (remaining.isNotEmpty) {
            await jar.saveFromResponseTrusted(uri, remaining, trusted: true);
          }
        } else {
          final authCookies = <io.Cookie>[];
          final otherCookies = <io.Cookie>[];
          for (final cookie in remaining) {
            if (CookieJarService.authCookieNames.contains(cookie.name)) {
              authCookies.add(cookie);
            } else {
              otherCookies.add(cookie);
            }
          }
          if (otherCookies.isNotEmpty) {
            await jar.saveFromResponse(uri, otherCookies);
          }
          if (authCookies.isNotEmpty) {
            if (isStaleOrCancelled()) return;
            await jar.saveFromResponseTrusted(uri, authCookies, trusted: true);
          }
        }
      } else {
        await jar.saveFromResponse(uri, toSave);
      }
      final authNames = toSave
          .map((cookie) => cookie.name)
          .where(CookieJarService.hostOnlyCookieNames.contains)
          .toSet();
      if (authNames.isNotEmpty) {
        await _jar.enforceAuthCookiePolicy(
          reason: 'boundary_sync',
          names: authNames,
        );
      }
      if (isStaleOrCancelled()) return;
      verifiedAuthNames.addAll(pendingAuthNames);
      final hasVerifiedAuth = verifiedAuthNames.contains('_t');
      if ((trustAuthCookies || trusted) && hasVerifiedAuth) {
        WebViewCookiePriming.instance.clearAuthForwardSyncBlock(
          requestGeneration ?? AuthSession().generation,
        );
      }
      final syncedDetails = await _jar.getCookieDiagnosticsForRequest(
        uri,
        names: toSave.map((cookie) => cookie.name),
      );

      CookieLogger.sync(
        direction: 'WebView → CookieJar',
        count: toSave.length,
        names: toSave.map((c) => c.name).toList(),
        source: 'boundary_sync',
        url: url,
        cookieDetails: syncedDetails,
        extraFields: {
          if (forcedHostOnlySessionCookies.isNotEmpty)
            'forcedHostOnlySessionCookies': forcedHostOnlySessionCookies,
        },
      );
      if (requireAuthCookies && !hasVerifiedAuth) {
        throw StateError('未从 WebView 读取到有效认证 Cookie (_t)');
      }
    } catch (e) {
      CookieLogger.error(operation: 'boundary_sync', error: e.toString());
      if (throwOnError) rethrow;
    }
  }

  Future<T?> _awaitReadWithCancelAndTimeout<T>(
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

  Future<bool> _shouldSyncCookie(
    String name,
    String value, {
    required String url,
    required bool trusted,
    Map<String, String>? acceptValues,
  }) async {
    if (name != CfClearanceAuthority.cookieName) return true;

    final confirmedValue = acceptValues?[name];
    final decision = await CfClearanceAuthority.instance.evaluateReplacement(
      value,
      verified:
          trusted &&
          confirmedValue != null &&
          CookieValueCodec.decode(confirmedValue) ==
              CookieValueCodec.decode(value),
    );
    if (decision == CfClearanceReplaceDecision.skipHealthyIncumbent) {
      LogWriter.instance.write({
        'timestamp': DateTime.now().toIso8601String(),
        'level': 'info',
        'type': 'cookie_trace',
        'event': 'cf_clearance_rotation_skipped',
        'message':
            '[BoundarySync] cf_clearance 在位值健康，'
            '跳过异值替换（valueLength=${value.length}）',
        'name': name,
        'valueLength': value.length,
        'candidateValueHash': CookieLogger.valueHash(value),
        'url': url,
      });
    }
    return decision == CfClearanceReplaceDecision.allow;
  }

  bool _isLowConfidenceWebViewCookie(Cookie cookie) {
    final hasDomain = cookie.domain != null && cookie.domain!.trim().isNotEmpty;
    final hasPath = cookie.path != null && cookie.path!.trim().isNotEmpty;
    final hasSecureFlag = cookie.isSecure != null;
    final hasHttpOnlyFlag = cookie.isHttpOnly != null;
    final hasExpiry = cookie.expiresDate != null;
    final hasSameSite = cookie.sameSite != null;
    return !(hasDomain ||
        hasPath ||
        hasSecureFlag ||
        hasHttpOnlyFlag ||
        hasExpiry ||
        hasSameSite);
  }

  Cookie? _selectBestSessionCookie(List<Cookie> cookies, String requestHost) {
    final now = DateTime.now();
    final candidates =
        cookies.where((cookie) {
          final expiry = CookieJarService.parseWebViewCookieExpires(
            cookie.expiresDate,
          );
          return expiry == null || expiry.isAfter(now);
        }).toList()..sort((a, b) {
          final scoreDiff =
              _scoreSessionCookie(b, requestHost) -
              _scoreSessionCookie(a, requestHost);
          if (scoreDiff != 0) return scoreDiff;

          final pathDiff = (b.path?.length ?? 1).compareTo(a.path?.length ?? 1);
          if (pathDiff != 0) return pathDiff;

          return (b.value?.length ?? 0).compareTo(a.value?.length ?? 0);
        });
    return candidates.isEmpty ? null : candidates.first;
  }

  Cookie? _selectBestWebViewCookie(List<Cookie> cookies, String requestHost) {
    if (cookies.isEmpty) return null;
    final candidates = [...cookies]
      ..sort((a, b) {
        final scoreDiff =
            _scoreWebViewCookie(b, requestHost) -
            _scoreWebViewCookie(a, requestHost);
        if (scoreDiff != 0) return scoreDiff;

        // 同分时按过期时间最新者胜出:CHIPS 双变体场景下(分区副本删不掉,
        // 与新签发的普通副本长期共存),后签发的 clearance 过期时间更晚,
        // 也是 CF 当前认可的那枚。
        final aExpires = CookieJarService.parseWebViewCookieExpires(
          a.expiresDate,
        );
        final bExpires = CookieJarService.parseWebViewCookieExpires(
          b.expiresDate,
        );
        if (aExpires != null && bExpires != null && aExpires != bExpires) {
          return bExpires.compareTo(aExpires);
        }

        final pathDiff = (b.path?.length ?? 1).compareTo(a.path?.length ?? 1);
        if (pathDiff != 0) return pathDiff;

        return (b.value?.length ?? 0).compareTo(a.value?.length ?? 0);
      });
    return candidates.first;
  }

  int _scoreSessionCookie(Cookie cookie, String requestHost) {
    var score = 0;
    final value = cookie.value?.toString() ?? '';
    if (value.isNotEmpty) score += 100000;

    final normalizedDomain = CookieJarService.normalizeWebViewCookieDomain(
      cookie.domain,
    );
    if (normalizedDomain == null || normalizedDomain.isEmpty) {
      score += 40000;
    } else if (normalizedDomain == requestHost) {
      score += 30000 + normalizedDomain.length;
    } else if (requestHost.endsWith('.$normalizedDomain')) {
      score += 20000 + normalizedDomain.length;
    } else {
      score += normalizedDomain.length;
    }

    if (cookie.isHttpOnly == true) score += 500;
    if (cookie.isSecure == true) score += 250;
    score += cookie.path?.length ?? 1;
    score += value.length;
    return score;
  }

  int _scoreWebViewCookie(Cookie cookie, String requestHost) {
    var score = 0;
    final value = cookie.value?.toString() ?? '';
    if (value.isNotEmpty) score += 100000;

    final expires = CookieJarService.parseWebViewCookieExpires(
      cookie.expiresDate,
    );
    if (expires == null || expires.isAfter(DateTime.now())) {
      score += 50000;
    }

    final normalizedDomain = CookieJarService.normalizeWebViewCookieDomain(
      cookie.domain,
    );
    if (normalizedDomain == requestHost) {
      score += 30000 + normalizedDomain!.length;
    } else if (normalizedDomain != null &&
        requestHost.endsWith('.$normalizedDomain')) {
      score += 20000 + normalizedDomain.length;
    } else {
      score += normalizedDomain?.length ?? 0;
    }

    if (cookie.isHttpOnly == true) score += 500;
    if (cookie.isSecure == true) score += 250;
    score += cookie.path?.length ?? 1;
    // 注意:这里不计 value.length。CHIPS 双变体(同域同路径同属性)必须
    // 在评分上打平,落到 sort 的 expiresDate 决胜取最新签发的那枚;
    // 若按值长度加分,会恒定选中某一枚而无视新旧。
    return score;
  }

  Future<bool> _isSameSessionCookieAlreadyInJar({
    required String name,
    required String value,
    required String? domain,
    required String path,
    required String requestHost,
    required bool requirePersistentToken,
  }) async {
    final existing = await _jar.getCanonicalCookie(name);
    if (existing == null || existing.value != value) return false;
    // 同值也可能需要把内存中的会话 Cookie 补写到磁盘。
    if (requirePersistentToken && existing.effectiveExpiresAt == null) {
      return false;
    }
    if (existing.path != path) return false;

    final nextHostOnly = domain == null || domain.trim().isEmpty;
    if (existing.hostOnly != nextHostOnly) return false;

    final nextDomain = nextHostOnly
        ? requestHost.toLowerCase()
        : CookieJarService.normalizeWebViewCookieDomain(domain);
    return existing.normalizedDomain == nextDomain;
  }

  Future<void> _logDuplicateWebViewCookies({
    required String url,
    required String host,
    required String name,
    required List<Cookie> cookies,
    required Cookie selected,
    required bool isSessionCookie,
  }) async {
    final distinctValues = cookies
        .map((cookie) => cookie.value?.toString() ?? '')
        .where((value) => value.isNotEmpty)
        .toSet();

    // 诊断增强:flutter_inappwebview 的 Cookie 对象拿不到 Partitioned 属性,
    // 经 RawCookieWriter(GET_COOKIE_INFO / WKHTTPCookieStore) 按值匹配回查,
    // 用于实锤 CHIPS 分区副本与普通副本共存的根因。best-effort,失败不阻塞。
    Map<String, bool?> partitionedByValue = const {};
    try {
      final infos = await RawCookieWriter.instance.getAllCookieInfos(url);
      partitionedByValue = {
        for (final info in infos.where((i) => i.name == name))
          info.value: info.isPartitioned,
      };
    } catch (_) {}
    bool? partitionedOf(Cookie cookie) =>
        partitionedByValue[cookie.value?.toString() ?? ''];

    // 降噪:CF 双发的 cf_clearance 双变体是已知良性形态(源头在站点 CF
    // 配置,客户端只能选优),同一对变体只在首见时记 info,轮询重复降 debug;
    // 任何偏离该形态的双变体保持 warning 不去重。
    final benign = _isBenignClearanceDuplicate(
      name: name,
      cookies: cookies,
      selected: selected,
      isSessionCookie: isSessionCookie,
      partitionedOf: partitionedOf,
    );
    final String level;
    if (benign) {
      final firstSeen = _rememberBenignDuplicate(
        _benignDuplicateSignature(host, name, cookies),
      );
      level = firstSeen ? 'info' : 'debug';
    } else {
      level = isSessionCookie || distinctValues.length > 1
          ? 'warning'
          : 'debug';
    }

    LogWriter.instance.write({
      'timestamp': DateTime.now().toIso8601String(),
      'level': level,
      'type': 'cookie_conflict',
      'event': isSessionCookie
          ? 'duplicate_session_cookie_from_webview'
          : 'duplicate_cookie_from_webview',
      'message': benign
          ? 'WebView 中检测到 CF 双发 cf_clearance 双变体（已知良性形态），已选最新签发'
          : isSessionCookie
          ? 'WebView 中检测到重复会话 Cookie，已在边界同步时选优'
          : 'WebView 中检测到重复 Cookie，已在边界同步时选优',
      if (benign) 'benignDuplicate': true,
      'url': url,
      'host': host,
      'name': name,
      'duplicateCount': cookies.length,
      'selected': {
        'domain': selected.domain,
        'path': selected.path,
        'hostOnly': selected.domain == null || selected.domain!.trim().isEmpty,
        'valueLength': selected.value?.length ?? 0,
        'httpOnly': selected.isHttpOnly,
        'secure': selected.isSecure,
        'expiresDate': selected.expiresDate,
        'partitioned': partitionedOf(selected),
      },
      'cookies': cookies
          .map(
            (cookie) => {
              'domain': cookie.domain,
              'path': cookie.path,
              'hostOnly':
                  cookie.domain == null || cookie.domain!.trim().isEmpty,
              'valueLength': cookie.value?.length ?? 0,
              'httpOnly': cookie.isHttpOnly,
              'secure': cookie.isSecure,
              'expiresDate': cookie.expiresDate,
              'partitioned': partitionedOf(cookie),
            },
          )
          .toList(growable: false),
    });
  }

  /// 判定是否为「CF 双发 cf_clearance」的已知良性双变体形态。
  ///
  /// 该形态的定案(见 4a5dc08):同 zone 的 Challenge Page(非分区)与
  /// Turnstile pre-clearance(CHIPS 分区)各签一份,同名同域同路径共存,
  /// 源头在站点 CF 配置,客户端无法消除。判定必须逐条核验而非只看名字,
  /// 任何一条不满足都按原 warning 处理:
  /// 1. name == cf_clearance 且恰好 2 枚(3 枚以上不是双发形态);
  /// 2. 两枚值均非空且互不相同(同值残留走原 debug 分支);
  /// 3. 两枚属性同构(domain/path/secure/httpOnly 一致)——CF 双发除
  ///    分区键外属性完全相同,属性有差说明混入了别的来源;
  /// 4. 两枚都未过期、都带 expiresDate 且不相等(前后两次签发),
  ///    且选优命中 expiresDate 更晚那枚——这是"选对了"的核验点,
  ///    选错旧份正是当年盾频发的根因(e646a23),选错必须保持 warning;
  /// 5. 分区属性可读时,不允许出现两枚同为分区/同为非分区——同一存储键
  ///    本应互相覆盖,出现即偏离双发形态。
  bool _isBenignClearanceDuplicate({
    required String name,
    required List<Cookie> cookies,
    required Cookie selected,
    required bool isSessionCookie,
    required bool? Function(Cookie) partitionedOf,
  }) {
    // 1. 名字与数量
    if (isSessionCookie || name != 'cf_clearance') return false;
    if (cookies.length != 2) return false;

    // 2. 值非空且互异
    final values = cookies
        .map((cookie) => cookie.value?.toString() ?? '')
        .toList(growable: false);
    if (values.any((value) => value.isEmpty)) return false;
    if (values[0] == values[1]) return false;

    // 3. 属性同构
    final a = cookies[0];
    final b = cookies[1];
    if (CookieJarService.normalizeWebViewCookieDomain(a.domain) !=
        CookieJarService.normalizeWebViewCookieDomain(b.domain)) {
      return false;
    }
    if ((a.path ?? '/') != (b.path ?? '/')) return false;
    if (a.isSecure != b.isSecure) return false;
    if (a.isHttpOnly != b.isHttpOnly) return false;

    // 4. 都未过期 + 前后两次签发 + 选优命中最新
    final now = DateTime.now();
    final expiresList = <DateTime>[];
    for (final cookie in cookies) {
      final expires = CookieJarService.parseWebViewCookieExpires(
        cookie.expiresDate,
      );
      if (expires == null || !expires.isAfter(now)) return false;
      expiresList.add(expires);
    }
    if (expiresList[0] == expiresList[1]) return false;
    final selectedExpires = CookieJarService.parseWebViewCookieExpires(
      selected.expiresDate,
    );
    final newest = expiresList[0].isAfter(expiresList[1])
        ? expiresList[0]
        : expiresList[1];
    if (selectedExpires != newest) return false;

    // 5. 分区属性可读时核验"一分区一非分区"(null=平台读不出,不否决)
    final partitionFlags = cookies.map(partitionedOf).toList(growable: false);
    final partitionedCount = partitionFlags.where((f) => f == true).length;
    final nonPartitionedCount = partitionFlags.where((f) => f == false).length;
    if (partitionedCount > 1 || nonPartitionedCount > 1) return false;

    return true;
  }

  String _benignDuplicateSignature(
    String host,
    String name,
    List<Cookie> cookies,
  ) {
    final valueHashes =
        cookies
            .map((cookie) => (cookie.value?.toString() ?? '').hashCode)
            .toList()
          ..sort();
    return '$host|$name|${valueHashes.join(',')}';
  }

  /// 记录良性双变体签名。返回 true 表示首见（应记 info），false 表示
  /// 同一对变体的重复观测（降 debug）。
  bool _rememberBenignDuplicate(String signature) {
    if (_loggedBenignDuplicateSignatures.contains(signature)) return false;
    if (_loggedBenignDuplicateSignatures.length >=
        _maxBenignDuplicateSignatures) {
      _loggedBenignDuplicateSignatures.remove(
        _loggedBenignDuplicateSignatures.first,
      );
    }
    _loggedBenignDuplicateSignatures.add(signature);
    return true;
  }
}
