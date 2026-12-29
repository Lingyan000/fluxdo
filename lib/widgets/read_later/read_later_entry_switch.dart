import 'dart:async';
import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../providers/preferences_provider.dart';
import '../../providers/theme_provider.dart';

/// 标题行的入口切换与短时提示。提示跟随清单，不替换移除后的撤销操作。
class ReadLaterEntryControls extends ConsumerStatefulWidget {
  const ReadLaterEntryControls({
    super.key,
    required this.foreground,
    required this.opacity,
    required this.inset,
    required this.headerBuilder,
    required this.cards,
  });

  final Color foreground;
  final Animation<double> opacity;
  final double inset;
  final Widget Function(Widget entrySwitch) headerBuilder;
  final Widget cards;

  @override
  ConsumerState<ReadLaterEntryControls> createState() =>
      _ReadLaterEntryControlsState();
}

class _ReadLaterEntryControlsState
    extends ConsumerState<ReadLaterEntryControls> {
  static const _seenKey = 'read_later_entry_hint_seen';
  static const _padding = EdgeInsets.symmetric(horizontal: 12, vertical: 8);
  static const _gap = 6.0;
  Timer? _timer;
  bool _intro = true;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    final prefs = ref.read(sharedPreferencesProvider);
    if (prefs.getBool(_seenKey) != true) {
      _visible = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (ModalRoute.isCurrentOf(context) == true) {
          prefs.setBool(_seenKey, true);
        }
        if (_intro && _visible) _autoHide(const Duration(seconds: 3));
      });
    }
  }

  void _autoHide(Duration duration) {
    _timer?.cancel();
    _timer = Timer(duration, _hide);
  }

  void _hide() {
    _timer?.cancel();
    if (_visible) setState(() => _visible = false);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Widget _buildSwitch(BuildContext context, bool inFeed) {
    final l10n = context.l10n;
    return MouseRegion(
      onEnter: (_) => _hide(),
      child: FluxTooltip(
        message: inFeed
            ? l10n.readLater_switchToBubble
            : l10n.readLater_switchToFeed,
        preferBelow: false,
        onTriggered: _hide,
        child: FluxIconButton(
          onPressed: () {
            ref.read(preferencesProvider.notifier).setReadLaterInFeed(!inFeed);
            setState(() {
              _intro = false;
              _visible = true;
            });
            _autoHide(const Duration(milliseconds: 1600));
          },
          icon: AppIcon(
            AppIcons.swap,
            size: 24,
            color: widget.foreground,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final inFeed = ref.watch(
      preferencesProvider.select((p) => p.readLaterInFeed),
    );
    final l10n = context.l10n;
    final theme = FluxTheme.of(context);
    final intro = l10n.readLater_entryHint;
    final feed = l10n.readLater_entryChanged(l10n.readLater_homeFeed);
    final bubble = l10n.readLater_entryChanged(l10n.readLater_floatingButton);
    final message = _intro
        ? intro
        : inFeed
        ? feed
        : bubble;
    final style = theme.textTheme.labelLarge?.copyWith(
      color: theme.colorScheme.onInverseSurface,
    );
    final duration = isReducedMotionEnabled(context)
        ? Duration.zero
        : const Duration(milliseconds: 150);
    final notice = _visible
        ? FluxSurface(
            color: theme.colorScheme.inverseSurface,
            borderRadius: context.shapes.borderRadius(12),
            child: Padding(
              padding: _padding,
              child: Semantics(
                liveRegion: true,
                child: Text(message, textAlign: TextAlign.center, style: style),
              ),
            ),
          )
        : null;
    return LayoutBuilder(
      builder: (context, constraints) {
        // 预留多种提示中的最大高度，切换或淡出时不挪动标题和卡片。
        final maxWidth = math.max(
          0.0,
          constraints.maxWidth - 2 * widget.inset - _padding.horizontal,
        );
        final painter = TextPainter(
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          locale: Localizations.maybeLocaleOf(context),
        );
        double height = 0;
        for (final text in [intro, feed, bubble]) {
          painter.text = TextSpan(text: text, style: style);
          painter.layout(maxWidth: maxWidth);
          height = math.max(height, painter.height);
        }
        painter.dispose();
        final space = height + _padding.vertical + _gap;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: space,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  widget.inset,
                  0,
                  widget.inset,
                  _gap,
                ),
                child: Align(
                  alignment: Alignment.bottomRight,
                  child: FadeTransition(
                    opacity: widget.opacity,
                    child: AnimatedSwitcher(duration: duration, child: notice),
                  ),
                ),
              ),
            ),
            widget.headerBuilder(_buildSwitch(context, inFeed)),
            const SizedBox(height: 12),
            widget.cards,
            SizedBox(height: space),
          ],
        );
      },
    );
  }
}
