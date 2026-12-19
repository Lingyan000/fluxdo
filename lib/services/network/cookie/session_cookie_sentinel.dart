import 'dart:async';

import 'package:collection/collection.dart';
import 'package:enhanced_cookie_jar/enhanced_cookie_jar.dart';
import 'package:flutter/foundation.dart';
import 'package:synchronized/synchronized.dart';

import '../../auth_session.dart';
import 'cookie_full_info.dart';
import 'cookie_jar_service.dart';
import 'cookie_logger.dart';
import 'raw_cookie_writer.dart';
import 'webview_cookie_priming.dart';

typedef _CookieSession = ({int generation, int cancellation});

/// 在读取原生 CookieStore 当时绑定作用域、会话代次与存储修订号的不可变快照。
/// 仅当作用域与修订号全部一致时才允许跨步骤（如 Priming -> sweepAll）复用，
/// 防止快照采集后发生的写入/失效或不同路径并发导致漏扫。
class CookieStoreSnapshot {
  const CookieStoreSnapshot({
    required this.url,
    required this.origin,
    required this.cookies,
    required this.sessionGeneration,
    required this.cancellationGeneration,
    required this.storeRevision,
  });

  final String url;
  final String origin;
  final List<CookieFullInfo> cookies;
  final int sessionGeneration;
  final int cancellationGeneration;
  final int storeRevision;
}

/// Cookie 变体清扫内核（"Sweep" 操作）。
///
/// 核心职责：保证 WV 中每个 critical cookie name 的变体数 ≤ 1
/// （[SweepIntent.delete] 时变体数 == 0）。
///
/// 设计依据：`docs/cookie-sync-design-v0.4.0.md` §5.1
///
/// 关键不变量：
/// - 任一 [sweep] / [sweepAll] 调用返回后，对应 name 的变体数满足后置条件
/// - 同一 name 全局串行（per-name [Lock]），不同 name 可并行
/// - sweep 进行中遇到 [AuthSession.generation] 变化或 [cancelAllSweeps] 调用，
///   在下个 CHECK 点退出（返回 [SweepStatus.cancelled]）
class SessionCookieSentinel {
  SessionCookieSentinel._();
  static final SessionCookieSentinel instance = SessionCookieSentinel._();

  /// criticalCookieNames，复用 [CookieJarService] 的定义保持单一来源。
  static Set<String> get criticalCookieNames =>
      CookieJarService.criticalCookieNames;

  // ---------------------------------------------------------------------------
  // 可注入依赖（@visibleForTesting 用 setter 替换）
  // ---------------------------------------------------------------------------

  RawCookieWriter _writer = RawCookieWriter.instance;
  CookieJarService _jar = CookieJarService();
  AuthSession _auth = AuthSession();

  /// 仅测试用：替换内部依赖。
  @visibleForTesting
  void replaceDependenciesForTest({
    RawCookieWriter? writer,
    CookieJarService? jar,
    AuthSession? auth,
  }) {
    if (writer != null) _writer = writer;
    if (jar != null) _jar = jar;
    if (auth != null) _auth = auth;
  }

  // ---------------------------------------------------------------------------
  // 内部状态
  // ---------------------------------------------------------------------------

  static const Duration _lockTimeout = Duration(seconds: 10);
  static const Duration _throttleWindow = Duration(seconds: 1);
  static const Duration defaultWriteTimeout = Duration(seconds: 5);
  static const Duration defaultDrainTimeout = Duration(seconds: 2);
  static const Duration _sweepAllThrottleWindow = Duration(seconds: 5);
  static const int _maxTrackedOrigins = 32;
  static const int _maxConsecutiveLockTimeouts = 3;
  static const String _pathDefault = '/';

  Duration _writeTimeout = defaultWriteTimeout;

  Duration get writeTimeout => _writeTimeout;

  @visibleForTesting
  set writeTimeout(Duration value) => _writeTimeout = value;

  @visibleForTesting
  Duration drainTimeout = defaultDrainTimeout;

  final Map<String, Lock> _locks = {};
  final Map<String, DateTime> _lastSweptAt = {};
  final Map<String, ({DateTime at, _CookieSession session, int revision})>
  _lastSweepAll = {};
  final Map<String, int> _consecutiveLockTimeouts = {};

  /// 每次取消递增，原生操作晚于取消返回时仍能识别旧任务。
  int _cancellationGeneration = 0;
  /// 原生 CookieStore 修订号：每次写/删、外部变更失效、取消均递增，
  /// 用于在读取当时绑定快照版本并拦截过期快照复用。
  int _storeRevision = 0;
  final Set<VoidCallback> _cancelListeners = <VoidCallback>{};
  int _authBackSyncSuspendCount = 0;
  int _authBackSyncWindowCount = 0;
  int? _authForwardSyncBlockedGeneration;

  int get storeRevision => _storeRevision;

  int get cancellationGeneration => _cancellationGeneration;

  void bumpStoreRevision() {
    _storeRevision++;
  }
  final Set<Future<dynamic>> _operations = {};
  final Set<Future<dynamic>> _authOperations = {};
  final Set<Future<void>> _inFlightAuthWrites = {};
  final Map<(String, String), Future<void>> _pendingSync = {};
  final Map<(String, String), (Set<String>, _CookieSession)> _dirtySync = {};
  final Map<(String, String), (Set<String>, _CookieSession)>
  _activePendingSyncTargets = {};
  // 按具体 URL 区分同源不同路径，旧快照只能确认采样前已登记的意图。
  final Map<(String, String), ({int seq, _CookieSession session})>
  _unresolvedAuthSyncTargets = {};
  int _authSyncIntentSeq = 0;
  int _authSyncPolicyRevision = 0;

  /// 认证回写策略的切换次数，供等待者识别等待期间进入又退出的阻断。
  int get authSyncPolicyRevision => _authSyncPolicyRevision;

  /// 是否暂停后台将 Jar 中的认证 Cookie（`_t` / `_forum_session`）回写到 WebView。
  ///
  /// 登录流程运行在 WebView 内时，服务端会直接通过浏览器网络栈下发新会话；
  /// 此时若后台预热或并发响应把 Jar 里的旧 `_forum_session` 写回 WebView，
  /// 会破坏当前 WebView 会话与 CSRF token 的对应关系。
  bool get isAuthBackSyncSuspended => _authBackSyncSuspendCount > 0;

  /// 当前是否处于首页认证回写窗口（区别于登录页挂起：窗口期仍让外部 `prime()`
  /// 排队等待回写完成，同时阻断 Sentinel 的后台 `scheduleSyncFromJar`/`sweep` 写入）。
  bool get isInAuthBackSyncWindow => _authBackSyncWindowCount > 0;

  /// 进入首页认证回写窗口，返回幂等释放回调。
  VoidCallback enterAuthBackSyncWindow() {
    if (_authBackSyncWindowCount++ == 0) _authSyncPolicyRevision++;
    var released = false;
    return () {
      if (released) return;
      released = true;
      if (_authBackSyncWindowCount > 0) {
        if (--_authBackSyncWindowCount == 0) _authSyncPolicyRevision++;
      }
    };
  }

  /// 当前会话是否因浏览器可能已轮换认证 Cookie 且反向同步未确认而阻断
  /// Jar → WebView 的正向认证 Cookie 回灌（覆盖 prime / sweep / syncFromJar）。
  bool get isAuthForwardSyncBlocked =>
      _authForwardSyncBlockedGeneration == _auth.generation;

  /// 在当前会话暂停 Jar → WebView 的认证 Cookie 正向回灌与同名覆盖，
  /// 直到后续权威反向同步重新核实浏览器值或会话切换。
  void blockAuthForwardSyncUntilBackSynced(int generation) {
    if (!_auth.isValid(generation) || isAuthForwardSyncBlocked) return;
    _authSyncPolicyRevision++;
    _authForwardSyncBlockedGeneration = generation;
  }

  /// 浏览器权威认证 Cookie 已核实/落回 Jar 后，解除当前会话的正向同步阻断。
  /// [generation] 为 null 时无条件清除（供测试重置）。
  void clearAuthForwardSyncBlock([int? generation]) {
    if (generation == null || _authForwardSyncBlockedGeneration == generation) {
      if (isAuthForwardSyncBlocked) _authSyncPolicyRevision++;
      _authForwardSyncBlockedGeneration = null;
    }
  }

  /// 暂停 Jar → WebView 的认证 Cookie 回写，返回幂等的释放回调。
  VoidCallback suspendAuthBackSync() {
    if (_authBackSyncSuspendCount++ == 0) _authSyncPolicyRevision++;
    var released = false;
    return () {
      if (released) return;
      released = true;
      if (_authBackSyncSuspendCount > 0) {
        if (--_authBackSyncSuspendCount == 0) _authSyncPolicyRevision++;
      }
    };
  }

  bool _isAuthBackSyncBlocked(String name) =>
      (isAuthBackSyncSuspended ||
          isInAuthBackSyncWindow ||
          isAuthForwardSyncBlocked) &&
      CookieJarService.authCookieNames.contains(name);

  _CookieSession get _session =>
      (generation: _auth.generation, cancellation: _cancellationGeneration);

  Future<T> _exclusive<T>(String name, Future<T> Function() action) async {
    final lock = _locks.putIfAbsent(name, () => Lock());
    final operation = lock.synchronized(action, timeout: _lockTimeout);
    final isAuth = CookieJarService.authCookieNames.contains(name);
    _operations.add(operation);
    if (isAuth) _authOperations.add(operation);
    try {
      return await operation;
    } finally {
      _operations.remove(operation);
      if (isAuth) _authOperations.remove(operation);
    }
  }

  /// 尚未落地的认证 Cookie 原生写/删回调集合（供首页预热前先排空）。
  List<Future<void>> get inFlightAuthWriteFutures =>
      _inFlightAuthWrites.toList(growable: false);

  /// 当前在途的认证 Cookie 后台同步、锁内操作与尚未落地的原生写/删回调
  /// （供首页进入回写屏障时排空，防止被放弃的旧原生写跨越下一次首页轮换窗口）。
  List<Future<void>> get pendingAuthSyncFutures => [
    ..._pendingSync.entries
        .where(
          (entry) => CookieJarService.authCookieNames.contains(entry.key.$2),
        )
        .map((entry) => entry.value),
    ..._authOperations.map(
      (op) => op.then<void>((_) {}, onError: (Object _) {}),
    ),
    ..._inFlightAuthWrites,
  ];

  /// 当前已排队或正在执行的认证 Cookie 后台同步目标 `(url, name)`（仅限未取消会话）。
  /// 供首页进入回写屏障时记录被窗口拦截的显式同步/删除目标，退出窗口后重放。
  List<(String url, String name)> get pendingAuthSyncTargets {
    final targets = <(String, String)>{};
    for (final entry in _dirtySync.entries) {
      final name = entry.key.$2;
      if (!CookieJarService.authCookieNames.contains(name)) continue;
      if (_isCancelled(entry.value.$2)) continue;
      for (final targetUrl in entry.value.$1) {
        targets.add((targetUrl, name));
      }
    }
    for (final entry in _activePendingSyncTargets.entries) {
      final name = entry.key.$2;
      if (!CookieJarService.authCookieNames.contains(name)) continue;
      if (_isCancelled(entry.value.$2)) continue;
      for (final targetUrl in entry.value.$1) {
        targets.add((targetUrl, name));
      }
    }
    return targets.toList(growable: false);
  }

