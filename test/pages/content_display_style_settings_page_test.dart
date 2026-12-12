import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/content_display_style.dart';
import 'package:fluxdo/pages/content_display_style_settings_page.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo_render/fluxdo_render.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('默认选项始终排在各组首位，恢复默认会更新预览和存储', (tester) async {
    const saved = ContentDisplayStyle(
      tableStyle: FluxdoTableStyle.minimal,
      tableWidthMode: FluxdoTableWidthMode.auto,
    );
    const key = 'pref_content_display_style';
    SharedPreferences.setMockInitialValues({key: saved.toJsonString()});
    final prefs = await SharedPreferences.getInstance();
    LocaleSettings.setLocale(AppLocale.zh);
    await tester.binding.setSurfaceSize(const Size(440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: TranslationProvider(
          child: MaterialApp(
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: const ContentDisplayStyleSettingsPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final l10n = tester
        .element(find.byType(ContentDisplayStyleSettingsPage))
        .l10n;
    double top(String label) => tester.getTopLeft(find.text(label)).dy;
    void checkStyle(ContentDisplayStyle style) {
      expect(
        top(l10n.contentDisplayStyle_tableStyleCard),
        lessThan(top(l10n.contentDisplayStyle_tableStyleMinimal)),
      );
      expect(
        top(l10n.contentDisplayStyle_tableWidthFixed),
        lessThan(top(l10n.contentDisplayStyle_tableWidthAuto)),
      );
      final preview = tester.widget<Theme>(find.byKey(ValueKey(style)));
      final render = FluxdoRenderStyle.of(preview.data);
      expect(render.tableStyle, style.tableStyle);
      expect(render.tableWidthMode, style.tableWidthMode);
      expect(ContentDisplayStyle.fromJsonString(prefs.getString(key)), style);
    }

    checkStyle(saved);
    await tester.tap(find.text(l10n.contentDisplayStyle_resetDefault));
    await tester.pumpAndSettle();
    checkStyle(ContentDisplayStyle.defaults);
  });
}
