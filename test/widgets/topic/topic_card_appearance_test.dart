import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/widgets/common/morphing_dialog_anchor.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card_layout.dart';
import 'package:fluxdo/widgets/topic/topic_item_builder.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final topic = Topic(
    id: 1,
    title: '测试话题',
    slug: 'topic',
    postsCount: 1,
    replyCount: 0,
    views: 1,
    likeCount: 0,
    categoryId: '1',
    lastPosterUsername: 'alice',
  );

  tearDown(TopicCardLayout.evictAll);

  for (final (name, message, flat, dark) in const [
    ('普通话题', false, false, false),
    ('深色话题', false, false, true),
    ('私信', true, false, false),
    ('平铺话题', false, true, false),
  ]) {
    testWidgets('$name 的组件卡和自绘卡使用一致的外形与留白', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final theme = FluxThemeData.standard(
        brightness: dark ? Brightness.dark : Brightness.light,
        extensions: [
          if (dark) const UiShapes(scale: .5),
          if (flat) const ThemeStyle(surfaces: SurfaceStyle.flat),
          FluxCardStyle(
            color: dark ? FluxSwatches.mediaOverlay : FluxSwatches.white,
          ),
        ],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
          child: AppWindow(
            theme: theme,
            home: Center(
              child: SizedBox(
                width: 360,
                child: Builder(
                  builder: (context) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TopicCard(
                        topic: topic,
                        categoryMap: const {},
                        messageStyle: message,
                      ),
                      buildTopicItem(
                        context: context,
                        topic: topic,
                        categoryMap: const {},
                        messageStyle: message,
                        availableWidth: 360,
                        isSelected: false,
                        enableLongPress: true,
                        onTap: () {},
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final (radius, gap, inset) = message || flat
          ? (10.0, 8.0, 10.0)
          : (18.0, 6.0, 12.0);
      final color = dark
          ? Color.lerp(theme.colors.page, theme.cardTheme.color, .82)
          : theme.cardTheme.color;
      for (final type in [TopicCard, PaintedTopicCard]) {
        final card = find.byType(type);
        final surface = find.descendant(
          of: card,
          matching: find.byType(TopicCardInteractiveSurface),
        );
        final bounds = tester.getRect(surface);
        expect(tester.getRect(card).bottom - bounds.bottom, gap);
        final box = find
            .descendant(of: card, matching: find.byType(DecoratedBox))
            .first;
        final decoration =
            tester.widget<DecoratedBox>(box).decoration as ShapeDecoration;
        expect(decoration.color, color);
        expect(
          (decoration.shape as RoundedSuperellipseBorder).borderRadius,
          theme.shapes.borderRadius(radius),
        );

        // 无分类、无标签时元信息仅一行，底边由头像或私信主题行决定。
        if (type == PaintedTopicCard) {
          final layout = tester.widget<PaintedTopicCard>(card).layout;
          final first = message ? layout.authorOffset : layout.titleOffset;
          final bottom = math.max(
            layout.avatarRect.bottom,
            layout.titleOffset.dy + layout.title!.height,
          );
          expect(first.dy, inset);
          expect(bounds.height - bottom, inset);
          expect(MorphingDialogAnchor.rectOf(tester.element(card)), bounds);
        } else {
          final first = find.text(message ? 'alice' : topic.title);
          final bottom = math.max(
            tester.getBottomLeft(find.byType(FluxAvatar)).dy,
            tester.getBottomLeft(find.text(topic.title)).dy,
          );
          expect(tester.getTopLeft(first).dy - bounds.top, inset);
          expect(bounds.bottom - bottom, inset);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }
}
