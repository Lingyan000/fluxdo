import 'dart:async';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../constants.dart';
import 'auth_session.dart';
import 'app_logger.dart';
import 'cf_challenge_logger.dart';
import 'cf_challenge_service.dart';
import 'cf_clearance_refresh_service.dart';
import 'connectivity_service.dart';
import 'discourse/discourse_service.dart';
import 'log/log_writer.dart';
import 'network/adapters/adapter_log_metadata.dart';
import 'network/adapters/platform_adapter.dart';
import 'network/adapters/webview_http_adapter.dart';
import 'network/cookie/cookie_jar_service.dart';
import 'network/cookie/webview_cookie_priming.dart';
import 'network/deadline_dio.dart';
import 'network/exceptions/api_exception.dart';
import 'network/webview/webview_adapter_settings_service.dart';
import 'preloaded_data_service.dart';
import 'webview_session_cookie_refresh_service.dart';
import 'windows_webview_environment_service.dart';

enum BrowserTrustPreloadPath { native, webView }

/// 启动预加载当前所处阶段，供启动页展示等待状态。
enum BrowserTrustPreloadStage {
  /// 通过应用网络栈加载首页数据
  native,

  /// 兼容模式通过 WebView 适配器拉取首页数据
  webView,

  /// WebView 通道超时/不可用，回退原生直连
  fallback,
}

/// 一轮同步只有一个等待预算，迟到完成也不会改变已发布的超时结果。
@visibleForTesting
class BrowserTrustRequestGate {
  BrowserTrustRequestGate({
    required Duration timeout,
    required bool Function() onTimeout,
  }) {
    future = _ready.future.timeout(timeout, onTimeout: onTimeout);
  }

  final Completer<bool> _ready = Completer<bool>();
  late final Future<bool> future;
  bool get isCompleted => _ready.isCompleted;

  void complete(bool ready) {
    if (!_ready.isCompleted) _ready.complete(ready);
  }
}

/// 浏览器信任编排器。
///
/// 负责启动/恢复阶段的浏览器态准备，避免 WebView priming、session bootstrap、
/// cf_clearance 维护、预加载请求在 main / widget 中散落。
class BrowserTrustCoordinator {
  BrowserTrustCoordinator._();
  static final BrowserTrustCoordinator instance = BrowserTrustCoordinator._();

  static const Duration _requestClearanceMinTtl = Duration(seconds: 30);
  static const Duration _backgroundPauseDelay = Duration(seconds: 8);
  static const Duration _requestGateTimeout = Duration(seconds: 6);
  static const Duration _diagnosticBackgroundPauseDelay = Duration(seconds: 60);
  static const Duration _defaultCompatPreloadSettleDelay = Duration(
    milliseconds: 800,
  );

  /// 兼容模式下预加载完成后推迟拉起后台独占会话同步的窗口，让首屏必需的
  /// 共享 WebView 请求先拿到租约，不被后台指纹上报抢占排在前面。
  @visibleForTesting
  Duration compatPreloadSettleDelayForTest = _defaultCompatPreloadSettleDelay;

  final CookieJarService _jar = CookieJarService();
  final PreloadedDataService _preload = PreloadedDataService();

  Future<void>? _activePreload;

  /// 预加载进行中的阶段；空闲（未开始或已结束）时为 null。
  final ValueNotifier<BrowserTrustPreloadStage?> preloadStage =
      ValueNotifier<BrowserTrustPreloadStage?>(null);
  Future<bool>? _activeBrowserTrust;
  Future<bool>? _activeBrowserTrustGate;
  Future<void>? _activeStartupPriming;
  Timer? _backgroundPauseTimer;
  String? _pendingClearanceRefreshReason;

  /// 导航 context,供 bootstrap 被 CF 挡下时主动发起 CF 验证(showManualVerify)。
  BuildContext? _navigatorContext;

  /// 会话同步最近一次收到 CF 拒绝的时刻，供首批业务请求的信任检查使用。
  DateTime? _lastClearanceRejectedAt;
  static const Duration _clearanceRejectionTtl = Duration(minutes: 2);

