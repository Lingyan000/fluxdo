import 'dart:async';
import 'dart:io' show Platform;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../cf_challenge_service.dart';
import '../../cf_challenge_logger.dart';
import '../../cf_clearance_refresh_service.dart';
import '../../cf_clearance_authority.dart';
import '../../toast_service.dart';
import 'network_log_interceptor.dart';
import '../adapters/adapter_log_metadata.dart';
import '../adapters/platform_adapter.dart';
import '../adapters/webview_http_adapter.dart';
import '../cf_channel_trace_probe.dart';
import '../cookie/app_cookie_manager.dart';
import '../cookie/boundary_sync_service.dart';
import '../cookie/cookie_jar_service.dart';
import '../deadline_dio.dart';
import '../doh/network_settings_service.dart';
import '../system_proxy_service.dart';
import '../webview/session_compat_activator.dart';
import '../webview/webview_adapter_settings_service.dart';
import '../../../l10n/s.dart';
import '../exceptions/api_exception.dart';
import '../flux_request_spec.dart';
import '../health/network_health_controller.dart';

/// Cloudflare 验证拦截器
///
/// **为什么它不在恢复层里**(2026-08 评估结论,别再迁):
///
/// 恢复层的契约是"策略只产决策、Coordinator 统一执行重放",这对无状态恢复
/// (限流等待、瞬态重放、会话自愈、引擎降级)成立,但 CF 的重试**之后**还有
/// 三段有状态处置:
/// 1. 重试成功 → 广播 [CfChallengeService.clearanceResolvedAt],
///    BrowserTrustCoordinator 靠它 force 重跑被同一次 CF 挡下的 bootstrap;
/// 2. 重试仍被拦 → 在同一上下文里判断能否切兼容、弹询问、撤 skipWebViewAdapter,
///    **换传输方式再重放一次**;
/// 3. 兼容重放失败 → 回滚 sessionFallback,否则后续请求全锁死在坏通道上。
///
/// 第 2、3 步要求"拿到重试结果后决定下一次用什么传输方式,并在失败时回滚
/// 副作用",而策略拿不到重试结果——重放执行权在 Coordinator 手里。硬迁的
/// 三条路都有害:为单个策略给 RecoveryDecision 加变体会污染通用抽象;策略
/// 自己调 dio.fetch 违反"重放只有一处"这条铁律(等于把六个重放入口的病灶
/// 重新引入);拆成多策略靠预算串联会丢掉回滚的时序保证。
///
/// 所以现状是**终态**:恢复层管无状态重放,本拦截器管需要 UI 交互与传输
/// 切换的有状态恢复。分界由 RateLimitPolicy 的 isChallengeResponse 钩子
/// 划定——挑战型 429 放行给这里,真限流归恢复层。
class CfChallengeInterceptor extends Interceptor {
  CfChallengeInterceptor({required this.dio, required this.cookieJarService});

  final Dio dio;
  final CookieJarService cookieJarService;
  static bool _protocolMismatchPrompted = false;
  static bool _exitIpMismatchPrompted = false;
  static bool _rapidRechallengePrompted = false;

  @visibleForTesting
  static void resetMismatchPromptsForTesting() {
    _protocolMismatchPrompted = false;
    _exitIpMismatchPrompted = false;
    _rapidRechallengePrompted = false;
  }

  @visibleForTesting
  static void notifyChannelMismatchForTesting(CfChannelTraceReport? report) =>
      _notifyChannelMismatchIfNeeded(report);

  static void _notifyChannelMismatchIfNeeded(CfChannelTraceReport? report) {
    if (report == null) return;
    if (report.hasHttpProtocolMismatch) {
      _notifyProtocolMismatchIfNeeded(report);
      return;
    }
    if (report.hasExitIpMismatch) {
      unawaited(_notifyExitIpMismatchIfNeeded(report));
    }
  }

  static void _notifyProtocolMismatchIfNeeded(CfChannelTraceReport report) {
    if (_protocolMismatchPrompted) return;
    if (!identical(
      CfChannelTraceProbe.instance.protocolMismatchNotifier.value,
      report,
    )) {
      return;
    }
    if (!NetworkSettingsService.supportsWebViewSiteTunnel) return;
    final settings = NetworkSettingsService.instance;
    if (settings.current.webViewSiteTunnelEnabled ||
        settings.current.allowUncalibratedHttp3 ||
        settings.webViewUsesCoreMitm) {
      return;
    }
    _protocolMismatchPrompted = true;
    CfChallengeService.showGlobalMessage(
      S.current.cf_protocolMismatchHint(report.core.http!, report.webview.http!),
      isError: false,
      duration: const Duration(seconds: 8),
      actionLabel: S.current.cf_protocolMismatchEnableAction,
      bypassCooldown: true,
      onAction: () {
        unawaited(_enableSiteTunnelFromHint());
      },
    );
  }

