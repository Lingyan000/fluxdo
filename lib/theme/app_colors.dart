import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show FluxdoRenderPalette;

import 'color_contrast.dart';

/// 主题语义色：ColorScheme 之外、随主题变化的颜色。
///
/// - 具名色相（[red]、[blue]……）：替代代码里直接写的 `Colors.red` 等，
///   保留 Material 色板的深浅档（`shade300`）写法；
/// - 代码块：底色与语法高亮表。
///
/// 生成式主题（Material / 简约）用 [AppColors.material]：色相就是
/// Flutter 的 `Colors.*` 原色板、高亮沿用 GitHub 配色，与引入本类之前
/// 逐像素一致。固定配色主题用 [AppColors.fromHues] 从主题色相表生成。
@immutable
class AppColors extends FluxThemeExtension<AppColors> {
  const AppColors({
    required this.hues,
    required this.accents,
    required this.codeBackground,
    required this.syntax,
    this.render = const FluxdoRenderPalette(),
  });

  /// 具名色相的完整色板。
  final Map<AppHue, FluxSwatch> hues;

  /// 具名色相的强调色板（对应 `Colors.redAccent` 等）。
  final Map<AppHue, FluxSwatch> accents;

  /// 代码块底色。
  final Color codeBackground;

  /// 语法高亮表（语义槽键 → 样式）。
  final Map<String, TextStyle> syntax;

  /// 注入渲染引擎的语义色（callout、点击数徽标）。
  final FluxdoRenderPalette render;

  FluxSwatch get red => hues[AppHue.red]!;
  FluxSwatch get pink => hues[AppHue.pink]!;
  FluxSwatch get purple => hues[AppHue.purple]!;
  FluxSwatch get deepPurple => hues[AppHue.deepPurple]!;
  FluxSwatch get indigo => hues[AppHue.indigo]!;
  FluxSwatch get blue => hues[AppHue.blue]!;
  FluxSwatch get lightBlue => hues[AppHue.lightBlue]!;
  FluxSwatch get cyan => hues[AppHue.cyan]!;
  FluxSwatch get teal => hues[AppHue.teal]!;
  FluxSwatch get green => hues[AppHue.green]!;
  FluxSwatch get lightGreen => hues[AppHue.lightGreen]!;
  FluxSwatch get lime => hues[AppHue.lime]!;
  FluxSwatch get yellow => hues[AppHue.yellow]!;
  FluxSwatch get amber => hues[AppHue.amber]!;
  FluxSwatch get orange => hues[AppHue.orange]!;
  FluxSwatch get deepOrange => hues[AppHue.deepOrange]!;
  FluxSwatch get brown => hues[AppHue.brown]!;
  FluxSwatch get grey => hues[AppHue.grey]!;
  FluxSwatch get blueGrey => hues[AppHue.blueGrey]!;

  FluxSwatch get redAccent => accents[AppHue.red]!;
  FluxSwatch get orangeAccent => accents[AppHue.orange]!;
  FluxSwatch get greenAccent => accents[AppHue.green]!;
  FluxSwatch get lightGreenAccent => accents[AppHue.lightGreen]!;

  /// Material 默认语义色（生成式主题）。
  factory AppColors.material(Brightness brightness) =>
      brightness == Brightness.light ? _materialLight : _materialDark;

  static final AppColors _materialLight = AppColors(
    hues: _materialHues,
    accents: _materialAccents,
    codeBackground: const Color(0xfff6f8fa),
    syntax: _githubSyntaxLight,
  );

  static final AppColors _materialDark = AppColors(
    hues: _materialHues,
    accents: _materialAccents,
    codeBackground: const Color(0xff282a36),
    syntax: _githubSyntaxDark,
  );

