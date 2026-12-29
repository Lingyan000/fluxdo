part of 'gallery.dart';

const _platformLabels = {
  TargetPlatform.android: 'Android',
  TargetPlatform.iOS: 'iOS',
  TargetPlatform.windows: 'Windows',
  TargetPlatform.macOS: 'macOS',
  TargetPlatform.linux: 'Linux',
};

Map<FluxInput, String> _inputLabels(Translations l) => {
  FluxInput.touchOnly: l.gallery_touchOnly,
  FluxInput.desktop: l.gallery_mouseKeys,
  FluxInput.mixed: l.gallery_mixed,
  const FluxInput(touch: true, keyboard: true): l.gallery_touchKeys,
  const FluxInput(touch: true, stylus: true): l.gallery_stylus,
};

/// 选择「自动」后继续跟随设备预设，显式选择则跨预设保留。
class _OverrideMenu<T extends Object> extends StatelessWidget {
  const _OverrideMenu({
    required this.tooltip,
    required this.value,
    required this.effective,
    required this.options,
    required this.onChanged,
  });

  final String tooltip;
  final T? value;
  final T effective;
  final Map<T, String> options;
  final ValueChanged<T?> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = Translations.of(context);
    final theme = FluxTheme.of(context);
    FluxMenuItem<T> option(T? key, String label) => FluxMenuItem<T>(
      onTap: () => onChanged(key),
      child: Row(
        children: [
          if (key == value)
            AppIcon(AppIcons.check, size: 18, color: theme.colors.accent)
          else
            const SizedBox.square(dimension: 18),
          const SizedBox(width: 8),
          Flexible(child: Text(label)),
        ],
      ),
    );
    return FluxMenuButton<T>(
      tooltip: tooltip,
      itemBuilder: (_) => [
        option(null, l.gallery_auto),
        for (final entry in options.entries) option(entry.key, entry.value),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                options[effective] ?? l.gallery_system,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.text.label.copyWith(
                  color: value == null
                      ? theme.colors.secondary
                      : theme.colors.accent,
                ),
              ),
            ),
            const SizedBox(width: 4),
            AppIcon(AppIcons.chevronDown, size: 16),
          ],
        ),
      ),
    );
  }
}

/// 让同一份示例状态在底栏、侧栏和收起的菜单之间切换。
class _AdaptiveLayout extends StatefulWidget {
  const _AdaptiveLayout({required this.mode, required this.values});
  final _Mode mode;
  final _SampleValues values;

  @override
  State<_AdaptiveLayout> createState() => _AdaptiveLayoutState();
}