  /// 最近是否被服务端以 CF 拒绝过(带自动过期清理)。
  bool get _clearanceRecentlyRejected {
    final at = _lastClearanceRejectedAt;
    if (at == null) return false;
    if (DateTime.now().difference(at) >= _clearanceRejectionTtl) {
      _lastClearanceRejectedAt = null;
      return false;
    }
    return true;
  }

  BrowserTrustPreloadPath? _lastPreloadPath;

  BrowserTrustPreloadPath? get lastPreloadPath => _lastPreloadPath;

  void setNavigatorContext(BuildContext context) {
    _navigatorContext = context;
    DiscourseService().setNavigatorContext(context);
    _preload.setNavigatorContext(context);
  }

  @visibleForTesting
  Future<void>? get activeStartupPrimingForTesting => _activeStartupPriming;

  /// 启动期轻量准备：只做 cookie priming，不加载首页，不阻塞 runApp。
  void prepareStartup({String reason = 'startup'}) {
    Future<void>? self;
    Future<void> run() async {
      try {
        await _primeWebViewCookies(reason: reason);
      } catch (e) {
        _log('startup priming failed: $e', level: 'warning');
      } finally {
        if (identical(_activeStartupPriming, self)) {
          _activeStartupPriming = null;
        }
      }
    }

    final future = run();
    self = future;
    _activeStartupPriming = future;
    unawaited(future);
  }

  void pauseForBackground() {
    _backgroundPauseTimer?.cancel();
    final delay = CfChallengeLogger.isEnabled
        ? _diagnosticBackgroundPauseDelay
        : _backgroundPauseDelay;
    _log('schedule cf_clearance refresh pause: delay=${delay.inSeconds}s');
    _backgroundPauseTimer = Timer(delay, () {
      _backgroundPauseTimer = null;
      _log('execute delayed cf_clearance refresh pause');
      CfClearanceRefreshService().pause();
    });
  }

  /// 前台恢复：恢复 cf_clearance 维护，并在后台补一次浏览器 session bootstrap。
  void resumeFromBackground({String reason = 'resume', bool force = false}) {
    final hadPendingPause = _backgroundPauseTimer != null;
    _backgroundPauseTimer?.cancel();
    _backgroundPauseTimer = null;
    if (hadPendingPause) {
      _log('cancel scheduled cf_clearance refresh pause: reason=$reason');
    }
    if (!CfChallengeService().isVerifying &&
        !CfChallengeService().inProgressNotifier.value) {
      CfClearanceRefreshService().resume();
    }
    unawaited(
      ensureBrowserTrust(reason: reason, force: force).catchError((Object e) {
        _log('resume browser trust failed: $e', level: 'warning');
        return false;
      }),
    );
  }

  /// 首页默认通过应用网络栈请求。兼容模式通过 WebView 适配器拉取首页 HTML。
  Future<void> ensurePreloaded({String reason = 'unknown'}) {
    if (_preload.isLoaded) return Future.value();

    final active = _activePreload;
    if (active != null) {
      _log('reuse active preload: reason=$reason');
      return active;
    }

    // 先登记本轮请求，阶段通知触发的调用也能复用它。
    final preload = Completer<void>();
    _activePreload = preload.future;
    preload.complete(
      _ensurePreloadedInternal(reason: reason).whenComplete(() {
        _activePreload = null;
        preloadStage.value = null;
      }),
    );
    return preload.future;
  }

  Future<bool> ensureBrowserTrust({
    String reason = 'unknown',
    bool force = false,
  }) {
    if (!force) {
      final active = _activeBrowserTrust;
      if (active != null) return active;
    }

    final gateCompleter = BrowserTrustRequestGate(
      timeout: _requestGateTimeout,
      onTimeout: () {
        _log(
          'browser trust request gate expired reason=$reason',
          level: 'warning',
        );
        return false;
      },
    );
    late final Future<bool> gateFuture;
    gateFuture = gateCompleter.future.whenComplete(() {
      if (identical(_activeBrowserTrustGate, gateFuture)) {
        _activeBrowserTrustGate = null;
      }
    });

    late final Future<bool> future;
    future =
        _ensureBrowserTrustInternal(
          reason: reason,
          requestGate: gateCompleter,
          forceSessionSync: force,
        ).whenComplete(() {
          _completeRequestGate(gateCompleter, false);
          if (_pendingClearanceRefreshReason != null) {
            _flushPendingClearanceRefresh(reason: 'browser_trust_settled');
          }
          if (identical(_activeBrowserTrust, future)) {
            _activeBrowserTrust = null;
          }
        });
    _activeBrowserTrustGate = gateFuture;
    _activeBrowserTrust = future;
    return future;
  }

