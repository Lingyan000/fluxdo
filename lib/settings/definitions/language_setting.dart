import 'package:ai_model_manager/ai_model_manager.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';

import '../../l10n/s.dart';
import '../../providers/locale_provider.dart';
import '../settings_model.dart';

SettingsModel buildLanguageSetting(BuildContext context) {
  final l10n = context.l10n;
  final options = <Locale?, String>{
    null: l10n.appearance_languageSystem,
    const Locale('zh', 'CN'): l10n.appearance_languageZhCN,
    const Locale('zh', 'TW'): l10n.appearance_languageZhTW,
    const Locale('zh', 'HK'): l10n.appearance_languageZhHK,
    const Locale('en', 'US'): l10n.appearance_languageEn,
  };
  return ChoiceModel<Locale?>(
    id: 'language',
    title: l10n.appearance_language == 'Language'
        ? 'Language'
        : '${l10n.appearance_language} / Language',
    icon: AppIcons.translate,
    options: options,
    getValue: (ref) {
      final current = ref.watch(localeProvider);
      return options.containsKey(current) ? current : null;
    },
    onChanged: (ref, locale) {
      ref.read(localeProvider.notifier).setLocale(locale);
      AiL10n.configureLocale(
        locale ?? WidgetsBinding.instance.platformDispatcher.locale,
      );
    },
  );
}
