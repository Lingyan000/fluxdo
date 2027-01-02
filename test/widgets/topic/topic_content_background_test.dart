import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_detail_header.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/widgets/common/sliver_item_background.dart';
import 'package:fluxdo/widgets/content/code_block_card.dart';
import 'package:fluxdo/widgets/post/post_item/segmented_long_post.dart';
import 'package:fluxdo/widgets/post/post_item/widgets/post_segment_frame.dart';
import 'package:fluxdo/widgets/post/post_item_skeleton.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:fluxdo/widgets/topic/pinned_topics_header.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card_layout.dart';
import 'package:fluxdo/widgets/topic/topic_item_builder.dart';
import 'package:fluxdo/widgets/topic/topic_list_skeleton.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _wallpaper = Color(0xff287856);

final _topic = Topic(
  id: 42,
  title: 'Topic background',
  slug: 'background',
  postsCount: 2,
  replyCount: 1,
  views: 10,
  likeCount: 0,
  categoryId: '1',
);

Post _post({bool hidden = false, bool deleted = false}) => Post.fromJson({
  'id': 1,
  'post_number': 1,
  'username': 'tester',
  'avatar_template': '',
  'created_at': '2026-11-11T00:00:00Z',
  'cooked': '<p>Content</p>',
  'hidden': hidden,
  'deleted_at': deleted ? '2026-11-11T01:00:00Z' : null,
});

Future<Color> _pixel(WidgetTester tester, GlobalKey key, Offset point) async =>
    (await tester.runAsync(() async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage();
      try {
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        final offset = (point.dy.toInt() * image.width + point.dx.toInt()) * 4;
        return Color.fromARGB(
          bytes.getUint8(offset + 3),
          bytes.getUint8(offset),
          bytes.getUint8(offset + 1),
          bytes.getUint8(offset + 2),
        );
      } finally {
        image.dispose();
      }
    }))!;

