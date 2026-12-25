import 'package:app_icons/app_icons.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/badge.dart';
import 'package:fluxdo/widgets/badge/badge_ui_utils.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('徽章保留站点提供的字形，只有缺失或无法识别时使用自绘奖章', () {
    Widget icon(String? name) =>
        BadgeUIUtils.buildBadgeIcon(name, size: 20, color: Colors.teal);
    expect(icon('fa-star'), isA<FaIcon>());
    for (final name in [null, '', 'not-a-known-badge']) {
      final fallback = icon(name) as AppIcon;
      expect(fallback.icon, same(AppIcons.medal));
      expect(fallback.size, 20);
      expect(fallback.color, Colors.teal);
    }
  });

  for (final brightness in Brightness.values) {
    testWidgets('徽章卡片将渐变叠在主题卡片底色上，个人页仍使用半透明渐变 $brightness', (tester) async {
      final theme = ThemeData(brightness: brightness);
      final background = theme.colorScheme.primaryContainer;
      await tester.pumpWidget(
        Theme(
          data: theme.copyWith(cardColor: background),
          child: const SizedBox(),
        ),
      );
      final context = tester.element(find.byType(SizedBox));
      for (final type in BadgeType.values) {
        final card = BadgeUIUtils.getCardDecoration(context, type);
        final overlay = BadgeUIUtils.getBadgeGradient(context, type);
        final gradient = card.gradient! as LinearGradient;
        expect(card.color, isNull);
        expect(overlay.colors.every((color) => color.a < 1), isTrue);
        expect(gradient.colors, [
          for (final color in overlay.colors)
            Color.alphaBlend(color, background),
        ]);
        expect(gradient.stops, overlay.stops);
        expect(gradient.begin, overlay.begin);
        expect(gradient.end, overlay.end);
      }
    });
  }
}
