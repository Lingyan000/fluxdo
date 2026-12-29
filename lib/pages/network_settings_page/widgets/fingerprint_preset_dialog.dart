import 'package:app_icons/app_icons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../l10n/s.dart';
import '../../../services/network/fingerprint/fingerprint_presets.dart';

/// 自动档独立展示，手动档按平台浏览；选择仍直接返回稳定 ID。
class FingerprintPresetDialog extends StatefulWidget {
  const FingerprintPresetDialog({super.key, required this.selected});
  final String selected;

  @override
  State<FingerprintPresetDialog> createState() =>
      _FingerprintPresetDialogState();
}

class _FingerprintPresetDialogState extends State<FingerprintPresetDialog> {
  static const _platforms = {
    'android': 'Android',
    'ios': 'iOS',
    'macos': 'macOS',
    'windows': 'Windows',
  };
  late String _platform;

  @override
  void initState() {
    super.initState();
    final selectedPlatform = widget.selected.split('-').first;
    _platform = _platforms.containsKey(selectedPlatform)
        ? selectedPlatform
        : switch (defaultTargetPlatform) {
            TargetPlatform.iOS => 'ios',
            TargetPlatform.macOS => 'macos',
            TargetPlatform.windows => 'windows',
            _ => 'android',
          };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = Translations.of(context);
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    return FluxDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 480,
          maxHeight: MediaQuery.sizeOf(context).height * .85,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.networkStatus_template,
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  FluxIconButton(
                    label: l10n.common_close,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: AppIcon(AppIcons.close),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FluxListGroup(
                      children: [
                        FluxChoiceRow(
                          selected:
                              widget.selected == FingerprintPreset.automatic,
                          title: Text(l10n.fingerprintPreset_auto),
                          subtitle: Text(
                            l10n.fingerprintPreset_autoDescription,
                          ),
                          onTap: () =>
                              Navigator.of(context)
                                  .pop(FingerprintPreset.automatic),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
                      child: Text(
                        l10n.fingerprintPreset_manual,
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          for (final platform in _platforms.entries)
                            FluxChoiceChip(
                              label: Text(platform.value),
                              selected: _platform == platform.key,
                              showCheckmark: false,
                              onSelected: (_) =>
                                  setState(() => _platform = platform.key),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    FluxListGroup(
                      children: [
                        for (final preset in FingerprintPreset.values.where(
                          (preset) => preset.id.startsWith('$_platform-'),
                        ))
                          FluxChoiceRow(
                            key: ValueKey(preset.id),
                            selected: widget.selected == preset.id,
                            title: Text(preset.label),
                            onTap: () => Navigator.of(context).pop(preset.id),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    FluxExpansionRow(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                      childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                      shape: const Border(),
                      collapsedShape: const Border(),
                      title: Text(
                        l10n.fingerprintPreset_scopeTitle,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      children: [
                        Text(
                          l10n.fingerprintPreset_scope,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
