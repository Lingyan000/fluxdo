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
  /// 优先精确匹配发送本轮交互消息的验证 iframe；若 Turnstile iframe 位于
  /// closed shadow root 或嵌套 iframe 中导致查不到，则回退到挑战区 iframe
  /// 及标准尺寸、无 light DOM 子节点与文本的宿主 div。
  static final String locatorScript =
      '''
(function () {
  var MIN_W = ${CfTapPolicy.checkboxMinWidth}, MAX_H = ${CfTapPolicy.checkboxMaxHeight};
  var MIN_HOST_H = ${CfTapPolicy.shadowHostMinHeight};
  var LEFT = ${CfTapPolicy.checkboxLeft}, LEFT_RATIO = ${CfTapPolicy.checkboxLeftRatio};
  var JITTER = ${CfTapPolicy.checkboxJitter};
  var CHALLENGE = '#challenge-form, #challenge-running, #challenge-stage';
  function fail(reason) { return JSON.stringify({ok: false, reason: reason}); }
  if (typeof window._cf_chl_opt === 'undefined' && !document.querySelector(CHALLENGE)) {
    return fail('not_challenge');
  }
  var source = window.__fluxdoCfInteractionSource;
  if (!source) return fail('not_found');
  // 验证页注入的 DOM 遮罩（__fluxdoCfMask）会挡住勾选框。未露页时用户看到的是
  // Flutter 层的加载界面或页面在屏幕外，撤掉它不会露出页面；导航时 notifyNav
  // 会再强制盖上。
  try { if (window.__fluxdoHideCfMask) window.__fluxdoHideCfMask(); } catch (_) {}
  var vv = window.visualViewport;
  var ox = vv ? (vv.offsetLeft || 0) : 0, oy = vv ? (vv.offsetTop || 0) : 0;
  var vw = vv && vv.width > 0 ? vv.width : (innerWidth || 0);
  var vh = vv && vv.height > 0 ? vv.height : (innerHeight || 0);
  if (vw <= 0 || vh <= 0) return fail('no_viewport');

  function shown(el) {
    if (!el) return false;
    var r = el.getBoundingClientRect();
    if (r.width < 8 || r.height < 8) return false;
    var s = getComputedStyle(el);
    return s.display !== 'none' && s.visibility !== 'hidden' && s.opacity !== '0';
  }
  function standard(el) {
    var r = el.getBoundingClientRect();
    return r.width >= MIN_W && r.height > 0 && r.height <= MAX_H;
  }
  function isShadowHost(el) {
    if (!el || el.children.length !== 0) return false;
    if (el.textContent && el.textContent.trim()) return false;
    var r = el.getBoundingClientRect();
    return r.width >= MIN_W && r.height >= MIN_HOST_H && r.height <= MAX_H;
  }
  function inspect(el, label, allowContained) {
    if (!shown(el)) return {ok: false, visible: false, reason: 'not_found'};
    if (!standard(el)) return {ok: false, visible: true, reason: 'odd_size'};
    var r = el.getBoundingClientRect();
    var baseCx = r.left + Math.min(LEFT, r.width * LEFT_RATIO);
    var baseCy = r.top + r.height / 2;
    var jx = (Math.random() * 2 - 1) * JITTER;
    var jy = (Math.random() * 2 - 1) * JITTER;
    var maxX = r.left + r.width - 8;
    var maxY = r.top + r.height - 8;
    var cx = Math.max(r.left + 8, Math.min(maxX, baseCx + jx));
    var cy = Math.max(r.top + 8, Math.min(maxY, baseCy + jy));
    if (cx < ox || cy < oy || cx >= ox + vw || cy >= oy + vh) {
      return {ok: false, visible: true, reason: 'out_of_viewport'};
    }
    var hit = document.elementFromPoint(cx, cy);
    if (hit !== el && !(allowContained && hit && el.contains(hit))) {
      return {
        ok: false,
        visible: true,
        reason: hit && hit.id === '__fluxdoCfMask' ? 'masked' : 'occluded'
      };
    }
    return {
      ok: true,
      result: JSON.stringify({
        ok: true, x: cx - ox, y: cy - oy, vw: vw, vh: vh, source: label
      })
    };
  }

  // 优先精确匹配发出本轮交互消息的验证 iframe；一旦命中就只认它，不再退回兜底。
  var challengeFrames = document.querySelectorAll('iframe[src^="https://challenges.cloudflare.com/"]');
  for (var f = 0; f < challengeFrames.length; f++) {
    if (challengeFrames[f].contentWindow === source) {
      var matched = inspect(challengeFrames[f], 'iframe', false);
      return matched.ok ? matched.result : fail(matched.reason);
    }
  }

  function isMismatchedChallengeFrame(el) {
    for (var m = 0; m < challengeFrames.length; m++) {
      if (challengeFrames[m] === el) return true;
    }
    return false;
  }

  var candidates = [];
  var iframes = document.querySelectorAll(
    '#challenge-stage iframe, #challenge-form iframe, #challenge-running iframe, ' +
    'iframe[src*="challenges.cloudflare.com"], iframe[src*="challenge-platform"], ' +
    '.cf-turnstile iframe');
  for (var i = 0; i < iframes.length; i++) {
    if (isMismatchedChallengeFrame(iframes[i])) continue;
    candidates.push([iframes[i], 'iframe']);
  }
  // closed shadow root 的宿主：没有 light DOM 子节点与文本、尺寸是标准控件。
  // 优先挑战容器内的宿主 div，再回退扫整页兼容容器类名变动。
  var seenHosts = [];
  function addHosts(list) {
    for (var j = 0; j < list.length; j++) {
      var host = list[j];
      if (!isShadowHost(host)) continue;
      if (seenHosts.indexOf(host) !== -1) continue;
      seenHosts.push(host);
      candidates.push([host, 'shadow-host']);
    }
  }
  addHosts(document.querySelectorAll(
    '#challenge-stage div, #challenge-form div, #challenge-running div, .cf-turnstile div'));
  addHosts(document.querySelectorAll('div'));
  var sawWidget = false, lastReason = 'not_found';
  for (var k = 0; k < candidates.length; k++) {
    var checked = inspect(candidates[k][0], candidates[k][1], true);
    if (checked.ok) return checked.result;
    if (checked.visible) {
      sawWidget = true;
      lastReason = checked.reason;
    }
  }
  return fail(sawWidget ? lastReason : 'not_found');
})()
''';
}