  /// 仅等待当前已经在跑的浏览器信任同步，不主动创建新的 WebView。
  ///
  /// 用于启动/恢复后的首波业务请求：UI 可以先进入首页，但这些请求如果
  /// 抢在 WebView session bootstrap / cf_clearance 同步之前发出，容易把
  /// 本来可恢复的状态打成 403。等待是有上限的，超时后仍放行。
  Future<bool?> waitForActiveBrowserTrust({
    String reason = 'unknown',
    Duration timeout = _requestGateTimeout,
  }) async {
    final active = _activeBrowserTrustGate;
    if (active == null) return null;

    try {
      _log('wait active browser trust gate begin reason=$reason');
      final ready = await active.timeout(timeout);
      _log('wait active browser trust gate end reason=$reason ready=$ready');
      return ready;
    } on TimeoutException {
      _log(
        'wait active browser trust gate timeout reason=$reason '
        'timeout=${timeout.inSeconds}s',
        level: 'warning',
      );
      return false;
    } catch (e) {
      _log(
        'wait active browser trust gate failed reason=$reason: $e',
        level: 'warning',
      );
      return false;
    }
  }

  void startClearanceRefresh({String reason = 'unknown'}) {
    if (_activeBrowserTrust != null) {
      _pendingClearanceRefreshReason = reason;
      _log(
        'defer cf_clearance refresh until browser trust settles: reason=$reason',
      );
      return;
    }
    _startClearanceRefreshNow(reason: reason);
  }

  void _startClearanceRefreshNow({required String reason}) {
    if (CfChallengeService().isVerifying ||
        CfChallengeService().inProgressNotifier.value) {
      _log(
        'skip cf_clearance refresh while manual CF verification is active: '
        'reason=$reason',
      );
      return;
    }
    _log('start cf_clearance refresh: reason=$reason');
    CfClearanceRefreshService().start();
  }

  Future<void> _ensurePreloadedInternal({required String reason}) async {
    if (WebViewAdapterSettingsService.instance.effectiveEnabled) {
      // 兼容模式通过 WebView 适配器（同源轻量页 fetch）拉取原始首页 HTML，
      // 避免完整渲染首页与抢读 DOM 快照，同时复用统一的 CF 拦截与网络日志链路。
      preloadStage.value = BrowserTrustPreloadStage.webView;
      _lastPreloadPath = BrowserTrustPreloadPath.webView;
      _log('preload path=webview_adapter mode=compatibility reason=$reason');
      final stopwatch = Stopwatch()..start();
      try {
        await _preload.ensureLoaded();
        _log('startup WebView adapter preload success reason=$reason');
        _startBrowserTrustAfterPreload(reason: reason);
        return;
      } catch (e) {
        if (!_shouldFallbackFromWebViewPreload(e)) rethrow;
        _logWebViewPreloadFallback(
          reason: reason,
          error: e,
          elapsedMs: stopwatch.elapsedMilliseconds,
        );
        preloadStage.value = BrowserTrustPreloadStage.fallback;
      }

      _lastPreloadPath = BrowserTrustPreloadPath.native;
      _log('preload path=native reason=$reason');
      await _preload.ensureLoaded(skipWebViewAdapter: true);
      _log('native preload success reason=$reason');
      _startBrowserTrustAfterPreload(reason: reason);
      return;
    }

    preloadStage.value = BrowserTrustPreloadStage.native;
    _lastPreloadPath = BrowserTrustPreloadPath.native;
    _log('preload path=native reason=$reason');
    await _preload.ensureLoaded();
    _log('native preload success reason=$reason');
    _startBrowserTrustAfterPreload(reason: reason);
  }

