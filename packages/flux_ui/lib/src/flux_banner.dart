import 'package:flutter/widgets.dart';

import 'flux_surface.dart';
import 'flux_theme.dart';

/// 保留到用户完成操作的页内消息。窄屏优先让出正文宽度，按钮可换行。
class FluxBanner extends StatelessWidget {
  const FluxBanner({super.key, required this.content, required this.actions});
  final Widget content;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Semantics(
      container: true,
      liveRegion: true,
      child: FluxSurface(
        color: theme.colors.panel,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 12, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DefaultTextStyle(style: theme.text.body, child: content),
              if (actions.isNotEmpty) ...[
                const SizedBox(height: 4),
                OverflowBar(
                  alignment: MainAxisAlignment.end,
                  overflowAlignment: OverflowBarAlignment.end,
                  spacing: 8,
                  children: actions,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
