import WebKit

#if os(iOS)
  import UIKit
#else
  import AppKit
#endif

extension BrowserPage {
  // 收起、销毁和用户响应可能先后到达。每个面板只交付一次结果，
  // 即使系统还在执行关闭动画，也要立即释放 WebKit 的等待回调。
  private func panelReply<T>(
    _ completion: @escaping @MainActor (T?) -> Void, cancel: @escaping @MainActor () -> Void
  ) -> @MainActor (T?) -> Void {
    var pending: (@MainActor (T?) -> Void)? = completion
    let finish: @MainActor (T?) -> Void = { [weak self] value in
      guard let reply = pending else { return }
      pending = nil
      self?.cancelPanel = nil
      reply(value)
    }
    cancelPanel = {
      cancel()
      finish(nil)
    }
    return finish
  }

  func webView(
    _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void
  ) {
    dialog(frame, message: message, alertOnly: true) { _ in completionHandler() }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void
  ) {
    dialog(frame, message: message) { completionHandler($0 != nil) }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
    defaultText: String?, initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor (String?) -> Void
  ) {
    dialog(frame, message: prompt, input: defaultText ?? "", completion: completionHandler)
  }

  private func dialog(
    _ frame: WKFrameInfo, message: String, alertOnly: Bool = false, input: String? = nil,
    completion: @escaping @MainActor (String?) -> Void
  ) {
    guard !closed, cancelPanel == nil, let window = view.window,
      let ok = options["confirmLabel"] as? String, let cancel = options["cancelLabel"] as? String
    else { return completion(nil) }
    let host = frame.securityOrigin.host
    #if os(iOS)
      var presenter = window.rootViewController
      while let next = presenter?.presentedViewController { presenter = next }
      guard let presenter, !presenter.isBeingDismissed, !(presenter is UIAlertController),
        view.isDescendant(of: presenter.view)
      else { return completion(nil) }
      let panel = UIAlertController(title: host, message: message, preferredStyle: .alert)
      let finish = panelReply(completion) { [weak panel] in panel?.dismiss(animated: false) }
      if let input { panel.addTextField { $0.text = input } }
      if !alertOnly {
        panel.addAction(UIAlertAction(title: cancel, style: .cancel) { _ in finish(nil) })
      }
      panel.addAction(
        UIAlertAction(title: ok, style: .default) { [weak panel] _ in
          finish(panel?.textFields?.first?.text ?? "")
        })
      presenter.present(panel, animated: true)
    #else
      guard window.attachedSheet == nil else { return completion(nil) }
      let panel = NSAlert()
      panel.messageText = host
      panel.informativeText = message
      panel.addButton(withTitle: ok)
      if !alertOnly { panel.addButton(withTitle: cancel).keyEquivalent = "\u{1b}" }
      let field = input.map { NSTextField(string: $0) }
      if let field {
        field.frame.size = NSSize(width: 280, height: field.fittingSize.height)
        panel.accessoryView = field
        panel.window.initialFirstResponder = field
      }
      let finish = panelReply(completion) { [weak window] in
        window?.endSheet(panel.window, returnCode: .cancel)
      }
      panel.beginSheetModal(for: window) { response in
        finish(response == .alertFirstButtonReturn ? (field?.stringValue ?? "") : nil)
      }
    #endif
  }

  #if os(macOS)
    func webView(
      _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
      initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void
    ) {
      guard !closed, cancelPanel == nil, let window = webView.window, window.attachedSheet == nil
      else { return completionHandler(nil) }
      let panel = NSOpenPanel()
      panel.canChooseFiles = true
      panel.canChooseDirectories = parameters.allowsDirectories
      panel.allowsMultipleSelection = parameters.allowsMultipleSelection
      let finish = panelReply(completionHandler) { panel.cancel(nil) }
      panel.beginSheetModal(for: window) { [weak panel] response in
        finish(response == .OK ? panel?.urls : nil)
      }
    }
  #endif
}
