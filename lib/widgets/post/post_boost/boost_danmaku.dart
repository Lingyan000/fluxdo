import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/foundation.dart' show ValueListenable, visibleForTesting;
import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        LayerHandle,
        PaintingContext,
        PipelineOwner,
        RenderProxyBox,
        TransformLayer;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/utils/avatar_url.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../models/topic.dart';
import '../../../utils/url_helper.dart';
import '../../common/emoji_text.dart';
import '../../common/smart_avatar.dart';
import 'boost_content.dart';
import '../../../theme/app_colors.dart';

typedef BoostDanmakuTapCallback = void Function(Boost boost, Rect? anchorRect);

Rect? _globalRectOf(BuildContext context) {
  final renderObject = context.findRenderObject();
  if (renderObject is! RenderBox || !renderObject.hasSize) {
    return null;
  }
  final topLeft = renderObject.localToGlobal(Offset.zero);
  return topLeft & renderObject.size;
}

/// Boost 弹幕：多轨道，从右往左飘，视频弹幕样式（透明背景 + 白字描边）。
///
/// 用法：作为 Stack 内的子级叠加到帖子内容上方。
/// 仅当帖子进入可视区域时才驱动动画。
class BoostDanmaku extends StatefulWidget {
  final Object? visibilityKey;
  final List<Boost> boosts;
  final BoostDanmakuTapCallback? onBoostTap;

  /// 滚动速度（px/秒）
  final double pixelsPerSecond;

  /// 单条之间发射间隔（秒）
  final double launchIntervalSeconds;

  /// 单条之间发射间隔抖动（秒）
  final double launchIntervalJitterSeconds;

  /// 最大轨道数（实际轨道数会按可用高度自动收缩，至少 1 条）
  final int maxTrackCount;

  /// 轨道高度
  final double trackHeight;

  /// 高亮指定用户名的 boost
  final String? highlightUsername;

  const BoostDanmaku({
    super.key,
    required this.visibilityKey,
    required this.boosts,
    this.onBoostTap,
    this.pixelsPerSecond = 60,
    this.launchIntervalSeconds = 1.4,
    this.launchIntervalJitterSeconds = 0.7,
    this.maxTrackCount = 3,
    this.trackHeight = 36,
    this.highlightUsername,
  });

  /// 仅供测试：观测弹幕容器父级 build 次数。
  @visibleForTesting
  static VoidCallback? debugOnParentBuild;

  /// 仅供测试：观测单条弹幕内容子树 build 次数。
  @visibleForTesting
  static VoidCallback? debugOnItemBuild;

  /// 仅供测试：当前处于运行状态的弹幕 Ticker 计数。
  @visibleForTesting
  static int get debugActiveTickerCount => _BoostDanmakuState._activeTickerCount;

  @override
  State<BoostDanmaku> createState() => _BoostDanmakuState();
}

