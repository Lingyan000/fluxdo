import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'bar_variable_blur.dart';

/// 由顶栏判断可变半径能力，正文能否局部合成单独判断。
class BarBlurHost extends StatefulWidget {
  const BarBlurHost._({
    required this.enabled,
    required this.measure,
    required this.child,
  });

  final bool enabled;
  final bool measure;
  final Widget child;

  static bool supported(Size size) =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      ui.ImageFilter.isShaderFilterSupported &&
      size.width < size.height;

  static Widget wrap(
    BuildContext context, {
    required bool enabled,
    bool measure = true,
    required Widget child,
  }) {
    if (context.dependOnInheritedWidgetOfExactType<BarBlurScope>() != null) {
      return child;
    }
    final available = enabled && supported(MediaQuery.sizeOf(context));
    return BarBlurHost._(
      enabled: available,
      // 下层路由的时钟可能早于画面暂停。只停止计时与预热，
      // 保留已有背景，避免返回时短暂退回矩形裁切。
      measure: available && measure && TickerMode.valuesOf(context).enabled,
      child: child,
    );
  }

  @override
  State<BarBlurHost> createState() => _BarBlurHostState();
}

class _BarBlurHostState extends State<BarBlurHost> {
  static Future<ui.FragmentProgram?>? _prepared;
  ui.FragmentProgram? _program;
  int _generation = 0;
  List<ui.FrameTiming> _pending = const [];
  int _windows = 0;
  bool _listening = false;
  bool _settled = false;

  @override
  void initState() {
    super.initState();
    if (widget.measure) _start();
  }

  @override
  void didUpdateWidget(BarBlurHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.measure == oldWidget.measure) return;
    _stop();
    _generation++;
    if (widget.measure) _start();
  }

  void _start() {
    if (_settled) return;
    _windows = 0;
    _listening = true;
    SchedulerBinding.instance.addTimingsCallback(_measure);
  }

  void _stop() {
    if (!_listening) return;
    _listening = false;
    _pending = const [];
    SchedulerBinding.instance.removeTimingsCallback(_measure);
  }

  void _measure(List<ui.FrameTiming> timings) {
    if (!_listening || !mounted) return;
    final hz = View.of(context).display.refreshRate;
    final budget = 1000000 / (hz.isFinite && hz > 0 ? hz : 60);
    final active = _program != null;
    final limit = active ? budget : budget * .7;
    // 帧数据按时间顺序批量上报。用最靠近当前画面的完整窗口判断，
    // 不让入场时的慢帧或滚动前的空闲帧决定整个页面的滤镜。
    final window = active ? 24 : 12;
    if (timings.length < window && _pending.isNotEmpty) {
      timings = [..._pending, ...timings];
    }
    if (timings.length < window) {
      _pending = timings;
      return;
    }
    _pending = const [];
    var slow = 0;
    for (var i = timings.length - window; i < timings.length; i++) {
      if (timings[i].rasterDuration.inMicroseconds > limit) slow++;
    }
    // 启用后复核一次，至少三分之一的帧超预算就回退，本页不再来回切换。
    if (active) {
      _stop();
      _settled = true;
      if (slow >= 8) setState(() => _program = null);
      return;
    }
    _windows += timings.length ~/ window;
    if (slow > 2 && _windows < 5) return;
    _stop();
    if (slow <= 2) {
      _prepare(_generation);
    } else {
      _settled = true;
    }
  }

  static Future<ui.FragmentProgram?> _load() async {
    try {
      return await BarVariableBlur.prepare();
    } catch (error) {
      debugPrint('顶栏滤镜不可用，保留固定模糊。$error');
      return null;
    }
  }

  Future<void> _prepare(int generation) async {
    // 常驻动画会令空闲任务无限等待。有帧预算后让当前帧先提交，再异步预热。
    if (_prepared == null) await SchedulerBinding.instance.endOfFrame;
    if (!mounted || generation != _generation) return;
    final program = await (_prepared ??= _load());
    if (program == null || !mounted || generation != _generation) return;
    setState(() => _program = program);
    await SchedulerBinding.instance.endOfFrame;
    if (mounted && generation == _generation) _start();
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BarBlurScope(
    enabled: widget.enabled,
    program: _program,
    child: widget.child,
  );
}

class BarBlurScope extends InheritedWidget {
  const BarBlurScope({
    super.key,
    this.enabled = true,
    required this.program,
    required super.child,
  });

  final bool enabled;
  final ui.FragmentProgram? program;

  static BarBlurScope? maybeOf(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<BarBlurScope>();
    return scope != null && scope.enabled ? scope : null;
  }

  @override
  bool updateShouldNotify(BarBlurScope oldWidget) =>
      oldWidget.enabled != enabled || oldWidget.program != program;
}
