import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/s.dart';
import '../services/diagram_renderer.dart';
import '../theme/app_colors.dart';
import '../widgets/content/diagram_view.dart';
import 'image_viewer_page.dart';

/// 矢量查看时直接缩放画布。需要保存或分享时，按需从同一场景生成本地 PNG。
class MermaidViewerPage extends StatelessWidget {
  const MermaidViewerPage({super.key, required this.source});

  final String source;

  static void open(BuildContext context, String source) {
    Navigator.push(
      context,
      InteractionPageRoute(builder: (_) => MermaidViewerPage(source: source)),
    );
  }

  static void openImage(BuildContext context, MermaidFrame frame) {
    final background = context.appColors.codeBackground;
    ImageViewerPage.openWithLoader(
      context,
      loadImage: () => frame.toPng(background),
      evictOnClose: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget page(Widget body, {MermaidFrame? frame}) => Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.codeBlock_chart),
        actions: [
          IconButton(
            icon: const Icon(Symbols.image_rounded),
            tooltip: context.l10n.common_view,
            onPressed: frame == null ? null : () => openImage(context, frame),
          ),
        ],
      ),
      body: ColoredBox(
        color: context.appColors.codeBackground,
        child: SizedBox.expand(child: body),
      ),
    );

    return DiagramView(
      source: source,
      loading: page(const Center(child: LoadingSpinner())),
      errorBuilder: (error, retry) => page(
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Symbols.error_rounded,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(height: 12),
              Text(context.l10n.codeBlock_chartLoadFailed),
              if (error.isNotEmpty) Text(error),
              TextButton.icon(
                onPressed: retry,
                icon: const Icon(Symbols.refresh_rounded, size: 16),
                label: Text(context.l10n.common_retry),
              ),
            ],
          ),
        ),
      ),
      builder: (frame) => page(
        InteractiveViewer(maxScale: 16, child: DiagramCanvas(frame)),
        frame: frame as MermaidFrame,
      ),
    );
  }
}
