import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:app_icons/app_icons.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../l10n/s.dart';
import '../pages/about_page.dart';
import '../pages/network_settings_page/network_settings_page.dart';
import '../providers/app_icon_provider.dart';
import '../providers/theme_provider.dart';
import '../services/browser_trust_coordinator.dart';
import '../services/cf_challenge_service.dart';
import '../services/connectivity_service.dart';
import '../services/discourse/discourse_service.dart';
import '../services/emoji_handler.dart';
import '../services/launch_splash_handoff.dart';
import '../services/log/log_writer.dart';
import '../services/migration_service.dart';
import '../services/network/exceptions/api_exception.dart';
import '../utils/dialog_utils.dart';
import '../utils/responsive.dart' show Breakpoints;
import '../widgets/common/ambient_background.dart';
import '../widgets/common/cf_startup_verification.dart';
import '../widgets/common/cloudflare_mark.dart';
import '../widgets/common/error_view.dart';

import 'preheat_logo.dart';
import 'preheat_logo_motion.g.dart';

class PreheatGate extends ConsumerStatefulWidget {
  final Widget child;

  const PreheatGate({super.key, required this.child});

  @override
  ConsumerState<PreheatGate> createState() => _PreheatGateState();
}

enum _GatePhase { loading, exiting, done, failed }

