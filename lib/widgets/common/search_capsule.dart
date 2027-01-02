import 'dart:ui' show lerpDouble;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../theme/style_decorations.dart';
import '../../theme/theme_style.dart';

/// 首页滚动和搜索编辑共用的胶囊，图标、提示和输入文字在同一坐标系。
class SearchCapsule extends StatelessWidget {
  static const rowHeight = 48.0;
  static const height = 40.0;
  static const editHeight = FluxSpacing.touchTarget;
  static const editRowHeight = editHeight + 12;
  static const inset = FluxBarActionGroup.inset;
  static const release = Interval(.14, .56, curve: Curves.easeInOut);
  // 先从相邻按钮脱开。右侧还有其他操作时，等旧工具栏淡出才占用它的位置。
  static Rect flightBounds(Rect from, Rect to, double t, {required bool rtl}) {
    final bounds = Rect.lerp(from, to, t)!;
    final gap = FluxSpacing.small * t;
    final blend = release.transform(t);
    return Rect.fromLTRB(
      rtl ? lerpDouble(from.left + gap, bounds.left, blend)! : bounds.left,
      bounds.top,
      rtl ? bounds.right : lerpDouble(from.right - gap, bounds.right, blend)!,
      bounds.bottom,
    );
  }

  static Color backgroundOf(
    FluxThemeData theme,
    double editProgress, {
    Color? editing,
  }) => Color.lerp(
    theme.colorScheme.surfaceContainerHighest.withValues(alpha: .5),
    editing ?? theme.colors.panel,
    editProgress,
  )!;

  static const _iconInset = 16.0;
  static const _iconSize = 20.0;
  static const _iconGap = 8.0;
  double textInset(double progress) => lerpDouble(
    iconLeftPadding + iconSize + _iconGap,
    _iconInset + _iconSize + 12,
    progress,
  )!;

  const SearchCapsule({
    super.key,
    this.hintOpacity = 1,
    this.editProgress = 0,
    this.iconLeftPadding = _iconInset,
    this.iconSize = _iconSize,
    this.iconOpacity = 1,
    this.borderRadius,
    this.backgroundOpacity = 1,
    this.dockProgress = 0,
    this.editor,
    this.onOpen,
  });

  final double hintOpacity;
  final double editProgress;
  final double iconLeftPadding;
  final double iconSize;

  /// 多行编辑时淡出放大镜，外壳和输入框同步展开。
  final double iconOpacity;
  final BorderRadius? borderRadius;
  final double backgroundOpacity;

  /// 完成底色交接时，由操作组绘制合并轮廓，输入状态仍由本控件持有。
  final double dockProgress;
  final Widget? editor;
  final VoidCallback? onOpen;

