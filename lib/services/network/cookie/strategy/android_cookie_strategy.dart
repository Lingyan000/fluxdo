import 'package:flutter/foundation.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';

import '../raw_cookie_writer.dart';
import 'default_cookie_strategy.dart';

/// Android 的批量同步共用一次 Cookie 读取。直接查询和批量查询复用同一套原生解析。
class AndroidCookieStrategy extends DefaultCookieStrategy {
  @override
  Future<List<Cookie>> readCookiesFromWebView(
    CookieManager cookieManager,
    String url,
  ) async {
    try {
      final infos = await RawCookieWriter.instance.getAllCookieInfos(url);
      return infos
          .map(
            (info) => Cookie(
              name: info.name,
              value: info.value,
              domain: info.domain,
              path: info.path,
              isSecure: info.isSecure,
              isHttpOnly: info.isHttpOnly,
              expiresDate: info.expiresMillis,
              sameSite: WebCookieSameSite.fromValue(info.sameSite),
              isPartitioned: info.isPartitioned,
            ),
          )
          .toList(growable: false);
    } catch (e) {
      debugPrint(
        '[CookieStrategy][Android] raw_cookie 读取失败,回退插件通道: $e',
      );
      return super.readCookiesFromWebView(cookieManager, url);
    }
  }

  @override
  Future<void> clearWebViewCookies(
    CookieManager cookieManager,
    Set<String> knownHosts,
  ) async {
    // deleteAllCookies 可能 ANR，加 timeout
    try {
      await cookieManager
          .deleteAllCookies()
          .timeout(const Duration(seconds: 5));
    } catch (e) {
      debugPrint('[CookieStrategy][Android] deleteAllCookies failed/timeout: $e');
    }

    // 补充逐 host 精确删除残留 cookie（deleteAllCookies 在 Android 上可能不彻底）
    for (final host in knownHosts) {
      try {
        final url = Uri.parse('https://$host');
        final remaining = await cookieManager.getCookies(url: url);
        for (final wc in remaining) {
          await cookieManager.deleteCookie(
            url: url,
            name: wc.name,
            domain: wc.domain,
            path: wc.path ?? '/',
          );
        }
      } catch (e) {
        debugPrint('[CookieStrategy][Android] per-host delete failed for $host: $e');
      }
    }
  }
}
