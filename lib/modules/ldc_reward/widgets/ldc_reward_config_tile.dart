import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart' show TextInputAction;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/s.dart';
import '../../../pages/webview_page.dart';
import '../../../utils/dialog_utils.dart';
import '../../../services/toast_service.dart';
import '../providers/ldc_reward_provider.dart';
import '../../../theme/app_colors.dart';

/// LDC 打赏凭证配置卡片（元宇宙页面用）
class LdcRewardConfigTile extends ConsumerWidget {
  const LdcRewardConfigTile({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = FluxTheme.of(context);
    final credentialsAsync = ref.watch(ldcRewardCredentialsProvider);

    final isConfigured = credentialsAsync.value != null;

    if (embedded) {
      return FluxListRow(
        contentPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
        leading: AppIcon(
          AppIcons.tip,
          color: context.emphasis.accent,
        ),
        title: Text(context.l10n.reward_title),
        subtitle: Text(
          isConfigured
              ? context.l10n.reward_configured
              : context.l10n.reward_notConfigured,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        trailing: AppIcon(AppIcons.chevronRight, size: 20),
        onTap: () => _showConfigDialog(context, ref, isConfigured),
      );
    }

    return FluxCard(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerHigh,
      margin: EdgeInsets.zero,
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(24),
        side: BorderSide(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.2),
        ),
      ),
      child: FluxPressable(
        onTap: () => _showConfigDialog(context, ref, isConfigured),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(24),
        ),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Row(
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: ShapeDecoration(
                  color: theme.colorScheme.secondaryContainer,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: context.shapes.borderRadius(16),
                  ),
                ),
                child: AppIcon(
                  AppIcons.tip,
                  size: 32,
                  color: theme.colorScheme.onSecondaryContainer,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.l10n.reward_title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      isConfigured
                          ? context.l10n.reward_configured
                          : context.l10n.reward_notConfigured,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              AppIcon(
                isConfigured ? AppIcons.checkCircle : AppIcons.settings,
                color: isConfigured
                    ? context.appColors.green
                    : theme.colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showConfigDialog(
    BuildContext context,
    WidgetRef ref,
    bool isConfigured,
  ) {
    final clientIdController = TextEditingController();
    final clientSecretController = TextEditingController();
    final theme = FluxTheme.of(context);

    showAppDialog(
      context: context,
      onDisposed: () {
        clientIdController.dispose();
        clientSecretController.dispose();
      },
      builder: (ctx) => FluxAlertDialog(
        title: Text(context.l10n.reward_configDialogTitle),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.l10n.reward_configHint,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              GestureDetector(
                onTap: () => WebViewPage.open(
                  ctx,
                  'https://credit.linux.do/merchant',
                  title: context.l10n.reward_createApp,
                ),
                child: Text(
                  context.l10n.reward_goToCreateApp,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              FluxTextField(
                controller: clientIdController,
                textInputAction: TextInputAction.next,
                autocorrect: false,
                decoration: const FluxInputDecoration(
                  floatingLabelBehavior: FluxLabelBehavior.inside,
                  labelText: 'Client ID',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              FluxTextField(
                controller: clientSecretController,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const FluxInputDecoration(
                  floatingLabelBehavior: FluxLabelBehavior.inside,
                  labelText: 'Client Secret',
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
        actions: [
          FluxButton(
            onPressed: () async {
              final clientId = _sanitizeCredential(clientIdController.text);
              final clientSecret = _sanitizeCredential(
                clientSecretController.text,
              );
              if (clientId.isEmpty || clientSecret.isEmpty) {
                ToastService.showError(S.current.toast_credentialIncomplete);
                return;
              }
              try {
                await ref
                    .read(ldcRewardCredentialsProvider.notifier)
                    .save(clientId, clientSecret);
                if (!ctx.mounted) return;
                Navigator.pop(ctx);
                ToastService.showSuccess(S.current.toast_credentialSaved);
              } catch (error) {
                ToastService.showError(
                  S.current.common_operationFailed(error.toString()),
                );
              }
            },
            child: Text(context.l10n.common_save),
          ),
          if (isConfigured)
            FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: () async {
                try {
                  await ref.read(ldcRewardCredentialsProvider.notifier).clear();
                  if (!ctx.mounted) return;
                  Navigator.pop(ctx);
                  ToastService.showSuccess(S.current.toast_credentialCleared);
                } catch (error) {
                  ToastService.showError(
                    S.current.common_operationFailed(error.toString()),
                  );
                }
              },
              child: Text(
                context.l10n.reward_clearCredential,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          FluxDialogAction.cancel(
            child: FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: () => Navigator.pop(ctx),
              child: Text(context.l10n.common_cancel),
            ),
          ),
        ],
      ),
    );
  }
}

/// 清理凭证中的空白与零宽不可见字符。
/// 用户从网页 / IM 复制 Client ID / Secret 时常会混入：
///   - 普通空白（空格、Tab、换行）
///   - 零宽字符：U+200B / U+200C / U+200D（ZWSP / ZWNJ / ZWJ）
///   - U+FEFF（BOM / 零宽不换行空格）
/// 这些字符在 UI 上完全不可见，但会破坏 Basic Auth 签名导致 401。
String _sanitizeCredential(String input) {
  const invisibleCodes = <int>{0x200B, 0x200C, 0x200D, 0xFEFF};
  final buf = StringBuffer();
  for (final code in input.runes) {
    if (invisibleCodes.contains(code)) continue;
    final ch = String.fromCharCode(code);
    if (RegExp(r'\s').hasMatch(ch)) continue;
    buf.writeCharCode(code);
  }
  return buf.toString();
}
