import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:uuid/uuid.dart';

/// 普通链接的辅助点击只登记地址。表单、下载和网页自行创建的窗口继续走原生交接。
class BrowserDesktopLinks {
  final handlerName = 'fluxdoOpenLink${const Uuid().v4().replaceAll('-', '')}';

  late final script = UserScript(
    injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
    forMainFrameOnly: false,
    source:
        '''
(function () {
  function openLink(event) {
    if (!event.isTrusted || event.defaultPrevented || event.shiftKey || event.altKey) return;
    var modified = event.type === 'click' && event.button === 0 && (event.ctrlKey || event.metaKey);
    var middle = event.type === 'auxclick' && event.button === 1;
    if (!modified && !middle) return;
    var path = event.composedPath();
    var link = path.find(function (node) { return node && node.matches && node.matches('a[href],area[href]'); });
    if (!link || link.hasAttribute('download')) return;
    var url;
    try { url = new URL(link.getAttribute('href'), link.baseURI); } catch (_) { return; }
    if (url.protocol !== 'https:' && url.protocol !== 'http:') return;
    var bridge = window.flutter_inappwebview;
    if (!bridge || typeof bridge.callHandler !== 'function') return;
    event.preventDefault();
    bridge.callHandler('$handlerName', url.href);
  }
  window.addEventListener('click', openLink);
  window.addEventListener('auxclick', openLink);
})();
''',
  );
}
