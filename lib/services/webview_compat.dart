import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../constants.dart';

/// 仅供运行 Discourse 的文档使用。依据系统内核版本跳过不需要的资源，
/// 旧版和无法识别版本的内核再由脚本同步检查原生能力。
enum WebViewCompat {
  native([]),
  legacy([apis]),
  legacyWithImportMaps([apis, importMaps]);

  const WebViewCompat(this.assets);
  final List<String> assets;
  static const apis = 'assets/polyfill/compat-polyfill.js';
  static const importMaps = 'assets/polyfill/compat-importmaps.js';

  static Future<String?> _readVersion(TargetPlatform platform) async {
    switch (platform) {
      case TargetPlatform.android:
        return (await InAppWebViewController.getCurrentWebViewPackage())
            ?.versionName;
      case TargetPlatform.windows:
        return WebViewEnvironment.getAvailableVersion();
      case TargetPlatform.iOS:
      case TargetPlatform.macOS:
        return AppConstants.readSafariProductVersion();
      case TargetPlatform.linux:
      case TargetPlatform.fuchsia:
        // WebKitGTK 的版本与 Safari 产品版本不能直接对应。
        return null;
    }
  }

  static Future<WebViewCompat> resolve({
    Future<String?> Function()? versionReader,
  }) async {
    final platform = defaultTargetPlatform;
    try {
      final version = await (versionReader?.call() ?? _readVersion(platform))
          .timeout(const Duration(milliseconds: 300));
      return forVersion(platform, version);
    } catch (_) {
      // 插件未注册、系统接口不可用或超时都不应阻塞首个页面。
      return legacyWithImportMaps;
    }
  }

  @visibleForTesting
  static WebViewCompat forVersion(TargetPlatform platform, String? version) {
    if (version == null) return legacyWithImportMaps;
    // Discourse 浏览器检测涉及相对颜色、子网格等。模块映射更早已有原生支持。
    // https://meta.discourse.org/t/358131
    switch (platform) {
      case TargetPlatform.android:
      case TargetPlatform.windows:
        final match = RegExp(r'^(\d{2,3})\.\d+\.\d+\.\d+$').firstMatch(version);
        if (match == null) return legacyWithImportMaps;
        final major = int.parse(match[1]!);
        if (major >= 119) return native;
        if (major >= 89) return legacy;
      case TargetPlatform.iOS:
      case TargetPlatform.macOS:
        final match = RegExp(r'^(\d{1,2})\.(\d{1,2})(?:\.\d+)*$')
            .firstMatch(version);
        if (match == null) return legacyWithImportMaps;
        final major = int.parse(match[1]!);
        final minor = int.parse(match[2]!);
        if (major > 16 || (major == 16 && minor >= 7)) return native;
        if (major == 16 && minor >= 4) return legacy;
      case TargetPlatform.linux:
      case TargetPlatform.fuchsia:
        return legacyWithImportMaps;
    }
    return legacyWithImportMaps;
  }
}
