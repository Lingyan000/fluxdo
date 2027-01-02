part of 'flux_popup_menu.dart';

ShapeBorder _panelFillShape(ShapeBorder shape) =>
    shape is OutlinedBorder && shape.side != BorderSide.none
    ? shape.copyWith(side: BorderSide.none)
    : shape;

Rect _menuGlobalBounds(RenderBox box, [Offset offset = Offset.zero]) =>
    MatrixUtils.transformRect(
      box.getTransformTo(null),
      box is RenderBarMenuAnchor
          ? box.surfaceRect.shift(offset)
          : offset & box.size,
    );

/// 高亮层与菜单项共用圆角，激活和读屏仍由菜单项处理。
class _MenuRowSurface extends StatelessWidget {
  const _MenuRowSurface({
    required this.child,
    this.selected = false,
    this.highlighted = false,
  });
  final Widget child;
  final bool selected;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final shape = RoundedSuperellipseBorder(
      borderRadius: theme.shapes.borderRadius(FluxMenuStyle.rowRadius),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: FluxMenuStyle.rowInset),
      child: FluxSurface(
        kind: FluxSurfaceKind.clear,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            shape: shape,
            color: highlighted
                ? colors.onSurface.withValues(alpha: .10)
                : selected
                ? colors.secondaryContainer.withValues(alpha: .55)
                : null,
          ),
          child: child,
        ),
      ),
    );
  }
}

// 截取弹簧的有效行程，避免越过目标后再裁切产生停顿；慢收敛的尾部归一到终点。
class _MenuSpring extends Curve {
  _MenuSpring(double response, int sampleMs, {double damping = .8})
    : _curve = FluxSpring(
        dampingRatio: damping,
        stiffness: math.pow(2 * math.pi / response, 2).toDouble(),
      ).curveFor(Duration(milliseconds: sampleMs), visibilityThreshold: .0015);

  final FluxSpringCurve _curve;
  late final double _end = _curve.transformInternal(1).clamp(.001, 1.0);

  @override
  double transformInternal(double t) =>
      (_curve.transform(t) / _end).clamp(0.0, 1.0);
}

final _kMenuOpenMove = _MenuSpring(.26, 240);
final _kMenuOpenGrow = _MenuSpring(.35, 240);
final _kMenuCloseMove = FlippedCurve(_kMenuOpenGrow);
final _kMenuCloseGrow = FlippedCurve(_MenuSpring(.22, 240));
final _kSubmenuOpen = _MenuSpring(.35, 350, damping: .95);
final _kSubmenuClose = FlippedCurve(_MenuSpring(.20, 200, damping: .95));
final _kSubmenuChevronOpen = _MenuSpring(.20, 350, damping: .95);
final _kSubmenuChevronClose = FlippedCurve(_MenuSpring(.30, 200, damping: .95));

/// 位置、尺寸和图文交接共用路由进度。中途反向时沿用当前曲线，避免跳帧。
class _MenuMorphMotion {
  _MenuMorphMotion(
    Animation<double> parent, {
    required Curve moveIn,
    required Curve growIn,
    required Curve fadeIn,
    required Curve moveOut,
    required Curve growOut,
    required Curve fadeOut,
    this.actions,
    this.confirmation = false,
  }) : move = CurvedAnimation(
         parent: parent,
         curve: moveIn,
         reverseCurve: moveOut,
       ),
       grow = CurvedAnimation(
         parent: parent,
         curve: growIn,
         reverseCurve: growOut,
       ),
       opacity = CurvedAnimation(
         parent: parent,
         curve: fadeIn,
         reverseCurve: fadeOut,
       );

  _MenuMorphMotion.menu(Animation<double> parent)
    : this(
        parent,
        moveIn: _kMenuOpenMove,
        growIn: _kMenuOpenGrow,
        fadeIn: _kMenuFadeIn,
        moveOut: _kMenuCloseMove,
        growOut: _kMenuCloseGrow,
        fadeOut: _kMenuFadeOut,
      );

