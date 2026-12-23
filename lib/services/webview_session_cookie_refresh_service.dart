import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../constants.dart';
import 'auth_session.dart';
import 'network/webview/site_webview_runtime.dart';
import 'network/webview/shared_browser_resource.dart';
import 'log/log_writer.dart';
import 'network/cookie/boundary_sync_service.dart';
import 'network/cookie/cookie_jar_service.dart';
import 'network/cookie/webview_cookie_priming.dart';
import 'preloaded_data_service.dart';

/// WebView session bootstrap 的执行结果。
///
/// 在成功/失败之外额外携带"是否被 Cloudflare 挡下(403/429)"的信号,
/// 供 [BrowserTrustCoordinator] 区分"普通失败"与"CF 失败",据此触发统一的
/// CF 处理(等待/发起验证 → force 重跑 bootstrap),避免 bootstrap 这条线把
/// CF 403 静默吞掉、与 Dio 侧的 CF 自愈各自为政。
class SessionBootstrapResult {
  const SessionBootstrapResult.success()
    : ok = true,
      cfBlocked = false,
      status = null,
      phase = null;

  const SessionBootstrapResult.failure({
    this.cfBlocked = false,
    this.status,
    this.phase,
  }) : ok = false;

  /// bootstrap 是否成功(fingerprint POST 成功且 session cookie 已落 jar)。
  final bool ok;

  /// 失败是否由 CF 挑战(403/429)导致。
  final bool cfBlocked;

  /// 触发失败的 HTTP 状态码(如有)。
  final int? status;

  /// 失败阶段(home/post/exception/timeout/controller 等),便于诊断。
  final String? phase;

  @override
  String toString() =>
      'SessionBootstrapResult(ok: $ok, cfBlocked: $cfBlocked, '
      'status: $status, phase: $phase)';
}

/// 让 WebView 浏览器会话与 native CookieJar 保持一致。
///
/// 一些站点会在登录后的普通页面里由 JS/XHR 产生额外的 HttpOnly/session
/// cookie。native HTTP 无法自行生成这些 cookie，也不应该按名字伪造。
///
/// 这里不加载完整 Discourse/Ember 前端，而是在同源轻量文档中运行站点的
/// 会话 bootstrap 脚本。当前 linux.do 的 bootstrap 来自 fingerprint 插件:
/// 动态发现插件包后，只抽出 FingerprintJS 与 endpoint，用 WebView 自己的
/// JS/网络栈 POST，让服务端自然产生 HttpOnly session cookie。随后全量同步
/// WebView cookie store 回 CookieJar。
class WebViewSessionCookieRefreshService {
  WebViewSessionCookieRefreshService._();
  static final WebViewSessionCookieRefreshService instance =
      WebViewSessionCookieRefreshService._();

  static const Duration _attemptCooldown = Duration(seconds: 45);
  static const Duration _successTtl = Duration(minutes: 15);
  static const Duration _bootstrapTimeout = Duration(seconds: 18);

  /// 非 force 触发源的最小尝试间隔，防止独立触发源背靠背占用
  /// 共享 WebView 执行 bootstrap。故意很短:被这道
  /// 闸门拦下的那次不会重试,只是这个窗口错过同步,下一次自然触发
  /// (dio 请求失败/resume 等)几秒后照常能跑。
  ///
  /// force 请求穿透本闸门:闸门要防的是「非协调」触发源撞车,而 force
  /// 只有两个来源(登录成功 / CF 恢复),都是单点串行编排——尤其
  /// cf_recover:coordinator 先跑一次 ensureSynced(写入 _lastAttemptAt)
  /// → 被 CF 挡 → 用户完成验证(自动过盾常 <3s)→ force 重跑。若被
  /// 本闸门吞掉,coordinator 不重试,后续自然触发全要过失败退避
  /// (45s 起步指数放大)——正是 12b78389 修掉的「CF 后持续 403」死局
  /// 的时序变体。force 路径对背靠背的贡献本就被 waitForManualTeardown
  /// 的 1.2s 冷却 + _activeRefresh join 两道既有机制压着。
  static const Duration _minAttemptSpacing = Duration(seconds: 3);

  /// 连续失败的最大冷却(与 _successTtl 对齐):端点 404 等"重试也不会好"
  /// 的失败,不该比成功路径(15min 免打扰)更频繁地烧 WebView。
  static const Duration _maxFailureCooldown = Duration(minutes: 15);

  final CookieJarService _jar = CookieJarService();

  Future<SessionBootstrapResult>? _activeRefresh;
  DateTime? _lastAttemptAt;
  DateTime? _lastSuccessAt;
  String? _lastSuccessToken;

  /// 连续失败次数(成功清零)。复用实例后仍需 FingerprintJS 全套采集
  /// 并重置文档，不能省略退避。此前按 45s 固定冷却重试曾造成
  /// 生产事故:站点轮换 fingerprint 端点后旧端点永远 404,用户挂在帖子页
  /// 的周期 POST(drafts/presence/timings)每分钟拉起一次完整 bootstrap,
  /// 数小时不停 → CPU 常驻 100%+、打字/滚动被平台主线程 WebView
  /// 创建销毁反复打断。指数退避把"永不成功"场景压到与成功 TTL 同频。
  int _failureStreak = 0;

