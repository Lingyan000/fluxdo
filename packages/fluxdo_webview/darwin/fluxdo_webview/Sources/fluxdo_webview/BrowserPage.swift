import WebKit

#if os(iOS)
  @preconcurrency import Flutter
  import UIKit
#else
  @preconcurrency import FlutterMacOS
  import AppKit
#endif

@MainActor
final class BrowserPage: NSObject {
  weak var plugin: FluxdoWebviewPlugin?
  let id: Int
  let options: Args
  let view: WKWebView
  let channel: FlutterMethodChannel
  private(set) var closed = false
  var cancelPanel: (@MainActor () -> Void)?
  private var window: PendingWindow?
  private var observations: [NSKeyValueObservation] = []
  private var nextDecision = 0
  private var replies: [Int: (Any?) -> Void] = [:]
  private var term = ""
  private var matchIndex = 0
  private var matchCount = 0

  init(
    plugin: FluxdoWebviewPlugin, id: Int, channel: FlutterMethodChannel,
    args: Args, window: PendingWindow?
  ) {
    self.plugin = plugin
    self.id = id
    self.channel = channel
    self.window = window
    let options = args["options"] as? Args ?? [:]
    self.options = options
    if let window {
      view = window.view
    } else {
      let config = WKWebViewConfiguration()
      config.websiteDataStore = plugin.storage.dataStore(privateMode: options.flag("incognito"))
      config.defaultWebpagePreferences.allowsContentJavaScript = options.flag("javascript")
      config.preferences.javaScriptCanOpenWindowsAutomatically = options.flag("scriptWindows")
      if #available(iOS 15.4, macOS 12.3, *) {
        config.preferences.isElementFullscreenEnabled = options.flag("elementFullscreen")
      }
      config.mediaTypesRequiringUserActionForPlayback = options.flag("mediaGesture") ? .all : []
      #if os(iOS)
        config.allowsInlineMediaPlayback = options.flag("inlineMedia")
      #endif
      let frame = args.flag("headless") ? CGRect(x: 0, y: 0, width: 1024, height: 768) : .zero
      view = WKWebView(frame: frame, configuration: config)
    }
    super.init()
    if #available(iOS 16.4, macOS 13.3, *) { view.isInspectable = options.flag("inspectable") }
    view.customUserAgent = options["userAgent"] as? String
    if window == nil { view.navigationDelegate = self }
    view.uiDelegate = self
    if options.flag("transparent") { view.underPageBackgroundColor = .clear }
    #if os(iOS)
      view.allowsBackForwardNavigationGestures = options.flag("navigationGestures")
      let scroll = view.scrollView
      if options.flag("transparent") {
        view.isOpaque = false
        view.backgroundColor = .clear
        scroll.backgroundColor = .clear
      }
      scroll.showsHorizontalScrollIndicator = options.flag("scrollbarX")
      scroll.showsVerticalScrollIndicator = options.flag("scrollbarY")
      scroll.isScrollEnabled = !(options.flag("lockX") && options.flag("lockY"))
      scroll.bounces = !options.flag("noOverscroll")
      scroll.pinchGestureRecognizer?.isEnabled = options.flag("zoom")
      if !options.flag("automaticInsets") { scroll.contentInsetAdjustmentBehavior = .never }
    #else
      view.allowsMagnification = options.flag("zoom")
    #endif
    let content = view.configuration.userContentController
    if options.flag("javascript") {
      content.addScriptMessageHandler(ScriptHandler(self), contentWorld: .page, name: "fluxdo")
    }
    for script in args["scripts"] as? [Args] ?? [] {
      content.addUserScript(
        WKUserScript(
          source: script.string("source"),
          injectionTime: script.flag("start") ? .atDocumentStart : .atDocumentEnd,
          forMainFrameOnly: script.flag("main")))
    }
    // KVO 的闭包没有主线程标注。同步转发 WebKit 通知，保持和导航回调的原始顺序。
    observations = [
      view.observe(\.estimatedProgress) { [weak self] view, _ in
        MainActor.assumeIsolated { self?.emit("progress", Int(view.estimatedProgress * 100)) }
      },
      view.observe(\.title) { [weak self] view, _ in
        MainActor.assumeIsolated { self?.emit("title", view.title) }
      },
      view.observe(\.url) { [weak self] view, _ in
        MainActor.assumeIsolated {
          if let url = view.url { self?.emit("history", ["url": url.absoluteString]) }
        }
      },
    ]
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self, !self.closed else { return result(nil) }
      self.handle(call, result: result)
    }
  }

  func prepare(_ ready: @escaping () -> Void) {
    guard options.flag("shareCookies"), view.configuration.websiteDataStore.isPersistent,
      let storage = plugin?.storage
    else { return ready() }
    storage.prime(completion: ready)
  }

  func emit(_ event: String, _ value: Any? = nil) {
    if !closed { channel.invokeMethod(event, arguments: value) }
  }

  // 离开页面时让所有仍在等待的 WebKit 决策立即结束。通道只保留标识，不保留网页。
  func decide(_ event: String, _ args: Args, completion: @escaping (Any?) -> Void) {
    guard !closed else { return completion(nil) }
    nextDecision += 1
    let id = nextDecision
    replies[id] = completion
    channel.invokeMethod(event, arguments: args) { [weak self] value in
      self?.replies.removeValue(forKey: id)?(value)
    }
    if event != "message" {
      DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
        self?.replies.removeValue(forKey: id)?(nil)
      }
    }
  }

  func close() {
    guard !closed else { return }
    closed = true
    channel.setMethodCallHandler(nil)
    for item in observations { item.invalidate() }
    observations.removeAll()
    view.navigationDelegate = nil
    view.uiDelegate = nil
    cancelPanel?()
    let content = view.configuration.userContentController
    content.removeAllScriptMessageHandlers()
    content.removeAllUserScripts()
    window?.cancel()
    window = nil
    let pending = replies
    replies.removeAll()
    for reply in pending.values { reply(nil) }
    view.stopLoading()
    view.detachFromHost()
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arg = call.arguments
    let args = arg as? Args ?? [:]
    switch call.method {
    case "active":
      if arg as? Bool == false {
        view.detachFromHost()
        cancelPanel?()
      }
    case "adopt":
      guard let window else { return result(failure("弹窗已关闭")) }
      window.adopt(self)
      self.window = nil
    case "userAgent":
      if let agent = view.customUserAgent { return result(agent) }
      return view.evaluateJavaScript("navigator.userAgent") { value, _ in result(value as? String) }
    case "progress": return result(Int(view.estimatedProgress * 100))
    case "title": return result(view.title)
    case "url": return result(view.url?.absoluteString)
    case "canBack": return result(view.canGoBack)
    case "canForward": return result(view.canGoForward)
    case "back": view.goBack()
    case "forward": view.goForward()
    case "navigationHistory":
      let history = view.backForwardList
      let forward = arg as? Bool == true
      let count = forward ? history.forwardList.count : history.backList.count
      let entries = (0..<count).compactMap { index -> [String: Any]? in
        let offset = (index + 1) * (forward ? 1 : -1)
        guard let item = history.item(at: offset) else { return nil }
        return ["offset": offset, "url": item.url.absoluteString, "title": item.title ?? ""]
      }
      return result(entries)
    case "goToHistoryEntry":
      guard let offset = args["offset"] as? Int, offset != 0,
        let item = view.backForwardList.item(at: offset),
        item.url.absoluteString == args.string("url")
      else { return result(false) }
      return result(view.go(to: item) != nil)
    case "stop": view.stopLoading()
    case "reload": view.reload()
    case "suspendMedia":
      view.setAllMediaPlaybackSuspended(arg as? Bool == true, completionHandler: nil)
    case "loadUrl":
      guard let url = URL(string: args.string("url")) else { return result(failure("无效的网址")) }
      var request = URLRequest(url: url)
      if !options.flag("cache") {
        request.cachePolicy = .reloadIgnoringLocalCacheData
      } else if options.flag("preferCache") {
        request.cachePolicy = .returnCacheDataElseLoad
      }
      request.allHTTPHeaderFields = args["headers"] as? [String: String]
      request.httpBody = (args["body"] as? FlutterStandardTypedData)?.data
      request.httpMethod = args["method"] as? String ?? (request.httpBody == nil ? "GET" : "POST")
      view.load(request)
    case "loadData":
      let base = (args["baseUrl"] as? String).flatMap { URL(string: $0) }
      let html = args.string("data")
      if args.string("mimeType") == "text/html" {
        view.loadHTMLString(html, baseURL: base)
      } else if let base = base ?? URL(string: "about:blank") {
        view.load(
          Data(html.utf8), mimeType: args.string("mimeType"),
          characterEncodingName: args.string("encoding"), baseURL: base)
      }
    case "eval":
      return view.evaluateJavaScript(arg as? String ?? "") { value, _ in
        guard let value,
          let data = try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
        else { return result(nil) }
        result(String(data: data, encoding: .utf8))
      }
    case "screenshot": return capture(args, result: result)
    case "find": search(arg as? String ?? "")
    case "findNext": search(term, forward: arg as? Bool ?? true)
    case "clearFind": search("")
    default: return result(FlutterMethodNotImplemented)
    }
    result(nil)
  }

  private func capture(_ args: Args, result: @escaping FlutterResult) {
    let config = WKSnapshotConfiguration()
    if let width = args["width"] as? Double, let height = args["height"] as? Double {
      config.rect = CGRect(
        x: args["x"] as? Double ?? 0, y: args["y"] as? Double ?? 0,
        width: width, height: height
      ).intersection(view.bounds)
      if config.rect.isEmpty { return result(nil) }
    }
    config.snapshotWidth = args["snapshotWidth"] as? NSNumber
    let jpeg = args.flag("jpeg")
    let quality = CGFloat(args["quality"] as? Int ?? 90) / 100
    view.takeSnapshot(with: config) { image, _ in
      #if os(iOS)
        let data = jpeg ? image?.jpegData(compressionQuality: quality) : image?.pngData()
      #else
        guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
          return result(nil)
        }
        let data = NSBitmapImageRep(cgImage: cg).representation(
          using: jpeg ? .jpeg : .png,
          properties: jpeg ? [.compressionFactor: quality] : [:])
      #endif
      result(data.map { FlutterStandardTypedData(bytes: $0) })
    }
  }

  private func search(_ text: String, forward: Bool? = nil) {
    term = text
    let config = WKFindConfiguration()
    config.backwards = forward == false
    config.wraps = true
    view.find(text, configuration: config) { [weak self] found in
      guard let self, self.term == text, !self.closed else { return }
      if !found.matchFound || text.isEmpty { return self.reportMatch(0, count: 0) }
      if let forward, self.matchCount > 0 {
        let count = self.matchCount
        return self.reportMatch(
          (self.matchIndex + (forward ? 1 : -1) + count) % count, count: count)
      }
      // WKFindResult 只告知是否命中。计数不修改网页节点，选区和滚动交给 WebKit。
      self.view.callAsyncJavaScript(
        "return (document.body?.innerText || '').toLowerCase().split(q.toLowerCase()).length - 1",
        arguments: ["q": text], in: nil, in: .defaultClient
      ) { [weak self] value in
        guard let self, self.term == text else { return }
        self.reportMatch(0, count: max(1, (try? value.get()) as? Int ?? 0))
      }
    }
  }

  private func reportMatch(_ index: Int, count: Int) {
    matchIndex = index
    matchCount = count
    emit("found", ["index": index, "count": count, "done": true] as Args)
  }
}

