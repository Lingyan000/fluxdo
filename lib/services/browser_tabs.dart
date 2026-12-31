import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'auth_session.dart';
import 'browser_safe_area.dart';
import 'browser_desktop_links.dart';

/// 一个网页拥有一个原生实例；路由只是临时挂载它的宿主。
class BrowserTabSession {
  BrowserTabSession({
    required this.url,
    this.title = '',
    this.injectCss,
    this.windowId,
    this.accountGeneration,
    Future<void> Function(WebViewKeepAlive)? release,
  }) : _release = release ?? WebViewPlatform.instance.release;

  var keepAlive = WebViewKeepAlive();
  final String? injectCss;
  late final desktopLinks = BrowserDesktopLinks();

  /// 网页请求的新窗口由原生引擎交接，可保留表单提交和 opener 关系。
  final int? windowId;

  /// 普通网页不绑定账号；带身份的小程序在账号变化时立即关闭。
  final int? accountGeneration;
  final Future<void> Function(WebViewKeepAlive) _release;
  String url;
  String title;
  bool pinned = false;
  Uint8List? _preview;
  bool _thumbnailOnly = false;

  /// 卡片可以继续使用同一网页上次成功的截图，覆盖原生画面时则必须匹配当前视口。
  Uint8List? get preview => _preview;
  Uint8List? get transitionPreview => _thumbnailOnly ? null : _preview;

  set preview(Uint8List? value) => _storePreview(value, thumbnailOnly: false);

  void retainThumbnail(Uint8List image) =>
      _storePreview(image, thumbnailOnly: true);

  void _storePreview(Uint8List? value, {required bool thumbnailOnly}) {
    _thumbnailOnly = thumbnailOnly;
    final previous = _preview;
    _preview = _closed ? null : value;
    releaseUnusedPreview(previous);
    if (_closed) releaseUnusedPreview(value);
  }

  /// 页面和收起后的标签会共用同一张预览。只移除已不再保留的那张图，
  /// 仍在显示它的转场由 Flutter 在最后一个监听者离开时释放。
  void releaseUnusedPreview(Uint8List? bytes) {
    if (bytes == null || identical(bytes, _preview)) return;
    final cache = PaintingBinding.instance.imageCache;
    if (cache.evict(MemoryImage(bytes), includeLive: false)) {
      // ImageCache 在帧末释放解码资源，撤销超时后可能没有其他绘制请求。
      SchedulerBinding.instance.ensureVisualUpdate();
    }
  }

  /// 最近一次网页上报的安全区声明；恢复时先按它布局，避免接回后跳动。
  BrowserPageSafeArea? safeArea;
  bool initialLoadRequested = false;

  /// 准备 Cookie 时可能切去别页，恢复后仍应打开用户最后提交的地址。
  String? pendingNavigation;

  /// 起始页覆盖在当前网页上方，返回时仍能接回原网页及其历史。
  bool showingStartPage = false;

  /// 从空白起始页出发的网页，可以后退到起始页，再前进接回原生历史。
  bool hasStartEntry = false;
  bool backedToStart = false;
  bool hasWebView = false;
  bool _closed = false;
  Completer<void>? _detached;
  Future<void>? _closing;

  bool get isClosed => _closed;
  bool get isStartPage => showingStartPage || (url.isEmpty && windowId == null);
  bool get supportsDragRestore => true;
  Future<void> get whenDetached => _detached?.future ?? Future.value();

  void attach() {
    if (_closed || _detached != null) {
      throw StateError('网页实例尚未卸载或已经关闭');
    }
    _detached = Completer<void>();
  }

  /// 从申请创建起就负责释放，退出页面时可能还没收到创建成功的回调。
  WebViewKeepAlive acquireWebView() {
    if (keepAlive.needsReload) initialLoadRequested = false;
    hasWebView = true;
    return keepAlive;
  }

  /// 必须在旧路由的 WebView 从组件树卸载之后调用。
  void detach() {
    _detached?.complete();
    _detached = null;
  }

  Future<void> close() {
    _closed = true;
    preview = null;
    return _closing ??= _closeAfterDetach();
  }

  Future<void> _closeAfterDetach() async {
    await whenDetached;
    await discardWebView();
  }

  /// 只在旧平台视图已经卸载后调用；重试引擎时不能重用旧原生实例。
  Future<void> discardWebView() async {
    if (hasWebView) {
      final token = keepAlive;
      hasWebView = false;
      initialLoadRequested = false;
      keepAlive = WebViewKeepAlive();
      try {
        await _release(token);
      } catch (error, stack) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stack,
            library: 'browser tabs',
            context: ErrorDescription('释放已关闭的浏览器页面'),
          ),
        );
      }
    }
  }
}

