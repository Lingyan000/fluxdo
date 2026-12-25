import 'package:common_ui/common_ui.dart';
import 'package:fluxdo/models/content_display_style.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/fonts/font_catalog.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/style_decorations.dart';
import 'package:fluxdo/theme/theme_registry.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/utils/color_utils.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart' show topicCardBorder;
import 'package:fluxdo_render/fluxdo_render.dart' show FluxdoRenderStyle;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_ui/m3e_ui.dart';

import '../helpers/input_field_shell.dart';

ThemeData _build(
  ThemeStyle style, {
  Brightness brightness = Brightness.light,
  String bodyFont = FontChoice.system,
}) {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF3366CC),
    brightness: brightness,
  );
  return buildAppTheme(
    scheme,
    AppColors.material(brightness),
    UiShapes.standard,
    ThemeState(
      mode: ThemeMode.light,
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
        glass: GlassStyle.frosted,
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
        () => ThemeStyle.fromJson({'surfaces': 'glass'}),
        throwsFormatException,
      );
    });

    test('只改数据色或玻璃质感时组件仍按 Material', () {
      for (final style in const [
        ThemeStyle(dataColors: DataColorStyle.harmonized),
        ThemeStyle(glass: GlassStyle.frosted),
      ]) {
        expect(style.isMaterial, isFalse);
        expect(style.hasMaterialComponents, isTrue);
      }
    });
  });

  group('容器风格', () {
    testWidgets('菜单按钮收起时保留釉面形状，展开后仍可恢复', (tester) async {
      final theme = _build(const ThemeStyle(detail: DetailStyle.glaze));
      Future<ShapeBorder> pump(bool expanded) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              floatingActionButton: M3eFabMenuButton(
                expanded: expanded,
                icon: const Icon(Icons.add),
                onPressed: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        return tester
            .widget<RawMaterialButton>(find.byType(RawMaterialButton))
            .shape;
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
      final shape = theme.filledButtonTheme.style!.shape!;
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
          MaterialApp(
            theme: _build(style),
            home: Scaffold(
              body: Column(
                children: [
                  FilterChip(
                    selected: true,
                    label: const Text('全部'),
                    onSelected: (_) {},
                  ),
                  FilledButton(onPressed: () {}, child: const Text('保存')),
                ],
              ),
              floatingActionButton: FloatingActionButton(onPressed: () {}),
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
        final groups = theme.extension<SegmentedCardStyle>()!;
        expect(groups.mode, SegmentedCardMode.outlined);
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
        theme.extension<SegmentedCardStyle>()!.mode,
        SegmentedCardMode.segmented,
      );
    });
  });

  group('强调 token', () {
    test('Material 下入口图标与选中都是强调色', () {
      final theme = _build(ThemeStyle.material);
      final emphasis = UiEmphasis.of(theme);
      expect(emphasis.accent, theme.colorScheme.primary);
      expect(emphasis.selected, theme.colorScheme.primary);
      expect(theme.appBarTheme.iconTheme?.color, theme.colorScheme.primary);
    });

    test('墨色控件的主题里换成墨色，链接色不变', () {
      final theme = _build(ThemeRegistry.minimal.style);
      final emphasis = UiEmphasis.of(theme);
      expect(emphasis.accent, theme.colorScheme.onSurface);
      expect(emphasis.selected, theme.colorScheme.onSurface);
      expect(theme.appBarTheme.iconTheme?.color, theme.colorScheme.onSurface);
      expect(theme.colorScheme.primary, isNot(theme.colorScheme.onSurface));
    });
  });

  group('同一区域图标同色', () {
    Future<Map<String, Color>> colors(
      WidgetTester tester,
      ThemeStyle style,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: _build(style),
          home: Scaffold(
            appBar: AppBar(
              actions: [
                IconButton(
                  key: const Key('appbar'),
                  onPressed: () {},
                  icon: const Icon(Icons.search),
                ),
              ],
            ),
            body: Column(
              children: [
                IconButton(
                  key: const Key('plain'),
                  onPressed: () {},
                  icon: const Icon(Icons.share),
                ),
                IconButton(
                  key: const Key('selected'),
                  isSelected: true,
                  onPressed: () {},
                  icon: const Icon(Icons.star),
                ),
                TopBarIconScope(
                  child: IconButton(
                    key: const Key('topbar'),
                    onPressed: () {},
                    icon: const Icon(Icons.menu),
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
        final emphasis = UiEmphasis.of(theme);
        final c = await colors(tester, style);
        // 顶栏与顶栏区域：装饰强调；普通操作图标：次要色；选中：选中 token
        expect(c['appbar'], emphasis.accent);
        expect(c['topbar'], emphasis.accent);
        expect(c['plain'], theme.colorScheme.onSurfaceVariant);
        expect(c['selected'], emphasis.selected);
      });
    }
  });

  group('输入框外壳', () {
    Future<void> pump(WidgetTester tester, ThemeData theme) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: const Scaffold(
            body: Center(
              child: SizedBox(
                width: 240,
                child: InputFieldShell(
                  height: 40,
                  padding: EdgeInsets.only(left: 8),
                  radius: 20,
                  child: TextField(decoration: InputDecoration(hintText: '搜索')),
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
        of: find.byType(InputFieldShell),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Container && widget.decoration is ShapeDecoration,
        ),
      ),
    );

    void expectStroke(WidgetTester tester, InputBorder? themeBorder) {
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

        await tester.tap(find.byType(TextField));
        await tester.pumpAndSettle();
        expectStroke(tester, inputTheme.focusedBorder);
        final decorator = tester.widget<InputDecorator>(
          find.byType(InputDecorator),
        );
        expect(decorator.isFocused, isTrue);
        expect(decorator.decoration.focusedBorder, InputBorder.none);
        expect(decorator.decoration.enabledBorder, InputBorder.none);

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
          MaterialApp(
            theme: _build(ThemeStyle(inputs: inputs)),
            home: Scaffold(
              body: TextField(
                autofocus: true,
                decoration: const InputDecoration(hintText: '标题')
                    .withoutBorder(),
              ),
            ),
          ),
        );
        await tester.pump();
        final decoration = tester
            .widget<InputDecorator>(find.byType(InputDecorator))
            .decoration;
        expect(decoration.focusedBorder, InputBorder.none, reason: '$inputs');
        expect(decoration.enabledBorder, InputBorder.none, reason: '$inputs');
      }
    });

    testWidgets('Material 填充主题：常态无描边，聚焦画强调色描边，且无边框输入框不继承填充', (
      tester,
    ) async {
      final theme = _build(ThemeStyle.material);
      final inputTheme = theme.inputDecorationTheme;
      expect(inputTheme.filled, isTrue);
      expect(inputTheme.enabledBorder, isA<RoundedSuperellipseInputBorder>());
      expect(inputTheme.enabledBorder?.borderSide, BorderSide.none);
      expect(inputTheme.focusedBorder?.borderSide.color, theme.colorScheme.primary);

      await pump(tester, theme);
      expectStroke(tester, inputTheme.enabledBorder);

      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      expectStroke(tester, inputTheme.focusedBorder);

      // 无边框输入框清除默认填充与边框
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: TextField(
              autofocus: true,
              decoration: const InputDecoration(hintText: '标题').withoutBorder(),
            ),
          ),
        ),
      );
      await tester.pump();
      final decorator = tester.widget<InputDecorator>(
        find.byType(InputDecorator),
      );
      expect(decorator.decoration.filled, isFalse);
      expect(decorator.decoration.focusedBorder, InputBorder.none);
      expect(decorator.decoration.enabledBorder, InputBorder.none);
    });

    test('Checkbox / Radio / DropdownMenu 跟随主题超椭圆与控件色', () {
      for (final style in [ThemeStyle.material, ThemeRegistry.minimal.style]) {
        final theme = _build(style);
        expect(theme.checkboxTheme.shape, isA<RoundedSuperellipseBorder>());
        final expectedControl = style.controls == ControlStyle.ink
            ? theme.colorScheme.onSurface
            : theme.colorScheme.primary;
        expect(
          theme.checkboxTheme.fillColor?.resolve({WidgetState.selected}),
          expectedControl,
        );
        expect(
          theme.radioTheme.fillColor?.resolve({WidgetState.selected}),
          expectedControl,
        );
        expect(
          theme.dropdownMenuTheme.menuStyle?.shape?.resolve({}),
          isA<RoundedSuperellipseBorder>(),
        );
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
        ColorUtils.category('bad', vivid, fallback: Colors.teal),
        Colors.teal,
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
