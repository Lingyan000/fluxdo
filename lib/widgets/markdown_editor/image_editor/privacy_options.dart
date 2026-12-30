import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../l10n/s.dart';
import '../../../services/ocr/image_mask_renderer.dart';
import '../../../services/ocr/ocr_model_store.dart';
import '../../../services/ocr/privacy_detector.dart';
import 'privacy.dart';
import 'toolbar.dart';

class PhotoPrivacyOptions extends StatelessWidget {
  const PhotoPrivacyOptions({
    super.key,
    required this.privacy,
    required this.side,
  });
  final PhotoPrivacy privacy;
  final bool side;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = FluxTheme.of(context);
    final manual = privacy.mode == MaskMode.manual;
    final groups = <PrivacyCategory, List<Rect>>{};
    for (final r in privacy.found) {
      (groups[r.category] ??= []).add(r.bounds);
    }
    final active = privacy.masks.detected;
    final total = privacy.found.length;
    final selected = active.length;
    final count = privacy.masks.manual.length;

    Widget category(PrivacyCategory key, List<Rect> boxes) {
      final (label, icon) = switch (key) {
        PrivacyCategory.phone => (s.imageMask_catPhone, AppIcons.phone),
        PrivacyCategory.email => (s.imageMask_catEmail, AppIcons.mail),
        PrivacyCategory.idCard => (s.imageMask_catIdCard, AppIcons.profile),
        PrivacyCategory.bankCard => (s.imageMask_catBankCard, AppIcons.payment),
        PrivacyCategory.secret => (s.imageMask_catSecret, AppIcons.key),
        PrivacyCategory.ipAddress => (s.imageMask_catIp, AppIcons.network),
        PrivacyCategory.account => (s.imageMask_catAccount, AppIcons.account),
        PrivacyCategory.qrCode => (s.imageMask_catQrCode, AppIcons.qrCode),
        PrivacyCategory.manual => (
          s.imageMask_catManual,
          AppIcons.markRectangle,
        ),
      };
      final n = boxes.where(active.contains).length;
      final checked = n == boxes.length;
      void select(bool value) => privacy.select(boxes, value);
      if (!side) {
        return FluxChoiceChip(
          label: Text('$label $n/${boxes.length}'),
          selected: checked,
          onSelected: select,
        );
      }
      return FluxCheckboxRow(
        key: ValueKey(key),
        value: checked,
        mixed: n > 0 && !checked,
        shape: theme.shapes.circle() as OutlinedBorder,
        dense: true,
        contentPadding: const EdgeInsetsDirectional.only(start: 14, end: 5),
        onChanged: select,
        secondary: AppIcon(icon, size: 18, color: theme.colors.secondary),
        title: Row(
          children: [
            Expanded(child: Text(label)),
            Text(
              s.imageMask_regionCount(boxes.length),
              style: theme.text.detail.copyWith(color: theme.colors.secondary),
            ),
          ],
        ),
      );
    }

