import 'package:common_ui/common_ui.dart' show PredictiveBackPriority;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/selected_topic_provider.dart';
import '../common/predictive_back_overlay_handler.dart';
import 'master_detail_layout.dart';
import 'pane_filmstrip.dart';

/// 投影子树内存在更高优先级交互拦截（如楼内搜索、快捷回复展开）时，
/// 通过本组件声明阻断，避免外层 [PaneProjectionBackScope] 越级抢占手势把整页退栈。
class PaneProjectionBackBlocker extends StatefulWidget {
  const PaneProjectionBackBlocker({
    super.key,
    required this.blocking,
    required this.child,
  });

  final bool blocking;
  final Widget child;

  @override
  State<PaneProjectionBackBlocker> createState() =>
      _PaneProjectionBackBlockerState();
}

class _PaneProjectionBackBlockerState extends State<PaneProjectionBackBlocker> {
  _PaneProjectionBlockerHost? _host;
  bool _applied = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextHost = _PaneProjectionBlockerScope.maybeOf(context);
    if (!identical(nextHost, _host)) {
      if (_applied) {
        _host?.removeBlocker();
        _applied = false;
      }
      _host = nextHost;
    }
    _sync();
  }

  @override
  void didUpdateWidget(PaneProjectionBackBlocker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.blocking != widget.blocking) {
      _sync();
    }
  }

  void _sync() {
    if (_applied == widget.blocking) return;
    if (widget.blocking) {
      _host?.addBlocker();
    } else {
      _host?.removeBlocker();
    }
    _applied = widget.blocking;
  }

  @override
  void dispose() {
    if (_applied) {
      _host?.removeBlocker();
      _applied = false;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _PaneProjectionBlockerHost {
  int _count = 0;

  bool get isBlocked => _count > 0;

  void addBlocker() => _count++;

  void removeBlocker() {
    if (_count > 0) _count--;
  }
}

class _PaneProjectionBlockerScope extends InheritedWidget {
  const _PaneProjectionBlockerScope({
    required this.host,
    required super.child,
  });

  final _PaneProjectionBlockerHost host;

  static _PaneProjectionBlockerHost? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_PaneProjectionBlockerScope>()
      ?.host;

  @override
  bool updateShouldNotify(_PaneProjectionBlockerScope oldWidget) =>
      !identical(oldWidget.host, host);
}

/// 平行视界宿主的「窄屏投影态返回链」标准件。
///
/// 包在宿主的 [MasterDetailLayout]（projectDetailWhenNarrow: true）外层,
/// 统一承担投影态的三条关闭路径:
///
/// 1. **系统返回**(Android 返回键/手势 commit、桌面窗口返回):PopScope
///    拦截,`isStacked ? pop() : clear()`——与宽屏 onBack 同一语义。
/// 2. **Android 预测返回跟手**:以 [PredictiveBackPriority.paneProjection]
///    注册到全局仲裁器，天然低于所有浮层与顶层路由，且尊重 LocalHistory 与
///    子树 [PaneProjectionBackBlocker]；进度写入 [PaneProjectionBack.progress]，
///    cancel 弹回,commit 立即退栈、退出格继续滑出。
/// 3. **与 main 层协调**:通过 [hasActiveProjection] 向根 PopScope 报告
///    "当前有投影在消费返回",避免双击退出的 toast 抢跑。
///
/// 宿主可能是 IndexedStack 常驻 tab(共享根路由):PopScope 的 canPop
/// 只在 `isActive && 投影开` 时为 false,非活跃 tab 不拦截;onPopInvoked
/// 也按同谓词过滤(共享路由上所有 PopEntry 都会被回调)。
class PaneProjectionBackScope extends ConsumerStatefulWidget {
  const PaneProjectionBackScope({
    super.key,
    required this.stackProvider,
    required this.child,
    this.isActive = true,
    this.masterWidth = MasterDetailLayout.defaultMasterWidth,
    this.minDetailWidth = MasterDetailLayout.defaultMinDetailWidth,
  });

  final SelectedTopicProvider stackProvider;
  final Widget child;
  final bool isActive;
  final double masterWidth;
  final double minDetailWidth;

  /// 当前是否有活跃宿主处于投影态(供根 PopScope / 底栏显隐读取)。
  /// 计数式:多宿主并存(tab 页+压栈全屏页各自的宿主)时互不覆盖。
  static final ValueNotifier<bool> hasActiveProjection = ValueNotifier(false);

  static int _activeCount = 0;

  static void _report(bool active) {
    _activeCount += active ? 1 : -1;
    hasActiveProjection.value = _activeCount > 0;
  }

  @override
  ConsumerState<PaneProjectionBackScope> createState() =>
      _PaneProjectionBackScopeState();
}

class _PaneProjectionBackScopeState
    extends ConsumerState<PaneProjectionBackScope>
    with SingleTickerProviderStateMixin {
  // 不能 late final 惰性建:从未播过动画时首次实例化会落在 dispose(),
  // AnimationController 构造要向上查 TickerMode,unmount 期间祖先查找
  // 直接抛 "Looking up a deactivated widget's ancestor is unsafe"。
  late final AnimationController _settle;
  late final PredictiveBackOverlayHandler _predictiveBack;
  final _blockerHost = _PaneProjectionBlockerHost();
  bool _desiredReport = false;
  bool _appliedReport = false;
  bool _reportSyncScheduled = false;
  bool _ownsProgress = false;
  int _motionGeneration = 0;

  @override
  void initState() {
    super.initState();
    _settle = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    );
    _predictiveBack = PredictiveBackOverlayHandler(
      priority: PredictiveBackPriority.paneProjection,
      isEnabled: _canClaimPredictiveBack,
      onStart: _onBackStart,
      onUpdate: _onBackUpdate,
      onCancel: () => _animateProgressTo(0),
      onCommit: _commitClose,
    )..attach();
  }

  bool _canClaimPredictiveBack() {
    if (!mounted || !_projectionOpen || _blockerHost.isBlocked) return false;
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return false;
    // 若当前路由上有未消费的 LocalHistoryEntry（如抽屉/二楼/FAB 菜单等），让位。
    if (route.willHandlePopInternally) return false;
    return true;
  }

  bool get _projectionOpen =>
      widget.isActive &&
      ref.read(widget.stackProvider).hasSelection &&
      !MasterDetailLayout.canShowBothPanesFor(
        context,
        masterWidth: widget.masterWidth,
        minDetailWidth: widget.minDetailWidth,
      );

  void _onBackStart() {
    _ownsProgress = true;
    _stopMotion();
  }

  void _onBackUpdate(double progress) {
    _ownsProgress = true;
    _stopMotion();
    PaneProjectionBack.progress.value = progress;
  }

  void _stopMotion() {
    _motionGeneration++;
    _settle.stop();
  }

  void _resetOwnedProgress() {
    if (!_ownsProgress) return;
    _ownsProgress = false;
    _stopMotion();
    if (PaneProjectionBack.progress.value != 0) {
      PaneProjectionBack.progress.value = 0;
    }
  }

  Future<void> _animateProgressTo(double target) async {
    _stopMotion();
    final generation = _motionGeneration;
    final from = PaneProjectionBack.progress.value;
    if (from == target) {
      if (target == 0) _ownsProgress = false;
      return;
    }
    final animation = _settle.drive(
      Tween(begin: from, end: target).chain(CurveTween(curve: Curves.easeOut)),
    );
    void tick() {
      if (mounted && generation == _motionGeneration) {
        PaneProjectionBack.progress.value = animation.value;
      }
    }

    _settle.addListener(tick);
    try {
      await _settle.forward(from: 0).orCancel;
      if (mounted && generation == _motionGeneration) {
        PaneProjectionBack.progress.value = target;
        if (target == 0) _ownsProgress = false;
      }
    } on TickerCanceled {
      // A newer gesture owns the progress now.
    } finally {
      _settle.removeListener(tick);
    }
  }

  /// 关闭投影层(ESC/系统返回/onBack):直接退层/清栈——胶片带容器
  /// 对结构变化自己演滑出(退栈=顶格右滑出、下层格/列表跟进),这里
  /// 不再手工播 progress 滑出(旧机制,带模型下会双动)。
  void _closeProjection() {
    _ownsProgress = false;
    _stopMotion();
    PaneProjectionBack.progress.value = 0;
    final notifier = ref.read(widget.stackProvider.notifier);
    if (ref.read(widget.stackProvider).isStacked) {
      notifier.pop();
    } else {
      notifier.clear();
    }
  }

  /// 确认返回即退栈，胶片带保留退出格并从当前拖动位置收尾。
  /// 输入交还新栈顶，不再等待额外的 180ms 动画才修改逻辑栈。
  void _commitClose() {
    PaneProjectionBack.commitExit(context, PaneProjectionBack.progress.value);
    _closeProjection();
  }

  void _syncReport(bool active) {
    if (!active) _resetOwnedProgress();
    if (_desiredReport == active) return;
    _desiredReport = active;
    _scheduleReportSync();
  }

  /// 期望态与已上报态挂帧对账:build/dispose 期间都不能直接 notify
  /// (会撞依赖方 setState-during-build),统一挪帧;多次翻转合并成
  /// 最终态一次上报。
  void _scheduleReportSync() {
    if (_reportSyncScheduled) return;
    _reportSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reportSyncScheduled = false;
      if (_appliedReport == _desiredReport) return;
      _appliedReport = _desiredReport;
      PaneProjectionBackScope._report(_appliedReport);
    });
  }

  @override
  void dispose() {
    _syncReport(false);
    _predictiveBack.dispose();
    _resetOwnedProgress();
    _motionGeneration++;
    _settle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selected = ref.watch(widget.stackProvider);
    final projecting =
        widget.isActive &&
        selected.hasSelection &&
        !MasterDetailLayout.canShowBothPanesFor(
          context,
          masterWidth: widget.masterWidth,
          minDetailWidth: widget.minDetailWidth,
        );
    _syncReport(projecting);

    return _PaneProjectionBlockerScope(
      host: _blockerHost,
      child: PopScope(
        canPop: !projecting,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          // 共享根路由上所有 PopEntry 都会被回调,只有真正投影中的宿主
          // 消费这次返回。
          if (!_projectionOpen) return;
          _closeProjection();
        },
        child: widget.child,
      ),
    );
  }
}