  // 按钮与菜单共用同一轮廓，先淡出入口内容，再显示菜单，收起时逆向交接。
  static const confirmationOpen = Duration(milliseconds: 320);
  static const confirmationClose = Duration(milliseconds: 210);
  // 采样到第一次回稳，避免路由结束时把过冲直接截回终点。
  static final _tray = const FluxSpring(
    dampingRatio: .754,
    stiffness: 400,
  ).curveFor(const Duration(milliseconds: 410));
  static final _corners = const FluxSpring(
    dampingRatio: .75,
    stiffness: 324,
  ).curveFor(confirmationOpen);
  static final _return = FlippedCurve(_MenuSpring(.23, 210, damping: 1));

  _MenuMorphMotion.confirmation(Animation<double> parent)
    : this(
        parent,
        confirmation: true,
        moveIn: _corners,
        growIn: _tray,
        fadeIn: const Interval(.165, .60, curve: Curves.easeOutCubic),
        moveOut: _return,
        growOut: _return,
        fadeOut: const Interval(.47, 1, curve: Curves.easeIn),
        actions: CurvedAnimation(
          parent: parent,
          curve: const Interval(0, .165, curve: Curves.easeIn),
          reverseCurve: const Interval(0, .47, curve: Curves.easeIn),
        ),
      );

  // 原位选择先移向列表中心再展开，收起时先收窄再回到入口。
  static final _arcPosition = _MenuSpring(
    .22,
    FluxMenuPanel.openDuration.inMilliseconds,
  );
  static final _arcCollapse = FlippedCurve(
    _MenuSpring(.22, FluxMenuPanel.dropdownCloseDuration.inMilliseconds),
  );
  static final _arcReturn = FlippedCurve(
    _MenuSpring(.35, FluxMenuPanel.dropdownCloseDuration.inMilliseconds),
  );
  _MenuMorphMotion.dropdown(Animation<double> parent)
    : this(
        parent,
        moveIn: _arcPosition,
        growIn: _kMenuOpenGrow,
        fadeIn: Interval(0, 50 / FluxMenuPanel.openDuration.inMilliseconds),
        moveOut: _arcReturn,
        growOut: _arcCollapse,
        fadeOut: Curves.linear,
      );

  // 固定角落的菜单留在原位，缩放和纵向展开共用一次弹簧采样。
  static final _openSelection = FluxMenuPanel.revealSpring.curveFor(
    FluxMenuPanel.openDuration,
  );
  static final _closeSelection = FlippedCurve(
    FluxMenuPanel.revealSpring.curveFor(FluxMenuPanel.selectionCloseDuration),
  );
  _MenuMorphMotion.selection(Animation<double> parent)
    : this(
        parent,
        moveIn: Curves.linear,
        moveOut: Curves.linear,
        growIn: _openSelection,
        growOut: _closeSelection,
        fadeIn: Interval(
          0,
          200 / FluxMenuPanel.openDuration.inMilliseconds,
          curve: Curves.fastOutSlowIn,
        ),
        fadeOut: const FlippedCurve(Curves.fastOutSlowIn),
      );

  // 位置先到、尺寸后到，收起时互换。图标和菜单只淡化内容，外轮廓始终可见。
  _MenuMorphMotion.bar(Animation<double> parent)
    : this(
        parent,
        moveIn: _barMove,
        growIn: _barBounds,
        fadeIn: _delayed,
        moveOut: FlippedCurve(_barBounds),
        growOut: FlippedCurve(_barCollapse),
        fadeOut: FlippedCurve(_ramp(_kBarCloseDuration)),
        actions: CurvedAnimation(
          parent: parent,
          curve: _immediate,
          reverseCurve: FlippedCurve(_ramp(_kBarCloseDuration, delay: 50)),
        ),
      );

  static Interval _ramp(Duration duration, {int delay = 0}) => Interval(
    delay / duration.inMilliseconds,
    (delay + 80) / duration.inMilliseconds,
  );
  static final _immediate = _ramp(_kMenuDuration);
  static final _delayed = _ramp(_kMenuDuration, delay: 50);
  static final _barMove = _MenuSpring(.25, 320);
  static final _barBounds = _MenuSpring(.40, 320);
  static final _barCollapse = _MenuSpring(.28, 320);

  _MenuMorphMotion.submenu(Animation<double> parent)
    : this(
        parent,
        moveIn: _kSubmenuOpen,
        growIn: _kSubmenuOpen,
        fadeIn: Curves.linear,
        moveOut: _kSubmenuClose,
        growOut: _kSubmenuClose,
        fadeOut: Curves.linear,
      );

