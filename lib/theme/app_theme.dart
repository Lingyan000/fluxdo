import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show FluxdoRenderGlyph, FluxdoRenderIcons, FluxdoRenderStyle;

import '../models/content_display_style.dart';
import '../providers/theme_provider.dart';
import '../widgets/common/fullscreen_swipe_back.dart';
import 'app_colors.dart';
import 'color_contrast.dart';
import '../services/fonts/font_catalog.dart';
import 'render_host.dart';
import 'style_decorations.dart';
import 'theme_style.dart';

/// 窗口入口统一设置图标字体和渲染器的宿主适配。
class AppThemeBridge extends StatelessWidget {
  const AppThemeBridge({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => IconTheme(
    data: appIconThemeDefaults.merge(FluxTheme.of(context).iconTheme),
    child: AppRenderHost(child: child),
  );
}

Widget _buildLeading(BuildContext context, bool close) =>
    close ? const AppCloseButton() : const AppBackButton();

/// 页面转场装配：全平台支持 5 档高跟手转场（横向视差 / 景深卡片 / 静止覆盖 /
/// 缩放淡入 / 无动画），主力风格全程零整页 saveLayer；Android 同时响应三档预测式
/// 返回模式（原生卡片 / 跟随当前转场 / 关闭），移动端支持全屏侧滑返回（iOS 切换非默认
/// 转场且未开启全屏侧滑时仍保留左缘 24dp 跟手返回）。
AppRouteTransitions _buildAppRouteTransitions({
  required bool fullscreenSwipeBack,
  required PageTransitionStyle pageTransitionStyle,
  required PredictiveBackMode predictiveBackMode,
}) {
  final androidInner = PredictiveBackCupertinoPageTransitionsBuilder(
    style: pageTransitionStyle,
    predictiveBackMode: predictiveBackMode,
  );
  final PageTransitionsBuilder androidBuilder = fullscreenSwipeBack
      ? FullscreenSwipeBackTransitionsBuilder(androidInner)
      : androidInner;

  final desktopBuilder = AppPageTransitionsBuilder(style: pageTransitionStyle);

  final iosInner = AppPageTransitionsBuilder(style: pageTransitionStyle);
  final iosBuilder = FullscreenSwipeBackTransitionsBuilder(
    iosInner,
    edgeOnly: !fullscreenSwipeBack,
  );

  return AppRouteTransitions(
    builders: <TargetPlatform, PageTransitionsBuilder>{
      TargetPlatform.android: InterruptiblePageTransitionsBuilder(
        androidBuilder,
      ),
      TargetPlatform.iOS: InterruptiblePageTransitionsBuilder(iosBuilder),
      TargetPlatform.macOS: InterruptiblePageTransitionsBuilder(desktopBuilder),
      TargetPlatform.windows: InterruptiblePageTransitionsBuilder(
        desktopBuilder,
      ),
      TargetPlatform.linux: InterruptiblePageTransitionsBuilder(desktopBuilder),
    },
  );
}

/// 统一构建文本输入框的填充、描边和下划线风格。
FluxInputStyle _buildInputDecorationTheme(
  FluxPalette scheme,
  UiShapes shapes,
  InputStyle inputStyle,
  Color control,
) {
  final isDark = scheme.brightness == Brightness.dark;
  final floatingLabelStyle = WidgetStateTextStyle.resolveWith((states) {
    if (states.contains(WidgetState.error)) {
      return TextStyle(color: scheme.error);
    }
    if (states.contains(WidgetState.focused)) {
      return TextStyle(color: control);
    }
    if (states.contains(WidgetState.disabled)) {
      return TextStyle(color: scheme.onSurface.withValues(alpha: 0.38));
    }
    return TextStyle(color: scheme.onSurfaceVariant);
  });
  final hintStyle = TextStyle(
    color: scheme.onSurfaceVariant.withValues(alpha: 0.72),
  );

  switch (inputStyle) {
    case InputStyle.filled:
      final radius = shapes.borderRadius(12);
      FluxOutlineBorder border(BorderSide side) =>
          FluxOutlineBorder(borderRadius: radius, borderSide: side);
      return FluxInputStyle(
        filled: true,
        fillColor: WidgetStateColor.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return scheme.onSurface.withValues(alpha: 0.03);
          }
          if (states.contains(WidgetState.error)) {
            return scheme.errorContainer.withValues(
              alpha: isDark ? 0.22 : 0.28,
            );
          }
          if (states.contains(WidgetState.hovered)) {
            return scheme.onSurface.withValues(alpha: isDark ? 0.10 : 0.08);
          }
          if (states.contains(WidgetState.focused)) {
            return scheme.onSurface.withValues(alpha: isDark ? 0.09 : 0.07);
          }
          return scheme.onSurface.withValues(alpha: isDark ? 0.07 : 0.055);
        }),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 13,
        ),
        border: border(BorderSide.none),
        enabledBorder: border(BorderSide.none),
        disabledBorder: border(BorderSide.none),
        focusedBorder: border(BorderSide(color: control, width: 1.5)),
        errorBorder: border(BorderSide(color: scheme.error, width: 1.2)),
        focusedErrorBorder: border(BorderSide(color: scheme.error, width: 1.6)),
        floatingLabelStyle: floatingLabelStyle,
        hintStyle: hintStyle,
      );
    case InputStyle.outlined:
      final radius = shapes.borderRadius(10);
      FluxOutlineBorder border(BorderSide side) =>
          FluxOutlineBorder(borderRadius: radius, borderSide: side);
      return FluxInputStyle(
        filled: false,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 13,
        ),
        border: border(BorderSide(color: scheme.outlineVariant)),
        enabledBorder: border(BorderSide(color: scheme.outlineVariant)),
        disabledBorder: border(
          BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        ),
        focusedBorder: border(BorderSide(color: control, width: 1.5)),
        errorBorder: border(BorderSide(color: scheme.error, width: 1.2)),
        focusedErrorBorder: border(BorderSide(color: scheme.error, width: 1.6)),
        floatingLabelStyle: floatingLabelStyle,
        hintStyle: hintStyle,
      );
    case InputStyle.underline:
      return FluxInputStyle(
        filled: false,
        border: FluxUnderlineBorder(
          borderSide: BorderSide(color: scheme.outline),
        ),
        enabledBorder: FluxUnderlineBorder(
          borderSide: BorderSide(color: scheme.outline),
        ),
        disabledBorder: FluxUnderlineBorder(
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        focusedBorder: FluxUnderlineBorder(
          borderSide: BorderSide(color: control, width: 1.5),
        ),
        errorBorder: FluxUnderlineBorder(
          borderSide: BorderSide(color: scheme.error, width: 1.2),
        ),
        focusedErrorBorder: FluxUnderlineBorder(
          borderSide: BorderSide(color: scheme.error, width: 1.6),
        ),
        floatingLabelStyle: floatingLabelStyle,
        hintStyle: hintStyle,
      );
  }
}

