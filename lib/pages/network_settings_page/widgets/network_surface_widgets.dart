import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../l10n/s.dart';
import '../../../services/network/core/net_core_service.dart';
import '../../../services/network/doh/network_settings_service.dart';
import '../../../services/network/webview/webview_adapter_settings_service.dart';
import '../../../utils/dialog_utils.dart';

enum NetworkTone { neutral, primary, success, warning, error }

/// 网络中心统一 M3 Tonal 卡片容器：
/// 遵循项目 `cardTheme / surfaceContainerLow` 与 `FluxListGroupStyle`，
/// 常规状态不画生硬外框，仅在描边主题或告警态下叠加柔和细线。
class NetworkSurfaceCard extends StatelessWidget {
  const NetworkSurfaceCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.tone = NetworkTone.neutral,
    this.radius = 20,
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final NetworkTone tone;
  final double radius;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final cardStyle = FluxListGroupStyle.of(context);
    final defaultBg =
        theme.cardTheme.color ?? colors.surfaceContainerLow;
    final baseSurface = PageBackgroundScope.contentColor(context, defaultBg);

    final Color background = switch (tone) {
      NetworkTone.error => Color.alphaBlend(
        colors.errorContainer.withValues(alpha: 0.34),
        baseSurface,
      ),
      NetworkTone.warning => Color.alphaBlend(
        colors.tertiaryContainer.withValues(alpha: 0.28),
        baseSurface,
      ),
      NetworkTone.primary => Color.alphaBlend(
        colors.primaryContainer.withValues(alpha: 0.24),
        baseSurface,
      ),
      NetworkTone.success || NetworkTone.neutral => baseSurface,
    };

    final BorderSide side = switch (tone) {
      NetworkTone.error => BorderSide(
        color: colors.error.withValues(alpha: 0.28),
      ),
      NetworkTone.warning => BorderSide(
        color: colors.tertiary.withValues(alpha: 0.28),
      ),
      _ when cardStyle.mode == FluxListMode.outlined => BorderSide(
        color: colors.outlineVariant.withValues(alpha: 0.45),
      ),
      _ => BorderSide.none,
    };

    final shape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(radius),
      side: side,
    );

    final body = Padding(padding: padding, child: child);
    return FluxSurface(
      color: background,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: onTap == null
          ? body
          : FluxPressable(shape: shape, onTap: onTap, child: body),
    );
  }
}

/// 卡片内嵌套子面：使用比卡片更柔和的一级 tonal 底色，零硬边框。
class NetworkInsetPanel extends StatelessWidget {
  const NetworkInsetPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(12),
    this.radius = 14,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colorScheme;
    return Container(
      padding: padding,
      decoration: ShapeDecoration(
        color: colors.surface.withValues(alpha: 0.65),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(radius),
        ),
      ),
      child: child,
    );
  }
}

/// 卡片标题栏左侧图标底座（柔和 tonal 色块，无边框）。
class NetworkIconBadge extends StatelessWidget {
  const NetworkIconBadge({
    super.key,
    required this.icon,
    this.tone = NetworkTone.primary,
    this.size = 32,
  });

  final AppIconSpec icon;
  final NetworkTone tone;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colorScheme;
    final (Color fg, Color bg) = switch (tone) {
      NetworkTone.error => (
        colors.error,
        colors.errorContainer.withValues(alpha: 0.72),
      ),
      NetworkTone.warning => (
        colors.tertiary,
        colors.tertiaryContainer.withValues(alpha: 0.72),
      ),
      NetworkTone.success => (
        colors.primary,
        colors.primaryContainer.withValues(alpha: 0.72),
      ),
      NetworkTone.primary => (
        context.emphasis.selected,
        colors.primaryContainer.withValues(alpha: 0.48),
      ),
      NetworkTone.neutral => (
        colors.onSurfaceVariant,
        colors.surfaceContainerHighest.withValues(alpha: 0.65),
      ),
    };

    return Container(
      width: size,
      height: size,
      decoration: ShapeDecoration(
        color: bg,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(10),
        ),
      ),
      child: AppIcon(icon, size: size * 0.54, color: fg),
    );
  }
}

