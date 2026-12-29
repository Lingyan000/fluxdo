import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import 'directional_paging.dart';
import 'motion.dart';

/// 点击切换先发布目标索引，滑动则持续发布位置，松手停稳才提交索引。
class FluxTabController extends ChangeNotifier {
  FluxTabController({
    required this.length,
    required TickerProvider vsync,
    int initialIndex = 0,
    this.animationDuration = const Duration(milliseconds: 300),
  }) : assert(length >= 0),
       assert(
         initialIndex >= 0 && (initialIndex < length || initialIndex == 0),
       ),
       _index = initialIndex,
       _previous = initialIndex,
       _position = AnimationController.unbounded(
         vsync: vsync,
         value: initialIndex.toDouble(),
       );

  final int length;
  final Duration animationDuration;
  final AnimationController _position;
  int _index;
  int _previous;
  int _serial = 0;
  bool _changing = false;
  bool _disposed = false;
  Duration _duration = Duration.zero;
  Curve _curve = Curves.easeOutCubic;

  final _selections = <int, ValueNotifier<double>>{};

  /// 图标展开、文字和颜色与指示条使用同一份连续位置。
  /// 仅通知选中程度变化的栏目。见 docs/component-guidelines.md「弹层标题与退出」。
  ValueListenable<double> selectionAt(int index) {
    assert(index >= 0 && index < length);
    return _selections.putIfAbsent(index, () {
      double read() => (1 - (_position.value - index).abs()).clamp(0.0, 1.0);
      final selection = ValueNotifier(read());
      _position.addListener(() => selection.value = read());
      return selection;
    });
  }

  int get index => _index;
  int get previousIndex => _previous;
  bool get indexIsChanging => _changing;
  Animation<double>? get animation => _disposed ? null : _position.view;
  double get offset => _position.value - _index;

  set index(int value) => animateTo(value, duration: Duration.zero);
  set offset(double delta) {
    assert(delta.abs() <= 1);
    if (_changing || _disposed || length == 0) return;
    _position.value = (_index + delta).clamp(0.0, length - 1.0);
  }

  void animateTo(
    int value, {
    Duration? duration,
    Curve curve = Curves.easeOutCubic,
  }) {
    assert(value >= 0 && value < length);
    if (_disposed || value == _index || value < 0 || value >= length) return;
    _previous = _index;
    _index = value;
    final request = ++_serial;
    _duration = duration ?? animationDuration;
    _curve = curve;
    _changing = _duration > Duration.zero;
    if (!_changing) {
      _position.value = value.toDouble();
      notifyListeners();
      return;
    }
    _position
        .animateTo(value.toDouble(), duration: _duration, curve: _curve)
        .whenCompleteOrCancel(() {
          if (_disposed || _serial != request) return;
          _changing = false;
          notifyListeners();
        });
    notifyListeners();
  }

  void _fromPage(double page, {required bool settled}) {
    if (_disposed || length == 0) return;
    final location = page.clamp(0.0, length - 1.0);
    final next = location.round();
    final commit = settled || (_index - location).abs() >= 1;
    final interrupted = _changing;
    _serial++;
    _changing = false;
    _duration = Duration.zero;
    final changed = commit && _index != next;
    if (changed) {
      _previous = _index;
      _index = next;
    }
    final value = settled ? next.toDouble() : location;
    if (_position.value != value || interrupted) _position.value = value;
    if (changed || interrupted) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _position.dispose();
    for (final selection in _selections.values) {
      selection.dispose();
    }
    super.dispose();
  }
}

/// 同一局部路由下的栏目与分页共享控制器，替换栏目集合后保持有效选项。
class FluxDefaultTabController extends StatefulWidget {
  const FluxDefaultTabController({
    super.key,
    required this.length,
    this.initialIndex = 0,
    required this.child,
  });
  final int length;
  final int initialIndex;
  final Widget child;

  static FluxTabController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_TabScope>()?.controller;
  static FluxTabController of(BuildContext context) =>
      maybeOf(context) ??
      (throw FlutterError('标签页需要控制器或上层 FluxDefaultTabController。'));

  @override
  State<FluxDefaultTabController> createState() => _DefaultTabsState();
}

class _TabScope extends InheritedWidget {
  const _TabScope(this.controller, Widget child) : super(child: child);
  final FluxTabController controller;
  @override
  bool updateShouldNotify(_TabScope oldWidget) =>
      controller != oldWidget.controller;
}

