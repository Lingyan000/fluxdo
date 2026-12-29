part of 'read_later_bubble.dart';

/// 长按前只从浮球下露出卡边。触发时弹簧继承预备动作的位移和速度。
class _QuickPickMotion {
  _QuickPickMotion(this.entry, this.dismiss, this.shift);

  static const holdTime = Duration(milliseconds: 350);
  static const duration = Duration(milliseconds: 800);
  static final activation = holdTime.inMilliseconds / duration.inMilliseconds;
  static const lead = 0.72;
  static const _peek = 0.075;
  static final _unfold = SpringSimulation(
    FluxMotion.defaultSpatial.description,
    _peek,
    1,
    2 * _peek / ((1 - lead) * holdTime.inMilliseconds / 1000),
  );
  static final _fan = SpringSimulation(
    FluxMotion.defaultSpatial.description,
    0,
    1,
    0,
  );

  final AnimationController entry;
  final AnimationController dismiss;
  late final changes = Listenable.merge([entry, dismiss]);

  double get hold => (entry.value / activation).clamp(0.0, 1.0);
  double get _elapsed =>
      (entry.value - activation) * duration.inMilliseconds / 1000;

  double get open {
    if (entry.isCompleted) return 1;
    if (entry.value < activation) {
      final t = ((hold - lead) / (1 - lead)).clamp(0.0, 1.0);
      return _peek * t * t;
    }
    return _unfold.x(_elapsed);
  }

  double fan(double layer) {
    if (entry.isCompleted) return 1;
    return _fan.x(math.max(0, _elapsed - 0.032 * layer));
  }

  double get scrim =>
      ((open - _peek) / (1 - _peek)).clamp(0.0, 1.0) *
      (1 -
          const Interval(
            0.18,
            1,
            curve: Curves.easeInOut,
          ).transform(dismiss.value));

  // 每两个相邻标题之间只有一个分界。切换中途改选时从当前分界继续，
  // 跳过多张也只收起旧卡、展开目标卡。
  static const switchTime = Duration(milliseconds: 210);
  static final _curve = FluxMotion.defaultEffects.curveFor(switchTime);
  final AnimationController shift;
  int _front = 0;
  List<double> _from = const [];

  // 分界外侧有展开卡时为 1，内侧有展开卡时为 0。
  double boundaryProgress(int index) {
    if (index < 0) return 1;
    final end = index < _front ? 1.0 : 0.0;
    if (shift.isCompleted) return end;
    final t = _curve.transform(shift.value);
    return _from[index] * (1 - t) + end * t;
  }

  void show(int index, int count, {required bool reduced}) {
    if (_front == index) return;
    _from = List.generate(count, boundaryProgress, growable: false);
    _front = index;
    if (reduced) {
      shift.value = 1;
    } else {
      shift.forward(from: 0);
    }
  }

  void reset() {
    _front = 0;
    _from = const [];
    shift.value = 1;
  }
}

typedef _CardFrame = ({
  int index,
  Rect rect,
  double scale,
  double alpha,
  double ink,
  double inset,
  double visible,
  double focus,
});

/// 展开的卡片和折起的标题共用一段固定的屏幕空间。浮球侧只预览，滑入卡面才可打开。
class _QuickPickLayout {
  static const hintHeight = 40.0;
  static const hintGap = 10.0;
  static const _hintSpace = hintHeight + hintGap;

  final Size screen;
  final Rect button;
  final Rect face;
  final bool upward;
  final double step;
  final double hintTop;
  final List<ReadLaterItem> items;

  const _QuickPickLayout._(
    this.screen,
    this.button,
    this.face,
    this.upward,
    this.step,
    this.hintTop,
    this.items,
  );

  factory _QuickPickLayout.create(
    MediaQueryData media,
    Rect button,
    List<ReadLaterItem> items,
  ) {
    final screen = media.size;
    final safe = media.padding.deflateRect(Offset.zero & screen).deflate(12);
    final right = button.center.dx > screen.width / 2;
    final upward = button.center.dy > safe.center.dy;
    final width = math.min(
      320.0,
      math.max(
        0.0,
        right ? button.left - 10 - safe.left : safe.right - button.right - 10,
      ),
    );
    final left = right ? button.left - 10 - width : button.right + 10;
    final picks = items.take(5);
    final hasExcerpt = picks.any(
      (item) => item.excerpt?.trim().isNotEmpty == true,
    );
    final room = math.max(0.0, safe.height - _hintSpace);
    final heading = math.max(64.0, media.textScaler.scale(16) * 2.7 + 20);
    final height = math.min(
      room,
      heading + 14 + media.textScaler.scale(13) * (hasExcerpt ? 4.6 : 1.6),
    );
    // 相邻卡片的中心始终露在外面，原路滑回时能选回上一张。
    final step = math.min(height, math.max(heading, height / 2 + 6));
    final capacity = step == 0 ? 1 : 1 + ((room - height) / step).floor();
    final cards = picks.take(capacity).toList(growable: false);
    final spread = step * (cards.length - 1);
    final desired = button.center.dy - height / 2 - (upward ? spread : 0);
    final above = desired >= safe.top + _hintSpace;
    final minTop = safe.top + (above ? _hintSpace : 0);
    final top = desired.clamp(
      minTop,
      math.max(minTop, minTop + room - height - spread),
    );
    final face = Rect.fromLTWH(
      left,
      top + (upward ? spread : 0),
      width,
      height,
    );
    return _QuickPickLayout._(
      screen,
      button,
      face,
      upward,
      step,
      above ? top - _hintSpace : top + spread + height + hintGap,
      cards,
    );
  }