  /// 查询指定 `(url, name)` 对应的后台同步任务 Future（按 `(origin, name)` 精确匹配）。
  Future<void>? pendingSyncFutureFor(String url, String name) =>
      _pendingSync[(Uri.parse(url).origin, name)];

  /// 指定 `(url, name)` 是否已在后台同步队列或执行批次中。
  bool hasPendingAuthSyncTarget(String url, String name) {
    final key = (Uri.parse(url).origin, name);
    final dirty = _dirtySync[key];
    if (dirty != null && !_isCancelled(dirty.$2) && dirty.$1.contains(url)) {
      return true;
    }
    final active = _activePendingSyncTargets[key];
    if (active != null && !_isCancelled(active.$2) && active.$1.contains(url)) {
      return true;
    }
    return false;
  }

  /// 返回与 [host] 共享 Cookie 作用域、当前会话仍未收敛（失败或被首页窗口拦截）的认证同步目标。
  List<(String url, String name)> unresolvedAuthSyncTargetsForHost(
    String host,
  ) {
    final normalizedHost = host.toLowerCase();
    _unresolvedAuthSyncTargets.removeWhere(
      (_, target) => _isCancelled(target.session),
    );
    return _unresolvedAuthSyncTargets.keys
        .where(
          (target) => _sharesCookieScope(
            Uri.parse(target.$1).host.toLowerCase(),
            normalizedHost,
          ),
        )
        .toList(growable: false);
  }

  /// 指定 `(url, name)` 在当前会话是否仍处于未收敛状态。
  bool hasUnresolvedAuthSyncTarget(String url, String name) {
    final target = _unresolvedAuthSyncTargets[(url, name)];
    return target != null && !_isCancelled(target.session);
  }

  static bool _sharesCookieScope(String hostA, String hostB) {
    if (hostA.isEmpty || hostB.isEmpty) return false;
    return hostA == hostB ||
        hostA.endsWith('.$hostB') ||
        hostB.endsWith('.$hostA');
  }

  void _markAuthSyncUnresolved(
    String url,
    String name,
    _CookieSession session,
  ) {
    if (!CookieJarService.authCookieNames.contains(name) ||
        _isCancelled(session)) {
      return;
    }
    _unresolvedAuthSyncTargets[(url, name)] = (
      seq: ++_authSyncIntentSeq,
      session: session,
    );
  }

  void _clearAuthSyncUnresolved(String url, String name, int capturedSeq) {
    final key = (url, name);
    final target = _unresolvedAuthSyncTargets[key];
    if (target != null && target.seq <= capturedSeq) {
      _unresolvedAuthSyncTargets.remove(key);
    }
  }

  void _notifyCancelListeners() {
    if (_cancelListeners.isEmpty) return;
    final listeners = _cancelListeners.toList(growable: false);
    _cancelListeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }

  @visibleForTesting
  int get activeCancelListenerCountForTest => _cancelListeners.length;

  void _trackInFlightAuthFuture(Future<dynamic> future) {
    late final Future<void> tracked;
    tracked = future.then<void>(
      (_) => _inFlightAuthWrites.remove(tracked),
      onError: (Object _) => _inFlightAuthWrites.remove(tracked),
    );
    _inFlightAuthWrites.add(tracked);
    unawaited(tracked);
  }

  void _trackInFlightAuthMutation(String name, Future<dynamic> future) {
    if (!CookieJarService.authCookieNames.contains(name)) return;
    _trackInFlightAuthFuture(future);
  }

  /// 将外部（如预热阶段的 Apple 共享存储清理）发出的认证 Cookie 变更纳入在途追踪，
  /// 供 [drain] 与首页回写屏障排空。
  void trackInFlightAuthMutations(
    Iterable<String> names,
    Future<dynamic> future,
  ) {
    if (!names.any(CookieJarService.authCookieNames.contains)) return;
    _trackInFlightAuthFuture(future);
  }

  void _scheduleReconcileAfterLateMutation(String url, String name) {
    scheduleSyncFromJar(url, [name]);
  }

  /// 清理账号数据前等待已经发出的原生操作归还，避免迟到写入恢复旧登录态。
  ///
  /// 受 [timeout]（默认 [drainTimeout]）上限约束，避免底层原生回调永久挂起时
  /// 卡死登出清理流程；超后迟到落地的旧会话认证写会由迟到回调自行按当前 Jar 清理。
  Future<void> drain({Duration? timeout}) async {
    final limit = timeout ?? drainTimeout;
    final watch = Stopwatch()..start();
    while (_operations.isNotEmpty ||
        _pendingSync.isNotEmpty ||
        _inFlightAuthWrites.isNotEmpty) {
      final remaining = limit - watch.elapsed;
      if (remaining <= Duration.zero) {
        debugPrint(
          '[Sentinel] drain 超时(${limit.inMilliseconds}ms)，'
          '放弃继续等待未返回回调（ops=${_operations.length}, '
          'pending=${_pendingSync.length}, '
          'inFlightAuth=${_inFlightAuthWrites.length}）',
        );
        return;
      }
      final batch = Future.wait(
        [..._operations, ..._pendingSync.values, ..._inFlightAuthWrites].map(
          (operation) => operation.then<void>(
            (_) {},
            onError: (Object _, StackTrace _) {},
          ),
        ),
      );
      var timedOut = false;
      await batch.timeout(
        remaining,
        onTimeout: () {
          timedOut = true;
          return const <void>[];
        },
      );
      if (timedOut) {
        debugPrint(
          '[Sentinel] drain 等待原生回调超时(${limit.inMilliseconds}ms)，继续后续清理',
        );
        return;
      }
    }
  }

  /// 原生响应已经落入 jar 后，按站点和名称合并 WebView 回写。
  /// 任务执行时读取最新 jar，同一名称最多保留一个在途任务和一次待处理更新。
  void scheduleSyncFromJar(String url, Iterable<String> names) {
    for (final name in names.toSet()) {
      if (name == 'cf_clearance') continue;
      final session = _session;
      // 队列持有可执行的新意图。受阻及已在重放的目标保留到新的快照确认。
      final blocked = _isAuthBackSyncBlocked(name);
      if (blocked || hasUnresolvedAuthSyncTarget(url, name)) {
        _markAuthSyncUnresolved(url, name, session);
      }
      if (blocked) continue;
      final key = (Uri.parse(url).origin, name);
      final queued = _dirtySync[key];
      final urls = queued?.$2 == session ? queued!.$1 : <String>{};
      urls.add(url);
      _dirtySync[key] = (urls, session);
      if (_pendingSync.containsKey(key)) continue;
      late final Future<void> pending;
      pending = Future<void>(() async {
        try {
          while (_dirtySync.containsKey(key)) {
            final update = _dirtySync.remove(key)!;
            if (_isCancelled(update.$2)) continue;
            final remainingUrls = Set<String>.of(update.$1);
            _activePendingSyncTargets[key] = (remainingUrls, update.$2);
            try {
              for (final targetUrl in update.$1) {
                if (_isCancelled(update.$2)) break;
                try {
                  final result = await _syncFromJar(targetUrl, name, update.$2);
                  if (result.status == SweepStatus.failed) {
                    CookieLogger.sweep(
                      event: 'failed',
                      url: targetUrl,
                      name: name,
                      intent: 'syncFromJar',
                      variantsBefore: result.variantsBefore,
                      variantsAfter: result.variantsAfter,
                      reason: result.reason,
                      elapsedMs: result.elapsed.inMilliseconds,
                    );
                  }
                } catch (error) {
                  debugPrint(
                    '[Sentinel] 后台 Cookie 同步失败($name @ $targetUrl): $error',
                  );
                } finally {
                  remainingUrls.remove(targetUrl);
                }
              }
            } finally {
              final active = _activePendingSyncTargets[key];
              if (active != null &&
                  identical(active.$1, remainingUrls) &&
                  active.$2 == update.$2) {
                _activePendingSyncTargets.remove(key);
              }
            }
          }
        } finally {
          // 判空与摘掉 Future 同步完成，随后到达的更新会启动自己的批次。
          if (identical(_pendingSync[key], pending)) _pendingSync.remove(key);
        }
      });
      _pendingSync[key] = pending;
    }
  }

  Future<SweepResult> syncFromJar(
    String url,
    String name, {
    Future<void>? cancelFuture,
  }) => _syncFromJar(url, name, _session, cancelFuture: cancelFuture);

  Future<SweepResult> _syncFromJar(
    String url,
    String name,
    _CookieSession session, {
    Future<void>? cancelFuture,
  }) async {
    try {
      return await _exclusive(
        name,
        () => _syncFromJarLocked(url, name, session, cancelFuture: cancelFuture),
      );
    } on CookieStoreReadTimeout catch (error) {
      _markAuthSyncUnresolved(url, name, session);
      return _handleReadTimeout(name, error);
    } on TimeoutException {
      _markAuthSyncUnresolved(url, name, session);
      return _handleLockTimeout(name);
    } catch (_) {
      _markAuthSyncUnresolved(url, name, session);
      rethrow;
    }
  }

  /// 对齐整个名称的现存作用域，避免清理根路径时丢掉同名的路径 Cookie。
  Future<List<CanonicalCookie>> _cookiesForHost(String url, String name) async {
    final host = Uri.parse(url).host.toLowerCase();
    final all = await _jar.loadAllCanonicalCookies();
    return all
        .where((cookie) {
          if (cookie.name != name || cookie.value.isEmpty || cookie.isExpired) {
            return false;
          }
          final domain = cookie.normalizedDomain ?? host;
          return host == domain ||
              (!cookie.hostOnly && host.endsWith('.$domain'));
        })
        .toList(growable: false);
  }

  static bool _pathMatches(String requestPath, String cookiePath) =>
      requestPath == cookiePath ||
      (requestPath.startsWith(cookiePath) &&
          (cookiePath.endsWith('/') ||
              requestPath.substring(cookiePath.length).startsWith('/')));

  /// Android 旧内核可能只提供名称和值，已提供的作用域字段必须一致。
  static bool matchesCanonical(
    CookieFullInfo actual,
    CanonicalCookie expected, {
    bool compareValue = true,
  }) {
    final domain = actual.domain;
    return actual.name == expected.name &&
        (!compareValue ||
            actual.value == expected.value ||
            actual.value == CookieValueCodec.decode(expected.value)) &&
        (actual.path == null || actual.path == expected.path) &&
        (domain == null ||
            domain.isEmpty ||
            (domain.replaceFirst(RegExp(r'^\.'), '').toLowerCase() ==
                    expected.normalizedDomain &&
                (!expected.hostOnly || !domain.startsWith('.')))) &&
        (actual.isSecure == null || actual.isSecure == expected.secure) &&
        (actual.isHttpOnly == null || actual.isHttpOnly == expected.httpOnly) &&
        (actual.sameSite == null ||
            expected.sameSite == CookieSameSite.unspecified ||
            actual.sameSite!.toLowerCase() == expected.sameSite.name) &&
        (actual.isPartitioned == null ||
            actual.isPartitioned == expected.partitioned);
  }

