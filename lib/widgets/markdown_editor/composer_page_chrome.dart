import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../theme/theme_style.dart';
import '../../utils/platform_utils.dart';
import 'composer_block_hover.dart';
import 'composer_chrome.dart';

/// 文档操作的统一图标规格。
class ComposerActionButton extends StatelessWidget {
  const ComposerActionButton({
    super.key,
    required this.icon,
    required this.label,
    this.onPressed,
    this.busy = false,
    this.color,
  });
  final AppIconSpec icon;
  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  final Color? color;

  static FluxButtonStyle get buttonStyle => FluxButtonStyle.fixed(
    minimumSize: const Size(44, 44),
    maximumSize: const Size(44, 44),
    density: FluxDensity.touch,
    target: FluxDensity.compact,
  );

  @override
  Widget build(BuildContext context) => FluxIconButton(
    label: label,
    onPressed: onPressed,
    color: color,
    constraints: const BoxConstraints.tightFor(width: 44, height: 44),
    padding: const EdgeInsets.all(10),
    style: buttonStyle,
    icon: busy
        ? const SizedBox.square(
            dimension: 18,
            child: FluxCircularProgress(size: 36, strokeWidth: 2),
          )
        : AppIcon(icon, size: 21),
  );
}

/// 桌面编辑器的分类和标签容器，内容滚入顶栏时强调轮廓。
class ComposerBarCapsule extends StatelessWidget {
  const ComposerBarCapsule({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.height = defaultHeight,
  });

  /// 与提交键的触控外框同高，胶囊内的 44px 图标按钮上下各留 2px
  static const double defaultHeight = 48;

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double height;

  @override
  Widget build(BuildContext context) {
    final scrolledUnder = ComposerChromeScope.scrolledUnderOf(context);
    if (scrolledUnder == null) return _build(context, 1);
    final animate =
        !(MediaQuery.disableAnimationsOf(context) ||
            MediaQuery.reduceMotionOf(context));
    return ValueListenableBuilder<bool>(
      valueListenable: scrolledUnder,
      builder: (context, under, _) => TweenAnimationBuilder<double>(
        tween: Tween(end: under ? 1 : 0),
        duration: animate ? const Duration(milliseconds: 180) : Duration.zero,
        curve: Curves.easeOutCubic,
        builder: (context, t, _) => _build(context, t),
      ),
    );
  }

  /// [t]：0 静止、1 浮起（只影响阴影 / 描边，底色始终保留）
  Widget _build(BuildContext context, double t) {
    final colors = FluxTheme.of(context).colorScheme;
    final shadows = context.themeStyle.shadows;
    return FluxSurface(
      color: colors.surfaceContainerHigh,
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(9999),
        side: shadows
            ? BorderSide.none
            : BorderSide(color: colors.outlineVariant.withValues(alpha: t)),
      ),
      clipBehavior: Clip.antiAlias,
      elevation: shadows ? 2 * t : 0,
      shadowColor: FluxSwatches.black26,
      animationDuration: Duration.zero,
      child: SizedBox(
        height: height,
        child: Padding(
          padding: padding,
          child: Center(widthFactor: 1, child: child),
        ),
      ),
    );
  }
}

const _metadataHeight = 56.0;

bool _separateMetadata(BuildContext context) =>
    PlatformUtils.isDesktop &&
    MediaQuery.sizeOf(context).width < ComposerBlockHover.expandedControlWidth;

double _toolbarHeight(BuildContext context) =>
    FluxBarTheme.of(context).toolbarHeight ?? FluxPageBar.standardHeight;

/// 写作区避让的高度与顶栏实际使用的行数一致。
double composerTopInset(BuildContext context, {required bool hasMetadata}) =>
    MediaQuery.paddingOf(context).top +
    _toolbarHeight(context) +
    (hasMetadata && _separateMetadata(context) ? _metadataHeight : 0);

/// 创建与编辑共用页面顶栏。桌面属性行跟随窗口宽度换行，手机在编辑器底部选择属性。
PreferredSizeWidget buildComposerPageBar(
  BuildContext context, {
  required Widget title,
  required Widget actions,
  required ValueListenable<bool> scrolledUnder,
  bool? centerTitle,
  Widget? metadata,
}) {
  final properties = metadata == null
      ? null
      : TextFieldTapRegion(child: metadata);
  final separate = properties != null && _separateMetadata(context);
  final inline = properties != null && !separate;
  return ComposerAutoHideAppBar(
    child: FluxPageBar(
      toolbarHeight: _toolbarHeight(context),
      scrolledUnder: scrolledUnder,
      centerTitle: inline ? false : centerTitle,
      title: inline
          ? Row(
              children: [
                title,
                const SizedBox(width: 20),
                Flexible(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 390),
                    child: properties,
                  ),
                ),
              ],
            )
          : title,
      actions: [actions],
      bottom: separate
          ? PreferredSize(
              preferredSize: const Size.fromHeight(_metadataHeight),
              child: Padding(
                padding: EdgeInsetsDirectional.only(
                  start: ComposerReadingGutter.pageGutter(
                    MediaQuery.sizeOf(context).width,
                  ),
                  end: 16,
                  bottom: 12,
                ),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: properties,
                ),
              ),
            )
          : null,
    ),
  );
}

/// 可切换的创建页标题，继承 AppBar 的标题样式。
class ComposerTopicKindPicker extends StatelessWidget {
  const ComposerTopicKindPicker({
    super.key,
    required this.question,
    required this.onChanged,
    this.enabled = true,
    this.locked = false,
  });
  final bool question;
  final ValueChanged<bool> onChanged;
  final bool enabled;
  final bool locked;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final label = question
        ? S.current.composer_kindQuestion
        : S.current.composer_kindTopic;
    return FluxMenuButton<bool>(
      enabled: enabled && !locked,
      position: FluxMenuPosition.under,
      offset: const Offset(0, 6),
      padding: EdgeInsets.zero,
      borderRadius: context.shapes.borderRadius(8),
      tooltip: '',
      constraints: const BoxConstraints(minWidth: 180, maxWidth: 220),
      onSelected: (value) {
        if (value != question) onChanged(value);
      },
      itemBuilder: (_) => [
        for (final value in [false, true])
          FluxMenuItem<bool>(
            key: ValueKey('composer-kind-option-$value'),
            value: value,
            height: 48,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    value
                        ? S.current.composer_kindQuestion
                        : S.current.composer_kindTopic,
                  ),
                ),
                if (value == question)
                  AppIcon(
                    AppIcons.check,
                    size: 18,
                    color: context.emphasis.selected,
                  ),
              ],
            ),
          ),
      ],
      // 标题保留整行高度的点击区，横向按内容占位。
      child: SizedBox(
        key: const ValueKey('composer-kind-trigger'),
        height: theme.density.minTarget,
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          widthFactor: 1,
          // 箭头参与标题的自然省略，窄屏优先保留标题文字。
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(text: label),
                WidgetSpan(
                  alignment: PlaceholderAlignment.middle,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: AppIcon(
                      locked ? AppIcons.topicClosed : AppIcons.unfold,
                      size: 16,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            key: const ValueKey('composer-title-label'),
            semanticsLabel: label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }
}
