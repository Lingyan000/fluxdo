import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import '../../../l10n/s.dart';
import '../../../utils/dialog_utils.dart';
import 'label_dialog.dart';
import 'layers.dart';

Future<PhotoSignature?> writePhotoSignature(BuildContext context, Size size) {
  if (FluxAdaptive.of(context).platform.isDesktopPlatform) {
    return showAppDialog<PhotoSignature>(
      context: context,
      builder: (_) => FluxDialog(
        constraints: const BoxConstraints(maxWidth: 620, maxHeight: 460),
        clipBehavior: Clip.antiAlias,
        child: _SignaturePad(size: size),
      ),
    );
  }
  return showAppBottomSheet<PhotoSignature>(
    context: context,
    isScrollControlled: true,
    enableDrag: false,
    showDragHandle: false,
    builder: (_) => _SignaturePad(size: size),
  );
}

class _SignaturePad extends StatefulWidget {
  const _SignaturePad({required this.size});
  final Size size;

  @override
  State<_SignaturePad> createState() => _SignaturePadState();
}

class _SignaturePadState extends State<_SignaturePad> {
  final _strokes = <Path>[];
  Color _color = FluxSwatches.black;
  int? _pointer;
  Path? _active;
  Offset? _last;

  void _finish() {
    final path = Path();
    for (final stroke in _strokes) {
      path.addPath(stroke, Offset.zero);
    }
    final bounds = path.getBounds();
    final scale = math.min(
      widget.size.width * .42 / math.max(32, bounds.width),
      widget.size.height * .24 / math.max(24, bounds.height),
    );
    Navigator.of(context).pop(
      PhotoSignature(
        path: path
            .shift(-bounds.center)
            .transform(Matrix4.diagonal3Values(scale, scale, 1).storage),
        color: _color,
        width: 3.2 * scale,
      ),
    );
  }

  void _end({bool cancel = false}) {
    setState(() {
      if (!cancel && _active != null) {
        _active!.lineTo(_last!.dx, _last!.dy);
        _strokes.add(_active!);
      }
      _active = null;
      _last = null;
      _pointer = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = FluxTheme.of(context);
    final lightInk = _color.computeLuminance() > .5;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .74,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: PhotoColors(
                color: _color,
                onChanged: (color) => setState(() => _color = color),
              ),
            ),
            Expanded(
              child: Semantics(
                label: s.imageEditor_signHere,
                excludeSemantics: true,
                child: LayoutBuilder(
                  builder: (context, constraints) => Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (e) {
                      if (_pointer != null) return;
                      final p = _last = e.localPosition;
                      setState(() {
                        _pointer = e.pointer;
                        _active = Path()
                          ..moveTo(p.dx, p.dy)
                          ..relativeLineTo(.01, 0);
                      });
                    },
                    onPointerMove: (e) {
                      if (e.pointer != _pointer) return;
                      // 手指移出签名区域时，导出仅保留能在画板上看到的笔迹。
                      final p = Offset(
                        e.localPosition.dx.clamp(0, constraints.maxWidth),
                        e.localPosition.dy.clamp(0, constraints.maxHeight),
                      );
                      final mid = (_last! + p) / 2;
                      _active!.quadraticBezierTo(
                        _last!.dx,
                        _last!.dy,
                        mid.dx,
                        mid.dy,
                      );
                      _last = p;
                      setState(() {});
                    },
                    onPointerUp: (e) {
                      if (e.pointer == _pointer) _end();
                    },
                    onPointerCancel: (e) {
                      if (e.pointer == _pointer) _end(cancel: true);
                    },
                    child: ClipRect(
                      child: ColoredBox(
                        color: lightInk
                            ? FluxSwatches.black87
                            : FluxSwatches.white,
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: _SignaturePainter([
                              ..._strokes,
                              ?_active,
                            ], _color),
                            child: Center(
                              child: _strokes.isEmpty && _active == null
                                  ? Text(
                                      s.imageEditor_signHere,
                                      style: theme.text.body.copyWith(
                                        color: lightInk
                                            ? FluxSwatches.white70
                                            : FluxSwatches.black54,
                                      ),
                                    )
                                  : null,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  FluxIconButton(
                    label: s.common_cancel,
                    icon: AppIcon(AppIcons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                  const Spacer(),
                  FluxIconButton(
                    label: s.common_undo,
                    icon: AppIcon(AppIcons.undo),
                    onPressed: _strokes.isEmpty
                        ? null
                        : () => setState(() => _strokes.removeLast()),
                  ),
                  FluxButton(
                    variant: FluxButtonVariant.plain,
                    onPressed: _strokes.isEmpty
                        ? null
                        : () => setState(_strokes.clear),
                    child: Text(s.common_clear),
                  ),
                  const Spacer(),
                  FluxIconButton(
                    label: s.common_confirm,
                    icon: AppIcon(AppIcons.check),
                    onPressed: _strokes.isEmpty || _active != null
                        ? null
                        : _finish,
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

class _SignaturePainter extends CustomPainter {
  const _SignaturePainter(this.strokes, this.color);
  final List<Path> strokes;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.2
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    for (final path in strokes) {
      canvas.drawPath(path, pen);
    }
  }

  @override
  bool shouldRepaint(_SignaturePainter oldDelegate) =>
      oldDelegate.strokes != strokes || oldDelegate.color != color;
}
