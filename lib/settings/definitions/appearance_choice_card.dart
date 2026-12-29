part of 'appearance_defs.dart';

/// 桌面正文跟随设置详情栏，小卡只限制自身宽度。触屏布局保留预览和正文的共同边界。
double appearancePreviewContentWidth(BuildContext context) =>
    SettingsPresentation.defaultContentWidthOf(context) ??
    _AppearancePreviewRow._maxWidth +
        2 * SettingsPresentation.pageInsetOf(context);

/// 快捷预览沿用三列基准，少于三项也不拉伸。圆角等四项选择共用同一行宽。
class _AppearancePreviewRow extends StatelessWidget {
  const _AppearancePreviewRow({
    required this.children,
    this.equalHeight = false,
  });

  static const gap = 12.0;
  static const maxCardWidth = 128.0;
  static const _columns = 3;
  static const _maxWidth = maxCardWidth * _columns + gap * (_columns - 1);

  static int columnsFor(double width) =>
      math.max(_columns, ((width + gap) / (maxCardWidth + gap)).ceil());

  final List<Widget> children;
  final bool equalHeight;

  @override
  Widget build(BuildContext context) {
    final columns = math.max(_columns, children.length);
    final row = Row(
      crossAxisAlignment: equalHeight
          ? CrossAxisAlignment.stretch
          : CrossAxisAlignment.start,
      children: [
        for (int i = 0; i < columns; i++) ...[
          if (i > 0) const SizedBox(width: gap),
          if (i < children.length)
            Expanded(child: children[i])
          else
            const Spacer(),
        ],
      ],
    );
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: SettingsPresentation.defaultContentWidthOf(context) == null
              ? _maxWidth
              : maxCardWidth * columns + gap * (columns - 1),
        ),
        child: equalHeight ? IntrinsicHeight(child: row) : row,
      ),
    );
  }
}

/// 带预览的外观选择项：模式、主题、圆角和应用图标共用容器与反馈。
/// 按压时预览与标题一起收缩，布局保持稳定，确认选中后再触发轻震动。
class _AppearanceChoiceCard extends StatefulWidget {
  const _AppearanceChoiceCard({
    super.key,
    this.compact = false,
    required this.label,
    required this.preview,
    required this.selected,
    required this.onTap,
    this.onMore,
  });

  /// 小样卡收紧留白，使用同一套底色、选中标记与按压反馈。
  final bool compact;
  final String label;
  final Widget preview;
  final bool selected;
  final FutureOr<void> Function()? onTap;
  final VoidCallback? onMore;

  @override
  State<_AppearanceChoiceCard> createState() => _AppearanceChoiceCardState();
}

class _AppearanceChoiceCardState extends State<_AppearanceChoiceCard> {
  bool _awaitingSelection = false;
  int _request = 0;

  @override
  void didUpdateWidget(_AppearanceChoiceCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_awaitingSelection && !oldWidget.selected && widget.selected) {
      _awaitingSelection = false;
      HapticFeedback.selectionClick();
    }
  }

  Future<void> _select() async {
    final request = ++_request;
    _awaitingSelection = !widget.selected;
    try {
      await widget.onTap?.call();
    } finally {
      // 等本次操作的状态绘制完成；未被接受或失败的切换不留待触发。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && request == _request) _awaitingSelection = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = widget.label;
    final selected = widget.selected;
    final onTap = widget.onTap == null ? null : _select;
    final onMore = widget.onMore;
    final theme = FluxTheme.of(context);
    final cs = theme.colorScheme;
    final compact = widget.compact;
    final radius = context.shapes.borderRadius(compact ? 13 : 16);
    final accent = theme.colors.selected;
    final surface = selected
        ? Color.alphaBlend(
            accent.withValues(alpha: 0.078),
            cs.surfaceContainerLow,
          )
        : cs.surfaceContainerLow;
    final title = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
      style: theme.textTheme.labelMedium?.copyWith(
        color: selected ? accent : cs.onSurfaceVariant,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
      ),
    );
    final card = Semantics(
      button: true,
      enabled: onTap != null,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      label: label,
      child: _AppearancePressSurface(
        cardPress: true,
        shape: RoundedSuperellipseBorder(borderRadius: radius),
        onTap: onTap,
        onLongPress: onMore,
        onSecondaryTap: onMore,
        child: ExcludeSemantics(
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              AnimatedContainer(
                duration: isReducedMotionEnabled(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                padding: EdgeInsets.symmetric(
                  horizontal: 4,
                  vertical: compact ? 4 : 8,
                ),
                decoration: ShapeDecoration(
                  color: surface,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: radius,
                    side: BorderSide(
                      color: cs.outlineVariant.withValues(alpha: 0.27),
                    ),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: compact ? 0 : 4,
                      ),
                      child: widget.preview,
                    ),
                    SizedBox(height: compact ? 4 : 8),
                    title,
                  ],
                ),
              ),
              // 角标不参与测量，深浅预览上都用卡片底色隔开。
              if (selected)
                PositionedDirectional(
                  top: 1,
                  end: 1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: surface,
                      shape: BoxShape.circle,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(1.5),
                      child: AppIcon(
                        AppIcons.checkCircle,
                        size: compact ? 17 : 22,
                        fill: 1,
                        color: accent,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    // 预览标题和选中状态与按压层提供的焦点、操作属于同一个选项。
    return MergeSemantics(child: card);
  }
}
