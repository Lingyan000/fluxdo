import Flutter
import SafariServices
import UIKit
import WebKit
import workmanager_apple

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  // 窗口由 UIScene 持有，不能再从 AppDelegate.window 获取界面。
  private weak var flutterViewController: FlutterViewController?

  override func application(
    _ application: UIApplication, open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if PluginFileHandler.shared.open(url) { return true }
    return super.application(application, open: url, options: options)
  }

  override func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                   options: UIScene.ConnectionOptions) -> UISceneConfiguration {
    if options.userActivities.contains(where: { $0.activityType == MiniAppScenes.kind }) {
      let cfg = UISceneConfiguration(name: "MiniApp", sessionRole: session.role)
      cfg.delegateClass = MiniAppSceneDelegate.self
      cfg.storyboard = nil
      return cfg
    }
    return UISceneConfiguration(name: "flutter", sessionRole: session.role)
  }

  override func application(
    _ application: UIApplication,
    didDiscardSceneSessions sceneSessions: Set<UISceneSession>
  ) {
    // FlutterAppDelegate 父类未实现该 selector，绝不调用 super。
    MiniAppScenes.shared.didDiscardSceneSessions(sceneSessions)
  }

  func connectFlutterViewController(_ controller: FlutterViewController) {
    flutterViewController = controller
    MiniAppScenes.shared.presenter = { [weak self] in self?.flutterViewController }
    PublicFileHandler.shared.attach(viewController: controller)
    LivePhotoHandler.shared.attach(viewController: controller)
  }
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // 注册 iOS 后台任务 handler（必须在 didFinishLaunchingWithOptions 返回前调用）
    WorkmanagerPlugin.registerPeriodicTask(withIdentifier: "com.fluxdo.notificationPoll")
    WorkmanagerPlugin.registerPeriodicTask(withIdentifier: "com.fluxdo.pluginRefresh", earliestBeginInSeconds: 900)
    WorkmanagerPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "FluxdoPluginFileHandler") {
      PluginFileHandler.shared.register(registrar: registrar)
    } else {
      PluginFileHandler.shared.register(messenger: engineBridge.applicationRegistrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "FluxdoLivePhotoHandler") {
      LivePhotoHandler.shared.register(registrar: registrar)
    } else {
      LivePhotoHandler.shared.register(messenger: engineBridge.applicationRegistrar.messenger())
    }
    registerNativeChannels(messenger: engineBridge.applicationRegistrar.messenger())
  }

  private func registerNativeChannels(messenger: FlutterBinaryMessenger) {
    let systemInfoChannel = FlutterMethodChannel(
      name: "com.fluxdo/system_info", binaryMessenger: messenger
    )
    systemInfoChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "getSafariVersion": result(BrowserIdentity.safariVersion())
      case "getBrowserIdentity": result(BrowserIdentity.diagnostics())
      default: result(FlutterMethodNotImplemented)
      }
    }

    MiniAppScenes.shared.attach(messenger)
    PublicFileHandler.shared.register(messenger: messenger)
    // 媒体转码通道(音视频压缩到 4MB:AVAssetWriter 硬编,零依赖)
    MediaTranscodeHandler.shared.register(
      messenger: messenger
    )
    // Apple Vision 原生 OCR 通道（神经网络引擎加速，免模型下载）
    VisionOcrHandler.shared.register(
      messenger: messenger
    )
    // 注册代理 CA 证书 channel（原生层 SSL challenge 拦截）
    let proxyCertChannel = FlutterMethodChannel(
      name: "com.fluxdo/proxy_cert",
      binaryMessenger: messenger
    )
    proxyCertChannel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "setCaCertPem":
        guard let pem = call.arguments as? String else {
          result(false)
          return
        }
        DohProxyCertHandler.shared.setCaCertPem(pem)
        result(true)
      case "clear":
        DohProxyCertHandler.shared.clearCaCert()
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // 注册描述文件安装 channel
    let profileChannel = FlutterMethodChannel(
      name: "com.fluxdo/profile_install",
      binaryMessenger: messenger
    )
    profileChannel.setMethodCallHandler { [weak self] (call, result) in
      switch call.method {
      case "installProfile":
        guard let mobileconfig = call.arguments as? String else {
          result(FlutterError(code: "INVALID_ARGS", message: "Expected mobileconfig string", details: nil))
          return
        }
        self?.serveMobileconfigViaSafari(mobileconfig) { success in
          result(success)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // 注册浏览器 channel（应用链接解析与启动）
    let browserChannel = FlutterMethodChannel(
      name: "com.github.lingyan000.fluxdo/browser",
      binaryMessenger: messenger
    )
    browserChannel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "openNotificationSettings":
        let target: String
        if #available(iOS 16.0, *) {
          target = UIApplication.openNotificationSettingsURLString
        } else {
          target = UIApplication.openSettingsURLString
        }
        guard let url = URL(string: target) else { result(false); return }
        UIApplication.shared.open(url, options: [:]) { success in result(success) }
      case "resolveAppLink":
        // iOS 无法获取目标应用的名称和图标
        result(["canResolve": false, "appName": nil, "packageName": nil, "appIcon": nil])

      case "launchAppLink":
        guard let args = call.arguments as? [String: Any],
              let urlString = args["url"] as? String,
              let url = URL(string: urlString) else {
          result(false)
          return
        }
        UIApplication.shared.open(url, options: [:]) { success in
          result(success)
        }

      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let appIconChannel = FlutterMethodChannel(
      name: "com.github.lingyan000.fluxdo/app_icon",
      binaryMessenger: messenger
    )
    appIconChannel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "supportsAlternateIcons":
        if #available(iOS 10.3, *) {
          result(UIApplication.shared.supportsAlternateIcons)
        } else {
          result(false)
        }

      case "getAlternateIconName":
        if #available(iOS 10.3, *) {
          result(UIApplication.shared.alternateIconName)
        } else {
          result(nil)
        }

      case "setAlternateIcon":
        guard #available(iOS 10.3, *) else {
          result(FlutterError(code: "UNAVAILABLE", message: "Alternate icons require iOS 10.3+", details: nil))
          return
        }

        let args = call.arguments as? [String: Any]
        let iconName = args?["iconName"] as? String
        self.setAlternateIcon(iconName, result: result)

      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let channel = FlutterMethodChannel(
      name: "com.fluxdo/cookie_storage",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] (call, result) in
      switch call.method {
      case "setCookies":
        guard let args = call.arguments as? [[String: Any?]] else {
          result(FlutterError(code: "INVALID_ARGS", message: "Expected list of cookie maps", details: nil))
          return
        }
        self?.setCookiesToSharedStorage(args)
        result(true)
      case "clearCookies":
        let url = (call.arguments as? String) ?? ""
        self?.clearCookiesFromSharedStorage(url: url)
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }


    // Raw Set-Cookie 写入通道
    // 用 HTTPCookie.cookies(withResponseHeaderFields:for:) 从原始头构造 cookie
    // 保留 host-only 等完整语义
    let rawCookieChannel = FlutterMethodChannel(
      name: "com.fluxdo/raw_cookie",
      binaryMessenger: messenger
    )

    // Cookie store 变化观察通道 (Phase B)
    // 注册 WKHTTPCookieStoreObserver, WV 网络层等外部修改 cookie 时
    // 通知 Dart 端 sweep。internalWriteCount > 0 时 observer 忽略,
    // 避免我们自己 setCookie/delete 导致 sweep 循环。
    let cookieObserverChannel = FlutterMethodChannel(
      name: "com.fluxdo/cookie_observer",
      binaryMessenger: messenger
    )
    CookieStoreObserverHandler.shared.attach(channel: cookieObserverChannel)

    rawCookieChannel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "setRawCookie":
        guard let args = call.arguments as? [String: Any],
              let urlString = args["url"] as? String,
              let rawSetCookie = args["rawSetCookie"] as? String,
              let url = URL(string: urlString) else {
          result(false)
          return
        }
        let headers = ["Set-Cookie": rawSetCookie]
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
        guard let cookie = cookies.first else {
          result(false)
          return
        }
        let writeSharedStorage = args["writeSharedStorage"] as? Bool ?? true
        CookieStoreObserverHandler.shared.beginInternalWrite()
        let storage = HTTPCookieStorage.shared
        if writeSharedStorage {
          // 同时写入 HTTPCookieStorage.shared，配合 sharedCookiesEnabled
          // 确保 WKWebView 在创建时即可从 shared storage 读取到 cookie。
          storage.setCookie(cookie)
        } else {
          AppDelegate.deleteSharedCookieIOS(storage: storage, url: url, cookie: cookie)
        }
        let store = WKWebsiteDataStore.default().httpCookieStore
        store.setCookie(cookie) {
          CookieStoreObserverHandler.shared.endInternalWrite()
          result(true)
        }

      // v0.4.0 Cookie 引擎新增原语
      // 设计依据: docs/cookie-sync-design-v0.4.0.md §5.4

      case "clearSharedAuthCookieCopies":
        guard let args = call.arguments as? [String: Any],
              let urlString = args["url"] as? String,
              let url = URL(string: urlString),
              let names = args["names"] as? [String] else {
          result(FlutterError(code: "invalid_arguments", message: "Missing cookie scope", details: nil))
          return
        }
        let authNames = Set(names).intersection(["_t", "_forum_session"])
        let host = (url.host ?? "").lowercased()
        let storage = HTTPCookieStorage.shared
        for cookie in storage.cookies ?? [] where authNames.contains(cookie.name) {
          let domain = (cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain).lowercased()
          if host == domain || (cookie.domain.hasPrefix(".") && host.hasSuffix("." + domain)) {
            storage.deleteCookie(cookie)
          }
        }
        result(nil)

      case "nukeAllVariants":
        guard let args = call.arguments as? [String: Any],
              let urlString = args["url"] as? String,
              let name = args["name"] as? String,
              let pathCandidates = args["pathCandidates"] as? [String],
              let url = URL(string: urlString) else {
          result(0)
          return
        }
        let rawDomainCandidates = args["domainCandidates"] as? [Any] ?? []
        let domainCandidates: [String?] = rawDomainCandidates.map {
          $0 is NSNull ? nil : ($0 as? String)
        }
        AppDelegate.nukeAllVariantsIOS(
          url: url,
          name: name,
          domainCandidates: domainCandidates,
          pathCandidates: pathCandidates,
          result: result
        )

      case "deleteExactCookie":
        guard let args = call.arguments as? [String: Any],
              let urlString = args["url"] as? String,
              let name = args["name"] as? String,
              let path = args["path"] as? String,
              let url = URL(string: urlString) else {
          result(false)
          return
        }
        let domain = args["domain"] as? String
        AppDelegate.deleteExactCookieIOS(
          url: url,
          name: name,
          domain: domain,
          path: path,
          result: result
        )

      case "getAllCookieInfos":
        guard let args = call.arguments as? [String: Any],
              let urlString = args["url"] as? String,
              let url = URL(string: urlString) else {
          result([])
          return
        }
        AppDelegate.getAllCookieInfosIOS(url: url, result: result)

      case "countCookiesByName":
        guard let args = call.arguments as? [String: Any],
              let urlString = args["url"] as? String,
              let name = args["name"] as? String,
              let url = URL(string: urlString) else {
          result(0)
          return
        }
        AppDelegate.countCookiesByNameIOS(url: url, name: name, result: result)

      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func isRequestedIconApplied(_ iconName: String?) -> Bool {
    if #available(iOS 10.3, *) {
      return UIApplication.shared.alternateIconName == iconName
    }
    return iconName == nil
  }

  private func makeAlternateIconError(
    message: String,
    application: UIApplication,
    iconName: String?,
    error: NSError? = nil
  ) -> FlutterError {
    var details: [String: Any] = [
      "applicationState": application.applicationState.rawValue,
      "currentIconName": application.alternateIconName as Any,
      "requestedIconName": iconName as Any,
      "systemVersion": UIDevice.current.systemVersion,
      "isSimulator": {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
      }(),
    ]

    if let error {
      details["domain"] = error.domain
      details["code"] = error.code
      details["userInfo"] = error.userInfo
    }

    return FlutterError(
      code: "SET_ICON_FAILED",
      message: message,
      details: details
    )
  }

  private func setAlternateIcon(_ iconName: String?, result: @escaping FlutterResult) {
    if #available(iOS 10.3, *) {
      let application = UIApplication.shared

      guard application.supportsAlternateIcons else {
        result(
          FlutterError(
            code: "UNSUPPORTED",
            message: "Alternate icons are not supported on this device.",
            details: [
              "applicationState": application.applicationState.rawValue,
              "currentIconName": application.alternateIconName as Any,
              "requestedIconName": iconName as Any,
            ]
          )
        )
        return
      }

      if isRequestedIconApplied(iconName) {
        result(application.alternateIconName)
        return
      }

      DispatchQueue.main.async {
        application.setAlternateIconName(iconName) { [weak self] error in
          guard let self else { return }

          if let error = error as NSError? {
            if self.isRequestedIconApplied(iconName) {
              result(application.alternateIconName)
              return
            }

            result(
              self.makeAlternateIconError(
                message: error.localizedDescription,
                application: application,
                iconName: iconName,
                error: error
              )
            )
          } else {
            result(application.alternateIconName)
          }
        }
      }
    } else {
      result(FlutterError(code: "UNAVAILABLE", message: "Alternate icons require iOS 10.3+", details: nil))
    }
  }

  /// 将 cookie 写入 HTTPCookieStorage.shared
  private func setCookiesToSharedStorage(_ cookieMaps: [[String: Any?]]) {
    let storage = HTTPCookieStorage.shared
    for map in cookieMaps {
      guard let name = map["name"] as? String,
            let value = map["value"] as? String,
            let urlString = map["url"] as? String else {
        continue
      }
      var properties: [HTTPCookiePropertyKey: Any] = [
        .originURL: urlString,
        .name: name,
        .value: value,
        .path: (map["path"] as? String) ?? "/",
      ]
      if let domain = map["domain"] as? String {
        properties[.domain] = domain
      } else if let host = URL(string: urlString)?.host {
        properties[.domain] = host
      }
      if let expiresMs = map["expiresDate"] as? Int, expiresMs > 0 {
        properties[.expires] = Date(timeIntervalSince1970: TimeInterval(Double(expiresMs) / 1000))
      }
      if let isSecure = map["isSecure"] as? Bool, isSecure {
        properties[.secure] = "TRUE"
      }
      if let isHttpOnly = map["isHttpOnly"] as? Bool, isHttpOnly {
        properties[.init("HttpOnly")] = "YES"
      }
      if let cookie = HTTPCookie(properties: properties) {
        storage.setCookie(cookie)
      }
    }
  }

  /// 清除 HTTPCookieStorage.shared 中指定 URL 的 cookie
  private func clearCookiesFromSharedStorage(url: String) {
    let storage = HTTPCookieStorage.shared
    guard let urlHost = URL(string: url)?.host else { return }
    if let cookies = storage.cookies {
      for cookie in cookies {
        if urlHost.hasSuffix(cookie.domain) || ".\(urlHost)".hasSuffix(cookie.domain) {
          storage.deleteCookie(cookie)
        }
      }
    }
  }

  // MARK: - Cookie 引擎 v0.4.0 原语
  //
  // 设计依据: docs/cookie-sync-design-v0.4.0.md §5.4
  //
  // 关键平台特性 (依据 §3.1 / §3.2 / §3.6):
  // - WKHTTPCookieStore 与 HTTPCookieStorage.shared 同步不可靠 → 双写双删
  // - WKHTTPCookieStore.delete completion 在 main queue 回调
  // - HTTPCookie.domain 对 host-only cookie 仍返回 host (无前导点)

  /// 把 HTTPCookie.sameSitePolicy 转成 Dart 端可识别的字符串 ("Lax"/"Strict"/"None")。
  /// iOS 13+/macOS 10.15+ 支持; 早期系统返回 nil。
  private static func sameSiteString(_ cookie: HTTPCookie) -> String? {
    if #available(iOS 13.0, *) {
      guard let policy = cookie.sameSitePolicy else { return nil }
      switch policy {
      case .sameSiteLax:
        return "Lax"
      case .sameSiteStrict:
        return "Strict"
      default:
        let raw = policy.rawValue.lowercased()
        if raw.contains("none") { return "None" }
        if raw.contains("lax") { return "Lax" }
        if raw.contains("strict") { return "Strict" }
        return nil
      }
    }
    return nil
  }

  /// domain 匹配规则 (用于 Sentinel 枚举/删除变体)
  ///
  /// - candidate 为 nil 表示 host-only 候选, 要求 cookie.domain == host
  /// - candidate 非 nil 时, 容忍前导点差异 (".example.com" 等价 "example.com")
  private static func matchDomain(cookieDomain: String, candidate: String?, host: String) -> Bool {
    let normalizedCookieDomain = (cookieDomain.hasPrefix(".")
      ? String(cookieDomain.dropFirst())
      : cookieDomain).lowercased()
    if let candidate = candidate {
      let normalizedCandidate = (candidate.hasPrefix(".")
        ? String(candidate.dropFirst())
        : candidate).lowercased()
      return normalizedCookieDomain == normalizedCandidate
    } else {
      return normalizedCookieDomain == host
    }
  }

  private static func deleteSharedCookieIOS(
    storage: HTTPCookieStorage,
    url: URL,
    cookie: HTTPCookie
  ) {
    let host = (url.host ?? "").lowercased()
    guard let sharedCookies = storage.cookies else { return }
    for sharedCookie in sharedCookies where
      sharedCookie.name == cookie.name &&
      sharedCookie.path == cookie.path &&
      AppDelegate.matchDomain(cookieDomain: sharedCookie.domain, candidate: cookie.domain, host: host) {
      storage.deleteCookie(sharedCookie)
    }
  }

  /// 暴力穷举删除指定 name 的所有变体 (WK store + HTTPCookieStorage.shared 双删)
  private static func nukeAllVariantsIOS(
    url: URL,
    name: String,
    domainCandidates: [String?],
    pathCandidates: [String],
    result: @escaping FlutterResult
  ) {
    let store = WKWebsiteDataStore.default().httpCookieStore
    let host = (url.host ?? "").lowercased()

    store.getAllCookies { cookies in
      // 枚举真实 cookie 对象，按 name + 适用域过滤（与 countCookiesByNameIOS 对齐），
      // 逐个 store.delete 真实对象。不再用 domainCandidates/pathCandidates 猜测，
      // 杜绝 "count 数得到、nuke 删不掉" 的残留循环。
      let matching = cookies.filter { cookie in
        guard cookie.name == name else { return false }
        let cookieDomain = (cookie.domain.hasPrefix(".")
          ? String(cookie.domain.dropFirst())
          : cookie.domain).lowercased()
        return host == cookieDomain || (cookie.domain.hasPrefix(".") && host.hasSuffix("." + cookieDomain))
      }

      CookieStoreObserverHandler.shared.beginInternalWrite()
      let group = DispatchGroup()
      let countLock = NSLock()
      var deletedCount = 0

      for cookie in matching {
        group.enter()
        store.delete(cookie) {
          countLock.lock()
          deletedCount += 1
          countLock.unlock()
          group.leave()
        }
      }

      // 双删: 同步清 HTTPCookieStorage.shared 中匹配的同名 cookie
      let storage = HTTPCookieStorage.shared
      if let sharedCookies = storage.cookies {
        for cookie in sharedCookies where cookie.name == name {
          let cookieDomain = (cookie.domain.hasPrefix(".")
            ? String(cookie.domain.dropFirst())
            : cookie.domain).lowercased()
          if host == cookieDomain || (cookie.domain.hasPrefix(".") && host.hasSuffix("." + cookieDomain)) {
            storage.deleteCookie(cookie)
          }
        }
      }

      group.notify(queue: .main) {
        CookieStoreObserverHandler.shared.endInternalWrite()
        result(deletedCount)
      }
    }
  }

  /// 精确删除指定 (name, domain, path) 的单条 cookie 变体
  private static func deleteExactCookieIOS(
    url: URL,
    name: String,
    domain: String?,
    path: String,
    result: @escaping FlutterResult
  ) {
    let store = WKWebsiteDataStore.default().httpCookieStore
    let host = (url.host ?? "").lowercased()

    store.getAllCookies { cookies in
      let target = cookies.first { cookie in
        cookie.name == name &&
        cookie.path == path &&
        AppDelegate.matchDomain(cookieDomain: cookie.domain, candidate: domain, host: host)
      }
      guard let cookie = target else {
        DispatchQueue.main.async { result(false) }
        return
      }

      CookieStoreObserverHandler.shared.beginInternalWrite()
      let group = DispatchGroup()
      group.enter()
      store.delete(cookie) {
        group.leave()
      }

      // 双删: 同步清 HTTPCookieStorage.shared 中匹配的同名 cookie
      let storage = HTTPCookieStorage.shared
      if let sharedCookies = storage.cookies {
        for sharedCookie in sharedCookies where
          sharedCookie.name == name &&
          sharedCookie.path == path &&
          AppDelegate.matchDomain(cookieDomain: sharedCookie.domain, candidate: domain, host: host) {
          storage.deleteCookie(sharedCookie)
        }
      }

      group.notify(queue: .main) {
        CookieStoreObserverHandler.shared.endInternalWrite()
        result(true)
      }
    }
  }

  /// 读取指定 url 下所有适用 cookie 的完整信息
  ///
  /// 适用判断: cookie.domain (去前导点) == host, 或 host 是其子域
  private static func getAllCookieInfosIOS(url: URL, result: @escaping FlutterResult) {
    let store = WKWebsiteDataStore.default().httpCookieStore
    let host = (url.host ?? "").lowercased()

    store.getAllCookies { cookies in
      let applicable = cookies.filter { cookie in
        let cookieDomain = (cookie.domain.hasPrefix(".")
          ? String(cookie.domain.dropFirst())
          : cookie.domain).lowercased()
        return host == cookieDomain || (cookie.domain.hasPrefix(".") && host.hasSuffix("." + cookieDomain))
      }

      let infos: [[String: Any?]] = applicable.map { cookie in
        return [
          "name": cookie.name,
          "value": cookie.value,
          "domain": cookie.domain,
          "path": cookie.path,
          "isSecure": cookie.isSecure,
          "isHttpOnly": cookie.isHTTPOnly,
          "expiresMillis": cookie.expiresDate.map { Int($0.timeIntervalSince1970 * 1000) },
          "sameSite": AppDelegate.sameSiteString(cookie),
        ]
      }

      DispatchQueue.main.async {
        result(infos)
      }
    }
  }

  /// 统计指定 url 下 cookie name 的变体数 (适用域过滤)
  private static func countCookiesByNameIOS(url: URL, name: String, result: @escaping FlutterResult) {
    let store = WKWebsiteDataStore.default().httpCookieStore
    let host = (url.host ?? "").lowercased()

    store.getAllCookies { cookies in
      let count = cookies.filter { cookie in
        guard cookie.name == name else { return false }
        let cookieDomain = (cookie.domain.hasPrefix(".")
          ? String(cookie.domain.dropFirst())
          : cookie.domain).lowercased()
        return host == cookieDomain || (cookie.domain.hasPrefix(".") && host.hasSuffix("." + cookieDomain))
      }.count

      DispatchQueue.main.async {
        result(count)
      }
    }
  }

  /// 启动临时 HTTP server 提供 mobileconfig 下载，使用 SFSafariViewController 在应用内打开
  /// 应用保持前台运行，避免后台被系统回收导致下载失败
  private func serveMobileconfigViaSafari(_ mobileconfig: String, completion: @escaping (Bool) -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
      // 创建 TCP socket
      let serverSocket = socket(AF_INET, SOCK_STREAM, 0)
      guard serverSocket >= 0 else {
        DispatchQueue.main.async { completion(false) }
        return
      }

      var reuse: Int32 = 1
      setsockopt(serverSocket, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

      // 设置 accept 超时 30 秒，防止永久阻塞
      var timeout = timeval(tv_sec: 30, tv_usec: 0)
      setsockopt(serverSocket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

      var addr = sockaddr_in()
      addr.sin_family = sa_family_t(AF_INET)
      addr.sin_port = 0
      addr.sin_addr.s_addr = inet_addr("127.0.0.1")
      addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)

      let bindResult = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          bind(serverSocket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
      }
      guard bindResult == 0 else {
        close(serverSocket)
        DispatchQueue.main.async { completion(false) }
        return
      }

      listen(serverSocket, 5)

      var boundAddr = sockaddr_in()
      var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
      withUnsafeMutablePointer(to: &boundAddr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          getsockname(serverSocket, $0, &addrLen)
        }
      }
      let port = Int(CFSwapInt16BigToHost(boundAddr.sin_port))

      // 使用 SFSafariViewController 在应用内打开，保持前台运行
      let url = URL(string: "http://127.0.0.1:\(port)/ca.mobileconfig")!
      DispatchQueue.main.async {
        guard let rootVC = self.flutterViewController else {
          completion(false)
          return
        }
        let safariVC = SFSafariViewController(url: url)
        safariVC.modalPresentationStyle = .pageSheet
        rootVC.present(safariVC, animated: true)
        completion(true)
      }

      // 循环处理连接：Safari 可能发送 favicon 等额外请求
      let body = Data(mobileconfig.utf8)
      var served = false
      for _ in 0..<10 {
        let clientSocket = accept(serverSocket, nil, nil)
        guard clientSocket >= 0 else { break } // 超时或错误

        // 读取请求
        var buffer = [UInt8](repeating: 0, count: 4096)
        let bytesRead = recv(clientSocket, &buffer, buffer.count, 0)

        // 解析请求路径
        var isMobileconfig = false
        if bytesRead > 0,
           let request = String(bytes: buffer[..<bytesRead], encoding: .utf8),
           let firstLine = request.split(separator: "\r\n").first {
          isMobileconfig = firstLine.contains("/ca.mobileconfig")
        }

        if isMobileconfig {
          // 返回描述文件
          let header = "HTTP/1.1 200 OK\r\n" +
            "Content-Type: application/x-apple-aspen-config\r\n" +
            "Content-Disposition: attachment; filename=\"DOH_Proxy_CA.mobileconfig\"\r\n" +
            "Content-Length: \(body.count)\r\n" +
            "Connection: close\r\n\r\n"
          _ = send(clientSocket, header, header.utf8.count, 0)
          body.withUnsafeBytes { ptr in
            _ = send(clientSocket, ptr.baseAddress, body.count, 0)
          }
          close(clientSocket)
          served = true
          break
        } else {
          // 非目标请求，返回 404
          let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
          _ = send(clientSocket, notFound, notFound.utf8.count, 0)
          close(clientSocket)
        }
      }

      close(serverSocket)

      // 如果超时未提供文件，关闭 SFSafariViewController
      if !served {
        DispatchQueue.main.async {
          self.flutterViewController?.presentedViewController?.dismiss(animated: true)
        }
      }
    }
  }
}

