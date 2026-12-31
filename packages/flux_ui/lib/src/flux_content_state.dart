import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'blur_transition.dart';
import 'flux_theme.dart';
import 'motion.dart';
import 'route_motion_hold.dart';

/// 短请求不闪加载占位；同一份内容刷新时保留原子树和滚动位置。
/// [identity] 必须包含账号、查询等内容身份，变化时不复用上一份内容。
/// 错误/空结果由 [child] 正常呈现，不把请求失败伪装为仍在加载。
class FluxLoadingSwitcher extends StatefulWidget {
  const FluxLoadingSwitcher({
    super.key,
    required this.loading,
    required this.identity,
    required this.loadingBuilder,
    required this.child,
    this.delay = const Duration(milliseconds: 400),
    this.revealDuration = Duration.zero,
  });

  final bool loading;
  final Object identity;
  final WidgetBuilder loadingBuilder;
  final Widget child;
  final Duration delay;

  /// 仅从已显示的占位过渡到内容。短请求和同一份内容的刷新直接呈现。
  final Duration revealDuration;

  @override
  State<FluxLoadingSwitcher> createState() => _FluxLoadingSwitcherState();
}

class _FluxLoadingSwitcherState extends State<FluxLoadingSwitcher> {
  Timer? _timer;
  Widget? _content;
  bool _placeholderShown = false;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(FluxLoadingSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.identity != widget.identity ||
        oldWidget.delay != widget.delay) {
      _timer?.cancel();
      _timer = null;
      _content = null;
      _placeholderShown = false;
    }
    _sync();
  }

  void _sync() {
    if (!widget.loading) {
      _timer?.cancel();
      _timer = null;
      _content = widget.child;
    } else if (_content == null && _timer == null && !_placeholderShown) {
      if (widget.delay == Duration.zero) {
        _placeholderShown = true;
      } else {
        _timer = Timer(widget.delay, () {
          _timer = null;
          if (mounted) setState(() => _placeholderShown = true);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_placeholderShown) return _content ?? const SizedBox.expand();
    final child = _content ?? widget.loadingBuilder(context);
    if (widget.revealDuration == Duration.zero) return child;

    // 切换账号或查询时连同退场中的占位一起丢弃，避免短暂显示上一份结果。
    return AnimatedSwitcher(
      key: ValueKey(widget.identity),
      duration: isReducedMotionEnabled(context)
          ? Duration.zero
          : widget.revealDuration,
      switchInCurve: Curves.easeOutCubic,
      child: _content == null
          ? IgnorePointer(child: child)
          : KeyedSubtree(key: const ValueKey('content'), child: child),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// 完整内容区、局部选择面板、操作引导和行内状态说明。
enum FluxEmptyStateLayout { standard, compact, guide, notice }

/// 空态的布局由公共组件负责，文字和业务动作由调用方提供。
class FluxEmptyState extends StatefulWidget {
  const FluxEmptyState({
    super.key,
    this.icon,
    required this.title,
    this.message,
    this.action,
    this.animate = true,
    this.layout = FluxEmptyStateLayout.standard,
  });

  /// 紧凑面板可以只提供标题，省去图标及其前后间距。
  final Widget? icon;
  final String title;
  final String? message;
  final Widget? action;
  final bool animate;
  final FluxEmptyStateLayout layout;

  @override
  State<FluxEmptyState> createState() => _FluxEmptyStateState();
}

class _FluxEmptyStateState extends State<FluxEmptyState>
    with SingleTickerProviderStateMixin {
  late final _entrance = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    final skip =
        !widget.animate ||
        isReducedMotionEnabled(context) ||
        !TickerMode.valuesOf(context).enabled ||
        PageMotionScope.of(context) ||
        (route?.animation?.isAnimating ?? false) ||
        (route?.secondaryAnimation?.isAnimating ?? false);
    if (skip) {
      _entrance.value = 1;
    } else if (!_started) {
      _entrance.forward();
    }
    _started = true;
  }

  @override
  void didUpdateWidget(FluxEmptyState oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.animate) _entrance.value = 1;
  }

  @override
  void dispose() {
    _entrance.dispose();
    super.dispose();
  }

  Widget _enter(int order, Widget child) {
    final allowBlur = isBlurTransitionEnabled(context);
    return AnimatedBuilder(
      animation: _entrance,
      child: child,
      builder: (context, child) {
        final t = Interval(
          order / 7,
          1,
          curve: Curves.easeOutCubic,
        ).transform(_entrance.value);
        final settling = t > 0.001 && t < 0.999;
        final sigma = allowBlur && settling
            ? BlurTransitionPreset.content.maxSigma * (1 - t)
            : 0.0;
        return IgnorePointer(
          ignoring: t == 0,
          child: ExcludeFocus(
            excluding: t == 0,
            child: BlurFadeTransition.frame(
              sigma: sigma,
              opacity: t,
              tileMode: ui.TileMode.decal,
              child: Transform.translate(
                offset: Offset(0, 8 * (1 - t)),
                child: child,
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final compact = widget.layout == FluxEmptyStateLayout.compact;
    final guide = widget.layout == FluxEmptyStateLayout.guide;
    final notice = widget.layout == FluxEmptyStateLayout.notice;
    final gap = compact ? FluxSpacing.small : FluxSpacing.medium;
    final titleStyle = switch (widget.layout) {
      FluxEmptyStateLayout.standard => theme.text.title,
      FluxEmptyStateLayout.compact || FluxEmptyStateLayout.notice =>
        theme.text.body.copyWith(color: theme.colors.secondary),
      FluxEmptyStateLayout.guide =>
        (theme.textTheme.bodyLarge ?? theme.text.body).copyWith(
          color: theme.colors.secondary,
        ),
    };
    final icon = widget.icon;
    final title = Text(
      widget.title,
      textAlign: notice ? TextAlign.start : TextAlign.center,
      style: titleStyle,
    );
    return Center(
      child: SingleChildScrollView(
        primary: false,
        padding: switch (widget.layout) {
          FluxEmptyStateLayout.guide => const EdgeInsets.symmetric(
            horizontal: FluxSpacing.medium,
            vertical: FluxSpacing.large,
          ),
          FluxEmptyStateLayout.standard => const EdgeInsets.all(
            FluxSpacing.large,
          ),
          _ => const EdgeInsets.all(FluxSpacing.large / 2),
        },
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (notice && icon != null)
                _enter(
                  0,
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconTheme.merge(
                        data: IconThemeData(
                          size: 20,
                          color: theme.colorScheme.outline,
                        ),
                        child: icon,
                      ),
                      const SizedBox(width: FluxSpacing.small),
                      Flexible(child: title),
                    ],
                  ),
                )
              else ...[
                if (icon != null) ...[
                  _enter(
                    0,
                    IconTheme.merge(
                      data: IconThemeData(
                        size: guide ? 56 : 48,
                        color: guide
                            ? theme.colorScheme.outline
                            : theme.colors.secondary,
                      ),
                      child: compact
                          ? ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 56),
                              child: icon,
                            )
                          : icon,
                    ),
                  ),
                  SizedBox(height: gap),
                ],
                _enter(icon == null ? 0 : 1, title),
              ],
              if (widget.message != null) ...[
                const SizedBox(height: FluxSpacing.small),
                _enter(
                  2,
                  Text(
                    widget.message!,
                    textAlign: TextAlign.center,
                    style: theme.text.body.copyWith(
                      color: theme.colors.secondary,
                    ),
                  ),
                ),
              ],
              if (widget.action != null) ...[
                SizedBox(height: gap),
                _enter(3, widget.action!),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
