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
                      'username': 'author',
                      'user_id': 1,
                      'post_number': 2,
                      'can_edit': !guest,
                      'can_delete': !guest,
                    }),
                    topicId: 1,
                    topicHasAcceptedAnswer: false,
                    compactActions: compact,
                    padding: const EdgeInsetsDirectional.only(end: 32),
                    onShowPostDetail: () => actions.add('detail'),
                    onEdit: () => actions.add('edit'),
                    onReply: null,
                    onShareAsImage: null,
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

  testWidgets('移动端更多操作保留底部弹框，取消后可重新打开并编辑', (tester) async {
    await pumpFooter(tester, desktop: false);
    final labels = tester.element(_more).l10n;
    await tester.tap(_more);
    await tester.pumpAndSettle();

    expect(_sheet, findsOneWidget);
    expect(_menuItems, findsNothing);
    final cancel = find.text(labels.common_cancel);
    await tester.ensureVisible(cancel);
    await tester.pumpAndSettle();
    await tester.tap(cancel);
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
}
