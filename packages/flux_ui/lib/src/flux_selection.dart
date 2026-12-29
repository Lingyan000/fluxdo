part of 'flux_text_field.dart';

/// 宿主可让输入框、可选标题和虚拟化正文共用一套选区控件。
/// 选区状态与操作回调仍由各自的文本引擎维护。
class FluxSelectionTheme extends InheritedTheme {
  const FluxSelectionTheme({
    super.key,
    required this.handlesFor,
    required this.magnifierConfiguration,
    required this.touchToolbarBuilder,
    this.viewportInsets,
    required super.child,
  });

  final TextSelectionControls Function(TargetPlatform platform) handlesFor;
  final TextMagnifierConfiguration magnifierConfiguration;

  /// 从文本所在位置读取悬浮底栏等遮挡。只在弹出菜单时查询。
  final EdgeInsets Function(BuildContext context)? viewportInsets;

  /// 在已扣除系统边距与键盘的 Stack 内定位。选区相对该区域左上角。
  final Widget Function(
    BuildContext context,
    Rect selection,
    Size viewport,
    List<ContextMenuButtonItem> items,
  )
  touchToolbarBuilder;

  static FluxSelectionTheme? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FluxSelectionTheme>();

  @override
  bool updateShouldNotify(FluxSelectionTheme oldWidget) =>
      handlesFor != oldWidget.handlesFor ||
      magnifierConfiguration != oldWidget.magnifierConfiguration ||
      touchToolbarBuilder != oldWidget.touchToolbarBuilder ||
      viewportInsets != oldWidget.viewportInsets;

  @override
  Widget wrap(BuildContext context, Widget child) => FluxSelectionTheme(
    handlesFor: handlesFor,
    magnifierConfiguration: magnifierConfiguration,
    touchToolbarBuilder: touchToolbarBuilder,
    viewportInsets: viewportInsets,
    child: child,
  );
}

/// 选区拖柄随文本行高定位。触摸命中范围由框架的选区浮层扩展。
class FluxSelectionHandles extends TextSelectionControls
    with TextSelectionHandleControls {
  static final instance = FluxSelectionHandles();
  @override
  Size getHandleSize(double textLineHeight) => const Size.square(18);

  @override
  Offset getHandleAnchor(TextSelectionHandleType type, double textLineHeight) =>
      switch (type) {
        TextSelectionHandleType.left => const Offset(18, 0),
        TextSelectionHandleType.right => Offset.zero,
        TextSelectionHandleType.collapsed => const Offset(
          9,
          -9 * (math.sqrt2 - 1),
        ),
      };

  @override
  Widget buildHandle(
    BuildContext context,
    TextSelectionHandleType type,
    double textLineHeight, [
    VoidCallback? onTap,
  ]) {
    final color =
        DefaultSelectionStyle.of(context).cursorColor ??
        FluxTheme.of(context).colors.selected;
    const corner = Radius.circular(9);
    final shape = switch (type) {
      TextSelectionHandleType.left => const BoxDecoration(
        borderRadius: BorderRadius.only(
          topLeft: corner,
          bottomLeft: corner,
          bottomRight: corner,
        ),
      ),
      TextSelectionHandleType.right ||
      TextSelectionHandleType.collapsed => const BoxDecoration(
        borderRadius: BorderRadius.only(
          topRight: corner,
          bottomLeft: corner,
          bottomRight: corner,
        ),
      ),
    };
    final marker = DecoratedBox(
      decoration: shape.copyWith(color: color),
      child: SizedBox.fromSize(size: getHandleSize(textLineHeight)),
    );
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: type == TextSelectionHandleType.collapsed
          ? Transform.rotate(angle: math.pi / 4, child: marker)
          : marker,
    );
  }
}

/// 桌面右键菜单靠近指针，触摸选区使用横向工具条。系统可用时保留原生编辑服务。
class FluxSelectionToolbar extends StatelessWidget {
  const FluxSelectionToolbar.buttonItems({
    super.key,
    required this.anchors,
    required this.buttonItems,
  }) : _selection = null,
       _occlusion = EdgeInsets.zero;

  FluxSelectionToolbar._range({
    super.key,
    required Rect selection,
    required EdgeInsets occlusion,
    required this.buttonItems,
  }) : _selection = selection,
       _occlusion = occlusion,
       anchors = TextSelectionToolbarAnchors(
         primaryAnchor: selection.topCenter,
         secondaryAnchor: selection.bottomCenter,
       );

  /// 右键沿用指针锚点。触摸保留完整的选区矩形，让展开列表能判断
  /// 是否会覆盖选中文字。编辑器只需替换粘贴等操作，不必重新猜测位置。
  factory FluxSelectionToolbar.editableText({
    Key? key,
    required EditableTextState state,
    List<ContextMenuButtonItem>? buttonItems,
  }) {
    final items = buttonItems ?? state.contextMenuButtonItems;
    final render = state.renderEditable;
    // RenderEditable 保留上次右键坐标，而手柄的可见性要到下一帧才更新。
    // 打开菜单时直接取框架本次手势的输入方式，不缓存另一份指针状态。
    final gestures = state.context
        .findAncestorStateOfType<_FieldState>()
        ?._gestures;
    final touch =
        gestures?.shouldShowSelectionHandles ??
        state.widget.showSelectionHandles;
    if (!touch) {
      return FluxSelectionToolbar.buttonItems(
        key: key,
        anchors: state.contextMenuAnchors,
        buttonItems: items,
      );
    }
    final heights = state.getGlyphHeights();
    final box = TextSelectionToolbarAnchors.getSelectionRect(
      render,
      heights.startGlyphHeight,
      heights.endGlyphHeight,
      render.getEndpointsForSelection(state.textEditingValue.selection),
    );
    final top = render.localToGlobal(Offset.zero).dy;
    final bottom = render.localToGlobal(render.size.bottomLeft(Offset.zero)).dy;
    final clipped = bottom >= top
        ? Rect.fromPoints(
            Offset(box.left, box.top.clamp(top, bottom).toDouble()),
            Offset(box.right, box.bottom.clamp(top, bottom).toDouble()),
          )
        : box;
    final theme = state.context
        .getInheritedWidgetOfExactType<FluxSelectionTheme>();
    return FluxSelectionToolbar._range(
      key: key,
      selection: clipped,
      occlusion: theme?.viewportInsets?.call(state.context) ?? EdgeInsets.zero,
      buttonItems: items,
    );
  }

