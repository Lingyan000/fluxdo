part of 'gallery.dart';

/// 横线间距直接表达行距，跟随标签的前景色。
class _LineSymbol extends StatelessWidget {
  const _LineSymbol({required this.index});
  final int index;
  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    spacing: 2.0 + index,
    children: [
      for (var i = 0; i < 3; i++)
        ColoredBox(
          color: IconTheme.of(context).color!,
          child: const SizedBox(width: 14, height: 1.5),
        ),
    ],
  );
}

/// 弧线方案让未选项的相邻边内收，刻度方案在已确认项下保留短标记。
class _SegmentDecoration extends Decoration {
  const _SegmentDecoration({
    required this.index,
    required this.active,
    required this.candidate,
    required this.count,
    required this.design,
    required this.fill,
    required this.focus,
    required this.radius,
    required this.theme,
    required this.rtl,
  });
  final int index, active, count;
  final int? candidate;
  final _Design design;
  final Color fill;
  final BorderSide focus;
  final BorderRadius radius;
  final FluxThemeData theme;
  final bool rtl;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _SegmentPainter(this);
}

class _SegmentPainter extends BoxPainter {
  _SegmentPainter(this.d);
  final _SegmentDecoration d;
  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size!;
    final rect = offset & size;
    if (size.isEmpty) return;
    final colors = d.theme.colors;
    final shapes = d.theme.shapes;
    final paint = Paint()..color = d.fill;
    final confirmed = d.index == d.active;
    final preview = d.index == d.candidate && !confirmed;
    final arc = d.design == _Design.arc;
    final radius = arc ? d.radius : shapes.borderRadius(10);
    final r = math.min(size.height / 2, shapes.resolve(24));
    // 圆弧中央的内收量等于控制点偏移的四分之三。选中项填入相邻留白，
    // 预览或窄圆角时退回各自边界，指针热区始终按原始分段计算。
    final depth = math.min(r, size.width * .2) * .345;
    double extension(int step, Radius edge) {
      final other = d.index + (d.rtl ? -step : step);
      if (!arc ||
          !confirmed ||
          r <= 6 ||
          other < 0 ||
          other >= d.count ||
          other == d.candidate) {
        return 0;
      }
      return depth * ((edge.x - 8) / math.max(1, r - 8)).clamp(0.0, 1.0);
    }

    final outline = Rect.fromLTRB(
      rect.left - extension(-1, radius.topLeft),
      rect.top,
      rect.right + extension(1, radius.topRight),
      rect.bottom,
    );
    final box = radius.toRRect(outline).scaleRadii();
    if (arc &&
        !confirmed &&
        !preview &&
        r > 6 &&
        (d.index - d.active).abs() == 1) {
      // 内凹边通过圆弧裁出，轮廓变化不挤动文字或扩大命中区域。
      final left = (d.index > d.active) != d.rtl;
      final control = depth * 4 / 3;
      final x = left ? rect.left : rect.right;
      final sign = left ? 1.0 : -1.0;
      final path = Path()
        ..moveTo(x, rect.top)
        ..cubicTo(
          x + sign * control,
          rect.top + size.height * .22,
          x + sign * control,
          rect.bottom - size.height * .22,
          x,
          rect.bottom,
        )
        ..lineTo(left ? rect.right : rect.left, rect.bottom)
        ..lineTo(left ? rect.right : rect.left, rect.top)
        ..close();
      canvas.save();
      canvas.clipPath(path);
      canvas.drawRRect(box, paint);
      canvas.restore();
    } else {
      canvas.drawRRect(box, paint);
    }
    if (d.focus.style != BorderStyle.none) {
      canvas.drawRRect(box.deflate(d.focus.width / 2), d.focus.toPaint());
    } else if (preview) {
      canvas.drawRRect(
        box.deflate(1),
        paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = colors.selected,
      );
    }
    if (!arc && confirmed) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: rect.bottomCenter - const Offset(0, 5),
            width: 14,
            height: 2,
          ),
          shapes.radius(1),
        ),
        paint..color = colors.onSelected,
      );
    }
  }
}

class _TogglePainter extends CustomPainter {
  const _TogglePainter(
    this.theme,
    this.design,
    this.position,
    this.press,
    this.rtl,
  );
  final FluxThemeData theme;
  final _Design design;
  final double position, press;
  final bool rtl;