  bool get isIcon => backgroundOpacity == 0;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final foreground =
        FluxBarActions.maybeForegroundOf(context) ??
        FluxBarTheme.of(context).actionsIconTheme?.color ??
        theme.colors.foreground;
    // 入组后由顶栏图标按钮区分热区和反馈轮廓，转场中的输入框仍沿原路径展开。
    if (isIcon && onOpen != null) {
      return FluxIconButton(
        label: context.l10n.common_search,
        icon: AppIcon(AppIcons.magnifier),
        iconSize: iconSize,
        color: foreground,
        onPressed: onOpen,
      );
    }
    final colors = theme.colorScheme;
    final content = Stack(
      fit: StackFit.expand,
      children: [
        PositionedDirectional(
          start: lerpDouble(iconLeftPadding, _iconInset, editProgress),
          top: 0,
          bottom: iconOpacity == 1 ? 0 : null,
          height: iconOpacity == 1 ? null : editHeight,
          child: ExcludeSemantics(
            child: Opacity(
              opacity: iconOpacity,
              child: AppIcon(
                AppIcons.magnifier,
                size: lerpDouble(iconSize, _iconSize, editProgress),
                color: Color.lerp(
                  foreground,
                  theme.colors.secondary,
                  editProgress,
                ),
              ),
            ),
          ),
        ),
        if (hintOpacity > 0)
          ExcludeSemantics(
            child: Padding(
              // 提示只在空输入时显示，无需给清除按钮预留空间。
              padding: EdgeInsetsDirectional.only(
                start: textInset(editProgress),
                end: 12,
              ),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Opacity(
                  opacity: hintOpacity,
                  child: _hint(context, theme),
                ),
              ),
            ),
          ),
        ?editor,
        if (onOpen != null)
          FluxPressable(
            semanticLabel: context.l10n.common_search,
            onTap: onOpen,
            quiet: true,
          ),
      ],
    );
    final radius =
        borderRadius ??
        context.shapes.borderRadius(
          lerpDouble(height, editHeight, editProgress)! / 2,
        );
    // 收起后由顶栏操作组统一画底色和高光，图标只保留自己的按压反馈。
    if (isIcon || dockProgress == 1) {
      return ClipRSuperellipse(borderRadius: radius, child: content);
    }
    final softFocus = FluxSearchSurface.useFor(context);
    final group = FluxBarActionGroup.backgroundOf(context);
    final fill = backgroundOf(
      theme,
      editProgress,
      editing: softFocus ? group : null,
    );
    final color = dockProgress == 0
        ? fill.withValues(alpha: fill.a * backgroundOpacity)
        : Color.lerp(fill, group, dockProgress)!;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: softFocus
          ? ClipRSuperellipse(
              borderRadius: radius,
              child: FluxSearchSurface(
                backgroundColor: color,
                borderRadius: borderRadius,
                child: content,
              ),
            )
          : FluxSurface(
              animationDuration: Duration.zero,
              color: color,
              shape: detailBorder(
                context.themeStyle.detail,
                colors,
                opacity: backgroundOpacity * (1 - dockProgress),
                borderRadius: radius,
              ),
              clipBehavior: Clip.antiAlias,
              child: content,
            ),
    );
  }

  // 两种提示只绘制一行，共同开头保持清晰，旧后缀隐去后再显示新后缀。
  Widget _hint(BuildContext context, FluxThemeData theme) {
    final home = context.l10n.topics_searchHint;
    final editing = context.l10n.search_hintText;
    final t = const Interval(0.3, 0.86).transform(editProgress);
    final text = t < 0.5 ? home : editing;
    // 图标展开时裁去尚未露出的文字，避免省略号随框宽反复跳动。
    final overflow = editProgress > 0 && editProgress < 1
        ? TextOverflow.clip
        : TextOverflow.ellipsis;
    final color =
        theme.inputDecorationTheme.hintStyle?.color ??
        theme.colorScheme.onSurfaceVariant;
    final style = theme.textTheme.bodyMedium?.copyWith(
      color: color,
      fontSize: 16,
    );
    if (home == editing || t == 0 || t == 1) {
      return Text(text, maxLines: 1, overflow: overflow, style: style);
    }
    var start = 0;
    final other = editing.characters.iterator;
    for (final c in home.characters) {
      if (!other.moveNext() || other.current != c) break;
      start += c.length;
    }
    return Text.rich(
      TextSpan(
        text: text.substring(0, start),
        children: [
          TextSpan(
            text: text.substring(start),
            style: TextStyle(
              color: color.withValues(
                alpha: color.a * Curves.easeInOut.transform((2 * t - 1).abs()),
              ),
            ),
          ),
        ],
      ),
      maxLines: 1,
      overflow: overflow,
      style: style,
    );
  }
}

/// 首页已经挂载可编辑控件。打开时只迁移一次，之后光标和选区都留在
/// 搜索页内，直至退出。滚动时复用编辑区，不参与胶囊的几何插值。
class SearchCapsuleSource extends StatefulWidget {
  const SearchCapsuleSource({
    super.key,
    required this.progress,
    required this.onOpen,
    required this.capsule,
  });

  final Animation<double> progress;
  final Future<void> Function(SearchCapsuleOrigin) onOpen;
  final SearchCapsule capsule;

  @override
  State<SearchCapsuleSource> createState() => _SearchCapsuleSourceState();
}

class _SearchCapsuleSourceState extends State<SearchCapsuleSource> {
  final _editorKey = GlobalKey();
  late final _editor = ExcludeSemantics(
    child: IgnorePointer(child: SearchCapsuleEditor(key: _editorKey)),
  );
  bool _opened = false;

