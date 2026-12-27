import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/constants.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('fluxdo/webview');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late SharedPreferences prefs;

  setUp(() async {
    AppConstants.resetUserAgentForTesting();
    // Windows 有单独的读取流程，测试时也走插件的默认标识接口。
    if (Platform.isWindows) {
      AppConstants.debugRuntimeUaFetcher =
          WebViewController.getDefaultUserAgent;
    }
    AppConstants.debugSafariVersionReader = () async => null;
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    AppConstants.resetUserAgentForTesting();
  });

  Future<String?> refresh() =>
      AppConstants.refreshUserAgentInBackground(prefs: prefs);

  test('WebView 默认标识返回非空字符串时能写入缓存并在下次启动读取', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'userAgent');
      return 'Fixture';
    });
    final value = await refresh();
    expect(value, startsWith('Fixture'));
    expect(prefs.getString(AppConstants.cachedUserAgentPrefKey), value);
    AppConstants.resetUserAgentForTesting();
    expect(AppConstants.initUserAgentFromCache(prefs), isTrue);
    expect(AppConstants.initializedUserAgent, value);
  });

  testWidgets('超时后允许重试，迟到的旧结果不能覆盖新值', (tester) async {
    final lateReply = Completer<String>();
    messenger.setMockMethodCallHandler(channel, (_) => lateReply.future);
    AppConstants.debugWebViewUaTimeout = const Duration(seconds: 1);
    final pending = refresh();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(await pending, isNull);
    expect(prefs.containsKey(AppConstants.cachedUserAgentPrefKey), isFalse);

    messenger.setMockMethodCallHandler(channel, (_) async => 'New');
    final saved = await refresh();
    expect(saved, startsWith('New'));
    lateReply.complete('Old');
    await tester.pump();
    expect(AppConstants.initializedUserAgent, saved);
    expect(prefs.getString(AppConstants.cachedUserAgentPrefKey), saved);
  });

  test('插件报错或返回空值时保留上次有效的缓存', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => 'Previous');
    final saved = await refresh();
    expect(saved, startsWith('Previous'));
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(code: 'unavailable'),
    );
    expect(await refresh(), isNull);
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    expect(await refresh(), isNull);
    expect(prefs.getString(AppConstants.cachedUserAgentPrefKey), saved);
    expect(AppConstants.initializedUserAgent, saved);
  });
}