extension WKWebView {
  func detachFromHost() {
    #if os(macOS)
      // 直接移除仍有键盘焦点的网页时，AppKit 的焦点环可能一直持有它。
      if let window, let focused = window.firstResponder as? NSView,
        focused === self || focused.isDescendant(of: self)
      {
        window.makeFirstResponder(nil)
      }
    #endif
    removeFromSuperview()
  }
}

// WKUserContentController 强持有消息处理器，不能直接把页面注册给它。
@MainActor
private final class ScriptHandler: NSObject, WKScriptMessageHandlerWithReply {
  weak var page: BrowserPage?
  init(_ page: BrowserPage) { self.page = page }

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
    replyHandler: @escaping @MainActor (Any?, String?) -> Void
  ) {
    guard let page, let body = message.body as? String else { return replyHandler(nil, "closed") }
    let frame = message.frameInfo
    let origin = frame.securityOrigin
    let port = origin.port > 0 ? ":\(origin.port)" : ""
    let authority = origin.host.isEmpty ? "null" : "\(origin.protocol)://\(origin.host)\(port)"
    page.decide(
      "message",
      [
        "body": body, "main": frame.isMainFrame, "origin": authority,
        "url": frame.request.url?.absoluteString ?? "",
      ]
    ) { answer in replyHandler(answer as? String, nil) }
  }
}
