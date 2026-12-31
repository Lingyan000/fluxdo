import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import 'dart:async';
import 'dart:collection' show UnmodifiableListView;
import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../utils/frame_jank_monitor.dart';
import '../utils/link_launcher.dart';
import '../services/deep_link_service.dart';
import '../services/browser_favicons.dart';
import '../services/browser_tabs.dart';
import '../services/navigation/browser_dock_observer.dart';
import '../services/browser_navigation.dart';
import '../services/browser_safe_area.dart';
import '../services/browser_native_safe_area.dart';
import '../services/browser_surface_theme.dart';
import '../services/webview_surface_capture.dart';
import '../widgets/browser/browser_page_route.dart';
import '../widgets/browser/browser_toolbar.dart';
import '../widgets/browser/browser_tablet_tabs.dart';
import '../widgets/browser/browser_desktop_toolbar.dart';
import '../widgets/browser/browser_entry_scope.dart';
import '../utils/platform_utils.dart';
import '../utils/adaptive_menu.dart';
import '../widgets/browser/browser_address_panel.dart';
import '../widgets/browser/browser_mobile_address_editor.dart';
import '../widgets/search/inline_search_bar.dart';
import '../widgets/browser/browser_layout.dart';
import '../widgets/browser/browser_dock_motion.dart';
import '../widgets/browser/browser_web_viewport.dart';
import '../widgets/browser/browser_start_page.dart';
import '../widgets/browser/browser_tab_overview.dart';
import '../widgets/browser/browser_menu.dart';
import '../widgets/browser/browser_page_preview.dart';
import '../utils/dialog_utils.dart';
import 'my_browser_page.dart';
import '../services/toast_service.dart';
import '../services/app_link_service.dart';
import '../services/network/cookie/cookie_store_observer.dart';
import '../services/network/cookie/webview_cookie_priming.dart';
import '../services/webview_settings.dart';
import '../widgets/browser/app_webview.dart';
import '../widgets/common/app_link_confirm_dialog.dart';
import '../providers/web_bookmark_provider.dart';
import '../providers/theme_provider.dart' show sharedPreferencesProvider;
import '../providers/web_history_provider.dart';
import '../providers/download_provider.dart';

import '../l10n/s.dart';

/// 通用内置浏览器页面
class WebViewPage extends StatefulWidget {
  final String url;
  final String? title;
  final String? injectCss;
  final BrowserTabSession? session;
  final BrowserEntry entry;
  static final _origins =
      Expando<({BrowserEntry entry, WeakReference<BuildContext> source})>();

  const WebViewPage({
    super.key,
    required this.url,
    this.title,
    this.injectCss,
    this.session,
    this.entry = BrowserEntry.app,
  });

  static void restore(
    NavigatorState navigator,
    BrowserTabSession session, {
    BrowserEntry? entry,
  }) {
    final origin = _origins[session];
    final source = origin?.source.target;
    final returnTo =
        entry ??
        (source != null &&
                source.mounted &&
                ModalRoute.of(source)?.isCurrent == true &&
                TickerMode.valuesOf(source).enabled
            ? origin!.entry
            : BrowserEntry.app);
    navigator.push(
      BrowserPageRoute<void>(
        fromDock: !PlatformUtils.isDesktop,
        motion: BrowserDockViewport.motionOf(navigator.context),
        session: session,
        builder: (_) =>
            WebViewPage(url: session.url, session: session, entry: returnTo),
      ),
    );
  }

  static Future<void> openBrowser(
    BuildContext context, {
    BrowserEntry? entry,
  }) async {
    final source = entry ?? BrowserEntryScope.read(context);
    final tabs = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(browserTabsProvider);
    if (!tabs.beginOpeningBrowser()) return;
    try {
      final saved = tabs.lastBrowserPage;
      if (saved != null) {
        final session = await tabs.take(saved);
        if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) {
          if (session != null) tabs.minimize(session);
          return;
        }
        if (session != null) {
          _origins[session] = (entry: source, source: WeakReference(context));
          restore(
            Navigator.of(context, rootNavigator: true),
            session,
            entry: source,
          );
        }
        return;
      }
      if (context.mounted) {
        await open<void>(context, '', entry: source);
      }
    } finally {
      tabs.finishOpeningBrowser();
    }
  }

  /// 打开浏览器，url 为空字符串时显示起始页。
  static Future<T?> open<T extends Object?>(
    BuildContext context,
    String url, {
    String? title,
    String? injectCss,
    BrowserEntry? entry,
    bool background = false,
  }) {
    final source = entry ?? BrowserEntryScope.read(context);
    if (background && PlatformUtils.isDesktop) {
      final uri = Uri.tryParse(url);
      final tabs = ProviderScope.containerOf(
        context,
        listen: false,
      ).read(browserTabsProvider);
      final page = uri == null
          ? null
          : tabs.openInBackground(uri, title: title ?? '');
      if (page != null) {
        _origins[page] = (entry: source, source: WeakReference(context));
        final navigator = Navigator.of(context, rootNavigator: true);
        ToastService.show(
          context.l10n.webview_openedInBackground,
          actionLabel: context.l10n.common_view,
          onAction: () async {
            if (!context.mounted ||
                ModalRoute.of(context)?.isCurrent == false ||
                tabs.browserPages.any((p) => !tabs.tabs.contains(p))) {
              return;
            }
            final session = await tabs.take(page);
            if (session == null) return;
            if (navigator.mounted) {
              restore(navigator, session, entry: source);
            } else {
              tabs.minimize(session);
            }
          },
        );
        return Future<T?>.value();
      }
    }
    final page = BrowserTabSession(
      url: url,
      title: title ?? '',
      injectCss: injectCss,
    );
    _origins[page] = (entry: source, source: WeakReference(context));
    return Navigator.of(context, rootNavigator: true).push<T>(
      BrowserPageRoute<T>(
        motion: BrowserDockViewport.motionOf(context),
        builder: (_) => WebViewPage(
          url: url,
          title: title,
          injectCss: injectCss,
          entry: source,
          session: page,
        ),
      ),
    );
  }

  @override
  State<WebViewPage> createState() => _WebViewPageState();
}

/// 切换页面只替换当前路由里的宿主。各页面单独持有原生实例。
class _WebViewPageState extends State<WebViewPage> {
  // 网页按会话更换宿主，标签栏的滚动位置和选中动画则属于这整个窗口。
  final _tabletTabsKey = GlobalKey();
  bool _showOverview = false;
  bool _focusAddressOnOpen = true;
  Future<void>? _waitForDetach;
  Key _pageKey = UniqueKey();
  late BrowserTabSession _active =
      widget.session ??
      BrowserTabSession(
        url: widget.url,
        title: widget.title ?? '',
        injectCss: widget.injectCss,
      );

  @override
  Widget build(BuildContext context) => _BrowserPage(
    key: _pageKey,
    tabletTabsKey: _tabletTabsKey,
    session: _active,
    entry: widget.entry,
    showOverview: _showOverview,
    focusAddressOnOpen: _focusAddressOnOpen,
    waitForDetach: _waitForDetach,
    onSwitch: _showPage,
  );

  void _showPage(
    BrowserTabSession session,
    bool overview, {
    bool focusAddress = false,
    Future<void>? waitForDetach,
  }) {
    setState(() {
      WebViewPage._origins[session] = WebViewPage._origins[_active];
      _active = session;
      _showOverview = overview;
      _focusAddressOnOpen = focusAddress;
      _waitForDetach = waitForDetach;
      _pageKey = UniqueKey();
    });
  }
}

class _BrowserPage extends ConsumerStatefulWidget {
  const _BrowserPage({
    super.key,
    required this.tabletTabsKey,
    required this.session,
    required this.entry,
    required this.onSwitch,
    required this.showOverview,
    required this.focusAddressOnOpen,
    required this.waitForDetach,
  });
  final GlobalKey tabletTabsKey;
  final BrowserTabSession session;
  final BrowserEntry entry;
  final bool showOverview;
  final bool focusAddressOnOpen;
  final Future<void>? waitForDetach;
  final void Function(
    BrowserTabSession,
    bool, {
    bool focusAddress,
    Future<void>? waitForDetach,
  })
  onSwitch;