// 场景连接后再绑定依赖界面的通道，其余生命周期交给 Flutter 转发给插件。
// 与 AppDelegate 放在同一编译文件中，无需修改 Xcode 工程文件引用。
class SceneDelegate: FlutterSceneDelegate {
  override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    let remaining = contexts.filter { !PluginFileHandler.shared.open($0.url) }
    if !remaining.isEmpty { super.scene(scene, openURLContexts: remaining) }
  }

  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    for context in connectionOptions.urlContexts {
      PluginFileHandler.shared.open(context.url)
    }
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    if let controller = window?.rootViewController as? FlutterViewController,
       let appDelegate = UIApplication.shared.delegate as? AppDelegate {
      appDelegate.connectFlutterViewController(controller)
    }
  }
}

// MARK: - Cookie Store Observer (v0.4.0 Phase B)
//
// 与 macOS MainFlutterWindow.swift 中同名类实现对称。
// 注册 WKHTTPCookieStoreObserver 监听 WV 网络层 cookie 变化,
// 通过 channel `com.fluxdo/cookie_observer` 通知 Dart sweep。
//
// 防重入: 我们自己 setCookie/nukeAllVariants/deleteExactCookie 时,
// internalWriteCount > 0, observer 看到事件就忽略,
// 避免 setCookie → cookiesDidChange → sweep → setCookie 死循环。
class CookieStoreObserverHandler: NSObject, WKHTTPCookieStoreObserver {
  static let shared = CookieStoreObserverHandler()