  Future<void> _open() async {
    if (_opened) return;
    final origin = SearchCapsuleOrigin._(context, widget.capsule, _editorKey);
    setState(() => _opened = true);
    try {
      await widget.onOpen(origin);
    } finally {
      if (mounted) setState(() => _opened = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final home = widget.capsule;
    final source = SearchCapsule(
      hintOpacity: home.hintOpacity,
      iconSize: home.iconSize,
      iconLeftPadding: home.iconLeftPadding,
      backgroundOpacity: home.backgroundOpacity,
      dockProgress: home.dockProgress,
      editor: !_opened && !home.isIcon ? _editor : null,
      onOpen: _open,
    );
    if (!_opened) return source;
    // 路由的第一帧可能只做离屏布局。保留原外观到新画面开始绘制。
    return AnimatedBuilder(
      animation: widget.progress,
      child: source,
      builder: (_, child) {
        return Opacity(
          opacity: widget.progress.value == 0 ? 1 : 0,
          child: child,
        );
      },
    );
  }
}

class SearchCapsuleOrigin {
  SearchCapsuleOrigin._(this._source, this.capsule, this.editorKey)
    : bounds = _measure(_source);

  final BuildContext _source;
  final SearchCapsule capsule;
  final GlobalKey editorKey;
  Rect bounds;
  double _returnFrom = 1;

  static Rect _measure(BuildContext context) {
    final box = context.findRenderObject()! as RenderBox;
    final overlay = Navigator.of(context).overlay!.context.findRenderObject();
    return MatrixUtils.transformRect(
      box.getTransformTo(overlay),
      Offset.zero & box.size,
    );
  }

  void prepareReturn({double progress = 1}) {
    // 飞行中已能输入。立即返回时从当前帧开始淡出文字，并保持原来的几何路径。
    _returnFrom = progress > 0 ? progress : 1;
    if (progress < 1) return;
    if (_source.mounted && _source.findRenderObject()?.attached == true) {
      bounds = _measure(_source);
    }
  }
}

/// 搜索编辑态共用聚焦轮廓，输入内容可按用途保留自己的键盘行为。
class SearchCapsuleInputShell extends StatelessWidget {
  const SearchCapsuleInputShell({
    super.key,
    required this.height,
    required this.progress,
    this.borderRadius,
    required this.child,
  });

  final double height;
  final double progress;
  final BorderRadius? borderRadius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final softFocus = FluxSearchSurface.useFor(context);
    final outline = RoundedSuperellipseBorder(
      borderRadius: borderRadius ?? context.shapes.borderRadius(height / 2),
    );
    return FluxInputShell(
      height: height,
      // 聚焦只过渡主题边框；外轮廓跟随本帧的搜索框尺寸，不能滞后于位移。
      surfaceBuilder: (border, child) => softFocus
          ? child
          : TweenAnimationBuilder<ShapeBorder?>(
              tween: FluxShapeTween(end: border ?? FluxInputBorder.none),
              duration: isReducedMotionEnabled(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 110),
              builder: (_, value, child) {
                final current = value is FluxInputBorder ? value : border;
                return DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: ShapeDecoration(
                    shape: FluxInputShell.borderShape(
                      outline,
                      current?.copyWith(
                        borderSide: BorderSide.lerp(
                          BorderSide.none,
                          current.borderSide,
                          progress,
                        ),
                      ),
                    ),
                  ),
                  child: child,
                );
              },
              child: child,
            ),
      child: child,
    );
  }
}

/// 从首页移入的输入控件保持同一份选区，左内边距随放大镜让位。
class SearchCapsuleEditor extends StatelessWidget {
  const SearchCapsuleEditor({
    super.key,
    this.origin,
    this.controller,
    this.focusNode,
    this.onSubmitted,
    this.onClear,
    this.progress = kAlwaysCompleteAnimation,
  });

  final SearchCapsule? origin;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onClear;
  final Animation<double> progress;

