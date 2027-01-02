import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/s.dart';
import '../services/browser_trust_coordinator.dart';
import '../services/credential_store_service.dart';
import '../services/discourse/discourse_service.dart';
import '../services/navigation/app_route_observer.dart';
import '../services/toast_service.dart';
import '../services/user_api_key_login_flow.dart';
import '../utils/blur_config.dart';
import '../widgets/auth/webview_login_dialog.dart';
import '../widgets/auth/login_form.dart';
import '../widgets/auth/two_factor_dialog.dart';
import '../widgets/common/ambient_background.dart';
import '../widgets/common/floating_logo.dart';


import 'qr_login_scan_page.dart';
import 'webview_login_page.dart';

/// linux.do 原生登录页。
///
/// 主路径走 [DiscourseService.loginWithPassword] (在 `_LoginMixin` 里),
/// 不加载 Discourse Ember bundle, 绕开 iOS 15 的 ES2022 `static{}` 兼容问题。
///
/// 流程对齐 linux.do 网页:
/// 1. 弹 hcaptcha 人机验证 (mini WebView, 只加载几 KB hcaptcha widget)
/// 2. POST /hcaptcha/create.json 用 token 换 h_captcha_temp_id cookie
/// 3. POST /session.json 真正登录
/// 4. 2FA 用户弹 TOTP dialog 再次提交
///
/// 失败 / 高级场景 (OAuth / 注册 / 找回密码 / 2FA 走 backup code 等) 兜底跳
/// [WebViewLoginPage]。
///
/// linux.do 的 hcaptcha sitekey 写死, 后续可从 PreloadedDataService 动态拿。
const String _kLinuxDoHcaptchaSiteKey = 'a776b4ac-8c4c-441e-986a-c6ee9ed8cf08';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> with TickerProviderStateMixin {
  String? _savedUsername;
  String? _savedPassword;
  bool _credentialsLoaded = false;
  bool _browserAuthLaunching = false;
  bool _passwordSubmitting = false;
  LoginSubmissionPhase? _submissionPhase;
  final _webLogin = GlobalKey<WebViewLoginHostState>();

  late final AnimationController _entryController;
  final List<Animation<double>> _fade = [];
  final List<Animation<Offset>> _slide = [];

  @override
  void initState() {
    super.initState();
    _setupEntryAnimations();
    _loadSavedCredentials();
    // 登出时会停止静默续期；进入登录页后若已有 sitekey，恢复 Turnstile 预热，
    // 让用户在填写凭据与人机验证期间提前准备好 cf_clearance。
    BrowserTrustCoordinator.instance.startClearanceRefresh(
      reason: 'login_page_open',
    );
  }

  /// staggered 入场动画 (对齐 onboarding 的节奏)
  void _setupEntryAnimations() {
    _entryController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    for (var i = 0; i < 5; i++) {
      final start = i * 0.12;
      final end = (start + 0.6).clamp(0.0, 1.0);
      _fade.add(
        Tween<double>(begin: 0, end: 1).animate(
          CurvedAnimation(
            parent: _entryController,
            curve: Interval(start, end, curve: Curves.easeOut),
          ),
        ),
      );
      _slide.add(
        Tween<Offset>(begin: const Offset(0, 0.12), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _entryController,
            curve: Interval(start, end, curve: Curves.easeOutCubic),
          ),
        ),
      );
    }
    _entryController.forward();
  }

  @override
  void dispose() {
    if (identical(
      UserApiKeyLoginFlow.instance.onFlowFinished,
      _onBrowserAuthFinished,
    )) {
      UserApiKeyLoginFlow.instance.onFlowFinished = null;
    }
    _entryController.dispose();
    super.dispose();
  }

  /// 浏览器授权登录:拉起系统浏览器打开 /user-api-key/new,授权后
  /// 深链 fluxdo://auth_redirect 回 App,由 UserApiKeyLoginFlow 完成
  /// OTP 兑换与登录收口,这里只负责发起和成功后 pop。
  Future<void> _loginWithBrowserAuth() async {
    if (_browserAuthLaunching) return;
    setState(() => _browserAuthLaunching = true);
    UserApiKeyLoginFlow.instance.onFlowFinished = _onBrowserAuthFinished;
    try {
      // 首次会懒生成 RSA 密钥对(isolate),可能耗时数秒
      final launched = await UserApiKeyLoginFlow.instance.start();
      if (!launched && mounted) {
        ToastService.showError(context.l10n.common_cannotOpenBrowser);
      }
    } finally {
      if (mounted) setState(() => _browserAuthLaunching = false);
    }
  }

  void _onBrowserAuthFinished(bool success) {
    if (success && mounted) {
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _loadSavedCredentials() async {
    try {
      final saved = await CredentialStoreService().load();
      if (!mounted) return;
      setState(() {
        _savedUsername = saved.username;
        _savedPassword = saved.password;
        _credentialsLoaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _credentialsLoaded = true);
    }
  }

  /// 表单提交回调。返 true 表示走完成功路径并已 pop, false 留在表单。
  Future<bool> _handleSubmit({
    required String identifier,
    required String password,
    required bool rememberCredentials,
  }) async {
    if (_passwordSubmitting) return false;
    setState(() => _passwordSubmitting = true);
    try {
      return await _loginWithPassword(
        identifier,
        password,
        rememberCredentials,
      );
    } finally {
      if (mounted) {
        setState(() {
          _passwordSubmitting = false;
          _submissionPhase = null;
        });
      }
    }
  }

  Future<bool> _loginWithPassword(
    String identifier,
    String password,
    bool rememberCredentials,
  ) async {
    final service = DiscourseService();

    // hcaptcha endpoint: 从 SharedPreferences 拿 (站长改 mount 时填到设置里);
    // 没配就让 dialog 用内置 fallback 列表 (/captcha/hcaptcha/create.json →
    // /hcaptcha/create.json)。读 prefs 直接走 SharedPreferences (不依赖
    // riverpod, LoginPage 是普通 StatefulWidget)。
    final prefs = await SharedPreferences.getInstance();
    final hcaptchaEndpoint = prefs.getString('pref_hcaptcha_create_endpoint');
    if (!mounted || ModalRoute.of(context)?.isActive == false) return false;

    // Step 1-3: WebView 内 JS 全流程登录 (csrf → hcaptcha/create → session)。
    // 不在请求前强求 cf_clearance（源站无盾放行时 /challenge 返回 404 且不签发
    // clearance，强求会死锁）；若登录请求真实命中 CF 挑战，由 WebViewLoginHost 内部
    // 识别响应特征后按需拉起验证并重试。
    final result = await _webLogin.currentState!.show(
      siteKey: _kLinuxDoHcaptchaSiteKey,
      identifier: identifier,
      password: password,
      hcaptchaCreateEndpoint: hcaptchaEndpoint,
      onProgress: (phase) {
        if (mounted && _submissionPhase != phase) {
          setState(() => _submissionPhase = phase);
        }
      },
      onNeedSecondFactor: (need) => showTwoFactorDialog(
        context,
        hint: need.totpEnabled
            ? context.l10n.login_totpHint
            : context.l10n.login_secondFactorRequired,
        onUseBackupCode: () => _loginWithWebView(),
      ),
    );
    if (!mounted || ModalRoute.of(context)?.isActive == false) return false;
    if (result.status == WebViewLoginStatus.canceled) {
      return false;
    }

    if (result.status == WebViewLoginStatus.success) {
      // dialog 已把会话 cookie (_t/_forum_session) 同步落 jar,
      // 这里复用收尾: AuthSession.advance → setToken → 预加载数据 → 登录广播。
      await service.finalizeNativeLoginSuccess(identifier);
      // 保存账号密码 (可选)
      if (rememberCredentials) {
        try {
          await CredentialStoreService().save(identifier, password);
        } catch (e) {
          debugPrint('[LoginPage] 保存账号失败,不影响登录: $e');
        }
      }
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return true;
      ToastService.showSuccess(S.current.webviewLogin_loginSuccess);
      Navigator.of(context).pop(true);
      return true;
    }

    // 失败 — toast 出来
    _showFailureToast(
      LoginFailure(
        result.loginErrorKind ?? LoginErrorKind.unknown,
        message: result.errorMessage,
      ),
    );
    return false;
  }

  void _showFailureToast(LoginFailure f) {
    final msg = switch (f.kind) {
      LoginErrorKind.invalidCredentials =>
        context.l10n.login_invalidCredentials,
      LoginErrorKind.secondFactorRequired =>
        f.message ?? context.l10n.login_secondFactorFailed,
      LoginErrorKind.notActivated => context.l10n.login_notActivated(
        f.sentToEmail ?? '',
      ),
      LoginErrorKind.notApproved => context.l10n.login_notApproved,
      LoginErrorKind.passwordExpired => context.l10n.login_passwordExpired,
      LoginErrorKind.network => f.message ?? context.l10n.login_networkError,
      LoginErrorKind.unknown => f.message ?? context.l10n.login_failed,
    };
    ToastService.showError(msg);
  }

  Future<void> _loginWithWebView([String? initialUrl]) async {
    final result = await Navigator.of(context).push<bool>(
      InteractionPageRoute(
        settings: const RouteSettings(arguments: ExternalStateRoute()),
        builder: (_) => WebViewLoginPage(initialUrl: initialUrl),
      ),
    );
    if (result == true && mounted) {
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _clearSavedCredentials() async {
    await CredentialStoreService().clear();
    if (!mounted) return;
    setState(() {
      _savedUsername = null;
      _savedPassword = null;
    });
    ToastService.showSuccess(context.l10n.login_savedCredentialsCleared);
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final scheme = theme.colorScheme;

    return FluxScaffold(
      body: Stack(
        children: [
          const AmbientBackground(),
          PopScope<Object?>(
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) _webLogin.currentState?.cancel();
            },
            child: WebViewLoginHost(key: _webLogin),
          ),
          SafeArea(
            child: Stack(
              children: [
                // 左上返回
                Positioned(
                  top: 4,
                  left: 4,
                  child: _entry(
                    0,
                    AmbientIconButton(
                      icon: AppIcons.back,
                      tooltip: context.l10n.common_back,
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                  ),
                ),
                // 右上清除保存的账号
                if (_credentialsLoaded && _savedUsername != null)
                  Positioned(
                    top: 4,
                    right: 4,
                    child: _entry(
                      0,
                      AmbientIconButton(
                        icon: AppIcons.trash,
                        tooltip: context.l10n.login_clearSavedCredentials,
                        onPressed: _passwordSubmitting
                            ? null
                            : _clearSavedCredentials,
                      ),
                    ),
                  ),
                // 主内容
                Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 28,
                      vertical: 32,
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 440),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _entry(
                            0,
                            const Center(
                              child: FloatingLogo(size: 88, glowSize: 80),
                            ),
                          ),
                          const SizedBox(height: 28),
                          _entry(
                            1,
                            Text(
                              'LINUX.DO',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.headlineMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1.5,
                                color: scheme.onSurface,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          _entry(
                            2,
                            Text(
                              context.l10n.login_slogan,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.titleMedium?.copyWith(
                                color: scheme.onSurfaceVariant.withValues(
                                  alpha: 0.85,
                                ),
                                letterSpacing: 2,
                                fontWeight: FontWeight.w400,
                              ),
                            ),
                          ),
                          const SizedBox(height: 32),
                          _entry(3, _buildFormCard(theme, scheme)),
                          const SizedBox(height: 24),
                          _entry(4, _buildAltLogin(context, scheme)),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// staggered 入场包装 (index 对应 _fade/_slide)
  Widget _entry(int i, Widget child) {
    return FadeTransition(
      opacity: _fade[i],
      child: SlideTransition(position: _slide[i], child: child),
    );
  }

  /// 带背景模糊的表单卡片
  Widget _buildFormCard(FluxThemeData theme, FluxPalette scheme) {
    return DecoratedBox(
      decoration: ShapeDecoration(
        shadows: [
          BoxShadow(
            color: FluxSwatches.black.withValues(
              alpha: theme.brightness == Brightness.dark ? 0.4 : 0.1,
            ),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(24),
        ),
      ),
      child: ClipRSuperellipse(
        borderRadius: context.shapes.borderRadius(24),
        child: BackdropFilter(
          filter: createBlurFilter(blurSigma),
          child: Container(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
            decoration: ShapeDecoration(
              color: scheme.surfaceContainer.withValues(alpha: 0.72),
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(24),
                side: BorderSide(
                  color: scheme.outlineVariant.withValues(alpha: 0.4),
                ),
              ),
            ),
            child: !_credentialsLoaded
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 48),
                    child: Center(child: FluxSpinner(size: 40)),
                  )
                : LoginForm(
                    onSubmit: _handleSubmit,
                    progressLabel: switch (_submissionPhase) {
                      LoginSubmissionPhase.verifying =>
                        context.l10n.login_confirmingVerification,
                      LoginSubmissionPhase.signingIn =>
                        context.l10n.login_captchaSubmitting,
                      null => null,
                    },
                    onForgotPassword: () =>
                        _loginWithWebView('https://linux.do/password-reset'),
                    savedUsername: _savedUsername,
                    savedPassword: _savedPassword,
                  ),
          ),
        ),
      ),
    );
  }

  /// 分割线 + 其他方式登录 (扫码 / 浏览器授权 / OAuth 等)
  Widget _buildAltLogin(BuildContext context, FluxPalette scheme) {
    final theme = FluxTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _DividerWithLabel(label: context.l10n.login_or),
        const SizedBox(height: 16),
        FluxButton(
          variant: FluxButtonVariant.outlined,
          onPressed: _passwordSubmitting ? null : _loginWithQrScan,
          icon: AppIcon(AppIcons.scan, size: 20),
          style: FluxButtonStyle.fixed(
            minimumSize: const Size(double.infinity, 52),
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(28),
            ),
            side: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.6),
            ),
          ),
          child: Text(context.l10n.login_scanToLogin),
        ),
        const SizedBox(height: 10),
        FluxButton(
          variant: FluxButtonVariant.outlined,
          onPressed: _browserAuthLaunching || _passwordSubmitting
              ? null
              : _loginWithBrowserAuth,
          icon: _browserAuthLaunching
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: FluxSpinner(size: 20),
                )
              : AppIcon(AppIcons.verifiedUser, size: 20),
          style: FluxButtonStyle.fixed(
            minimumSize: const Size(double.infinity, 52),
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(28),
            ),
            side: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.6),
            ),
          ),
          child: Text(context.l10n.login_browserAuth),
        ),
        const SizedBox(height: 10),
        FluxButton(
          variant: FluxButtonVariant.outlined,
          onPressed: _passwordSubmitting ? null : () => _loginWithWebView(),
          icon: AppIcon(AppIcons.openInNew, size: 20),
          style: FluxButtonStyle.fixed(
            minimumSize: const Size(double.infinity, 52),
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(28),
            ),
            side: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.6),
            ),
          ),
          child: Text(context.l10n.login_otherMethods),
        ),
        const SizedBox(height: 10),
        Text(
          context.l10n.login_browserHint,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
          ),
        ),
      ],
    );
  }

  /// 扫码登录:跳转扫码页,成功后 pop 登录页
  Future<void> _loginWithQrScan() async {
    final result = await Navigator.of(
      context,
    ).push<bool>(InteractionPageRoute(builder: (_) => const QrLoginScanPage()));
    if (result == true && mounted) {
      Navigator.of(context).pop(true);
    }
  }
}

class _DividerWithLabel extends StatelessWidget {
  const _DividerWithLabel({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const Expanded(child: FluxDivider.list()),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text(
            label,
            style: FluxTheme.of(context).textTheme.bodySmall?.copyWith(
              color: FluxTheme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const Expanded(child: FluxDivider.list()),
      ],
    );
  }
}