  static const Map<String, TextStyle> _githubSyntaxLight = {
    'root': TextStyle(color: Color(0xff24292e), backgroundColor: Color(0xffffffff)),
    'doctag': TextStyle(color: Color(0xffd73a49)),
    'keyword': TextStyle(color: Color(0xffd73a49)),
    'meta-keyword': TextStyle(color: Color(0xffd73a49)),
    'template-tag': TextStyle(color: Color(0xffd73a49)),
    'template-variable': TextStyle(color: Color(0xffd73a49)),
    'type': TextStyle(color: Color(0xffd73a49)),
    'variable.language_': TextStyle(color: Color(0xffd73a49)),
    'title': TextStyle(color: Color(0xff6f42c1)),
    'title.class_': TextStyle(color: Color(0xff6f42c1)),
    'title.class_.inherited__': TextStyle(color: Color(0xff6f42c1)),
    'title.function_': TextStyle(color: Color(0xff6f42c1)),
    'attr': TextStyle(color: Color(0xff005cc5)),
    'attribute': TextStyle(color: Color(0xff005cc5)),
    'literal': TextStyle(color: Color(0xff005cc5)),
    'meta': TextStyle(color: Color(0xff005cc5)),
    'number': TextStyle(color: Color(0xff005cc5)),
    'operator': TextStyle(color: Color(0xff005cc5)),
    'variable': TextStyle(color: Color(0xff005cc5)),
    'selector-attr': TextStyle(color: Color(0xff005cc5)),
    'selector-class': TextStyle(color: Color(0xff005cc5)),
    'selector-id': TextStyle(color: Color(0xff005cc5)),
    'regexp': TextStyle(color: Color(0xff032f62)),
    'string': TextStyle(color: Color(0xff032f62)),
    'meta-string': TextStyle(color: Color(0xff032f62)),
    'built_in': TextStyle(color: Color(0xffe36209)),
    'symbol': TextStyle(color: Color(0xffe36209)),
    'comment': TextStyle(color: Color(0xff6a737d)),
    'code': TextStyle(color: Color(0xff6a737d)),
    'formula': TextStyle(color: Color(0xff6a737d)),
    'name': TextStyle(color: Color(0xff22863a)),
    'quote': TextStyle(color: Color(0xff22863a)),
    'selector-tag': TextStyle(color: Color(0xff22863a)),
    'selector-pseudo': TextStyle(color: Color(0xff22863a)),
    'subst': TextStyle(color: Color(0xff24292e)),
    'section': TextStyle(color: Color(0xff005cc5), fontWeight: FontWeight.bold),
    'bullet': TextStyle(color: Color(0xff735c0f)),
    'emphasis': TextStyle(color: Color(0xff24292e), fontStyle: FontStyle.italic),
    'strong': TextStyle(color: Color(0xff24292e), fontWeight: FontWeight.bold),
    'addition': TextStyle(color: Color(0xff22863a), backgroundColor: Color(0xfff0fff4)),
    'deletion': TextStyle(color: Color(0xffb31d28), backgroundColor: Color(0xffffeef0)),
  };

