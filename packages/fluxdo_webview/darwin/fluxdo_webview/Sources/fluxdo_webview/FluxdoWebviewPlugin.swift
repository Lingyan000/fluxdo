import WebKit

#if os(iOS)
  @preconcurrency import Flutter
  import UIKit
#else
  @preconcurrency import FlutterMacOS
  import AppKit
#endif

typealias Args = [String: Any]

extension Dictionary where Key == String, Value == Any {
  func flag(_ key: String) -> Bool { self[key] as? Bool == true }
  func string(_ key: String) -> String { self[key] as? String ?? "" }
}

func failure(_ description: String) -> FlutterError {
  FlutterError(code: "webview", message: description, details: nil)
}

@MainActor
public final class FluxdoWebviewPlugin: NSObject {
  private static let name = "fluxdo/webview"
  private let messenger: FlutterBinaryMessenger
  private var pages: [Int: BrowserPage] = [:]
  private var windows: [Int: PendingWindow] = [:]
  private var nextWindow = 0
  let storage = WebsiteData()

  private init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
  }

  // Flutter 生成的注册函数没有主线程标注，注册本身在平台主线程同步完成。
  public nonisolated static func register(with registrar: FlutterPluginRegistrar) {
    MainActor.assumeIsolated {
      #if os(iOS)
        let messenger = registrar.messenger()
      #else
        let messenger = registrar.messenger
      #endif
      let plugin = FluxdoWebviewPlugin(messenger: messenger)
      registrar.register(plugin, withId: name)
      registrar.addMethodCallDelegate(
        plugin, channel: FlutterMethodChannel(name: name, binaryMessenger: messenger))
      registrar.publish(plugin)
    }
  }

  public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    for page in pages.values { page.close() }
    pages.removeAll()
    for window in windows.values { window.cancel() }
    windows.removeAll()
  }

  deinit {
    // macOS 的注册器没有 iOS 的 detach 回调。引擎先退出时也要结束 WebKit 的决策。
    let remaining = Array(pages.values)
    let pending = Array(windows.values)
    DispatchQueue.main.async {
      for page in remaining { page.close() }
      for window in pending { window.cancel() }
    }
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "create":
      guard let args = call.arguments as? Args, let id = args["id"] as? Int, pages[id] == nil else {
        return result(failure("网页编号无效或已存在"))
      }
      let window = (args["windowId"] as? Int).flatMap { windows.removeValue(forKey: $0) }
      if args["windowId"] is Int && window == nil { return result(failure("弹窗已关闭")) }
      let channel = FlutterMethodChannel(name: "\(Self.name)/\(id)", binaryMessenger: messenger)
      let page = BrowserPage(plugin: self, id: id, channel: channel, args: args, window: window)
      pages[id] = page
      page.prepare { result(0) }
    case "close":
      if let id = call.arguments as? Int {
        pages.removeValue(forKey: id)?.close()
        for (key, window) in windows where window.parent == id { discard(key) }
      }
      result(nil)
    default:
      storage.handle(call, pages: pages.values, result: result)
    }
  }

  func open(
    _ configuration: WKWebViewConfiguration, from parent: BrowserPage, action: WKNavigationAction
  ) -> WKWebView {
    nextWindow += 1
    let id = nextWindow
    let pending = PendingWindow(parent: parent.id, configuration: configuration)
    windows[id] = pending
    parent.decide(
      "popup",
      [
        "windowId": id, "url": action.request.url?.absoluteString ?? "",
        "gesture": action.navigationType == .linkActivated,
      ]
    ) { [weak self] opened in
      if opened as? Bool != true { self?.discard(id) }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.discard(id) }
    return pending.view
  }

  private func discard(_ id: Int) {
    windows.removeValue(forKey: id)?.cancel()
  }

  // 平台视图只负责挂载。重挂时换一个容器，旧容器释放不会连带销毁新页面。
  #if os(iOS)
    public func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
      FlutterStandardMessageCodec.sharedInstance()
    }

    public func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?)
      -> FlutterPlatformView
    {
      let host = PageHost(frame: frame)
      if let id = args as? Int, let page = pages[id] {
        let view = page.view
        view.frame = host.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(view)
      }
      return host
    }
  #else
    public func createArgsCodec() -> (FlutterMessageCodec & NSObjectProtocol)? {
      FlutterStandardMessageCodec.sharedInstance()
    }

    public func create(withViewIdentifier viewId: Int64, arguments args: Any?) -> NSView {
      let host = NSView(frame: .zero)
      if let id = args as? Int, let page = pages[id] {
        let view = page.view
        view.detachFromHost()
        view.frame = host.bounds
        view.autoresizingMask = [.width, .height]
        host.addSubview(view)
      }
      return host
    }
  #endif
}

// Flutter 的 Objective-C 协议未标注执行线程。Swift 6.2 起可为协议实现声明主线程隔离。
#if compiler(>=6.2)
  extension FluxdoWebviewPlugin: @MainActor FlutterPlugin, @MainActor FlutterPlatformViewFactory {}
#else
  extension FluxdoWebviewPlugin: FlutterPlugin, FlutterPlatformViewFactory {}
#endif

#if os(iOS)
  private final class PageHost: UIView, FlutterPlatformView {
    func view() -> UIView { self }
  }
#endif

/// WebKit 同步索要子窗口。等 Dart 挂好事件、脚本和页面后再放行第一条导航。
@MainActor
final class PendingWindow: NSObject, WKNavigationDelegate {
  let parent: Int
  let view: WKWebView
  private var pending: (@MainActor (WKNavigationActionPolicy) -> Void)?

  init(parent: Int, configuration: WKWebViewConfiguration) {
    self.parent = parent
    configuration.userContentController = WKUserContentController()
    view = WKWebView(frame: .zero, configuration: configuration)
    super.init()
    view.navigationDelegate = self
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    pending?(.cancel)
    pending = decisionHandler
  }

  func adopt(_ page: BrowserPage) {
    view.navigationDelegate = page
    finish(.allow)
  }

  func cancel() {
    view.navigationDelegate = nil
    finish(.cancel)
    view.stopLoading()
  }

  private func finish(_ policy: WKNavigationActionPolicy) {
    let decision = pending
    pending = nil
    decision?(policy)
  }
}