  final CurvedAnimation grow;
  final bool confirmation;
  final CurvedAnimation move, opacity;
  final CurvedAnimation? actions;

  void dispose() {
    move.dispose();
    grow.dispose();
    opacity.dispose();
    actions?.dispose();
  }
}

/// 由锚点展开的独立菜单面板。锚点使用当前导航器浮层的局部坐标。
class FluxMenuPanel extends StatefulWidget {
  const FluxMenuPanel({
    super.key,
    required this.anchor,
    required this.animation,
    this.revealDirection,
    this.overList = false,
    required this.child,
  }) : _origin = null;

  /// 已经由外层定位的菜单直接从面板的一角展开，不再换算窗口坐标。
  const FluxMenuPanel.fromCorner({
    super.key,
    required Alignment origin,
    required this.animation,
    this.overList = false,
    required this.child,
  }) : _origin = origin,
       anchor = Rect.zero,
       revealDirection = null;

  static const revealSpring = FluxSpring(dampingRatio: .82, stiffness: 362.5);
  static const openDuration = _kMenuDuration;
  static const closeDuration = _kMenuCloseDuration;
  static const selectionCloseDuration = Duration(milliseconds: 150);
  static const dropdownCloseDuration = Duration(milliseconds: 200);

  final Rect anchor;
  final Alignment? _origin;
  final Animation<double> animation;

  /// 与字段等宽时从邻近边揭开，菜单文字始终留在面板内部。
  final VerticalDirection? revealDirection;
  final bool overList;
  final Widget child;

  @override
  State<FluxMenuPanel> createState() => _FluxMenuPanelState();
}

class _FluxMenuPanelState extends State<FluxMenuPanel> {
  _MenuMorphMotion _createMotion() {
    if (widget.revealDirection != null) {
      return _MenuMorphMotion.menu(widget.animation);
    }
    if (widget._origin != null) {
      return _MenuMorphMotion.selection(widget.animation);
    }
    return _MenuMorphMotion.dropdown(widget.animation);
  }

  late _MenuMorphMotion _motion = _createMotion();

  @override
  void didUpdateWidget(FluxMenuPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animation != oldWidget.animation ||
        (widget._origin == null) != (oldWidget._origin == null) ||
        (widget.revealDirection == null) !=
            (oldWidget.revealDirection == null)) {
      _motion.dispose();
      _motion = _createMotion();
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final style = theme.popupMenuTheme;
    final color = style.panelColor(theme, overList: widget.overList);
    final shadow = style.shadowColor ?? theme.colors.shadow;
    final shape = style.panelShape(context, color);
    return _MenuMorphTransition(
      motion: _motion,
      anchor: widget.anchor,
      revealDirection: widget.revealDirection,
      revealFromValue: widget.revealDirection == null,
      localOrigin: widget._origin,
      anchorSpace: widget._origin == null
          ? Navigator.of(context).overlay!.context
          : null,
      shape: shape,
      shapes: theme.shapes,
      color: color,
      shadowColor: shadow,
      elevation: style.panelElevation,
      textDirection: Directionality.of(context),
      child: FluxSurface(
        kind: FluxSurfaceKind.panel,
        color: color,
        shape: _panelFillShape(shape),
        surfaceTintColor: style.surfaceTintColor,
        elevation: style.panelElevation,
        shadowColor: FluxSwatches.transparent,
        clipBehavior: Clip.antiAlias,
        child: widget.child,
      ),
    );
  }
}

/// 内容只布局一次。动画改变绘制轮廓与位置，不逐帧改变文字排版或行高。
///
/// [scaleContent] 为 true 时内容随轮廓宽度等比缩放(菜单从入口长出);
/// 为 false 时内容保持原尺寸,由轮廓向下揭开(子面板从入口行升起)。
class _MenuMorphTransition extends SingleChildRenderObjectWidget {
  const _MenuMorphTransition({
    super.key,
    required this.motion,
    required this.anchor,
    required this.shape,
    required this.shapes,
    required this.color,
    required this.shadowColor,
    required this.elevation,
    required this.textDirection,
    this.scaleContent = true,
    this.revealDirection,
    this.revealFromValue = false,
    this.anchorRectOf,
    this.anchorSpace,
    this.localOrigin,
    this.barOrigin,
    this.headerIcon,
    required super.child,
  });
  final _MenuMorphMotion motion;
  final Rect anchor;
  final ShapeBorder shape;
  final FluxShapes shapes;
  final Color color, shadowColor;
  final double elevation;
  final TextDirection textDirection;
  final bool scaleContent;
  final VerticalDirection? revealDirection;
  final bool revealFromValue;
  final Rect? Function()? anchorRectOf;
  final RenderBarMenuAnchor? barOrigin;
  final GlobalKey? headerIcon;
  final BuildContext? anchorSpace;
  final Alignment? localOrigin;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMenuMorph(this);

