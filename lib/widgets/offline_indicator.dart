import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/s.dart';
import '../providers/connectivity_provider.dart';
import '../services/connectivity_service.dart';

/// 离线提示条（占位式，放在列表上方，内容自然下移）
///
/// 仅负责 UI 显示，Toast 通知由 main.dart 全局处理
class OfflineIndicator extends ConsumerWidget {
  const OfflineIndicator({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final connAsync = ref.watch(isConnectedProvider);
    // 初始状态（无数据）视为已连接
    final isConnected = connAsync.value ?? true;

    final theme = FluxTheme.of(context);
    final colorScheme = theme.colorScheme;

    return AnimatedSize(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: isConnected
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                children: [
                  AppIcon(
                    AppIcons.wifiOff,
                    size: 14,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    context.l10n.common_networkDisconnected,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const Spacer(),
                  SizedBox(
                    width: 28,
                    height: 28,
                    child: FluxIconButton(
                      onPressed: () => ConnectivityService().check(),
                      padding: EdgeInsets.zero,
                      iconSize: 16,
                      style: FluxButtonStyle.fixed(
                        target: FluxDensity.compact,
                      ),
                      icon: AppIcon(
                        AppIcons.reload,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}