  /// 兼容模式首页经 WebView 适配器失败时，仅在确认请求已派发到 WebView 适配器
  /// 且属于通道不可用/传输超时（未拿到服务端 HTTP 响应、非 CF 验证中/验证超时、
  /// 非已知断网、非主动取消）时回退原生栈。
  bool _shouldFallbackFromWebViewPreload(Object error) {
    if (AuthSession().cancelToken.isCancelled) return false;
    final cf = CfChallengeService();
    if (cf.isVerifying || cf.inProgressNotifier.value) return false;
    if (!ConnectivityService().isConnected) return false;
    if (error is! DioException) return false;
    if (error.response != null) return false;
    final inner = error.error;
    if (inner is CfChallengeException ||
        inner is RateLimitException ||
        inner is ServerException ||
        inner is FormatException ||
        inner is WebViewAuthCookieBackSyncException) {
      return false;
    }
    if (error.requestOptions.extra[
            WebViewHttpAdapter.authBackSyncPendingExtraKey] ==
        true) {
      return false;
    }
    if (DeadlineDio.exceededCfWait(error.requestOptions)) return false;
    if (error.type == DioExceptionType.cancel &&
        error.requestOptions.cancelToken?.isCancelled == true &&
        DeadlineDio.exceededDeadline(error.requestOptions) == null) {
      return false;
    }
    // 仅对已实际分流到 WebView 适配器的失败回退，排除派发前 CookieJar/本地异常。
    return getRequestAdapterLogName(error.requestOptions) ==
        AdapterType.webview.name;
  }

  void _logWebViewPreloadFallback({
    required String reason,
    required Object error,
    required int elapsedMs,
  }) {
    final errorType = error is DioException
        ? error.type.name
        : error.runtimeType.toString();
    _log(
      'startup WebView adapter preload failed ($errorType, ${elapsedMs}ms), '
      'fallback native reason=$reason',
      level: 'warning',
    );
    LogWriter.instance.write({
      'timestamp': DateTime.now().toIso8601String(),
      'level': 'warning',
      'type': 'network',
      'event': 'startup_webview_preload_fallback',
      'message': '兼容模式首页预加载失败，回退原生通道',
      'reason': reason,
      'errorType': errorType,
      'elapsedMs': elapsedMs,
    });
  }

  void _startBrowserTrustAfterPreload({required String reason}) {
    if (!_preload.isLoaded) return;
    if (_preload.currentUserSync == null) {
      _log('skip preload browser trust settle: not logged in');
      // 对齐站点网页端：未登录态也按 sitekey 启动 Turnstile Pre-Clearance，
      // 让登录与后续匿名浏览提前拿到 cf_clearance。
      startClearanceRefresh(reason: '$reason:preload_anon');
      return;
    }

    final generation = AuthSession().generation;
    final deferForCompatFirstScreen =
        WebViewAdapterSettingsService.instance.effectiveEnabled &&
        compatPreloadSettleDelayForTest > Duration.zero;
    unawaited(() async {
      try {
        if (deferForCompatFirstScreen) {
          await Future<void>.delayed(compatPreloadSettleDelayForTest);
          if (!AuthSession().isValid(generation) ||
              !_preload.isLoaded ||
              _preload.currentUserSync == null) {
            return;
          }
        }
        final synced = await ensureBrowserTrust(
          reason: '$reason:preload_settle',
        );
        _log('preload browser trust settled=$synced reason=$reason');
      } catch (e) {
        _log(
          'preload browser trust settle failed: $e',
          level: 'warning',
        );
      }
    }());
  }