  bool get right => button.center.dx > screen.width / 2;

  bool onEdge(Offset pointer) =>
      right ? pointer.dx >= face.right : pointer.dx <= face.left;

  RoundedSuperellipseBorder cardShape(
    BuildContext context,
    _QuickPickMotion motion,
  ) {
    return RoundedSuperellipseBorder(
      borderRadius:
          context.shapes.borderRadius(22) * (1 / (0.11 + 0.89 * motion.open)),
    );
  }

  // 绘制与命中共用卡片顺序和轮廓，避免在前后两层重叠的区域选中被挡住的标题。
  int? cardAt(
    BuildContext context,
    Offset pointer,
    _QuickPickMotion motion, {
    required bool entering,
  }) {
    final shape = cardShape(context, motion);
    final edge = onEdge(pointer);
    final point = edge ? Offset(face.center.dx, pointer.dy) : pointer;
    for (final frame in frames(motion).reversed) {
      if (frame.alpha < 0.5) continue;
      final local =
          frame.rect.center + (point - frame.rect.center) / frame.scale;
      if (!frame.rect.contains(local) ||
          !shape.getOuterPath(frame.rect).contains(local)) {
        continue;
      }
      if (entering &&
          !edge &&
          !frame.rect.deflate(6 / frame.scale).contains(local)) {
        return null;
      }
      // 展开途中掠过手指的卡边不能单独触发打开。
      final expanded = face.translate(0, (upward ? -step : step) * frame.index);
      if (!expanded.contains(point)) return null;
      return frame.index;
    }
    return null;
  }

  List<_CardFrame> frames(_QuickPickMotion motion) {
    final result = <_CardFrame>[];
    var front = 0;
    final open = motion.open;
    final extent = open.clamp(0.0, 1.0);
    final direction = upward ? -1.0 : 1.0;
    final start = button.center - face.center;
    final extra = face.height - step;
    final last = math.max(1, items.length - 1);
    // 从两头向当前展开项绘制，交接处先收短重叠部分，再交换前后顺序。
    for (var i = 0; i < items.length; i++) {
      final before = motion.boundaryProgress(i - 1);
      final after = motion.boundaryProgress(i);
      final focus = before - after;
      final near = math.max(0.0, 1 - 2 * before) * 22;
      final far = math.max(0.0, 2 * after - 1) * 22;
      final visible = step + extra * focus;
      final distance =
          step * i + (extra * (1 - before - after) + far - near) / 2;
      final layer = i * 2 / last;
      final leave = Interval(
        0.12 * (2 - layer),
        1 - 0.14 * layer,
        curve: Curves.easeInOut,
      ).transform(motion.dismiss.value);
      final offset = Offset(
        start.dx * (1 - open) + (right ? 24 : -24) * leave,
        start.dy * (1 - open) +
            direction * motion.fan(layer) * distance * (1 - 0.16 * leave),
      );
      final widthFactor = 1 - 0.055 * (1 - focus);
      final scale = (0.11 + 0.89 * open) * widthFactor * (1 - leave * 0.075);
      final surfaceIn = Interval(
        0.12 * layer,
        0.5 + layer * 0.12,
        curve: Curves.easeOut,
      );
      const textIn = Interval(0.28, 0.87, curve: Curves.easeInOut);
      final frame = (
        index: i,
        rect: Rect.fromCenter(
          center: face.center + offset,
          width: face.width,
          height: (visible + near + far) / widthFactor,
        ),
        scale: scale,
        alpha: surfaceIn.transform(extent) * (1 - leave),
        ink: textIn.transform(extent) * (1 - leave),
        inset: (upward ? far : near) / widthFactor,
        visible: visible / widthFactor,
        focus: focus,
      );
      if (after > 0.5) {
        result.add(frame);
        front++;
      } else {
        result.insert(front, frame);
      }
    }
    return result;
  }
}

