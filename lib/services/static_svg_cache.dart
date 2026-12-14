import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show WidgetsBinding, WidgetsBindingObserver;

import 'blob_image_cache.dart';
import 'image_http_cache_policy.dart';
import 'prepared_svg.dart';

/// 静态缩略图复用已处理的源码。凭据和新鲜度由下载层核验，纹理与矢量仍走各自的内容缓存。
class StaticSvgCache extends WidgetsBindingObserver {
  StaticSvgCache._();

  static const _maxBytes = 16 << 20;
  static final _recent = <ImageHttpCachePolicy, PreparedSvg>{};
  static final _pending = <Object, Future<PreparedSvg>>{};
  static int _bytes = 0;
  static bool _observing = false;

  static PreparedSvg? peek(String bucket, String url) {
    if (_recent.isEmpty) return null;
    final policy = BlobImageCache.reusableSvgPolicy(bucket, url);
    if (policy == null) return null;
    final hit = _recent.remove(policy);
    if (hit != null) _recent[policy] = hit;
    return hit;
  }

  static Future<PreparedSvg> load(
    Uint8List bytes, {
    required String bucket,
    required String url,
  }) {
    final policy = BlobImageCache.reusableSvgPolicy(bucket, url, bytes: bytes);
    final hit = _recent[policy];
    if (hit != null) return SynchronousFuture(hit);
    // 不可缓存时只合并同一响应实例的并发处理，不按 URL 共享。
    final key = policy ?? bytes;
    return _pending[key] ??= _prepare(bytes, bucket, url, policy).whenComplete(
      () {
        _pending.remove(key);
      },
    );
  }

  static Future<PreparedSvg> _prepare(
    Uint8List bytes,
    String bucket,
    String url,
    ImageHttpCachePolicy? policy,
  ) async {
    final document = await PreparedSvg.fromBytes(bytes);
    if (policy != null &&
        identical(BlobImageCache.reusableSvgPolicy(bucket, url), policy) &&
        document.source.length * 2 <= _maxBytes) {
      if (!_observing) {
        WidgetsBinding.instance.addObserver(StaticSvgCache._());
        _observing = true;
      }
      _recent[policy] = document;
      _bytes += document.source.length * 2;
      while (_recent.length > 128 || _bytes > _maxBytes) {
        _bytes -= _recent.remove(_recent.keys.first)!.source.length * 2;
      }
    }
    return document;
  }

  @override
  void didHaveMemoryPressure() {
    _recent.clear();
    _bytes = 0;
  }
}