class _PreheatGateState extends ConsumerState<PreheatGate>
    with TickerProviderStateMixin {
  /// 描线入场（时长来自规格，与原生启动屏同源）
  late final AnimationController _entry = AnimationController(
    duration: logoMotionDuration,
    vsync: this,
  );

  /// 退场：logo 短促收缩后冲出，启动页淡出与首页落位交叠进行
  late final AnimationController _exit = AnimationController(
    duration: _ExitTimeline.duration,
    vsync: this,
  );

  /// logo 已完整呈现给用户：描线完成，且原生启动屏已撤下。
  /// 光晕、角标衍生与退场都以此为起点，避免在原生屏底下悄悄播完
  final ValueNotifier<bool> _logoShown = ValueNotifier(false);

  _GatePhase _phase = _GatePhase.loading;

  /// 首页已垫在启动页下：退场开始前先完成首次构建
  bool _homeMounted = false;
  Object? _error;
  late final AppIconStyle _iconStyle;

  /// 每次加载的代次：跳过/重试后，过期的加载结果不再推进页面
  int _attempt = 0;

  bool get _reduceMotion {
    final features =
        WidgetsBinding.instance.platformDispatcher.accessibilityFeatures;
    return features.disableAnimations || features.reduceMotion;
  }

  @override
  void initState() {
    super.initState();
    // 同步读取：异步读会让现代图标用户的首帧先闪一下经典 logo
    final saved = ref
        .read(sharedPreferencesProvider)
        .getString('pref_app_icon');
    _iconStyle = saved == 'modern' ? AppIconStyle.modern : AppIconStyle.classic;
    _entry.addStatusListener((_) => _updateLogoShown());
    LaunchSplashHandoff.nativeSplashVisible.addListener(_onNativeSplashChanged);
    LaunchSplashHandoff.nativeLogo.addListener(_onNativeLogoChanged);
    if (LaunchSplashHandoff.nativeDrewLogo) {
      // 原生启动屏已播完同一段描线：首帧直接接手完整 logo
      _entry.value = 1;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => LaunchSplashHandoff.armFallback(),
      );
    } else if (_reduceMotion) {
      _entry.value = 1;
    } else {
      _entry.forward();
    }
    _updateLogoShown();
    // 延迟到下一帧执行，确保 context 可用（_preload 内部可能弹 Dialog）
    Future.microtask(_run);
  }

  /// 原生屏实际没画 logo（系统改用了纯色启动屏）：先清空，撤下后从空白描线
  bool _strokeAfterNative = false;

  void _onNativeLogoChanged() {
    if (LaunchSplashHandoff.nativeLogo.value || _reduceMotion) return;
    _entry.value = 0;
    _strokeAfterNative = true;
  }

  void _onNativeSplashChanged() {
    if (_strokeAfterNative && !LaunchSplashHandoff.nativeSplashVisible.value) {
      _strokeAfterNative = false;
      _entry.forward();
    }
    _updateLogoShown();
  }

  void _updateLogoShown() {
    _logoShown.value =
        _entry.isCompleted && !LaunchSplashHandoff.nativeSplashVisible.value;
  }

  @override
  void dispose() {
    LaunchSplashHandoff.nativeSplashVisible.removeListener(
      _onNativeSplashChanged,
    );
    LaunchSplashHandoff.nativeLogo.removeListener(_onNativeLogoChanged);
    _logoShown.dispose();
    _entry.dispose();
    _exit.dispose();
    super.dispose();
  }

  /// logo 完整呈现后才退场：快路径最多等完描线（≤1 秒），不截断
  Future<void> _waitLogoShown() async {
    if (_logoShown.value) return;
    final shown = Completer<void>();
    void listener() {
      if (_logoShown.value && !shown.isCompleted) shown.complete();
    }

    _logoShown.addListener(listener);
    try {
      await shown.future;
    } finally {
      _logoShown.removeListener(listener);
    }
  }

  Future<void> _run({bool verifyFirst = false}) async {
    final attempt = ++_attempt;
    final ok = await _preload(attempt, verifyFirst: verifyFirst);
    if (!mounted || attempt != _attempt) return;
    if (!ok) {
      await CfChallengeService().waitForStartupVerification();
      if (!mounted || attempt != _attempt) return;
      setState(() => _phase = _GatePhase.failed);
      return;
    }
    // 首页首次构建很重，与退场同帧会让这一帧吞掉动画开头：
    // 先垫在启动页下构建，等它画完首帧再开始计时
    setState(() => _homeMounted = true);
    await _waitLogoShown();
    if (!mounted || attempt != _attempt) return;
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || attempt != _attempt) return;
    await CfChallengeService().waitForStartupVerification();
    if (!mounted || attempt != _attempt) return;
    try {
      setState(() => _phase = _GatePhase.exiting);
      if (_reduceMotion) {
        _exit.value = 1;
      } else {
        await _exit.forward().orCancel;
      }
    } on TickerCanceled {
      return;
    }
    if (mounted && attempt == _attempt) {
      setState(() => _phase = _GatePhase.done);
    }
  }

  Future<bool> _preload(int attempt, {required bool verifyFirst}) async {
    try {
      if (verifyFirst) {
        // 先放回启动页，让用户主动验证也能使用同一个控件位置。
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || attempt != _attempt) return false;
        final cf = CfChallengeService();
        final page = await cf.verifyPage(
          context: context,
          userInitiated: true,
          presentation: CfVerifyPresentation.blocking,
        );
        if (!mounted || attempt != _attempt) return false;
        if (page?.reachedOrigin != true) {
          final previous = _error;
          throw CfChallengeException(
            verification:
                page ??
                CfVerificationState.opening(cf.verifyRound)
                    .withStage(CfVerificationStage.loadFailed),
            cause: previous is CfChallengeException ? previous.cause : previous,
          );
        }
        await cf.waitForCompletionCookieSync();
        if (!mounted || attempt != _attempt) return false;
      }
      // 迁移已在 main() 中执行完毕，这里展示提示
      if (MigrationService.requiresRelogin && mounted) {
        await _showReloginDialog();
      }

      await BrowserTrustCoordinator.instance.ensurePreloaded(
        reason: 'preheat_gate',
      );
      if (!mounted || attempt != _attempt) return false;

      DiscourseService().getEnabledReactions();
      EmojiHandler().init();

      _error = null;
      return true;
    } catch (e) {
      if (!mounted || attempt != _attempt) return false;
      debugPrint('[PreheatGate] Preload failed: $e');
      _error = e;
      return false;
    }
  }

  /// 弹出重新登录提示，用户确认后继续
  Future<void> _showReloginDialog() async {
    MigrationService.requiresRelogin = false; // 只弹一次
    await showAppDialog(
      // ignore: use_build_context_synchronously
      context: context,
      barrierDismissible: false,
      builder: (ctx) => FluxAlertDialog(
        title: Text(S.current.migration_title),
        content: Text(S.current.migration_reloginRequired),
        actions: [
          FluxButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(S.current.common_confirm),
          ),
        ],
      ),
    );
  }

  void _retry({bool verifyFirst = false}) {
    if (_phase != _GatePhase.failed) return;
    _exit.value = 0;
    setState(() {
      _phase = _GatePhase.loading;
      _homeMounted = false;
    });
    _run(verifyFirst: verifyFirst);
  }

  void _skip() {
    _attempt++;
    setState(() {
      _error ??= TimeoutException(S.current.preheat_userSkipped);
      _phase = _GatePhase.failed;
    });
  }

  @override
  Widget build(BuildContext context) {
    // 无论加载状态如何，都设置 context
    // 避免 CF 验证等待 context 而 context 等待加载完成导致的死锁
    BrowserTrustCoordinator.instance.setNavigatorContext(context);

    final Widget current = _phase == _GatePhase.failed
        ? _PreheatFailed(
            key: const ValueKey('error'),
            error: _error,
            onRetry: _retry,
            onManualCfVerify: () => _retry(verifyFirst: true),
          )
        : _buildLaunch();

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      switchOutCurve: Curves.easeOut,
      // 新页面直接在底层就位，只让旧页面在上层淡出：首页首帧不和
      // 启动页做双页交叉合成，也不做整页缩放
      layoutBuilder: (current, previous) =>
          Stack(alignment: Alignment.center, children: [?current, ...previous]),
      transitionBuilder: (child, animation) =>
          _FadeOutOnly(animation: animation, child: child),
      child: current,
    );
  }

  /// 首页在底层，启动页在上层；退场时启动页淡出露出首页。
  /// 首页始终挂在同一位置，退场结束移除上层时不会重建。
  Widget _buildLaunch() {
    return Stack(
      key: const ValueKey('launch'),
      fit: StackFit.expand,
      children: [
        if (_homeMounted)
          KeyedSubtree(
            key: const ValueKey('content'),
            // 垫在启动页下等待期间不接收输入
            child: IgnorePointer(
              ignoring: _phase == _GatePhase.loading,
              child: PageMotionScope(
                moving: _phase == _GatePhase.exiting,
                child: _ExitHome(exit: _exit, child: widget.child),
              ),
            ),
          ),
        if (_phase != _GatePhase.done)
          RepaintBoundary(
            key: const ValueKey('loading'),
            child: _PreheatLoading(
              entry: _entry,
              logoShown: _logoShown,
              exit: _exit,
              exiting: _phase == _GatePhase.exiting,
              onSkip: _skip,
              iconStyle: _iconStyle,
            ),
          ),
      ],
    );
  }
}

