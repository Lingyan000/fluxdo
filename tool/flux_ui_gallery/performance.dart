import 'dart:async';
import 'dart:ui' show FrameTiming;

import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/app_localizations.dart';
import 'package:flutter/foundation.dart' show kDebugMode, kProfileMode;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/widgets.dart';

/// 给重建计数划定范围，工具栏和统计栏自身的更新不计入预览。
class GalleryPreviewScope extends InheritedWidget {
  const GalleryPreviewScope({super.key, required super.child});

  @override
  bool updateShouldNotify(GalleryPreviewScope oldWidget) => false;
}

typedef FrameSample = ({double fps, int uiUs, int rasterUs, int rebuilds});

/// 每次只处理一个采样窗口，UI 和光栅化可流水执行，分别统计耗时。
FrameSample summarizeFrames(
  List<FrameTiming> frames,
  Duration elapsed,
  int rebuilds,
) {
  int p95(List<int> values) {
    if (values.isEmpty) return 0;
    values.sort();
    return values[(values.length * .95).ceil() - 1];
  }

  return (
    fps: elapsed.inMicroseconds == 0
        ? 0.0
        : frames.length *
              Duration.microsecondsPerSecond /
              elapsed.inMicroseconds,
    uiUs: p95([for (final f in frames) f.buildDuration.inMicroseconds]),
    rasterUs: p95([for (final f in frames) f.rasterDuration.inMicroseconds]),
    rebuilds: rebuilds,
  );
}

class GalleryPerformance extends StatefulWidget {
  const GalleryPerformance({super.key});

  @override
  State<GalleryPerformance> createState() => _GalleryPerformanceState();
}

class _GalleryPerformanceState extends State<GalleryPerformance> {
  final _frames = <FrameTiming>[];
  final _elapsed = Stopwatch();
  RebuildDirtyWidgetCallback? _previous;
  int _rebuilds = 0;
  FrameSample? _sample;
  Timer? _timer;
  bool _active = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _start() {
    _active = true;
    _frames.clear();
    _rebuilds = 0;
    SchedulerBinding.instance.addTimingsCallback(_onFrames);
    if (kDebugMode) {
      _previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = _onBuild;
    }
  }

  void _stop() {
    if (!_active) return;
    _active = false;
    _timer?.cancel();
    _timer = null;
    _elapsed.stop();
    SchedulerBinding.instance.removeTimingsCallback(_onFrames);
    if (kDebugMode && debugOnRebuildDirtyWidget == _onBuild) {
      debugOnRebuildDirtyWidget = _previous;
    }
    _frames.clear();
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  void _onFrames(List<FrameTiming> frames) {
    if (!_active || frames.isEmpty) return;
    _frames.addAll(frames);
    // 有帧才开采样窗口，空闲时不维持周期定时器。
    if (_timer != null) return;
    _elapsed
      ..reset()
      ..start();
    _timer = Timer(const Duration(seconds: 1), _publish);
  }

  void _onBuild(Element element, bool builtOnce) {
    if (builtOnce &&
        element.getInheritedWidgetOfExactType<GalleryPreviewScope>() != null) {
      _rebuilds++;
    }
    _previous?.call(element, builtOnce);
  }

  void _publish() {
    _timer = null;
    _elapsed.stop();
    final elapsed = _elapsed.elapsed;
    // 空闲时不要让统计栏自己触发的孤立帧维持刷新。
    final next = _frames.length < 2 && _rebuilds == 0
        ? null
        : summarizeFrames(_frames, elapsed, _rebuilds);
    _frames.clear();
    _rebuilds = 0;
    if (_sample != next) setState(() => _sample = next);
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final l = Translations.of(context);
    final sample = _sample;
    final rate = View.of(context).display.refreshRate;
    final paused = !_active;
    final compact = MediaQuery.sizeOf(context).width < 800;
    Widget metric(String name, String value, {bool over = false}) => Flex(
      direction: compact ? Axis.vertical : Axis.horizontal,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          name,
          style: theme.text.detail.copyWith(color: theme.colors.secondary),
        ),
        if (!compact) const SizedBox(width: 7),
        Text(
          value,
          style: theme.text.label.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
            color: over ? theme.colors.danger : theme.colors.foreground,
          ),
        ),
      ],
    );
    Widget duration(String name, int? us) => metric(
      name,
      us == null ? '—' : '${(us / 1000).toStringAsFixed(2)} ms',
      over: us != null && us * rate > Duration.microsecondsPerSecond,
    );

    final metrics = [
      metric('FPS', sample == null ? '—' : sample.fps.toStringAsFixed(1)),
      duration('UI P95', sample?.uiUs),
      duration('Raster P95', sample?.rasterUs),
      if (kDebugMode)
        metric(l.gallery_builds, sample?.rebuilds.toString() ?? '—'),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: Row(
        children: [
          FluxTooltip(
            message: l.gallery_metricsHelp,
            child: AppIcon(
              AppIcons.speed,
              semanticLabel: l.gallery_performance,
              color: paused ? theme.colors.secondary : theme.colors.accent,
              size: 20,
            ),
          ),
          SizedBox(width: compact ? 6 : 14),
          Expanded(
            child: compact
                ? Row(
                    children: [
                      for (final item in metrics)
                        Expanded(
                          child: FittedBox(fit: BoxFit.scaleDown, child: item),
                        ),
                    ],
                  )
                : Align(
                    alignment: AlignmentDirectional.centerStart,
                    heightFactor: 1,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        spacing: 24,
                        children: [
                          Text(
                            kDebugMode
                                ? 'DEBUG'
                                : kProfileMode
                                ? 'PROFILE'
                                : 'RELEASE',
                            style: theme.text.detail.copyWith(
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1,
                            ),
                          ),
                          if (rate > 0)
                            Text(
                              '${rate.round()} Hz',
                              style: theme.text.detail,
                            ),
                          ...metrics,
                        ],
                      ),
                    ),
                  ),
          ),
          FluxIconButton(
            label: paused ? l.gallery_resume : l.gallery_pause,
            icon: AppIcon(paused ? AppIcons.play : AppIcons.pause, size: 18),
            onPressed: () => setState(paused ? _start : _stop),
          ),
        ],
      ),
    );
  }
}