  @override
  void updateRenderObject(BuildContext context, _RenderMenuMorph renderObject) {
    renderObject.configuration = this;
  }
}

class _RenderMenuMorph extends RenderProxyBox {
  _RenderMenuMorph(this._configuration);
  _MenuMorphTransition _configuration;

  set configuration(_MenuMorphTransition value) {
    if (attached && value.motion != _configuration.motion) {
      _configuration.motion.grow.removeListener(_tick);
      value.motion.grow.addListener(_tick);
    }
    if (attached && value.barOrigin != _configuration.barOrigin) {
      _configuration.barOrigin?.release(this);
      value.barOrigin?.follow(this);
    }
    _configuration = value;
    _tick();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _configuration.barOrigin?.follow(this);
    _configuration.motion.grow.addListener(_tick);
  }

  @override
  void detach() {
    _configuration.barOrigin?.release(this);
    _configuration.motion.grow.removeListener(_tick);
    super.detach();
  }

  void _tick() {
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  @override
  bool get alwaysNeedsCompositing => true;

  double get _move => _configuration.motion.move.value.clamp(0.0, 1.0);
  double get _grow => _configuration.motion.grow.value.clamp(0.0, 1.0);
  bool get _dropdown =>
      _configuration.revealFromValue && _configuration.localOrigin == null;
  bool get _quickAction =>
      !_configuration.scaleContent && _configuration.barOrigin != null;
  double get _opacity {
    if (_dropdown) {
      // 入口尚未展开时平滑让位，中途返回也沿当前可见程度收起。
      return _configuration.motion.opacity.value *
          const Interval(0, .1, curve: Curves.easeIn).transform(_grow);
    }
    if (_quickAction) return const Interval(.16, .6).transform(_grow);
    return _configuration.scaleContent
        ? _configuration.motion.opacity.value.clamp(0.0, 1.0)
        : 1.0;
  }

  double get _actionsOpacity => _quickAction
      ? 1 - _opacity
      : 1 - (_configuration.motion.actions?.value ?? 1);
  bool get _confirmation => _configuration.motion.confirmation;
  bool get _settled => _confirmation
      ? _configuration.motion.grow.isCompleted
      : _move >= 1 &&
            _grow >= 1 &&
            (_configuration.barOrigin == null || _opacity >= 1);

  Rect get _source {
    if (_configuration.localOrigin case final origin?) {
      return origin.alongSize(size) & Size.zero;
    }
    final anchor = _configuration.anchorRectOf?.call() ?? _configuration.anchor;
    // 二级入口在整组变换内部，避免窗口坐标抵消整组退场。
    final space = _configuration.anchorSpace?.findRenderObject();
    return Rect.fromPoints(
      globalToLocal(anchor.topLeft, ancestor: space),
      globalToLocal(anchor.bottomRight, ancestor: space),
    );
  }

  /// 起点轮廓:入口比菜单还宽或还高时,以入口中心收到不超过菜单的尺寸,
  /// 否则轮廓会比铺满它的内容更大,多出的一条成为第二道边框。
  Rect get _start {
    if (_configuration.revealDirection case final direction?) {
      return Rect.fromLTWH(
        0,
        direction == VerticalDirection.up ? size.height : 0,
        size.width,
        0,
      );
    }
    final source = _source;
    if (_confirmation) return source;
    if (_dropdown) {
      // 初始胶囊贴近当前值一侧，靠近屏幕边缘时仍留在面板可用范围内。
      final width = size.width * .69;
      final height = math.min(size.height, width * .2);
      final left = source.center.dx <= size.width / 2
          ? 0.0
          : size.width - width;
      final top = (source.center.dy - height / 2).clamp(
        0.0,
        size.height - height,
      );
      return Rect.fromLTWH(left, top, width, height);
    }
    if (_configuration.revealFromValue) {
      // 锚点落在面板内时从当前项展开，受安全区挤压时沿实际相邻边开合。
      final x = source.left > 0 && source.right < size.width
          ? source.center.dx
          : source.left.abs() <= (size.width - source.right).abs()
          ? 0.0
          : size.width;
      final y = source.center.dy.clamp(0.0, size.height);
      return Rect.fromLTWH(x, y, 0, 0);
    }
    if (!_configuration.scaleContent || _configuration.barOrigin != null) {
      return source;
    }
    return Rect.fromCenter(
      center: source.center,
      width: math.min(source.width, size.width),
      height: math.min(source.height, size.height),
    );
  }

  Rect get _frame => _frameFor(_start);

  double get _selectionScale => .15 + .85 * _grow;

  Rect _frameFor(Rect source) {
    final target = Offset.zero & size;
    if (_confirmation) {
      return Rect.lerp(source, target, _configuration.motion.grow.value)!;
    }
    final progress = _grow;
    if (_dropdown && !size.isEmpty) {
      final width = source.width + (size.width - source.width) * progress;
      final ratio = source.height / source.width;
      return Rect.fromCenter(
        center: Offset.lerp(source.center, target.center, _move)!,
        width: width,
        height: width * (ratio + (size.height / size.width - ratio) * progress),
      );
    }
    if (_configuration.revealFromValue) {
      // 内容按原比例缩放。仅外轮廓的可见高度随展开进度变化。
      final scale = _selectionScale;
      final heightFactor = scale * progress;
      return Rect.fromLTWH(
        source.left * (1 - scale),
        source.top * (1 - heightFactor),
        size.width * scale,
        size.height * heightFactor,
      );
    }
    final frame = Rect.lerp(source, target, progress)!;
    if (_configuration.revealDirection != null) return frame;
    final drift = (target.center - source.center) * (_move - progress);
    if (!_configuration.scaleContent) return frame;
    if (_configuration.barOrigin == null) return frame.shift(drift);
    // 长菜单的中心比宽高先到，直接平移会让整个轮廓跳离入口。
    // 近端保留弹性，位移差平滑限制在原胶囊的半径内。
    final radius = source.shortestSide / 2;
    return radius == 0
        ? frame
        : frame.shift(drift * (radius / (radius + drift.distance)));
  }

  ShapeBorder _frameShapeFor(Rect source) {
    if (_confirmation) {
      final face = _configuration.barOrigin?.surface;
      return ShapeBorder.lerp(
        face?.shape is StadiumBorder || face == null
            ? RoundedSuperellipseBorder(
                borderRadius: _configuration.shapes.borderRadius(source.shortestSide / 2),
              )
            : face.shape,
        _configuration.shape,
        _move,
      )!;
    }
    if (_configuration.revealFromValue && !_dropdown) {
      return _configuration.shape.scale(_selectionScale);
    }
    if (_configuration.revealDirection != null ||
        (!_configuration.scaleContent && !_quickAction)) {
      return _configuration.shape;
    }
    final origin = _configuration.barOrigin?.surface.shape;
    final radius = _configuration.barOrigin == null
        ? _configuration.shapes.borderRadius(source.shortestSide / 2)
        : BorderRadius.circular(source.shortestSide / 2);
    final destination = _configuration.shape;
    if (origin is FluxEdgeBorder && destination is RoundedSuperellipseBorder) {
      return origin
          .copyWith(borderRadius: radius)
          .lerpFrom(destination, 1 - _grow)!;
    }
    return ShapeBorder.lerp(
      RoundedSuperellipseBorder(
        borderRadius: radius,
        side: origin is OutlinedBorder ? origin.side : BorderSide.none,
      ),
      destination,
      _grow,
    )!;
  }

  /// 菜单上离入口最远的角;入口与菜单在某个方向上居中对齐时该方向取中。
  Alignment get _farCorner {
    final offset = _source.center - size.center(Offset.zero);
    double away(double delta) => delta.abs() < 1 ? 0 : -delta.sign;
    return Alignment(away(offset.dx), away(offset.dy));
  }

  Matrix4 get contentTransform => _settled || !attached || !hasSize
      ? Matrix4.identity()
      : _contentTransform(_frame);

  // 快捷入口先移到标题图标的实际位置。两份前景交接时同心，避免中间闪空。
  Rect _actionFrame(Rect source, Matrix4 transform) {
    final icon = _configuration.headerIcon?.currentContext?.findRenderObject();
    if (icon is! RenderBox || !icon.attached || !icon.hasSize) return source;
    final center = icon.localToGlobal(
      icon.size.center(Offset.zero),
      ancestor: child,
    );
    if (!(Offset.zero & size).contains(center)) return source;
    final end = MatrixUtils.transformPoint(transform, center);
    final t = const Interval(0, .16).transform(_grow);
    return source.shift((end - source.center) * t);
  }

  Matrix4 _contentTransform(Rect frame, [Rect? source]) {
    if (_confirmation) {
      final scale = math.min(frame.width / size.width, frame.height / size.height);
      return Matrix4.translationValues(
        frame.center.dx - size.width * scale / 2,
        frame.center.dy - size.height * scale / 2,
        0,
      )..scaleByDouble(scale, scale, 1, 1);
    }
    if (_dropdown && !size.isEmpty) {
      // 列表按宽度等比缩放。将揭开的区域对准当前项，长列表不从第一行扫过。
      final scale = frame.width / size.width;
      final pivot = (source ?? _start).center.dy / size.height;
      final top = frame.top + (frame.height - size.height * scale) * pivot;
      return Matrix4.translationValues(frame.left, top, 0)
        ..scaleByDouble(scale, scale, 1, 1);
    }
    if (_configuration.revealFromValue) {
      final scale = _selectionScale;
      final top = (source ?? _start).top * (1 - scale);
      return Matrix4.translationValues(frame.left, top, 0)
        ..scaleByDouble(scale, scale, 1, 1);
    }
    // 选项在最终位置揭开和收拢，末项不会随退场穿过当前值。
    if (_configuration.revealDirection != null) return Matrix4.identity();
    if (!_configuration.scaleContent) {
      // 面板被屏幕边缘挤开时,头部从入口行的位置滑到最终位置,不与入口错位重影。
      return Matrix4.translationValues(
        _configuration.textDirection == TextDirection.rtl
            ? frame.right - size.width
            : frame.left,
        frame.top,
        0,
      );
    }
    // 内容等比缩放到铺满轮廓(两个方向都不露出空框),贴住远离入口的那一角:
    // 靠近入口的边先冲出再回收,远端的边单调到位,内容跟着它走才不会来回摆;
    // 多出轮廓的部分由轮廓裁掉。
    final toolbar = _configuration.barOrigin != null;
    final scale = toolbar
        ? frame.width / size.width
        : math.min(
            1.0,
            math.max(frame.width / size.width, frame.height / size.height),
          );
    // 工具栏的快捷操作贴住面板上沿，长菜单从下方揭开，首行始终完整。
    final pin = toolbar ? Alignment.topCenter : _farCorner;
    final content = size * scale;
    return Matrix4.identity()
      ..translateByDouble(
        frame.center.dx +
            pin.x * (frame.width - content.width) / 2 -
            content.width / 2,
        frame.center.dy +
            pin.y * (frame.height - content.height) / 2 -
            content.height / 2,
        0,
        1,
      )
      ..scaleByDouble(scale, scale, 1, 1);
  }

  @override
  Rect get paintBounds {
    if (!hasSize || !attached) return super.paintBounds;
    var bounds = Offset.zero & size;
    if (!_settled) {
      bounds = bounds.expandToInclude(_source).expandToInclude(_frame);
    }
    return bounds.inflate(32);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || size.isEmpty) return;
    // 背板先遮住原值，选项文字随后跟进。收起时沿相反顺序交接。
    final opacity = _configuration.revealFromValue && !_dropdown
        ? const Interval(0, .18, curve: Curves.easeOut).transform(_opacity)
        : _configuration.barOrigin == null
        ? _opacity
        : 1.0;
    if (opacity <= 0) return;
    if (opacity >= 1) {
      _paintFrame(context, offset);
      return;
    }
    // 外形、边框、阴影与内容一起淡入淡出，末帧不留下轮廓或切换到旧按钮截图。
    context.pushOpacity(offset, (255 * opacity).round(), _paintFadingFrame);
  }

