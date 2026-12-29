import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 概览和拓扑共用状态标记，概览在圆点外加一圈淡色。
class NetworkStatusDot extends StatelessWidget {
  const NetworkStatusDot({super.key, required this.color, this.halo = false});

  final Color color;
  final bool halo;

  @override
  Widget build(BuildContext context) => Container(
    width: halo ? 9 : 7,
    height: halo ? 9 : 7,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: color,
      boxShadow: [
        if (halo)
          BoxShadow(color: color.withValues(alpha: .14), spreadRadius: 4),
      ],
    ),
  );
}

/// 常态只显示状态和详情入口。备用路径与连接失败单独提示，操作可换行。
class NetworkStatusBanner extends StatelessWidget {
  const NetworkStatusBanner({
    super.key,
    required this.title,
    required this.summary,
    required this.dotColor,
    required this.connectivity,
    required this.failed,
    required this.actions,
  });

  final String title;
  final String? summary;
  final Color dotColor;
  final String? connectivity;
  final bool failed;
  final Widget actions;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: FluxSpacing.medium),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Semantics(
                liveRegion: true,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    NetworkStatusDot(color: dotColor, halo: true),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(title, style: theme.textTheme.titleSmall),
                    ),
                  ],
                ),
              ),
              actions,
            ],
          ),
          if (summary != null)
            Text(
              summary!,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colors.secondary,
              ),
            ),
          if (failed && connectivity != null)
            Semantics(
              liveRegion: true,
              child: Text(
                connectivity!,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