/// 深色下小字和细线还会叠在卡片、引用和选中底色上。只校正对比度不足的
/// 前景，保留色相，并为小字抗锯齿留一些余量。实心控件继续用原始色对。
Color _accentForeground(FluxPalette scheme) {
  final primary = scheme.primary;
  if (scheme.brightness == Brightness.light) return primary;
  final surface = scheme.surfaceContainerHighest;
  if (ColorContrast.ratio(primary, surface) >= ColorContrast.text) {
    return primary;
  }
  return ColorContrast.ensure(primary, surface, 5.25);
}

/// 明暗两侧须注入相同的扩展类型，保证主题切换时可插值。
FluxThemeData buildAppTheme(
  FluxPalette scheme,
  AppColors colors,
  UiShapes shapes,
  ThemeState themeState, {
  required bool fullscreenSwipeBack,
  required bool pageBackground,
  PageTransitionStyle pageTransitionStyle = PageTransitionStyle.slideParallax,
  PredictiveBackMode predictiveBackMode = PredictiveBackMode.nativeCard,
  ThemeStyle style = ThemeStyle.material,
  ContentDisplayStyle contentDisplayStyle = ContentDisplayStyle.defaults,
}) {
  final fullShape = RoundedSuperellipseBorder(
    borderRadius: BorderRadius.all(shapes.radius(9999)),
  );
  final standard = style.hasMaterialComponents;
  final ink = style.controls == ControlStyle.ink;
  // 墨色控件：浅色下近黑、深色下近白，前景取页面底色
  final control = ink ? scheme.onSurface : scheme.primary;
  final onControl = ink ? scheme.surface : scheme.onPrimary;
  final hairline = scheme.outlineVariant;
  final filled = style.surfaces == SurfaceStyle.filled;
  // 容器底色：色块 = 沿用 Material 的容器色；描边 = 与页面同色；
  // 平铺 = 透明（让纸张纹理透出）；浮起 = 比页面底亮一级
  final cardColor = switch (style.surfaces) {
    SurfaceStyle.filled => scheme.surfaceContainerLow,
    SurfaceStyle.outlined => scheme.surface,
    SurfaceStyle.flat => FluxSwatches.transparent,
    SurfaceStyle.raised => raisedSurfaceColor(scheme),
  };
  // 浮层（对话框、弹层、菜单）需要实底：色块风格沿用 Material 默认；
  // 平铺风格取比纸面略亮的一层，浮起风格再比容器高一级
  final overlayColor = switch (style.surfaces) {
    SurfaceStyle.filled => null,
    SurfaceStyle.outlined => scheme.surface,
    SurfaceStyle.flat => scheme.surfaceContainerLowest,
    SurfaceStyle.raised => raisedOverlayColor(scheme),
  };
  // 栏（底部导航、侧栏）：色块风格靠 Material 的栏底色区分，其余与页面同色
  final barColor = pageBackground
      ? FluxSwatches.transparent
      : filled
      ? null
      : scheme.surface;
  final elevation = style.shadows ? null : 0.0;
  final hairlineSide = BorderSide(color: hairline);

  final navTint = style.navIndicator == NavIndicatorStyle.tint;
  final navBar = style.navIndicator == NavIndicatorStyle.bar;
  final dial = style.detail == DetailStyle.dial;
  final glazed = style.detail == DetailStyle.glaze;
  final overprint = style.detail == DetailStyle.overprint;
  final editorial = style.detail == DetailStyle.editorial;
  final navIndicatorColor = switch (style.navIndicator) {
    NavIndicatorStyle.pill => null,
    NavIndicatorStyle.tint when overprint => scheme.primaryContainer,
    NavIndicatorStyle.tint when glazed => scheme.secondaryContainer,
    NavIndicatorStyle.tint => scheme.onSurface.withValues(alpha: 0.08),
    NavIndicatorStyle.bar => scheme.primary,
  };
  final ShapeBorder? navIndicatorShape = switch (style.navIndicator) {
    NavIndicatorStyle.pill => null,
    NavIndicatorStyle.tint when overprint => OverprintBorder(
      ink: scheme.primary,
      borderRadius: shapes.borderRadius(10),
    ),
    NavIndicatorStyle.tint => detailBorder(
      style.detail,
      scheme,
      borderRadius: shapes.borderRadius(10),
    ),
    NavIndicatorStyle.bar when dial => const ShortBarIndicatorShape(
      width: 10,
      thickness: 3.5,
      dial: true,
    ),
    NavIndicatorStyle.bar => const ShortBarIndicatorShape(),
  };
  final navIconTheme = WidgetStateProperty.resolveWith(
    (s) => IconThemeData(
      color: s.contains(WidgetState.selected)
          ? scheme.onSurface
          : scheme.onSurfaceVariant,
    ),
  );
  final navLabel = WidgetStateProperty.resolveWith(
    (s) => TextStyle(
      color: s.contains(WidgetState.selected)
          ? scheme.onSurface
          : scheme.onSurfaceVariant,
      fontWeight: s.contains(WidgetState.selected)
          ? FontWeight.w600
          : FontWeight.w400,
    ),
  );

  final link = _accentForeground(scheme);
  final foreground = ink ? scheme.onSurface : link;
  final emphasis = FluxEmphasis(
    accent: foreground,
    selected: foreground,
    accentFill: control,
    selectedFill: control,
    link: link,
  );
  final base = FluxThemeData.standard(
    colorScheme: scheme,
    fontFamily: themeState.fontFamilyName,
    page: pageBackground ? FluxSwatches.transparent : null,
    inactiveTrack: standard ? null : scheme.surfaceContainerHighest,
    iconTheme: appIconThemeDefaults.copyWith(color: scheme.onSurface),
    shapes: shapes,
    extensions: [emphasis],
  );
  final textTheme = base.textTheme.copyWith(
    displayLarge: _titleFont(base.textTheme.displayLarge, style.titleFont),
    displayMedium: _titleFont(base.textTheme.displayMedium, style.titleFont),
    displaySmall: _titleFont(base.textTheme.displaySmall, style.titleFont),
    headlineLarge: _titleFont(base.textTheme.headlineLarge, style.titleFont),
    headlineMedium: _titleFont(base.textTheme.headlineMedium, style.titleFont),
    headlineSmall: _titleFont(base.textTheme.headlineSmall, style.titleFont),
    titleLarge: _titleFont(base.textTheme.titleLarge, style.titleFont),
    titleMedium: editorial
        ? _titleFont(
            base.textTheme.titleMedium,
            style.titleFont,
          )?.copyWith(fontWeight: FontWeight.w700)
        : null,
    labelSmall: dial || editorial
        ? base.textTheme.labelSmall?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          )
        : null,
  );

  final chip = FluxChipStyle(
    shape: RoundedSuperellipseBorder(borderRadius: shapes.borderRadius(8)),
  );
  final edge = style.shadows ? BorderSide.none : hairlineSide;
  final appBarColor = pageBackground
      ? WidgetStateColor.resolveWith(
          (states) => states.contains(WidgetState.scrolledUnder)
              ? scheme.surface
              : FluxSwatches.transparent,
        )
      : scheme.surface;
  final barIcons = appIconThemeDefaults.copyWith(color: base.colors.foreground);
  // 默认分段的选中文字落在滑块上，强调色与页面底色的对比度不能代表滑块上的可读性。
  final tabLabel = standard
      ? ColorContrast.ensure(
          foreground,
          scheme.brightness == Brightness.dark
              ? scheme.surfaceContainerHighest
              : scheme.surfaceContainerLowest,
          ColorContrast.text,
        )
      : scheme.onSurface;

  return base.copyWith(
    textTheme: standard ? null : textTheme,
    extensions: [
      colors,
      const FluxdoRenderIcons(builder: _buildRenderIcon),
      shapes,
      emphasis,
      _renderStyle(style, themeState.fontFamilyName, contentDisplayStyle),
      // 风格扩展两侧必须对称（FluxThemeData.lerp 对单边缺失不插值）
      style,
      FluxListGroupStyle(
        mode: switch (style.surfaces) {
          SurfaceStyle.filled => FluxListMode.segmented,
          SurfaceStyle.outlined || SurfaceStyle.raised => FluxListMode.outlined,
          SurfaceStyle.flat => FluxListMode.flat,
        },
        background: style.surfaces == SurfaceStyle.raised
            ? raisedSurfaceColor(scheme)
            : null,
      ),
      _buildAppRouteTransitions(
        fullscreenSwipeBack: fullscreenSwipeBack,
        pageTransitionStyle: pageTransitionStyle,
        predictiveBackMode: predictiveBackMode,
      ),
      _buildInputDecorationTheme(scheme, shapes, style.inputs, foreground),
      FluxBarStyle(
        leadingBuilder: _buildLeading,
        // 插画和纹理需要单独按底色确定状态栏图标对比度。
        systemOverlayStyle: pageBackground && !themeState.isTransparentActive
            ? AdaptiveSurfaceColors.overlay(scheme.surface, scheme.surface)
            : null,
        backgroundColor: appBarColor,
        surfaceTintColor: standard ? null : FluxSwatches.transparent,
        scrolledUnderElevation: elevation,
        iconTheme: barIcons,
        actionsIconTheme: barIcons,
      ),
      FluxCardStyle(
        color: cardColor,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: detailBorder(
          style.surfaces == SurfaceStyle.flat
              ? DetailStyle.plain
              : style.detail,
          scheme,
          borderRadius: shapes.borderRadius(12),
          side: style.surfaces.hasOutline ? hairlineSide : BorderSide.none,
        ),
      ),
      FluxDialogStyle(
        backgroundColor: overlayColor,
        surfaceTintColor: standard ? null : FluxSwatches.transparent,
        elevation: elevation,
        shape: RoundedSuperellipseBorder(
          borderRadius: shapes.borderRadius(standard ? 28 : 20),
          side: edge,
        ),
      ),
      FluxSheetStyle(
        backgroundColor: overlayColor,
        elevation: elevation,
        dragHandleColor: scheme.outline,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.vertical(top: shapes.radius(28)),
        ),
      ),
      FluxMenuStyle(
        color: overlayColor ?? scheme.surfaceContainerLow,
        elevation: elevation ?? FluxShadow.panelElevation,
        surfaceTintColor: FluxSwatches.transparent,
        menuPadding: const EdgeInsets.symmetric(
          vertical: FluxMenuStyle.verticalInset,
        ),
        shape: RoundedSuperellipseBorder(
          borderRadius: shapes.borderRadius(
            standard ? FluxMenuStyle.panelRadius : 12,
          ),
          side: edge,
        ),
      ),
      FluxButtonStyles(
        filled: overprint
            ? FluxButtonStyle(
                shape: WidgetStateProperty.resolveWith((states) {
                  if (states.contains(WidgetState.disabled) ||
                      states.contains(WidgetState.pressed)) {
                    return null;
                  }
                  return OverprintBorder(
                    ink: scheme.onSurface,
                    borderRadius: fullShape.borderRadius,
                  );
                }),
              )
            : null,
        outlined: standard
            ? null
            : FluxButtonStyle(
                foregroundColor: WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.disabled)
                      ? null
                      : scheme.onSurface,
                ),
              ),
      ),
      FluxFloatingButtonStyle(
        shape: overprint
            ? OverprintBorder(
                ink: scheme.onSurface,
                borderRadius: shapes.borderRadius(FluxShapes.fullThreshold),
              )
            : glazed
            ? detailBorder(
                style.detail,
                scheme,
                borderRadius: shapes.borderRadius(FluxShapes.fullThreshold),
                opacity: .48,
              )
            : null,
        backgroundColor: standard ? null : control,
        foregroundColor: standard ? null : onControl,
        elevation: elevation,
      ),
      FluxNavigationStyle(
        backgroundColor: barColor,
        surfaceTintColor: standard ? null : FluxSwatches.transparent,
        elevation: elevation,
        indicatorColor: navIndicatorColor,
        indicatorShape: navIndicatorShape ?? fullShape,
        iconTheme: navTint || navBar ? navIconTheme : null,
        labelTextStyle: navTint || navBar ? navLabel : null,
      ),
      if (standard) chip,
      if (!standard)
        chip.copyWith(
          shape: overprint
              ? WidgetStateOutlinedBorder.resolveWith(
                  (states) => states.contains(WidgetState.selected)
                      ? OverprintBorder(
                          ink: scheme.onSurface,
                          borderRadius: shapes.borderRadius(8),
                        )
                      : chip.shape,
                )
              : null,
          backgroundColor: FluxSwatches.transparent,
          selectedColor: control,
          checkmarkColor: onControl,
          side: WidgetStateBorderSide.resolveWith(
            (s) => BorderSide(
              color: s.contains(WidgetState.selected) ? control : hairline,
            ),
          ),
          // 只变标签颜色，保留用户选择的正文字体。
          labelStyle: (base.textTheme.labelLarge ?? const TextStyle()).copyWith(
            color: WidgetStateColor.resolveWith(
              (s) => s.contains(WidgetState.selected)
                  ? onControl
                  : scheme.onSurfaceVariant,
            ),
          ),
        ),
      if (standard && tabLabel != control) FluxTabStyle(labelColor: tabLabel),
      if (!standard)
        FluxTabStyle(
          indicator: switch (style.navIndicator) {
            NavIndicatorStyle.pill => null,
            NavIndicatorStyle.tint => BoxDecoration(
              border: Border(
                bottom: BorderSide(color: scheme.onSurface, width: 2),
              ),
            ),
            NavIndicatorStyle.bar when dial => ShortBarTabIndicator(
              color: scheme.primary,
              width: 10,
              thickness: 5,
              dial: true,
            ),
            NavIndicatorStyle.bar => ShortBarTabIndicator(
              color: scheme.primary,
            ),
          },
          indicatorSize: FluxTabIndicatorSize.label,
          labelColor: tabLabel,
          unselectedLabelColor: scheme.onSurfaceVariant,
          labelStyle: const TextStyle(fontWeight: FontWeight.w600),
        ),
    ],
  );
}

