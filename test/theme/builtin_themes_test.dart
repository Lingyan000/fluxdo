import 'dart:convert';
import 'dart:io';

import 'package:common_ui/common_ui.dart' show UiShapes;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/fonts/font_catalog.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/color_contrast.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:fluxdo/theme/theme_registry.dart';
import 'package:fluxdo/theme/theme_resolver.dart';
import 'package:fluxdo/theme/theme_spec.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:flutter_test/flutter_test.dart';

/// 直接读仓库里的主题资产，与 ThemeRegistry.loadBuiltins 的解析同源。
List<ThemeSpec> _loadAssets() {
  final files =
      Directory('assets/themes')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.json'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  return [
    for (final f in files)
      ThemeSpec.fromJson(
        jsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
      ),
  ];
}

void main() {
  final specs = _loadAssets();

  test('全部主题资产可解析且 id 唯一', () {
    expect(specs, isNotEmpty);
    final ids = specs.map((s) => s.id).toList();
    expect(ids.toSet().length, ids.length);
    for (final spec in specs) {
      expect(spec.isGenerated, isFalse, reason: spec.id);
      expect(spec.name['zh'], isNotNull, reason: '${spec.id} 缺中文名');
      expect(spec.name['en'], isNotNull, reason: '${spec.id} 缺英文名');
      expect(spec.group, isNot(ThemeGroup.custom), reason: spec.id);
    }
  });

  test('主题推荐的字体都在字体目录里', () {
    final fonts = FontCatalog.parse(
      File(FontCatalog.assetPath).readAsStringSync(),
    );
    final ids = {for (final f in fonts) f.id: f.slot};
    for (final spec in specs) {
      if (spec.fontBody case final id?) {
        expect(ids[id], FontSlot.body, reason: '${spec.id} 正文字体 $id');
      }
      if (spec.fontMono case final id?) {
        expect(ids[id], FontSlot.mono, reason: '${spec.id} 等宽字体 $id');
      }
    }
  });

  test('同族主题的强调色 id 一致（切换口味保留强调色）', () {
    final byFamily = <String, List<ThemeSpec>>{};
    for (final spec in specs) {
      byFamily.putIfAbsent(spec.familyId, () => []).add(spec);
    }
    for (final family in byFamily.values.where((f) => f.length > 1)) {
      final first = family.first.accents.map((a) => a.id).toList();
      for (final spec in family.skip(1)) {
        expect(spec.accents.map((a) => a.id).toList(), first, reason: spec.id);
        expect(spec.variantName, isNotEmpty, reason: '${spec.id} 缺变体名');
      }
    }
  });

  test('所有主题、强调色、明暗、纯黑组合的文字都可读', () {
    void check(FluxPalette s, String where) {
      void pair(Color fg, Color bg, double min, String name) => expect(
        ColorContrast.ratio(fg, bg),
        greaterThanOrEqualTo(min - 0.01),
        reason: '$where $name',
      );
      const t = ColorContrast.text;
      pair(s.onSurface, s.surfaceContainerHighest, t, 'onSurface');
      pair(s.onSurfaceVariant, s.surfaceContainerHighest, t, 'onSurfaceVar');
      pair(s.onPrimary, s.primary, t, 'onPrimary');
      pair(s.onPrimaryContainer, s.primaryContainer, t, 'onPrimaryCont');
      pair(s.onSecondaryContainer, s.secondaryContainer, t, 'onSecCont');
      pair(s.onTertiaryContainer, s.tertiaryContainer, t, 'onTertCont');
      pair(s.onErrorContainer, s.errorContainer, t, 'onErrorCont');
      pair(s.primary, s.surface, ColorContrast.graphic, 'primary');
      pair(s.outline, s.surface, ColorContrast.graphic, 'outline');
    }

    for (final spec in specs) {
      for (final accent in spec.accents) {
        for (final black in [false, true]) {
          final themes = ThemeResolver.resolve(
            spec: spec,
            mode: FluxThemeMode.system,
            black: black,
            seed: FluxSwatches.blue,
            variant: SeedVariant.tonalSpot,
            accentId: accent.id,
          );
          check(themes.light, '${spec.id}/${accent.id} light');
          check(themes.dark, '${spec.id}/${accent.id} dark black=$black');
          for (final (colors, side) in [
            (themes.lightColors, 'light'),
            (themes.darkColors, 'dark'),
          ]) {
            for (final e in colors.syntax.entries) {
              expect(
                ColorContrast.ratio(e.value.color!, colors.codeBackground),
                greaterThanOrEqualTo(ColorContrast.text - 0.01),
                reason: '${spec.id} $side syntax ${e.key}',
              );
            }
          }
        }
      }
    }
  });

  test('浮起风格的容器与页面底分得开', () {
    final raised = specs.where((s) => s.style.surfaces == SurfaceStyle.raised);
    expect(raised, isNotEmpty);
    for (final spec in raised) {
      for (final black in [false, if (spec.supportsPureBlack) true]) {
        final themes = ThemeResolver.resolve(
          spec: spec,
          mode: FluxThemeMode.system,
          black: black,
          seed: FluxSwatches.blue,
          variant: SeedVariant.tonalSpot,
        );
        for (final scheme in [themes.light, themes.dark]) {
          expect(
            ColorContrast.ratio(raisedSurfaceColor(scheme), scheme.surface),
            greaterThanOrEqualTo(1.08),
            reason: '${spec.id} ${scheme.brightness.name} black=$black',
          );
        }
      }
    }
  });

  test('自定义强调色只在主题允许时生效', () {
    final spec = specs.firstWhere((s) => s.allowCustomAccent);
    final themes = ThemeResolver.resolve(
      spec: spec,
      mode: FluxThemeMode.system,
      black: false,
      seed: FluxSwatches.blue,
      variant: SeedVariant.tonalSpot,
      accentId: '#E91E63',
    );
    expect(themes.dark.primary, isNot(spec.accents.first.dark));
  });

  test('澄净默认使用深灰底，纯黑开关只改变深色模式', () {
    final spec = specs.singleWhere((s) => s.id == 'clarity');
    ResolvedTheme resolve({required bool black}) => ThemeResolver.resolve(
      spec: spec,
      mode: FluxThemeMode.system,
      black: black,
      seed: FluxSwatches.blue,
      variant: SeedVariant.tonalSpot,
    );

    final normal = resolve(black: false);
    final black = resolve(black: true);
    expect(normal.light.surface, const Color(0xFFF1F1F1));
    expect(normal.light.onSurface, const Color(0xFF242424));
    expect(normal.dark.surface, const Color(0xFF151515));
    expect(normal.dark.onSurface, const Color(0xFFDDDDDD));
    expect(black.dark.surface, const Color(0xFF000000));
    expect(black.light, normal.light);
  });

  test('澄净切换预设和自定义强调色时，页面、卡片与次要按钮保持中性', () {
    final spec = specs.singleWhere((s) => s.id == 'clarity');
    expect(spec.allowCustomAccent, isTrue);
    expect(spec.style.navIndicator, NavIndicatorStyle.tint);
    final variants = [
      for (final id in [...spec.accents.map((a) => a.id), '#9E4681'])
        ThemeResolver.resolve(
          spec: spec,
          mode: FluxThemeMode.system,
          black: false,
          seed: FluxSwatches.blue,
          variant: SeedVariant.tonalSpot,
          accentId: id,
        ),
    ];
    for (final palettes in [
      variants.map((v) => v.light),
      variants.map((v) => v.dark),
    ]) {
      expect(
        palettes.map((p) => p.primary).toSet(),
        hasLength(variants.length),
      );
      for (final palette in palettes) {
        expect(palette.surface, palettes.first.surface);
        expect(palette.surfaceContainerLow, palettes.first.surfaceContainerLow);
        expect(palette.secondaryContainer, palettes.first.secondaryContainer);
        expect(palette.surfaceContainerLow, isNot(palette.surface));
      }
    }
  });

  test('澄净深色前景在不同底色上可读，浅色与实心色对不变', () {
    final spec = specs.singleWhere((s) => s.id == 'clarity');
    for (final id in [...spec.accents.map((a) => a.id), '#9E4681', '#A1DDF1']) {
      for (final black in [false, true]) {
        final resolved = ThemeResolver.resolve(
          spec: spec,
          mode: FluxThemeMode.system,
          black: black,
          seed: FluxSwatches.blue,
          variant: SeedVariant.tonalSpot,
          accentId: id,
        );
        for (final (scheme, colors) in [
          (resolved.light, resolved.lightColors),
          (resolved.dark, resolved.darkColors),
        ]) {
          final theme = buildAppTheme(
            scheme,
            colors,
            UiShapes.standard,
            const ThemeState(
              mode: FluxThemeMode.system,
              seedColor: FluxSwatches.blue,
            ),
            fullscreenSwipeBack: false,
            pageBackground: false,
            style: spec.style,
          );
          final c = theme.colors;
          expect(c.accent, scheme.primary);
          expect(c.onAccent, scheme.onPrimary);
          expect(c.selected, scheme.primary);
          expect(c.onSelected, scheme.onPrimary);
          expect(c.accentForeground, c.link);
          expect(c.selectedForeground, c.link);
          expect(FluxEmphasis.of(theme).accent, c.link);
          if (scheme.brightness == Brightness.light ||
              ColorContrast.ratio(scheme.primary, c.panelHighest) >=
                  ColorContrast.text) {
            expect(c.link, scheme.primary);
            continue;
          }
          for (final surface in [
            c.surface,
            c.panel,
            c.panelHigh,
            c.panelHighest,
            Color.alphaBlend(c.accent.withValues(alpha: .12), c.surface),
          ]) {
            expect(
              ColorContrast.ratio(c.link, surface),
              greaterThanOrEqualTo(ColorContrast.text),
              reason: '$id on $surface',
            );
          }
        }
      }
    }
  });

  test('注册表按分组与顺序排列，同族可查', () {
    ThemeRegistry.setFixed(specs);
    addTearDown(() => ThemeRegistry.setFixed(const []));
    final groups = ThemeRegistry.fixed.map((s) => s.group.index).toList();
    expect(groups, [...groups]..sort());
    final mocha = ThemeRegistry.byId('catppuccin-mocha');
    expect(mocha.id, 'catppuccin-mocha');
    expect(
      ThemeRegistry.familyOf(mocha).map((s) => s.id),
      containsAll(['catppuccin-frappe', 'catppuccin-macchiato']),
    );
  });

  test('本地化名字回退链', () {
    const names = {'zh': '纸质', 'zh_TW': '紙質', 'en': 'Paper'};
    expect(localizedName(names, const Locale('zh', 'TW'), 'x'), '紙質');
    expect(localizedName(names, const Locale('zh', 'CN'), 'x'), '纸质');
    expect(localizedName(names, const Locale('ja'), 'x'), 'Paper');
    expect(localizedName(const {}, const Locale('ja'), 'x'), 'x');
  });
}