  private var channel: FlutterMethodChannel?
  private let lock = NSLock()
  private var internalWriteCount = 0
  private var attached = false

  func attach(channel: FlutterMethodChannel) {
    self.channel = channel
    if attached { return }
    attached = true
    DispatchQueue.main.async {
      let store = WKWebsiteDataStore.default().httpCookieStore
      store.add(self)
    }
  }

  func beginInternalWrite() {
    lock.lock()
    internalWriteCount += 1
    lock.unlock()
  }

  func endInternalWrite() {
    lock.lock()
    internalWriteCount = max(0, internalWriteCount - 1)
    lock.unlock()
  }

  // WKHTTPCookieStoreObserver
  func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
    lock.lock()
    let isInternal = internalWriteCount > 0
    lock.unlock()
    if isInternal { return }

    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod("onCookiesChanged", arguments: nil)
    }
  }
}
/// iPad 使用独立场景，iPhone 使用独立 Flutter 控制器；两者共享完整客户端运行页。
private final class MiniAppScenes {
  static let shared = MiniAppScenes()
  static let kind = "com.fluxdo.miniapp"

  struct Entry {
    let appId: String
    let url: URL
    let name: String
    let key: String
  }

  struct SessionRecord {
    let appId: String
    let key: String
    let session: UISceneSession
  }

