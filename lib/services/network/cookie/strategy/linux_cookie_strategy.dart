import 'package:flutter/foundation.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';

import '../cookie_jar_service.dart';
import 'default_cookie_strategy.dart';

/// Linux 需要同步主站不同路径下的 Cookie，先读取整个会话，再按域名筛选。
class LinuxCookieStrategy extends DefaultCookieStrategy {
  @override
  Future<List<Cookie>> readCookiesFromWebView(
    CookieManager cookieManager,
    String url,
  ) async {
    try {
      final allCookies = await cookieManager.getAllCookies();
      return allCookies
          .where((c) => CookieJarService.matchesAppHost(c.domain))
          .toList();
    } catch (e) {
      debugPrint('[CookieStrategy][Linux] getAllCookies failed, falling back: $e');
      return super.readCookiesFromWebView(cookieManager, url);
    }
  }
}
