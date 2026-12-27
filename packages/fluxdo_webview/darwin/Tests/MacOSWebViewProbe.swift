import AppKit
import FlutterMacOS
import WebKit

// 跟 Flutter 自动生成的入口一样，从未标注主线程的同步函数发起注册。
private func checkRegistration(_ registry: FlutterPluginRegistry) {
  FluxdoWebviewPlugin.register(with: registry.registrar(forPlugin: "FluxdoWebviewPlugin"))
}

// 记录移除前的焦点。AppKit 移除后会改变 firstResponder，此时才检查会漏掉残留。
private final class ProbeWebView: WKWebView {
  weak var focusAtRemoval: NSResponder?

  override func removeFromSuperview() {
    focusAtRemoval = window?.firstResponder
    super.removeFromSuperview()
  }
}

@main
private enum MacOSWebViewProbe {
  @MainActor static func main() {
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = window.contentView!
    let web = ProbeWebView(frame: host.bounds, configuration: WKWebViewConfiguration())
    let child = NSButton()
    let sibling = NSButton()
    web.addSubview(child)
    host.addSubview(sibling)

    for target in [web, child, sibling] as [NSView] {
      host.addSubview(web)
      precondition(window.makeFirstResponder(target) && window.firstResponder === target)
      web.detachFromHost()
      let expected: NSResponder = target === sibling ? sibling : window
      precondition(web.focusAtRemoval === expected, "网页移除前的键盘焦点不正确")
      precondition(web.superview == nil && web.window == nil)
    }
    print("macOS 网页焦点检查通过")
  }
}