  private struct PendingActivation {
    let appId: String
    let key: String
    let requestId: String
    /// 若本次是对已存在会话的再次激活，保留原 entry 以便激活被系统拒绝时无损恢复原窗口状态。
    let previousEntry: Entry?
    var replies: [FlutterResult]
  }

  var entries: [String: Entry] = [:]
  private var sessionsByPersistentId: [String: SessionRecord] = [:]
  private var sessionIdByAppId: [String: String] = [:]
  var hosts: [String: MiniAppFlutterHost] = [:]
  var channel: FlutterMethodChannel?
  var presenter: (() -> FlutterViewController?)?
  private let engines = FlutterEngineGroup(name: "mini-app-windows", project: nil)
  private var pendingByAppId: [String: PendingActivation] = [:]
  private var dartReady = false
  private var pendingClosedKeys: [String] = []

  func sessionRecord(forPersistentId persistentId: String) -> SessionRecord? {
    sessionsByPersistentId[persistentId]
  }

  func registerSession(_ session: UISceneSession, appId: String, key: String) {
    let pid = session.persistentIdentifier
    if let oldPid = sessionIdByAppId[appId], oldPid != pid {
      sessionsByPersistentId.removeValue(forKey: oldPid)
    }
    sessionsByPersistentId[pid] = SessionRecord(appId: appId, key: key, session: session)
    sessionIdByAppId[appId] = pid
  }