/// 标题字体的候选链：宋体 / 等宽 / 字体目录里的字体，带各平台回退。
///
/// 返回（首选字体, 回退链）。回退链末尾是通用字族名 `serif` /
/// `monospace`，调用方要把正文字体插在它前面（补标题字体缺的字，如等宽
/// 字体没有中文）。通用名必须放最后：它在不同引擎上可能映射到覆盖不全
/// 的字体，放前面会截走本该回退的字。
(String, List<String>, String?)? _titleFontChain(String? titleFont) {
  if (titleFont == null) return null;
  final candidates = switch (titleFont) {
    'serif' => <String>[
      // 下载了思源宋体时优先使用
      ?FontCatalog.byId('source-han-serif')?.family,
      'Songti SC',
      'STSong',
      'Noto Serif CJK SC',
      'Noto Serif SC',
      'SimSun',
    ],
    'mono' => <String>['FiraCode', 'Menlo', 'Consolas'],
    final id => <String>[?FontCatalog.byId(id)?.family],
  };
  if (candidates.isEmpty) return null;
  final generic = switch (titleFont) {
    'serif' => 'serif',
    'mono' => 'monospace',
    _ => null,
  };
  return (candidates.first, candidates.skip(1).toList(), generic);
}

TextStyle? _titleFont(TextStyle? style, String? titleFont) {
  final chain = _titleFontChain(titleFont);
  if (style == null || chain == null) return style;
  final (family, rest, generic) = chain;
  return style.copyWith(
    fontFamily: family,
    fontFamilyFallback: [
      ...rest,
      ?style.fontFamily,
      ...?style.fontFamilyFallback,
      ?generic,
    ],
  );
}