/// 退场时间线：各段直接按真实时间分配，避免整体加速曲线拉长蓄力。
/// - 前 20% 短促收缩，随后冲出并淡出 logo；
/// - 启动页（底色、文字）在 20%～65% 淡出；
/// - 首页从 20% 开始落位，与启动页淡出交叠。
/// 桌面亚克力窗口底色透明，没有可淡出的底色：改为首页同步淡入。
abstract final class _ExitTimeline {
  static bool get opaqueBackdrop =>
      defaultTargetPlatform != TargetPlatform.macOS &&
      defaultTargetPlatform != TargetPlatform.windows;

  static const duration = Duration(milliseconds: 480);

  static final logoScale = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween(
        begin: 1.0,
        end: 0.9,
      ).chain(CurveTween(curve: Curves.easeOutCubic)),
      weight: 20,
    ),
    TweenSequenceItem(
      tween: Tween(
        begin: 0.9,
        end: 4.0,
      ).chain(CurveTween(curve: Curves.easeInCubic)),
      weight: 45,
    ),
    TweenSequenceItem(tween: ConstantTween(4.0), weight: 35),
  ]);

  static final logoOpacity = Tween(
    begin: 1.0,
    end: 0.0,
  ).chain(CurveTween(curve: const Interval(0.2, 0.55, curve: Curves.easeOut)));

  static const _veilCurve = Interval(0.2, 0.65, curve: Curves.easeOutCubic);

  /// 启动页（底色与文字）的不透明度
  static final veil = Tween(
    begin: 1.0,
    end: 0.0,
  ).chain(CurveTween(curve: _veilCurve));

  static final homeOpacity = CurveTween(curve: _veilCurve);

  static final homeScale = Tween(begin: 1.04, end: 1.0).chain(
    CurveTween(curve: const Interval(0.2, 1, curve: Curves.easeOutCubic)),
  );
}

/// 退场时垫在启动页下的首页：从略大落位；桌面同时随启动页淡出而淡入。
/// 宽屏不缩放，大窗口里整页缩放的位移过于明显。
class _ExitHome extends StatelessWidget {
  final Animation<double> exit;
  final Widget child;

