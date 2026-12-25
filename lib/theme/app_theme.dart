import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoPageTransitionsBuilder;
import 'package:material_ui/material_ui.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show FluxdoRenderGlyph, FluxdoRenderIcons, FluxdoRenderStyle;
import 'package:m3e_ui/m3e_ui.dart';

import '../models/content_display_style.dart';
import '../providers/theme_provider.dart';
import '../widgets/common/fullscreen_swipe_back.dart';
import 'app_colors.dart';
import '../services/fonts/font_catalog.dart';
import 'shape_presets.dart';
import 'style_decorations.dart';
import 'theme_style.dart';

/// 旧 Material 的兼容层会重建 IconTheme，需要在其内部恢复应用的图标主题。
class AppThemeBridge extends StatelessWidget {
  const AppThemeBridge({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final icons = appIconThemeDefaults.merge(Theme.of(context).iconTheme);
    // ignore: deprecated_member_use
    return MaterialUiCompatibilityBridge(
      child: IconTheme(data: icons, child: child),
    );
  }
}

/// 页面转场装配：全平台支持 5 档高跟手转场（横向视差 / 景深卡片 / 静止覆盖 /
/// 缩放淡入 / 无动画），主力风格全程零整页 saveLayer；Android 同时响应三档预测式
/// 返回模式（原生卡片 / 跟随当前转场 / 关闭），移动端支持全屏侧滑返回（iOS 切换非默认
/// 转场且未开启全屏侧滑时仍保留左缘 24dp 跟手返回）。
PageTransitionsTheme _buildPageTransitionsTheme({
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

  final PageTransitionsBuilder desktopBuilder =
      pageTransitionStyle == PageTransitionStyle.slideParallax
      ? const CupertinoPageTransitionsBuilder()
      : AppPageTransitionsBuilder(style: pageTransitionStyle);

  final iosInner = AppPageTransitionsBuilder(style: pageTransitionStyle);
  final hasSystemEdge = pageTransitionStyle == PageTransitionStyle.slideParallax;
  final PageTransitionsBuilder iosBuilder =
      !fullscreenSwipeBack && hasSystemEdge
      ? iosInner
      : FullscreenSwipeBackTransitionsBuilder(
          iosInner,
          edgeOnly: !fullscreenSwipeBack,
        );

  return PageTransitionsTheme(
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

/// M3E 按钮按压形变,参数对照 Compose ButtonSmallTokens 标准:
/// ContainerShapeRound = CornerFull(Stadium)→ PressedContainerShape =
/// CornerSmall(8dp)。形状插值由 Material 内部 ImplicitlyAnimatedWidget
/// 完成,theme 注入全局生效;时长对齐规格用的 DefaultEffects 弹簧
/// (spring(1.0, 1600) 收敛 ≈180ms,规格注释明确"不允许过冲",
/// Material 的 fastOutSlowIn 曲线正好同为无过冲缓动)。
ButtonStyle _m3ePressedShapeStyle(UiShapes shapes) => ButtonStyle(
  animationDuration: const Duration(milliseconds: 180),
  shape: WidgetStateProperty.resolveWith(
    (states) => states.contains(WidgetState.pressed)
        ? RoundedSuperellipseBorder(borderRadius: shapes.borderRadius(8))
        : RoundedSuperellipseBorder(
            borderRadius: BorderRadius.all(shapes.radius(9999)),
          ),
  ),
);

/// IconButton 版本:在按压形变之上叠加 selected 态形状(Compose
/// IconToggleButtonShapes 语义:pressed > checked > 默认)。选中的
/// 切换图标按钮从全圆变小圆角方,给 36 处 isSelected 调用点免费的
/// M3E 切换标志动效;时长同 DefaultEffects。
ButtonStyle _m3eIconButtonShapeStyle(UiShapes shapes) => ButtonStyle(
  animationDuration: const Duration(milliseconds: 180),
  shape: WidgetStateProperty.resolveWith((states) {
    if (states.contains(WidgetState.pressed)) {
      return RoundedSuperellipseBorder(borderRadius: shapes.borderRadius(8));
    }
    if (states.contains(WidgetState.selected)) {
      return RoundedSuperellipseBorder(borderRadius: shapes.borderRadius(12));
    }
    return RoundedSuperellipseBorder(
      borderRadius: BorderRadius.all(shapes.radius(9999)),
    );
  }),
);

/// 图标按钮的统一配色：操作图标一律用次要色，选中态用选中 token。
///
/// 不设这一层时，Flutter 会把全局 `iconTheme`（正文图标的 onSurface）
/// 灌给没显式设色的图标按钮，与显式写次要色的按钮同处一行时深浅不一。
/// 顶栏图标由 AppBar 的图标主题覆盖，仍是强调色。
ButtonStyle _iconButtonColors(ColorScheme scheme, UiEmphasis emphasis) =>
    IconButton.styleFrom(foregroundColor: scheme.onSurfaceVariant).copyWith(
      foregroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return scheme.onSurface.withValues(alpha: 0.38);
        }
        if (states.contains(WidgetState.selected)) return emphasis.selected;
        return scheme.onSurfaceVariant;
      }),
    );

/// 统一构建三档输入框风格（填充 / 描边 / 下划线），保证 TextField 与
/// AppDropdownFormField 在全主题与明暗/纯黑模式下视觉一致。
InputDecorationThemeData _buildInputDecorationTheme(
  ColorScheme scheme,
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
      RoundedSuperellipseInputBorder border(BorderSide side) =>
          RoundedSuperellipseInputBorder(borderRadius: radius, borderSide: side);
      return InputDecorationThemeData(
        filled: true,
        fillColor: WidgetStateColor.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return scheme.onSurface.withValues(alpha: 0.03);
          }
          if (states.contains(WidgetState.error)) {
            return scheme.errorContainer.withValues(alpha: isDark ? 0.22 : 0.28);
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
      RoundedSuperellipseInputBorder border(BorderSide side) =>
          RoundedSuperellipseInputBorder(borderRadius: radius, borderSide: side);
      return InputDecorationThemeData(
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
      return InputDecorationThemeData(
        filled: false,
        border: UnderlineInputBorder(
          borderSide: BorderSide(color: scheme.outline),
        ),
        enabledBorder: UnderlineInputBorder(
          borderSide: BorderSide(color: scheme.outline),
        ),
        disabledBorder: UnderlineInputBorder(
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        focusedBorder: UnderlineInputBorder(
          borderSide: BorderSide(color: control, width: 1.5),
        ),
        errorBorder: UnderlineInputBorder(
          borderSide: BorderSide(color: scheme.error, width: 1.2),
        ),
        focusedErrorBorder: UnderlineInputBorder(
          borderSide: BorderSide(color: scheme.error, width: 1.6),
        ),
        floatingLabelStyle: floatingLabelStyle,
        hintStyle: hintStyle,
      );
  }
}

CheckboxThemeData _buildCheckboxTheme(
  ColorScheme scheme,
  UiShapes shapes,
  Color control,
  Color onControl,
) => CheckboxThemeData(
  shape: RoundedSuperellipseBorder(borderRadius: shapes.borderRadius(5)),
  side: WidgetStateBorderSide.resolveWith((states) {
    if (states.contains(WidgetState.selected)) return null;
    if (states.contains(WidgetState.disabled)) {
      return BorderSide(
        color: scheme.onSurface.withValues(alpha: 0.38),
        width: 1.6,
      );
    }
    return BorderSide(color: scheme.outline, width: 1.6);
  }),
  fillColor: WidgetStateProperty.resolveWith((states) {
    if (states.contains(WidgetState.disabled)) {
      return states.contains(WidgetState.selected)
          ? scheme.onSurface.withValues(alpha: 0.38)
          : Colors.transparent;
    }
    if (states.contains(WidgetState.selected)) return control;
    return Colors.transparent;
  }),
  checkColor: WidgetStatePropertyAll(onControl),
);

RadioThemeData _buildRadioTheme(ColorScheme scheme, Color control) =>
    RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return scheme.onSurface.withValues(alpha: 0.38);
        }
        if (states.contains(WidgetState.selected)) return control;
        return scheme.onSurfaceVariant;
      }),
    );

