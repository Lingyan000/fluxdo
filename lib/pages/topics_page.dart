import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' as ui show lerpDouble;

import 'package:flutter/foundation.dart' hide Category;
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart' show SpringDescription, SpringSimulation;
import 'package:app_icons/app_icons.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_riverpod/legacy.dart';
import 'package:positioned_sliver_list/positioned_sliver_list.dart';

import '../models/topic.dart';
import '../theme/color_contrast.dart';
import '../theme/style_decorations.dart';
import '../theme/theme_style.dart';
import '../modules/mini_apps/home_mini_apps_layer.dart';
import '../modules/mini_apps/mini_app_interaction.dart';

import '../models/category.dart';
import '../providers/discourse_providers.dart';
import '../providers/selected_topic_provider.dart';
import '../providers/pinned_categories_provider.dart';
import 'login_page.dart';
import 'topic_detail_page/topic_detail_page.dart';
import 'search_page.dart';
import '../models/search_filter.dart';
import '../widgets/common/notification_icon_button.dart';
import '../widgets/common/positioned_stream_list.dart';
import '../widgets/topic/topic_list_skeleton.dart';
import '../widgets/topic/keyword_filter_hint_bar.dart';
import '../widgets/topic/topic_list_update_banner.dart';
import '../widgets/topic/topic_list_updates_mixin.dart';
import '../widgets/topic/topic_filter_menu.dart';
import '../widgets/common/topic_badges.dart';
import '../widgets/common/search_capsule.dart';
import '../widgets/topic/category_drawer.dart';
import '../widgets/topic/topic_card_appearance.dart';
import '../widgets/topic/topic_card_layout.dart';
import '../widgets/topic/topic_card_prewarmer.dart';
import '../widgets/topic/topic_item_builder.dart';
import '../widgets/topic/pinned_topics_header.dart';
import '../widgets/common/tag_selection_sheet.dart';
import '../widgets/common/empty_list_view.dart';
import '../widgets/common/paged_list_footer.dart';
import '../navigation/nav_action_bus.dart';
import '../providers/app_state_refresher.dart';
import '../providers/preferences_provider.dart';
import '../providers/read_later_provider.dart';
import '../widgets/read_later/read_later_feed_entry.dart';
import '../utils/load_more_coordinator.dart';
import '../utils/async_presentation_cache.dart';
import '../utils/motion_springs.dart';
import '../utils/topic_keyword_filter.dart';
import '../utils/pinned_topics.dart';
import '../utils/frame_jank_monitor.dart';
import '../utils/responsive.dart';
import '../widgets/layout/master_detail_layout.dart';
import '../widgets/layout/bottom_nav_clearance.dart';
import '../widgets/common/error_view.dart';
import '../widgets/common/loading_dialog.dart';

import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';

import '../widgets/offline_indicator.dart';
import '../l10n/s.dart';
import '../models/shortcut_binding.dart';
import '../providers/shortcut_provider.dart';
import '../widgets/desktop_refresh_indicator.dart';
import '../services/toast_service.dart';
import '../utils/dialog_utils.dart';
import '../utils/platform_utils.dart';

class ScrollToTopNotifier extends StateNotifier<int> {
  ScrollToTopNotifier() : super(0);

  void trigger() => state++;
}

final scrollToTopProvider = StateNotifierProvider<ScrollToTopNotifier, int>((
  ref,
) {
  return ScrollToTopNotifier();
});

/// 顶栏/底栏可见性进度（0.0 = 完全隐藏, 1.0 = 完全显示）
final barVisibilityProvider = StateProvider<double>((ref) => 1.0);

final _refreshSignalProvider = StateNotifierProvider<ScrollToTopNotifier, int>(
  (ref) => ScrollToTopNotifier(),
);

/// 首页快捷入口和底栏手势共用当前分类的回顶刷新。
void refreshHomeTopics(WidgetRef ref) {
  ref.read(scrollToTopProvider.notifier).trigger();
  ref.read(_refreshSignalProvider.notifier).trigger();
  ref.resetNavScrollProgress(NavEntryIds.home);
}

/// 常驻栏与普通页面同高。搜索行单独参与折叠，不改变列表吸附的距离。
const _toolbarRowHeight = FluxPageBar.standardHeight;
const _capsuleRowHeight = SearchCapsule.rowHeight;
const _navRowHeight = FluxTabBar.slidingHeight;
const _tagsRowHeight = 36.0;
const _listTopGap = 8.0;

/// 固定栏只展示当前分类的更新，队列和请求仍归各自的列表管理。
typedef _TopicBarUpdate = ({
  TopicListUpdateQuery query,
  int count,
  bool loading,
  VoidCallback onTap,
});

/// 首页运动系统统一弹簧,定义与说明见 [kHeaderMotionSpring]。
final SpringDescription _kHeaderSpring = kHeaderSpringDescription;

/// 顶栏收放控制器。两种收放语义分治（iOS/Telegram 搜索栏范式）：
///
/// - **胶囊段 = 位置驱动**：`capsuleOffset = pixels.clamp(0, 48)`，是
///   滚动位置的纯函数 —— 搜索胶囊只在列表顶部 48px 内擦洗展开/收起，
///   深处上滑不会冒出来（搜索是"内容的一部分"，随内容离场回场）。
/// - **工具段（分类行 + 底栏联动）= enterAlways 增量驱动**：深处
///   上滑即回、下滑即走（分类/底栏是"工具"）;近顶被位置钳制强制
///   全展开，与胶囊段无缝衔接。
///
/// snap/展开只动本 controller 或驱动列表，头部是 overlay 层自行收放。
class _HeaderCollapseController extends ChangeNotifier {
  _HeaderCollapseController({
    required this._vsync,
    required this.onVisibilityChanged,
    required this._locked,
    required double extent,
  }) {
    _applyExtent(extent);
  }

  final TickerProvider _vsync;

  /// 可见性联动（1 - barOffset/barExtent），供底栏滑出等外部消费。
  /// 通知发生在滚动回调/动画 tick（build 之外），可同步写 provider。
  final ValueChanged<double> onVisibilityChanged;

  AnimationController? _snapAnim;
  double _capsuleOffset = 0.0;
  double _barOffset = 0.0;
  double _barExtent = _capsuleRowHeight;
  double _extent = _capsuleRowHeight;
  bool _locked;
  bool reduceMotion = false;
  double _lastReportedVisibility = 1.0;

  /// 本次手势/滚轮会话起点的列表位置与工具段收起量（ScrollStart
  /// (drag)/滚轮会话首事件写入）。顶带吸附按起点分治迟滞;工具段
  /// 回滚判定需要起点收起量（区分"收起态被蹭开"与"展开态收到一半"，
  /// 见 _settleBarAfterScroll）。
  double gestureStartPixels = 0.0;
  double gestureStartBarOffset = 0.0;

  void noteGestureStart(double pixels) {
    gestureStartPixels = pixels;
    gestureStartBarOffset = _barOffset;
  }

  // —— 胶囊 morph 弹簧跟随器 ——
  // morph 若被滚动 1:1 擦洗，整段飞行只映射在头 48px 滚动距离里：快甩
  // 两三帧滚完 = 胶囊瞬移进角落;方向微抖 = 整段横飞反复。跟随器让
  // 滚动只改目标值，morph 以临界阻尼弹簧趋近 —— 带速度状态，目标
  // 反向时运动连续无折角（一阶指数滤波在反向瞬间有可感的"折"）。
  Ticker? _morphTicker;
  double _morph = 0.0;
  double _morphVelocity = 0.0;
  Duration? _lastMorphTick;

  /// 搜索框和它所占的行同步运动，分类行始终在框的下方。
  double get morphProgress => _morph;

  double get _morphTarget =>
      (_capsuleOffset / _capsuleRowHeight).clamp(0.0, 1.0);

  void _syncMorph() {
    if ((_morphTarget - _morph).abs() < 0.001) return;
    final ticker = _morphTicker ??= _vsync.createTicker(_onMorphTick);
    if (!ticker.isActive) {
      _lastMorphTick = null;
      ticker.start();
    }
  }

  void _onMorphTick(Duration elapsed) {
    final last = _lastMorphTick;
    _lastMorphTick = elapsed;
    final dt =
        ((last == null ? 16.7 : (elapsed - last).inMicroseconds / 1000.0) /
                1000.0)
            .clamp(0.0, 0.05);
    final target = _morphTarget;
    // 使用同族弹簧的解析解，帧间隔较大时也能收敛，并延续当前速度。
    final spring = SpringSimulation(
      _kHeaderSpring,
      _morph,
      target,
      _morphVelocity,
    );
    _morph = spring.x(dt).clamp(0.0, 1.0);
    _morphVelocity = spring.dx(dt);
    if ((target - _morph).abs() < 0.003 && _morphVelocity.abs() < 0.05) {
      _morph = target;
      _morphVelocity = 0.0;
      _morphTicker?.stop();
      _lastMorphTick = null;
    }
    notifyListeners();
  }

  /// 胶囊段收起量（位置驱动，0 = 全展开胶囊，48 = 已 morph 成图标）
  double get capsuleOffset => _capsuleOffset;

  /// 工具段收起量（enterAlways 累计，0 = 分类/底栏全显）
  double get barOffset => _barOffset;

  /// 工具段总量（分类行与标签行高度之和，均隐藏时保留 48，保证底栏联动
  /// 仍有收放行程）
  double get barExtent => _barExtent;

  /// 工具段收起进度 0..1（分类行 heightFactor 与底栏可见性共用）
  double get barProgress =>
      _barExtent <= 0 ? 0.0 : (_barOffset / _barExtent).clamp(0.0, 1.0);

  // 从底行开始收起，标签收完后分类才让位给标题。两行始终共享原来的滚动总量。
  double get categoryProgress =>
      (1 - _barExtent * (1 - barProgress) / _navRowHeight).clamp(0.0, 1.0);

  double get tagsProgress => (_barOffset / _tagsRowHeight).clamp(0.0, 1.0);

  /// 可折叠总高（胶囊 48 + 分类/标签行;列表 topInset 同源）
  double get extent => _extent;

  // 只在首条内容越过常驻栏边界时切换材质。分类列表各自保留滚动位置。
  ScrollController? _activeList;
  bool _underBar = false;
  bool get underBar => _underBar;

  bool get _hasUnderlap {
    final positions = _activeList?.positions;
    if (positions == null ||
        positions.length != 1 ||
        !positions.first.hasPixels) {
      return false;
    }
    // 搜索吸附时首项可能短暂擦过栏底。进入时跨过一段列表留白才点亮，
    // 返回时等首项完全退出再熄灭。模糊和整组高光共用这对边界。
    final overlap = positions.first.extentAboveViewport - _extent - _listTopGap;
    return overlap > (_locked || _underBar ? 0 : _listTopGap);
  }

  void bindList(ScrollController? activeList) {
    if (_activeList != activeList) {
      _activeList?.removeListener(syncUnderlap);
      _activeList = activeList?..addListener(syncUnderlap);
      _underBar = false;
    }
    _underBar = _hasUnderlap;
  }

  void syncUnderlap() {
    final next = _hasUnderlap;
    if (_underBar == next) return;
    _underBar = next;
    notifyListeners();
  }

  set extent(double value) {
    if (_extent == value) return;
    // setter 在 build 期被调（_syncTabsIfNeeded 路径），不能同步
    // notify/写 provider;夹紧与可见性重报推迟到帧末。
    _applyExtent(value);
    stopSnap();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _setBarOffset(_barOffset.clamp(0.0, _barExtent), force: true);
    });
  }

  void _applyExtent(double value) {
    _extent = value;
    final rest = value - _capsuleRowHeight;
    _barExtent = rest > 0 ? rest : _capsuleRowHeight;
  }

  bool get isSnapping => _snapAnim?.isAnimating ?? false;

  /// hideBarOnScroll 关闭时锁定全展开
  set locked(bool value) {
    if (_locked == value) return;
    _locked = value;
    if (value) {
      stopSnap();
      _setCapsuleOffset(0.0, instantMorph: true);
      _setBarOffset(0.0);
    }
  }

  /// 消化一次列表滚动：胶囊段位置驱动 + **单向粘滞**——收起方向随
  /// 位置立即走;展开方向仅在用户上滑（delta<0）进入顶部区时随位置。
  /// tab 切换遗留的"胶囊已折叠、列表在顶部"失配不会被下滑/惯性误
  /// 展开（折叠状态跨 tab 粘滞），上滑到顶自然长回。
  /// 工具段按增量累计（[accumulateBar] false = 越界回弹段不喂）;
  /// 近顶钳制：pixels < 48 时工具段强制全展开。
  void handleScroll(double delta, double pixels, {bool accumulateBar = true}) {
    if (_locked) return;
    stopSnap();
    final posOffset = pixels.clamp(0.0, _capsuleRowHeight);
    if (posOffset > _capsuleOffset || delta < 0) {
      _setCapsuleOffset(posOffset);
    }
    final cap = (pixels - _capsuleRowHeight).clamp(0.0, _barExtent);
    final next = accumulateBar
        ? (_barOffset + delta).clamp(0.0, cap)
        : _barOffset.clamp(0.0, cap);
    _setBarOffset(next);
  }

  /// 工具段 snap 到全显(0)或全隐([barExtent])。只动 overlay 的 分类
  /// 行与底栏，列表内容不动。统一弹簧 + 继承 [velocity]（px/s，
  /// barOffset 增大方向为正）——快甩快收、慢松缓归，跟手段与动画段
  /// 速度连续。[duration] Duration.zero = 立即跳变（外部状态同步用）。
  void snapBar(double target, {double velocity = 0, Duration? duration}) {
    if (_locked) return;
    stopSnap();
    if (reduceMotion || duration == Duration.zero) {
      _setBarOffset(target);
      return;
    }
    if (_barOffset == target && velocity == 0) return;
    final controller = AnimationController.unbounded(vsync: _vsync);
    _snapAnim = controller;
    controller.addListener(() {
      _setBarOffset(controller.value.clamp(0.0, _barExtent));
    });
    controller
        .animateWith(
          SpringSimulation(_kHeaderSpring, _barOffset, target, velocity),
        )
        .whenComplete(() {
          if (identical(_snapAnim, controller)) {
            _snapAnim = null;
            _setBarOffset(target);
          }
          controller.dispose();
        });
  }

  /// 工具段兜底吸附（正常路径下物理层耦合收尾已把工具段送到边，
  /// 这里恒 no-op;只兜 extent 突变/短列表滚不动等物理层覆盖不到的
  /// 残余半开）。规则从简：过半收、不过半开;[listPixels] 提供收起
  /// 可达性门禁——内容没滚过锚位时强收会在头部下缘与内容顶边间
  /// 凭空造出空白带，一律反转为回开。
  void snapBarToNearest({double velocity = 0, double? listPixels}) {
    if (_locked) return;
    if (_barOffset <= 0 || _barOffset >= _barExtent) return;
    double target = _barOffset > _barExtent / 2 ? _barExtent : 0.0;
    if (target >= _barExtent && listPixels != null) {
      final cap = (listPixels - _capsuleRowHeight).clamp(0.0, _barExtent);
      if (cap < _barExtent) target = 0.0;
    }
    snapBar(target, velocity: velocity);
  }

  /// 非滚动态的占位与头部两段的可见高度一致。
  double visibleExtentFor(double tabExtent) {
    if (tabExtent == 0) return 0;
    final capsuleVisible = _capsuleRowHeight * (1.0 - morphProgress);
    final rest = tabExtent - _capsuleRowHeight;
    final barVisible = rest > 0 ? rest * (1.0 - barProgress) : 0.0;
    return capsuleVisible + barVisible;
  }

  /// 折叠锚位：内容顶边不露空洞所需的最小滚动位置 = 头部收起总量
  /// （胶囊段 + 工具段，按 tab 自己的 [tabExtent] 折算）。列表 attach
  /// /切 tab 适配用 —— 只对齐 capsuleOffset 会漏工具段收起量
  /// （分类 折叠时 pill 上方露 40px，截图实锤）。
  double collapsedAnchorFor(double tabExtent) {
    final rest = tabExtent - _capsuleRowHeight;
    final barCollapsed = rest > 0 ? rest * barProgress : 0.0;
    return _capsuleOffset + barCollapsed;
  }

  /// 列表已贴顶或还未挂载时，回顶没有滚动增量，主动展开跨分类保留的折叠状态。
  void expandAtTop() {
    if (_locked) return;
    _setCapsuleOffset(0.0);
    snapBar(0.0);
  }

  void stopSnap() {
    final anim = _snapAnim;
    if (anim == null) return;
    _snapAnim = null;
    anim.stop();
    anim.dispose();
  }

  void _setCapsuleOffset(double value, {bool instantMorph = false}) {
    instantMorph = instantMorph || reduceMotion;
    if (_capsuleOffset != value) {
      _capsuleOffset = value;
      if (instantMorph) {
        _morphTicker?.stop();
        _lastMorphTick = null;
        _morph = _morphTarget;
      } else {
        _syncMorph();
      }
      notifyListeners();
    } else if (instantMorph && _morph != _morphTarget) {
      _morphTicker?.stop();
      _lastMorphTick = null;
      _morph = _morphTarget;
      notifyListeners();
    }
  }

  void _setBarOffset(double value, {bool force = false}) {
    if (_barOffset == value && !force) return;
    _barOffset = value;
    notifyListeners();
    final visibility = (1.0 - barProgress).clamp(0.0, 1.0);
    // 0.01 节流；端点必须精确送达（底栏全隐/全显判定依赖 0.0/1.0）
    if (visibility != _lastReportedVisibility &&
        ((visibility - _lastReportedVisibility).abs() > 0.01 ||
            visibility == 0.0 ||
            visibility == 1.0)) {
      _lastReportedVisibility = visibility;
      onVisibilityChanged(visibility);
    }
  }

  @override
  void dispose() {
    _activeList?.removeListener(syncUnderlap);
    stopSnap();
    _morphTicker?.dispose();
    super.dispose();
  }
}

