import 'dart:async';
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show GlyphPrebaker;
import 'package:flutter_test/flutter_test.dart';

import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/topic_card_style.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/utils/idle_task.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart' show TopicUnreadCount;
import 'package:fluxdo/widgets/topic/topic_card_layout.dart';
import 'package:fluxdo/widgets/topic/topic_card_prewarmer.dart';

Topic _makeTopic(
  int id, {
  String? title,
  bool closed = true,
  bool hasAcceptedAnswer = true,
  int unread = 3,
}) {
  return Topic(
    id: id,
    title: title ?? '测试话题 #$id 标题文本',
    slug: 'topic-$id',
    postsCount: 20,
    replyCount: 19,
    views: 500,
    likeCount: 15,
    lastPosterUsername: 'alice',
    categoryId: '1',
    closed: closed,
    hasAcceptedAnswer: hasAcceptedAnswer,
    unread: unread,
    tags: const [Tag(name: 'flutter')],
  );
}

Category _makeCategory() => Category(
  id: 1,
  name: '开发',
  slug: 'dev',
  color: '0088CC',
  textColor: 'FFFFFF',
);

TopicCardLayout _obtainRichLayout({
  required String identity,
  required Topic topic,
  required FluxThemeData theme,
  required Category category,
  double width = 360,
}) {
  return TopicCardLayout.obtain(
    identity: identity,
    topic: topic,
    width: width,
    theme: theme,
    category: category,
    emojiUrlOf: (_) => '',
    statsAvailableWidth: 500,
    excerptText: '这是一段用于测试段落释放的摘要正文',
    bandPinned: true,
    bandPinnedLabel: '置顶',
    bandName: '书签备注',
    bandReminder: ' 明天提醒',
  );
}

List<ui.Paragraph> _collectParagraphs(TopicCardLayout layout) {
  return [
    if (layout.band != null) layout.band!,
    if (layout.title != null) layout.title!,
    if (layout.excerpt != null) layout.excerpt!,
    if (layout.author != null) layout.author!,
    if (layout.time != null) layout.time!,
    if (layout.catTags != null) layout.catTags!,
    if (layout.stats != null) layout.stats!,
    for (final (_, p) in layout.extraTexts) p,
  ];
}