  static bool matchesSnapshot(
    String url,
    List<CookieFullInfo> stored,
    List<CanonicalCookie> expected, {
    bool compareValues = true,
  }) {
    final uri = Uri.parse(url);
    final path = uri.path.isEmpty ? '/' : uri.path;
    final applicable = expected
        .where((cookie) => _pathMatches(path, cookie.path))
        .toList();
    final remaining = stored
        .where(
          (cookie) => cookie.path == null || _pathMatches(path, cookie.path!),
        )
        .toList();
    if (remaining.length != applicable.length) return false;
    for (final cookie in applicable) {
      final index = remaining.indexWhere(
        (actual) =>
            matchesCanonical(actual, cookie, compareValue: compareValues),
      );
      if (index < 0) return false;
      remaining.removeAt(index);
    }
    return true;
  }

  /// 返回单条 Cookie 回读校验不匹配的字段说明（不包含 Cookie 值）。
  static List<String> describeCanonicalMismatches(
    CookieFullInfo actual,
    CanonicalCookie expected, {
    bool compareValue = true,
  }) {
    final mismatches = <String>[];
    if (actual.name != expected.name) {
      mismatches.add('name');
    }
    if (compareValue &&
        actual.value != expected.value &&
        actual.value != CookieValueCodec.decode(expected.value)) {
      mismatches.add(
        'value(len:${actual.value.length}!=${expected.value.length})',
      );
    }
    if (actual.path != null && actual.path != expected.path) {
      mismatches.add('path(${actual.path}!=${expected.path})');
    }
    final domain = actual.domain;
    if (domain != null &&
        domain.isNotEmpty &&
        (domain.replaceFirst(RegExp(r'^\.'), '').toLowerCase() !=
                expected.normalizedDomain ||
            (expected.hostOnly && domain.startsWith('.')))) {
      mismatches.add(
        'domain($domain!=${expected.normalizedDomain},hostOnly=${expected.hostOnly})',
      );
    }
    if (actual.isSecure != null && actual.isSecure != expected.secure) {
      mismatches.add('secure(${actual.isSecure}!=${expected.secure})');
    }
    if (actual.isHttpOnly != null && actual.isHttpOnly != expected.httpOnly) {
      mismatches.add('httpOnly(${actual.isHttpOnly}!=${expected.httpOnly})');
    }
    if (actual.sameSite != null &&
        expected.sameSite != CookieSameSite.unspecified &&
        actual.sameSite!.toLowerCase() != expected.sameSite.name) {
      mismatches.add('sameSite(${actual.sameSite}!=${expected.sameSite.name})');
    }
    if (actual.isPartitioned != null &&
        actual.isPartitioned != expected.partitioned) {
      mismatches.add(
        'partitioned(${actual.isPartitioned}!=${expected.partitioned})',
      );
    }
    return mismatches;
  }

  /// 汇总快照校验失败原因（不包含 Cookie 值），用于线上诊断日志。
  static String describeSnapshotMismatch(
    String url,
    List<CookieFullInfo> stored,
    List<CanonicalCookie> expected, {
    bool compareValues = true,
  }) {
    final uri = Uri.parse(url);
    final path = uri.path.isEmpty ? '/' : uri.path;
    final applicable = expected
        .where((cookie) => _pathMatches(path, cookie.path))
        .toList();
    final remaining = stored
        .where(
          (cookie) => cookie.path == null || _pathMatches(path, cookie.path!),
        )
        .toList();
    if (remaining.length != applicable.length) {
      return 'count(observed=${remaining.length},expected=${applicable.length})';
    }
    for (final cookie in applicable) {
      final index = remaining.indexWhere(
        (actual) =>
            matchesCanonical(actual, cookie, compareValue: compareValues),
      );
      if (index < 0) {
        final diffs = remaining.isEmpty
            ? const ['missing']
            : describeCanonicalMismatches(
                remaining.first,
                cookie,
                compareValue: compareValues,
              );
        return 'mismatch[${diffs.join(',')}]';
      }
      remaining.removeAt(index);
    }
    return 'matched';
  }

  Future<SweepResult> _syncFromJarLocked(
    String url,
    String name,
    _CookieSession session, {
    Future<void>? cancelFuture,
  }) async {
    final watch = Stopwatch()..start();
    var before = 0;
    var after = 0;
    String? failureReason;
    var locallyCancelled = false;
    if (cancelFuture != null) {
      unawaited(
        cancelFuture.then<void>(
          (_) => locallyCancelled = true,
          onError: (Object _) => locallyCancelled = true,
        ),
      );
    }
    bool isAborted() => locallyCancelled || _isCancelled(session);

    final initiallyBlocked = _isAuthBackSyncBlocked(name);
    SweepResult deferAuthSync() {
      // 保留原已获准的同步和窗口内的目标，恢复时重新读取 Jar。
      if (!initiallyBlocked ||
          isInAuthBackSyncWindow ||
          hasPendingAuthSyncTarget(url, name)) {
        _markAuthSyncUnresolved(url, name, session);
      }
      return SweepResult(
        name: name,
        status: SweepStatus.noop,
        variantsBefore: before,
        variantsAfter: before,
        elapsed: watch.elapsed,
      );
    }

    if (isAborted()) return _emitCancelled(url, name, session, watch);
    if (initiallyBlocked) return deferAuthSync();
    final capturedSeq = _authSyncIntentSeq;
    final clearSharedFuture = _writer.clearSharedAuthCookieCopies(url, [name]);
    _trackInFlightAuthMutation(name, clearSharedFuture);
    unawaited(clearSharedFuture.then<void>((_) {}, onError: (Object _) {}));
    final clearSharedOutcome = await _awaitOpWithCancelAndTimeout(
      clearSharedFuture,
      cancelFuture: cancelFuture,
      entryCancellation: session.cancellation,
      timeout: writeTimeout,
    );
    if (clearSharedOutcome.cancelled) {
      return _emitCancelled(url, name, session, watch);
    }
    if (clearSharedOutcome.timedOut) {
      _markAuthSyncUnresolved(url, name, session);
      return SweepResult(
        name: name,
        status: SweepStatus.failed,
        variantsBefore: before,
        variantsAfter: after,
        reason: 'clear_shared_timeout',
        elapsed: watch.elapsed,
      );
    }
    if (clearSharedOutcome.hasError) {
      Error.throwWithStackTrace(
        clearSharedOutcome.error!,
        clearSharedOutcome.stackTrace!,
      );
    }
    for (var attempt = 0; attempt < 2; attempt++) {
      if (isAborted()) {
        return _emitCancelled(url, name, session, watch);
      }
      if (_isAuthBackSyncBlocked(name)) return deferAuthSync();
      final readFuture = _writer.getAllCookieInfos(url);
      unawaited(readFuture.then<void>((_) {}, onError: (Object _) {}));
      final readOutcome = await _awaitOpWithCancelAndTimeout(
        readFuture,
        cancelFuture: cancelFuture,
        entryCancellation: session.cancellation,
        timeout: writeTimeout,
      );
      if (readOutcome.cancelled) {
        return _emitCancelled(url, name, session, watch);
      }
      if (readOutcome.timedOut) {
        failureReason = 'read_timeout';
        break;
      }
      if (readOutcome.hasError) {
        Error.throwWithStackTrace(readOutcome.error!, readOutcome.stackTrace!);
      }
      final stored = readOutcome.result!
          .where((cookie) => cookie.name == name)
          .toList();
      final expected = await _cookiesForHost(url, name);
      if (isAborted()) {
        return _emitCancelled(url, name, session, watch);
      }
      before = stored.length;
      if (_isAuthBackSyncBlocked(name)) return deferAuthSync();
      if (name == 'cf_clearance' || matchesSnapshot(url, stored, expected)) {
        _clearAuthSyncUnresolved(url, name, capturedSeq);
        return SweepResult(
          name: name,
          status: SweepStatus.noop,
          variantsBefore: before,
          variantsAfter: before,
          elapsed: watch.elapsed,
        );
      }
      // 相同作用域的正常轮换直接覆盖。元数据不一致或覆盖验证失败才清理。
      final canOverwrite =
          attempt == 0 &&
          matchesSnapshot(url, stored, expected, compareValues: false);
      var deletedInAttempt = false;
      if (stored.isNotEmpty && !canOverwrite) {
        final deleteOutcome = await _awaitTrackedDelete(
          url,
          name,
          session,
          cancelFuture: cancelFuture,
          isAborted: isAborted,
          timeout: writeTimeout,
        );
        if (deleteOutcome.cancelled) {
          return _emitCancelled(url, name, session, watch);
        }
        if (deleteOutcome.timedOut) {
          failureReason = 'delete_timeout';
          break;
        }
        deletedInAttempt = !deleteOutcome.skipped;
      }
      // 删除与读取都可能等待原生回调，写入前重新取得当前 canonical。
      final fresh = await _cookiesForHost(url, name);
      if (isAborted()) {
        if (deletedInAttempt) {
          _scheduleReconcileAfterLateMutation(url, name);
        }
        return _emitCancelled(url, name, session, watch);
      }
      if (_isAuthBackSyncBlocked(name)) return deferAuthSync();
      var written = true;
      var writeTimedOut = false;
      var wroteAny = false;
      for (final cookie in fresh) {
        if (isAborted()) {
          if (deletedInAttempt || wroteAny) {
            _scheduleReconcileAfterLateMutation(url, name);
          }
          return _emitCancelled(url, name, session, watch);
        }
        if (_isAuthBackSyncBlocked(name)) return deferAuthSync();
        _storeRevision++;
        final writeFuture = _writer.setRawCookie(
          url,
          cookie.toSetCookieHeader(),
        );
        var abandoned = false;
        // 先绑定迟到自愈回调再纳入在途追踪，确保 drain() 醒来时补偿同步已入队。
        // 无论写操作是被取消/超时放弃，还是在会话切换或 cancelAllSweeps 后才完成，
        // 迟到写入都可能把旧凭据重新写进已清空或新登录的 WebView，必须按当前 Jar 纠正。
        final trackedWrite = writeFuture.then<void>(
          (_) {
            _storeRevision++;
            if (abandoned || isAborted()) {
              _scheduleReconcileAfterLateMutation(url, name);
            }
          },
          onError: (Object _) {
            _storeRevision++;
          },
        );
        _trackInFlightAuthMutation(name, trackedWrite);
        final outcome = await _awaitOpWithCancelAndTimeout(
          writeFuture,
          cancelFuture: cancelFuture,
          entryCancellation: session.cancellation,
          timeout: writeTimeout,
          onAbandoned: () => abandoned = true,
        );
        if (outcome.cancelled) {
          abandoned = true;
          return _emitCancelled(url, name, session, watch);
        }
        if (outcome.timedOut) {
          abandoned = true;
          writeTimedOut = true;
          failureReason = 'write_timeout';
          break;
        }
        wroteAny = true;
        written = (!outcome.hasError && (outcome.result ?? false)) && written;
      }
      if (writeTimedOut) {
        break;
      }
      if (isAborted()) {
        if (deletedInAttempt || wroteAny) {
          _scheduleReconcileAfterLateMutation(url, name);
        }
        return _emitCancelled(url, name, session, watch);
      }
      final verifyReadFuture = _writer.getAllCookieInfos(url);
      unawaited(verifyReadFuture.then<void>((_) {}, onError: (Object _) {}));
      final verifyReadOutcome = await _awaitOpWithCancelAndTimeout(
        verifyReadFuture,
        cancelFuture: cancelFuture,
        entryCancellation: session.cancellation,
        timeout: writeTimeout,
      );
      if (verifyReadOutcome.cancelled) {
        if (deletedInAttempt || wroteAny) {
          _scheduleReconcileAfterLateMutation(url, name);
        }
        return _emitCancelled(url, name, session, watch);
      }
      if (verifyReadOutcome.timedOut) {
        failureReason = 'read_timeout';
        break;
      }
      if (verifyReadOutcome.hasError) {
        Error.throwWithStackTrace(
          verifyReadOutcome.error!,
          verifyReadOutcome.stackTrace!,
        );
      }
      final observed = verifyReadOutcome.result!
          .where((cookie) => cookie.name == name)
          .toList();
      final latest = await _cookiesForHost(url, name);
      if (isAborted()) {
        if (deletedInAttempt || wroteAny) {
          _scheduleReconcileAfterLateMutation(url, name);
        }
        return _emitCancelled(url, name, session, watch);
      }
      after = observed.length;
      if (_isAuthBackSyncBlocked(name)) return deferAuthSync();
      if (written && matchesSnapshot(url, observed, latest)) {
        _markSweepSuccess(name);
        _clearAuthSyncUnresolved(url, name, capturedSeq);
        return SweepResult(
          name: name,
          status: SweepStatus.swept,
          variantsBefore: before,
          variantsAfter: after,
          elapsed: watch.elapsed,
        );
      }
      final mismatch = describeSnapshotMismatch(url, observed, latest);
      failureReason = 'written=$written; $mismatch';
    }
    _markAuthSyncUnresolved(url, name, session);
    return SweepResult(
      name: name,
      status: SweepStatus.failed,
      variantsBefore: before,
      variantsAfter: after,
      reason: failureReason,
      elapsed: watch.elapsed,
    );
  }