  func makeHost(
    _ id: String,
    expectedKey: String,
    isSceneHosted: Bool,
    close: @escaping () -> Void
  ) -> MiniAppFlutterHost? {
    guard let entry = entries[id], entry.key == expectedKey else { return nil }
    let engine = engines.makeEngine(
      withEntrypoint: "miniAppWindowMain",
      libraryURI: "package:fluxdo/modules/mini_apps/mini_app_window_app.dart"
    )
    GeneratedPluginRegistrant.register(with: engine)
    let host = MiniAppFlutterHost(
      engine: engine,
      id: id,
      entry: entry,
      isSceneHosted: isSceneHosted,
      close: close
    )
    hosts[id] = host
    return host
  }

  func attach(_ messenger: FlutterBinaryMessenger) {
    channel?.setMethodCallHandler(nil)
    dartReady = false
    let bridge = FlutterMethodChannel(name: "com.fluxdo/mini_app_windows", binaryMessenger: messenger)
    channel = bridge
    bridge.setMethodCallHandler { [weak self] call, reply in
      guard let self = self else { reply(false); return }
      switch call.method {
      case "getLaunch":
        reply(nil)
      case "ready":
        self.dartReady = true
        reply(Array(self.pendingClosedKeys))
      case "ackClosedKeys":
        if let keys = call.arguments as? [String], !keys.isEmpty {
          let acked = Set(keys)
          self.pendingClosedKeys.removeAll { acked.contains($0) }
        }
        reply(nil)
      case "invalidate":
        self.invalidateAll()
        reply(nil)
      case "open":
        self.handleOpen(arguments: call.arguments, reply: reply)
      default:
        reply(FlutterMethodNotImplemented)
      }
    }
  }

  private func invalidateAll() {
    entries.removeAll()
    let pendingList = Array(pendingByAppId.values)
    pendingByAppId.removeAll()
    for pending in pendingList {
      pending.replies.forEach { $0(false) }
    }
    let currentHosts = Array(hosts.values)
    hosts.removeAll()
    let openIds = Set(UIApplication.shared.openSessions.map(\.persistentIdentifier))
    let sessionsToDestroy = sessionsByPersistentId.values
      .filter { openIds.contains($0.session.persistentIdentifier) }
      .map(\.session)
    sessionsByPersistentId.removeAll()
    sessionIdByAppId.removeAll()
    for host in currentHosts {
      host.revoke()
    }
    for session in sessionsToDestroy {
      UIApplication.shared.requestSceneSessionDestruction(session, options: nil, errorHandler: nil)
    }
  }