  Future<bool> _ensureBrowserTrustInternal({
    required String reason,
    BrowserTrustRequestGate? requestGate,
    required bool forceSessionSync,
  }) async {
    final stopwatch = Stopwatch()..start();
    _log('browser trust sync begin reason=$reason');
    try {
      final gateStartedAt = stopwatch.elapsedMilliseconds;
      _log('browser trust request gate priming begin reason=$reason');
      await _primeWebViewCookies(reason: reason);
      final requestTrusted = await _isRequestGateTrusted();
      _completeRequestGate(requestGate, requestTrusted);
      _log(
        'browser trust request gate ready reason=$reason '
        'trusted=$requestTrusted elapsedMs=${stopwatch.elapsedMilliseconds} '
        'gateElapsedMs=${stopwatch.elapsedMilliseconds - gateStartedAt}',
        level: requestTrusted ? 'info' : 'warning',
      );
    } catch (e) {
      _completeRequestGate(requestGate, false);
      rethrow;
    }

    final sessionStartedAt = stopwatch.elapsedMilliseconds;
    _log(
      'browser trust session bootstrap begin reason=$reason '
      'force=$forceSessionSync',
    );
    var bootstrap = await WebViewSessionCookieRefreshService.instance
        .ensureSynced(reason: reason, force: forceSessionSync);
    // bootstrap 被 CF(403/429)挡下:作废本地假阳性信任,复用/发起 CF 验证拿到
    // 新 cf_clearance 后 force 重跑一次,避免与 Dio 侧的 CF 自愈各自为政。
    if (bootstrap.cfBlocked) {
      bootstrap = await _recoverBootstrapFromCfBlock(
        reason: reason,
        blocked: bootstrap,
      );
    }
    final synced = bootstrap.ok;
    _log(
      'browser trust session bootstrap end reason=$reason '
      'synced=$synced cfBlocked=${bootstrap.cfBlocked} '
      'elapsedMs=${stopwatch.elapsedMilliseconds} '
      'sessionElapsedMs=${stopwatch.elapsedMilliseconds - sessionStartedAt}',
      level: synced ? 'info' : 'warning',
    );
    _log(
      'browser trust sync end reason=$reason synced=$synced '
      'elapsedMs=${stopwatch.elapsedMilliseconds}',
    );
    _flushPendingClearanceRefresh(reason: 'preload_settled');
    return synced;
  }

  /// WebView session bootstrap 被 CF(403/429)挡下后的统一恢复:
  /// 作废本地假阳性信任 → 复用 Dio 侧正在进行的验证(没有则主动发起)→
  /// 成功后 force 重跑一次 bootstrap。只重试一次,避免与 CF 拉锯/死循环。
  Future<SessionBootstrapResult> _recoverBootstrapFromCfBlock({
    required String reason,
    required SessionBootstrapResult blocked,
  }) async {
    final cycleStartAt = DateTime.now();
    _lastClearanceRejectedAt = cycleStartAt;
    _log(
      'bootstrap blocked by CF status=${blocked.status} phase=${blocked.phase}; '
      'invalidate native trust, coordinate clearance reason=$reason',
      level: 'warning',
    );
    AppLogger.warning(
      'WebView bootstrap 被 CF 挡下(status=${blocked.status}),开始统一恢复',
      tag: 'BrowserTrust',
    );

    final cf = CfChallengeService();
    var gotClearance = false;

    final resolvedAt = cf.clearanceResolvedAt.value;
    if (resolvedAt != null && resolvedAt.isAfter(cycleStartAt)) {
      // Dio 侧在本周期内已经把 cf_clearance 重新拿到,直接重跑即可。
      gotClearance = true;
    } else if (cf.inProgressNotifier.value) {
      // Dio 侧(或其它入口)正在验证 → 等它广播 clearance 解决,不重复弹验证。
      gotClearance = await _awaitClearanceResolved(cf, after: cycleStartAt);
    } else if (cf.autoVerifyEnabled && !cf.isInCooldown) {
      // 没有进行中的验证 → coordinator 主动发起(verify 内部会复用任何期间出现
      // 的进行中验证)。bootstrap 不阻塞当前使用,完全静默:需要人工操作就放弃,
      // 由之后真正阻塞用户的请求再升级展示。
      final ok = await cf.verify(
        context: _navigatorContext,
        presentation: CfVerifyPresentation.hidden,
      );
      gotClearance = ok == true;
    }

    if (!gotClearance) {
      _log(
        'CF clearance not obtained, give up bootstrap retry reason=$reason',
        level: 'warning',
      );
      AppLogger.warning(
        'CF 未拿到新 clearance,放弃 bootstrap 重跑',
        tag: 'BrowserTrust',
      );
      return blocked;
    }

    _lastClearanceRejectedAt = null;
    // 验证结果会早于 Windows WebView2 Controller 的真实析构完成。
    // 等 CF teardown gate（内部含 1.2 秒冷却）后才能申请后台会话租约。
    await cf.waitForManualTeardown();
    _log('CF clearance obtained, force re-run bootstrap reason=$reason');
    final retry = await WebViewSessionCookieRefreshService.instance
        .ensureSynced(reason: '$reason:cf_recover', force: true);
    _log(
      'bootstrap re-run after CF: ok=${retry.ok} cfBlocked=${retry.cfBlocked} '
      'reason=$reason',
      level: retry.ok ? 'info' : 'warning',
    );
    AppLogger.warning(
      'CF 恢复后 bootstrap 重跑 ok=${retry.ok} cfBlocked=${retry.cfBlocked}',
      tag: 'BrowserTrust',
    );
    // 即使重跑仍被 CF 挡下也直接返回,不再递归(本周期只恢复一次)。
    return retry;
  }