  Future<({bool cancelled, bool timedOut, bool skipped})> _awaitTrackedDelete(
    String url,
    String name,
    _CookieSession session, {
    Future<void>? cancelFuture,
    bool Function()? isAborted,
    Duration? timeout,
    SweepIntent? sweepIntent,
  }) async {
    var deleteAbandoned = false;
    bool mayDelete() =>
        !_isCancelled(session) &&
        !deleteAbandoned &&
        !(isAborted?.call() ?? false) &&
        (sweepIntent == SweepIntent.delete || !_isAuthBackSyncBlocked(name));
    final deleteFuture = _executeDelete(url, name, mayDelete);
    bool shouldReconcile() =>
        _isCancelled(session) ||
        (sweepIntent == null &&
            (deleteAbandoned || (isAborted?.call() ?? false)));
    // 先绑定迟到自愈回调再纳入在途追踪，确保 drain() 醒来时补偿同步已入队。
    // 同步路径（syncFromJar）在取消或超时后按 Jar 对齐；显式删除与去重路径仅在
    // 会话切换/取消时补偿，避免同会话内的慢删除被 Jar 旧值反向写回。
    final trackedDelete = deleteFuture.then<void>((count) {
      if (count != null && shouldReconcile()) {
        _scheduleReconcileAfterLateMutation(url, name);
      }
    }, onError: (Object _) {});
    _trackInFlightAuthMutation(name, trackedDelete);
    final outcome = await _awaitOpWithCancelAndTimeout(
      deleteFuture,
      cancelFuture: cancelFuture,
      entryCancellation: session.cancellation,
      timeout: timeout,
      onAbandoned: () => deleteAbandoned = true,
    );
    if (outcome.cancelled) {
      deleteAbandoned = true;
      return (cancelled: true, timedOut: false, skipped: false);
    }
    if (outcome.timedOut) {
      deleteAbandoned = true;
      return (cancelled: false, timedOut: true, skipped: false);
    }
    if (outcome.hasError) {
      Error.throwWithStackTrace(outcome.error!, outcome.stackTrace!);
    }
    return (cancelled: false, timedOut: false, skipped: outcome.result == null);
  }

  Future<
    ({
      T? result,
      bool cancelled,
      bool timedOut,
      bool hasError,
      Object? error,
      StackTrace? stackTrace,
    })
  >
  _awaitOpWithCancelAndTimeout<T>(
    Future<T> pending, {
    Future<void>? cancelFuture,
    int? entryCancellation,
    Duration? timeout,
    VoidCallback? onAbandoned,
  }) {
    if (entryCancellation != null &&
        _cancellationGeneration != entryCancellation) {
      onAbandoned?.call();
      return Future.value((
        result: null,
        cancelled: true,
        timedOut: false,
        hasError: false,
        error: null,
        stackTrace: null,
      ));
    }
    Completer<
      ({
        T? result,
        bool cancelled,
        bool timedOut,
        bool hasError,
        Object? error,
        StackTrace? stackTrace,
      })
    >?
    active =
        Completer<
          ({
            T? result,
            bool cancelled,
            bool timedOut,
            bool hasError,
            Object? error,
            StackTrace? stackTrace,
          })
        >();
    final future = active.future;
    Timer? timer;
    VoidCallback? sessionCancelListener;
    void finish(
      ({
        T? result,
        bool cancelled,
        bool timedOut,
        bool hasError,
        Object? error,
        StackTrace? stackTrace,
      })
      value,
    ) {
      timer?.cancel();
      timer = null;
      final listener = sessionCancelListener;
      sessionCancelListener = null;
      if (listener != null) {
        _cancelListeners.remove(listener);
      }
      final completer = active;
      active = null;
      if (completer != null && !completer.isCompleted) {
        if (value.cancelled || value.timedOut) {
          onAbandoned?.call();
        }
        completer.complete(value);
      }
    }

    if (timeout != null) {
      timer = Timer(
        timeout,
        () => finish((
          result: null,
          cancelled: false,
          timedOut: true,
          hasError: false,
          error: null,
          stackTrace: null,
        )),
      );
    }
    pending.then(
      (value) => finish((
        result: value,
        cancelled: false,
        timedOut: false,
        hasError: false,
        error: null,
        stackTrace: null,
      )),
      onError: (Object error, StackTrace stackTrace) => finish((
        result: null,
        cancelled: false,
        timedOut: false,
        hasError: true,
        error: error,
        stackTrace: stackTrace,
      )),
    );
    void cancelHandler(Object? _) => finish((
      result: null,
      cancelled: true,
      timedOut: false,
      hasError: false,
      error: null,
      stackTrace: null,
    ));
    cancelFuture?.then<void>(cancelHandler, onError: cancelHandler);
    if (entryCancellation != null) {
      sessionCancelListener = () => cancelHandler(null);
      _cancelListeners.add(sessionCancelListener!);
    }
    return future;
  }

  final StreamController<SweepEvent> _eventController =
      StreamController<SweepEvent>.broadcast();

  Stream<SweepEvent> get events => _eventController.stream;

  // ---------------------------------------------------------------------------
  // 公开 API
  // ---------------------------------------------------------------------------

  /// 对指定 url 的 cookie name 执行 sweep。
  ///
  /// 详见 §5.1 接口契约。接受任意 name —— 不再限定 critical 列表,
  /// 配合 Priming/AppCookieManager 全量同步使用。
  ///
  /// [force] 为 false 时, ensureUnique 意图在 [_throttleWindow] 内对同名
  /// cookie 重复调用会直接返回 noop, 省掉高频响应路径上的重复 WV IPC。
  /// 权衡: 窗口内 WV 新产生的变体会推迟到下一次该 name 的 sweep 处理
  /// (sweep 本就是最终一致的兜底)。delete 意图与 [sweepAll]（boundary
  /// sync / priming 等关键路径）不节流。
  Future<SweepResult> sweep(
    String url,
    String name, {
    SweepIntent intent = SweepIntent.ensureUnique,
    bool force = false,
  }) async {
    if (!force &&
        intent == SweepIntent.ensureUnique &&
        wasRecentlySwept(name)) {
      return SweepResult(
        name: name,
        status: SweepStatus.noop,
        variantsBefore: 0,
        variantsAfter: 0,
        elapsed: Duration.zero,
      );
    }
    final entryGen = _session;

    try {
      // package:synchronized 3.4.0 的 synchronized<T> 支持 timeout 参数
      // (验证项 V11 已在 Phase 3 验证)
      return await _exclusive(
        name,
        () => _sweepInternal(url, name, intent, entryGen),
      );
    } on CookieStoreReadTimeout catch (error) {
      return _handleReadTimeout(name, error);
    } on TimeoutException {
      return _handleLockTimeout(name);
    } catch (e, s) {
      debugPrint('[Sentinel] sweep $name @ $url failed: $e\n$s');
      return SweepResult(
        name: name,
        status: SweepStatus.failed,
        variantsBefore: 0,
        variantsAfter: 0,
        elapsed: Duration.zero,
      );
    }
  }

  /// 使 `sweepAll` 的站点级节流缓存失效并推进存储修订号（如 CookieJar 变更、登出、CF 刷新后）。
  void invalidateSweepAllCache() {
    _storeRevision++;
    _lastSweepAll.clear();
  }

  bool _wasRecentlySweptAll(
    String scopeKey,
    _CookieSession session, {
    Duration within = _sweepAllThrottleWindow,
  }) {
    final record = _lastSweepAll[scopeKey];
    if (record == null ||
        record.session != session ||
        record.revision != _storeRevision) {
      return false;
    }
    return DateTime.now().difference(record.at) < within;
  }

  void _recordSweepAll(
    String scopeKey,
    _CookieSession session,
    int revision,
  ) {
    _lastSweepAll.remove(scopeKey);
    if (_lastSweepAll.length >= _maxTrackedOrigins) {
      _lastSweepAll.remove(_lastSweepAll.keys.first);
    }
    _lastSweepAll[scopeKey] = (
      at: DateTime.now(),
      session: session,
      revision: revision,
    );
  }