class _AdaptiveLayoutState extends State<_AdaptiveLayout> {
  static final _items = _Sample.values
      .where((item) => item.navigationItem)
      .toList();

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final env = FluxAdaptive.of(context);
    final l = Translations.of(context);
    final current = widget.values.destination;
    final rail = env.navigation == FluxNavigation.rail;
    final collapsed = env.navigation == FluxNavigation.menu;
    void select(_Sample item) =>
        setState(() => widget.values.destination = item);
    Widget demo(_Sample item) => _Demo(
      key: ValueKey(item),
      sample: item,
      values: widget.values,
      mode: widget.mode,
      expand: null,
    );
    final navigation = FluxSurface(
      color: theme.colors.surface,
      child: Flex(
        direction: rail ? Axis.vertical : Axis.horizontal,
        mainAxisAlignment: rail
            ? MainAxisAlignment.start
            : MainAxisAlignment.spaceEvenly,
        children: [
          for (final item in _items)
            Padding(
              padding: const EdgeInsets.all(6),
              child: Semantics(
                selected: item == current,
                child: FluxIconButton(
                  label: item.label(l),
                  style: FluxButtonStyle.fixed(
                    minimumSize: Size.square(env.density.minTarget),
                    backgroundColor: item == current
                        ? theme.colors.tonal
                        : theme.colors.surface,
                  ),
                  onPressed: () => select(item),
                  icon: AppIcon(
                    item.icon,
                    size: 21,
                    fill: item == current ? 1 : 0,
                    color: item == current
                        ? theme.colors.onTonal
                        : theme.colors.secondary,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    final body = ListView(
      primary: false,
      padding: const EdgeInsets.all(12),
      children: [
        demo(_Sample.adaptive),
        const SizedBox(height: 12),
        if (collapsed)
          FluxMenuButton<_Sample>(
            itemBuilder: (_) => [
              for (final item in _items)
                FluxMenuItem(value: item, child: Text(item.label(l))),
            ],
            onSelected: select,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AppIcon(AppIcons.menu, size: 18),
                  const SizedBox(width: 8),
                  Flexible(child: Text(current.label(l))),
                ],
              ),
            ),
          ),
        demo(current),
      ],
    );
    return ColoredBox(
      color: theme.colors.page,
      child: Flex(
        direction: rail ? Axis.horizontal : Axis.vertical,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (rail) navigation,
          Expanded(key: const ValueKey('body'), child: body),
          if (env.navigation == FluxNavigation.bottom) navigation,
        ],
      ),
    );
  }
}

/// 选项层留在预览自己的浮层中，使用当前区域的输入与空间策略。
class _AdaptiveExample extends StatefulWidget {
  const _AdaptiveExample({required this.enabled, required this.detail});
  final bool enabled;
  final bool detail;

  @override
  State<_AdaptiveExample> createState() => _AdaptiveExampleState();
}

class _AdaptiveExampleState extends State<_AdaptiveExample> {
  final _portal = OverlayPortalController();
  final _trigger = FocusNode();
  final _dismiss = FocusNode();

  @override
  void dispose() {
    _trigger.dispose();
    _dismiss.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_AdaptiveExample oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && _portal.isShowing) _portal.hide();
  }

  void _close() {
    _portal.hide();
    _trigger.requestFocus();
  }

  void _open() {
    _portal.show();
    // 浮层在布局阶段挂载。把焦点从工具栏或触发按钮转交给层内的退出操作。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _portal.isShowing) _dismiss.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = Translations.of(context);
    final theme = FluxTheme.of(context);
    final adaptive = FluxAdaptive.of(context);
    final policy = adaptive.presentation;
    final anchored = policy.useAnchoredPanel;
    final type = anchored
        ? l.gallery_anchor
        : policy.useDialog
        ? l.gallery_dialog
        : l.gallery_sheet;
    final navigation = switch (adaptive.navigation) {
      FluxNavigation.bottom => l.gallery_navBottom,
      FluxNavigation.rail => l.gallery_navRail,
      FluxNavigation.menu => l.gallery_navMenu,
    };
    final target = '${adaptive.density.minTarget.round()} dp';
    final shortcut = adaptive.usesMetaKey ? '⌘ K' : 'Ctrl + K';
    final bindKey = adaptive.input.keyboard && widget.enabled && widget.detail;
    return CallbackShortcuts(
      bindings: {
        if (bindKey)
          SingleActivator(
            LogicalKeyboardKey.keyK,
            meta: adaptive.usesMetaKey,
            control: !adaptive.usesMetaKey,
          ): _open,
      },
      child: Focus(
        autofocus: widget.detail,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            Text(
              '$navigation · ${l.gallery_targetSize} $target',
              textAlign: TextAlign.center,
              style: theme.text.body,
            ),
            OverlayPortal.overlayChildLayoutBuilder(
              controller: _portal,
              overlayChildBuilder: (context, info) {
                final anchor = MatrixUtils.transformRect(
                  info.childPaintTransform,
                  Offset.zero & info.childSize,
                );
                final size = info.overlaySize;
                final below = size.height - anchor.bottom >= anchor.top;
                final width = math.min(size.width - 24, 320.0);
                final left = (anchor.center.dx - width / 2).clamp(
                  12.0,
                  size.width - width - 12,
                );
                final panel = FluxSurface(
                  color: theme.colors.panel,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: theme.shapes.borderRadius(20),
                  ),
                  child: SingleChildScrollView(
                    primary: false,
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 12,
                      children: [
                        Text(type, style: theme.text.title),
                        Text(
                          '${_inputLabels(l)[adaptive.input]} · $target',
                          textAlign: TextAlign.center,
                          style: theme.text.body,
                        ),
                        FluxButton(
                          focusNode: _dismiss,
                          onPressed: _close,
                          child: Text(l.common_close),
                        ),
                      ],
                    ),
                  ),
                );
                return CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.escape): _close,
                  },
                  child: Stack(
                    children: [
                      ModalBarrier(
                        color: theme.colors.shadow.withValues(alpha: .22),
                        semanticsLabel: l.common_close,
                        onDismiss: _close,
                      ),
                      if (anchored)
                        Positioned(
                          left: left,
                          width: width,
                          top: below ? anchor.bottom + 6 : 12,
                          bottom: below ? 12 : size.height - anchor.top + 6,
                          child: Align(
                            alignment: below
                                ? Alignment.topCenter
                                : Alignment.bottomCenter,
                            child: panel,
                          ),
                        )
                      else
                        Positioned.fill(
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Align(
                              alignment: policy.useDialog
                                  ? Alignment.center
                                  : Alignment.bottomCenter,
                              child: SizedBox(
                                width: policy.useDialog ? 400 : double.infinity,
                                child: panel,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
              child: FluxButton(
                focusNode: _trigger,
                onPressed: widget.enabled ? _open : null,
                child: Text(
                  bindKey
                      ? '${l.gallery_tryPanel}   $shortcut'
                      : l.gallery_tryPanel,
                ),
              ),
            ),
            Text(
              type,
              style: theme.text.label.copyWith(color: theme.colors.secondary),
            ),
          ],
        ),
      ),
    );
  }
}
