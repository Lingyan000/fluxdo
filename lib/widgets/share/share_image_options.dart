import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import 'share_image_art.dart';
import 'share_image_style.dart';

/// 窄屏以横向样式带为主，可展开总览；宽屏直接在侧栏平铺。
class ShareImageOptions extends StatefulWidget {
  const ShareImageOptions({
    super.key,
    required this.layout,
    required this.palette,
    required this.onLayout,
    required this.onPalette,
    required this.side,
    required this.compact,
  });
  final ShareImageLayout layout;
  final ShareImageTheme palette;
  final ValueChanged<ShareImageLayout>? onLayout;
  final ValueChanged<ShareImageTheme>? onPalette;
  final bool side;
  final bool compact;

  @override
  State<ShareImageOptions> createState() => _ShareImageOptionsState();
}

class _ShareImageOptionsState extends State<ShareImageOptions> {
  bool _colors = false;
  bool _all = false;
  final _selected = GlobalKey();

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _selected.currentContext;
      if (!mounted || ctx == null) return;
      Scrollable.ensureVisible(ctx, alignment: .5);
    });
  }

  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(ShareImageOptions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.layout != widget.layout || oldWidget.side != widget.side) {
      _reveal();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final l10n = context.l10n;
    final grid = widget.side || _all;
    final compact = widget.compact;
    final accent = context.emphasis.selected;
    final tileHeight = compact ? 74.0 : 100.0;
    Widget tab(String label, bool colors) {
      final active = colors == _colors;
      return Semantics(
        selected: active,
        button: true,
        child: FluxPressable(
          borderRadius: context.shapes.borderRadius(13),
          onTap: () {
            setState(() => _colors = colors);
            if (!colors) _reveal();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: active ? FontWeight.w800 : FontWeight.w500,
                    color: active
                        ? theme.colorScheme.onSurface
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 4),
                Container(
                  height: 3,
                  width: 16,
                  decoration: ShapeDecoration(
                    shape: RoundedSuperellipseBorder(
                      borderRadius: context.shapes.borderRadius(2),
                    ),
                    color: active ? accent : FluxSwatches.transparent,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final header = Padding(
      padding: const EdgeInsets.fromLTRB(9, 3, 10, 4),
      child: Row(
        children: [
          tab(l10n.share_layouts, false),
          tab(l10n.share_colors, true),
          const Spacer(),
          if (!_colors && !widget.side)
            FluxIconButton(
              label: l10n.share_allStyles,
              onPressed: () {
                setState(() => _all = !_all);
                _reveal();
              },
              icon: AppIcon(
                _all ? AppIcons.carousel : AppIcons.grid,
                size: 20,
              ),
            ),
        ],
      ),
    );
    final tiles = ShareImageLayout.values.map(
      (layout) => _tile(layout, compact),
    );
    Widget choices;
    if (_colors) {
      choices = Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              for (final palette in ShareImageTheme.values)
                Expanded(child: _swatch(palette)),
            ],
          ),
        ),
      );
    } else if (grid) {
      choices = LayoutBuilder(
        builder: (context, box) {
          final columns = (box.maxWidth / 78).floor().clamp(3, 5);
          return SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Wrap(
              runSpacing: 8,
              children: [
                for (final tile in tiles)
                  SizedBox(
                    width: (box.maxWidth - 16) / columns - .1,
                    height: tileHeight,
                    child: tile,
                  ),
              ],
            ),
          );
        },
      );
    } else {
      choices = SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            for (final tile in tiles)
              SizedBox(width: compact ? 68 : 80, child: tile),
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        header,
        if (widget.side)
          Expanded(child: choices)
        else
          Flexible(
            child: SizedBox(
              height: !_colors && _all ? tileHeight * 2 + 12 : tileHeight,
              child: choices,
            ),
          ),
      ],
    );
  }

  Widget _tile(ShareImageLayout layout, bool compact) {
    final active = widget.layout == layout;
    final theme = FluxTheme.of(context);
    final accent = context.emphasis.selected;
    final colors = SharePosterColors(layout, widget.palette);
    final radius = context.shapes.borderRadius(10);
    return Semantics(
      key: active ? _selected : null,
      selected: active,
      button: true,
      child: FluxPressable(
        key: ValueKey(layout),
        cardPress: true,
        borderRadius: radius,
        onTap: widget.onLayout == null
            ? null
            : () {
                widget.onLayout!(layout);
                if (_all && !widget.side) {
                  setState(() => _all = false);
                  _reveal();
                }
              },
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Flexible(
              child: AspectRatio(
                aspectRatio: compact ? 1.1 : .86,
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: ShapeDecoration(
                    shape: RoundedSuperellipseBorder(
                      borderRadius: radius,
                      side: active
                          ? BorderSide(color: accent, width: 2)
                          : BorderSide.none,
                    ),
                  ),
                  child: ClipRSuperellipse(
                    borderRadius: context.shapes.borderRadius(7),
                    child: DecoratedBox(
                      position: DecorationPosition.foreground,
                      decoration: ShapeDecoration(
                        shape: RoundedSuperellipseBorder(
                          borderRadius: context.shapes.borderRadius(7),
                          side: BorderSide(
                            color: theme.colorScheme.outline.withValues(
                              alpha: .27,
                            ),
                            width: .8,
                          ),
                        ),
                      ),
                      child: RepaintBoundary(
                        child: CustomPaint(painter: _MiniPoster(colors)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              layout.label(context.l10n),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: active ? FontWeight.w800 : FontWeight.w500,
                color: active ? accent : theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _swatch(ShareImageTheme palette) {
    final c = SharePosterColors(widget.layout, palette);
    final active = widget.palette == palette;
    final accent = context.emphasis.selected;
    final name = palette == ShareImageTheme.classic
        ? context.l10n.share_original
        : palette.name;
    return Semantics(
      selected: active,
      button: true,
      child: FluxPressable(
        onTap: widget.onPalette == null
            ? null
            : () => widget.onPalette!(palette),
        borderRadius: context.shapes.borderRadius(14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 42,
              height: 42,
              padding: const EdgeInsets.all(3),
              decoration: ShapeDecoration(
                shape: context.shapes.circle(
                  side: active
                      ? BorderSide(color: accent, width: 2)
                      : BorderSide.none,
                ),
              ),
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  shape: context.shapes.circle(
                    side: BorderSide(
                      color: FluxTheme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                  color: c.paper,
                ),
                child: active
                    ? AppIcon(AppIcons.check, color: c.ink, size: 19)
                    : null,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: FluxTheme.of(context).textTheme.labelSmall,
            ),
          ],
        ),
      ),
    );
  }
}

/// 缩略图沿用海报的插画和印刷元素。用简化的排版代替同时解析十份正文。
class _MiniPoster extends CustomPainter {
  const _MiniPoster(this.c);
  final SharePosterColors c;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    // 缩略图也沿用成图的宽度比例，紧凑模式只少露出一点底部内容。
    canvas.clipRect(Offset.zero & size);
    canvas.scale(size.width / 72);
    final p = Paint();
    final ink = c.ink;
    final soft = c.mix(c.paper, ink, .36);
    final accent = c.accent;
    void rect(double x, double y, double w, double h, Color color) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, y, w, h),
          UiShapes.current.radius(h < 4 ? .7 : 2),
        ),
        p..color = color,
      );
    }

    void dot(double x, double y, double radius, Color color) =>
        canvas.drawCircle(Offset(x, y), radius, p..color = color);
    void text(double x, double y, double w, Color color) {
      rect(x, y, w, 2, color);
      rect(x, y + 5, w * .72, 2, color);
    }

    void signature(double x, double y) {
      dot(x + 3, y + 3, 3, accent);
      rect(x + 9, y + 2, 15, 2.4, ink);
    }

    canvas.drawColor(c.paper, BlendMode.srcOver);
    void art(double height) {
      ShareCoverPainter(c, miniature: true).paint(canvas, Size(72, height));
    }

    switch (c.layout) {
      case ShareImageLayout.mountain:
      case ShareImageLayout.orbit:
        art(72 * ShareCoverPainter.mastheadHeight / ShareCoverPainter.width);
        rect(6, 5, 19, 2.5, accent);
        rect(6, 10, 13, 1.8, soft);
        rect(6, 19, 53, 3.5, ink);
        rect(6, 25, 37, 3.5, ink);
        if (c.layout == ShareImageLayout.orbit) {
          rect(5, 33, 62, 46, c.panel);
        } else {
          rect(6, 33, 60, 1, c.hairline);
        }
        signature(9, 39);
        text(9, 50, 51, soft);
        text(9, 63, 48, soft);
      case ShareImageLayout.ticket:
        canvas.drawRect(const Rect.fromLTWH(0, 0, 72, 31), p..color = accent);
        art(31);
        rect(7, 6, 14, 2.5, c.paper);
        rect(7, 14, 45, 4, c.paper);
        rect(7, 21, 32, 3, c.paper);
        for (final y in [38.0, 61.0]) {
          rect(7, y, 8, 7, accent);
          text(20, y, 42, soft);
          for (var i = 0; i < 11; i++) {
            rect(6 + i * 5.6, y + 14, 3, 1, accent);
          }
          dot(0, y + 14, 4, accent);
          dot(72, y + 14, 4, accent);
        }
      case ShareImageLayout.notebook:
        canvas.save();
        canvas.scale(.192, .192);
        SharePaperPainter(c).paint(canvas, const Size(375, 438));
        canvas.restore();
        rect(13, 7, 25, 6, const Color(0xffefb958));
        rect(13, 18, 45, 4, accent);
        for (final y in [32.0, 56.0]) {
          rect(13, y, 9, 6, accent);
          rect(26, y + 2, 17, 2.5, ink);
          text(13, y + 10, 48, soft);
        }
      case ShareImageLayout.chat:
        rect(16, 8, 40, 4, ink);
        for (var i = 0; i < 3; i++) {
          final right = i.isOdd;
          final y = 20.0 + i * 21;
          dot(right ? 62 : 10, y + 3, 4, accent);
          rect(
            right ? 11 : 17,
            y,
            39,
            16,
            right ? c.mix(c.paper, accent, .27) : c.panel,
          );
          text(right ? 16 : 22, y + 4, 28, soft);
        }
      case ShareImageLayout.film:
        for (var i = 0; i < 11; i++) {
          rect(2, 4 + i * 7.4, 4, 3, c.muted);
          rect(66, 4 + i * 7.4, 4, 3, c.muted);
        }
        rect(10, 6, 23, 2, accent);
        rect(10, 13, 44, 4, ink);
        for (final y in [23.0, 53.0]) {
          rect(10, y, 52, 25, c.panel);
          text(14, y + 5, 42, c.muted);
          signature(14, y + 15);
        }
      case ShareImageLayout.terminal:
        for (final (i, col) in const [
          Color(0xfffa7067),
          Color(0xffffbf4f),
          Color(0xff6ccf90),
        ].indexed) {
          dot(8.0 + i * 6, 9, 2, col);
        }
        rect(6, 16, 60, 1, soft);
        rect(7, 22, 43, 4, ink);
        for (final y in [34.0, 57.0]) {
          rect(7, y, 18, 3, accent);
          rect(7, y + 7, 1.5, 10, accent);
          text(12, y + 8, 46, soft);
        }
      case ShareImageLayout.journal:
        rect(6, 6, 60, 2, ink);
        rect(15, 11, 42, 8, ink);
        rect(6, 22, 60, 1, ink);
        rect(10, 28, 52, 4, c.muted);
        for (final y in [39.0, 61.0]) {
          rect(7, y, 8, 6, accent);
          rect(19, y + 2, 27, 2, ink);
          text(7, y + 10, 56, soft);
        }
      case ShareImageLayout.card:
      case ShareImageLayout.timeline:
        rect(8, 8, 18, 2.5, accent);
        rect(8, 15, 53, 4, ink);
        for (final y in [27.0, 54.0]) {
          if (c.layout == ShareImageLayout.card) {
            rect(6, y, 60, 24, c.panel);
            signature(10, y + 4);
            text(10, y + 13, 50, soft);
          } else {
            signature(7, y);
            text(16, y + 10, 45, soft);
            rect(9.5, y + 9, 1, 14, accent);
          }
        }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MiniPoster old) =>
      old.c.layout != c.layout || old.c.palette != c.palette;
}