  /// 对当前 url 适用的所有 cookie name 并发执行 sweep。
  ///
  /// name 集合 = jar 中适用 cookie 的 name ∪ WV 中已有 cookie 的 name。
  /// 这样既同步 jar 已有的, 也清理 WV 中孤儿/重复的。
  ///
  /// - [force] 为 false 且未传入 [prefetchedSnapshot] 时，仅在同范围、同会话且修订号未变
  ///   的成功节流窗口内短路（枚举/清理失败绝不记节流）；
  /// - 传入 [prefetchedSnapshot] 时严格校验其读取当时绑定的 `(url, session, storeRevision)`，
  ///   任一失配立即丢弃并重新枚举；
  /// - 发现 jar 中任意应同步的有效 Cookie（含认证与业务 Cookie）在 WebView 侧丢失时，
  ///   立即失效 priming 并回写修复。
  Future<List<SweepResult>> sweepAll(
    String url, {
    bool force = true,
    CookieStoreSnapshot? prefetchedSnapshot,
  }) async {
    final entryGen = _session;
    final startRevision = _storeRevision;
    final uri = Uri.parse(url);
    final normalizedUrl = uri.replace(query: '', fragment: '').toString();
    final origin = uri.origin;
    final scopeKey = normalizedUrl;

    if (!force &&
        prefetchedSnapshot == null &&
        (_wasRecentlySweptAll(scopeKey, entryGen) ||
            _wasRecentlySweptAll(origin, entryGen))) {
      return const [];
    }

    final names = <String>{};
    List<CanonicalCookie> jarCookies = const [];
    var jarLookupFailed = false;
    try {
      jarCookies = await _jar.loadCanonicalCookiesForRequest(uri);
      names.addAll(jarCookies.map((c) => c.name));
    } catch (e) {
      jarLookupFailed = true;
      debugPrint('[Sentinel] sweepAll jar lookup failed: $e');
    }

    // 校验预取快照在读取当时绑定的 URL、会话代次与存储修订号是否仍然新鲜
    List<CookieFullInfo>? wvCookies;
    int? snapshotRevision;
    var wvLookupFailed = false;
    if (prefetchedSnapshot != null &&
        prefetchedSnapshot.url == normalizedUrl &&
        prefetchedSnapshot.origin == origin &&
        prefetchedSnapshot.sessionGeneration == entryGen.generation &&
        prefetchedSnapshot.cancellationGeneration == entryGen.cancellation &&
        prefetchedSnapshot.storeRevision == _storeRevision) {
      wvCookies = prefetchedSnapshot.cookies;
      snapshotRevision = prefetchedSnapshot.storeRevision;
    } else {
      final revBeforeRead = _storeRevision;
      try {
        final readResult = await RawCookieWriter.readAllWithStatus(
          _writer,
          url,
        );
        if (readResult.failed) {
          wvLookupFailed = true;
          debugPrint('[Sentinel] sweepAll wv lookup failed: ${readResult.error}');
        } else {
          wvCookies = readResult.cookies;
          // 若读取期间未发生写/删或失效，绑定读取前修订号供锁内校验；否则不复用
          snapshotRevision =
              _storeRevision == revBeforeRead ? revBeforeRead : null;
        }
      } catch (e) {
        wvLookupFailed = true;
        debugPrint('[Sentinel] sweepAll wv lookup failed: $e');
      }
    }
    if (wvCookies != null) {
      names.addAll(wvCookies.map((c) => c.name));
    }
    if (_isCancelled(entryGen)) return const [];
    if (names.isEmpty) {
      if (!jarLookupFailed &&
          !wvLookupFailed &&
          _storeRevision == startRevision) {
        _recordSweepAll(scopeKey, entryGen, startRevision);
      }
      return const [];
    }

    Map<String, int>? countsByName;
    final missingJarNames = <String>{};
    if (wvCookies != null) {
      countsByName = <String, int>{};
      final wvByName = <String, List<CookieFullInfo>>{};
      for (final cookie in wvCookies) {
        countsByName[cookie.name] = (countsByName[cookie.name] ?? 0) + 1;
        wvByName.putIfAbsent(cookie.name, () => <CookieFullInfo>[]).add(cookie);
      }
      if (!jarLookupFailed) {
        final expectedByName = <String, List<CanonicalCookie>>{};
        for (final cookie in jarCookies) {
          if (cookie.name == 'cf_clearance' ||
              cookie.value.isEmpty ||
              cookie.isExpired) {
            continue;
          }
          if (isAuthBackSyncSuspended &&
              CookieJarService.authCookieNames.contains(cookie.name)) {
            continue;
          }
          expectedByName
              .putIfAbsent(cookie.name, () => <CanonicalCookie>[])
              .add(cookie);
        }
        // 按可辨识作用域 1-对-1 核对（含 path/domain/标志），避免同名不同 path
        // 业务 Cookie 丢掉其一时仅靠名称计数误判为存在。
        for (final entry in expectedByName.entries) {
          final remaining = List<CookieFullInfo>.of(
            wvByName[entry.key] ?? const <CookieFullInfo>[],
          );
          for (final expected in entry.value) {
            final matchIdx = remaining.indexWhere(
              (actual) =>
                  matchesCanonical(actual, expected, compareValue: false),
            );
            if (matchIdx < 0) {
              missingJarNames.add(entry.key);
              break;
            }
            remaining.removeAt(matchIdx);
          }
        }
      }
    }

    if (missingJarNames.isNotEmpty) {
      // 监测到 WebView 侧丢失应同步的认证或业务 Cookie，立即失效 priming 并回写补齐。
      WebViewCookiePriming.instance.invalidate();
    }

    final futures = names.map((name) {
      if (missingJarNames.contains(name)) {
        return _syncFromJar(url, name, entryGen);
      }
      return _sweepWithOptionalSnapshot(
        url,
        name,
        entryGen,
        prefetchedCount:
            (countsByName != null && snapshotRevision != null)
            ? (countsByName[name] ?? 0)
            : null,
        snapshotRevision: snapshotRevision,
      );
    });
    final results = await Future.wait(futures);
    final allSucceeded = results.every(
      (r) => r.status != SweepStatus.failed && r.status != SweepStatus.cancelled,
    );
    if (!_isCancelled(entryGen) &&
        !jarLookupFailed &&
        !wvLookupFailed &&
        allSucceeded &&
        missingJarNames.isEmpty &&
        _storeRevision == startRevision) {
      final recordKey = await _resolveSweepAllScopeKey(uri, normalizedUrl);
      if (!_isCancelled(entryGen) && _storeRevision == startRevision) {
        _recordSweepAll(recordKey, entryGen, startRevision);
      }
    }
    return results;
  }

  /// 若当前站点在 jar 中不存在非根路径 Cookie，则可安全按 origin 记节流；
  /// 否则严格按规范 URL 隔离节流，避免不同路径互相跳过检查。
  Future<String> _resolveSweepAllScopeKey(Uri uri, String normalizedUrl) async {
    try {
      final all = await _jar.loadAllCanonicalCookies();
      final host = uri.host.toLowerCase();
      for (final cookie in all) {
        if (cookie.isExpired || cookie.value.isEmpty) continue;
        if (cookie.path.isEmpty || cookie.path == '/') continue;
        final domain = cookie.normalizedDomain ?? host;
        if (host == domain || (!cookie.hostOnly && host.endsWith('.$domain'))) {
          return normalizedUrl;
        }
      }
      return uri.origin;
    } catch (_) {
      return normalizedUrl;
    }
  }

  Future<SweepResult> _sweepWithOptionalSnapshot(
    String url,
    String name,
    _CookieSession entryGen, {
    int? prefetchedCount,
    int? snapshotRevision,
  }) async {
    try {
      return await _exclusive(
        name,
        () => _sweepInternal(
          url,
          name,
          SweepIntent.ensureUnique,
          entryGen,
          prefetchedCount: prefetchedCount,
          snapshotRevision: snapshotRevision,
        ),
      );
    } on CookieStoreReadTimeout catch (error) {
      return _handleReadTimeout(name, error);
    } on TimeoutException {
      return _handleLockTimeout(name);
    } catch (e, s) {
      debugPrint('[Sentinel] sweep $name @ $url failed: $e\n$s');
      return SweepResult(
        name: name,
        status: SweepStatus.failed,
        variantsBefore: 0,
        variantsAfter: 0,
        elapsed: Duration.zero,
      );
    }
  }

  /// 保留既有恢复入口，按名称锁核对并修复 jar 与 WV 的全部适用 Cookie。
  /// 同步时保留合法的不同路径作用域，cf_clearance 由现有验证流程管理。
  Future<NuclearResetResult> nuclearReset(String url) async {
    final watch = Stopwatch()..start();
    final entryGen = _session;
    try {
      await _jar.enforceAuthCookiePolicy(reason: 'nuclear_reset');
      final expected = await _jar.loadCanonicalCookiesForRequest(
        Uri.parse(url),
      );
      final stored = await _writer.getAllCookieInfos(url);
      final names = {
        ...expected.map((cookie) => cookie.name),
        ...stored.map((cookie) => cookie.name),
      };
      var success = true;
      for (final name in names) {
        if (_isCancelled(entryGen)) {
          return NuclearResetResult(success: false, elapsed: watch.elapsed);
        }
        final result = await _syncFromJar(url, name, entryGen);
        success =
            success &&
            result.status != SweepStatus.failed &&
            result.status != SweepStatus.cancelled;
      }
      return NuclearResetResult(success: success, elapsed: watch.elapsed);
    } catch (error) {
      return NuclearResetResult(
        success: false,
        elapsed: watch.elapsed,
        error: error,
      );
    }
  }

  /// 取消所有进行中的 sweep。
  ///
  /// 推进取消代次，旧任务在下个检查点退出，新任务使用新代次。
  Future<void> cancelAllSweeps() async {
    _cancellationGeneration++;
    _storeRevision++;
    _dirtySync.clear();
    _unresolvedAuthSyncTargets.clear();
    _lastSweptAt.clear();
    _lastSweepAll.clear();
    _notifyCancelListeners();
  }

  /// 该 name 最近 [within] 时长内是否 sweep 过。
  bool wasRecentlySwept(String name, {Duration within = _throttleWindow}) {
    final last = _lastSweptAt[name];
    if (last == null) return false;
    return DateTime.now().difference(last) < within;
  }

  /// 仅测试用：重置内部状态。
  @visibleForTesting
  void resetForTest() {
    _locks.clear();
    _lastSweptAt.clear();
    _lastSweepAll.clear();
    _consecutiveLockTimeouts.clear();
    _cancellationGeneration++;
    _storeRevision = 0;
    _notifyCancelListeners();
    _authBackSyncSuspendCount = 0;
    _authBackSyncWindowCount = 0;
    _authForwardSyncBlockedGeneration = null;
    writeTimeout = defaultWriteTimeout;
    drainTimeout = defaultDrainTimeout;
    _inFlightAuthWrites.clear();
    _pendingSync.clear();
    _dirtySync.clear();
    _activePendingSyncTargets.clear();
    _unresolvedAuthSyncTargets.clear();
  }

  // ---------------------------------------------------------------------------
  // 内部实现
  // ---------------------------------------------------------------------------

  Future<SweepResult> _sweepInternal(
    String url,
    String name,
    SweepIntent intent,
    _CookieSession entryGen, {
    int? prefetchedCount,
    int? snapshotRevision,
  }) async {
    final stopwatch = Stopwatch()..start();
    _eventController.add(SweepInvoked(url: url, name: name, intent: intent));
    CookieLogger.sweep(
      event: 'invoked',
      url: url,
      name: name,
      intent: intent.name,
      entryGeneration: entryGen.generation,
    );

    // CHECK 1: generation
    if (_isCancelled(entryGen)) {
      return _emitCancelled(url, name, entryGen, stopwatch);
    }

    final int variantsBefore;
    if (prefetchedCount != null &&
        snapshotRevision != null &&
        snapshotRevision == _storeRevision) {
      variantsBefore = prefetchedCount;
    } else {
      variantsBefore = await _writer.countCookiesByName(url, name);
    }
    if (_isCancelled(entryGen)) {
      return _emitCancelled(url, name, entryGen, stopwatch);
    }

    if (intent == SweepIntent.delete) {
      return await _sweepDelete(
        url: url,
        name: name,
        entryGen: entryGen,
        variantsBefore: variantsBefore,
        stopwatch: stopwatch,
      );
    }

    return await _sweepEnsureUnique(
      url: url,
      name: name,
      entryGen: entryGen,
      variantsBefore: variantsBefore,
      stopwatch: stopwatch,
    );
  }

