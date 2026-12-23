import 'dart:async';
import 'dart:collection' show UnmodifiableListView;
import 'dart:convert';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/s.dart';
import '../../../services/network/cookie/webview_cookie_priming.dart';
import '../../../services/webview_render_gone.dart';
import '../../../services/webview_settings.dart';
import '../../../services/windows_webview_environment_service.dart';
import '../../../utils/link_launcher.dart';
import '../../../widgets/common/captcha_panel.dart';
import '../../../widgets/common/hcaptcha_layout_script.dart';
import '../models/cdk_models.dart';
import '../services/cdk_client.dart';
import 'cdk_project_widgets.dart';
import 'cdk_widgets.dart';

/// 确认和验证共用一个原生面板，只有官网要求做题时显示 WebView。
/// 设计依据: docs/cdk-integration.md
Future<String?> showCdkVerification(
  BuildContext context,
  CdkClient client,
  CdkProject project, {
  Future<String?> Function()? verify,
}) => showCaptchaSheet<String>(
  context: context,
  title: project.paid
      ? context.l10n.cdk_confirmPaid
      : context.l10n.cdk_confirmReceive,
  builder: (_) => CdkSessionContent(
    client: client,
    builder: (_) =>
        CdkClaimContent(client: client, project: project, verify: verify),
  ),
);

enum CdkVerificationPhase { confirmation, preparing, challenge, failed }

class CdkVerificationEvent {
  const CdkVerificationEvent(this.type, [this.value = '']);
  final String type;
  final String value;
}

typedef CdkChallengeBuilder = Widget Function(
  BuildContext context,
  ValueChanged<CdkVerificationEvent> onEvent,
);

/// 与平台视图分离的原生流程，可用模拟验证服务回归取消、重试和会话切换。
class CdkClaimContent extends StatefulWidget {
  const CdkClaimContent({
    super.key,
    required this.client,
    required this.project,
    this.verify,
    this.challengeBuilder,
  });
  final CdkClient client;
  final CdkProject project;
  final Future<String?> Function()? verify;
  final CdkChallengeBuilder? challengeBuilder;
  @override
  State<CdkClaimContent> createState() => _CdkClaimContentState();
}

class _CdkClaimContentState extends State<CdkClaimContent> {
  CdkVerificationPhase _phase = CdkVerificationPhase.confirmation;
  double? _challengeHeight;
  String _failure = '';
  int _attempt = 0;
  bool _finished = false;
  Timer? _timeout;
  late final _lifecycle = AppLifecycleListener(
    onStateChange: (state) {
      if (state == AppLifecycleState.hidden ||
          state == AppLifecycleState.paused ||
          state == AppLifecycleState.detached) {
        _interrupt();
      }
    },
  );

  bool get _running =>
      _phase == CdkVerificationPhase.preparing ||
      _phase == CdkVerificationPhase.challenge;

  @override
  void initState() {
    super.initState();
    _lifecycle;
  }

  void _interrupt() {
    if (_running) _fail('interrupted');
  }

  void _invalidate() {
    _finished = true;
    _attempt++;
    _timeout?.cancel();
  }

