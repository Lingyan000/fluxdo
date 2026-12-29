import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';

import '../../l10n/s.dart';
import '../../utils/adaptive_menu.dart';
import 'mini_app_engine.dart';

String miniAppEngineLabel(BuildContext context, MiniAppEngine engine) =>
    engine == MiniAppEngine.web
    ? context.l10n.miniApp_engineWeb
    : context.l10n.miniApp_engineLightweight;

Future<MiniAppEngine?> showMiniAppEnginePicker(
  BuildContext context, {
  required MiniAppEngine current,
  bool restarting = false,
  BuildContext? anchorContext,
}) => showAdaptiveMenu<MiniAppEngine>(
  context: context,
  anchorContext: anchorContext,
  title: restarting
      ? context.l10n.miniApp_engineRestart
      : context.l10n.miniApp_engine,
  items: [
    for (final engine in MiniAppEngine.values)
      AdaptiveMenuItem(
        value: engine,
        icon: engine == MiniAppEngine.web ? AppIcons.webView : AppIcons.lightning,
        checked: engine == current,
        label: miniAppEngineLabel(context, engine),
        subtitle: engine == MiniAppEngine.web
            ? context.l10n.miniApp_engineWebDescription
            : context.l10n.miniApp_engineLightweightDescription,
      ),
  ],
);