  static const Map<String, TextStyle> _githubSyntaxDark = {
    'root': TextStyle(color: Color(0xffc9d1d9), backgroundColor: Color(0xff0d1117)),
    'doctag': TextStyle(color: Color(0xffff7b72)),
    'keyword': TextStyle(color: Color(0xffff7b72)),
    'meta-keyword': TextStyle(color: Color(0xffff7b72)),
    'template-tag': TextStyle(color: Color(0xffff7b72)),
    'template-variable': TextStyle(color: Color(0xffff7b72)),
    'type': TextStyle(color: Color(0xffff7b72)),
    'variable.language_': TextStyle(color: Color(0xffff7b72)),
    'title': TextStyle(color: Color(0xffd2a8ff)),
    'title.class_': TextStyle(color: Color(0xffd2a8ff)),
    'title.class_.inherited__': TextStyle(color: Color(0xffd2a8ff)),
    'title.function_': TextStyle(color: Color(0xffd2a8ff)),
    'attr': TextStyle(color: Color(0xff79c0ff)),
    'attribute': TextStyle(color: Color(0xff79c0ff)),
    'literal': TextStyle(color: Color(0xff79c0ff)),
    'meta': TextStyle(color: Color(0xff79c0ff)),
    'number': TextStyle(color: Color(0xff79c0ff)),
    'operator': TextStyle(color: Color(0xff79c0ff)),
    'variable': TextStyle(color: Color(0xff79c0ff)),
    'selector-attr': TextStyle(color: Color(0xff79c0ff)),
    'selector-class': TextStyle(color: Color(0xff79c0ff)),
    'selector-id': TextStyle(color: Color(0xff79c0ff)),
    'regexp': TextStyle(color: Color(0xffa5d6ff)),
    'string': TextStyle(color: Color(0xffa5d6ff)),
    'meta-string': TextStyle(color: Color(0xffa5d6ff)),
    'built_in': TextStyle(color: Color(0xffffa657)),
    'symbol': TextStyle(color: Color(0xffffa657)),
    'comment': TextStyle(color: Color(0xff8b949e)),
    'code': TextStyle(color: Color(0xff8b949e)),
    'formula': TextStyle(color: Color(0xff8b949e)),
    'name': TextStyle(color: Color(0xff7ee787)),
    'quote': TextStyle(color: Color(0xff7ee787)),
    'selector-tag': TextStyle(color: Color(0xff7ee787)),
    'selector-pseudo': TextStyle(color: Color(0xff7ee787)),
    'subst': TextStyle(color: Color(0xffc9d1d9)),
    'section': TextStyle(color: Color(0xff1f6feb), fontWeight: FontWeight.bold),
    'bullet': TextStyle(color: Color(0xfff2cc60)),
    'emphasis': TextStyle(color: Color(0xffc9d1d9), fontStyle: FontStyle.italic),
    'strong': TextStyle(color: Color(0xffc9d1d9), fontWeight: FontWeight.bold),
    'addition': TextStyle(color: Color(0xffaff5b4), backgroundColor: Color(0xff033a16)),
    'deletion': TextStyle(color: Color(0xffffdcd7), backgroundColor: Color(0xff67060c)),
  };

  static const Map<AppHue, FluxSwatch> _materialHues = {
    AppHue.red: FluxSwatches.red,
    AppHue.pink: FluxSwatches.pink,
    AppHue.purple: FluxSwatches.purple,
    AppHue.deepPurple: FluxSwatches.deepPurple,
    AppHue.indigo: FluxSwatches.indigo,
    AppHue.blue: FluxSwatches.blue,
    AppHue.lightBlue: FluxSwatches.lightBlue,
    AppHue.cyan: FluxSwatches.cyan,
    AppHue.teal: FluxSwatches.teal,
    AppHue.green: FluxSwatches.green,
    AppHue.lightGreen: FluxSwatches.lightGreen,
    AppHue.lime: FluxSwatches.lime,
    AppHue.yellow: FluxSwatches.yellow,
    AppHue.amber: FluxSwatches.amber,
    AppHue.orange: FluxSwatches.orange,
    AppHue.deepOrange: FluxSwatches.deepOrange,
    AppHue.brown: FluxSwatches.brown,
    AppHue.grey: FluxSwatches.grey,
    AppHue.blueGrey: FluxSwatches.blueGrey,
  };

  static const Map<AppHue, FluxSwatch> _materialAccents = {
    AppHue.red: FluxSwatches.redAccent,
    AppHue.orange: FluxSwatches.orangeAccent,
    AppHue.green: FluxSwatches.greenAccent,
    AppHue.lightGreen: FluxSwatches.lightGreenAccent,
  };

