import Security
import WebKit

#if os(iOS)
  import Flutter
  import UIKit
#else
  import FlutterMacOS
  import AppKit
#endif

extension BrowserPage: WKNavigationDelegate, WKUIDelegate {
  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    emit("start", webView.url?.absoluteString)
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    emit("commit", webView.url?.absoluteString)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    emit("stop", webView.url?.absoluteString)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    cancelPanel?()
    emit("terminated")
  }
  func webViewDidClose(_ webView: WKWebView) { emit("closed") }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) { failed(error as NSError) }

  func webView(
    _ webView: WKWebView, didFail navigation: WKNavigation!,
    withError error: Error
  ) { failed(error as NSError) }

  private func failed(_ error: NSError) {
    let kind: String
    switch error.code {
    case NSURLErrorCancelled: kind = "cancelled"
    case NSURLErrorNetworkConnectionLost: kind = "connectionAborted"
    case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: kind = "hostLookup"
    case NSURLErrorTimedOut: kind = "timeout"
    case NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
      NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid:
      kind = "certificate"
    default: kind = "unknown"
    }
    let url =
      error.userInfo[NSURLErrorFailingURLStringErrorKey] as? String ?? view.url?.absoluteString
      ?? ""
    emit(
      "error",
      ["main": true, "url": url, "type": kind, "description": error.localizedDescription] as Args)
  }

  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    guard !closed, options.flag("popup") else { return nil }
    return plugin?.open(configuration, from: self, action: navigationAction)
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    let request = action.request
    if action.shouldPerformDownload, let url = request.url, options.flag("download") {
      emit("download", ["url": url.absoluteString])
      return decisionHandler(.cancel)
    }
    guard options.flag("navigation") else { return decisionHandler(.allow) }
    let link = action.navigationType == .linkActivated
    decide(
      "navigate",
      [
        "url": request.url?.absoluteString ?? "",
        "headers": request.allHTTPHeaderFields ?? [:],
        "main": action.targetFrame?.isMainFrame ?? false,
        "gesture": link, "link": link,
      ]
    ) { decisionHandler($0 as? Bool == true ? .allow : .cancel) }
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigation: WKNavigationResponse,
    decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
  ) {
    let response = navigation.response
    let url = response.url?.absoluteString ?? ""
    let http = response as? HTTPURLResponse
    let headers = http?.allHeaderFields as? [String: String] ?? [:]
    var data: Args = [
      "main": navigation.isForMainFrame, "url": url, "headers": headers,
      "display": navigation.canShowMIMEType, "length": response.expectedContentLength,
    ]
    if let status = http?.statusCode {
      data["status"] = status
      if status >= 400, options.flag("httpError") {
        emit(
          "httpError",
          [
            "main": navigation.isForMainFrame, "url": url,
            "status": status, "responseHeaders": headers,
          ] as Args)
      }
    }
    let disposition = http?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
    if options.flag("download"), !navigation.canShowMIMEType || disposition.hasPrefix("attachment")
    {
      data["mimeType"] = response.mimeType
      data["filename"] = response.suggestedFilename
      emit("download", data)
      return decisionHandler(.cancel)
    }
    guard options.flag("response") else { return decisionHandler(.allow) }
    decide("response", data) { decisionHandler($0 as? Bool == true ? .allow : .cancel) }
  }

  func webView(
    _ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    let space = challenge.protectionSpace
    guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = space.serverTrust
    else { return completionHandler(.performDefaultHandling, nil) }
    // 代理证书只加到当前挑战的信任链，保留系统的主机名与有效期检查。
    var custom = false
    #if os(iOS)
      if #available(iOS 17, *), !webView.configuration.websiteDataStore.proxyConfigurations.isEmpty,
        let certificate = plugin?.storage.certificate
      {
        custom =
          SecTrustSetAnchorCertificates(trust, [certificate] as CFArray) == errSecSuccess
          && SecTrustSetAnchorCertificatesOnly(trust, false) == errSecSuccess
      }
    #endif
    guard custom || options.flag("trust") else {
      return completionHandler(.performDefaultHandling, nil)
    }
    let status = SecTrustEvaluateAsyncWithError(trust, .main) { [weak self] trust, valid, _ in
      MainActor.assumeIsolated {
        guard let self, !self.closed else {
          return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        if valid { return completionHandler(.useCredential, URLCredential(trust: trust)) }
        guard self.options.flag("trust"),
          let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
        else {
          return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        self.decide(
          "trust",
          [
            "host": space.host, "port": space.port,
            "certificate": FlutterStandardTypedData(bytes: SecCertificateCopyData(leaf) as Data),
          ]
        ) { answer in
          if answer as? String == "proceed" {
            completionHandler(.useCredential, URLCredential(trust: trust))
          } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
          }
        }
      }
    }
    if status != errSecSuccess { completionHandler(.cancelAuthenticationChallenge, nil) }
  }

  func webView(
    _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
    initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
    decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
  ) {
    decisionHandler(.deny)
  }
}
