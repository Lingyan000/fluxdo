import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/s.dart';
import '../../../widgets/settings/settings_tiles.dart';
import '../../../providers/preferences_provider.dart';
import '../../../services/cf_auto_tap/cf_native_click.dart';
import '../../../services/cf_challenge_service.dart';
import '../../../services/toast_service.dart';

import 'package:m3e_ui/m3e_ui.dart';

/// Cloudflare 验证独立卡片：自动验证开关 +（Android）自动点击勾选框开关 + 立即验证入口
class CfVerifyCard extends ConsumerWidget {
  const CfVerifyCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final autoEnabled = ref.watch(
      preferencesProvider.select((p) => p.autoCfChallenge),
    );
    final autoTapEnabled = ref.watch(
      preferencesProvider.select((p) => p.autoTapCfCheckbox),
    );

    return SegmentedCardGroup(
      children: [
        SettingsSwitchTile(
          title: context.l10n.cfVerify_autoTitle,
          description: context.l10n.cfVerify_autoDesc,
          value: autoEnabled,
          onChanged: (value) =>
              ref.read(preferencesProvider.notifier).setAutoCfChallenge(value),
        ),
        if (CfAutoTap.isSupported)
          SettingsSwitchTile(
            title: context.l10n.cfVerify_autoTapTitle,
            description: context.l10n.cfVerify_autoTapDesc,
            compactDescription: context.l10n.cfVerify_autoTapDesc,
            value: autoTapEnabled,
            onChanged: (value) => ref
                .read(preferencesProvider.notifier)
                .setAutoTapCfCheckbox(value),
          ),
        SettingsActionTile(
          title: context.l10n.cfVerify_title,
          description: context.l10n.error_securityChallenge,
          onTap: () => _showManualVerify(context),
        ),
      ],
    );
  }

  Future<void> _showManualVerify(BuildContext context) async {
    final result = await CfChallengeService().verifyPage(
      context: context,
      userInitiated: true,
    );

    if (!context.mounted) return;

    if (result?.stage == CfVerificationStage.noChallengeObserved) {
      ToastService.showInfo(S.current.cf_noChallengeTitle);
    } else if (result?.reachedOrigin == true) {
      ToastService.showSuccess(S.current.cfVerify_success);
    } else if (result != null) {
      ToastService.showError(result.label(context.l10n));
    } else {
      ToastService.showError(S.current.cf_cannotOpenVerifyPage);
    }
  }
}