  const _ExitHome({required this.exit, required this.child});

  @override
  Widget build(BuildContext context) {
    final scaled = MediaQuery.sizeOf(context).width < Breakpoints.mobile;
    final opaqueBackdrop = _ExitTimeline.opaqueBackdrop;
    return ScaleTransition(
      scale: scaled
          ? exit.drive(_ExitTimeline.homeScale)
          : const AlwaysStoppedAnimation(1.0),
      child: FadeTransition(
        opacity: opaqueBackdrop
            ? const AlwaysStoppedAnimation(1.0)
            : exit.drive(_ExitTimeline.homeOpacity),
        // 动画只更新外层变换和透明度，首页的绘制结果可复用。
        child: RepaintBoundary(child: child),
      ),
    );
  }
}

/// 只在退场（动画反向）时淡出，入场直接不透明。
///
/// 结构始终是 IgnorePointer + Opacity，避免进退场切换时子树被重建；
/// Opacity 为 1 时不产生图层。
class _FadeOutOnly extends AnimatedWidget {
  final Widget child;

  const _FadeOutOnly({
    required Animation<double> animation,
    required this.child,
  }) : super(listenable: animation);

  @override
  Widget build(BuildContext context) {
    final animation = listenable as Animation<double>;
    final leaving =
        animation.status == AnimationStatus.reverse ||
        animation.status == AnimationStatus.dismissed;
    return IgnorePointer(
      ignoring: leaving,
      child: Opacity(opacity: leaving ? animation.value : 1.0, child: child),
    );
  }
}

/// 启动页等待状态，同一时刻只展示优先级最高的一个
enum _PreheatStatus {
  connecting,
  slow,
  browser,
  fallback,
  verifying,
  offline;

  /// 验证时角标使用 Cloudflare 标志。
  AppIconSpec? get icon => switch (this) {
    connecting => AppIcons.sync,
    slow => AppIcons.hourglass,
    browser => AppIcons.network,
    fallback => AppIcons.routeSplit,
    verifying => null,
    offline => AppIcons.wifiOff,
  };

  bool get alert => this == offline;

  String label(BuildContext context, CfVerificationState? cfPage) =>
      switch (this) {
        connecting => context.l10n.preheat_statusConnecting,
        slow => context.l10n.preheat_statusSlow,
        browser => context.l10n.preheat_statusBrowser,
        fallback => context.l10n.preheat_statusFallback,
        verifying => switch (cfPage?.stage) {
          CfVerificationStage.interactionRequired =>
            context.l10n.cf_startupNeedsAction,
          CfVerificationStage.checking when cfPage!.interactionRequested =>
            context.l10n.cf_panelCheckingResult,
          CfVerificationStage.challengeCleared =>
            context.l10n.cf_verifyCompletingTitle,
          _ =>
            cfPage?.label(context.l10n) ?? context.l10n.cf_verifyOpeningTitle,
        },
        offline => context.l10n.preheat_statusOffline,
      };
}

class _PreheatLoading extends StatefulWidget {
  final Animation<double> entry;
  final ValueListenable<bool> logoShown;
  final Animation<double> exit;
  final bool exiting;
  final VoidCallback? onSkip;
  final AppIconStyle iconStyle;

  const _PreheatLoading({
    required this.entry,
    required this.logoShown,
    required this.exit,
    required this.exiting,
    this.onSkip,
    required this.iconStyle,
  });

  @override
  State<_PreheatLoading> createState() => _PreheatLoadingState();
}

class _PreheatLoadingState extends State<_PreheatLoading> {
  /// 与原生启动屏 logo 等大（规格单一来源）
  static const double _logoSize = logoMotionLogoSize;

  static const double _badgeSize = 30;
  static const Duration _badgeFadeDuration = Duration(milliseconds: 120);

  /// 快路径不出任何状态，超过该时长仍在加载才展示
  static const Duration _statusDelay = Duration(milliseconds: 1200);

  /// 同一阶段停留超过该时长，提示网络较慢
  static const Duration _slowAfter = Duration(seconds: 8);

  final _coordinator = BrowserTrustCoordinator.instance;
  final _cf = CfChallengeService();
  final _verificationHost = CfStartupVerificationHost();

  _PreheatStatus? _paintedStatus;
  _PreheatStatus? _exitStatus;

