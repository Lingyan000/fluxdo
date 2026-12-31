import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';

import 'blob_image_cache.dart';

/// 按来源共享站点图标。打开收藏、历史或标签页只读本地缓存，不重新访问这些网站。
class BrowserFavicons {
  static final instance = BrowserFavicons();

  static const _bucket = BlobImageCache.externalBucket;
  static const _size = 64;
  static const _maxBytes = 24 * 1024;
  final _entries = <String, _SiteIcon>{};

  static String? _origin(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    return uri.origin;
  }

  ValueListenable<Uint8List?>? lookup(String url) {
    final origin = _origin(url);
    return origin == null ? null : _entry(origin);
  }

  _SiteIcon _entry(String origin) {
    final existing = _entries.remove(origin);
    if (existing != null) return _entries[origin] = existing;
    if (_entries.length >= 128) {
      final oldest = _entries.keys
          .where((key) => !_entries[key]!.busy)
          .firstOrNull;
      if (oldest != null) _entries.remove(oldest);
    }
    final entry = _entries[origin] = _SiteIcon('browser-icon:$origin/icon.png');
    unawaited(entry.restore());
    return entry;
  }

  /// 仅在网页可用时交给原 WebView 加载与栅格化，沿用网页的资源和跨域策略。
  Future<void> capture(
    WebViewController controller,
    String url, {
    required bool Function() isCurrent,
  }) async {
    final origin = _origin(url);
    if (origin == null) return;
    final icon = _entry(origin);
    if (icon.recent) return;
    final revision = ++icon.revision;
    try {
      final reply = await controller
          .callAsyncJavaScript(
            functionBody: _readIcon,
            arguments: {'expectedOrigin': origin, 'side': _size},
          )
          .timeout(const Duration(seconds: 6), onTimeout: () => null);
      if (reply == null ||
          reply.error != null ||
          revision != icon.revision ||
          !isCurrent()) {
        return;
      }
      final encoded = reply.value;
      if (encoded is! String || encoded.length > _maxBytes * 4 ~/ 3) return;
      final bytes = base64Decode(encoded);
      if (!_valid(bytes)) return;
      icon.refreshed = Stopwatch()..start();
      if (listEquals(icon.value, bytes)) return;
      icon.value = bytes;
      await BlobImageCache.write(_bucket, icon.key, bytes);
    } catch (_) {
      // 页面提前切走、脚本被禁用或缓存不可写时保留最后可用的图标。
    }
  }

  // 网页脚本的返回值不可信，只接受固定尺寸的小图，实际解码失败由控件回退。
  static bool _valid(Uint8List bytes) {
    if (bytes.length < 33 || bytes.length > _maxBytes) return false;
    final data = ByteData.sublistView(bytes);
    return data.getUint32(0) == 0x89504e47 &&
        data.getUint32(4) == 0x0d0a1a0a &&
        data.getUint32(12) == 0x49484452 &&
        data.getUint32(16) == _size &&
        data.getUint32(20) == _size;
  }

  // 先取与当前媒体条件匹配的站点图标，兼容相对路径、内嵌图片、矢量和触摸图标。
  // 不把当前网页地址交给图标代理，也不从应用网络层替页面发出带身份的请求。
  static const _readIcon = r'''
if (location.origin !== expectedOrigin) return null;
const links = [];
for (const link of document.querySelectorAll('link[rel][href]')) {
  const rel = link.rel.toLowerCase().split(/\s+/);
  const standard = rel.includes('icon');
  if (!standard && !rel.some(r => r === 'apple-touch-icon' || r === 'apple-touch-icon-precomposed')) continue;
  if (!link.getAttribute('href').trim() || (link.media && !matchMedia(link.media).matches)) continue;
  try {
    const url = new URL(link.href, document.baseURI);
    if (!['http:', 'https:', 'data:', 'blob:'].includes(url.protocol) ||
        (url.protocol === 'data:' && !/^data:image\//i.test(url.href)) ||
        url.username || url.password) continue;
    const sizes = link.getAttribute('sizes') || '';
    const large = sizes === 'any' || link.type === 'image/svg+xml' ||
        sizes.split(/\s+/).some(size => parseInt(size, 10) >= side);
    links.push({url: url.href, rank: (standard ? 2 : 0) + (large ? 1 : 0)});
  } catch (_) {}
}
links.sort((a, b) => b.rank - a.rank);
const sources = [...new Set(links.map(link => link.url))].slice(0, 3);
const fallback = new URL('/favicon.ico', location.origin).href;
if (!sources.includes(fallback)) sources.push(fallback);
for (const source of sources) {
  const result = await new Promise(resolve => {
    const img = new Image();
    const finish = value => {
      clearTimeout(timer);
      img.onload = img.onerror = null;
      resolve(value);
    };
    const timer = setTimeout(() => finish(null), 1200);
    img.referrerPolicy = 'no-referrer';
    img.crossOrigin = 'anonymous';
    img.onerror = () => finish(null);
    img.onload = () => {
      try {
        const canvas = document.createElement('canvas');
        canvas.width = canvas.height = side;
        const ctx = canvas.getContext('2d');
        const scale = side / Math.max(img.naturalWidth, img.naturalHeight);
        const w = img.naturalWidth * scale, h = img.naturalHeight * scale;
        if (!w || !h) return finish(null);
        ctx.drawImage(img, (side - w) / 2, (side - h) / 2, w, h);
        finish(canvas.toDataURL('image/png').split(',')[1]);
      } catch (_) { finish(null); }
    };
    img.src = source;
  });
  if (result) return result;
}
return null;
''';
}

class _SiteIcon extends ValueNotifier<Uint8List?> {
  _SiteIcon(this.key) : super(null);

  final String key;
  int revision = 0;
  Stopwatch? refreshed;

  bool get busy => hasListeners;
  bool get recent =>
      refreshed != null && refreshed!.elapsed < const Duration(minutes: 30);

  Future<void> restore() async {
    try {
      final bytes = await BlobImageCache.read(BrowserFavicons._bucket, key);
      if (bytes != null && value == null && BrowserFavicons._valid(bytes)) {
        value = bytes;
      }
    } catch (_) {
      // 本地缓存可能已被系统清理。
    }
  }
}