  /// 上次 fingerprint 上报 404 → 判定弹药过期(预加载插件候选 / WebView
  /// 缓存里的旧插件 JS 提取出的端点已被站点轮换)。置位后下一次 bootstrap
  /// 绕过注入候选，强制重新拉取首页并新鲜 discover；成功即复位。
  bool _forceFreshPlugin = false;

  /// 最近一次成功命中的指纹插件 URL（站点级缓存）。
  /// 后续 bootstrap 若发现该 URL 仍在当前候选列表里，优先探测以直接命中
  /// 浏览器 HTTP 缓存（1 次完成，避免重复扫描其他插件）。
  String? _lastMatchedPluginUrl;

  /// 当前失败退避冷却:45s → 90s → 3m → 6m → 12m → 15m 封顶。
  Duration get _effectiveCooldown {
    if (_failureStreak <= 1) return _attemptCooldown;
    final shifted = _attemptCooldown * (1 << (_failureStreak - 1).clamp(0, 5));
    return shifted > _maxFailureCooldown ? _maxFailureCooldown : shifted;
  }

  DateTime? get lastSuccessAt => _lastSuccessAt;

  void markSynced({
    String reason = 'external',
    String? tToken,
    bool? hasRuntimeCookie,
  }) {
    _lastSuccessAt = DateTime.now();
    _lastSuccessToken = tToken;
    // 外部路径确认同步成功 = 会话链路健康,失败退避一并复位。
    _failureStreak = 0;
    _logEnsureEvent(
      event: 'webview_session_sync_marked',
      reason: reason,
      level: 'info',
      extra: {
        'hasRuntimeCookie': ?hasRuntimeCookie,
        'tokenBound': tToken != null && tToken.isNotEmpty,
      },
    );
  }

  bool hasFreshSyncForToken(String? tToken) {
    final lastSuccessAt = _lastSuccessAt;
    return tToken != null &&
        tToken.isNotEmpty &&
        _lastSuccessToken == tToken &&
        lastSuccessAt != null &&
        DateTime.now().difference(lastSuccessAt) < _successTtl;
  }

  /// 登出复位:换账号 = 新浏览器会话,下一个登录会话需要重新 bootstrap。
  /// 同时清掉失败退避与 fresh 标记,新会话从干净状态开始。
  void resetSessionState({String reason = 'logout'}) {
    _lastSuccessAt = null;
    _lastSuccessToken = null;
    _lastAttemptAt = null;
    _failureStreak = 0;
    _forceFreshPlugin = false;
    _logEnsureEvent(
      event: 'webview_session_sync_reset',
      reason: reason,
      level: 'info',
    );
  }

  /// 确保当前进程已经让 WebView 登录页面跑过一次并同步 cookie。
  Future<SessionBootstrapResult> ensureSynced({
    String reason = 'unknown',
    bool force = false,
  }) async {
    final startedAt = DateTime.now();
    _logEnsureEvent(
      event: 'webview_session_sync_started',
      reason: reason,
      extra: {'force': force},
    );

    if (!_jar.isInitialized) {
      await _jar.initialize();
    }

    final tToken = await _jar.getTToken();
    if (tToken == null || tToken.isEmpty) {
      _logEnsureEvent(
        event: 'webview_session_sync_skipped',
        reason: reason,
        level: 'info',
        extra: {'skipReason': 'no_t'},
      );
      return const SessionBootstrapResult.failure(phase: 'no_t');
    }

    // fingerprint 上报对齐浏览器语义:每次完整页面加载跑一次(SPA 内路由
    // 切换不重跑,标签页挂几天也不重跑)→ app 的对应物 = 每「进程 × 登录
    // 会话」一次。此前按 15min TTL 反复重跑:挂后台回来 / 挂机后的首个
    // 请求都会白烧一整个 headless WebView(mac 上 6~20s,创建销毁抢平台
    // 主线程,恰是"长时间挂后台回来卡"的来源之一)。产物 _rt/_forum_session
    // 不随 _t 轮换失效;换账号由 logout → [resetSessionState] 复位,
    // CF recover 走 force,失败补跑由退避链继续。
    if (!force && _lastSuccessAt != null) {
      _logEnsureEvent(
        event: 'webview_session_sync_skipped',
        reason: reason,
        level: 'info',
        extra: {
          'skipReason': 'synced_this_session',
          'lastSuccessAgeMs': DateTime.now()
              .difference(_lastSuccessAt!)
              .inMilliseconds,
        },
      );
      return const SessionBootstrapResult.success();
    }

    final active = _activeRefresh;
    if (active != null) {
      _logEnsureEvent(
        event: 'webview_session_sync_join_active',
        reason: reason,
        level: 'info',
      );
      return active;
    }

    final now = DateTime.now();
    final lastAttemptAt = _lastAttemptAt;
    final cooldown = _effectiveCooldown;
    if (!force &&
        lastAttemptAt != null &&
        now.difference(lastAttemptAt) < cooldown) {
      _logEnsureEvent(
        event: 'webview_session_sync_skipped',
        reason: reason,
        level: 'info',
        extra: {
          'skipReason': 'attempt_cooldown',
          'lastAttemptAgeMs': now.difference(lastAttemptAt).inMilliseconds,
          if (_failureStreak > 0) 'failureStreak': _failureStreak,
          if (_failureStreak > 0) 'cooldownMs': cooldown.inMilliseconds,
        },
      );
      return const SessionBootstrapResult.failure(phase: 'attempt_cooldown');
    }
    // 非 force 的最小间隔闸门:两条独立触发源(比如同时失败的多个 dio
    // 请求各自的 ensureInBackground)有概率在几乎同一时刻都通过了各自
    // 的判断，背靠背重复 bootstrap。现在复用原生实例，但独占任务仍会
    // 阻塞后续 HTTP 请求，因此继续保留该闸门。跟失败退避冷却分开算，
    // 这里只是"几秒内最多真正跑一次"的闸门;force 穿透的理由见
    // _minAttemptSpacing 注释(cf_recover 被吞会复活 CF 后持续 403)。
    if (!force &&
        lastAttemptAt != null &&
        now.difference(lastAttemptAt) < _minAttemptSpacing) {
      _logEnsureEvent(
        event: 'webview_session_sync_skipped',
        reason: reason,
        level: 'info',
        extra: {
          'skipReason': 'min_spacing',
          'lastAttemptAgeMs': now.difference(lastAttemptAt).inMilliseconds,
          'force': force,
        },
      );
      return const SessionBootstrapResult.failure(phase: 'min_spacing');
    }

    _lastAttemptAt = now;
    late final Future<SessionBootstrapResult> future;
    future = _refreshBrowserSession(reason: reason)
        .then((result) {
          // 失败退避计数:这里只会看到真正执行过的尝试(no_t / TTL /
          // cooldown / join 都在上面早退,不进本回调)。
          if (result.ok) {
            _failureStreak = 0;
          } else {
            _failureStreak++;
          }
          _logEnsureEvent(
            event: 'webview_session_sync_completed',
            reason: reason,
            level: result.ok ? 'info' : 'warning',
            extra: {
              'ok': result.ok,
              if (result.phase != null) 'phase': result.phase,
              if (result.cfBlocked) 'cfBlocked': true,
              if (result.status != null) 'status': result.status,
              if (!result.ok) 'failureStreak': _failureStreak,
              'elapsedMs': DateTime.now().difference(startedAt).inMilliseconds,
            },
          );
          return result;
        })
        .whenComplete(() {
          if (identical(_activeRefresh, future)) {
            _activeRefresh = null;
          }
        });
    _activeRefresh = future;
    return future;
  }

