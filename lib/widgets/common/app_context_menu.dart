import 'dart:async';

import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/shortcut_binding.dart';
import '../../providers/shortcut_provider.dart';
import 'predictive_back_overlay_handler.dart';

/// 列表行在长按成立后才加载操作，允许异步核实文件等外部资源。
/// 预览与右键小菜单共用同一组操作，不让菜单关闭后的回调访问已回收的行。
class AppContextMenuSource extends StatelessWidget {
  const AppContextMenuSource({
    super.key,
    required this.actionsBuilder,
    required this.previewBuilder,
    required this.child,
    this.onPreviewTap,
    this.sourceRadius = 16,
  });

  final FutureOr<List<FluxContextMenuAction>> Function() actionsBuilder;
  final WidgetBuilder previewBuilder;
  final Widget child;
  final VoidCallback? onPreviewTap;
  final double sourceRadius;

  Future<void> _open(BuildContext source, FluxContextMenuPress press) async {
    final pending = actionsBuilder();
    final actions = pending is Future<List<FluxContextMenuAction>>
        ? await pending
        : pending;
    if (!source.mounted) return;
    if (actions.isEmpty ||
        ModalRoute.isCurrentOf(source) == false ||
        FluxContextMenu.activeSource.value != null) {
      return;
    }
    final opened = showAppContextMenu(
      context: source,
      press: press,
      sourceRadius: sourceRadius,
      previewFit: FluxContextMenuPreviewFit.content,
      previewBuilder: previewBuilder,
      onPreviewTap: onPreviewTap == null
          ? null
          : () {
              if (source.mounted) onPreviewTap!();
            },
      actions: [
        for (final action in actions)
          FluxContextMenuAction(
            label: action.label,
            icon: action.icon,
            destructive: action.destructive,
            onTap: () {
              if (source.mounted) action.onTap();
            },
          ),
      ],
    );
    if (opened || !press.secondary) return;
    await _showPointerMenu(source, press.position!, actions);
  }

  Future<void> _showPointerMenu(
    BuildContext source,
    Offset position,
    List<FluxContextMenuAction> actions,
  ) async {
    // 窄窗放不下并排预览时，普通右键菜单仍锚定在指针旁。
    final overlay = Navigator.of(source).overlay?.context.findRenderObject();
    if (overlay is! RenderBox || !overlay.hasSize) return;
    final anchor = overlay.globalToLocal(position);
    final selected = await showFluxMenu<FluxContextMenuAction>(
      context: source,
      position: RelativeRect.fromRect(
        anchor & Size.zero,
        Offset.zero & overlay.size,
      ),
      items: [
        for (final action in actions)
          FluxMenuItem(
            value: action,
            child: Builder(
              builder: (context) {
                final colors = FluxTheme.of(context).colors;
                final color = action.destructive
                    ? colors.danger
                    : colors.foreground;
                return Row(
                  spacing: 12,
                  children: [
                    if (action.icon != null)
                      IconTheme.merge(
                        data: IconThemeData(color: color, size: 20),
                        child: action.icon!,
                      ),
                    Expanded(
                      child: Text(action.label, style: TextStyle(color: color)),
                    ),
                  ],
                );
              },
            ),
          ),
      ],
    );
    if (source.mounted) selected?.onTap();
  }

  @override
  Widget build(BuildContext context) =>
      FluxContextMenuSource(onShowMenu: _open, child: child);
}

/// 在来源路由上独占返回和快捷键。没有可见来源时由调用方选择普通菜单。
bool showAppContextMenu({
  required BuildContext context,
  required WidgetBuilder previewBuilder,
  required List<FluxContextMenuAction> actions,
  FluxContextMenuPress press = const FluxContextMenuPress.longPress(),
  double sourceRadius = 0,
  FluxContextMenuPreviewFit previewFit = FluxContextMenuPreviewFit.source,
  VoidCallback? onPreviewTap,
  FluxContextMenuAccessoryBuilder? accessoryBuilder,
  double minPreviewWidth = 0,
  VoidCallback? onCancel,
}) {
  if (!context.mounted) return false;
  final route = ModalRoute.of(context);
  ProviderContainer? container;
  try {
    container = ProviderScope.containerOf(context, listen: false);
  } on StateError {
    // 独立视图没有快捷键宿主，仍保留焦点和返回手势。
  }
  final registry = container?.read(shortcutSurfaceRegistryProvider.notifier);
  return FluxContextMenu.show(
    context: context,
    previewBuilder: previewBuilder,
    actions: actions,
    press: press,
    sourceRadius: sourceRadius,
    previewFit: previewFit,
    onPreviewTap: onPreviewTap,
    accessoryBuilder: accessoryBuilder,
    minPreviewWidth: minPreviewWidth,
    onCancel: onCancel,
    onAttach: (menu) {
      final handler = PredictiveBackOverlayHandler(
        order: 40,
        isEnabled: () => menu.isEnabled,
        onStart: menu.startBack,
        onUpdate: menu.updateBack,
        onCancel: menu.cancelBack,
        onCommit: menu.dismiss,
      )..attach();
      // 挂载在浮层构建期间，帧末再向宿主登记快捷键。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!menu.isEnabled) return;
        registry?.register(
          owner: menu,
          id: ShortcutSurfaceIds.contextMenu,
          triggerAction: ShortcutAction.closeOverlay,
          kind: ShortcutSurfaceKind.overlay,
          repeatBehavior: ShortcutSurfaceRepeatBehavior.dedupe,
          blocksShortcuts: true,
          route: route,
          onClose: menu.dismiss,
        );
      });
      return () {
        handler.dispose();
        registry?.unregister(owner: menu);
      };
    },
  );
}