  void _cancel() {
    _invalidate();
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _attempt++;
    _timeout?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  void _fail(String reason) {
    if (!mounted || _finished) return;
    _timeout?.cancel();
    setState(() {
      _attempt++;
      _failure = reason;
      _phase = CdkVerificationPhase.failed;
    });
  }

  Future<void> _begin() async {
    if (_running || _finished) return;
    final attempt = ++_attempt;
    setState(() {
      _challengeHeight = null;
      _phase = CdkVerificationPhase.preparing;
    });
    _timeout = Timer(const Duration(seconds: 45), () {
      if (mounted && attempt == _attempt) _fail('timeout');
    });
    try {
      await widget.client.check();
      if (!mounted || attempt != _attempt) return;
      if (widget.verify != null) {
        final token = await widget.verify!();
        if (!mounted || attempt != _attempt) return;
        if (token == null) {
          _cancel();
        } else {
          await _event(CdkVerificationEvent('token', token), attempt);
        }
      }
    } catch (_) {
      if (mounted && attempt == _attempt) _fail('unavailable');
    }
  }

  Future<void> _event(CdkVerificationEvent event, int attempt) async {
    if (!mounted || _finished || !_running || attempt != _attempt) return;
    if (event.type == 'challenge') {
      _timeout?.cancel(); // 做题时遵循验证服务的有效期，不用加载超时打断用户。
      setState(() => _phase = CdkVerificationPhase.challenge);
    } else if (event.type == 'height') {
      final height = double.tryParse(event.value);
      if (height != null &&
          height.isFinite &&
          height > 0 &&
          height != _challengeHeight) {
        setState(() => _challengeHeight = height);
      }
    } else if (event.type == 'error') {
      _fail(event.value);
    } else if (event.type == 'token' &&
        event.value.isNotEmpty &&
        event.value.length <= 16384) {
      try {
        await widget.client.check();
        if (!mounted ||
            _finished ||
            attempt != _attempt ||
            !_running ||
            ModalRoute.of(context)?.isCurrent == false) {
          return;
        }
        _finished = true;
        _timeout?.cancel();
        Navigator.of(context).pop(event.value);
      } catch (_) {
        if (mounted && attempt == _attempt) _fail('unavailable');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = Theme.of(context);
    final p = widget.project;
    final attempt = _attempt;
    void onEvent(CdkVerificationEvent event) =>
        unawaited(_event(event, attempt));
    final failed = _phase == CdkVerificationPhase.failed;
    final challenge = _phase == CdkVerificationPhase.challenge;
    final errorText = switch (_failure) {
      'expired' => l.captcha_expired,
      'closed' => l.cdk_verifyClosed,
      'interrupted' => l.cdk_verifyInterrupted,
      'render_gone' => l.webview_renderGoneTitle,
      _ => l.cdk_verifyFailed,
    };
    return PopScope<String>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _invalidate();
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: _running
                ? CaptchaPanel(
                    phase: challenge
                        ? CaptchaPanelPhase.challenge
                        : CaptchaPanelPhase.loading,
                    contentHeight: challenge ? _challengeHeight : null,
                    message: challenge
                        ? l.cdk_verifyHint
                        : l.cdk_verifyPreparing,
                    child: widget.verify == null
                        ? KeyedSubtree(
                            key: ValueKey(attempt),
                            child: widget.challengeBuilder?.call(context, onEvent) ??
                                _CdkChallenge(
                                  client: widget.client,
                                  projectId: p.id,
                                  onEvent: onEvent,
                                ),
                          )
                        : null,
                  )
                : SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Symbols.key_rounded,
                              color: context.emphasis.accent,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                p.name,
                                style: t.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 24),
                        CdkPrice(project: p, prominent: true),
                        const SizedBox(height: 16),
                        CdkPerforation(color: t.colorScheme.outlineVariant),
                        const SizedBox(height: 16),
                        Text(
                          p.paid ? l.cdk_paidHint : l.cdk_freeHint,
                          style: t.textTheme.bodyMedium,
                        ),
                        if (failed) ...[
                          const SizedBox(height: 20),
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              errorText,
                              style: t.textTheme.bodyMedium?.copyWith(
                                color: t.colorScheme.error,
                              ),
                            ),
                          ),
                          TextButton.icon(
                            onPressed: () => launchExternalLink(
                              context,
                              '${CdkClient.origin}/receive/${p.id}',
                              mode: LinkOpenMode.inApp,
                            ),
                            icon: const Icon(Symbols.open_in_browser_rounded),
                            label: Text(l.cdk_openWebsite),
                          ),
                        ],
                        const SizedBox(height: 16),
                        Text(
                          l.cdk_captchaDisclosure,
                          style: t.textTheme.bodySmall,
                        ),
                        Wrap(
                          spacing: 8,
                          children: [
                            TextButton(
                              onPressed: () => launchExternalLink(
                                context,
                                'https://www.hcaptcha.com/privacy',
                                mode: LinkOpenMode.inApp,
                              ),
                              child: Text(l.cdk_captchaPrivacy),
                            ),
                            TextButton(
                              onPressed: () => launchExternalLink(
                                context,
                                'https://www.hcaptcha.com/terms',
                                mode: LinkOpenMode.inApp,
                              ),
                              child: Text(l.cdk_captchaTerms),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Row(
              children: [
                TextButton(onPressed: _cancel, child: Text(l.common_cancel)),
                const SizedBox(width: 16),
                if (!_running)
                  Expanded(
                    child: FilledButton(
                      onPressed: _begin,
                      child: Text(failed ? l.common_retry : l.common_confirm),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

bool isCdkVerificationUrl(Uri? url, String projectId) =>
    url != null &&
    url.scheme == 'https' &&
    url.hasAuthority &&
    url.host.isNotEmpty &&
    url.origin == CdkClient.origin &&
    url.userInfo.isEmpty &&
    url.path == '/receive/$projectId' &&
    url.query.isEmpty &&
    url.fragment.isEmpty;

class _CdkChallenge extends StatefulWidget {
  const _CdkChallenge({
    required this.client,
    required this.projectId,
    required this.onEvent,
  });
  final CdkClient client;
  final String projectId;
  final ValueChanged<CdkVerificationEvent> onEvent;
  @override
  State<_CdkChallenge> createState() => _CdkChallengeState();
}

class _CdkChallengeState extends State<_CdkChallenge> {
  InAppWebViewController? _controller;
  bool _primed = false;
  Uri get _url => Uri.parse('${CdkClient.origin}/receive/${widget.projectId}');

  @override
  void initState() {
    super.initState();
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    try {
      CdkClient.projectPath(widget.projectId);
      await widget.client.check();
      if (!mounted) return;
      final ready = await WebViewSettings.ensureWebViewReady(reportErrors: false);
      if (!mounted) return;
      if (!ready) {
        _send(const CdkVerificationEvent('error', 'unavailable'));
        return;
      }
      await WebViewCookiePriming.instance.prime(CdkClient.origin);
      await widget.client.check();
      if (mounted) setState(() => _primed = true);
    } catch (_) {
      _send(const CdkVerificationEvent('error', 'unavailable'));
    }
  }

  void _send(CdkVerificationEvent event) {
    if (mounted) widget.onEvent(event);
  }

  Future<bool> _trusted(InAppWebViewController controller) async =>
      isCdkVerificationUrl(
        Uri.tryParse('${await controller.getUrl()}'),
        widget.projectId,
      );

  Future<void> _install(InAppWebViewController controller) async {
    if (!mounted || !await _trusted(controller)) return;
    await widget.client.check();
    if (!mounted) return;
    final theme = Theme.of(context);
    final background = theme.colorScheme.surface
        .toARGB32()
        .toRadixString(16)
        .substring(2);
    await controller.evaluateJavascript(
      source: cdkVerificationScript(
        background: '#$background',
        dark: theme.brightness == Brightness.dark,
        expectedUrl: _url.toString(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_primed) return const SizedBox.expand();
    final theme = Theme.of(context);
    final background = theme.colorScheme.surface
        .toARGB32()
        .toRadixString(16)
        .substring(2);
    final url = _url.toString();
    final settings = WebViewSettings.visible
      ..supportZoom = false
      ..isInspectable = false
      ..useOnDownloadStart = false
      ..useShouldOverrideUrlLoading = true
      ..javaScriptHandlersForMainFrameOnly = true
      ..javaScriptHandlersOriginAllowList = {
        '^${RegExp.escape(CdkClient.origin)}\$',
      };
    return WebViewSettings.wrapWithScrollFix(
      InAppWebView(
        webViewEnvironment: WindowsWebViewEnvironmentService.instance.isSupported
            ? WindowsWebViewEnvironmentService.instance.environment
            : null,
        initialUrlRequest: URLRequest(url: WebUri(url)),
        initialSettings: settings,
        initialUserScripts: UnmodifiableListView<UserScript>([
          ...WebViewSettings.initialScripts(reportErrors: false),
          UserScript(
            source: cdkVerificationScript(
              background: '#$background',
              dark: theme.brightness == Brightness.dark,
              expectedUrl: url,
            ),
            injectionTime: UserScriptInjectionTime.AT_DOCUMENT_END,
            forMainFrameOnly: true,
          ),
        ]),
        onWebViewCreated: (controller) {
          _controller = controller;
          controller.addJavaScriptHandler(
            handlerName: 'cdkCaptcha',
            callback: (args) async {
              try {
                if (!mounted ||
                    args.length != 2 ||
                    args[0] is! String ||
                    args[1] is! String ||
                    !await _trusted(controller)) {
                  return null;
                }
                await widget.client.check();
                _send(
                  CdkVerificationEvent(args[0] as String, args[1] as String),
                );
              } catch (_) {
                _send(const CdkVerificationEvent('error', 'unavailable'));
              }
              return null;
            },
          );
        },
        shouldOverrideUrlLoading: (_, action) async {
          if (action.isForMainFrame != true) {
            return NavigationActionPolicy.ALLOW;
          }
          return isCdkVerificationUrl(
                Uri.tryParse('${action.request.url}'),
                widget.projectId,
              )
              ? NavigationActionPolicy.ALLOW
              : NavigationActionPolicy.CANCEL;
        },
        onLoadStop: (controller, _) async {
          try {
            await _install(controller);
            await WebViewSettings.injectScrollFix(controller);
          } catch (_) {
            _send(const CdkVerificationEvent('error', 'unavailable'));
          }
        },
        onReceivedError: (_, request, _) {
          if (request.isForMainFrame == true) {
            _send(const CdkVerificationEvent('error', 'network'));
          }
        },
        onReceivedHttpError: (_, request, _) {
          if (request.isForMainFrame == true) {
            _send(const CdkVerificationEvent('error', 'network'));
          }
        },
        onReceivedServerTrustAuthRequest: (_, challenge) =>
            WebViewSettings.handleServerTrustAuthRequest(challenge),
        onRenderProcessGone: WebViewRenderGone.onGone('cdk_verification', () {
          _controller = null;
          _send(const CdkVerificationEvent('error', 'render_gone'));
        }),
      ),
      getController: () => _controller,
    );
  }
}

/// 从官网页面获取公开配置，独立执行验证，绝不调用官网的领取回调。
String cdkVerificationScript({
  required String background,
  required bool dark,
  String? expectedUrl,
}) =>
    '''
(() => {
  if (${expectedUrl == null ? 'false' : 'typeof location === "object" && location.href !== ${jsonEncode(expectedUrl)}'}) return;
  if (!document.body || window.__fluxdoCdkCaptcha) return;
  window.__fluxdoCdkCaptcha = true;
  $hCaptchaLayoutScript
  const pending = [];
  const flush = () => {
    if (typeof window.flutter_inappwebview?.callHandler !== 'function') return;
    while (pending.length) {
      const item = pending.shift();
      window.flutter_inappwebview.callHandler('cdkCaptcha', item[0], item[1]);
    }
  };
  const send = (type, value) => {
    if (pending.length < 16) pending.push([type, value]);
    flush();
  };
  window.addEventListener?.('flutterInAppWebViewPlatformReady', flush);
  const panel = document.createElement('div');
  let attempts = 0;
  let started = false;
  let settled = false;
  let stopLayout;
  let observer;
  let timer;
  const stopWatch = () => {
    if (timer) { clearInterval(timer); timer = 0; }
    observer?.disconnect();
    observer = undefined;
  };
  const fail = reason => {
    if (settled) return;
    settled = true;
    stopWatch();
    stopLayout?.();
    send('error', reason);
  };
  const readFrameSitekey = () => {
    for (const frame of document.querySelectorAll('iframe[src]')) {
      try {
        const url = new URL(frame.src);
        if (url.protocol !== 'https:' || !(url.hostname === 'hcaptcha.com' || url.hostname.endsWith('.hcaptcha.com'))) continue;
        const sitekey = new URLSearchParams(url.hash.slice(1)).get('sitekey') || url.searchParams.get('sitekey');
        if (sitekey) return sitekey;
      } catch (_) {}
    }
    return null;
  };
  const start = (sitekey, renderFn) => {
    if (started || settled || !sitekey) return;
    started = true;
    stopWatch();
    // 隐藏既有业务页面，新建的验证题目仍由 hCaptcha 自己排版和处理交互。
    for (const node of document.body.children) {
      if (node === panel) continue;
      node.style.visibility = 'hidden';
      node.inert = true;
    }
    document.documentElement.style.background = ${jsonEncode(background)};
    document.body.style.background = ${jsonEncode(background)};
    document.body.style.margin = '0';
    if (!panel.parentNode) document.body.appendChild(panel);
    try {
      const widgetId = renderFn(panel, {
        sitekey, size: 'invisible', theme: ${jsonEncode(dark ? 'dark' : 'light')},
        callback: token => {
          if (settled) return;
          settled = true;
          stopLayout?.();
          send('token', token);
        },
        'open-callback': () => {
          if (settled) return;
          send('challenge', '');
          stopLayout?.();
          stopLayout = watchHCaptchaLayout(panel, height => send('height', String(height)));
        },
        'close-callback': () => fail('closed'),
        'expired-callback': () => fail('expired'),
        'chalexpired-callback': () => fail('expired'),
        'error-callback': () => fail('verification')
      });
      send('ready', '');
      window.hcaptcha.execute(widgetId);
    } catch (_) { fail('render'); }
  };
  const probe = () => {
    if (started || settled) return;
    const hc = window.hcaptcha;
    if (!hc || typeof hc.render !== 'function' || typeof hc.execute !== 'function') return;
    const rawRender = hc.__fluxdoRawRender || (hc.__fluxdoRawRender = hc.render.bind(hc));
    if (hc.__fluxdoOwner !== panel) {
      hc.__fluxdoOwner = panel;
      hc.render = (container, opts) => {
        if (!started && !settled && opts && typeof opts.sitekey === 'string' && opts.sitekey) {
          start(opts.sitekey, rawRender);
          return -1;
        }
        return rawRender(container, opts);
      };
    }
    const sitekey = readFrameSitekey();
    if (sitekey) start(sitekey, rawRender);
  };
  if (typeof MutationObserver === 'function') {
    observer = new MutationObserver(probe);
    observer.observe(document.documentElement || document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ['src'] });
  }
  timer = setInterval(() => {
    if (++attempts > 300) { fail('unavailable'); return; }
    probe();
  }, 100);
  probe();
})();
''';
