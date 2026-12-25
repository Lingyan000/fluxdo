import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../settings/settings_model.dart';
import '../../theme/theme_style.dart';
import 'settings_presentation.dart';
import '../post/post_typography.dart';
import 'settings_tiles.dart';

/// 带预览的字号设置在卡片和弹层里共用同一份数值与滑块。
class SettingsDoubleSlider extends ConsumerWidget {
  const SettingsDoubleSlider({super.key, required this.model});

  final DoubleSliderModel model;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = model.getValue(ref);
    final preview = model.previewText;
    final accent = context.emphasis.accent;
    final surface = raisedSurfaceColor(Theme.of(context).colorScheme);
    final shape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(20),
      side: BorderSide(color: accent.withValues(alpha: .10)),
    );
    return SettingsHelp(
      settingId: model.id,
      title: model.title,
      description: model.subtitle,
      child: Material(
        shape: shape,
        clipBehavior: Clip.antiAlias,
        color: surface,
        child: Ink(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                accent.withValues(alpha: .05),
                accent.withValues(alpha: .15),
              ],
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(18, 18, 5, 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _label(context, model.title, value),
                      // 滑轨和文字共用左右边界，保留完整的触控高度。
                      SizedBox(
                        height: kMinInteractiveDimension,
                        child: _slider(ref, value, padding: EdgeInsets.zero),
                      ),
                    ],
                  ),
                ),
              ),
              if (preview != null)
                _FontSample(
                  value: value,
                  tooltip: model.subtitle,
                  onTap: () => _previewFont(context, preview),
                )
              else if (model.onReset != null)
                FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: () => model.onReset!(ref),
                  child: Text(context.l10n.common_reset),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _label(BuildContext context, String title, double value) {
    final style = Theme.of(context).textTheme.titleMedium;
    return OverflowBar(
      alignment: MainAxisAlignment.spaceBetween,
      spacing: 6,
      children: [
        Text(title, style: style?.copyWith(fontWeight: FontWeight.w600)),
        Text(
          model.labelBuilder(value),
          style: style?.copyWith(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: context.emphasis.selected,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  Widget _slider(WidgetRef ref, double value, {EdgeInsetsGeometry? padding}) =>
      Slider(
        padding: padding,
        value: value,
        min: model.min,
        max: model.max,
        divisions: model.divisions,
        label: model.labelBuilder(value),
        semanticFormatterCallback: model.labelBuilder,
        onChanged: (v) => model.onChanged(ref, v),
      );

  void _previewFont(BuildContext context, String preview) {
    SettingsPresentation.showPanel<void>(
      context: context,
      title: model.title,
      builder: (_) => Consumer(
        builder: (context, ref, _) {
          final value = model.getValue(ref);
          final l10n = context.l10n;
          final theme = Theme.of(context);
          return SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Material(
                  color: raisedSurfaceColor(theme.colorScheme),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: context.shapes.borderRadius(20),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      preview,
                      style: PostTypography.resolveBodyStyle(
                        context,
                        contentFontScale: value,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                _label(context, l10n.reader_fontSize, value),
                _slider(ref, value),
                const SizedBox(height: 12),
                FluxThemeBridge.ensure(
                  context,
                  Row(
                    spacing: 10,
                    children: [
                      if (model.onReset != null)
                        Expanded(
                          child: FluxButton(
                            variant: FluxButtonVariant.tonal,
                            onPressed: () => model.onReset!(ref),
                            child: Text(
                              l10n.common_restoreDefault,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                      Expanded(
                        child: FluxButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: Text(l10n.common_done),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _FontSample extends StatelessWidget {
  const _FontSample({
    required this.value,
    required this.tooltip,
    required this.onTap,
  });

  final double value;
  final String? tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = context.emphasis.accent;
    return CustomPaint(
      painter: _TypeGuides(accent.withValues(alpha: .32)),
      child: SizedBox(
        width: 128,
        height: 94,
        child: IconButton(
          tooltip: tooltip,
          onPressed: onTap,
          padding: const EdgeInsetsDirectional.fromSTEB(10, 0, 20, 0),
          icon: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              context.l10n.reading_fontSample,
              style: TextStyle(
                color: accent.withValues(alpha: .85),
                fontFamily: 'Georgia',
                fontFamilyFallback: const ['Times New Roman', 'serif'],
                fontSize: 63 + (value - 1) * 25,
                fontWeight: FontWeight.w400,
                height: 1,
                letterSpacing: -4,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 字样的顶线、字身和基线。辅助线不参与字号测量和手势。
class _TypeGuides extends CustomPainter {
  const _TypeGuides(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = color
      ..strokeWidth = .8;
    for (final y in [24.0, 39.0, 68.0]) {
      for (double x = 0; x < size.width; x += 6) {
        canvas.drawLine(Offset(x, y), Offset(x + 3, y), pen);
      }
    }
    for (final x in [21.0, 97.0]) {
      for (double y = 0; y < size.height; y += 6) {
        canvas.drawLine(Offset(x, y), Offset(x, y + 3), pen);
      }
    }
    pen.style = PaintingStyle.stroke;
    canvas.drawRect(const Rect.fromLTWH(18.5, 21.5, 5, 5), pen);
    canvas.drawRect(const Rect.fromLTWH(94.5, 65.5, 5, 5), pen);
  }

  @override
  bool shouldRepaint(_TypeGuides oldDelegate) => color != oldDelegate.color;
}
