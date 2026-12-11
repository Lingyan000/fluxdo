import 'dart:async';

import 'package:enhanced_cookie_jar/enhanced_cookie_jar.dart';
import 'package:flutter/foundation.dart';

import '../../auth_session.dart';
import 'cookie_jar_service.dart';
import 'cookie_logger.dart';
import 'cookie_store_observer.dart';
import 'raw_cookie_writer.dart';
import 'session_cookie_sentinel.dart';

/// WebView 请求前预热结果：区分缓存短路命中与真实核对，并携带读取当时绑定版本的 Cookie 快照供复用。
typedef CookiePrimingResult = ({
  bool shortCircuited,
  CookieStoreSnapshot? snapshot,
});

/// WebView 使用前，对齐当前会话的客户端 Cookie 与浏览器存储。
/// 同站点共享在途任务，已一致的 Cookie 直接保留。
class WebViewCookiePriming {
  WebViewCookiePriming._();
  static final instance = WebViewCookiePriming._();

  static const int _maxPrimedOrigins = 32;

  RawCookieWriter _writer = RawCookieWriter.instance;
  CookieJarService _jar = CookieJarService();
  SessionCookieSentinel _sentinel = SessionCookieSentinel.instance;

  final Map<String, _PrimingTask> _tasks = {};
  final List<VoidCallback> _sentinelWindowReleases = [];

  /// 已完成预热的站点记录（有界），用于请求路径快速短路。
  final Map<
    String,
    ({
      int generation,
      int version,
      bool allPathsCovered,
      Set<String> primedPaths,
    })
  >
  _primedOrigins = {};

  bool _isPrimed = false;
  int? _readyGeneration;
  int? _readyVersion;

  /// 每次 `invalidate()` 递增，防止在途旧预热完成时撤销已发生的失效信号。
  int _primingVersion = 0;

  int _authBackSyncHolders = 0;
  Completer<void>? _authBackSyncIdle;

  bool get isPrimed =>
      _isPrimed &&
      _readyGeneration == AuthSession().generation &&
      _readyVersion == _primingVersion;

  /// 指定 URL 在当前会话代次与预热代次下是否已就绪且可直接短路。
  bool isPrimedFor(String url) {
    if (!isPrimed ||
        _sentinel.isAuthBackSyncSuspended ||
        isAuthForwardSyncBlocked ||
        _authBackSyncHolders > 0) {
      return false;
    }
    final uri = Uri.parse(url);
    final entry = _primedOrigins[uri.origin];
    if (entry == null ||
        entry.generation != AuthSession().generation ||
        entry.version != _primingVersion) {
      return false;
    }
    if (entry.allPathsCovered) return true;
    final reqPath = uri.path.isEmpty ? '/' : uri.path;
    return entry.primedPaths.contains(reqPath);
  }

  bool get isAuthForwardSyncBlocked => _sentinel.isAuthForwardSyncBlocked;

  bool get _authSyncPaused =>
      _sentinel.isAuthBackSyncSuspended || isAuthForwardSyncBlocked;

  /// 当浏览器已收到可能轮换登录态的响应，但反向同步未能把浏览器最新认证 Cookie
  /// 落回 Jar 时，在当前会话暂停 Jar → WebView 的正向认证 Cookie 回灌与覆盖，
  /// 直到后续权威反向同步重新确认浏览器值或会话切换。
  void blockAuthForwardSyncUntilBackSynced(int generation) {
    _sentinel.blockAuthForwardSyncUntilBackSynced(generation);
  }

  /// 浏览器权威认证 Cookie 已成功核实/回写到 Jar 后，解除当前会话的正向同步阻断。
  void clearAuthForwardSyncBlock(int generation) {
    _sentinel.clearAuthForwardSyncBlock(generation);
  }