void main() {
  late SharedPreferences prefs;
  late ValueNotifier<bool> background;
  late GlobalKey pixels;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    background = ValueNotifier(false);
    pixels = GlobalKey();
    TopicCardLayout.evictAll();
    LocaleSettings.setLocale(AppLocale.zh);
  });

  tearDown(() {
    background.dispose();
    TopicCardLayout.evictAll();
  });

  Future<void> mount(
    WidgetTester tester,
    FluxThemeData theme,
    WidgetBuilder builder,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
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
            theme: theme,
            locale: const Locale('zh'),
            builder: (_, child) => ValueListenableBuilder(
              valueListenable: background,
              builder: (_, enabled, _) => PageBackgroundScope(
                backgroundBuilder: enabled
                    ? (_) => const ColoredBox(color: _wallpaper)
                    : null,
                child: child!,
              ),
            ),
            home: RepaintBoundary(
              key: pixels,
              child: RoutePageBackground(
                child: FluxScaffold(
                  backgroundColor: FluxSwatches.transparent,
                  body: Align(
                    alignment: Alignment.topCenter,
                    child: SizedBox(
                      width: 360,
                      child: Builder(builder: builder),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  for (final brightness in Brightness.values) {
    final theme = FluxThemeData.standard(
      brightness: brightness,
      extensions: [FluxCardStyle(
        color: brightness == Brightness.light ? FluxSwatches.white : FluxSwatches.black,
        elevation: 0,
        surfaceTintColor: FluxSwatches.transparent,
      )],
    );

    for (final style in TopicItemStyle.values) {
      testWidgets('话题卡随背景开关更新且复用自绘排版 $style $brightness', (tester) async {
        await mount(
          tester,
          theme,
          (context) => buildTopicItem(
            context: context,
            topic: _topic,
            style: style,
            isSelected: false,
            enableLongPress: false,
            onTap: () {},
            categoryMap: const {},
          ),
        );
        final plainPixel = await _pixel(tester, pixels, const Offset(200, 4));
        final painted = find.byType(PaintedTopicCard);
        final layout = painted.evaluate().isEmpty
            ? null
            : tester.widget<PaintedTopicCard>(painted).layout;

        background.value = true;
        await tester.pump();
        expect(await _pixel(tester, pixels, const Offset(200, 4)), _wallpaper);
        if (layout != null) {
          expect(tester.widget<PaintedTopicCard>(painted).layout, same(layout));
        }
        background.value = false;
        await tester.pump();
        expect(await _pixel(tester, pixels, const Offset(200, 4)), plainPixel);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('组件话题卡、置顶入口和详情头部透出背景 $brightness', (tester) async {
      background.value = true;
      await mount(
        tester,
        theme,
        (context) => Column(
          children: [
            buildTopicItem(
              context: context,
              topic: _topic,
              isSelected: false,
              enableLongPress: false,
              onTap: () {},
              middleWidget: const SizedBox(height: 1),
              categoryMap: const {},
            ),
            PinnedTopicsHeader(
              count: 2,
              unreadCount: 0,
              expanded: true,
              markingRead: false,
              onToggle: () {},
            ),
            TopicDetailHeader(
              detail: TopicDetail.fromJson({
                'id': 42,
                'title': 'Details',
                'posts_count': 2,
                'post_stream': {
                  'posts': [],
                  'stream': [1, 2],
                },
              }),
            ),
            const TopicDetailHeaderSkeleton(),
          ],
        ),
      );
      for (final type in [
        TopicCard,
        PinnedTopicsHeader,
        TopicDetailHeader,
        TopicDetailHeaderSkeleton,
      ]) {
        final top = tester.getTopLeft(find.byType(type));
        expect(
          await _pixel(tester, pixels, Offset(200, top.dy + 4)),
          _wallpaper,
        );
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('长帖首段保留代码块底色，切换页面背景时更新留白 $brightness', (tester) async {
      final post = _post().copyWith(
        primaryGroupName: 'g-merchant',
        cooked:
            '<pre><code class="lang-text">1</code></pre>${'<p>后续正文</p>' * 220}',
      );
      final data = NewEngineLongPostData.tryBuild(post)!;
      final segment = NewEngineChunkSegment(
        post: post,
        topicId: _topic.id,
        selected: false,
        highlight: false,
        chunk: data.chunks.first,
        chunkIndex: 0,
        chunkCount: data.chunks.length,
        imageIndexOffset: 0,
        parsedNodes: data.parsedChunkAt(0),
        footnotesHtml: null,
        callbacks: data.callbacks,
        onQuoteSelection: null,
      );
      await mount(
        tester,
        theme,
        (_) => CustomScrollView(
          slivers: [
            SliverItemBackgrounds(sliver: SliverList.list(children: [segment])),
          ],
        ),
      );
      final card = tester.getRect(find.byType(CodeBlockCard));
      final y = card.bottom - 10;
      final margin = Offset(card.left - 8, y);
      expect(
        await _pixel(tester, pixels, Offset(card.center.dx, y)),
        theme.appColors.codeBackground,
      );
      expect(await _pixel(tester, pixels, margin), theme.colorScheme.surface);
      background.value = true;
      await tester.pump();
      expect(await _pixel(tester, pixels, margin), _wallpaper);
      background.value = false;
      await tester.pump();
      expect(await _pixel(tester, pixels, margin), theme.colorScheme.surface);
    });

    testWidgets('帖子背景与高亮叠层各自生效 $brightness', (tester) async {
      background.value = true;
      await mount(
        tester,
        theme,
        (_) => Column(
          children: [
            for (final highlight in [false, true])
              PostSegmentFrame(
                post: _post(),
                selected: true,
                highlight: highlight,
                showTopDateSeparator: true,
                topDateSeparatorLabel: '11/11',
                child: const SizedBox(width: double.infinity, height: 100),
              ),
          ],
        ),
      );
      expect(await _pixel(tester, pixels, const Offset(200, 50)), _wallpaper);
      final highlighted = await _pixel(tester, pixels, const Offset(200, 150));
      final expected = Color.alphaBlend(
        theme.colorScheme.primaryContainer.withValues(alpha: 0.3),
        _wallpaper,
      );
      expect(highlighted.r, closeTo(expected.r, 1 / 255));
      expect(highlighted.g, closeTo(expected.g, 1 / 255));
      expect(highlighted.b, closeTo(expected.b, 1 / 255));
      expect(
        await _pixel(tester, pixels, const Offset(21, 50)),
        theme.colorScheme.primary,
      );
      background.value = false;
      await tester.pump();
      expect(
        await _pixel(tester, pixels, const Offset(200, 50)),
        theme.colorScheme.surface,
      );
      expect(tester.takeException(), isNull);
    });

    for (final messageStyle in [false, true]) {
      testWidgets('话题骨架卡透出背景 $messageStyle $brightness', (tester) async {
        background.value = true;
        await mount(
          tester,
          theme,
          (_) => SizedBox(
            height: 400,
            child: TopicListSkeleton(messageStyle: messageStyle),
          ),
        );
        expect(find.byType(FluxCard), findsNothing);
        final top = tester.getTopLeft(find.byType(TopicListSkeleton));
        expect(
          await _pixel(tester, pixels, Offset(200, top.dy + 16)),
          _wallpaper,
        );
        expect(tester.takeException(), isNull);
      });
    }

    test('删除和隐藏帖保留语义底色 $brightness', () {
      expect(
        buildPostTargetColor(
          theme,
          _post(deleted: true),
          false,
          backgroundColor: FluxSwatches.transparent,
        ),
        theme.colorScheme.errorContainer.withValues(alpha: 0.15),
      );
      expect(
        buildPostTargetColor(
          theme,
          _post(hidden: true),
          false,
          backgroundColor: FluxSwatches.transparent,
        ),
        theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
      );
    });
  }
}