class _QuickPickDeck extends StatelessWidget {
  const _QuickPickDeck({
    required this.layout,
    required this.motion,
    required this.selection,
  });

  final _QuickPickLayout layout;
  final _QuickPickMotion motion;
  final int? selection;

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colorScheme;
    final right = layout.right;
    final offset = -layout.button.topLeft;
    final face = layout.face.shift(offset);
    final cards = [
      for (var i = 0; i < layout.items.length; i++)
        RepaintBoundary(
          child: _QuickPickCard(
            item: layout.items[i],
            index: i,
            count: layout.items.length,
            upward: layout.upward,
            motion: motion,
            extraHeight: layout.face.height - layout.step,
          ),
        ),
    ];
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fromRect(
          rect: offset & layout.screen,
          child: AnimatedBuilder(
            animation: motion.changes,
            builder: (_, child) => Opacity(opacity: motion.scrim, child: child),
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: right ? Alignment.centerRight : Alignment.centerLeft,
                  end: right ? Alignment.centerLeft : Alignment.centerRight,
                  colors: [
                    colors.scrim.withValues(alpha: 0.48),
                    colors.scrim.withValues(alpha: 0.25),
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: AnimatedBuilder(
            animation: Listenable.merge([motion.changes, motion.shift]),
            builder: (context, _) => Stack(
              clipBehavior: Clip.none,
              children: [
                for (final frame in layout.frames(motion))
                  _positionCard(context, frame, cards[frame.index]),
              ],
            ),
          ),
        ),
        Positioned(
          left: face.left,
          width: face.width,
          top: layout.hintTop + offset.dy,
          height: _QuickPickLayout.hintHeight,
          child: AnimatedBuilder(
            animation: motion.changes,
            builder: (_, child) => Opacity(
              opacity: motion.hold < 1
                  ? 0
                  : 1 - Curves.easeOut.transform(motion.dismiss.value),
              child: child,
            ),
            child: _ReleaseHint(armed: selection != null),
          ),
        ),
      ],
    );
  }

  Widget _positionCard(BuildContext context, _CardFrame frame, Widget child) {
    final index = frame.index;
    final selected = selection == index;
    return Positioned.fromRect(
      key: ValueKey(layout.items[index].topicId),
      rect: frame.rect.shift(-layout.button.topLeft),
      child: Transform.scale(
        scale: frame.scale,
        child: Opacity(
          opacity: frame.alpha,
          child: _QuickPickSurface(
            topicId: layout.items[index].topicId,
            shape: layout.cardShape(context, motion),
            selected: selected,
            subdued: selection != null && !selected,
            upward: layout.upward,
            child: Stack(
              children: [
                Positioned(
                  top: frame.inset,
                  height: frame.visible,
                  left: 0,
                  right: 0,
                  child: ClipRect(
                    child: OverflowBox(
                      alignment: layout.upward
                          ? Alignment.topCenter
                          : Alignment.bottomCenter,
                      minHeight: layout.face.height,
                      maxHeight: layout.face.height,
                      child: Opacity(
                        opacity:
                            frame.ink *
                            (selected ? 1 : 0.72 + 0.28 * frame.focus),
                        child: child,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 选中项用卡面提亮和投影区分，标题始终使用同一排版宽度。
class _QuickPickSurface extends StatelessWidget {
  const _QuickPickSurface({
    required this.topicId,
    required this.shape,
    required this.selected,
    required this.subdued,
    required this.upward,
    required this.child,
  });

  final int topicId;
  final RoundedSuperellipseBorder shape;
  final bool selected;
  final bool subdued;
  final bool upward;
  final Widget child;

  static const _duration = _QuickPickMotion.switchTime;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final surface = raisedOverlayColor(colors);
    final accent = context.emphasis.selected;
    final dark = theme.brightness == Brightness.dark;
    final reduced = isReducedMotionEnabled(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(
        end: selected
            ? 1.0
            : subdued
            ? -1.0
            : 0.0,
      ),
      duration: reduced ? Duration.zero : _duration,
      curve: Curves.easeOutCubic,
      child: child,
      builder: (context, focus, child) {
        final shade = (-focus).clamp(0.0, 1.0);
        final lift = focus.clamp(0.0, 1.0);
        final strength = selected ? 0.55 + 0.45 * lift : 0.25 * lift;
        final base = Color.alphaBlend(
          colors.scrim.withValues(alpha: shade * (dark ? 0.16 : 0.06)),
          surface,
        );
        final rim = Color.lerp(
          colors.outlineVariant.withValues(alpha: 0.55),
          accent,
          strength * 0.65,
        )!;
        return FluxSurface(
          key: ValueKey('read-later-quick-$topicId'),
          animationDuration: Duration.zero,
          elevation: context.themeStyle.shadows ? 5 + 6 * lift - 3 * shade : 0,
          shadowColor: Color.lerp(colors.shadow, accent, lift * 0.35),
          color: base,
          shape: shape.copyWith(side: BorderSide(color: rim)),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (strength > 0)
                DecoratedBox(
                  decoration: ShapeDecoration(
                    shape: shape,
                    gradient: LinearGradient(
                      begin: upward
                          ? Alignment.topRight
                          : Alignment.bottomRight,
                      end: upward ? Alignment.bottomLeft : Alignment.topLeft,
                      colors: [
                        accent.withValues(
                          alpha: strength * (dark ? 0.27 : 0.21),
                        ),
                        accent.withValues(alpha: strength * 0.05),
                      ],
                    ),
                  ),
                ),
              child!,
            ],
          ),
        );
      },
    );
  }
}

/// 动作和图标同步切换，避免两种相反的提示在过渡时同时出现。
class _ReleaseHint extends StatelessWidget {
  const _ReleaseHint({required this.armed});

  final bool armed;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final foreground = armed
        ? colors.onPrimaryContainer
        : colors.onInverseSurface;
    final l10n = context.l10n;
    return Center(
      child: FluxSurface(
        animationDuration: Duration.zero,
        color: armed ? colors.primaryContainer : colors.inverseSurface,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(20),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(
                  armed ? AppIcons.checkCircle : AppIcons.close,
                  color: foreground,
                  size: 20,
                ),
                const SizedBox(width: 6),
                Text(
                  armed
                      ? l10n.readLater_releaseToOpen
                      : l10n.readLater_releaseToCancel,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: foreground,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  armed
                      ? l10n.readLater_slideOffCard
                      : l10n.readLater_slideOntoCard,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: foreground.withValues(alpha: 0.82),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 每张卡片独立绘制。背后的卡片露出标题，切到前景时再读到摘要和进度。
class _QuickPickCard extends StatelessWidget {
  const _QuickPickCard({
    required this.item,
    required this.index,
    required this.count,
    required this.upward,
    required this.motion,
    required this.extraHeight,
  });

  final ReadLaterItem item;
  final int index;
  final int count;
  final bool upward;
  final _QuickPickMotion motion;
  final double extraHeight;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final accent = context.emphasis.accent;
    final number = item.scrollToPostNumber;
    final excerpt = item.excerpt?.trim();
    final title = EmojiText(
      item.title.trim().isEmpty
          ? context.l10n.userProfile_topicHash('${item.topicId}')
          : item.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.titleMedium?.copyWith(
        height: 1.3,
        fontWeight: FontWeight.w600,
      ),
    );
    final meta = Row(
      children: [
        AppIcon(AppIcons.readLater, size: 17, color: accent),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            number == null
                ? context.l10n.readLater_addedTime(
                    TimeUtils.formatRelativeTime(item.addedAt),
                  )
                : context.l10n.readLater_readAt(number),
            style: theme.textTheme.labelLarge?.copyWith(color: accent),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (count > 1)
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 80),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                '${index + 1} / $count',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          ),
      ],
    );
    final scaler = MediaQuery.textScalerOf(context);
    final titleHeight = scaler.scale(16) * 2.6;
    final metaHeight = math.max(17.0, scaler.scale(14) * 1.6);
    const padding = 12.0;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: padding),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxHeight < titleHeight + metaHeight ||
              constraints.maxWidth < 110) {
            return Center(child: title);
          }
          final heading = SizedBox(
            height: titleHeight,
            child: Align(alignment: Alignment.centerLeft, child: title),
          );
          final details = Expanded(
            child: AnimatedBuilder(
              animation: motion.shift,
              builder: (_, child) {
                final focus =
                    motion.boundaryProgress(index - 1) -
                    motion.boundaryProgress(index);
                // 摘要和进度分别在有完整行高后淡入，收起时先隐去靠边的楼层。
                final hidden = extraHeight * (1 - focus);
                final progress = Opacity(
                  opacity: (1 - hidden / padding).clamp(0.0, 1.0) * focus,
                  child: meta,
                );
                final body = Expanded(
                  child: Opacity(
                    opacity:
                        ((padding + metaHeight - hidden) / metaHeight).clamp(
                          0.0,
                          1.0,
                        ) *
                        focus,
                    child: child,
                  ),
                );
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: upward ? [body, progress] : [progress, body],
                );
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: excerpt == null || excerpt.isEmpty
                    ? const SizedBox.shrink()
                    : EmojiText(
                        excerpt,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontSize: 13,
                          height: 1.4,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
              ),
            ),
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: upward ? [heading, details] : [details, heading],
          );
        },
      ),
    );
  }
}
