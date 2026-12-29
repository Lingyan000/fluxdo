import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../utils/platform_utils.dart';

import 'composer_tool_style.dart';
import 'composer_object_action.dart';
import 'composer_anchored_panel.dart';
import 'composer_chrome.dart';
import 'rich_composer/composer_context_toolbar_coordinator.dart';
export 'composer_object_action.dart';

/// 按 Navigator 实例防止快速连点「更多」或右键重复触发时叠加弹出多层对象操作菜单（P1-37）。
/// 绑定到具体 [NavigatorState]，避免路由/测试直接卸载 Navigator 时永久锁死其他实例。
final Expando<Object> _activeObjectMenus = Expando<Object>(
  'composerObjectMenuActive',
);

Future<void> showComposerObjectMenu(
  BuildContext context,
  ComposerObjectSelection selection, {
  Offset? globalPosition,
  Rect? globalAnchorRect,
  VoidCallback? onClosed,
  List<ComposerObjectAction> additionalActions = const [],
}) async {
  final navigator = Navigator.of(context);
  if (_activeObjectMenus[navigator] != null) return;
  final menuToken = Object();
  _activeObjectMenus[navigator] = menuToken;
  final releaseChrome = ComposerChromeScope.maybeOf(context)?.hold();
  selection.onMenuVisibilityChanged?.call(true);
  ComposerObjectAction? action;
  try {
    final box = context.findRenderObject();
    final anchor =
        globalAnchorRect ??
        (globalPosition != null
            ? globalPosition & Size.zero
            : box is RenderBox
            ? box.localToGlobal(Offset.zero) & box.size
            : null);
    if (anchor == null) return;
    final allItems = [...additionalActions, ...selection.actions];
    final firstDestructive = allItems.indexWhere((item) => item.destructive);
    action = await showComposerAnchoredPanel<ComposerObjectAction>(
      context: context,
      requestFocus: PlatformUtils.isDesktop,
      globalAnchor: anchor,
      atPointer: globalPosition != null,
      globalViewport: globalPosition == null
          ? selection.menuViewport?.call()
          : null,
      globalAvoidRect: globalPosition == null && !selection.rect.isEmpty
          ? selection.rect
          : null,
      builder: (menuContext) {
        final theme = FluxTheme.of(menuContext);
        final colors = theme.colorScheme;
        final isDark = theme.brightness == Brightness.dark;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < allItems.length; i++) ...[
              if (i > 0 && i == firstDestructive)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: FluxDivider(
                    key: const ValueKey(
                      'composer-object-menu-destructive-divider',
                    ),
                    height: 1,
                    thickness: 0.8,
                    color: colors.outlineVariant.withValues(
                      alpha: isDark ? 0.55 : 0.45,
                    ),
                  ),
                ),
              FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: allItems[i].run == null
                    ? null
                    : () => Navigator.of(menuContext).pop(allItems[i]),
                style: FluxButtonStyle.fixed(
                  minimumSize: Size(0, PlatformUtils.isDesktop ? 44 : 48),
                  alignment: Alignment.centerLeft,
                  target: FluxDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: context.shapes.borderRadius(7),
                  ),
                  foregroundColor: allItems[i].destructive
                      ? colors.error
                      : colors.onSurface,
                ),
                icon: AppIcon(allItems[i].icon, size: 19),
                child: Text(allItems[i].label),
              ),
            ],
          ],
        );
      },
    );
  } finally {
    if (identical(_activeObjectMenus[navigator], menuToken)) {
      _activeObjectMenus[navigator] = null;
    }
    releaseChrome?.call();
    selection.onMenuVisibilityChanged?.call(false);
    onClosed?.call();
  }
  if (navigator.mounted) action?.run?.call();
}

class ComposerObjectToolbar extends StatefulWidget {
  const ComposerObjectToolbar({
    super.key,
    required this.selection,
    this.menuAnchorKey,
    this.focusScopeNode,
    this.onReturnToEditor,
    this.onEscape,
    this.showDismissButton = true,
  });