// ─── TopicsPage ───

/// 顶带 + 深区工具段的吸附物理（**耦合收尾**定案）。
///
/// 两个战场，一个原则：**settle 期间栏与内容一体移动**——位移要么
/// 顺着手势方向补完（≤剩余行程），要么整段撤销（净位移归零），
/// 永不出现"栏自己动、内容留在原地"的错位。
///
/// 1. **胶囊带**：弹道落点停进 (0, 48) 时按手势起点分治迟滞——
///    顶部起手落点 > 36 才 commit 收起，否则回滚展开;深处起手落点
///    < 12 才 assist 全开，否则回滚收起锚位。胶囊是位置纯函数，
///    驱动列表即一体。
/// 2. **深区工具段**：分类/底栏 half-open 且弹道自己送不到边时，
///    弹簧把**列表**滚到"工具段恰好到边"的位置——增量经 enterAlways
///    记账自然驱动工具段同步，栏沿与内容行相对静止（此前 ScrollEnd
///    → snapBar 是 overlay-only：栏收回去、列表下滑位移留在原地，
///    每次短滑内容凭空多出栏漏出的高度 —— 本次翻车实锤）。同一套
///    起手锚定迟滞（75% 行程才换状态，不足全撤）。
///
/// 越界（下拉刷新）走平台物理。
class _TopSnapScrollPhysics extends ScrollPhysics {
  const _TopSnapScrollPhysics({required this.controller, super.parent});

  /// 读手势起点快照与工具段状态（noteGestureStart 维护）
  final _HeaderCollapseController controller;

  @override
  _TopSnapScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return _TopSnapScrollPhysics(
      controller: controller,
      parent: buildParent(ancestor),
    );
  }

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    final base = super.createBallisticSimulation(position, velocity);
    // 越界（下拉刷新回弹等）交给平台物理
    if (position.outOfRange || controller.extent == 0) return base;

    // 弹道落点（取大有限时刻：所有模拟均已收敛;不用 infinity ——
    // spring 解析解含 t·e^{-ωt} 项，无穷时刻是 inf·0 = NaN）
    final endPixels = base?.x(100.0) ?? position.pixels;
    if (!endPixels.isFinite) return base;
    const band = _capsuleRowHeight;

    // —— 胶囊带：落点停进 (0, 48) ——
    if (endPixels > 0 && endPixels < band) {
      final fromDeep = controller.gestureStartPixels >= band;
      double target;
      if (fromDeep) {
        target = endPixels < band / 4 ? 0.0 : band;
      } else {
        target = endPixels > band * 3 / 4 ? band : 0.0;
      }
      if (target > position.maxScrollExtent) target = 0.0;
      if (target == position.pixels &&
          velocity.abs() < toleranceFor(position).velocity) {
        return null;
      }
      return ScrollSpringSimulation(
        _kHeaderSpring,
        position.pixels,
        target,
        velocity,
        tolerance: toleranceFor(position),
      );
    }

    // —— 深区工具段耦合收尾 ——
    final barExtent = controller.barExtent;
    final barOffset = controller.barOffset;
    if (position.pixels >= band &&
        barExtent > 0 &&
        barOffset > 0.5 &&
        barOffset < barExtent - 0.5) {
      // 弹道行程足以把工具段送到边（记账器吃满 delta）则不干预
      final predicted = (barOffset + (endPixels - position.pixels)).clamp(
        0.0,
        barExtent,
      );
      if (predicted <= 0.5 || predicted >= barExtent - 0.5) return base;

      // 起手锚定迟滞：从收起态起手要拉出 75% 才 commit 展开;从
      // 展开态起手要推进 75% 才 commit 收起;不足一律原路撤销
      final startBar = controller.gestureStartBarOffset;
      double targetBar;
      if (startBar >= barExtent - 0.5) {
        targetBar = barOffset <= barExtent * 0.25 ? 0.0 : barExtent;
      } else if (startBar <= 0.5) {
        targetBar = barOffset >= barExtent * 0.75 ? barExtent : 0.0;
      } else {
        targetBar = barOffset > barExtent / 2 ? barExtent : 0.0;
      }
      var listTarget = position.pixels + (targetBar - barOffset);
      // 收起可达性：滚动余量不足则反转为展开（防底部强收露空白）
      if (targetBar > barOffset && listTarget > position.maxScrollExtent) {
        listTarget = position.pixels - barOffset;
      }
      // 不越入胶囊带：expand-commit 压到 48 为止（缺口由近顶钳制
      // cap = pixels-48 收编，工具段照样到边），否则弹簧停进带内
      // 会触发二次 goBallistic 的反向修正 = 可感的二段抖
      listTarget = listTarget.clamp(band, position.maxScrollExtent);
      if (listTarget == position.pixels &&
          velocity.abs() < toleranceFor(position).velocity) {
        return null;
      }
      return ScrollSpringSimulation(
        _kHeaderSpring,
        position.pixels,
        listTarget,
        velocity,
        tolerance: toleranceFor(position),
      );
    }

    return base;
  }
}

/// 抽屉拖拽桥：TabBarView 的 physics（随 build 重建、不可变）与
/// State 间的可变状态通道。
class _DrawerPullBridge {
  /// 手指按下的拖拽会话中（ScrollStart.dragDetails != null 维护;
  /// 挡住 ballistic 越界误触发抽屉）
  bool dragging = false;

  /// 本次手势已进入"拉抽屉"模式（首缘越界触发，手势结束前锁存：
  /// 期间全部水平位移归抽屉，含往回滑 —— 否则回滑会被 PageView
  /// 接手直接切 tab）
  bool pulling = false;
}

/// 首页 TabBarView 常驻 physics：首缘（"全部"页再向右拖）把越界量
/// 转交抽屉跟手拖出，PageView 自身**永不越界**（首缘表现为 clamping，
/// iOS 无橡皮筋残留）;进入拉抽屉模式后本次手势位移全量归抽屉。
/// 其余方向/页面完全走平台默认物理。
class _DrawerPullPagerPhysics extends ScrollPhysics {
  const _DrawerPullPagerPhysics({
    required this.bridge,
    required this.onPull,
    required this.onPullEnd,
    super.parent,
  });

  final _DrawerPullBridge bridge;

  /// 位移增量（正 = 手指向右 = 抽屉拉出方向）
  final ValueChanged<double> onPull;

  /// 手势结束（velocityDx 正 = 向右甩）
  final ValueChanged<double> onPullEnd;

  @override
  _DrawerPullPagerPhysics applyTo(ScrollPhysics? ancestor) {
    return _DrawerPullPagerPhysics(
      bridge: bridge,
      onPull: onPull,
      onPullEnd: onPullEnd,
      parent: buildParent(ancestor),
    );
  }

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) {
    // 无收藏分类时 TabBarView 只有"全部"一页（min==max），默认物理
    // 拒绝手势 → 拖拽会话不建立，首缘桥永远无法介入（"没有分类栏
    // 就不能右滑"）。始终收下手势：单页下所有位移都走首缘越界分支
    // 转给抽屉。
    return true;
  }

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    // 拉抽屉模式：手势位移全量转交（offset 正 = 手指向右）
    if (bridge.pulling) {
      onPull(offset);
      return 0;
    }
    return super.applyPhysicsToUserOffset(position, offset);
  }

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) {
    // 首缘越界（已在第一页仍向右拖）→ 进入拉抽屉模式：越界量转交
    // 抽屉，PageView 钉在 minScrollExtent（不产生 iOS 橡皮筋）
    if (bridge.dragging &&
        value < position.minScrollExtent &&
        position.pixels <= position.minScrollExtent + precisionErrorTolerance) {
      if (!bridge.pulling) bridge.pulling = true;
      onPull(position.minScrollExtent - value);
      return value - position.minScrollExtent;
    }
    if (bridge.pulling) {
      // 模式中冻结页面（含往回滑）
      return value - position.pixels;
    }
    return super.applyBoundaryConditions(position, value);
  }

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if (bridge.pulling) {
      bridge.pulling = false;
      // scroll velocity 正 = pixels 增大 = 手指向左;抽屉口径取反
      onPullEnd(-velocity);
      return null;
    }
    return super.createBallisticSimulation(position, velocity);
  }
}

/// tab 列表滚动控制器：初始滚动位置动态跟随胶囊折叠态。
///
/// 骨架屏 ↔ 数据列表切换会销毁/重建 Scrollable（position detach 后
/// 重新 attach），`initialScrollOffset` 是构造期快照满足不了"attach
/// 那一刻的胶囊态"——用 resolver 每次 attach 现取;attach 回调再做
/// 帧末校验兜底（PageStorage 恢复陈旧位置等杂例）。
class _TabListScrollController extends ScrollController {
  _TabListScrollController({
    required this.initialOffsetResolver,
    required this.onAttachPosition,
    super.onDetach,
  });

  final double Function() initialOffsetResolver;
  final void Function(ScrollPosition position) onAttachPosition;

  @override
  double get initialScrollOffset => initialOffsetResolver();

  @override
  void attach(ScrollPosition position) {
    super.attach(position);
    onAttachPosition(position);
  }
}

/// 帖子列表页面 - 分类 Tab + 排序下拉 + 标签 Chips
class TopicsPage extends ConsumerStatefulWidget {
  const TopicsPage({
    super.key,
    this.onSearchRequested,
    this.externalCategoryId,
    this.externalTag,
    this.isActive = true,
  });

  final ValueChanged<SearchFilter?>? onSearchRequested;
  final int? externalCategoryId;
  final String? externalTag;

  /// 宿主底栏 tab 是否活跃(IndexedStack 常驻:不活跃时本页的 master
  /// 快捷键注册须失效,否则截胡其他 tab 的按键)。
  final bool isActive;

  @override
  ConsumerState<TopicsPage> createState() => _TopicsPageState();
}