  void _paintFadingFrame(PaintingContext context, Offset offset) {
    // 只虚化离场中的菜单自身，避免采样底下的列表和正在恢复的原值。
    if (_dropdown &&
        _configuration.motion.grow.status == AnimationStatus.reverse) {
      final sigma = 16 * (1 - _opacity);
      if (sigma > .5) {
        final blur = ImageFilterLayer()
          ..imageFilter = ui.ImageFilter.blur(
            sigmaX: sigma,
            sigmaY: sigma,
            tileMode: ui.TileMode.decal,
          );
        context.pushLayer(blur, _paintFrame, offset);
        return;
      }
    }
    _paintFrame(context, offset);
  }

  void _paintFrame(PaintingContext context, Offset offset) {
    final settled = _settled;
    final source = settled ? Offset.zero & size : _start;
    final frame = settled ? source : _frameFor(source);
    final shape = settled ? _configuration.shape : _frameShapeFor(source);
    final canvas = context.canvas;
    FluxShadow.forElevation(_configuration.elevation).paint(
      canvas,
      frame.shift(offset),
      shape: shape,
      direction: _configuration.textDirection,
      color: _configuration.shadowColor,
      opacity:
          (_configuration.elevation / FluxShadow.panelElevation).clamp(
            0.0,
            1.0,
          ) *
          _grow,
    );
    if (settled) {
      super.paint(context, offset);
      if (shape is OutlinedBorder && shape.side.style != BorderStyle.none) {
        shape.paint(
          context.canvas,
          frame.shift(offset),
          textDirection: _configuration.textDirection,
        );
      }
      return;
    }
    final outline = shape.getOuterPath(
      frame,
      textDirection: _configuration.textDirection,
    );
    final paintedPath = outline.shift(offset);
    final bar = _configuration.barOrigin;
    final fillProgress = _confirmation
        ? const Interval(0, .52, curve: Curves.easeOut).transform(_grow)
        : _grow;
    final fill = bar == null
        ? _configuration.color
        : Color.lerp(bar.surface.color, _configuration.color, fillProgress)!;
    canvas.drawPath(paintedPath, Paint()..color = fill);
    final actions = _actionsOpacity;
    if (_opacity > 0 || actions > 0) {
      _paintContent(context, offset, frame, source, outline, actions);
    }
    // 内容可能使用独立合成层，在当前画布最上方只画一次最终可见的边缘。
    shape.paint(
      context.canvas,
      frame.shift(offset),
      textDirection: _configuration.textDirection,
    );
  }

