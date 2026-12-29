part of 'appearance_defs.dart';

/// 风格项始终展开。小样展示正在编辑的配色，选中标记沿用编辑器的强调色。
class _StyleChoice<T extends Enum> extends StatelessWidget {
  const _StyleChoice({
    required this.label,
    required this.values,
    required this.name,
    required this.selected,
    required this.scheme,
    required this.shapes,
    required this.onSelected,
  });

  final String label;
  final List<T> values;
  final String Function(T) name;
  final T selected;
  final FluxPalette scheme;
  final UiShapes shapes;
  final ValueChanged<T> onSelected;

  bool get _framed => selected is SurfaceStyle || selected is TextureStyle;
  bool get _dots => selected is DataColorStyle;
  bool get _textOnly => !_framed && !_dots;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final titleStyle = theme.text.rowTitle;
    final type = _textOnly
        ? theme.text.label.merge(theme.textTheme.titleSmall)
        : theme.textTheme.labelMedium!;
    final active = type.copyWith(
      color: context.emphasis.selected,
      fontWeight: FontWeight.w600,
    );
    final target = math.max(48.0, theme.density.minTarget);
    final gap = _framed ? (selected is TextureStyle ? 6.0 : 8.0) : 3.0;

    // 按较粗的字重预留空间，切换选项时不重新分行。
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    );
    final bold = MediaQuery.boldTextOf(context);
    double measure(String text, TextStyle style) {
      painter.text = TextSpan(
        text: text,
        style: bold ? style.copyWith(fontWeight: FontWeight.bold) : style,
      );
      painter.layout();
      return painter.width.ceilToDouble();
    }

    final titleWidth = measure(label, titleStyle) + 14;
    final inset = _textOnly ? 2 * FluxSpacing.small : 10.0;
    final requiredWidths = [
      for (final v in values)
        math.max(
          _dots ? math.max(target, 62.0) : target,
          measure(name(v), active) + inset,
        ),
    ];
    painter.dispose();
    final count = values.length;
    final widest = requiredWidths.reduce(math.max);
    final total = requiredWidths.reduce((a, b) => a + b) + gap * (count - 1);
    final title = Text(label, style: titleStyle);
    if (_textOnly) {
      return _textRow(title, titleWidth, widest);
    }
    return Padding(
      padding: _framed
          ? const EdgeInsets.fromLTRB(16, 14, 16, 13)
          : const EdgeInsetsDirectional.fromSTEB(16, 8, 10, 8),
      child: LayoutBuilder(
        builder: (context, box) {
          // 宽屏足够展示完整小样时，和其他行一样在右侧对齐。
          final inlineWidth = _framed
              ? math.max(total, count * 96.0 + gap * (count - 1))
              : total;
          final separate = titleWidth + inlineWidth > box.maxWidth;
          final space = box.maxWidth - (separate ? 0 : titleWidth);
          // 限制宽屏上的小样宽度，窄屏尽可能将选项均衡地排成多行。
          final width = math.min(
            space,
            count * math.max(widest, _dots ? 78.0 : 120.0) + gap * (count - 1),
          );
          final capacity = ((width + gap) / (widest + gap)).floor().clamp(
            1,
            count,
          );
          final runs = total <= width ? 1 : (count / capacity).ceil();
          final columns = (count / runs).ceil();
          final columnWidth = (width - gap * (columns - 1)) / columns;
          double optionWidth(int i) {
            if (runs > 1) return columnWidth;
            if (columnWidth >= widest) return columnWidth;
            return requiredWidths[i] + (width - total) / count;
          }

          final options = SizedBox(
            width: width,
            child: Wrap(
              spacing: gap,
              runSpacing: 6,
              children: [
                for (final (index, value) in values.indexed)
                  SizedBox(
                    width: optionWidth(index),
                    child: _option(context, value),
                  ),
              ],
            ),
          );
          if (separate) {
            return SizedBox(
              width: box.maxWidth,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!_framed) const SizedBox(height: 10),
                  title,
                  if (_framed) const SizedBox(height: 11),
                  options,
                ],
              ),
            );
          }
          return Row(
            children: [
              Expanded(child: title),
              options,
            ],
          );
        },
      ),
    );
  }

  // 优先在标题末端排一整条分段。同行放不下先独占一行，仍放不下才纵排。
  Widget _textRow(Widget title, double titleWidth, double widest) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 10, 4),
    child: LayoutBuilder(
      builder: (context, box) {
        const maxSegments = 5;
        final count = values.length;
        final space = box.maxWidth - titleWidth;
        final separate = count > maxSegments || widest * count > space;
        final control = FluxSegmentedControl<T>(
          selected: selected,
          onSelected: onSelected,
          maxSegments: maxSegments,
          items: [
            for (final v in values) FluxSegment(value: v, label: name(v)),
          ],
          fallbackBuilder: (context) => RadioGroup<T>(
            groupValue: selected,
            onChanged: (value) {
              if (value == null || value == selected) return;
              onSelected(value);
              HapticFeedback.selectionClick();
            },
            child: FluxListGroup(
              children: [
                for (final v in values)
                  FluxRadioRow<T>.choice(
                    key: ValueKey(v),
                    contentPadding: _choicePadding,
                    value: v,
                    title: Text(name(v)),
                  ),
              ],
            ),
          ),
        );
        if (separate) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: title,
              ),
              control,
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: title),
            SizedBox(
              width: math.min(space, count * (widest + 2 * FluxSpacing.small)),
              child: control,
            ),
          ],
        );
      },
    ),
  );

  Widget _option(BuildContext context, T value) {
    final sample = switch (value) {
      SurfaceStyle v => _SurfaceSample(v, scheme, shapes),
      TextureStyle v => _TextureSample(v, scheme),
      _ => null,
    };
    final Widget preview;
    if (sample != null) {
      preview = SizedBox(
        height: value is TextureStyle ? 36 : 58,
        child: ClipRSuperellipse(
          borderRadius: context.shapes.borderRadius(9),
          child: RepaintBoundary(
            child: CustomPaint(painter: sample, child: const SizedBox.expand()),
          ),
        ),
      );
    } else if (value is DataColorStyle) {
      preview = _dataColors(FluxTheme.of(context), value);
    } else {
      throw StateError('无对应的风格小样 $value');
    }
    return _AppearanceChoiceCard(
      key: ValueKey(value),
      label: name(value),
      preview: preview,
      compact: true,
      selected: value == selected,
      onTap: () {
        if (value != selected) onSelected(value);
      },
    );
  }

  Widget _dataColors(FluxThemeData theme, DataColorStyle value) {
    final sample = theme.copyWith(
      colorScheme: scheme,
      extensions: [ThemeStyle(dataColors: value)],
    );
    return SizedBox(
      height: 30,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 2,
        children: [
          for (final base in [
            FluxSwatches.blue,
            FluxSwatches.orange,
            FluxSwatches.green,
          ])
            DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: ColorUtils.themed(base, sample),
              ),
              child: const SizedBox.square(dimension: 10),
            ),
        ],
      ),
    );
  }
}

