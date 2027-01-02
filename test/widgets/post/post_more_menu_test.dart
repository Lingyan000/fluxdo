import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/post/post_item/widgets/post_footer_section/post_footer_section.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Viewer extends CurrentUserNotifier {
  _Viewer(this.guest);

  final bool guest;

  @override
  User? build() =>
      guest ? null : User(id: 1, username: 'author', trustLevel: 1);
}

final _more = find.byWidgetPredicate(
  (widget) => widget is AppIcon && widget.icon == AppIcons.moreHoriz,
);
final _menuItems = find.byWidgetPredicate((widget) => widget is FluxMenuItem);
final _sheet = find.byType(FluxSheetScaffold);

void main() {
  late SharedPreferences preferences;
  late List<String> actions;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    LocaleSettings.setLocale(AppLocale.zh);
    actions = [];
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
  });

  Future<void> pumpFooter(
    WidgetTester tester, {
    bool desktop = true,
    bool compact = false,
    bool guest = false,
    bool atBottom = false,
    bool otherAuthor = false,
  }) async {
    PlatformUtils.debugDesktopOverride = desktop;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          currentUserProvider.overrideWith(() => _Viewer(guest)),
        ],
        child: TranslationProvider(
          child: AppWindow(
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: FluxScaffold(
              body: Column(
                children: [
                  if (atBottom) const Spacer(),
                  PostFooterSection(
                    post: Post.fromJson({
                      'id': 1,
                      'username': otherAuthor ? 'other' : 'author',
                      'user_id': otherAuthor ? 2 : 1,
                      'post_number': 2,
                      'cooked': '<p>正文</p>',
                      'can_edit': !guest && !otherAuthor,
                      'can_delete': !guest && !otherAuthor,
                    }),
                    topicId: 1,
                    topicHasAcceptedAnswer: false,
                    compactActions: compact,
                    padding: const EdgeInsetsDirectional.only(end: 32),
                    onShowPostDetail: otherAuthor
                        ? null
                        : () => actions.add('detail'),
                    onEdit: () => actions.add('edit'),
                    onReply: otherAuthor
                        ? ({initialContent, forceFullEditor = false}) =>
                              actions.add('reply')
                        : null,
                    onShareAsImage: otherAuthor
                        ? () => actions.add('image')
                        : null,
                    canAssignPost: otherAuthor,
                    onAssignPost: () => actions.add('assign'),
                    onRefreshPost: null,
                    onJumpToPost: null,
                    onSolutionChanged: null,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (otherAuthor) {
      final container = ProviderScope.containerOf(tester.element(_more));
      await container
          .read(preferencesProvider.notifier)
          .setAiTranslationEnabled(true);
      await tester.pump();
    }
  }

  for (final compact in [false, true]) {
    testWidgets('桌面更多菜单在按钮下方打开，选择编辑只执行一次 compact=$compact', (tester) async {
      await pumpFooter(tester, compact: compact);
      final labels = tester.element(_more).l10n;
      final button = tester.getRect(_more);
      expect(button.size, Size.square(compact ? 30 : 36));

      await tester.tap(_more, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();

      expect(_menuItems, findsWidgets);
      expect(_sheet, findsNothing);
      final first = tester.getRect(_menuItems.first);
      expect(first.top, greaterThanOrEqualTo(button.bottom));
      expect(first.right, closeTo(button.right - FluxMenuStyle.rowInset, 1));
      expect(find.text(labels.common_delete), findsOneWidget);
      expect(find.text(labels.common_addBookmark), findsOneWidget);
      expect(find.text(labels.post_tipLdc), findsNothing);
      expect(find.text(labels.common_cancel), findsNothing);

      await tester.tap(
        find.text(labels.common_edit),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(_menuItems, findsNothing);
      expect(actions, ['edit']);
      expect(tester.getRect(_more), button);
    });
  }

  testWidgets('桌面底部的访客菜单向上展开，Esc 关闭且不执行操作', (tester) async {
    await pumpFooter(tester, guest: true, atBottom: true);
    final labels = tester.element(_more).l10n;
    final button = tester.getRect(_more);
    await tester.tap(_more, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();

    expect(_menuItems, findsWidgets);
    expect(
      tester.getRect(_menuItems.last).bottom,
      lessThanOrEqualTo(button.top),
    );
    expect(find.text(labels.post_detail), findsOneWidget);
    expect(find.text(labels.common_shareLink), findsOneWidget);
    expect(find.text(labels.common_edit), findsNothing);
    expect(find.text(labels.common_addBookmark), findsNothing);
    expect(find.text(labels.common_report), findsNothing);
    expect(find.text(labels.post_tipLdc), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_menuItems, findsNothing);
    expect(_more, findsOneWidget);
    expect(actions, isEmpty);
  });

  testWidgets('移动端访客没有快捷操作时不占位，下滑关闭不执行操作', (tester) async {
    await pumpFooter(tester, desktop: false, guest: true);
    final labels = tester.element(_more).l10n;
    await tester.tap(_more);
    await tester.pumpAndSettle();
    expect(find.text(labels.common_addBookmark), findsNothing);
    expect(find.text(labels.common_report), findsNothing);
    expect(find.text(labels.post_detail), findsOneWidget);
    expect(
      find.descendant(of: _sheet, matching: find.byType(Wrap)),
      findsNothing,
    );
    await tester.dragFrom(
      tester.getTopLeft(_sheet) + Offset(tester.getSize(_sheet).width / 2, 12),
      const Offset(0, 350),
    );
    await tester.pumpAndSettle();
    expect(_sheet, findsNothing);
    expect(actions, isEmpty);
  });

  testWidgets('移动端点遮罩退出，重开后仍能编辑，单个快捷操作保留为列表行', (tester) async {
    await pumpFooter(tester, desktop: false);
    final labels = tester.element(_more).l10n;
    await tester.tap(_more);
    await tester.pumpAndSettle();

    expect(_sheet, findsOneWidget);
    expect(_menuItems, findsNothing);
    expect(find.text(labels.common_cancel), findsNothing);
    expect(find.byType(FluxQuickActionGroup), findsNothing);
    expect(
      find.widgetWithText(FluxListRow, labels.common_addBookmark),
      findsOneWidget,
    );
    await tester.tapAt(const Offset(12, 60));
    await tester.pumpAndSettle();
    expect(_sheet, findsNothing);
    expect(actions, isEmpty);

    await tester.tap(_more);
    await tester.pumpAndSettle();
    await tester.tap(find.text(labels.common_edit));
    await tester.pumpAndSettle();
    expect(_sheet, findsNothing);
    expect(actions, ['edit']);
  });

  testWidgets('移动端三项快捷操作同排，分享、管理和举报各自成组', (tester) async {
    await tester.binding.setSurfaceSize(const Size(394, 792));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpFooter(tester, desktop: false, otherAuthor: true);
    final labels = tester.element(_more).l10n;
    await tester.tap(_more);
    await tester.pumpAndSettle();

    final quick = [
      labels.common_reply,
      labels.ai_translationMenuLabel,
      labels.common_addBookmark,
    ].map((s) => tester.getCenter(find.text(s))).toList();
    expect(quick.map((p) => p.dy).toSet(), hasLength(1));
    for (var i = 1; i < quick.length; i++) {
      expect(quick[i].dx, greaterThan(quick[i - 1].dx));
    }
    Widget group(String text) =>
        tester.widget(find.widgetWithText(FluxListGroup, text));
    final share = group(labels.common_shareLink);
    final manage = group(labels.post_assignPost);
    expect(group(labels.post_generateShareImage), same(share));
    expect(group(labels.post_tipLdc), same(manage));
    expect(share, isNot(same(manage)));
    expect(group(labels.common_report), isNot(same(manage)));
    expect(find.text(labels.common_delete), findsNothing);
    expect(find.text(labels.common_edit), findsNothing);
    await tester.tap(find.text(labels.common_reply));
    await tester.pumpAndSettle();
    expect(_sheet, findsNothing);
    expect(actions, ['reply']);
  });

  testWidgets('平板快捷操作居中限宽，窗口收窄后与列表保持对齐', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(1024, 640));
    await pumpFooter(tester, desktop: false, otherAuthor: true);
    final labels = tester.element(_more).l10n;
    await tester.tap(_more);
    await tester.pumpAndSettle();
    final quick = find.byType(FluxQuickActionGroup);
    final share = find.widgetWithText(FluxListGroup, labels.common_shareLink);
    for (final width in [1024.0, 430.0]) {
      await tester.binding.setSurfaceSize(Size(width, 640));
      await tester.pumpAndSettle();
      final panel = tester.getRect(_sheet);
      expect(panel.width, width.clamp(0, 448));
      expect(panel.center.dx, width / 2);
      final strip = tester.getRect(quick);
      expect(strip.left, tester.getRect(share).left);
      expect(strip.right, tester.getRect(share).right);
      expect(strip.left - panel.left, 12);
    }
    await tester.tapAt(tester.getTopLeft(quick) + const Offset(12, 12));
    await tester.pumpAndSettle();
    expect(actions, ['reply']);
    expect(_sheet, findsNothing);
  });

  testWidgets('移动端窄屏大字时快捷操作分行，末尾操作可以滚动到达并返回', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpFooter(tester, desktop: false, otherAuthor: true);
    final labels = tester.element(_more).l10n;
    await tester.tap(_more);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text(labels.common_addBookmark)).dy,
      greaterThan(tester.getTopLeft(find.text(labels.common_reply)).dy),
    );
    final report = find.text(labels.common_report);
    await tester.ensureVisible(report);
    await tester.pumpAndSettle();
    expect(report.hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(actions, isEmpty);
    expect(_sheet, findsNothing);
  });
}