  static Future<void> _notifyExitIpMismatchIfNeeded(
    CfChannelTraceReport report,
  ) async {
    if (_exitIpMismatchPrompted) return;
    final cfService = CfChallengeService();
    // 若当前已有模态确认弹窗在等待用户答复，先等弹窗结束，
    // 避免同一次失败出现两个互相竞争的「开启兼容」入口。
    if (cfService.isConfirmingSessionCompat) {
      final accepted = await cfService.waitForActiveSessionCompatPrompt();
      if (accepted == true) return;
    }
    if (_exitIpMismatchPrompted) return;
    final webview = WebViewAdapterSettingsService.instance;
    if (webview.effectiveEnabled) return;
    if (!identical(
      CfChannelTraceProbe.instance.exitIpMismatchNotifier.value,
      report,
    )) {
      return;
    }
    _exitIpMismatchPrompted = true;
    final settings = NetworkSettingsService.instance;
    final preferSiteTunnel =
        NetworkSettingsService.supportsWebViewSiteTunnel &&
        !settings.current.webViewSiteTunnelEnabled &&
        !settings.webViewUsesCoreMitm;
    if (preferSiteTunnel) {
      CfChallengeService.showGlobalMessage(
        S.current.cf_exitIpMismatchUseSiteTunnelHint,
        isError: false,
        duration: const Duration(seconds: 8),
        actionLabel: S.current.cf_exitIpMismatchEnableSiteTunnelAction,
        bypassCooldown: true,
        onAction: () {
          unawaited(enableSiteTunnelFromNotice());
        },
      );
      return;
    }
    CfChallengeService.showGlobalMessage(
      S.current.cf_exitIpMismatchHint,
      isError: false,
      duration: const Duration(seconds: 8),
      actionLabel: S.current.cf_exitIpMismatchEnableCompatAction,
      bypassCooldown: true,
      onAction: () {
        unawaited(enableSessionCompatFromExitIpNotice());
      },
    );
  }

  /// 短窗口内反复撞盾（即使单次重试曾拿到 200）且双通道探测未报告更具体的
  /// 协议/出口差异时，提供非阻断的「开启兼容」入口（开启自动切换时直接切换）。
  static Future<void> _notifyRapidRechallengeIfNeeded({
    required bool requestCanUseWebView,
  }) async {
    if (_rapidRechallengePrompted ||
        _exitIpMismatchPrompted ||
        _protocolMismatchPrompted) {
      return;
    }
    if (!requestCanUseWebView) return;
    final cfService = CfChallengeService();
    if (cfService.isConfirmingSessionCompat) {
      final accepted = await cfService.waitForActiveSessionCompatPrompt();
      if (accepted == true) return;
    }
    if (_rapidRechallengePrompted ||
        _exitIpMismatchPrompted ||
        _protocolMismatchPrompted) {
      return;
    }
    final webview = WebViewAdapterSettingsService.instance;
    if (webview.effectiveEnabled || cfService.sessionCompatPromptDeclined) {
      return;
    }

    if (webview.canAutoFallbackThisSession) {
      _rapidRechallengePrompted = true;
      final certOk = await canActivateSessionCompatWithCertCheck();
      if (!certOk) {
        _rapidRechallengePrompted = false;
        return;
      }
      if (webview.effectiveEnabled) return;
      webview.enableSessionFallback();
      CfChannelTraceProbe.instance.clearExitIpMismatch();
      cfService.resetRapidRechallengeState();
      CfChallengeService.showGlobalMessage(
        S.current.cf_sessionCompatAutoEnabled,
        isError: false,
        duration: const Duration(seconds: 6),
        actionLabel: S.current.cf_sessionCompatCloseAction,
        bypassCooldown: true,
        onAction: () {
          webview.disableSessionFallback();
          webview.suppressAutoFallbackForSession();
          scheduleMicrotask(() {
            ToastService.showInfo(S.current.cf_sessionCompatDisabled);
          });
        },
      );
      return;
    }

    _rapidRechallengePrompted = true;
    CfChallengeService.showGlobalMessage(
      S.current.cf_rapidRechallengeHint,
      isError: false,
      duration: const Duration(seconds: 8),
      actionLabel: S.current.cf_exitIpMismatchEnableCompatAction,
      bypassCooldown: true,
      onAction: () {
        unawaited(enableSessionCompatFromExitIpNotice());
      },
    );
  }