  /// 由固定配色主题的色相表生成。
  ///
  /// [base] 是主题提供的七个基础色相（红橙黄绿青蓝紫），其余具名色相
  /// 由相邻基础色相混合得到；灰阶来自主题的前景/背景，不带额外色相。
  /// 每个色相按 Material 色板的明暗档位展开：shade500 是主题原色，
  /// 往浅档与白混合、往深档与黑混合，调用方的 `shade300` 等写法照旧可用。
  factory AppColors.fromHues({
    required Map<AppHue, Color> base,
    required Brightness brightness,
    required Color surface,
    required Color onSurface,
    required Color onSurfaceVariant,
    required Color codeBackground,
  }) {
    // 色相常被直接当图标/文字色画在背景上，至少保证非文本对比度
    Color fit(Color c) => ColorContrast.ensure(c, surface, ColorContrast.graphic);
    Color pick(AppHue hue) => fit(base[hue]!);
    Color mix(AppHue a, AppHue b, double t) => Color.lerp(pick(a), pick(b), t)!;
    final grey = Color.lerp(onSurfaceVariant, surface, 0.25)!;
    final resolved = <AppHue, Color>{
      for (final hue in AppHue.basics) hue: pick(hue),
      AppHue.pink: base[AppHue.pink] != null
          ? pick(AppHue.pink)
          : mix(AppHue.red, AppHue.purple, 0.5),
      AppHue.deepPurple: mix(AppHue.purple, AppHue.blue, 0.2),
      AppHue.indigo: mix(AppHue.blue, AppHue.purple, 0.45),
      AppHue.lightBlue: mix(AppHue.cyan, AppHue.blue, 0.5),
      AppHue.teal: base[AppHue.teal] != null
          ? pick(AppHue.teal)
          : mix(AppHue.green, AppHue.cyan, 0.5),
      AppHue.lightGreen: mix(AppHue.green, AppHue.yellow, 0.3),
      AppHue.lime: mix(AppHue.yellow, AppHue.green, 0.35),
      AppHue.amber: mix(AppHue.yellow, AppHue.orange, 0.4),
      AppHue.deepOrange: mix(AppHue.orange, AppHue.red, 0.5),
      AppHue.brown: Color.lerp(pick(AppHue.orange), grey, 0.55)!,
      AppHue.grey: grey,
      AppHue.blueGrey: Color.lerp(grey, pick(AppHue.blue), 0.2)!,
    };
    final hues = {
      for (final e in resolved.entries) e.key: _swatch(e.value),
    };
    return AppColors(
      hues: hues,
      accents: {
        for (final hue in const [
          AppHue.red,
          AppHue.orange,
          AppHue.green,
          AppHue.lightGreen,
        ])
          hue: _accentSwatch(hues[hue]!),
      },
      codeBackground: codeBackground,
      render: FluxdoRenderPalette(
        blue: resolved[AppHue.blue]!,
        cyan: resolved[AppHue.cyan]!,
        teal: resolved[AppHue.teal]!,
        green: resolved[AppHue.green]!,
        orange: resolved[AppHue.orange]!,
        red: resolved[AppHue.red]!,
        purple: resolved[AppHue.purple]!,
        grey: grey,
        clickCountBackground: Color.alphaBlend(
          onSurfaceVariant.withValues(alpha: 0.14),
          surface,
        ),
        clickCountForeground: onSurfaceVariant,
      ),
      syntax: _syntaxFrom(
        resolved,
        fg: onSurface,
        muted: onSurfaceVariant,
        background: codeBackground,
      ),
    );
  }

  /// 以 [base] 为 shade500 展开 Material 档位。
  static FluxSwatch _swatch(Color base) {
    Color over(Color tint, double t) =>
        Color.alphaBlend(tint.withValues(alpha: t), base);
    const white = Color(0xFFFFFFFF);
    const black = Color(0xFF000000);
    return FluxSwatch(base.toARGB32(), {
      50: over(white, 0.90),
      100: over(white, 0.78),
      200: over(white, 0.60),
      300: over(white, 0.40),
      400: over(white, 0.20),
      500: base,
      600: over(black, 0.10),
      700: over(black, 0.22),
      800: over(black, 0.34),
      900: over(black, 0.48),
    });
  }

  static FluxSwatch _accentSwatch(FluxSwatch swatch) =>
      FluxSwatch(swatch.shade300.toARGB32(), {
        100: swatch.shade100,
        200: swatch.shade300,
        400: swatch.shade500,
        700: swatch.shade700,
      });