  Future<SweepResult> _sweepDelete({
    required String url,
    required String name,
    required _CookieSession entryGen,
    required int variantsBefore,
    required Stopwatch stopwatch,
  }) async {
    if (variantsBefore == 0) {
      final result = SweepResult(
        name: name,
        status: SweepStatus.noop,
        variantsBefore: 0,
        variantsAfter: 0,
        elapsed: stopwatch.elapsed,
      );
      _eventController.add(SweepCompleted(result: result));
      CookieLogger.sweep(
        event: 'noop',
        url: url,
        name: name,
        intent: 'delete',
        variantsBefore: 0,
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
      return result;
    }

    final deleteOutcome = await _awaitTrackedDelete(
      url,
      name,
      entryGen,
      sweepIntent: SweepIntent.delete,
    );
    if (deleteOutcome.cancelled) {
      return _emitCancelled(url, name, entryGen, stopwatch);
    }
    if (deleteOutcome.timedOut) {
      return SweepResult(
        name: name,
        status: SweepStatus.failed,
        variantsBefore: variantsBefore,
        variantsAfter: variantsBefore,
        reason: 'delete_timeout',
        elapsed: stopwatch.elapsed,
      );
    }
    if (_isCancelled(entryGen)) {
      _scheduleReconcileAfterLateMutation(url, name);
      return _emitCancelled(url, name, entryGen, stopwatch);
    }

    final after = await _writer.countCookiesByName(url, name);
    if (_isCancelled(entryGen)) {
      return _emitCancelled(url, name, entryGen, stopwatch);
    }
    final acceptable = after == 0 || await _residualIsAcceptable(url, name, 0);
    if (_isCancelled(entryGen)) {
      return _emitCancelled(url, name, entryGen, stopwatch);
    }
    if (acceptable) {
      _markSweepSuccess(name);
      final result = SweepResult(
        name: name,
        status: SweepStatus.swept,
        variantsBefore: variantsBefore,
        variantsAfter: after,
        elapsed: stopwatch.elapsed,
      );
      _eventController.add(SweepCompleted(result: result));
      CookieLogger.sweep(
        event: 'swept',
        url: url,
        name: name,
        intent: 'delete',
        variantsBefore: variantsBefore,
        variantsAfter: after,
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
      return result;
    }

    return await _retryCookieSync(
      url,
      name,
      SweepIntent.delete,
      variantsBefore,
      stopwatch,
      entryGen,
    );
  }

  Future<SweepResult> _sweepEnsureUnique({
    required String url,
    required String name,
    required _CookieSession entryGen,
    required int variantsBefore,
    required Stopwatch stopwatch,
  }) async {
    // 认证 Cookie 正向回灌被暂停或阻断时，保留浏览器内现有变体，
    // 避免 sweepAll() 把 Jar 中滞后的旧 _t/_forum_session 覆写回浏览器。
    SweepResult skipped() {
      final result = SweepResult(
        name: name,
        status: SweepStatus.noop,
        variantsBefore: variantsBefore,
        variantsAfter: variantsBefore,
        elapsed: stopwatch.elapsed,
      );
      _eventController.add(SweepCompleted(result: result));
      return result;
    }

    if (_isAuthBackSyncBlocked(name)) return skipped();
    // 浏览器自身可能刚轮换单个认证 Cookie，唯一性清理不抢占其反向同步。
    // 客户端权威回写和页面就绪检查显式调用 syncFromJar。
    if (variantsBefore > 1 &&
        CookieJarService.authCookieNames.contains(name) &&
        await _jar.getCanonicalCookie(name) != null) {
      if (_isCancelled(entryGen)) {
        return _emitCancelled(url, name, entryGen, stopwatch);
      }
      return _syncFromJarLocked(url, name, entryGen);
    }
    if (variantsBefore <= 1) {
      _markSweepSuccess(name);
      final result = SweepResult(
        name: name,
        status: SweepStatus.noop,
        variantsBefore: variantsBefore,
        variantsAfter: variantsBefore,
        elapsed: stopwatch.elapsed,
      );
      _eventController.add(SweepCompleted(result: result));
      CookieLogger.sweep(
        event: 'noop',
        url: url,
        name: name,
        intent: 'ensureUnique',
        variantsBefore: variantsBefore,
        variantsAfter: variantsBefore,
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
      return result;
    }

    // CHECK 2: generation
    if (_isCancelled(entryGen)) {
      return _emitCancelled(url, name, entryGen, stopwatch);
    }

    // pick winner
    final allInfos = await _writer.getAllCookieInfos(url);
    if (_isCancelled(entryGen)) {
      return _emitCancelled(url, name, entryGen, stopwatch);
    }
    final variants = allInfos
        .where((c) => c.name == name)
        .toList(growable: false);
    // 同名 Cookie 可以合法属于不同 domain/path，按名称计数不能把它们
    // 当成重复项。认证 Cookie 继续使用站点唯一性的既有约束。
    final knownScopes = variants.every(
      (cookie) => cookie.domain != null && cookie.path != null,
    );
    final scopes = variants
        .map(
          (cookie) => (
            cookie.domain?.replaceFirst(RegExp(r'^\.'), '').toLowerCase(),
            cookie.path,
          ),
        )
        .toSet();
    if (!CookieJarService.authCookieNames.contains(name) &&
        knownScopes &&
        scopes.length == variants.length) {
      return SweepResult(
        name: name,
        status: SweepStatus.noop,
        variantsBefore: variantsBefore,
        variantsAfter: variants.length,
        elapsed: stopwatch.elapsed,
      );
    }
    final winnerResult = await _pickWinner(name, variants);

    // CHECK 3: generation (在副作用前)
    if (_isCancelled(entryGen)) {
      return _emitCancelled(url, name, entryGen, stopwatch);
    }

    // cf_clearance 单向流(WV→jar):WV 是它唯一的产地,app 绝不删除/重写
    // WV 里的 cf_clearance——删+重写会经 toSetCookieHeader 丢掉 Partitioned,
    // 在 WV 里造出一枚 CF 从未签发的非分区副本(双变体来源)。这里退化为
    // 只读:_pickWinner 已按 expiresDate 取最新那枚,只把它同步进 jar 供
    // native 使用,WV 一概不动(多变体交给 CF 自身与自然过期收敛)。
    if (name == 'cf_clearance') {
      if (winnerResult != null && winnerResult.source == 'webview') {
        await _syncWinnerToJar(url, winnerResult.cookieInfo);
        if (_isCancelled(entryGen)) {
          return _emitCancelled(url, name, entryGen, stopwatch);
        }
      }
      _markSweepSuccess(name);
      final result = SweepResult(
        name: name,
        status: SweepStatus.swept,
        variantsBefore: variantsBefore,
        variantsAfter: variantsBefore,
        winnerSource: winnerResult?.source,
        elapsed: stopwatch.elapsed,
      );
      _eventController.add(SweepCompleted(result: result));
      CookieLogger.sweep(
        event: 'swept',
        url: url,
        name: name,
        intent: 'ensureUnique',
        variantsBefore: variantsBefore,
        variantsAfter: variantsBefore,
        winnerSource: winnerResult?.source,
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
      return result;
    }

    final deleteOutcome = await _awaitTrackedDelete(
      url,
      name,
      entryGen,
      sweepIntent: SweepIntent.ensureUnique,
    );
    if (deleteOutcome.cancelled) {
      return _emitCancelled(url, name, entryGen, stopwatch);
    }
    if (deleteOutcome.timedOut) {
      return SweepResult(
        name: name,
        status: SweepStatus.failed,
        variantsBefore: variantsBefore,
        variantsAfter: variantsBefore,
        reason: 'delete_timeout',
        elapsed: stopwatch.elapsed,
      );
    }
    if (_isCancelled(entryGen)) {
      _scheduleReconcileAfterLateMutation(url, name);
      return _emitCancelled(url, name, entryGen, stopwatch);
    }
    if (deleteOutcome.skipped) return skipped();
    final newest = await _jar.getCanonicalCookie(name);
    if (_isCancelled(entryGen)) {
      _scheduleReconcileAfterLateMutation(url, name);
      return _emitCancelled(url, name, entryGen, stopwatch);
    }
    if (_isAuthBackSyncBlocked(name)) return skipped();
    if (newest?.toSetCookieHeader() !=
        winnerResult?.canonical?.toSetCookieHeader()) {
      return _syncFromJarLocked(url, name, entryGen);
    }
    if (winnerResult?.source == 'jar') {
      return _syncFromJarLocked(url, name, entryGen);
    }
    if (winnerResult != null) {
      final writeFuture = _writeWinnerToWebView(url, winnerResult);
      // 仅当会话已切换或 sweep 被取消时才在迟到写后按当前 Jar 纠正，
      // 避免同会话内去重选中的 WebView 新值被尚未落库的空 Jar 误删。
      final trackedWrite = writeFuture.then<void>(
        (_) {
          if (_isCancelled(entryGen)) {
            _scheduleReconcileAfterLateMutation(url, name);
          }
        },
        onError: (Object _) {},
      );
      _trackInFlightAuthMutation(name, trackedWrite);
      final writeOutcome = await _awaitOpWithCancelAndTimeout(
        writeFuture,
        entryCancellation: entryGen.cancellation,
      );
      if (writeOutcome.cancelled) {
        return _emitCancelled(url, name, entryGen, stopwatch);
      }
      if (writeOutcome.hasError) {
        Error.throwWithStackTrace(writeOutcome.error!, writeOutcome.stackTrace!);
      }
      if (_isCancelled(entryGen)) {
        _scheduleReconcileAfterLateMutation(url, name);
        return _emitCancelled(url, name, entryGen, stopwatch);
      }
    }

    final after = await _writer.countCookiesByName(url, name);
    if (_isCancelled(entryGen)) {
      return _emitCancelled(url, name, entryGen, stopwatch);
    }
    final acceptable = after <= 1 || await _residualIsAcceptable(url, name, 1);
    if (_isCancelled(entryGen)) {
      return _emitCancelled(url, name, entryGen, stopwatch);
    }
    if (_isAuthBackSyncBlocked(name)) return skipped();
    if (acceptable) {
      _markSweepSuccess(name);

      // 反向同步 jar（仅当 winner 来自 webview，避免覆写 jar 的最新值）
      if (winnerResult != null && winnerResult.source == 'webview') {
        await _syncWinnerToJar(url, winnerResult.cookieInfo);
        if (_isCancelled(entryGen)) {
          return _emitCancelled(url, name, entryGen, stopwatch);
        }
      }

      final result = SweepResult(
        name: name,
        status: SweepStatus.swept,
        variantsBefore: variantsBefore,
        variantsAfter: after,
        winnerSource: winnerResult?.source,
        elapsed: stopwatch.elapsed,
      );
      _eventController.add(SweepCompleted(result: result));
      CookieLogger.sweep(
        event: 'swept',
        url: url,
        name: name,
        intent: 'ensureUnique',
        variantsBefore: variantsBefore,
        variantsAfter: after,
        winnerSource: winnerResult?.source,
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
      return result;
    }

    return await _retryCookieSync(
      url,
      name,
      SweepIntent.ensureUnique,
      variantsBefore,
      stopwatch,
      entryGen,
    );
  }

  /// 会被 CF 设为 Partitioned(CHIPS)的 cookie 名单:分区那份在 Android WebView
  /// 删不掉(Chromium partition-key bug)、又是合法的跨站共存,不应被当"重复"反复清。
  static const _chipsCookieNames = {'cf_clearance'};

  /// 删除/去重后仍有残留时,判断是否为"可接受的不可删残留"(CHIPS 分区)。
  /// 是则视为成功,停止 sweep_failed 与 nuclear reset 空转——不删除、不影响功能,
  /// 分区那份本就是 CF Turnstile 需要的合法 cookie。
  Future<bool> _residualIsAcceptable(
    String url,
    String name,
    int expectedMaxAfter,
  ) async {
    if (!_chipsCookieNames.contains(name)) return false;
    final variants = (await _writer.getAllCookieInfos(url))
        .where((c) => c.name == name)
        .toList(growable: false);
    if (variants.isEmpty) return true;
    final partitioned = variants.where((c) => c.isPartitioned == true).length;
    final nonPartitioned = variants.length - partitioned;
    // ① 精确(WebView 提供 Partitioned 属性时):分区那份豁免,非分区变体已达标 → 接受。
    final acceptByPartition = nonPartitioned <= expectedMaxAfter;
    // ② 兜底(WebView 未给 Partitioned 属性时):残留全部同值,视为同一 clearance 的
    //    不可删副本(CHIPS 分区 / CF 未轮换)→ 接受。覆盖 getCookieInfo 不带属性的设备。
    final firstVal = variants.first.value;
    final acceptBySameValue = variants.every((c) => c.value == firstVal);
    final accepted = acceptByPartition || acceptBySameValue;
    if (accepted) {
      debugPrint(
        '[Sentinel] residual $name accepted: total=${variants.length} '
        'partitioned=$partitioned nonPartitioned=$nonPartitioned '
        'byPartition=$acceptByPartition bySameValue=$acceptBySameValue',
      );
    }
    return accepted;
  }

  /// 执行删除：穷举 (domain, path) 组合。
  Future<int?> _executeDelete(
    String url,
    String name,
    bool Function() mayDelete,
  ) async {
    final uri = Uri.parse(url);
    final host = uri.host.toLowerCase();

    final domainCandidates = <String?>{null, host, '.$host'};
    final reg = _registrableDomain(host);
    if (reg != null && reg != host) {
      domainCandidates.add(reg);
      domainCandidates.add('.$reg');
    }

    final pathCandidates = <String>{_pathDefault};
    try {
      final jarCookies = await _jar.loadCanonicalCookiesForRequest(uri);
      for (final c in jarCookies.where((c) => c.name == name)) {
        if (c.path.isNotEmpty) pathCandidates.add(c.path);
      }
    } catch (e) {
      debugPrint('[Sentinel] _executeDelete jar lookup failed: $e');
    }

    // 读取路径期间可能发生取消、超时或认证阻断，只在真正派发原生删除前授权。
    if (!mayDelete()) return null;
    _storeRevision++;
    try {
      return await _writer.nukeAllVariants(
        url: url,
        name: name,
        domainCandidates: domainCandidates.toList(growable: false),
        pathCandidates: pathCandidates.toList(growable: false),
      );
    } finally {
      _storeRevision++;
    }
  }

  /// 从 host 提取 registrable domain（简化版：取最后两段）。
  ///
  /// 不处理多级公共后缀（如 .co.uk），项目实际场景为 linux.do / connect.linux.do
  /// 这种 2 级域，简化够用。
  String? _registrableDomain(String host) {
    final parts = host.split('.');
    if (parts.length < 2) return null;
    if (parts.length == 2) return host;
    return parts.sublist(parts.length - 2).join('.');
  }

  /// 从多个变体中选择 winner。
  ///
  /// 规则按优先级:
  /// 1. 与 jar.canonical value 一致 **且** variants 数 == 1 → 胜
  ///    (已唯一,认定 jar 是 source of truth)
  /// 1b. 与 jar.canonical 一致 **且** variants > 1 →
  ///    **winner 选非 jar match 的那条**, 因为 variants > 1 通常意味着
  ///    WV 自己又写了新 cookie (CF 旋转 cf_clearance / 服务器更新 session),
  ///    jar canonical 是滞后的旧值。强行用 jar 覆盖会把 WV 新 cookie 抹掉,
  ///    在 CF 验证场景下会形成 "challenge → 拿新 token → sweep 抹掉 → 又 challenge"
  ///    循环 bug。
  /// 2. value 非空 > 空
  /// 3. 未过期 > 已过期
  /// 4. host-only > domain cookie (字段可用时)
  /// 5. expires 更远 > 更近 (= 更新的 cookie 通常 expires 更远)
  /// 6. value 更长 > 更短
  ///
  /// Android 旧设备字段缺失时自动降级 (只剩 1/2/6 三条规则可用)。
  Future<_WinnerInfo?> _pickWinner(
    String name,
    List<CookieFullInfo> variants,
  ) async {
    if (name == '_t') {
      final now = DateTime.now().millisecondsSinceEpoch;
      variants = variants.where((cookie) {
        final expires = cookie.expiresMillis;
        return expires == null || expires > now;
      }).toList();
    }
    if (variants.isEmpty) return null;

    CanonicalCookie? jarCookie;
    try {
      jarCookie = await _jar.getCanonicalCookie(name);
    } catch (e) {
      debugPrint('[Sentinel] _pickWinner jar lookup failed: $e');
    }

    if (jarCookie != null && jarCookie.value.isNotEmpty) {
      final jarValue = jarCookie.value;
      final jarValueDecoded = CookieValueCodec.decode(jarValue);
      final jarMatch = variants.firstWhereOrNull(
        (v) => v.value == jarValue || v.value == jarValueDecoded,
      );

      // Auth cookies are server-authoritative. A WebView snapshot can contain
      // stale host/domain variants, so never pick a non-jar value merely
      // because it differs from the jar value.
      if (CookieJarService.authCookieNames.contains(name)) {
        return _WinnerInfo(
          cookieInfo:
              jarMatch ?? CookieFullInfo(name: name, value: jarCookie.value),
          source: 'jar',
          canonical: jarCookie,
        );
      }

      if (jarMatch != null) {
        // 规则 1: 唯一且与 jar 一致, 直接用 jar canonical
        if (variants.length == 1) {
          return _WinnerInfo(
            cookieInfo: jarMatch,
            source: 'jar',
            canonical: jarCookie,
          );
        }

        // 规则 1b: variants > 1, jar 是滞后旧值, winner 选非 jar match
        // 在剩余 variants 里走规则 2-6 选最优。
        // 关键: 仍带上 canonical, 让 _writeWinnerToWebView 用 canonical
        // 提供 domain/path/sameSite 等元字段, value 用新的 — 这样在 Android
        // (getAllCookieInfos 返回字段全 null) 上也能写出准确 Set-Cookie。
        final others = variants
            .where((v) => v.value != jarValue && v.value != jarValueDecoded)
            .toList(growable: false);
        if (others.isNotEmpty) {
          final sorted = [...others];
          sorted.sort((a, b) => _compareCookieVariants(a, b));
          return _WinnerInfo(
            cookieInfo: sorted.first,
            source: 'webview',
            canonical: jarCookie,
          );
        }
        // 所有 variants 都 == jar value (理论上不该出现,因为是 4-tuple 共存)
        return _WinnerInfo(
          cookieInfo: jarMatch,
          source: 'jar',
          canonical: jarCookie,
        );
      }
    }

    // 规则 2-6
    final sorted = [...variants];
    sorted.sort((a, b) => _compareCookieVariants(a, b));
    return _WinnerInfo(cookieInfo: sorted.first, source: 'webview');
  }

  /// 比较两个变体，返回负值表示 a 更优。
  int _compareCookieVariants(CookieFullInfo a, CookieFullInfo b) {
    // 2. value 非空 > 空
    final aEmpty = a.value.isEmpty;
    final bEmpty = b.value.isEmpty;
    if (aEmpty != bEmpty) return aEmpty ? 1 : -1;

    // 3. 未过期 > 已过期
    final now = DateTime.now().millisecondsSinceEpoch;
    final aExpired = a.expiresMillis != null && a.expiresMillis! < now;
    final bExpired = b.expiresMillis != null && b.expiresMillis! < now;
    if (aExpired != bExpired) return aExpired ? 1 : -1;

    // 4. host-only > domain cookie（字段可用时才比较）
    if (a.domain != null && b.domain != null) {
      if (a.isHostOnly != b.isHostOnly) return a.isHostOnly ? -1 : 1;
    }

    // 5. expires 更远 > 更近
    final aExp = a.expiresMillis ?? 0;
    final bExp = b.expiresMillis ?? 0;
    if (aExp != bExp) return bExp.compareTo(aExp);

    // 6. value 更长 > 更短
    return b.value.length.compareTo(a.value.length);
  }

  /// 将 winner 重写到 WV。
  ///
  /// 三种场景:
  /// - winner.source='jar', canonical 非 null: 直接用 jar canonical
  ///   (WV 中 value 已经 == jar, 写回保持一致)
  /// - winner.source='webview', canonical 非 null (规则 1b 场景):
  ///   jar 是滞后旧值, WV 有更新的 value, 用 canonical 提供 domain/path/
  ///   sameSite 等元字段, value 用 winner 的新值 (在 Android 上 winner 字段
  ///   全 null 时这是唯一的字段来源)
  /// - winner.source='webview', canonical 为 null: 完全用 winner 字段
  ///   fallback (Apple 平台字段可靠, Android 上会丢字段)
  Future<void> _writeWinnerToWebView(
    String url,
    _WinnerInfo winnerResult,
  ) async {
    final canonical = winnerResult.canonical;
    if (canonical != null) {
      final winnerValue = winnerResult.cookieInfo.value;
      // 如果 winner value 跟 canonical 一致 (source='jar'), 直接用 canonical
      // 否则 (source='webview' 规则 1b), 用 canonical 元字段 + winner 新 value
      final cookieToWrite = winnerValue == canonical.value
          ? canonical
          : canonical.copyWith(value: winnerValue);
      _storeRevision++;
      try {
        await _writer.setRawCookie(
          url,
          cookieToWrite.toSetCookieHeader(),
          writeSharedStorage: cookieToWrite.name != 'cf_clearance',
        );
      } finally {
        _storeRevision++;
      }
      return;
    }

    final winner = winnerResult.cookieInfo;
    final uri = Uri.parse(url);
    final attrs = <String>['${winner.name}=${winner.value}'];
    // winner.domain 非空且不等于 host (去 dot 后), 视为 domain cookie, 保留 Domain
    final winnerDomain = winner.domain;
    if (winnerDomain != null && winnerDomain.isNotEmpty) {
      final normalizedWinnerDomain =
          (winnerDomain.startsWith('.')
                  ? winnerDomain.substring(1)
                  : winnerDomain)
              .toLowerCase();
      final host = uri.host.toLowerCase();
      if (normalizedWinnerDomain != host) {
        attrs.add('Domain=$winnerDomain');
      }
    }
    attrs.add('Path=${winner.path ?? _pathDefault}');
    if (uri.scheme == 'https' || (winner.isSecure ?? true)) {
      attrs.add('Secure');
    }
    if (winner.isHttpOnly ?? true) {
      attrs.add('HttpOnly');
    }
    if (winner.expiresMillis != null) {
      final date = DateTime.fromMillisecondsSinceEpoch(
        winner.expiresMillis!,
        isUtc: true,
      );
      attrs.add('Expires=${_formatHttpDate(date)}');
    }
    // 保留 SameSite — 关键: CF 验证 cookie (cf_clearance) 通常是
    // SameSite=None; Secure 用于 third-party iframe (CF Turnstile widget),
    // 丢字段会导致 iframe 上下文不发送 cookie, CF 验证失败循环。
    final sameSite = winner.sameSite;
    if (sameSite != null && sameSite.isNotEmpty) {
      attrs.add('SameSite=$sameSite');
    }
    _storeRevision++;
    try {
      await _writer.setRawCookie(
        url,
        attrs.join('; '),
        writeSharedStorage: winner.name != 'cf_clearance',
      );
    } finally {
      _storeRevision++;
    }
  }

  /// 反向同步 winner 到 jar（路径 B 场景）。
  ///
  /// 跟随 winner 自身 domain 字段写入 jar:
  /// - winner.domain 非空且 ≠ host (去 dot 后): 视为 domain cookie, 透传 domain
  /// - 否则: host-only (不传 domain)
  ///
  /// 这样下次 Priming 从 jar 重灌时,会跟服务器实际 4-tuple 一致,
  /// 与 WV 网络层重写同名 cookie 时覆盖而非共存。
  /// 仅测试用：直接走「winner 反向同步到 jar」这一步。
  @visibleForTesting
  Future<void> syncWinnerToJarForTest(String url, CookieFullInfo winner) =>
      _syncWinnerToJar(url, winner);

  Future<void> _syncWinnerToJar(String url, CookieFullInfo winner) async {
    try {
      final uri = Uri.parse(url);
      final host = uri.host.toLowerCase();
      final isAuthCookie = CookieJarService.hostOnlyCookieNames.contains(
        winner.name,
      );
      String? domainToWrite;
      final winnerDomain = winner.domain;
      if (!isAuthCookie && winnerDomain != null && winnerDomain.isNotEmpty) {
        final normalized =
            (winnerDomain.startsWith('.')
                    ? winnerDomain.substring(1)
                    : winnerDomain)
                .toLowerCase();
        if (normalized != host) {
          domainToWrite = winnerDomain;
        }
      }

      var expires = winner.expiresMillis != null
          ? DateTime.fromMillisecondsSinceEpoch(
              winner.expiresMillis!,
              isUtc: true,
            )
          : null;
      // 选优到回写之间凭证也可能到期，只有缺失过期时间时才允许补齐。
      if (winner.name == '_t') {
        if (expires != null && !expires.isAfter(DateTime.now())) return;
        final session = _session;
        expires = await _jar.resolveSessionTokenExpiryFor(expires);
        if (_isCancelled(session) || _isAuthBackSyncBlocked(winner.name)) return;
      }
      await _jar.setCookie(
        winner.name,
        winner.value,
        url: url,
        domain: domainToWrite,
        path: isAuthCookie ? _pathDefault : winner.path ?? _pathDefault,
        expires: expires,
        secure: winner.isSecure ?? true,
        httpOnly: isAuthCookie ? true : winner.isHttpOnly ?? true,
        trusted: isAuthCookie,
      );
    } catch (e) {
      debugPrint('[Sentinel] _syncWinnerToJar failed: $e');
    }
  }

  /// 单名称校验失败时重新处理该名称，避免持锁期间触发跨名称重置。
  Future<SweepResult> _retryCookieSync(
    String url,
    String name,
    SweepIntent intent,
    int variantsBefore,
    Stopwatch stopwatch,
    _CookieSession entryGen,
  ) async {
    if (_isCancelled(entryGen)) {
      return _emitCancelled(url, name, entryGen, stopwatch);
    }
    CookieLogger.sweep(
      event: 'retry',
      url: url,
      name: name,
      intent: intent.name,
      reason: 'native verification mismatch',
    );
    late final SweepStatus status;
    late final int after;
    if (intent == SweepIntent.delete) {
      final deleteOutcome = await _awaitTrackedDelete(
        url,
        name,
        entryGen,
        sweepIntent: SweepIntent.delete,
      );
      if (deleteOutcome.cancelled) {
        return _emitCancelled(url, name, entryGen, stopwatch);
      }
      if (deleteOutcome.timedOut) {
        return SweepResult(
          name: name,
          status: SweepStatus.failed,
          variantsBefore: variantsBefore,
          variantsAfter: variantsBefore,
          reason: 'delete_timeout',
          elapsed: stopwatch.elapsed,
        );
      }
      if (_isCancelled(entryGen)) {
        _scheduleReconcileAfterLateMutation(url, name);
        return _emitCancelled(url, name, entryGen, stopwatch);
      }
      after = await _writer.countCookiesByName(url, name);
      if (_isCancelled(entryGen)) {
        return _emitCancelled(url, name, entryGen, stopwatch);
      }
      status = after == 0 || await _residualIsAcceptable(url, name, 0)
          ? SweepStatus.swept
          : SweepStatus.failed;
    } else {
      final result = await _syncFromJarLocked(url, name, entryGen);
      after = result.variantsAfter;
      status = result.status;
    }
    if (_isCancelled(entryGen)) {
      return _emitCancelled(url, name, entryGen, stopwatch);
    }
    final result = SweepResult(
      name: name,
      status: status,
      variantsBefore: variantsBefore,
      variantsAfter: after,
      elapsed: stopwatch.elapsed,
    );
    _eventController.add(SweepCompleted(result: result));
    CookieLogger.sweep(
      event: status.name,
      url: url,
      name: name,
      intent: intent.name,
      variantsBefore: variantsBefore,
      variantsAfter: after,
      elapsedMs: stopwatch.elapsedMilliseconds,
      reason: 'single-cookie retry',
    );
    return result;
  }

  /// 会话或取消代次变化时，旧操作不能继续修改存储。
  bool _isCancelled(_CookieSession entryGen) =>
      _cancellationGeneration != entryGen.cancellation ||
      !_auth.isValid(entryGen.generation);

  SweepResult _emitCancelled(
    String url,
    String name,
    _CookieSession entryGen,
    Stopwatch stopwatch,
  ) {
    final cur = _auth.generation;
    _eventController.add(
      SweepCancelled(
        url: url,
        name: name,
        entryGeneration: entryGen.generation,
        currentGeneration: cur,
      ),
    );
    CookieLogger.sweep(
      event: 'cancelled',
      url: url,
      name: name,
      entryGeneration: entryGen.generation,
      currentGeneration: cur,
      elapsedMs: stopwatch.elapsedMilliseconds,
    );
    return SweepResult(
      name: name,
      status: SweepStatus.cancelled,
      variantsBefore: 0,
      variantsAfter: 0,
      elapsed: stopwatch.elapsed,
    );
  }

  void _markSweepSuccess(String name) {
    _lastSweptAt[name] = DateTime.now();
    _consecutiveLockTimeouts.remove(name);
  }

  SweepResult _handleLockTimeout(String name) {
    final cur = (_consecutiveLockTimeouts[name] ?? 0) + 1;
    _consecutiveLockTimeouts[name] = cur;
    debugPrint(
      '[Sentinel] lock timeout for $name (consecutive=$cur, '
      'max=$_maxConsecutiveLockTimeouts)',
    );
    CookieLogger.lockTimeout(name: name, consecutiveCount: cur);
    return SweepResult(
      name: name,
      status: SweepStatus.failed,
      variantsBefore: 0,
      variantsAfter: 0,
      elapsed: _lockTimeout,
    );
  }

  SweepResult _handleReadTimeout(String name, CookieStoreReadTimeout error) {
    // RawCookieWriter has already logged the read failure. It is not lock
    // contention and must not increment the consecutive lock-timeout counter.
    return SweepResult(
      name: name,
      status: SweepStatus.failed,
      variantsBefore: 0,
      variantsAfter: 0,
      elapsed: error.duration ?? Duration.zero,
    );
  }

  /// RFC 1123 HTTP-date 格式。
  String _formatHttpDate(DateTime date) {
    const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final utc = date.toUtc();
    return '${weekdays[utc.weekday - 1]}, '
        '${utc.day.toString().padLeft(2, '0')} '
        '${months[utc.month - 1]} '
        '${utc.year} '
        '${utc.hour.toString().padLeft(2, '0')}:'
        '${utc.minute.toString().padLeft(2, '0')}:'
        '${utc.second.toString().padLeft(2, '0')} GMT';
  }
}

/// sweep 意图。
enum SweepIntent {
  /// 保证唯一：清掉多变体，保留一个 winner。
  ensureUnique,

  /// 删除：清掉所有变体，不重写。
  ///
  /// 服务器下发 `value=del` / 空值 / 已过期时使用。
  delete,
}

/// sweep 结果状态。
enum SweepStatus {
  /// 无需操作（variants 已满足前置条件）。
  noop,

  /// 已执行清理。
  swept,

  /// 升级为 Nuclear Reset。
  nuclearReset,

  /// 操作失败。
  failed,

  /// 因 `AuthSession.generation` 不匹配或外部取消而退出。
  cancelled,
}

/// sweep 操作结果。
class SweepResult {
  SweepResult({
    required this.name,
    required this.status,
    required this.variantsBefore,
    required this.variantsAfter,
    this.winnerSource,
    this.reason,
    required this.elapsed,
  });

  final String name;
  final SweepStatus status;
  final int variantsBefore;

  /// 对齐后的数量。普通业务 Cookie 可在不同 domain/path 合法共存。
  final int variantsAfter;

  /// winner 来源：'jar' / 'webview' / null。
  final String? winnerSource;

  /// 失败诊断摘要（不含 Cookie 值）。
  final String? reason;

  final Duration elapsed;

  @override
  String toString() {
    return 'SweepResult(name=$name, status=$status, '
        'before=$variantsBefore, after=$variantsAfter, '
        'winner=$winnerSource'
        '${reason != null ? ', reason=$reason' : ''}, '
        'elapsed=${elapsed.inMilliseconds}ms)';
  }
}

/// Nuclear Reset 操作结果。
class NuclearResetResult {
  NuclearResetResult({
    required this.success,
    required this.elapsed,
    this.primingDuration,
    this.error,
  });

  final bool success;
  final Duration elapsed;
  final Duration? primingDuration;
  final Object? error;
}

/// Sentinel 事件基类。
sealed class SweepEvent {
  const SweepEvent();
}

/// sweep 入口事件。
class SweepInvoked extends SweepEvent {
  const SweepInvoked({
    required this.url,
    required this.name,
    required this.intent,
  });
  final String url;
  final String name;
  final SweepIntent intent;
}

/// sweep 完成事件。
class SweepCompleted extends SweepEvent {
  const SweepCompleted({required this.result});
  final SweepResult result;
}

/// sweep 因 generation 不匹配取消事件。
class SweepCancelled extends SweepEvent {
  const SweepCancelled({
    required this.url,
    required this.name,
    required this.entryGeneration,
    required this.currentGeneration,
  });
  final String url;
  final String name;
  final int entryGeneration;
  final int currentGeneration;
}

/// sweep 失败时抛出。
class CookieSweepException implements Exception {
  CookieSweepException(this.message, [this.cause]);
  final String message;
  final Object? cause;

  @override
  String toString() =>
      'CookieSweepException: $message'
      '${cause != null ? ' (caused by $cause)' : ''}';
}

/// 内部：winner 信息（cookie + 来源 + 可选的 jar canonical 引用）。
///
/// [canonical] 仅在 winner 来源于 jar（source='jar'）时可用,作为
/// 写回 WV 时的规范化 source of truth(完整的 hostOnly/Domain/SameSite
/// 等字段)。winner 来自 WV 时为 null,fallback 到 [cookieInfo]。
class _WinnerInfo {
  _WinnerInfo({required this.cookieInfo, required this.source, this.canonical});
  final CookieFullInfo cookieInfo;
  final String source;
  final CanonicalCookie? canonical;
}
