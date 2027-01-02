import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/pages/bookmarks/bookmarks_models.dart';
import 'package:fluxdo/providers/bookmark_sync_controller.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/utils/app_scroll_behavior.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/utils/responsive.dart';
import 'package:fluxdo/widgets/bookmark/bookmark_inline_edit_card.dart';
import 'package:fluxdo/widgets/bookmark/bookmarks_list_content.dart';
import 'package:fluxdo/widgets/common/recent_items_list_view.dart';
import 'package:fluxdo/widgets/common/skeleton.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card_appearance.dart';
import 'package:fluxdo/widgets/topic/topic_card_prewarmer.dart';
import 'package:fluxdo/widgets/topic/topic_list_skeleton.dart';
import 'package:shared_preferences/shared_preferences.dart';

Topic _topic({
  required int id,
  required String title,
  int? bookmarkId,
  String? bookmarkName,
  DateTime? reminderAt,
  List<TopicPoster> posters = const [],
  bool pinned = false,
}) {
  return Topic(
    id: id,
    title: title,
    slug: 'topic-$id',
    postsCount: 1,
    replyCount: 0,
    views: 0,
    likeCount: 0,
    categoryId: '1',
    bookmarkId: bookmarkId,
    bookmarkName: bookmarkName,
    bookmarkReminderAt: reminderAt,
    posters: posters,
    pinned: pinned,
  );
}

// 标题由 Canvas 绘制，通过书签身份定位实际卡片，不切换渲染路径。
Finder _findBookmarkInList(int topicId) {
  final topic = _topic(id: topicId, title: '');
  return find.descendant(
    of: find.byType(BookmarksListContent),
    matching: find.byKey(ValueKey(bookmarkTopicIdentity(topic))),
  );
}

