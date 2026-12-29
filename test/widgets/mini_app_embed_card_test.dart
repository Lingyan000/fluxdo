import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/modules/mini_apps/mini_app.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_embed_card.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_providers.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_service.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_url.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_window_bridge.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:fluxdo/theme/theme_registry.dart';
import 'package:fluxdo/theme/theme_resolver.dart';
import 'package:fluxdo/widgets/common/skeleton.dart';
import 'package:common_ui/common_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestUser extends CurrentUserNotifier {
  @override
  User? build() => User(id: 7, username: 'tester', trustLevel: 2);
}

class _FakeMiniAppService extends MiniAppService {
  _FakeMiniAppService() : super(dio: Dio());

  final calls = <String>[];
  final handlers = <String, Future<MiniAppDetails> Function()>{};

  @override
  Future<MiniAppDetails> details(String appId) {
    calls.add(appId);
    final handler = handlers[appId];
    if (handler == null) {
      return Future.error(StateError('Unhandled appId: $appId'));
    }
    return handler();
  }
}

MiniAppDetails _detailsOf(MiniApp app) => MiniAppDetails(
  app,
  'https://linux.do/apps/${app.id}?embed_mode=true',
  configuration: const {'channel': 'production'},
);

void main() {
  const idA = '01a1b3ac-b68b-7d49-883d-51d49c784168';
  const idB = '02b2c4bd-c79c-8e5a-994e-62e5ad895279';
  const idC = '03c3d5ce-d8ad-9f6b-aa5f-73f6be9a638a';

  final themes = ThemeResolver.resolve(
    spec: ThemeRegistry.material,
    mode: FluxThemeMode.system,
    black: false,
    seed: FluxSwatches.blue,
    variant: SeedVariant.tonalSpot,
  );

  late SharedPreferences prefs;
  late _FakeMiniAppService api;

  setUpAll(() async {
    await LocaleSettings.setLocale(AppLocale.zh);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    api = _FakeMiniAppService();
  });

  Widget buildApp(
    Widget child, {
    double width = 390,
    double textScale = 1.0,
    ProviderContainer? container,
  }) {
    final app = TranslationProvider(
      child: AppWindow(
        debugShowCheckedModeBanner: false,
        navigatorKey: navigatorKey,
        theme: FluxThemeData.standard(
          colorScheme: themes.light,
          extensions: const [
            FluxListGroupStyle(mode: FluxListMode.segmented),
          ],
        ),
        home: MediaQuery(
          data: MediaQueryData(
            size: Size(width, 844),
            textScaler: TextScaler.linear(textScale),
          ),
          child: FluxScaffold(
            body: SingleChildScrollView(
              child: Align(
                alignment: Alignment.topCenter,
                child: SizedBox(width: width, child: child),
              ),
            ),
          ),
        ),
      ),
    );
    if (container != null) {
      return UncontrolledProviderScope(container: container, child: app);
    }
    return ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith(_TestUser.new),
        miniAppServiceProvider.overrideWithValue(api),
      ],
      child: app,
    );
  }

  group('MiniAppUrl.extractEmbedIds', () {
    test('提取同源合法 iframe 小程序 ID 并保持顺序去重', () {
      const html = '''
        <p><a href="https://linux.do/apps/$idC">仅链接不提取</a></p>
        <iframe src="https://linux.do/apps/$idA?embed_mode=true&amp;room=1"></iframe>
        <iframe title="相对路径" src='/apps/$idB?embed_mode=true'></iframe>
        <iframe src="https://linux.do/apps/$idA?room=2"></iframe>
        <iframe src="https://evil.example/apps/$idC"></iframe>
        <iframe src="https://linux.do/apps/not-a-uuid"></iframe>
      ''';
      expect(
        MiniAppUrl.extractEmbedIds(html, 'https://linux.do'),
        equals([idA, idB]),
      );
    });

    test('普通不含小程序 iframe 的帖子快速返回空列表', () {
      expect(
        MiniAppUrl.extractEmbedIds('<p>普通正文内容</p>', 'https://linux.do'),
        isEmpty,
      );
    });
  });

  group('MiniAppEmbedCard 固定高度与状态切换', () {
    for (final config in const [
      (label: '标准宽度 390px', width: 390.0, textScale: 1.0),
      (label: '窄屏 280px', width: 280.0, textScale: 1.0),
      (label: '大字号 1.5x', width: 390.0, textScale: 1.5),
    ]) {
      testWidgets('加载中、短简介、长多行简介、失败态高度完全一致（${config.label}）', (tester) async {
        final gateA = Completer<MiniAppDetails>();
        final gateB = Completer<MiniAppDetails>();
        api.handlers[idA] = () => gateA.future;
        api.handlers[idB] = () => gateB.future;
        api.handlers[idC] = () => Future.error(StateError('offline'));

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            currentUserProvider.overrideWith(_TestUser.new),
            miniAppServiceProvider.overrideWithValue(api),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          buildApp(
            const Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                MiniAppEmbedCard(
                  key: ValueKey('card-a'),
                  url: 'https://linux.do/apps/$idA',
                ),
                MiniAppEmbedCard(
                  key: ValueKey('card-b'),
                  url: 'https://linux.do/apps/$idB',
                  title: '预设标题',
                ),
                MiniAppEmbedCard(
                  key: ValueKey('card-c'),
                  url: 'https://linux.do/apps/$idC',
                ),
              ],
            ),
            width: config.width,
            textScale: config.textScale,
            container: container,
          ),
        );
        await tester.pump();

        final loadingHeightA = tester.getSize(find.byKey(const ValueKey('card-a'))).height;
        final loadingHeightB = tester.getSize(find.byKey(const ValueKey('card-b'))).height;
        final errorHeightC = tester.getSize(find.byKey(const ValueKey('card-c'))).height;

        expect(find.byType(Skeleton), findsWidgets);
        expect(loadingHeightA, equals(loadingHeightB));
        expect(loadingHeightA, equals(errorHeightC));

        // 短简介 + 无作者无评分
        gateA.complete(
          _detailsOf(
            const MiniApp(
              id: idA,
              name: '极简工具',
              description: '',
              usageCount: 0,
            ),
          ),
        );
        // 超长标题 + 多行换行简介 + 完整作者与评分统计
        gateB.complete(
          _detailsOf(
            const MiniApp(
              id: idB,
              name: '一个非常非常长甚至在窄屏和放大字号下都会被截断的微应用名称展示测试',
              version: '2.3.4-beta.1',
              author: '超长开发者昵称展示测试',
              description: '第一行非常详细的介绍说明文字。\n\n第二行补充说明玩法与特性。\n第三行应该被截断而不撑高卡片高度。',
              rating: 4.9,
              ratingCount: 128,
              usageCount: 9876,
              recentUsageCount: 432,
              canTip: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final loadedHeightA = tester.getSize(find.byKey(const ValueKey('card-a'))).height;
        final loadedHeightB = tester.getSize(find.byKey(const ValueKey('card-b'))).height;

        expect(loadedHeightA, equals(loadingHeightA));
        expect(loadedHeightB, equals(loadingHeightA));
        expect(find.text(S.current.miniApp_metadataFailed), findsOneWidget);
        expect(find.text(S.current.miniApp_retry), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('SWR 预览缓存命中时首帧即展示真实元数据，详情返回后零高度跳变', (tester) async {
      final gate = Completer<MiniAppDetails>();
      api.handlers[idA] = () => gate.future;

      const cachedApp = MiniApp(
        id: idA,
        name: '缓存里的微应用',
        version: '1.0.0',
        author: '老王',
        description: '首帧直接显示缓存简介，无骨架闪烁。',
        rating: 4.7,
        ratingCount: 20,
        usageCount: 512,
      );

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          currentUserProvider.overrideWith(_TestUser.new),
          miniAppServiceProvider.overrideWithValue(api),
        ],
      );
      addTearDown(container.dispose);
      container.read(miniAppMetadataCacheProvider).remember(cachedApp);

      await tester.pumpWidget(
        buildApp(
          const MiniAppEmbedCard(
            key: ValueKey('card-swr'),
            url: 'https://linux.do/apps/$idA',
          ),
          container: container,
        ),
      );
      await tester.pump();

      // 首帧即展示缓存元数据，不显示骨架
      expect(find.text('缓存里的微应用'), findsOneWidget);
      expect(find.text('首帧直接显示缓存简介，无骨架闪烁。'), findsOneWidget);
      expect(find.byType(Skeleton), findsNothing);
      final previewHeight = tester.getSize(find.byKey(const ValueKey('card-swr'))).height;

      gate.complete(
        _detailsOf(
          const MiniApp(
            id: idA,
            name: '缓存里的微应用',
            version: '1.1.0',
            author: '老王',
            description: '接口返回了更新后的完整介绍，并且依然严格保持固定高度。',
            rating: 4.8,
            ratingCount: 25,
            usageCount: 600,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final loadedHeight = tester.getSize(find.byKey(const ValueKey('card-swr'))).height;
      expect(loadedHeight, equals(previewHeight));
      expect(find.text('接口返回了更新后的完整介绍，并且依然严格保持固定高度。'), findsOneWidget);
    });
  });

  group('详情缓存保活与受控预取', () {
    testWidgets('卡片卸载后重新挂载（模拟列表回收）复用缓存且首帧同步出内容', (tester) async {
      api.handlers[idA] = () async => _detailsOf(
        const MiniApp(
          id: idA,
          name: '常驻缓存应用',
          description: '回滚回来不重拉接口。',
          usageCount: 42,
        ),
      );

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          currentUserProvider.overrideWith(_TestUser.new),
          miniAppServiceProvider.overrideWithValue(api),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        buildApp(
          const MiniAppEmbedCard(url: 'https://linux.do/apps/$idA'),
          container: container,
        ),
      );
      await tester.pumpAndSettle();
      expect(api.calls, [idA]);
      expect(find.text('常驻缓存应用'), findsOneWidget);

      // 模拟滚出虚拟列表缓存区被回收
      await tester.pumpWidget(buildApp(const SizedBox.shrink(), container: container));
      await tester.pump();

      // 重新滑回挂载：单帧即命中缓存，不显示骨架，也不重复请求接口
      await tester.pumpWidget(
        buildApp(
          const MiniAppEmbedCard(url: 'https://linux.do/apps/$idA'),
          container: container,
        ),
      );
      expect(find.text('常驻缓存应用'), findsOneWidget);
      expect(find.byType(Skeleton), findsNothing);
      expect(api.calls, [idA]);

      // 收到独立窗口更新事件后正常失效并重新拉取
      MiniAppWindowBridge.updates.add(idA);
      await tester.pumpAndSettle();
      expect(api.calls, [idA, idA]);
    });

    test('失败结果不保活，重新监听时会重试；预取限制并发并静默吞错', () async {
      final gateA = Completer<MiniAppDetails>();
      final gateB = Completer<MiniAppDetails>();
      final gateC = Completer<MiniAppDetails>();
      var failFirst = true;

      api.handlers[idA] = () => gateA.future;
      api.handlers[idB] = () => gateB.future;
      api.handlers[idC] = () {
        if (failFirst) {
          failFirst = false;
          return Future.error(StateError('transient'));
        }
        return gateC.future;
      };

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          currentUserProvider.overrideWith(_TestUser.new),
          miniAppServiceProvider.overrideWithValue(api),
        ],
      );
      addTearDown(container.dispose);

      // 一次性预取 3 个（带重复），最大并发为 2
      container.read(miniAppDetailsPrefetcherProvider).prefetch([
        idA,
        idB,
        idA,
        idC,
      ]);
      expect(api.calls, [idA, idB]);

      gateA.complete(_detailsOf(const MiniApp(id: idA, name: 'A')));
      await Future<void>.delayed(Duration.zero);
      // A 完成后排队的 C 开始执行（首次抛错被预取静默吸收）
      expect(api.calls, [idA, idB, idC]);

      gateB.complete(_detailsOf(const MiniApp(id: idB, name: 'B')));
      await Future<void>.delayed(Duration.zero);

      // A/B 已被缓存，同步可用
      expect(container.read(miniAppDetailsProvider(idA)).value?.app.name, 'A');
      expect(container.read(miniAppDetailsProvider(idB)).value?.app.name, 'B');

      // C 之前预取失败未保活，再次读取会重新请求成功
      final futureC = container.read(miniAppDetailsProvider(idC).future);
      gateC.complete(_detailsOf(const MiniApp(id: idC, name: 'C')));
      expect((await futureC).app.name, 'C');
      expect(api.calls, [idA, idB, idC, idC]);
    });
  });
}