/// 网页按创建顺序排列。底部停靠栏另行保存已收起的网页和小程序。
class BrowserTabsController extends ChangeNotifier {
  BrowserTabsController() {
    AuthSession().generationChanges.addListener(_accountChanged);
  }

  void _accountChanged() {
    for (final tab in List<BrowserTabSession>.of(_tabs)) {
      if (tab.accountGeneration case final generation?) {
        if (!AuthSession().isValid(generation)) close(tab);
      }
    }
  }

  final List<BrowserTabSession> _tabs = [];
  final Map<BrowserTabSession, Object> _restoring = {};
  final List<BrowserTabSession> _browserPages = [];
  BrowserTabSession? _lastBrowserPage;
  final Map<BrowserTabSession, Timer> _recentlyClosed = {};
  final List<({BrowserTabSession page, int index})> _savedClosed = [];
  static const undoDuration = Duration(seconds: 5);
  bool _disposed = false;
  bool _openingBrowser = false;
  bool beginOpeningBrowser() {
    if (_disposed || _openingBrowser) return false;
    _openingBrowser = true;
    return true;
  }

  void finishOpeningBrowser() => _openingBrowser = false;
  List<BrowserTabSession> get tabs => List.unmodifiable(_tabs);
  int get minimizedBrowserPageCount =>
      _tabs.where(_browserPages.contains).length;
  List<BrowserTabSession> get browserPages => List.unmodifiable(
    _browserPages.where((page) => !_recentlyClosed.containsKey(page)),
  );
  BrowserTabSession? get lastBrowserPage =>
      _lastBrowserPage?.isClosed == false ? _lastBrowserPage : null;

  // 撤销时优先复用保活实例，超时后只按记录重新打开普通网页。
  List<BrowserTabSession> get closedBrowserPages => [
    for (final item in _savedClosed.reversed) item.page,
  ];

  void togglePinned(BrowserTabSession page) {
    if (!browserPages.contains(page)) return;
    _browserPages.remove(page);
    page.pinned = !page.pinned;
    _browserPages.insert(_pinnedCount, page);
    notifyListeners();
  }

  int get _pinnedCount => _browserPages.takeWhile((page) => page.pinned).length;

  void _insert(BrowserTabSession tab, BrowserTabSession? after) {
    final index = after == null ? -1 : _browserPages.indexOf(after);
    _browserPages.insert(
      index < 0
          ? _browserPages.length
          : (index + 1).clamp(_pinnedCount, _browserPages.length),
      tab,
    );
  }

  void registerBrowserPage(BrowserTabSession tab, {BrowserTabSession? after}) {
    if (_disposed || tab.isClosed) return;
    if (!_browserPages.contains(tab)) _insert(tab, after);
    _lastBrowserPage = tab;
  }

  /// 后台打开的普通链接只登记地址，选中时走正常的 Cookie 准备和原生加载。
  BrowserTabSession? openInBackground(
    Uri url, {
    BrowserTabSession? after,
    String title = '',
  }) {
    if (_disposed ||
        !(url.isScheme('https') || url.isScheme('http')) ||
        url.host.isEmpty) {
      return null;
    }
    final page = BrowserTabSession(url: url.toString(), title: title);
    _insert(page, after ?? _lastBrowserPage);
    _lastBrowserPage ??= page;
    minimize(page);
    return page;
  }

  void moveBrowserPage(BrowserTabSession page, BrowserTabSession target) {
    if (identical(page, target) ||
        page.pinned != target.pinned ||
        _recentlyClosed.containsKey(page) ||
        _recentlyClosed.containsKey(target)) {
      return;
    }
    final from = _browserPages.indexOf(page),
        to = _browserPages.indexOf(target);
    if (from < 0 || to < 0) return;
    _browserPages.removeAt(from);
    _browserPages.insert(to, page);
    notifyListeners();
  }

  void forgetBrowserPage(BrowserTabSession tab) {
    _restoring.remove(tab);
    _recentlyClosed.remove(tab)?.cancel();
    _browserPages.remove(tab);
    _tabs.remove(tab);
    if (_lastBrowserPage == tab) _lastBrowserPage = browserPages.lastOrNull;
  }

  /// 从历史开头另开网址时丢弃前进分支，标签仍在原位置。
  void replaceForwardBranch(
    BrowserTabSession previous,
    BrowserTabSession next,
  ) {
    final index = _browserPages.indexOf(previous);
    if (index < 0) return;
    next.pinned = previous.pinned;
    _browserPages[index] = next;
    _lastBrowserPage = next;
    unawaited(previous.close());
    notifyListeners();
  }