  private func handleOpen(arguments: Any?, reply: @escaping FlutterResult) {
    guard let args = arguments as? [String: Any],
          let id = args["id"] as? String,
          let key = args["key"] as? String, !key.isEmpty,
          UUID(uuidString: id) != nil,
          let raw = args["url"] as? String, let url = URL(string: raw),
          url.scheme == "https", url.host == "linux.do", url.user == nil, url.password == nil,
          url.port == nil, url.path == "/apps/" + id else {
      reply(FlutterError(code: "INVALID_ENTRY", message: nil, details: nil))
      return
    }
    let name = args["name"] as? String ?? "FluxDO"

    // 不静默丢弃仍需通知 Dart 的失效 session 映射。
    pruneMissingSessions(preservingAppId: id, preservingKey: key)

    var preservedExistingEntry: Entry?
    if let oldEntry = entries[id] {
      if oldEntry.key != key {
        finalizeClose(
          appId: id,
          expectedKey: oldEntry.key,
          requestDestruction: true
        )
      } else {
        preservedExistingEntry = oldEntry
      }
    }
    entries[id] = Entry(appId: id, url: url, name: name, key: key)

    if UIApplication.shared.supportsMultipleScenes {
      if let existingPending = pendingByAppId[id] {
        if existingPending.key == key {
          pendingByAppId[id]?.replies.append(reply)
          return
        }
        resolvePending(appId: id, result: false, closing: true)
      }
      let requestId = UUID().uuidString
      pendingByAppId[id] = PendingActivation(
        appId: id,
        key: key,
        requestId: requestId,
        previousEntry: preservedExistingEntry,
        replies: [reply]
      )
      let activity = NSUserActivity(activityType: Self.kind)
      activity.userInfo = [
        "id": id,
        "key": key,
        "requestId": requestId,
      ]
      let reusableSession = activeSession(forAppId: id, key: key)
      UIApplication.shared.requestSceneSessionActivation(
        reusableSession,
        userActivity: activity,
        options: nil
      ) { [weak self] _ in
        DispatchQueue.main.async {
          self?.handleActivationError(appId: id, key: key, requestId: requestId)
        }
      }
    } else {
      presentModal(appId: id, expectedKey: key, expectedRequestId: nil) { [weak self] ok in
        if (ok as? Bool) != true, let self, self.entries[id]?.key == key {
          if let previous = preservedExistingEntry {
            self.entries[id] = previous
          } else if self.hosts[id] == nil {
            self.entries.removeValue(forKey: id)
          }
        }
        reply(ok)
      }
    }
  }

  private func activeSession(forAppId appId: String, key: String) -> UISceneSession? {
    guard let pid = sessionIdByAppId[appId],
          let record = sessionsByPersistentId[pid],
          record.key == key,
          UIApplication.shared.openSessions.contains(where: { $0.persistentIdentifier == pid }) else {
      return nil
    }
    return record.session
  }

  private func pruneMissingSessions(preservingAppId: String, preservingKey: String) {
    let openIds = Set(UIApplication.shared.openSessions.map(\.persistentIdentifier))
    let staleIds = sessionsByPersistentId.keys.filter { !openIds.contains($0) }
    for pid in staleIds {
      guard let record = sessionsByPersistentId[pid] else { continue }
      if record.appId == preservingAppId && record.key == preservingKey {
        // 本次 open 正要重新激活同一会话，仅清理失效的旧 session 映射与场景 host，不误发 closed。
        sessionsByPersistentId.removeValue(forKey: pid)
        if sessionIdByAppId[record.appId] == pid {
          sessionIdByAppId.removeValue(forKey: record.appId)
        }
        if let existingHost = hosts[record.appId],
           existingHost.entryKey == record.key,
           existingHost.isSceneHosted {
          hosts.removeValue(forKey: record.appId)
        }
        continue
      }
      finalizeClose(
        appId: record.appId,
        expectedKey: record.key,
        expectedSessionId: pid,
        requestDestruction: false
      )
    }
  }

  private func handleActivationError(appId: String, key: String, requestId: String) {
    guard let pending = pendingByAppId[appId],
          pending.key == key,
          pending.requestId == requestId,
          entries[appId]?.key == key else {
      return
    }
    // 已有独立场景 host 或已绑定到活跃场景时，绝不把该 controller 拿去模态重复展示，
    // 由公共 resolvePending 统一回滚 previousEntry 并保持原窗口会话完好存活。
    if let existingHost = hosts[appId], existingHost.entryKey == key, existingHost.isSceneHosted {
      resolvePending(appId: appId, result: false, expectedKey: key, expectedRequestId: requestId)
      return
    }
    if activeSession(forAppId: appId, key: key) != nil {
      resolvePending(appId: appId, result: false, expectedKey: key, expectedRequestId: requestId)
      return
    }
    // 系统拒绝新建场景时回退展示完整模态 Flutter 控制器。
    presentModal(appId: appId, expectedKey: key, expectedRequestId: requestId) { [weak self] ok in
      self?.resolvePending(appId: appId, result: ok, expectedKey: key, expectedRequestId: requestId)
    }
  }

  private func presentModal(
    appId: String,
    expectedKey: String,
    expectedRequestId: String?,
    completion: @escaping FlutterResult
  ) {
    guard entries[appId]?.key == expectedKey else { completion(false); return }
    if let expectedRequestId {
      guard let pending = pendingByAppId[appId],
            pending.key == expectedKey,
            pending.requestId == expectedRequestId else {
        completion(false)
        return
      }
    }
    guard let presenter = presenter?() else { completion(false); return }
    if let host = hosts[appId] {
      if host.isSceneHosted {
        // 已有独立场景控制器，不得拿去模态重复展示。
        completion(false)
        return
      }
      if host.entryKey == expectedKey {
        host.activate()
        if host.controller.presentingViewController == nil {
          presenter.present(host.controller, animated: true) { completion(true) }
        } else {
          completion(true)
        }
        return
      }
      finalizeClose(
        appId: appId,
        expectedKey: host.entryKey,
        expectedHost: host,
        requestDestruction: false
      )
    }
    weak var createdHost: MiniAppFlutterHost?
    guard let host = makeHost(appId, expectedKey: expectedKey, isSceneHosted: false, close: { [weak self] in
      self?.finalizeClose(
        appId: appId,
        expectedKey: expectedKey,
        expectedHost: createdHost,
        requestDestruction: false
      )
    }) else {
      completion(false)
      return
    }
    createdHost = host
    host.controller.modalPresentationStyle = .fullScreen
    presenter.present(host.controller, animated: true) { [weak self, weak host] in
      guard let self, let host,
            self.entries[appId]?.key == expectedKey,
            self.hosts[appId] === host else {
        completion(false)
        return
      }
      completion(true)
    }
  }