  @override
  Widget build(BuildContext context) {
    final active = controller != null;
    final theme = FluxTheme.of(context);
    final softFocus = FluxSearchSurface.useFor(context);
    final clear = active
        ? ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller!,
            builder: (context, value, child) => FluxSearchClearAction(
              visible: value.text.isNotEmpty,
              child: child!,
            ),
            child: TextFieldTapRegion(
              child: FluxIconButton(
                label: context.l10n.common_clear,
                onPressed: onClear,
                icon: AppIcon(
                  AppIcons.cancelCircle,
                  color: theme.colorScheme.onSurfaceVariant,
                  size: 20,
                  fill: softFocus ? 1 : 0,
                ),
              ),
            ),
          )
        : null;
    return AnimatedBuilder(
      animation: progress,
      builder: (context, _) {
        final t = active ? progress.value : 0.0;
        final height = lerpDouble(
          SearchCapsule.height,
          SearchCapsule.editHeight,
          t,
        )!;
        return SearchCapsuleInputShell(
          height: height,
          progress: t,
          child: Semantics(
            label: context.l10n.common_search,
            hint: active ? context.l10n.search_hintText : null,
            child: FluxTextField(
              controller: controller,
              focusNode: focusNode,
              canRequestFocus: active,
              readOnly: !active,
              onSubmitted: onSubmitted,
              textInputAction: TextInputAction.search,
              textAlignVertical: TextAlignVertical.center,
              style: theme.textTheme.bodyLarge,
              decoration: FluxInputDecoration(
                isDense: true,
                contentPadding: EdgeInsetsDirectional.only(
                  start: (origin ?? const SearchCapsule()).textInset(t),
                  top: 8,
                  bottom: 8,
                ),
                // 清空按钮隐藏时仍撑满胶囊高度，避免输入首字时光标上下跳动。
                suffixIconConstraints: BoxConstraints(
                  maxWidth: SearchCapsule.editHeight,
                  minHeight: height,
                ),
                suffixIcon: clear,
              ).withoutBorder(),
            ),
          ),
        );
      },
    );
  }
}

/// 展开态保持右边界，折叠态从实际图标位置拉开，两者都沿原路径收回。
class SearchCapsuleField extends StatelessWidget {
  const SearchCapsuleField({
    super.key,
    required this.origin,
    required this.progress,
    required this.safePadding,
    this.closeAtEnd = false,
    required this.controller,
    required this.child,
  });

  final SearchCapsuleOrigin origin;
  final EdgeInsets safePadding;
  final bool closeAtEnd;
  final Animation<double> progress;
  final TextEditingController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final home = origin.capsule;
    return LayoutBuilder(
      builder: (context, constraints) {
        final target = Rect.fromLTWH(
          safePadding.left +
              ((Directionality.of(context) == TextDirection.rtl) != closeAtEnd
                  ? SearchCapsule.inset
                  : FluxPageBar.searchFieldStart(context)),
          safePadding.top +
              (SearchCapsule.editRowHeight - SearchCapsule.editHeight) / 2,
          constraints.maxWidth,
          SearchCapsule.editHeight,
        );
        return ListenableBuilder(
          listenable: Listenable.merge([progress, controller]),
          child: child,
          builder: (context, field) {
            final t = progress.value;
            final rect = home.dockProgress == 1
                ? SearchCapsule.flightBounds(
                    origin.bounds,
                    target,
                    t,
                    rtl: Directionality.of(context) == TextDirection.rtl,
                  )
                : Rect.lerp(origin.bounds, target, t)!;
            final returning =
                progress.status == AnimationStatus.reverse ||
                Navigator.of(context).userGestureInProgress;
            final showText = controller.text.isNotEmpty;
            final textProgress = returning
                ? (t / origin._returnFrom).clamp(0.0, 1.0)
                : 1.0;
            final hint = showText
                ? home.hintOpacity *
                      (1 - const Interval(0, 0.45).transform(textProgress))
                : lerpDouble(
                    home.hintOpacity,
                    1,
                    const Interval(0.58, 1).transform(t),
                  )!;
            final capsule = SearchCapsule(
              hintOpacity: hint,
              editProgress: t,
              iconLeftPadding: home.iconLeftPadding,
              iconSize: home.iconSize,
              // 滚动中途点开搜索时保留已过渡的底色，整组接管后由原位绘制。
              dockProgress: home.dockProgress == 1
                  ? 0
                  : home.dockProgress * (1 - t),
              backgroundOpacity: home.dockProgress == 1
                  ? SearchCapsule.release.transform(t)
                  : lerpDouble(home.backgroundOpacity, 1, t)!,
              editor: Opacity(
                opacity: showText
                    ? const Interval(0.45, 0.9).transform(textProgress)
                    : 1,
                child: field,
              ),
            );
            return SizedBox(
              height: SearchCapsule.editHeight,
              width: constraints.maxWidth,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fromRect(
                    rect: rect.shift(-target.topLeft),
                    // 进度为零时由首页绘制，交接处始终只有一个可见的框。
                    child: Opacity(opacity: t == 0 ? 0 : 1, child: capsule),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