  bool _showSkip = false;
  bool _hasShownVerificationPage = false;
  bool _statusRevealed = false;
  bool _slow = false;
  bool _offline = false;
  Timer? _skipTimer;
  Timer? _revealTimer;
  Timer? _slowTimer;
  StreamSubscription<bool>? _connectivitySub;
  String? _version;

  @override
  void initState() {
    super.initState();
    // 启动页可见期间由它承接 CF 验证状态，验证页不再显示胶囊
    _cf.registerStatusHost(_verificationHost);
    _verificationHost.addListener(_onStatusInputChanged);
    _cf.presentationNotifier.addListener(_onStatusInputChanged);
    _cf.pageState.addListener(_onStatusInputChanged);
    _coordinator.preloadStage.addListener(_onStageChanged);

    // 连通性服务正式初始化在 MainPage，启动页先拉起（幂等）以便感知断网
    final connectivity = ConnectivityService()..init();
    _offline = !connectivity.isConnected;
    _connectivitySub = connectivity.connectionStream.listen((connected) {
      _update(() => _offline = !connected);
    });

    _revealTimer = Timer(_statusDelay, () {
      _update(() => _statusRevealed = true);
    });
    _restartSlowTimer();
    if (widget.onSkip != null) {
      _skipTimer = Timer(const Duration(seconds: 10), () {
        if (mounted) setState(() => _showSkip = true);
      });
    }
    PackageInfo.fromPlatform().then((info) {
      if (mounted) setState(() => _version = info.version);
    });
  }