  /// 等待 [CfChallengeService.clearanceResolvedAt] 出现晚于 [after] 的新值,
  /// 表示 cf_clearance 已被(Dio 侧或并发的手动验证)重新拿到。带超时兜底。
  Future<bool> _awaitClearanceResolved(
    CfChallengeService cf, {
    required DateTime after,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final current = cf.clearanceResolvedAt.value;
    if (current != null && current.isAfter(after)) return true;

    final completer = Completer<bool>();
    void listener() {
      final v = cf.clearanceResolvedAt.value;
      if (v != null && v.isAfter(after) && !completer.isCompleted) {
        completer.complete(true);
      }
    }

    cf.clearanceResolvedAt.addListener(listener);
    try {
      return await completer.future.timeout(timeout, onTimeout: () => false);
    } finally {
      cf.clearanceResolvedAt.removeListener(listener);
    }
  }

  void _completeRequestGate(BrowserTrustRequestGate? gate, bool ready) {
    if (gate == null || gate.isCompleted) return;
    gate.complete(ready);
  }

  Future<void> _primeWebViewCookies({required String reason}) async {
    try {
      final winEnv = WindowsWebViewEnvironmentService.instance;
      if (winEnv.isSupported) {
        await winEnv.initialize();
        if (winEnv.environment == null) {
          throw StateError(
            'Windows WebView2 Environment 未就绪，拒绝在默认 profile 预热 Cookie ($reason)',
          );
        }
      }
      await WebViewCookiePriming.instance.prime(AppConstants.baseUrl);
    } catch (e) {
      _log(
        'WebView cookie priming failed: reason=$reason $e',
        level: 'warning',
      );
      rethrow;
    }
  }

  Future<bool> _isRequestGateTrusted() async {
    if (_clearanceRecentlyRejected) {
      _log(
        'request gate trust check: untrusted, clearance recently rejected by server',
        level: 'warning',
      );
      return false;
    }
    if (!_jar.isInitialized) {
      await _jar.initialize();
    }
    final clearance = await _jar.getCanonicalCookie('cf_clearance');
    if (clearance == null || clearance.value.isEmpty) {
      _log('request gate trust check: untrusted, no cf_clearance');
      return false;
    }
    if (!CookieJarService.matchesAppHost(clearance.domain)) {
      _log(
        'request gate trust check: untrusted, domain=${clearance.domain}',
        level: 'warning',
      );
      return false;
    }
    final expiresAt = clearance.expiresAt?.toLocal();
    if (expiresAt == null) {
      _log('request gate trust check: trusted, no expires');
      return true;
    }
    final ttl = expiresAt.difference(DateTime.now());
    final trusted = ttl >= _requestClearanceMinTtl;
    _log(
      'request gate trust check: trusted=$trusted ttl=${ttl.inSeconds}s '
      'expires=${expiresAt.toIso8601String()}',
      level: trusted ? 'info' : 'warning',
    );
    return trusted;
  }

  void _flushPendingClearanceRefresh({String reason = 'preload_settled'}) {
    final pendingReason = _pendingClearanceRefreshReason;
    _pendingClearanceRefreshReason = null;
    _startClearanceRefreshNow(
      reason: pendingReason == null ? reason : '$reason:$pendingReason',
    );
  }

  void _log(String message, {String level = 'info'}) {
    CfChallengeLogger.log('[BrowserTrust] $message', level: level);
  }
}