    final toggle = FluxButton(
      variant: FluxButtonVariant.plain,
      onPressed: () =>
          privacy.select(privacy.found.map((r) => r.bounds), selected != total),
      child: Text(
        selected == total
            ? s.imageMask_deselectAll
            : s.imageMask_selectDetected,
      ),
    );
    Widget line(String title, [Widget? action]) => Row(
      children: [
        Expanded(child: Text(title, style: theme.text.body)),
        ?action,
      ],
    );
    Widget hint(String message) =>
        Text(message, textAlign: TextAlign.center, style: theme.text.detail);
    Widget panel(List<Widget> children) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );

    final manualPanel = panel([
      if (count > 0)
        line(
          s.imageMask_manualCount(count),
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: privacy.clearManual,
            child: Text(s.imageMask_clearManual),
          ),
        ),
      if (side && total > 0)
        FluxCard(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 12),
            child: Column(
              children: [
                AppIcon(
                  AppIcons.markRectangle,
                  size: 26,
                  color: theme.colors.selected,
                ),
                const SizedBox(height: 12),
                Text(
                  s.imageMask_hintManual,
                  textAlign: TextAlign.center,
                  style: theme.text.body,
                ),
              ],
            ),
          ),
        )
      else if (count == 0)
        hint(s.imageMask_hintManual),
    ]);
    final automaticPanel = panel([
      if (privacy.scanning)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            spacing: 10,
            children: [
              const FluxSpinner(size: 16),
              Expanded(
                child: Text(privacy.status(s), style: theme.text.detail),
              ),
            ],
          ),
        ),
      if (total > 0) ...[
        if (side) line(s.imageMask_selectedTotal(selected, total), toggle),
        if (side)
          FluxListGroup(
            children: [
              for (final e in groups.entries) category(e.key, e.value),
            ],
          )
        else
          PhotoStrip(
            side: false,
            children: [
              toggle,
              for (final e in groups.entries) category(e.key, e.value),
            ],
          ),
      ] else if (!privacy.scanning && !privacy.missing)
        hint(s.imageMask_noneSelected),
      if (privacy.missing) ...[
        if (total > 0) const SizedBox(height: 10),
        if (privacy.downloading) ...[
          Text(s.imageViewer_downloadingOcr, style: theme.text.detail),
          const SizedBox(height: 8),
          FluxLinearProgress(value: privacy.progress),
        ] else
          Row(
            children: [
              Expanded(
                child: Text(
                  '${s.imageMask_ocrNotDownloadedHint}（${(OcrModelStore.downloadBytes / 1048576).toStringAsFixed(1)} MiB）',
                  style: theme.text.detail,
                ),
              ),
              FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: privacy.download,
                child: Text(s.imageMask_downloadOcrAction),
              ),
            ],
          ),
      ],
    ]);

    final styles = {
      PrivacyMaskStyle.mosaic: s.imageMask_styleMosaic,
      PrivacyMaskStyle.blur: s.imageMask_styleBlur,
      PrivacyMaskStyle.solid: s.imageMask_styleSolid,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        FluxSegmentedControl<MaskMode>(
          items: [
            FluxSegment(value: MaskMode.automatic, label: s.imageMask_modeAuto),
            FluxSegment(value: MaskMode.manual, label: s.imageMask_modeManual),
          ],
          selected: privacy.mode,
          onSelected: privacy.selectMode,
        ),
        SizedBox(height: side ? 14 : 4),
        // 按两种模式中较高的内容占位，长译文或大字号换行也不会推移标签和样式栏。
        ConstrainedBox(
          constraints: BoxConstraints(minHeight: theme.density.minTarget),
          child: IndexedStack(
            index: manual ? 1 : 0,
            alignment: Alignment.center,
            children: [
              TickerMode(enabled: !manual, child: automaticPanel),
              manualPanel,
            ],
          ),
        ),
        if (side) ...[
          const SizedBox(height: 20),
          line(s.imageMask_appearance),
          const SizedBox(height: 8),
        ] else
          const SizedBox(height: 4),
        PhotoStrip(
          side: side,
          columns: 3,
          minWidth: 64,
          spacing: 4,
          children: [
            for (final e in styles.entries)
              PhotoOption(
                title: e.value,
                active: e.key == privacy.style,
                icon: ClipRRect(
                  borderRadius: theme.shapes.borderRadius(6),
                  child: CustomPaint(
                    size: const Size(54, 22),
                    painter: _Sample(
                      e.key,
                      theme.colors.secondary,
                      theme.colors.panelHigh,
                    ),
                  ),
                ),
                onTap: () => privacy.selectStyle(e.key),
              ),
          ],
        ),
      ],
    );
  }
}

class _Sample extends CustomPainter {
  const _Sample(this.style, this.ink, this.background);
  final PrivacyMaskStyle style;
  final Color ink, background;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..isAntiAlias = false
      ..color = FluxSwatches.black;
    if (style == PrivacyMaskStyle.solid) {
      canvas.drawRect(rect, paint);
    } else if (style == PrivacyMaskStyle.blur) {
      paint.shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [ink, background, ink, background, ink],
      ).createShader(rect);
      canvas.drawRect(rect, paint);
    } else {
      for (var i = 0; i < 4; i++) {
        for (var j = 0; j < 9; j++) {
          paint.color = Color.lerp(
            ink,
            background,
            ((i * 7 + j * 3 + i * j * 3) % 13) / 15,
          )!;
          canvas.drawRect(
            Rect.fromLTWH(
              j * size.width / 9,
              i * size.height / 4,
              size.width / 9 + .5,
              size.height / 4 + .5,
            ),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_Sample old) =>
      old.style != style || old.ink != ink || old.background != background;
}
