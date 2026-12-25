import 'dart:io' as io;

import 'package:fluxdo_webview/fluxdo_webview.dart';

/// Cookie 完整信息的跨平台抽象。
///
/// 用于 [SessionCookieSentinel] 枚举 cookie 变体时统一描述 cookie。
///
/// 平台差异说明（参见 `docs/cookie-sync-design-v0.4.0.md` §5.4）：
/// - iOS / macOS：所有字段可获取（基于 `WKHTTPCookieStore.getAllCookies()`）
/// - Android（新 WebView，`GET_COOKIE_INFO` 支持）：所有字段可获取
/// - Android（旧 WebView）：仅 [name] / [value] 可保证，其它字段可能为 null
class CookieFullInfo {
  CookieFullInfo({
    required this.name,
    required this.value,
    this.domain,
    this.path,
    this.isSecure,
    this.isHttpOnly,
    this.expiresMillis,
    this.sameSite,
    this.isPartitioned,
  });

  final String name;
  final String value;

  /// cookie 的 Domain 属性；null 表示 host-only cookie，
  /// 或者 Android 旧设备无法获取该字段。
  final String? domain;

  /// cookie 的 Path 属性；null 表示 Android 旧设备无法获取。
  final String? path;

  final bool? isSecure;
  final bool? isHttpOnly;

  /// cookie 过期时间（毫秒时间戳）；
  /// null 表示 session cookie 或 Android 旧设备无法获取。
  final int? expiresMillis;

  /// cookie 的 SameSite 属性 ("Lax" / "Strict" / "None")。
  /// null 表示未设置 (unspecified) 或平台不支持该字段。
  ///
  /// 关键: 没保留这个字段, sweep 把 winner 写回 WV 时会丢, 在
  /// third-party iframe 场景 (如 CF Turnstile challenge widget,
  /// CF 的 cookie 是 SameSite=None) 下 cookie 不被发送, 验证失败。
  final String? sameSite;

  /// 是否为 CHIPS 分区 cookie (Partitioned)。CF 给 cf_clearance 设
  /// SameSite=None; Secure; Partitioned;分区那份在 Android WebView 上删不掉
  /// (Chromium partition-key bug),且本就是合法的跨站共存——sweep 据此豁免,
  /// 不再把它当"重复变体"反复清、空转 nuclear reset。
  /// null = 未知 / 旧 WebView 无法获取该属性。
  final bool? isPartitioned;

  /// 是否为 host-only cookie（[domain] 缺失则视为 host-only）。
  ///
  /// 注意：在 Android 旧设备上，[domain] 可能因为 API 限制而为 null，
  /// 这种情况下无法准确判断是否真为 host-only，需要结合上下文。
  bool get isHostOnly => domain == null || domain!.trim().isEmpty;

  /// 从网页视图的 [Cookie] 转换（iOS / 新 Android）。
  factory CookieFullInfo.fromWebViewCookie(Cookie cookie) {
    return CookieFullInfo(
      name: cookie.name,
      value: cookie.value,
      domain: cookie.domain,
      path: cookie.path,
      isSecure: cookie.isSecure,
      isHttpOnly: cookie.isHttpOnly,
      expiresMillis: cookie.expiresDate,
      sameSite: cookie.sameSite?.value,
      isPartitioned: cookie.isPartitioned,
    );
  }

  /// 从 `dart:io` 的 [io.Cookie] 转换（用于从 jar 中读取）。
  factory CookieFullInfo.fromIoCookie(io.Cookie cookie) {
    return CookieFullInfo(
      name: cookie.name,
      value: cookie.value,
      domain: cookie.domain,
      path: cookie.path,
      isSecure: cookie.secure,
      isHttpOnly: cookie.httpOnly,
      expiresMillis: cookie.expires?.millisecondsSinceEpoch,
    );
  }

  @override
  String toString() {
    return 'CookieFullInfo(name=$name, valueLength=${value.length}, '
        'domain=$domain, path=$path, hostOnly=$isHostOnly, '
        'secure=$isSecure, httpOnly=$isHttpOnly, expires=$expiresMillis, '
        'sameSite=$sameSite, partitioned=$isPartitioned)';
  }
}
