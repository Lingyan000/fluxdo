import 'dart:math' as math;

import 'package:common_ui/common_ui.dart' show PageBackgroundScope;
import 'package:material_ui/material_ui.dart';

import '../../theme/scene/theme_scene.dart';
import '../../utils/platform_utils.dart';
import '../../utils/responsive.dart';

/// 首页与其他底栏页面共用一个路由，以当前入口区分它们。
/// 新推入的路由在此作用域之外，首页还在栈内时也能独立绘制远景。
class HomeSceneScope extends InheritedWidget {
  const HomeSceneScope({super.key, required this.active, required super.child});

  final bool active;

  static bool isActive(BuildContext context) {
    // 桌面没有手机的独立前景层，侧栏由根路由铺底。缩窄时两处仍要共用原画。
    if (PlatformUtils.isDesktop && ModalRoute.isFirstOf(context) == true) {
      return true;
    }
    final scope = context.dependOnInheritedWidgetOfExactType<HomeSceneScope>();
    return scope?.active ?? false;
  }

  @override
  bool updateShouldNotify(HomeSceneScope oldWidget) =>
      active != oldWidget.active;
}

/// 分栏共用一幅顶栏。保留实际栏宽，拖动分隔线时图案也会让开分隔线。
class ThemeSceneLayout extends InheritedWidget {
  const ThemeSceneLayout({
    super.key,
    required this.width,
    required this.masterWidth,
    required super.child,
  });

  final double width;
  final double? masterWidth;

  static ThemeSceneLayout? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ThemeSceneLayout>();

  @override
  bool updateShouldNotify(ThemeSceneLayout oldWidget) =>
      width != oldWidget.width || masterWidth != oldWidget.masterWidth;
}

/// 使用不透明底色遮挡滚动内容，顶栏以外不绘制装饰。
class ThemeSceneBackground extends StatelessWidget {
  const ThemeSceneBackground({
    super.key,
    required this.scene,
    required this.scheme,
    this.thumbnail = false,
  });

  final ThemeScene scene;
  final ColorScheme scheme;
  final bool thumbnail;

  @override
  Widget build(BuildContext context) {
    final surface = scheme.surface.withValues(alpha: 1);
    final top = thumbnail
        ? 0.0
        : MediaQuery.maybeViewPaddingOf(context)?.top ?? 0.0;
    final layout = thumbnail ? null : ThemeSceneLayout.maybeOf(context);
    // 仅普通手机页面使用全宽远景。路由背景和吸顶条的背景副本共用同一构图。
    final ThemeSceneView view;
    if (thumbnail) {
      view = ThemeSceneView.thumbnail;
    } else if (layout?.masterWidth == null &&
        PageBackgroundScope.isActive(context) &&
        Responsive.isMobile(context) &&
        !HomeSceneScope.isActive(context)) {
      view = ThemeSceneView.panorama;
    } else {
      view = ThemeSceneView.home;
    }
    return ColoredBox(
      color: surface,
      child: LayoutBuilder(
        builder: (context, bounds) {
          final width = bounds.maxWidth;
          final leading = layout == null
              ? 0.0
              : math.max(0.0, width - layout.width);
          final master = layout?.masterWidth;
          return Align(
            alignment: Alignment.topCenter,
            child: CustomPaint(
              size: Size(width, top + ThemeScenePainter.height),
              painter: ThemeScenePainter(
                scene: scene,
                surface: surface,
                dark: scheme.brightness == Brightness.dark,
                top: top,
                view: view,
                devicePixelRatio: MediaQuery.maybeDevicePixelRatioOf(context),
                leading: leading,
                masterEnd: master == null ? null : leading + master,
              ),
            ),
          );
        },
      ),
    );
  }
}
