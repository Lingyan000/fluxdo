import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'cf_auto_tapper.dart';
import 'cf_tap_policy.dart';

/// 设置「自动点击验证勾选框」的运行时状态（默认关闭）。
///
/// 由 PreferencesNotifier 在加载与修改设置时同步；验证页每次要点之前读 [active]。
class CfAutoTap {
  const CfAutoTap._();

  /// 用户是否在设置里开启
  static bool enabled = false;

  @visibleForTesting
  static bool? debugSupportedOverride;

  /// 当前平台能不能替用户点（目前只有 Android 有原生通道）
  static bool get isSupported =>
      debugSupportedOverride ?? (!kIsWeb && io.Platform.isAndroid);

  /// 开启且当前平台支持
  static bool get active => enabled && isSupported;
}

/// 替用户点 Turnstile 勾选框的平台层：页面里定位勾选框、经原生通道往
/// 指定的 WebView 送一次点按。流程控制见 [CfAutoTapper]。
class CfNativeClick {
  const CfNativeClick._();

  static const _channel = MethodChannel('com.fluxdo/cf_native_click');

  /// 在挑战页里找勾选框，并确认那个点上没被别的东西盖住
  static Future<CfTapLocation> locate(InAppWebViewController controller) async {
    try {
      final raw = await controller.evaluateJavascript(source: locatorScript);
      return decodeLocation(raw);
    } catch (e) {
      return CfTapLocation.unavailable('script_error: $e');
    }
  }

  /// 往 [viewId] 对应的 WebView 送一次点按；找不到这个 WebView 就不点
  static Future<CfTapDispatch> tap({
    required int viewId,
    required double nx,
    required double ny,
  }) async {
    if (!CfAutoTap.isSupported) {
      return const CfTapDispatch.failed('unsupported');
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('tap', {
        'viewId': viewId,
        'nx': nx,
        'ny': ny,
      });
      if (raw is Map && raw['ok'] == true) return const CfTapDispatch.ok();
      final reason = raw is Map ? raw['reason']?.toString() : null;
      return CfTapDispatch.failed(reason ?? 'unknown');
    } on MissingPluginException {
      return const CfTapDispatch.failed('no_plugin');
    } on PlatformException catch (e) {
      return CfTapDispatch.failed('${e.code}: ${e.message}');
    }
  }

  /// 解析定位脚本的返回值。Android 上 evaluateJavascript 可能多包一层 JSON 字符串。
  static CfTapLocation decodeLocation(Object? raw) {
    Object? value = raw;
    for (var depth = 0; depth < 2 && value is String; depth++) {
      try {
        value = jsonDecode(value);
      } catch (_) {
        return const CfTapLocation.unavailable('bad_result');
      }
    }
    if (value is! Map) return const CfTapLocation.unavailable('bad_result');
    if (value['ok'] != true) {
      return CfTapLocation.unavailable(
        value['reason']?.toString() ?? 'unknown',
      );
    }
    final x = (value['x'] as num?)?.toDouble();
    final y = (value['y'] as num?)?.toDouble();
    final vw = (value['vw'] as num?)?.toDouble();
    final vh = (value['vh'] as num?)?.toDouble();
    if (x == null ||
        y == null ||
        vw == null ||
        vh == null ||
        vw <= 0 ||
        vh <= 0) {
      return const CfTapLocation.unavailable('bad_result');
    }
    final nx = x / vw;
    final ny = y / vh;
    if (nx <= 0 || nx >= 1 || ny <= 0 || ny >= 1) {
      return const CfTapLocation.unavailable('out_of_viewport');
    }
    return CfTapLocation.point(
      nx: nx,
      ny: ny,
      source: value['source']?.toString() ?? 'unknown',
    );
  }

  /// 勾选框的点击点只在这里算：找控件 → 按 [CfTapPolicy.checkboxOffset] 的规则
  /// 取勾选框中心 → 用 elementFromPoint 确认这个点落在控件上（没被验证页的 DOM
  /// 遮罩或别的元素盖住）。返回相对 visualViewport 的 CSS 像素坐标。
  ///
  /// 只认发送本轮交互消息的验证 iframe。封闭的 Shadow DOM 内无法确认目标时，
  /// 交给用户操作，不根据外层容器的尺寸猜测。
  static final String locatorScript =
      '''
(function () {
  var MIN_W = ${CfTapPolicy.checkboxMinWidth}, MAX_H = ${CfTapPolicy.checkboxMaxHeight};
  var LEFT = ${CfTapPolicy.checkboxLeft}, LEFT_RATIO = ${CfTapPolicy.checkboxLeftRatio};
  var CHALLENGE = '#challenge-form, #challenge-running, #challenge-stage';
  function fail(reason) { return JSON.stringify({ok: false, reason: reason}); }
  if (typeof window._cf_chl_opt === 'undefined' && !document.querySelector(CHALLENGE)) {
    return fail('not_challenge');
  }
  var source = window.__fluxdoCfInteractionSource;
  if (!source) return fail('not_found');
  var frames = document.querySelectorAll('iframe[src^="https://challenges.cloudflare.com/"]');
  var el = Array.from(frames).find(function(frame) { return frame.contentWindow === source; });
  if (!el) return fail('not_found');
  // 验证页注入的 DOM 遮罩（__fluxdoCfMask）会挡住勾选框。未露页时用户看到的是
  // Flutter 层的加载界面或页面在屏幕外，撤掉它不会露出页面；导航时 notifyNav
  // 会再强制盖上。
  try { if (window.__fluxdoHideCfMask) window.__fluxdoHideCfMask(); } catch (_) {}
  var vv = window.visualViewport;
  var ox = vv ? (vv.offsetLeft || 0) : 0, oy = vv ? (vv.offsetTop || 0) : 0;
  var vw = vv && vv.width > 0 ? vv.width : (innerWidth || 0);
  var vh = vv && vv.height > 0 ? vv.height : (innerHeight || 0);
  if (vw <= 0 || vh <= 0) return fail('no_viewport');

  var r = el.getBoundingClientRect();
  var s = getComputedStyle(el);
  if (s.display === 'none' || s.visibility === 'hidden' || s.opacity === '0') {
    return fail('not_found');
  }
  if (r.width < MIN_W || r.height < 8 || r.height > MAX_H) return fail('odd_size');
  var cx = r.left + Math.min(LEFT, r.width * LEFT_RATIO);
  var cy = r.top + r.height / 2;
  if (cx < ox || cy < oy || cx >= ox + vw || cy >= oy + vh) {
    return fail('out_of_viewport');
  }
  var hit = document.elementFromPoint(cx, cy);
  if (hit !== el) {
    return fail(hit && hit.id === '__fluxdoCfMask' ? 'masked' : 'occluded');
  }
  return JSON.stringify({ok: true, x: cx - ox, y: cy - oy, vw: vw, vh: vh, source: 'iframe'});
})()
''';
}