  /// 当浏览器正在执行可能轮换登录 Cookie 的首页请求及其反向同步时，
  /// 暂停并发请求的正向认证 Cookie priming 以及 Sentinel 的后台 Jar → WebView
  /// 认证 Cookie 同步，避免用 jar 旧值覆盖刚轮换的新值。
  void Function() enterAuthBackSyncWindow() {
    _authBackSyncHolders++;
    _authBackSyncIdle ??= Completer<void>();
    final releaseSentinelWindow = _sentinel.enterAuthBackSyncWindow();
    _sentinelWindowReleases.add(releaseSentinelWindow);
    var released = false;
    return () {
      if (released) return;
      released = true;
      _sentinelWindowReleases.remove(releaseSentinelWindow);
      releaseSentinelWindow();
      _authBackSyncHolders--;
      if (_authBackSyncHolders == 0) {
        final idle = _authBackSyncIdle;
        _authBackSyncIdle = null;
        if (idle != null && !idle.isCompleted) {
          idle.complete();
        }
      }
    };
  }

  /// 完成当前 URL 预热后原子进入认证 Cookie 回写屏障，并排空所有共享该站点
  /// Cookie 作用域（含同主机不同端口及父子域）的在途认证 priming 与 Sentinel
  /// 后台认证 Cookie 同步，确保首页 fetch → 回写期间没有任何正向认证写入重叠。
  ///
  /// 顺序保证：先排空此前被放弃但尚未落地的认证写/删回调，再执行预热核对最终凭据；
  /// 若进入窗口排空期间仍有迟到写/删落地，则退出窗口重新预热核对后再进入，
  /// 确保首页派发时浏览器持有与最新 Jar 一致的认证 Cookie。
  Future<void Function()> primeAndEnterAuthBackSyncWindow(
    String url, {
    Future<void>? cancelFuture,
  }) async {
    final uri = Uri.parse(url);
    final host = uri.host.toLowerCase();
    final generation = AuthSession().generation;
    while (true) {
      // 1. 先排空尚未落地的旧认证写/删回调，再执行预热，避免旧回调在预热后覆盖或清空凭据。
      var drainedStale = false;
      while (true) {
        final staleMutations = _sentinel.inFlightAuthWriteFutures;
        if (staleMutations.isEmpty) break;
        drainedStale = true;
        for (final pending in staleMutations) {
          await _awaitOrCancel(pending, cancelFuture);
        }
        if (!AuthSession().isValid(generation)) {
          throw StateError('预热所属会话已结束');
        }
      }
      // 1.5. 重放并核实该站点作用域内此前失败或被窗口拦截的认证 Cookie 同步/显式删除目标。
      //      使用独立后台同步任务，避免本次首页取消连带取消原已排队的删除；
      //      按具体 (url, name) 逐项核实收敛，不被其他认证 Cookie 排队掩盖失败，
      //      且失败目标留在未决集合中，后续重试仍会继续兜底。
      final replayPolicy = _sentinel.authSyncPolicyRevision;
      if (!_authSyncPaused && !_sentinel.isInAuthBackSyncWindow) {
        final unresolved = _sentinel.unresolvedAuthSyncTargetsForHost(host);
        if (unresolved.isNotEmpty) {
          for (final target in unresolved) {
            // 同名任务可能刚用旧快照结束，队列会合并这次新核对。
            _sentinel.scheduleSyncFromJar(target.$1, [target.$2]);
          }
          for (final target in unresolved) {
            while (replayPolicy == _sentinel.authSyncPolicyRevision) {
              final pending = _sentinel.pendingSyncFutureFor(
                target.$1,
                target.$2,
              );
              if (pending == null) break;
              await _awaitOrCancel(pending, cancelFuture);
              if (!AuthSession().isValid(generation)) {
                throw StateError('预热所属会话已结束');
              }
            }
            // 阻断期间跳过的重放仍是未决意图。即使阻断已经解除，也需按新策略重试。
            if (_authSyncPaused ||
                replayPolicy != _sentinel.authSyncPolicyRevision) {
              break;
            }
            if (_sentinel.hasUnresolvedAuthSyncTarget(target.$1, target.$2)) {
              throw WebViewPrimingException(
                'prime failed for ${target.$1}',
                StateError('Cookie 同步未完成: ${target.$2}'),
              );
            }
          }
        }
      }
      // 2. 在旧回调与未决目标全部收敛后执行预热并核对最终凭据；若刚排空过迟到回调且同源已有
      //    早于该回调启动的共享预热任务，先等旧任务收敛后再补一次新鲜核对。
      final hadPreExistingTask = drainedStale && _tasks.containsKey(uri.origin);
      final primePolicy = _sentinel.authSyncPolicyRevision;
      await prime(url, skipIfPrimed: false, cancelFuture: cancelFuture);
      if (!AuthSession().isValid(generation)) {
        throw StateError('预热所属会话已结束');
      }
      if (hadPreExistingTask ||
          (!_authSyncPaused &&
              primePolicy != _sentinel.authSyncPolicyRevision)) {
        continue;
      }
      // 3. 进入回写屏障并排空并发窗口内可能新出现的在途认证任务。
      final release = enterAuthBackSyncWindow();
      var needReprime = false;
      final skippedAuthTargets = <(String, String)>{};
      void rescheduleSkippedAuthTargets() {
        if (!AuthSession().isValid(generation) || _authSyncPaused) {
          return;
        }
        final targets = <(String, String)>{
          ...skippedAuthTargets,
          ..._sentinel.unresolvedAuthSyncTargetsForHost(host),
        };
        // 以独立后台任务重新入队被窗口拦截的认证同步/显式删除目标，
        // 避免单次首页请求取消时连带取消原已排队的删除或更新。
        for (final target in targets) {
          _sentinel.scheduleSyncFromJar(target.$1, [target.$2]);
        }
      }

      try {
        while (true) {
          final conflicting = _tasks.values
              .where(
                (task) =>
                    !task.excludeAuth && _sharesCookieScope(task.host, host),
              )
              .toList(growable: false);
          final pendingSentinel = _sentinel.pendingAuthSyncFutures;
          if (conflicting.isEmpty && pendingSentinel.isEmpty) break;
          // 只要进入窗口时存在未完成的同作用域认证预热或 Sentinel 同步/写删回调，
          // 排队中的同步（含显式删除）会因窗口阻断而被跳过并记入未决集合、已发出的
          // 写删也可能在落地后改变存储，排空后必须退出窗口并回到步骤 1.5 重新核对。
          needReprime = true;
          for (final target in _sentinel.pendingAuthSyncTargets) {
            final targetHost = Uri.parse(target.$1).host.toLowerCase();
            if (_sharesCookieScope(targetHost, host)) {
              skippedAuthTargets.add(target);
            }
          }
          for (final task in conflicting) {
            try {
              // 被排空的预热可以由它自己的请求取消，首页只响应自己的取消信号。
              final finished = task.future
                  .onError<WebViewPrimingCancelledException>(
                    (_, _) => (snapshot: null, stale: true),
                  );
              await _awaitOrCancel(finished, cancelFuture);
            } on WebViewPrimingCancelledException {
              rethrow;
            } catch (_) {
              if (task.generation == AuthSession().generation) rethrow;
            }
          }
          for (final pending in pendingSentinel) {
            try {
              await _awaitOrCancel(pending, cancelFuture);
            } on WebViewPrimingCancelledException {
              rethrow;
            } catch (_) {}
          }
          if (!AuthSession().isValid(generation)) {
            throw StateError('预热所属会话已结束');
          }
        }
        final hasActionableUnresolved =
            !_authSyncPaused &&
            _sentinel.unresolvedAuthSyncTargetsForHost(host).isNotEmpty;
        if (!needReprime && !hasActionableUnresolved) {
          return release;
        }
      } catch (_) {
        release();
        rescheduleSkippedAuthTargets();
        rethrow;
      }
      // 退出窗口后回到循环顶部：步骤 1.5 会重放并逐目标核实所有未决同步/删除目标，
      // 步骤 2 会重新核对所有 Jar Cookie。
      release();
    }
  }

