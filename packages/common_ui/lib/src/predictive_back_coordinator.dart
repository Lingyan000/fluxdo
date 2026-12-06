import 'package:flutter/foundation.dart'
    show TargetPlatform, ValueListenable, ValueNotifier, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart' show PredictiveBackEvent;
import 'package:flutter/widgets.dart';

/// 预测式返回参与方的层级（值越大优先级越高）。
enum PredictiveBackPriority {
  /// 嵌入式投影层（如平行视界窄屏投影），低于路由和独立浮层。
  paneProjection,

  /// 路由级目标（页面路由、底部弹框、对话框、嵌套 Navigator 子页）。
  route,

  /// 覆盖在当前路由之上的嵌入式浮层（抽屉、通知面板、二楼广场、长按菜单等）。
  overlay,
}

/// 向 [PredictiveBackCoordinator] 注册的单个预测式返回参与方。
class PredictiveBackParticipant {
  PredictiveBackParticipant({
    required this.priority,
    this.order = 0,
    this.route,
    NavigatorState? navigator,
    this.canResume,
    required this.canClaim,
    required this.onStart,
    required this.onUpdate,
    required this.onCancel,
    required this.onCommit,
    required this.onForceCancel,
  }) : _navigator = navigator;

  final PredictiveBackPriority priority;

  /// 同 [priority] 下的显式 z 序权重（值越大越优先；相同则后注册优先）。
  final int order;

  /// 路由级参与方对应的路由，用于嵌套 Navigator 判定与视觉状态查询。
  final ModalRoute<dynamic>? route;

  final NavigatorState? _navigator;

  /// 路由级参与方所属的 Navigator（优先动态读取当前挂载态）。
  NavigatorState? get navigator => route?.navigator ?? _navigator;

  /// 是否处于可延续（start 重入）或可打断重抓（cancel 回弹）的状态。
  final bool Function(PredictiveBackEvent event)? canResume;

  /// 空闲状态下是否具备认领本次手势的条件。
  final bool Function(PredictiveBackEvent event) canClaim;

  /// 认领并启动/延续本次手势；返回 false 表示放弃认领。
  final bool Function(PredictiveBackEvent event) onStart;

  final void Function(PredictiveBackEvent event) onUpdate;
  final VoidCallback onCancel;
  final VoidCallback onCommit;

  /// App 进后台、被按钮事件中断或认领切换时的强制复位回调。
  final VoidCallback onForceCancel;
}

/// 全局唯一的 Android 预测式返回仲裁器。
///
/// 解决 Flutter `WidgetsBinding._handleStartBackGesture` 不短路导致的多认领
/// 问题：无论页面路由、弹窗、嵌套 Navigator 还是嵌入式浮层，全场只注册
/// 本单份 [WidgetsBindingObserver]，按优先级与注册顺序（LIFO）选出**恰好
/// 一个**认领者；同时为下层页面和全屏侧滑返回提供轻量的活跃状态查询与互斥。
class PredictiveBackCoordinator with WidgetsBindingObserver {
  PredictiveBackCoordinator._();

  static final PredictiveBackCoordinator instance =
      PredictiveBackCoordinator._();

  final List<PredictiveBackParticipant> _participants =
      <PredictiveBackParticipant>[];
  PredictiveBackParticipant? _active;
  bool _observerAttached = false;
  bool _enabled = true;

  /// 是否启用应用内 Android 预测式返回；关闭时立即安全复位进行中手势并拒绝后续认领。
  bool get enabled => _enabled;

