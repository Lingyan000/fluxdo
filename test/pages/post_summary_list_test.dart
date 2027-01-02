import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/draft.dart';
import 'package:fluxdo/models/pending_post.dart';
import 'package:fluxdo/pages/drafts_page.dart';
import 'package:fluxdo/pages/pending_posts_page.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/utils/responsive.dart';
import 'package:fluxdo/widgets/common/skeleton.dart';
import 'package:fluxdo/widgets/topic/post_summary_frame.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card_appearance.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Drafts extends DraftsNotifier {
  _Drafts(this.items);

  final Future<List<Draft>> items;

  @override
  Future<List<Draft>> build() {
    resetPagingState(hasMore: false);
    return items;
  }
}

void main() {
  final cards = find.byType(FeedCardFrame);
  final lines = find.byWidgetPredicate(
    (w) => w is CustomPaint && w.foregroundPainter is TopicDividerPainter,
  );

  testWidgets('摘要卡跟随平铺主题画行间线，选中仅作用于指定卡片', (tester) async {
    await tester.pumpWidget(
      AppWindow(
        theme: FluxThemeData.standard(
          extensions: [const ThemeStyle(surfaces: SurfaceStyle.flat)],
        ),
        home: const Column(
          children: [
            PostSummaryFrame(index: 0, child: Text('首条')),
            PostSummaryFrame(index: 1, selected: true, child: Text('次条')),
          ],
        ),
      ),
    );
    expect(lines, findsOneWidget);
    expect(find.ancestor(of: find.text('次条'), matching: lines), findsOneWidget);
    expect(tester.widget<FeedCardFrame>(cards.first).selected, isFalse);
    expect(tester.widget<FeedCardFrame>(cards.last).selected, isTrue);
  });

  for (final isDraft in [true, false]) {
    final name = isDraft ? '草稿' : '待审核';
    testWidgets('$name 骨架与信息卡片对齐，保留独立操作，宽屏在列表栏内居中', (tester) async {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(380, 812);
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final drafts = Completer<List<Draft>>();
      final pending = Completer<List<PendingPost>>();
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          draftsProvider.overrideWith(() => _Drafts(drafts.future)),
          pendingPostsProvider.overrideWith((_) => pending.future),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TranslationProvider(
            child: AppWindow(
              navigatorKey: navigatorKey,
              home: isDraft ? const DraftsPage() : const PendingPostsPage(),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final skeleton = tester.getRect(cards.first);
      final contentLeft = tester.getTopLeft(find.byType(SkeletonBox).first).dx;
      expect(skeleton.left, TopicCardAppearance.listInset);
      expect(contentLeft, 24);
      expect(lines, findsNothing);
      if (isDraft) {
        drafts.complete([
          for (var i = 1; i <= 2; i++)
            Draft(
              draftKey: 'topic_$i',
              title: '标题$i',
              data: DraftData(reply: '摘要$i'),
            ),
        ]);
      } else {
        pending.complete([
          const PendingPost(id: 1, raw: '摘要1', title: '标题1'),
          const PendingPost(id: 2, raw: '摘要2', title: '标题2', topicId: 2),
        ]);
      }
      await tester.pumpAndSettle();

      final summary = find.text('摘要1');
      expect(cards, findsNWidgets(2));
      expect(tester.getRect(cards.first).topLeft, skeleton.topLeft);
      expect(tester.getSize(cards.first).width, skeleton.width);
      expect(tester.getTopLeft(summary).dx, contentLeft);
      expect(lines, findsNothing);
      // 无关联话题的待审内容只允许操作按钮，不应整卡响应点击。
      final actions = find.byType(TopicCardInteractiveSurface);
      expect(actions, findsNWidgets(isDraft ? 2 : 1));
      expect(
        tester.getBottomLeft(cards.last).dy -
            tester.getBottomLeft(actions.last).dy,
        TopicCardAppearance.cardGap,
      );
      final action = isDraft
          ? find.byWidgetPredicate(
              (w) =>
                  w is FluxIconButton &&
                  w.label == S.current.drafts_deleteDraft,
            )
          : find.text(S.current.review_withdraw);
      await tester.tap(action.last);
      await tester.pumpAndSettle();
      expect(find.byType(FluxAlertDialog), findsOneWidget);
      await tester.tap(find.text(S.current.common_cancel));
      await tester.pumpAndSettle();

      PlatformUtils.debugDesktopOverride = true;
      tester.view.physicalSize = const Size(1200, 812);
      await tester.pumpAndSettle();
      expect(lines, findsNothing);
      final desktop = tester.getRect(cards.first);
      final pane = tester.getRect(
        find.ancestor(of: cards.first, matching: find.byType(ListView)),
      );
      expect(pane.width, lessThan(1200));
      expect(desktop.width, pane.width - 2 * TopicCardAppearance.listInset);
      expect(desktop.width, lessThanOrEqualTo(Breakpoints.maxContentWidth));
      expect(desktop.center.dx, pane.center.dx);
      expect(tester.getTopLeft(summary).dx, desktop.left + 12);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