  /// `willConnectTo` 与 `scene(_:continue:)` 共用的成功结算出口。
  @discardableResult
  func completeSceneActivation(
    appId: String,
    entryKey: String,
    requestId: String?,
    session: UISceneSession,
    host: MiniAppFlutterHost?
  ) -> Bool {
    guard let currentEntry = entries[appId], currentEntry.key == entryKey,
          let validHost = host, validHost.entryKey == entryKey, validHost.isSceneHosted,
          hosts[appId] === validHost,
          let record = sessionsByPersistentId[session.persistentIdentifier],
          record.appId == appId, record.key == entryKey,
          sessionIdByAppId[appId] == session.persistentIdentifier else {
      resolvePending(appId: appId, result: false, expectedKey: entryKey, expectedRequestId: requestId)
      return false
    }
    resolvePending(appId: appId, result: true, expectedKey: entryKey, expectedRequestId: requestId)
    return true
  }

  func detachSceneHost(appId: String?, expectedKey: String?, host: MiniAppFlutterHost?) {
    guard let appId, let expectedKey else { return }
    if let host, hosts[appId] === host {
      hosts.removeValue(forKey: appId)
    }
    if entries[appId]?.key == expectedKey {
      channel?.invokeMethod("updated", arguments: appId)
    }
  }

  func didDiscardSceneSessions(_ sceneSessions: Set<UISceneSession>) {
    for session in sceneSessions {
      let pid = session.persistentIdentifier
      // 冷启动或无法匹配的旧系统 session 直接忽略，绝不凭 appId 误关新窗。
      guard let record = sessionsByPersistentId[pid] else { continue }
      finalizeClose(
        appId: record.appId,
        expectedKey: record.key,
        expectedSessionId: pid,
        requestDestruction: false
      )
    }
  }

  /// 显式关闭、系统丢弃、激活失败与会话替换共用的身份校验与幂等清理入口。
  func finalizeClose(
    appId: String,
    expectedKey: String,
    expectedHost: MiniAppFlutterHost? = nil,
    expectedSessionId: String? = nil,
    requestDestruction: Bool,
    sessionToDestroy: UISceneSession? = nil
  ) {
    var matchedSession: UISceneSession? = sessionToDestroy
    var hadTrackedState = false
    if let pid = expectedSessionId {
      if let record = sessionsByPersistentId[pid],
         record.appId == appId, record.key == expectedKey {
        sessionsByPersistentId.removeValue(forKey: pid)
        if sessionIdByAppId[appId] == pid {
          sessionIdByAppId.removeValue(forKey: appId)
        }
        matchedSession = matchedSession ?? record.session
        hadTrackedState = true
      }
    } else if let pid = sessionIdByAppId[appId],
              let record = sessionsByPersistentId[pid],
              record.key == expectedKey {
      sessionsByPersistentId.removeValue(forKey: pid)
      sessionIdByAppId.removeValue(forKey: appId)
      matchedSession = matchedSession ?? record.session
      hadTrackedState = true
    }

    if let currentHost = hosts[appId],
       currentHost.entryKey == expectedKey,
       (expectedHost == nil || currentHost === expectedHost) {
      hosts.removeValue(forKey: appId)
      hadTrackedState = true
      if !currentHost.isSceneHosted && currentHost.controller.presentingViewController != nil {
        currentHost.controller.dismiss(animated: true)
      }
    } else if let expectedHost,
              !expectedHost.isSceneHosted,
              expectedHost.controller.presentingViewController != nil {
      expectedHost.controller.dismiss(animated: true)
    }

    resolvePending(
      appId: appId,
      result: false,
      expectedKey: expectedKey,
      expectedRequestId: nil,
      closing: true
    )

    if entries[appId]?.key == expectedKey {
      entries.removeValue(forKey: appId)
      hadTrackedState = true
      notifyClosed(key: expectedKey)
    }

    if requestDestruction, hadTrackedState, let session = matchedSession {
      let pid = session.persistentIdentifier
      // 已 discard 时不再重复请求 destruction。
      if UIApplication.shared.openSessions.contains(where: { $0.persistentIdentifier == pid }) {
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil, errorHandler: nil)
      }
    }
  }

  private func notifyClosed(key: String) {
    if !pendingClosedKeys.contains(key) {
      pendingClosedKeys.append(key)
    }
    guard dartReady, let bridge = channel else { return }
    bridge.invokeMethod("closed", arguments: ["key": key]) { [weak self] response in
      guard let self else { return }
      let isNotImplemented = (response as AnyObject?) === (FlutterMethodNotImplemented as AnyObject)
      if !(response is FlutterError) && !isNotImplemented {
        self.pendingClosedKeys.removeAll { $0 == key }
      }
    }
  }

  func resolvePending(
    appId: String,
    result: Any?,
    expectedKey: String? = nil,
    expectedRequestId: String? = nil,
    closing: Bool = false
  ) {
    guard let pending = pendingByAppId[appId] else { return }
    if let expectedKey, pending.key != expectedKey { return }
    if let expectedRequestId, pending.requestId != expectedRequestId { return }
    // 先移除再处理回滚与遍历回复，避免回调重入重复回复。
    guard let removed = pendingByAppId.removeValue(forKey: appId) else { return }
    let succeeded = (result as? Bool) == true
    // 统一覆盖 errorHandler / completeSceneActivation / willConnectTo / scene(_:continue:) 全部失败出口：
    // 若窗口未被关闭且当前仍对应同一会话，则恢复既有 previousEntry（新建失败且无活跃 host/session 时清理）。
    if !succeeded && !closing && entries[appId]?.key == removed.key {
      if let previousEntry = removed.previousEntry {
        entries[appId] = previousEntry
      } else if hosts[appId] == nil && activeSession(forAppId: appId, key: removed.key) == nil {
        entries.removeValue(forKey: appId)
      }
    }
    removed.replies.forEach { $0(result) }
  }
}

private final class MiniAppFlutterHost {
  let engine: FlutterEngine
  let controller: FlutterViewController
  private let publicFiles = PublicFileHandler()
  let bridge: FlutterMethodChannel
  private let controls: FlutterMethodChannel
  let id: String
  let entryKey: String
  let isSceneHosted: Bool
  private let close: () -> Void

