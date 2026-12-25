import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/widgets/common/search_capsule.dart';

import '../../helpers/app_icon_finder.dart';

void main() {
  Widget buildApp({required SearchCapsule homeChild, required Rect origin}) {
    final progress = ProxyAnimation(kAlwaysDismissedAnimation);
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    return TranslationProvider(
      child: MaterialApp(
        locale: const Locale('zh'),
        navigatorKey: navigatorKey,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: AppLocaleUtils.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => Stack(
              children: [
                Positioned.fromRect(
                  rect: origin,
                  child: SearchCapsuleSource(
                    progress: progress,
                    capsule: homeChild,
                    onOpen: (source) async {
                      final route = InteractionPageRouteBuilder<void>(
                        transitionDuration: const Duration(milliseconds: 200),
                        pageBuilder: (_, animation, _) => Scaffold(
                          appBar: AppBar(
                            automaticallyImplyLeading: false,
                            toolbarHeight: SearchCapsule.editRowHeight,
                            leadingWidth: 44,
                            leading: const SizedBox.shrink(),
                            titleSpacing: SearchCapsule.inset,
                            clipBehavior: Clip.none,
                            title: SearchCapsuleField(
                              progress: animation,
                              origin: source,
                              safePadding: EdgeInsets.zero,
                              controller: controller,
                              child: const SizedBox.expand(
                                key: ValueKey('editing'),
                              ),
                            ),
                          ),
                        ),
                      );
                      Navigator.of(context).push(route);
                      progress.parent = route.animation;
                      await route.completed;
                      progress.parent = kAlwaysDismissedAnimation;
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  for (final (name, origin, capsule) in const [
    ('展开', Rect.fromLTWH(12, 52, 366, 40), SearchCapsule()),
    (
      '半折叠',
      Rect.fromLTWH(157, 28, 203, 40),
      SearchCapsule(hintOpacity: 0.2, iconSize: 22, iconLeftPadding: 12),
    ),
    (
      '图标',
      Rect.fromLTWH(302, 4, 40, 40),
      SearchCapsule(
        hintOpacity: 0,
        iconSize: 24,
        iconLeftPadding: 8,
        backgroundOpacity: 0,
      ),
    ),
  ]) {
    testWidgets('$name 状态只有独立图标使用常规按压反馈', (tester) async {
      await tester.pumpWidget(buildApp(homeChild: capsule, origin: origin));
      final ink = tester.widget<InkWell>(
        find
            .descendant(
              of: find.byType(SearchCapsuleSource),
              matching: find.byType(InkWell),
            )
            .last,
      );
      if (capsule.isIcon) {
        expect(ink.splashFactory, isNot(NoSplash.splashFactory));
        expect(ink.highlightColor, isNot(Colors.transparent));
      } else {
        expect(ink.splashFactory, NoSplash.splashFactory);
        expect(ink.highlightColor, Colors.transparent);
      }
    });

    testWidgets('$name 状态打开和返回时胶囊给左侧返回键让位，提示文字向内移动', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(buildApp(homeChild: capsule, origin: origin));
      await tester.tap(find.byType(SearchCapsuleSource));
      await tester.pump();
      final shell = find.byKey(const ValueKey('editing'));
      final field = find.byType(SearchCapsuleField);
      final icon = find.descendant(
        of: field,
        matching: findAppIcon(AppIcons.magnifier),
      );
      Finder hint(String text) =>
          find.descendant(of: field, matching: find.text(text));
      const target = Rect.fromLTWH(56, 6, 322, 44);
      for (var frame = 1; frame <= 10; frame++) {
        await tester.pump(const Duration(milliseconds: 20));
        final expected = Rect.lerp(origin, target, frame / 10)!;
        final actual = tester.getRect(shell);
        expect(actual.left, closeTo(expected.left, 0.1));
        expect(actual.top, closeTo(expected.top, 0.1));
        expect(actual.height, closeTo(expected.height, 0.1));
        final t = frame / 10;
        expect(icon, t == 1 ? findsNothing : findsOneWidget);
        final visibleHint = find.descendant(
          of: field,
          matching: find.byType(Text),
        );
        if (capsule.isIcon && t <= 0.58) {
          expect(visibleHint, findsNothing);
          continue;
        }
        expect(visibleHint, findsOneWidget);
        expect(
          tester.getRect(visibleHint).left - actual.left,
          closeTo(
            (capsule.iconLeftPadding + capsule.iconSize + 8) * (1 - t) + 16 * t,
            0.1,
          ),
        );
      }
      await tester.pumpAndSettle();
      expect(hint(S.current.topics_searchHint), findsNothing);
      expect(hint(S.current.search_hintText), findsOneWidget);
      expect(icon, findsNothing);
      navigatorKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.getSize(shell).height, inInclusiveRange(40, 44));
      expect(icon, findsOneWidget);
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byType(SearchCapsule)), origin);
    });
  }
}