void _expectRichIcons(TopicCardLayout layout) {
  // 标题中关闭和已解决、色带三枚、统计三枚，均独立于文字段落。
  expect(layout.titleIcons, hasLength(2));
  expect(layout.bandIcons, hasLength(3));
  expect(layout.statsIcons, hasLength(3));
  for (final (rect, _) in layout.statsIcons) {
    expect(rect.size, const Size(16, 13));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TopicCardLayout.evictAll();
    GlyphPrebaker.resetStatsForTesting();
    resetIdleTaskInteractionState();
  });

  testWidgets('普通与置顶话题的未读数保留各自字号和内边距', (tester) async {
    for (final compact in [false, true]) {
      for (final detail in DetailStyle.values) {
        final theme = FluxThemeData.standard(
          extensions: [ThemeStyle(detail: detail)],
          textTheme: const FluxTypeScale(labelSmall: TextStyle(fontSize: 13)),
        );
        await tester.pumpWidget(
          AppWindow(
            theme: theme,
            themeAnimationDuration: Duration.zero,
            home: Center(child: TopicUnreadCount(125, compact: compact)),
          ),
        );
        final number = find.text('125');
        final text = tester.widget<Text>(number).style!;
        final box = tester.getSize(find.byType(TopicUnreadCount));
        final label = tester.getSize(number);
        expect(box, Size(label.width + 12, label.height + 4));
        expect(text.fontSize, compact ? 10 : 13);
        if (detail == DetailStyle.dial) {
          expect(text.color, theme.colorScheme.primary);
        }
        if (detail == DetailStyle.overprint) {
          expect(text.color, theme.colorScheme.onPrimary);
        }
      }
    }
  });

  test('刻度未读标记沿用原有槽位，切换细节不会复用错误的缓存', () {
    final topic = _makeTopic(1, unread: 0).copyWith(unseen: true);
    final category = _makeCategory();
    TopicCardLayout layoutFor(DetailStyle detail) => _obtainRichLayout(
      identity: 'topic:detail',
      topic: topic,
      theme: FluxThemeData.standard(extensions: [ThemeStyle(detail: detail)]),
      category: category,
    );
    final plain = layoutFor(DetailStyle.plain);
    final height = plain.cardHeight;
    expect(plain.extraFills, hasLength(1));
    final dial = layoutFor(DetailStyle.dial);
    expect(plain.isDisposed, isTrue);
    expect(dial.extraFills, hasLength(3));
    expect(dial.cardHeight, height);
    expect(dial.extraTexts, isEmpty);
    final count = _obtainRichLayout(
      identity: 'topic:detail',
      topic: topic.copyWith(unread: 125),
      theme: FluxThemeData.standard(
        extensions: const [ThemeStyle(detail: DetailStyle.dial)],
      ),
      category: category,
    );
    expect(count.extraFills.single.$1.width, 2);
    expect(count.extraTexts, hasLength(1));
  });

  test('套印保留未读槽位，画报独立排版并在切换字体后重新测量', () {
    final topic = _makeTopic(1);
    final category = _makeCategory();
    TopicCardLayout layout(FluxThemeData theme) => _obtainRichLayout(
      identity: 'topic:print',
      topic: topic,
      theme: theme,
      category: category,
    );
    final plain = layout(FluxThemeData.standard());
    final height = plain.cardHeight;
    final top = plain.titleOffset.dy;
    final stamp = FluxThemeData.standard(
      extensions: const [ThemeStyle(detail: DetailStyle.overprint)],
    );
    final overprint = layout(stamp);
    expect(overprint.cardHeight, height);
    expect(overprint.extraFills.map((fill) => fill.$2), [
      stamp.colorScheme.onSurface,
      stamp.colorScheme.primary,
    ]);
    expect(overprint.bandColor, stamp.colorScheme.onSurface);
    final magazine = FluxThemeData.standard(
      extensions: const [ThemeStyle(detail: DetailStyle.editorial)],
    );
    final editorial = layout(magazine);
    expect(editorial.titleOffset.dy, greaterThan(top));
    expect(editorial.cardHeight, greaterThan(height));
    expect(editorial.extraFills, hasLength(1));
    final serif = magazine.copyWith(
      textTheme: magazine.textTheme.copyWith(
        titleMedium: magazine.textTheme.titleMedium!.copyWith(
          fontFamily: 'Songti SC',
        ),
      ),
    );
    expect(layout(serif), isNot(same(editorial)));
    expect(editorial.isDisposed, isTrue);
  });

  test('仅有提醒的书签靠右显示，提醒图标和时间都落在标题上方', () {
    final layout = TopicCardLayout.obtain(
      identity: 'bookmark:reminder-only',
      topic: _makeTopic(1, unread: 0),
      width: 360,
      theme: FluxThemeData.standard(),
      category: null,
      emojiUrlOf: (_) => '',
      bookmarkCaption: true,
      bandReminder: ' 明天 09:00',
    );
    expect(layout.hasBand, isFalse);
    expect(layout.extraTexts, isEmpty);
    expect(layout.bandIcons.single.$1.left, 0);
    expect(
      layout.bandTextOffset.dx + layout.band!.longestLine,
      closeTo(348, .01),
    );
    expect(
      layout.bandTextOffset.dy + layout.band!.height,
      lessThan(layout.titleOffset.dy),
    );
  });

  test('书签名共用标题左沿，长名称让位给提醒，换宽与改名时释放旧段落', () {
    final theme = FluxThemeData.standard();
    final topic = _makeTopic(1, unread: 0);
    const reminder = ' 2027-01-02 09:00';
    final longName = '周末试试' * 20;
    TopicCardLayout obtain(String name, String time) => TopicCardLayout.obtain(
      identity: 'bookmark:caption',
      topic: topic,
      width: 520,
      theme: theme,
      category: null,
      emojiUrlOf: (_) => '',
      bookmarkCaption: true,
      style: const TopicCardStyle(avatarLayout: TopicCardAvatarLayout.column),
      bandPinned: true,
      bandPinnedLabel: '已置顶',
      bandName: name,
      bandReminder: time,
    );

    final layout = obtain(longName, reminder);
    expect(layout.semanticsLabel, contains(longName));
    expect(layout.semanticsLabel, contains('已置顶'));
    expect(layout.semanticsLabel, contains(reminder.trim()));
    for (final width in [520.0, 390.0]) {
      layout.ensureWidth(width);
      expect(layout.band!.didExceedMaxLines, isTrue);
      expect(layout.bandTextOffset.dx, layout.titleOffset.dx);
      expect(layout.bandTextOffset.dy, layout.avatarRect.top);
      final (offset, time) = layout.extraTexts.single;
      // 测试字体的数字等宽，窄栏下连名称图标也可能落在省略区。
      // 首端置顶、末端提醒仍必须可见。
      expect(layout.bandIcons.first.$1.left, 0);
      expect(
        layout.bandIcons.last.$1.left + layout.bandTextOffset.dx,
        greaterThanOrEqualTo(offset.dx),
      );
      if (width == 520) expect(layout.bandIcons, hasLength(3));
      expect(time.didExceedMaxLines, isFalse);
      expect(
        offset.dx,
        greaterThanOrEqualTo(
          layout.bandTextOffset.dx + layout.band!.longestLine - 1,
        ),
      );
      expect(
        offset.dx + time.longestLine,
        lessThanOrEqualTo(width - layout.appearance.horizontalPadding),
      );
      expect(offset.dy + time.height, lessThan(layout.titleOffset.dy));
    }
    final previous = layout.extraTexts.single.$2;
    final renamed = obtain('短名称', reminder);
    expect(previous.debugDisposed, isTrue);
    expect(renamed.band!.didExceedMaxLines, isFalse);
    expect(renamed.hasBand, isFalse);
    final (offset, time) = renamed.extraTexts.single;
    expect(offset.dx + time.longestLine, closeTo(520 - 12, .01));
    expect(
      offset.dx - renamed.bandTextOffset.dx - renamed.band!.longestLine,
      greaterThanOrEqualTo(6),
    );
    final updated = obtain('短名称', ' 已过期');
    expect(renamed.isDisposed, isTrue);
    expect(updated.semanticsLabel, contains('已过期'));
  });

  test('evictAll、同 key 覆写与缓存淘汰均立即释放离屏布局的全部原生 Paragraph', () {
    final theme = FluxThemeData.standard();
    final category = _makeCategory();

    // 1. 同 identity 覆写（新 Topic 实例导致 stamp 变化）
    final first = _obtainRichLayout(
      identity: 'topic:overwrite',
      topic: _makeTopic(1),
      theme: theme,
      category: category,
    );
    final firstParagraphs = _collectParagraphs(first);
    _expectRichIcons(first);
    expect(firstParagraphs, hasLength(7 + first.extraTexts.length));
    expect(firstParagraphs.every((p) => !p.debugDisposed), isTrue);

    final second = _obtainRichLayout(
      identity: 'topic:overwrite',
      topic: _makeTopic(1, title: '更新后的标题'),
      theme: theme,
      category: category,
    );
    expect(identical(first, second), isFalse);
    expect(first.isDisposed, isTrue);
    expect(first.titleIcons, isEmpty);
    expect(first.bandIcons, isEmpty);
    expect(first.statsIcons, isEmpty);
    expect(
      firstParagraphs.every((p) => p.debugDisposed),
      isTrue,
      reason: '同 identity 覆写时旧布局的全部 ui.Paragraph 必须立即释放',
    );
    expect(second.isDisposed, isFalse);

    // 2. evictAll 释放所有离屏缓存项
    final secondParagraphs = _collectParagraphs(second);
    TopicCardLayout.evictAll();
    expect(TopicCardLayout.debugCacheLength, 0);
    expect(second.isDisposed, isTrue);
    expect(
      secondParagraphs.every((p) => p.debugDisposed),
      isTrue,
      reason: 'evictAll 应立即释放无持有者的全部 ui.Paragraph',
    );

    // 3. 超过 cacheCap 触发半清淘汰时，队头最旧项立即释放，队尾热项保留
    final oldest = _obtainRichLayout(
      identity: 'topic:cap-0',
      topic: _makeTopic(1000),
      theme: theme,
      category: category,
    );
    final oldestParagraphs = _collectParagraphs(oldest);
    late TopicCardLayout latest;
    for (var i = 1; i <= TopicCardLayout.cacheCap; i++) {
      latest = _obtainRichLayout(
        identity: 'topic:cap-$i',
        topic: _makeTopic(1000 + i),
        theme: theme,
        category: category,
      );
    }
    expect(oldest.isDisposed, isTrue);
    expect(
      oldestParagraphs.every((p) => p.debugDisposed),
      isTrue,
      reason: 'LRU 半清淘汰出的离屏布局必须释放全部 ui.Paragraph',
    );
    expect(latest.isDisposed, isFalse);
    expect(_collectParagraphs(latest).every((p) => !p.debugDisposed), isTrue);
  });

  test('ensureWidth 与 refreshTime 原地重排释放全部旧 Paragraph 且保留新 Paragraph', () {
    final theme = FluxThemeData.standard();
    final category = _makeCategory();

    final layout = _obtainRichLayout(
      identity: 'topic:relayout',
      topic: _makeTopic(2),
      theme: theme,
      category: category,
      width: 360,
    );
    final initialParagraphs = _collectParagraphs(layout);
    expect(initialParagraphs.isNotEmpty, isTrue);

    // ensureWidth 改宽触发原地重排
    layout.ensureWidth(480);
    expect(layout.isDisposed, isFalse);
    expect(
      initialParagraphs.every((p) => p.debugDisposed),
      isTrue,
      reason: 'ensureWidth 重排前必须释放旧 ui.Paragraph',
    );
    final afterWidthParagraphs = _collectParagraphs(layout);
    expect(afterWidthParagraphs.isNotEmpty, isTrue);
    expect(afterWidthParagraphs.every((p) => !p.debugDisposed), isTrue);

    // refreshTime 文案变化时触发原地重排并释放旧段落
    var currentTimeLabel = '1分钟前';
    layout.debugOverrideTimeResolverForTesting(() => currentTimeLabel);
    final revBefore = layout.revision;
    expect(layout.refreshTime(), isTrue);
    expect(layout.revision, revBefore + 1);
    expect(
      afterWidthParagraphs.every((p) => p.debugDisposed),
      isTrue,
      reason: 'refreshTime 原地重排必须释放旧 ui.Paragraph',
    );

    final afterTimeParagraphs = _collectParagraphs(layout);
    expect(afterTimeParagraphs.every((p) => !p.debugDisposed), isTrue);

    // 文案未变化时不重排、不释放当前段落
    expect(layout.refreshTime(), isFalse);
    expect(afterTimeParagraphs.every((p) => !p.debugDisposed), isTrue);
  });

  testWidgets('在屏 PaintedTopicCard 持有期间不被提前释放，切卡与卸载后立即释放', (
    tester,
  ) async {
    final theme = FluxThemeData.standard();
    final category = _makeCategory();

    final layout1 = _obtainRichLayout(
      identity: 'topic:mounted',
      topic: _makeTopic(10),
      theme: theme,
      category: category,
    );
    final paragraphs1 = _collectParagraphs(layout1);

    await tester.pumpWidget(
      AppWindow(
        theme: theme,
        home: FluxScaffold(
          body: SizedBox(
            width: 360,
            child: PaintedTopicCard(layout: layout1),
          ),
        ),
      ),
    );
    expect(layout1.debugRefCount, 1);
    expect(tester.takeException(), isNull);

    // 在屏期间触发全局 evictAll：不得提前 dispose，重新绘制零异常
    TopicCardLayout.evictAll();
    expect(layout1.isDisposed, isFalse);
    expect(paragraphs1.every((p) => !p.debugDisposed), isTrue);

    await tester.pumpWidget(
      AppWindow(
        theme: theme,
        home: FluxScaffold(
          body: SizedBox(
            width: 360,
            child: PaintedTopicCard(layout: layout1, isSelected: true),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(layout1.isDisposed, isFalse);

    // 切换到新 layout2：旧 layout1 归零并立刻释放全部原生段落
    final layout2 = _obtainRichLayout(
      identity: 'topic:mounted',
      topic: _makeTopic(10, title: '新版本标题'),
      theme: theme,
      category: category,
    );
    final paragraphs2 = _collectParagraphs(layout2);

    await tester.pumpWidget(
      AppWindow(
        theme: theme,
        home: FluxScaffold(
          body: SizedBox(
            width: 360,
            child: PaintedTopicCard(layout: layout2),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(layout1.debugRefCount, 0);
    expect(layout1.isDisposed, isTrue);
    expect(paragraphs1.every((p) => p.debugDisposed), isTrue);
    expect(layout2.debugRefCount, 1);
    expect(layout2.isDisposed, isFalse);

    // 先逐出缓存再卸载组件：卸载前保持存活，卸载后立即释放
    TopicCardLayout.evictAll();
    expect(layout2.isDisposed, isFalse);
    expect(paragraphs2.every((p) => !p.debugDisposed), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(layout2.debugRefCount, 0);
    expect(layout2.isDisposed, isTrue);
    expect(paragraphs2.every((p) => p.debugDisposed), isTrue);
  });

  testWidgets('复用同一个已卸载的 PaintedTopicCard Widget 在同键替换与缓存淘汰后重挂载绘制零异常', (
    tester,
  ) async {
    final theme = FluxThemeData.standard();
    final category = _makeCategory();
    final boundaryKey = GlobalKey();

    final layout = _obtainRichLayout(
      identity: 'topic:cached-widget',
      topic: _makeTopic(30),
      theme: theme,
      category: category,
    );
    final originalParagraphs = _collectParagraphs(layout);
    _expectRichIcons(layout);
    expect(originalParagraphs, hasLength(7 + layout.extraTexts.length));

    // 模拟列表页 _topicItemCache / bookmarks 缓存复用同一个 Widget 实例
    final cachedCard = PaintedTopicCard(layout: layout);

    Widget wrapCard() => AppWindow(
      theme: theme,
      home: FluxScaffold(
        body: RepaintBoundary(
          key: boundaryKey,
          child: SizedBox(width: 360, child: cachedCard),
        ),
      ),
    );

    // 1. 首次挂载并绘制
    await tester.pumpWidget(wrapCard());
    expect(tester.takeException(), isNull);
    expect(layout.debugRefCount, 1);
    expect(find.descendant(of: find.byKey(boundaryKey), matching: find.byType(ClipRSuperellipse)), findsOneWidget);

    // 2. 滚出卸载，归还最后一份引用
    await tester.pumpWidget(const SizedBox.shrink());
    expect(layout.debugRefCount, 0);
    expect(layout.isDisposed, isFalse);

    // 3. 离屏期间同键覆写（另一列表为同话题生成新排版），旧排版段落全部立即释放
    final replacement = _obtainRichLayout(
      identity: 'topic:cached-widget',
      topic: _makeTopic(30, title: '另一列表生成的新排版'),
      theme: theme,
      category: category,
    );
    expect(identical(replacement, layout), isFalse);
    expect(layout.isDisposed, isTrue);
    expect(
      originalParagraphs.every((p) => p.debugDisposed),
      isTrue,
      reason: '离屏旧排版被同键覆写后应立即释放全部旧 ui.Paragraph',
    );

    // 4. 滚回复用同一个 cachedCard Widget 实例重挂载，应自动复苏并正常绘制
    await tester.pumpWidget(wrapCard());
    expect(tester.takeException(), isNull);
    expect(layout.isDisposed, isFalse);
    expect(layout.debugRefCount, 1);
    expect(
      find.descendant(of: find.byKey(boundaryKey), matching: find.byType(ClipRSuperellipse)),
      findsOneWidget,
      reason: '色带裁剪标记 hasBand 在释放复苏后仍须保持一致',
    );

    final revivedParagraphs = _collectParagraphs(layout);
    _expectRichIcons(layout);
    expect(revivedParagraphs, hasLength(7 + layout.extraTexts.length));
    expect(revivedParagraphs.every((p) => !p.debugDisposed), isTrue);

    // 触发真实离屏光栅化确认整卡绘制零异常、尺寸非空
    await tester.runAsync(() async {
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await boundary.toImage();
      expect(image.width, greaterThan(0));
      expect(image.height, greaterThan(0));
      image.dispose();
    });
    expect(tester.takeException(), isNull);

    // 5. 再次滚出卸载：由于已脱离全局缓存，复苏后的新段落也应立即释放不泄漏
    await tester.pumpWidget(const SizedBox.shrink());
    expect(layout.debugRefCount, 0);
    expect(layout.isDisposed, isTrue);
    expect(
      revivedParagraphs.every((p) => p.debugDisposed),
      isTrue,
      reason: '已离队排版再次卸载后须立即释放本轮复苏的原生段落',
    );

    // 6. evictAll 后再次复用同一 Widget 仍可稳定复苏并正常释放
    TopicCardLayout.evictAll();
    await tester.pumpWidget(wrapCard());
    expect(tester.takeException(), isNull);
    expect(layout.isDisposed, isFalse);
    expect(layout.debugRefCount, 1);
    final thirdRoundParagraphs = _collectParagraphs(layout);
    expect(thirdRoundParagraphs.every((p) => !p.debugDisposed), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(layout.debugRefCount, 0);
    expect(layout.isDisposed, isTrue);
    expect(thirdRoundParagraphs.every((p) => p.debugDisposed), isTrue);
  });

  testWidgets('预热字形排队期间触发 evictAll 时安全清空待烤队列，不产生 Use-After-Free', (
    tester,
  ) async {
    final theme = FluxThemeData.standard();
    final category = _makeCategory();
    final topics = [
      for (var i = 0; i < 4; i++) _makeTopic(200 + i),
    ];

    // 模拟第一批离屏光栅在途，使后续段落滞留在 GlyphPrebaker 待烤队列中
    final firstBatchGate = Completer<void>();
    var runnerCalls = 0;
    GlyphPrebaker.debugImageRunner = (picture, width, height) {
      runnerCalls++;
      if (runnerCalls == 1) {
        return firstBatchGate.future;
      }
      return Future<void>.value();
    };

    await tester.pumpWidget(
      AppWindow(
        theme: theme,
        home: CardPrewarmScope<Topic>(
          items: topics,
          signature: 'prewarm-test',
          warmItem: (context, topic) => _obtainRichLayout(
            identity: 'prewarm:${topic.id}',
            topic: topic,
            theme: FluxTheme.of(context),
            category: category,
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );

    // 推进多轮 8ms 空闲任务，确保至少 2 张卡完成预热且后续段落积压在待烤队列中
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(runnerCalls, 1);
    expect(TopicCardLayout.debugCacheLength, greaterThanOrEqualTo(2));

    // 在第一批尚未完成、其余段落仍排队时强制 evictAll
    TopicCardLayout.evictAll();
    expect(TopicCardLayout.debugCacheLength, 0);

    // 放行第一批，驱动 _drainWaiting()，确认已安全清队且不再绘制已释放的 ui.Paragraph
    firstBatchGate.complete();
    await tester.pump();
    expect(runnerCalls, 1);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
