import 'package:app_icons/app_icons.dart';

import '../../l10n/s.dart';
import '../../services/preloaded_data_service.dart';

enum AiContentBlock {
  code,
  quote,
  details;

  static Iterable<AiContentBlock> get available => values.where(
    (block) =>
        block != details ||
        PreloadedDataService().siteSettingsSync?['details_enabled'] == true,
  );

  String label(AppLocalizations s) => switch (this) {
    code => s.editor_aiCode,
    quote => s.editor_aiQuote,
    details => s.editor_aiDetails,
  };

  AppIconSpec get icon => switch (this) {
    code => AppIcons.codeBlock,
    quote => AppIcons.quote,
    details => AppIcons.details,
  };

  String markdown(AppLocalizations s, String selected) {
    final body = selected.isEmpty ? s.toolbar_calloutPlaceholder : selected;
    switch (this) {
      case code:
        final fence = RegExp(r'`+')
            .allMatches(body)
            .fold(
              '```',
              (fence, match) => match.end - match.start >= fence.length
                  ? '`' * (match.end - match.start + 1)
                  : fence,
            );
        return '$fence ai\n$body\n$fence';
      case quote:
        return '> [!AI]\n${body.split('\n').map((line) => '> $line').join('\n')}';
      case details:
        return '[details="${s.editor_aiDetailsTitle}" ai]\n$body\n[/details]';
    }
  }
}