/// 阅读与编辑共用同一组图标。渲染包新增语义时由穷尽匹配提示宿主接入。
Widget _buildRenderIcon(FluxdoRenderGlyph glyph, {double? size, Color? color}) {
  final icon = switch (glyph) {
    FluxdoRenderGlyph.about => AppIcons.about,
    FluxdoRenderGlyph.add => AppIcons.add,
    FluxdoRenderGlyph.addPhoto => AppIcons.addPhoto,
    FluxdoRenderGlyph.alignCenter => AppIcons.alignCenter,
    FluxdoRenderGlyph.alignLeft => AppIcons.alignLeft,
    FluxdoRenderGlyph.alignRight => AppIcons.alignRight,
    FluxdoRenderGlyph.article => AppIcons.article,
    FluxdoRenderGlyph.audio => AppIcons.audio,
    FluxdoRenderGlyph.back => AppIcons.back,
    FluxdoRenderGlyph.blockSpoiler => AppIcons.blockSpoiler,
    FluxdoRenderGlyph.bold => AppIcons.bold,
    FluxdoRenderGlyph.boxChecked ||
    FluxdoRenderGlyph.todo => AppIcons.boxChecked,
    FluxdoRenderGlyph.boxUnchecked => AppIcons.boxUnchecked,
    FluxdoRenderGlyph.cancelCircle => AppIcons.cancelCircle,
    FluxdoRenderGlyph.carousel => AppIcons.carousel,
    FluxdoRenderGlyph.check => AppIcons.check,
    FluxdoRenderGlyph.checkCircle => AppIcons.checkCircle,
    FluxdoRenderGlyph.chevronDown => AppIcons.chevronDown,
    FluxdoRenderGlyph.chevronLeft => AppIcons.chevronLeft,
    FluxdoRenderGlyph.chevronRight => AppIcons.chevronRight,
    FluxdoRenderGlyph.clock => AppIcons.clock,
    FluxdoRenderGlyph.compose => AppIcons.compose,
    FluxdoRenderGlyph.copy => AppIcons.copy,
    FluxdoRenderGlyph.debug => AppIcons.debug,
    FluxdoRenderGlyph.down => AppIcons.down,
    FluxdoRenderGlyph.download => AppIcons.download,
    FluxdoRenderGlyph.dragHandle => AppIcons.dragHandle,
    FluxdoRenderGlyph.expand => AppIcons.expand,
    FluxdoRenderGlyph.film => AppIcons.film,
    FluxdoRenderGlyph.folder => AppIcons.folder,
    FluxdoRenderGlyph.forward => AppIcons.forward,
    FluxdoRenderGlyph.grid => AppIcons.grid,
    FluxdoRenderGlyph.hash => AppIcons.hash,
    FluxdoRenderGlyph.help => AppIcons.help,
    FluxdoRenderGlyph.idea => AppIcons.idea,
    FluxdoRenderGlyph.imageBroken => AppIcons.imageBroken,
    FluxdoRenderGlyph.italic => AppIcons.italic,
    FluxdoRenderGlyph.lab => AppIcons.lab,
    FluxdoRenderGlyph.lightning => AppIcons.lightning,
    FluxdoRenderGlyph.listView => AppIcons.listView,
    FluxdoRenderGlyph.moreHoriz => AppIcons.moreHoriz,
    FluxdoRenderGlyph.network => AppIcons.network,
    FluxdoRenderGlyph.note => AppIcons.note,
    FluxdoRenderGlyph.numberedList => AppIcons.numberedList,
    FluxdoRenderGlyph.openInNew => AppIcons.openInNew,
    FluxdoRenderGlyph.photo => AppIcons.photo,
    FluxdoRenderGlyph.play => AppIcons.play,
    FluxdoRenderGlyph.playCircle => AppIcons.playCircle,
    FluxdoRenderGlyph.poll => AppIcons.poll,
    FluxdoRenderGlyph.quote => AppIcons.quote,
    FluxdoRenderGlyph.sourceCode => AppIcons.sourceCode,
    FluxdoRenderGlyph.strikethrough => AppIcons.strikethrough,
    FluxdoRenderGlyph.tableOfContents => AppIcons.tableOfContents,
    FluxdoRenderGlyph.tag => AppIcons.tag,
    FluxdoRenderGlyph.textLines => AppIcons.textLines,
    FluxdoRenderGlyph.trash => AppIcons.trash,
    FluxdoRenderGlyph.up => AppIcons.up,
    FluxdoRenderGlyph.video => AppIcons.video,
    FluxdoRenderGlyph.warning => AppIcons.warning,
  };
  return AppIcon(icon, size: size, color: color);
}

/// 帖子正文的排版风格（标题字体、引用块外观、内容展示偏好）。
/// 设计依据: docs/post-typography.md
FluxdoRenderStyle _renderStyle(
  ThemeStyle style,
  String? bodyFamily,
  ContentDisplayStyle contentDisplayStyle,
) {
  final chain = _titleFontChain(style.titleFont);
  final bar = style.quote == QuoteStyle.bar;
  return FluxdoRenderStyle(
    headingFontFamily: chain?.$1,
    headingFontFamilyFallback: chain == null
        ? null
        : [...chain.$2, ?bodyFamily, ?chain.$3],
    quoteBackground: !bar,
    quoteBarWidth: bar && style.detail != DetailStyle.editorial ? 2 : 3,
    tableStyle: contentDisplayStyle.tableStyle,
    tableWidthMode: contentDisplayStyle.tableWidthMode,
    tableScrollPhysics: directionalHorizontalScrollPhysics,
  );
}