  static Future<void> _enableSiteTunnelFromHint() async {
    await enableSiteTunnelFromNotice();
  }

  /// 共享的 cookie 同步 Future：验证成功后只执行一次 sync
  static Future<void>? _activeSyncFuture;

  static const _mutationMethods = {'POST', 'PUT', 'DELETE', 'PATCH'};

  /// 验证成功后的共享 Cookie 同步（只执行一次）
  Future<void> _syncCookiesOnce({
    required int round,
    required String host,
  }) async {
    // 如果已有同步任务在进行，复用结果
    if (_activeSyncFuture != null) return _activeSyncFuture!;

    _activeSyncFuture = _doSync(round: round, host: host);
    try {
      return await _activeSyncFuture!;
    } finally {
      _activeSyncFuture = null;
    }
  }

  Future<void> _doSync({required int round, required String host}) async {
    try {
      await CfChallengeService().waitForCompletionCookieSync();
      // 已有值时直接复用；没有时只同步一次当前快照。验证入口可能直接
      // 放行而不签发 Cookie，不能等待续期，也不能因此拒绝原请求。
      final clearance = await cookieJarService.getCfClearance();
      if (clearance == null || clearance.isEmpty) {
        await BoundarySyncService.instance.syncFromWebView(
          cookieNames: {'cf_clearance'},
        );
      }
      CfChallengeService().resetHostConnectionsAfterVerification(
        host: host,
        round: round,
      );
    } catch (e) {
      CfChallengeLogger.log(
        '[INTERCEPTOR] Cookie sync unavailable; retrying with current cookies: $e',
        level: 'warning',
      );
    }
  }

  bool _shouldShowActionPrompt(RequestOptions options) {
    final spec = options.spec;
    if (spec.isSilent) return false;
    if (spec.hasExplicitErrorToast) {
      return spec.showErrorToast;
    }
    return _mutationMethods.contains(options.method.toUpperCase());
  }

  String _requestMode(RequestOptions options) {
    if (options.spec.isSilent) return 'silent';
    return _shouldShowActionPrompt(options) ? 'action' : 'data';
  }

  Future<CfVerificationState?> _verifyAndSync(RequestOptions options) async {
    final result = await CfChallengeService().verifyPage(
      presentation: options.spec.isSilent
          ? CfVerifyPresentation.pill
          : CfVerifyPresentation.blocking,
    );
    if (result?.reachedOrigin == true &&
        options.cancelToken?.isCancelled != true) {
      await _syncCookiesOnce(round: result!.round, host: options.uri.host);
    }
    return result;
  }

  static bool _isChallengeError(DioException error) {
    final status = error.response?.statusCode;
    return (status == 403 || status == 429) &&
        CfChallengeService.isCfChallengeResponse(error.response);
  }

  static DioException _retryFailure(
    Object error,
    RequestOptions options,
    CfVerificationState page,
  ) {
    if (error is! DioException) {
      return DioException(requestOptions: options, error: error);
    }
    // 保留最后一次重试的 HTTP 响应、状态码和栈，错误页按内嵌异常呈现。
    return _isChallengeError(error)
        ? error.copyWith(
            error: CfVerificationIneffectiveException(verification: page),
          )
        : error;
  }

