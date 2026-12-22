import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../theme/scene/theme_scene.dart';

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
                thumbnail: thumbnail,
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

/// 话题页 Stack 的背景层。整幅图以页面为基准，按钮和标题的变动不参与布局。
class TopicSceneBackground extends StatelessWidget {
  const TopicSceneBackground({super.key, required this.scene});

  final ThemeScene scene;

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.viewPaddingOf(context).top;
    final scheme = Theme.of(context).colorScheme;
    final surface = scheme.surface.withValues(alpha: 1);
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: top + ThemeScenePainter.height,
      child: IgnorePointer(
        child: RepaintBoundary(
          // 边缘的抗锯齿像素也只与话题页底色混合，不透出原来的主景。
          child: ColoredBox(
            color: surface,
            child: CustomPaint(
              painter: ThemeScenePainter.topic(
                scene: scene,
                surface: surface,
                dark: scheme.brightness == Brightness.dark,
                top: top,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