DropdownMenuThemeData _buildDropdownMenuTheme(
  ColorScheme scheme,
  UiShapes shapes,
  InputDecorationThemeData inputTheme, {
  Color? surfaceColor,
  double? elevation,
  BorderSide side = BorderSide.none,
}) => DropdownMenuThemeData(
  inputDecorationTheme: inputTheme,
  menuStyle: MenuStyle(
    backgroundColor: WidgetStatePropertyAll(
      surfaceColor ?? scheme.surfaceContainerLow,
    ),
    surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
    elevation: WidgetStatePropertyAll(elevation ?? 6),
    shadowColor: WidgetStatePropertyAll(scheme.shadow.withValues(alpha: 0.22)),
    padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
    shape: WidgetStatePropertyAll(
      RoundedSuperellipseBorder(
        borderRadius: shapes.borderRadius(16),
        side: side,
      ),
    ),
  ),
);

/// light/dark 共用的 ThemeData 装配(两侧必须对称,尤其 M3eFlags ——
/// ThemeData.lerp 对单边缺失的 extension 不插值而是瞬时并入)。
ThemeData buildAppTheme(
  ColorScheme scheme,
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
  final m3e = themeState.m3eEnabled;
  final fullShape = RoundedSuperellipseBorder(
    borderRadius: BorderRadius.all(shapes.radius(9999)),
  );
  final roundButtonStyle = ButtonStyle(
    shape: WidgetStatePropertyAll(fullShape),
  );
  final buttonStyle = m3e ? _m3ePressedShapeStyle(shapes) : roundButtonStyle;
  // 强调 token：墨色控件的主题里，入口图标与选中标记一起换成墨色
  final inkControls = style.controls == ControlStyle.ink;
  final emphasisColor = inkControls ? scheme.onSurface : scheme.primary;
  final onEmphasisColor = inkControls ? scheme.surface : scheme.onPrimary;
  final emphasis = UiEmphasis(accent: emphasisColor, selected: emphasisColor);
  final baseInputTheme = _buildInputDecorationTheme(
    scheme,
    shapes,
    InputStyle.filled,
    emphasisColor,
  );
  final base = ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    fontFamily: themeState.fontFamilyName,
    // 页面背景（自定义背景、主题纹理）：脚手架让出底色，由各页面独立的
    // 背景层显示；阅读内容通过 PageBackgroundScope 选择透明填充
    scaffoldBackgroundColor: pageBackground ? Colors.transparent : null,
    pageTransitionsTheme: _buildPageTransitionsTheme(
      fullscreenSwipeBack: fullscreenSwipeBack,
      pageTransitionStyle: pageTransitionStyle,
      predictiveBackMode: predictiveBackMode,
    ),
    iconTheme: appIconThemeDefaults.copyWith(color: scheme.onSurface),
    primaryIconTheme: appIconThemeDefaults.copyWith(color: scheme.onPrimary),
    actionIconTheme: const ActionIconThemeData(
      backButtonIconBuilder: _buildBackIcon,
    ),
    // 操作入口使用强调色；正文辅助图标仍继承 onSurface，业务状态可显式覆写。
    appBarTheme: AppBarThemeData(
      // 透明顶栏的颜色无法表示下方插画或纹理的明暗。内置背景沿用主题底色
      // 选择状态栏图标，用户壁纸仍保留原本的处理。
      systemOverlayStyle: pageBackground && !themeState.isTransparentActive
          ? AdaptiveSurfaceColors.overlay(scheme.surface, scheme.surface)
          : null,
      iconTheme: appIconThemeDefaults.copyWith(color: emphasis.accent),
      actionsIconTheme: appIconThemeDefaults.copyWith(color: emphasis.accent),
    ),
    listTileTheme: ListTileThemeData(iconColor: emphasis.accent),
    extensions: [
      M3eFlags(enabled: m3e),
      colors,
      colors.render,
      const FluxdoRenderIcons(builder: _buildRenderIcon),
      shapes,
      shapes.render,
      emphasis,
      _renderStyle(style, themeState.fontFamilyName, contentDisplayStyle),
      // 风格扩展两侧必须对称（ThemeData.lerp 对单边缺失不插值）
      style,
      SegmentedCardStyle(
        mode: switch (style.surfaces) {
          SurfaceStyle.filled => SegmentedCardMode.segmented,
          SurfaceStyle.outlined ||
          SurfaceStyle.raised => SegmentedCardMode.outlined,
          SurfaceStyle.flat => SegmentedCardMode.flat,
        },
        background: style.surfaces == SurfaceStyle.raised
            ? raisedSurfaceColor(scheme)
            : null,
      ),
    ],
    // year2023: false 启用进度条/滑块的 M3E 翻新(圆角端点/track gap/
    // stop indicator/16dp 滑轨+竖条 thumb)。字段虽标记 deprecated,但
    // trackGap 等新样式只由它驱动,官方 M3E 独立包落地前只能走这里。
    // circularTrackPadding 归零:新样式默认 4dp 内边距会把存量
    // SizedBox(20) 小圈的可画区吃掉 8dp。
    // ignore: deprecated_member_use
    progressIndicatorTheme: ProgressIndicatorThemeData(
      // ignore: deprecated_member_use
      year2023: !m3e,
      circularTrackPadding: EdgeInsets.zero,
    ),
    // ignore: deprecated_member_use
    sliderTheme: SliderThemeData(year2023: !m3e),
    filledButtonTheme: FilledButtonThemeData(style: buttonStyle),
    elevatedButtonTheme: ElevatedButtonThemeData(style: buttonStyle),
    outlinedButtonTheme: OutlinedButtonThemeData(style: buttonStyle),
    textButtonTheme: TextButtonThemeData(style: buttonStyle),
    iconButtonTheme: IconButtonThemeData(
      style: (m3e ? _m3eIconButtonShapeStyle(shapes) : roundButtonStyle).merge(
        _iconButtonColors(scheme, emphasis),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(indicatorShape: fullShape),
    navigationRailTheme: NavigationRailThemeData(indicatorShape: fullShape),
    tooltipTheme: TooltipThemeData(
      decoration: ShapeDecoration(
        color: scheme.inverseSurface,
        shape: RoundedSuperellipseBorder(borderRadius: shapes.borderRadius(4)),
      ),
      textStyle: TextStyle(color: scheme.onInverseSurface),
    ),
    dialogTheme: DialogThemeData(
      shape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.all(shapes.radius(28)),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      shape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.vertical(top: shapes.radius(28)),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      shape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.all(shapes.radius(16)),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(style: roundButtonStyle),
    searchBarTheme: SearchBarThemeData(
      shape: WidgetStatePropertyAll(fullShape),
    ),
    chipTheme: ChipThemeData(
      shape: RoundedSuperellipseBorder(borderRadius: shapes.borderRadius(8)),
    ),
    snackBarTheme: SnackBarThemeData(
      shape: RoundedSuperellipseBorder(borderRadius: shapes.borderRadius(4)),
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        shape: WidgetStatePropertyAll(
          RoundedSuperellipseBorder(borderRadius: shapes.borderRadius(4)),
        ),
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      shape: RoundedSuperellipseBorder(borderRadius: shapes.borderRadius(12)),
      color: scheme.surfaceContainerLow,
      margin: EdgeInsets.zero,
    ),
    popupMenuTheme: PopupMenuThemeData(
      shape: RoundedSuperellipseBorder(borderRadius: shapes.borderRadius(20)),
      elevation: 3,
      color: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      menuPadding: const EdgeInsets.symmetric(vertical: 8),
    ),
    inputDecorationTheme: baseInputTheme,
    checkboxTheme: _buildCheckboxTheme(
      scheme,
      shapes,
      emphasisColor,
      onEmphasisColor,
    ),
    radioTheme: _buildRadioTheme(scheme, emphasisColor),
    dropdownMenuTheme: _buildDropdownMenuTheme(
      scheme,
      shapes,
      baseInputTheme,
      side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.32)),
    ),
  );
  final themed = style.hasMaterialComponents
      ? base
      : _applyStyle(base, scheme, shapes, style, buttonStyle);
  return pageBackground ? _revealPageBackground(themed, scheme) : themed;
}

