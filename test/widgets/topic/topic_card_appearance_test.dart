import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/topic_card_style.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/morphing_dialog_anchor.dart';
import 'package:fluxdo/widgets/common/skeleton.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card_appearance.dart';
import 'package:fluxdo/widgets/topic/topic_card_layout.dart';
import 'package:fluxdo/widgets/topic/topic_item_builder.dart';
import 'package:fluxdo/widgets/topic/topic_list_skeleton.dart';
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

  for (final standalone in [true, false]) {
    testWidgets('${standalone ? "独立话题卡" : "连续话题行"}内点辅助按钮不启动预加载，长按正文交给预览', (
      tester,
    ) async {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      var intents = 0, previews = 0, opens = 0, actions = 0;
      const face = ValueKey('正文');
      const action = ValueKey('辅助操作');
      await tester.pumpWidget(
        AppWindow(
          home: Center(
            child: TopicCardInteractiveSurface(
              borderRadius: BorderRadius.zero,
              standalone: standalone,
              onTap: () => opens++,
              onPreviewIntent: () => intents++,
              onLongPress: () => previews++,
              child: SizedBox(
                key: face,
                width: 340,
                height: 100,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: FluxPressable(
                    onTap: () => actions++,
                    child: const SizedBox.square(key: action, dimension: 44),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final card = find.byKey(face);
      final bounds = tester.getRect(card);
      final child = await tester.startGesture(
        tester.getCenter(find.byKey(action)),
      );
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump(const Duration(milliseconds: 260));
      expect(intents, 0);
      expect(tester.getRect(card), bounds);
      await child.up();
      await tester.pumpAndSettle();
      expect(actions, 1);
      final finger = await tester.startGesture(bounds.center);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump(const Duration(milliseconds: 260));
      expect(intents, 1);
      expect(
        tester.getRect(card).width,
        standalone ? lessThan(bounds.width) : equals(bounds.width),
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(previews, 1);
      expect(tester.getRect(card), bounds);
      await finger.up();
      await tester.pumpAndSettle();
      expect(opens, 0);
    });
  }

  test('首页按实际头像位置计算统计宽度', () {
    double width(TopicCardAvatarLayout avatar, {bool continuous = true}) =>
        TopicCardAppearance.metadataWidth(
          380 - TopicCardAppearance.listInset * 2,
          continuous: continuous,
          avatarLayout: avatar,
        );
    expect(width(TopicCardAvatarLayout.inline), 308);
    expect(width(TopicCardAvatarLayout.column), 298);
    expect(width(TopicCardAvatarLayout.inline, continuous: false), 292);
  });

  testWidgets('独立头像列的话题和骨架从标题画线，切回行内头像恢复整行', (tester) async {
    final saved = TopicCardStyleScope.current;
    addTearDown(() => TopicCardStyleScope.current = saved);
    for (final mode in [
      TopicCardAvatarLayout.column,
      TopicCardAvatarLayout.inline,
    ]) {
      TopicCardStyleScope.current = TopicCardStyle(avatarLayout: mode);
      await tester.pumpWidget(
        AppWindow(
          home: SizedBox(
            width: 360,
            child: Column(
              children: [
                Builder(
                  builder: (context) => buildTopicItem(
                    context: context,
                    topic: topic,
                    categoryMap: const {},
                    availableWidth: 360,
                    isSelected: false,
                    enableLongPress: false,
                    onTap: () {},
                  ),
                ),
                Expanded(
                  child: TopicListSkeleton(
                    key: ValueKey(mode),
                    padding: EdgeInsets.zero,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      final layout = tester
          .widget<PaintedTopicCard>(find.byType(PaintedTopicCard))
          .layout;
      final lines = tester.widgetList<CustomPaint>(
        find.byWidgetPredicate(
          (w) => w is CustomPaint && w.foregroundPainter is TopicDividerPainter,
        ),
      );
      expect(lines.length, greaterThan(1));
      for (final line in lines) {
        final insets = (line.foregroundPainter! as TopicDividerPainter).insets;
        expect(insets.left, layout.titleOffset.dx);
        expect(insets.right, 4);
      }
      expect(
        layout.titleOffset.dx,
        mode == TopicCardAvatarLayout.column ? 54 : 4,
      );
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (name, message, flat, dark, continuous) in const [
    ('普通话题', false, false, false, false),
    ('深色话题', false, false, true, false),
    ('私信', true, false, false, false),
    ('平铺话题', false, true, false, false),
    ('平铺私信', true, true, true, false),
    ('描边主题连续列表', false, false, false, true),
    ('平铺主题连续列表', false, true, true, true),
    ('私信连续列表', true, false, false, true),
  ]) {
    testWidgets('$name 的组件卡和自绘卡使用一致的外形与留白', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final theme = FluxThemeData.standard(
        brightness: dark ? Brightness.dark : Brightness.light,
        extensions: [
          if (dark) const UiShapes(scale: .5),
          if (flat)
            const ThemeStyle(surfaces: SurfaceStyle.flat)
          else if (continuous)
            const ThemeStyle(surfaces: SurfaceStyle.outlined),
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
                      if (continuous)
                        buildTopicItem(
                          context: context,
                          topic: topic,
                          categoryMap: const {},
                          messageStyle: message,
                          firstInList: true,
                          // 空顶部挂件强制走组件分支，不额外引入正文摘要间距。
                          topWidget: const SizedBox.shrink(),
                          availableWidth: 360,
                          isSelected: false,
                          enableLongPress: true,
                          onTap: () {},
                        )
                      else
                        TopicCard(
                          topic: topic,
                          categoryMap: const {},
                          messageStyle: message,
                        ),
                      if (continuous) ...[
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
                        SizedBox(
                          height: 160,
                          child: TopicListSkeleton(
                            padding: EdgeInsets.zero,
                            messageStyle: message,
                          ),
                        ),
                      ] else
                        PaintedTopicCard(
                          layout: TopicCardLayout.obtain(
                            identity: 'standalone:$name',
                            topic: topic,
                            width: 360,
                            theme: theme,
                            category: null,
                            messageStyle: message,
                            emojiUrlOf: (_) => '',
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final (radius, gap, inset) = continuous
          ? (10.0, 0.0, message ? 10.0 : 12.0)
          : message || flat
          ? (10.0, 8.0, 10.0)
          : (16.0, 6.0, 11.0);
      final color = continuous
          ? FluxSwatches.transparent
          : dark && !message && !flat
          ? Color.lerp(theme.colors.page, theme.cardTheme.color, .82)
          : theme.cardTheme.color;
      final lines = find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint &&
            widget.foregroundPainter is TopicDividerPainter,
      );
      // 每条骨架只有一个头像。连续列表不画首条上沿，也不叠加主题平铺的底线。
      final skeletons = find.descendant(
        of: find.byType(TopicListSkeleton),
        matching: find.byType(SkeletonCircle),
      );
      expect(skeletons, continuous ? findsWidgets : findsNothing);
      final skeletonCount = skeletons.evaluate().length;
      if (continuous) {
        expect(find.byType(FluxCard), findsNothing);
        expect(
          find.ancestor(of: find.byType(TopicCard), matching: lines),
          findsNothing,
        );
        expect(
          find.ancestor(of: find.byType(PaintedTopicCard), matching: lines),
          findsOneWidget,
        );
        expect(
          find.descendant(of: find.byType(TopicListSkeleton), matching: lines),
          findsNWidgets(skeletonCount - 1),
        );
      } else {
        expect(lines, findsNWidgets(flat ? 2 : 0));
      }
      for (final element in lines.evaluate()) {
        final paint = element.widget as CustomPaint;
        final divider = paint.foregroundPainter! as TopicDividerPainter;
        expect(divider.side, FluxDivider.listSideOf(element));
        expect(divider.atTop, continuous);
        final size = element.size!;
        final y = continuous ? divider.side.width / 2 : size.height - 4;
        final edge = continuous ? 4.0 : 12.0;
        final start = message ? edge + 40 + 10 : edge;
        expect(
          (Canvas canvas) => divider.paint(canvas, size),
          paints..line(p1: Offset(start, y), p2: Offset(size.width - edge, y)),
        );
      }
      for (final type in [TopicCard, PaintedTopicCard]) {
        final card = find.byType(type);
        final surface = find.descendant(
          of: card,
          matching: find.byType(TopicCardInteractiveSurface),
        );
        final bounds = tester.getRect(surface);
        expect(tester.getRect(card).bottom - bounds.bottom, gap);
        final box = find
            .descendant(
              of: card,
              matching: find.byWidgetPredicate(
                (w) =>
                    w is DecoratedBox &&
                    w.position == DecorationPosition.background,
              ),
            )
            .first;
        final decoration =
            tester.widget<DecoratedBox>(box).decoration as ShapeDecoration;
        expect(decoration.color, color);
        if (continuous) {
          expect(
            (decoration.shape as RoundedSuperellipseBorder).side,
            BorderSide.none,
          );
          expect(MorphingDialogAnchor.rectOf(tester.element(card)), bounds);
        }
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
          if (continuous) {
            expect(layout.avatarRect.left, 4);
            expect(first.dx, message ? 54 : 4);
          }
          expect(bounds.height - bottom, inset);
        } else {
          final first = find.text(message ? 'alice' : topic.title);
          final bottom = math.max(
            tester.getBottomLeft(find.byType(FluxAvatar)).dy,
            tester.getBottomLeft(find.text(topic.title)).dy,
          );
          expect(tester.getTopLeft(first).dy - bounds.top, inset);
          if (continuous) {
            expect(tester.getTopLeft(first).dx - bounds.left, message ? 54 : 4);
          }
          expect(bounds.bottom - bottom, inset);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }
}