  /// 按 GitHub 主题的 scope 分组生成高亮表，颜色换成主题色相。
  /// 所有前景色对代码块底色补足正文对比度。
  static Map<String, TextStyle> _syntaxFrom(
    Map<AppHue, Color> hues, {
    required Color fg,
    required Color muted,
    required Color background,
  }) {
    TextStyle c(Color color, {FontWeight? weight, FontStyle? style}) =>
        TextStyle(
          color: ColorContrast.ensure(color, background, ColorContrast.text),
          fontWeight: weight,
          fontStyle: style,
        );
    final keyword = c(hues[AppHue.purple]!);
    final type = c(hues[AppHue.yellow]!);
    final function = c(hues[AppHue.blue]!);
    final attr = c(hues[AppHue.cyan]!);
    final number = c(hues[AppHue.orange]!);
    final string = c(hues[AppHue.green]!);
    final tag = c(hues[AppHue.red]!);
    final comment = c(muted, style: FontStyle.italic);
    final plain = c(fg);
    return {
      'root': plain,
      'doctag': keyword,
      'keyword': keyword,
      'meta-keyword': keyword,
      'template-tag': keyword,
      'template-variable': keyword,
      'variable.language_': keyword,
      'type': type,
      'built_in': type,
      'title.class_': type,
      'title.class_.inherited__': type,
      'title': function,
      'title.function_': function,
      'section': c(hues[AppHue.blue]!, weight: FontWeight.bold),
      'attr': attr,
      'attribute': attr,
      'meta': attr,
      'operator': attr,
      'selector-attr': attr,
      'selector-class': attr,
      'selector-id': attr,
      'selector-pseudo': attr,
      'literal': number,
      'number': number,
      'symbol': number,
      'bullet': number,
      'regexp': string,
      'string': string,
      'meta-string': string,
      'name': tag,
      'selector-tag': tag,
      'comment': comment,
      'code': comment,
      'formula': comment,
      'quote': comment,
      'variable': plain,
      'subst': plain,
      'emphasis': c(fg, style: FontStyle.italic),
      'strong': c(fg, weight: FontWeight.bold),
      'addition': string.copyWith(
        backgroundColor: hues[AppHue.green]!.withValues(alpha: 0.15),
      ),
      'deletion': tag.copyWith(
        backgroundColor: hues[AppHue.red]!.withValues(alpha: 0.15),
      ),
    };
  }

  @override
  AppColors copyWith({
    Map<AppHue, FluxSwatch>? hues,
    Map<AppHue, FluxSwatch>? accents,
    Color? codeBackground,
    Map<String, TextStyle>? syntax,
    FluxdoRenderPalette? render,
  }) => AppColors(
    hues: hues ?? this.hues,
    accents: accents ?? this.accents,
    codeBackground: codeBackground ?? this.codeBackground,
    syntax: syntax ?? this.syntax,
    render: render ?? this.render,
  );

  /// 主题切换时整体换档：色板与高亮表是离散的查找表，逐档插值没有
  /// 意义（也会让高亮缓存失效一整段动画），只对代码块底色做插值。
  @override
  AppColors lerp(covariant AppColors? other, double t) {
    if (other == null) return this;
    final base = t < 0.5 ? this : other;
    return base.copyWith(
      codeBackground: Color.lerp(codeBackground, other.codeBackground, t),
      render: render.lerp(other.render, t),
    );
  }
}

/// 具名色相（与 Material `Colors.*` 同名）。
enum AppHue {
  red,
  pink,
  purple,
  deepPurple,
  indigo,
  blue,
  lightBlue,
  cyan,
  teal,
  green,
  lightGreen,
  lime,
  yellow,
  amber,
  orange,
  deepOrange,
  brown,
  grey,
  blueGrey;

  /// 固定配色主题必须提供的基础色相（红橙黄绿青蓝紫）。
  static const List<AppHue> basics = [red, orange, yellow, green, cyan, blue, purple];

  /// 主题可额外提供、缺省时由基础色相混合的色相。
  static const List<AppHue> optionals = [pink, teal];
}

extension AppColorsTheme on FluxThemeData {
  /// 本主题的语义色；未注入时（测试、独立窗口）回退 Material 默认值。
  AppColors get appColors =>
      extension<AppColors>() ?? AppColors.material(brightness);
}

extension AppColorsContext on BuildContext {
  /// 当前主题的语义色，见 [AppColorsTheme.appColors]。
  AppColors get appColors => FluxTheme.of(this).appColors;
}
