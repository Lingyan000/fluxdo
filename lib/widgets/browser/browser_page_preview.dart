import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../services/browser_navigation.dart';
import '../../services/browser_tabs.dart';

/// 横移整块内容而不改变网页尺寸。没有预览时，当前网页仍可跟手移动。
class BrowserPageSlide extends StatelessWidget {
  const BrowserPageSlide({
    super.key,
    required this.offset,
    required this.dragging,
    required this.neighbor,
    required this.incoming,
    required this.child,
  });
  final Animation<double> offset;
  final bool dragging;
  final BrowserTabSession? neighbor, incoming;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, bounds) => AnimatedBuilder(
      animation: offset,
      child: child,
      builder: (_, content) {
        final dx = dragging ? offset.value : 0.0;
        return ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              Transform.translate(offset: Offset(dx, 0), child: content),
              if (dragging && neighbor != null)
                Transform.translate(
                  offset: Offset(
                    dx + (dx < 0 ? bounds.maxWidth : -bounds.maxWidth),
                    0,
                  ),
                  child: IgnorePointer(
                    child: BrowserPagePreview(session: neighbor!),
                  ),
                ),
              if (incoming != null)
                IgnorePointer(child: BrowserPagePreview(session: incoming!)),
            ],
          ),
        );
      },
    ),
  );
}

/// 交互期间只移动预览，原生网页保持原来的布局尺寸。
class BrowserPagePreview extends StatelessWidget {
  const BrowserPagePreview({
    super.key,
    required this.session,
    this.showTitle = true,
  });
  final BrowserTabSession session;
  final bool showTitle;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final start = session.isStartPage;
    final icon = Icon(
      start ? Symbols.explore_rounded : Symbols.language_rounded,
      size: 40,
      color: context.emphasis.accent,
    );
    Widget placeholder() => ColoredBox(
      color: colors.surface,
      child: !showTitle
          ? Center(
              child: FittedBox(fit: BoxFit.scaleDown, child: icon),
            )
          : Center(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    icon,
                    const SizedBox(height: 16),
                    Flexible(
                      child: Text(
                        start
                            ? context.l10n.webview_startPage
                            : session.title.isEmpty
                            ? browserDisplayHost(session.url)
                            : session.title,
                        maxLines: 2,
                        style: Theme.of(context).textTheme.titleSmall,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
    if (start || session.preview == null) return placeholder();
    return ColoredBox(
      color: colors.surface,
      child: Image.memory(
        session.preview!,
        fit: BoxFit.fitWidth,
        alignment: Alignment.topCenter,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => placeholder(),
      ),
    );
  }
}
