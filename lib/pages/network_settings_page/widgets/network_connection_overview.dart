import 'dart:math' as math;
import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:m3e_ui/m3e_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../theme/app_colors.dart';
import '../../../widgets/settings/settings_list_style.dart';
import '../../../widgets/settings/settings_section_header.dart';
import '../../../widgets/settings/settings_tiles.dart';
import 'network_status_banner.dart';

enum ConnectionPhase { running, warming, applying, fallback }

/// 列表和拓扑共用连接快照与操作，不发起探测或轮询。
class NetworkConnectionOverview extends StatefulWidget {
  const NetworkConnectionOverview({
    super.key,
    required this.phase,
    required this.engine,
    required this.dns,
    required this.outbound,
    required this.webViewOutbound,
    required this.compatibility,
    required this.webViewViaCore,
    required this.templateName,
    required this.templateDetail,
    required this.onTemplate,
    required this.onDns,
    required this.onProxy,
    required this.onCompatibility,
    required this.onRestart,
    this.webViewRouteLabel,
    this.proxyLabel,
    this.siteTunnelTile,
    this.highlightedNodeId,
    this.connectivitySummary,
    this.connectivityFailed = false,
  });

  final ConnectionPhase phase;
  final String? connectivitySummary;
  final bool connectivityFailed;
  final String engine, dns, outbound, webViewOutbound;
  final String? webViewRouteLabel;
  final String? proxyLabel;
  final Widget? siteTunnelTile;

  /// 全局搜索命中某个具体配置块（`dns` / `webview` / `core` / `outbound`）时短暂高亮对应节点。
  final String? highlightedNodeId;
  final String templateName, templateDetail;
  final bool compatibility, webViewViaCore;
  final VoidCallback onTemplate, onDns, onProxy, onCompatibility;
  final FutureOr<void> Function() onRestart;

  @override
  State<NetworkConnectionOverview> createState() =>
      _NetworkConnectionOverviewState();
}