  static bool _sharesCookieScope(String hostA, String hostB) {
    if (hostA.isEmpty || hostB.isEmpty) return false;
    return hostA == hostB ||
        hostA.endsWith('.$hostB') ||
        hostB.endsWith('.$hostA');
  }

  @visibleForTesting
  void replaceDependenciesForTest({
    RawCookieWriter? writer,
    CookieJarService? jar,
    SessionCookieSentinel? sentinel,
  }) {
    if (writer != null) _writer = writer;
    if (jar != null) _jar = jar;
    if (sentinel != null) _sentinel = sentinel;
  }

  /// 对齐指定 URL 所属站点的 Cookie。
  ///
  /// 默认 [skipIfPrimed] 为 false，保留页面级显式入口每次核对并修复丢 Cookie 的语义；
  /// 高频请求路径应使用 [ensurePrimed] 或 [primeForRequest] 命中 `isPrimed` 短路。
  Future<void> prime(
    String url, {
    bool excludeAuthCookies = false,
    bool skipIfPrimed = false,
    Future<void>? cancelFuture,
  }) async {
    await primeForRequest(
      url,
      excludeAuthCookies: excludeAuthCookies,
      skipIfPrimed: skipIfPrimed,
      cancelFuture: cancelFuture,
    );
  }

  /// 若当前会话与站点已就绪则直接短路，否则执行完整预热。
  Future<void> ensurePrimed(
    String url, {
    bool excludeAuthCookies = false,
    Future<void>? cancelFuture,
  }) => prime(
    url,
    excludeAuthCookies: excludeAuthCookies,
    skipIfPrimed: true,
    cancelFuture: cancelFuture,
  );

