import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/read_later_item.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/read_later_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/widgets/read_later/read_later_bubble.dart';
import 'package:fluxdo/widgets/read_later/read_later_feed_entry.dart';
import 'package:fluxdo/widgets/read_later/read_later_overlay.dart';
import 'package:fluxdo/widgets/topic/topic_preview_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../helpers/app_icon_finder.dart';

void main() {
  late ProviderContainer container;
  late ReadLaterNotifier store;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    LocaleSettings.setLocale(AppLocale.zh);
    container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        categoryMapProvider.overrideWith(
          (ref) => const AsyncValue.data(<int, Category>{}),
        ),
      ],
    );
    addTearDown(container.dispose);
    store = container.read(readLaterProvider.notifier);
  });

  Future<void> pumpApp(
    WidgetTester tester, {
    double scale = 1,
    bool reduced = false,
    Widget? body,
  }) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            theme: FluxThemeData.standard(brightness: Brightness.dark, ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
                disableAnimations: reduced,
              ),
              child: Stack(children: [child!, const ReadLaterBubble()]),
            ),
            home: FluxScaffold(body: body),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  ReadLaterItem topic(int id) =>
      ReadLaterItem(topicId: id, title: '话题 $id', addedAt: DateTime.now());

  Finder card(int id) => find.descendant(
    of: find.byType(ReadLaterOverlay),
    matching: find.byKey(ValueKey(id)),
  );

  final bubble = find
      .descendant(
        of: find.byType(ReadLaterBubble),
        matching: find.byType(GestureDetector),
      )
      .hitTestable();

  Finder quickCard(int id) => find.byKey(ValueKey('read-later-quick-$id'));

  String? releaseAction(WidgetTester tester) => tester
      .widget<Semantics>(
        find.descendant(
          of: bubble,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Semantics && widget.properties.liveRegion == true,
          ),
        ),
      )
      .properties
      .value;

  double cardOpacity(WidgetTester tester, int id) => tester
      .widget<Opacity>(
        find.ancestor(of: quickCard(id), matching: find.byType(Opacity)).first,
      )
      .opacity;

  Future<void> openPreview(
    WidgetTester tester, {
    int? bookmarkPost,
    String? bookmarkType,
  }) async {
    unawaited(
      TopicPreviewDialog.show(
        navigatorKey.currentContext!,
        topic: Topic(
          id: 42,
          title: '预览中的话题',
          slug: 'preview',
          postsCount: 88,
          replyCount: 87,
          views: 12000,
          likeCount: 320,
          categoryId: '1',
          bookmarkableType: bookmarkType,
          bookmarkedPostNumber: bookmarkPost,
          lastReadPostNumber: bookmarkPost == null ? 0 : 31,
          excerpt: '<p>摘要 &amp; 正文&hellip;</p>',
        ),
        firstPostLoader: () async => null,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('首页内嵌和悬浮球互斥，切换后保留原清单', (tester) async {
    container.read(appReadyProvider.notifier).state = true;
    final prefs = container.read(preferencesProvider.notifier);
    await prefs.setReadLaterInFeed(true);
    await pumpApp(tester);
    await openPreview(tester);
    await tester.tap(find.byTooltip('加入稍后阅读'));
    await tester.pumpAndSettle();
    expect(find.text(S.current.readLater_addedInFeed), findsOneWidget);
    expect(bubble, findsNothing);
    await prefs.setReadLaterInFeed(false);
    await tester.pumpAndSettle();
    expect(bubble, findsOneWidget);
    await prefs.setReadLaterInFeed(true);
    await tester.pumpAndSettle();
    expect(bubble, findsNothing);
    expect(container.read(readLaterProvider).single.topicId, 42);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('清单切换入口只引导一次，长按或悬停可查看目标且不会切换', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    container.read(appReadyProvider.notifier).state = true;
    store.add(topic(1));
    await pumpApp(tester);
    await tester.tap(bubble);
    await tester.pumpAndSettle();
    final hint = find.text('点双箭头切换入口');
    final arrow = find.byTooltip('切换到首页内嵌');
    final close = find.byTooltip('关闭');
    expect(hint, findsOneWidget);
    expect(
      tester.getBottomLeft(hint).dy,
      lessThan(tester.getTopLeft(arrow).dy),
    );
    expect(tester.getCenter(arrow).dy, tester.getCenter(close).dy);
    expect(tester.getRect(arrow).right, lessThan(tester.getRect(close).left));
    expect(findAppIcon(AppIcons.swap), findsOneWidget);
    final target = find.text('切换到首页内嵌', findRichText: true);
    expect(target, findsNothing);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(hint, findsNothing);
    await tester.tap(close);
    await tester.pumpAndSettle();
    await tester.tap(bubble);
    await tester.pumpAndSettle();
    expect(hint, findsNothing);
    await tester.longPress(arrow);
    await tester.pumpAndSettle();
    expect(target, findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(target, findsNothing);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(4, 4));
    await mouse.moveTo(tester.getCenter(arrow));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(target, findsOneWidget);
    await mouse.removePointer();
    await tester.pumpAndSettle();
    expect(container.read(preferencesProvider).readLaterInFeed, isFalse);
    await tester.tap(close);
    await tester.pumpAndSettle();
  });

  testWidgets('从浮球打开清单可双向切换入口，卡片位置和清单内容保持不变', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    container.read(appReadyProvider.notifier).state = true;
    for (var i = 1; i <= 4; i++) {
      store.add(topic(i));
    }
    await pumpApp(tester);
    await tester.tap(bubble);
    await tester.pumpAndSettle();
    await tester.drag(card(4), const Offset(-1300, 0));
    await tester.pumpAndSettle();
    final position = tester.getTopLeft(card(1));
    final toFeed = find.byTooltip('切换到首页内嵌');
    final toBubble = find.byTooltip('切换到悬浮球');
    expect(card(1).hitTestable(), findsOneWidget);
    expect(
      tester.getBottomLeft(toFeed).dy,
      lessThan(tester.getTopLeft(card(1)).dy),
    );
    await tester.tap(toFeed);
    await tester.pumpAndSettle();
    expect(container.read(preferencesProvider).readLaterInFeed, isTrue);
    expect(find.text('已切换到首页内嵌'), findsOneWidget);
    expect(find.text('点双箭头切换入口'), findsNothing);
    expect(toBubble.hitTestable(), findsOneWidget);
    expect(tester.getTopLeft(card(1)), position);
    expect(bubble, findsNothing);
    await tester.tap(toBubble);
    await tester.pumpAndSettle();
    expect(container.read(preferencesProvider).readLaterInFeed, isFalse);
    expect(find.text('已切换到首页内嵌'), findsNothing);
    expect(find.text('已切换到悬浮球'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('已切换到悬浮球'), findsNothing);
    expect(toFeed.hitTestable(), findsOneWidget);
    expect(tester.getTopLeft(card(1)), position);
    expect(container.read(readLaterProvider).map((item) => item.topicId), [
      4,
      3,
      2,
      1,
    ]);
    expect(bubble, findsNothing);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(bubble, findsOneWidget);
  });

  testWidgets('小屏大字下续读条的标题与全部入口仍可分别点击', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    await container.read(preferencesProvider.notifier).setReadLaterInFeed(true);
    for (var i = 1; i <= maxReadLaterItems; i++) {
      store.add(topic(i).copyWith(scrollToPostNumber: 12345));
    }
    await pumpApp(
      tester,
      scale: 2,
      body: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 12),
        child: ReadLaterFeedEntry(),
      ),
    );
    final resume = find.byKey(const ValueKey('read-later-resume'));
    final all = find.byKey(const ValueKey('read-later-all'));
    expect(
      tester.getTopLeft(find.text('读到 #12345')).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.text('稍后阅读')).dy),
    );
    expect(resume.hitTestable(), findsOneWidget);
    expect(all.hitTestable(), findsOneWidget);
    expect(tester.getRect(resume).overlaps(tester.getRect(all)), isFalse);
    await tester.tap(all);
    await tester.pumpAndSettle();
    expect(find.byType(ReadLaterOverlay), findsOneWidget);
    final toBubble = find.byTooltip('切换到悬浮球');
    final beforeSwitch = tester.getCenter(toBubble);
    final intro = find.text('点双箭头切换入口');
    expect(
      tester.getBottomLeft(intro).dy,
      lessThan(tester.getTopLeft(find.text('稍后阅读').last).dy),
    );
    await tester.tap(toBubble);
    await tester.pumpAndSettle();
    expect(container.read(preferencesProvider).readLaterInFeed, isFalse);
    expect(tester.getCenter(find.byTooltip('切换到首页内嵌')), beforeSwitch);
    expect(find.text('已切换到悬浮球'), findsOneWidget);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('已切换到悬浮球'), findsNothing);
  });

  testWidgets('小屏大字预览可保存帖子书签、移出和撤销，优先保留书签楼层', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    await pumpApp(tester, scale: 2);
    await openPreview(tester, bookmarkPost: 12, bookmarkType: 'Post');
    final save = find.byTooltip('加入稍后阅读');
    final share = find.byTooltip('分享');
    expect(find.text('稍后阅读'), findsNothing);
    expect(tester.getCenter(save).dx, greaterThan(tester.getCenter(share).dx));
    expect(tester.getCenter(save).dy, tester.getCenter(share).dy);
    expect(tester.getSize(save), tester.getSize(share));
    final icon = find.descendant(
      of: find.byType(TopicPreviewDialog),
      matching: findAppIcon(AppIcons.readLater),
    );
    expect(tester.widget<AppIcon>(icon).fill, 0);
    await tester.tap(save);
    await tester.pumpAndSettle();
    final item = container.read(readLaterProvider).single;
    expect(item.scrollToPostNumber, 12);
    expect(item.excerpt, '摘要 & 正文…');
    expect(find.byType(TopicPreviewDialog), findsNothing);

    await openPreview(tester);
    expect(tester.widget<AppIcon>(icon).fill, 1);
    await tester.tap(find.byTooltip('移出稍后阅读'));
    await tester.pumpAndSettle();
    expect(store.contains(42), isFalse);
    expect(find.byType(TopicPreviewDialog), findsNothing);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(container.read(readLaterProvider).single, same(item));
    expect(tester.takeException(), isNull);
  });

  testWidgets('清单满时可从预览腾出位置并重试，未读话题不显示虚假楼层', (tester) async {
    container.read(appReadyProvider.notifier).state = true;
    for (var i = 1; i <= maxReadLaterItems; i++) {
      store.add(topic(i));
    }
    await pumpApp(tester);
    final position = tester.getCenter(bubble);
    await openPreview(tester);
    expect(bubble, findsNothing);
    await tester.tap(find.byTooltip('加入稍后阅读'));
    await tester.pumpAndSettle();
    expect(store.contains(42), isFalse);
    expect(find.byType(TopicPreviewDialog), findsOneWidget);
    await tester.tap(find.text('查看'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('移除').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(bubble, findsNothing);
    await tester.tap(find.byTooltip('加入稍后阅读'));
    await tester.pumpAndSettle();
    expect(find.byType(TopicPreviewDialog), findsNothing);
    final items = container.read(readLaterProvider);
    expect(items, hasLength(maxReadLaterItems));
    expect(items.first.topicId, 42);
    expect(items.first.scrollToPostNumber, isNull);
    expect(items.first.excerpt, '摘要 & 正文…');
    expect(tester.getCenter(bubble), position);
  });

  testWidgets('聊天书签预览不提供话题稍后阅读操作', (tester) async {
    await pumpApp(tester);
    await openPreview(tester, bookmarkType: 'ChatMessage');
    expect(find.byTooltip('加入稍后阅读'), findsNothing);
    expect(find.text('查看详情'), findsOneWidget);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
  });

  testWidgets('手机首张卡片留出下一张，横滑可浏览，短清单居中显示', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    store.add(topic(1));
    store.add(topic(2));
    await pumpApp(tester);
    final closed = ReadLaterOverlay.show();
    await tester.pumpAndSettle();
    final first = tester.getRect(card(2));
    final next = tester.getRect(card(1));
    expect(first.width, greaterThan(260));
    expect(next.left, lessThan(390));
    expect(next.left, greaterThan(first.right));
    expect(next.right, greaterThan(390));
    await tester.drag(card(2), const Offset(-280, 0));
    await tester.pumpAndSettle();
    expect(tester.getRect(card(1)).right, lessThanOrEqualTo(390));
    expect(find.byType(ReadLaterOverlay), findsOneWidget);
    store.remove(2);
    await tester.pumpAndSettle();
    expect(tester.getCenter(card(1)).dx, closeTo(195, 0.5));
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await closed;
  });

  testWidgets('宽屏按钮按整卡滚动，末尾撤销和改变窗口宽度同步更新按钮', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1190, 600);
    addTearDown(tester.view.reset);
    for (var i = 1; i <= 5; i++) {
      store.add(topic(i));
    }
    await pumpApp(tester);
    final closed = ReadLaterOverlay.show();
    await tester.pumpAndSettle();
    final left = findAppIconButton(AppIcons.chevronLeft);
    final right = findAppIconButton(AppIcons.chevronRight);
    bool enabled(Finder button) =>
        tester.widget<FluxIconButton>(button).onPressed != null;
    final start = tester.getRect(card(5)).left;
    expect(enabled(left), isFalse);
    expect(enabled(right), isTrue);
    await tester.tap(right);
    await tester.pumpAndSettle();
    expect(tester.getRect(card(4)).left, closeTo(start, 0.5));
    expect(enabled(left), isTrue);

    await tester.tap(
      find.descendant(of: card(2), matching: find.byTooltip('移除')),
    );
    await tester.pumpAndSettle();
    expect(enabled(right), isFalse);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(enabled(right), isTrue);
    tester.view.physicalSize = const Size(390, 812);
    await tester.pumpAndSettle();
    expect(right, findsNothing);
    expect(tester.takeException(), isNull);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    await closed;
  });

  testWidgets('小窗大字号下长标题和楼层不溢出，仍可移除和撤销', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 300);
    addTearDown(tester.view.reset);
    store.add(topic(1));
    store.add(
      ReadLaterItem(
        topicId: 2,
        title: '很长的话题标题' * 18,
        excerpt: '这是一段摘录。' * 18,
        scrollToPostNumber: 12345,
        addedAt: DateTime.now(),
      ),
    );
    await pumpApp(tester, scale: 2);
    final closed = ReadLaterOverlay.show();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final remove = find.byTooltip('移除').first;
    await tester.ensureVisible(remove);
    await tester.pumpAndSettle();
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(store.contains(2), isFalse);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(store.contains(2), isTrue);
    expect(tester.takeException(), isNull);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    await closed;
  });

  testWidgets('浮球只在就绪且有内容时出现，打开、关闭和撤销后正确恢复', (tester) async {
    await pumpApp(tester);
    store.add(topic(1));
    await tester.pumpAndSettle();
    expect(bubble, findsNothing);
    container.read(appReadyProvider.notifier).state = true;
    await tester.pumpAndSettle();
    expect(bubble, findsOneWidget);

    await tester.tap(bubble);
    await tester.pumpAndSettle();
    expect(bubble, findsNothing);
    expect(find.text('话题 1'), findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(bubble, findsOneWidget);

    await tester.tap(bubble);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('移除'));
    await tester.pumpAndSettle();
    expect(bubble, findsNothing);
    expect(find.byType(ReadLaterOverlay), findsNothing);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(bubble, findsOneWidget);
  });

  testWidgets('按下立即反馈，长按才出卡，滑动可退回，滑出取消时逐张收起', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    for (var i = 1; i <= 5; i++) {
      store.add(topic(i));
    }
    container.read(appReadyProvider.notifier).state = true;
    await pumpApp(tester);
    final origin = tester.getCenter(bubble);
    final press = await tester.startGesture(origin);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 175));
    final ring = find.byType(FluxCircularProgress);
    expect(
      tester.widget<FluxCircularProgress>(ring).value,
      closeTo(0.5, 0.01),
    );
    expect(quickCard(5), findsNothing);
    await tester.pump(const Duration(milliseconds: 145));
    // 长按成立前先露出一点卡边，还没有展开后排。
    final edge = tester.getRect(quickCard(5));
    expect(edge.left, lessThan(tester.getRect(bubble).left));
    expect(cardOpacity(tester, 4), 0);
    await tester.pump(const Duration(milliseconds: 30));
    await tester.pump(const Duration(milliseconds: 32));
    expect(cardOpacity(tester, 5), inExclusiveRange(0, 1));
    expect(cardOpacity(tester, 4), lessThan(cardOpacity(tester, 5)));
    final entering = tester.getRect(quickCard(5));
    expect(entering.width, greaterThan(edge.width));
    await tester.pumpAndSettle();
    expect(ring, findsNothing);
    final first = tester.getRect(quickCard(5));
    final second = tester.getRect(quickCard(4));
    expect(entering.width, lessThan(first.width));
    expect(second.width, lessThan(first.width));
    expect(second.top, lessThan(first.top));
    expect(tester.getRect(quickCard(3)).top, lessThan(second.top));
    expect(tester.getRect(quickCard(1)).top, lessThan(second.top));

    await press.moveTo(Offset(origin.dx, second.top + 24));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(
      tester.getRect(quickCard(4)).width,
      inExclusiveRange(second.width, first.width),
    );
    await tester.pumpAndSettle();
    final expanded = tester.getRect(quickCard(4));
    expect(expanded.width, closeTo(first.width, 0.01));
    expect(expanded.top, closeTo(second.top, 0.01));
    expect(tester.getRect(quickCard(5)).width, lessThan(first.width));
    expect(find.text('松手取消'), findsOneWidget);
    await press.moveBy(const Offset(0, -2));
    await tester.pumpAndSettle();
    expect(tester.getRect(quickCard(4)), expanded);
    await press.moveTo(origin);
    await tester.pumpAndSettle();
    expect(tester.getRect(quickCard(5)), first);
    expect(find.text('松手取消'), findsOneWidget);
    await press.moveTo(first.center);
    await tester.pump();
    expect(find.text('松手打开'), findsOneWidget);
    await press.moveTo(origin);
    await tester.pump();
    expect(find.text('松手取消'), findsOneWidget);
    await press.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 165));
    expect(cardOpacity(tester, 5), inExclusiveRange(0, 1));
    expect(cardOpacity(tester, 4), lessThan(cardOpacity(tester, 5)));
    // 退场以渐隐为主，不把整叠卡片倒放缩回一个点。
    expect(tester.getRect(quickCard(5)).width, greaterThan(first.width * 0.9));
    await tester.pumpAndSettle();
    expect(quickCard(5), findsNothing);
    expect(tester.getCenter(bubble), origin);
    expect(navigatorKey.currentState!.canPop(), isFalse);
  });

  testWidgets('只在浮球一侧预览或沿边翻到末尾，松手都不会打开话题', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    for (var i = 1; i <= 5; i++) {
      store.add(topic(i));
    }
    container.read(appReadyProvider.notifier).state = true;
    await pumpApp(tester);
    final origin = tester.getCenter(bubble);
    for (final id in [5, 4, 1]) {
      final press = await tester.startGesture(origin);
      await tester.pump(const Duration(milliseconds: 360));
      await tester.pumpAndSettle();
      expect(find.text('松手取消'), findsOneWidget);
      expect(
        tester.getBottomLeft(find.text('松手取消')).dy,
        lessThan(tester.getTopLeft(quickCard(1)).dy),
      );
      final width = tester.getRect(quickCard(5)).width;
      if (id != 5) {
        await press.moveTo(
          Offset(origin.dx, tester.getTopLeft(quickCard(id)).dy + 24),
        );
        await tester.pumpAndSettle();
      }
      expect(tester.getRect(quickCard(id)).width, closeTo(width, 0.01));
      expect(find.text('松手打开'), findsNothing);
      await press.up();
      await tester.pumpAndSettle();
      expect(navigatorKey.currentState!.canPop(), isFalse);
      expect(tester.getCenter(bubble), origin);
    }
  });

  testWidgets('沿边翻动时滑进卡片，停住或轻微抖动不会改变松手目标', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    for (var i = 1; i <= 5; i++) {
      store.add(topic(i));
    }
    container.read(appReadyProvider.notifier).state = true;
    await pumpApp(tester);
    final origin = tester.getCenter(bubble);

    for (final dy in [64.0, 130.0]) {
      final press = await tester.startGesture(origin);
      await tester.pump(const Duration(milliseconds: 360));
      await tester.pumpAndSettle();
      await press.moveBy(Offset(0, -dy));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      await press.moveBy(const Offset(-102, 0));
      await tester.pump();
      final expected = releaseAction(tester);
      expect(expected, startsWith('松手打开 话题'));
      await tester.pumpAndSettle();
      expect(releaseAction(tester), expected);
      await press.moveBy(const Offset(1, 1));
      await tester.pumpAndSettle();
      expect(releaseAction(tester), expected);
      await press.moveTo(origin);
      await tester.pump();
      expect(releaseAction(tester), '松手取消');
      await press.up();
      await tester.pumpAndSettle();
      expect(navigatorKey.currentState!.canPop(), isFalse);
    }
  });

  testWidgets('上下直滑时目标原地展开，前后都能滑回，滑出取消', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    for (var i = 1; i <= 5; i++) {
      store.add(
        ReadLaterItem(
          topicId: i,
          title: '话题 $i',
          excerpt: '第 $i 条摘要',
          scrollToPostNumber: i,
          addedAt: DateTime.now(),
        ),
      );
    }
    container.read(appReadyProvider.notifier).state = true;
    await pumpApp(tester);
    final origin = tester.getCenter(bubble);
    final press = await tester.startGesture(origin);
    await tester.pump(const Duration(milliseconds: 360));
    await tester.pumpAndSettle();
    final first = tester.getRect(quickCard(5));
    final top = tester.getTopLeft(quickCard(1)).dy;
    final hint = tester.getCenter(find.text('松手取消')).dy;
    double progressOpacity(int index) => tester
        .widget<Opacity>(
          find
              .ancestor(
                of: find.text('$index / 5'),
                matching: find.byType(Opacity),
              )
              .first,
        )
        .opacity;

    for (final id in [5, 4, 3, 2, 1, 2, 3, 4, 5]) {
      final target = tester.getRect(quickCard(id));
      final point = target.center;
      await press.moveTo(point);
      await tester.pump();
      expect(releaseAction(tester), '松手打开 话题 $id');
      if (target.width < first.width) {
        await tester.pump(const Duration(milliseconds: 42));
        // 两张卡片都只展开一半，不能在卡边露出半行楼层。
        for (var i = 1; i <= 5; i++) {
          expect(progressOpacity(i), 0);
        }
      }
      await tester.pumpAndSettle();
      final expanded = tester.getRect(quickCard(id));
      expect(expanded.contains(point), isTrue);
      expect(expanded.width, closeTo(first.width, 0.01));
      expect(expanded.height, closeTo(first.height, 0.01));
      expect(tester.getTopLeft(quickCard(1)).dy, closeTo(top, 0.01));
      expect(
        tester.getBottomRight(quickCard(5)).dy,
        closeTo(first.bottom, 0.01),
      );
      expect(tester.getCenter(find.text('松手打开')).dy, closeTo(hint, 0.01));
      expect(
        find.descendant(
          of: quickCard(id),
          matching: findAppIcon(AppIcons.check),
        ),
        findsNothing,
      );
      for (var i = 1; i <= 5; i++) {
        expect(progressOpacity(i), i == 6 - id ? 1 : 0);
      }
    }
    await press.moveTo(origin);
    await tester.pump();
    expect(find.text('松手取消'), findsOneWidget);
    await press.up();
    await tester.pumpAndSettle();
    expect(navigatorKey.currentState!.canPop(), isFalse);
  });

  testWidgets('连续扫过卡片接缝时不闪回取消，减少动态效果时同样可以往返', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    for (var i = 1; i <= 5; i++) {
      store.add(topic(i));
    }
    container.read(appReadyProvider.notifier).state = true;
    for (final reduced in [false, true]) {
      await pumpApp(tester, reduced: reduced);
      final press = await tester.startGesture(tester.getCenter(bubble));
      await tester.pump(const Duration(milliseconds: 360));
      await tester.pumpAndSettle();
      final first = tester.getRect(quickCard(5));
      final x = first.right - 36;
      final start = first.center.dy;
      final end = tester.getTopLeft(quickCard(1)).dy + 24;
      final actions = <String?>[];
      for (var i = 0; i <= 100; i++) {
        final dy = (end - start) * (1 - (i - 50).abs() / 50);
        await press.moveTo(Offset(x, start + dy));
        await tester.pump(const Duration(milliseconds: 8));
        final action = releaseAction(tester);
        if (actions.isEmpty || actions.last != action) actions.add(action);
        if (reduced && i == 50) {
          expect(tester.getRect(quickCard(1)).width, first.width);
        }
      }
      expect(actions, [
        for (final id in [5, 4, 3, 2, 1, 2, 3, 4, 5]) '松手打开 话题 $id',
      ]);
      await press.cancel();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('手指停在卡片外，展开动画不能自行把取消变成打开', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    store.add(topic(1));
    container.read(appReadyProvider.notifier).state = true;
    await pumpApp(tester);
    final origin = tester.getCenter(bubble);
    final press = await tester.startGesture(origin);
    await tester.pump(const Duration(milliseconds: 360));
    await tester.pump(const Duration(milliseconds: 32));
    final point = Offset(48, origin.dy);
    expect(tester.getRect(quickCard(1)).contains(point), isFalse);
    await press.moveTo(point);
    await tester.pumpAndSettle();
    expect(tester.getRect(quickCard(1)).contains(point), isTrue);
    expect(find.text('松手取消'), findsOneWidget);
    await press.up();
    await tester.pumpAndSettle();
    expect(navigatorKey.currentState!.canPop(), isFalse);
  });

  testWidgets('卡片边缘防误触，滑出后抬手坐标偏回卡内也不会打开话题', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    store.add(topic(1));
    container.read(appReadyProvider.notifier).state = true;
    await pumpApp(tester);
    final origin = tester.getCenter(bubble);
    final pointer = TestPointer();
    await tester.sendEventToBinding(pointer.down(origin));
    await tester.pump(const Duration(milliseconds: 360));
    await tester.pumpAndSettle();
    final card = tester.getRect(quickCard(1));
    await tester.sendEventToBinding(
      pointer.move(card.centerRight - const Offset(2, 0)),
    );
    await tester.pump();
    expect(find.text('松手取消'), findsOneWidget);
    await tester.sendEventToBinding(pointer.move(card.center));
    await tester.pump();
    expect(find.text('松手打开'), findsOneWidget);
    await tester.sendEventToBinding(
      pointer.move(card.centerRight - const Offset(2, 0)),
    );
    await tester.pump();
    expect(find.text('松手打开'), findsOneWidget);
    await tester.sendEventToBinding(
      pointer.move(card.topLeft + const Offset(1, 1)),
    );
    await tester.pump();
    expect(find.text('松手取消'), findsOneWidget);
    // 抬手本身没有新的移动反馈，按最后提示的动作执行。
    await tester.sendEventToBinding(
      pointer.up().copyWith(position: card.center),
    );
    expect(navigatorKey.currentState!.canPop(), isFalse);
    await tester.pumpAndSettle();
    expect(quickCard(1), findsNothing);
  });

  testWidgets('卡片刚露边时松手仍是轻点，开始拖动也不会留下快选', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    store.add(topic(1));
    container.read(appReadyProvider.notifier).state = true;
    await pumpApp(tester);
    final origin = tester.getCenter(bubble);
    final tap = await tester.startGesture(origin);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 314));
    expect(cardOpacity(tester, 1), inExclusiveRange(0, 1));
    await tap.up();
    await tester.pumpAndSettle();
    expect(find.byType(ReadLaterOverlay), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(quickCard(1), findsNothing);

    final drag = await tester.startGesture(origin);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 308));
    await drag.moveBy(const Offset(-50, 0));
    await tester.pump(const Duration(milliseconds: 100));
    await drag.moveBy(const Offset(-225, 20));
    await drag.up();
    await tester.pumpAndSettle();
    expect(tester.getCenter(bubble).dx, lessThan(48));
    expect(quickCard(1), findsNothing);
    expect(find.byType(FluxCircularProgress), findsNothing);
    expect(navigatorKey.currentState!.canPop(), isFalse);
  });

  testWidgets('跨卡后立即反向，从当前大小平滑收回，松手提示同步切换', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    for (var i = 1; i <= 4; i++) {
      store.add(topic(i));
    }
    container.read(appReadyProvider.notifier).state = true;
    await pumpApp(tester);
    final origin = tester.getCenter(bubble);
    final press = await tester.startGesture(origin);
    await tester.pump(const Duration(milliseconds: 360));
    await tester.pumpAndSettle();
    final first = tester.getRect(quickCard(4));
    final last = tester.getRect(quickCard(1));
    await press.moveTo(last.center);
    await tester.pump();
    expect(releaseAction(tester), '松手打开 话题 1');
    var previous = last.width;
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      final width = tester.getRect(quickCard(1)).width;
      expect(width, greaterThan(previous));
      expect(width - previous, lessThan(6));
      // 跨过的标题不会依次闪出摘要。
      expect(tester.getRect(quickCard(2)).width, closeTo(last.width, 0.01));
      previous = width;
    }
    await press.moveTo(first.center);
    await tester.pump();
    expect(releaseAction(tester), '松手打开 话题 4');
    expect(tester.getRect(quickCard(1)).width, closeTo(previous, 0.01));
    await tester.pump(const Duration(milliseconds: 32));
    expect(
      tester.getRect(quickCard(1)).width,
      inExclusiveRange(last.width, previous),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(quickCard(1)), last);
    await press.cancel();
    await tester.pumpAndSettle();
    expect(quickCard(4), findsNothing);
    expect(navigatorKey.currentState!.canPop(), isFalse);
  });

  testWidgets('浮球拖到左上后向下出卡，系统取消或清单变化都不会误开话题', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    store.add(topic(1));
    store.add(topic(2));
    container.read(appReadyProvider.notifier).state = true;
    await pumpApp(tester);
    await tester.drag(bubble, const Offset(-310, -410));
    await tester.pumpAndSettle();
    final origin = tester.getCenter(bubble);
    final press = await tester.startGesture(origin);
    await tester.pump(const Duration(milliseconds: 360));
    await tester.pumpAndSettle();
    expect(tester.getRect(quickCard(2)).left, greaterThan(origin.dx));
    expect(
      tester.getRect(quickCard(1)).bottom,
      greaterThan(tester.getRect(quickCard(2)).bottom),
    );
    final initial = tester.getRect(quickCard(2));
    final lower = tester.getRect(quickCard(1));
    await press.moveTo(Offset(origin.dx, lower.center.dy));
    await tester.pumpAndSettle();
    expect(tester.getRect(quickCard(1)).width, closeTo(initial.width, 0.01));
    expect(tester.getRect(quickCard(1)).bottom, closeTo(lower.bottom, 0.01));
    expect(find.text('松手取消'), findsOneWidget);
    await press.moveTo(tester.getCenter(quickCard(1)));
    await tester.pump();
    expect(find.text('松手打开'), findsOneWidget);
    await press.cancel();
    await tester.pumpAndSettle();
    expect(quickCard(1), findsNothing);

    final again = await tester.startGesture(origin);
    await tester.pump(const Duration(milliseconds: 360));
    await tester.pumpAndSettle();
    await again.moveTo(tester.getCenter(quickCard(2)));
    await tester.pump();
    expect(find.text('松手打开'), findsOneWidget);
    store.remove(2);
    await tester.pump();
    await again.up();
    await tester.pumpAndSettle();
    expect(quickCard(2), findsNothing);
    expect(navigatorKey.currentState!.canPop(), isFalse);
    expect(tester.getCenter(bubble), origin);
  });

  testWidgets('小窗大字减少动态效果时仍可长按，滑出即取消', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 300);
    addTearDown(tester.view.reset);
    store.add(topic(1));
    store.add(topic(2));
    container.read(appReadyProvider.notifier).state = true;
    await pumpApp(tester, scale: 2, reduced: true);
    final origin = tester.getCenter(bubble);
    final press = await tester.startGesture(origin);
    await tester.pump(const Duration(milliseconds: 175));
    expect(find.byType(FluxCircularProgress), findsNothing);
    await tester.pump(const Duration(milliseconds: 180));
    expect(cardOpacity(tester, 2), 1);
    expect(find.text('松手取消'), findsOneWidget);
    await press.moveTo(tester.getCenter(quickCard(2)));
    await tester.pump();
    expect(find.text('松手打开'), findsOneWidget);
    await press.moveTo(origin);
    await tester.pump();
    expect(find.text('松手取消'), findsOneWidget);
    await press.up();
    await tester.pump();
    expect(quickCard(2), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('浮球和两位计数吸附在屏幕两侧时完整可见，收起清单后保留位置', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    for (var i = 1; i <= maxReadLaterItems; i++) {
      store.add(topic(i));
    }
    container.read(appReadyProvider.notifier).state = true;
    await pumpApp(tester);
    final book = findAppIcon(AppIcons.readLater);
    final count = find.text('$maxReadLaterItems');
    expect(tester.getRect(book).right, lessThanOrEqualTo(390));
    expect(tester.getCenter(count).dx, lessThan(tester.getCenter(book).dx));
    // 拖动已经成立时，即使停留超过长按阈值也不能触发续读。
    final gesture = await tester.startGesture(tester.getCenter(book));
    await tester.pump(const Duration(milliseconds: 180));
    await gesture.moveBy(const Offset(-45, -12));
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.moveBy(const Offset(-255, -108));
    await gesture.up();
    await tester.pumpAndSettle();
    final position = tester.getCenter(book);
    expect(position.dx, lessThan(48));
    expect(tester.getRect(book).left, greaterThanOrEqualTo(0));
    expect(tester.getCenter(count).dx, greaterThan(position.dx));
    expect(find.byType(ReadLaterOverlay), findsNothing);
    await tester.tap(book);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(tester.getCenter(book), position);
  });

  testWidgets('满十条时长按只展开一屏，点按可以滑到最早一条并撤销移除', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    addTearDown(tester.view.reset);
    for (var i = 1; i <= maxReadLaterItems; i++) {
      store.add(topic(i));
    }
    container.read(appReadyProvider.notifier).state = true;
    await pumpApp(tester);
    final press = await tester.startGesture(tester.getCenter(bubble));
    await tester.pump(const Duration(milliseconds: 360));
    await tester.pumpAndSettle();
    expect(quickCard(maxReadLaterItems), findsOneWidget);
    expect(quickCard(maxReadLaterItems - 4), findsOneWidget);
    expect(quickCard(maxReadLaterItems - 5), findsNothing);
    expect(quickCard(1), findsNothing);
    await press.up();
    await tester.pumpAndSettle();
    expect(navigatorKey.currentState!.canPop(), isFalse);

    await tester.tap(bubble);
    await tester.pumpAndSettle();
    expect(
      find.text('$maxReadLaterItems / $maxReadLaterItems'),
      findsOneWidget,
    );
    await tester.drag(card(maxReadLaterItems), const Offset(-3200, 0));
    await tester.pumpAndSettle();
    final remove = find.descendant(of: card(1), matching: find.byTooltip('移除'));
    expect(remove.hitTestable(), findsOneWidget);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(store.contains(1), isFalse);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    final restored = container.read(readLaterProvider);
    expect(restored, hasLength(maxReadLaterItems));
    expect(restored.last.topicId, 1);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
  });

  testWidgets('清单内移除和撤销同步更新数量，清单保持打开', (tester) async {
    store.add(topic(1));
    store.add(topic(2));
    await pumpApp(tester);
    final closed = ReadLaterOverlay.show();
    await tester.pumpAndSettle();
    expect(find.text('2 / $maxReadLaterItems'), findsOneWidget);
    await tester.tap(find.byTooltip('移除').first);
    await tester.pumpAndSettle();
    expect(find.text('1 / $maxReadLaterItems'), findsOneWidget);
    expect(find.text('话题 2'), findsNothing);
    await tester.tap(find.byTooltip('切换到首页内嵌'));
    await tester.pumpAndSettle();
    expect(find.text('已切换到首页内嵌'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(find.text('2 / $maxReadLaterItems'), findsOneWidget);
    expect(find.text('话题 2'), findsOneWidget);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    await closed;
  });
}
