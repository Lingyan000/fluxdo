import 'dart:io';
import 'dart:async';
import 'dart:ui' as ui;

import '../../helpers/flux_button_finder.dart';
import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../support/flux_ui_finders.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/modules/metaverse/developer/metaverse_api_examples.dart';
import 'package:fluxdo/modules/metaverse/developer/metaverse_component_examples.dart';
import 'package:fluxdo/modules/metaverse/market/metaverse_market_catalog.dart';
import 'package:fluxdo/modules/metaverse/market/metaverse_market_page.dart';
import 'package:fluxdo/modules/metaverse/market/metaverse_market_provider.dart';
import 'package:fluxdo/modules/metaverse/market/metaverse_update_provider.dart';
import 'package:fluxdo/modules/metaverse/market/metaverse_update_store.dart';
import 'package:fluxdo/modules/metaverse/developer/metaverse_developer_page.dart';
import 'package:fluxdo/modules/metaverse/plugin/ui/metaverse_plugin_management_page.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_store.dart';
import 'package:fluxdo/modules/metaverse/plugin/providers/metaverse_plugin_providers.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/widgets/common/skeleton.dart';

import '../../helpers/preview_fonts.dart';
import '../../helpers/app_icon_finder.dart';

class _Catalog extends MetaverseMarketController {
  void show(MetaverseMarketState value) => state = value;
  @override
  Future<void> refresh({bool force = false}) async {}
  @override
  Future<void> addSource(String input) async {
    state = MetaverseMarketState(
      sources: [...state.sources, MetaverseMarketSource.fromInput(input)],
      entries: state.entries,
    );
  }

  @override
  MetaverseMarketState build() {
    const source = MetaverseMarketSource(MetaverseMarketSource.defaultUrl);
    return MetaverseMarketState(
      sources: [source],
      entries: [
        for (final item in [
          ('community.fluxdo.ldstore', 'LD士多', '购物'),
          ('community.fluxdo.quicknotes', '随手记', '效率'),
        ])
          MetaverseMarketEntry.parse({
            'id': item.$1,
            'name': item.$2,
            'version': '1.0.0',
            'apiVersion': 1,
            'summary': item.$1.endsWith('ldstore')
                ? '浏览商品、连接服务账号并查询订单'
                : '在元宇宙中编辑并保留本地备忘',
            'author': 'FluxDO 社区',
            'repository': 'https://github.com/Lingyan000/fluxdo-plugins',
            'packageUrl': 'https://example.org/plugin.fluxplugin',
            'sha256': 'a' * 64,
            'categories': [item.$3],
            'icon': item.$1.endsWith('ldstore') ? 'storefront' : 'edit',
          }, source),
      ],
    );
  }
}

class _WaitingCatalog extends _Catalog {
  final ready = Completer<void>();
  @override
  MetaverseMarketState build() => const MetaverseMarketState(sources: []);
  @override
  Future<void> refresh({bool force = false}) => ready.future;
}

class _Updates extends MetaverseUpdatesController {
  @override
  Future<MetaverseUpdateState> build() async => const MetaverseUpdateState();
  @override
  Future<void> setPreview(bool value) async {
    state = AsyncData(MetaverseUpdateState(preview: value));
  }
}

class _ChannelCatalog extends _Catalog {
  @override
  MetaverseMarketState build() {
    final market = super.build();
    final base = market.entries.first;
    return MetaverseMarketState(sources: market.sources, entries: [
      base,
      MetaverseMarketEntry.parse({
        'id': base.id, 'name': base.name, 'version': '2.0.0',
        'channel': 'preview', 'apiVersion': 1, 'summary': base.summary,
        'categories': ['测试专属'],
        'author': base.author, 'repository': base.repository,
        'packageUrl': base.packageUrl, 'sha256': base.sha256,
      }, base.source),
      MetaverseMarketEntry.parse({
        'id': 'example.withdrawn', 'name': '撤回插件', 'version': '1.0.0',
        'withdrawn': true, 'apiVersion': 1, 'summary': base.summary,
        'author': base.author, 'repository': base.repository,
        'packageUrl': base.packageUrl, 'sha256': base.sha256,
        'categories': ['已撤回'],
      }, base.source),
      market.entries.last,
    ]);
  }
}