Future<void> _pumpList(WidgetTester tester, Widget widget) async {
  // 即使断言失败也卸载卡片，释放监听器并完成延迟清理。
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpAndSettle();
  });
  await tester.pumpWidget(widget);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  Future<_BookmarksListTestHostState> emptyHost(WidgetTester tester) async {
    final key = GlobalKey<_BookmarksListTestHostState>();
    await _pumpList(
      tester,
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoryMapProvider.overrideWith(
            (ref) => const AsyncValue.data(<int, Category>{}),
          ),
        ],
        child: _BookmarksListTestHost(key: key, topics: const []),
      ),
    );
    return key.currentState!;
  }

  Future<_BookmarksListTestHostState> startEditing(
    WidgetTester tester, {
    String? name,
    DateTime? reminderAt,
    List<String> suggestions = const [],
  }) async {
    PlatformUtils.debugDesktopOverride = true;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    final state = await emptyHost(tester);
    state.suggestions = suggestions;
    state.updateSync(
      AsyncValue.data([
        _topic(
          id: 8,
          title: '主题',
          bookmarkId: 21,
          bookmarkName: name,
          reminderAt: reminderAt,
        ),
      ]),
      BookmarkSyncPhase.idle,
    );
    await tester.pumpAndSettle();
    final card = find.byType(PaintedTopicCard);
    final bounds = tester.getRect(card);
    final button = find.descendant(
      of: find.byType(BookmarkInlineEditCard),
      matching: find.byType(FluxIconButton),
    );
    expect(button, findsNothing);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: bounds.center);
    await tester.pumpAndSettle();
    expect(tester.getRect(card), bounds);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(state.opens, 0);
    expect(find.byType(FluxInlineEditActions), findsOneWidget);
    expect(find.text('主题'), findsOneWidget);
    expect(find.byType(PaintedTopicCard), findsNothing);
    return state;
  }

  testWidgets('桌面未命名书签原位补全，Enter 先选候选再提交，失败保留草稿', (tester) async {
    final state = await startEditing(tester, suggestions: ['design', 'dart']);
    final field = find.byType(EditableText);
    EditableText editor() => tester.widget<EditableText>(field);
    expect(editor().focusNode.hasFocus, isTrue);
    await tester.enterText(field, 'd');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(state.savedNames, isEmpty);
    expect(editor().controller.text, 'dart');

    state.acceptSave = false;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(state.savedNames, ['dart']);
    expect(editor().controller.text, 'dart');
    state.acceptSave = true;
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(state.savedNames, ['dart', 'dart']);
    expect(field, findsNothing);
    await tester.tap(find.byType(PaintedTopicCard));
    expect(state.opens, 1);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('桌面改名时 Tab 移动焦点，Esc 先收起候选再取消，保留原值', (tester) async {
    final state = await startEditing(
      tester,
      name: '原名',
      reminderAt: DateTime.utc(2020),
      suggestions: ['开发', '开源'],
    );
    expect(
      find.textContaining(
        tester
            .element(find.byType(BookmarkInlineEditCard))
            .l10n
            .bookmarks_expired,
        findRichText: true,
      ),
      findsOneWidget,
    );
    final field = find.byType(EditableText);
    final editor = tester.widget<EditableText>(field);
    expect(editor.controller.text, '原名');
    await tester.enterText(field, '开');
    await tester.pumpAndSettle();
    expect(find.text('开源'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(editor.focusNode.hasFocus, isFalse);
    expect(editor.controller.text, '开');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(editor.focusNode.hasFocus, isTrue);
    expect(find.text('开源'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('开源'), findsNothing);
    expect(field, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    expect(state.savedNames, isEmpty);
    expect(find.byType(PaintedTopicCard), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('窄窗口可用 F2 给无名称的书签命名，取消不打开话题', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final state = await emptyHost(tester);
    state.hideSummaryBar();
    state.updateSync(
      AsyncValue.data([
        _topic(id: 8, title: '主题', bookmarkId: 21, bookmarkName: '？'),
      ]),
      BookmarkSyncPhase.idle,
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    await tester.pumpAndSettle();
    final field = tester.widget<EditableText>(find.byType(EditableText));
    expect(field.controller.text, isEmpty);
    expect(field.focusNode.hasFocus, isTrue);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(EditableText), findsNothing);
    expect(state.savedNames, isEmpty);
    expect(state.opens, 0);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('空缓存转入首轮同步沿用同一倒计时，骨架和书签第一行对齐', (tester) async {
    final state = await emptyHost(tester);
    state.updateSync(const AsyncValue.loading(), BookmarkSyncPhase.idle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    state.updateSync(const AsyncValue.data([]), BookmarkSyncPhase.syncing);
    await tester.pump();
    expect(find.byType(FluxEmptyState), findsNothing);
    expect(find.byType(TopicListSkeleton), findsNothing);
    await tester.pump(const Duration(milliseconds: 150));
    final firstPlaceholder = find
        .descendant(
          of: find.byType(TopicListSkeleton),
          matching: find.byType(SkeletonBox),
        )
        .first;
    final top = tester.getTopLeft(firstPlaceholder).dy;
    final data = AsyncValue.data([_topic(id: 1, title: '同步到的第一条书签')]);
    state.updateSync(data, BookmarkSyncPhase.syncing);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(find.byType(TopicListSkeleton), findsOneWidget);
    final row = _findBookmarkInList(1);
    final titleOffset = tester.widget<PaintedTopicCard>(row).layout.titleOffset;
    expect(tester.getTopLeft(row).dy + titleOffset.dy, closeTo(top, .1));
    await tester.pumpAndSettle();
    expect(find.byType(TopicListSkeleton), findsNothing);
    expect(_findBookmarkInList(1), findsOneWidget);
  });

  for (final (device, width, desktop) in [
    ('手机', 380.0, false),
    ('平板', 940.0, false),
    ('桌面', 1200.0, true),
  ]) {
    testWidgets('$device书签卡片间距与首页相同，骨架、备注和标题对齐', (tester) async {
      PlatformUtils.debugDesktopOverride = desktop;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 812);
      addTearDown(tester.view.reset);
      final state = await emptyHost(tester);
      state.updateSync(const AsyncValue.loading(), BookmarkSyncPhase.idle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(TopicListSkeleton), findsOneWidget);
      final rowWidth = (width - 24).clamp(0.0, Breakpoints.maxContentWidth);
      final contentLeft = (width - rowWidth) / 2 + 12;
      expect(
        tester.getTopLeft(find.byType(SkeletonCircle).first).dx,
        contentLeft,
      );

      final items = [
        _topic(id: 1, title: '普通书签'),
        _topic(
          id: 2,
          bookmarkId: 22,
          title: '有提醒',
          bookmarkName: '备注',
          reminderAt: DateTime.utc(2020),
        ),
        _topic(id: 3, title: '仅有书签名', bookmarkName: '回头细读'),
        _topic(id: 4, title: '仅有提醒', reminderAt: DateTime.utc(2020)),
      ];
      state.updateSync(AsyncValue.data(items), BookmarkSyncPhase.idle);
      await tester.pumpAndSettle();
      final host = tester.element(find.byType(BookmarksListContent));
      final lines = find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint &&
            widget.foregroundPainter is TopicDividerPainter,
      );
      final scope = tester.widget<CardPrewarmScope<Topic>>(
        find.byType(CardPrewarmScope<Topic>),
      );
      expect(lines, findsNothing);
      for (final item in items) {
        final row = find.byKey(ValueKey(bookmarkTopicIdentity(item)));
        final painted = tester.widget<PaintedTopicCard>(row);
        final layout = painted.layout;
        expect(painted.isSelected, isFalse);
        expect(layout.appearance.continuous, isFalse);
        expect(layout.appearance.gap, 6);
        expect(layout.appearance.radius, 16);
        expect(scope.warmItem(host, item), same(layout));
        expect(tester.getSize(row).width, rowWidth);
        expect(tester.getTopLeft(row).dx + layout.titleOffset.dx, contentLeft);
        expect(tester.getSize(row).height, layout.contentHeight + 6);
        expect(layout.hasBand, isFalse);
        final name = item.bookmarkName;
        final expired = item.bookmarkReminderAt != null;
        final band = layout.band;
        if (name == null && !expired) {
          expect(band, isNull);
          expect(layout.titleOffset.dy, layout.appearance.verticalPadding);
          continue;
        }
        expect(band, isNotNull);
        expect(layout.bandIcons, hasLength(name != null && expired ? 2 : 1));
        if (name != null) {
          expect(layout.bandTextOffset.dx, layout.titleOffset.dx);
        }
        expect(layout.bandColor, FluxSwatches.transparent);
        expect(layout.bandTextOffset.dy, layout.appearance.verticalPadding);
        expect(band!.computeLineMetrics(), hasLength(1));
        expect(
          layout.titleOffset.dy,
          closeTo(layout.bandTextOffset.dy + band.height + 4, .01),
        );
        expect(layout.semanticsLabel, contains(item.title));
        if (name != null) expect(layout.semanticsLabel, contains(name));
        if (expired) {
          // 没有名称时，提醒就是整行。两种排版的右边缘应一致。
          final (offset, reminder) = name == null
              ? (layout.bandTextOffset, band)
              : layout.extraTexts.single;
          expect(reminder.computeLineMetrics(), hasLength(1));
          expect(
            offset.dx + reminder.longestLine,
            closeTo(rowWidth - layout.appearance.horizontalPadding, .01),
          );
          if (name != null) {
            expect(
              offset.dx - layout.bandTextOffset.dx - band.longestLine,
              greaterThanOrEqualTo(TopicCardAppearance.reminderSpacing),
            );
          }
          expect(
            layout.semanticsLabel,
            contains(host.l10n.bookmarks_expired.trim()),
          );
        }
      }
      final current = find.byType(BookmarkInlineEditCard);
      if (desktop) {
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: tester.getCenter(current));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(of: current, matching: find.byType(FluxIconButton)),
        );
        await tester.pumpAndSettle();
        final field = find.byType(EditableText);
        expect(tester.widget<EditableText>(field).controller.text, '备注');
        expect(tester.getTopLeft(find.text('有提醒')).dx, contentLeft);
        expect(find.ancestor(of: field, matching: lines), findsNothing);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(field, findsNothing);
        expect(state.opens, 0);
      }
      await tester.tap(find.byKey(ValueKey(bookmarkTopicIdentity(items[1]))));
      expect(state.opens, 1);
    });
  }

  testWidgets('书签同步失败可重试，确认没有数据后再显示空态', (tester) async {
    final state = await emptyHost(tester);
    state.updateSync(const AsyncValue.data([]), BookmarkSyncPhase.failed);
    await tester.pumpAndSettle();
    expect(find.byType(AppStateIllustration), findsOneWidget);
    await tester.tap(find.byType(FluxButton));
    await tester.pump();
    expect(state.retries, 1);
    expect(find.byType(FluxEmptyState), findsNothing);
    state.updateSync(const AsyncValue.data([]), BookmarkSyncPhase.idle);
    await tester.pumpAndSettle();
    expect(find.byType(AppEmptyIcon), findsOneWidget);
    expect(find.byType(FluxButton), findsNothing);
  });

  testWidgets('同步后当前分类变空，保留筛选栏并能从空状态重置', (tester) async {
    final state = await emptyHost(tester);
    final remaining = _topic(id: 2, title: 'Beta', bookmarkName: 'beta');
    state.updateSync(
      AsyncValue.data([
        _topic(id: 1, title: 'Alpha', bookmarkName: 'alpha'),
        remaining,
      ]),
      BookmarkSyncPhase.idle,
    );
    await tester.pumpAndSettle();
    final filter = find.byKey(const ValueKey('bookmark-summary-dropdown'));
    await tester.tap(filter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('alpha (1)'));
    await tester.pumpAndSettle();
    state.updateSync(AsyncValue.data([remaining]), BookmarkSyncPhase.idle);
    await tester.pumpAndSettle();
    expect(filter.hitTestable(), findsOneWidget);
    expect(find.byType(AppStateIllustration), findsOneWidget);
    final l10n = tester.element(filter).l10n;
    expect(find.text(l10n.cloudBookmark_emptyFiltered), findsOneWidget);
    await tester.tap(find.text(l10n.cloudBookmark_filterReset));
    await tester.pumpAndSettle();
    expect(find.byType(FluxEmptyState), findsNothing);
    expect(_findBookmarkInList(2), findsOneWidget);
  });

  testWidgets('反向快滑复用书签，离屏缓存有上限，内存紧张时释放', (tester) async {
    final key = GlobalKey<_BookmarksListTestHostState>();
    await _pumpList(
      tester,
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoryMapProvider.overrideWith(
            (ref) => const AsyncValue.data(<int, Category>{}),
          ),
        ],
        child: _BookmarksListTestHost(
          key: key,
          topics: [
            for (var i = 1; i < 200; i++)
              _BookmarkSeed(
                id: i,
                title: 'Bookmark $i',
                reminderAt: i == 2 ? DateTime.utc(2030) : null,
              ),
            _BookmarkSeed(
              id: 200,
              title: '动图头像',
              posters: [
                TopicPoster(
                  userId: 1,
                  description: '',
                  extras: '',
                  user: TopicUser(
                    id: 1,
                    username: 'tester',
                    avatarTemplate: '',
                    animatedAvatar: '/avatar.gif',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    final scroll = key.currentState!._scrollController;
    final list = tester.widget<RecentItemsListView>(
      find.byType(RecentItemsListView),
    );
    expect(list.canRetain(199), isFalse, reason: '离屏动图需及时回收');
    expect(list.canRetain(200), isFalse, reason: '页尾不进缓存');
    final first = tester.state(_findBookmarkInList(1));
    final reminder = tester.state(_findBookmarkInList(2));
    final initialCount = find
        .byType(PaintedTopicCard, skipOffstage: false)
        .evaluate()
        .length;
    expect(initialCount, lessThan(25), reason: '冷启动不扩大列表预加载范围');
    Future<void> moveTo(double target) async {
      scroll.jumpTo(target);
      await tester.pump();
    }

    await moveTo(1800);
    expect(_findBookmarkInList(1), findsNothing);
    expect(first.mounted, isTrue);
    expect(reminder.mounted, isFalse, reason: '提醒状态依赖当前时间');
    await moveTo(0);
    expect(tester.state(_findBookmarkInList(1)), same(first));
    await moveTo(1800);
    tester.binding.handleMemoryPressure();
    await tester.pump();
    expect(first.mounted, isFalse);
    await moveTo(0);
    final again = tester.state(_findBookmarkInList(1));
    for (var i = 1; i <= 10; i++) {
      await moveTo(i * 1000.0);
    }
    expect(again.mounted, isFalse);
    final alive = find
        .byType(PaintedTopicCard, skipOffstage: false)
        .evaluate()
        .length;
    expect(alive, lessThanOrEqualTo(initialCount + 48 + 5));
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets('置顶话题的书签使用普通列表行，并保留书签元信息', (tester) async {
    await _pumpList(
      tester,
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoryMapProvider.overrideWith(
            (ref) => const AsyncValue.data(<int, Category>{}),
          ),
        ],
        child: const _BookmarksListTestHost(
          topics: [
            _BookmarkSeed(
              id: 1,
              title: 'Pinned bookmark',
              bookmarkName: '收藏备注',
              pinned: true,
            ),
          ],
        ),
      ),
    );
    expect(find.byType(CompactTopicCard), findsNothing);
    final card = tester.widget<PaintedTopicCard>(find.byType(PaintedTopicCard));
    expect(card.layout.band, isNotNull, reason: '置顶话题也必须保留书签名称');
    expect(_findBookmarkInList(1), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('汇总下拉只统计非空名称并按数量降序展示', (tester) async {
    await _pumpList(
      tester,
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoryMapProvider.overrideWith(
            (ref) => const AsyncValue.data(<int, Category>{}),
          ),
        ],
        child: _BookmarksListTestHost(
          topics: [
            _BookmarkSeed(id: 1, title: 'Alpha', bookmarkName: 'codex'),
            _BookmarkSeed(id: 2, title: 'Beta', bookmarkName: 'beta'),
            _BookmarkSeed(id: 3, title: 'Gamma', bookmarkName: 'codex'),
            _BookmarkSeed(id: 4, title: 'No Name', bookmarkName: '   '),
          ],
        ),
      ),
    );

    expect(find.text('全部'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('bookmark-summary-dropdown')));
    await tester.pumpAndSettle();

    expect(find.text('codex (2)'), findsOneWidget);
    expect(find.text('beta (1)'), findsOneWidget);
    expect(find.text('未设置 (1)'), findsOneWidget);
  });

  testWidgets('切换汇总项后只显示对应名称书签，切回全部恢复完整列表', (tester) async {
    await _pumpList(
      tester,
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoryMapProvider.overrideWith(
            (ref) => const AsyncValue.data(<int, Category>{}),
          ),
        ],
        child: _BookmarksListTestHost(
          topics: [
            _BookmarkSeed(id: 1, title: 'Alpha', bookmarkName: 'codex'),
            _BookmarkSeed(id: 2, title: 'Beta', bookmarkName: 'beta'),
            _BookmarkSeed(id: 3, title: 'Gamma', bookmarkName: 'codex'),
          ],
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('bookmark-summary-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('codex (2)'));
    await tester.pumpAndSettle();

    expect(_findBookmarkInList(1), findsOneWidget);
    expect(_findBookmarkInList(3), findsOneWidget);
    expect(_findBookmarkInList(2), findsNothing);

    await tester.tap(find.byKey(const ValueKey('bookmark-summary-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部').last);
    await tester.pumpAndSettle();

    expect(_findBookmarkInList(1), findsOneWidget);
    expect(_findBookmarkInList(2), findsOneWidget);
    expect(_findBookmarkInList(3), findsOneWidget);
  });

  testWidgets('选择未设置后只显示未命名书签', (tester) async {
    await _pumpList(
      tester,
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoryMapProvider.overrideWith(
            (ref) => const AsyncValue.data(<int, Category>{}),
          ),
        ],
        child: _BookmarksListTestHost(
          topics: const [
            _BookmarkSeed(id: 1, title: 'Alpha', bookmarkName: 'codex'),
            _BookmarkSeed(id: 2, title: 'No Name 1', bookmarkName: '   '),
            _BookmarkSeed(id: 3, title: 'No Name 2'),
          ],
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('bookmark-summary-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('未设置 (2)'));
    await tester.pumpAndSettle();

    expect(_findBookmarkInList(2), findsOneWidget);
    expect(_findBookmarkInList(3), findsOneWidget);
    expect(_findBookmarkInList(1), findsNothing);
  });

  testWidgets('隐藏汇总条再恢复后保留之前的筛选状态', (tester) async {
    await _pumpList(
      tester,
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoryMapProvider.overrideWith(
            (ref) => const AsyncValue.data(<int, Category>{}),
          ),
        ],
        child: _BookmarksListTestHost(
          topics: [
            _BookmarkSeed(id: 1, title: 'Alpha', bookmarkName: 'codex'),
            _BookmarkSeed(id: 2, title: 'Beta', bookmarkName: 'beta'),
            _BookmarkSeed(id: 3, title: 'Gamma', bookmarkName: 'codex'),
          ],
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('bookmark-summary-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('codex (2)'));
    await tester.pumpAndSettle();

    final state = tester.state<_BookmarksListTestHostState>(
      find.byType(_BookmarksListTestHost),
    );
    state.hideSummaryBar();
    await tester.pumpAndSettle();

    expect(find.text('codex (2)'), findsNothing);
    expect(_findBookmarkInList(1), findsOneWidget);
    expect(_findBookmarkInList(3), findsOneWidget);
    expect(_findBookmarkInList(2), findsNothing);

    state.showSummaryBar();
    await tester.pumpAndSettle();

    expect(find.text('codex (2)'), findsOneWidget);
    expect(_findBookmarkInList(1), findsOneWidget);
    expect(_findBookmarkInList(3), findsOneWidget);
    expect(_findBookmarkInList(2), findsNothing);
  });

  testWidgets('手机端点选分类后，左右滑动书签都保持当前筛选', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);

    await _pumpList(
      tester,
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoryMapProvider.overrideWith(
            (ref) => const AsyncValue.data(<int, Category>{}),
          ),
        ],
        child: _BookmarksListTestHost(
          topics: const [
            _BookmarkSeed(id: 1, title: 'Alpha', bookmarkName: 'codex'),
            _BookmarkSeed(id: 2, title: 'Beta', bookmarkName: 'beta'),
            _BookmarkSeed(id: 3, title: 'Gamma', bookmarkName: 'codex'),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('bookmark-summary-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('codex (2)'));
    await tester.pumpAndSettle();

    for (final dx in [-160.0, 160.0]) {
      await tester.drag(_findBookmarkInList(1), Offset(dx, 0));
      await tester.pumpAndSettle();

      expect(find.text('codex (2)'), findsOneWidget);
      expect(_findBookmarkInList(1), findsOneWidget);
      expect(_findBookmarkInList(3), findsOneWidget);
      expect(_findBookmarkInList(2), findsNothing);
    }
  });
}

class _BookmarkSeed {
  const _BookmarkSeed({
    required this.id,
    required this.title,
    this.bookmarkName,
    this.reminderAt,
    this.posters = const [],
    this.pinned = false,
  });

  final int id;
  final String title;
  final String? bookmarkName;
  final DateTime? reminderAt;
  final List<TopicPoster> posters;
  final bool pinned;
}

class _BookmarksListTestHost extends StatefulWidget {
  const _BookmarksListTestHost({super.key, required this.topics});

  final List<_BookmarkSeed> topics;

  @override
  State<_BookmarksListTestHost> createState() => _BookmarksListTestHostState();
}

class _BookmarksListTestHostState extends State<_BookmarksListTestHost> {
  final ScrollController _scrollController = ScrollController();
  String? _selectedBookmarkName;
  bool _showSummaryBar = true;
  AsyncValue<List<Topic>>? _snapshot;
  BookmarkSyncState _sync = const BookmarkSyncState();
  int retries = 0;
  int opens = 0;
  List<String> suggestions = const [];
  final savedNames = <String?>[];
  bool acceptSave = true;

  void updateSync(AsyncValue<List<Topic>> snapshot, BookmarkSyncPhase phase) {
    setState(() {
      _snapshot = snapshot;
      _sync = BookmarkSyncState(phase: phase, isInitialSync: true);
    });
  }

  void hideSummaryBar() {
    setState(() => _showSummaryBar = false);
  }

  void showSummaryBar() {
    setState(() => _showSummaryBar = true);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final topics = widget.topics
        .map(
          (item) => _topic(
            id: item.id,
            title: item.title,
            bookmarkName: item.bookmarkName,
            reminderAt: item.reminderAt,
            posters: item.posters,
            pinned: item.pinned,
          ),
        )
        .toList();

    return TranslationProvider(
      child: AppWindow(
        scrollBehavior: appScrollBehavior,
        locale: const Locale('zh'),
        supportedLocales: AppLocaleUtils.supportedLocales,
        home: FluxScaffold(
          body: BookmarksListContent(
            bookmarksAsync: _snapshot ?? AsyncValue.data(topics),
            syncState: _sync,
            onRetrySync: () {
              retries++;
              updateSync(const AsyncValue.data([]), BookmarkSyncPhase.syncing);
            },
            bookmarkNameSuggestions: suggestions,
            bookmarkNameSuggestionsLoader: () async => suggestions,
            scrollController: _scrollController,
            onRefresh: () async {},
            onTap: (_) => opens++,
            onMiddleClick: (_) {},
            enableLongPress: false,
            showSummaryBar: _showSummaryBar,
            selectedBookmarkName: _selectedBookmarkName,
            onSelectedBookmarkName: (value) {
              setState(() => _selectedBookmarkName = value);
            },
            hasMore: false,
            isLoadMoreFailed: false,
            isLoadingMore: false,
            onRetryLoadMore: () {},
            onEditBookmark: (_) async {},
            onQuickRenameBookmark: (_, name) async {
              savedNames.add(name);
              return acceptSave;
            },
            onClearReminder: (_) async {},
            onDeleteBookmark: (_) async {},
          ),
        ),
      ),
    );
  }
}
