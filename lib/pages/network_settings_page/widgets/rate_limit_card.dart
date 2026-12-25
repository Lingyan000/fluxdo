import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart' show InteractionPageRoute;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/s.dart';
import '../../../providers/preferences_provider.dart';
import '../../../settings/settings_model.dart';
import '../../../utils/dialog_utils.dart';
import '../../../widgets/settings/settings_group_page.dart';
import '../../../widgets/settings/settings_presentation.dart';
import '../../../widgets/settings/settings_tiles.dart';

typedef _Limits = ({int maxConcurrent, int maxPerWindow, int windowSeconds});

_Limits _limitsOf(AppPreferences prefs) => (
  maxConcurrent: prefs.maxConcurrent,
  maxPerWindow: prefs.maxPerWindow,
  windowSeconds: prefs.windowSeconds,
);

enum _Preset {
  gentle((maxConcurrent: 2, maxPerWindow: 6, windowSeconds: 5)),
  balanced((maxConcurrent: 3, maxPerWindow: 6, windowSeconds: 3)),
  turbo((maxConcurrent: 6, maxPerWindow: 15, windowSeconds: 3)),
  custom(null);

  const _Preset(this.limits);

  final _Limits? limits;

  static _Preset of(_Limits current) =>
      values.firstWhere((p) => p.limits == current, orElse: () => custom);

  String label(AppLocalizations l10n) => switch (this) {
    gentle => l10n.networkSettings_rateLimitPresetGentle,
    balanced => l10n.networkSettings_rateLimitPresetBalanced,
    turbo => l10n.networkSettings_rateLimitPresetTurbo,
    custom => l10n.networkSettings_rateLimitPresetCustom,
  };

  String description(AppLocalizations l10n) => switch (this) {
    gentle => l10n.networkSettings_rateLimitPresetGentleDesc,
    balanced => l10n.networkSettings_rateLimitPresetBalancedDesc,
    turbo => l10n.networkSettings_rateLimitPresetTurboDesc,
    custom => l10n.networkSettings_rateLimitPresetCustomDesc,
  };
}

String _summary(AppLocalizations l10n, _Limits limits) =>
    l10n.networkSettings_rateLimitSummary(
      limits.windowSeconds,
      limits.maxPerWindow,
      limits.maxConcurrent,
    );

/// 入口只显示当前档位，实际参数始终从调度器偏好推导。
class RateLimitCard extends ConsumerWidget {
  const RateLimitCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(preferencesProvider.select(_limitsOf));
    final l10n = context.l10n;
    final preset = _Preset.of(current);
    return SettingsActionTile(
      settingId: 'rateLimit',
      title: l10n.networkSettings_rateLimitTitle,
      value: preset.label(l10n),
      description: preset == _Preset.custom
          ? _summary(l10n, current)
          : l10n.networkSettings_rateLimitSubtitle,
      onTap: () => Navigator.of(context).push<void>(
        InteractionPageRoute<void>(builder: (_) => const _RateLimitPage()),
      ),
    );
  }
}

class _RateLimitPage extends ConsumerStatefulWidget {
  const _RateLimitPage();

  @override
  ConsumerState<_RateLimitPage> createState() => _RateLimitPageState();
}

class _RateLimitPageState extends ConsumerState<_RateLimitPage> {
  // 拖动途中即使恰好命中某个预设，也不要收起仍在操作的滑块。
  late _Preset _selected = _Preset.of(_limitsOf(ref.read(preferencesProvider)));

  Future<void> _select(_Preset? preset) async {
    if (preset == null) return;
    final limits = preset.limits;
    setState(() => _selected = preset);
    if (limits == null) return;
    final notifier = ref.read(preferencesProvider.notifier);
    await Future.wait([
      notifier.setMaxConcurrent(limits.maxConcurrent),
      notifier.setMaxPerWindow(limits.maxPerWindow),
      notifier.setWindowSeconds(limits.windowSeconds),
    ]);
  }

  Future<void> _confirmReset() async {
    final l10n = context.l10n;
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.networkSettings_rateLimitReset),
        content: Text(_summary(l10n, _Preset.balanced.limits!)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(MaterialLocalizations.of(ctx).cancelButtonLabel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(MaterialLocalizations.of(ctx).okButtonLabel),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _select(_Preset.balanced);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.networkSettings_rateLimitResetDone)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final limits = ref.watch(preferencesProvider.select(_limitsOf));
    return SettingsGroupPage(
      title: l10n.networkSettings_rateLimitTitle,
      isSubpage: true,
      actions: [
        SettingsPresentation.restoreAction(
          context,
          label: l10n.networkSettings_rateLimitReset,
          standaloneIcon: true,
          onPressed: limits == _Preset.balanced.limits ? null : _confirmReset,
        ),
      ],
      groupsBuilder: (context) => [
        SettingsGroup(
          title: '',
          icon: AppIcons.speed,
          items: [
            CustomModel(
              id: 'rateLimitPreset',
              title: l10n.networkSettings_rateLimitTitle,
              subtitle: l10n.networkSettings_rateLimitSubtitle,
              builder: (context, ref) => RadioGroup<_Preset>(
                groupValue: _selected,
                onChanged: _select,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final preset in _Preset.values)
                      SettingsRadioTile(
                        title: preset.label(l10n),
                        description: preset.description(l10n),
                        value: preset,
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      child: SettingsNote(_summary(l10n, limits)),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        if (_selected == _Preset.custom)
          SettingsGroup(
            title: l10n.networkSettings_rateLimitAdvanced,
            icon: AppIcons.tune,
            items: [
              IntSliderModel(
                id: 'maxConcurrent',
                icon: AppIcons.swap,
                title: l10n.networkSettings_maxConcurrent,
                subtitle: l10n.networkSettings_maxConcurrentDesc,
                min: 1,
                max: 10,
                getValue: (_) => limits.maxConcurrent,
                onChanged: (ref, value) => ref
                    .read(preferencesProvider.notifier)
                    .setMaxConcurrent(value),
              ),
              IntSliderModel(
                id: 'maxPerWindow',
                icon: AppIcons.speed,
                title: l10n.networkSettings_maxPerWindow,
                subtitle: l10n.networkSettings_maxPerWindowDesc,
                min: 2,
                max: 30,
                getValue: (_) => limits.maxPerWindow,
                onChanged: (ref, value) => ref
                    .read(preferencesProvider.notifier)
                    .setMaxPerWindow(value),
              ),
              IntSliderModel(
                id: 'windowSeconds',
                icon: AppIcons.timer,
                title: l10n.networkSettings_windowSeconds,
                subtitle: l10n.networkSettings_windowSecondsDesc,
                min: 1,
                max: 10,
                valueSuffix: l10n.networkSettings_windowSecondsSuffix,
                getValue: (_) => limits.windowSeconds,
                onChanged: (ref, value) => ref
                    .read(preferencesProvider.notifier)
                    .setWindowSeconds(value),
              ),
            ],
          ),
      ],
    );
  }
}