  /// 供 `WebViewHttpAdapter` 等高频请求路径使用：
  /// - 命中有效 `isPrimed` 状态时零原生枚举短路返回；
  /// - 未命中或失效时执行预热并返回绑定版本的 Cookie 快照，供同次请求后续 `sweepAll` 复用；
  /// - 预热期间若发生 `invalidate()`（`_primingVersion` 变化），绝不发布过期就绪态并自动重新核对。
  Future<CookiePrimingResult> primeForRequest(
    String url, {
    bool excludeAuthCookies = false,
    bool skipIfPrimed = true,
    Future<void>? cancelFuture,
  }) async {
    final uri = Uri.parse(url);
    final normalizedUrl = uri.replace(query: '', fragment: '').toString();
    final origin = uri.origin;
    final host = uri.host.toLowerCase();
    final generation = AuthSession().generation;
    var staleRetries = 0;

    while (true) {
      final skipAuth = excludeAuthCookies || _authSyncPaused;

      if (skipIfPrimed && !skipAuth && isPrimedFor(normalizedUrl)) {
        return (shortCircuited: true, snapshot: null);
      }
      if (_tasks.containsKey(origin)) {
        final task = _tasks[origin]!;
        task.waiters++;
        ({CookieStoreSnapshot? snapshot, bool stale})? waited;
        try {
          waited = await _awaitOrCancel(task.future, cancelFuture);
        } on WebViewPrimingCancelledException {
          if (task.waiters <= 1) {
            _abandonTask(origin, task);
          }
          rethrow;
        } catch (_) {
          if (task.generation == AuthSession().generation) rethrow;
        } finally {
          task.waiters--;
        }
        final canReuse =
            excludeAuthCookies ||
            _authSyncPaused ||
            (!task.excludeAuth &&
                task.policyRevision == _sentinel.authSyncPolicyRevision);
        if (waited != null &&
            !waited.stale &&
            task.generation == AuthSession().generation &&
            task.version == _primingVersion &&
            canReuse &&
            (task.url == normalizedUrl ||
                (skipIfPrimed && !skipAuth && isPrimedFor(normalizedUrl)))) {
          return (shortCircuited: false, snapshot: waited.snapshot);
        }
        continue;
      }

      if (!skipAuth && _authBackSyncHolders > 0) {
        final idle = _authBackSyncIdle;
        if (idle != null) {
          await _awaitOrCancel(idle.future, cancelFuture);
          if (!AuthSession().isValid(generation)) {
            throw StateError('预热所属会话已结束');
          }
          continue;
        }
      }

      if (skipIfPrimed && !skipAuth && isPrimedFor(normalizedUrl)) {
        return (shortCircuited: true, snapshot: null);
      }

      final activeGeneration = AuthSession().generation;
      final entryVersion = _primingVersion;
      final task = _PrimingTask(
        url: normalizedUrl,
        host: host,
        generation: activeGeneration,
        version: entryVersion,
        excludeAuth: skipAuth,
        policyRevision: _sentinel.authSyncPolicyRevision,
      );
      task.future =
          _primeInternal(
            normalizedUrl,
            activeGeneration,
            entryVersion,
            excludeAuthCookies: skipAuth,
            taskCancelFuture: task.cancelCompleter.future,
          ).whenComplete(() {
            if (identical(_tasks[origin], task)) _tasks.remove(origin);
          });
      // 提前挂无害观察者，避免调用方因取消提前退出后后台任务的失败成为未捕获异常。
      unawaited(task.future.then<void>((_) {}, onError: (Object _) {}));
      _tasks[origin] = task;
      task.waiters++;
      final ({CookieStoreSnapshot? snapshot, bool stale}) outcome;
      try {
        outcome = await _awaitOrCancel(task.future, cancelFuture);
      } on WebViewPrimingCancelledException {
        if (task.waiters <= 1) {
          _abandonTask(origin, task);
        }
        rethrow;
      } finally {
        task.waiters--;
      }
      if (!outcome.stale) {
        return (shortCircuited: false, snapshot: outcome.snapshot);
      }
      // 在途预热期间发生 invalidate()，若当前会话仍有效则用最新代次重新核对。
      if (!AuthSession().isValid(activeGeneration)) {
        throw WebViewPrimingException(
          'prime failed for $normalizedUrl',
          StateError('预热所属会话已结束'),
        );
      }
      staleRetries++;
      if (staleRetries >= 3) {
        throw WebViewPrimingException(
          'prime failed for $normalizedUrl',
          StateError('Cookie 预热因连续失效超过重试上限'),
        );
      }
    }
  }

