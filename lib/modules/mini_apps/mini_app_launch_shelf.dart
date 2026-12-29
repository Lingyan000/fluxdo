import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../utils/platform_utils.dart';
import '../../widgets/common/fading_edge_scroll_view.dart';
import 'mini_app.dart';
import 'mini_app_icon.dart';

/// 按可用宽度排满一行快捷入口，更多应用向后滚动。
class MiniAppRecentSection extends StatelessWidget {
  const MiniAppRecentSection({
    super.key,
    required this.apps,
    required this.onOpen,
    required this.onInfo,
    this.openingId,
  });
  final List<MiniApp> apps;
  final ValueChanged<MiniApp> onOpen, onInfo;
  final String? openingId;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final scale = MediaQuery.textScalerOf(context);
    final label = theme.textTheme.labelMedium!;
    final fontSize = label.fontSize!;
    final scaledSize = scale.scale(fontSize);
    return Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
            child: Text(
              context.l10n.miniApp_recent,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          SizedBox(
            height: 68 + (scaledSize * (label.height ?? 1.5)).ceilToDouble(),
            child: LayoutBuilder(
              builder: (context, constraints) {
                const inset = 12.0;
                final width = constraints.maxWidth - inset * 2;
                final minWidth = 80 * (scaledSize / fontSize).clamp(1.0, 1.5);
                // 宽屏适当拉开间距，给名称留出空间。
                final count = (width / minWidth).floor().clamp(1, 8);
                return FadingEdgeScrollView(
                  fadeLeft: true,
                  fadePixels: 20,
                  child: ListView.builder(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: inset),
                    itemExtent: width / count,
                    itemCount: apps.length,
                    itemBuilder: (context, index) {
                      final app = apps[index];
                      return FluxPressable(
                        key: ValueKey('mini-app-recent-${app.id}'),
                        borderRadius: context.shapes.borderRadius(16),
                        onTap: openingId == null ? () => onOpen(app) : null,
                        onSecondaryTap: openingId == null
                            ? () => onInfo(app)
                            : null,
                        onLongPress:
                            openingId != null || PlatformUtils.isDesktop
                            ? null
                            : () => onInfo(app),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Stack(
                                alignment: Alignment.center,
                                children: [
                                  MiniAppIcon(app, size: 48),
                                  if (openingId == app.id)
                                    const FluxSpinner(size: 24),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Text(
                                app.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: label,
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