/// 轻量紧凑操作按钮（替代臃肿的默认 OutlinedButton 排排坐）。
class NetworkCompactAction extends StatelessWidget {
  const NetworkCompactAction({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.primary = false,
    this.danger = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final AppIconSpec? icon;
  final bool primary;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final disabled = onPressed == null;

    final Color bg;
    final Color fg;
    if (disabled) {
      bg = colors.onSurface.withValues(alpha: 0.06);
      fg = colors.onSurface.withValues(alpha: 0.38);
    } else if (primary) {
      bg = colors.primary;
      fg = colors.onPrimary;
    } else if (danger) {
      bg = colors.errorContainer.withValues(alpha: 0.75);
      fg = colors.error;
    } else {
      bg = colors.surfaceContainerHighest.withValues(alpha: 0.72);
      fg = colors.onSurface;
    }

    final shape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(10),
    );

    return FluxSurface(
      color: bg,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: FluxPressable(
        shape: shape,
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon case final icon?) ...[
                AppIcon(icon, size: 15, color: fg),
                const SizedBox(width: 5),
              ],
              Text(
                label,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: fg,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 无硬边框的统一筛选胶囊（用于连接页与日志页）。
class NetworkFilterPill extends StatelessWidget {
  const NetworkFilterPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final shape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(10),
    );

    return FluxSurface(
      color: selected
          ? colors.primaryContainer
          : colors.surfaceContainerLow,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: FluxPressable(
        shape: shape,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: selected
                  ? colors.onPrimaryContainer
                  : colors.onSurfaceVariant,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

/// 状态胶囊徽章。
class NetworkStatusPill extends StatelessWidget {
  const NetworkStatusPill({
    super.key,
    required this.label,
    this.tone = NetworkTone.success,
    this.showDot = true,
  });

  final String label;
  final NetworkTone tone;
  final bool showDot;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final (Color fg, Color bg) = switch (tone) {
      NetworkTone.error => (
        colors.error,
        colors.errorContainer.withValues(alpha: 0.72),
      ),
      NetworkTone.warning => (
        colors.tertiary,
        colors.tertiaryContainer.withValues(alpha: 0.72),
      ),
      NetworkTone.primary || NetworkTone.success => (
        colors.primary,
        colors.primaryContainer.withValues(alpha: 0.72),
      ),
      NetworkTone.neutral => (
        colors.onSurfaceVariant,
        colors.surfaceContainerHighest.withValues(alpha: 0.65),
      ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: ShapeDecoration(
        color: bg,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(10),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDot) ...[
            Container(
              width: 6,
              height: 6,
              decoration: ShapeDecoration(
                color: fg,
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(3),
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: fg,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// 解析当前 WebView 真实出站路径文案，供概览、连接与诊断快照共用。
String resolveWebViewRouteLabel(BuildContext context) {
  final l10n = context.l10n;
  final status = NetCoreService.instance.status;
  final service = NetworkSettingsService.instance;
  final webview = WebViewAdapterSettingsService.instance;
  final viaCore =
      status.running &&
      (status.webViewMitm || service.webViewSiteTunnelActive);
  if (webview.effectiveEnabled) {
    return viaCore
        ? l10n.networkStatus_webViewCompatViaCore
        : l10n.networkStatus_webViewCompatSystem;
  }
  if (status.running && status.webViewMitm) {
    return l10n.networkStatus_webViewAllViaCore;
  }
  if (status.running && service.webViewSiteTunnelActive) {
    return l10n.networkStatus_webViewSiteTunnel;
  }
  return l10n.networkStatus_systemNetwork;
}

/// 统一的二级配置弹层（小屏底部弹层，宽屏居中对话框）。
Future<void> showNetworkDetailSheet(
  BuildContext context, {
  required String title,
  required Widget child,
}) async {
  Widget buildBody(BuildContext dialogContext) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(
                    title,
                    style: FluxTheme.of(dialogContext).textTheme.titleMedium,
                  ),
                ),
              ),
              FluxIconButton(
                label: dialogContext.l10n.common_close,
                onPressed: () => Navigator.pop(dialogContext),
                icon: AppIcon(AppIcons.close),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Flexible(child: SingleChildScrollView(child: child)),
        ],
      ),
    ),
  );

  if (MediaQuery.sizeOf(context).width < 600) {
    await showAppBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      builder: buildBody,
    );
  } else {
    await showAppDialog<void>(
      context: context,
      builder: (dialogContext) => FluxDialog(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 520,
            maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.85,
          ),
          child: buildBody(dialogContext),
        ),
      ),
    );
  }
}
