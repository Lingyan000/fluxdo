import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import 'fab_appearance.dart';

/// 页面操作只跟随底栏的尺寸，不参与导航的宽度分配。
class BottomNavFabScope extends InheritedWidget {
  const BottomNavFabScope({
    super.key,
    required this.diameter,
    required super.child,
  });

  final double diameter;

  static double diameterOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<BottomNavFabScope>()
          ?.diameter ??
      56;

  @override
  bool updateShouldNotify(BottomNavFabScope oldWidget) =>
      oldWidget.diameter != diameter;
}

/// 挂在主面板或内层 Scaffold 原有的操作槽中，始终避让可见的底栏。
class BottomNavClearance extends StatefulWidget {
  const BottomNavClearance({
    super.key,
    required this.mediaQuery,
    required this.child,
    required this.active,
    this.visibility = 1,
    this.extraHeight = 0,
  }) : assert(extraHeight >= 0);

  /// 刷新按钮外观 44，点击区 48，与创作按钮之间留 10 的可见间隔。
  static const double refreshDiameter = 44;
  static const double refreshTarget = 48;
  static const double quickRefreshHeight = refreshTarget + 8;

  // 内层 Scaffold 会清除按钮子树的 padding，使用页面拿到的实际底栏高度。
  final MediaQueryData mediaQuery;
  final Widget child;
  final bool active;
  final double visibility;
  final double extraHeight;

  static double extraInset(BuildContext context, {double extraHeight = 0}) =>
      BottomNavFabScope.diameterOf(context) + FluxSpacing.medium + extraHeight;

  @override
  State<BottomNavClearance> createState() => _BottomNavClearanceState();
}

class _BottomNavClearanceState extends State<BottomNavClearance> {
  FluxThemeData? _sourceTheme;
  bool? _highContrast;
  late FluxThemeData _buttonTheme;

  // 首页收放底栏时逐帧更新位置，只在颜色、形状或对比度改变时重建样式。
  FluxThemeData _themeFor(BuildContext context) {
    final theme = FluxTheme.of(context);
    final contrast = MediaQuery.highContrastOf(context);
    if (identical(theme, _sourceTheme) && contrast == _highContrast) {
      return _buttonTheme;
    }
    _sourceTheme = theme;
    _highContrast = contrast;
    final style = theme.floatingActionButtonTheme;
    final background = theme.colors.accent;
    // 常态保留主题专用轮廓，高对比度时仍使用清晰的实线。
    final shape =
        (contrast ? null : style.shape) ??
        FluxEdgeBorder.resolve(
          context,
          borderRadius: theme.shapes.borderRadius(FluxShapes.fullThreshold),
          surface: background,
        );
    return _buttonTheme = theme.copyWith(
      extensions: [
        for (final ext in theme.extensions.values)
          if (ext is! FluxFloatingButtonStyle) ext,
        style.copyWith(
          shape: shape,
          backgroundColor: background,
          foregroundColor: theme.colors.onAccent,
          elevation: style.elevation ?? 4,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = widget.mediaQuery;
    final height = math.max(
      0.0,
      media.padding.bottom - media.viewPadding.bottom,
    );
    final diameter = BottomNavFabScope.diameterOf(context);
    return Transform.translate(
      offset: Offset(0, -height * widget.visibility),
      child: FabAppearance(
        visible: widget.active && (ModalRoute.isCurrentOf(context) ?? true),
        visibility: widget.visibility,
        extraHeight: widget.extraHeight,
        child: FluxTheme(
          data: _themeFor(context),
          child: SizedBox(
            width: diameter,
            height: diameter + widget.extraHeight,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
