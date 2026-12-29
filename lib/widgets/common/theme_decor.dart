import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../theme/app_colors.dart';
import '../../theme/scene/refresh/theme_refresh_painter.dart';
import '../../theme/scene/theme_scene.dart';

part 'theme_empty_icon.dart';
part 'theme_loading_indicator.dart';

/// 场景接管空态和加载，刻度风格只接管加载。切换时保持宿主层级和路由状态。
class ThemeDecor extends StatelessWidget {
  const ThemeDecor({
    super.key,
    required this.scene,
    this.dial = false,
    required this.child,
  });

  final ThemeScene? scene;
  final bool dial;
  final Widget child;

  // 同一场景的构建器保持稳定，明暗和强调色交给各自的 Theme 依赖。
  static final _builders = {
    for (final scene in ThemeScene.values) scene: _SceneBuilders(scene),
  };

  static Widget _dial(
    BuildContext context,
    double size, {
    Color? color,
    double? pullProgress,
  }) => ThemeLoadingIndicator(
    scene: null,
    size: size,
    color: color,
    pullProgress: pullProgress,
  );

  @override
  Widget build(BuildContext context) {
    final builders = _builders[scene];
    final fallback = dial ? _dial : null;
    final refresh = builders?.refresh;
    return FluxSpinnerTheme(
      builder: builders?.loading ?? fallback,
      child: UiDecor(
        emptyIcon: builders?.emptyIcon,
        refreshIndicator: refresh ?? fallback,
        rotateRefreshOnOverpull: refresh == null,
        expandedRefreshIndicator: refresh,
        child: child,
      ),
    );
  }
}

class _SceneBuilders {
  const _SceneBuilders(this.scene);

  final ThemeScene scene;

  Widget emptyIcon(BuildContext context, Object icon, {required bool detail}) =>
      ThemeEmptyIcon(scene: scene, icon: icon, detail: detail);

  Widget refresh(
    BuildContext context,
    double size, {
    Color? color,
    required double? pullProgress,
  }) => ThemeLoadingIndicator._refresh(
    scene: scene,
    size: size,
    color: color,
    pullProgress: pullProgress,
  );

  Widget loading(BuildContext context, double size, {Color? color}) =>
      ThemeLoadingIndicator(scene: scene, size: size, color: color);
}

final _star = Path()
  ..moveTo(0, -1)
  ..cubicTo(.12, -.24, .24, -.12, 1, 0)
  ..cubicTo(.24, .12, .12, .24, 0, 1)
  ..cubicTo(-.12, .24, -.24, .12, -1, 0)
  ..cubicTo(-.24, -.12, -.12, -.24, 0, -1);

void _drawStar(Canvas canvas, double x, double y, double r, Paint paint) {
  canvas.save();
  canvas.translate(x, y);
  canvas.scale(r);
  canvas.drawPath(_star, paint);
  canvas.restore();
}
