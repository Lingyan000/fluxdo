import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/widgets/media_player/controls/volume_brightness_indicator.dart';

import '../../helpers/app_icon_finder.dart';

void main() {
  testWidgets('音量在静音、低音量和高音量之间切换时图标保持原位，亮度独立显示', (tester) async {
    Rect? anchor;
    for (final (isVolume, value, icon) in [
      (true, 0.0, AppIcons.volumeOff),
      (true, 0.3, AppIcons.volumeLow),
      (true, 0.5, AppIcons.volumeHigh),
      (true, 0.0, AppIcons.volumeOff),
      (false, 0.0, AppIcons.lightMode),
    ]) {
      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: VolumeBrightnessIndicator(
              visible: true,
              isVolume: isVolume,
              value: value,
            ),
          ),
        ),
      );
      final rect = tester.getRect(findAppIcon(icon));
      anchor ??= rect;
      expect(rect, anchor);
      expect(rect.size, const Size.square(22));
    }
  });
}