  @override
  void didUpdateWidget(covariant _PreheatLoading oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.exiting && !oldWidget.exiting) {
      _cf.unregisterStatusHost(_verificationHost);
      // 保留上一帧的状态：预加载完成会清空阶段，不能在退场时闪回“连接中”。
      _exitStatus = _paintedStatus ?? _status;
    }
  }

  @override
  void dispose() {
    _cf.unregisterStatusHost(_verificationHost);
    _verificationHost.removeListener(_onStatusInputChanged);
    _verificationHost.dispose();
    _cf.presentationNotifier.removeListener(_onStatusInputChanged);
    _cf.pageState.removeListener(_onStatusInputChanged);
    _coordinator.preloadStage.removeListener(_onStageChanged);
    _connectivitySub?.cancel();
    _skipTimer?.cancel();
    _revealTimer?.cancel();
    _slowTimer?.cancel();
    super.dispose();
  }

  void _update(VoidCallback fn) {
    if (!mounted) return;
    setState(fn);
  }

  void _onStatusInputChanged() {
    _update(() {
      if (_verificationHost.pageVisible && !_hasShownVerificationPage) {
        // 用户开始人工验证后，等待结果和重新加载期间仍可跳过。
        _hasShownVerificationPage = true;
        _skipTimer?.cancel();
        _showSkip = widget.onSkip != null;
      }
    });
  }

  void _onStageChanged() {
    _restartSlowTimer();
    _onStatusInputChanged();
  }

  /// 换阶段即重新计时，"较慢"只针对当前阶段的停留时长
  void _restartSlowTimer() {
    _slow = false;
    _slowTimer?.cancel();
    _slowTimer = Timer(_slowAfter, () => _update(() => _slow = true));
  }

  _PreheatStatus get _status {
    if (_exitStatus != null) return _exitStatus!;
    if (_offline) return _PreheatStatus.offline;
    final presentation = _cf.presentationNotifier.value;
    if (presentation != null && presentation != CfVerifyPresentation.hidden) {
      return _PreheatStatus.verifying;
    }
    return switch (_coordinator.preloadStage.value) {
      BrowserTrustPreloadStage.fallback => _PreheatStatus.fallback,
      BrowserTrustPreloadStage.webView =>
        _slow ? _PreheatStatus.slow : _PreheatStatus.browser,
      BrowserTrustPreloadStage.native ||
      null => _slow ? _PreheatStatus.slow : _PreheatStatus.connecting,
    };
  }

  /// 断网与 CF 验证是用户需要知道的，不等延迟直接展示
  bool get _statusVisible {
    final status = _status;
    return _statusRevealed ||
        status == _PreheatStatus.offline ||
        status == _PreheatStatus.verifying;
  }

  Widget _header(BuildContext context, _PreheatStatus status) {
    final theme = FluxTheme.of(context);
    final title = Text(
      'FluxDO',
      style: theme.textTheme.headlineMedium?.copyWith(
        color: theme.colorScheme.onSurface,
        fontWeight: FontWeight.w600,
        letterSpacing: 1.5,
      ),
    );
    final message = Text(
      status.label(context, _cf.pageState.value),
      key: ValueKey(status),
      textAlign: TextAlign.center,
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_hasShownVerificationPage)
            title
          else
            ValueListenableBuilder<bool>(
              valueListenable: widget.logoShown,
              child: title,
              builder: (context, shown, child) => TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: shown && !widget.exiting ? 1 : 0),
                duration: const Duration(milliseconds: 500),
                curve: Curves.easeOut,
                builder: (context, value, child) =>
                    Opacity(opacity: value, child: child),
                child: child,
              ),
            ),
          const SizedBox(height: 12),
          if (_hasShownVerificationPage)
            message
          else
            AnimatedOpacity(
              opacity: _statusVisible && !widget.exiting ? 1 : 0,
              duration: const Duration(milliseconds: 300),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                child: message,
              ),
            ),
        ],
      ),
    );
  }

  Widget _skipButton(BuildContext context) {
    final onSkip = widget.onSkip;
    final button = FluxButton(
      variant: FluxButtonVariant.plain,
      onPressed: _showSkip && !widget.exiting && onSkip != null
          ? () {
              _verificationHost.cancelVerification?.call();
              onSkip();
            }
          : null,
      child: Text(
        context.l10n.common_skip,
        style: TextStyle(color: FluxTheme.of(context).colorScheme.onSurfaceVariant),
      ),
    );
    if (_hasShownVerificationPage) return button;
    const duration = Duration(milliseconds: 400);
    return IgnorePointer(
      ignoring: !_showSkip || widget.exiting,
      child: AnimatedOpacity(
        opacity: _showSkip ? 1 : 0,
        duration: duration,
        curve: Curves.easeOut,
        child: AnimatedSlide(
          offset: _showSkip ? Offset.zero : const Offset(0, 0.4),
          duration: duration,
          curve: Curves.easeOutCubic,
          child: button,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colorScheme = theme.colorScheme;
    final brightness = theme.brightness;
    final opaqueBackdrop = _ExitTimeline.opaqueBackdrop;
    final status = _status;
    _paintedStatus = status;
    final statusVisible = _statusVisible;
    final spec = PreheatLogo.specOf(widget.iconStyle);
    // 与原生启动屏同一底色：主题底色在退场时随底色淡出透出
    final background = brightness == Brightness.dark
        ? logoMotionBackgroundDark
        : logoMotionBackgroundLight;
    _verificationHost.loadingBackground = opaqueBackdrop ? background : null;
    final badgeFadeDuration =
        (MediaQuery.disableAnimationsOf(context) ||
            MediaQuery.reduceMotionOf(context))
        ? Duration.zero
        : _badgeFadeDuration;
    // 固定在圆体右下角，只做短暂淡入淡出。
    final badgeCenter =
        Offset.fromDirection(
          math.pi / 4,
          spec.bodyRadiusRatio * _logoSize + 2,
        ) +
        const Offset(_logoSize / 2, _logoSize / 2);
    final badgeColor = status.alert
        ? colorScheme.errorContainer
        // 品牌标志自带颜色，衬中性底，避免与主题色撞色
        : status.icon == null
        ? colorScheme.surfaceContainerHighest
        : colorScheme.primaryContainer;
    final iconColor = status.alert
        ? colorScheme.onErrorContainer
        : colorScheme.onPrimaryContainer;

    final page = FluxScaffold(
      backgroundColor: FluxSwatches.transparent,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (opaqueBackdrop)
            RepaintBoundary(
              child: CustomPaint(
                painter: _LaunchBackdropPainter(
                  exit: widget.exit,
                  background: background,
                ),
              ),
            ),
          // 文字随启动页底色一起淡出
          FadeTransition(
            opacity: widget.exit.drive(_ExitTimeline.veil),
            child: CustomMultiChildLayout(
              delegate: _PreheatLayout(
                _verificationHost,
                MediaQuery.paddingOf(context),
              ),
              children: [
                LayoutId(
                  id: _LaunchPart.webView,
                  child: CompositedTransformTarget(
                    link: _verificationHost.viewportLink,
                    child: const SizedBox.expand(),
                  ),
                ),
                // 网页收起检查结果时，恢复居中的启动标志和状态提示。
                if (!_verificationHost.pageVisible)
                  LayoutId(
                    id: _LaunchPart.logo,
                    child: ScaleTransition(
                      scale: widget.exit.drive(_ExitTimeline.logoScale),
                      child: FadeTransition(
                        opacity: widget.exit.drive(_ExitTimeline.logoOpacity),
                        child: SizedBox.square(
                          dimension: _logoSize,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              // 退场期间保持当前光晕，避免放大时每帧重算模糊。
                              TickerMode(
                                enabled: !widget.exiting,
                                child: PreheatLogo(
                                  style: widget.iconStyle,
                                  entry: widget.entry,
                                  shown: widget.logoShown,
                                  size: _logoSize,
                                ),
                              ),
                              Positioned(
                                left: badgeCenter.dx - _badgeSize / 2,
                                top: badgeCenter.dy - _badgeSize / 2,
                                width: _badgeSize,
                                height: _badgeSize,
                                child: ValueListenableBuilder<bool>(
                                  valueListenable: widget.logoShown,
                                  builder: (context, shown, child) =>
                                      AnimatedOpacity(
                                        opacity:
                                            shown &&
                                                statusVisible &&
                                                !widget.exiting
                                            ? 1
                                            : 0,
                                        duration: badgeFadeDuration,
                                        curve: Curves.easeInOut,
                                        child: child,
                                      ),
                                  child: AnimatedContainer(
                                    duration: badgeFadeDuration,
                                    decoration: BoxDecoration(
                                      color: badgeColor,
                                      shape: BoxShape.circle,
                                    ),
                                    child: Center(
                                      child: AnimatedSwitcher(
                                        duration: badgeFadeDuration,
                                        transitionBuilder: (child, animation) =>
                                            FadeTransition(
                                              opacity: animation,
                                              child: child,
                                            ),
                                        child: status.icon == null
                                            ? CloudflareMark(
                                                key: ValueKey(status),
                                                width: 19,
                                              )
                                            : AppIcon(
                                                status.icon!,
                                                key: ValueKey(status),
                                                size: 16,
                                                color: iconColor,
                                              ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                LayoutId(
                  id: _LaunchPart.header,
                  child: _header(context, status),
                ),
                LayoutId(
                  id: _LaunchPart.footer,
                  child: SafeArea(
                    top: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Wrap(
                          alignment: WrapAlignment.center,
                          children: [
                            if (_hasShownVerificationPage ||
                                _verificationHost.reloadPage != null)
                              FluxButton(
                                variant: FluxButtonVariant.plain,
                                onPressed: _verificationHost.reloadPage,
                                child: Text(context.l10n.cf_retryVerify),
                              ),
                            // 普通慢启动时淡入；需要人工验证时与网页在同一帧就位。
                            _skipButton(context),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _version != null ? 'v$_version' : '',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.onSurfaceVariant.withValues(
                              alpha: 0.6,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    // 退场期间不再接收点击（下层首页尚未完全显现）
    return IgnorePointer(ignoring: widget.exiting, child: page);
  }
}

enum _LaunchPart { webView, logo, header, footer }

/// 从首次布局就按人工验证时的标题和页脚给网页留位。启动标志与提示绘制在其上。
class _PreheatLayout extends MultiChildLayoutDelegate {
  _PreheatLayout(this.host, this.safePadding);

  final CfStartupVerificationHost host;
  final EdgeInsets safePadding;

  @override
  void performLayout(Size size) {
    final fullWidth = BoxConstraints(
      minWidth: size.width,
      maxWidth: size.width,
      maxHeight: size.height,
    );
    final footer = layoutChild(_LaunchPart.footer, fullWidth);
    final footerTop = size.height - footer.height;
    positionChild(_LaunchPart.footer, Offset(0, footerTop));

    final header = layoutChild(_LaunchPart.header, fullWidth);
    final headerTop = safePadding.top + 8;
    final pageTop = headerTop + header.height + 12;
    final viewport = layoutChild(
      _LaunchPart.webView,
      BoxConstraints.tight(
        Size(
          math.max(0, size.width - safePadding.horizontal - 24),
          math.max(0, footerTop - 8 - pageTop),
        ),
      ),
    );
    positionChild(_LaunchPart.webView, Offset(safePadding.left + 12, pageTop));

    var titleTop = headerTop;
    if (hasChild(_LaunchPart.logo)) {
      final logo = layoutChild(_LaunchPart.logo, BoxConstraints.loose(size));
      final origin = size.center(Offset.zero) - logo.center(Offset.zero);
      positionChild(_LaunchPart.logo, origin);
      titleTop = origin.dy + logo.height + 24;
    }
    positionChild(_LaunchPart.header, Offset(0, titleTop));
    host.layoutViewport(viewport, coveredTop: titleTop - headerTop);
  }

  @override
  bool shouldRelayout(_PreheatLayout oldDelegate) =>
      host != oldDelegate.host || safePadding != oldDelegate.safePadding;
}

/// 启动页底色，与原生启动屏一致；退场时随时间线淡出露出下层首页。
class _LaunchBackdropPainter extends CustomPainter {
  _LaunchBackdropPainter({required this.exit, required this.background})
    : super(repaint: exit);

  final Animation<double> exit;
  final Color background;

  @override
  void paint(Canvas canvas, Size size) {
    final alpha = _ExitTimeline.veil.transform(exit.value);
    if (alpha <= 0) return;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = background.withValues(alpha: background.a * alpha),
    );
  }

  @override
  bool shouldRepaint(covariant _LaunchBackdropPainter oldDelegate) =>
      oldDelegate.background != background;
}

class _PreheatFailed extends StatelessWidget {
  final VoidCallback onRetry;
  final VoidCallback onManualCfVerify;
  final Object? error;

  const _PreheatFailed({
    super.key,
    required this.onRetry,
    required this.onManualCfVerify,
    this.error,
  });

  void _openAbout(BuildContext context) {
    Navigator.of(context)
        .push(InteractionPageRoute(builder: (_) => const AboutPage()));
  }

  void _openNetworkSettings(BuildContext context) {
    Navigator.of(
      context,
    ).push(InteractionPageRoute(builder: (_) => const NetworkSettingsPage()));
  }

  Future<void> _confirmLogout(BuildContext context) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => FluxAlertDialog(
        title: Text(context.l10n.common_logout),
        content: Text(context.l10n.preheat_logoutConfirm),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.common_cancel),
          ),
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.common_exit),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      // 记录主动退出日志（网络错误页面）
      LogWriter.instance.write({
        'timestamp': DateTime.now().toIso8601String(),
        'level': 'info',
        'type': 'lifecycle',
        'event': 'logout_active',
        'message': S.current.preheat_logoutMessage,
      });
      await DiscourseService().logout(callApi: false, refreshPreload: false);
      onRetry();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = FluxTheme.of(context).colorScheme;
    final hasAcrylic = Platform.isMacOS || Platform.isWindows;

    return FluxScaffold(
      backgroundColor: hasAcrylic ? FluxSwatches.transparent : colorScheme.surface,
      body: SafeArea(
        child: Stack(
          children: [
            // 右上角：关于 + 网络设置
            Positioned(
              top: 16,
              right: 16,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AmbientIconButton(
                    icon: AppIcons.about,
                    tooltip: context.l10n.common_about,
                    onPressed: () => _openAbout(context),
                  ),
                  const SizedBox(width: 8),
                  AmbientIconButton(
                    icon: AppIcons.diagnose,
                    tooltip: context.l10n.preheat_networkSettings,
                    onPressed: () => _openNetworkSettings(context),
                  ),
                ],
              ),
            ),
            // 居中错误内容复用公共 ErrorView(含 CF 手动验证、网络设置、查看详情)
            ErrorView(
              error: error ?? TimeoutException(S.current.preheat_userSkipped),
              onRetry: onRetry,
              onManualCfVerify: onManualCfVerify,
              retryLabel: context.l10n.preheat_retryConnection,
            ),
            // 退出登录是破坏性的兜底出口，降级为底部低强调文字按钮
            Positioned(
              left: 0,
              right: 0,
              bottom: 16,
              child: Center(
                child: FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: () => _confirmLogout(context),
                  icon: AppIcon(AppIcons.logout, size: 18),
                  style: FluxButtonStyle.fixed(
                    foregroundColor: colorScheme.onSurfaceVariant,
                  ),
                  child: Text(context.l10n.common_logout),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