  Future<void> _refreshCookieHeader(RequestOptions options) async {
    options.headers.remove('cookie');
    options.headers.remove('Cookie');

    final cookieHeader = await cookieJarService.getCookieHeaderForRequest(
      options.uri,
    );
    if (cookieHeader != null && cookieHeader.isNotEmpty) {
      options.headers['Cookie'] = cookieHeader;
    }
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final cancelled = err.requestOptions.cancelToken?.cancelError;
    if (cancelled != null) return handler.next(cancelled);
    final statusCode = err.response?.statusCode;

    // 检查是否标记跳过 CF 验证（防止重试后再次触发）
    final skipCfChallenge = err.requestOptions.spec.skipCfChallenge;

    // CF 速率限制规则的 action 配为 managed_challenge / js_challenge / challenge 时,
    // 触发后返回 429 + cf-mitigated: challenge + 挑战页,而不是 403。
    // 因此 403 / 429 都要走 CF 验证流程,由 isCfChallengeResponse 精确判定。
    if (!skipCfChallenge && _isChallengeError(err)) {
      // 备选提取 sitekey（从 403 响应体中）
      CfClearanceRefreshService().extractAndUpdateSitekey(
        err.response?.data?.toString() ?? '',
      );
      // 403 说明 cf_clearance 已失效，停止自动续期（避免与手动验证冲突）。
      // 这里不需要 await——真正要建验证 WebView 前，showManualVerify 内部
      // 会自己再 await 一次 stop()，确保销毁完成；后台入口需吞掉并记录销毁异常避免逃逸到 Zone。
      CfClearanceRefreshService().stopInBackground(reason: 'cf_challenge');

      final requestUrl = err.requestOptions.uri.toString();
      final requestMethod = err.requestOptions.method.toUpperCase();
      final requestTag = err.requestOptions.spec.requestTag;
      final logMessage =
          'CF Challenge detected: $requestMethod $requestUrl '
          '(status=$statusCode, silent=${err.requestOptions.spec.isSilent}, '
          'tag=${requestTag ?? '-'}, skipCsrf=${err.requestOptions.spec.skipCsrf})';
      debugPrint('[Dio] $logMessage');
      NetworkLogInterceptor.logCfChallenge(err);
      // 撞盾是排查网络问题的关键时刻:把此刻的通道健康全貌拍进日志,
      // 免得事后只有"某请求 403"这一条结果、没有引擎/降级/凭证状态。
      NetworkHealthController.instance.dumpToLog('cf_challenge_detected');
      // 命中 CF 盾时立即重读系统代理状态:若用户刚开/关了系统代理,
      // 下一个请求就能用一致的出口重试,而不是等 10s 周期刷新。
      SystemProxyService.instance.refresh();
      CfChallengeLogger.logInterceptorDetected(
        url: requestUrl,
        statusCode: statusCode!,
      );
      // 记录在位值被撞：本次请求携带的 cf_clearance 已被 CF 挑战（= 已死），
      // 打开换届窗口——之后 sync 可以替换它（过盾新值继位，或 Turnstile
      // 最新铸值无缝补位）。这里不做任何候选值判定、不分 403/429：
      // 撞了就过盾，语义见 CfClearanceAuthority。
      CfClearanceAuthority.instance.noteIncumbentChallenged(
        CfClearanceAuthority.extractFromCookieHeader(
          err.requestOptions.headers['Cookie']?.toString() ??
              err.requestOptions.headers['cookie']?.toString(),
        ),
      );
      final cfService = CfChallengeService();
      final rapidRechallengeCount = cfService.noteChallengeDetected();
      if (rapidRechallengeCount >=
              CfChallengeService.rapidRechallengeThreshold &&
          !WebViewAdapterSettingsService.instance.effectiveEnabled &&
          WebViewAdapterSettingsService.instance.canUseWebView(
            err.requestOptions.uri,
          )) {
        final canUseWebView = requestCanUseWebViewAdapter(err.requestOptions);
        unawaited(
          CfChannelTraceProbe.instance
              .probeIfNeeded(
                triggerPath: err.requestOptions.uri.path,
                triggerStatusCode: statusCode,
              )
              .then((report) async {
                if (report != null &&
                    (report.hasHttpProtocolMismatch ||
                        report.hasExitIpMismatch)) {
                  _notifyChannelMismatchIfNeeded(report);
                  return;
                }
                await _notifyRapidRechallengeIfNeeded(
                  requestCanUseWebView: canUseWebView,
                );
              }),
        );
      }
      final isSilent = err.requestOptions.spec.isSilent;
      final shouldShowActionPrompt = _shouldShowActionPrompt(
        err.requestOptions,
      );
      final requestMode = _requestMode(err.requestOptions);

      DioException cfException(CfChallengeException error) {
        return DioException(
          requestOptions: err.requestOptions,
          error: error,
          type: DioExceptionType.unknown,
        );
      }

      if (!cfService.autoVerifyEnabled) {
        CfChallengeLogger.log(
          '[INTERCEPTOR] Auto verify disabled, rejecting: '
          '$requestMethod $requestUrl mode=$requestMode',
        );
        return handler.reject(
          cfException(CfChallengeException(autoVerifyDisabled: true)),
        );
      }

      // 注:这里刻意**不**用 NetworkHealthController.hasForegroundUi 提前判掉
      // 无 UI 环境。它的判据是 navigatorKey.currentContext,而主 isolate 启动
      // 早期那也是 null —— 提前 reject 会毁掉"启动时撞盾、等 context 就绪后
      // 补弹验证"这条路径(启动窗口恰恰是验证最该成功的时候)。
      // 无 UI 环境由 showManualVerify 内部的 10s context 等待上限收口。

      if (cfService.isInCooldown) {
        debugPrint('[Dio] CF Challenge in cooldown, rejecting request');
        CfChallengeLogger.log(
          '[INTERCEPTOR] Cooldown after 403: $requestMethod $requestUrl '
          'mode=$requestMode',
        );
        if (shouldShowActionPrompt) {
          CfChallengeService.showGlobalMessage(
            S.current.cf_operationBlockedByChallenge,
          );
        }
        return handler.reject(
          cfException(CfChallengeException(inCooldown: true)),
        );
      }

      // 自动触发的验证一律先在后台尝试：静默请求只显示胶囊；页面数据/操作
      // 请求是用户正在等的，立即显示状态，需要人工操作时再弹出验证面板。
      // (Windows 曾因插件析构竞态崩溃 0xc0000005 禁用过静默后台验证;
      // vendored 插件的 aliveGuard/TextureBridge 修复落地后恢复。)
      final result = await DeadlineDio.waitForCfVerification(
        err.requestOptions,
        _verifyAndSync(err.requestOptions),
      );
      // 验证由多请求共享；本请求超时不关闭验证页面，但结束后不能
      // 再重放已经取消的请求或切换它的传输方式。
      final cancelled = err.requestOptions.cancelToken?.cancelError;
      if (cancelled != null) return handler.next(cancelled);

      if (result != null && result.reachedOrigin) {
        // 各自重试自己的原始请求（每个请求 URL/参数不同，无法共享）
        final retryOptions = err.requestOptions;
        try {
          retryOptions.extra[FluxRequestKeys.skipCfChallenge] = true;
          // 绕过 RequestScheduler 的 CF 冻结判定。retry 时序上 isVerifying 已经
          // 复位为 false，但加这个标记是双保险，防止未来逻辑变更引入 race。
          retryOptions.extra[FluxRequestKeys.skipCfBlock] = true;
          retryOptions.extra.remove(networkAdapterLogExtraKey);
          retryOptions.extra.remove(WebViewHttpAdapter.decodedPreloadedExtraKey);
          retryOptions.extra.remove(
            WebViewAdapterSettingsService.bindSessionFallbackOnDispatchExtraKey,
          );
          retryOptions.extra.remove(
            WebViewAdapterSettingsService.sessionFallbackGenerationExtraKey,
          );
          AppCookieManager.clearWebViewAdapterMark(retryOptions.extra);
          // 清除原始请求中残留的 cookie header，并补上最新 Cookie。
          // 这样即使 dio.fetch 不重新经过 CookieManager，也不会继续发送旧值。
          await _refreshCookieHeader(retryOptions);
          final cancelled = retryOptions.cancelToken?.cancelError;
          if (cancelled != null) return handler.next(cancelled);
          // 诊断：记录 CookieJar 中的 cookie 名称和 cf_clearance 状态
          final cookieHeader =
              retryOptions.headers['Cookie']?.toString() ??
              retryOptions.headers['cookie']?.toString();
          final hasCfClearance =
              cookieHeader?.contains('cf_clearance=') ?? false;
          final cookieNames = cookieHeader
              ?.split('; ')
              .map((c) => c.split('=').first)
              .join(', ');
          debugPrint(
            '[Dio] Retry cookies: ${hasCfClearance ? "✓ 包含 cf_clearance" : "⚠️ 缺少 cf_clearance"}, '
            'names=[$cookieNames], total=${cookieHeader?.length ?? 0} chars',
          );
          final webViewSettings = WebViewAdapterSettingsService.instance;
          final wasCompatEnabledBeforeRetry = webViewSettings.effectiveEnabled;
          final willRetryViaWebView =
              wasCompatEnabledBeforeRetry &&
              requestCanUseWebViewAdapter(retryOptions);
          // 若同波次已有其他请求开启尚未确认的临时兼容模式，当前同伴的首次重试
          // 也将走 WebView，需登记为同代参与者；同时开启派发期按需绑定，若发出
          // 瞬间才命中刚开启的临时兼容，将在实际派发到 WebView 时锁定精确代次，
          // 绝不在成功后补登记而误确认新一代。
          final firstRetryFallbackGeneration = willRetryViaWebView
              ? webViewSettings.joinPendingSessionFallbackIfActive()
              : null;
          if (firstRetryFallbackGeneration != null) {
            retryOptions.extra[WebViewAdapterSettingsService
                    .sessionFallbackGenerationExtraKey] =
                firstRetryFallbackGeneration;
          }
          retryOptions.extra[WebViewAdapterSettingsService
                  .bindSessionFallbackOnDispatchExtraKey] =
              true;
          if (Platform.isWindows && willRetryViaWebView) {
            // Windows 验证页关闭后 SiteWebViewRuntime 需等 1.2s WebView2 析构
            // 冷却结束才会 resume；跳过等待会立即收到已完成的 interrupted 取消租约。
            await DeadlineDio.waitForCfVerification(
              retryOptions,
              cfService.waitForManualTeardown(),
            );
            final cancelledAfterTeardown =
                retryOptions.cancelToken?.cancelError;
            if (cancelledAfterTeardown != null) {
              retryOptions.extra.remove(
                WebViewAdapterSettingsService
                    .bindSessionFallbackOnDispatchExtraKey,
              );
              final boundGeneration =
                  retryOptions.extra.remove(
                        WebViewAdapterSettingsService
                            .sessionFallbackGenerationExtraKey,
                      )
                      as int?;
              webViewSettings.releaseFailedSessionFallback(boundGeneration);
              return handler.next(cancelledAfterTeardown);
            }
          }
          final Response<dynamic> response;
          int? boundFirstRetryGeneration;
          try {
            response = await dio.fetch(retryOptions);
          } catch (_) {
            retryOptions.extra.remove(
              WebViewAdapterSettingsService
                  .bindSessionFallbackOnDispatchExtraKey,
            );
            final failedGeneration =
                retryOptions.extra.remove(
                      WebViewAdapterSettingsService
                          .sessionFallbackGenerationExtraKey,
                    )
                    as int?;
            webViewSettings.releaseFailedSessionFallback(failedGeneration);
            rethrow;
          } finally {
            retryOptions.extra.remove(
              WebViewAdapterSettingsService
                  .bindSessionFallbackOnDispatchExtraKey,
            );
          }
          boundFirstRetryGeneration =
              retryOptions.extra.remove(
                    WebViewAdapterSettingsService
                        .sessionFallbackGenerationExtraKey,
                  )
                  as int?;
          if (boundFirstRetryGeneration != null) {
            final confirmResult = webViewSettings.confirmSessionFallback(
              boundFirstRetryGeneration,
            );
            _showSessionCompatPromptIfNeeded(confirmResult, webViewSettings);
          }
          CfChallengeLogger.logInterceptorRetry(
            url: requestUrl,
            page: result,
            success: true,
            statusCode: response.statusCode,
          );
          // 广播:Dio 侧真实重试成功。供 BrowserTrustCoordinator
          // 感知"CF 已解决",从而 force 重跑因同一 CF 失败的 WebView session bootstrap。
          if (!webViewSettings.effectiveEnabled) {
            CfChannelTraceProbe.instance.clearExitIpMismatch();
          }
          cfService.clearanceResolvedAt.value = DateTime.now();
          return handler.resolve(response);
        } catch (e) {
          final cancelled = retryOptions.cancelToken?.cancelError;
          if (cancelled != null) return handler.next(cancelled);
          final retryError = _retryFailure(e, retryOptions, result);
          final retryStillBlockedByCf =
              retryError.error is CfVerificationIneffectiveException;
          final retryUsedWebView =
              getRequestAdapterLogName(retryOptions) ==
              AdapterType.webview.name;

          // 验证放行但原生通道重试仍被 CF 拒绝：后台异步触发一次双通道
          // /cdn-cgi/trace 脱敏对照（带强冷却与单飞，零阻塞），定位出口或指纹差异。
          if (retryStillBlockedByCf &&
              !retryUsedWebView &&
              WebViewAdapterSettingsService.instance.canUseWebView(
                retryOptions.uri,
              )) {
            unawaited(
              CfChannelTraceProbe.instance
                  .probeIfNeeded(
                    triggerPath: retryOptions.uri.path,
                    triggerStatusCode: retryError.response?.statusCode,
                  )
                  .then(_notifyChannelMismatchIfNeeded),
            );
          }

          // 验证入口已无盾，原生链路仍被 CF 拒绝。浏览器与原生通道的
          // 放行结果可能不同：开启自动切换开关时直接切入临时兼容模式并给带
          // 关闭操作的提示；默认关闭时仅对用户可见请求询问一次。
          // 若上一跳重试本身已走 WebView 适配器，则不再重复重放，也不撤销
          // 调用前已存在的临时兼容模式。
          if (retryStillBlockedByCf &&
              !retryUsedWebView &&
              !isSilent &&
              requestCanUseWebViewAdapter(retryOptions)) {
            final webViewSettings = WebViewAdapterSettingsService.instance;
            final alreadyEffectiveBeforePrompt =
                webViewSettings.effectiveEnabled;
            final autoFallback =
                !alreadyEffectiveBeforePrompt &&
                webViewSettings.canAutoFallbackThisSession;
            var shouldFallback =
                alreadyEffectiveBeforePrompt ||
                autoFallback ||
                await cfService.confirmSessionCompatibilityMode();
            final cancelled = retryOptions.cancelToken?.cancelError;
            if (cancelled != null) return handler.next(cancelled);
            if (shouldFallback && !webViewSettings.effectiveEnabled) {
              shouldFallback = await canActivateSessionCompatWithCertCheck();
              final cancelledAfterCert = retryOptions.cancelToken?.cancelError;
              if (cancelledAfterCert != null) {
                return handler.next(cancelledAfterCert);
              }
            }
            if (shouldFallback) {
              final fallbackGeneration = webViewSettings
                  .joinOrActivateSessionFallback(autoFallback: autoFallback);
              CfChannelTraceProbe.instance.clearExitIpMismatch();
              cfService.resetRapidRechallengeState();
              // 撤销原请求的"禁走 WebView 适配器"标记,这一行才是让重放
              // 真正改走浏览器网络栈的开关。
              retryOptions.extra.remove(FluxRequestKeys.skipWebViewAdapter);
              retryOptions.extra.remove(networkAdapterLogExtraKey);
              retryOptions.extra.remove(
                WebViewHttpAdapter.decodedPreloadedExtraKey,
              );
              // 保留派发期重绑能力：若二次重放在等待 teardown/排队期间发生换代，
              // 实际进入 WebView 适配器时释放旧代并绑定当前激活代次。
              retryOptions.extra[WebViewAdapterSettingsService
                      .bindSessionFallbackOnDispatchExtraKey] =
                  true;
              if (fallbackGeneration != null) {
                retryOptions.extra[WebViewAdapterSettingsService
                        .sessionFallbackGenerationExtraKey] =
                    fallbackGeneration;
              } else {
                retryOptions.extra.remove(
                  WebViewAdapterSettingsService
                      .sessionFallbackGenerationExtraKey,
                );
              }
              AppCookieManager.clearWebViewAdapterMark(retryOptions.extra);
              try {
                if (Platform.isWindows) {
                  await DeadlineDio.waitForCfVerification(
                    retryOptions,
                    cfService.waitForManualTeardown(),
                  );
                  final cancelledAfterTeardown =
                      retryOptions.cancelToken?.cancelError;
                  if (cancelledAfterTeardown != null) {
                    retryOptions.extra.remove(
                      WebViewAdapterSettingsService
                          .bindSessionFallbackOnDispatchExtraKey,
                    );
                    final boundGeneration =
                        retryOptions.extra.remove(
                              WebViewAdapterSettingsService
                                  .sessionFallbackGenerationExtraKey,
                            )
                            as int?;
                    webViewSettings.releaseFailedSessionFallback(
                      boundGeneration,
                    );
                    return handler.next(cancelledAfterTeardown);
                  }
                }
                final fallbackResponse = await dio.fetch(retryOptions);
                final boundFallbackGeneration =
                    retryOptions.extra.remove(
                          WebViewAdapterSettingsService
                              .sessionFallbackGenerationExtraKey,
                        )
                        as int?;
                final confirmResult = webViewSettings.confirmSessionFallback(
                  boundFallbackGeneration,
                );
                _showSessionCompatPromptIfNeeded(
                  confirmResult,
                  webViewSettings,
                );
                CfChallengeLogger.logInterceptorRetry(
                  url: requestUrl,
                  success: true,
                  statusCode: fallbackResponse.statusCode,
                  page: result,
                  compatibility: true,
                );
                return handler.resolve(fallbackResponse);
              } catch (fallbackError) {
                final boundFallbackGeneration =
                    retryOptions.extra.remove(
                          WebViewAdapterSettingsService
                              .sessionFallbackGenerationExtraKey,
                        )
                        as int?;
                // 会话级兼容必须以同波次真实请求成功为准；仅当同代所有参与者
                // 全部失败且无一成功时才回滚，避免并发请求互相误关或跨代误判。
                webViewSettings.releaseFailedSessionFallback(
                  boundFallbackGeneration,
                );
                CfChallengeLogger.logInterceptorRetry(
                  url: requestUrl,
                  success: false,
                  statusCode: fallbackError is DioException
                      ? fallbackError.response?.statusCode
                      : null,
                  page: result,
                  compatibility: true,
                );
                return handler.reject(
                  _retryFailure(fallbackError, retryOptions, result),
                );
              } finally {
                retryOptions.extra.remove(
                  WebViewAdapterSettingsService
                      .bindSessionFallbackOnDispatchExtraKey,
                );
              }
            }
          }

          // 诊断：记录完整的重试失败信息
          if (e is DioException) {
            debugPrint(
              '[Dio] Retry failed: status=${e.response?.statusCode}, '
              'type=${e.type}, url=${e.requestOptions.uri}',
            );
            if (e.response?.statusCode == 403 ||
                e.response?.statusCode == 429) {
              debugPrint(
                '[Dio] Verification entry is clear, but API retry returned ${e.response?.statusCode}',
              );
              // 以真实重试仍命中 CF 为冷却依据。入口无盾不保证 API 放行，
              // 也不保证本轮有新 Cookie；避免立刻反复打开同一个验证入口。
              if (retryStillBlockedByCf) {
                cfService.startIneffectiveClearanceCooldown();
                // 仅记录这次重试实际携带的值；可能没有 clearance，不能把
                // 「Cookie 未签发」本身当成失败或拉黑依据。
                CfClearanceAuthority.instance.noteIncumbentChallenged(
                  CfClearanceAuthority.extractFromCookieHeader(
                    retryOptions.headers['Cookie']?.toString() ??
                        retryOptions.headers['cookie']?.toString(),
                  ),
                );
                CfChallengeLogger.log(
                  '[INTERCEPTOR] Origin verification finished but API still challenged '
                  '(retry ${e.response?.statusCode}), entering cooldown: '
                  '$requestMethod $requestUrl',
                  level: 'warning',
                );
                if (shouldShowActionPrompt) {
                  CfChallengeService.showGlobalMessage(
                    S.current.cf_challengeNotEffective,
                  );
                }
              }
            }
          } else {
            debugPrint('[Dio] Retry failed (non-Dio): $e');
          }
          CfChallengeLogger.logInterceptorRetry(
            url: requestUrl,
            success: false,
            page: result,
            statusCode: retryError.response?.statusCode,
          );
          return handler.reject(retryError);
        }
      }

      if (result == null) {
        if (cfService.isInCooldown) {
          CfChallengeLogger.log(
            '[INTERCEPTOR] Verification skipped by cooldown: '
            '$requestMethod $requestUrl mode=$requestMode',
          );
          if (shouldShowActionPrompt) {
            CfChallengeService.showGlobalMessage(
              S.current.cf_operationBlockedByChallenge,
            );
          }
          return handler.reject(
            cfException(CfChallengeException(inCooldown: true)),
          );
        }

        // 无 context（应用刚启动，context 还没设置好）
        debugPrint(
          '[Dio] CF Challenge: no context available, cannot show verify page',
        );
        CfChallengeLogger.log('[INTERCEPTOR] No context available');
        if (shouldShowActionPrompt) {
          CfChallengeService.showGlobalMessage(
            S.current.cf_cannotOpenVerifyPage,
          );
        }
        return handler.reject(
          cfException(CfChallengeException(cause: '无法获取 context，验证页面未展示')),
        );
      }

      // 用户取消或验证失败。页面数据请求交给 ErrorView 展示按钮；操作请求给即时提示；静默请求不打扰。
      CfChallengeLogger.log(
        '[INTERCEPTOR] Verification ended: ${result.stage.name}, '
        '$requestMethod $requestUrl mode=$requestMode',
      );
      if (shouldShowActionPrompt) {
        CfChallengeService.showGlobalMessage(result.label(S.current));
      }
      return handler.reject(
        cfException(
          CfChallengeException(
            userCancelled: result.stage == CfVerificationStage.cancelled,
            verification: result,
          ),
        ),
      );
    }

    handler.next(err);
  }