class _BoostDanmakuState extends State<BoostDanmaku>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static int _activeTickerCount = 0;

  late final Ticker _ticker;
  bool _tickerTrackedActive = false;
  Duration _lastElapsed = Duration.zero;

  final List<_FlyingDanmaku> _flying = [];

  /// 待发射队列(groupingKey,FIFO)。此前是 _nextGroupIndex 单调指针,
  /// 隐含"组只会追加"假设 —— 新 boost 内容与已放完的组相同时组数不变、
  /// 指针已到末尾,永远不再发射。改为队列后按"含未见过的 boost"补队。
  final List<String> _pendingKeys = [];

  /// 已进过队的 boost id:didUpdateWidget 时凭差集识别新到的 boost,
  /// 把它所在的组(含合入已有组的情况)重新补进发射队列。
  final Set<int> _seenBoostIds = {};

  double _secondsUntilNextLaunch = 0;
  late List<double> _trackLastRightEdge;
  double _viewportWidth = 0;
  int _trackCount = 1;
  bool _visible = false;
  bool _appActive = true;
  bool _tickerModeEnabled = true;

  final math.Random _rng = math.Random();

  late List<BoostGroup> _groups;
  Map<String, BoostGroup> _groupsByKey = const {};

  @override
  void initState() {
    super.initState();
    _rebuildGroups();
    _pendingKeys.addAll(_groups.map((g) => g.groupingKey));
    _trackCount = widget.maxTrackCount.clamp(1, widget.maxTrackCount);
    _trackLastRightEdge = List.filled(_trackCount, -double.infinity);
    _ticker = createTicker(_onTick);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerModeEnabled = TickerMode.valuesOf(context).enabled;
    _syncTicker();
  }

  void _rebuildGroups() {
    _groups = groupBoostsByContent(widget.boosts);
    _groupsByKey = {for (final g in _groups) g.groupingKey: g};
    _seenBoostIds.addAll(widget.boosts.map((b) => b.id));
  }

  void _clearFlying() {
    for (final item in _flying) {
      item.dispose();
    }
    _flying.clear();
  }

  @override
  void didUpdateWidget(covariant BoostDanmaku oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.boosts != widget.boosts) {
      final newIds = widget.boosts
          .map((b) => b.id)
          .where((id) => !_seenBoostIds.contains(id))
          .toSet();
      _rebuildGroups();
      if (_groups.isEmpty && _flying.isNotEmpty) {
        _clearFlying();
      }
      // 组已消失(boost 被删)的排队项出队
      _pendingKeys.removeWhere((key) => !_groupsByKey.containsKey(key));
      // 含新 boost 的组补进队列:全新组、和"新 boost 合入已放完的组"
      // 都会重飞一次(展示最新 ×count)
      for (final group in _groups) {
        if (_pendingKeys.contains(group.groupingKey)) continue;
        if (group.boosts.any((b) => newIds.contains(b.id))) {
          _pendingKeys.add(group.groupingKey);
        }
      }
      _syncTicker(); // 统一经 _syncTicker 裁决，严守 TickerMode 与前后台状态
    }
  }

  void _startTicker() {
    if (_ticker.isActive) return;
    // Ticker 每次重新启动都会从零计时，必须同步重置差值基准，
    // 否则从后台/离屏恢复时第一帧会把暂停时长当作动画位移。
    _lastElapsed = Duration.zero;
    _ticker.start();
    if (!_tickerTrackedActive) {
      _tickerTrackedActive = true;
      _activeTickerCount++;
    }
  }

  void _stopTicker() {
    if (_ticker.isActive) {
      _ticker.stop();
    }
    _lastElapsed = Duration.zero;
    if (_tickerTrackedActive) {
      _tickerTrackedActive = false;
      _activeTickerCount--;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopTicker();
    _ticker.dispose();
    _clearFlying();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appActive = state == AppLifecycleState.resumed;
    _syncTicker();
  }

  bool get _hasAnimationWork => _pendingKeys.isNotEmpty || _flying.isNotEmpty;

  void _syncTicker() {
    final shouldRun =
        mounted &&
        _visible &&
        _appActive &&
        _tickerModeEnabled &&
        _viewportWidth > 0 &&
        _groups.isNotEmpty &&
        _hasAnimationWork;
    if (shouldRun) {
      _startTicker();
    } else {
      _stopTicker();
    }
  }

  void _onTick(Duration elapsed) {
    final delta = elapsed - _lastElapsed;
    _lastElapsed = elapsed;
    if (!_visible || !_appActive || !_tickerModeEnabled || !_hasAnimationWork) {
      _syncTicker();
      return;
    }
    final dt = delta.inMicroseconds / Duration.microsecondsPerSecond;
    if (dt <= 0) return;

    var slotsChanged = false;
    final step = widget.pixelsPerSecond * dt;
    for (final item in _flying) {
      item.setX(item.x - step);
    }
    for (var i = _flying.length - 1; i >= 0; i--) {
      final item = _flying[i];
      if (item.x + item.width < -8) {
        _flying.removeAt(i);
        item.dispose();
        slotsChanged = true;
      }
    }

    for (var t = 0; t < _trackCount; t++) {
      _trackLastRightEdge[t] = -double.infinity;
    }
    for (final item in _flying) {
      if (item.track >= _trackCount) continue;
      final right = item.x + item.width;
      if (right > _trackLastRightEdge[item.track]) {
        _trackLastRightEdge[item.track] = right;
      }
    }

    // 队列非空才安排下一次发射；发完即止，不循环。
    if (_pendingKeys.isNotEmpty) {
      _secondsUntilNextLaunch -= dt;
      if (_secondsUntilNextLaunch <= 0) {
        if (_tryLaunchNext()) {
          slotsChanged = true;
        }
        final jitter =
            (_rng.nextDouble() * 2 - 1) * widget.launchIntervalJitterSeconds;
        _secondsUntilNextLaunch = math.max(
          0.3,
          widget.launchIntervalSeconds + jitter,
        );
      }
    }

    // 仅在弹幕入轨或出屏移除时增删槽位，飞行中每帧零父 setState、零 RenderStack 重排。
    if (slotsChanged && mounted) {
      setState(() {});
    }

    // 最后一条飞出屏幕后立即停表，不再让空弹幕层永久占用 VSync
    // (_syncTicker 是唯一裁决点,比直接 _ticker.stop() 多兜可见性等
    // 其它条件)。
    _syncTicker();
  }

  bool _tryLaunchNext() {
    if (_pendingKeys.isEmpty) return false;
    var bestTrack = -1;
    var bestRight = double.infinity;
    for (var i = 0; i < _trackCount; i++) {
      if (_trackLastRightEdge[i] < bestRight) {
        bestRight = _trackLastRightEdge[i];
        bestTrack = i;
      }
    }
    if (bestTrack == -1) return false;
    if (bestRight > _viewportWidth - 24) return false;

    final group = _groupsByKey[_pendingKeys.removeAt(0)];
    if (group == null) return false;
    final isHighlighted =
        widget.highlightUsername != null &&
        group.boosts.any((b) => b.user.username == widget.highlightUsername);

    _flying.add(
      _FlyingDanmaku(
        group: group,
        track: bestTrack,
        initialX: _viewportWidth,
        width: 0,
        isHighlighted: isHighlighted,
      ),
    );
    return true;
  }

  Widget _slotFor(_FlyingDanmaku item) {
    final trackHeight = widget.trackHeight;
    final onBoostTap = widget.onBoostTap;
    final cached = item.cachedSlot;
    if (cached != null &&
        item.cachedTrackHeight == trackHeight &&
        identical(item.cachedOnBoostTap, onBoostTap)) {
      return cached;
    }
    final slot = Positioned(
      key: ObjectKey(item),
      left: 0,
      top: item.track * trackHeight,
      // 不设固定 height —— 让弹幕条按内容自适应，避免阴影/头像被裁；
      // 横向位移交给合成期 _DanmakuTranslate，飞行期间零父重建、零 Stack layout。
      child: _DanmakuTranslate(
        xListenable: item.xNotifier,
        child: RepaintBoundary(
          child: _DanmakuItem(
            item: item,
            trackHeight: trackHeight,
            onBoostTap: onBoostTap,
          ),
        ),
      ),
    );
    item
      ..cachedSlot = slot
      ..cachedTrackHeight = trackHeight
      ..cachedOnBoostTap = onBoostTap;
    return slot;
  }

  @override
  Widget build(BuildContext context) {
    assert(() {
      BoostDanmaku.debugOnParentBuild?.call();
      return true;
    }());
    if (_groups.isEmpty) {
      return const SizedBox.shrink();
    }

    return VisibilityDetector(
      key: ValueKey('boost_danmaku_${widget.visibilityKey}'),
      onVisibilityChanged: (info) {
        if (!mounted) return;
        final visible = info.visibleFraction > 0;
        if (visible != _visible) {
          _visible = visible;
          // 从不可见 → 可见且当前没有飞行中的弹幕时，重置一轮
          if (visible && _flying.isEmpty) {
            _pendingKeys
              ..clear()
              ..addAll(_groups.map((g) => g.groupingKey));
            _secondsUntilNextLaunch = 0;
          }
          _syncTicker();
        }
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          _viewportWidth = constraints.maxWidth;
          // 按可用高度自适应轨道数（至少 1 条，不超过 maxTrackCount）
          final maxByHeight = constraints.maxHeight.isFinite
              ? (constraints.maxHeight / widget.trackHeight).floor()
              : widget.maxTrackCount;
          final newTrackCount = maxByHeight
              .clamp(1, widget.maxTrackCount)
              .toInt();
          if (newTrackCount != _trackCount) {
            _trackCount = newTrackCount;
            _trackLastRightEdge = List.filled(_trackCount, -double.infinity);
          }
          _syncTicker();
          final height = widget.trackHeight * _trackCount;
          return Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: _viewportWidth,
              height: height,
              // RepaintBoundary 隔离弹幕层的合成重绘，避免连累整个 post item。
              child: RepaintBoundary(
                child: ClipRect(
                  child: Stack(
                    clipBehavior: Clip.hardEdge,
                    children: [for (final item in _flying) _slotFor(item)],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 合成期横向平移包装：直接监听 [xListenable] 并仅标记 `markNeedsPaint`，
/// 在合成层更新 `TransformLayer` 偏移，零 Widget 重建、零 `RenderStack` 重排，
/// 同时完整维护点击命中变换与 `applyPaintTransform`（保证点击锚点精准跟随）。
class _DanmakuTranslate extends SingleChildRenderObjectWidget {
  const _DanmakuTranslate({
    required this.xListenable,
    required super.child,
  });

  final ValueListenable<double> xListenable;

  @override
  _RenderDanmakuTranslate createRenderObject(BuildContext context) =>
      _RenderDanmakuTranslate(xListenable);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderDanmakuTranslate renderObject,
  ) {
    renderObject.xListenable = xListenable;
  }
}

class _RenderDanmakuTranslate extends RenderProxyBox {
  _RenderDanmakuTranslate(this._xListenable);

  ValueListenable<double> _xListenable;
  final LayerHandle<TransformLayer> _transformLayer =
      LayerHandle<TransformLayer>();

  set xListenable(ValueListenable<double> value) {
    if (identical(_xListenable, value)) return;
    if (attached) {
      _xListenable.removeListener(markNeedsPaint);
    }
    _xListenable = value;
    if (attached) {
      _xListenable.addListener(markNeedsPaint);
    }
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => child != null;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _xListenable.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _xListenable.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    return hitTestChildren(result, position: position);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final child = this.child;
    if (child == null) return false;
    return result.addWithPaintOffset(
      offset: Offset(_xListenable.value, 0.0),
      position: position,
      hitTest: (BoxHitTestResult result, Offset transformed) =>
          child.hitTest(result, position: transformed),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    transform.multiply(Matrix4.translationValues(_xListenable.value, 0.0, 0.0));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) {
      _transformLayer.layer = null;
      return;
    }
    _transformLayer.layer = context.pushTransform(
      needsCompositing,
      offset,
      Matrix4.translationValues(_xListenable.value, 0.0, 0.0),
      super.paint,
      oldLayer: _transformLayer.layer,
    );
  }

  @override
  void dispose() {
    _transformLayer.layer = null;
    super.dispose();
  }
}

/// 单条弹幕的轻量横向位移信号。
///
/// 相比 [ValueNotifier]，无内部数组扩容开销，也避免槽位移除/页面销毁时
/// `State.dispose()` 早于子 `RenderObject.detach()` 导致的 dispose 顺序竞态。
class _DanmakuXSignal implements ValueListenable<double> {
  _DanmakuXSignal(this._value);

  double _value;
  List<VoidCallback>? _listeners;

  @override
  double get value => _value;

  set value(double next) {
    if (_value == next) return;
    _value = next;
    final listeners = _listeners;
    if (listeners == null || listeners.isEmpty) return;
    for (var i = 0; i < listeners.length; i++) {
      listeners[i]();
    }
  }

  @override
  void addListener(VoidCallback listener) {
    final listeners = _listeners ??= <VoidCallback>[];
    if (!listeners.contains(listener)) {
      listeners.add(listener);
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    _listeners?.remove(listener);
  }

  void clear() {
    _listeners?.clear();
    _listeners = null;
  }
}

class _FlyingDanmaku {
  final BoostGroup group;
  final int track;
  final _DanmakuXSignal xNotifier;
  double width;
  final bool isHighlighted;
  final String displayText;
  final List<BoostUser> uniqueUsers;

  Widget? cachedSlot;
  double? cachedTrackHeight;
  BoostDanmakuTapCallback? cachedOnBoostTap;

  _FlyingDanmaku({
    required this.group,
    required this.track,
    required double initialX,
    required this.width,
    required this.isHighlighted,
  }) : xNotifier = _DanmakuXSignal(initialX),
       displayText = _resolveDisplayText(group),
       uniqueUsers = _extractUniqueUsers(group.boosts);

  double get x => xNotifier.value;

  void setX(double value) {
    xNotifier.value = value;
  }

  void dispose() {
    cachedSlot = null;
    cachedOnBoostTap = null;
    xNotifier.clear();
  }

  static String _resolveDisplayText(BoostGroup group) {
    final parsed = BoostContentParser.parse(group.boosts.first.cooked);
    final raw =
        (group.displayText.isNotEmpty ? group.displayText : parsed.displayText)
            .trim();
    return raw.isEmpty ? 'Boost' : raw;
  }

  static List<BoostUser> _extractUniqueUsers(List<Boost> boosts) {
    final byId = <int, BoostUser>{};
    for (final b in boosts) {
      byId.putIfAbsent(b.user.id, () => b.user);
    }
    return byId.values.toList(growable: false);
  }
}

class _DanmakuItem extends StatefulWidget {
  final _FlyingDanmaku item;
  final double trackHeight;
  final BoostDanmakuTapCallback? onBoostTap;

  const _DanmakuItem({
    required this.item,
    required this.trackHeight,
    required this.onBoostTap,
  });

  @override
  State<_DanmakuItem> createState() => _DanmakuItemState();
}

class _DanmakuItemState extends State<_DanmakuItem> {
  final GlobalKey _key = GlobalKey();
  bool _reportScheduled = false;

  @override
  void initState() {
    super.initState();
    _scheduleReport();
  }

  @override
  void didUpdateWidget(covariant _DanmakuItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.item, widget.item) ||
        oldWidget.trackHeight != widget.trackHeight) {
      _scheduleReport();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 字体缩放、主题或本地化变化可能改变弹幕固有宽度。
    _scheduleReport();
  }

  void _scheduleReport() {
    if (_reportScheduled) return;
    _reportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reportScheduled = false;
      if (!mounted) return;
      _report();
    });
  }

  void _report() {
    final ctx = _key.currentContext;
    if (ctx == null) return;
    final box = ctx.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final measuredWidth = box.size.width;
    if ((measuredWidth - widget.item.width).abs() > 0.5) {
      widget.item.width = measuredWidth;
    }
  }

  void _handleTap() {
    final onTap = widget.onBoostTap;
    if (onTap == null) return;
    final itemContext = _key.currentContext ?? context;
    onTap(widget.item.group.boosts.first, _globalRectOf(itemContext));
  }

  @override
  Widget build(BuildContext context) {
    assert(() {
      BoostDanmaku.debugOnItemBuild?.call();
      return true;
    }());
    final theme = FluxTheme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final group = widget.item.group;
    final fallbackText = widget.item.displayText;

    // 视频弹幕风格：白字 + 深色描边 / 暗色模式 = 浅描边
    final textColor = isDark ? FluxSwatches.white : FluxSwatches.white;
    final strokeColor = isDark
        ? FluxSwatches.black.withValues(alpha: 0.85)
        : FluxSwatches.black.withValues(alpha: 0.7);
    final highlightColor = theme.colorScheme.primary;

    final baseStyle = TextStyle(
      fontSize: 14,
      height: 1.0,
      fontWeight: FontWeight.w600,
      color: widget.item.isHighlighted ? highlightColor : textColor,
      shadows: [
        // 四向 0.8px 描边 + 一层轻投影，保证在亮色背景也清晰可读
        Shadow(
          color: strokeColor,
          blurRadius: 0,
          offset: const Offset(-0.8, 0),
        ),
        Shadow(color: strokeColor, blurRadius: 0, offset: const Offset(0.8, 0)),
        Shadow(
          color: strokeColor,
          blurRadius: 0,
          offset: const Offset(0, -0.8),
        ),
        Shadow(color: strokeColor, blurRadius: 0, offset: const Offset(0, 0.8)),
        Shadow(color: strokeColor, blurRadius: 1.5),
      ],
    );

    final users = widget.item.uniqueUsers;
    final showCount = group.count > 1;

    return SizedBox(
      height: widget.trackHeight,
      child: Align(
        alignment: Alignment.centerLeft,
        child: KeyedSubtree(
          key: _key,
          child: GestureDetector(
            onTap: widget.onBoostTap == null ? null : _handleTap,
            onLongPress: widget.onBoostTap == null ? null : _handleTap,
            behavior: HitTestBehavior.opaque,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: ShapeDecoration(
                color: FluxSwatches.black.withValues(alpha: 0.42),
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(999),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  _AvatarStrip(
                    users: users,
                    isHighlighted: widget.item.isHighlighted,
                  ),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 260),
                    child: EmojiText(
                      fallbackText,
                      style: baseStyle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (showCount) ...[
                    const SizedBox(width: 4),
                    Text(
                      '×${group.count}',
                      style: baseStyle.copyWith(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: widget.item.isHighlighted
                            ? highlightColor
                            : context.appColors.amber.shade300,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 头像条：单个 boost 显示单头像；多人 group 显示堆叠两/三头像。
class _AvatarStrip extends StatelessWidget {
  final List<BoostUser> users;
  final bool isHighlighted;

  const _AvatarStrip({required this.users, required this.isHighlighted});

  @override
  Widget build(BuildContext context) {
    final visible = users.take(3).toList(growable: false);
    final theme = FluxTheme.of(context);
    const size = 18.0;
    const overlap = 10.0;
    final totalWidth = visible.isEmpty
        ? 0.0
        : size + (visible.length - 1) * overlap;

    final borderColor = isHighlighted
        ? theme.colorScheme.primary
        : FluxSwatches.white.withValues(alpha: 0.9);

    return SizedBox(
      width: totalWidth,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (var i = 0; i < visible.length; i++)
            Positioned(
              left: i * overlap,
              child: Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: borderColor, width: 1.2),
                  boxShadow: const [
                    BoxShadow(color: Color(0x66000000), blurRadius: 2),
                  ],
                ),
                child: SmartAvatar(
                  imageUrl: visible[i].avatarTemplate.isNotEmpty
                      ? UrlHelper.resolveUrlWithCdn(
                          AvatarUrl.resolve(
                            visible[i].avatarTemplate,
                            size: 48,
                          ),
                        )
                      : null,
                  radius: size / 2,
                  fallbackText: visible[i].username,
                  backgroundColor: const Color(0x33FFFFFF),
                  foregroundColor: FluxSwatches.white,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 弹幕图标（Material Icons 没有合适的弹幕图形，自绘）。
/// [off] 为 true 时叠加一条关闭斜杠。
class DanmakuIcon extends StatelessWidget {
  final Color color;
  final bool off;
  final double size;

  const DanmakuIcon({
    super.key,
    required this.color,
    this.off = false,
    this.size = 24,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _DanmakuIconPainter(color: color, off: off),
      ),
    );
  }
}

class _DanmakuIconPainter extends CustomPainter {
  final Color color;
  final bool off;
  _DanmakuIconPainter({required this.color, required this.off});

  @override
  void paint(Canvas canvas, Size size) {
    // 居中绘制一个 18x18 的弹幕屏图标
    const double iconSize = 18;
    final dx = (size.width - iconSize) / 2;
    final dy = (size.height - iconSize) / 2;
    canvas.save();
    canvas.translate(dx, dy);

    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // 弹幕屏外框
    final rrect = RSuperellipse.fromRectAndRadius(
      const Rect.fromLTWH(1.2, 3.6, iconSize - 2.4, iconSize - 7.2),
      UiShapes.current.radius(3.2),
    );
    canvas.drawRSuperellipse(rrect, stroke);

    // 两条弹幕线
    canvas.drawLine(const Offset(3.6, 7.6), const Offset(11.2, 7.6), stroke);
    canvas.drawLine(const Offset(5.2, 11.0), const Offset(13.0, 11.0), stroke);

    if (off) {
      // 关闭斜杠（左下→右上）
      canvas.drawLine(
        const Offset(1.5, iconSize - 1.5),
        const Offset(iconSize - 1.5, 1.5),
        stroke,
      );
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _DanmakuIconPainter old) =>
      old.color != color || old.off != off;
}
