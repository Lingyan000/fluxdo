import 'dart:io' show Platform;

import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/webview_settings.dart';
import 'package:fluxdo/services/windows_webview_environment_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 测试中用资源路径标识脚本，并在 Windows 上隔离真实 WebView2 环境。
Future<void> prepareTestWebViewResources() async {
  WebViewSettings.debugWebViewVersionReader = () async => null;
  WebViewSettings.debugPolyfillAssetLoader = (path) async => path;
  addTearDown(WebViewSettings.resetPolyfillForTesting);
  if (Platform.isWindows) {
    SharedPreferences.setMockInitialValues({});
    final service = WindowsWebViewEnvironmentService.instance;
    service.debugUserDataFolderOverride = () async => 'C:/fake/webview2';
    service.debugCreateEnvironmentOverride = (_) async => WebViewEnvironment();
    addTearDown(service.resetForTesting);
  }
  expect(await WebViewSettings.ensureWebViewReady(), isTrue);
}
