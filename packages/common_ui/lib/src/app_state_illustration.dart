import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

enum _Scene { content, bookmarks, search, error, network }

/// 用宿主的强调色呈现空态或加载失败。文本和动作由外层提供。
class AppStateIllustration extends StatelessWidget {
  const AppStateIllustration(Object this.icon, {super.key, this.iconSize = 44})
    : _scene = _Scene.error;

  const AppStateIllustration.content(Object this.icon, {super.key})
    : _scene = _Scene.content,
      iconSize = 60;

  const AppStateIllustration.search(Object this.icon, {super.key})
    : _scene = _Scene.search,
      iconSize = 40;

  const AppStateIllustration.bookmarks({super.key})
    : _scene = _Scene.bookmarks,
      icon = null,
      iconSize = 65;

  const AppStateIllustration.network({super.key, this.iconSize = 48})
    : _scene = _Scene.network,
      icon = null;

  final _Scene _scene;
  final Object? icon;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    return ExcludeSemantics(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: switch (_scene) {
          _Scene.search => AppIcon(
            icon!,
            size: iconSize,
            fill: 0,
            color: theme.colorScheme.outline,
          ),
          _Scene.content || _Scene.bookmarks => _content(colors),
          _Scene.error || _Scene.network => _error(colors),
        },
      ),
    );
  }

  Widget _content(FluxColors colors) {
    final rear = Color.lerp(colors.page, colors.accent, .40)!;
    // 在前景下方复用同一个图标的线框，沿轮廓留缝，图标内纹保持镂空。
    Widget layer(
      AppCustomIcon glyph,
      double size,
      Offset offset,
      double angle, {
      bool front = false,
      bool mirror = false,
    }) => Transform.translate(
      offset: offset,
      child: Transform.rotate(
        angle: angle,
        child: Transform.flip(
          flipX: mirror,
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (front)
                AppIcon(
                  glyph,
                  size: size,
                  color: colors.page,
                  fill: 0,
                  // 线宽采用图标设计坐标，将两侧各 2.5dp 的留缝换算回去。
                  strokeWidth: 2 + 2 * 2.5 * glyph.designSize.width / size,
                ),
              AppIcon(
                glyph,
                size: size,
                color: front ? colors.accent : rear,
                fill: 1,
              ),
            ],
          ),
        ),
      ),
    );

    return SizedBox(
      width: 112,
      height: 82,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          if (_scene == _Scene.bookmarks || icon == AppIcons.bookmark) ...[
            layer(AppIcons.bookmark, 68, const Offset(-10, -3), -.23),
            layer(
              AppIcons.bookmarkAdd,
              65,
              const Offset(10, 3),
              .14,
              front: true,
            ),
          ] else if (icon == AppIcons.draft) ...[
            layer(AppIcons.draft, 70, const Offset(-6, -1), -.065),
            layer(AppIcons.pen, 45, const Offset(15, 8), -.10, front: true),
          ] else if (icon == AppIcons.chat) ...[
            layer(
              AppIcons.chat,
              58,
              const Offset(-12, -8),
              -.085,
              mirror: true,
            ),
            layer(AppIcons.chat, 57, const Offset(12, 8), .065, front: true),
          ] else
            AppIcon(icon!, size: iconSize, color: colors.accent, fill: 1),
        ],
      ),
    );
  }

  Widget _error(FluxColors colors) {
    final background = Color.lerp(colors.surface, colors.accent, .15)!;
    final rear = Color.lerp(background, colors.accent, .51)!;
    final network = _scene == _Scene.network;
    return SizedBox(
      width: 108,
      height: 88,
      child: CustomPaint(
        foregroundPainter: network ? _NetworkMarks(colors.accent) : null,
        child: Stack(
          alignment: Alignment.center,
          children: [
            FluxShapeView(
              shape: FluxShape.cookie9Sided,
              size: 84,
              color: background,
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
            if (!network)
              AppIcon(icon!, color: colors.accent, size: iconSize, fill: 1)
            else
              Transform.translate(
                offset: const Offset(2, -2),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    AppIcon(
                      AppIcons.cloudLayer,
                      color: background,
                      size: iconSize * 1.14,
                      fill: 1,
                    ),
                    AppIcon(
                      AppIcons.cloudError,
                      color: colors.accent,
                      size: iconSize,
                      fill: 1,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _NetworkMarks extends CustomPainter {
  const _NetworkMarks(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    canvas
      ..drawLine(const Offset(82, 15), const Offset(84, 8), paint)
      ..drawLine(const Offset(89, 20), const Offset(95, 14), paint)
      ..drawLine(const Offset(94, 27), const Offset(101, 26), paint);
  }

  @override
  bool shouldRepaint(_NetworkMarks oldDelegate) => color != oldDelegate.color;
}