  void _paintContent(
    PaintingContext context,
    Offset offset,
    Rect frame,
    Rect source,
    Path outline,
    double actions,
  ) {
    final bar = _configuration.barOrigin;
    final transform = _contentTransform(frame, source);
    context.pushClipPath(needsCompositing, offset, frame, outline, (
      context,
      offset,
    ) {
      if (bar != null && actions > 0) {
        final origin = _confirmation
            ? source.shift(frame.center - source.center)
            : _quickAction
            ? _actionFrame(source, transform)
            : frame;
        bar.paintActions(this, context, offset, origin, actions);
      }
      if (_opacity <= 0) return;
      context.pushTransform(needsCompositing, offset, transform, (
        context,
        offset,
      ) {
        if ((bar != null || (_configuration.revealFromValue && !_dropdown)) &&
            _opacity < 1) {
          context.pushOpacity(offset, (255 * _opacity).round(), super.paint);
        } else {
          super.paint(context, offset);
        }
      });
    }, clipBehavior: Clip.antiAlias);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!hasSize || (_configuration.barOrigin == null && _opacity <= 0)) {
      return false;
    }
    if (_settled) return super.hitTest(result, position: position);
    final source = _start;
    final frame = _frameFor(source);
    final outline = _frameShapeFor(
      source,
    ).getOuterPath(frame, textDirection: _configuration.textDirection);
    if (!outline.contains(position)) return false;
    if (_opacity > .5) {
      result.addWithPaintTransform(
        transform: _contentTransform(frame, source),
        position: position,
        hitTest: (result, position) =>
            super.hitTestChildren(result, position: position),
      );
    }
    // 变形面板本身接收命中，防止开合中点击面板穿透到遮罩。
    result.add(BoxHitTestEntry(this, position));
    return true;
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (!_settled) transform.multiply(_contentTransform(_frame));
  }

  @override
  Rect? describeApproximatePaintClip(RenderObject child) =>
      _settled ? null : _frame;
}