  init(
    engine: FlutterEngine,
    id: String,
    entry: MiniAppScenes.Entry,
    isSceneHosted: Bool,
    close: @escaping () -> Void
  ) {
    self.engine = engine
    self.id = id
    self.entryKey = entry.key
    self.isSceneHosted = isSceneHosted
    self.close = close
    controller = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    bridge = FlutterMethodChannel(name: "com.fluxdo/mini_app_windows", binaryMessenger: engine.binaryMessenger)
    controls = FlutterMethodChannel(name: "com.fluxdo/mini_app_window_controls", binaryMessenger: engine.binaryMessenger)
    publicFiles.attach(viewController: controller)
    publicFiles.register(messenger: engine.binaryMessenger)
    bridge.setMethodCallHandler { [weak self] call, reply in
      guard self != nil, MiniAppScenes.shared.entries[id]?.key == entry.key,
            let parent = MiniAppScenes.shared.channel else {
        reply(FlutterError(code: "SESSION_REVOKED", message: nil, details: nil)); return
      }
      if call.method == "getLaunch" { reply(entry.key); return }
      parent.invokeMethod(call.method, arguments: call.arguments, result: reply)
      if call.method == "community", let main = MiniAppScenes.shared.presenter?() {
        if let scene = main.view.window?.windowScene, UIApplication.shared.supportsMultipleScenes {
          UIApplication.shared.requestSceneSessionActivation(scene.session, userActivity: nil, options: nil, errorHandler: nil)
        } else { self?.controller.dismiss(animated: true) }
      }
    }
    controls.setMethodCallHandler { call, reply in
      if call.method == "close" { reply(nil); DispatchQueue.main.async(execute: close) }
      else { reply(FlutterMethodNotImplemented) }
    }
  }

  func activate() {
    guard let entry = MiniAppScenes.shared.entries[id], entry.key == entryKey else {
      revoke()
      return
    }
    bridge.invokeMethod("activate", arguments: entry.url.absoluteString)
  }

  func revoke() {
    bridge.invokeMethod("revoke", arguments: nil)
    close()
  }

  deinit {
    bridge.setMethodCallHandler(nil)
    controls.setMethodCallHandler(nil)
    engine.destroyContext()
  }
}

final class MiniAppSceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  private var appId: String?
  private var entryKey: String?
  private var sessionPersistentId: String?
  private var host: MiniAppFlutterHost?

  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
    let activity = options.userActivities.first(where: { $0.activityType == MiniAppScenes.kind })
    let actId = activity?.userInfo?["id"] as? String
    let actKey = activity?.userInfo?["key"] as? String
    let actRequestId = activity?.userInfo?["requestId"] as? String
    let retained = MiniAppScenes.shared.sessionRecord(forPersistentId: session.persistentIdentifier)

    let resolvedAppId: String
    let resolvedKey: String
    let resolvedRequestId: String?

    if let activity {
      guard activity.activityType == MiniAppScenes.kind,
            let id = actId, !id.isEmpty,
            let key = actKey, !key.isEmpty else {
        if let id = actId {
          MiniAppScenes.shared.resolvePending(
            appId: id,
            result: false,
            expectedKey: actKey,
            expectedRequestId: actRequestId
          )
        }
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil, errorHandler: nil)
        return
      }
      if let retained, retained.appId != id || retained.key != key {
        MiniAppScenes.shared.resolvePending(
          appId: id,
          result: false,
          expectedKey: key,
          expectedRequestId: actRequestId
        )
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil, errorHandler: nil)
        return
      }
      resolvedAppId = id
      resolvedKey = key
      resolvedRequestId = actRequestId
    } else if let retained {
      resolvedAppId = retained.appId
      resolvedKey = retained.key
      resolvedRequestId = nil
    } else {
      UIApplication.shared.requestSceneSessionDestruction(session, options: nil, errorHandler: nil)
      return
    }

    guard let ws = scene as? UIWindowScene,
          let entry = MiniAppScenes.shared.entries[resolvedAppId],
          entry.key == resolvedKey else {
      MiniAppScenes.shared.resolvePending(
        appId: resolvedAppId,
        result: false,
        expectedKey: resolvedKey,
        expectedRequestId: resolvedRequestId
      )
      UIApplication.shared.requestSceneSessionDestruction(session, options: nil, errorHandler: nil)
      return
    }

    let pid = session.persistentIdentifier
    appId = resolvedAppId
    entryKey = resolvedKey
    sessionPersistentId = pid
    MiniAppScenes.shared.registerSession(session, appId: resolvedAppId, key: resolvedKey)

    weak var createdHost: MiniAppFlutterHost?
    guard let newHost = MiniAppScenes.shared.makeHost(
      resolvedAppId,
      expectedKey: resolvedKey,
      isSceneHosted: true,
      close: { [weak self, weak session] in
        if self?.entryKey == resolvedKey {
          self?.window?.rootViewController = nil
          self?.window = nil
          self?.host = nil
        }
        MiniAppScenes.shared.finalizeClose(
          appId: resolvedAppId,
          expectedKey: resolvedKey,
          expectedHost: createdHost,
          expectedSessionId: pid,
          requestDestruction: true,
          sessionToDestroy: session
        )
      }
    ) else {
      MiniAppScenes.shared.finalizeClose(
        appId: resolvedAppId,
        expectedKey: resolvedKey,
        expectedSessionId: pid,
        requestDestruction: true,
        sessionToDestroy: session
      )
      return
    }
    createdHost = newHost
    host = newHost

    let window = UIWindow(windowScene: ws)
    window.rootViewController = newHost.controller
    self.window = window
    ws.title = entry.name
    window.makeKeyAndVisible()
    MiniAppScenes.shared.completeSceneActivation(
      appId: resolvedAppId,
      entryKey: resolvedKey,
      requestId: resolvedRequestId,
      session: session,
      host: newHost
    )
  }

  func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    guard userActivity.activityType == MiniAppScenes.kind else { return }
    let actId = userActivity.userInfo?["id"] as? String
    let actKey = userActivity.userInfo?["key"] as? String
    let actRequestId = userActivity.userInfo?["requestId"] as? String

    guard let ws = scene as? UIWindowScene,
          let id = actId, !id.isEmpty,
          let key = actKey, !key.isEmpty,
          appId == id,
          entryKey == key,
          sessionPersistentId == ws.session.persistentIdentifier,
          let currentHost = host,
          currentHost.entryKey == key,
          let entry = MiniAppScenes.shared.entries[id],
          entry.key == key else {
      if let id = actId {
        MiniAppScenes.shared.resolvePending(
          appId: id,
          result: false,
          expectedKey: actKey,
          expectedRequestId: actRequestId
        )
      }
      return
    }

    ws.title = entry.name
    currentHost.activate()
    MiniAppScenes.shared.completeSceneActivation(
      appId: id,
      entryKey: key,
      requestId: actRequestId,
      session: ws.session,
      host: currentHost
    )
  }

  func sceneDidEnterBackground(_ scene: UIScene) {
    if let appId, let entryKey, MiniAppScenes.shared.entries[appId]?.key == entryKey {
      MiniAppScenes.shared.channel?.invokeMethod("updated", arguments: appId)
    }
  }

  func sceneDidDisconnect(_ scene: UIScene) {
    // 仅释放 window 和 host，保留 entries 与 session 映射以便系统重连或后续 didDiscardSceneSessions 清理。
    window?.rootViewController = nil
    window = nil
    let detachedHost = host
    host = nil
    MiniAppScenes.shared.detachSceneHost(appId: appId, expectedKey: entryKey, host: detachedHost)
  }
}