  final Rect? _selection;
  final EdgeInsets _occlusion;
  final TextSelectionToolbarAnchors anchors;
  final List<ContextMenuButtonItem> buttonItems;

  static Widget forEditableText(BuildContext context, EditableTextState state) {
    if (SystemContextMenu.isSupportedByField(state)) {
      return SystemContextMenu.editableText(editableTextState: state);
    }
    return FluxSelectionToolbar.editableText(state: state);
  }

  bool _useDesktopMenu(BuildContext context) {
    // 实际的触控选区或右键锚点优先于窗口声明的输入能力。
    if (_selection != null) return false;
    if (anchors.secondaryAnchor == null) return true;
    final input =
        FluxAdaptiveScope.maybeOf(context)?.input ??
        FluxInput.forPlatform(FluxTheme.of(context).platform);
    return input.pointer && !input.touch && !input.stylus;
  }

  @override
  Widget build(BuildContext context) {
    if (buttonItems.isEmpty) return const SizedBox.shrink();
    final desktop = _useDesktopMenu(context);
    // 系统键盘与页面悬浮控件可能重叠，每条边只扣除较大的遮挡。
    final system =
        MediaQuery.paddingOf(context) + MediaQuery.viewInsetsOf(context);
    final insets = _occlusion == EdgeInsets.zero
        ? system
        : system
              .clamp(_occlusion, EdgeInsetsGeometry.infinity)
              .resolve(Directionality.of(context));
    final builder = FluxSelectionTheme.maybeOf(context)?.touchToolbarBuilder;
    if (!desktop && builder != null) {
      final selection =
          (_selection ??
                  Rect.fromPoints(
                    anchors.primaryAnchor,
                    anchors.secondaryAnchor ?? anchors.primaryAnchor,
                  ))
              .shift(-insets.topLeft);
      return TextFieldTapRegion(
        child: Padding(
          padding: insets,
          child: LayoutBuilder(
            builder: (context, constraints) => Stack(
              fit: StackFit.expand,
              children: [
                builder(context, selection, constraints.biggest, buttonItems),
              ],
            ),
          ),
        ),
      );
    }
    final theme = FluxTheme.of(context);
    final labels = WidgetsLocalizations.of(context);
    final extra = FluxControlLabels.maybeOf(context);
    String? labelFor(ContextMenuButtonItem item) =>
        item.label ??
        switch (item.kind) {
          ContextMenuButtonKind.copy => labels.copyButtonLabel,
          ContextMenuButtonKind.cut => labels.cutButtonLabel,
          ContextMenuButtonKind.paste => labels.pasteButtonLabel,
          ContextMenuButtonKind.selectAll => labels.selectAllButtonLabel,
          ContextMenuButtonKind.share => labels.shareButtonLabel,
          ContextMenuButtonKind.searchWeb => labels.searchWebButtonLabel,
          ContextMenuButtonKind.lookUp => labels.lookUpButtonLabel,
          ContextMenuButtonKind.delete => extra?.delete,
          _ => null,
        };
    final items = <Widget>[
      for (final item in buttonItems)
        if (labelFor(item) case final text?)
          FluxPressable(
            onTap: item.onPressed,
            borderRadius: theme.shapes.borderRadius(8),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 14,
                vertical: desktop ? 9 : 12,
              ),
              child: Text(
                text,
                style: theme.text.label.copyWith(
                  color: item.onPressed == null
                      ? theme.colors.disabled
                      : theme.colors.foreground,
                ),
              ),
            ),
          ),
    ];
    if (items.isEmpty) return const SizedBox.shrink();
    final padding = insets + const EdgeInsets.all(6);
    final inset = padding.topLeft;
    final anchor = anchors.primaryAnchor - inset;
    final bottom = (anchors.secondaryAnchor ?? anchors.primaryAnchor) - inset;
    return TextFieldTapRegion(
      child: Padding(
        padding: padding,
        child: CustomSingleChildLayout(
          delegate: desktop
              ? DesktopTextSelectionToolbarLayoutDelegate(anchor: anchor)
              : TextSelectionToolbarLayoutDelegate(
                  anchorAbove: anchor - const Offset(0, 8),
                  anchorBelow: bottom + const Offset(0, 16),
                ),
          child: FluxSurface(
            kind: FluxSurfaceKind.panel,
            color: theme.colors.panelHigh,
            shape: RoundedSuperellipseBorder(
              borderRadius: theme.shapes.borderRadius(desktop ? 12 : 18),
            ),
            elevation: theme.popupMenuTheme.panelElevation,
            shadowColor: theme.popupMenuTheme.shadowColor,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: SingleChildScrollView(
                scrollDirection: desktop ? Axis.vertical : Axis.horizontal,
                primary: false,
                child: desktop
                    ? IntrinsicWidth(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: items,
                        ),
                      )
                    : Row(mainAxisSize: MainAxisSize.min, children: items),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
