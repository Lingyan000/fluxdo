import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/preferences_provider.dart';
import '../../providers/theme_provider.dart';

class AppBlurSettings extends ConsumerWidget {
  const AppBlurSettings({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) => BlurSettingsScope(
    settings: BlurSettings(
      enabled: ref.watch(
        preferencesProvider.select((p) => p.backgroundBlurEnabled),
      ),
      shadows: ref.watch(themeProvider.select((t) => t.effectiveStyle.shadows)),
    ),
    child: child,
  );
}