class _Plugins extends MetaversePluginsController {
  @override
  List<InstalledMetaversePlugin> build() => [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const snapshots = bool.fromEnvironment('PLUGIN_SNAPSHOTS');
  late SharedPreferences preferences;
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    if (!snapshots) return;
    expect(
      await loadPreviewCjkFont(),
      isTrue,
      reason: '截图需要可用的中文字体，可设置 PREVIEW_CJK_FONT',
    );
    expect(await loadPreviewCjkFont(family: 'monospace'), isTrue);
    await (FontLoader('packages/material_symbols_icons/MaterialSymbolsRounded')
          ..addFont(
            rootBundle.load(
              'packages/material_symbols_icons/lib/fonts/MaterialSymbolsRounded.ttf',
            ),
          ))
        .load();
  });
  final capture = GlobalKey();
  Widget app({bool dark = false, double scale = 1, Widget? page, bool channels = false, bool waiting = false}) {
    final brightness = dark ? Brightness.dark : Brightness.light;
    final theme = buildAppTheme(
      buildSeedPalette(seedColor: FluxSwatches.indigo, brightness: brightness),
      AppColors.material(brightness),
      UiShapes.standard,
      const ThemeState(mode: FluxThemeMode.system, seedColor: FluxSwatches.indigo),
      fullscreenSwipeBack: false,
      pageBackground: false,
    );
    return ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        metaverseMarketProvider.overrideWith(waiting ? _WaitingCatalog.new : channels ? _ChannelCatalog.new : _Catalog.new),
        metaverseUpdatesProvider.overrideWith(_Updates.new),
        metaversePluginsProvider.overrideWith(_Plugins.new),
      ],
      child: RepaintBoundary(
        key: capture,
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            debugShowCheckedModeBanner: false,
            theme: snapshots
                ? theme.copyWith(
                    textTheme: theme.textTheme.apply(fontFamily: 'MiSans'),
                  )
                : theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home:
                page ??
                Builder(
                  builder: (context) => FluxDefaultTabController(
                    length: 2,
                    initialIndex: 1,
                    child: FluxScaffold(
                      appBar: FluxPageBar(
                        title: Text(context.l10n.metaverse_title),
                        bottom: FluxTabBar(
                          tabs: [
                            FluxTab(text: context.l10n.metaverse_myServices),
                            FluxTab(text: context.l10n.metaverse_market),
                          ],
                        ),
                      ),
                      body: const SafeArea(child: MetaverseMarketPage()),
                    ),
                  ),
                ),
          ),
        ),
      ),
    );
  }

  Future<void> screenshot(WidgetTester tester, String name) async {
    if (!snapshots) return;
    await tester.runAsync(() async {
      final boundary =
          capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      await Directory('build/plugin-ui').create(recursive: true);
      await File('build/plugin-ui/$name.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  }

  for (final contrast in [false, true]) {
    testWidgets('市场源列表只避让一次顶栏，滚入栏下才模糊，高对比=$contrast', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 360);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        app(
          page: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: const EdgeInsets.only(top: 24),
                highContrast: contrast,
              ),
              child: const MetaverseMarketSourcesPage(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final bar = find.byType(FluxPageBar);
      final bottom = tester.getBottomLeft(bar).dy;
      final first = find.byType(FluxListGroup).first;
      bool blurred() => FluxBarSurface.blurActiveOf(
        tester.element(find.text(S.current.metaverse_marketSources)),
      );
      expect(tester.getTopLeft(find.byType(ListView)).dy, contrast ? bottom : 0);
      expect(tester.getTopLeft(first).dy, bottom + 16);
      expect(blurred(), isFalse);
      final scroll = Scrollable.of(tester.element(first)).position;
      scroll.jumpTo(40);
      await tester.pumpAndSettle();
      expect(blurred(), !contrast);
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      expect(blurred(), isFalse);
    });
  }

  testWidgets('同源正式版和测试版并存，关闭测试渠道仍展示正式版', (tester) async {
    await tester.pumpWidget(app(channels: true));
    await tester.pumpAndSettle();
    expect(find.text('LD士多'), findsOneWidget);
    expect(find.text('FluxDO 社区 · 1.0.0'), findsNWidgets(2));
    expect(find.text('FluxDO 社区 · 2.0.0'), findsNothing);
    expect(find.text('测试专属'), findsNothing);
    expect(find.text('已撤回'), findsNothing);
    final container = ProviderScope.containerOf(tester.element(find.byType(MetaverseMarketPage)));
    await container.read(metaverseUpdatesProvider.notifier).setPreview(true);
    await tester.pumpAndSettle();
    expect(find.text('LD士多'), findsOneWidget);
    expect(find.text('FluxDO 社区 · 2.0.0'), findsOneWidget);
    expect(find.text('测试专属'), findsOneWidget);
    expect(find.text('已撤回'), findsNothing);
    await container.read(metaverseUpdatesProvider.notifier).setPreview(false);
    await tester.pumpAndSettle();
    expect(find.text('LD士多'), findsOneWidget);
    expect(find.text('FluxDO 社区 · 1.0.0'), findsNWidgets(2));
    expect(find.text('FluxDO 社区 · 2.0.0'), findsNothing);
  });

  for (final dark in [false, true]) {
    testWidgets('市场加载、失败和目录空态互斥 $dark', (tester) async {
      tester.view.physicalSize = const Size(320, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app(dark: dark, scale: 1.4, waiting: true));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(Skeleton), findsOneWidget);
      expect(find.text(S.current.metaverse_marketEmpty), findsNothing);
      expect(find.text(S.current.metaverse_marketCatalogEmpty), findsNothing);
      await screenshot(tester, 'market-loading-$dark');
      final container = ProviderScope.containerOf(tester.element(find.byType(MetaverseMarketPage)));
      final controller = container.read(metaverseMarketProvider.notifier) as _WaitingCatalog;
      controller.show(const MetaverseMarketState(sources: [], errors: {'source': 'offline'}));
      controller.ready.complete();
      await tester.pumpAndSettle();
      expect(find.byType(Skeleton), findsNothing);
      expect(find.text(S.current.metaverse_marketRefreshFailed), findsOneWidget);
      expect(find.text(S.current.common_retry), findsOneWidget);
      expect(find.text(S.current.metaverse_marketCatalogEmpty), findsNothing);
      await screenshot(tester, 'market-error-$dark');
      controller.show(const MetaverseMarketState(sources: []));
      await tester.pumpAndSettle();
      expect(find.text(S.current.metaverse_marketCatalogEmpty), findsOneWidget);
      expect(find.text(S.current.metaverse_marketRefreshFailed), findsNothing);
      expect(find.text(S.current.metaverse_clearFilters), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('清除筛选同时复原关键词分类与仅看更新 $dark', (tester) async {
      tester.view.physicalSize = const Size(320, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app(dark: dark, scale: 1.4));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('效率'));
      await tester.tap(find.text('效率'));
      await tester.ensureVisible(find.text(S.current.metaverse_marketUpdates));
      await tester.tap(find.text(S.current.metaverse_marketUpdates));
      await tester.enterText(find.byType(FluxTextField), '找不到');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text(S.current.metaverse_marketEmpty), findsOneWidget);
      await screenshot(tester, 'market-filter-empty-$dark');
      await tester.tap(find.text(S.current.metaverse_clearFilters));
      await tester.pumpAndSettle();
      expect(tester.widget<FluxTextField>(find.byType(FluxTextField)).controller!.text, isEmpty);
      expect(find.text('LD士多'), findsOneWidget);
      expect(find.text('随手记'), findsOneWidget);
      expect(tester.widget<FluxFilterChip>(find.byType(FluxFilterChip)).selected, isFalse);
      expect(tester.widgetList<FluxChoiceChip>(find.byType(FluxChoiceChip)).every((c) => !c.selected), isTrue);
      expect(tester.takeException(), isNull);
    });

    for (final scale in [1.0, 1.4]) {
      testWidgets('市场搜索对齐与详情在明暗主题正常展示 $dark $scale', (tester) async {
        tester.view.physicalSize = Size(scale > 1 ? 320 : 390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(app(dark: dark, scale: scale));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('LD士多'), findsOneWidget);
        expect(find.text('随手记'), findsOneWidget);
        final hintY = tester
            .getCenter(find.text(S.current.metaverse_marketSearch))
            .dy;
        final iconY = tester.getCenter(findAppIcon(AppIcons.magnifier)).dy;
        expect(
          (hintY - iconY).abs(),
          lessThanOrEqualTo(2),
          reason: '搜索提示和图标应垂直居中',
        );
        await screenshot(tester, 'market-${dark ? 'dark' : 'light'}-$scale');
        await tester.enterText(find.byType(FluxTextField), '随手记');
        await tester.pump();
        expect(find.text('LD士多'), findsNothing);
        expect(
          tester.getCenter(findAppIcon(AppIcons.magnifier)).dy,
          tester.getCenter(findAppIcon(AppIcons.close)).dy,
        );
        await tester.tap(findFluxTooltip(S.current.common_clear));
        await tester.pump();
        expect(find.text('LD士多'), findsOneWidget);
        await tester.enterText(find.byType(FluxTextField), '随手记');
        await tester.pump();
        await tester.tap(find.text('随手记').last);
        await tester.pumpAndSettle();
        expect(find.byType(MetaverseMarketDetailPage), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('开发中心收纳在管理菜单并支持中文搜索 $dark', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        app(dark: dark, page: const MetaversePluginManagementPage()),
      );
      expect(find.text(S.current.metaverse_developerCenter), findsNothing);
      await tester.tap(
        find.byType(FluxMenuButton<VoidCallback>),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(S.current.metaverse_developerCenter));
      await tester.pumpAndSettle();
      expect(find.byType(MetaverseDeveloperPage), findsOneWidget);
      // 页面来自导航栈，截图边界改为直接承载相同页面。
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        app(dark: dark, page: const MetaverseDeveloperPage()),
      );
      await tester.pumpAndSettle();
      await screenshot(tester, 'components-${dark ? 'dark' : 'light'}');
      await tester.enterText(find.byType(FluxTextField), '搜索');
      await tester.pumpAndSettle();
      expect(find.text('ListPage'), findsOneWidget);
      expect(find.text('SearchInput'), findsOneWidget);
      expect(find.text('Button'), findsNothing);
      await tester.tap(find.text(S.current.metaverse_developerGuides));
      await tester.pumpAndSettle();
      expect(
        find.text(S.current.metaverse_developerLanguageTitle),
        findsOneWidget,
      );
      await screenshot(tester, 'guides-${dark ? 'dark' : 'light'}');
      expect(tester.takeException(), isNull);
    });
  }
  for (final dark in [false, true]) {
    for (final scale in [1.0, 1.4]) {
      testWidgets('市场源输入与校验 $dark $scale', (tester) async {
        tester.view.physicalSize = Size(scale > 1 ? 320 : 390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          app(
            dark: dark,
            scale: scale,
            page: const MetaverseMarketSourcesPage(),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Lingyan000/fluxdo-plugins'), findsOneWidget);
        final field = find.byType(FluxTextField);
        final hint = find.text('https://github.com/owner/repo');
        expect(
          (tester.getCenter(hint).dy -
                  tester.getCenter(findAppIcon(AppIcons.link)).dy)
              .abs(),
          lessThanOrEqualTo(2),
        );
        await screenshot(tester, 'sources-$dark-$scale');
        await tester.enterText(field, 'invalid');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(
          find.text(S.current.metaverse_marketSourceInvalid),
          findsOneWidget,
        );
        await tester.enterText(field, 'https://github.com/example/catalog');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(find.text('example/catalog'), findsOneWidget);
        expect(tester.widget<FluxTextField>(field).controller!.text, isEmpty);
        expect(
          find.text(S.current.metaverse_marketSourceInvalid),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      });
    }
    testWidgets('API 搜索详情与真实 Toast $dark', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        app(dark: dark, page: const MetaverseDeveloperPage()),
      );
      await tester.tap(find.text(S.current.metaverse_developerApis));
      await tester.pumpAndSettle();
      await screenshot(tester, 'api-list-$dark');
      await tester.enterText(find.byType(FluxTextField), 'toast');
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FluxListRow, 'toast'), findsOneWidget);
      expect(find.text('storage.get'), findsNothing);
      await tester.tap(find.widgetWithText(FluxListRow, 'toast'));
      await tester.pumpAndSettle();
      expect(find.byType(MetaverseApiPreviewPage), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        app(
          dark: dark,
          page: MetaverseApiPreviewPage(
            example: metaverseApiExamples.firstWhere((e) => e.name == 'toast'),
          ),
        ),
      );
      await tester.enterText(findFluxEditableField(), '交互演示已触发');
      await tester.tap(find.text('success'));
      final run = findFluxButton(
        FluxButtonVariant.filled,
        S.current.metaverse_developerRun,
      );
      await tester.ensureVisible(run);
      await tester.tap(run);
      for (var attempt = 0; attempt < 40; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 10));
        if (tester.widget<FluxButton>(run).onPressed != null &&
            find
                .text(
                  S.current.metaverse_pluginToast(
                    S.current.metaverse_developerExample,
                    '交互演示已触发',
                  ),
                )
                .evaluate()
                .isNotEmpty) {
          break;
        }
      }
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.text(
          S.current.metaverse_pluginToast(
            S.current.metaverse_developerExample,
            '交互演示已触发',
          ),
        ),
        findsOneWidget,
      );
      expect(tester.widget<FluxButton>(run).onPressed, isNotNull);
      tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(ListView).first,
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position
          .jumpTo(0);
      await tester.pump();
      await screenshot(tester, 'api-toast-$dark');
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.text(S.current.metaverse_developerSimulateFailure));
      await tester.pump();
      await tester.ensureVisible(run);
      await tester.tap(run);
      for (var attempt = 0; attempt < 40; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 10));
        if (tester.widget<FluxButton>(run).onPressed != null) break;
      }
      expect(
        find.text(
          S.current.metaverse_pluginToast(
            S.current.metaverse_developerExample,
            '交互演示已触发',
          ),
        ),
        findsNothing,
      );
      await tester.ensureVisible(find.text(S.current.metaverse_apiResult));
      expect(find.text('demo_permission_denied'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    });
  }

  testWidgets('支付 API 演示使用内存订单完成收银台交互', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      app(
        page: MetaverseApiPreviewPage(
          example: metaverseApiExamples.firstWhere(
            (e) => e.name == 'payments.request',
          ),
        ),
      ),
    );
    final run = findFluxButton(
      FluxButtonVariant.filled,
      S.current.metaverse_developerRun,
    );
    await tester.ensureVisible(run);
    await tester.tap(run);
    for (var attempt = 0; attempt < 40; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 10));
      if (find.byType(FluxPinInput).evaluate().isNotEmpty) break;
    }
    await tester.pump(const Duration(seconds: 1));
    await screenshot(tester, 'api-payment-initial');
    expect(find.byType(FluxPinInput), findsOneWidget, reason: tester.widgetList<FluxSelectableText>(find.byType(FluxSelectableText)).map((w) => w.data).join('\n'));
    expect(find.text(S.current.metaverse_apiPaymentDemo), findsOneWidget);
    for (final digit in ['1', '2', '3', '4', '5', '6']) {
      await tester.tap(find.byKey(ValueKey('ldc-key-$digit')));
      await tester.pump();
    }
    await tester.tap(find.text(S.current.metaverse_nativePayConfirm('1.00')));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(S.current.metaverse_nativePaySuccess), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await screenshot(tester, 'api-payment-success');
    await tester.tap(find.text(S.current.metaverse_nativePayViewOrder));
    await tester.pump(const Duration(seconds: 1));
    for (var attempt = 0; attempt < 40; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 10));
      if (tester.widget<FluxButton>(run).onPressed != null) break;
    }
    await tester.ensureVisible(find.text(S.current.metaverse_apiResult));
    expect(find.textContaining('"state": "paid"'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });
  for (final scale in [1.0, 1.4]) {
    testWidgets('浏览器 API 模式在文档中可切换 $scale', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(app(scale: scale, page: MetaverseApiPreviewPage(
        example: metaverseApiExamples.firstWhere((e) => e.name == 'browser.open'),
      )));
      expect(find.byType(FluxChoiceChip), findsNWidgets(4));
      await tester.tap(find.widgetWithText(FluxChoiceChip, S.current.externalLink_openInAppBrowser));
      await tester.pumpAndSettle();
      expect(tester.widget<FluxChoiceChip>(find.widgetWithText(FluxChoiceChip, S.current.externalLink_openInAppBrowser)).selected, isTrue);
      await screenshot(tester, 'browser-api-$scale');
      final codeTitle = find.text(S.current.metaverse_developerCode);
      await tester.ensureVisible(codeTitle);
      await tester.pumpAndSettle();
      expect(find.textContaining('mode: "inApp"'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final mode in ['natural', 'equalHeight', 'masonry']) {
    testWidgets('网格布局在组件文档中切换 $mode', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(app(
        page: Builder(builder: (context) => MetaverseComponentPreviewPage(
          example: metaverseComponentExamples(context.l10n)
              .firstWhere((example) => example.name == 'TileGrid'),
        )),
      ));
      final choice = find.widgetWithText(FluxChoiceChip, mode);
      await tester.ensureVisible(choice);
      await tester.tap(choice);
      await tester.pumpAndSettle();
      expect(tester.widget<FluxChoiceChip>(choice).selected, isTrue);
      await tester.drag(find.byType(ListView).first, const Offset(0, 1200));
      await tester.pumpAndSettle();
      await screenshot(tester, 'tile-grid-$mode');
      expect(tester.takeException(), isNull);
    });
  }

}
