part of '../fluxdo_webview.dart';

/// Windows 的一个独立数据目录。探针与登录页面不得共用默认配置。
class WebViewEnvironmentSettings {
  const WebViewEnvironmentSettings({
    this.userDataFolder,
    this.additionalBrowserArguments,
  });
  final String? userDataFolder;
  final String? additionalBrowserArguments;
}

class WebViewEnvironment {
  WebViewEnvironment() : id = ++_nextId;
  final int id;
  Future<void>? _closing;

  static Future<WebViewEnvironment> create({
    required WebViewEnvironmentSettings settings,
  }) async {
    final env = WebViewEnvironment();
    await _engine.invokeMethod<void>('createEnvironment', {
      'id': env.id,
      'folder': settings.userDataFolder,
      'arguments': settings.additionalBrowserArguments,
    });
    return env;
  }

  static Future<String?> getAvailableVersion() =>
      _engine.invokeMethod<String>('version');
  Future<void> dispose() =>
      _closing ??= _engine.invokeMethod<void>('disposeEnvironment', id);
}

enum WebCookieSameSite {
  lax('Lax'),
  strict('Strict'),
  none('None');

  const WebCookieSameSite(this.value);
  final String value;
  static WebCookieSameSite? fromValue(String? value) =>
      switch (value?.toLowerCase()) {
        'strict' => strict,
        'lax' => lax,
        'none' => none,
        _ => null,
      };
}

class Cookie {
  const Cookie({
    required this.name,
    required this.value,
    this.domain,
    this.path,
    this.expiresDate,
    this.isSecure,
    this.isHttpOnly,
    this.sameSite,
    this.isPartitioned,
  });
  final String name, value;
  final String? domain, path;
  final int? expiresDate;
  final bool? isSecure, isHttpOnly, isPartitioned;
  final WebCookieSameSite? sameSite;

  factory Cookie._read(_Map data) => Cookie(
    name: data['name'] as String,
    value: data['value'] as String,
    domain: data['domain'] as String?,
    path: data['path'] as String?,
    expiresDate: (data['expiresMillis'] as num?)?.toInt(),
    isSecure: data['isSecure'] as bool?,
    isHttpOnly: data['isHttpOnly'] as bool?,
    isPartitioned: data['partitioned'] as bool?,
    sameSite: WebCookieSameSite.fromValue(data['sameSite'] as String?),
  );
}

/// 一切 Cookie 操作显式携带环境。失效的环境由原生层拒绝，不回落到默认目录。
class CookieManager {
  const CookieManager([this.webViewEnvironment]);
  final WebViewEnvironment? webViewEnvironment;
  static CookieManager instance({WebViewEnvironment? webViewEnvironment}) =>
      WebViewPlatform.instance.createCookieManager(webViewEnvironment);

  Future<List<Cookie>> _list(Uri? url) async {
    final items = await _engine.invokeListMethod<_Map>('cookies', {
      'env': webViewEnvironment?.id,
      'url': url?.toString(),
    });
    return [for (final item in items ?? const <_Map>[]) Cookie._read(item)];
  }

  Future<List<Cookie>> getAllCookies() => _list(null);
  Future<List<Cookie>> getCookies({required Uri url}) => _list(url);
  Future<Cookie?> getCookie({required Uri url, required String name}) async {
    final items = await getCookies(url: url);
    return items.where((c) => c.name == name).firstOrNull;
  }

  Future<bool> _write(String method, Map<String, Object?> args) async =>
      await _engine.invokeMethod<bool>(method, {
        'env': webViewEnvironment?.id,
        ...args,
      }) ??
      false;

  Future<bool> setCookie({
    required Uri url,
    required String name,
    required String value,
    String? domain,
    String path = '/',
    int? expiresDate,
    int? maxAge,
    bool? isSecure,
    bool? isHttpOnly,
    WebCookieSameSite? sameSite,
  }) {
    if (name.isEmpty ||
        name.contains('=') ||
        [
          name,
          value,
          domain,
          path,
        ].any((s) => s?.contains(RegExp(r'[;\r\n\x00]')) ?? false)) {
      throw ArgumentError('Cookie 中包含非法字符');
    }
    return _write('setCookie', {
      'url': url.toString(),
      'host': url.host,
      'name': name,
      'value': value,
      'domain': domain,
      'path': path,
      'expiresMillis': maxAge == null
          ? expiresDate
          : DateTime.now().millisecondsSinceEpoch + maxAge * 1000,
      'isSecure': isSecure,
      'isHttpOnly': isHttpOnly,
      'sameSite': sameSite?.value,
    });
  }

  Future<bool> deleteCookie({
    required Uri url,
    required String name,
    String path = '/',
    String? domain,
  }) => _write('deleteCookie', {
    'url': url.toString(),
    'host': url.host,
    'name': name,
    'domain': domain,
    'path': path,
  });
  Future<bool> deleteAllCookies() => _write('clearCookies', {});
}

enum WebViewFeature {
  proxyOverride,
  reverseBypass;

  static Future<bool> isFeatureSupported(WebViewFeature feature) async =>
      await _engine.invokeMethod<bool>('supports', feature.name) ?? false;
}

enum ProxySchemeFilter { https, all }

class ProxyRule {
  const ProxyRule({
    required this.url,
    this.schemeFilter = ProxySchemeFilter.all,
    this.matchDomains = const [],
  });
  final String url;
  final ProxySchemeFilter schemeFilter;
  final List<String> matchDomains;
}

class ProxySettings {
  const ProxySettings({
    required this.proxyRules,
    this.bypassRules = const [],
    this.removeImplicitRules = false,
    this.reverseBypassEnabled = false,
  });
  final List<ProxyRule> proxyRules;
  final List<String> bypassRules;
  final bool removeImplicitRules, reverseBypassEnabled;
}

class ProxyController {
  const ProxyController._();
  static ProxyController instance() => const ProxyController._();

  /// iOS 仅在当前实例使用代理时将该证书作为附加信任锚。
  Future<bool> setProxyCertificate(String? pem) async =>
      await _engine.invokeMethod<bool>('proxyCertificate', pem) ?? false;

  Future<void> setProxyOverride({required ProxySettings settings}) =>
      _engine.invokeMethod<void>('proxy', {
        'rules': [
          for (final r in settings.proxyRules)
            {
              'url': r.url,
              'scheme': r.schemeFilter.name,
              'domains': r.matchDomains,
            },
        ],
        'bypass': settings.bypassRules,
        'reverse': settings.reverseBypassEnabled,
        'removeImplicit': settings.removeImplicitRules,
      });
  Future<void> clearProxyOverride() => _engine.invokeMethod<void>('proxy');
}
