import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/pages/topic_detail_page/topic_detail_page.dart';
import 'package:fluxdo/pages/webview_page.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/deep_link_service.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/utils/category_navigation.dart';
import 'package:fluxdo/utils/link_launcher.dart';
import 'package:fluxdo/widgets/common/loading_dialog.dart';
import 'package:fluxdo/widgets/layout/home_workspace_scope.dart';

class _Service extends Fake implements DiscourseService {
  late final category = Completer<Category>();
  late final topic = Completer<TopicDetail>();
  late final upload = Completer<String?>();
  int categoryCalls = 0;

  @override
  Future<Category> getCategory(int id) {
    categoryCalls++;
    return category.future;
  }

  @override
  Future<TopicDetail> getTopicDetailBySlug(
    String slug, {
    int? postNumber,
    bool trackVisit = false,
  }) => topic.future;

  @override
  Future<String?> resolveShortUrlForLink(String url) => upload.future;
}

class _Observer extends NavigatorObserver {
  final opened = <Widget>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is InteractionPageRoute) {
      final page = route.builder(navigator!.context);
      opened.add(page);
      // 只验证解析后的落点，不在本测试启动目标页的网络与平台服务。
      scheduleMicrotask(() => navigator!.removeRoute(route));
    }
  }
}

void main() {
  late _Service service;
  late SharedPreferences prefs;
  late BuildContext sourceContext;
  late _Observer observer;
  final category = Category(
    id: 7,
    name: '开发调优',
    color: '0088CC',
    textColor: 'FFFFFF',
    slug: 'development',
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({'pref_dialog_blur': false});
    prefs = await SharedPreferences.getInstance();
    service = _Service();
    observer = _Observer();
  });
  tearDown(() => DeepLinkService.instance.dispose());

  Future<void> pump(
    WidgetTester tester,
    void Function(BuildContext) open, {
    bool cachedCategory = false,
    ValueChanged<Category>? onCategory,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          categoryMapProvider.overrideWith(
            (_) =>
                AsyncData(cachedCategory ? {7: category} : <int, Category>{}),
          ),
        ],
        child: TranslationProvider(
          child: MaterialApp(
            navigatorObservers: [observer],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: HomeWorkspaceScope(
              onShowFeed: () {},
              onShowTag: (_) {},
              onShowCategory: onCategory ?? (_) {},
              child: Builder(
                builder: (context) {
                  sourceContext = context;
                  return Scaffold(
                    body: TextButton(
                      onPressed: () => open(context),
                      child: const Text('打开'),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final cached in [false, true]) {
    testWidgets('分类导航缓存命中=$cached，远程等待显示加载且完成后进入分类', (tester) async {
      Category? selected;
      await pump(
        tester,
        (context) => openCategoryPage(context, 7),
        cachedCategory: cached,
        onCategory: (value) => selected = value,
      );
      await tester.tap(find.text('打开'));
      await tester.pump();
      if (cached) {
        expect(find.byType(LoadingSpinner), findsNothing);
        expect(service.categoryCalls, 0);
      } else {
        expect(find.byType(LoadingSpinner), findsOneWidget);
        expect(selected, isNull);
        service.category.complete(category);
        await tester.pumpAndSettle();
        expect(find.byType(LoadingSpinner), findsNothing);
      }
      expect(selected, same(category));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final cancel in [false, true]) {
    testWidgets('附件短链解析期间显示加载，取消=$cancel', (tester) async {
      String? downloaded;
      await pump(
        tester,
        (context) => launchContentLink(
          context,
          'upload://document.pdf',
          onDownloadAttachment: (url) => downloaded = url,
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pump();
      expect(find.byType(LoadingSpinner), findsOneWidget);
      if (cancel) {
        Navigator.of(sourceContext, rootNavigator: true).pop();
        await tester.pumpAndSettle();
      }
      const resolved = 'https://linux.do/uploads/default/original/document.pdf';
      service.upload.complete(resolved);
      await tester.pumpAndSettle();
      expect(find.byType(LoadingSpinner), findsNothing);
      expect(downloaded, cancel ? isNull : resolved);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final outcome in ['success', 'failure', 'cancel']) {
    testWidgets('slug 话题深链在解析时显示加载：$outcome', (tester) async {
      await pump(tester, (context) {
        DeepLinkService.instance.updateContext(context);
        DeepLinkService.instance.handleUri(
          Uri.parse('https://linux.do/t/a-topic'),
        );
      });
      await tester.tap(find.text('打开'));
      await tester.pump();
      expect(find.byType(LoadingSpinner), findsOneWidget);
      expect(observer.opened, isEmpty);
      if (outcome == 'cancel') {
        Navigator.of(sourceContext, rootNavigator: true).pop();
        await tester.pumpAndSettle();
      }
      if (outcome == 'failure') {
        service.topic.completeError(StateError('暂时离线'));
      } else {
        service.topic.complete(
          TopicDetail.fromJson({
            'id': 42,
            'title': '目标话题',
            'posts_count': 1,
            'post_stream': {
              'stream': [1],
              'posts': <Object>[],
            },
          }),
        );
      }
      await tester.pumpAndSettle();
      expect(find.byType(LoadingSpinner), findsNothing);
      if (outcome == 'success') {
        final page = observer.opened.single as TopicDetailPage;
        expect(page.topicId, 42);
      } else if (outcome == 'failure') {
        expect(observer.opened.single, isA<WebViewPage>());
      } else {
        expect(observer.opened, isEmpty);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final fail in [false, true]) {
    testWidgets('异步加载${fail ? '失败' : '结束'}关闭自己的弹层并传递结果', (tester) async {
      final pending = Completer<int>();
      int? result;
      Object? caught;
      await pump(tester, (context) async {
        try {
          result = await LoadingDialog.run(context, () => pending.future);
        } catch (error) {
          caught = error;
        }
      });
      await tester.tap(find.text('打开'));
      await tester.pump();
      expect(find.byType(LoadingSpinner), findsOneWidget);
      if (fail) {
        pending.completeError(StateError('暂时离线'));
      } else {
        pending.complete(42);
      }
      await tester.pumpAndSettle();
      expect(find.byType(LoadingSpinner), findsNothing);
      expect(result, fail ? isNull : 42);
      expect(caught, fail ? isA<StateError>() : isNull);
      expect(Navigator.of(sourceContext).canPop(), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('等待解析期间打开其他路由，结果返回只移除加载层且取消旧导航', (tester) async {
    final pending = Completer<int>();
    int? result;
    var completed = false;
    await pump(tester, (context) async {
      result = await LoadingDialog.run(context, () => pending.future);
      completed = true;
    });
    await tester.tap(find.text('打开'));
    await tester.pump();
    // 不使用记录器，以实际页面验证不会误 pop 栈顶。
    observer.opened.clear();
    final navigator = Navigator.of(sourceContext);
    navigator.push(
      InteractionPageRouteBuilder(
        pageBuilder: (_, _, _) => const Scaffold(body: Text('新页面')),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    pending.complete(42);
    await tester.pumpAndSettle();
    expect(find.text('新页面'), findsOneWidget);
    expect(find.byType(LoadingSpinner, skipOffstage: false), findsNothing);
    expect(completed, isTrue);
    expect(result, isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('请求同步抛错也能关闭加载弹窗并保留原页面', (tester) async {
    Object? caught;
    await pump(tester, (context) async {
      try {
        await LoadingDialog.run<int>(context, () => throw StateError('请求未发出'));
      } catch (error) {
        caught = error;
      }
    });
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(caught, isA<StateError>());
    expect(find.byType(LoadingSpinner), findsNothing);
    expect(Navigator.of(sourceContext).canPop(), isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
