import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/gestures.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../utils/platform_utils.dart';
import '../../widgets/browser/browser_dock_motion.dart';
import 'mini_app_panel_motion.dart';

/// 话题内的运行弹窗：手机贴底、桌面居中，沿用公共弹层外壳。
class MiniAppPanelShell extends StatefulWidget {
  const MiniAppPanelShell({
    super.key,
    required this.builder,
    this.onHeightChanged,
    this.motion,
  });
  final Widget Function(ValueChanged<bool> onFullscreenChanged) builder;
  final ValueChanged<double>? onHeightChanged;
  final MiniAppPanelMotion? motion;

  @override
  State<MiniAppPanelShell> createState() => _MiniAppPanelShellState();
}

class _MiniAppPanelShellState extends State<MiniAppPanelShell> {
  bool _fullscreen = false;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final desktop = PlatformUtils.isDesktop;
      final localMedia = MediaQuery.of(context);
      final media = BrowserDockViewport.maybeOf(context)?.media ?? localMedia;
      final bottomInset = (media.size.height - localMedia.size.height).clamp(
        0.0,
        double.infinity,
      );
      final availableHeight =
          constraints.maxHeight + (desktop ? 0 : bottomInset);
      final height = _fullscreen
          ? availableHeight
          : desktop
          ? math.min(760.0, math.max(0.0, availableHeight - 48))
          : math.min(
              media.size.height * .8,
              math.max(0.0, availableHeight - media.padding.top - 12),
            );
      widget.onHeightChanged?.call(height);
      return Transform.translate(
        offset: Offset(0, desktop ? 0 : bottomInset),
        child: MediaQuery(
          data: desktop ? localMedia : media,
          child: Align(
            alignment: desktop ? Alignment.center : Alignment.bottomCenter,
            heightFactor: 1,
            child: SizedBox(
              width: desktop && !_fullscreen
                  ? math
                        .min(960, math.max(0, constraints.maxWidth - 48))
                        .toDouble()
                  : constraints.maxWidth,
              height: height,
              child: RepaintBoundary(
                child: FluxSheetScaffold(
                  expandToFill: true,
                  showCloseButton: false,
                  header: desktop || _fullscreen
                      ? const SizedBox.shrink()
                      : MiniAppPanelDragRegion(
                          motion: widget.motion,
                          child: const FluxSheetGrip(height: 24),
                        ),
                  contentPadding: EdgeInsets.zero,
                  borderRadius: _fullscreen
                      ? BorderRadius.zero
                      : desktop
                      ? context.shapes.borderRadius(28)
                      : null,
                  child: widget.builder((value) {
                    if (mounted && value != _fullscreen) {
                      setState(() => _fullscreen = value);
                    }
                  }),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// 仅在实际拖柄和工具栏内参加手势竞争。网页滚动区域不注册拖动识别器。
class MiniAppPanelDragRegion extends StatelessWidget {
  const MiniAppPanelDragRegion({
    super.key,
    required this.motion,
    required this.child,
  });

  final MiniAppPanelMotion? motion;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final drag = motion;
    if (drag == null) return child;
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: {
        _HeaderDragRecognizer:
            GestureRecognizerFactoryWithHandlers<_HeaderDragRecognizer>(
              _HeaderDragRecognizer.new,
              (recognizer) {
                recognizer.allowed = (_) => drag.canDrag?.call() == true;
                recognizer.onDown = (_) => drag.hold();
                recognizer.onUpdate = (event) => drag.drag(event.delta.dy);
                recognizer.onEnd = (event) => drag.release(event.primaryVelocity ?? 0);
                recognizer.onCancel = drag.cancel;
              },
            ),
      },
      child: child,
    );
  }
}

class _HeaderDragRecognizer extends VerticalDragGestureRecognizer {
  bool Function(PointerEvent)? allowed;
  @override
  bool isPointerAllowed(PointerEvent event) =>
      allowed?.call(event) == true && super.isPointerAllowed(event);
}
