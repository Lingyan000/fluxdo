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
  testWidgets('区分内容插图、紧凑搜索、分栏示意和权限说明', (tester) async {
    await tester.pumpWidget(
      AppWindow(
        home: Row(
          children: [
            Expanded(
              child: AppEmptyState(icon: AppIcons.storage, title: '记录'),
            ),
            Expanded(
              child: AppEmptyState.compact(
                icon: AppIcons.searchEmpty,
                title: '无匹配',
              ),
            ),
            Expanded(
              child: AppEmptyState.guide(
                icon: AppIcons.chat,
                title: '选择会话',
                detail: true,
              ),
            ),
            Expanded(
              child: AppEmptyState.guide(
                icon: AppIcons.topicClosed,
                title: '不可见',
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final art = find.byType(AppStateIllustration);
    expect(art, findsOneWidget);
    expect(tester.getSize(art).height, 82);
    expect(find.byType(FluxShapeView), findsNothing);
    final compact = find.widgetWithText(AppEmptyState, '无匹配');
    expect(
      find.descendant(of: compact, matching: find.byType(AppIcon)),
      findsNothing,
    );
    expect(tester.getCenter(find.text('无匹配')).dy, tester.getCenter(compact).dy);
    final guide = find.byType(AppSelectionGuide);
    expect(guide, findsOneWidget);
    expect(
      tester.getBottomLeft(guide).dy,
      lessThan(tester.getTopLeft(find.text('选择会话')).dy),
    );
    final icon = find.descendant(
      of: find.widgetWithText(AppEmptyState, '不可见'),
      matching: find.byType(AppIcon),
    );
    final context = tester.element(icon);
    expect(tester.getSize(icon), const Size.square(20));
    expect(tester.getCenter(icon).dy, tester.getCenter(find.text('不可见')).dy);
    expect(
      IconTheme.of(context).color,
      FluxTheme.of(context).colorScheme.outline,
    );
  });

  testWidgets('搜索等待和无匹配使用中性线框，节日主题不改变搜索反馈', (tester) async {
    await tester.pumpWidget(
      AppWindow(
        home: UiDecor(
          emptyIcon: (_, _, {required detail}) => const Text('场景装饰'),
          child: Column(
            children: [
              AppEmptyIcon(AppIcons.magnifier),
              AppEmptyIcon(AppIcons.searchEmpty),
              AppEmptyState.compact(icon: AppIcons.searchEmpty, title: '未找到'),
            ],
          ),
        ),
      ),
    );
    final glyphs = find.byType(AppIcon);
    final theme = FluxTheme.of(tester.element(glyphs.first));
    expect(find.text('场景装饰'), findsNothing);
    expect(find.text('未找到'), findsOneWidget);
    expect(glyphs, findsNWidgets(2));
    for (final icon in tester.widgetList<AppIcon>(glyphs)) {
      expect(icon.fill, 0);
      expect(icon.color, theme.colorScheme.outline);
    }
  });

  testWidgets('小窗放大文字时状态说明可换行，分栏图案按比例缩放', (tester) async {
    await tester.pumpWidget(
      AppWindow(
        home: Center(
          child: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: SizedBox(
              width: 126,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppEmptyState.guide(
                    icon: AppIcons.topicClosed,
                    title: '此用户的动态不可见',
                  ),
                  AppEmptyState.guide(
                    icon: AppIcons.chat,
                    title: '待选',
                    detail: true,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final guide = tester.getSize(find.byType(AppSelectionGuide));
    expect(guide.width, lessThan(126));
    expect(guide.aspectRatio, closeTo(152 / 106, .01));
    expect(tester.getSize(find.text('此用户的动态不可见')).height, greaterThan(40));
    expect(tester.takeException(), isNull);
  });

  testWidgets('紧凑提示能在窄小选项面板内滚动到操作，不挤掉文字', (tester) async {
    var tapped = false;
    await tester.pumpWidget(
      AppWindow(
        home: Center(
          child: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
            child: SizedBox(
              width: 168,
              height: 106,
              child: AppEmptyState.compact(
                icon: AppIcons.searchEmpty,
                title: '没有找到用户',
                message: '请尝试其他用户名',
                action: FluxButton(
                  onPressed: () => tapped = true,
                  child: const Text('重试'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('重试'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试'));
    expect(tapped, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('主题插画接管紧凑和待选图标，权限提示不加装饰', (tester) async {
    await tester.pumpWidget(
      AppWindow(
        home: UiDecor(
          emptyIcon: (_, icon, {required detail}) =>
              Text(detail ? '分栏装饰' : '空态装饰'),
          child: Column(
            children: [
              AppEmptyState.compact(icon: AppIcons.tag, title: '没有标签'),
              AppEmptyState.guide(
                icon: AppIcons.chat,
                title: '请选择',
                detail: true,
              ),
              AppEmptyState.guide(icon: AppIcons.topicClosed, title: '不可见'),
            ],
          ),
        ),
      ),
    );
    expect(find.text('分栏装饰'), findsOneWidget);
    expect(find.text('空态装饰'), findsOneWidget);
    expect(find.byType(AppIcon), findsOneWidget);
    expect(find.byType(AppStateIllustration), findsNothing);
  });

  testWidgets('叠放插图沿用主题强调色，窄窗等比缩放且保留自定义尺寸', (tester) async {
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
                AppEmptyIcon(AppIcons.draft),
                AppEmptyIcon(AppIcons.chat),
                AppEmptyIcon(AppIcons.notification),
                AppEmptyIcon(AppIcons.settings, detail: true),
                AppEmptyIcon(AppIcons.article, size: 28),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AppStateIllustration), findsNWidgets(4));
      expect(tester.getSize(find.byType(AppStateIllustration).first).width, 72);
      expect(
        tester.getSize(find.byType(AppStateIllustration).first).aspectRatio,
        closeTo(112 / 82, .01),
      );
      expect(find.byType(FluxShapeView), findsNothing);
      final icons = tester.widgetList<AppIcon>(find.byType(AppIcon));
      final front = icons.where((i) => i.fill == 1 && i.color == accent);
      expect(front.map((i) => i.icon), [
        AppIcons.bookmarkAdd,
        AppIcons.pen,
        AppIcons.chat,
        AppIcons.notification,
      ]);
      final rear = icons.where((i) => i.fill == 1 && i.color != accent);
      expect(rear.map((i) => i.icon), [
        AppIcons.bookmark,
        AppIcons.draft,
        AppIcons.chat,
      ]);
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