  /// 撤销窗口内保留实例，超时后仍等待视图真正卸载再释放。
  void closeBrowserPage(BrowserTabSession tab, {bool remember = false}) {
    if (!_browserPages.contains(tab) || _recentlyClosed.containsKey(tab)) {
      return;
    }
    _tabs.remove(tab);
    _restoring.remove(tab);
    if (remember && tab.accountGeneration == null && tab.injectCss == null) {
      // 连续关闭时，前面的标签在撤销期限内仍占原位，不能只数可见标签。
      _savedClosed.add((page: tab, index: _browserPages.indexOf(tab)));
      if (_savedClosed.length > 15) _savedClosed.removeAt(0);
    }
    // 在原位置保留到撤销期限；连续关闭多页后按任意顺序撤销，顺序都不变。
    _recentlyClosed[tab] = Timer(undoDuration, () {
      forgetBrowserPage(tab);
      unawaited(tab.close());
    });
    if (_lastBrowserPage == tab) _lastBrowserPage = browserPages.lastOrNull;
    notifyListeners();
  }

  bool undoCloseBrowserPage(BrowserTabSession tab) {
    final entry = _recentlyClosed.remove(tab);
    if (entry == null) return false;
    entry.cancel();
    if (_disposed || tab.isClosed) return false;
    _savedClosed.removeWhere((item) => item.page == tab);
    _tabs.add(tab);
    _lastBrowserPage ??= tab;
    notifyListeners();
    return true;
  }

  /// 同时移除尚在保活的关闭页，避免清空后仍能用快捷键恢复。
  void clearClosedBrowserPages() {
    if (_disposed || !canReopenBrowserPage) return;
    _savedClosed.clear();
    for (final tab in _recentlyClosed.keys.toList()) {
      forgetBrowserPage(tab);
      unawaited(tab.close());
    }
    notifyListeners();
  }

  bool get canReopenBrowserPage =>
      _recentlyClosed.isNotEmpty || _savedClosed.isNotEmpty;

  BrowserTabSession? reopenLastBrowserPage() {
    final live = _recentlyClosed.keys.lastOrNull;
    if (live != null && undoCloseBrowserPage(live)) return live;
    return _savedClosed.isEmpty
        ? null
        : reopenBrowserPage(_savedClosed.last.page);
  }

  BrowserTabSession? reopenBrowserPage(BrowserTabSession closed) {
    if (_disposed) return null;
    if (undoCloseBrowserPage(closed)) return closed;
    final index = _savedClosed.indexWhere((entry) => entry.page == closed);
    if (index < 0) return null;
    final saved = _savedClosed.removeAt(index);
    final page = BrowserTabSession(url: saved.page.url, title: saved.page.title)
      ..showingStartPage = saved.page.showingStartPage
      ..pinned = saved.page.pinned;
    final at = saved.index;
    final boundary = _pinnedCount;
    _browserPages.insert(
      page.pinned
          ? at.clamp(0, boundary)
          : at.clamp(boundary, _browserPages.length),
      page,
    );
    _lastBrowserPage ??= page;
    minimize(page);
    return page;
  }

  void minimize(BrowserTabSession tab) {
    if (_disposed) {
      unawaited(tab.close());
      return;
    }
    if (tab.isClosed ||
        _recentlyClosed.containsKey(tab) ||
        _tabs.contains(tab)) {
      return;
    }
    _tabs.add(tab);
    notifyListeners();
  }

  /// 快速连点只允许一次恢复，且不能与旧路由退场同时挂载。
  Future<BrowserTabSession?> take(BrowserTabSession tab) async {
    if (!_tabs.contains(tab) || _restoring.containsKey(tab)) return null;
    final request = Object();
    _restoring[tab] = request;
    try {
      await tab.whenDetached;
      if (_restoring[tab] != request || tab.isClosed || !_tabs.remove(tab)) {
        return null;
      }
      notifyListeners();
      return tab;
    } finally {
      if (_restoring[tab] == request) _restoring.remove(tab);
    }
  }

  void close(BrowserTabSession tab) {
    if (!_tabs.remove(tab)) return;
    forgetBrowserPage(tab);
    unawaited(tab.close());
    notifyListeners();
  }

  void closeAll() {
    final tabs = List<BrowserTabSession>.of(_tabs);
    _tabs.clear();
    for (final tab in tabs) {
      forgetBrowserPage(tab);
      unawaited(tab.close());
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    AuthSession().generationChanges.removeListener(_accountChanged);
    for (final entry in _recentlyClosed.values) {
      entry.cancel();
    }
    for (final tab in {..._tabs, ..._browserPages}) {
      unawaited(tab.close());
    }
    _tabs.clear();
    _browserPages.clear();
    _recentlyClosed.clear();
    _savedClosed.clear();
    _restoring.clear();
    super.dispose();
  }
}

final browserTabsProvider = Provider<BrowserTabsController>((ref) {
  final controller = BrowserTabsController();
  ref.onDispose(controller.dispose);
  return controller;
});