/// 轮廓可以完整回到入口，入口本身保持实时绘制；在入口边缘渐隐避让图文，
/// 不截取旧画面、不隐藏按钮，也不增加手势识别器。
class _MenuAnchorGuard extends SingleChildRenderObjectWidget {
  const _MenuAnchorGuard({
    this.anchorRectOf,
    required this.animation,
    required super.child,
  });
  final Rect? Function()? anchorRectOf;
  final Animation<double> animation;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMenuAnchorGuard(anchorRectOf, animation);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMenuAnchorGuard renderObject,
  ) {
    renderObject.anchorRectOf = anchorRectOf;
    renderObject.animation = animation;
  }
}

class _RenderMenuAnchorGuard extends RenderProxyBox {
  _RenderMenuAnchorGuard(this._anchorRectOf, this._animation);
  Rect? Function()? _anchorRectOf;
  Animation<double> _animation;

  set animation(Animation<double> value) {
    if (_animation == value) return;
    if (attached) {
      _animation.removeListener(markNeedsPaint);
      value.addListener(markNeedsPaint);
    }
    _animation = value;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _animation.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _animation.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  ShaderMaskLayer? get layer => super.layer as ShaderMaskLayer?;

  set anchorRectOf(Rect? Function()? value) {
    if (_anchorRectOf == value) return;
    _anchorRectOf = value;
    markNeedsPaint();
  }

  Rect? get _anchor {
    final rect = _anchorRectOf?.call();
    return rect == null
        ? null
        : Rect.fromPoints(
            globalToLocal(rect.topLeft),
            globalToLocal(rect.bottomRight),
          );
  }

  @override
  Rect get paintBounds {
    if (!hasSize || !attached) return super.paintBounds;
    final bounds = child?.paintBounds ?? (Offset.zero & size);
    final anchor = _anchor;
    return (anchor == null ? bounds : bounds.expandToInclude(anchor)).inflate(
      32,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final anchor = _anchor;
    // 菜单原本覆盖入口时保持正常覆盖，只保护菜单外的独立触发按钮。
    if (_animation.value >= 1 ||
        anchor == null ||
        anchor.isEmpty ||
        (Offset.zero & size).contains(anchor.center)) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    // 透明带覆盖入口，沿菜单方向在短距离内恢复不透明；避免硬裁剪留下凹口。
    final inset = math.min(12.0, anchor.shortestSide * .3);
    final feather = math.min(8.0, anchor.shortestSide * .2);
    late Rect band;
    late Alignment begin, end;
    if (anchor.center.dy < 0) {
      band = Rect.fromLTWH(0, anchor.bottom - inset, 1, feather);
      begin = Alignment.topCenter;
      end = Alignment.bottomCenter;
    } else if (anchor.center.dy > size.height) {
      band = Rect.fromLTWH(0, anchor.top + inset - feather, 1, feather);
      begin = Alignment.bottomCenter;
      end = Alignment.topCenter;
    } else if (anchor.center.dx < 0) {
      band = Rect.fromLTWH(anchor.right - inset, 0, feather, 1);
      begin = Alignment.centerLeft;
      end = Alignment.centerRight;
    } else {
      band = Rect.fromLTWH(anchor.left + inset - feather, 0, feather, 1);
      begin = Alignment.centerRight;
      end = Alignment.centerLeft;
    }
    final bounds = paintBounds;
    layer ??= ShaderMaskLayer();
    layer!
      ..shader = LinearGradient(
        begin: begin,
        end: end,
        colors: [
          FluxSwatches.white.withValues(
            alpha: ((_animation.value - .85) / .15).clamp(0.0, 1.0),
          ),
          FluxSwatches.white,
        ],
      ).createShader(band.shift(-bounds.topLeft))
      ..maskRect = bounds.shift(offset)
      ..blendMode = BlendMode.dstIn;
    context.pushLayer(layer!, super.paint, offset);
  }
}
