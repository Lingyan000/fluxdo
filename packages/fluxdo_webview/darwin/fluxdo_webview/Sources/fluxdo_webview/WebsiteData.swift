import Network
import Security
import WebKit

#if os(iOS)
  @preconcurrency import Flutter
  import UIKit
#else
  @preconcurrency import FlutterMacOS
  import AppKit
#endif

/// 普通页面共用 WebKit 的默认存储，私密实例只继承代理配置。
@MainActor
final class WebsiteData {
  private let store = WKWebsiteDataStore.default()
  private(set) var certificate: SecCertificate?
  private var defaultAgent: String?
  private var agentProbe: WKWebView?
  private var agentReplies: [FlutterResult] = []

  func dataStore(privateMode: Bool) -> WKWebsiteDataStore {
    guard privateMode else { return store }
    let isolated = WKWebsiteDataStore.nonPersistent()
    if #available(iOS 17, macOS 14, *) {
      isolated.proxyConfigurations = store.proxyConfigurations
    }
    return isolated
  }

  func handle(
    _ call: FlutterMethodCall, pages: Dictionary<Int, BrowserPage>.Values,
    result: @escaping FlutterResult
  ) {
    let args = call.arguments as? Args ?? [:]
    switch call.method {
    case "cookies", "setCookie", "deleteCookie", "clearCookies":
      cookies(call.method, args: args, result: result)
    case "userAgent":
      if let defaultAgent { return result(defaultAgent) }
      agentReplies.append(result)
      guard agentProbe == nil else { return }
      let view = WKWebView(frame: .zero)
      agentProbe = view
      view.evaluateJavaScript("navigator.userAgent") { [weak self, weak view] value, _ in
        self?.finishAgentProbe(view, value as? String)
      }
      // WKWebView 卡住时 Dart 超时并不会释放原生探针。
      DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, weak view] in
        self?.finishAgentProbe(view, nil)
      }
    case "proxyCertificate":
      let pem = call.arguments as? String
      certificate = pem?.components(separatedBy: .newlines)
        .filter { !$0.hasPrefix("-----") }.joined()
        .data(using: .ascii).flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
        .flatMap { SecCertificateCreateWithData(nil, $0 as CFData) }
      result(pem == nil || certificate != nil)
    case "supports":
      if #available(iOS 17, macOS 14, *) {
        result((call.arguments as? String) == "proxyOverride")
      } else {
        result(false)
      }
    case "proxy":
      guard #available(iOS 17, macOS 14, *) else {
        return result(failure("当前系统不支持 WebKit 代理"))
      }
      let rules = args["rules"] as? [Args] ?? []
      var configurations: [ProxyConfiguration] = []
      for rule in rules {
        guard let url = URL(string: rule.string("url")), let host = url.host,
          let rawPort = UInt16(exactly: url.port ?? 80),
          let port = NWEndpoint.Port(rawValue: rawPort)
        else { return result(failure("无效的网页代理地址")) }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: port)
        var proxy = ProxyConfiguration(
          httpCONNECTProxy: endpoint, tlsOptions: url.scheme == "https" ? .init() : nil)
        proxy.matchDomains = rule["domains"] as? [String] ?? []
        proxy.excludedDomains = args["bypass"] as? [String] ?? []
        configurations.append(proxy)
      }
      store.proxyConfigurations = configurations
      for page in pages {
        let data = page.view.configuration.websiteDataStore
        if !data.isPersistent { data.proxyConfigurations = configurations }
      }
      result(nil)
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func finishAgentProbe(_ view: WKWebView?, _ value: String?) {
    guard let view, view === agentProbe else { return }
    agentProbe = nil
    defaultAgent = value
    view.stopLoading()
    let replies = agentReplies
    agentReplies.removeAll()
    for reply in replies { reply(value) }
  }

  // 只补充 WebKit 中缺少的 Cookie，避免共享存储中的旧值覆盖刚更新的登录态。
  func prime(completion: @escaping () -> Void) {
    guard let shared = HTTPCookieStorage.shared.cookies, !shared.isEmpty else {
      return completion()
    }
    let jar = store.httpCookieStore
    jar.getAllCookies { cookies in
      let existing = Set(cookies.map(Self.key))
      let group = DispatchGroup()
      for cookie in shared where !existing.contains(Self.key(cookie)) {
        group.enter()
        jar.setCookie(cookie) { group.leave() }
      }
      group.notify(queue: .main, execute: completion)
    }
  }

  private static func key(_ cookie: HTTPCookie) -> [String] {
    [cookie.domain, cookie.path, cookie.name]
  }

  private static func matches(_ cookie: HTTPCookie, url: URL) -> Bool {
    guard let host = url.host?.lowercased(), !cookie.isSecure || url.scheme == "https" else {
      return false
    }
    let domain = cookie.domain.lowercased()
    let path = url.path.isEmpty ? "/" : url.path
    let pathMatch =
      path == cookie.path
      || path.hasPrefix(cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/")
    if domain.hasPrefix(".") {
      return pathMatch && (host == String(domain.dropFirst()) || host.hasSuffix(domain))
    }
    return pathMatch && host == domain
  }

  private static func encode(_ cookie: HTTPCookie) -> Args {
    var data: Args = [
      "name": cookie.name, "value": cookie.value, "domain": cookie.domain,
      "path": cookie.path, "isSecure": cookie.isSecure, "isHttpOnly": cookie.isHTTPOnly,
    ]
    if let expiry = cookie.expiresDate, !cookie.isSessionOnly {
      data["expiresMillis"] = Int64(expiry.timeIntervalSince1970 * 1000)
    }
    data["sameSite"] = cookie.sameSitePolicy?.rawValue
    return data
  }

  private func cookies(_ method: String, args: Args, result: @escaping FlutterResult) {
    let jar = store.httpCookieStore
    let url = (args["url"] as? String).flatMap { URL(string: $0) }
    let name = args.string("name")
    let domain = args["domain"] as? String ?? args.string("host")
    let path = args.string("path")
    if method == "setCookie" {
      var fields: [HTTPCookiePropertyKey: Any] = [
        .name: name, .value: args.string("value"), .path: path, .domain: domain,
      ]
      if let url { fields[.originURL] = url }
      if args.flag("isSecure") { fields[.secure] = "TRUE" }
      if args.flag("isHttpOnly") { fields[.init("HttpOnly")] = "YES" }
      if let value = args["sameSite"] as? String { fields[.sameSitePolicy] = value.lowercased() }
      if let ms = args["expiresMillis"] as? NSNumber {
        fields[.expires] = Date(timeIntervalSince1970: ms.doubleValue / 1000)
      }
      guard let cookie = HTTPCookie(properties: fields) else { return result(false) }
      jar.setCookie(cookie) { result(true) }
      return
    }
    jar.getAllCookies { cookies in
      if method == "cookies" {
        return result(
          cookies.compactMap { cookie -> Args? in
            if let url, !Self.matches(cookie, url: url) { return nil }
            return Self.encode(cookie)
          })
      }
      func remove(_ cookie: HTTPCookie) -> Bool {
        method == "clearCookies"
          || (cookie.name == name && cookie.domain == domain && cookie.path == path)
      }
      let shared = HTTPCookieStorage.shared
      for cookie in shared.cookies ?? [] where remove(cookie) { shared.deleteCookie(cookie) }
      let group = DispatchGroup()
      for cookie in cookies where remove(cookie) {
        group.enter()
        jar.delete(cookie) { group.leave() }
      }
      group.notify(queue: .main) { result(true) }
    }
  }
}
