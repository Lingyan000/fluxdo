import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fluxdo/pages/chat/channel/chat_channel_page.dart';
import 'package:fluxdo/pages/search_page.dart';
import 'package:fluxdo/pages/tag_topics_page.dart';
import 'package:fluxdo/pages/topic_detail_page/topic_detail_page.dart';
import 'package:fluxdo/pages/user_profile_page.dart';
import 'package:fluxdo/pages/webview_page.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/deep_link_service.dart';

class _RecordingNavigatorObserver extends NavigatorObserver {
  final pushedRoutes = <Route<dynamic>>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushedRoutes.add(route);
    super.didPush(route, previousRoute);
  }
}

/// 只捕获深链解析出的页面，不在测试里真正挂载目标页。
class _PageCaptureObserver extends NavigatorObserver {
  final opened = <Widget>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is InteractionPageRoute) {
      opened.add(route.builder(navigator!.context));
      scheduleMicrotask(() => navigator?.removeRoute(route));
    }
  }
}

Future<(BuildContext, _PageCaptureObserver)> _pumpDeepLinkHost(
  WidgetTester tester,
) async {
  SharedPreferences.setMockInitialValues({'pref_dialog_blur': false});
  final prefs = await SharedPreferences.getInstance();
  BuildContext? capturedContext;
  final observer = _PageCaptureObserver();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: MaterialApp(
        navigatorObservers: [observer],
        home: Builder(
          builder: (context) {
            capturedContext = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  return (capturedContext!, observer);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    DeepLinkService.instance.dispose();
  });

  test('canHandleUri 只接受受支持的 scheme 和 host', () {
    final service = DeepLinkService.instance;

    expect(service.canHandleUri(Uri.parse('https://linux.do/t/123')), isTrue);
    expect(
      service.canHandleUri(Uri.parse('https://www.linux.do/t/123')),
      isTrue,
    );
    expect(
      service.canHandleUri(Uri.parse('https://meta.linux.do/latest')),
      isTrue,
    );
    expect(
      service.canHandleUri(Uri.parse('https://cdk.linux.do/receive/abc')),
      isTrue,
    );
    expect(service.canHandleUri(Uri.parse('fluxdo://topic/123')), isTrue);
    expect(
      service.canHandleUri(Uri.parse('discourse://auth_redirect?payload=x')),
      isTrue,
    );
    expect(
      service.canHandleUri(Uri.parse('https://example.com/t/123')),
      isFalse,
    );
    expect(
      service.canHandleUri(Uri.parse('https://evil-linux.do/t/123')),
      isFalse,
    );
    expect(
      service.canHandleUri(Uri.parse('https://linux.do.evil.com/t/123')),
      isFalse,
    );
    expect(service.canHandleUri(Uri.parse('ftp://linux.do/t/123')), isFalse);
  });

  testWidgets('handleUri 不接管非 linux.do 的话题路径', (tester) async {
    BuildContext? capturedContext;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            capturedContext = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    final context = capturedContext!;
    DeepLinkService.instance.updateContext(context);
    DeepLinkService.instance.handleUri(Uri.parse('https://example.com/t/123'));
    await tester.pump();

    expect(Navigator.of(context).canPop(), isFalse);
  });

  testWidgets('handleUri 支持 fluxdo 话题链接', (tester) async {
    BuildContext? capturedContext;
    final observer = _RecordingNavigatorObserver();

    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [observer],
        home: Builder(
          builder: (context) {
            capturedContext = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    final context = capturedContext!;
    observer.pushedRoutes.clear();
    DeepLinkService.instance.updateContext(context);
    DeepLinkService.instance.handleUri(Uri.parse('fluxdo://topic/123/5'));

    expect(observer.pushedRoutes, hasLength(1));
    expect(Navigator.of(context).canPop(), isTrue);

    Navigator.of(context).pop();
    await tester.pumpAndSettle();
  });

  testWidgets('handleUri 支持 fluxdo 用户链接', (tester) async {
    BuildContext? capturedContext;
    final observer = _RecordingNavigatorObserver();

    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [observer],
        home: Builder(
          builder: (context) {
            capturedContext = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    final context = capturedContext!;
    observer.pushedRoutes.clear();
    DeepLinkService.instance.updateContext(context);
    DeepLinkService.instance.handleUri(Uri.parse('fluxdo://user/alice'));

    expect(observer.pushedRoutes, hasLength(1));
    expect(Navigator.of(context).canPop(), isTrue);

    Navigator.of(context).pop();
    await tester.pumpAndSettle();
  });

  testWidgets('handleUri 对 fluxdo scheme 大小写不敏感', (tester) async {
    BuildContext? capturedContext;
    final observer = _RecordingNavigatorObserver();

    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [observer],
        home: Builder(
          builder: (context) {
            capturedContext = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    final context = capturedContext!;
    observer.pushedRoutes.clear();
    DeepLinkService.instance.updateContext(context);
    DeepLinkService.instance.handleUri(Uri.parse('fluxdo://Topic/123'));

    expect(observer.pushedRoutes, hasLength(1));
    expect(Navigator.of(context).canPop(), isTrue);

    Navigator.of(context).pop();
    await tester.pumpAndSettle();
  });

  testWidgets('handleUri 将主域名与子域名的各类链接路由到原生页面', (tester) async {
    final (context, observer) = await _pumpDeepLinkHost(tester);
    DeepLinkService.instance.updateContext(context);

    DeepLinkService.instance.handleUri(
      Uri.parse('https://www.linux.do/t/topic-slug/123/5'),
    );
    await tester.pumpAndSettle();
    final topic = observer.opened.single as TopicDetailPage;
    expect(topic.topicId, 123);
    expect(topic.scrollToPostNumber, 5);

    DeepLinkService.instance.handleUri(
      Uri.parse('https://meta.linux.do/u/alice'),
    );
    await tester.pumpAndSettle();
    expect((observer.opened.last as UserProfilePage).username, 'alice');

    DeepLinkService.instance.handleUri(
      Uri.parse('https://linux.do/chat/c/general/12/t/34/56'),
    );
    await tester.pumpAndSettle();
    final chat = observer.opened.last as ChatChannelPage;
    expect(chat.channelId, 12);
    expect(chat.threadId, 34);
    expect(chat.initialMessageId, 56);

    DeepLinkService.instance.handleUri(
      Uri.parse('https://linux.do/tag/flutter'),
    );
    await tester.pumpAndSettle();
    expect((observer.opened.last as TagTopicsPage).tagName, 'flutter');

    DeepLinkService.instance.handleUri(
      Uri.parse('https://linux.do/search?q=deep+link'),
    );
    await tester.pumpAndSettle();
    expect((observer.opened.last as SearchPage).initialQuery, 'deep link');

    DeepLinkService.instance.handleUri(
      Uri.parse('https://cdk.linux.do/dashboard'),
    );
    await tester.pumpAndSettle();
    final browser = observer.opened.last as WebViewPage;
    expect(browser.url, 'https://cdk.linux.do/dashboard');
  });

  testWidgets('同一链接重复派发只打开一次，等价写法视为同一链接', (tester) async {
    final (context, observer) = await _pumpDeepLinkHost(tester);
    DeepLinkService.instance.updateContext(context);

    DeepLinkService.instance.handleUri(Uri.parse('https://linux.do/t/123'));
    DeepLinkService.instance.handleUri(Uri.parse('https://LINUX.DO/t/123/'));
    await tester.pumpAndSettle();
    expect(observer.opened, hasLength(1));
    expect((observer.opened.single as TopicDetailPage).topicId, 123);

    DeepLinkService.instance.handleUri(Uri.parse('https://linux.do/t/124'));
    await tester.pumpAndSettle();
    expect(observer.opened, hasLength(2));
    expect((observer.opened.last as TopicDetailPage).topicId, 124);
  });
}