  void _showSessionCompatPromptIfNeeded(
    ({bool shouldPrompt, bool autoFallback}) confirmResult,
    WebViewAdapterSettingsService webViewSettings,
  ) {
    if (!confirmResult.shouldPrompt) return;
    if (confirmResult.autoFallback) {
      CfChallengeService.showGlobalMessage(
        S.current.cf_sessionCompatAutoEnabled,
        isError: false,
        duration: const Duration(seconds: 6),
        actionLabel: S.current.cf_sessionCompatCloseAction,
        bypassCooldown: true,
        onAction: () {
          webViewSettings.disableSessionFallback();
          webViewSettings.suppressAutoFallbackForSession();
          scheduleMicrotask(() {
            ToastService.showInfo(S.current.cf_sessionCompatDisabled);
          });
        },
      );
    } else {
      CfChallengeService.showGlobalMessage(
        S.current.cf_sessionCompatEnabled,
        isError: false,
        duration: const Duration(seconds: 5),
        actionLabel: S.current.cf_sessionCompatCloseAction,
        bypassCooldown: true,
        onAction: () {
          webViewSettings.disableSessionFallback();
          scheduleMicrotask(() {
            ToastService.showInfo(S.current.cf_sessionCompatDisabled);
          });
        },
      );
    }
  }
}
