import 'dart:async';

import '../helpers/flux_button_finder.dart';
import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/main.dart' show MainApp, androidMiniAppWindowMain;
import 'package:fluxdo/modules/mini_apps/mini_app_window_startup.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_icon_finder.dart';

void main() {
  testWidgets('独立窗口向系统提交小程序名称，主题切换后保持身份', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    final titles = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemChrome.setApplicationSwitcherDescription') {
          titles.add((call.arguments as Map)['label'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MainApp(
          windowTitle: '软块合成',
          windowHome: FluxScaffold(body: Text('运行内容')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final content = tester.element(find.text('运行内容'));
    expect(
      IconTheme.of(content).opticalSize,
      FluxTheme.of(content).iconTheme.opticalSize,
    );
    expect(titles, isNotEmpty);
    expect(titles.toSet(), {'软块合成'});
    container.read(themeProvider.notifier).setThemeMode(FluxThemeMode.dark);
    await tester.pumpAndSettle();
    expect(titles.toSet(), {'软块合成'});
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('启动未完成也绘制加载和关闭入口，完成后交给运行页', (tester) async {
    final initialize = Completer<Widget>();
    var closes = 0;
    await tester.pumpWidget(
      MiniAppWindowStartup(
        initialize: () => initialize.future,
        onClose: () => closes++,
      ),
    );
    expect(find.byType(FluxSpinner), findsOneWidget);
    expect(find.byType(AppCloseButton), findsOneWidget);
    await tester.tap(find.byType(AppCloseButton));
    expect(closes, 1);
    await tester.binding.handlePopRoute();
    expect(closes, 2);
    initialize.complete(
      AppWindow(
        navigatorKey: navigatorKey,
        home: const FluxScaffold(body: Text('完整运行页')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('完整运行页'), findsOneWidget);
    expect(find.byType(FluxSpinner), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首帧前初始化失败可见可重试，重试成功替换错误页', (tester) async {
    var attempts = 0;
    final retry = Completer<Widget>();
    await tester.pumpWidget(
      MiniAppWindowStartup(
        initialize: () {
          attempts++;
          return attempts == 1
              ? Future.error(PlatformException(code: 'BOOTSTRAP_FAILED'))
              : retry.future;
        },
        onClose: () {},
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(FluxEmptyState), findsOneWidget);
    final errorIcon = tester.element(findAppIcon(AppIcons.error));
    expect(IconTheme.of(errorIcon).size, 48);
    expect(IconTheme.of(errorIcon).opticalSize, 24);
    await tester.tap(findFluxButton(FluxButtonVariant.filled));
    await tester.pump();
    expect(attempts, 2);
    expect(find.byType(FluxSpinner), findsOneWidget);
    retry.complete(const AppWindow(home: Text('已恢复')));
    await tester.pumpAndSettle();
    expect(find.text('已恢复'), findsOneWidget);
    expect(find.byType(FluxEmptyState), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android 根入口不等待宿主首个请求；无响应在超时后显示错误', (tester) async {
    const bridge = MethodChannel('com.fluxdo/mini_app_windows');
    final launch = Completer<String?>();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(bridge, (
      call,
    ) {
      expect(call.method, 'getLaunch');
      return launch.future;
    });
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        bridge,
        null,
      );
    });
    await androidMiniAppWindowMain();
    // 直接运行入口时显式重置测试帧时钟，避免沿用上一测试的动画时间。
    tester.binding.resetEpoch();
    await tester.pump();
    expect(find.byType(FluxSpinner), findsOneWidget);
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(find.byType(FluxEmptyState), findsOneWidget);
    launch.complete('late-session');
    await tester.pumpAndSettle();
    expect(
      find.byType(FluxEmptyState),
      findsOneWidget,
      reason: '迟到的启动响应不能覆盖失败状态',
    );
    expect(tester.takeException(), isNull);
  });
}