  void ensureInBackground({String reason = 'unknown', bool force = false}) {
    unawaited(
      ensureSynced(reason: reason, force: force).catchError((Object e) {
        debugPrint('[WebViewSessionSync] 后台同步失败: $e');
        return const SessionBootstrapResult.failure(phase: 'exception');
      }),
    );
  }

  Future<SessionBootstrapResult> _refreshBrowserSession({
    required String reason,
  }) async {
    debugPrint('[WebViewSessionSync] 开始运行轻量会话 bootstrap: reason=$reason');

    final generation = AuthSession().generation;
    final cancelled = Future.any<void>([
      AuthSession().cancelToken.whenCancel.then<void>((_) {}),
      SiteWebViewRuntime.instance.interrupted,
    ]);
    BrowserResourceLease<SiteWebView>? lease;
    try {
      lease = await SiteWebViewRuntime.instance.acquire(
        exclusive: true,
        cancelled: cancelled,
      );
      final c = lease.value.controller;
      if (!lease.isCurrent || lease.value.isRenderGone) {
        return SessionBootstrapResult.failure(
          phase: lease.value.isRenderGone ? 'render_gone' : 'cancelled',
        );
      }
      WebViewCookiePriming.instance.invalidate();
      try {
        await WebViewCookiePriming.instance.prime(AppConstants.baseUrl);
      } catch (error) {
        debugPrint('[WebViewSessionSync] Cookie priming 失败，等待下次同步: $error');
        return const SessionBootstrapResult.failure(phase: 'cookie_priming');
      }
      if (!lease.isCurrent || lease.value.isRenderGone) {
        return SessionBootstrapResult.failure(
          phase: lease.value.isRenderGone ? 'render_gone' : 'cancelled',
        );
      }
      Future<void> syncCookies() =>
          BoundarySyncService.instance.syncFromWebView(
            currentUrl: AppConstants.baseUrl,
            controller: c,
            cookieNames: null,
            allowLowConfidenceSessionCookies: true,
            trusted: true,
            requestGeneration: generation,
          );

      final sessionCancelled = Future.any<void>([
        cancelled,
        lease.value.renderGone,
      ]);
      final bootstrap = await runOnController(
        c,
        reason: reason,
        pluginCandidates: PreloadedDataService().pluginCandidatesSync,
        isCancelled: () => !lease!.isCurrent || lease.value.isRenderGone,
        cancellationSignal: sessionCancelled,
      );
      if (lease.value.isRenderGone) {
        return const SessionBootstrapResult.failure(phase: 'render_gone');
      }
      if (!lease.isCurrent) {
        return const SessionBootstrapResult.failure(phase: 'cancelled');
      }
      if (!bootstrap.ok) {
        await syncCookies();
        await logCookieSummary(reason: reason, bootstrapOk: false);
        debugPrint('[WebViewSessionSync] 站点会话 bootstrap 未完成');
        return SessionBootstrapResult.failure(
          cfBlocked: bootstrap.cfBlocked,
          status: bootstrap.status,
          phase: bootstrap.phase,
        );
      }

      await syncCookies();
      await logCookieSummary(reason: reason, bootstrapOk: true);
      final tToken = await _jar.getTToken();
      if (lease.isCurrent && tToken != null && tToken.isNotEmpty) {
        _lastSuccessAt = DateTime.now();
        _lastSuccessToken = tToken;
        debugPrint('[WebViewSessionSync] 浏览器会话 cookie 已同步');
        return const SessionBootstrapResult.success();
      }

      debugPrint('[WebViewSessionSync] 同步后未找到有效 _t');
      return const SessionBootstrapResult.failure(phase: 'no_t_after_sync');
    } catch (e) {
      debugPrint('[WebViewSessionSync] 刷新浏览器会话 cookie 失败: $e');
      return const SessionBootstrapResult.failure(phase: 'exception');
    } finally {
      if (lease != null) {
        try {
          // 超时的 JS 也可能仍在运行，必须更换文档后才交还实例；渲染进程已退出时跳过重置。
          if (lease.isCurrent && !lease.value.isRenderGone) {
            await lease.value.resetDocument();
          }
        } catch (_) {
          lease.invalidate();
        } finally {
          lease.release();
        }
      }
    }
  }

