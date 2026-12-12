import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../models/read_later_item.dart';
import '../../providers/preferences_provider.dart';
import '../../providers/read_later_provider.dart';
import '../../theme/theme_style.dart';
import '../../utils/time_utils.dart';
import '../common/emoji_text.dart';
import '../floating_widget_mixin.dart';
import 'read_later_overlay.dart';

part 'read_later_quick_picker.dart';

/// 轻点打开清单，长按预览，滑入卡片松手打开。直接拖动可调整浮球位置。
class ReadLaterBubble extends ConsumerStatefulWidget {
  const ReadLaterBubble({super.key});

  @override
  ConsumerState<ReadLaterBubble> createState() => _ReadLaterBubbleState();
}

class _ReadLaterBubbleState extends ConsumerState<ReadLaterBubble>
    with TickerProviderStateMixin, FloatingWidgetMixin {
  static const _bubbleSize = 48.0;
  // 按下和展开共用一条时间轴，长按识别只决定何时允许选帖。
  late final _entry = AnimationController(
    vsync: this,
    duration: _QuickPickMotion.duration,
  )..addListener(_onEntryChanged);
  late final _dismiss = AnimationController(vsync: this)
    ..addStatusListener(_onDismissStatus);
  late final _shift = AnimationController(
    vsync: this,
    duration: _QuickPickMotion.switchTime,
    value: 1,
  );
  late final _motion = _QuickPickMotion(_entry, _dismiss, _shift);
  Offset? _pointer;
  _QuickPickLayout? _picker;
  int? _selection;
  bool _picking = false;

  @override
  double get floatingOverlap => 0;

  @override
  double get floatingBottomMargin => 80.0;

  @override
  double get initialRelativeY => 0.7;

  @override
  void initState() {
    super.initState();
    initFloating();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    updateFloatingDependencies();
    if (_picker != null && _picker!.screen != MediaQuery.sizeOf(context)) {
      _resetPicker();
    }
  }

  @override
  void dispose() {
    _entry.dispose();
    _dismiss.dispose();
    _shift.dispose();
    disposeFloating();
    super.dispose();
  }

  void _resetPicker() {
    _pointer = null;
    _selection = null;
    _picking = false;
    _picker = null;
    _entry.reset();
    _dismiss.reset();
    _motion.reset();
  }

  void _onDismissStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) setState(_resetPicker);
  }

  void _press(LongPressDownDetails details) {
    if (_picker != null || !_dismiss.isDismissed) setState(_resetPicker);
    _pointer = details.globalPosition;
    if (!isReducedMotionEnabled(context)) _entry.forward(from: 0);
  }

  void _onEntryChanged() {
    if (_pointer != null &&
        _picker == null &&
        _motion.hold >= _QuickPickMotion.lead) {
      _mountDeck();
    }
  }

  void _mountDeck() {
    final items = ref.read(readLaterProvider);
    if (items.isEmpty) return;
    final box = context.findRenderObject()! as RenderBox;
    final button = box.localToGlobal(Offset.zero) & box.size;
    setState(() {
      _picker = _QuickPickLayout.create(MediaQuery.of(context), button, items);
    });
  }

  void _startPicking(LongPressStartDetails _) {
    if (_pointer == null ||
        ref.read(readLaterProvider).isEmpty ||
        ref.read(readLaterOverlayOpenProvider) ||
        ref.read(topicPreviewCountProvider) > 0) {
      _cancelPicking();
      return;
    }
    if (_picker == null) _mountDeck();
    setState(() => _picking = true);
    HapticFeedback.lightImpact();
    if (isReducedMotionEnabled(context)) {
      _entry.value = 1;
    } else if (_entry.value < _QuickPickMotion.activation) {
      _entry.forward(from: _QuickPickMotion.activation);
    }
  }

  void _updatePicking(LongPressMoveUpdateDetails details) {
    if (!_picking) return;
    final layout = _picker!;
    final pointer = details.globalPosition;
    if (_pointer == pointer) return;
    _pointer = pointer;
    final index = layout.cardAt(
      context,
      pointer,
      _motion,
      entering: _selection == null,
    );
    if (index != null) {
      _motion.show(
        index,
        layout.items.length,
        reduced: isReducedMotionEnabled(context),
      );
    }
    // 只有新的手指移动能改变松手动作，动画本身不参与选择。
    _select(layout.onEdge(pointer) ? null : index);
  }

  void _select(int? next) {
    if (next == _selection) return;
    setState(() => _selection = next);
    if (next == null) {
      HapticFeedback.mediumImpact();
    } else {
      HapticFeedback.selectionClick();
    }
  }

  void _finishPicking() {
    if (!_picking) return;
    final picker = _picker!;
    // 抬手坐标可能漂移，始终执行最后一次提示的动作。
    final index = _selection;
    _cancelPicking();
    if (index == null ||
        ref.read(readLaterOverlayOpenProvider) ||
        ref.read(topicPreviewCountProvider) > 0) {
      return;
    }
    final item = picker.items[index];
    if (ref.read(readLaterProvider).contains(item)) {
      ReadLaterOverlay.openTopic(item);
    }
  }

  void _cancelPicking() {
    if (_pointer == null) return;
    _pointer = null;
    final wasPicking = _picking;
    if (wasPicking) setState(() => _picking = false);
    if (isReducedMotionEnabled(context) || _entry.value == 0) {
      setState(_resetPicker);
      return;
    }

    // 松手时缩短还没展开的卡片的退场时间，避免按住即放也闪出完整卡片。
    final open = _motion.open.clamp(0.0, 1.0);
    if (wasPicking && open > 0.25 && _entry.isAnimating) {
      // 维持当前速度开始减速，80 毫秒后停住，退场淡出独立进行。
      const coast = Duration(milliseconds: 80);
      final distance =
          coast.inMilliseconds / (2 * _QuickPickMotion.duration.inMilliseconds);
      _entry.animateTo(
        math.min(1.0, _entry.value + distance),
        duration: coast,
        curve: Curves.decelerate,
      );
    } else {
      _entry.stop();
    }
    _dismiss.animateTo(
      1,
      duration: Duration(milliseconds: 120 + (150 * open).round()),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(preferencesProvider.select((p) => p.readLaterInFeed))) {
      if (_pointer != null || _picker != null) _resetPicker();
      return const SizedBox.shrink();
    }
    final appReady = ref.watch(appReadyProvider);
    final count = ref.watch(readLaterProvider.select((items) => items.length));
    ref.listen(readLaterProvider, (_, _) => _cancelPicking());
    if (!appReady || count == 0) return const SizedBox.shrink();

    final pos = floatingPosition();
    final visible =
        floatingIsInitialized &&
        !ref.watch(readLaterOverlayOpenProvider) &&
        ref.watch(topicPreviewCountProvider) == 0;
    final duration = isReducedMotionEnabled(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    final picker = _picker;
    return Positioned(
      left: pos.left,
      top: pos.top,
      right: pos.right,
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            // 卡片从浮球边缘伸出，始终由浮球接收这一轮指针事件。
            if (picker != null && visible)
              Positioned.fill(
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: _QuickPickDeck(
                      layout: picker,
                      motion: _motion,
                      selection: _selection,
                    ),
                  ),
                ),
              ),
            IgnorePointer(
              ignoring: !visible,
              child: AnimatedScale(
                scale: visible ? 1 : 0,
                duration: duration,
                curve: Curves.easeOutCubic,
                child: AnimatedOpacity(
                  opacity: visible ? 1 : 0,
                  duration: duration,
                  child: _buildGestureTarget(context, count),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGestureTarget(BuildContext context, int count) {
    final settings = MediaQuery.gestureSettingsOf(context);
    return Listener(
      onPointerCancel: (_) => _cancelPicking(),
      child: RawGestureDetector(
        gestures: {
          LongPressGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(
                  duration: _QuickPickMotion.holdTime,
                ),
                (recognizer) => recognizer
                  ..gestureSettings = settings
                  ..onLongPressDown = _press
                  ..onLongPressStart = _startPicking
                  ..onLongPressMoveUpdate = _updatePicking
                  ..onLongPressUp = _finishPicking
                  ..onLongPressCancel = _cancelPicking,
              ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (details) {
            _cancelPicking();
            onFloatingPanStart(details);
          },
          onPanUpdate: onFloatingPanUpdate,
          onPanEnd: onFloatingPanEnd,
          onTap: () {
            _cancelPicking();
            ReadLaterOverlay.show();
          },
          child: Semantics(
            button: true,
            label: context.l10n.readLater_title,
            liveRegion: _picking,
            value: !_picking
                ? '$count'
                : _selection == null
                ? context.l10n.readLater_releaseToCancel
                : '${context.l10n.readLater_releaseToOpen} ${_picker!.items[_selection!].title}',
            onLongPressHint: context.l10n.readLater_preview,
            excludeSemantics: true,
            child: _buildButton(context, count),
          ),
        ),
      ),
    );
  }

  Widget _buildButton(BuildContext context, int count) {
    final colors = Theme.of(context).colorScheme;
    final radius = context.shapes.radius(_bubbleSize / 2);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.horizontal(
        left: floatingIsAdsorbed && !floatingIsRight ? Radius.zero : radius,
        right: floatingIsAdsorbed && floatingIsRight ? Radius.zero : radius,
      ),
    );
    final edge = floatingIsRight ? Alignment.centerRight : Alignment.centerLeft;
    final reduced = isReducedMotionEnabled(context);
    return SizedBox.square(
      dimension: _bubbleSize,
      child: AnimatedBuilder(
        animation: _motion.changes,
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.2,
          child: Badge(
            backgroundColor: colors.primaryContainer,
            textColor: colors.onPrimaryContainer,
            largeSize: 19,
            label: Text('$count'),
          ),
        ),
        builder: (context, badge) {
          final hold = _motion.hold;
          final open = _motion.open;
          final out = _motion.dismiss.value;
          // 先按下再舒展，触发前已开始向内侧伸出，徽标和按钮一起移动。
          final squeeze = const Interval(
            0,
            0.38,
            curve: Curves.easeOutQuad,
          ).transform(hold);
          final lift = const Interval(
            0.34,
            1,
            curve: Curves.easeInOut,
          ).transform(hold);
          final scale =
              1 + (0.135 * lift - 0.095 * squeeze) * (1 - open) * (1 - out);
          final ring = (1 - open).clamp(0.0, 1.0) * (1 - out);
          final icon = !_picking
              ? Symbols.book_ribbon_rounded
              : _selection == null
              ? Symbols.close_rounded
              : Symbols.check_rounded;
          return Transform.scale(
            alignment: edge,
            scale: reduced ? 1 : scale,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: Material(
                    shape: shape,
                    color: colors.inverseSurface,
                    elevation: context.themeStyle.shadows ? 3 : 0,
                    shadowColor: colors.shadow,
                    child: Center(
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          if (!reduced && hold > 0 && ring > 0)
                            SizedBox.square(
                              dimension: 37,
                              child: CircularProgressIndicator(
                                value: hold,
                                strokeWidth: 1.8,
                                strokeCap: StrokeCap.round,
                                color: colors.onInverseSurface.withValues(
                                  alpha: 0.7 * ring,
                                ),
                                backgroundColor: colors.inverseSurface,
                              ),
                            ),
                          Icon(
                            icon,
                            fill: hold * (1 - Curves.easeOut.transform(out)),
                            size: 24,
                            color: colors.onInverseSurface,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: floatingIsRight ? -3 : null,
                  right: floatingIsRight ? null : -3,
                  top: -4,
                  child: badge!,
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
