import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:fluxdo_render/fluxdo_render.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('渲染与编辑使用应用自绘图标，保留正文指定的字号和颜色', () {
    for (final brightness in Brightness.values) {
      final scheme = buildSeedPalette(
        seedColor: FluxSwatches.teal,
        brightness: brightness,
      );
      final theme = buildAppTheme(
        scheme,
        AppColors.material(brightness),
        UiShapes.standard,
        ThemeState(mode: FluxThemeMode.system, seedColor: FluxSwatches.teal),
        fullscreenSwipeBack: false,
        pageBackground: false,
      );
      final icons = theme.extension<FluxdoRenderIcons>()!;
      for (final glyph in FluxdoRenderGlyph.values) {
        final result =
            icons.builder(glyph, size: 16, color: scheme.onSurface) as AppIcon;
        expect(result.icon, isA<AppCustomIcon>(), reason: glyph.name);
        expect(result.size, 16);
        expect(result.color, scheme.onSurface);
      }
      expect(
        (icons.builder(FluxdoRenderGlyph.todo) as AppIcon).icon,
        same(AppIcons.boxChecked),
      );
      expect(
        (icons.builder(FluxdoRenderGlyph.checkCircle) as AppIcon).icon,
        same(AppIcons.checkCircle),
      );
      expect(
        (icons.builder(FluxdoRenderGlyph.quote) as AppIcon).icon,
        same(AppIcons.quote),
      );
      expect(
        (icons.builder(FluxdoRenderGlyph.copy) as AppIcon).icon,
        same(AppIcons.copy),
      );
    }
  });
}
