import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/widgets/common/empty_list_view.dart';
import 'package:fluxdo/widgets/common/error_view.dart';

void main() {
  testWidgets('空态沿用主题强调色，窄窗和分栏不会强制撑开', (tester) async {
    for (final mode in Brightness.values) {
      const accent = Color(0xffcf6730);
      final theme = FluxThemeData.standard(
        brightness: mode,
        extensions: const [
          FluxEmphasis(accent: accent, selected: Color(0xff10987e)),
        ],
      );
      await tester.pumpWidget(
        AppWindow(
          theme: theme,
          themeAnimationDuration: Duration.zero,
          home: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(width: 72, child: AppEmptyIcon.bookmarks()),
                AppEmptyIcon(AppIcons.notification),
                AppEmptyIcon(AppIcons.settings, detail: true),
                AppEmptyIcon(AppIcons.article, size: 28),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AppStateIllustration), findsNWidgets(2));
      expect(tester.getSize(find.byType(AppStateIllustration).first).width, 72);
      // 直接测量绘制后的两条边，布局尺寸无法反映单轴缩放。
      expect(find.byType(FluxShapeView), findsNWidgets(2));
      for (final box in tester.renderObjectList<RenderBox>(
        find.byType(FluxShapeView),
      )) {
        final origin = box.localToGlobal(Offset.zero);
        final width =
            (box.localToGlobal(box.size.topRight(Offset.zero)) - origin)
                .distance;
        final height =
            (box.localToGlobal(box.size.bottomLeft(Offset.zero)) - origin)
                .distance;
        expect(width, closeTo(height, 0.01));
      }
      final icons = tester.widgetList<AppIcon>(find.byType(AppIcon));
      expect(
        icons.singleWhere((i) => i.icon == AppIcons.bookmarkAdd).color,
        accent,
      );
      expect(
        icons.singleWhere((i) => i.icon == AppIcons.notification).color,
        accent,
      );
      expect(icons.last.size, 28);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('空列表在提示栏下方居中，支持从图案下拉刷新和小窗滚动', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var refreshes = 0;
    await tester.pumpWidget(
      AppWindow(
        home: FluxRefreshIndicator(
          onRefresh: () async {
            refreshes++;
          },
          child: EmptyListView(
            controller: controller,
            padding: const EdgeInsets.only(top: 48, bottom: 16),
            headers: const [SizedBox(height: 60)],
            state: FluxEmptyState(
              icon: AppEmptyIcon(AppIcons.tag),
              title: '暂无话题',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final image = find.byType(AppStateIllustration);
    final title = find.text('暂无话题');
    final mid =
        (tester.getTopLeft(image).dy + tester.getBottomLeft(title).dy) / 2;
    final height = tester.getSize(find.byType(EmptyListView)).height;
    expect(mid, closeTo((48 + 60 + height - 16) / 2, 1));
    await tester.drag(image, const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(refreshes, 1);
    await tester.binding.setSurfaceSize(const Size(280, 164));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpAndSettle();
    expect(controller.position.maxScrollExtent, greaterThan(0));
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(title.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('节日装饰替换书签插画，不叠加衬底', (tester) async {
    await tester.pumpWidget(
      AppWindow(
        home: UiDecor(
          emptyIcon: (context, icon, {required detail}) {
            expect(icon, AppIcons.bookmarks);
            expect(detail, isFalse);
            return const Text('节日装饰');
          },
          child: AppEmptyIcon.bookmarks(),
        ),
      ),
    );
    expect(find.text('节日装饰'), findsOneWidget);
    expect(find.byType(AppStateIllustration), findsNothing);
  });

  testWidgets('网络异常保留重试和网络设置，指定图标优先，局部错误无大插画', (tester) async {
    LocaleSettings.setLocale(AppLocale.zh);
    const error = SocketException('offline');
    var retries = 0;
    Future<void> mount(Widget child) async {
      await tester.pumpWidget(
        TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            supportedLocales: AppLocaleUtils.supportedLocales,
            locale: const Locale('zh'),
            home: FluxScaffold(body: child),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await mount(ErrorView(error: error, onRetry: () => retries++));
    final l = S.current;
    expect(find.byType(AppStateIllustration), findsOneWidget);
    expect(
      tester
          .widgetList<AppIcon>(find.byType(AppIcon))
          .any((i) => i.icon == AppIcons.cloudError),
      isTrue,
    );
    expect(find.text(l.error_openNetworkSettings), findsOneWidget);
    expect(find.text(l.common_viewDetails), findsOneWidget);
    await tester.tap(find.text(l.common_retry));
    await tester.pumpAndSettle();
    expect(retries, 1);
    await mount(ErrorView(error: error, icon: AppIcons.article, iconSize: 30));
    final art = tester.widget<AppStateIllustration>(
      find.byType(AppStateIllustration),
    );
    expect(art.icon, AppIcons.article);
    expect(art.iconSize, 30);
    await mount(const InlineErrorView(error: error));
    expect(find.byType(AppStateIllustration), findsNothing);
  });
}