  void _logEnsureEvent({
    required String event,
    required String reason,
    String level = 'debug',
    Map<String, dynamic>? extra,
  }) {
    LogWriter.instance.write({
      'timestamp': DateTime.now().toIso8601String(),
      'level': level,
      'type': 'cookie_trace',
      'event': event,
      'message': 'WebView session sync state: $event',
      'reason': reason,
      ...?extra,
    });
  }

  /// 记录当前主域 cookie 摘要，便于确认站点 bootstrap 产生的 HttpOnly
  /// session cookie 是否已经被同步。只记录名称和诊断信息，不记录真实值。
  Future<void> logCookieSummary({
    required String reason,
    bool? bootstrapOk,
    String? endpoint,
    int? status,
  }) async {
    try {
      if (!_jar.isInitialized) {
        await _jar.initialize();
      }
      final uri = Uri.parse(AppConstants.baseUrl);
      final details = await _jar.getCookieDiagnosticsForRequest(uri);
      final names = details
          .map((cookie) => cookie['name']?.toString())
          .whereType<String>()
          .where((name) => name.isNotEmpty)
          .toList(growable: false);

      final entry = <String, dynamic>{
        'timestamp': DateTime.now().toIso8601String(),
        'level': 'info',
        'type': 'cookie_trace',
        'event': 'webview_session_bootstrap_cookie_summary',
        'message': 'WebView session bootstrap 后的主域 cookie 摘要',
        'reason': reason,
        'cookieNames': names,
        'cookieDetails': details,
      };
      if (bootstrapOk != null) entry['bootstrapOk'] = bootstrapOk;
      if (endpoint != null) entry['endpoint'] = endpoint;
      if (status != null) entry['status'] = status;
      LogWriter.instance.write(entry);
    } catch (e) {
      debugPrint('[WebViewSessionSync] 记录 cookie 摘要失败: $e');
    }
  }