/// 有页面背景时，页面级的栏让背景透出来：
/// - 标题栏平时透明，内容滚到它下面时（scrolledUnder）才换成不透明底色，
///   不会透出滚动内容；
/// - 底部导航透明（底下由 [PageBackdrop] 垫一层对齐的背景副本）；
/// - 侧边导航与内容并排、不重叠，直接透明。
/// 阅读内容通过 PageBackgroundScope.contentColor 透出背景，面板、菜单
/// 等覆盖内容的表面使用各自的组件主题。
ThemeData _revealPageBackground(ThemeData theme, ColorScheme scheme) {
  final opaque = theme.appBarTheme.backgroundColor ?? scheme.surface;
  return theme.copyWith(
    appBarTheme: theme.appBarTheme.copyWith(
      backgroundColor: WidgetStateColor.resolveWith(
        (states) => states.contains(WidgetState.scrolledUnder)
            ? opaque
            : Colors.transparent,
      ),
    ),
    navigationBarTheme: theme.navigationBarTheme.copyWith(
      backgroundColor: Colors.transparent,
    ),
    navigationRailTheme: theme.navigationRailTheme.copyWith(
      backgroundColor: Colors.transparent,
    ),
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

Widget _buildBackIcon(BuildContext context) => AppIcon(AppIcons.back);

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
    FluxdoRenderGlyph.boxChecked || FluxdoRenderGlyph.todo => AppIcons.boxChecked,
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

/// 按界面风格调整组件主题（Material 风格不经过这里，外观保持不变）。
ThemeData _applyStyle(
  ThemeData base,
  ColorScheme scheme,
  UiShapes shapes,
  ThemeStyle style,
  ButtonStyle buttonStyle,
) {
  final ink = style.controls == ControlStyle.ink;
  // 墨色控件：浅色下近黑、深色下近白，前景取页面底色
  final control = ink ? scheme.onSurface : scheme.primary;
  final onControl = ink ? scheme.surface : scheme.onPrimary;
  final hairline = scheme.outlineVariant;
  final filled = style.surfaces == SurfaceStyle.filled;
  // 容器底色：色块 = 沿用 Material 的容器色；描边 = 与页面同色；
  // 平铺 = 透明（让纸张纹理透出）；浮起 = 比页面底亮一级
  final cardColor = switch (style.surfaces) {
    SurfaceStyle.filled => base.cardTheme.color,
    SurfaceStyle.outlined => scheme.surface,
    SurfaceStyle.flat => Colors.transparent,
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
  final barColor = filled ? null : scheme.surface;
  final elevation = style.shadows ? null : 0.0;
  final hairlineSide = BorderSide(color: hairline);

  WidgetStateProperty<Color?> selectedColor(Color on, Color? off) =>
      WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? on : off,
      );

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
      fontSize: 12,
      color: s.contains(WidgetState.selected)
          ? scheme.onSurface
          : scheme.onSurfaceVariant,
      fontWeight: s.contains(WidgetState.selected)
          ? FontWeight.w600
          : FontWeight.w400,
    ),
  );

  final styledInputTheme = _buildInputDecorationTheme(
    scheme,
    shapes,
    style.inputs,
    control,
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

  return base.copyWith(
    textTheme: textTheme,
    dividerTheme: DividerThemeData(color: hairline, thickness: 0.6, space: 1),
    appBarTheme: base.appBarTheme.copyWith(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: style.shadows ? null : 0,
    ),
    listTileTheme: ink
        ? base.listTileTheme.copyWith(iconColor: scheme.onSurfaceVariant)
        : null,
    cardTheme: base.cardTheme.copyWith(
      color: cardColor,
      elevation: 0,
      shape: detailBorder(
        style.surfaces == SurfaceStyle.flat ? DetailStyle.plain : style.detail,
        scheme,
        borderRadius: shapes.borderRadius(12),
        side: filled ? BorderSide.none : hairlineSide,
      ),
    ),
    dialogTheme: base.dialogTheme.copyWith(
      backgroundColor: overlayColor,
      surfaceTintColor: Colors.transparent,
      elevation: elevation,
      shape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.all(shapes.radius(20)),
        side: style.shadows ? BorderSide.none : hairlineSide,
      ),
    ),
    bottomSheetTheme: base.bottomSheetTheme.copyWith(
      backgroundColor: overlayColor,
      modalBackgroundColor: overlayColor,
      surfaceTintColor: Colors.transparent,
      elevation: elevation,
      modalElevation: elevation,
      dragHandleColor: scheme.outline,
    ),
    popupMenuTheme: base.popupMenuTheme.copyWith(
      color: overlayColor,
      elevation: style.shadows ? null : 0,
      shape: RoundedSuperellipseBorder(
        borderRadius: shapes.borderRadius(12),
        side: style.shadows ? BorderSide.none : hairlineSide,
      ),
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: overlayColor == null
            ? null
            : WidgetStatePropertyAll(overlayColor),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: WidgetStatePropertyAll(elevation),
        shape: WidgetStatePropertyAll(
          RoundedSuperellipseBorder(
            borderRadius: shapes.borderRadius(10),
            side: style.shadows ? BorderSide.none : hairlineSide,
          ),
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: ButtonStyle(
        shape: overprint
            ? WidgetStateProperty.resolveWith((states) {
                final shape = buttonStyle.shape?.resolve(states);
                if (shape is! RoundedSuperellipseBorder ||
                    states.contains(WidgetState.disabled) ||
                    states.contains(WidgetState.pressed)) {
                  return shape;
                }
                return OverprintBorder(
                  ink: scheme.onSurface,
                  borderRadius: shape.borderRadius,
                );
              })
            : null,
        backgroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled)
              ? scheme.onSurface.withValues(alpha: 0.12)
              : control,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled)
              ? scheme.onSurface.withValues(alpha: 0.38)
              : onControl,
        ),
      ).merge(buttonStyle),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ButtonStyle(
        elevation: const WidgetStatePropertyAll(0),
        backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
        foregroundColor: WidgetStatePropertyAll(scheme.onSurface),
      ).merge(buttonStyle),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStatePropertyAll(scheme.onSurface),
        side: WidgetStateProperty.resolveWith(
          (s) => BorderSide(
            color: s.contains(WidgetState.disabled) ? hairline : scheme.outline,
          ),
        ),
      ).merge(buttonStyle),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(foregroundColor: WidgetStatePropertyAll(control))
          .merge(buttonStyle),
    ),
    floatingActionButtonTheme: base.floatingActionButtonTheme.copyWith(
      shape: overprint
          ? OverprintBorder(
              ink: scheme.onSurface,
              borderRadius: shapes.borderRadius(16),
            )
          : glazed
          ? detailBorder(
              style.detail,
              scheme,
              borderRadius: shapes.borderRadius(16),
              opacity: .48,
            )
          : null,
      backgroundColor: control,
      foregroundColor: onControl,
      elevation: elevation,
      focusElevation: elevation,
      hoverElevation: elevation,
      highlightElevation: elevation,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: selectedColor(onControl, null),
      trackColor: selectedColor(control, null),
      trackOutlineColor: selectedColor(control, null),
    ),
    checkboxTheme: _buildCheckboxTheme(scheme, shapes, control, onControl),
    radioTheme: _buildRadioTheme(scheme, control),
    dropdownMenuTheme: _buildDropdownMenuTheme(
      scheme,
      shapes,
      styledInputTheme,
      surfaceColor: overlayColor,
      elevation: elevation,
      side: style.shadows
          ? BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.32))
          : hairlineSide,
    ),
    chipTheme: base.chipTheme.copyWith(
      shape: overprint
          ? WidgetStateOutlinedBorder.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? OverprintBorder(
                      ink: scheme.onSurface,
                      borderRadius: shapes.borderRadius(8),
                    )
                  : base.chipTheme.shape,
            )
          : null,
      backgroundColor: Colors.transparent,
      selectedColor: control,
      checkmarkColor: onControl,
      side: WidgetStateBorderSide.resolveWith(
        (s) => BorderSide(
          color: s.contains(WidgetState.selected) ? control : hairline,
        ),
      ),
      // RawChip 只对 labelStyle 的 color 做状态解析，需用 WidgetStateColor
      // 只换颜色，保留主题的字体（否则会丢掉用户选的正文字体）
      labelStyle: (base.textTheme.labelLarge ?? const TextStyle()).copyWith(
        color: WidgetStateColor.resolveWith(
          (s) => s.contains(WidgetState.selected)
              ? onControl
              : scheme.onSurfaceVariant,
        ),
      ),
    ),
    navigationBarTheme: base.navigationBarTheme.copyWith(
      backgroundColor: barColor,
      surfaceTintColor: Colors.transparent,
      elevation: elevation,
      indicatorColor: navIndicatorColor,
      indicatorShape: navIndicatorShape,
      iconTheme: navTint || navBar ? navIconTheme : null,
      labelTextStyle: navTint || navBar ? navLabel : null,
    ),
    navigationRailTheme: base.navigationRailTheme.copyWith(
      backgroundColor: barColor,
      indicatorColor: navIndicatorColor,
      indicatorShape: navIndicatorShape,
      selectedIconTheme: IconThemeData(color: scheme.onSurface),
      unselectedIconTheme: IconThemeData(color: scheme.onSurfaceVariant),
    ),
    tabBarTheme: TabBarThemeData(
      indicator: switch (style.navIndicator) {
        NavIndicatorStyle.pill => null,
        NavIndicatorStyle.tint => UnderlineTabIndicator(
          borderSide: BorderSide(color: scheme.onSurface, width: 2),
        ),
        NavIndicatorStyle.bar when dial => ShortBarTabIndicator(
          color: scheme.primary,
          width: 10,
          thickness: 5,
          dial: true,
        ),
        NavIndicatorStyle.bar => ShortBarTabIndicator(color: scheme.primary),
      },
      indicatorSize: TabBarIndicatorSize.label,
      labelColor: scheme.onSurface,
      unselectedLabelColor: scheme.onSurfaceVariant,
      dividerColor: hairline,
      labelStyle: const TextStyle(fontWeight: FontWeight.w600),
    ),
    inputDecorationTheme: styledInputTheme,
    sliderTheme: base.sliderTheme.copyWith(
      activeTrackColor: control,
      thumbColor: control,
      inactiveTrackColor: scheme.surfaceContainerHighest,
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: scheme.primary,
      selectionColor: scheme.primary.withValues(alpha: 0.22),
      selectionHandleColor: scheme.primary,
    ),
  );
}
