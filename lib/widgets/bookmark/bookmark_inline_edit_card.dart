import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../utils/responsive.dart';

/// 桌面书签的改名入口。自绘卡片和普通卡片共用，编辑状态不进卡片缓存。
class BookmarkInlineEditCard extends StatefulWidget {
  const BookmarkInlineEditCard({
    super.key,
    required this.child,
    required this.editorBuilder,
  });

  final Widget child;
  final Widget Function(BuildContext context, VoidCallback close) editorBuilder;

  @override
  State<BookmarkInlineEditCard> createState() => _BookmarkInlineEditCardState();
}

class _BookmarkInlineEditCardState extends State<BookmarkInlineEditCard>
    with AutomaticKeepAliveClientMixin {
  bool _hovered = false;
  bool _focused = false;
  bool _editing = false;

  @override
  bool get wantKeepAlive => _editing;

  void _setEditing(bool editing) {
    setState(() => _editing = editing);
    updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    const width = Breakpoints.maxContentWidth;
    // 有侧边留白时使用卡片右侧的空位，窄窗时按钮浮在卡片内。
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: width + 88),
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: Focus(
            skipTraversal: true,
            onFocusChange: (value) => setState(() => _focused = value),
            onKeyEvent: (_, event) {
              if (!_editing &&
                  event is KeyDownEvent &&
                  event.logicalKey == LogicalKeyboardKey.f2) {
                _setEditing(true);
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: _editing
                ? SizedBox(
                    width: width,
                    child: widget.editorBuilder(
                      context,
                      () => _setEditing(false),
                    ),
                  )
                : Stack(
                    alignment: AlignmentDirectional.topEnd,
                    children: [
                      widget.child,
                      if (_hovered || _focused)
                        PositionedDirectional(
                          end: 4,
                          top: 4,
                          child: FluxIconButton(
                            label: context.l10n.bookmark_editName,
                            icon: AppIcon(AppIcons.compose, size: 18),
                            variant: FluxButtonVariant.tonal,
                            density: FluxDensity.compact,
                            onPressed: () => _setEditing(true),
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