/// 两行相同内容，仅改变表面处理，便于对照分组、边框和浮起效果。
class _SurfaceSample extends CustomPainter {
  const _SurfaceSample(this.style, this.scheme, this.shapes);

  final SurfaceStyle style;
  final FluxPalette scheme;
  final UiShapes shapes;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final ink = scheme.onSurface;
    final stroke = Paint()
      ..color = scheme.onSurfaceVariant.withValues(alpha: .55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = .9;
    canvas.drawRect(Offset.zero & size, Paint()..color = scheme.surface);
    for (var i = 0; i < 2; i++) {
      final rect = Rect.fromLTWH(
        w * .095,
        h * (.135 + .399 * i),
        w * .81,
        h * .328,
      );
      final row = RRect.fromRectAndRadius(rect, shapes.radius(5.5));
      switch (style) {
        case SurfaceStyle.filled:
          canvas.drawRRect(
            row,
            Paint()..color = scheme.surfaceContainerHighest,
          );
        case SurfaceStyle.outlined:
          canvas.drawRRect(row, stroke);
        case SurfaceStyle.flat:
          if (i == 0) {
            canvas.drawLine(
              Offset(rect.left, h / 2),
              Offset(rect.right, h / 2),
              stroke,
            );
          }
        case SurfaceStyle.raised:
          canvas.drawShadow(Path()..addRRect(row), scheme.shadow, 3, false);
          canvas.drawRRect(row, Paint()..color = scheme.surfaceContainerHigh);
          canvas.drawRRect(row, stroke);
      }
      final center = rect.center.dy;
      canvas.drawCircle(
        Offset(w * .22, center),
        math.min(w * .066, h * .115),
        Paint()..color = scheme.primary.withValues(alpha: i == 0 ? .9 : .55),
      );
      final line = Paint()..strokeCap = StrokeCap.round;
      void text(double y, double width, double thickness, double opacity) {
        canvas.drawLine(
          Offset(w * .36, y),
          Offset(w * (.36 + width), y),
          line
            ..color = ink.withValues(alpha: opacity)
            ..strokeWidth = thickness,
        );
      }

      text(center - 2.6, i == 0 ? .36 : .29, 2.8, .86);
      text(center + 2.9, i == 0 ? .24 : .36, 2.4, .48);
    }
  }

