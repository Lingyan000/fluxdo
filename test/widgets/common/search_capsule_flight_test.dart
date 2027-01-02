import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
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
      child: AppWindow(
        locale: const Locale('zh'),
        navigatorKey: navigatorKey,
        supportedLocales: AppLocaleUtils.supportedLocales,
        home: FluxScaffold(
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
                        pageBuilder: (_, animation, _) => FluxScaffold(
                          appBar: FluxPageBar(
                            automaticallyImplyLeading: false,
                            toolbarHeight: SearchCapsule.editRowHeight,
                            mode: FluxPageBarMode.search,
                            actions: const [SizedBox.square(dimension: 48)],
                            titleSpacing: FluxSpacing.small,
                            clipBehavior: Clip.none,
                            title: SearchCapsuleField(
                              closeAtEnd: true,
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
      SearchCapsule(
        hintOpacity: 0.2,
        iconSize: 22,
        iconLeftPadding: 12,
        dockProgress: .35,
      ),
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
      final source = find.byType(SearchCapsuleSource);
      if (capsule.isIcon) {
        final button = find.descendant(
          of: source,
          matching: find.byType(FluxIconButton),
        );
        expect(tester.getRect(button), origin);
        expect(tester.getCenter(findAppIcon(AppIcons.magnifier)), origin.center);
      } else {
        final ink = tester.widget<FluxPressable>(
          find.descendant(of: source, matching: find.byType(FluxPressable)).last,
        );
        expect(ink.quiet, isTrue);
      }
    });

    testWidgets('$name 状态打开和返回时胶囊给右侧关闭键让位，提示文字向内移动', (tester) async {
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
      const target = Rect.fromLTWH(12, 6, 310, 48);
      for (var frame = 1; frame <= 10; frame++) {
        await tester.pump(const Duration(milliseconds: 20));
        final expected = Rect.lerp(origin, target, frame / 10)!;
        final actual = tester.getRect(shell);
        expect(actual.left, closeTo(expected.left, 0.1));
        expect(actual.top, closeTo(expected.top, 0.1));
        expect(actual.height, closeTo(expected.height, 0.1));
        final t = frame / 10;
        final editing = tester.widget<SearchCapsule>(
          find.descendant(of: field, matching: find.byType(SearchCapsule)),
        );
        expect(
          editing.dockProgress,
          closeTo(capsule.dockProgress * (1 - t), .001),
        );
        expect(icon, findsOneWidget);
        final colors = FluxTheme.of(tester.element(icon)).colors;
        expect(
          tester.widget<AppIcon>(icon).color,
          Color.lerp(colors.foreground, colors.secondary, editing.editProgress),
        );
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
            (capsule.iconLeftPadding + capsule.iconSize + 8) * (1 - t) + 48 * t,
            0.1,
          ),
        );
      }
      await tester.pumpAndSettle();
      expect(hint(S.current.topics_searchHint), findsNothing);
      expect(hint(S.current.search_hintText), findsOneWidget);
      expect(icon, findsOneWidget);
      navigatorKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.getSize(shell).height, inInclusiveRange(40, 48));
      expect(icon, findsOneWidget);
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byType(SearchCapsule)), origin);
    });
  }
}