  set enabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    if (!value) {
      _forceCancelActive();
    }
  }

  /// 每个 Navigator 当前处于「预测式返回视觉周期（拖动/回弹/提交退场）」的顶层路由。
  final Map<NavigatorState, ModalRoute<dynamic>> _visualRoutes =
      <NavigatorState, ModalRoute<dynamic>>{};
  final ValueNotifier<int> _visualVersion = ValueNotifier<int>(0);

  /// 正在进行应用内本地侧滑（如全屏侧滑返回）的路由集合，与系统预测返回互斥。
  final Set<ModalRoute<dynamic>> _localSwipeRoutes = <ModalRoute<dynamic>>{};

  /// 视觉状态变化通知：下层页面监听此通知以在预测返回期间切换为静态铺满+轻暗幕。
  ValueListenable<int> get visualListenable => _visualVersion;

  static bool get isSupportedPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  void register(PredictiveBackParticipant participant) {
    if (_participants.contains(participant)) return;
    _participants.add(participant);
    _syncObserver();
  }

  void unregister(PredictiveBackParticipant participant) {
    if (identical(_active, participant)) {
      _active = null;
    }
    _participants.remove(participant);
    _syncObserver();
  }

  void _syncObserver() {
    if (_participants.isNotEmpty && !_observerAttached) {
      WidgetsBinding.instance.addObserver(this);
      _observerAttached = true;
    } else if (_participants.isEmpty && _observerAttached) {
      WidgetsBinding.instance.removeObserver(this);
      _observerAttached = false;
    }
  }

  // —— 视觉周期与本地侧滑互斥 ——

  void beginVisualRoute(
    NavigatorState navigator,
    ModalRoute<dynamic> route,
  ) {
    if (identical(_visualRoutes[navigator], route)) return;
    _visualRoutes[navigator] = route;
    _visualVersion.value++;
  }

  void endVisualRoute(
    NavigatorState? navigator,
    ModalRoute<dynamic> route,
  ) {
    var changed = false;
    if (navigator != null && identical(_visualRoutes[navigator], route)) {
      _visualRoutes.remove(navigator);
      changed = true;
    } else {
      final staleKeys = <NavigatorState>[];
      for (final entry in _visualRoutes.entries) {
        if (identical(entry.value, route) || !entry.key.mounted) {
          staleKeys.add(entry.key);
        }
      }
      for (final key in staleKeys) {
        _visualRoutes.remove(key);
        changed = true;
      }
    }
    if (changed) {
      _visualVersion.value++;
    }
  }

  /// 当前 [route] 是否正作为下层页面被其所在 Navigator 上方的预测返回覆盖。
  bool isUnderPredictiveBack(ModalRoute<dynamic> route) {
    final nav = route.navigator;
    if (nav == null) return false;
    final activeRoute = _visualRoutes[nav];
    return activeRoute != null && !identical(activeRoute, route);
  }

  /// [navigator] 当前是否存在活跃的系统预测式返回（拖动中或收尾动画中）。
  bool isPredictiveBackActiveFor(NavigatorState? navigator) {
    if (navigator == null) return false;
    if (_visualRoutes.containsKey(navigator)) return true;
    final active = _active;
    return active != null && identical(active.navigator, navigator);
  }

  void beginLocalSwipe(ModalRoute<dynamic> route) {
    _localSwipeRoutes.add(route);
  }

  void endLocalSwipe(ModalRoute<dynamic> route) {
    _localSwipeRoutes.remove(route);
  }

  bool isLocalSwipeActiveFor(NavigatorState? navigator) {
    if (navigator == null || _localSwipeRoutes.isEmpty) return false;
    for (final route in _localSwipeRoutes) {
      if (identical(route.navigator, navigator)) return true;
    }
    return false;
  }

  /// [route] 内部是否挂载着仍有历史栈可返回的嵌套 Navigator（如宽屏设置页右侧栏）。
  ///
  /// 存在时外层宿主路由必须让位，防止内层子页被 PopScope/转场拦截时外层误抢手势。
  bool isOccupiedByNestedNavigator(ModalRoute<dynamic> route) {
    final hostNav = route.navigator;
    if (hostNav == null) return false;
    for (final p in _participants) {
      final nav = p.navigator;
      if (nav == null || identical(nav, hostNav) || !nav.mounted) continue;
      if (!nav.canPop()) continue;
      if (_isNavigatorDescendantOfRoute(nav, route)) return true;
    }
    return false;
  }

  static bool _isNavigatorDescendantOfRoute(
    NavigatorState navigator,
    ModalRoute<dynamic> ancestorRoute,
  ) {
    BuildContext? ctx = navigator.context;
    final visited = <ModalRoute<dynamic>>{};
    while (ctx != null) {
      final parentRoute = ModalRoute.of(ctx);
      if (parentRoute == null || !visited.add(parentRoute)) return false;
      if (identical(parentRoute, ancestorRoute)) return true;
      final parentNav = parentRoute.navigator;
      if (parentNav == null || !parentNav.mounted) return false;
      ctx = parentNav.context;
    }
    return false;
  }

  // —— WidgetsBindingObserver ——

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (!isSupportedPlatform || !_enabled) return false;

    // 按钮事件绝不认领；若上一轮手势未收尾则先安全复位。
    if (backEvent.isButtonEvent) {
      _forceCancelActive();
      return false;
    }

    // 1. 活跃手势重入（部分机型同一次按压内重发 startBackGesture，不补发 cancel）。
    final current = _active;
    if (current != null) {
      if (_participants.contains(current) &&
          (current.canResume?.call(backEvent) ?? false) &&
          current.onStart(backEvent)) {
        return true;
      }
      _forceCancelActive();
    }

    // 2. 按 (priority, order, 注册倒序 LIFO) 择优，选出唯一认领者并短路。
    final ordered = _orderedParticipants();
    for (final candidate in ordered) {
      if (!_participants.contains(candidate)) continue;
      final resumeOk = candidate.canResume?.call(backEvent) ?? false;
      final claimOk = resumeOk || candidate.canClaim(backEvent);
      if (!claimOk) continue;

      if (candidate.priority == PredictiveBackPriority.route &&
          candidate.route != null) {
        if (isLocalSwipeActiveFor(candidate.navigator)) continue;
        if (isOccupiedByNestedNavigator(candidate.route!)) continue;
      }

      if (candidate.onStart(backEvent)) {
        _active = candidate;
        return true;
      }
    }
    return false;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    final active = _active;
    if (active == null || !_participants.contains(active)) return;
    active.onUpdate(backEvent);
  }

  @override
  void handleCancelBackGesture() {
    final active = _active;
    if (active == null) return;
    _active = null;
    if (_participants.contains(active)) {
      active.onCancel();
    }
  }

  @override
  void handleCommitBackGesture() {
    final active = _active;
    if (active == null) return;
    _active = null;
    if (_participants.contains(active)) {
      active.onCommit();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.hidden &&
        state != AppLifecycleState.paused) {
      return;
    }
    _forceCancelActive();
  }

  void _forceCancelActive() {
    final active = _active;
    if (active == null) return;
    _active = null;
    if (_participants.contains(active)) {
      active.onForceCancel();
    }
  }

  List<PredictiveBackParticipant> _orderedParticipants() {
    if (_participants.length <= 1) {
      return List<PredictiveBackParticipant>.of(_participants);
    }
    // 拷贝带索引以保证稳定排序：priority 高 → order 高 → 后注册（index 大）优先。
    final indexed = <({int index, PredictiveBackParticipant p})>[
      for (var i = 0; i < _participants.length; i++)
        (index: i, p: _participants[i]),
    ];
    indexed.sort((a, b) {
      final byPriority = b.p.priority.index.compareTo(a.p.priority.index);
      if (byPriority != 0) return byPriority;
      final byOrder = b.p.order.compareTo(a.p.order);
      if (byOrder != 0) return byOrder;
      return b.index.compareTo(a.index);
    });
    return [for (final item in indexed) item.p];
  }
}
