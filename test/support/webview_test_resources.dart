import 'dart:io' show Platform;

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/webview_settings.dart';
import 'package:fluxdo/services/windows_webview_environment_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 测试中用资源路径标识脚本，并在 Windows 上隔离真实 WebView2 环境。
Future<void> prepareTestWebViewResources() async {
  WebViewSettings.debugPolyfillAssetLoader = (path) async => path;
  addTearDown(WebViewSettings.resetPolyfillForTesting);
  if (Platform.isWindows) {
    SharedPreferences.setMockInitialValues({});
    final service = WindowsWebViewEnvironmentService.instance;
    service.debugUserDataFolderOverride = () async => 'C:/fake/webview2';
    service.debugCreateEnvironmentOverride = (_) async =>
        WebViewEnvironment.fromPlatform(platform: _TestEnvironment());
    addTearDown(service.resetForTesting);
  }
  expect(await WebViewSettings.ensureWebViewReady(), isTrue);
}

class _TestEnvironment extends PlatformWebViewEnvironment {
  _TestEnvironment()
    : super.implementation(const PlatformWebViewEnvironmentCreationParams());
}