  /// 在一个已经处于 linux.do origin 的 WebView 中运行会话 bootstrap。
  ///
  /// 供原生登录对话框复用：登录成功后不需要打开完整站点页面，直接在同一个
  /// 同源 WebView 里跑站点 session bootstrap，再做边界同步。
  ///
  /// [pluginCandidates] 是首页 HTML 中预先扫出的 plugin js url 列表（来自
  /// `PreloadedDataService.pluginCandidatesSync`）。传入后 bootstrap 脚本会
  /// 跳过自己的首页 fetch，直接用这个列表查找 fingerprint 插件。未传或为空
  /// 时降级到脚本内的 discover 流程，行为与历史版本一致。
  Future<SessionBootstrapResult> runOnController(
    InAppWebViewController controller, {
    String reason = 'unknown',
    List<String>? pluginCandidates,
    Duration timeout = _bootstrapTimeout,
    bool Function()? isCancelled,
    Future<void>? cancellationSignal,
  }) async {
    final stopwatch = Stopwatch()..start();
    if (isCancelled?.call() == true) {
      return const SessionBootstrapResult.failure(phase: 'cancelled');
    }
    final handlerName =
        'fluxdo_session_bootstrap_${DateTime.now().microsecondsSinceEpoch}';
    final completer = Completer<Map<String, dynamic>>();
    // 上次 fingerprint 上报 404 → 候选列表/WebView 缓存里的插件 JS 已过期
    // (站点会轮换混淆端点)。本次绕过注入候选、以 no-cache 拉插件 JS,
    // 走全新 discover —— 唯一能拿到新端点的路径;否则同一份旧弹药
    // 无论重试多少次都是 404。
    final freshPlugin = _forceFreshPlugin;

    controller.addJavaScriptHandler(
      handlerName: handlerName,
      callback: (args) {
        if (completer.isCompleted || isCancelled?.call() == true) return null;
        final raw = args.isNotEmpty ? args.first?.toString() : null;
        try {
          final decoded = raw == null || raw.isEmpty
              ? <String, dynamic>{}
              : Map<String, dynamic>.from(jsonDecode(raw) as Map);
          completer.complete(decoded);
        } catch (e) {
          completer.complete({
            'ok': false,
            'phase': 'decode',
            'error': e.toString(),
          });
        }
        return null;
      },
    );

    try {
      if (isCancelled?.call() == true) {
        return const SessionBootstrapResult.failure(phase: 'cancelled');
      }
      await _injectPluginCandidates(
        controller,
        freshPlugin ? null : pluginCandidates,
      );
      if (isCancelled?.call() == true) {
        return const SessionBootstrapResult.failure(phase: 'cancelled');
      }
      await controller.evaluateJavascript(
        source:
            'window.__fluxdoFreshPlugin = ${freshPlugin ? 'true' : 'false'};'
            'window.__fluxdoLastPluginUrl = ${freshPlugin ? 'null' : jsonEncode(_lastMatchedPluginUrl)};',
      );
      if (isCancelled?.call() == true) {
        return const SessionBootstrapResult.failure(phase: 'cancelled');
      }
      final script = _bootstrapScript(handlerName);
      await controller.evaluateJavascript(source: script);
      if (isCancelled?.call() == true) {
        return const SessionBootstrapResult.failure(phase: 'cancelled');
      }
      final resultFuture = completer.future.timeout(timeout);
      final result = cancellationSignal == null
          ? await resultFuture
          : await Future.any<Map<String, dynamic>>([
              resultFuture,
              cancellationSignal.then(
                (_) => <String, dynamic>{'ok': false, 'phase': 'cancelled'},
              ),
            ]);
      final ok = result['ok'] == true;
      final cfBlocked = result['cfBlocked'] == true;
      final pluginUrl = result['plugin']?.toString();
      final endpoint = result['endpoint']?.toString();
      final status = (result['status'] as num?)?.toInt();
      final phase = result['phase']?.toString();
      final scannedCount = (result['scannedCount'] as num?)?.toInt();
      final discoverMs = (result['discoverMs'] as num?)?.toInt();
      final collectMs = (result['collectMs'] as num?)?.toInt();
      final postMs = (result['postMs'] as num?)?.toInt();
      if (ok) {
        _forceFreshPlugin = false;
        if (pluginUrl != null && pluginUrl.isNotEmpty) {
          _lastMatchedPluginUrl = pluginUrl;
        }
      } else if (status == 404 || phase == 'discover') {
        // 端点 404 / 候选里找不到插件 = 弹药过期,下一轮强制新鲜 discover;
        // 同时废掉 PreloadedDataService 里的旧候选和上次命中缓存。
        _forceFreshPlugin = true;
        _lastMatchedPluginUrl = null;
        PreloadedDataService().invalidatePluginCandidates();
      }
      debugPrint(
        '[WebViewSessionSync] bootstrap result: ok=$ok cfBlocked=$cfBlocked '
        'reason=$reason phase=$phase '
        'plugin=$pluginUrl endpoint=$endpoint status=$status '
        'scanned=$scannedCount discoverMs=$discoverMs collectMs=$collectMs '
        'postMs=$postMs fresh=$freshPlugin error=${result['error']}',
      );
      LogWriter.instance.write({
        'timestamp': DateTime.now().toIso8601String(),
        'level': ok ? 'info' : 'warning',
        'type': 'cookie_trace',
        'event': 'webview_session_bootstrap_result',
        'message': 'WebView session bootstrap 执行结果',
        'reason': reason,
        'ok': ok,
        if (cfBlocked) 'cfBlocked': true,
        if (freshPlugin) 'freshPlugin': true,
        'phase': phase,
        'plugin': pluginUrl,
        'endpoint': endpoint,
        'status': status,
        'scannedCount': ?scannedCount,
        'discoverMs': ?discoverMs,
        'collectMs': ?collectMs,
        'postMs': ?postMs,
        'elapsedMs': stopwatch.elapsedMilliseconds,
        if (result['cfMitigated'] != null &&
            result['cfMitigated'].toString().isNotEmpty)
          'cfMitigated': result['cfMitigated'].toString(),
        if (result['contentType'] != null &&
            result['contentType'].toString().isNotEmpty)
          'contentType': result['contentType'].toString(),
        'error': result['error']?.toString(),
      });
      return ok
          ? const SessionBootstrapResult.success()
          : SessionBootstrapResult.failure(
              cfBlocked: cfBlocked,
              status: status,
              phase: phase,
            );
    } on TimeoutException {
      debugPrint('[WebViewSessionSync] bootstrap 超时: reason=$reason');
      _logBootstrapFailure(
        reason, 'timeout', stopwatch.elapsedMilliseconds,
        timeoutMs: timeout.inMilliseconds,
      );
      return const SessionBootstrapResult.failure(phase: 'timeout');
    } catch (e) {
      debugPrint('[WebViewSessionSync] bootstrap 执行失败: reason=$reason $e');
      _logBootstrapFailure(
        reason, 'controller_error', stopwatch.elapsedMilliseconds,
        errorType: e.runtimeType.toString(),
      );
      return const SessionBootstrapResult.failure(phase: 'controller_error');
    } finally {
      try {
        controller.removeJavaScriptHandler(handlerName: handlerName);
      } catch (_) {
        // 旧平台实现可能没有 remove 能力；handler 名唯一，残留也不会串线。
      }
    }
  }

  // release 导出也必须能区分超时和控制器失败；不记录可能包含站点数据的异常正文。
  void _logBootstrapFailure(
    String reason, String phase, int elapsedMs, {
    int? timeoutMs,
    String? errorType,
  }) {
    LogWriter.instance.write({
      'timestamp': DateTime.now().toIso8601String(),
      'level': 'warning',
      'type': 'cookie_trace',
      'event': 'webview_session_bootstrap_result',
      'message': 'WebView session bootstrap 执行失败',
      'reason': reason,
      'ok': false,
      'phase': phase,
      'elapsedMs': elapsedMs,
      'timeoutMs': ?timeoutMs,
      'errorType': ?errorType,
    });
  }