  /// 当挂起的预热任务不再有任何活跃等待者时，立即将其移出同源复用表并触发
  /// 任务级取消信号，释放底层 Cookie 锁，避免后续同源请求继续卡在挂起回调上。
  void _abandonTask(String origin, _PrimingTask task) {
    if (identical(_tasks[origin], task)) {
      _tasks.remove(origin);
    }
    if (!task.cancelCompleter.isCompleted) {
      task.cancelCompleter.complete();
    }
  }

  Future<T> _awaitOrCancel<T>(
    Future<T> pending,
    Future<void>? cancelFuture, {
    Duration? timeout,
  }) {
    if (cancelFuture == null && timeout == null) return pending;
    Completer<T>? active = Completer<T>();
    final future = active.future;
    Timer? timer;
    void finishValue(T value) {
      timer?.cancel();
      timer = null;
      final completer = active;
      active = null;
      if (completer != null && !completer.isCompleted) {
        completer.complete(value);
      }
    }

    void finishError(Object error, StackTrace stackTrace) {
      timer?.cancel();
      timer = null;
      final completer = active;
      active = null;
      if (completer != null && !completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    }

    void finishCancelled() {
      timer?.cancel();
      timer = null;
      final completer = active;
      active = null;
      if (completer != null && !completer.isCompleted) {
        completer.completeError(const WebViewPrimingCancelledException());
      }
    }

    if (timeout != null) {
      timer = Timer(
        timeout,
        () => finishError(
          TimeoutException('WebView cookie priming op timed out', timeout),
          StackTrace.current,
        ),
      );
    }
    pending.then(finishValue, onError: finishError);
    cancelFuture?.then<void>(
      (_) => finishCancelled(),
      onError: (Object _) => finishCancelled(),
    );
    return future;
  }

  void invalidate() {
    _primingVersion++;
    _isPrimed = false;
    _readyVersion = null;
    _primedOrigins.clear();
    _writer.invalidateReads();
    _sentinel.invalidateSweepAllCache();
  }

  Future<void> awaitReady() =>
      Future.wait(_tasks.values.map((task) => task.future));

  @visibleForTesting
  void resetForTest() {
    for (final task in _tasks.values) {
      if (!task.cancelCompleter.isCompleted) {
        task.cancelCompleter.complete();
      }
    }
    _tasks.clear();
    final releases = List<VoidCallback>.of(_sentinelWindowReleases);
    _sentinelWindowReleases.clear();
    for (final release in releases) {
      release();
    }
    _primedOrigins.clear();
    _isPrimed = false;
    _readyGeneration = null;
    _readyVersion = null;
    _primingVersion++;
    _authBackSyncHolders = 0;
    _sentinel.clearAuthForwardSyncBlock();
    final idle = _authBackSyncIdle;
    _authBackSyncIdle = null;
    if (idle != null && !idle.isCompleted) {
      idle.complete();
    }
  }

  void _recordPrimedOrigin(
    Uri uri,
    int generation,
    int version, {
    required bool allPathsCovered,
  }) {
    final origin = uri.origin;
    final reqPath = uri.path.isEmpty ? '/' : uri.path;
    final existing = _primedOrigins.remove(origin);
    final mergedPaths = <String>{
      if (existing != null &&
          existing.generation == generation &&
          existing.version == version)
        ...existing.primedPaths,
      reqPath,
    };
    if (_primedOrigins.length >= _maxPrimedOrigins) {
      _primedOrigins.remove(_primedOrigins.keys.first);
    }
    _primedOrigins[origin] = (
      generation: generation,
      version: version,
      allPathsCovered: allPathsCovered,
      primedPaths: mergedPaths,
    );
  }

  bool _hasScopedPathCookiesForHost(
    List<CanonicalCookie> allCookies,
    String host,
    bool Function(String name) shouldExclude,
  ) {
    final normalizedHost = host.toLowerCase();
    for (final cookie in allCookies) {
      if (cookie.isExpired ||
          cookie.value.isEmpty ||
          shouldExclude(cookie.name)) {
        continue;
      }
      if (cookie.path.isEmpty || cookie.path == '/') continue;
      final domain = cookie.normalizedDomain ?? normalizedHost;
      final matchesHost = normalizedHost == domain ||
          (!cookie.hostOnly && normalizedHost.endsWith('.$domain'));
      if (matchesHost) return true;
    }
    return false;
  }

  Future<({CookieStoreSnapshot? snapshot, bool stale})> _primeInternal(
    String url,
    int generation,
    int entryVersion, {
    required bool excludeAuthCookies,
    Future<void>? taskCancelFuture,
  }) async {
    final watch = Stopwatch()..start();
    var taskCancelled = false;
    if (taskCancelFuture != null) {
      unawaited(
        taskCancelFuture.then<void>(
          (_) => taskCancelled = true,
          onError: (Object _) => taskCancelled = true,
        ),
      );
    }
    void checkActive() {
      if (taskCancelled) throw const WebViewPrimingCancelledException();
      if (!AuthSession().isValid(generation)) {
        throw StateError('预热所属会话已结束');
      }
    }

    CookieLogger.priming(event: 'invoked', url: url, isPrimed: isPrimed);
    CookieStoreObserver.instance.registerUrl(url);
    _isPrimed = false;
    _readyVersion = null;
    final uri = Uri.parse(url);
    _primedOrigins.remove(uri.origin);

    bool skipAuth() =>
        excludeAuthCookies ||
        _authSyncPaused ||
        _sentinel.isInAuthBackSyncWindow;
    bool shouldExclude(String name) =>
        name == 'cf_clearance' ||
        (skipAuth() && CookieJarService.authCookieNames.contains(name));
    try {
      if (!_jar.isInitialized) {
        final initFuture = _jar.initialize();
        unawaited(initFuture.then<void>((_) {}, onError: (Object _) {}));
        await _awaitOrCancel(initFuture, taskCancelFuture);
      }
      checkActive();
      final policyFuture = _jar.enforceAuthCookiePolicy(
        reason: 'webview_priming',
      );
      unawaited(policyFuture.then<void>((_) {}, onError: (Object _) {}));
      await _awaitOrCancel(policyFuture, taskCancelFuture);
      final initialFuture = _jar.loadCanonicalCookiesForRequest(uri);
      unawaited(initialFuture.then<void>((_) {}, onError: (Object _) {}));
      final initial = await _awaitOrCancel(initialFuture, taskCancelFuture);
      checkActive();
      if (_primingVersion != entryVersion) {
        return (snapshot: null, stale: true);
      }
      final sharedNames = initial
          .where(
            (cookie) =>
                !cookie.isExpired &&
                cookie.value.isNotEmpty &&
                !shouldExclude(cookie.name),
          )
          .map((cookie) => cookie.name)
          .toList(growable: false);
      final clearSharedFuture = _writer.clearSharedAuthCookieCopies(
        url,
        sharedNames,
      );
      _sentinel.trackInFlightAuthMutations(sharedNames, clearSharedFuture);
      unawaited(clearSharedFuture.then<void>((_) {}, onError: (Object _) {}));
      await _awaitOrCancel(
        clearSharedFuture,
        taskCancelFuture,
        timeout: _sentinel.writeTimeout,
      );
      checkActive();
      if (_primingVersion != entryVersion) {
        return (snapshot: null, stale: true);
      }
      var injected = 0;
      // 写入期间 jar 可能轮换。最多再核对一轮，避免持续变化造成无界任务。
      for (var pass = 0; pass < 2; pass++) {
        checkActive();
        if (_primingVersion != entryVersion) {
          return (snapshot: null, stale: true);
        }
        final revBeforeSnapshot = _sentinel.storeRevision;
        final cancelBeforeSnapshot = _sentinel.cancellationGeneration;
        final snapshotFuture = RawCookieWriter.readAllWithStatus(_writer, url);
        unawaited(snapshotFuture.then<void>((_) {}, onError: (Object _) {}));
        final snapshotResult = await _awaitOrCancel(
          snapshotFuture,
          taskCancelFuture,
          timeout: _sentinel.writeTimeout,
        );
        checkActive();
        if (snapshotResult.failed) {
          throw snapshotResult.error ?? StateError('原生 CookieStore 枚举失败');
        }
        final snapshot = snapshotResult.cookies;
        final snapshotValid =
            _sentinel.storeRevision == revBeforeSnapshot &&
            _sentinel.cancellationGeneration == cancelBeforeSnapshot;
        final expectedFuture = _jar.loadCanonicalCookiesForRequest(uri);
        unawaited(expectedFuture.then<void>((_) {}, onError: (Object _) {}));
        final expected = await _awaitOrCancel(expectedFuture, taskCancelFuture);
        final names = expected
            .where(
              (cookie) =>
                  !shouldExclude(cookie.name) &&
                  cookie.value.isNotEmpty &&
                  !cookie.isExpired,
            )
            .map((cookie) => cookie.name)
            .toSet();

        var passMutated = false;
        for (final name in names) {
          checkActive();
          if (_primingVersion != entryVersion) {
            return (snapshot: null, stale: true);
          }
          if (shouldExclude(name)) continue;
          final wanted = expected
              .where((cookie) => cookie.name == name)
              .toList();
          final existing = snapshot
              .where((cookie) => cookie.name == name)
              .toList();
          if (SessionCookieSentinel.matchesSnapshot(url, existing, wanted)) {
            continue;
          }
          passMutated = true;
          final result = await _sentinel.syncFromJar(
            url,
            name,
            cancelFuture: taskCancelFuture,
          );
          checkActive();
          if (shouldExclude(name)) continue;
          if (result.status == SweepStatus.failed ||
              result.status == SweepStatus.cancelled) {
            final detail = result.reason != null
                ? '${result.status.name}: ${result.reason}'
                : result.status.name;
            throw StateError('Cookie 同步未完成: $name ($detail)');
          }
          if (result.status == SweepStatus.swept) injected++;
        }
        // 本轮未触发任何写入时，snapshot 与 expected 同步核对已全部一致，
        // 直接复用本轮快照（并保留读取当时绑定的修订号），避免冗余二次原生枚举。
        final CookieStoreSnapshot? verifiedSnapshot;
        final bool consistent;
        if (!passMutated) {
          consistent = true;
          verifiedSnapshot = snapshotValid
              ? CookieStoreSnapshot(
                  url: url,
                  origin: uri.origin,
                  cookies: snapshot,
                  sessionGeneration: generation,
                  cancellationGeneration: cancelBeforeSnapshot,
                  storeRevision: revBeforeSnapshot,
                )
              : null;
        } else {
          final revBeforeStored = _sentinel.storeRevision;
          final cancelBeforeStored = _sentinel.cancellationGeneration;
          final storedFuture = RawCookieWriter.readAllWithStatus(_writer, url);
          unawaited(storedFuture.then<void>((_) {}, onError: (Object _) {}));
          final storedResult = await _awaitOrCancel(
            storedFuture,
            taskCancelFuture,
            timeout: _sentinel.writeTimeout,
          );
          checkActive();
          if (storedResult.failed) {
            throw storedResult.error ?? StateError('原生 CookieStore 枚举失败');
          }
          final stored = storedResult.cookies;
          final storedValid =
              _sentinel.storeRevision == revBeforeStored &&
              _sentinel.cancellationGeneration == cancelBeforeStored;
          final currentFuture = _jar.loadCanonicalCookiesForRequest(uri);
          unawaited(currentFuture.then<void>((_) {}, onError: (Object _) {}));
          final current = await _awaitOrCancel(currentFuture, taskCancelFuture);
          final currentNames = current
              .where(
                (cookie) =>
                    !shouldExclude(cookie.name) &&
                    cookie.value.isNotEmpty &&
                    !cookie.isExpired,
              )
              .map((cookie) => cookie.name)
              .toSet();

          consistent = currentNames.every(
            (name) => SessionCookieSentinel.matchesSnapshot(
              url,
              stored.where((cookie) => cookie.name == name).toList(),
              current.where((cookie) => cookie.name == name).toList(),
            ),
          );
          verifiedSnapshot = (consistent && storedValid)
              ? CookieStoreSnapshot(
                  url: url,
                  origin: uri.origin,
                  cookies: stored,
                  sessionGeneration: generation,
                  cancellationGeneration: cancelBeforeStored,
                  storeRevision: revBeforeStored,
                )
              : null;
        }
        checkActive();
        if (_primingVersion != entryVersion) {
          return (snapshot: null, stale: true);
        }
        if (consistent) {
          if (!skipAuth()) {
            var allPathsCovered = false;
            try {
              final allCookiesFuture = _jar.loadAllCanonicalCookies();
              unawaited(
                allCookiesFuture.then<void>((_) {}, onError: (Object _) {}),
              );
              final allCookies = await _awaitOrCancel(
                allCookiesFuture,
                taskCancelFuture,
              );
              allPathsCovered = !_hasScopedPathCookiesForHost(
                allCookies,
                uri.host,
                shouldExclude,
              );
            } on WebViewPrimingCancelledException {
              rethrow;
            } catch (_) {
              allPathsCovered = false;
            }
            if (!AuthSession().isValid(generation)) {
              throw StateError('预热所属会话已结束');
            }
            // 最终发布前再次核对代次，防止在 await loadAllCanonicalCookies 期间
            // 发生的 invalidate() 被本次过期预热撤销。
            if (_primingVersion != entryVersion) {
              return (snapshot: null, stale: true);
            }
            _readyGeneration = generation;
            _readyVersion = entryVersion;
            _isPrimed = true;
            _recordPrimedOrigin(
              uri,
              generation,
              entryVersion,
              allPathsCovered: allPathsCovered,
            );
          }
          CookieLogger.priming(
            event: 'completed',
            url: url,
            cookiesInjected: injected,
            durationMs: watch.elapsedMilliseconds,
          );
          return (snapshot: verifiedSnapshot, stale: false);
        }
      }
      throw StateError('Cookie 核对仍不一致');
    } on WebViewPrimingCancelledException {
      if (_primingVersion == entryVersion) {
        _isPrimed = false;
        _readyVersion = null;
        _primedOrigins.remove(uri.origin);
      }
      rethrow;
    } catch (error) {
      if (_primingVersion == entryVersion) {
        _isPrimed = false;
        _readyVersion = null;
        _primedOrigins.remove(uri.origin);
      }
      CookieLogger.priming(
        event: 'failed',
        url: url,
        reason: '$error',
        durationMs: watch.elapsedMilliseconds,
      );
      throw WebViewPrimingException('prime failed for $url', error);
    }
  }
}

class _PrimingTask {
  _PrimingTask({
    required this.url,
    required this.host,
    required this.generation,
    required this.version,
    required this.excludeAuth,
    required this.policyRevision,
  });

  final String url;
  final String host;
  final int generation;
  final int version;
  final bool excludeAuth;
  final int policyRevision;
  final Completer<void> cancelCompleter = Completer<void>();
  late final Future<({CookieStoreSnapshot? snapshot, bool stale})> future;
  int waiters = 0;
}

class WebViewPrimingException implements Exception {
  WebViewPrimingException(this.message, [this.cause]);
  final String message;
  final Object? cause;

  @override
  String toString() => 'WebViewPrimingException: $message (cause: $cause)';
}

/// 等待 Cookie 预热或排空在途预热任务期间请求被取消。
class WebViewPrimingCancelledException implements Exception {
  const WebViewPrimingCancelledException();

  @override
  String toString() => 'WebViewPrimingCancelledException: priming canceled';
}