  @override
  ConsumerState<_BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends ConsumerState<_BrowserPage>
    with TickerProviderStateMixin {
  late final bool _desktop = PlatformUtils.isDesktop;
  late final _layout = BrowserTabLayout(ref.read(sharedPreferencesProvider));
  bool get _verticalTabs =>
      _layout.vertical &&
      MediaQuery.sizeOf(context).width >= browserSidebarMinWindowWidth;
  bool _desktopSuggestions = false;
  final _suggestionsKey = GlobalKey<BrowserAddressPanelState>();
  late final BrowserTabSession _session;
  late final BrowserTabsController _tabs;
  late final AnimationController _searchMotion;
  late final AnimationController _startPageDrag;
  late final AnimationController _tabMotion;
  late final AnimationController _overviewMotion;
  late final _overviewChromeOpacity = _overviewMotion.drive(
    Tween<double>(
      begin: 1,
      end: 0,
    ).chain(CurveTween(curve: const Interval(0, .45, curve: Curves.easeOut))),
  );
  final _previewKeys = <BrowserTabSession, GlobalKey>{};
  final _overviewController = BrowserOverviewController();
  final _newPageKey = GlobalKey();
  Rect? _overviewSource, _overviewTarget;
  BrowserTabSession? _overviewSession;
  bool _overviewTransition = false;
  bool _overviewClosing = false;
  // 记录竖向拖动的起点，取消时回到按下前的视图。
  bool? _dragStartedInOverview;
  bool _tabGesture = false;
  bool _tabSettling = false;
  bool _detachWebView = false;
  bool _webViewReady = WebViewSettings.isWebViewReady();
  bool _webViewInitFailed = false;
  BrowserTabSession? _handoffTarget;
  bool _holdHandoffFrame = false;
  final _pageStackKey = GlobalKey();
  final _startSearchKey = GlobalKey();
  Rect? _startSearchRect;
  static const _searchPullThreshold = 76.0;
  static const _searchPullLimit = 160.0;
  bool _startPage = false;
  bool _searchPulling = false;
  bool _overview = false;
  bool _switchingPage = false;
  double _tabDrag = 0;
  BrowserTabSession? _dragTarget;
  bool get _showStart =>
      _startPage || (_currentUrl.isEmpty && _session.windowId == null);

  /// 在原生网页接走按键前处理窗口命令。普通文本和输入法按键交由当前焦点。
  KeyEventResult _desktopKey(KeyEvent event) {
    if (!mounted ||
        _minimized ||
        _closing ||
        _switchingPage ||
        ModalRoute.of(context)?.isCurrent != true ||
        event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    final key = event.logicalKey;
    final command = defaultTargetPlatform == TargetPlatform.macOS
        ? keyboard.isMetaPressed && !keyboard.isControlPressed
        : keyboard.isControlPressed && !keyboard.isMetaPressed;
    final shift = keyboard.isShiftPressed, alt = keyboard.isAltPressed;
    if (_finding &&
        _findFocus.hasFocus &&
        !alt &&
        !keyboard.isControlPressed &&
        !keyboard.isMetaPressed &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter)) {
      final composing = _findText.value.composing;
      if (composing.isValid && !composing.isCollapsed) {
        return KeyEventResult.ignored;
      }
      if (_matchCount > 0) {
        unawaited(_findController.findNext(forward: !shift));
        return KeyEventResult.handled;
      }
    }
    if (_addressEditing &&
        _addressFocus.hasFocus &&
        !keyboard.isMetaPressed &&
        !keyboard.isControlPressed &&
        !shift &&
        !alt) {
      final composing = _addressController.value.composing;
      if (composing.isValid && !composing.isCollapsed) {
        return KeyEventResult.ignored;
      }
      if (key == LogicalKeyboardKey.arrowDown ||
          key == LogicalKeyboardKey.arrowUp) {
        final step = key == LogicalKeyboardKey.arrowDown ? 1 : -1;
        if (_desktopSuggestions) {
          _suggestionsKey.currentState?.moveSelection(step);
        } else {
          setState(() => _desktopSuggestions = true);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => _suggestionsKey.currentState?.moveSelection(step),
            );
          });
        }
        return KeyEventResult.handled;
      }
      if ((key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter) &&
          event is KeyDownEvent &&
          (_suggestionsKey.currentState?.submitSelection() ?? false)) {
        return KeyEventResult.handled;
      }
    }
    VoidCallback? action;
    if (key == LogicalKeyboardKey.tab &&
        keyboard.isControlPressed &&
        !alt &&
        !keyboard.isMetaPressed) {
      action = () => _stepTab(shift ? -1 : 1);
    } else if (command && !alt && shift && key == LogicalKeyboardKey.keyT) {
      action = _reopenTab;
    } else if (command && !alt && shift && key == LogicalKeyboardKey.keyA) {
      action = _searchTabs;
    } else if (command && !alt && !shift) {
      action = switch (key) {
        LogicalKeyboardKey.keyL => _selectAddress,
        LogicalKeyboardKey.keyF => _beginFind,
        LogicalKeyboardKey.keyD
            when !_showStart && !_addressEditing && !_finding =>
          event is KeyDownEvent ? _toggleBookmark : null,
        LogicalKeyboardKey.keyR => _reloadDesktop,
        LogicalKeyboardKey.keyT => _newPage,
        LogicalKeyboardKey.keyW => () => _closePage(_session),
        _ => null,
      };
      const digits = [
        LogicalKeyboardKey.digit1,
        LogicalKeyboardKey.digit2,
        LogicalKeyboardKey.digit3,
        LogicalKeyboardKey.digit4,
        LogicalKeyboardKey.digit5,
        LogicalKeyboardKey.digit6,
        LogicalKeyboardKey.digit7,
        LogicalKeyboardKey.digit8,
        LogicalKeyboardKey.digit9,
      ];
      final index = digits.indexOf(key);
      if (index >= 0) {
        action = () {
          final pages = _availablePages;
          if (pages.isNotEmpty && (index == 8 || index < pages.length)) {
            _switchPage(index == 8 ? pages.last : pages[index]);
          }
        };
      }
    } else if (alt &&
        !keyboard.isControlPressed &&
        !keyboard.isMetaPressed &&
        !shift) {
      if (key == LogicalKeyboardKey.arrowLeft && _backAvailable) {
        action = _goBackInPage;
      } else if (key == LogicalKeyboardKey.arrowRight && _forwardAvailable) {
        action = _forward;
      }
    } else if (!alt &&
        !shift &&
        !keyboard.isMetaPressed &&
        !keyboard.isControlPressed) {
      if (key == LogicalKeyboardKey.f5) action = _reloadDesktop;
      if (key == LogicalKeyboardKey.f6) action = _selectAddress;
      if (key == LogicalKeyboardKey.escape) {
        final composing =
            (_finding ? _findText : _addressController).value.composing;
        if (composing.isValid && !composing.isCollapsed) {
          return KeyEventResult.ignored;
        }
        if (_addressEditing) {
          action = _endAddressEditing;
        } else if (_finding) {
          action = _endFind;
        } else if (_isLoading) {
          action = _reloadOrStop;
        }
      }
    }
    if (action == null) return KeyEventResult.ignored;
    if (event is KeyDownEvent) action();
    return KeyEventResult.handled;
  }

  void _selectAddress() {
    _beginAddressEditing();
    _addressController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _addressController.text.length,
    );
  }

  void _stepTab(int delta) {
    final pages = _availablePages;
    if (pages.length > 1) {
      _switchPage(pages[(pages.indexOf(_session) + delta) % pages.length]);
    }
  }

  void _reopenTab() {
    final restored = _tabs.reopenLastBrowserPage();
    if (restored != null) _switchPage(restored);
  }

  void _restoreTab(BrowserTabSession tab) {
    final restored = _tabs.reopenBrowserPage(tab);
    if (restored != null) _switchPage(restored);
  }

  Future<bool> _clearClosedTabs() async {
    final confirmed = await showAppConfirmation(
      context: context,
      title: context.l10n.webview_clearClosedTabs,
      message: context.l10n.webview_clearClosedTabsConfirm,
      confirmText: context.l10n.common_clear,
      cancelText: context.l10n.common_cancel,
      destructive: true,
    );
    if (!mounted || _closing || !confirmed) return false;
    _tabs.clearClosedBrowserPages();
    return true;
  }

  Future<void> _searchTabs({bool recentlyClosed = false}) async {
    if (_addressEditing) _endAddressEditing();
    final selected = await showBrowserTabPicker(
      context,
      pages: _availablePages,
      closed: _tabs.closedBrowserPages,
      recentlyClosed: recentlyClosed,
      onClearClosed: _clearClosedTabs,
    );
    if (!mounted || _closing || selected == null) return;
    if (_availablePages.contains(selected)) {
      _switchPage(selected);
    } else {
      _restoreTab(selected);
    }
  }

  Future<void> _showTabMenu(BrowserTabSession tab, Offset position) async {
    if (_switchingPage || _closing) return;
    final l10n = context.l10n;
    final pages = _availablePages;
    final index = pages.indexOf(tab);
    if (index < 0) return;
    final action = await showAdaptiveMenu<String>(
      context: context,
      globalPosition: position,
      items: [
        AdaptiveMenuItem(
          value: 'duplicate',
          icon: AppIcons.copy,
          label: l10n.webview_duplicateTab,
        ),
        AdaptiveMenuItem(
          value: 'pin',
          icon: tab.pinned ? AppIcons.unpin : AppIcons.pin,
          label: tab.pinned ? l10n.webview_unpinTab : l10n.webview_pinTab,
        ),
        if (index > 0 && pages[index - 1].pinned == tab.pinned)
          AdaptiveMenuItem(
            value: 'left',
            icon: _verticalTabs ? AppIcons.up : AppIcons.back,
            label: _verticalTabs
                ? l10n.webview_moveTabUp
                : l10n.webview_moveTabLeft,
          ),
        if (index + 1 < pages.length && pages[index + 1].pinned == tab.pinned)
          AdaptiveMenuItem(
            value: 'right',
            icon: _verticalTabs ? AppIcons.down : AppIcons.forward,
            label: _verticalTabs
                ? l10n.webview_moveTabDown
                : l10n.webview_moveTabRight,
          ),
        AdaptiveMenuDivider<String>(),
        AdaptiveMenuItem(
          value: 'close',
          icon: AppIcons.close,
          label: l10n.webview_closePage,
        ),
        if (pages.any((other) => other != tab && !other.pinned))
          AdaptiveMenuItem(
            value: 'others',
            icon: AppIcons.closeAll,
            label: l10n.webview_closeOthers,
          ),
        if (_tabs.canReopenBrowserPage)
          AdaptiveMenuItem(
            value: 'reopen',
            icon: AppIcons.reopenTab,
            label: l10n.webview_reopenTab,
          ),
      ],
    );
    if (!mounted || _closing || !_availablePages.contains(tab)) return;
    switch (action) {
      case 'pin':
        _tabs.togglePinned(tab);
      case 'others':
        _closePages(
          _availablePages.where((page) => page != tab && !page.pinned).toList(),
          keep: tab,
        );
      case 'duplicate':
        final url = tab == _session
            ? (_showStart ? '' : _currentUrl)
            : (tab.showingStartPage ? '' : tab.url);
        final uri = Uri.tryParse(url);
        final copy = uri == null
            ? null
            : _tabs.openInBackground(uri, after: tab, title: tab.title);
        await _switchPage(copy ?? BrowserTabSession(url: url));
      case 'left':
        _tabs.moveBrowserPage(tab, pages[index - 1]);
      case 'right':
        _tabs.moveBrowserPage(tab, pages[index + 1]);
      case 'close':
        _closePage(tab);
      case 'reopen':
        _reopenTab();
    }
  }

  void _reloadDesktop() {
    if (!_showStart) _reloadOrStop(forceReload: true);
  }

  bool get _reduceMotion =>
      MediaQuery.disableAnimationsOf(context) ||
      MediaQuery.reduceMotionOf(context);
  bool _minimized = false;
  bool _minimizing = false;
  WebViewController? _controller;
  bool _isLoading = true;
  String _currentUrl = '';
  String _currentTitle = '';
  double _progress = 0;
  bool _canGoBack = false;
  bool _canGoForward = false;
  bool _historyStateSettled = false;
  int _navigationRevision = 0;
  final _addressController = TextEditingController();
  final _addressFocus = FocusNode();
  final _findText = TextEditingController();
  final _findFocus = FocusNode();
  late final _findController = FindInteractionController(
    onFindResultReceived: (_, index, count, done) {
      if (!mounted || !_finding || !done || _findText.text.isEmpty) return;
      setState(() {
        _matchIndex = index;
        _matchCount = count;
      });
    },
  );
  Animation<double>? _routeAnimation;
  Timer? _findDebounce;
  Timer? _searchTimeout;
  bool _addressEditing = false;
  bool _addressExpanded = false;
  bool _finding = false;
  bool _closing = false;
  bool _stopped = false;
  bool _suggestAlternative = false;
  String? _googleQuery;
  String? _loadError;
  int _matchCount = 0;
  int _matchIndex = 0;

  /// 网页上报的安全区声明；null 时按普通网页由应用留边。
  BrowserPageSafeArea? _pageSafeArea;
  final _safeAreaPolicy = BrowserSafeAreaPolicy();
  BrowserViewportGeometry? _viewportGeometry;
  EdgeInsets _viewportUnsafe = EdgeInsets.zero;
  EdgeInsets? _checkedUnsafe;
  Timer? _safeAreaCheck;
  int _safeAreaMismatches = 0;
  int _safeAreaRevision = 0;
  bool _fullscreen = false;

  /// 网页没有声明底色时，从截图边缘取色填充留白，与小程序共用调度。
  final _surfaceTheme = BrowserSurfaceTheme();
  final _viewportKey = GlobalKey();
  bool _surfaceCapturing = false;

  /// 转场或对话框期间用静态截图盖住 WebView，避免 BackdropFilter 对
  /// hybrid composition（Android）/HWND（Windows）实时回读造成卡顿。
  Uint8List? _webViewSnapshot;
  bool _snapshotVisible = true;
  bool _restoredControllerReady = false;
  bool _revealingSnapshot = false;
  Timer? _previewIdle;
  Uint8List? _preparedPreview;
  int _previewRevision = 0;
  bool _capturingPreview = false;
  bool _previewPending = false;
  bool _previewRouteCurrent = false;
  bool _pageCommitted = false;
  int _webPointers = 0;
  Size? _previewSize;
  double _dragOpenProgress = 1;
  BrowserPageRoute<dynamic>? _dragRoute;

  @override
  void initState() {
    super.initState();
    if (!_webViewReady) {
      unawaited(_ensureWebViewReady());
    }
    _session = widget.session;
    _session.attach();
    _tabs = ref.read(browserTabsProvider);
    _tabs.registerBrowserPage(
      _session,
      after: _desktop ? _tabs.lastBrowserPage : null,
    );
    _tabs.addListener(_pagesChanged);
    _startPage = _session.showingStartPage;
    _searchMotion = AnimationController(vsync: this);
    _startPageDrag = AnimationController(vsync: this);
    _tabMotion = AnimationController.unbounded(vsync: this);
    _overview = widget.showOverview;
    _overviewMotion = AnimationController(
      vsync: this,
      value: _overview ? 1 : 0,
    );
    _currentUrl = _session.url;
    _currentTitle = _session.title;
    _isLoading = !_session.initialLoadRequested && _currentUrl.isNotEmpty;
    _historyStateSettled = _currentUrl.isEmpty;
    _progress = _isLoading ? 0 : 1;
    _webViewSnapshot = _preparedPreview = _session.transitionPreview;
    _pageSafeArea = _session.safeArea;
    _addressController.addListener(_addressChanged);
    _surfaceTheme.addListener(_surfaceChanged);
    if (_desktop) {
      FocusManager.instance.addEarlyKeyEventHandler(_desktopKey);
      // 新开空白页首帧就显示输入框，切回已有标签时不再抢焦点。
      if (widget.focusAddressOnOpen &&
          _currentUrl.isEmpty &&
          _showStart &&
          !_overview) {
        _addressEditing = true;
        _addressFocus.requestFocus();
      }
    }
    if (widget.waitForDetach case final detached?) {
      _detachWebView = true;
      detached.then((_) {
        if (!mounted || _closing || _minimized) return;
        setState(() => _detachWebView = false);
      });
    }
    // 可见 WebView(hybrid composition)在位期间会参与每帧合成,
    // 打点让诊断时间轴能对齐"WebView 页在前台"与掉帧段
    FrameJankMonitor.logEvent('WEBVIEW', 'WebViewPage mount');
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final size = MediaQuery.sizeOf(context);
    if (_previewSize != size) {
      // 旧窗口的像素位移和缩略图坐标不能沿用到新视口。撤销手势，不切换会话。
      if (_tabGesture && !_switchingPage) {
        _tabMotion.stop();
        _tabGesture = false;
        _tabSettling = false;
        _tabDrag = 0;
        _dragTarget = null;
      }
      _overviewSource = null;
      _overviewTarget = null;
      if (_previewSize != null) _viewportMoved();
      _previewSize = size;
      _schedulePreview();
    }
    final route = ModalRoute.of(context);
    final current = route?.isCurrent == true;
    if (current && !_previewRouteCurrent) _schedulePreview();
    _previewRouteCurrent = current;
    if (route is BrowserPageRoute) route.onReturnToDock = _returnToDock;
    final animation = route is BrowserPageRoute
        ? route.transitionAnimation
        : route?.animation;
    if (_routeAnimation != animation) {
      _routeAnimation?.removeStatusListener(_routeStatusChanged);
      _routeAnimation = animation;
      animation?.addStatusListener(_routeStatusChanged);
    }
  }

  void _routeStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _resetSafeAreaCheck();
      if (mounted) setState(() {});
      _revealRestoredSnapshot();
      _schedulePreview();
    }
  }

  void _viewportMoved() {
    _invalidatePreview();
    // 手指刚滚动或窗口刚变形时，旧图只给卡片用，不能盖回原生画面。
    final image = _preparedPreview;
    if (image != null && !_minimized && !_minimizing && !_closing) {
      _session.retainThumbnail(image);
      _replacePreparedPreview(null);
    }
  }

  // 同一文档只作废在途请求，导航时还需清除旧文档的全部预览。
  void _invalidatePreview({bool navigation = false}) {
    _previewIdle?.cancel();
    _previewPending = false;
    _previewRevision++;
    if (navigation) {
      _webViewSnapshot = null;
      _session.preview = null;
      _replacePreparedPreview(null);
    }
  }

  void _replacePreparedPreview(Uint8List? next) {
    final previous = _preparedPreview;
    if (identical(previous, next)) return;
    _preparedPreview = next;
    _session.releaseUnusedPreview(previous);
  }

  bool get _canPreparePreview =>
      mounted &&
      !_minimizing &&
      !_minimized &&
      !_closing &&
      !_switchingPage &&
      !_detachWebView &&
      !_session.isClosed &&
      !_showStart &&
      !_addressEditing &&
      !_tabGesture &&
      (!_overview || _session.preview == null) &&
      (!_isLoading || _pageCommitted) &&
      _loadError == null &&
      _webPointers == 0 &&
      _controller != null;

  void _schedulePreview({int retries = 2}) {
    _previewIdle?.cancel();
    if (!_canPreparePreview) return;
    // 首图尽早准备，后续滚动等页面停稳再截。原生截图忙或暂时无帧时有限重试。
    final delay = retries < 2
        ? 350
        : _preparedPreview == null && _session.preview == null
        ? 180
        : 500;
    _previewIdle = Timer(
      Duration(milliseconds: delay),
      () => _preparePreview(retries),
    );
  }

  void _resumePendingPreview() {
    if (!_previewPending || _surfaceCapturing || _capturingPreview) return;
    _previewPending = false;
    _schedulePreview();
  }

  Future<void> _preparePreview(int retries) async {
    if (!_canPreparePreview ||
        ModalRoute.of(context)?.isCurrent != true ||
        (_routeAnimation != null && !_routeAnimation!.isCompleted)) {
      return;
    }
    if (_capturingPreview || _surfaceCapturing) {
      _previewPending = true;
      return;
    }
    final revision = _previewRevision;
    final controller = _controller!;
    bool current() =>
        mounted &&
        revision == _previewRevision &&
        identical(controller, _controller) &&
        !_minimizing &&
        !_minimized &&
        !_closing &&
        !_session.isClosed;
    var saved = false;
    _capturingPreview = true;
    final watch = Stopwatch()..start();
    Uint8List? decoding;
    try {
      // Android 会把 snapshotWidth 再乘像素密度；预览限制为约 640 物理像素。
      final size = MediaQuery.sizeOf(context);
      final pixelRatio = MediaQuery.devicePixelRatioOf(context);
      final preview = await controller
          .takeScreenshot(
            screenshotConfiguration: ScreenshotConfiguration(
              snapshotWidth: size.width.clamp(0.0, 640 / pixelRatio),
              compressFormat: CompressFormat.jpeg,
              quality: 75,
            ),
          )
          .timeout(const Duration(seconds: 3), onTimeout: () => null);
      if (preview == null || preview.isEmpty || !mounted || !current()) return;
      decoding = preview;
      var decoded = true;
      await precacheImage(
        MemoryImage(preview),
        context,
        onError: (_, _) => decoded = false,
      );
      if (decoded && current()) {
        saved = true;
        _replacePreparedPreview(preview);
        // 进场途中不更换动画路径，等面板落位才交给卡片。桌面首次有图时切换悬停提示。
        if (_overview && !_overviewTransition && !_showStart) {
          setState(() => _session.preview = preview);
        } else if (_desktop && !_showStart && !_switchingPage) {
          final first = _session.preview == null;
          _saveSession();
          if (first) setState(() {});
        }
      }
    } catch (_) {
      // 截图失败保留已有图片，不阻塞切换或收起。
    } finally {
      // 解码期间页面可能已滚动、跳转或退出，过期结果也已进入图片缓存。
      if (!identical(decoding, _preparedPreview)) {
        _session.releaseUnusedPreview(decoding);
      }
      _capturingPreview = false;
      if (_previewPending) {
        _resumePendingPreview();
      } else if (!saved && retries > 0 && current()) {
        _schedulePreview(retries: retries - 1);
      }
      FrameJankMonitor.logEvent(
        'BROWSER_MOTION',
        'idle preview ${watch.elapsedMilliseconds}ms',
      );
    }
  }

  Future<void> _revealRestoredSnapshot() async {
    if (!mounted ||
        _minimizing ||
        _closing ||
        _revealingSnapshot ||
        !_restoredControllerReady ||
        _webViewSnapshot == null ||
        _routeAnimation?.status != AnimationStatus.completed) {
      return;
    }
    _revealingSnapshot = true;
    // 原生视图先在不透明截图下完成布局、合成；不在路由完成帧直接移走遮罩。
    for (var frame = 0; frame < 2; frame++) {
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || _minimizing || _closing) return;
    }
    setState(() {
      _snapshotVisible = false;
      // 零时长退场会在构建期间同步触发 onEnd，此时直接移除已经完成交接的截图。
      if (_reduceMotion) _webViewSnapshot = null;
    });
  }

  void _addressChanged() {
    if (!mounted || !_addressEditing) return;
    setState(() {
      if (_desktop && _addressController.text.isNotEmpty) {
        _desktopSuggestions = true;
      }
    });
  }

  @override
  void dispose() {
    if (_desktop) FocusManager.instance.removeEarlyKeyEventHandler(_desktopKey);
    _tabs.removeListener(_pagesChanged);
    _searchMotion.dispose();
    _startPageDrag.dispose();
    _tabMotion.dispose();
    _overviewMotion.dispose();
    _invalidatePreview();
    _replacePreparedPreview(null);
    _searchTimeout?.cancel();
    _findDebounce?.cancel();
    _safeAreaCheck?.cancel();
    _surfaceTheme.dispose();
    _routeAnimation?.removeStatusListener(_routeStatusChanged);
    _addressController.dispose();
    _addressFocus.dispose();
    _findText.dispose();
    _findFocus.dispose();
    FrameJankMonitor.logEvent('WEBVIEW', 'WebViewPage dispose');
    // WebView 自己负责解绑 Dart 控制器；此处不能用默认 dispose
    // 销毁共享实例。帧末确认子树卸载后，才允许重新挂载或释放原生实例。
    WidgetsBinding.instance.addPostFrameCallback((_) => _session.detach());
    if (!_minimized) {
      _tabs.forgetBrowserPage(_session);
      unawaited(_session.close());
    }
    super.dispose();
  }

  void _minimize() {
    if (_minimizing ||
        _minimized ||
        _closing ||
        !Navigator.of(context).canPop()) {
      return;
    }
    _logMotionStart('tap minimize');
    setState(() => _minimizing = true);
    _searchTimeout?.cancel();
    if (_finding) _endFind();
    FocusManager.instance.primaryFocus?.unfocus();
    _previewIdle?.cancel();
    _saveSession();
    final preview = _session.transitionPreview;
    setState(() {
      _minimized = true;
      _webViewSnapshot = preview;
      _snapshotVisible = true;
    });
    final route = ModalRoute.of(context);
    if (!_desktop && route is BrowserPageRoute) {
      route.beginMinimize(
        _session,
        hasSnapshot: preview != null || _showStart || _loadError != null,
      );
    }
    ref.read(browserTabsProvider).minimize(_session);
    Navigator.of(context).pop();
  }

  void _logMotionStart(String action) {
    final watch = Stopwatch()..start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      FrameJankMonitor.logEvent(
        'BROWSER_MOTION',
        '$action first Flutter frame ${watch.elapsedMilliseconds}ms',
      );
    });
  }

  void _startMinimizeDrag(DragStartDetails details) {
    final route = ModalRoute.of(context);
    if (_searchPulling ||
        _overview ||
        _minimizing ||
        _closing ||
        _addressEditing ||
        _finding ||
        !Navigator.of(context).canPop() ||
        route is! BrowserPageRoute ||
        route.transitionAnimation?.status != AnimationStatus.completed) {
      return;
    }
    _logMotionStart('drag minimize');
    _previewIdle?.cancel();
    _dragRoute = route;
    _dragOpenProgress = 1;
    _session
      ..url = _currentUrl
      ..title = _currentTitle;
    setState(() {
      _minimizing = true;
      _webViewSnapshot = _showStart ? null : _preparedPreview;
      _snapshotVisible = true;
    });
    route.beginMinimizeDrag(
      _session,
      hasSnapshot: _preparedPreview != null || _showStart || _loadError != null,
    );
  }

  void _updateMinimizeDrag(DragUpdateDetails details) {
    final route = _dragRoute;
    if (route == null) return;
    final media =
        BrowserDockViewport.maybeOf(context)?.media ?? MediaQuery.of(context);
    final travel = browserDockRect(media.size, media.padding.bottom).top;
    _dragOpenProgress = (_dragOpenProgress - details.delta.dy / travel).clamp(
      0.0,
      1.0,
    );
    route.setDragProgress(_dragOpenProgress);
  }

  void _endMinimizeDrag(DragEndDetails details) {
    final route = _dragRoute;
    if (route == null) return;
    if (route.shouldMinimize(details.primaryVelocity ?? 0)) {
      _dragRoute = null;
      _returnToDock();
    } else {
      _cancelMinimizeDrag();
    }
  }

  Future<void> _cancelMinimizeDrag() async {
    final route = _dragRoute;
    _dragRoute = null;
    if (route == null) return;
    await route.cancelMinimizeDrag();
    if (!mounted || _closing) return;
    setState(() {
      _minimizing = false;
    });
    _revealingSnapshot = false;
    _revealRestoredSnapshot();
    _schedulePreview();
  }

  void _returnToDock() {
    if (!mounted || _closing || _minimized) return;
    _previewIdle?.cancel();
    _searchTimeout?.cancel();
    _saveSession();
    setState(() {
      _minimizing = true;
      _minimized = true;
    });
    ref.read(browserTabsProvider).minimize(_session);
    Navigator.of(context).pop();
  }

  Future<void> _syncRestoredState(WebViewController controller) async {
    final revision = _navigationRevision;
    final (url, title, canGoBack, canGoForward, rawProgress) = await (
      controller.getUrl(),
      controller.getTitle(),
      controller.canGoBack(),
      controller.canGoForward(),
      controller.getProgress(),
    ).wait;
    final progress = rawProgress ?? 100;
    if (!mounted || revision != _navigationRevision) return;
    final restoredUrl = url?.toString() ?? _session.url;
    if (restoredUrl != _currentUrl) _invalidatePreview(navigation: true);
    setState(() {
      _currentUrl = restoredUrl;
      _currentTitle = title ?? _session.title;
      _canGoBack = canGoBack;
      _canGoForward = canGoForward;
      _historyStateSettled = true;
      _progress = progress / 100;
      _isLoading = progress < 100;
    });
    if (_isLoading) {
      _watchSearch(_currentUrl);
    } else {
      _schedulePreview();
      _captureSiteIcon(controller);
    }
  }

  void _captureSiteIcon(WebViewController controller) {
    if (_loadError != null ||
        _session.accountGeneration != null ||
        _minimized) {
      return;
    }
    final revision = _navigationRevision;
    final url = _currentUrl;
    unawaited(
      BrowserFavicons.instance.capture(
        controller,
        url,
        isCurrent: () =>
            mounted &&
            !_closing &&
            !_minimized &&
            !_session.isClosed &&
            revision == _navigationRevision &&
            identical(_controller, controller) &&
            _currentUrl == url,
      ),
    );
  }

  void _pagesChanged() {
    if (mounted && !_closing) {
      if (_tabGesture &&
          !_switchingPage &&
          _dragTarget != null &&
          !_tabs.tabs.contains(_dragTarget)) {
        _dragTarget = null;
        unawaited(_settleTabDrag(commit: false));
      }
      _previewKeys.removeWhere((page, _) => !_tabs.browserPages.contains(page));
      setState(() {});
    }
  }

  List<BrowserTabSession> get _availablePages {
    final parked = _tabs.tabs.toSet();
    return _tabs.browserPages
        .where(
          (page) =>
              page == _session ||
              page == _handoffTarget ||
              parked.contains(page),
        )
        .toList();
  }

  void _saveSession() {
    _session
      ..url = _currentUrl
      ..title = _currentTitle
      ..showingStartPage = _startPage;
    if (_showStart || _preparedPreview != null) {
      _session.preview = _showStart ? null : _preparedPreview;
    }
  }

  Future<void> _switchPage(
    BrowserTabSession target, {
    bool closeCurrent = false,
    bool focusAddress = false,
  }) async {
    if (_switchingPage || _minimizing || _closing || target.isClosed) return;
    if (_overviewTransition) return;
    if (target != _session &&
        _tabs.browserPages.contains(target) &&
        !_tabs.tabs.contains(target)) {
      return;
    }
    if (target == _session) {
      await _dismissOverview();
      return;
    }
    final keepOverview = _overview && closeCurrent;
    _switchingPage = true;
    if (_overview && !keepOverview) {
      await _dismissOverview(target: target);
      if (!mounted || _closing) return;
    }
    final next = _tabs.tabs.contains(target)
        ? await _tabs.take(target)
        : target;
    if (!mounted || next == null || next.isClosed) {
      if (next != null && !next.isClosed) _tabs.minimize(next);
      _switchingPage = false;
      return;
    }
    _saveSession();
    _previewIdle?.cancel();
    _searchTimeout?.cancel();
    FocusManager.instance.primaryFocus?.unfocus();
    _minimized = true;
    if (closeCurrent) {
      _tabs.closeBrowserPage(_session, remember: true);
    } else {
      _tabs.minimize(_session);
    }
    final tablet = !_desktop && useTabletBrowser(context);
    // 目标页还没有截图时，旧视图解绑的这一帧仍显示原来的完整画面和地址。
    // 横滑已经显示了目标页，保留手势终帧即可。切换时不临时请求截图。
    _holdHandoffFrame =
        tablet &&
        !closeCurrent &&
        !next.isStartPage &&
        next.transitionPreview == null &&
        _session.hasWebView &&
        (_tabGesture || _showStart || _session.transitionPreview != null);
    // 目标已有内容时整页一起提交，只让原生视图等待旧宿主解绑。
    if ((_desktop || tablet) &&
        !_holdHandoffFrame &&
        (next.windowId == null || next.hasWebView)) {
      widget.onSwitch(
        next,
        keepOverview,
        focusAddress: focusAddress,
        waitForDetach: _session.hasWebView ? _session.whenDetached : null,
      );
      return;
    }
    // 在旧宿主中卸载平台视图，目标仍计入标签列表，避免中途少一项。
    setState(() {
      _handoffTarget = next;
      _detachWebView = true;
      if (_holdHandoffFrame && !_tabGesture) {
        _webViewSnapshot = _session.transitionPreview;
        _snapshotVisible = true;
      }
    });
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) {
      // 尚未交接的新窗口由 onCreateWindow 拒绝，不能留下可恢复的空标签。
      if (next.windowId != null && !next.hasWebView) {
        await next.close();
        return;
      }
      _tabs.registerBrowserPage(next);
      _tabs.minimize(next);
      return;
    }
    widget.onSwitch(next, keepOverview);
  }

  void _newPage() =>
      _switchPage(BrowserTabSession(url: ''), focusAddress: true);

  bool get _canStartOverviewMotion =>
      !_minimizing &&
      !_closing &&
      !_switchingPage &&
      !_overviewTransition &&
      !_tabGesture;

  void _prepareOverviewMotion({BrowserTabSession? target}) {
    final opening = !_overview;
    if (opening) {
      _saveSession();
      _dismissAddressImmediately();
      if (_finding) _endFind();
    }
    _overviewSession = target ?? _session;
    _overviewSource = _rectOf(_viewportKey);
    _overviewTarget = opening
        ? null
        : _rectOf(_previewKeys[_overviewSession] ?? _newPageKey);
    setState(() {
      _overview = true;
      _overviewTransition = true;
    });
    if (opening) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _overviewTransition && _overviewSession == _session) {
          if (_canPreparePreview &&
              _overview &&
              _preparedPreview == null &&
              !_capturingPreview) {
            // 首屏后异步补缺图，手势和总览首帧不等待平台返回。
            _previewIdle?.cancel();
            unawaited(_preparePreview(2));
          }
          setState(() => _overviewTarget = _rectOf(_previewKeys[_session]));
        }
      });
    }
  }

  void _showOverview() {
    if (_overview || !_canStartOverviewMotion) return;
    _prepareOverviewMotion();
    _settleOverview(open: true);
  }

  void _backFromOverview() {
    if (!_overviewController.popNested()) _dismissOverview();
  }

  Future<void> _dismissOverview({BrowserTabSession? target}) async {
    if (!_overview || _overviewClosing) return;
    _prepareOverviewMotion(target: target);
    await _settleOverview(open: false);
  }

  Future<void> _settleOverview({required bool open}) async {
    _dragStartedInOverview = null;
    _overviewClosing = !open;
    final end = open ? 1.0 : 0.0;
    final remaining = (end - _overviewMotion.value).abs();
    try {
      await _overviewMotion
          .animateTo(
            end,
            duration: _reduceMotion
                ? Duration.zero
                : Duration(
                    milliseconds: ((open ? 260 : 240) * remaining).round(),
                  ),
            curve: Curves.easeOutCubic,
          )
          .orCancel;
    } on TickerCanceled {
      return;
    }
    if (!mounted) return;
    setState(() {
      _overview = open;
      _overviewClosing = false;
      _overviewTransition = false;
      if (open && !_showStart && _preparedPreview != null) {
        _session.preview = _preparedPreview;
      }
    });
    if (!open) _schedulePreview();
  }

  void _startOverviewDrag(DragStartDetails details) {
    if (_canStartOverviewMotion && !_addressEditing && !_searchPulling) {
      _dragStartedInOverview = _overview;
    }
  }

  void _updateOverviewDrag(DragUpdateDetails details) {
    final fromOverview = _dragStartedInOverview;
    if (fromOverview == null) return;
    final dy = details.delta.dy;
    if (!_overviewTransition) {
      if (!_canStartOverviewMotion || (fromOverview ? dy <= 0 : dy >= 0)) {
        return;
      }
      _prepareOverviewMotion();
    }
    final travel = BrowserTabOverview.dragExtentOf(context);
    _overviewMotion.value = (_overviewMotion.value - dy / travel).clamp(
      0.0,
      1.0,
    );
  }

  void _endOverviewDrag(DragEndDetails details) {
    final fromOverview = _dragStartedInOverview;
    if (fromOverview == null) return;
    _dragStartedInOverview = null;
    if (!_overviewTransition) return;
    final velocity = details.primaryVelocity ?? 0;
    _settleOverview(
      open: velocity.abs() >= 650
          ? velocity < 0
          : _overviewMotion.value >= (fromOverview ? .60 : .40),
    );
  }

  void _cancelOverviewDrag() {
    final fromOverview = _dragStartedInOverview;
    if (fromOverview == null) return;
    _dragStartedInOverview = null;
    if (_overviewTransition) _settleOverview(open: fromOverview);
  }

  Future<void> _closeAllPages() async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => FluxAlertDialog(
        title: Text(ctx.l10n.webview_closeAll),
        content: Text(ctx.l10n.webview_closeAllConfirm),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(ctx.l10n.common_cancel),
          ),
          FluxButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(ctx.l10n.webview_closeAll),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || _switchingPage) return;
    _closePages(_availablePages);
  }

  void _closePage(BrowserTabSession tab) => _closePages([tab]);

  void _closePages(
    List<BrowserTabSession> selected, {
    BrowserTabSession? keep,
  }) {
    if (_switchingPage || _overviewTransition || _closing) return;
    final pages = _availablePages;
    final closing = selected.toSet().intersection(pages.toSet());
    if (closing.isEmpty) return;
    for (final page in closing) {
      if (page == _session) continue;
      _tabs.closeBrowserPage(page, remember: true);
    }
    if (!closing.contains(_session)) return;
    final remaining = pages.where((tab) => !closing.contains(tab)).toList();
    if (remaining.isEmpty) {
      _saveSession();
      _minimized = true;
      _tabs.closeBrowserPage(_session, remember: true);
      _closeBrowser();
    } else {
      final index = pages
          .takeWhile((tab) => tab != _session)
          .where(remaining.contains)
          .length;
      _switchPage(
        keep ?? remaining[index.clamp(0, remaining.length - 1)],
        closeCurrent: true,
      );
    }
  }

  Future<void> _showMenu() async {
    _saveSession();
    final action = await showBrowserMenu(
      context,
      page: _session,
      tabCount: _availablePages.length,
      canGoBack: _backAvailable,
      canGoForward: _forwardAvailable,
      bookmarkCount: ref.read(webBookmarkProvider).length,
      hasPage: !_showStart,
      bookmarked: ref
          .read(webBookmarkProvider)
          .any((item) => item.url == _currentUrl),
    );
    if (mounted && action != null) _handleMenuAction(action);
  }

  Future<void> _showLibrary({required bool history}) async {
    final library = history
        ? const WebHistoryPage()
        : const WebBookmarkListPage();
    // 收藏和历史仍在浏览器内，不能因为导航到列表而让社区停靠栏挤压底下的网页。
    final target = _desktop || useTabletBrowser(context)
        ? await showAppDialog<BrowserLibraryTarget>(
            context: context,
            builder: (_) => FluxDialog(
              constraints: const BoxConstraints(maxWidth: 564, maxHeight: 680),
              clipBehavior: Clip.antiAlias,
              child: library,
            ),
          )
        : await Navigator.of(context).push<BrowserLibraryTarget>(
            InteractionPageRoute(
              settings: const RouteSettings(name: browserPageRouteName),
              builder: (_) => library,
            ),
          );
    if (!mounted || _closing || target == null) return;
    if (target.newTab) {
      final address = BrowserNavigationTarget.parse(
        target.url,
        ref.read(browserSearchEngineProvider),
      );
      if (address != null) {
        _switchPage(BrowserTabSession(url: address.uri.toString()));
      }
    } else {
      _navigateToUrl(target.url);
    }
  }

  void _goHome() {
    if (_closing || _switchingPage) return;
    if (_showStart) {
      _beginAddressEditing();
      return;
    }
    if (_finding) _endFind();
    _dismissAddressImmediately();
    _saveSession();
    setState(() => _startPage = true);
    _session.showingStartPage = true;
    _session.backedToStart = false;
    if (_desktop) _activateAddressEditing(suggest: false);
  }

  bool get _backAvailable => _showStart
      ? _currentUrl.isNotEmpty && !_session.backedToStart
      : _canGoBack || _session.hasStartEntry;
  bool get _forwardAvailable =>
      _showStart ? _session.backedToStart : _canGoForward;

  Future<void> _showNavigationHistory(
    BuildContext anchor, {
    required bool forward,
  }) async {
    final controller = _controller;
    final revision = _navigationRevision;
    bool isCurrent() =>
        mounted &&
        anchor.mounted &&
        !_closing &&
        !_minimizing &&
        !_switchingPage &&
        !_tabGesture &&
        !_overview &&
        !_showStart &&
        !_addressEditing &&
        !_fullscreen &&
        _controller == controller &&
        revision == _navigationRevision &&
        ModalRoute.of(context)?.isCurrent == true;
    if (controller == null || !isCurrent()) return;
    try {
      final entries = await controller.navigationHistory(forward: forward);
      if (!anchor.mounted || !isCurrent() || entries.isEmpty) return;
      final entry = await showBrowserNavigationHistory(anchor, entries);
      if (entry != null && isCurrent()) {
        await controller.goToHistoryEntry(entry);
      }
    } on PlatformException catch (error) {
      debugPrint('[WebView] 无法读取或切换页面历史 ${error.code}');
    } on MissingPluginException {
      // 原生宿主已随标签切换卸载。
    }
  }

  void _forward() {
    if (!_forwardAvailable) return;
    if (_desktop && _addressEditing) setState(_dismissAddressImmediately);
    if (_showStart) {
      _returnFromStart();
    } else {
      _controller?.goForward();
    }
  }

  void _goBackInPage() {
    if (_addressEditing) setState(_dismissAddressImmediately);
    _handleBackNavigation(leaveAtRoot: false);
  }

  void _returnFromStart() {
    setState(() => _startPage = false);
    _session.showingStartPage = false;
    _session.backedToStart = false;
    _schedulePreview();
  }

  Rect? _rectOf(GlobalKey? key) {
    final box = key?.currentContext?.findRenderObject();
    final ancestor = _pageStackKey.currentContext?.findRenderObject();
    if (box is! RenderBox || ancestor is! RenderBox || !box.hasSize) {
      return null;
    }
    return box.localToGlobal(Offset.zero, ancestor: ancestor) & box.size;
  }

  double _pullSearch(double distance) {
    if (!_showStart ||
        _addressEditing ||
        _overview ||
        _switchingPage ||
        _minimizing ||
        _closing) {
      return 0;
    }
    if (!_searchPulling && (distance <= 0 || _searchMotion.isAnimating)) {
      return 0;
    }
    if (!_searchPulling) {
      setState(() {
        _startSearchRect = null;
        _searchPulling = true;
      });
    }
    final current = _searchPullLimit * _startPageDrag.value;
    final consumed = distance.clamp(-current, double.infinity);
    final pulled = (current + consumed).clamp(0.0, _searchPullLimit);
    _startPageDrag.value = pulled / _searchPullLimit;
    if (!_reduceMotion) {
      _searchMotion.value =
          (pulled / _searchPullThreshold).clamp(0.0, 1.0) *
          browserSearchPreviewLimit;
    }
    if (pulled == 0) setState(() => _searchPulling = false);
    return consumed;
  }

  void _endSearchPull() {
    if (!_searchPulling || _searchMotion.isAnimating) return;
    if (_startPageDrag.value * _searchPullLimit >= _searchPullThreshold) {
      _activateAddressEditing();
    } else {
      _settleSearchPull();
    }
  }

  Future<void> _settleSearchPull() async {
    final duration = _reduceMotion
        ? Duration.zero
        : Duration(milliseconds: (95 + 125 * _searchMotion.value).round());
    _startPageDrag.animateBack(
      0,
      duration: duration,
      curve: Curves.easeOutCubic,
    );
    try {
      await _searchMotion
          .animateTo(0, duration: duration, curve: Curves.easeOutCubic)
          .orCancel;
    } on TickerCanceled {
      return;
    }
    if (!mounted || _closing || _minimizing || _switchingPage) return;
    setState(() => _searchPulling = false);
  }

  bool get _canDragTabs =>
      !_closing &&
      !_minimizing &&
      !_addressEditing &&
      !_overview &&
      !_switchingPage &&
      !_tabSettling &&
      !_searchPulling;

  void _startTabDrag(DragStartDetails details) {
    if (!_canDragTabs) return;
    _tabDrag = 0;
    _tabMotion.value = 0;
    _dragTarget = null;
    _saveSession();
    setState(() => _tabGesture = true);
  }

  void _updateTabDrag(DragUpdateDetails details) {
    if (!_tabGesture || !_canDragTabs) return;
    final width = MediaQuery.sizeOf(context).width;
    final previousSign = _tabDrag.sign;
    _tabDrag = (_tabDrag + details.delta.dx).clamp(-width, width);
    // 同一方向上只更新位移，避免每帧重新筛选标签和构建预览。
    if (_tabDrag.sign != previousSign) {
      final pages = _availablePages;
      final index = pages.indexOf(_session);
      final direction = Directionality.of(context) == TextDirection.rtl
          ? -1
          : 1;
      final next = index + (_tabDrag * direction < 0 ? 1 : -1);
      final target =
          _tabDrag != 0 && index >= 0 && next >= 0 && next < pages.length
          ? pages[next]
          : null;
      if (target != _dragTarget) setState(() => _dragTarget = target);
    }
    _tabMotion.value = (_tabDrag * (_dragTarget == null ? .18 : 1)).clamp(
      -width,
      width,
    );
  }

  Future<void> _endTabDrag(DragEndDetails details) async {
    if (!_tabGesture || _tabSettling || _switchingPage) return;
    final velocity = details.primaryVelocity ?? 0;
    final commit =
        _dragTarget != null &&
        _availablePages.contains(_dragTarget) &&
        (velocity.abs() >= BrowserSwipeRegion.flingSpeed
            ? velocity.sign == _tabDrag.sign && _tabDrag.abs() > 20
            : _tabDrag.abs() > MediaQuery.sizeOf(context).width * .22);
    await _settleTabDrag(commit: commit, velocity: velocity);
  }

  Future<void> _settleTabDrag({
    required bool commit,
    double velocity = 0,
  }) async {
    if (!_tabGesture) return;
    _tabSettling = true;
    final target = _dragTarget;
    final width = MediaQuery.sizeOf(context).width;
    final end = commit ? _tabDrag.sign * width : 0.0;
    final distance = end - _tabMotion.value;
    final speed = velocity.sign == distance.sign ? velocity.abs() : 0.0;
    final ms = distance.abs() / width.clamp(1.0, double.infinity) * 180 + 60;
    final duration = _reduceMotion || distance.abs() < .5
        ? Duration.zero
        : Duration(
            milliseconds: (ms / (1 + speed / 2400)).clamp(65, 220).round(),
          );
    try {
      await _tabMotion
          .animateTo(end, duration: duration, curve: Curves.easeOutCubic)
          .orCancel;
    } on TickerCanceled {
      return;
    }
    if (!mounted) return;
    if (commit && target != null && _availablePages.contains(target)) {
      await _switchPage(target);
    }
    // 相邻页面可能在松手后被关闭，当前页仍需结束拖动。
    if (mounted && !_minimized) {
      setState(() {
        _tabGesture = false;
        _tabSettling = false;
        _tabDrag = 0;
        _dragTarget = null;
      });
      _schedulePreview();
    }
  }

  // 保活列表按离开页面的顺序追加。重复网址优先回到最后看的那一页。
  Map<String, BrowserTabSession> get _resumePages {
    final browserPages = _tabs.browserPages.toSet();
    final pages = <String, BrowserTabSession>{};
    for (final page in _tabs.tabs.reversed) {
      if (!browserPages.contains(page) ||
          page == _session ||
          page.showingStartPage ||
          page.url.isEmpty ||
          page.isClosed) {
        continue;
      }
      pages.putIfAbsent(page.url, () => page);
    }
    return pages;
  }

  void _visitShortcut(String url) {
    final open = _resumePages[url];
    if (open != null) {
      _switchPage(open);
    } else {
      _navigateToUrl(url);
    }
  }

  Widget _buildStartPage({required bool tablet}) => BrowserStartPage(
    tablet: tablet,
    desktop: _desktop,
    searchProgress: _startSearchRect == null ? null : _searchMotion,
    pullProgress: _desktop || _reduceMotion ? null : _startPageDrag,
    bookmarks: ref.watch(webBookmarkProvider),
    history: ref.watch(webHistoryProvider),
    pages: _resumePages.values.toList(),
    searchKey: _startSearchKey,
    onSearch: () => _beginAddressEditing(fromStartField: true),
    engine: ref.watch(browserSearchEngineProvider),
    onEngineChanged: ref.read(browserSearchEngineProvider.notifier).select,
    onTabs: _desktop ? _searchTabs : _showOverview,
    onNavigate: _desktop ? _navigateToUrl : _visitShortcut,
    onResume: _switchPage,
    onBookmarks: () => _showLibrary(history: false),
    onHistory: () => _showLibrary(history: true),
    onPull: _pullSearch,
    onPullEnd: _endSearchPull,
    onPullCancel: () {
      if (_searchPulling) _settleSearchPull();
    },
  );

  @override
  Widget build(BuildContext context) {
    final edgeToEdge = _safeAreaPolicy.edgeToEdge(_pageSafeArea);
    final flyPreview =
        _overviewTransition &&
        !_reduceMotion &&
        _overviewTarget != null &&
        _overviewSource != null &&
        (_overviewSession != _session ||
            _overviewSession?.transitionPreview != null);
    if (_pageSafeArea != null) _scheduleSafeAreaCheck();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncSurfaceSampling();
    });
    // 网页声明的底色 → 截图取色 → 浏览器画布色 → 主题色。
    final declared = _pageSafeArea?.background;
    final fallback =
        _pageSafeArea?.canvas ?? FluxTheme.of(context).colorScheme.surface;
    final letterboxTop =
        declared ??
        AdaptiveSurfaceColors.resolve(
          sampled: _surfaceTheme.top,
          fallback: fallback,
        );
    final letterboxBottom =
        declared ??
        AdaptiveSurfaceColors.resolve(
          sampled: _surfaceTheme.bottom,
          fallback: fallback,
        );

    final colors = FluxTheme.of(context).colorScheme;
    final startBackground = PageBackgroundScope.contentColor(
      context,
      colors.surfaceContainerLow,
    );
    final startTint = PageBackgroundScope.contentColor(
      context,
      Color.alphaBlend(
        context.emphasis.accent.withValues(alpha: .095),
        colors.surfaceContainerLow,
      ),
    );
    final tablet = !_desktop && useTabletBrowser(context);
    final window = Offset.zero & MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    // 几何回调在绘制后才到达。分屏首帧不能带入上一个窗口的刘海或底栏边距。
    final unsafe =
        !_desktop &&
            (_viewportGeometry?.window != window ||
                _viewportGeometry?.padding != padding)
        ? padding.copyWith(
            top: 0,
            bottom: tablet && !_finding ? padding.bottom : 0,
          )
        : _viewportUnsafe;
    final topBackground = _showStart && !tablet ? startTint : colors.surface;
    final pages = _availablePages;
    final showTabs = tablet && pages.length > 1;
    final incoming = _holdHandoffFrame ? null : _handoffTarget;
    final barHeight = tablet
        ? browserTabletToolbarHeight
        : browserMobileToolbarHeight;
    final toolbarHeight = barHeight + (showTabs ? browserTabletTabHeight : 0);
    final bookmarked =
        (_desktop || tablet) &&
        ref.watch(webBookmarkProvider).any((item) => item.url == _currentUrl);
    final navigation = BrowserNavigationActions(
      startPage: _showStart,
      canGoBack: _backAvailable,
      canGoForward: _forwardAvailable,
      tabCount: pages.length,
      onBack: _handleBackNavigation,
      onForward: _forward,
      onBackHistory: !_showStart && _canGoBack
          ? (anchor) => _showNavigationHistory(anchor, forward: false)
          : null,
      onForwardHistory: !_showStart && _canGoForward
          ? (anchor) => _showNavigationHistory(anchor, forward: true)
          : null,
      onHome: _goHome,
      onTabs: _showOverview,
    );
    Widget swipeRegion(Widget child, {required bool bottom}) =>
        BrowserSwipeRegion(
          key: const ValueKey('browser-tab-swipe-area'),
          onHorizontalDragStart: _startTabDrag,
          onHorizontalDragUpdate: _updateTabDrag,
          onHorizontalDragEnd: _endTabDrag,
          onHorizontalDragCancel: () => _settleTabDrag(commit: false),
          onVerticalDragStart: bottom ? _startOverviewDrag : null,
          onVerticalDragUpdate: bottom ? _updateOverviewDrag : null,
          onVerticalDragEnd: bottom ? _endOverviewDrag : null,
          onVerticalDragCancel: bottom ? _cancelOverviewDrag : null,
          child: child,
        );
    Widget mobileToolbar([BrowserTabSession? preview]) {
      final start = preview?.isStartPage ?? _showStart;
      final background = start && !tablet ? startTint : colors.surface;
      final bar = BrowserToolbar(
        tabletActions: tablet
            ? (
                navigation: navigation,
                bookmarked: bookmarked,
                onBookmark: _toggleBookmark,
                menu: SizedBox.square(
                  dimension: browserTabletButton,
                  child: FluxMenuButton<String>(
                    key: const ValueKey('browser-menu'),
                    tooltip: context.l10n.common_more,
                    icon: AppIcon(AppIcons.menu),
                    padding: EdgeInsets.zero,
                    position: FluxMenuPosition.under,
                    itemBuilder: (context) => browserToolMenuEntries(
                      context,
                      hasPage: !start,
                      bookmarked: bookmarked,
                      canReopen: _tabs.canReopenBrowserPage,
                      returnLabel: widget.entry.returnLabel(context.l10n),
                    ),
                    onSelected: _handleMenuAction,
                  ),
                ),
              )
            : null,
        background: Color.alphaBlend(background, colors.surface),
        onNew: _newPage,
        searchReveal: _searchMotion,
        editing: _addressEditing,
        title: preview?.title ?? _currentTitle,
        url: preview?.url ?? _currentUrl,
        startPage: start,
        onAddressTap: _beginAddressEditing,
        onMinimize: _minimizing ? null : _minimize,
        onReload: _reloadOrStop,
        onHistory: () => _showLibrary(history: true),
        loading: preview == null && _isLoading,
        progress: _progress,
      );
      return preview == null ? bar : ColoredBox(color: background, child: bar);
    }

    Widget mobileChrome() {
      final row = BrowserPageSlide(
        offset: _tabMotion,
        dragging: _tabGesture,
        neighbor: _dragTarget,
        incoming: incoming,
        previewBuilder: mobileToolbar,
        child: mobileToolbar(),
      );
      return Column(
        children: [
          Expanded(child: tablet ? swipeRegion(row, bottom: false) : row),
          if (showTabs)
            SizedBox(
              height: browserTabletTabHeight,
              child: BrowserTabletTabs(
                key: widget.tabletTabsKey,
                swipeOffset: _tabGesture && _dragTarget != null
                    ? _tabMotion
                    : null,
                pages: pages,
                active: _session,
                startPage: _showStart,
                title: _currentTitle,
                url: _currentUrl,
                onSelect: _switchPage,
                onClose: _closePage,
                onReorder: _tabs.moveBrowserPage,
              ),
            ),
        ],
      );
    }

    final desktopBar = _desktop
        ? BrowserDesktopToolbar(
            layout: _layout,
            onLayoutChanged: () => setState(() {}),
            vertical: _verticalTabs,
            onRecentlyClosed: () => _searchTabs(recentlyClosed: true),
            closedPages: _tabs.closedBrowserPages,
            onReopen: _restoreTab,
            returnLabel: widget.entry.returnLabel(context.l10n),
            onReorder: _tabs.moveBrowserPage,
            onTabMenu: _showTabMenu,
            pages: pages,
            active: _session,
            title: _currentTitle,
            url: _currentUrl,
            startPage: _showStart,
            loading: _isLoading,
            progress: _progress,
            bookmarked: bookmarked,
            editing: _addressEditing,
            addressController: _addressController,
            addressFocus: _addressFocus,
            suggestions: _addressEditing && _desktopSuggestions
                ? _buildAddressPanel()
                : null,
            onEdit: _beginAddressEditing,
            onDismiss: _endAddressEditing,
            onSubmit: _navigateToUrl,
            onReturn: _minimize,
            onNew: _newPage,
            onSwitch: _switchPage,
            onClose: _closePage,
            onBack: _backAvailable ? _goBackInPage : null,
            onForward: _forwardAvailable ? _forward : null,
            onReload: _reloadOrStop,
            onHome: _goHome,
            onBookmark: _toggleBookmark,
            canReopen: _tabs.canReopenBrowserPage,
            onMenuSelected: _handleMenuAction,
          )
        : null;
    final scaffold = FluxScaffold(
      // 编辑器独立避让键盘，取消时等退场结束再交回网页，避免键盘收起前先挤压网页。
      resizeToAvoidBottomInset:
          _desktop ||
          (!_showStart && !_addressEditing && _searchMotion.value == 0),
      backgroundColor: _showStart ? startBackground : colors.surface,
      appBar:
          desktopBar ??
          PreferredSize(
            preferredSize: Size.fromHeight(toolbarHeight),
            child: FluxBarSurface(
              mode: FluxBarBackground.solid,
              color: topBackground,
              child: GestureDetector(
                key: const ValueKey('browser-minimize-drag-area'),
                behavior: HitTestBehavior.opaque,
                onVerticalDragStart: _startMinimizeDrag,
                onVerticalDragUpdate: _updateMinimizeDrag,
                onVerticalDragEnd: _endMinimizeDrag,
                onVerticalDragCancel: _cancelMinimizeDrag,
                child: FadeTransition(
                  opacity: _overviewChromeOpacity,
                  child: SizedBox(
                    height: toolbarHeight + MediaQuery.paddingOf(context).top,
                    child: IgnorePointer(
                      ignoring: _addressEditing || _tabGesture,
                      child: ExcludeFocus(
                        excluding: _addressEditing || _tabGesture,
                        child: ExcludeSemantics(
                          excluding: _addressEditing,
                          child: mobileChrome(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      bottomNavigationBar: _desktop || tablet
          ? null
          : AnimatedBuilder(
              animation: _searchMotion,
              // 底栏随编辑背景自然淡出，背景完全盖住后再用等高占位保持网页稳定。
              builder: (_, bar) => _addressEditing && _searchMotion.isCompleted
                  ? const SafeArea(
                      top: false,
                      maintainBottomViewPadding: true,
                      child: SizedBox(height: browserMobileBarHeight),
                    )
                  : bar!,
              child: swipeRegion(
                FadeTransition(
                  opacity: _overviewChromeOpacity,
                  child: BrowserBottomToolbar(
                    actions: navigation,
                    onMenu: _showMenu,
                  ),
                ),
                bottom: true,
              ),
            ),
      body: Listener(
        // 纹理和加载中的空白区域都可命中。只观察按下，不争抢网页的点击。
        behavior: HitTestBehavior.translucent,
        onPointerDown: _desktop && _addressEditing
            ? (_) => _endAddressEditing()
            : null,
        child: Column(
          children: [
            if (_desktop && _finding) _buildFindBar(),
            if (_suggestAlternative && !_addressEditing && _loadError == null)
              _buildSearchFallback(),
            Expanded(
              child: BrowserPageSlide(
                offset: _tabMotion,
                dragging: _tabGesture,
                neighbor: _dragTarget,
                incoming: incoming,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    BrowserWebViewport(
                      window: window,
                      systemPadding: padding,
                      observeGeometry:
                          !_fullscreen &&
                          !_showStart &&
                          !_overview &&
                          !_tabGesture &&
                          !_minimizing &&
                          !_addressEditing &&
                          !_closing &&
                          _routeAnimation?.status == AnimationStatus.completed,
                      onGeometryChanged: _viewportGeometryChanged,
                      unsafe: unsafe,
                      edgeToEdge: edgeToEdge,
                      top: _showStart ? startTint : letterboxTop,
                      bottom: _showStart ? startBackground : letterboxBottom,
                      child: Stack(
                        key: _viewportKey,
                        fit: StackFit.expand,
                        children: [
                          Offstage(
                            offstage:
                                (_minimizing && _webViewSnapshot != null) ||
                                _showStart ||
                                (_overview &&
                                    (!_overviewTransition || flyPreview)) ||
                                (_tabGesture &&
                                    _session.transitionPreview != null) ||
                                _loadError != null ||
                                _currentUrl.isEmpty,
                            child: Listener(
                              onPointerDown: (_) {
                                _webPointers++;
                                _invalidatePreview();
                              },
                              onPointerUp: (_) {
                                _webPointers--;
                                _schedulePreview();
                              },
                              onPointerCancel: (_) {
                                _webPointers--;
                                _schedulePreview();
                              },
                              child:
                                  !_webViewReady ||
                                      _webViewInitFailed ||
                                      _detachWebView ||
                                      (_currentUrl.isEmpty &&
                                          !_session.hasWebView &&
                                          _session.windowId == null)
                                  ? (_webViewInitFailed &&
                                            !_showStart &&
                                            _currentUrl.isNotEmpty
                                        ? Center(
                                            child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Text(
                                                  context
                                                      .l10n
                                                      .common_loadFailed,
                                                ),
                                                const SizedBox(height: 12),
                                                FluxButton(
                                                  onPressed: _retryWebViewInit,
                                                  child: Text(
                                                    context.l10n.common_retry,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          )
                                        : const SizedBox.expand())
                                  : _nativeWebView,
                            ),
                          ),
                          if (_tabGesture && _session.transitionPreview != null)
                            BrowserPagePreview(session: _session),
                          if (_webViewSnapshot != null)
                            Positioned.fill(
                              child: IgnorePointer(
                                child: AnimatedOpacity(
                                  key: const ValueKey('browser-snapshot-cover'),
                                  opacity: _snapshotVisible ? 1 : 0,
                                  duration: const Duration(milliseconds: 120),
                                  onEnd: () {
                                    if (mounted &&
                                        !_snapshotVisible &&
                                        !_minimized) {
                                      setState(() => _webViewSnapshot = null);
                                    }
                                  },
                                  child: ColoredBox(
                                    color: FluxTheme.of(context)
                                        .colorScheme
                                        .surface,
                                    child: Image.memory(
                                      _webViewSnapshot!,
                                      fit: BoxFit.fitWidth,
                                      alignment: Alignment.topCenter,
                                      gaplessPlayback: true,
                                      errorBuilder: (_, _, _) =>
                                          const SizedBox.expand(),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (_loadError != null &&
                        (!_addressEditing || _desktop) &&
                        !_showStart)
                      _buildLoadError(),
                    Positioned.fill(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (_showStart) _buildStartPage(tablet: tablet),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (!_desktop && _finding) _buildFindBar(),
          ],
        ),
      ),
    );
    final browser = CallbackShortcuts(
      bindings: _desktop
          ? const {}
          : {
              const SingleActivator(LogicalKeyboardKey.keyL, control: true):
                  _beginAddressEditing,
              const SingleActivator(LogicalKeyboardKey.keyL, meta: true):
                  _beginAddressEditing,
              const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                  _beginFind,
              const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
                  _beginFind,
              const SingleActivator(LogicalKeyboardKey.keyT, control: true):
                  _newPage,
              const SingleActivator(LogicalKeyboardKey.keyT, meta: true):
                  _newPage,
              const SingleActivator(
                LogicalKeyboardKey.keyW,
                control: true,
              ): () =>
                  _closePage(_session),
              const SingleActivator(LogicalKeyboardKey.keyW, meta: true): () =>
                  _closePage(_session),
              const SingleActivator(LogicalKeyboardKey.escape): () {
                if (_overview) {
                  _backFromOverview();
                } else if (_addressEditing || _searchPulling) {
                  _backFromAddressEditing();
                } else if (_finding) {
                  _endFind();
                } else {
                  _closeBrowser();
                }
              },
            },
      child: Focus(
        autofocus: true,
        child: PopScope(
          // WebView 还有历史时，返回键先回退网页；到首层后交给路由，
          // 这样离开浏览器页面可以使用 Android 预测式返回动画。
          // 历史状态未稳定时保守拦截并实时查询，避免新页面刚开始导航、
          // _canGoBack 尚未回填的窗口里把整个 WebView 路由直接退出。
          canPop:
              !_switchingPage &&
              !_tabGesture &&
              !_addressEditing &&
              !_searchPulling &&
              !_overview &&
              !(_startPage &&
                  !_session.backedToStart &&
                  _currentUrl.isNotEmpty) &&
              !(!_showStart && _session.hasStartEntry) &&
              !_finding &&
              (_session.backedToStart || _historyStateSettled && !_canGoBack),
          onPopInvokedWithResult: (didPop, result) async {
            if (didPop) return;
            if (_overview) {
              _backFromOverview();
              return;
            }
            if (_addressEditing || _searchPulling) {
              _backFromAddressEditing();
              return;
            }
            if (_finding) {
              _endFind();
              return;
            }
            await _handleBackNavigation();
          },
          child: Stack(
            key: _pageStackKey,
            fit: StackFit.expand,
            children: [
              desktopBar?.frame(context, scaffold) ?? scaffold,
              if (_overview || _switchingPage)
                const Positioned.fill(child: ModalBarrier(dismissible: false)),
              if (!_desktop)
                Positioned.fill(
                  child: BrowserMobileAddressEditor(
                    tablet: tablet,
                    startPage: _showStart,
                    startSearchRect: _showStart ? _startSearchRect : null,
                    reveal: _searchMotion,
                    active: _addressEditing,
                    expanded: _addressExpanded,
                    controller: _addressController,
                    focus: _addressFocus,
                    suggestions: _buildAddressPanel(),
                    onCancel: _endAddressEditing,
                    onToggleExpanded: _toggleAddressExpanded,
                    onSubmit: _navigateToUrl,
                  ),
                ),
              if (_overview)
                IgnorePointer(
                  ignoring: _overviewTransition,
                  child: BrowserTabOverview(
                    controller: _overviewController,
                    visible: true,
                    tabs: pages,
                    activeTab: _session,
                    layout: _layout,
                    onCloseSelected: _closePages,
                    recentlyClosed: _tabs.closedBrowserPages,
                    onReopen: _restoreTab,
                    onClearClosed: _clearClosedTabs,
                    animation: _overviewMotion,
                    newPageKey: _newPageKey,
                    previewKeyBuilder: (tab) =>
                        _previewKeys.putIfAbsent(tab, GlobalKey.new),
                    hiddenPreview: flyPreview ? _overviewSession : null,
                    onDragStart: _startOverviewDrag,
                    onDragUpdate: _updateOverviewDrag,
                    onDragEnd: _endOverviewDrag,
                    onDragCancel: _cancelOverviewDrag,
                    onDismiss: _dismissOverview,
                    onRestore: _switchPage,
                    onNewPage: _newPage,
                    onCloseTab: _closePage,
                    onCloseAll: _closeAllPages,
                  ),
                ),
              if (flyPreview)
                AnimatedBuilder(
                  animation: _overviewMotion,
                  child: BrowserPagePreview(
                    session: _overviewSession!,
                    showTitle: false,
                  ),
                  builder: (_, child) => Positioned.fromRect(
                    rect: Rect.lerp(
                      _overviewSource,
                      _overviewTarget,
                      _overviewMotion.value,
                    )!,
                    child: IgnorePointer(
                      child: ClipRRect(
                        borderRadius: context.shapes.borderRadius(
                          18 * _overviewMotion.value,
                        ),
                        child: child,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (_desktop) return browser;
    return Listener(
      // 已获胜的拖动在系统中断时也会收到 DragEnd，先撤销这次操作。
      onPointerCancel: (_) {
        if (_dragRoute != null) _cancelMinimizeDrag();
        _cancelOverviewDrag();
        if (_tabGesture && !_tabSettling) _settleTabDrag(commit: false);
      },
      child: browser,
    );
  }

  // 平台视图配置只随页面实例创建一次，工具栏和手势动画独立更新。
  late final Widget _nativeWebView = _createNativeWebView();

  Widget _createNativeWebView() {
    final newWindow = !_session.hasWebView && _session.windowId != null;
    if (newWindow) _session.initialLoadRequested = true;
    return WebViewSettings.wrapWithScrollFix(
      buildAppWebView(
        tab: _session,
        windowId: newWindow ? _session.windowId : null,
        findInteractionController: _findController,
        initialSettings: WebViewSettings.visible
          ..supportMultipleWindows = true
          ..allowsBackForwardNavigationGestures = !_desktop,
        initialUserScripts: UnmodifiableListView([
          ...WebViewSettings.initialScripts(),
          BrowserSafeAreaProbe.userScript,
          if (_desktop) _session.desktopLinks.script,
        ]),
        shouldOverrideUrlLoading: _shouldOverrideUrlLoading,
        onCreateWindow: (_, action) async {
          if (!mounted ||
              ModalRoute.of(context)?.isCurrent != true ||
              _showStart ||
              _addressEditing ||
              _overview ||
              _tabGesture ||
              _minimizing ||
              _switchingPage ||
              _closing ||
              action.hasGesture == false) {
            return false;
          }
          final popup = BrowserTabSession(
            url: action.request.url?.toString() ?? '',
            windowId: action.windowId,
          );
          // 原生层会为 windowId 保留待接管的窗口。等新宿主真正申请平台视图
          // 再确认接管；交接途中退出则返回 false，让插件回收待接管窗口。
          await _switchPage(popup);
          if (popup.isClosed) return false;
          await WidgetsBinding.instance.endOfFrame;
          return popup.hasWebView;
        },
        onCloseWindow: (_) {
          if (mounted &&
              !_minimized &&
              !_closing &&
              _session.windowId != null) {
            _closePage(_session);
          }
        },
        onWebViewCreated: (controller) async {
          if (!mounted || _detachWebView) return;
          _controller = controller;
          if (_desktop) {
            if (!WebView.usesTexture) {
              // 原生窗口可直接收到按下事件，此时 Flutter 的 TapRegion 不一定命中。
              controller.addJavaScriptHandler(
                handlerName: _session.desktopLinks.pointerHandler,
                callback: (_) {
                  if (mounted &&
                      !_showStart &&
                      !_minimized &&
                      !_closing &&
                      !_detachWebView &&
                      ModalRoute.of(context)?.isCurrent == true) {
                    _endAddressEditing();
                  }
                  return null;
                },
              );
            }
            controller.addJavaScriptHandler(
              handlerName: _session.desktopLinks.handlerName,
              callback: (args) {
                if (!mounted ||
                    _closing ||
                    _minimized ||
                    _switchingPage ||
                    _showStart ||
                    _addressEditing ||
                    ModalRoute.of(context)?.isCurrent != true ||
                    args.length != 1 ||
                    args.first is! String) {
                  return null;
                }
                final url = Uri.tryParse(args.first as String);
                if (url != null) _tabs.openInBackground(url, after: _session);
                return null;
              },
            );
          }
          // 首次加载及保活恢复都先同步，避免网页按整屏 Insets 留边。
          await _syncNativeSafeArea();
          if (!mounted || _minimized || _detachWebView) return;
          controller.addJavaScriptHandler(
            handlerName: BrowserSafeAreaProbe.handlerName,
            callback: (args) {
              _applyPageSafeArea(args.isEmpty ? null : args.first);
              return null;
            },
          );
          if (newWindow) {
            // 原生窗口已经持有导航请求，再次 loadUrl 会丢失 POST 数据。
            WebViewSettings.registerJsErrorReporter(controller);
            _restoredControllerReady = true;
            return;
          }
          if (_session.initialLoadRequested &&
              _session.pendingNavigation == null) {
            // 保活网页的探针去重状态还在，要求它重新上报一次。
            unawaited(
              controller
                  .evaluateJavascript(source: BrowserSafeAreaProbe.reportSource)
                  .catchError((_) => null),
            );
            await _syncRestoredState(controller);
            _restoredControllerReady = true;
            _revealRestoredSnapshot();
            return;
          }
          // 老 WKWebView 的 JS 运行时错误回传到 LogWriter。
          WebViewSettings.registerJsErrorReporter(controller);
          final initialUrl = _session.pendingNavigation ?? _session.url;
          if (initialUrl.isNotEmpty) {
            _watchSearch(initialUrl);
            await _loadAddress(controller, initialUrl, _navigationRevision);
          } else {
            _session.initialLoadRequested = true;
            if (mounted) {
              setState(() {
                _isLoading = false;
                _historyStateSettled = true;
              });
            }
          }
          _restoredControllerReady = true;
          _revealRestoredSnapshot();
          // Android: 启用 WebAuthn/PassKey 支持
          if (io.Platform.isAndroid) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              const MethodChannel('com.fluxdo/webauthn')
                  .invokeMethod('enableWebAuthentication');
            });
          }
        },
        onEnterFullscreen: (_) => _setFullscreen(true),
        onExitFullscreen: (_) => _setFullscreen(false),
        onLoadStart: (controller, url) {
          if (!mounted || _minimized || _ignoreInitialBlank(url)) return;
          _resetSafeAreaCheck();
          _pageSafeArea = null;
          _session.safeArea = null;
          _pageCommitted = false;
          _invalidatePreview(navigation: true);
          _watchSearch(url?.toString() ?? '');
          setState(() {
            _navigationRevision += 1;
            _historyStateSettled = false;
            _isLoading = true;
            _progress = 0;
            _loadError = null;
            _stopped = false;
            if (_currentUrl != url?.toString()) {
              _currentTitle = '';
            }
            _currentUrl = url?.toString() ?? '';
          });
        },
        onPageCommitVisible: (_, url) {
          if (!mounted || url?.toString() != _currentUrl || !_isLoading) return;
          _pageCommitted = true;
          _schedulePreview();
        },
        onProgressChanged: (controller, progress) {
          if (!mounted) return;
          setState(() => _progress = progress / 100);
        },
        onScrollChanged: (_, _, _) {
          _viewportMoved();
          _schedulePreview();
        },
        onLoadStop: (controller, url) async {
          if (!mounted || url?.toString() != _currentUrl) {
            return;
          }
          _searchTimeout?.cancel();
          final revision = _navigationRevision;
          setState(() {
            _isLoading = false;
            if (_loadError == null) {
              _suggestAlternative = false;
            }
          });
          _schedulePreview();
          _captureSiteIcon(controller);
          // 触发 cookie observer sweep (Android 主要触发点;
          // Apple 平台 native observer 已有覆盖, 此处与 debounce
          // 合并不会重复 sweep)
          CookieStoreObserver.instance.notifyExternalChange();
          await WebViewSettings.injectScrollFix(controller);
          final title = await controller.getTitle();
          final canGoBack = await controller.canGoBack();
          final canGoForward = await controller.canGoForward();
          if (!mounted ||
              revision != _navigationRevision ||
              url?.toString() != _currentUrl) {
            return;
          }
          final urlString = url?.toString();
          setState(() {
            _currentUrl = urlString ?? '';
            _canGoBack = canGoBack;
            _canGoForward = canGoForward;
            _historyStateSettled = true;
            if (title != null && title.isNotEmpty) {
              _currentTitle = title;
            }
          });
          if (_session.injectCss != null) {
            await controller.injectCSSCode(source: _session.injectCss!);
          }
          // 记录浏览历史
          if (mounted &&
              _loadError == null &&
              urlString != null &&
              urlString.isNotEmpty) {
            ref
                .read(webHistoryProvider.notifier)
                .record(urlString, _currentTitle);
          }
        },
        onUpdateVisitedHistory: (controller, url, isReload) async {
          if (!mounted || _minimized || _ignoreInitialBlank(url)) return;
          // 重定向可能在后退/前进状态返回前结束，先同步地址才能接到对应的加载完成事件。
          final urlString = url?.toString() ?? '';
          final changed = urlString != _currentUrl;
          _invalidatePreview(navigation: changed);
          if (changed) setState(() => _currentUrl = urlString);
          _schedulePreview();
          if (changed && !_isLoading) _captureSiteIcon(controller);
          final revision = _navigationRevision;
          final canGoBack = await controller.canGoBack();
          final canGoForward = await controller.canGoForward();
          if (!mounted ||
              revision != _navigationRevision ||
              _currentUrl != urlString) {
            return;
          }
          setState(() {
            _canGoBack = canGoBack;
            _canGoForward = canGoForward;
            _historyStateSettled = true;
          });
        },
        onTitleChanged: (controller, title) {
          if (!mounted) return;
          if (title != null && title.isNotEmpty) {
            setState(() => _currentTitle = title);
          }
        },
        onReceivedError: (controller, request, error) {
          if (error.type == WebResourceErrorType.cancelled) {
            return;
          }
          if (request.isForMainFrame == false ||
              request.url.toString() != _currentUrl) {
            return;
          }
          _showLoadError(error.description);
        },
        onReceivedHttpError: (controller, request, response) {
          if (mounted &&
              !_closing &&
              !_minimized &&
              request.isForMainFrame == true &&
              request.url.toString() == _currentUrl &&
              (response.statusCode ?? 0) >= 400) {
            // HTTP 错误仍可能有可交互的站点说明或验证页。
            // 保留网页，只在真正的网络加载失败时显示应用错误页。
            _searchTimeout?.cancel();
            setState(() => _suggestAlternative = false);
          }
        },
        onDownloadStarting: (controller, request) {
          if (!mounted) return;
          final url = request.url.toString();
          ref
              .read(downloadProvider.notifier)
              .startDownload(
                url: url,
                suggestedFilename: request.suggestedFilename,
                mimeType: request.mimeType,
                contentLength: request.contentLength,
              );
        },
      ),
      getController: () => _controller,
    );
  }

  bool _ignoreInitialBlank(Uri? url) =>
      (url == null || url.toString() == 'about:blank') &&
      _session.windowId == null &&
      _currentUrl.isNotEmpty &&
      (_isLoading ||
          _session.pendingNavigation != null ||
          !_session.initialLoadRequested);

  Future<void> _syncNativeSafeArea() async {
    if (defaultTargetPlatform != TargetPlatform.android ||
        !mounted ||
        _controller == null ||
        _closing ||
        _minimized) {
      return;
    }
    // Android 插件对保活实例返回 keepAliveId；不读取其内部扩展字段。
    final keepAliveId = _controller!.getViewId();
    if (keepAliveId is! String) return;
    await BrowserNativeSafeArea.attach(keepAliveId: keepAliveId);
  }

  void _resetSafeAreaCheck() {
    _safeAreaRevision++;
    _safeAreaCheck?.cancel();
    _checkedUnsafe = null;
    _safeAreaMismatches = 0;
    _safeAreaPolicy.reset();
  }

  void _viewportGeometryChanged(BrowserViewportGeometry geometry) {
    if (!mounted ||
        _fullscreen ||
        _minimizing ||
        _closing ||
        geometry == _viewportGeometry) {
      return;
    }
    setState(() {
      _viewportGeometry = geometry;
      _viewportUnsafe = geometry.unsafe;
      _resetSafeAreaCheck();
    });
  }

  void _setFullscreen(bool fullscreen) {
    if (!mounted || _fullscreen == fullscreen) return;
    setState(() {
      _fullscreen = fullscreen;
      _resetSafeAreaCheck();
    });
    // 插件的全屏视图直接挂在窗口下；原生观察器此时停止套用普通 WebView 边界。
    unawaited(_syncNativeSafeArea());
    if (!fullscreen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _fullscreen) return;
        unawaited(
          _controller
              ?.evaluateJavascript(source: BrowserSafeAreaProbe.reportSource)
              .catchError((_) => null),
        );
      });
    }
  }

  void _applyPageSafeArea(Object? raw) {
    final page = BrowserPageSafeArea.tryParse(raw);
    if (page == null || !mounted || page == _pageSafeArea) return;
    if (page.cover != _pageSafeArea?.cover) _resetSafeAreaCheck();
    if (page.env != _pageSafeArea?.env) {
      _safeAreaRevision++;
      _safeAreaCheck?.cancel();
      _checkedUnsafe = null;
    }
    _session.safeArea = page;
    setState(() => _pageSafeArea = page);
  }

  void _surfaceChanged() {
    if (mounted) setState(() {});
  }

  /// 只有留白可见且网页没有声明底色时才截图取色，其余时间不占用截图。
  void _syncSurfaceSampling() {
    if (!mounted) return;
    final render = _viewportKey.currentContext?.findRenderObject();
    final page = _pageSafeArea;
    _surfaceTheme.configure(
      enabled:
          page != null &&
          page.background == null &&
          _viewportUnsafe != EdgeInsets.zero &&
          !_safeAreaPolicy.edgeToEdge(page) &&
          _canCaptureSurface,
      document: (_session, _navigationRevision),
      bounds: render is RenderBox && render.hasSize
          ? render.localToGlobal(Offset.zero) & render.size
          : null,
      revision: _controller?.getFrameRevision,
      capture: _captureSurface,
    );
  }

  bool get _canCaptureSurface =>
      !_minimizing &&
      !_closing &&
      !_showStart &&
      !_overview &&
      !_tabGesture &&
      !_addressEditing &&
      !_isLoading &&
      _loadError == null &&
      _currentUrl.isNotEmpty &&
      _webViewSnapshot == null &&
      _webPointers == 0 &&
      _controller != null &&
      ModalRoute.of(context)?.isCurrent == true &&
      _routeAnimation?.status == AnimationStatus.completed;

  Future<SurfaceFrame?> _captureSurface(Rect region, {int? maxWidth}) async {
    final controller = _controller;
    final render = _viewportKey.currentContext?.findRenderObject();
    // 纹理平台没有系统安全区，也不应为取色调用网页截图。
    if (!mounted ||
        WebView.usesTexture ||
        _surfaceCapturing ||
        _capturingPreview ||
        !_canCaptureSurface ||
        controller == null ||
        render is! RenderBox ||
        !render.hasSize) {
      return null;
    }
    final revision = _navigationRevision;
    final size = render.size;
    _surfaceCapturing = true;
    try {
      final frame = await WebViewSurfaceCapture.capture(
        controller: controller,
        unobscured: true,
        platform: defaultTargetPlatform,
        viewport: render.localToGlobal(Offset.zero) & size,
        region: region,
        devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
        maxWidth: maxWidth ?? 48,
      );
      if (frame != null &&
          (!mounted ||
              !_canCaptureSurface ||
              revision != _navigationRevision ||
              controller != _controller ||
              size != _viewportKey.currentContext?.size)) {
        frame.image.dispose();
        return null;
      }
      return frame;
    } finally {
      _surfaceCapturing = false;
      _resumePendingPreview();
    }
  }

  // 普通网页也可能使用 env()；应用留边后，它实际收到的安全区应为零。
  EdgeInsets get _expectedPageInsets =>
      _safeAreaPolicy.edgeToEdge(_pageSafeArea)
      ? _viewportUnsafe
      : EdgeInsets.zero;

  /// 等布局稳定后再比较，不以 viewport-fit=cover 作为使用 env() 的前提。
  void _scheduleSafeAreaCheck() {
    if (_fullscreen ||
        _minimizing ||
        _closing ||
        _addressEditing ||
        _routeAnimation?.status != AnimationStatus.completed ||
        _viewportGeometry == null ||
        _safeAreaPolicy.nativeEnvReliable == false ||
        _expectedPageInsets == _checkedUnsafe) {
      return;
    }
    _checkedUnsafe = _expectedPageInsets;
    _safeAreaMismatches = 0;
    _safeAreaCheck?.cancel();
    // 原生视图改尺寸、网页收到 resize 都晚于 Flutter 布局，留出余量再读。
    _safeAreaCheck = Timer(
      const Duration(milliseconds: 400),
      _checkNativeSafeArea,
    );
  }

  Future<void> _checkNativeSafeArea() async {
    final controller = _controller;
    final expected = _expectedPageInsets;
    final revision = _safeAreaRevision;
    if (!mounted ||
        controller == null ||
        _minimizing ||
        _closing ||
        _addressEditing ||
        _fullscreen ||
        _pageSafeArea == null ||
        _safeAreaPolicy.nativeEnvReliable == false) {
      return;
    }
    Object? raw;
    try {
      raw = await controller.evaluateJavascript(
        source: BrowserSafeAreaProbe.measureSource,
      );
    } catch (_) {
      return;
    }
    final page = BrowserPageSafeArea.tryParse(raw);
    if (!mounted ||
        page == null ||
        revision != _safeAreaRevision ||
        _fullscreen ||
        _minimizing ||
        _closing ||
        _addressEditing ||
        expected != _expectedPageInsets ||
        _safeAreaPolicy.nativeEnvReliable == false) {
      return;
    }
    final matches = BrowserSafeAreaPolicy.matches(expected, page.env);
    if (matches == null) return;
    if (matches) {
      _safeAreaPolicy.record(reliable: true);
      return;
    }
    // 连续两次对不上才下结论，排除原生视图尚未改完尺寸的窗口。
    if (++_safeAreaMismatches < 2) {
      _safeAreaCheck = Timer(
        const Duration(milliseconds: 800),
        _checkNativeSafeArea,
      );
      return;
    }
    FrameJankMonitor.logEvent(
      'WEBVIEW',
      'safe-area env mismatch expected=$expected observed=${page.env}',
    );
    _safeAreaPolicy.record(reliable: false);
    setState(() {});
  }

  /// 就地展开地址栏，选中完整网址并显示本地建议。
  void _beginAddressEditing({bool fromStartField = false}) {
    if (_addressEditing) {
      if (_desktop) setState(() => _desktopSuggestions = true);
      _addressFocus.requestFocus();
      return;
    }
    if (_closing || _minimizing || _switchingPage || _overview || _tabGesture) {
      return;
    }
    // 起始页从实际按下的搜索框过渡到顶栏。滚出视口或由主页按钮触发时直接使用顶栏。
    final source = !_desktop && fromStartField
        ? _rectOf(_startSearchKey)
        : null;
    _startSearchRect =
        source != null &&
            source.top >= MediaQuery.paddingOf(context).top &&
            source.bottom <= MediaQuery.sizeOf(context).height
        ? source
        : null;
    _activateAddressEditing();
  }

  void _activateAddressEditing({bool suggest = true}) {
    if (_closing || _minimizing || _addressEditing) return;
    _resetSafeAreaCheck();
    if (_finding) _endFind();
    final text = _showStart ? '' : _currentUrl;
    _addressController.value = TextEditingValue(
      text: text,
      // 移动端让选区活动端留在开头，长网址全选时先露出协议和域名。
      selection: _desktop
          ? TextSelection(baseOffset: 0, extentOffset: text.length)
          : TextSelection(baseOffset: text.length, extentOffset: 0),
    );
    setState(() {
      _addressEditing = true;
      _addressExpanded = false;
      _desktopSuggestions = suggest;
      _searchPulling = false;
    });
    if (!_desktop) {
      final duration = _reduceMotion
          ? Duration.zero
          : Duration(milliseconds: (280 * (1 - _searchMotion.value)).round());
      _startPageDrag.animateBack(
        0,
        duration: duration,
        curve: Curves.easeOutCubic,
      );
      _searchMotion.animateTo(
        1,
        duration: duration,
        curve: Curves.easeInOutSine,
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _addressEditing) _addressFocus.requestFocus();
    });
  }

  void _endAddressEditing() {
    if (!mounted || !_addressEditing) return;
    _addressFocus.unfocus();
    setState(() {
      // 全屏输入期间可能发生旋转，退场需回到当前布局下的搜索框。
      if (_startSearchRect != null) _startSearchRect = _rectOf(_startSearchKey);
      _desktopSuggestions = false;
      _addressEditing = false;
      _addressExpanded = false;
    });
    if (!_desktop) _settleSearchPull();
    _schedulePreview();
  }

  void _toggleAddressExpanded() {
    if (_desktop || !_addressEditing) return;
    setState(() => _addressExpanded = !_addressExpanded);
    _addressFocus.requestFocus();
  }

  void _backFromAddressEditing() {
    if (_addressExpanded) {
      _toggleAddressExpanded();
    } else {
      _endAddressEditing();
    }
  }

  void _dismissAddressImmediately() {
    _searchMotion.stop();
    _searchMotion.value = 0;
    _startPageDrag.value = 0;
    _searchPulling = false;
    _addressEditing = false;
    _addressExpanded = false;
    _addressFocus.unfocus();
  }

  void _editSuggestion(String url) {
    if (!_addressEditing) _beginAddressEditing();
    _addressController.value = TextEditingValue(
      text: url,
      selection: TextSelection.collapsed(offset: url.length),
    );
    _addressFocus.requestFocus();
  }

  Widget _buildAddressPanel() => BrowserAddressPanel(
    shrinkWrap: !_desktop,
    compact: _desktop,
    key: _desktop ? _suggestionsKey : const ValueKey('browser-address-panel'),
    query: _addressEditing ? _addressController.text : '',
    currentUrl: _showStart && !_desktop ? '' : _currentUrl,
    currentTitle: _currentTitle,
    openPages: _addressEditing ? _resumePages : const {},
    onSwitch: _switchPage,
    onExpand: _toggleAddressExpanded,
    engine: ref.watch(browserSearchEngineProvider),
    bookmarks: ref.watch(webBookmarkProvider),
    history: ref.watch(webHistoryProvider),
    onNavigate: _navigateToUrl,
    onEdit: _editSuggestion,
    onEngineChanged: ref.read(browserSearchEngineProvider.notifier).select,
    onCopyCurrent: _copyUrl,
    onReturnToPage: _endAddressEditing,
  );

  void _navigateToUrl(String input) {
    final target = BrowserNavigationTarget.parse(
      input,
      ref.read(browserSearchEngineProvider),
    );
    if (target == null) return;
    _dismissAddressImmediately();
    if (_finding) _endFind();
    final url = target.uri.toString();
    if (_startPage && _session.backedToStart) {
      final next = BrowserTabSession(url: url)..hasStartEntry = true;
      _switchingPage = true;
      _tabs.replaceForwardBranch(_session, next);
      widget.onSwitch(next, false);
      return;
    }
    if (_currentUrl.isEmpty) _session.hasStartEntry = true;
    _pageCommitted = false;
    _invalidatePreview(navigation: true);
    setState(() {
      _startPage = false;
      _session.showingStartPage = false;
      _session.pendingNavigation = url;
      _currentUrl = url;
      _currentTitle = '';
      _loadError = null;
      _isLoading = true;
      _stopped = false;
      _progress = 0;
      _historyStateSettled = false;
      _navigationRevision++;
    });
    _watchSearch(url);
    final controller = _controller;
    if (controller != null) {
      unawaited(_loadAddress(controller, url, _navigationRevision));
    }
  }

  Future<void> _loadAddress(
    WebViewController controller,
    String url,
    int revision,
  ) async {
    try {
      await WebViewCookiePriming.instance.prime(url);
      if (!mounted ||
          _closing ||
          _minimized ||
          revision != _navigationRevision) {
        return;
      }
      _session.initialLoadRequested = true;
      _session.pendingNavigation = null;
      await controller.loadUrl(urlRequest: URLRequest(url: Uri.parse(url)));
    } catch (error) {
      if (mounted && revision == _navigationRevision) {
        _showLoadError(error.toString());
      }
    }
  }

  Future<void> _ensureWebViewReady() async {
    final ready = await WebViewSettings.ensureWebViewReady();
    if (!mounted) return;
    setState(() {
      _webViewReady = ready;
      _webViewInitFailed = !ready;
      if (!ready) _isLoading = false;
    });
  }

  void _retryWebViewInit() {
    setState(() {
      _webViewInitFailed = false;
      _isLoading = true;
    });
    unawaited(_ensureWebViewReady());
  }

  void _closeBrowser() {
    if (_closing) return;
    _closing = true;
    _searchTimeout?.cancel();
    FocusManager.instance.primaryFocus?.unfocus();
    final route = ModalRoute.of(context);
    if (route is BrowserPageRoute) route.minimizing = false;
    Navigator.of(context).pop();
  }

  void _reloadOrStop({bool forceReload = false}) {
    final controller = _controller;
    if (controller == null) return;
    if (_isLoading && !forceReload) {
      _stopped = true;
      _searchTimeout?.cancel();
      setState(() {
        _isLoading = false;
        _suggestAlternative = false;
      });
      unawaited(controller.stopLoading());
      _schedulePreview();
    } else {
      _stopped = false;
      setState(() {
        _isLoading = true;
        _loadError = null;
        _progress = 0;
      });
      _watchSearch(_currentUrl);
      if (_session.initialLoadRequested) {
        unawaited(controller.reload());
      } else {
        unawaited(_loadAddress(controller, _currentUrl, _navigationRevision));
      }
    }
  }

  void _watchSearch(String url) {
    _searchTimeout?.cancel();
    final uri = Uri.tryParse(url);
    final google =
        uri != null &&
        (uri.host == 'google.com' || uri.host.endsWith('.google.com')) &&
        uri.path == '/search';
    _googleQuery = google ? uri.queryParameters['q'] : null;
    _suggestAlternative = false;
    if (_googleQuery?.isNotEmpty != true) return;
    _searchTimeout = Timer(const Duration(seconds: 12), () {
      if (mounted && !_closing && !_minimized && !_stopped && _isLoading) {
        setState(() => _suggestAlternative = true);
      }
    });
  }

  void _showLoadError(String error) {
    if (!mounted || _closing || _minimized || _stopped) return;
    _searchTimeout?.cancel();
    _invalidatePreview(navigation: true);
    setState(() {
      _loadError = error;
      _isLoading = false;
      _historyStateSettled = true;
      _suggestAlternative = _googleQuery?.isNotEmpty == true;
    });
  }

  void _searchWithBingOnce() {
    final query = _googleQuery;
    if (query == null || query.isEmpty) return;
    _navigateToUrl(BrowserSearchEngine.bing.search(query).toString());
  }

  Widget _buildSearchFallback() => FluxSurface(
    key: const ValueKey('browser-slow-search'),
    color: FluxTheme.of(context).colorScheme.surfaceContainerLow,
    child: Align(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: browserAddressMaxWidth),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final message = Text(
                context.l10n.webview_googleSlow,
                style: FluxTheme.of(context).textTheme.bodySmall,
              );
              final action = FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: _searchWithBingOnce,
                child: Text(context.l10n.webview_tryBing),
              );
              final dismiss = FluxIconButton(
                label: context.l10n.common_close,
                onPressed: () => setState(() => _suggestAlternative = false),
                icon: AppIcon(AppIcons.close, size: 18),
              );
              final largeText = MediaQuery.textScalerOf(context).scale(14) > 18;
              if (constraints.maxWidth < (largeText ? 480 : 340)) {
                return Column(
                  children: [
                    Row(
                      children: [
                        Expanded(child: message),
                        dismiss,
                      ],
                    ),
                    Align(alignment: Alignment.centerRight, child: action),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: message),
                  action,
                  dismiss,
                ],
              );
            },
          ),
        ),
      ),
    ),
  );

  Widget _buildLoadError() {
    final alternative = _suggestAlternative && _googleQuery?.isNotEmpty == true;
    final l10n = context.l10n;
    return ColoredBox(
      key: const ValueKey('browser-load-error'),
      color: FluxTheme.of(context).colorScheme.surface,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(
                  AppIcons.wifiOff,
                  size: 48,
                  color: FluxTheme.of(context).colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: 20),
                Text(
                  alternative
                      ? l10n.webview_searchFailed
                      : l10n.webview_loadFailed,
                  style: FluxTheme.of(context).textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  alternative ? _googleQuery! : browserDisplayHost(_currentUrl),
                  style: FluxTheme.of(context).textTheme.bodyMedium,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 8),
                Text(
                  alternative
                      ? l10n.webview_googleUnavailable
                      : l10n.webview_checkConnection,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    if (alternative) ...[
                      FluxButton(
                        onPressed: _searchWithBingOnce,
                        icon: AppIcon(AppIcons.magnifier),
                        child: Text(l10n.webview_tryBing),
                      ),
                      FluxButton(
                        variant: FluxButtonVariant.outlined,
                        onPressed: _reloadOrStop,
                        icon: AppIcon(AppIcons.reload),
                        child: Text(l10n.common_retry),
                      ),
                    ] else
                      FluxButton(
                        onPressed: _reloadOrStop,
                        icon: AppIcon(AppIcons.reload),
                        child: Text(l10n.common_retry),
                      ),
                  ],
                ),
                FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: _beginAddressEditing,
                  child: Text(context.l10n.webview_editAddress),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _beginFind() {
    if (_showStart || _switchingPage || _overview) return;
    if (_currentUrl.isEmpty || _controller == null || _finding) return;
    if (_addressEditing) _endAddressEditing();
    setState(() {
      _finding = true;
      _matchCount = 0;
      _matchIndex = 0;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _finding) _findFocus.requestFocus();
    });
  }

  void _endFind() {
    _findDebounce?.cancel();
    _findFocus.unfocus();
    _findText.clear();
    if (mounted) {
      setState(() {
        _finding = false;
        _matchCount = 0;
      });
    }
    unawaited(_findController.clearMatches());
  }

  void _findChanged(String query) {
    _findDebounce?.cancel();
    setState(() {
      _matchCount = 0;
      _matchIndex = 0;
    });
    if (query.isEmpty) {
      unawaited(_findController.clearMatches());
      return;
    }
    _findDebounce = Timer(const Duration(milliseconds: 220), () {
      if (!mounted || !_finding) return;
      unawaited(_findController.findAll(find: query));
    });
  }

  Widget _buildFindBar() => FluxBarSurface(
    mode: FluxBarBackground.solid,
    color: FluxTheme.of(context).colorScheme.surface,
    child: SafeArea(
      top: false,
      bottom: !_desktop && useTabletBrowser(context),
      child: Align(
        alignment: Alignment.center,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 690),
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 4, 4),
            child: Row(
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, bounds) => InlineSearchBar.field(
                      context,
                      key: const ValueKey('browser-find-input'),
                      height: FluxTheme.of(context).density.minTarget,
                      showIcon: bounds.maxWidth >= 160,
                      controller: _findText,
                      focusNode: _findFocus,
                      hintText: context.l10n.webview_findInPage,
                      onChanged: _findChanged,
                      onSubmitted: (text) {
                        _findDebounce?.cancel();
                        if (text.isNotEmpty) {
                          unawaited(_findController.findAll(find: text));
                        }
                      },
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 76),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '${_matchCount == 0 ? 0 : _matchIndex + 1}/$_matchCount',
                      semanticsLabel: context.l10n.webview_findMatches(
                        _matchCount,
                      ),
                    ),
                  ),
                ),
                FluxIconButton(
                  label: context.l10n.webview_previousMatch,
                  onPressed: _matchCount == 0
                      ? null
                      : () => _findController.findNext(forward: false),
                  icon: AppIcon(AppIcons.chevronUp),
                ),
                FluxIconButton(
                  label: context.l10n.webview_nextMatch,
                  onPressed: _matchCount == 0
                      ? null
                      : () => _findController.findNext(),
                  icon: AppIcon(AppIcons.chevronDown),
                ),
                FluxIconButton(
                  label: context.l10n.common_close,
                  onPressed: _endFind,
                  icon: AppIcon(AppIcons.close),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Future<void> _sharePage() async {
    if (_currentUrl.isEmpty) return;
    final box = context.findRenderObject() as RenderBox?;
    try {
      await SharePlus.instance.share(
        ShareParams(
          text: _currentUrl,
          title: _currentTitle.isEmpty ? null : _currentTitle,
          sharePositionOrigin: box == null
              ? null
              : box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } catch (_) {
      if (mounted) ToastService.showError(context.l10n.webview_shareFailed);
    }
  }

  /// 允许 WebView 内部加载的 scheme。
  static const _allowedSchemes = {'http', 'https', 'about', 'data', 'blob'};

  /// 拦截 URL 加载：对非 HTTP(S) 的应用链接弹出确认对话框
  Future<NavigationActionPolicy> _shouldOverrideUrlLoading(
    WebViewController controller,
    NavigationAction navigationAction,
  ) async {
    final url = navigationAction.request.url;
    if (url == null) return NavigationActionPolicy.allow;

    final scheme = url.scheme.toLowerCase();

    // HTTP(S) 和内部 scheme 正常加载
    if (_allowedSchemes.contains(scheme)) {
      return NavigationActionPolicy.allow;
    }

    // javascript: 静默阻止
    if (scheme == 'javascript') {
      return NavigationActionPolicy.cancel;
    }

    // 应用自有 scheme 直接交给深链服务，避免授权回调被当成外部应用
    // 链接弹出确认框，或在 WebView 内导航失败。
    if (scheme == 'fluxdo' || scheme == 'discourse') {
      DeepLinkService.instance.handleUri(url);
      return NavigationActionPolicy.cancel;
    }

    // 其他 scheme（应用链接）：解析目标应用并弹出确认对话框
    final urlString = url.toString();
    if (!mounted) return NavigationActionPolicy.cancel;

    // 通过原生代码解析目标应用信息
    final appInfo = await AppLinkService.resolveAppLink(urlString);

    if (!mounted) return NavigationActionPolicy.cancel;

    final confirmed = await showAppLinkConfirmDialog(
      context,
      urlString,
      appName: appInfo.appName,
      appIcon: appInfo.appIcon,
    );

    if (confirmed == true) {
      final success = await AppLinkService.launchAppLink(urlString);
      if (!success && mounted) {
        ToastService.showError(S.current.webview_noAppForLink);
      }
    }

    // 无论用户选择如何，都不让 WebView 加载此 URL
    return NavigationActionPolicy.cancel;
  }

  void _handleMenuAction(String action) {
    switch (action) {
      case 'search_tabs':
        _searchTabs();
      case 'recent':
        _searchTabs(recentlyClosed: true);
      case 'return':
        _minimize();
      case 'back':
        _handleBackNavigation();
      case 'forward':
        _forward();
      case 'tabs':
        _showOverview();
      case 'home':
        _goHome();
        break;
      case 'close_all':
        _closeAllPages();
        break;
      case 'find':
        _beginFind();
        break;
      case 'share':
        _sharePage();
        break;
      case 'bookmarks':
        _showLibrary(history: false);
        break;
      case 'history':
        _showLibrary(history: true);
        break;
      case 'new_tab':
        _newPage();
        break;
      case 'reopen':
        _reopenTab();
        break;
      case 'close_tab':
        _closePage(_session);
        break;
      case 'toggle_bookmark':
        _toggleBookmark();
        break;
      case 'copy_url':
        _copyUrl();
        break;
      case 'open_external':
        _openInExternalBrowser();
        break;
    }
  }

  void _toggleBookmark() {
    if (_currentUrl.isEmpty) return;
    final added = ref
        .read(webBookmarkProvider.notifier)
        .toggle(_currentUrl, _currentTitle);
    ToastService.showSuccess(
      added
          ? S.current.webview_bookmarkAdded
          : S.current.webview_bookmarkRemoved,
    );
  }

  Future<void> _handleBackNavigation({bool leaveAtRoot = true}) async {
    if (!mounted || _closing || _switchingPage) return;
    if (_tabGesture) {
      await _settleTabDrag(commit: false);
      return;
    }
    if (_overview) {
      _backFromOverview();
      return;
    }
    if (_addressEditing || _searchPulling) {
      _backFromAddressEditing();
      return;
    }
    if (_startPage && _currentUrl.isNotEmpty) {
      if (_session.backedToStart) {
        if (leaveAtRoot) _closeBrowser();
      } else {
        _returnFromStart();
      }
      return;
    }
    final controller = _controller;
    final canGoBack = await controller?.canGoBack() ?? false;
    if (!mounted || _closing || _switchingPage) return;
    if (canGoBack) {
      await controller!.goBack();
      return;
    }
    if (_session.hasStartEntry) {
      setState(() => _startPage = true);
      _session.showingStartPage = true;
      _session.backedToStart = true;
      return;
    }
    if (leaveAtRoot && mounted) Navigator.of(context).pop();
  }

  Future<void> _copyUrl() async {
    if (_currentUrl.isNotEmpty) {
      await Clipboard.setData(ClipboardData(text: _currentUrl));
      if (mounted) {
        ToastService.showSuccess(S.current.common_linkCopied);
      }
    }
  }

  Future<void> _openInExternalBrowser() async {
    if (_currentUrl.isEmpty) return;

    try {
      final success = await launchInExternalBrowser(_currentUrl);
      if (!success && mounted) {
        ToastService.showError(S.current.webview_cannotOpenBrowser);
      }
    } catch (e) {
      if (mounted) {
        ToastService.showError(S.current.webview_openFailed(e.toString()));
      }
    }
  }
}