  @override
  void paint(Canvas canvas, Size size) {
    final colors = theme.colors;
    final shapes = theme.shapes;
    final arc = design == _Design.arc;
    final center = size.center(Offset.zero);
    final t = position.clamp(0.0, 1.0);
    final track = Color.lerp(colors.panelHighest, colors.selected, t)!;
    final ink = Color.lerp(colors.secondary, colors.onSelected, t)!;
    final paint = Paint()..color = track;
    final radius = shapes.radius(arc ? FluxShapes.fullThreshold : 10);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: center,
          width: size.width,
          height: arc ? 32 : 28,
        ),
        radius,
      ),
      paint,
    );
    final travel = size.width - size.height;
    final thumb = Offset(
      size.height / 2 + (rtl ? 1 - t : t) * travel,
      center.dy,
    );
    final width = (arc ? 24.0 : 22.0) + press * 5 + math.sin(math.pi * t) * 6;
    final box = Rect.fromCenter(
      center: thumb,
      width: width,
      height: (arc ? 24 : 20) + press * 2,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(box, arc ? radius : shapes.radius(6)),
      paint..color = ink,
    );
    paint.color = track;
    if (arc) {
      // 空心标记随滑块合拢为实心，低饱和主题也可分辨开关方向。
      canvas.drawCircle(thumb, (1 - t) * 6 + 2.5, paint);
    } else {
      // 与滑杆共用单道刻线，开关切换时从横向转至竖向。
      canvas.save();
      canvas.translate(thumb.dx, thumb.dy);
      canvas.rotate((rtl ? -1 : 1) * t * math.pi / 2);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset.zero, width: 10, height: 2.5),
          shapes.radius(1.25),
        ),
        paint,
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_TogglePainter old) =>
      theme != old.theme ||
      design != old.design ||
      position != old.position ||
      press != old.press ||
      rtl != old.rtl;
}

class _ScalePainter extends CustomPainter {
  const _ScalePainter(this.theme, this.g, this.design);
  final FluxThemeData theme;
  final FluxSliderGeometry g;
  final _Design design;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final colors = theme.colors;
    final shapes = theme.shapes;
    final arc = design == _Design.arc;
    final active = g.enabled ? colors.selected : colors.disabled;
    final low = math.min(g.start, g.end);
    final high = math.max(g.start, g.end);
    final rtl = g.start > g.end;
    final center = Offset(g.thumb, size.height / 2);
    final y = center.dy;
    final pill = shapes.radius(FluxShapes.fullThreshold);
    final paint = Paint();
    final w = arc ? 28 + g.press * 4 : 14 + g.press * 2;
    final height = arc ? 24 + g.press * 4 : 30 + g.press * 3;
    final gap = arc ? w / 2 + 3 : 0.0;

    void segment(double left, double right, bool filled) {
      if (right <= left) return;
      final half = arc ? 5.0 : 1.5;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(left, y - half, right, y + half),
          pill,
        ),
        paint..color = filled ? active : colors.inactiveTrack,
      );
    }

    segment(low - 6, center.dx - gap, !rtl);
    segment(center.dx + gap, high + 6, rtl);
    final count = g.divisions;
    if (g.enabled && count != null && (high - low) >= count * 12) {
      for (var i = 0; i <= count; i++) {
        final x = g.start + (g.end - g.start) * i / count;
        if ((x - center.dx).abs() < w / 2 + 4) continue;
        final filled = rtl ? x > center.dx : x < center.dx;
        if (arc) {
          canvas.drawCircle(
            Offset(x, y),
            1.65,
            paint..color = filled ? colors.onSelected : colors.onTonal,
          );
        } else {
          final length = i.isEven ? 7.0 : 4.0;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTRB(x - 1, y - length, x + 1, y + length),
              shapes.radius(1),
            ),
            paint..color = filled ? active : colors.outline,
          );
        }
      }
    }
    final handle = RRect.fromRectAndRadius(
      Rect.fromCenter(center: center, width: w, height: height),
      arc ? pill : shapes.radius(5),
    );
    if (g.highlighted || g.press > 0) {
      canvas.drawRRect(
        handle.inflate(4),
        paint
          ..color = active.withValues(
            alpha: g.highlighted ? .2 : .12 * g.press,
          ),
      );
    }
    canvas.drawRRect(handle, paint..color = active);
    paint.color = colors.onSelected;
    if (arc) {
      canvas.drawCircle(center, 3 + g.press, paint);
    } else {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: center, width: 2, height: 13),
          shapes.radius(1),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_ScalePainter old) =>
      theme != old.theme || design != old.design || g != old.g;
}