class _NetworkConnectionOverviewState extends State<NetworkConnectionOverview>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );
  bool _started = false;
  bool? _showGraph;
  bool _restarting = false;
  String? _activeHighlightNode;
  Timer? _highlightTimer;

  @override
  void initState() {
    super.initState();
    _scheduleNodeHighlight(widget.highlightedNodeId);
  }

  void _scheduleNodeHighlight(String? nodeId) {
    _highlightTimer?.cancel();
    _activeHighlightNode = nodeId;
    if (nodeId != null) {
      _highlightTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _activeHighlightNode = null);
      });
    }
  }

  Future<void> _restart() async {
    if (_restarting || widget.phase == ConnectionPhase.applying) return;
    setState(() => _restarting = true);
    try {
      await widget.onRestart();
    } finally {
      if (mounted) setState(() => _restarting = false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if ((MediaQuery.disableAnimationsOf(context) ||
            MediaQuery.reduceMotionOf(context)) ||
        !TickerMode.valuesOf(context).enabled) {
      _motion.value = 1;
    } else if (!_started) {
      _started = true;
      _motion.forward();
    }
  }

  @override
  void didUpdateWidget(NetworkConnectionOverview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.highlightedNodeId != widget.highlightedNodeId) {
      if (widget.highlightedNodeId != null) _showGraph = true;
      _scheduleNodeHighlight(widget.highlightedNodeId);
    }
    if ((oldWidget.phase != widget.phase ||
            oldWidget.compatibility != widget.compatibility ||
            oldWidget.webViewViaCore != widget.webViewViaCore ||
            oldWidget.webViewRouteLabel != widget.webViewRouteLabel ||
            oldWidget.dns != widget.dns ||
            oldWidget.outbound != widget.outbound) &&
        !(MediaQuery.disableAnimationsOf(context) ||
            MediaQuery.reduceMotionOf(context)) &&
        TickerMode.valuesOf(context).enabled) {
      _motion.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    // 设置列表优先展示可直接操作的条目，定位拓扑节点时保留原有高亮视图。
    final scope = SettingsListScope.maybeOf(context);
    final graph =
        _showGraph ?? (widget.highlightedNodeId != null || scope == null);
    final l = Translations.of(context);
    final applying = _restarting || widget.phase == ConnectionPhase.applying;
    final fallback = widget.phase == ConnectionPhase.fallback;
    final title = switch (widget.phase) {
      ConnectionPhase.running => l.networkStatus_running,
      ConnectionPhase.warming => l.networkStatus_warming,
      ConnectionPhase.applying => l.networkStatus_applying,
      ConnectionPhase.fallback => l.networkStatus_backup,
    };
    final accent = fallback ? c.error : c.primary;
    final scale = math.max(
      1.0,
      MediaQuery.textScalerOf(context).scale(14) / 14,
    );
    final restartButton = IconButton.filledTonal(
      tooltip: l.networkStatus_restart,
      onPressed: applying ? null : _restart,
      icon:
          applying &&
              !(MediaQuery.disableAnimationsOf(context) ||
                  MediaQuery.reduceMotionOf(context))
          ? const SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : AppIcon(AppIcons.reload, size: 20),
    );
    final webViewLabel =
        widget.webViewRouteLabel ??
        (widget.compatibility
            ? (widget.webViewViaCore
                  ? l.networkStatus_webViewViaCore
                  : l.networkStatus_systemNetwork)
            : l.networkMap_bypassed);
    if (!graph) {
      final failed = widget.connectivityFailed;
      final detailed = scope?.showDescriptions ?? true;
      // 备用连接始终走系统 DNS，WebView 仍可能单独使用核心的 DoH。
      final routeDns = fallback ? l.networkStatus_dnsSystem : widget.dns;
      Color? tileHighlight(String id) => _activeHighlightNode == id
          ? c.primaryContainer.withValues(alpha: 0.45)
          : null;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          NetworkStatusBanner(
            title: _restarting ? l.networkMap_restarting : title,
            dotColor: applying || widget.phase == ConnectionPhase.warming
                ? context.emphasis.accent
                : fallback
                ? c.error
                : context.appColors.green,
            summary: applying ? null : '$routeDns · ${widget.outbound}',
            connectivity: !applying && (failed || detailed)
                ? widget.connectivitySummary
                : null,
            failed: failed,
            onTap: applying ? null : () => setState(() => _showGraph = true),
          ),
          const SizedBox(height: 18),
          SettingsSectionHeader(
            title: l.networkSettings_connectionGroup,
            icon: AppIcons.network,
            fontWeight: FontWeight.w600,
            trailing: (failed || fallback) ? restartButton : null,
          ),
          const SizedBox(height: 8),
          SegmentedCardGroup(
            gap: 2,
            children: [
              if (applying)
                SizedBox(
                  height: (scope == null ? 288 : 168) * scale,
                  child: Center(child: Text(l.networkStatus_updatingRoutes)),
                )
              else ...[
                SettingsActionTile(
                  tileColor: tileHighlight('dns'),
                  title: l.networkSettings_dnsTitle,
                  value: widget.dns,
                  description: l.networkStatus_dnsScope,
                  onTap: widget.onDns,
                ),
                SettingsActionTile(
                  tileColor: tileHighlight('outbound'),
                  title: l.networkStatus_proxyApp,
                  value: widget.proxyLabel ?? widget.outbound,
                  description: fallback
                      ? l.networkStatus_fallbackScope
                      : l.networkSettings_proxyHint,
                  onTap: widget.onProxy,
                ),
                widget.siteTunnelTile ??
                    SettingsActionTile(
                      tileColor: tileHighlight('webview'),
                      title: 'WebView',
                      value: webViewLabel,
                      description: l.networkStatus_splitNote,
                      onTap: widget.onCompatibility,
                    ),
                // 独立展示时没有下方的高级设置组，保留模板入口。
                if (scope == null)
                  SettingsActionTile(
                    tileColor: tileHighlight('core'),
                    title: l.networkStatus_template,
                    value: widget.templateName,
                    description: l.fingerprintPreset_scope,
                    onTap: widget.onTemplate,
                  ),
              ],
            ],
          ),
        ],
      );
    }
    final header = Row(
      children: [
        Expanded(
          child: Semantics(
            liveRegion: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    NetworkStatusDot(color: accent),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        _restarting ? l.networkMap_restarting : title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                if (!applying && widget.connectivitySummary != null) ...[
                  const SizedBox(height: 3),
                  Padding(
                    padding: const EdgeInsets.only(left: 15),
                    child: Text(
                      widget.connectivitySummary!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: widget.connectivityFailed
                            ? c.error
                            : c.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        IconButton(
          tooltip: l.networkMap_showList,
          onPressed: applying ? null : () => setState(() => _showGraph = false),
          icon: AppIcon(AppIcons.cards, size: 20),
        ),
        restartButton,
      ],
    );
    final graphHeight = 312 * scale;
    final coreHighlighted = _activeHighlightNode == 'core';
    return SegmentedCardGroup(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(
            children: [
              header,
              const SizedBox(height: 10),
              if (applying)
                SizedBox(
                  height: graphHeight,
                  child: Center(child: Text(l.networkStatus_updatingRoutes)),
                )
              else
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: SizedBox(
                      height: graphHeight,
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final w = constraints.maxWidth;
                          final h = constraints.maxHeight;
                          Widget node(
                            double x,
                            double y,
                            double width,
                            double height,
                            Widget child,
                          ) => Positioned(
                            left: w * x - width / 2,
                            top: h * y - height / 2,
                            width: width,
                            height: height,
                            child: child,
                          );
                          return Stack(
                            children: [
                              Positioned.fill(
                                child: RepaintBoundary(
                                  child: CustomPaint(
                                    painter: _ConfigurationPainter(
                                      motion: _motion,
                                      color: accent,
                                      surface: c.surfaceContainerLow,
                                      webViewViaCore: widget.webViewViaCore,
                                    ),
                                  ),
                                ),
                              ),
                              node(
                                .24,
                                .16,
                                w * .46,
                                98 * scale,
                                _Control(
                                  id: 'dns',
                                  icon: AppIcons.storage,
                                  title: 'DNS / ECH',
                                  value: widget.dns,
                                  detail: l.networkStatus_dnsScope,
                                  color: c.secondary,
                                  highlighted: _activeHighlightNode == 'dns',
                                  onTap: widget.onDns,
                                ),
                              ),
                              node(
                                .76,
                                .16,
                                w * .46,
                                98 * scale,
                                _Control(
                                  id: 'webview',
                                  icon: AppIcons.webView,
                                  title: 'WebView',
                                  value: webViewLabel,
                                  detail: l.networkStatus_splitNote,
                                  color:
                                      (widget.compatibility ||
                                          widget.webViewViaCore)
                                      ? c.tertiary
                                      : c.onSurfaceVariant,
                                  highlighted:
                                      _activeHighlightNode == 'webview',
                                  onTap: widget.onCompatibility,
                                ),
                              ),
                              node(
                                .5,
                                .55,
                                w * .72,
                                126 * scale,
                                Tooltip(
                                  message: widget.templateDetail,
                                  child: Semantics(
                                    button: true,
                                    label:
                                        '${l.network_adapterCore}，${widget.templateName}',
                                    onTap: widget.onTemplate,
                                    excludeSemantics: true,
                                    child: Material(
                                      color: coreHighlighted
                                          ? c.primaryContainer.withValues(
                                              alpha: 0.35,
                                            )
                                          : Colors.transparent,
                                      shape: RoundedSuperellipseBorder(
                                        borderRadius: BorderRadius.all(
                                          context.shapes.radius(24),
                                        ),
                                        side: coreHighlighted
                                            ? BorderSide(
                                                color: c.primary,
                                                width: 1.5,
                                              )
                                            : BorderSide.none,
                                      ),
                                      clipBehavior: Clip.antiAlias,
                                      child: InkWell(
                                        key: const ValueKey('network-map-core'),
                                        onTap: widget.onTemplate,
                                        customBorder: RoundedSuperellipseBorder(
                                          borderRadius: BorderRadius.all(
                                            context.shapes.radius(24),
                                          ),
                                        ),
                                        child: Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            Container(
                                              width: 54,
                                              height: 54,
                                              decoration: ShapeDecoration(
                                                color: c.primaryContainer,
                                                shape:
                                                    RoundedSuperellipseBorder(
                                                      borderRadius:
                                                          BorderRadius.all(
                                                            context.shapes
                                                                .radius(18),
                                                          ),
                                                    ),
                                              ),
                                              child: AppIcon(
                                                AppIcons.nodes,
                                                size: 28,
                                                color: c.onPrimaryContainer,
                                              ),
                                            ),
                                            const SizedBox(height: 6),
                                            Text(
                                              fallback
                                                  ? widget.engine
                                                  : l.network_adapterCore,
                                              maxLines: 2,
                                              textAlign: TextAlign.center,
                                              style: theme.textTheme.titleSmall
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                            ),
                                            const SizedBox(height: 4),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 9,
                                                    vertical: 3,
                                                  ),
                                              decoration: ShapeDecoration(
                                                color: c.surfaceContainerHighest
                                                    .withValues(alpha: 0.55),
                                                shape:
                                                    RoundedSuperellipseBorder(
                                                      borderRadius: context
                                                          .shapes
                                                          .borderRadius(10),
                                                    ),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                mainAxisAlignment:
                                                    MainAxisAlignment.center,
                                                children: [
                                                  AppIcon(
                                                    AppIcons.fingerprint,
                                                    size: 13,
                                                    color: c.onSurfaceVariant,
                                                  ),
                                                  const SizedBox(width: 4),
                                                  Flexible(
                                                    child: Text(
                                                      widget.templateName,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      textAlign:
                                                          TextAlign.center,
                                                      style: theme
                                                          .textTheme
                                                          .labelSmall
                                                          ?.copyWith(
                                                            color: c
                                                                .onSurfaceVariant,
                                                          ),
                                                    ),
                                                  ),
                                                  const SizedBox(width: 2),
                                                  AppIcon(
                                                    AppIcons.chevronRight,
                                                    size: 13,
                                                    color: c.onSurfaceVariant,
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              node(
                                .5,
                                .90,
                                w * .86,
                                58 * scale,
                                _Control(
                                  id: 'outbound',
                                  icon: AppIcons.network,
                                  title: l.networkMap_outbound,
                                  value: widget.outbound,
                                  detail: fallback
                                      ? '${l.networkStatus_fallbackScope}\nWebView: ${widget.webViewOutbound}'
                                      : l.networkStatus_routeNote,
                                  color: accent,
                                  highlighted:
                                      _activeHighlightNode == 'outbound',
                                  onTap: widget.onProxy,
                                  horizontal: true,
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Control extends StatelessWidget {
  const _Control({
    required this.id,
    required this.icon,
    required this.title,
    required this.value,
    required this.detail,
    required this.color,
    required this.onTap,
    this.horizontal = false,
    this.highlighted = false,
  });
  final String id, title, value, detail;
  final AppIconSpec icon;
  final Color color;
  final VoidCallback onTap;
  final bool horizontal;
  final bool highlighted;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    final text = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelMedium?.copyWith(
            color: c.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
    return Tooltip(
      message: '$title · $value\n$detail',
      child: Semantics(
        button: true,
        label: '$title，$value',
        onTap: onTap,
        excludeSemantics: true,
        child: Material(
          color: highlighted
              ? Color.alphaBlend(
                  c.primaryContainer.withValues(alpha: .55),
                  c.surfaceContainerLow,
                )
              : Color.alphaBlend(
                  color.withValues(alpha: .06),
                  c.surfaceContainerLow,
                ),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.all(context.shapes.radius(20)),
            side: highlighted
                ? BorderSide(color: c.primary, width: 1.5)
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('network-map-$id'),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: horizontal
                  ? Row(
                      children: [
                        AppIcon(icon, size: 20, color: color),
                        const SizedBox(width: 12),
                        Expanded(child: text),
                        AppIcon(
                          AppIcons.chevronRight,
                          size: 18,
                          color: c.onSurfaceVariant,
                        ),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          children: [
                            AppIcon(icon, size: 19, color: color),
                            const Spacer(),
                            AppIcon(
                              AppIcons.chevronRight,
                              size: 16,
                              color: c.onSurfaceVariant,
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Flexible(child: text),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 表达配置关联；WebView 经核心时用实线连接，未经核心时用虚线表示旁路。
class _ConfigurationPainter extends CustomPainter {
  _ConfigurationPainter({
    required this.motion,
    required this.color,
    required this.surface,
    required this.webViewViaCore,
  }) : super(repaint: motion);
  final Animation<double> motion;
  final Color color, surface;
  final bool webViewViaCore;
  @override
  void paint(Canvas canvas, Size size) {
    Offset p(double x, double y) => Offset(size.width * x, size.height * y);
    final center = p(.5, .49);
    final radius = math.min(size.width * .22, 68.0);
    final wash = Paint()
      ..shader = RadialGradient(
        colors: [color.withValues(alpha: .08), color.withValues(alpha: 0)],
      ).createShader(Rect.fromCircle(center: center, radius: radius * 1.45));
    canvas.drawCircle(center, radius * 1.45, wash);
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = color.withValues(alpha: .13);
    canvas.drawCircle(center, radius, pen);
    canvas.drawCircle(
      center,
      radius + 9,
      pen..color = color.withValues(alpha: .055),
    );
    final alpha = .18 + .12 * (1 - motion.value);
    pen
      ..color = color.withValues(alpha: alpha)
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;

    Path branch(double x) => Path()
      ..moveTo(p(x, .27).dx, p(x, .27).dy)
      ..cubicTo(
        p(x, .35).dx,
        p(x, .35).dy,
        p(.5, .34).dx,
        p(.5, .34).dy,
        p(.5, .40).dx,
        p(.5, .40).dy,
      );

    // DNS / ECH -> 核心：始终实线
    canvas.drawPath(branch(.24), pen);

    // WebView -> 核心：经核心时实线，跟随系统时虚线表示旁路
    final webPath = branch(.76);
    if (webViewViaCore) {
      canvas.drawPath(webPath, pen);
    } else {
      final dashedPen = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..strokeCap = StrokeCap.round
        ..color = color.withValues(alpha: alpha * 0.55);
      for (final metric in webPath.computeMetrics()) {
        const dash = 4.0;
        const gap = 4.0;
        var dist = 0.0;
        while (dist < metric.length) {
          final end = math.min(dist + dash, metric.length);
          canvas.drawPath(metric.extractPath(dist, end), dashedPen);
          dist += dash + gap;
        }
      }
    }
    canvas.drawLine(p(.5, .75), p(.5, .80), pen);
  }

  @override
  bool shouldRepaint(_ConfigurationPainter old) =>
      old.color != color ||
      old.surface != surface ||
      old.webViewViaCore != webViewViaCore;
}