  @override
  bool shouldRepaint(_SurfaceSample old) =>
      old.style != style || old.scheme != scheme || old.shapes != shapes;
}

/// 小尺寸下突出纹理特征，固定颗粒分布，避免切换选项时图案闪动。
class _TextureSample extends CustomPainter {
  const _TextureSample(this.style, this.scheme);

  final TextureStyle style;
  final FluxPalette scheme;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final rect = Offset.zero & size;
    final ink = scheme.onSurface;
    final random = math.Random(17);
    final paint = Paint()..color = scheme.surface;
    canvas.drawRect(rect, paint);
    switch (style) {
      case TextureStyle.none:
        canvas.drawLine(
          Offset(7, h - 5),
          Offset(w - 7, 5),
          paint
            ..strokeWidth = 1
            ..color = ink.withValues(alpha: .38),
        );
      case TextureStyle.paper || TextureStyle.grain:
        final paper = style == TextureStyle.paper;
        // 每种深浅共用一条路径，减少小样绘制命令。
        paint
          ..style = paper ? PaintingStyle.stroke : PaintingStyle.fill
          ..strokeWidth = .7;
        for (var i = 1; i <= 4; i++) {
          final path = Path();
          for (var j = 0; j < 130; j++) {
            final x = random.nextDouble() * w, y = random.nextDouble() * h;
            if (paper) {
              path
                ..moveTo(x, y)
                ..lineTo(
                  x + random.nextDouble() * 6 - 3,
                  y + random.nextDouble() * 1.8 - .9,
                );
            } else {
              path.addOval(
                Rect.fromCircle(
                  center: Offset(x, y),
                  radius: random.nextDouble() * .85,
                ),
              );
            }
          }
          canvas.drawPath(
            path,
            paint..color = ink.withValues(alpha: i * (paper ? .028 : .088)),
          );
        }
      case TextureStyle.galaxy || TextureStyle.cumulus:
        final accent = scheme.primary;
        paint.shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(scheme.surface, accent, .15)!,
            Color.lerp(scheme.surface, scheme.secondary, .58)!,
          ],
        ).createShader(rect);
        canvas.drawRect(rect, paint);
        paint.shader = null;
        if (style == TextureStyle.galaxy) {
          for (var i = 0; i < 57; i++) {
            canvas.drawCircle(
              Offset(random.nextDouble() * w, random.nextDouble() * h),
              random.nextDouble() * .9,
              paint
                ..color = ink.withValues(alpha: .3 + random.nextDouble() * .65),
            );
          }
          canvas.drawLine(
            Offset(w * .22, h * .65),
            Offset(w * .60, h * .33),
            paint
              ..strokeWidth = 1
              ..color = ink.withValues(alpha: .65),
          );
        } else {
          paint.color = Color.lerp(accent, ink, .58)!;
          final cloud = Path()
            ..moveTo(0, h * .42)
            ..quadraticBezierTo(w * .06, h * .37, w * .13, h * .43)
            ..cubicTo(w * .33, h * .21, w * .46, h * .65, w * .54, h * .77)
            ..quadraticBezierTo(w * .56, h * .41, w * .77, h * .34)
            ..quadraticBezierTo(w * .86, h * .14, w, h * .15)
            ..lineTo(w, h)
            ..lineTo(0, h)
            ..close();
          canvas.drawPath(cloud, paint);
        }
    }
  }

  @override
  bool shouldRepaint(_TextureSample old) =>
      old.style != style || old.scheme != scheme;
}
