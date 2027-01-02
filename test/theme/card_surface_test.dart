import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/widgets/topic/topic_card_appearance.dart';

FluxThemeData _theme(
  Brightness brightness,
  ThemeStyle style, {
  bool pageBackground = false,
}) {
  const seed = Color(0xff3366cc);
  const state = ThemeState(mode: FluxThemeMode.system, seedColor: seed);
  return buildAppTheme(
    buildSeedPalette(seedColor: seed, brightness: brightness),
    AppColors.material(brightness),
    state.effectiveShapes,
    state,
    fullscreenSwipeBack: false,
    pageBackground: pageBackground,
    style: style,
  );
}

void main() {
  for (final brightness in Brightness.values) {
    test('通用卡片只在描边、浮起风格绘制边框（${brightness.name}）', () {
      for (final surface in SurfaceStyle.values) {
        final theme = _theme(brightness, ThemeStyle(surfaces: surface));
        final shape = theme.cardTheme.shape! as OutlinedBorder;
        expect(
          shape.side,
          surface.hasOutline
              ? BorderSide(color: theme.colorScheme.outlineVariant)
              : BorderSide.none,
          reason: surface.name,
        );
      }
    });

    testWidgets('装饰背景保留话题卡底色，通铺壁纸和连续行透出背景（${brightness.name}）', (tester) async {
      for (final style in [
        ThemeStyle.material,
        const ThemeStyle(texture: TextureStyle.grain),
      ]) {
        final plain = _theme(brightness, style);
        final decorated = _theme(brightness, style, pageBackground: true);
        expect(decorated.colors.page, FluxSwatches.transparent);
        final expected = TopicCardAppearance.of(plain).color;
        expect(expected.a, 1);
        for (final transparent in [false, true]) {
          await tester.pumpWidget(
            PageBackgroundScope(
              backgroundBuilder: (_) => const SizedBox(),
              transparentContent: transparent,
              child: const SizedBox(),
            ),
          );
          final context = tester.element(find.byType(SizedBox));
          final card = TopicCardAppearance.of(decorated);
          final message = TopicCardAppearance.of(decorated, messageStyle: true);
          final row = TopicCardAppearance.of(decorated, continuous: true);
          expect(
            card.background(context),
            transparent ? FluxSwatches.transparent : expected,
          );
          expect(
            message.background(context),
            transparent ? FluxSwatches.transparent : plain.cardTheme.color,
          );
          expect(row.background(context), FluxSwatches.transparent);
        }
      }
    });
  }
}