class _DefaultTabsState extends State<FluxDefaultTabController>
    with TickerProviderStateMixin {
  late FluxTabController _controller;
  @override
  void initState() {
    super.initState();
    _controller = FluxTabController(
      length: widget.length,
      vsync: this,
      initialIndex: widget.initialIndex,
    );
  }

  @override
  void didUpdateWidget(FluxDefaultTabController oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.length != oldWidget.length) {
      final old = _controller;
      _controller = FluxTabController(
        length: widget.length,
        vsync: this,
        initialIndex: widget.length == 0
            ? 0
            : old.index.clamp(0, widget.length - 1),
      );
      old.dispose();
    }
  }

  @override
  Widget build(BuildContext context) => _TabScope(_controller, widget.child);
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }
}

/// 保留滚动组件自身的手势竞技场。跨多个栏目直接定位，避免中间页依次加载。
class DirectionalTabBarView extends StatefulWidget {
  const DirectionalTabBarView({
    super.key,
    this.controller,
    this.physics,
    required this.children,
  });
  final FluxTabController? controller;
  final ScrollPhysics? physics;
  final List<Widget> children;

  /// 读取通知来源所在的实际页。切页过程中保活页也可能上报列表尺寸变化。
  static int? maybePageIndexOf(BuildContext? context) =>
      context?.getInheritedWidgetOfExactType<_TabPageScope>()?.index;

  @override
  State<DirectionalTabBarView> createState() => _DirectionalTabBarViewState();
}

class _TabPageScope extends InheritedWidget {
  _TabPageScope(this.index, Widget child)
    : super(key: child.key == null ? null : ValueKey(child.key), child: child);

  final int index;

  @override
  bool updateShouldNotify(_TabPageScope oldWidget) => index != oldWidget.index;
}

class _DirectionalTabBarViewState extends State<DirectionalTabBarView> {
  FluxTabController? _tabs;
  late PageController _pages;
  int _target = 0;
  int _request = 0;
  bool _writing = false;
  bool _moving = false;
  bool _reduceMotion = false;

  void _bind() {
    final tabs = widget.controller ?? FluxDefaultTabController.of(context);
    assert(tabs.length == widget.children.length);
    if (_tabs == tabs) return;
    _request++;
    _moving = false;
    if (_tabs != null) {
      _tabs!.removeListener(_follow);
      _pages.dispose();
    }
    _target = tabs.index;
    _pages = PageController(initialPage: _target, keepPage: false);
    _tabs = tabs..addListener(_follow);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = isReducedMotionEnabled(context);
    _bind();
  }

  @override
  void didUpdateWidget(DirectionalTabBarView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _bind();
  }

  void _follow() {
    final tabs = _tabs!;
    if (_writing || tabs.index == _target) return;
    _target = tabs.index;
    final request = ++_request;
    if (!_pages.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && request == _request && _pages.hasClients) {
          _pages.jumpToPage(_target);
        }
      });
      return;
    }
    final distance = (_target - (_pages.page ?? 0)).abs();
    _moving = true;
    if (_reduceMotion || tabs._duration == Duration.zero || distance > 1.01) {
      _pages.jumpToPage(_target);
      _moving = false;
    } else {
      _pages
          .animateToPage(_target, duration: tabs._duration, curve: tabs._curve)
          .whenComplete(() {
            if (mounted && request == _request) _moving = false;
          });
    }
  }

  bool _sync(ScrollNotification event) {
    if (event.depth != 0 || event.metrics is! PageMetrics || _writing) {
      return false;
    }
    if (event is ScrollStartNotification && event.dragDetails != null ||
        event is ScrollUpdateNotification && event.dragDetails != null) {
      _moving = false;
      _request++;
    }
    if (_moving) return false;
    if (event is! ScrollUpdateNotification && event is! ScrollEndNotification) {
      return false;
    }
    final page = (event.metrics as PageMetrics).page;
    if (page == null) return false;
    _writing = true;
    try {
      _tabs!._fromPage(page, settled: event is ScrollEndNotification);
      _target = _tabs!.index;
    } finally {
      _writing = false;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollNotification>(
        onNotification: _sync,
        child: DirectionalPageView(
          controller: _pages,
          physics: widget.physics ?? const ClampingScrollPhysics(),
          children: [
            for (var i = 0; i < widget.children.length; i++)
              _TabPageScope(i, widget.children[i]),
          ],
        ),
      );
  @override
  void dispose() {
    _tabs?.removeListener(_follow);
    _pages.dispose();
    super.dispose();
  }
}
