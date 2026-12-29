import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

enum _Scene { icon, bookmarks, network }

/// 用宿主的强调色呈现空态或加载失败。文本和动作由外层提供。
class AppStateIllustration extends StatelessWidget {
  const AppStateIllustration(Object this.icon, {super.key, this.iconSize = 44})
    : _scene = _Scene.icon;

  const AppStateIllustration.bookmarks({super.key})
    : _scene = _Scene.bookmarks,
      icon = null,
      iconSize = 52;

  const AppStateIllustration.network({super.key, this.iconSize = 48})
    : _scene = _Scene.network,
      icon = null;

  final _Scene _scene;
  final Object? icon;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colors;
    final background = Color.lerp(colors.surface, colors.accent, .15)!;
    final rear = Color.lerp(background, colors.accent, .51)!;
    final network = _scene == _Scene.network;
    return ExcludeSemantics(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: SizedBox(
          width: 108,
          height: 88,
          child: CustomPaint(
            foregroundPainter: _Accents(colors.accent, network),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Transform.scale(
                  scaleX: 1.12,
                  child: FluxShapeView(
                    shape: FluxShape.cookie9Sided,
                    size: 80,
                    color: background,
                  ),
                ),
                if (_scene == _Scene.bookmarks)
                  Transform.translate(
                    offset: const Offset(-10, 0),
                    child: Transform.rotate(
                      angle: -.21,
                      child: AppIcon(
                        AppIcons.article,
                        color: rear,
                        size: 48,
                        fill: 1,
                      ),
                    ),
                  ),
                if (network)
                  Transform.translate(
                    offset: const Offset(-3, 7),
                    child: AppIcon(
                      AppIcons.cloudLayer,
                      color: rear,
                      size: iconSize,
                      fill: 1,
                    ),
                  ),
                if (_scene == _Scene.icon)
                  AppIcon(icon!, color: colors.accent, size: iconSize, fill: 1)
                else
                  Transform.translate(
                    offset: network ? const Offset(2, -2) : const Offset(7, 1),
                    child: Transform.rotate(
                      angle: network ? 0 : .17,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          AppIcon(
                            network ? AppIcons.cloudLayer : AppIcons.bookmark,
                            color: background,
                            size: iconSize * 1.14,
                            fill: 1,
                          ),
                          AppIcon(
                            network
                                ? AppIcons.cloudError
                                : AppIcons.bookmarkAdd,
                            color: colors.accent,
                            size: iconSize,
                            fill: 1,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 角落的小星芒和提示短线仅用于点缀，不参与读屏和交互。
class _Accents extends CustomPainter {
  const _Accents(this.color, this.network);
  final Color color;
  final bool network;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    if (network) {
      paint
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round;
      canvas
        ..drawLine(const Offset(82, 15), const Offset(84, 8), paint)
        ..drawLine(const Offset(89, 20), const Offset(95, 14), paint)
        ..drawLine(const Offset(94, 27), const Offset(101, 26), paint);
      return;
    }
    void glint(double x, double y, double r) {
      canvas.drawPath(
        Path()
          ..moveTo(x, y - r)
          ..quadraticBezierTo(x, y, x + r, y)
          ..quadraticBezierTo(x, y, x, y + r)
          ..quadraticBezierTo(x, y, x - r, y)
          ..quadraticBezierTo(x, y, x, y - r),
        paint,
      );
    }

    glint(91, 15, 9);
    glint(12, 63, 6);
  }

  @override
  bool shouldRepaint(_Accents oldDelegate) =>
      color != oldDelegate.color || network != oldDelegate.network;
}