  final ComposerObjectSelection selection;
  final GlobalKey? menuAnchorKey;

  /// 桌面端上下文浮条 Roving 漫游焦点域；未传入时内部自建并管理生命周期。
  final FocusScopeNode? focusScopeNode;

  /// 桌面端按 `Tab` 越过末尾或按 `Esc` 退出后归还正文焦点的回调。
  final VoidCallback? onReturnToEditor;

  /// 桌面端按 `Esc` 时的处理；默认退出对象选中并归还正文焦点。
  final VoidCallback? onEscape;

  /// 是否在自身左侧展示 `<` 退出按钮；当外层已由 [ComposerReplacedToolbarBar] 提供统一 `<` 返回键时传 false。
  final bool showDismissButton;

  @override
  State<ComposerObjectToolbar> createState() => _ComposerObjectToolbarState();
}

class _ComposerObjectToolbarState extends State<ComposerObjectToolbar> {
  FocusScopeNode? _ownedFocusScope;

  FocusScopeNode get _effectiveFocusScope =>
      widget.focusScopeNode ??
      (_ownedFocusScope ??= FocusScopeNode(
        debugLabel: 'ComposerObjectToolbarScope',
      ));

  @override
  void didUpdateWidget(covariant ComposerObjectToolbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusScopeNode == null && widget.focusScopeNode != null) {
      _ownedFocusScope?.dispose();
      _ownedFocusScope = null;
    }
  }

  @override
  void dispose() {
    _ownedFocusScope?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selection = widget.selection;
    final desktop = PlatformUtils.isDesktop;
    final l10n = context.l10n;
    return GestureDetector(
      onSecondaryTapUp: selection.onContextMenu == null
          ? null
          : (details) => selection.onContextMenu!(details.globalPosition),
      child: TextFieldTapRegion(
        child: RovingToolbarFocusScope(
          node: _effectiveFocusScope,
          enabled: desktop,
          onReturnToEditor: widget.onReturnToEditor,
          onEscape:
              widget.onEscape ??
              () {
                selection.dismiss();
                widget.onReturnToEditor?.call();
              },
          child: FluxButtonTheme(
            icon: composerToolButtonStyle(context),
            child: Row(
              key: const ValueKey('composer-object-toolbar'),
              children: [
                if (widget.showDismissButton)
                  FluxIconButton(
                    label: l10n.editor_exitSelection,
                    onPressed: selection.dismiss,
                    icon: AppIcon(AppIcons.chevronLeft, size: 22),
                  ),
                if (!widget.showDismissButton) const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    selection.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: FluxTheme.of(context).textTheme.labelLarge,
                  ),
                ),
                if (selection.primary case final action?)
                  FluxButton(
                    variant: FluxButtonVariant.plain,
                    onPressed: action.run,
                    icon: AppIcon(action.icon, size: 18),
                    style: FluxButtonStyle.fixed(
                      minimumSize: const Size(44, 44),
                      target: FluxDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: Text(action.label),
                  ),
                FluxTooltip(
                  message: l10n.editor_typeAfterObject,
                  child: FluxButton(
                    variant: FluxButtonVariant.plain,
                    onPressed: selection.after,
                    icon: AppIcon(AppIcons.enter, size: 18),
                    style: FluxButtonStyle.fixed(
                      minimumSize: const Size(44, 44),
                      target: FluxDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: Text(l10n.editor_continueWriting),
                  ),
                ),
                Builder(
                  key: widget.menuAnchorKey,
                  builder: (buttonContext) => FluxButton(
                    variant: FluxButtonVariant.plain,
                    key: const ValueKey('composer-object-more'),
                    onPressed: () =>
                        showComposerObjectMenu(buttonContext, selection),
                    icon: AppIcon(AppIcons.moreHoriz, size: 18),
                    style: FluxButtonStyle.fixed(
                      minimumSize: const Size(44, 44),
                      target: FluxDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: Text(l10n.common_more),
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
