import 'dart:ui' show lerpDouble;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../theme/style_decorations.dart';
import '../../theme/theme_style.dart';

/// 首页滚动和搜索编辑共用的胶囊，图标、提示和输入文字在同一坐标系。
class SearchCapsule extends StatelessWidget {
  static const rowHeight = 48.0;
  static const height = 40.0;
  static const editHeight = 44.0;
  static const editRowHeight = kToolbarHeight;
  static const backWidth = kToolbarHeight;
  static const inset = 12.0;
  static const _iconInset = 16.0;
  static const _iconSize = 20.0;
  static const _iconGap = 8.0;
  double textInset(double progress) =>
      lerpDouble(iconLeftPadding + iconSize + _iconGap, _iconInset, progress)!;

  const SearchCapsule({
    super.key,
    this.hintOpacity = 1,
    this.editProgress = 0,
    this.iconLeftPadding = _iconInset,
    this.iconSize = _iconSize,
    this.backgroundOpacity = 1,
    this.editor,
  });

  final double hintOpacity;
  final double editProgress;
  final double iconLeftPadding;
  final double iconSize;
  final double backgroundOpacity;
  final Widget? editor;

  bool get isIcon => backgroundOpacity == 0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: Material(
        animationDuration: Duration.zero,
        color: colors.surfaceContainerHighest.withValues(
          alpha: 0.5 * backgroundOpacity,
        ),
        shape: detailBorder(
          context.themeStyle.detail,
          colors,
          opacity: backgroundOpacity,
          borderRadius: context.shapes.borderRadius(
            lerpDouble(height, editHeight, editProgress)! / 2,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (editProgress < 1)
              Positioned(
                left: lerpDouble(iconLeftPadding, -_iconGap, editProgress),
                top: 0,
                bottom: 0,
                child: ExcludeSemantics(
                  child: Opacity(
                    opacity:
                        1 - const Interval(0.12, 0.7).transform(editProgress),
                    child: AppIcon(
                      AppIcons.magnifier,
                      size: iconSize,
                      color: context.emphasis.accent,
                    ),
                  ),
                ),
              ),
            if (hintOpacity > 0)
              ExcludeSemantics(
                child: Padding(
                  // 提示只在空输入时显示，无需给清除按钮预留空间。
                  padding: EdgeInsets.only(
                    left: textInset(editProgress),
                    right: 12,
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
          ],
        ),
      ),
    );
  }

  // 两种提示只绘制一行，共同开头保持清晰，旧后缀隐去后再显示新后缀。
  Widget _hint(BuildContext context, ThemeData theme) {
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
    if (t == 0 || t == 1) {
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
              color: color.withValues(alpha: color.a * (2 * t - 1).abs()),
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
    final quietPress = !home.isIcon && M3eFlags.of(context).enabled;
    final source = Semantics(
      label: context.l10n.common_search,
      button: true,
      child: SearchCapsule(
        hintOpacity: home.hintOpacity,
        iconSize: home.iconSize,
        iconLeftPadding: home.iconLeftPadding,
        backgroundOpacity: home.backgroundOpacity,
        editor: Stack(
          fit: StackFit.expand,
          children: [
            if (!_opened && !home.isIcon) _editor,
            InkWell(
              onTap: _open,
              splashFactory: quietPress ? NoSplash.splashFactory : null,
              highlightColor: quietPress ? Colors.transparent : null,
            ),
          ],
        ),
      ),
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

  static Rect _measure(BuildContext context) {
    final box = context.findRenderObject()! as RenderBox;
    final overlay = Navigator.of(context).overlay!.context.findRenderObject();
    return MatrixUtils.transformRect(
      box.getTransformTo(overlay),
      Offset.zero & box.size,
    );
  }

  void refresh() {
    if (_source.mounted && _source.findRenderObject()?.attached == true) {
      bounds = _measure(_source);
    }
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
    final theme = Theme.of(context);
    final clear = active
        ? ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller!,
            builder: (context, value, _) => value.text.isEmpty
                ? const SizedBox.shrink()
                : IconButton(
                    tooltip: context.l10n.common_clear,
                    onPressed: onClear,
                    icon: AppIcon(
                      AppIcons.cancelCircle,
                      color: theme.colorScheme.onSurfaceVariant,
                      size: 21,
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
        final outline = RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(height / 2),
        );
        return InputFieldShell(
          height: height,
          // 聚焦只过渡主题边框；外轮廓跟随本帧的搜索框尺寸，不能滞后于位移。
          surfaceBuilder: (border, child) =>
              TweenAnimationBuilder<ShapeBorder?>(
                tween: ShapeBorderTween(end: border ?? InputBorder.none),
                duration: isReducedMotionEnabled(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 110),
                builder: (_, value, child) {
                  final current = value is InputBorder ? value : border;
                  return DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: ShapeDecoration(
                      shape: InputFieldShell.borderShape(
                        outline,
                        current?.copyWith(
                          borderSide: BorderSide.lerp(
                            BorderSide.none,
                            current.borderSide,
                            t,
                          ),
                        ),
                      ),
                    ),
                    child: child,
                  );
                },
                child: child,
              ),
          child: Semantics(
            label: context.l10n.common_search,
            hint: active ? context.l10n.search_hintText : null,
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              canRequestFocus: active,
              readOnly: !active,
              onSubmitted: onSubmitted,
              textInputAction: TextInputAction.search,
              textAlignVertical: TextAlignVertical.center,
              style: theme.textTheme.bodyLarge,
              decoration: InputDecoration(
                isDense: true,
                contentPadding: EdgeInsets.only(
                  left: (origin ?? const SearchCapsule()).textInset(t),
                  top: 8,
                  bottom: 8,
                ),
                // 清空按钮隐藏时仍撑满胶囊高度，避免输入首字时光标上下跳动。
                suffixIconConstraints: BoxConstraints(
                  maxWidth: 44,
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
    required this.controller,
    required this.child,
  });

  final SearchCapsuleOrigin origin;
  final EdgeInsets safePadding;
  final Animation<double> progress;
  final TextEditingController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final home = origin.capsule;
    return LayoutBuilder(
      builder: (context, constraints) {
        final target = Rect.fromLTWH(
          SearchCapsule.backWidth + safePadding.left,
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
            final rect = Rect.lerp(origin.bounds, target, t)!;
            final returning =
                progress.status == AnimationStatus.reverse ||
                Navigator.of(context).userGestureInProgress;
            final showText = controller.text.isNotEmpty;
            final textProgress = returning ? t : 1.0;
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
              backgroundOpacity: lerpDouble(home.backgroundOpacity, 1, t)!,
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