class _TopicsPageState extends ConsumerState<TopicsPage>
    with TickerProviderStateMixin {
  late FluxTabController _tabController;

  final GlobalKey _searchSourceKey = GlobalKey();
  final _barUpdate = ValueNotifier<_TopicBarUpdate?>(null);
  late final ShortcutScopeBinding _tabShortcutBinding = ShortcutScopeBinding(
    ref: ref,
    scope: ShortcutScope.master,
    // IndexedStack 常驻:宿主 tab 不活跃时注册失效(见 TopicsPage.isActive)
    enabled: () => widget.isActive,
  );
  int _tabLength = 1; // 初始只有"全部"
  int _currentTabIndex = 0;
  List<int> _visiblePinnedIds = []; // 过滤后的可见分类 ID
  (int?, String?)? _lastExternalSelection;

  late final _HeaderCollapseController _headerController;
  final _searchTransition = ProxyAnimation(kAlwaysDismissedAnimation);
  bool _invalidateScheduled = false;
  Timer? _pointerScrollIdleTimer;
  bool _pointerScrolling = false;

  /// TabBarView 横滑进行中（ScrollStart..ScrollEnd）：期间冻结垂直
  /// 滚动对收放的驱动（两个 tab 列表同时在场，事件源混杂）
  bool _pageTransitioning = false;

  /// 首页整块区域右滑拖出侧栏：物理层桥（见 _DrawerPullPagerPhysics）
  final _DrawerPullBridge _drawerPullBridge = _DrawerPullBridge();
  late final _DrawerPullPagerPhysics _pagerPhysics = _DrawerPullPagerPhysics(
    bridge: _drawerPullBridge,
    onPull: CategoryDrawerHost.dragBy,
    onPullEnd: CategoryDrawerHost.settle,
    // 与 TabBarView 无 physics 时的默认对齐（clamping 边界）
    parent: const ClampingScrollPhysics(),
  );

  /// 各 tab 列表的滚动控制器。页面持有：snap 通过驱动当前列表实现
  /// 头部+内容一体回弹。
  final Map<int?, ScrollController> _listControllers = {};
  final List<ScrollController> _pendingDisposeControllers = [];
  bool _pendingDisposeScheduled = false;

  /// 不变量收口：胶囊折叠（跨 tab 粘滞）时，列表任何一次 attach 都
  /// 必须从 ≥capsuleOffset 起步 —— 否则"胶囊折叠 + 列表贴顶"= 头部
  /// 下缘与内容顶边之间露 48px 空洞。逐处补跳不可靠（骨架屏重挂时
  /// ScrollEnd 已错过、首建/刷新各有路径），在控制器层统一兜底：
  /// 初始位置跟随胶囊态 + attach 帧末校验。
  ScrollController _listControllerFor(int? categoryId) {
    double anchor() => _headerController.collapsedAnchorFor(
      _collapsibleExtentFor(
        _visiblePinnedIds,
        ref.read(tabTagsProvider(categoryId)),
      ),
    );
    return _listControllers.putIfAbsent(
      categoryId,
      () => _TabListScrollController(
        initialOffsetResolver: anchor,
        onDetach: (_) => WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _headerController.syncUnderlap();
        }),
        onAttachPosition: (position) {
          // attach 时布局未完成，帧末校验（覆盖 PageStorage 恢复出
          // 小于折叠锚位的陈旧位置等杂例）
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _headerController.syncUnderlap();
            final target = anchor();
            if (target <= 0) return;
            if (!position.hasPixels || !position.hasContentDimensions) {
              return;
            }
            if (position.pixels < target) {
              position.jumpTo(target.clamp(0.0, position.maxScrollExtent));
            }
          });
        },
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _visiblePinnedIds = ref.read(pinnedCategoriesProvider);
    _tabLength = 1 + _visiblePinnedIds.length;
    _tabController = FluxTabController(length: _tabLength, vsync: this);
    _tabController.addListener(_handleTabChange);
    _headerController = _HeaderCollapseController(
      vsync: this,
      locked: !ref.read(preferencesProvider).hideBarOnScroll,
      extent: _collapsibleExtentFor(
        _visiblePinnedIds,
        ref.read(tabTagsProvider(null)),
      ),
      // 同步写入（通知源是滚动回调/动画 tick，不在 build 期），
      // 底栏与头部同帧联动，消除旧架构 postFrameCallback 的滞后一帧
      onVisibilityChanged: (v) =>
          ref.read(barVisibilityProvider.notifier).state = v,
    );
  }

  /// 搜索行常驻，收藏分类和已选标签分别按需占行。
  static double _collapsibleExtentFor(List<int> pinnedIds, List<String> tags) =>
      _capsuleRowHeight +
      (pinnedIds.isEmpty ? 0.0 : _navRowHeight) +
      (tags.isEmpty ? 0.0 : _tagsRowHeight);

  void _registerTabShortcuts() {
    if (!mounted) return;
    _tabShortcutBinding.register(context, {
      ShortcutAction.previousTab: () {
        if (_tabController.index > 0) {
          _tabController.animateTo(_tabController.index - 1);
        }
      },
      ShortcutAction.nextTab: () {
        if (_tabController.index < _tabController.length - 1) {
          _tabController.animateTo(_tabController.index + 1);
        }
      },
    });
  }

  @override
  void dispose() {
    _searchTransition.parent = null;
    _barUpdate.dispose();
    _headerController.dispose();
    _pointerScrollIdleTimer?.cancel();
    for (final controller in _listControllers.values) {
      controller.dispose();
    }
    _listControllers.clear();
    _flushPendingDisposeControllers();
    _tabController.removeListener(_handleTabChange);
    _tabController.dispose();
    if (PlatformUtils.isDesktop) {
      _tabShortcutBinding.disposeDeferred();
    }
    super.dispose();
  }

  /// 全局筛选/排序变化时：刷新当前 tab，非活跃 tab 标记 stale
  /// 使用微任务去抖，避免多个参数连续变化时重复请求（如登出时重置筛选+排序+方向）
  void _invalidateTopicTabs(List<int> pinnedIds) {
    if (_invalidateScheduled) return;
    _invalidateScheduled = true;
    Future.microtask(() {
      _invalidateScheduled = false;
      if (!mounted) return;
      final currentCategoryId = _currentCategoryId(pinnedIds);
      // 当前活跃 tab：调用 refresh() 显式设置纯 loading 状态，确保骨架屏显示
      ref.read(topicListProvider(currentCategoryId).notifier).refresh();
      // 非活跃 tab：标记 stale，切换时再刷新
      final staleTabs = <int?>{};
      for (final categoryId in [null, ...pinnedIds]) {
        if (categoryId == currentCategoryId) continue;
        staleTabs.add(categoryId);
      }
      final existing = ref.read(staleTabsProvider);
      ref.read(staleTabsProvider.notifier).state = {...existing, ...staleTabs};
    });
  }

  void _handleTabChange() {
    if (_tabController.indexIsChanging) return;
    if (_currentTabIndex == _tabController.index) return;
    setState(() {
      _currentTabIndex = _tabController.index;
    });
    final categoryId = _currentCategoryId();
    // 胶囊对齐不在这里做：本回调在横滑过半瞬间就触发（手指未松），
    // 此刻动胶囊会出现"先展开再收起";对齐挂在 PageMetrics 的
    // ScrollEnd（见 _handleScrollNotification）。

    // 先处理 stale：在设置 currentTab 之前调用 refresh()，
    // 这样 widget rebuild 时 provider 已处于 loading 状态，不会闪旧数据
    final staleTabs = ref.read(staleTabsProvider);
    if (staleTabs.contains(categoryId)) {
      ref.read(topicListProvider(categoryId).notifier).refresh();
      ref.read(staleTabsProvider.notifier).state = staleTabs.difference({
        categoryId,
      });
    }

    ref.read(currentTabCategoryIdProvider.notifier).state = categoryId;
    ref.read(activeSidebarCategoryIdProvider.notifier).state = categoryId;
  }

  /// 移除已不在当前分类列表中的 tab 滚动控制器并安全释放。
  ///
  /// 本方法在 build 期经由 [_syncTabsIfNeeded] 调用：尚未卸载的旧列表仍可能
  /// 附着在控制器上，因此仅立即释放无 client 的控制器，有 client 的延后到本帧
  /// 结束（旧子树 unmount 并 detach 之后）统一 dispose。
  void _pruneRemovedListControllers(List<int> pinnedIds) {
    if (_listControllers.isEmpty) return;
    final activeIds = pinnedIds.isEmpty ? const <int>{} : pinnedIds.toSet();
    List<int?>? removedKeys;
    for (final categoryId in _listControllers.keys) {
      if (categoryId != null && !activeIds.contains(categoryId)) {
        (removedKeys ??= <int?>[]).add(categoryId);
      }
    }
    if (removedKeys == null) return;

    for (final categoryId in removedKeys) {
      final controller = _listControllers.remove(categoryId);
      if (controller == null) continue;
      if (!controller.hasClients) {
        controller.dispose();
      } else {
        _pendingDisposeControllers.add(controller);
      }
    }
    if (_pendingDisposeControllers.isNotEmpty && !_pendingDisposeScheduled) {
      _pendingDisposeScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _pendingDisposeScheduled = false;
        _flushPendingDisposeControllers();
      });
    }
  }

  void _flushPendingDisposeControllers() {
    if (_pendingDisposeControllers.isEmpty) return;
    final toDispose = List<ScrollController>.of(_pendingDisposeControllers);
    _pendingDisposeControllers.clear();
    for (final controller in toDispose) {
      controller.dispose();
    }
  }

  /// 检测 pinnedCategories 变化，重建 TabController
  void _syncTabsIfNeeded(List<int> pinnedIds) {
    final desiredLength = 1 + pinnedIds.length;
    _visiblePinnedIds = pinnedIds;
    _pruneRemovedListControllers(pinnedIds);
    if (desiredLength == _tabLength) return;

    final oldIndex = _tabController.index;
    _tabController.removeListener(_handleTabChange);
    _tabController.dispose();
    _tabLength = desiredLength;
    _tabController = FluxTabController(length: _tabLength, vsync: this);
    _tabController.addListener(_handleTabChange);
    _currentTabIndex = oldIndex < _tabLength ? oldIndex : 0;
    _tabController.index = _currentTabIndex;
  }

  Future<void> _goToLogin() async {
    final result = await Navigator.of(context)
        .push<bool>(InteractionPageRoute(builder: (_) => const LoginPage()));
    if (result == true && mounted) {
      final loading = LoadingDialog.show(
        context,
        message: context.l10n.common_loadingData,
      );
      try {
        // 等加载弹框完成首帧构建后再刷新 Riverpod provider，避免在
        // OverlayEntry build 过程中触发 ProviderScope markNeedsBuild。
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;

        AppStateRefresher.refreshAll(
          ProviderScope.containerOf(context, listen: false),
        );

        await Future.wait([
          ref.read(currentUserProvider.future),
          ref.read(topicListProvider(null).future),
        ]).timeout(const Duration(seconds: 10));
      } catch (e) {
        debugPrint('[TopicsPage] 登录后刷新失败/超时: $e');
      } finally {
        loading.hide();
      }
    }
  }

  void _showTopicIdDialog(BuildContext context) {
    final controller = TextEditingController();
    showAppDialog(
      context: context,
      builder: (context) => FluxAlertDialog(
        scrollable: true,
        title: Text(context.l10n.topics_jumpToTopic),
        content: FluxTextField(
          controller: controller,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: FluxInputDecoration(
            labelText: context.l10n.topics_topicId,
            hintText: context.l10n.topics_topicIdHint,
          ),
        ),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n.common_cancel),
          ),
          FluxButton(
            onPressed: () {
              final id = int.tryParse(controller.text.trim());
              Navigator.pop(context);
              if (id != null) {
                Navigator.push(
                  context,
                  InteractionPageRoute(
                    builder: (_) => TopicDetailPage(
                      topicId: id,
                      autoSwitchToMasterDetail: true,
                    ),
                  ),
                );
              }
            },
            child: Text(context.l10n.topics_jump),
          ),
        ],
      ),
    );
  }

  /// 打开分类侧栏。宿主 DrawerController 挂在
  /// AdaptiveScaffold 顶层（全局手势），这里只发开启指令。
  void _openCategoryDrawer() {
    CategoryDrawerHost.open();
  }

  Future<void> _openTagSelection() async {
    final categoryId = _currentCategoryId();
    final currentTags = ref.read(tabTagsProvider(categoryId));
    final tagsAsync = ref.read(tagsProvider);
    final availableTags = tagsAsync.when(
      data: (tags) => tags,
      loading: () => <String>[],
      error: (e, s) => <String>[],
    );

    final result = await showAppBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      enableDrag: false,
      backgroundColor: FluxSwatches.transparent,
      builder: (context) => TagSelectionSheet(
        categoryId: categoryId,
        availableTags: availableTags,
        selectedTags: currentTags,
        maxTags: 99,
      ),
    );

    if (result != null && mounted) {
      ref.read(tabTagsProvider(categoryId).notifier).state = result;
    }
  }

  /// 获取当前选中分类 Tab 对应的 Category（仅非"全部"时返回）
  Category? _getCurrentCategory(
    List<int> pinnedIds,
    Map<int, Category>? categoryMap,
  ) {
    if (_currentTabIndex == 0 || categoryMap == null) return null;
    if (_currentTabIndex - 1 >= pinnedIds.length) return null;
    final categoryId = pinnedIds[_currentTabIndex - 1];
    return categoryMap[categoryId];
  }

  /// 获取当前 tab 对应的 categoryId
  int? _currentCategoryId([List<int>? pinnedIds]) {
    if (_currentTabIndex == 0) return null;
    final List<int> ids = pinnedIds ?? _visiblePinnedIds;
    if (_currentTabIndex - 1 < ids.length) {
      return ids[_currentTabIndex - 1];
    }
    return null;
  }

  void _showDismissConfirmDialog(TopicListFilter currentFilter) {
    final label = _dismissLabel(currentFilter);
    showAppDialog(
      context: context,
      builder: (context) => FluxAlertDialog(
        title: Text(context.l10n.topics_dismissConfirmTitle),
        content: Text(context.l10n.topics_dismissConfirmContent(label)),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n.common_cancel),
          ),
          FluxButton(
            onPressed: () {
              Navigator.pop(context);
              _doDismiss();
            },
            child: Text(context.l10n.common_confirm),
          ),
        ],
      ),
    );
  }

  String _dismissLabel(TopicListFilter filter) {
    if (filter == TopicListFilter.newTopics) {
      final subset = ref.read(topicNewSubsetProvider);
      switch (subset) {
        case NewSubset.topics:
          return context.l10n.topic_filterNewTopicsShort;
        case NewSubset.replies:
          return context.l10n.topic_filterNewRepliesShort;
        case NewSubset.all:
          return context.l10n.topic_filterNewAllShort;
      }
    }
    return context.l10n.topics_unreadTopics;
  }

  Future<void> _doDismiss() async {
    final categoryId = _currentCategoryId();
    try {
      await ref.read(topicListProvider(categoryId).notifier).dismissAll();
    } catch (e) {
      if (mounted) {
        ToastService.showError(S.current.common_operationFailed(e.toString()));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // 帧内构建归因:首页整页 rebuild 直接现形(监控关闭零开销)
    FrameJankMonitor.noteBuild('home:page');
    // 桌面端：注册分类 Tab 切换快捷键（在 build 中确保每次重建都刷新）
    if (PlatformUtils.isDesktop) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _registerTabShortcuts();
      });
    }

    final topPadding = MediaQuery.paddingOf(context).top;
    final isLoggedIn = ref.watch(currentUserProvider).value != null;
    final savedPinnedIds = ref.watch(pinnedCategoriesProvider);
    final allPinnedIds = <int>[
      ...savedPinnedIds,
      if (widget.externalCategoryId case final id?
          when !savedPinnedIds.contains(id))
        id,
    ];
    final categoryMapAsync = ref.watch(categoryMapProvider);
    final categoryMap = categoryMapAsync.value;
    // 首页卡片统一复用页面层的分类快照，避免每张 TopicCard 单独订阅
    // categoryMapProvider。加载期也传空 Map，防止卡片回退为逐卡 watch。
    final topicCategoryMap = categoryMap ?? const <int, Category>{};
    // 过滤掉当前用户无权限访问的分类（不在可见分类集合中的）
    final visibleIds = ref.watch(visibleCategoryIdsProvider);
    final pinnedIds = visibleIds != null
        ? allPinnedIds.where((id) => visibleIds.contains(id)).toList()
        : allPinnedIds;
    final currentFilter = ref.watch(topicFilterProvider);
    _syncTabsIfNeeded(pinnedIds);

    final externalSelection = (widget.externalCategoryId, widget.externalTag);
    if (_lastExternalSelection != externalSelection) {
      _lastExternalSelection = externalSelection;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final categoryId = widget.externalCategoryId;
        final index = categoryId == null
            ? 0
            : pinnedIds.indexOf(categoryId) + 1;
        if (index >= 0 && index < _tabController.length) {
          _tabController.animateTo(index);
        }
        final tags = widget.externalTag == null
            ? const <String>[]
            : [widget.externalTag!];
        // 首帧也会同步外部选择；条件未变时不发通知，避免空标签让
        // 刚显示的预加载列表立即再请求一次。
        if (!listEquals(ref.read(tabTagsProvider(categoryId)), tags)) {
          ref.read(tabTagsProvider(categoryId).notifier).state = tags;
        }
      });
    }

    // 监听侧栏分类选中变化，同步切换 tab
    ref.listen(activeSidebarCategoryIdProvider, (prev, next) {
      if (next == null && _tabController.index != 0) {
        _tabController.animateTo(0);
      } else if (next != null) {
        final latestVisibleIds = ref.read(visibleCategoryIdsProvider);
        final latestPinnedIds = ref.read(pinnedCategoriesProvider);
        final effectivePinnedIds = latestVisibleIds != null
            ? latestPinnedIds
                  .where((id) => latestVisibleIds.contains(id))
                  .toList()
            : latestPinnedIds;
        final targetIndex = effectivePinnedIds.indexOf(next);
        if (targetIndex >= 0 && _tabController.index != targetIndex + 1) {
          _tabController.animateTo(targetIndex + 1);
        }
      }
    });

    final currentCategoryId = _currentCategoryId(pinnedIds);
    final currentTags = ref.watch(tabTagsProvider(currentCategoryId));

    // 监听全局筛选/排序变化：刷新当前 tab，清除非活跃 tab 数据
    // 所有全局参数统一聚合在 topicListGlobalParamsSignal 中，
    // 未来新增参数只需在信号 provider 中添加 ref.watch
    ref.listen(topicListGlobalParamsSignal, (_, _) {
      _invalidateTopicTabs(pinnedIds);
    });

    // 关闭滚动折叠时，锁定头部全展开
    ref.listen(preferencesProvider.select((p) => p.hideBarOnScroll), (
      prev,
      next,
    ) {
      _headerController.locked = !next;
    });

    // 外部写 barVisibility=1.0（main.dart 切底部 tab、书签工作台退出等）
    // 时同步展开工具段，避免"底栏已显示、回到首页分类行却还收着"的
    // 错位。页面此时通常在 IndexedStack 后台，直接跳变不做动画。
    // 胶囊是位置纯函数不受影响（深处回来仍是图标态，正确语义）。
    ref.listen(barVisibilityProvider, (prev, next) {
      if (next == 1.0 && _headerController.barOffset > 0) {
        _headerController.snapBar(0.0, duration: Duration.zero);
      }
    });

    // 分类行随有无收藏、标签行随有无标签动态存在，可折叠量跟着变
    // （setter 的副作用推迟帧末，build 期调用安全）
    _headerController.reduceMotion = isReducedMotionEnabled(context);
    _headerController.extent = _collapsibleExtentFor(pinnedIds, currentTags);
    // 桌面顶栏始终遮住正文，不随列表首项越界切换材质。搜索仍由滚动驱动。
    final desktop = FluxBarTheme.isDesktop(context);
    _headerController.bindList(
      desktop ? null : _listControllerFor(currentCategoryId),
    );

    // 聚合筛选菜单（筛选/子过滤/排序/标签/忽略五合一）;折叠态标题
    // 分类行收起后，在排序文字前显示当前分类（「水源 · 最新」）。
    String? tabNameOf(int index) {
      if (index <= 0 || index - 1 >= pinnedIds.length) return null;
      return categoryMap?[pinnedIds[index - 1]]?.name;
    }

    final titlePrefix = _TitleTabPrefix(
      headerController: _headerController,
      tabController: _tabController,
      nameResolver: tabNameOf,
    );
    final filterMenu = _buildFilterMenu(isLoggedIn, currentFilter, titlePrefix);
    final actions = <Widget>[
      if (isLoggedIn && !Responsive.showNavigationRail(context))
        const NotificationIconButton(),
      if (kDebugMode)
        FluxIconButton(
          icon: AppIcon(AppIcons.debug),
          onPressed: () => _showTopicIdDialog(context),
          label: context.l10n.topics_debugJump,
        ),
    ];

    return Listener(
      onPointerDown: (_) => _cancelSnap(cancelPointerScrollSession: true),
      onPointerSignal: (event) {
        if (event is PointerScrollEvent && _shouldHandlePointerScroll(event)) {
          _onPointerScroll(event);
        }
      },
      // 按索引跳转或列表修正锚点可能仅发送尺寸变化通知。
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (event) {
          if (event.metrics.axis == Axis.vertical) {
            _headerController.syncUnderlap();
          }
          return false;
        },
        child: NotificationListener<ScrollNotification>(
          onNotification: _handleScrollNotification,
          child: ScrollConfiguration(
            // 禁用自动 Scrollbar（TabBarView 多 ScrollPosition 下 Scrollbar
            // 会报错）与 overscroll indicator，保持既有视觉行为
            behavior: ScrollConfiguration.of(context)
                .copyWith(scrollbars: false, overscroll: false),
            child: Stack(
              children: [
                // 列表铺满屏幕，常驻栏的高度由首项留出。滚动时正文能进入
                // 栏后，头部的收放只影响上层，不改变列表的滚动行程。
                Positioned.fill(
                  child: DirectionalTabBarView(
                    controller: _tabController,
                    // 首缘越界转交抽屉跟手拖出（拉抽屉模式中 PageView
                    // 冻结，回滑不切 tab）;其余走 clamping 默认
                    physics: _pagerPhysics,
                    children: [
                      _buildTabPage(null, topicCategoryMap),
                      for (final id in pinnedIds)
                        _buildTabPage(id, topicCategoryMap),
                    ],
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: _CollapsibleHeader(
                    controller: _headerController,
                    desktop: desktop,
                    statusBarHeight: topPadding,
                    menu: FluxIconButton(
                      icon: AppIcon(AppIcons.menu),
                      onPressed: _openCategoryDrawer,
                      label: context.l10n.topics_browseCategories,
                    ),
                    filterMenu: filterMenu,
                    actions: actions,
                    sourceKey: _searchSourceKey,
                    onSearchTap: _openSearch,
                    searchProgress: _searchTransition,
                    categoryRow: pinnedIds.isEmpty
                        ? null
                        : _buildNavRow(
                            pinnedIds,
                            categoryMap,
                            currentCategoryId,
                            currentFilter,
                          ),
                    tagsRow: currentTags.isEmpty ? null : _buildTagsRow(currentTags),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openSearch(SearchCapsuleOrigin origin) async {
    final pinnedIds = _visiblePinnedIds;
    final categoryMap = ref.read(categoryMapProvider).value;
    final currentCategory = _getCurrentCategory(pinnedIds, categoryMap);
    SearchFilter? filter;
    if (currentCategory != null) {
      String? parentSlug;
      if (currentCategory.parentCategoryId != null) {
        parentSlug = categoryMap?[currentCategory.parentCategoryId]?.slug;
      }
      filter = SearchFilter(
        categoryId: currentCategory.id,
        categorySlug: currentCategory.slug,
        categoryName: currentCategory.name,
        parentCategorySlug: parentSlug,
      );
    }
    final route = SearchCapsuleRoute(
      context,
      origin: origin,
      initialFilter: filter,
    );
    Navigator.push(context, route);
    _searchTransition.parent = route.progress;
    await route.completed;
    if (mounted && identical(_searchTransition.parent, route.progress)) {
      _searchTransition.parent = kAlwaysDismissedAnimation;
    }
  }

  /// 只显示当前分页、当前筛选的更新。更新数量变化只重建入口。
  Widget _buildBarUpdate(
    int? categoryId,
    TopicListFilter filter, {
    bool inCategoryRow = false,
  }) => ValueListenableBuilder(
    valueListenable: _barUpdate,
    builder: (context, update, _) {
      if (update == null ||
          update.query.categoryId != categoryId ||
          update.query.filter != filter) {
        return const SizedBox.shrink();
      }
      final button = TopicListUpdateButton(
        count: update.count,
        filter: update.query.filter,
        newNewView: update.query.newNewView,
        loading: update.loading,
        onTap: update.onTap,
        showArrow: inCategoryRow,
      );
      if (!inCategoryRow) return button;
      return Padding(
        padding: const EdgeInsetsDirectional.only(end: 4),
        child: button,
      );
    },
  );

  /// 收藏分类与正文翻页共用进度。抽屉由常驻菜单打开，无收藏时不占行。
  Widget _buildNavRow(
    List<int> pinnedIds,
    Map<int, Category>? categoryMap,
    int? categoryId,
    TopicListFilter filter,
  ) {
    final theme = FluxTheme.of(context);
    final scheme = theme.colorScheme;
    final detail = context.themeStyle.detail;
    final overprint = detail == DetailStyle.overprint;
    final radius = context.shapes.borderRadius(FluxShapes.fullThreshold);
    final highContrast = MediaQuery.highContrastOf(context);
    final indicator = overprint
        ? scheme.primary
        : Color.alphaBlend(
            scheme.primary.withValues(
              alpha: theme.brightness == Brightness.dark ? .15 : .12,
            ),
            theme.colors.page,
          );
    // 选中小字需要在指示块上可读。透明页面以主题表面估算底色，保留原有透底。
    final selectedLabel = ColorContrast.ensure(
      overprint ? scheme.onPrimary : theme.colors.link,
      Color.alphaBlend(indicator, scheme.surface),
      ColorContrast.text,
    );
    final tabs = FluxTabBar.sliding(
      controller: _tabController,
      labels: [
        S.current.common_all,
        for (final id in pinnedIds) categoryMap?[id]?.name ?? '...',
      ],
      onReselect: () => ref.read(scrollToTopProvider.notifier).trigger(),
      labelColor: selectedLabel,
      unselectedLabelColor: scheme.onSurfaceVariant,
      indicatorColor: indicator,
      indicatorShape: overprint
          ? OverprintBorder(ink: scheme.onSurface, borderRadius: radius)
          : detailBorder(
              detail,
              scheme,
              borderRadius: radius,
              side: highContrast
                  ? BorderSide(color: scheme.primary)
                  : BorderSide.none,
            ),
    );
    // 更新入口固定在分类滚动区域外，窄屏和大字号时优先缩短计数。
    final updates = _buildBarUpdate(categoryId, filter, inCategoryRow: true);
    return SizedBox(
      height: _navRowHeight,
      child: LayoutBuilder(
        builder: (context, bounds) => Row(
          children: [
            Expanded(child: tabs),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: bounds.maxWidth * .36),
              child: updates,
            ),
          ],
        ),
      ),
    );
  }

  /// 已选标签行，仅在筛选时显示。
  Widget _buildTagsRow(List<String> currentTags) {
    final colorScheme = FluxTheme.of(context).colorScheme;
    final currentCategoryId = _currentCategoryId();
    return SizedBox(
      height: _tagsRowHeight,
      child: Align(
        alignment: Alignment.topLeft,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              for (final tag in currentTags)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: RemovableTagBadge(
                    name: tag,
                    onDeleted: () {
                      final tags = ref.read(tabTagsProvider(currentCategoryId));
                      ref
                          .read(tabTagsProvider(currentCategoryId).notifier)
                          .state = tags
                          .where((t) => t != tag)
                          .toList();
                    },
                    size: const BadgeSize(
                      padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      radius: 6,
                      iconSize: 12,
                      fontSize: 12,
                    ),
                  ),
                ),
              FluxPressable(
                onTap: _openTagSelection,
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(6),
                ),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: ShapeDecoration(
                    shape: RoundedSuperellipseBorder(
                      borderRadius: context.shapes.borderRadius(6),
                      side: BorderSide(
                        color: colorScheme.outlineVariant.withValues(
                          alpha: 0.5,
                        ),
                      ),
                    ),
                  ),
                  child: AppIcon(
                    AppIcons.add,
                    size: 14,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 聚合筛选菜单按钮。用 Consumer 局部订阅排序/子过滤状态，收放轻壳
  /// 与 State 整树都不因排序变化而重建。
  Widget _buildFilterMenu(
    bool isLoggedIn,
    TopicListFilter currentFilter,
    Widget titlePrefix,
  ) {
    final showDismiss =
        isLoggedIn &&
        (currentFilter == TopicListFilter.newTopics ||
            currentFilter == TopicListFilter.unread);
    return Consumer(
      builder: (context, ref, _) {
        final order = ref.watch(topicSortOrderProvider);
        final ascending = ref.watch(topicSortAscendingProvider);
        final subset = ref.watch(topicNewSubsetProvider);
        final tagCount = ref
            .watch(tabTagsProvider(_currentCategoryId()))
            .length;
        return TopicFilterMenuButton(
          currentFilter: currentFilter,
          isLoggedIn: isLoggedIn,
          titleStyle: true,
          titlePrefix: titlePrefix,
          onFilterChanged: (filter) {
            ref.read(topicFilterProvider.notifier).setFilter(filter);
          },
          currentSubset: subset,
          onSubsetChanged: (s) =>
              ref.read(topicNewSubsetProvider.notifier).setSubset(s),
          currentOrder: order,
          ascending: ascending,
          onOrderChanged: (o) =>
              ref.read(topicSortOrderProvider.notifier).setOrder(o),
          onToggleAscending: () =>
              ref.read(topicSortAscendingProvider.notifier).toggle(),
          onSelectTags: _openTagSelection,
          selectedTagCount: tagCount,
          onDismissAll: showDismiss
              ? () => _showDismissConfirmDialog(currentFilter)
              : null,
        );
      },
    );
  }

  bool _shouldHandlePointerScroll(PointerScrollEvent event) {
    if (kIsWeb) return false;
    if (!Platform.isMacOS) return false;
    final dx = event.scrollDelta.dx.abs();
    final dy = event.scrollDelta.dy.abs();
    return dy > dx;
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    // 只关心列表的垂直滚动；TabBarView 横滑/TabBar/标签条横向滚动
    // （axis horizontal）全部排除
    if (notification.metrics.axis != Axis.vertical) {
      // TabBarView 横滑：胶囊全程冻结，仅在横滑 settle 完成
      // （ScrollEnd）后按落定 tab 的列表位置对齐一次（morph 跟随器
      // 补平滑过渡）。落定 tab **必须从 PageMetrics.page 推导**：
      // _currentTabIndex 由 TabController 监听器更新，与本通知存在
      // 竞态（分类点击在动画结束才更新、横滑在过半就更新）——
      // 竞态输了就会按旧 tab 位置对齐，胶囊错误展开，随后又被
      // 收回 = "先显示再自动收起"。
      if (notification.metrics is PageMetrics) {
        if (notification is ScrollStartNotification) {
          _pageTransitioning = true;
          // 抽屉首缘桥只认真手势（dragDetails 非空;挡 ballistic 越界）
          _drawerPullBridge.dragging = notification.dragDetails != null;
          // 横滑起步即校准**所有**已挂载列表到折叠锚位：落定(ScrollEnd)
          // 才适配的话，整个滑动过程邻页都露"头部下缘与内容顶边"之间
          // 的空白带（折叠带内 jump 零视觉跳变，起步做安全）
          _alignAttachedListsToAnchor();
        }
        if (notification is ScrollEndNotification) {
          _pageTransitioning = false;
          _drawerPullBridge.dragging = false;
          // settle 兜底：向右甩/静止松手走 physics 弹道路径（Page
          // ScrollPhysics 在 velocity≤0 且贴 minScrollExtent 时委派
          // parent），拉抽屉中**向左甩**它不委派、自跑 spring——被
          // 冻结物理第一帧掐死后到达这里，按指针速度收尾（dx 负 =
          // 向左 = 关）。两路经 pulling 标志互斥不重复。
          if (_drawerPullBridge.pulling) {
            _drawerPullBridge.pulling = false;
            CategoryDrawerHost.settle(
              notification.dragDetails?.velocity.pixelsPerSecond.dx ?? 0,
            );
          }
          // 折叠状态跨 tab 粘滞：头部纹丝不动，**列表适配头部**。
          // 起步已对齐一轮（_alignAttachedListsToAnchor），这里兜
          // 横滑过程中新挂载的邻页。
          _alignAttachedListsToAnchor();
        }
      }
      return false;
    }

    // 横滑过渡期只滤**非用户事件**：两个 tab 列表同时在场，弹道残留
    // /挂载修正(jumpTo)等无 dragDetails 的位移不该驱动收放;真实的
    // 用户垂直拖拽必须放行（手势仲裁保证与横滑拖拽互斥）—— 曾整段
    // 冻结：横滑 settle 未完就开始滚列表时头部不跟手，settle 一结束
    // 才补折叠动画（"延迟折叠"）。
    if (_pageTransitioning) {
      final userDriven =
          notification is UserScrollNotification ||
          (notification is ScrollStartNotification &&
              notification.dragDetails != null) ||
          (notification is ScrollUpdateNotification &&
              notification.dragDetails != null) ||
          (notification is ScrollEndNotification &&
              notification.dragDetails != null);
      if (!userDriven) return false;
    }

    if (notification is ScrollUpdateNotification) {
      final delta = notification.scrollDelta;
      final metrics = notification.metrics;
      // 短列表底部也可能处在搜索栏的收放区间。胶囊、工具栏和底栏
      // 都只读取实际行程，弹簧返回的反向位移不算主动向上滚动。
      final offset = metrics.extentAboveViewport;
      final beyondBottom =
          metrics.pixels > metrics.maxScrollExtent ||
          (delta != null && metrics.pixels - delta > metrics.maxScrollExtent);
      if (delta != null && delta != 0) {
        _headerController.handleScroll(
          delta,
          offset,
          accumulateBar: !beyondBottom,
        );
      }
      // 发布"距顶进度"到 NavActionBus，底栏据此做动态图标切换
      _publishHomeScrollProgress(offset);
    }

    // 拖拽滚动开始时，清理 pointer scroll 的状态，避免影响松手吸附;
    // 并快照手势起点（列表位置 + 工具段收起量：顶带/工具段吸附的
    // 起手锚定迟滞判据）
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _pointerScrollIdleTimer?.cancel();
      _pointerScrolling = false;
      _headerController.noteGestureStart(
        notification.metrics.extentAboveViewport,
      );
    }

    if (notification is ScrollEndNotification) {
      // 顶带与深区工具段的吸附都已下沉到 _TopSnapScrollPhysics
      // （弹道级耦合收尾：驱动列表、栏随记账复位，栏与内容一体）。
      // 这里只剩兜底：物理层覆盖不到的残余半开（如 extent 突变、
      // 短列表滚不动）——guard 在 snapBarToNearest 内，正常路径下
      // 恒 no-op。macOS 滚轮的离散 ScrollEnd 由 idle 定时器收口。
      if (_pointerScrolling) return false;
      _headerController.snapBarToNearest(
        velocity: -(notification.dragDetails?.velocity.pixelsPerSecond.dy ?? 0),
        listPixels: notification.metrics.extentAboveViewport,
      );
    }

    return false;
  }

  void _onPointerScroll(PointerScrollEvent event) {
    _headerController.stopSnap();
    // 滚轮会话（一串离散事件）首帧快照起点：与触摸手势同一套起手
    // 锚定迟滞判据
    if (!_pointerScrolling) {
      final c = _listControllers[_currentCategoryId()];
      if (c != null && c.hasClients && c.positions.length == 1) {
        _headerController.noteGestureStart(c.position.pixels);
      }
    }
    _pointerScrolling = true;
    _pointerScrollIdleTimer?.cancel();
    final delay = event.kind == PointerDeviceKind.mouse
        ? const Duration(milliseconds: 450)
        : const Duration(milliseconds: 250);
    _pointerScrollIdleTimer = Timer(delay, () {
      _pointerScrolling = false;
      if (!mounted) return;
      _snapAfterPointerScroll();
    });
  }

  /// 取消正在进行的 snap
  void _cancelSnap({bool cancelPointerScrollSession = false}) {
    if (cancelPointerScrollSession) {
      _pointerScrollIdleTimer?.cancel();
      _pointerScrolling = false;
    }
    _headerController.stopSnap();
  }

  /// 把所有已挂载的 tab 列表校准到折叠锚位（列表适配头部：比锚位
  /// "浅"时 jump 上去;折叠带内任何位置视觉相同 = 零跳变）。横滑
  /// 起步/落定各跑一轮：起步保证滑动全程邻页不露空白带，落定兜
  /// 滑动中途新挂载的页。
  void _alignAttachedListsToAnchor() {
    for (final entry in _listControllers.entries) {
      final c = entry.value;
      if (!c.hasClients) continue;
      final anchor = _headerController.collapsedAnchorFor(
        _collapsibleExtentFor(
          _visiblePinnedIds,
          ref.read(tabTagsProvider(entry.key)),
        ),
      );
      if (anchor <= 0) continue;
      final position = c.position;
      if (!position.hasPixels || !position.hasContentDimensions) continue;
      if (position.pixels < anchor) {
        position.jumpTo(anchor.clamp(0.0, position.maxScrollExtent));
      }
    }
  }

  /// macOS 滚轮/触控板的 idle 收口：滚轮驱动没有弹道（每个事件都是
  /// 离散 jump），_TopSnapScrollPhysics 拦不到 —— 顶带停在半开时由
  /// 这里驱动列表吸附;深区兜工具段。带内规则与触摸路径同一套起手
  /// 分治迟滞（gestureStartPixels 由滚轮会话首事件写入）。
  void _snapAfterPointerScroll() {
    if (_headerController.isSnapping) return;

    final controller = _listControllers[_currentCategoryId()];
    final hasList =
        controller != null &&
        controller.hasClients &&
        controller.positions.length == 1;

    if (hasList) {
      final position = controller.position;
      final pixels = position.pixels;
      if (pixels > 0 && pixels < _capsuleRowHeight) {
        // 胶囊带：起手分治迟滞（与触摸物理层同规则）
        final fromDeep =
            _headerController.gestureStartPixels >= _capsuleRowHeight;
        double target;
        if (fromDeep) {
          target = pixels < _capsuleRowHeight / 4 ? 0.0 : _capsuleRowHeight;
        } else {
          target = pixels > _capsuleRowHeight * 3 / 4 ? _capsuleRowHeight : 0.0;
        }
        if (target > position.maxScrollExtent) target = 0.0;
        if (target != pixels) {
          position.animateTo(
            target,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
          );
        }
        return;
      }
      // 深区工具段半开：耦合收尾——滚列表送工具段到边（增量经
      // enterAlways 记账驱动栏同步，栏与内容一体;overlay-only 的
      // snapBar 会让内容留在原地 = 净位移凭空多出栏高）
      final barExtent = _headerController.barExtent;
      final barOffset = _headerController.barOffset;
      if (pixels >= _capsuleRowHeight &&
          barExtent > 0 &&
          barOffset > 0.5 &&
          barOffset < barExtent - 0.5) {
        final startBar = _headerController.gestureStartBarOffset;
        double targetBar;
        if (startBar >= barExtent - 0.5) {
          targetBar = barOffset <= barExtent * 0.25 ? 0.0 : barExtent;
        } else if (startBar <= 0.5) {
          targetBar = barOffset >= barExtent * 0.75 ? barExtent : 0.0;
        } else {
          targetBar = barOffset > barExtent / 2 ? barExtent : 0.0;
        }
        var listTarget = pixels + (targetBar - barOffset);
        if (targetBar > barOffset && listTarget > position.maxScrollExtent) {
          listTarget = pixels - barOffset;
        }
        listTarget = listTarget.clamp(
          _capsuleRowHeight,
          position.maxScrollExtent,
        );
        if (listTarget != pixels) {
          position.animateTo(
            listTarget,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
          );
          return;
        }
      }
    }

    _headerController.snapBarToNearest(
      listPixels: hasList ? controller.position.pixels : null,
    );
  }

  void _publishHomeScrollProgress(double pixels) {
    final progress = pixels < 0 ? 0.0 : pixels;
    final current = ref.read(navScrollProgressProvider(NavEntryIds.home));
    // 节流：变化 >= 4 像素 才更新；或跨越"回顶"阈值 / 过 0 时立即同步
    final atZero = progress == 0 && current != 0;
    final crossed =
        (progress >= navScrollIconThreshold) !=
        (current >= navScrollIconThreshold);
    if (!atZero && !crossed && (progress - current).abs() < 4.0) return;
    ref.read(navScrollProgressProvider(NavEntryIds.home).notifier).state =
        progress;
  }

  /// 构建单个 tab 页面（带水平间距，圆角裁剪在列表内部处理）
  Widget _buildTabPage(int? categoryId, Map<int, Category> categoryMap) {
    // 每个 tab 的顶部 inset 跟随各自的标签行有无（与头部可折叠量的
    // 计算同源，该 tab 激活时两者必然一致）
    final tags = ref.watch(tabTagsProvider(categoryId));
    return Padding(
      padding: const EdgeInsets.only(left: 12, right: 12),
      child: _TopicList(
        barUpdate: _visiblePinnedIds.isNotEmpty ? _barUpdate : null,
        key: ValueKey(categoryId),
        categoryId: categoryId,
        categoryMap: categoryMap,
        scrollController: _listControllerFor(categoryId),
        barInset: MediaQuery.paddingOf(context).top + _toolbarRowHeight,
        topInset: _collapsibleExtentFor(_visiblePinnedIds, tags),
        headerController: _headerController,
        onLoginRequired: _goToLogin,
        parentActive: widget.isActive,
      ),
    );
  }
}

// ─── Collapsible Header ───

/// 首页的常驻行交给页面顶栏。搜索入口展开时单独占一行，收起后成为
/// 操作组第一格，随整组参与页面转场。折叠只更新这一层的布局。
class _CollapsibleHeader extends StatelessWidget {
  const _CollapsibleHeader({
    required this.controller,
    required this.desktop,
    required this.statusBarHeight,
    required this.menu,
    required this.filterMenu,
    required this.actions,
    required this.sourceKey,
    required this.categoryRow,
    required this.tagsRow,
    required this.onSearchTap,
    required this.searchProgress,
  });

  final _HeaderCollapseController controller;
  final bool desktop;
  final double statusBarHeight;

  final Widget menu;
  final Widget filterMenu;
  final List<Widget> actions;
  final GlobalKey sourceKey;

  final Widget? categoryRow;
  final Widget? tagsRow;

  final Future<void> Function(SearchCapsuleOrigin) onSearchTap;
  final Animation<double> searchProgress;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        // 收放/回弹期间每帧重组 —— 埋点验证它是否落在 jank 帧
        FrameJankMonitor.noteBuild('home:headerFrame');
        final t = controller.morphProgress;

        return LayoutBuilder(
          builder: (context, constraints) {
            final safe = MediaQuery.paddingOf(context);
            final rtl = Directionality.of(context) == TextDirection.rtl;
            final target = FluxTheme.of(context).density.minTarget;
            const inset = SearchCapsule.inset;
            final top = statusBarHeight + _toolbarRowHeight;
            final expanded = Rect.fromLTRB(
              safe.left + inset,
              top + (_capsuleRowHeight - SearchCapsule.height) / 2,
              constraints.maxWidth - safe.right - inset,
              top + (_capsuleRowHeight + SearchCapsule.height) / 2,
            );
            final collapsed = Rect.fromLTWH(
              rtl
                  ? expanded.left + actions.length * target
                  : expanded.right - (actions.length + 1) * target,
              statusBarHeight + (_toolbarRowHeight - target) / 2,
              target,
              target,
            );
            // 先收窄再靠拢，移动中避开筛选文字。纵向位置始终跟随占位高度。
            final docked = t == 1;
            final across = Curves.easeOutCubic.transform(t);
            final merge =
                actions.isNotEmpty &&
                !controller.reduceMotion &&
                FluxTheme.of(context).shapes.max == null;
            // 先给相邻的端帽留出距离，再交给操作组画同一条轮廓。
            final edge = merge ? Curves.easeOutQuint.transform(t) : across;
            final handoff = merge ? const Interval(.10, .36).transform(t) : 0.0;
            final capsuleRect = Rect.fromLTRB(
              ui.lerpDouble(
                expanded.left,
                collapsed.left,
                rtl ? edge : across,
              )!,
              ui.lerpDouble(expanded.top, collapsed.top, t)!,
              ui.lerpDouble(
                expanded.right,
                collapsed.right,
                rtl ? across : edge,
              )!,
              ui.lerpDouble(expanded.bottom, collapsed.bottom, t)!,
            );
            final icon = FluxBarActionGroup.iconSizeFor(target);
            final searchStart = FluxAdaptive.isPortraitPhone(context)
                ? 0.0
                : target + FluxSpacing.small;
            // 打开搜索时，远端跟随输入框，近端从通知按钮脱开。
            // 只让操作组重绘，反向手势直接读取同一个路由进度。
            FluxBarDockFrame frame(double opening) {
              final travel =
                  (rtl
                      ? expanded.right - capsuleRect.right
                      : capsuleRect.left - expanded.left) -
                  searchStart;
              final gap = FluxSpacing.small * opening;
              final bounds = Rect.fromLTRB(
                capsuleRect.left + (rtl ? gap : -travel * opening),
                capsuleRect.top,
                capsuleRect.right + (rtl ? travel * opening : -gap),
                capsuleRect.bottom,
              );
              return FluxBarDockFrame(
                extent: target,
                bounds: bounds.shift(-collapsed.center),
                progress:
                    const Interval(
                      .36,
                      1,
                      curve: Curves.easeOutSine,
                    ).transform(t) *
                    (1 - const Interval(0, .46).transform(opening)),
              );
            }

            final source = SearchCapsuleSource(
              key: sourceKey,
              progress: searchProgress,
              onOpen: onSearchTap,
              capsule: SearchCapsule(
                hintOpacity: 1 - const Interval(0, .56).transform(across),
                iconSize: ui.lerpDouble(20, icon, t)!,
                iconLeftPadding: ui.lerpDouble(16, (target - icon) / 2, t)!,
                // 使用侧边导航时，搜索可能是唯一操作。逐步过渡到按钮底色，
                // 直到落位再交接绘制，避免最后一帧突然变色。
                dockProgress: actions.isEmpty && !docked ? t : handoff,
                backgroundOpacity: actions.isEmpty || merge
                    ? (docked ? 0 : 1)
                    : 1 - const Interval(.64, 1).transform(t),
              ),
            );

            final searchSpace = _capsuleRowHeight * (1.0 - t);
            final extra = controller.visibleExtentFor(controller.extent);
            final mode = desktop
                ? FluxBarBackground.solid
                : controller.underBar
                ? FluxBarTheme.of(context).backgroundMode ??
                      FluxBarBackground.blur
                : null;
            return Stack(
              children: [
                if (!desktop)
                  Positioned.fill(
                    child: mode == null
                        ? const PageBackdrop()
                        : const SizedBox.shrink(),
                  ),
                Column(
                  children: [
                    SizedBox(
                      height: top + extra,
                      child: FluxPageBar(
                        toolbarHeight: _toolbarRowHeight,
                        clipBehavior: merge ? Clip.none : Clip.hardEdge,
                        backgroundMode: mode,
                        backgroundColor: !desktop
                            ? FluxSwatches.transparent
                            : FluxPageBarScene.isActive(context)
                            ? null
                            : FluxTheme.of(context).colorScheme.surface,
                        scrolledUnderElevation: 0,
                        leading: menu,
                        centerTitle: false,
                        titleSpacing: 0,
                        title: filterMenu,
                        actions: [
                          if (handoff == 1)
                            FluxBarActionDock(
                              frame: searchProgress.drive(
                                Animatable<FluxBarDockFrame>.fromCallback(
                                  frame,
                                ),
                              ),
                              child: docked ? source : null,
                            )
                          else if (docked)
                            SizedBox.square(dimension: target, child: source)
                          else if (actions.isNotEmpty)
                            SizedBox(width: target * (merge ? 0 : t)),
                          ...actions,
                        ],
                        // 搜索收拢可能落后于列表，分类行也会独立回弹。
                        // 整个可见区域共用一次模糊，渐隐只发生在实际下沿。
                        bottom: PreferredSize(
                          preferredSize: Size.fromHeight(extra),
                          child: Column(
                            children: [
                              SizedBox(height: searchSpace),
                              Column(
                                key: const ValueKey('home-collapsible-band'),
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (categoryRow case final row?)
                                    _CollapsingToolRow(
                                      progress: controller.categoryProgress,
                                      child: row,
                                    ),
                                  if (tagsRow case final row?)
                                    _CollapsingToolRow(
                                      key: const ValueKey('home-tags-row'),
                                      progress: controller.tagsProgress,
                                      child: row,
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    // 离线提示条：并入头部下缘，在线时零高
                    const OfflineIndicator(),
                  ],
                ),
                if (!docked)
                  Positioned.fromRect(rect: capsuleRect, child: source),
              ],
            );
          },
        );
      },
    );
  }
}

/// 用实际滚动距离淡出整行。始终保留子树，横向浏览位置和焦点顺序不会因收放重建。
class _CollapsingToolRow extends StatelessWidget {
  const _CollapsingToolRow({
    super.key,
    required this.progress,
    required this.child,
  });

  final double progress;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final alpha =
        1 - const Interval(0, .45, curve: Curves.easeInOut).transform(progress);
    return Align(
      // 占位随列表完整收起，前景仅上移收起距离的三成，避免文字被切穿。
      alignment: const Alignment(0, -.4),
      heightFactor: 1 - progress,
      child: IgnorePointer(
        ignoring: alpha == 0,
        child: ExcludeFocus(
          excluding: alpha == 0,
          child: Opacity(opacity: alpha, child: child),
        ),
      ),
    );
  }
}

/// 分类行收起后，分类名在筛选词前原位展开。先留出宽度再显示文字，
/// 避免分类名横穿其他操作。切换分类时只替换前缀，保留筛选入口。
class _TitleTabPrefix extends StatelessWidget {
  const _TitleTabPrefix({
    required this.headerController,
    required this.tabController,
    required this.nameResolver,
  });

  final _HeaderCollapseController headerController;
  final FluxTabController tabController;
  final String? Function(int index) nameResolver;

  @override
  Widget build(BuildContext context) {
    final reduced = isReducedMotionEnabled(context);
    final colors = FluxTheme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([
        headerController,
        tabController.animation ?? tabController,
      ]),
      builder: (context, _) {
        final p =
            headerController.categoryProgress *
            const Interval(.65, 1).transform(headerController.morphProgress);
        if (p == 0) return const SizedBox.shrink();
        final index =
            (tabController.animation?.value ?? tabController.index.toDouble())
                .round()
                .clamp(0, tabController.length - 1);
        final name = nameResolver(index);
        final label = name == null
            ? const SizedBox.shrink()
            : ConstrainedBox(
                key: ValueKey(name),
                constraints: const BoxConstraints(maxWidth: 124),
                child: Text.rich(
                  TextSpan(
                    text: name,
                    children: [
                      TextSpan(
                        text: ' · ',
                        style: TextStyle(
                          fontWeight: FontWeight.normal,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              );
        return ClipRect(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            widthFactor: const Interval(
              .24,
              .72,
              curve: Curves.easeInOut,
            ).transform(p),
            heightFactor: 1,
            child: Opacity(
              opacity: const Interval(
                .67,
                .97,
                curve: Curves.easeInOut,
              ).transform(p),
              child: AnimatedSize(
                duration: reduced ? Duration.zero : FluxMotion.controlDuration,
                alignment: AlignmentDirectional.centerStart,
                curve: Curves.easeOutCubic,
                child: AnimatedSwitcher(
                  duration: reduced
                      ? Duration.zero
                      : const Duration(milliseconds: 160),
                  layoutBuilder: (current, previous) => Stack(
                    alignment: AlignmentDirectional.centerStart,
                    children: [...previous, ?current],
                  ),
                  child: label,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// ─── TopicList ───

/// 话题列表（每个 tab 一个实例，根据 categoryId + topicFilterProvider 获取数据）
class _TopicList extends ConsumerStatefulWidget {
  final ValueNotifier<_TopicBarUpdate?>? barUpdate;
  final VoidCallback onLoginRequired;
  final int? categoryId;
  final Map<int, Category> categoryMap;

  /// 宿主底栏 tab 是否活跃(快捷键注册的失活谓词用)
  final bool parentActive;

  /// 页面持有的滚动控制器（snap 需要从页面驱动当前列表）
  final ScrollController scrollController;

  /// 顶部恒定 inset（悬浮可折叠段的高度，随有无自定义 tab 变化）
  final double topInset;

  /// 状态栏与工具栏合计高度，不参与折叠和吸附。
  final double barInset;

  /// 头部收放控制器：骨架屏/错误页等非滚动态的顶部让位需实时贴着
  /// 头部下缘（visibleExtentFor），否则胶囊折叠时露 48px 空洞
  final _HeaderCollapseController headerController;

  const _TopicList({
    super.key,
    required this.barUpdate,
    required this.onLoginRequired,
    required this.scrollController,
    required this.topInset,
    required this.barInset,
    required this.headerController,
    required this.categoryMap,
    required this.parentActive,
    this.categoryId,
  });

  @override
  ConsumerState<_TopicList> createState() => _TopicListState();
}

typedef _TopicListPresentation = ({
  AsyncValue<List<Topic>> topics,
  int incomingCount,
  bool loadingUpdates,
});

class _TopicRevealRequest {
  _TopicRevealRequest(this.topicId, this.scrollIndex, this.done);

  final int topicId;
  int scrollIndex;
  Future<void> done;
}

class _TopicListState extends ConsumerState<_TopicList>
    with
        AutomaticKeepAliveClientMixin,
        TopicListUpdatesMixin<_TopicList>,
        RouteMotionHoldMixin<_TopicList, _TopicListPresentation> {
  final _refreshIndicatorKey = GlobalKey<FluxRefreshIndicatorState>();

  /// overlay 头部架构下无 NestedScrollView 注入的 PrimaryScrollController，
  /// 回顶/键盘导航都走页面下发的控制器
  ScrollController get _scrollController => widget.scrollController;
  late final ShortcutScopeBinding _listShortcutBinding = ShortcutScopeBinding(
    ref: ref,
    scope: ShortcutScope.master,
    // IndexedStack 常驻:宿主 tab 不活跃时注册失效
    enabled: () => widget.parentActive,
  );

  /// 需要高亮的话题 IDs（loadBefore 插入后设置，渐变消失后清除）
  final Set<int> _highlightedTopicIds = {};

  /// 话题卡片实例缓存(key: topic.id):返回本页(pop)或任意 provider
  /// 更新引发的整列表 rebuild 中,输入未变的卡片直接复用实例,框架在
  /// Element.updateChild 处整棵短路(诊断数据:pop 返回列表后整页
  /// rebuild 单次 35~45ms,大头是可见卡片全量重建)。Topic 为不可变
  /// 数据,引用同即内容同;卡片外观偏好由 TopicCard 内部 Consumer
  /// 自行订阅,复用实例不影响其响应。theme/断点变化时整体失效。
  final Map<int, ({Object signature, Widget widget})> _topicItemCache = {};
  static const _topicItemCacheCapacity = 64;

  /// 续读条单独占一行，增删时依赖稳定的话题 key 保留滚动位置。
  static const _pillKeyValue = 'topics-pill';
  static const _filterHintKeyValue = 'topics-filter-hint';
  static const _footerKeyValue = 'topics-footer';
  static const _topInsetKeyValue = 'topics-top-inset';
  static const _bottomInsetKeyValue = 'topics-bottom-inset';
  static const _pinnedHeaderKeyValue = 'topics-pinned-header';
  static const _readLaterKeyValue = 'topics-read-later';
  static const _readLaterIndex = 3;
  int _topicRowOffset = _readLaterIndex + 1;
  final _pinnedTopics = PinnedTopicsController();
  bool _markingPinnedRead = false;
  final _listController = ListController();
  _TopicRevealRequest? _pendingKeyboardReveal;

  /// 稳定话题 ID 到当前可见索引的映射，供键盘导航和缓存淘汰使用。
  List<Topic>? _visibleIndexSource;
  Map<int, int> _topicIdToVisibleIndex = const {};

  void _syncVisibleTopics(List<Topic> topics, int rowOffset) {
    if (identical(_visibleIndexSource, topics) &&
        _topicRowOffset == rowOffset) {
      return;
    }
    _topicRowOffset = rowOffset;
    _visibleIndexSource = topics;
    _topicIdToVisibleIndex = {
      for (var i = 0; i < topics.length; i++) topics[i].id: i,
    };
    _topicItemCache.removeWhere(
      (topicId, _) => !_topicIdToVisibleIndex.containsKey(topicId),
    );
    _remapKeyboardReveal();
  }

  Object? _cardEnvironment;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final environment = (
      FluxTheme.of(context),
      MediaQuery.sizeOf(context),
      MediaQuery.textScalerOf(context),
      Localizations.localeOf(context),
      Directionality.of(context),
    );
    if (_cardEnvironment != environment) {
      _cardEnvironment = environment;
      _topicItemCache.clear();
    }
  }

  /// 本地缓存的话题数据，非当前 tab 时使用此缓存渲染，不订阅 provider
  final _topicsCache = AsyncPresentationCache<List<Topic>>();
  bool _identityRefreshScheduled = false;

  void _refreshObsoleteIdentity(Object identity) {
    if (_identityRefreshScheduled) return;
    _identityRefreshScheduled = true;
    Future.microtask(() {
      _identityRefreshScheduled = false;
      if (!mounted || _topicsCache.identity != identity) return;
      final provider = topicListProvider(widget.categoryId);
      final latest = ref.read(provider);
      // 用户信息有可能晚于列表到达。仅在现有刷新链没有启动请求、
      // provider 仍是旧身份的同一份结果时补一次刷新，避免永久等骨架。
      if (_topicsCache.needsRefresh(latest)) {
        ref.invalidate(provider);
      }
    });
  }

  /// 键盘焦点索引（J/K 导航用）
  int _keyboardFocusIndex = -1;

  /// J/K 防抖：上次触发时间
  DateTime _lastKeyNavTime = DateTime(0);

  final TopicLoadMoreCoordinator _loadMoreCoordinator =
      TopicLoadMoreCoordinator();
  List<String> _lastAutoLoadKeywords = const [];
  Set<String> _lastAutoLoadBlockedUsernames = const <String>{};
  bool? _lastAutoLoadWholeWord;

  @override
  bool get wantKeepAlive => true;

  /// 列表区域顶部圆角（随主题形状风格）
  BorderRadius get _topBorderRadius => BorderRadius.only(
    topLeft: context.shapes.radius(12),
    topRight: context.shapes.radius(12),
  );

  double get _headerInset => widget.barInset + widget.topInset;
  double get _visibleHeaderInset =>
      widget.barInset +
      widget.headerController.visibleExtentFor(widget.topInset);

  void scrollToTop() {
    if (!_scrollController.hasClients) return;
    _scrollController.animateTo(
      0,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  /// 清除当前 tab 的高亮和"新话题"计数
  void _clearIncomingState() {
    _highlightedTopicIds.clear();
    topicUpdates.reset();
  }

  /// J/K 键盘导航：移动焦点（含 150ms 防抖）
  void _moveKeyboardFocus(int delta, AsyncValue<List<Topic>> topicsAsync) {
    final now = DateTime.now();
    if (now.difference(_lastKeyNavTime).inMilliseconds < 150) return;
    _lastKeyNavTime = now;

    final topics = topicsAsync.asData?.value;
    if (topics == null || topics.isEmpty) return;

    final anchorIndex = _resolveKeyboardAnchorIndex(topics);
    final newIndex = (anchorIndex + delta).clamp(0, topics.length - 1);
    if (newIndex == _keyboardFocusIndex) return;

    setState(() => _keyboardFocusIndex = newIndex);

    final topic = topics[newIndex];
    _openTopic(topic);

    unawaited(_revealTopic(topic.id));
  }

  double get _keyboardTopOffset => _visibleHeaderInset + _listTopGap;

  Future<void> _revealTopic(int topicId) async {
    if (!_listController.isAttached || !_scrollController.hasClients) return;
    _pendingKeyboardReveal = null;
    _listController.cancelPositioning();
    final topicIndex = _topicIdToVisibleIndex[topicId];
    if (topicIndex == null) return;
    final index = topicIndex + _topicRowOffset;
    final viewportHeight = _scrollController.position.viewportDimension;
    final visible = _listController.computeItemPositions();
    if (visible != null &&
        visible.any(
          (item) =>
              item.index == index &&
              item.itemLeadingEdge * viewportHeight >= _keyboardTopOffset &&
              item.itemTrailingEdge <= 1,
        )) {
      return;
    }

    final request = _TopicRevealRequest(
      topicId,
      index,
      _listController.scrollToIndex(
        index,
        offset: _keyboardTopOffset,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      ),
    );
    _pendingKeyboardReveal = request;
    while (mounted && identical(_pendingKeyboardReveal, request)) {
      final done = request.done;
      await done;
      if (!mounted || !identical(_pendingKeyboardReveal, request)) return;
      if (identical(done, request.done)) {
        _pendingKeyboardReveal = null;
        if (_scrollController.hasClients) {
          _loadMoreNearEnd(_scrollController.position);
        }
        return;
      }
    }
  }

  void _remapKeyboardReveal() {
    final request = _pendingKeyboardReveal;
    if (request == null || !_listController.isAttached) return;
    final topicIndex = _topicIdToVisibleIndex[request.topicId];
    if (topicIndex == null) {
      _pendingKeyboardReveal = null;
      _listController.cancelPositioning();
      return;
    }
    final index = topicIndex + _topicRowOffset;
    if (index != request.scrollIndex) {
      request.scrollIndex = index;
      request.done = _listController.jumpToIndex(
        index,
        offset: _keyboardTopOffset,
      );
    }
  }

  void _loadMoreNearEnd(ScrollMetrics metrics) {
    final distance = metrics.maxScrollExtent - metrics.pixels;
    if (_loadMoreCoordinator.shouldTriggerForDistance(distance)) {
      _triggerLoadMore(widget.categoryId);
    }
  }

  /// Enter 键打开当前焦点话题
  void _openFocusedTopic(AsyncValue<List<Topic>> topicsAsync) {
    final topics = topicsAsync.asData?.value;
    if (topics == null || topics.isEmpty) return;
    final focusIndex = _resolveKeyboardAnchorIndex(topics);
    if (focusIndex < 0 || focusIndex >= topics.length) return;

    final topic = topics[focusIndex];
    final scrollToPostNumber = ref.read(preferencesProvider).defaultNestedView
        ? null
        : topic.lastReadPostNumber;
    // 强制用 Navigator push 打开（而非 Master-Detail 内选中）
    Navigator.of(context).push(
      InteractionPageRoute(
        builder: (_) => TopicDetailPage(
          topicId: topic.id,
          initialTitle: topic.title,
          scrollToPostNumber: scrollToPostNumber,
        ),
      ),
    );
  }

  int _resolveKeyboardAnchorIndex(List<Topic> topics) {
    final selectedTopicId = ref.read(selectedTopicProvider).topicId;
    final selectedIndex = selectedTopicId == null
        ? -1
        : topics.indexWhere((topic) => topic.id == selectedTopicId);

    if (_keyboardFocusIndex >= 0 && _keyboardFocusIndex < topics.length) {
      if (selectedIndex != -1 &&
          topics[_keyboardFocusIndex].id != selectedTopicId) {
        return selectedIndex;
      }
      return _keyboardFocusIndex;
    }

    if (selectedIndex != -1) {
      return selectedIndex;
    }

    return -1;
  }

  void _syncKeyboardFocusToIndex(int index) {
    if (_keyboardFocusIndex == index) return;
    setState(() => _keyboardFocusIndex = index);
  }

  void _syncKeyboardFocusToTopicId(int topicId) {
    final index = _topicIdToVisibleIndex[topicId];
    if (index != null) _syncKeyboardFocusToIndex(index);
  }

  Object? _categorySignatureFor(Topic topic) {
    final categoryId = int.tryParse(topic.categoryId);
    final category = widget.categoryMap[categoryId];
    if (category == null) return null;
    if (!topic.pinned) {
      return (name: category.name, color: category.color);
    }
    final parent = widget.categoryMap[category.parentCategoryId];
    return (
      color: category.color,
      icon: category.icon,
      logo: category.uploadedLogo,
      parentIcon: parent?.icon,
      parentLogo: parent?.uploadedLogo,
    );
  }

  /// 触发 loadMore，并在关键词命中率高、可见增量不足时自动续加载，
  /// 避免用户在话题列表里看到「滑到底但只多了 1-2 条」。
  Future<void> _triggerLoadMore(int? providerKey) async {
    final notifier = ref.read(topicListProvider(providerKey).notifier);

    final prefs = ref.read(preferencesProvider);
    final keywords = prefs.normalizedFilterKeywords;
    final wholeWord = prefs.topicFilterWholeWord;
    final blockedUsernames = prefs.normalizedBlockedUsernames;

    int itemCount() {
      return ref.read(topicListProvider(providerKey)).value?.length ?? 0;
    }

    int visibleItemCount() {
      final raw =
          ref.read(topicListProvider(providerKey)).value ?? const <Topic>[];
      final (visible, _, _) = TopicKeywordFilter.apply(
        raw,
        normalizedKeywords: keywords,
        wholeWord: wholeWord,
        blockedUsernames: blockedUsernames,
      );
      return visible.length;
    }

    await _loadMoreCoordinator.loadTopicPage(
      loadMore: notifier.loadMore,
      hasMore: () => notifier.hasMore,
      isActive: () => mounted,
      itemCount: itemCount,
      visibleItemCount: visibleItemCount,
      hasKeywordFilter: keywords.isNotEmpty || blockedUsernames.isNotEmpty,
    );
  }

  void _syncAutoLoadFilter(
    List<String> keywords,
    bool wholeWord,
    Set<String> blockedUsernames,
  ) {
    if (listEquals(_lastAutoLoadKeywords, keywords) &&
        _lastAutoLoadWholeWord == wholeWord &&
        setEquals(_lastAutoLoadBlockedUsernames, blockedUsernames)) {
      return;
    }
    _lastAutoLoadKeywords = List.unmodifiable(keywords);
    _lastAutoLoadWholeWord = wholeWord;
    _lastAutoLoadBlockedUsernames = Set.unmodifiable(blockedUsernames);
    _loadMoreCoordinator.resetCooldown();
  }

  void _openTopic(Topic topic) {
    // 树形视图从完整话题开始，续读楼层只用于平铺视图。
    final scrollToPostNumber = ref.read(preferencesProvider).defaultNestedView
        ? null
        : topic.lastReadPostNumber;
    final canShowDetailPane = MasterDetailLayout.canShowBothPanesFor(context);

    if (canShowDetailPane) {
      ref
          .read(selectedTopicProvider.notifier)
          .select(
            topicId: topic.id,
            initialTitle: topic.title,
            scrollToPostNumber: scrollToPostNumber,
          );
      return;
    }

    Navigator.of(context).push(
      InteractionPageRoute(
        builder: (_) => TopicDetailPage(
          topicId: topic.id,
          initialTitle: topic.title,
          scrollToPostNumber: scrollToPostNumber,
          autoSwitchToMasterDetail: true,
        ),
      ),
    );
  }

  Future<void> _markPinnedTopicsRead() async {
    if (_markingPinnedRead) return;
    final targets = List<Topic>.of(_pinnedTopics.pinned);
    setState(() => _markingPinnedRead = true);
    try {
      await ref
          .read(topicListProvider(widget.categoryId).notifier)
          .markPinnedTopicsRead(targets);
    } catch (error) {
      if (mounted) {
        ToastService.showError(context.l10n.topics_markPinnedReadFailed);
      }
    } finally {
      if (mounted) setState(() => _markingPinnedRead = false);
    }
  }

  @override
  void dispose() {
    _pendingKeyboardReveal = null;
    _listController.dispose();
    if (PlatformUtils.isDesktop) {
      _listShortcutBinding.disposeDeferred();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context); // AutomaticKeepAliveClientMixin 需要

    final providerKey = widget.categoryId;
    final isCurrentTab =
        ref.watch(currentTabCategoryIdProvider) == widget.categoryId;

    final updateQuery = TopicListUpdateQuery(
      filter: ref.watch(topicFilterProvider),
      subset: ref.watch(topicNewSubsetProvider),
      categoryId: widget.categoryId,
      tags: ref.watch(tabTagsProvider(widget.categoryId)),
      order: ref.watch(topicSortOrderProvider).apiValue,
      ascending: ref.watch(topicSortAscendingProvider),
      newNewView: newNewViewEnabled,
    );
    final userId = ref.watch(
      currentUserProvider.select((value) => value.value?.id),
    );
    final showRefresh = ref.watch(
      preferencesProvider.select((p) => p.homeRefreshButton),
    );
    final hasFab = userId != null || showRefresh;
    final contentIdentity = (
      userId,
      updateQuery.filter,
      updateQuery.subset,
      updateQuery.categoryId,
      updateQuery.tags.join('\u0000'),
      updateQuery.order,
      updateQuery.ascending,
    );
    _topicsCache.selectIdentity(contentIdentity);

    // 当前 tab：watch provider 建立订阅，并缓存到本地
    // 非当前 tab：stale 显示 loading，否则显示缓存数据；均不订阅 provider
    AsyncValue<List<Topic>> topicsAsync;
    if (isCurrentTab) {
      final latest = ref.watch(topicListProvider(providerKey));
      topicsAsync = _topicsCache.accept(latest);
      if (_topicsCache.needsRefresh(latest)) {
        _refreshObsoleteIdentity(contentIdentity);
      }

      // 以下 listener 仅当前 tab 需要
      ref.listen(_refreshSignalProvider, (_, _) {
        _refreshIndicatorKey.currentState?.show();
      });
      ref.listen(scrollToTopProvider, (_, _) {
        // 回顶途中只由 handleScroll 跟随列表位置，提前展开会被首帧滚动再次收起。
        final canScrollUp = _scrollController.positions.any(
          (position) => position.extentAboveViewport > 0,
        );
        if (!canScrollUp) widget.headerController.expandAtTop();
        scrollToTop();
      });
      ref.listen(tabTagsProvider(widget.categoryId), (prev, next) {
        if (!listEquals(prev, next)) {
          _loadMoreCoordinator.resetCooldown();
          ref.read(topicListProvider(widget.categoryId).notifier).refresh();
          _clearIncomingState();
        }
      });
      ref.listen(topicListGlobalParamsSignal, (_, _) {
        _loadMoreCoordinator.resetCooldown();
        _clearIncomingState();
      });
    } else {
      // stale 时直接显示 loading，滑动动画中就能看到骨架屏
      final isStale = ref.watch(staleTabsProvider).contains(widget.categoryId);
      topicsAsync = isStale ? const AsyncValue.loading() : _topicsCache.cached;
    }

    final keywords = ref.watch(
      preferencesProvider.select((p) => p.normalizedFilterKeywords),
    );
    final wholeWord = ref.watch(
      preferencesProvider.select((p) => p.topicFilterWholeWord),
    );
    final blockedUsernames = ref.watch(
      preferencesProvider.select((p) => p.normalizedBlockedUsernames),
    );
    watchTopicUpdates(
      updateQuery,
      tags: isCurrentTab
          ? ref.read(topicListProvider(providerKey).notifier).knownTags
          : const [],
    );
    final presentationIdentity = (
      contentIdentity,
      keywords.join('\u0000'),
      wholeWord,
      (blockedUsernames.toList()..sort()).join('\u0000'),
    );
    final presentation = holdDuringRouteMotion((
      topics: topicsAsync,
      incomingCount: topicUpdateSnapshot.length,
      loadingUpdates: isLoadingTopicUpdates,
    ), identity: presentationIdentity);
    topicsAsync = presentation.topics;
    final showFilterHint = ref.watch(
      preferencesProvider.select((p) => p.showFilterHint),
    );
    _syncAutoLoadFilter(keywords, wholeWord, blockedUsernames);
    var hiddenCount = 0;
    var hiddenByBlocked = 0;
    final visibleTopicsAsync = topicsAsync.whenData((topics) {
      final (visible, hidden, byBlocked) = TopicKeywordFilter.apply(
        topics,
        normalizedKeywords: keywords,
        wholeWord: wholeWord,
        blockedUsernames: blockedUsernames,
      );
      hiddenCount = hidden;
      hiddenByBlocked = byBlocked;
      _pinnedTopics.update(visible, identity: presentationIdentity);
      return _pinnedTopics.visible;
    });
    final miniAppPullEnabled =
        ref.watch(miniAppPullEnabledProvider) &&
        widget.categoryId == null &&
        widget.parentActive;
    final selectedTopicId = ref.watch(selectedTopicProvider).topicId;
    // 列表层读取一次；itemBuilder 冷挂载每张卡时直接复用结果。
    final enableLongPress = ref.watch(
      preferencesProvider.select((p) => p.longPressPreview),
    );
    // 话题卡自定义样式:改设置触发列表 rebuild(排版层直读全局快照),
    // 并进 widget 缓存签名防命中旧卡
    final topicCardStyle = ref.watch(
      preferencesProvider.select((p) => p.topicCardStyle),
    );
    // 列表统一扣除边距与头像，避免布局阶段为每一条创建 LayoutBuilder。
    final statsAvailableWidth = Responsive.isMobile(context)
        ? TopicCardAppearance.metadataWidth(
            topicCardWidthFor(context),
            continuous: false,
            avatarLayout: topicCardStyle.avatarLayout,
          )
        : null;
    final statsWidthTier = statsAvailableWidth == null
        ? null
        : (
            showLikes:
                statsAvailableWidth >=
                TopicCardAppearance.likesMinWidth(continuous: false),
            showViews: statsAvailableWidth >= 460,
          );

    // 桌面端：注册 J/K/Enter 导航到主面板快捷键
    if (PlatformUtils.isDesktop && isCurrentTab) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _listShortcutBinding.register(context, {
          ShortcutAction.nextItem: () =>
              _moveKeyboardFocus(1, visibleTopicsAsync),
          ShortcutAction.previousItem: () =>
              _moveKeyboardFocus(-1, visibleTopicsAsync),
          ShortcutAction.openItem: () => _openFocusedTopic(visibleTopicsAsync),
        });
      });
    } else if (PlatformUtils.isDesktop) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _listShortcutBinding.clear();
      });
    }

    final showReadLater =
        widget.categoryId == null && ref.watch(showReadLaterInFeedProvider);
    final topicRowOffset = _readLaterIndex + (showReadLater ? 2 : 1);
    final hasUpdates =
        presentation.incomingCount > 0 || presentation.loadingUpdates;
    if (isCurrentTab && widget.barUpdate != null) {
      _syncBarUpdate(
        hasUpdates && visibleTopicsAsync.hasValue && !visibleTopicsAsync.hasError
            ? (
                query: updateQuery,
                count: presentation.incomingCount,
                loading: presentation.loadingUpdates,
                onTap: _loadIncomingTopics,
              )
            : null,
      );
    }
    final showBanner = widget.barUpdate == null && hasUpdates;
    final content = visibleTopicsAsync.when(
      skipLoadingOnRefresh: true,
      skipLoadingOnReload: true,
      data: (topics) {
        Widget updateBanner() => TopicListUpdateBanner(
          count: presentation.incomingCount,
          filter: updateQuery.filter,
          newNewView: updateQuery.newNewView,
          loading: presentation.loadingUpdates,
          onTap: _loadIncomingTopics,
        );
        final filterHint = showFilterHint && hiddenCount > 0
            ? KeywordFilterHintBar(
                hiddenCount: hiddenCount,
                hiddenByBlocked: hiddenByBlocked,
              )
            : null;
        _syncVisibleTopics(topics, topicRowOffset);

        double bottomInset(BuildContext context) {
          final extra = hasFab
              ? BottomNavClearance.extraInset(
                  context,
                  extraHeight: userId != null && showRefresh
                      ? BottomNavClearance.quickRefreshHeight
                      : 0,
                )
              : 0.0;
          return 12 + MediaQuery.paddingOf(context).bottom + extra;
        }

        // 顶带吸附和二段下拉在空列表中也沿用同一套手势。
        final snapPhysics = _TopSnapScrollPhysics(
          controller: widget.headerController,
          parent: const AlwaysScrollableScrollPhysics(),
        );
        final physics = miniAppPullEnabled
            ? RefreshRevealScrollPhysics(
                holdLeadingEdge: () =>
                    _refreshIndicatorKey.currentState?.isRevealing ?? false,
                parent: snapPhysics,
              )
            : snapPhysics;
        // 续读入口、置顶标题和展开的话题共用同一组首尾圆角。
        final pinnedCount = _pinnedTopics.pinned.length;
        final leadingRows = (showReadLater ? 1 : 0) + (pinnedCount > 0 ? 1 : 0);
        final groupCount =
            leadingRows + (_pinnedTopics.expanded ? pinnedCount : 0);
        // 折叠的置顶分组仍可展开，过滤后还有下一页时也要保留分页入口。
        final showEmpty =
            topics.isEmpty &&
            _pinnedTopics.pinned.isEmpty &&
            !ref.read(topicListProvider(providerKey).notifier).hasMore;
        final emptyList = showEmpty
            ? EmptyListView(
                controller: _scrollController,
                physics: physics,
                padding: EdgeInsets.only(
                  top: _headerInset + _listTopGap,
                  bottom: bottomInset(context),
                ),
                headers: [
                  if (showBanner) updateBanner(),
                  ?filterHint,
                  if (showReadLater) const ReadLaterFeedEntry(),
                ],
                state: AppEmptyState(
                  icon: AppIcons.article,
                  title: context.l10n.topics_noTopics,
                ),
              )
            : null;

        return TopicCardPrewarmScope(
          topics: topics,
          continuous: false,
          compactPinned: true,
          categoryMap: widget.categoryMap,
          statsAvailableWidth: statsAvailableWidth,
          child: DesktopRefreshIndicator(
            refreshIndicatorKey: _refreshIndicatorKey,
            onSecondaryAction: miniAppPullEnabled
                ? () =>
                      HomeMiniAppsLayer.of(context)
                          .open(scrollController: _scrollController)
                : null,
            externalReveal: miniAppPullEnabled,
            revealOffset: miniAppPullEnabled
                ? () => HomeMiniAppsLayer.of(context).offset
                : null,
            refreshNotifier: masterRefreshNotifier,
            // 头部可折叠段悬浮在列表上方;列表贴顶时头部必然全展开
            // （见 _HeaderCollapseController.handleScrollDelta 的上限规则），
            // spinner 固定从展开头部下缘冒出
            edgeOffset: _headerInset,
            shouldRefresh: () =>
                ref.read(currentTabCategoryIdProvider) == widget.categoryId,
            onRefresh: () async {
              _loadMoreCoordinator.resetCooldown();
              final ticket = beginTopicUpdatesRefresh(updateQuery);
              try {
                // ignore: unused_result
                await ref.refresh(topicListProvider(providerKey).future);
                if (isCurrentTopicUpdatesRefresh(ticket.generation)) {
                  setState(() => topicUpdates.acknowledge(ticket.snapshot));
                }
              } catch (_) {}
            },
            child: ClipRSuperellipse(
              borderRadius: _topBorderRadius,
              child: NotificationListener<ScrollUpdateNotification>(
                onNotification: (notification) {
                  if (notification.depth == 0) {
                    _loadMoreNearEnd(notification.metrics);
                  }
                  return false;
                },
                child: emptyList ?? PositionedStreamList(
                  scrollController: _scrollController,
                  listController: _listController,
                  positionKey: ('topics', widget.categoryId),
                  initialIndex: null,
                  cacheExtent: 250,
                  addAutomaticKeepAlives: false,
                  itemKeys: [
                    _topInsetKeyValue,
                    _pillKeyValue,
                    _filterHintKeyValue,
                    if (showReadLater) _readLaterKeyValue,
                    _pinnedHeaderKeyValue,
                    for (final topic in topics) 'topic-${topic.id}',
                    _footerKeyValue,
                    _bottomInsetKeyValue,
                  ],
                  physics: physics,
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      return SizedBox(height: _headerInset + _listTopGap);
                    }
                    if (index == 1) {
                      if (!showBanner) return const SizedBox.shrink();
                      FrameJankMonitor.noteBuild('home:pill');
                      return updateBanner();
                    }
                    if (index == 2) {
                      return filterHint ?? const SizedBox.shrink();
                    }
                    if (showReadLater && index == _readLaterIndex) {
                      return ReadLaterFeedEntry(groupCount: groupCount);
                    }
                    if (index == topicRowOffset - 1) {
                      if (_pinnedTopics.pinned.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      return PinnedTopicsHeader(
                        followsReadLater: showReadLater,
                        count: pinnedCount,
                        unreadCount: _pinnedTopics.unreadCount,
                        expanded: _pinnedTopics.expanded,
                        markingRead: _markingPinnedRead,
                        onToggle: () => setState(_pinnedTopics.toggle),
                        onMarkRead:
                            ref.watch(currentUserProvider).value != null &&
                                _pinnedTopics.unreadCount > 0
                            ? _markPinnedTopicsRead
                            : null,
                      );
                    }
                    if (index == topics.length + topicRowOffset + 1) {
                      return SizedBox(height: bottomInset(context));
                    }
                    final topicIndex = index - topicRowOffset;
                    if (topicIndex >= topics.length) {
                      final notifier = ref.watch(
                        topicListProvider(providerKey).notifier,
                      );
                      return PagedListFooter(
                        hasMore: notifier.hasMore,
                        isLoadingMore: notifier.isLoadingMore,
                        isLoadMoreFailed: notifier.isLoadMoreFailed,
                        onRetry: notifier.retryLoadMore,
                      );
                    }

                    final topic = topics[topicIndex];
                    final TopicGroupSlot? group = topic.pinned
                        ? (
                            index: topicIndex + leadingRows,
                            count: groupCount,
                          )
                        : null;
                    final shouldHighlight = _highlightedTopicIds.contains(
                      topic.id,
                    );

                    if (shouldHighlight) {
                      final theme = FluxTheme.of(context);
                      // 卡片正常背景色（需与 TopicCard / CompactTopicCard 的默认 color 一致）
                      final normalColor = TopicCardAppearance.of(
                        theme,
                      ).background(context);
                      final highlightColor = theme.colorScheme.primaryContainer
                          .withValues(alpha: 0.3);
                      return TweenAnimationBuilder<Color?>(
                        tween: ColorTween(
                          begin: highlightColor,
                          end: normalColor.a == 0
                              ? highlightColor.withValues(alpha: 0)
                              : normalColor,
                        ),
                        duration: const Duration(milliseconds: 2000),
                        curve: const Interval(0.2, 1.0, curve: Curves.easeOut),
                        onEnd: () => _highlightedTopicIds.remove(topic.id),
                        builder: (context, color, _) {
                          return buildTopicItem(
                            context: context,
                            topic: topic,
                            group: group,
                            continuous: false,
                            isSelected: topic.id == selectedTopicId,
                            onTap: () {
                              _syncKeyboardFocusToTopicId(topic.id);
                              _openTopic(topic);
                            },
                            enableLongPress: enableLongPress,
                            highlightColor: color,
                            categoryMap: widget.categoryMap,
                            statsAvailableWidth: statsAvailableWidth,
                          );
                        },
                      );
                    }

                    final signature = (
                      topic: topic,
                      group: group,
                      isSelected: topic.id == selectedTopicId,
                      enableLongPress: enableLongPress,
                      category: _categorySignatureFor(topic),
                      statsWidthTier: statsWidthTier,
                      cardStyle: topicCardStyle,
                      // 主题值指纹进签名:自绘卡的文字颜色在排版期
                      // 烤死,obtain 发生在缓存短路点之外 —— 既在深浅色
                      // 切换后换代,又避免 Theme.of 本地化缓存被挤出后
                      // 产生同值新对象导致全列表缓存误失效。
                      themeSig: TopicCardLayout.themeSignature(
                        FluxTheme.of(context),
                      ),
                    );
                    final cached = _topicItemCache[topic.id];
                    if (cached != null && cached.signature == signature) {
                      // Map 保持插入顺序，命中后移到尾部作为轻量 LRU。
                      _topicItemCache.remove(topic.id);
                      _topicItemCache[topic.id] = cached;
                      return cached.widget;
                    }
                    final item = buildTopicItem(
                      context: context,
                      topic: topic,
                      group: group,
                      continuous: false,
                      isSelected: topic.id == selectedTopicId,
                      onTap: () {
                        _syncKeyboardFocusToTopicId(topic.id);
                        _openTopic(topic);
                      },
                      enableLongPress: enableLongPress,
                      categoryMap: widget.categoryMap,
                      statsAvailableWidth: statsAvailableWidth,
                    );
                    _topicItemCache[topic.id] = (
                      signature: signature,
                      widget: item,
                    );
                    while (_topicItemCache.length > _topicItemCacheCapacity) {
                      _topicItemCache.remove(_topicItemCache.keys.first);
                    }
                    return item;
                  },
                ),
              ),
            ),
          ),
        );
      },
      loading: () => const SizedBox.expand(),
      error: (error, stack) => ClipRSuperellipse(
        borderRadius: _topBorderRadius,
        child: ListenableBuilder(
          listenable: widget.headerController,
          builder: (context, _) => Padding(
            padding: EdgeInsets.only(top: _visibleHeaderInset),
            child: ErrorView(
              error: error,
              stackTrace: stack,
              onRetry: () => ref.refresh(topicListProvider(providerKey)),
            ),
          ),
        ),
      ),
    );
    return FluxLoadingSwitcher(
      identity: presentationIdentity,
      loading: visibleTopicsAsync.isLoading && !visibleTopicsAsync.hasValue,
      loadingBuilder: (context) => ClipRSuperellipse(
        borderRadius: _topBorderRadius,
        // 骨架屏无滚动位置可与头部互动，顶部让位实时贴头部下缘
        // （visibleExtentFor）——按恒定 inset 让位会在胶囊折叠时
        // 露 48px 空洞（切 tab 到 stale 分类 = 折叠态遇 loading）
        child: ListenableBuilder(
          listenable: widget.headerController,
          builder: (context, _) => TopicListSkeleton(
            continuous: false,
            padding: EdgeInsets.only(
              top: _visibleHeaderInset + _listTopGap,
              bottom: 12,
            ),
          ),
        ),
      ),
      child: content,
    );
  }

  void _syncBarUpdate(_TopicBarUpdate? update) {
    final bar = widget.barUpdate!;
    if (bar.value == update) return;
    // 列表在分页视口布局中构建，等本帧结束再更新外部标题栏。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          widget.barUpdate != bar ||
          ref.read(currentTabCategoryIdProvider) != widget.categoryId) {
        return;
      }
      bar.value = update;
    });
  }

  Future<void> _loadIncomingTopics() async {
    if (!mounted) return;
    final insertedIds = await loadTopicUpdates(
      (ids) => ref
          .read(topicListProvider(widget.categoryId).notifier)
          .loadBefore(ids),
    );
    if (!mounted || insertedIds.isEmpty) return;
    setState(() => _highlightedTopicIds.addAll(insertedIds));
    final idsToRemove = insertedIds.toSet();
    Future.delayed(const Duration(milliseconds: 2500), () {
      if (!mounted) return;
      setState(() => _highlightedTopicIds.removeAll(idsToRemove));
    });
    scrollToTop();
  }
}
