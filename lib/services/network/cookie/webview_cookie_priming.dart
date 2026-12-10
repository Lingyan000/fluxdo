import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../auth_session.dart';
import 'cookie_jar_service.dart';
import 'cookie_logger.dart';
import 'cookie_store_observer.dart';
import 'raw_cookie_writer.dart';
import 'session_cookie_sentinel.dart';

/// WebView 使用前，对齐当前会话的客户端 Cookie 与浏览器存储。
/// 同站点共享在途任务，已一致的 Cookie 直接保留。
class WebViewCookiePriming {
  WebViewCookiePriming._();
  static final instance = WebViewCookiePriming._();

  RawCookieWriter _writer = RawCookieWriter.instance;
  CookieJarService _jar = CookieJarService();
  SessionCookieSentinel _sentinel = SessionCookieSentinel.instance;

  final Map<String, _PrimingTask> _tasks = {};
  final List<VoidCallback> _sentinelWindowReleases = [];
  bool _isPrimed = false;
  int? _readyGeneration;
  int _authBackSyncHolders = 0;
  Completer<void>? _authBackSyncIdle;

  bool get isPrimed =>
      _isPrimed && _readyGeneration == AuthSession().generation;

  bool get isAuthForwardSyncBlocked => _sentinel.isAuthForwardSyncBlocked;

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
      final staleMutations = _sentinel.inFlightAuthWriteFutures;
      for (final pending in staleMutations) {
        await _awaitOrCancel(pending, cancelFuture);
      }
      if (!AuthSession().isValid(generation)) {
        throw StateError('预热所属会话已结束');
      }
      // 2. 在旧回调全部落地后执行预热并核对最终凭据。
      await prime(url, cancelFuture: cancelFuture);
      if (!AuthSession().isValid(generation)) {
        throw StateError('预热所属会话已结束');
      }
      // 3. 进入回写屏障并排空并发窗口内可能新出现的在途认证任务。
      final release = enterAuthBackSyncWindow();
      var needReprime = false;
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
          if (_sentinel.inFlightAuthWriteFutures.isNotEmpty) {
            needReprime = true;
          }
          for (final task in conflicting) {
            try {
              await _awaitOrCancel(task.future, cancelFuture);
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
        if (!needReprime) {
          return release;
        }
      } catch (_) {
        release();
        rethrow;
      }
      // 若排空期间有迟到的旧写/删落地，退出窗口重新核对一次最终凭据后再进入屏障。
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

  Future<void> prime(
    String url, {
    bool excludeAuthCookies = false,
    Future<void>? cancelFuture,
  }) async {
    final uri = Uri.parse(url);
    final normalizedUrl = uri.replace(query: '', fragment: '').toString();
    final origin = uri.origin;
    final host = uri.host.toLowerCase();
    final generation = AuthSession().generation;
    while (true) {
      final skipAuth =
          excludeAuthCookies ||
          _sentinel.isAuthBackSyncSuspended ||
          isAuthForwardSyncBlocked;
      if (_tasks.containsKey(origin)) {
        final task = _tasks[origin]!;
        task.waiters++;
        try {
          await _awaitOrCancel(task.future, cancelFuture);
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
        final canReuse = !task.excludeAuth || skipAuth;
        if (task.url == normalizedUrl &&
            task.generation == AuthSession().generation &&
            canReuse) {
          return;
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
      final task = _PrimingTask(
        url: normalizedUrl,
        host: host,
        generation: generation,
        excludeAuth: skipAuth,
      );
      task.future = _primeInternal(
        normalizedUrl,
        generation,
        excludeAuthCookies: skipAuth,
        taskCancelFuture: task.cancelCompleter.future,
      ).whenComplete(() {
        if (identical(_tasks[origin], task)) _tasks.remove(origin);
      });
      // 提前挂无害观察者，避免调用方因取消提前退出后后台任务的失败成为未捕获异常。
      unawaited(task.future.then<void>((_) {}, onError: (Object _) {}));
      _tasks[origin] = task;
      task.waiters++;
      try {
        return await _awaitOrCancel(task.future, cancelFuture);
      } on WebViewPrimingCancelledException {
        if (task.waiters <= 1) {
          _abandonTask(origin, task);
        }
        rethrow;
      } finally {
        task.waiters--;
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

  Future<T> _awaitOrCancel<T>(Future<T> pending, Future<void>? cancelFuture) {
    if (cancelFuture == null) return pending;
    Completer<T>? active = Completer<T>();
    final future = active.future;
    void finishValue(T value) {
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

    void finishCancelled() {
      final completer = active;
      active = null;
      if (completer != null && !completer.isCompleted) {
        completer.completeError(const WebViewPrimingCancelledException());
      }
    }

    pending.then(finishValue, onError: finishError);
    cancelFuture.then<void>(
      (_) => finishCancelled(),
      onError: (Object _) => finishCancelled(),
    );
    return future;
  }

  void invalidate() {
    _isPrimed = false;
    _writer.invalidateReads();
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
    _isPrimed = false;
    _readyGeneration = null;
    _authBackSyncHolders = 0;
    _sentinel.clearAuthForwardSyncBlock();
    final idle = _authBackSyncIdle;
    _authBackSyncIdle = null;
    if (idle != null && !idle.isCompleted) {
      idle.complete();
    }
  }

  Future<void> _primeInternal(
    String url,
    int generation, {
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
    bool shouldExclude(String name) =>
        name == 'cf_clearance' ||
        ((excludeAuthCookies ||
                _sentinel.isAuthBackSyncSuspended ||
                isAuthForwardSyncBlocked) &&
            CookieJarService.authCookieNames.contains(name));
    try {
      if (!_jar.isInitialized) await _jar.initialize();
      checkActive();
      await _jar.enforceAuthCookiePolicy(reason: 'webview_priming');
      final uri = Uri.parse(url);
      final initial = await _jar.loadCanonicalCookiesForRequest(uri);
      checkActive();
      final clearSharedFuture = _writer.clearSharedAuthCookieCopies(
        url,
        initial
            .where(
              (cookie) =>
                  !cookie.isExpired &&
                  cookie.value.isNotEmpty &&
                  !shouldExclude(cookie.name),
            )
            .map((cookie) => cookie.name),
      );
      unawaited(clearSharedFuture.then<void>((_) {}, onError: (Object _) {}));
      await _awaitOrCancel(clearSharedFuture, taskCancelFuture);
      checkActive();
      var injected = 0;
      // 写入期间 jar 可能轮换。最多再核对一轮，避免持续变化造成无界任务。
      for (var pass = 0; pass < 2; pass++) {
        checkActive();
        final snapshot = await _writer.getAllCookieInfos(url);
        final expected = await _jar.loadCanonicalCookiesForRequest(uri);
        final names = expected
            .where(
              (cookie) =>
                  !shouldExclude(cookie.name) &&
                  cookie.value.isNotEmpty &&
                  !cookie.isExpired,
            )
            .map((cookie) => cookie.name)
            .toSet();

        for (final name in names) {
          checkActive();
          final wanted = expected
              .where((cookie) => cookie.name == name)
              .toList();
          final existing = snapshot
              .where((cookie) => cookie.name == name)
              .toList();
          if (SessionCookieSentinel.matchesSnapshot(url, existing, wanted)) {
            continue;
          }
          final result = await _sentinel.syncFromJar(
            url,
            name,
            cancelFuture: taskCancelFuture,
          );
          checkActive();
          if (result.status == SweepStatus.failed ||
              result.status == SweepStatus.cancelled) {
            final detail = result.reason != null
                ? '${result.status.name}: ${result.reason}'
                : result.status.name;
            throw StateError('Cookie 同步未完成: $name ($detail)');
          }
          if (result.status == SweepStatus.swept) injected++;
        }
        // 最终仅做一次快照读取，验证值及可用的作用域元数据。
        final stored = await _writer.getAllCookieInfos(url);
        final current = await _jar.loadCanonicalCookiesForRequest(uri);
        final currentNames = current
            .where(
              (cookie) =>
                  !shouldExclude(cookie.name) &&
                  cookie.value.isNotEmpty &&
                  !cookie.isExpired,
            )
            .map((cookie) => cookie.name)
            .toSet();

        final consistent = currentNames.every(
          (name) => SessionCookieSentinel.matchesSnapshot(
            url,
            stored.where((cookie) => cookie.name == name).toList(),
            current.where((cookie) => cookie.name == name).toList(),
          ),
        );
        checkActive();
        if (consistent) {
          final authSkipped =
              excludeAuthCookies ||
              _sentinel.isAuthBackSyncSuspended ||
              isAuthForwardSyncBlocked;
          if (!authSkipped) {
            _readyGeneration = generation;
            _isPrimed = true;
          }
          CookieLogger.priming(
            event: 'completed',
            url: url,
            cookiesInjected: injected,
            durationMs: watch.elapsedMilliseconds,
          );
          return;
        }
      }
      throw StateError('Cookie 核对仍不一致');
    } on WebViewPrimingCancelledException {
      _isPrimed = false;
      rethrow;
    } catch (error) {
      _isPrimed = false;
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
    required this.excludeAuth,
  });

  final String url;
  final String host;
  final int generation;
  final bool excludeAuth;
  final Completer<void> cancelCompleter = Completer<void>();
  late final Future<void> future;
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
