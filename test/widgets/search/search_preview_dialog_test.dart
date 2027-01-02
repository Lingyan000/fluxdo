import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/slang/strings.g.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/search_result.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/topic_card_style.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/widgets/search/search_preview_dialog.dart';
import 'package:fluxdo/widgets/search/search_post_card.dart';
import 'package:fluxdo/widgets/common/morphing_dialog_anchor.dart';
import 'package:fluxdo/widgets/common/morphing_dialog_shell.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card_appearance.dart';
import 'package:fluxdo/widgets/topic/topic_card_layout.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/chat_reactions.dart';

SearchPost _post() {
  return SearchPost(
    id: 1,
    username: 'tester',
    avatarTemplate: '',
    createdAt: DateTime.now(),
    likeCount: 5,
    blurb: 'search result blurb text for preview',
    postNumber: 3,
    topic: SearchTopic(
      id: 10,
      slug: 'search-topic',
      title: 'Search Topic Title',
      postsCount: 20,
      views: 100,
      categoryId: 1,
      tags: const [],
      closed: false,
      archived: false,
    ),
  );
}

void main() {
  testWidgets('搜索结果及长按预览保留图片表情和高亮内部的完整短代码', (tester) async {
    await cacheChatReactions(tester, ['smile']);
    final post = SearchPost.fromJson(
      {
        'id': 38,
        'topic_id': 12,
        'username': 'tester',
        'topic_title_headline':
            '标题 :<span class="search-highlight">smile</span>:',
        'blurb': '摘要<img class="emoji" alt=":smile:">结束',
      },
      {'id': 12, 'title': '标题 :smile:'},
    );
    await _pumpSourcePreview(tester, post: post);
    final layout = tester
        .widget<PaintedTopicCard>(find.byType(PaintedTopicCard))
        .layout;
    expect(layout.titleEmojis, hasLength(1));
    expect(layout.excerptEmojis, hasLength(1));
    await tester.longPress(find.byType(SearchPostCard));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('search-preview-root')),
        matching: find.image(chatReactionImage('smile')),
      ),
      findsNWidgets(2),
    );
  });

  testWidgets('搜索命中与同一话题共用排版，保留命中摘要和楼层', (tester) async {
    await _pumpSourcePreview(tester);
    final post = SearchResult.fromJson({
      'posts': [
        {
          'id': 37,
          'topic_id': 12,
          'username': 'tester',
          'post_number': 3,
          'like_count': 4,
          'topic_title_headline': '<span class="search-highlight">已解决</span>',
          'blurb': '高亮<span class="search-highlight">摘要</span>',
        },
      ],
      'topics': [
        {
          'id': 12,
          'title': '已解决',
          'has_accepted_answer': true,
          'category_id': 2,
          'posts_count': 236,
          'views': 501,
          'tags': ['flutter'],
        },
      ],
    }).posts.single;
    final hit = post.topic!;
    expect(hit.hasAcceptedAnswer, isTrue);
    expect(_post().topic!.hasAcceptedAnswer, isFalse);
    final topic = Topic(
      id: hit.id,
      title: hit.title,
      slug: hit.slug,
      categoryId: '2',
      postsCount: hit.postsCount,
      replyCount: hit.postsCount - 1,
      views: hit.views,
      likeCount: post.likeCount,
      lastPosterUsername: post.username,
      lastPostedAt: post.createdAt,
      hasAcceptedAnswer: hit.hasAcceptedAnswer,
      tags: hit.tags,
    );
    final theme = FluxThemeData.standard();
    final category = Category(
      id: 2,
      name: '开发',
      slug: 'develop',
      color: '0088CC',
      textColor: 'FFFFFF',
    );
    for (final width in [600.0, 366.0, 200.0]) {
      final statsWidth = TopicCardAppearance.metadataWidth(
        width,
        continuous: false,
      );
      final regular = TopicCardLayout.obtain(
        identity: 'topic:12',
        topic: topic,
        width: width,
        theme: theme,
        category: category,
        emojiUrlOf: topicCardEmojiUrlResolver,
        statsAvailableWidth: statsWidth,
        excerptText: '高亮摘要',
      );
      final result = TopicCardLayout.obtainSearch(
        identity: 'search:37',
        post: post,
        width: width,
        theme: theme,
        category: category,
        emojiUrlOf: topicCardEmojiUrlResolver,
        statsAvailableWidth: statsWidth,
      );
      expect(result.avatarRect, regular.avatarRect);
      expect(result.titleIcons.single.$1, regular.titleIcons.single.$1);
      expect(result.title!.height, regular.title!.height);
      expect(result.excerptOffset, regular.excerptOffset);
      expect(result.authorOffset, regular.authorOffset);
      expect(result.catTagsOffset, regular.catTagsOffset);
      expect(result.statsOffset, regular.statsOffset);
      expect(result.statsIcons.length, regular.statsIcons.length);
      expect(result.timeOffset, regular.timeOffset);
      expect(result.cardHeight, regular.cardHeight);
      expect(result.semanticsLabel, regular.semanticsLabel);
      expect(result.excerpt, isNotNull);
      expect(result.extraFills, isNotEmpty);
      regular.dispose();
      result.dispose();
    }
  });

  testWidgets('修改话题卡片偏好后，已显示的搜索结果同步重排', (tester) async {
    await _pumpSourcePreview(tester);
    final card = find.byType(PaintedTopicCard);
    final container = ProviderScope.containerOf(
      tester.element(card),
      listen: false,
    );
    final initial = tester.widget<PaintedTopicCard>(card).layout;
    final titleHeight = initial.title!.height;
    expect(initial.author, isNotNull);
    expect(initial.stats, isNotNull);
    addTearDown(() => TopicCardStyleScope.current = TopicCardStyle.defaults);
    await container
        .read(preferencesProvider.notifier)
        .setTopicCardStyle(
          const TopicCardStyle(
            avatarLayout: TopicCardAvatarLayout.column,
            titleFontSize: 18,
            showAuthor: false,
            showReplies: false,
            showViews: false,
            showLikes: false,
          ),
        );
    await tester.pumpAndSettle();
    final updated = tester.widget<PaintedTopicCard>(card).layout;
    expect(updated, isNot(same(initial)));
    expect(updated.title!.height, greaterThan(titleHeight));
    expect(updated.avatarRect.width, 40);
    expect(updated.author, isNull);
    expect(updated.stats, isNull);
    expect(updated.excerpt, isNotNull);
  });

  testWidgets('搜索快照贴回原位后交接，路由移除前真实卡片已可见', (tester) async {
    await _pumpSourcePreview(tester);
    final card = find.byType(PaintedTopicCard);
    final cardBounds = tester.getRect(card);
    final appearance = tester.widget<PaintedTopicCard>(card).layout.appearance;
    expect(appearance.gap, 6);
    final visibleCard =
        cardBounds.topLeft &
        Size(cardBounds.width, cardBounds.height - appearance.gap);
    await tester.longPress(card);
    await tester.pump();
    final shell = tester.widget<MorphingDialogShell>(
      find.byType(MorphingDialogShell),
    );
    expect(shell.source, isNotNull);
    expect(shell.source!.rect, visibleCard);
    expect(shell.anchorRadius, appearance.radius);
    expect(_sourceOpacity(tester), 0);
    await tester.pumpAndSettle();
    navigatorKey.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(_sourceOpacity(tester), 0);
    final surface = find.byKey(const ValueKey('morphing-shell'));
    var overlap = 0;
    for (var i = 0; i < 13; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (_sourceOpacity(tester) == 1) {
        overlap++;
        expect(tester.getRect(surface), visibleCard);
      }
    }
    expect(overlap, greaterThan(1));
    await tester.pumpAndSettle();
    expect(_sourceOpacity(tester), 1);
    expect(tester.getRect(card), cardBounds);
    expect(tester.takeException(), isNull);
  });

  testWidgets('路由被直接移除时也会归还源卡片', (tester) async {
    await _pumpSourcePreview(tester);
    await tester.longPress(find.byType(PaintedTopicCard));
    await tester.pumpAndSettle();
    final route = ModalRoute.of(
      tester.element(find.byType(MorphingDialogShell)),
    )!;
    navigatorKey.currentState!.removeRoute(route);
    await tester.pumpAndSettle();
    expect(_sourceOpacity(tester), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('来源在预览期间被移除时，关闭留在当前位置淡出', (tester) async {
    final showSource = ValueNotifier(true);
    addTearDown(showSource.dispose);
    await _pumpSourcePreview(tester, showSource: showSource);
    await tester.longPress(find.byType(PaintedTopicCard));
    await tester.pumpAndSettle();
    final shellFinder = find.byKey(const ValueKey('morphing-shell'));
    final openedRect = tester.getRect(shellFinder);
    showSource.value = false;
    await tester.pump();
    navigatorKey.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getRect(shellFinder), openedRect);
    await tester.pumpAndSettle();
    expect(shellFinder, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('搜索预览:一镜到底壳从锚点变形展开并收回', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    const anchor = Rect.fromLTRB(20, 400, 380, 478);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoryMapProvider.overrideWith(
            (ref) => const AsyncValue.data(<int, Category>{}),
          ),
        ],
        child: TranslationProvider(
          child: AppWindow(
            locale: const Locale('zh'),
            navigatorKey: navigatorKey,
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: FluxScaffold(
              body: Center(
                child: Builder(
                  builder: (context) => FluxButton(
                    onPressed: () => SearchPreviewDialog.show(
                      context,
                      post: _post(),
                      anchorRect: anchor,
                    ),
                    child: const Text('open-preview'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open-preview'));
    await tester.pump();

    // 首帧:飞行壳精确落在锚点 rect
    final shell = find.byKey(const ValueKey('morphing-shell'));
    expect(shell, findsOneWidget);
    final initialRect = tester.getRect(shell);
    expect(initialRect.left, closeTo(anchor.left, 0.01));
    expect(initialRect.top, closeTo(anchor.top, 0.01));

    // 中途:壳离开锚点向屏幕中心飞行
    await tester.pump(const Duration(milliseconds: 150));
    final midRect = tester.getRect(shell);
    const screenCenter = Offset(400, 300);
    final initialDist = (initialRect.center - screenCenter).distance;
    final midDist = (midRect.center - screenCenter).distance;
    expect(midDist, lessThan(initialDist * 0.6));

    // 落座:壳与内容柱 rect 重合,预览内容完整可见
    await tester.pumpAndSettle();
    final contentFinder = find.byKey(const ValueKey('search-preview-root'));
    expect(contentFinder, findsOneWidget);
    expect(find.text('Search Topic Title'), findsOneWidget);
    final settledShell = tester.getRect(shell);
    final contentRect = tester.getRect(contentFinder);
    expect(settledShell.height, closeTo(contentRect.height, 1));

    // 点 barrier 关闭:壳沿同路径飞回锚点,直到路由移除
    await tester.tapAt(const Offset(10, 10));
    Rect lastShellRect = tester.getRect(shell);
    var guard = 0;
    while (tester.widgetList(shell).isNotEmpty && guard++ < 40) {
      lastShellRect = tester.getRect(shell);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(lastShellRect.top, closeTo(anchor.top, 80));
    expect(find.byKey(const ValueKey('search-preview-root')), findsNothing);
  });
}

double _sourceOpacity(WidgetTester tester) => tester
    .widget<Opacity>(
      find
          .descendant(
            of: find.byType(MorphingDialogAnchor),
            matching: find.byType(Opacity),
          )
          .first,
    )
    .opacity;

Future<void> _pumpSourcePreview(
  WidgetTester tester, {
  ValueNotifier<bool>? showSource,
  SearchPost? post,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    TranslationProvider(
      child: AppWindow(
        navigatorKey: navigatorKey,
        home: const SizedBox.shrink(),
      ),
    ),
  );
  // 排版缓存的分钟心跳常驻进程，在 fakeAsync 之外初始化；时间文案需要已挂载的翻译上下文。
  await tester.runAsync(() async {
    TopicCardLayout.obtainSearch(
      identity: 'preview-test-clock',
      post: _post(),
      width: 400,
      theme: FluxThemeData.standard(),
      category: null,
      emojiUrlOf: topicCardEmojiUrlResolver,
    );
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        categoryMapProvider.overrideWith(
          (ref) => const AsyncValue.data(<int, Category>{}),
        ),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: FluxScaffold(
            body: Builder(
              builder: (context) {
                final card = SearchPostCard(
                  post: post ?? _post(),
                  onLongPress: (sourceContext) => SearchPreviewDialog.show(
                    context,
                    sourceContext: sourceContext,
                    post: post ?? _post(),
                  ),
                );
                if (showSource == null) return card;
                return ValueListenableBuilder<bool>(
                  valueListenable: showSource,
                  builder: (context, visible, child) =>
                      visible ? child! : const SizedBox.shrink(),
                  child: card,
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
