import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/models/content_display_style.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/fonts/font_catalog.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/color_contrast.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:fluxdo/theme/style_decorations.dart';
import 'package:fluxdo/theme/theme_registry.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/utils/color_utils.dart';
import 'package:fluxdo/widgets/layout/adaptive_navigation.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart' show topicCardBorder;
import 'package:fluxdo_render/fluxdo_render.dart' show FluxdoRenderStyle;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/input_field_shell.dart';

FluxThemeData _build(
  ThemeStyle style, {
  Brightness brightness = Brightness.light,
  String bodyFont = FontChoice.system,
}) {
  final scheme = buildSeedPalette(
    seedColor: const Color(0xFF3366CC),
    brightness: brightness,
  );
  return buildAppTheme(
    scheme,
    AppColors.material(brightness),
    UiShapes.standard,
    ThemeState(
      mode: FluxThemeMode.light,
      seedColor: const Color(0xFF3366CC),
      bodyFont: bodyFont,
      loadedFonts: {bodyFont},
    ),
    fullscreenSwipeBack: false,
    pageBackground: false,
    style: style,
  );
}

void main() {
  group('ThemeStyle JSON', () {
    test('默认值不写出，往返一致', () {
      expect(ThemeStyle.material.toJson(), isEmpty);
      const style = ThemeStyle(
        surfaces: SurfaceStyle.flat,
        controls: ControlStyle.ink,
        navIndicator: NavIndicatorStyle.bar,
        inputs: InputStyle.underline,
        shadows: false,
        titleFont: 'serif',
        bodyLineHeight: 1.7,
        quote: QuoteStyle.bar,
        texture: TextureStyle.paper,
        dataColors: DataColorStyle.muted,
      );
      expect(ThemeStyle.fromJson(style.toJson()), style);
    });

    test('所有页面纹理都能往返，导入的纹理不能指定文件路径', () {
      for (final texture in TextureStyle.values) {
        final style = ThemeStyle.material.copyWith(texture: texture);
        expect(ThemeStyle.fromJson(style.toJson()), style);
      }
      expect(
        () => ThemeStyle.fromJson({'texture': '../other'}),
        throwsFormatException,
      );
    });

    test('无效取值拒绝', () {
      expect(
        () => ThemeStyle.fromJson({'detail': 'unknown'}),
        throwsFormatException,
      );
      expect(
        () => ThemeStyle.fromJson({'surfaces': 'unknown'}),
        throwsFormatException,
      );
    });

    test('只改数据色时组件仍按 Material', () {
      const style = ThemeStyle(dataColors: DataColorStyle.harmonized);
      expect(style.isMaterial, isFalse);
      expect(style.hasMaterialComponents, isTrue);
    });
  });

  group('容器风格', () {
    testWidgets('菜单按钮收起时保留釉面形状，展开后仍可恢复', (tester) async {
      final theme = _build(const ThemeStyle(detail: DetailStyle.glaze));
      Future<ShapeBorder> pump(bool expanded) async {
        await tester.pumpWidget(
          AppWindow(
            theme: theme,
            home: FluxScaffold(
              floatingActionButton: FluxFabMenuButton(
                closeIcon: const Icon(Symbols.close),
                expanded: expanded,
                icon: const Icon(Symbols.add),
                onPressed: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        return tester
            .widget<FluxSurface>(
              find
                  .descendant(
                    of: find.byType(FluxFabMenuButton),
                    matching: find.byType(FluxSurface),
                  )
                  .first,
            )
            .shape!;
      }

      expect(await pump(false), isA<GlazedBorder>());
      expect(await pump(true), isNot(isA<GlazedBorder>()));
      expect(await pump(false), isA<GlazedBorder>());
    });

    test('控件细节往返保留，切换风格后不残留其他主题的细节', () {
      for (final detail in DetailStyle.values) {
        final style = ThemeStyle.material.copyWith(
          detail: detail,
          surfaces: SurfaceStyle.raised,
          navIndicator: NavIndicatorStyle.bar,
        );
        expect(ThemeStyle.fromJson(style.toJson()), style);
        final theme = _build(style);
        final shape = theme.cardTheme.shape as RoundedSuperellipseBorder;
        expect(shape is GlazedBorder, detail == DetailStyle.glaze);
        expect(shape.copyWith() is GlazedBorder, detail == DetailStyle.glaze);
        expect(
          theme.floatingActionButtonTheme.shape is GlazedBorder,
          detail == DetailStyle.glaze,
        );
        expect(
          theme.floatingActionButtonTheme.shape is OverprintBorder,
          detail == DetailStyle.overprint,
        );
        final nav =
            theme.navigationBarTheme.indicatorShape as ShortBarIndicatorShape;
        expect(nav.dial, detail == DetailStyle.dial);
        expect(
          theme.textTheme.labelSmall?.fontFeatures?.contains(
                const FontFeature.tabularFigures(),
              ) ??
              false,
          detail == DetailStyle.dial || detail == DetailStyle.editorial,
        );
      }
    });

    test('套印仅在标签选中和按钮可用时呈现第二层颜色', () {
      final theme = _build(
        const ThemeStyle(
          detail: DetailStyle.overprint,
          surfaces: SurfaceStyle.outlined,
          navIndicator: NavIndicatorStyle.tint,
        ),
      );
      final chip = theme.chipTheme.shape as WidgetStateOutlinedBorder;
      expect(chip.resolve({}), isNot(isA<OverprintBorder>()));
      expect(chip.resolve({WidgetState.selected}), isA<OverprintBorder>());
      final shape = theme.buttons.filled!.shape!;
      expect(shape.resolve({}), isA<OverprintBorder>());
      expect(
        shape.resolve({WidgetState.disabled}),
        isNot(isA<OverprintBorder>()),
      );
      expect(
        shape.resolve({WidgetState.pressed}),
        isNot(isA<OverprintBorder>()),
      );
      expect(theme.navigationBarTheme.indicatorShape, isA<OverprintBorder>());
      final border = topicCardBorder(theme, BorderRadius.zero, selected: false);
      expect(border.side.color, theme.colorScheme.outlineVariant);
      expect(border.side.style, BorderStyle.solid);
    });

    testWidgets('连续切换风格时，选中标签和实心按钮可在过渡帧正常绘制', (tester) async {
      for (final style in const [
        ThemeStyle.material,
        ThemeStyle(detail: DetailStyle.glaze),
        ThemeStyle(
          detail: DetailStyle.overprint,
          navIndicator: NavIndicatorStyle.tint,
        ),
        ThemeStyle(detail: DetailStyle.editorial, titleFont: 'serif'),
        ThemeStyle(texture: TextureStyle.grain),
        ThemeStyle.material,
      ]) {
        await tester.pumpWidget(
          AppWindow(
            theme: _build(style),
            home: FluxScaffold(
              body: Column(
                children: [
                  FluxFilterChip(
                    selected: true,
                    label: const Text('全部'),
                    onSelected: (_) {},
                  ),
                  FluxButton(onPressed: () {}, child: const Text('保存')),
                ],
              ),
              floatingActionButton: FluxFloatingButton(onPressed: () {}),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 90));
        expect(tester.takeException(), isNull);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });

    test('浮起：浅色容器取最亮一级，深色比页面抬亮，都带细线', () {
      const style = ThemeStyle(surfaces: SurfaceStyle.raised);
      expect(ThemeStyle.fromJson(style.toJson()), style);
      for (final brightness in Brightness.values) {
        final theme = _build(style, brightness: brightness);
        final scheme = theme.colorScheme;
        expect(theme.cardTheme.color, raisedSurfaceColor(scheme));
        expect(theme.cardTheme.color, isNot(scheme.surface));
        final shape = theme.cardTheme.shape! as OutlinedBorder;
        expect(shape.side.color, scheme.outlineVariant);
        // 栏与页面同色，分层靠容器明度
        expect(theme.navigationBarTheme.backgroundColor, scheme.surface);
        final groups = theme.extension<FluxListGroupStyle>()!;
        expect(groups.mode, FluxListMode.outlined);
        expect(groups.background, raisedSurfaceColor(scheme));
      }
    });

    test('色块容器配其他开关时，卡片仍是色块底、不描边', () {
      final material = _build(ThemeStyle.material);
      final theme = _build(const ThemeStyle(controls: ControlStyle.ink));
      expect(theme.cardTheme.color, material.cardTheme.color);
      expect(theme.cardTheme.color, isNot(theme.colorScheme.surface));
      expect((theme.cardTheme.shape! as OutlinedBorder).side, BorderSide.none);
      expect(
        theme.extension<FluxListGroupStyle>()!.mode,
        FluxListMode.segmented,
      );
    });
  });

  group('强调 token', () {
    test('Material 下强调与选中使用主题色，顶栏图标跟随标题', () {
      final theme = _build(ThemeStyle.material);
      final emphasis = FluxEmphasis.of(theme);
      expect(emphasis.accent, theme.colorScheme.primary);
      expect(emphasis.selected, theme.colorScheme.primary);
      expect(theme.appBarTheme.iconTheme?.color, theme.colors.foreground);
      expect(
        theme.appBarTheme.actionsIconTheme?.color,
        theme.colors.foreground,
      );
    });

    test('墨色控件的主题里换成墨色，链接色不变', () {
      final theme = _build(ThemeRegistry.minimal.style);
      final emphasis = FluxEmphasis.of(theme);
      expect(emphasis.accent, theme.colorScheme.onSurface);
      expect(emphasis.selected, theme.colorScheme.onSurface);
      expect(theme.appBarTheme.iconTheme?.color, theme.colorScheme.onSurface);
      expect(theme.colorScheme.primary, isNot(theme.colorScheme.onSurface));
    });
  });

  test('分段选中文字按滑块底色校正，不改变其他控件的强调色', () {
    for (final base in [FluxPalette.light, FluxPalette.dark]) {
      final background = base.brightness == Brightness.dark
          ? base.surfaceContainerHighest
          : base.surfaceContainerLowest;
      final scheme = base.withRoles({FluxColorRole.primary: background});
      final theme = buildAppTheme(
        scheme,
        AppColors.material(base.brightness),
        UiShapes.standard,
        const ThemeState(
          mode: FluxThemeMode.system,
          seedColor: FluxSwatches.blue,
        ),
        fullscreenSwipeBack: false,
        pageBackground: false,
        style: ThemeStyle.material,
      );
      expect(theme.colors.selected, scheme.primary);
      expect(
        ColorContrast.ratio(theme.tabBarTheme.labelColor!, background),
        greaterThanOrEqualTo(ColorContrast.text),
      );
    }
  });

  testWidgets('自适应侧栏采用主题短横，切回胶囊时清除短横', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    for (final marker in [NavIndicatorStyle.bar, NavIndicatorStyle.pill]) {
      final theme = _build(ThemeStyle(navIndicator: marker));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
          child: AppWindow(
            theme: theme,
            home: FluxScaffold(
              body: AdaptiveNavigationRail(
                selectedIndex: 0,
                onDestinationSelected: (_) {},
                destinations: const [
                  AdaptiveDestination(
                    id: 'home',
                    icon: Icon(Symbols.home),
                    selectedIcon: Icon(Symbols.home),
                    label: '首页',
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final rail = find.byType(AdaptiveNavigationRail);
      final bar = find.descendant(
        of: rail,
        matching: find.byWidgetPredicate(
          (w) => w is FluxSurface && w.shape is ShortBarIndicatorShape,
        ),
      );
      if (marker == NavIndicatorStyle.bar) {
        expect(tester.widget<FluxSurface>(bar).color, theme.colorScheme.primary);
      } else {
        expect(bar, findsNothing);
      }
    }
  });

  group('同一区域图标同色', () {
    Future<Map<String, Color>> colors(
      WidgetTester tester,
      ThemeStyle style,
    ) async {
      await tester.pumpWidget(
        AppWindow(
          theme: _build(style),
          home: FluxScaffold(
            appBar: FluxPageBar(
              actions: [
                FluxIconButton(
                  key: const Key('appbar'),
                  onPressed: () {},
                  icon: const Icon(Symbols.search),
                ),
              ],
            ),
            body: Column(
              children: [
                FluxIconButton(
                  key: const Key('plain'),
                  onPressed: () {},
                  icon: const Icon(Symbols.share),
                ),
                FluxIconButton(
                  key: const Key('selected'),
                  selected: true,
                  onPressed: () {},
                  icon: const Icon(Symbols.star),
                ),
                FluxBarActions(
                  child: FluxIconButton(
                    key: const Key('topbar'),
                    onPressed: () {},
                    icon: const Icon(Symbols.menu),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      Color of(String key) => tester
          .widget<RichText>(
            find.descendant(
              of: find.byKey(Key(key)),
              matching: find.byType(RichText),
            ),
          )
          .text
          .style!
          .color!;
      return {
        for (final k in ['appbar', 'plain', 'selected', 'topbar']) k: of(k),
      };
    }

    for (final (name, style) in [
      ('material', ThemeStyle.material),
      ('minimal', ThemeRegistry.minimal.style),
    ]) {
      testWidgets(name, (tester) async {
        final theme = _build(style);
        final emphasis = FluxEmphasis.of(theme);
        final c = await colors(tester, style);
        expect(c['appbar'], theme.colors.foreground);
        expect(c['topbar'], theme.colors.foreground);
        expect(c['plain'], theme.colorScheme.onSurfaceVariant);
        expect(c['selected'], emphasis.selected);
      });
    }
  });

  group('输入框外壳', () {
    Future<void> pump(WidgetTester tester, FluxThemeData theme) async {
      await tester.pumpWidget(
        AppWindow(
          theme: theme,
          home: const FluxScaffold(
            body: Center(
              child: SizedBox(
                width: 240,
                child: FluxInputShell(
                  height: 40,
                  padding: EdgeInsets.only(left: 8),
                  radius: 20,
                  child: FluxTextField(
                    decoration: FluxInputDecoration(hintText: '搜索'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Container shellContainer(WidgetTester tester) => tester.widget<Container>(
      find.descendant(
        of: find.byType(FluxInputShell),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Container && widget.decoration is ShapeDecoration,
        ),
      ),
    );

    void expectStroke(WidgetTester tester, FluxInputBorder? themeBorder) {
      final container = shellContainer(tester);
      expectInputShellStroke(
        stroke: (container.foregroundDecoration! as ShapeDecoration).shape,
        outline:
            (container.decoration! as ShapeDecoration).shape
                as RoundedSuperellipseBorder,
        size: const Size(240, 40),
        themeBorder: themeBorder,
      );
    }

    for (final inputs in [InputStyle.outlined, InputStyle.underline]) {
      testWidgets('$inputs 外壳随主题绘制常态和聚焦边线', (tester) async {
        final theme = _build(
          ThemeRegistry.minimal.style.copyWith(inputs: inputs),
        );
        await pump(tester, theme);
        final inputTheme = theme.inputDecorationTheme;
        expectStroke(tester, inputTheme.enabledBorder);

        await tester.tap(find.byType(FluxTextField));
        await tester.pumpAndSettle();
        expectStroke(tester, inputTheme.focusedBorder);
        final decorator = tester.widget<FluxInputDecorator>(
          find.byType(FluxInputDecorator),
        );
        expect(decorator.isFocused, isTrue);
        expect(decorator.decoration.focusedBorder, FluxInputBorder.none);
        expect(decorator.decoration.enabledBorder, FluxInputBorder.none);

        final input = find.byType(EditableText);
        final editable = tester.state<EditableTextState>(input);
        await tester.enterText(input, '关键词');
        await tester.pumpAndSettle();
        expect(tester.state<EditableTextState>(input), same(editable));
        expect(editable.widget.controller.text, '关键词');
        expect(editable.widget.focusNode.hasFocus, isTrue);

        editable.widget.focusNode.unfocus();
        await tester.pumpAndSettle();
        expectStroke(tester, inputTheme.enabledBorder);
      });
    }

    testWidgets('无边框输入框在描边、下划线主题下聚焦也不画框', (tester) async {
      for (final inputs in [InputStyle.outlined, InputStyle.underline]) {
        await tester.pumpWidget(
          AppWindow(
            theme: _build(ThemeStyle(inputs: inputs)),
            home: FluxScaffold(
              body: FluxTextField(
                autofocus: true,
                decoration: const FluxInputDecoration(hintText: '标题')
                    .withoutBorder(),
              ),
            ),
          ),
        );
        await tester.pump();
        final decoration = tester
            .widget<FluxInputDecorator>(find.byType(FluxInputDecorator))
            .decoration;
        expect(
          decoration.focusedBorder,
          FluxInputBorder.none,
          reason: '$inputs',
        );
        expect(
          decoration.enabledBorder,
          FluxInputBorder.none,
          reason: '$inputs',
        );
      }
    });

    testWidgets('Material 填充主题：常态无描边，聚焦画强调色描边，且无边框输入框不继承填充', (tester) async {
      final theme = _build(ThemeStyle.material);
      final inputTheme = theme.inputDecorationTheme;
      expect(inputTheme.filled, isTrue);
      expect(inputTheme.enabledBorder, isA<FluxOutlineBorder>());
      expect(inputTheme.enabledBorder?.borderSide, BorderSide.none);
      expect(
        inputTheme.focusedBorder?.borderSide.color,
        theme.colorScheme.primary,
      );

      await pump(tester, theme);
      expectStroke(tester, inputTheme.enabledBorder);

      await tester.tap(find.byType(FluxTextField));
      await tester.pumpAndSettle();
      expectStroke(tester, inputTheme.focusedBorder);

      // 无边框输入框清除默认填充与边框
      await tester.pumpWidget(
        AppWindow(
          theme: theme,
          home: FluxScaffold(
            body: FluxTextField(
              autofocus: true,
              decoration: const FluxInputDecoration(hintText: '标题')
                  .withoutBorder(),
            ),
          ),
        ),
      );
      await tester.pump();
      final decorator = tester.widget<FluxInputDecorator>(
        find.byType(FluxInputDecorator),
      );
      expect(decorator.decoration.filled, isFalse);
      expect(decorator.decoration.focusedBorder, FluxInputBorder.none);
      expect(decorator.decoration.enabledBorder, FluxInputBorder.none);
    });

    testWidgets('复选、单选与下拉浮层实际绘制主题轮廓与控件色', (tester) async {
      for (final style in [ThemeStyle.material, ThemeRegistry.minimal.style]) {
        final theme = _build(style);
        await tester.pumpWidget(
          AppWindow(
            theme: theme,
            home: FluxScaffold(
              body: Column(
                children: [
                  FluxCheckbox(value: true, onChanged: (_) {}),
                  RadioGroup<int>(
                    groupValue: 1,
                    onChanged: (_) {},
                    child: const FluxRadioRow(value: 1, title: Text('单选')),
                  ),
                  FluxDropdown<int>(
                    value: 1,
                    items: const [
                      FluxDropdownItem(value: 1, label: '已选'),
                      FluxDropdownItem(value: 2, label: '候选项'),
                    ],
                    onChanged: (_) {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final expected = style.controls == ControlStyle.ink
            ? theme.colorScheme.onSurface
            : theme.colorScheme.primary;
        final check = find.descendant(
          of: find.byType(FluxCheckbox),
          matching: find.byType(FluxCheckboxIndicator),
        );
        final radius = tester.getSize(check).shortestSide / 2;
        expect(
          check,
          paints..path(
            color: expected,
            includes: [Offset(radius, 1), Offset(1, radius)],
            excludes: const [Offset(.1, .1)],
          ),
        );
        final radio = tester
            .widgetList<DecoratedBox>(
              find.descendant(
                of: find.byType(FluxRadioRow<int>),
                matching: find.byType(DecoratedBox),
              ),
            )
            .map((w) => w.decoration)
            .whereType<BoxDecoration>()
            .where((d) => d.shape == BoxShape.circle && d.color != null)
            .single;
        expect(radio.color, expected);
        await tester.tap(find.text('已选'));
        await tester.pumpAndSettle();
        final popup = tester
            .widgetList<FluxSurface>(
              find.ancestor(
                of: find.text('候选项'),
                matching: find.byType(FluxSurface),
              ),
            )
            .last;
        expect(popup.shape, isA<RoundedSuperellipseBorder>());
        await tester.tap(find.text('候选项'));
        await tester.pumpAndSettle();
      }
    });
  });

  group('正文排版风格', () {
    setUpAll(FontCatalog.load);
    tearDownAll(() => FontCatalog.setAll(const []));

    test('Material 沿用标准正文排版并应用默认表格偏好', () {
      final style = _build(ThemeStyle.material).extension<FluxdoRenderStyle>();
      const defaults = ContentDisplayStyle.defaults;
      expect(
        style,
        FluxdoRenderStyle.standard.copyWith(
          tableStyle: defaults.tableStyle,
          tableWidthMode: defaults.tableWidthMode,
          tableScrollPhysics: directionalHorizontalScrollPhysics,
        ),
      );
      expect(style!.quoteBarWidth, 3.0);
      expect(style.fontWeightAxisMap, isNull);
    });

    test('正文字体沿用标准字重，不额外注入 fontVariations 或轴映射', () {
      final staticFont = _build(ThemeStyle.material, bodyFont: 'lxgw-wenkai');
      expect(staticFont.textTheme.bodyMedium!.fontFamily, 'LXGW WenKai');
      expect(
        staticFont.extension<FluxdoRenderStyle>()!.fontWeightAxisMap,
        isNull,
      );

      final variableFont = _build(ThemeStyle.material, bodyFont: 'oppo-sans');
      expect(variableFont.textTheme.bodyMedium!.fontFamily, 'OPPO Sans');
      expect(
        variableFont.extension<FluxdoRenderStyle>()!.fontWeightAxisMap,
        isNull,
      );
      expect(variableFont.textTheme.bodyMedium!.fontVariations, isNull);
    });

    test('宋体标题与细竖条引用', () {
      final style = _build(
        const ThemeStyle(titleFont: 'serif', quote: QuoteStyle.bar),
        bodyFont: 'misans',
      ).extension<FluxdoRenderStyle>()!;
      expect(style.headingFontFamily, isNotNull);
      expect(style.headingFontFamilyFallback!.last, 'serif');
      expect(style.quoteBackground, isFalse);
      expect(style.quoteBarWidth, 2.0);
      expect(style.fontWeightAxisMap, isNull);
      expect(style.headingFontWeightAxisMap, isNull);

      final staticHeading = _build(
        const ThemeStyle(titleFont: 'lxgw-wenkai'),
        bodyFont: 'misans',
      ).extension<FluxdoRenderStyle>()!;
      expect(staticHeading.headingFontFamily, 'LXGW WenKai');
      expect(staticHeading.fontWeightAxisMap, isNull);
      expect(staticHeading.headingFontWeightAxisMap, isNull);
    });
  });

  group('数据色', () {
    const red = Color(0xFFE53935);

    test('解析十六进制色', () {
      expect(ColorUtils.parseHex('E53935'), red);
      expect(ColorUtils.parseHex('#E53935'), red);
      expect(ColorUtils.parseHex('E539'), isNull);
      expect(ColorUtils.parseHex('zzzzzz'), isNull);
      expect(ColorUtils.parseHex(null), isNull);
    });

    test('vivid 原样，muted 降饱和，harmonized 只偏移色相', () {
      final vivid = _build(ThemeStyle.material);
      expect(ColorUtils.category('E53935', vivid), red);
      expect(
        ColorUtils.category('bad', vivid, fallback: FluxSwatches.teal),
        FluxSwatches.teal,
      );

      final muted = _build(const ThemeStyle(dataColors: DataColorStyle.muted));
      final m = HSLColor.fromColor(ColorUtils.category('E53935', muted));
      expect(m.saturation, lessThan(HSLColor.fromColor(red).saturation * 0.5));

      final harmonized = _build(
        const ThemeStyle(dataColors: DataColorStyle.harmonized),
      );
      final h = HSVColor.fromColor(ColorUtils.category('E53935', harmonized));
      final r = HSVColor.fromColor(red);
      expect(h.saturation, closeTo(r.saturation, 0.01));
      final shift = ((h.hue - r.hue + 540) % 360) - 180;
      expect(shift.abs(), inInclusiveRange(0.1, 15));
    });
  });
}
