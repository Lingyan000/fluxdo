import 'dart:async';
import 'dart:collection';

import 'package:flutter/widgets.dart';

import 'flux_button.dart';
import 'flux_button_style.dart';
import 'flux_surface.dart';
import 'flux_theme.dart';
import 'motion.dart';

@immutable
class FluxMessage {
  const FluxMessage({
    required this.content,
    this.action,
    this.duration = const Duration(seconds: 4),
  });
  final Widget content;
  final FluxMessageAction? action;
  final Duration duration;
}

@immutable
class FluxMessageAction {
  const FluxMessageAction({required this.label, required this.onPressed});
  final String label;
  final VoidCallback onPressed;
}

/// 窗口级短提示。路由切换时保留队列，读屏用户操作带按钮的提示时不自动关闭。
class FluxMessenger extends StatefulWidget {
  const FluxMessenger({super.key, required this.child});
  final Widget child;

  static FluxMessengerState? maybeOf(BuildContext context) =>
      context.findAncestorStateOfType<FluxMessengerState>();
  static FluxMessengerState of(BuildContext context) => maybeOf(context)!;

  @override
  State<FluxMessenger> createState() => FluxMessengerState();
}

class FluxMessengerState extends State<FluxMessenger> {
  final _queue = Queue<FluxMessage>();
  Timer? _timer;
  bool _accessible = false;
  int _serial = 0;

  void show(FluxMessage message) {
    if (!mounted) return;
    _queue.addLast(message);
    if (_queue.length == 1) {
      setState(() {
        _serial++;
      });
      _schedule();
    }
  }

  void dismissCurrent() {
    if (!mounted || _queue.isEmpty) return;
    setState(() {
      _queue.removeFirst();
      _serial++;
    });
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    if (_queue.isEmpty || (_accessible && _queue.first.action != null)) return;
    _timer = Timer(_queue.first.duration, dismissCurrent);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final accessible = MediaQuery.accessibleNavigationOf(context);
    if (_accessible != accessible) {
      _accessible = accessible;
      _schedule();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final message = _queue.firstOrNull;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        Positioned.fill(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: AnimatedSwitcher(
              duration: isReducedMotionEnabled(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 150),
              child: message == null
                  ? null
                  : _MessagePanel(
                      key: ValueKey(_serial),
                      message: message,
                      onDismiss: dismissCurrent,
                      active: () =>
                          _queue.isNotEmpty && _queue.first == message,
                    ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MessagePanel extends StatelessWidget {
  const _MessagePanel({
    super.key,
    required this.message,
    required this.onDismiss,
    required this.active,
  });
  final FluxMessage message;
  final VoidCallback onDismiss;
  final bool Function() active;
  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final action = message.action;
    return SafeArea(
      top: false,
      minimum: EdgeInsets.fromLTRB(
        16,
        0,
        16,
        MediaQuery.viewInsetsOf(context).bottom + 16,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Dismissible(
          key: ObjectKey(message),
          direction: DismissDirection.down,
          resizeDuration: null,
          onDismissed: (_) {
            if (active()) onDismiss();
          },
          child: Semantics(
            container: true,
            liveRegion: true,
            onDismiss: () {
              if (active()) onDismiss();
            },
            child: FluxSurface(
              elevation: 4,
              color: colors.inverseSurface,
              borderRadius: theme.shapes.borderRadius(10),
              child: Padding(
                padding: EdgeInsetsDirectional.fromSTEB(
                  16,
                  action == null ? 14 : 4,
                  action == null ? 16 : 4,
                  action == null ? 14 : 4,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: DefaultTextStyle(
                        style: theme.text.body.copyWith(
                          color: colors.onInverseSurface,
                        ),
                        child: message.content,
                      ),
                    ),
                    if (action != null)
                      FluxButton(
                        variant: FluxButtonVariant.plain,
                        style: FluxButtonStyle.fixed(
                          foregroundColor: theme.colorScheme.inversePrimary,
                        ),
                        onPressed: () {
                          if (!active()) return;
                          onDismiss();
                          action.onPressed();
                        },
                        child: Text(action.label),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