  /// 把 caller 提供的 plugin url 列表注入到 WebView 全局，bootstrap 脚本会
  /// 优先用它跳过自己的首页 fetch。
  Future<void> _injectPluginCandidates(
    InAppWebViewController controller,
    List<String>? pluginCandidates,
  ) async {
    if (pluginCandidates == null || pluginCandidates.isEmpty) {
      // 显式清掉旧值，避免上一次注入残留误导本次（HeadlessWebView 之间不共享
      // window，但 runOnController 也用于复用控制器的登录对话框场景）。
      await controller.evaluateJavascript(
        source: 'window.__fluxdoPluginCandidates = null;',
      );
      return;
    }
    final encoded = jsonEncode(pluginCandidates);
    await controller.evaluateJavascript(
      source: 'window.__fluxdoPluginCandidates = $encoded;',
    );
  }

  /// 仅测试用：导出 bootstrap 脚本内容以校验语法和提取逻辑。
  @visibleForTesting
  String buildBootstrapScriptForTest(String handlerName) =>
      _bootstrapScript(handlerName);

  @visibleForTesting
  String? get lastMatchedPluginUrlForTest => _lastMatchedPluginUrl;

  @visibleForTesting
  void resetPluginCacheForTest() {
    _lastMatchedPluginUrl = null;
    _forceFreshPlugin = false;
  }

