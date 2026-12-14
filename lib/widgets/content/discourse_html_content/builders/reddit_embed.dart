import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// Reddit 的 onebox 以 CSS 像素上报整个卡片的高度，视频只是其中一部分。
abstract final class RedditEmbed {
  static const handler = 'fluxdoRedditEmbedHeight';
  static const maxWidth = 640.0;
  static const _maxHeight = 2048;

  // 列表回收楼层后只保留尺寸，回滑时不必先退回默认高度再移动后续楼层。
  static final _heights = <(String, double), double>{};

  static double? cachedHeight(String url, double width) =>
      _heights[(url, width)];

  static void rememberHeight(String url, double width, double height) {
    if (width <= 0) return;
    final key = (url, width);
    _heights.remove(key);
    _heights[key] = height;
    if (_heights.length > 64) _heights.remove(_heights.keys.first);
  }

  static double initialHeight(double? height) =>
      height != null && height > 0 && height <= _maxHeight ? height : 500;

  static bool isEmbed(Uri? uri) =>
      uri != null &&
      uri.scheme == 'https' &&
      uri.host.endsWith('.reddit.com') &&
      uri.queryParameters['embed'] == 'true';

  static double? readHeight(JavaScriptHandlerFunctionData data, Uri source) {
    if (!data.isMainFrame ||
        data.origin.scheme != source.scheme ||
        data.origin.host != source.host ||
        data.origin.port != source.port ||
        data.requestUrl.scheme != source.scheme ||
        data.requestUrl.host != source.host ||
        data.requestUrl.port != source.port ||
        data.requestUrl.path != source.path ||
        data.args.length != 1) {
      return null;
    }
    final value = data.args.single;
    if (value is! num || !value.isFinite || value <= 0 || value > _maxHeight) {
      return null;
    }
    return value.ceilToDouble();
  }

  static final resizeScript = UserScript(
    injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
    forMainFrameOnly: true,
    source:
        '''
(() => {
  if (window !== window.top) return;
  let last = 0, pending = 0, queued = false;
  function flush() {
    queued = false;
    const bridge = window.flutter_inappwebview;
    if (!pending || pending === last || !bridge || !bridge.callHandler) return;
    last = pending;
    bridge.callHandler('$handler', last);
  }
  function report(height) {
    if (!Number.isFinite(height) || height <= 0 || height > $_maxHeight) return;
    pending = Math.ceil(height);
    if (queued || pending === last) return;
    queued = true;
    requestAnimationFrame(flush);
  }
  window.addEventListener('flutterInAppWebViewPlatformReady', flush, {once: true});
  window.addEventListener('message', event => {
    if (event.source !== window || event.origin !== location.origin) return;
    let message = event.data;
    if (typeof message === 'string') {
      try { message = JSON.parse(message); } catch (_) { return; }
    }
    if (message && message.type === 'resize.embed') report(parseInt(message.data, 10));
  });
  // 独立 WebView 没有外部父窗口，部分页面不会发 resize.embed。
  // 只测量卡片边框，不用受视口最小高度影响的 document.scrollHeight。
  function observeCard() {
    const container = document.getElementById('embed-container');
    const card = document.querySelector('[id\$="-embed-wrapper"]') || container;
    if (!card) return;
    const measure = () => report(card.getBoundingClientRect().height);
    measure();
    if (typeof ResizeObserver === 'function') new ResizeObserver(measure).observe(card);
  }
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', observeCard, {once: true});
  } else {
    observeCard();
  }
})();
''',
  );
}
