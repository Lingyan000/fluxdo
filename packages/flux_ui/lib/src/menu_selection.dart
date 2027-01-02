import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'flux_glyph.dart';
import 'flux_theme.dart';

/// 图标与文字从起始侧排版，所有候选项在末端预留相同的勾选列。
class MenuSelectionLabel extends StatelessWidget {
  const MenuSelectionLabel({
    super.key,
    required this.checked,
    required this.enabled,
    required this.child,
  });

  final bool checked;
  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colors;
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            heightFactor: 1,
            child: child,
          ),
        ),
        const SizedBox(width: 12),
        SizedBox.square(
          dimension: 16,
          child: checked
              ? FluxGlyph(
                  FluxGlyphKind.check,
                  size: 16,
                  color: enabled ? colors.selectedForeground : colors.disabled,
                )
              : null,
        ),
      ],
    );
  }
}

/// 浮层定位在子树排版之后读取实际行高，避免按单行估算或打开后再跳动。
class MenuItemLayout extends SingleChildRenderObjectWidget {
  const MenuItemLayout({
    super.key,
    required this.onLayout,
    required super.child,
  });

  final ValueChanged<Size> onLayout;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderMenuItemLayout(onLayout);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderMenuItemLayout renderObject,
  ) {
    renderObject.onLayout = onLayout;
  }
}

class RenderMenuItemLayout extends RenderProxyBox {
  RenderMenuItemLayout(this.onLayout);

  ValueChanged<Size> onLayout;

  @override
  void performLayout() {
    super.performLayout();
    onLayout(size);
  }
}