  String _bootstrapScript(String handlerName) {
    final handler = jsonEncode(handlerName);
    final baseUrl = jsonEncode(AppConstants.baseUrl);
    return '''
(async function() {
  const handlerName = $handler;
  const appBaseUrl = $baseUrl;
  function done(payload) {
    try {
      window.flutter_inappwebview.callHandler(handlerName, JSON.stringify(payload || {}));
    } catch (e) {}
  }

  function isCfChallengeResponse(response, text) {
    const status = response ? response.status : 0;
    if (status !== 403 && status !== 429) return false;
    const cfMitigated = (response.headers && response.headers.get('cf-mitigated') || '').trim().toLowerCase();
    if (cfMitigated === 'challenge') return true;
    const contentType = (response.headers && response.headers.get('content-type') || '').toLowerCase();
    if (contentType && contentType.indexOf('text/html') < 0) return false;
    const body = String(text || '');
    if (body.indexOf('cf_chl_opt') >= 0) return true;
    if (body.indexOf('challenge-platform') >= 0 && body.indexOf('cloudflare') >= 0) return true;
    if (body.indexOf('Just a moment') >= 0 && (body.indexOf('cloudflare') >= 0 || body.indexOf('cf-challenge') >= 0)) return true;
    return false;
  }

  function createHttpError(message, response, text) {
    const err = new Error(message);
    err.status = response ? response.status : null;
    err.cfMitigated = (response && response.headers && response.headers.get('cf-mitigated')) || '';
    err.contentType = (response && response.headers && response.headers.get('content-type')) || '';
    err.cfBlocked = isCfChallengeResponse(response, text);
    return err;
  }

  async function readCsrfToken() {
    try {
      const response = await fetch('/session/csrf', {
        method: 'GET',
        credentials: 'include',
        cache: 'no-store',
        headers: {
          'Accept': 'application/json',
          'X-Requested-With': 'XMLHttpRequest'
        }
      });
      if (!response.ok) return null;
      const json = await response.json();
      return json && json.csrf ? String(json.csrf) : null;
    } catch (_) {
      return null;
    }
  }

  async function postForm(url, data) {
    const params = new URLSearchParams();
    Object.keys(data || {}).forEach(function(key) {
      params.append(key, data[key] == null ? '' : String(data[key]));
    });
    const headers = {
      'Accept': 'application/json, text/javascript, */*; q=0.01',
      'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
      'X-Requested-With': 'XMLHttpRequest'
    };
    const csrf = await readCsrfToken();
    if (csrf) headers['X-CSRF-Token'] = csrf;

    const response = await fetch(url, {
      method: 'POST',
      credentials: 'include',
      cache: 'no-store',
      headers,
      body: params.toString()
    });
    const text = await response.text();
    if (!response.ok) {
      throw createHttpError('POST ' + url + ' -> ' + response.status + ': ' + text.slice(0, 160), response, text);
    }
    return {
      url,
      status: response.status,
      ok: response.ok,
      bodyLength: text.length
    };
  }

  function normalizeAssetUrl(raw) {
    if (!raw) return null;
    const cleaned = raw.replace(/&amp;/g, '&');
    try {
      return new URL(cleaned, appBaseUrl + '/').toString();
    } catch (_) {
      return null;
    }
  }

  function isPluginChunkUrl(url) {
    return url.indexOf('_chunk.') >= 0 || url.indexOf('_chunk-') >= 0;
  }

  function extractCandidatesFromHtml(html) {
    const nonOfficialMain = [];
    const otherMain = [];
    const fallback = [];
    const seen = new Set();

    function push(bucket, raw) {
      const url = normalizeAssetUrl(raw);
      if (!url || seen.has(url)) return;
      seen.add(url);
      bucket.push(url);
    }

    const scriptTagRe = /<script\\b[^>]*>/gi;
    const srcAttrRe = /\\bsrc\\s*=\\s*(?:"([^"]+)"|'([^']+)'|([^\\s>]+))/i;
    const nonOfficialRe = /\\bdata-official\\s*=\\s*(?:"false"|'false'|false\\b)/i;
    let tagMatch;
    while ((tagMatch = scriptTagRe.exec(html)) !== null) {
      const tag = tagMatch[0];
      if (tag.indexOf('/plugins/') < 0) continue;
      const srcMatch = srcAttrRe.exec(tag);
      if (!srcMatch) continue;
      const raw = srcMatch[1] || srcMatch[2] || srcMatch[3] || '';
      if (raw.indexOf('/assets/') < 0 || raw.indexOf('.js') < 0) continue;
      const chunk = isPluginChunkUrl(raw);
      if (!chunk && nonOfficialRe.test(tag)) {
        push(nonOfficialMain, raw);
      } else if (!chunk) {
        push(otherMain, raw);
      } else {
        push(fallback, raw);
      }
    }

    const assetPattern = /(https?:\\/\\/[^"'\\s<>]+\\/assets\\/[^"'\\s<>]*plugins\\/[^"'\\s<>]+?\\.js(?:\\?[^"'\\s<>]*)?|\\/assets\\/[^"'\\s<>]*plugins\\/[^"'\\s<>]+?\\.js(?:\\?[^"'\\s<>]*)?)/g;
    let match;
    while ((match = assetPattern.exec(html)) !== null) {
      const raw = match[1];
      push(isPluginChunkUrl(raw) ? fallback : otherMain, raw);
    }
    return nonOfficialMain.concat(otherMain, fallback);
  }

  async function discoverPluginUrls() {
    // 优先用 dart 侧 PreloadedDataService 注入的列表 (来源同一份首页 HTML),
    // 避免 bootstrap 再 fetch 一次首页。无注入时降级到自己拉首页扫描。
    const injected = Array.isArray(window.__fluxdoPluginCandidates)
      ? window.__fluxdoPluginCandidates.filter(function(u) { return typeof u === 'string' && u.length > 0; })
      : null;
    if (injected && injected.length) {
      return injected.slice();
    }

    const response = await fetch('/?__fluxdo_session_bootstrap=' + Date.now(), {
      method: 'GET',
      credentials: 'include',
      cache: 'no-store',
      headers: { 'Accept': 'text/html,*/*' }
    });
    const html = await response.text();
    if (!response.ok) {
      throw createHttpError('home fetch -> ' + response.status + ': ' + html.slice(0, 120), response, html);
    }
    return extractCandidatesFromHtml(html);
  }

  function isFingerprintPluginSource(source) {
    return (
      source.indexOf('initializers/fingerprint') >= 0 &&
      source.indexOf('visitor_id') >= 0 &&
      source.indexOf('Fingerprint') >= 0
    );
  }

  function pluginCacheMode(url, freshPlugin) {
    if (!freshPlugin) return 'force-cache';
    // 带内容哈希的 .digested.js 是不可变静态资源，重扫新首页后仍可直接命中 HTTP 缓存；
    // 仅对不带摘要的静态路径走 no-cache 校验新鲜度。
    return /\\.digested\\.js(?:[?#]|\$)/.test(url) ? 'force-cache' : 'no-cache';
  }

  async function probePluginUrl(url, freshPlugin, signal) {
    try {
      const options = {
        method: 'GET',
        credentials: 'omit',
        cache: pluginCacheMode(url, freshPlugin)
      };
      if (signal) options.signal = signal;
      const response = await fetch(url, options);
      if (!response.ok) return null;
      const source = await response.text();
      if (isFingerprintPluginSource(source)) {
        return { url, source };
      }
    } catch (_) {}
    return null;
  }

  async function findFingerprintPlugin() {
    const discoverStart = Date.now();
    const freshPlugin = window.__fluxdoFreshPlugin === true;
    const lastPluginUrl = typeof window.__fluxdoLastPluginUrl === 'string' && window.__fluxdoLastPluginUrl.length > 0
      ? window.__fluxdoLastPluginUrl
      : null;
    const candidates = await discoverPluginUrls();
    let scannedCount = 0;

    // 上次命中的插件 URL 仍在当前候选列表时优先探测 1 次，直接命中浏览器缓存。
    let remaining = candidates;
    if (!freshPlugin && lastPluginUrl && candidates.indexOf(lastPluginUrl) >= 0) {
      scannedCount++;
      const hit = await probePluginUrl(lastPluginUrl, false, null);
      if (hit) {
        hit.scannedCount = scannedCount;
        hit.discoverMs = Date.now() - discoverStart;
        return hit;
      }
      remaining = candidates.filter(function(u) { return u !== lastPluginUrl; });
    }

    // 参考网页端 HTTP/2 静态资源并行加载：并发拉取高优候选，任意命中立即取消其余请求。
    const concurrency = Math.min(8, remaining.length);
    if (concurrency <= 0) {
      return null;
    }
    const abortController = typeof AbortController === 'function' ? new AbortController() : null;
    const signal = abortController ? abortController.signal : null;
    let nextIndex = 0;
    let found = null;

    async function worker() {
      while (!found) {
        const idx = nextIndex++;
        if (idx >= remaining.length) return;
        const url = remaining[idx];
        const hit = await probePluginUrl(url, freshPlugin, signal);
        scannedCount++;
        if (hit && !found) {
          found = hit;
          if (abortController) {
            try { abortController.abort(); } catch (_) {}
          }
          return;
        }
      }
    }

    const workers = [];
    for (let i = 0; i < concurrency; i++) {
      workers.push(worker());
    }
    await Promise.all(workers);

    if (found) {
      found.scannedCount = scannedCount;
      found.discoverMs = Date.now() - discoverStart;
    }
    return found;
  }

  function extractFingerprintRunner(source) {
    // 端点上报调用的压缩函数名会随论坛构建变化(曾是 `_`,现为 `L`/`S`),
    // 不写死函数名,只匹配 `<任意标识符>("<端点>",{type:"POST",data:{visitor_id:` 这一稳定结构。
    const endpointMatch = source.match(/[A-Za-z_\$][\\w\$]*\\(\\s*["']([^"']+)["']\\s*,\\s*\\{\\s*type\\s*:\\s*["']POST["']\\s*,\\s*data\\s*:\\s*\\{\\s*visitor_id\\s*:/);
    if (!endpointMatch) {
      throw new Error('fingerprint endpoint not found');
    }

    // 泛化匹配内置 FingerprintJS IIFE 工厂：不写死压缩形参名(如 n/e)，
    // 按 `__esModule` 导出尾部反向定位同形参 `function(<param>){...}` 并验证可求值出 `.load()`。
    const esModuleRe = /Object\\.defineProperty\\(\\s*([A-Za-z_\$][\\w\$]*)\\s*,\\s*["']__esModule["']\\s*,\\s*\\{\\s*value\\s*:\\s*(?:!0|true)\\s*\\}\\s*\\)\\s*,\\s*\\1\\s*\\}/g;
    let endMatch;
    let fingerprint = null;
    while ((endMatch = esModuleRe.exec(source)) !== null) {
      const param = endMatch[1];
      const endIdx = endMatch.index + endMatch[0].length;
      const tail = source.slice(endIdx, endIdx + 16);
      if (!/^\\s*\\)?\\s*\\(\\s*\\{\\s*\\}\\s*\\)/.test(tail)) continue;
      const prefix = source.slice(0, endMatch.index);
      const escapedParam = param.replace(/\\\$/g, '\\\\\$');
      const startRe = new RegExp('function\\\\s*\\\\(\\\\s*' + escapedParam + '\\\\s*\\\\)\\\\s*\\\\{', 'g');
      const starts = [];
      let sm;
      while ((sm = startRe.exec(prefix)) !== null) {
        starts.push(sm.index);
      }
      for (let i = starts.length - 1; i >= 0; i--) {
        const candidate = source.slice(starts[i], endIdx);
        if (candidate.indexOf('visitorId') < 0 || candidate.indexOf('components') < 0) {
          continue;
        }
        try {
          const factory = (0, eval)('(' + candidate + ')');
          if (typeof factory !== 'function') continue;
          const instance = factory({});
          if (instance && typeof instance.load === 'function') {
            fingerprint = instance;
            break;
          }
        } catch (_) {}
      }
      if (fingerprint) break;
    }
    if (!fingerprint) {
      throw new Error('fingerprint engine not found');
    }
    return {
      endpoint: endpointMatch[1],
      fingerprint: fingerprint
    };
  }

  async function runFingerprintSource(plugin) {
    const collectStart = Date.now();
    const runner = extractFingerprintRunner(plugin.source);
    const agent = await runner.fingerprint.load();
    const result = await agent.get();
    const collectMs = Date.now() - collectStart;
    const data = {};
    Object.keys(result.components || {}).forEach(function(key) {
      data[key] = result.components[key] && result.components[key].value;
    });
    const postStart = Date.now();
    const post = await postForm(runner.endpoint, {
      visitor_id: result.visitorId,
      version: result.version,
      data: JSON.stringify(data)
    });
    post.endpoint = runner.endpoint;
    post.plugin = plugin.url;
    post.scannedCount = plugin.scannedCount;
    post.discoverMs = plugin.discoverMs;
    post.collectMs = collectMs;
    post.postMs = Date.now() - postStart;
    return post;
  }

  try {
    if (location.origin !== appBaseUrl) {
      return done({ ok: false, phase: 'origin', error: 'unexpected origin: ' + location.origin });
    }
    const plugin = await findFingerprintPlugin();
    if (!plugin) {
      return done({ ok: false, phase: 'discover', error: 'fingerprint plugin not found' });
    }
    const post = await runFingerprintSource(plugin);
    return done({
      ok: post && post.ok === true,
      phase: 'post',
      plugin: post && post.plugin,
      status: post && post.status,
      endpoint: post && post.endpoint,
      scannedCount: post && post.scannedCount,
      discoverMs: post && post.discoverMs,
      collectMs: post && post.collectMs,
      postMs: post && post.postMs
    });
  } catch (e) {
    var msg = String(e && e.message ? e.message : e);
    var st = e && typeof e.status === 'number' ? e.status : null;
    if (st === null) {
      var statusMatch = msg.match(/->\\s*(\\d{3})/);
      st = statusMatch ? parseInt(statusMatch[1], 10) : null;
    }
    var cfBlocked = Boolean(e && e.cfBlocked === true);
    var cfMitigated = e && e.cfMitigated ? String(e.cfMitigated) : '';
    var contentType = e && e.contentType ? String(e.contentType) : '';
    return done({
      ok: false,
      phase: 'exception',
      error: msg,
      status: st,
      cfBlocked: cfBlocked,
      cfMitigated: cfMitigated,
      contentType: contentType
    });
  }
})();
''';
  }
}
