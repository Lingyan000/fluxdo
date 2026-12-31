import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/app_logs_page.dart';
import 'package:fluxdo/pages/appearance_page.dart';
import 'package:fluxdo/pages/reading_settings_page.dart';
import 'package:fluxdo/pages/settings_page.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/selected_topic_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/settings/definitions/appearance_defs.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/directory_row.dart';
import 'package:fluxdo/widgets/esc_fallback_observer.dart';
import 'package:fluxdo/widgets/keyboard_shortcut_handler.dart';
import 'package:fluxdo/widgets/layout/draggable_divider.dart';
import 'package:fluxdo/widgets/layout/master_detail_layout.dart';
import 'package:fluxdo/widgets/settings/settings_detail_guard.dart';
import 'package:fluxdo/widgets/settings/settings_presentation.dart';
import 'package:fluxdo/widgets/settings/settings_section_header.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const wide = Size(1280, 800);
  const narrow = Size(550, 800);
  final master = find.byKey(const ValueKey('master-pane'));
  Finder pageSearch(WidgetTester tester) => find.byTooltip(
    ControlLocalizations.of(tester.element(find.byType(ReadingSettingsPage)))
        .searchFieldLabel,
  );
  void expectDialogClose(WidgetTester tester) {
    final settings = find.byType(SettingsPage);
    final close = find.byTooltip(
      ControlLocalizations.of(tester.element(settings)).closeButtonTooltip,
    );
    expect(close.hitTestable(), findsOneWidget);
    expect(find.descendant(of: master, matching: close), findsNothing);
    final bounds = tester.getRect(settings);
    final button = tester.getRect(close);
    expect(bounds.right - button.center.dx, inInclusiveRange(16, 32));
    expect(button.center.dy - bounds.top, SettingsPresentation.barHeight / 2);
    final nav = find.descendant(of: settings, matching: find.byType(Navigator));
    final detail = tester.getRect(nav.first);
    expect(detail.right, bounds.right);
    expect(detail.left, tester.getRect(master).right);
    expect(detail.top, bounds.top);
    final search = find.descendant(
      of: master,
      matching: find.byType(FluxTextField),
    );
    expect(tester.getCenter(search).dy, button.center.dy);
    for (final bar in find.byType(FluxAppBar).evaluate()) {
      final rect = tester.getRect(find.byWidget(bar.widget));
      expect(rect.top, detail.top);
      expect(
        rect.top +
            tester.widget<FluxAppBar>(find.byWidget(bar.widget)).height / 2,
        button.center.dy,
      );
    }
  }

  Finder category(String name) =>
      find.descendant(of: master, matching: find.text(name));

  Future<void> pump(
    WidgetTester tester, {
    double? width,
    bool entry = false,
    bool desktop = true,
    FluxDensity? density,
    FluxBarBackground? barBackground,
    GlobalKey<NavigatorState>? rootKey,
  }) async {
    PlatformUtils.debugDesktopOverride = desktop;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = wide;
    addTearDown(() {
      PlatformUtils.debugDesktopOverride = null;
      tester.view.reset();
    });
    LocaleSettings.setLocale(AppLocale.zh);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final nav = rootKey ?? GlobalKey<NavigatorState>();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: nav,
            theme: FluxThemeData.standard(
              platform: desktop
                  ? TargetPlatform.windows
                  : TargetPlatform.android,
              density: density,
              extensions: [
                if (barBackground != null)
                  FluxBarStyle(backgroundMode: barBackground),
              ],
            ),
            navigatorObservers: [EscFallbackObserver()],
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            builder: (context, child) => AppThemeBridge(
              child: KeyboardShortcutHandler(navigatorKey: nav, child: child!),
            ),
            home: entry
                ? FluxScaffold(
                    body: Builder(
                      builder: (context) => FluxButton(
                        variant: FluxButtonVariant.plain,
                        onPressed: () =>
                            EmbeddedStackScope.openSettings(context),
                        child: const Text('打开设置'),
                      ),
                    ),
                  )
                : Center(
                    child: SizedBox(width: width, child: const SettingsPage()),
                  ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openShortcut(WidgetTester tester) async {
    final modifier = Platform.isMacOS
        ? LogicalKeyboardKey.metaLeft
        : LogicalKeyboardKey.controlLeft;
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.sendKeyUpEvent(modifier);
    await tester.pumpAndSettle();
  }

  testWidgets('桌面个人页和快捷键共用一个居中设置窗，最小窗口仍显示定宽目录', (tester) async {
    await pump(tester, entry: true);
    await tester.tap(find.text('打开设置'));
    await tester.pumpAndSettle();
    final settings = find.byType(SettingsPage);
    expect(find.byType(FluxDialog), findsOneWidget);
    expect(find.byType(AppearancePage), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AppearancePage),
        matching: find.byType(FluxPageBar),
      ),
      findsNothing,
    );
    expect(find.byType(FluxAppBar), findsOneWidget);
    expect(
      find.descendant(of: find.byType(FluxAppBar), matching: find.text('外观')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: master, matching: find.text('/')),
      findsOneWidget,
    );
    expect(find.byTooltip('设置列表样式'), findsNothing);
    expect(tester.getCenter(settings), wide.center(Offset.zero));
    expect(tester.getSize(settings), const Size(980, 740));
    expectDialogClose(tester);
    expect(tester.getSize(master).width, 240);
    expect(find.byType(DraggableDivider), findsNothing);
    await openShortcut(tester);
    expect(find.byType(FluxDialog), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.slash);
    await tester.pumpAndSettle();
    final search = find.descendant(
      of: master,
      matching: find.byType(FluxTextField),
    );
    expect(tester.widget<FluxTextField>(search).focusNode!.hasFocus, isTrue);
    expect(find.descendant(of: master, matching: find.text('/')), findsNothing);
    await tester.enterText(search, 'Boost 弹幕');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(ReadingSettingsPage), findsOneWidget);
    expect(
      find.descendant(of: find.byType(FluxAppBar), matching: find.text('阅读')),
      findsOneWidget,
    );
    tester.view.physicalSize = const Size(800, 600);
    await tester.pumpAndSettle();
    expect(tester.getSize(settings), const Size(760, 560));
    expectDialogClose(tester);
    expect(tester.getSize(master).width, 240);
    expect(find.byType(DraggableDivider), findsNothing);
    expect(find.byType(ReadingSettingsPage), findsOneWidget);
    final readingList = find.descendant(
      of: find.byType(ReadingSettingsPage),
      matching: find.byType(ListView),
    );
    await tester.drag(readingList.first, const Offset(0, -280));
    await tester.pumpAndSettle();
    expectDialogClose(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(settings, findsNothing);
    await openShortcut(tester);
    expect(find.byType(FluxDialog), findsOneWidget);
    expect(settings, findsOneWidget);
    await tester.tapAt(const Offset(4, 290));
    await tester.pumpAndSettle();
    expect(settings, findsNothing);
  });

  testWidgets('桌面外观列表随右栏伸缩，快捷预览卡片单独限宽', (tester) async {
    await pump(tester, entry: true);
    await openShortcut(tester);
    final page = find.byType(AppearancePage);
    final list = find
        .descendant(of: page, matching: find.byType(ListView))
        .first;
    final header = find
        .descendant(of: page, matching: find.byType(SettingsSectionHeader))
        .first;
    final card = find.byKey(const ValueKey('quick-theme-material'));
    for (final size in [wide, const Size(800, 600)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      final pane = tester.getRect(page);
      final inset = SettingsPresentation.pageInsetOf(tester.element(page));
      expect(tester.getSize(list).width, pane.width);
      expect(tester.getRect(header).left, pane.left + inset);
      expect(tester.getRect(header).right, pane.right - inset);
      expect(tester.getRect(card).left, pane.left + inset);
      expect(tester.getSize(card).width, lessThanOrEqualTo(128));
      expect(find.byType(FluxAppBar), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets('桌面设置用中性分组标题，模糊主题下仍用纯色顶栏与滚动分隔线', (tester) async {
    await pump(
      tester,
      entry: true,
      density: FluxDensity.compact,
      barBackground: FluxBarBackground.blur,
    );
    await openShortcut(tester);
    final bar = find.byType(FluxAppBar);
    final theme = FluxTheme.of(tester.element(bar));
    final header = find.byType(SettingsSectionHeader).first;
    final title = find.descendant(
      of: header,
      matching: find.text(tester.widget<SettingsSectionHeader>(header).title),
    );
    final label = tester.widget<Text>(title);
    expect(label.style!.color, theme.colors.secondary);
    expect(label.style!.fontWeight, FontWeight.w600);
    expect(
      tester.getTopLeft(title).dx - tester.getTopLeft(header).dx,
      FluxSpacing.medium,
    );

    final background = find
        .descendant(of: bar, matching: find.byType(ColoredBox))
        .first;
    final rect = tester.getRect(bar);
    bool hasLine(Finder pane) {
      final divider = find.descendant(
        of: pane,
        matching: find.byType(FluxScrollDivider),
      );
      final paint = find
          .descendant(of: divider, matching: find.byType(DecoratedBox))
          .first;
      return (tester.widget<DecoratedBox>(paint).decoration as BoxDecoration)
              .border !=
          null;
    }

    void checkBar(bool scrolled) {
      expect(tester.getRect(bar), rect);
      expect(
        find.descendant(of: bar, matching: find.byType(BackdropFilter)),
        findsNothing,
      );
      expect(tester.widget<ColoredBox>(background).color, theme.colors.page);
      expect(hasLine(bar), scrolled);
      expect(hasLine(master), isFalse);
    }

    final list = find
        .descendant(
          of: find.byType(AppearancePage),
          matching: find.byType(ListView),
        )
        .first;
    final position = tester
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first,
        )
        .position;
    checkBar(false);
    position.jumpTo(100);
    await tester.pumpAndSettle();
    checkBar(true);
    position.jumpTo(0);
    await tester.pumpAndSettle();
    checkBar(false);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets('桌面紧凑布局的搜索框保留底色，聚焦和输入时放大镜始终居中', (tester) async {
    await pump(tester, entry: true, density: FluxDensity.compact);
    await openShortcut(tester);
    final search = find.descendant(
      of: master,
      matching: find.byType(FluxTextField),
    );
    final shell = find.ancestor(
      of: search,
      matching: find.byType(FluxInputShell),
    );
    final scheme = FluxTheme.of(tester.element(search)).colorScheme;
    expect(
      tester.widget<FluxInputShell>(shell).color,
      scheme.surfaceContainerLowest,
    );
    final icon = find.descendant(
      of: search,
      matching: find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.icon == AppIcons.magnifier,
      ),
    );
    final frame = tester.getRect(shell);
    final bounds = tester.getRect(master);
    expect(frame.top - bounds.top, 12);
    expect(frame.left - bounds.left, frame.top - bounds.top);
    final center = tester.getCenter(icon);
    void checkAlignment() {
      expect(tester.getRect(shell), frame);
      expect(tester.getCenter(icon), center);
      expect(center.dy, frame.center.dy);
      expect(tester.widget<AppIcon>(icon).color, scheme.onSurfaceVariant);
    }

    checkAlignment();
    await tester.tap(search);
    await tester.pump();
    checkAlignment();
    await tester.pumpAndSettle();
    checkAlignment();
    await tester.enterText(search, '网络');
    await tester.pumpAndSettle();
    checkAlignment();
    await tester.tap(
      find.descendant(of: search, matching: find.byType(FluxIconButton)),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<FluxTextField>(search).controller!.text, isEmpty);
    checkAlignment();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets('搜索结果跟随前置开关变化，隐藏的设置项不能被回车打开', (tester) async {
    await pump(tester, entry: true);
    await openShortcut(tester);
    final field = find.descendant(
      of: master,
      matching: find.byType(FluxTextField),
    );
    final context = tester.element(field);
    final l10n = context.l10n;
    final preferences = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(preferencesProvider.notifier);
    final title = l10n.preferences_composerLiveRender;
    final result = find.descendant(
      of: master,
      matching: find.byWidgetPredicate((w) => w is Text && w.data == title),
    );
    await preferences.setUseRichComposer(false);
    await tester.enterText(field, title);
    await tester.pumpAndSettle();
    expect(category(l10n.settings_searchEmpty), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(AppearancePage), findsOneWidget);
    await preferences.setUseRichComposer(true);
    await tester.pumpAndSettle();
    expect(result, findsOneWidget);
    await preferences.setUseRichComposer(false);
    await tester.pumpAndSettle();
    expect(result, findsNothing);
    expect(category(l10n.settings_searchEmpty), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets('目录搜索用方向键切换结果，保留输入焦点，回车进入当前项', (tester) async {
    await pump(tester, entry: true, density: FluxDensity.compact);
    await openShortcut(tester);
    final field = find.descendant(
      of: master,
      matching: find.byType(FluxTextField),
    );
    final input = tester.widget<FluxTextField>(field);
    final l10n = tester.element(field).l10n;
    void check(String title) {
      expect(input.focusNode!.hasPrimaryFocus, isTrue);
      expect(input.controller!.text, '自动');
      expect(
        tester.getSemantics(category(title)),
        isSemantics(isSelected: true),
      );
    }

    await tester.enterText(field, '自动');
    await tester.pumpAndSettle();
    check(l10n.appearance_panguSpacing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    check(l10n.appearance_panguSpacing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    check(l10n.reading_autoPlayAnimatedSvg);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    check(l10n.reading_autoPlayAnimatedSvg);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ReadingSettingsPage>(find.byType(ReadingSettingsPage))
          .highlightId,
      'autoPlayAnimatedSvg',
    );
    expect(input.controller!.text, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets('桌面弹窗再次选择同一搜索结果时重新定位到该行', (tester) async {
    await pump(tester, entry: true);
    tester.view.physicalSize = const Size(800, 600);
    await openShortcut(tester);
    final field = find.descendant(
      of: master,
      matching: find.byType(FluxTextField),
    );
    final title = tester.element(field).l10n.reading_replyComposerMode;
    final page = find.byType(ReadingSettingsPage);
    final target = find.descendant(of: page, matching: find.text(title));
    for (final repeat in [false, true]) {
      if (repeat) {
        final scroll = find.descendant(
          of: page,
          matching: find.byType(Scrollable),
        );
        tester.state<ScrollableState>(scroll.first).position.jumpTo(0);
        await tester.pumpAndSettle();
        expect(target.hitTestable(), findsNothing);
      }
      await tester.enterText(field, title);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: master,
          matching: find.widgetWithText(FluxListRow, title),
        ),
      );
      await tester.pumpAndSettle();
      expect(target.hitTestable(), findsOneWidget);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets('回车打开设置结果后可再次用搜索快捷键连续搜索', (tester) async {
    await pump(tester, entry: true, density: FluxDensity.compact);
    await openShortcut(tester);
    final field = find.descendant(
      of: master,
      matching: find.byType(FluxTextField),
    );
    for (final query in ['Boost 弹幕', '自动', 'Boost 弹幕']) {
      if (query == '自动') {
        // 保留当前弹窗和路由，模拟调试中热重载后继续搜索。
        tester.binding.buildOwner!.reassemble(tester.binding.rootElement!);
        await tester.pumpAndSettle();
      }
      final input = tester.widget<FluxTextField>(field);
      expect(input.focusNode!.hasFocus, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.slash);
      await tester.pumpAndSettle();
      expect(input.focusNode!.hasPrimaryFocus, isTrue, reason: '搜索 $query');
      expect(input.controller!.text, isEmpty);
      tester.testTextInput.enterText(query);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(input.controller!.text, isEmpty);
      expect(find.byType(ReadingSettingsPage), findsOneWidget);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets('窄窗回车切到详情后，搜索快捷键重新显示并聚焦设置目录', (tester) async {
    await pump(tester, entry: true);
    tester.view.physicalSize = narrow;
    await openShortcut(tester);
    final field = find.descendant(
      of: master,
      matching: find.byType(FluxTextField),
    );
    for (var i = 0; i < 2; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.slash);
      await tester.pumpAndSettle();
      expect(field.hitTestable(), findsOneWidget);
      expect(
        tester.widget<FluxTextField>(field).focusNode!.hasPrimaryFocus,
        isTrue,
      );
      tester.testTextInput.enterText('Boost 弹幕');
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(ReadingSettingsPage), findsOneWidget);
      expect(field.hitTestable(), findsNothing);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets('目录搜索组字和组合键不导航，换词复位，无结果时不跳转', (tester) async {
    await pump(tester, entry: true);
    await openShortcut(tester);
    final field = find.descendant(
      of: master,
      matching: find.byType(FluxTextField),
    );
    final input = tester.widget<FluxTextField>(field);
    final first = category(tester.element(field).l10n.appearance_panguSpacing);
    await tester.enterText(field, '自动');
    await tester.pumpAndSettle();
    input.controller!.value = input.controller!.value.copyWith(
      composing: const TextRange(start: 0, end: 2),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(tester.getSemantics(first), isSemantics(isSelected: true));
    input.controller!.clearComposing();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(tester.getSemantics(first), isSemantics(isSelected: true));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.enterText(field, '找不到这条设置');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(AppearancePage), findsOneWidget);
    expect(
      category(tester.element(field).l10n.settings_searchEmpty),
      findsOneWidget,
    );
    await tester.enterText(field, '自动');
    await tester.pumpAndSettle();
    expect(tester.getSemantics(first), isSemantics(isSelected: true));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets('手动滚离高亮行后继续按方向键，目标结果回到可视区域', (tester) async {
    await pump(tester, entry: true, density: FluxDensity.compact);
    tester.view.physicalSize = const Size(800, 600);
    await openShortcut(tester);
    final field = find.descendant(
      of: master,
      matching: find.byType(FluxTextField),
    );
    await tester.enterText(field, '的');
    await tester.pumpAndSettle();
    final list = find.descendant(of: master, matching: find.byType(ListView));
    final rows = find.descendant(of: list, matching: find.byType(FluxListRow));
    final title = (tester.widget<FluxListRow>(rows.at(1)).title as Text).data!;
    final second = category(title);
    await tester.drag(list, const Offset(0, -1600));
    await tester.pumpAndSettle();
    expect(second, findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(second.hitTestable(), findsOneWidget);
    expect(tester.getSemantics(second), isSemantics(isSelected: true));
    expect(
      tester.widget<FluxTextField>(field).focusNode!.hasPrimaryFocus,
      isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets('桌面分类只显示一条顶栏，底栏和快捷键的恢复操作始终在栏内', (tester) async {
    await pump(tester, entry: true);
    await openShortcut(tester);
    final settings = find.byType(SettingsPage);
    final l10n = tester.element(settings).l10n;
    for (final (name, title) in [
      (l10n.bottomNav_title, l10n.bottomNav_editorRestoreDefault),
      (l10n.settings_shortcuts, l10n.shortcuts_resetAll),
    ]) {
      final action = find.text(title);
      await tester.tap(category(name));
      await tester.pumpAndSettle();
      expectDialogClose(tester);
      expect(
        find.descendant(of: settings, matching: find.byType(FluxPageBar)),
        findsNothing,
      );
      expect(find.byType(FluxAppBar), findsOneWidget);
      expect(
        find.descendant(of: find.byType(FluxAppBar), matching: action),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byType(FluxAppBar), matching: find.text(name)),
        findsOneWidget,
      );
      final position = tester.getRect(action);
      final list = find.descendant(
        of: find.byType(Navigator).last,
        matching: find.byType(ListView),
      );
      await tester.drag(list.first, const Offset(0, -210));
      await tester.pumpAndSettle();
      expect(tester.getRect(action), position);
      expect(action.hitTestable(), findsOneWidget);
      await tester.tap(action);
      await tester.pumpAndSettle();
      final dialog = find.byType(FluxAlertDialog);
      expect(
        find.descendant(of: dialog, matching: find.text(title)),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(of: dialog, matching: find.text(l10n.common_cancel)),
      );
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(action.hitTestable(), findsOneWidget);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets('搜索直达外观分区时顶栏能退回外观首页', (tester) async {
    await pump(tester, entry: true);
    await openShortcut(tester);
    final l10n = tester.element(find.byType(SettingsPage)).l10n;
    final search = find.descendant(
      of: master,
      matching: find.byType(FluxTextField),
    );
    await tester.enterText(search, l10n.appearance_customBackground);
    await tester.pumpAndSettle();
    final result = find.descendant(
      of: find.descendant(of: master, matching: find.byType(FluxListRow)),
      matching: find.text(l10n.appearance_customBackground),
    );
    await tester.tap(result);
    await tester.pumpAndSettle();
    final bar = find.byType(FluxAppBar);
    expect(
      find.descendant(
        of: bar,
        matching: find.text(l10n.appearance_backgroundEffects),
      ),
      findsOneWidget,
    );
    final section = find.byType(AppearanceSectionPage);
    final list = find
        .descendant(of: section, matching: find.byType(ListView))
        .first;
    expect(tester.getSize(list).width, tester.getSize(section).width);
    await tester.tap(find.byType(AppBackButton));
    await tester.pumpAndSettle();
    expect(find.byType(AppearancePage), findsOneWidget);
    expect(find.byType(AppBackButton), findsNothing);
    expectDialogClose(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets('手机诊断搜索保留页签，清空只重置过滤，右侧关闭退出搜索', (tester) async {
    await pump(tester, width: 390, desktop: false);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.display.devicePixelRatio = 1;
    tester.view.display.size = tester.view.physicalSize;
    addTearDown(tester.view.display.reset);
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    final nav = Navigator.of(tester.element(find.byType(SettingsPage)));
    final changes = <String>[];
    nav.push(
      InteractionPageRoute<void>(
        builder: (context) => FluxScaffold(
          appBar: SettingsPresentation.searchBar(
            context,
            controller: controller,
            hint: context.l10n.appLogs_search,
            onChanged: () => changes.add(controller.text),
            onBack: () => nav.pop(),
            bottom: const PreferredSize(
              preferredSize: Size.fromHeight(40),
              child: Text('连接记录'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byType(FluxSearchBar);
    final l10n = tester.element(field).l10n;
    final close = find.byTooltip(l10n.common_close);
    expect(tester.getRect(field).right, lessThan(tester.getRect(close).left));
    expect(
      tester.getRect(find.text('连接记录')).top,
      greaterThan(tester.getRect(field).bottom),
    );
    await tester.enterText(field, 'dns');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(l10n.common_clear));
    await tester.pumpAndSettle();
    expect(changes, ['dns', '']);
    expect(find.byType(BackdropFilter), findsNothing);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.text('连接记录'), findsNothing);
    expect(find.byType(SettingsPage), findsOneWidget);
  });

  testWidgets('页内搜索清除和返回不影响设置窗及侧栏搜索', (tester) async {
    await pump(tester, entry: true);
    await openShortcut(tester);
    final nav = Navigator.of(tester.element(find.byType(AppearancePage)));
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    final l10n = tester.element(find.byType(SettingsPage)).l10n;
    var searching = true;
    nav.push(
      InteractionPageRoute<void>(
        builder: (context) => StatefulBuilder(
          builder: (context, update) => FluxScaffold(
            appBar: searching
                ? SettingsPresentation.searchBar(
                    context,
                    controller: controller,
                    hint: l10n.appLogs_search,
                    onChanged: () => update(() {}),
                    onBack: () => update(() => searching = false),
                  )
                : SettingsPresentation.appBar(
                    context,
                    title: l10n.appLogs_title,
                  ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final input = find.descendant(
      of: find.byType(FluxAppBar),
      matching: find.byType(FluxTextField),
    );
    await tester.enterText(input, 'linux.do');
    await tester.pumpAndSettle();
    expectDialogClose(tester);
    await tester.tap(find.byTooltip(l10n.common_clear));
    await tester.pumpAndSettle();
    expect(controller.text, isEmpty);
    expect(input, findsOneWidget);
    await tester.tap(find.byType(AppBackButton));
    await tester.pumpAndSettle();
    expect(find.text(l10n.appLogs_title), findsOneWidget);
    await tester.tap(find.byType(AppBackButton));
    await tester.pumpAndSettle();
    expect(find.byType(AppearancePage), findsOneWidget);
    expectDialogClose(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  for (final direct in [true, false]) {
    testWidgets('桌面${direct ? '直达' : '逐级打开'}日志，Esc 退出搜索，右上角始终关闭整窗', (
      tester,
    ) async {
      await pump(tester, entry: true, rootKey: navigatorKey);
      final origin = tester.element(find.text('打开设置'));
      final l10n = origin.l10n;
      final logs = AppLogsPage(
        readEntries: ({pluginId}) async => [
          {'message': '保留的日志', 'level': 'info', 'type': 'lifecycle'},
        ],
      );
      await openShortcut(tester);
      final detail = Navigator.of(tester.element(find.byType(AppearancePage)));
      final route = InteractionPageRoute<void>(builder: (_) => logs);
      if (direct) {
        // 直达时日志本身就是内栏首路由，返回由窗口层分发。
        detail.pushReplacement(route);
      } else {
        detail.push(route);
      }
      await tester.pumpAndSettle();
      final sidebar = find.descendant(
        of: master,
        matching: find.byType(FluxTextField),
      );
      await tester.enterText(sidebar, '网络');
      await tester.pumpAndSettle();
      final search = find.byTooltip(l10n.appLogs_search);
      final close = find.byType(SettingsPanelCloseButton);
      final input = find.descendant(
        of: find.byType(AppLogsPage),
        matching: find.byType(FluxTextField),
      );
      await tester.tap(search, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      await tester.enterText(input, '没有匹配的内容');
      await tester.pumpAndSettle();
      expect(find.text('保留的日志'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(input, findsNothing);
      expect(search, findsOneWidget);
      expect(find.text('保留的日志'), findsOneWidget);
      expect(tester.widget<FluxTextField>(sidebar).controller!.text, '网络');

      await tester.tap(search, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(input, findsOneWidget);
      await tester.tap(close, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsNothing);
    });
  }

  testWidgets('关闭按钮和遮罩均保护编辑草稿，Esc 优先退出右侧子页', (tester) async {
    await pump(tester, entry: true);
    await openShortcut(tester);
    final settings = find.byType(SettingsPage);
    final closeButton = find.byTooltip(
      ControlLocalizations.of(tester.element(settings)).closeButtonTooltip,
    );
    final nav = Navigator.of(tester.element(find.byType(AppearancePage)));
    var checks = 0;
    var saves = 0;
    nav.push(
      InteractionPageRoute<void>(
        builder: (_) => SettingsDetailGuard(
          onWillLeave: () async {
            checks++;
            return false;
          },
          child: FluxScaffold(
            appBar: FluxPageBar(
              title: const Text('编辑'),
              actions: [
                FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: () => saves++,
                  child: const Text('保存'),
                ),
              ],
            ),
            body: const Text('编辑内容'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expectDialogClose(tester);
    expect(find.byType(AppBackButton).hitTestable(), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(saves, 1);
    expect(checks, 0);
    await tester.tap(closeButton.first);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 380));
    await tester.pumpAndSettle();
    expect(checks, 2);
    expect(find.text('编辑内容'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('编辑内容'), findsNothing);
    expect(settings, findsOneWidget);
    await tester.tap(closeButton.first);
    await tester.pumpAndSettle();
    expect(settings, findsNothing);
  });

  testWidgets('触控平板沿用整页导航，宽时双栏，窄时单栏', (tester) async {
    await pump(tester, entry: true, desktop: false);
    await tester.tap(find.text('打开设置'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byType(FluxDialog), findsNothing);
    expect(tester.getSize(master).width, 380);
    expect(find.byType(DraggableDivider), findsNothing);
    tester.view.physicalSize = narrow;
    await tester.pumpAndSettle();
    expect(find.byType(MasterDetailLayout), findsNothing);
    expect(find.text('阅读'), findsOneWidget);
  });

  testWidgets('触控设置按文字高度交接标题，跨阈值后停手仍能对焦，松手就近吸附', (tester) async {
    await pump(
      tester,
      width: 390,
      desktop: false,
      barBackground: FluxBarBackground.blur,
    );
    tester.view.physicalSize = const Size(390, 960);
    await tester.pumpAndSettle();
    final t = tester.element(find.byType(FluxSearchBar)).l10n;
    final titles = find.text(t.settings_pathRoot);
    final small = find.descendant(
      of: find.byType(FluxPageBar),
      matching: titles,
    );
    final large = find.descendant(
      of: find.byType(CustomScrollView),
      matching: titles,
    );
    final height = tester.getSize(large).height;
    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    final extent = scroll.position.maxScrollExtent;
    double opacity(Finder text) => tester
        .element(text)
        .findAncestorWidgetOfExactType<FadeTransition>()!
        .opacity
        .value;
    bool blurred(Finder text) => tester
        .element(text)
        .findAncestorWidgetOfExactType<ImageFiltered>()!
        .enabled;
    final drag = scroll.position.drag(DragStartDetails(), () {});
    Future<void> move(double y) async {
      final dy = scroll.offset - y;
      drag.update(
        DragUpdateDetails(
          globalPosition: Offset(150, 400 - y),
          delta: Offset(0, dy),
          primaryDelta: dy,
        ),
      );
      await tester.pump();
    }

    await move(height / 6);
    expect(opacity(large), closeTo(.5, .01));
    expect(blurred(large), isTrue);
    expect(opacity(small), 0);
    await move(height / 3 + 1);
    expect(opacity(large), 0);
    expect(blurred(large), isFalse);
    await tester.pump(const Duration(milliseconds: 60));
    expect(opacity(small), inExclusiveRange(0, 1));
    expect(blurred(small), isTrue);
    final entering = tester.getCenter(small).dy;
    await tester.pumpAndSettle();
    expect(opacity(small), 1);
    expect(blurred(small), isFalse);
    expect(tester.getCenter(small).dy, lessThan(entering));
    drag.end(DragEndDetails(primaryVelocity: 0));
    await tester.pumpAndSettle();
    expect(scroll.offset, 0);
    expect(opacity(small), 0);
    expect(opacity(large), 1);
    scroll.jumpTo(extent * .6);
    await tester.pumpAndSettle();
    expect(scroll.offset, extent);
    expect(opacity(small), 1);
  });

  for (final mode in [FluxBarBackground.blur, FluxBarBackground.solid]) {
    testWidgets('触控设置短目录只收起大标题，搜索框始终留在正文 · ${mode.name}', (tester) async {
      await pump(tester, width: 390, desktop: false, barBackground: mode);
      tester.view.physicalSize = const Size(390, 900);
      tester.view.padding = const FakeViewPadding(top: 32, bottom: 24);
      await tester.pumpAndSettle();

      final field = find.byType(FluxSearchBar);
      final t = tester.element(field).l10n;
      final action = find.byTooltip(t.common_search).hitTestable();
      final bar = find.byType(FluxPageBar);
      double titleOpacity() {
        final title = find.descendant(
          of: bar,
          matching: find.text(t.settings_pathRoot),
        );
        final fade = tester
            .element(title)
            .findAncestorWidgetOfExactType<FadeTransition>();
        return fade!.opacity.value;
      }

      final first = find.byType(DirectoryRow).first;
      final top = tester.getBottomLeft(bar).dy;
      final start = tester.getRect(field);
      expect(titleOpacity(), 0);
      expect(action, findsNothing);
      expect(
        tester.getBottomLeft(find.byType(DirectoryRow).last).dy,
        lessThan(900),
      );
      await tester.drag(first, const Offset(0, -240));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(field).dy, lessThan(start.top));
      expect(tester.getTopLeft(field).dy, greaterThanOrEqualTo(top));
      expect(
        tester.getTopLeft(first).dy,
        greaterThan(tester.getBottomLeft(field).dy),
      );
      expect(titleOpacity(), 1);
      expect(tester.widget<FluxPageBar>(bar).scrolledUnder!.value, isFalse);
      expect(action, findsNothing);
      await tester.drag(find.byType(DirectoryRow).last, const Offset(0, 240));
      await tester.pumpAndSettle();
      expect(tester.getRect(field), start);
      expect(titleOpacity(), 0);
      expect(action, findsNothing);
    });
  }

  testWidgets('触控目录按用途分组，收起后能从顶栏回到同一搜索框', (tester) async {
    await pump(tester, width: 390, desktop: false);
    tester.view.physicalSize = const Size(390, 550);
    await tester.pumpAndSettle();
    final field = find.byType(FluxTextField);
    final node = tester.widget<FluxTextField>(field).focusNode!;
    final t = tester.element(field).l10n;
    final searchBar = find.byType(FluxSearchBar);
    final initial = tester.getRect(searchBar);
    final height = initial.height;
    expect(height, 44);
    expect(initial.left, 12);
    expect(initial.right, 378);
    await tester.tap(
      find.descendant(of: searchBar, matching: find.byType(AppIcon)),
    );
    await tester.pumpAndSettle();
    expect(node.hasPrimaryFocus, isTrue);
    final close = find.byTooltip(t.common_close).hitTestable();
    expect(close, findsOneWidget);
    expect(tester.getRect(searchBar).right, initial.right - 52);
    expect(tester.getRect(searchBar).center.dy, FluxPageBar.standardHeight / 2);
    expect(tester.getCenter(close).dy, tester.getCenter(searchBar).dy);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(tester.getRect(searchBar), initial);
    expect(node.hasFocus, isFalse);
    final rows = tester.widgetList<DirectoryRow>(find.byType(DirectoryRow));
    expect(rows.map((row) => row.title), contains(t.preferences_title));
    expect(rows.map((r) => r.role), [
      ...List.filled(4, DirectoryRole.personal),
      ...List.filled(2, DirectoryRole.connection),
      ...List.filled(2, DirectoryRole.management),
    ]);
    expect(
      tester.getCenter(field).dy,
      lessThan(tester.getTopLeft(find.text(t.appearance_title)).dy),
    );
    final section = find.widgetWithText(DirectoryRow, t.appearance_title);
    final glyph = tester
        .widgetList<AppIcon>(
          find.descendant(of: section, matching: find.byType(AppIcon)),
        )
        .first;
    expect(glyph.fill, 1);
    expect(glyph.size, 20);
    final searchButton = find.byTooltip(t.common_search).hitTestable();
    expect(searchButton, findsNothing);
    await tester.drag(find.text(t.appearance_reading), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(searchButton, findsOneWidget);
    await tester.tap(searchButton);
    await tester.pumpAndSettle();
    expect(node.hasPrimaryFocus, isTrue);
    expect(searchButton, findsNothing);
    await tester.enterText(field, 'DNS');
    await tester.pumpAndSettle();
    expect(tester.widget<FluxTextField>(field).focusNode, same(node));
    expect(tester.getSize(searchBar).height, height);
    expect(node.hasPrimaryFocus, isTrue);
    expect(find.text(t.settings_searchEmpty), findsNothing);
    await tester.tap(find.byTooltip(t.common_clear));
    await tester.pumpAndSettle();
    expect(tester.getSize(searchBar).height, height);
    expect(tester.widget<FluxTextField>(field).controller!.text, isEmpty);
    expect(node.hasPrimaryFocus, isTrue);
    expect(close, findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(close, findsNothing);
    expect(tester.getRect(searchBar), initial);
    expect(find.text(t.appearance_reading), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('触控设置修改关键词重置列表，键盘压缩后的空状态可滚动', (tester) async {
    await pump(tester, width: 390, desktop: false);
    tester.view.physicalSize = const Size(390, 340);
    await tester.pumpAndSettle();
    final field = find.byType(FluxTextField);
    final t = tester.element(field).l10n;
    await tester.enterText(field, '的');
    await tester.pumpAndSettle();
    final list = find.descendant(
      of: find.byType(SettingsPage),
      matching: find.byType(ListView),
    );
    final scroll = tester.widget<ListView>(list).controller!;
    await tester.drag(list, const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(0));
    await tester.enterText(field, 'DNS');
    await tester.pumpAndSettle();
    expect(scroll.offset, 0);
    tester.view.viewInsets = const FakeViewPadding(bottom: 168);
    addTearDown(tester.view.resetViewInsets);
    await tester.enterText(field, 'no_such_setting_1234');
    await tester.pumpAndSettle();
    expect(find.text(t.settings_searchEmpty), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('触控设置仅在结果滚入顶栏时采样，搜索框和关闭按钮共享高光', (tester) async {
    await pump(
      tester,
      width: 390,
      desktop: false,
      barBackground: FluxBarBackground.blur,
    );
    tester.view.physicalSize = const Size(390, 460);
    tester.view.padding = const FakeViewPadding(top: 28);
    await tester.pumpAndSettle();
    final editor = find.byType(EditableText);
    final field = find.byType(FluxSearchBar);
    final original = tester.element(editor);
    final t = original.l10n;
    final close = find.byTooltip(t.common_close);
    final blur = find.byType(BackdropFilter);
    double progress(Finder target) =>
        FluxBarSurface.edgeProgressOf(tester.element(target));
    await tester.tap(editor);
    await tester.pumpAndSettle();
    expect(blur, findsNothing);
    await tester.enterText(editor, '的');
    await tester.pumpAndSettle();
    final list = find.byType(ListView);
    final bar = tester.getRect(find.byType(FluxPageBar));
    final controller = tester.widget<ListView>(list).controller!;
    expect(tester.getTopLeft(list).dy, 0);
    expect(
      tester.getTopLeft(find.byType(DirectoryRow).first).dy,
      greaterThanOrEqualTo(bar.bottom),
    );
    expect(blur, findsNothing);
    expect(progress(field), 0);
    controller.jumpTo(120);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    expect(blur, findsOneWidget);
    expect(progress(field), greaterThan(0));
    expect(progress(close), progress(field));
    await tester.pumpAndSettle();
    expect(progress(field), 1);
    expect(tester.getRect(find.byType(FluxPageBar)), bar);
    expect(tester.element(editor), same(original));
    controller.jumpTo(0);
    await tester.pumpAndSettle();
    expect(blur, findsNothing);
    expect(progress(field), 0);
    controller.jumpTo(100);
    await tester.pumpAndSettle();
    await tester.enterText(editor, 'no_such_setting_1234');
    await tester.pumpAndSettle();
    expect(find.text(t.settings_searchEmpty), findsOneWidget);
    expect(blur, findsNothing);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(blur, findsNothing);
    expect(tester.element(editor), same(original));
  });

  testWidgets('触控设置搜索在原位收放，支持中途返回和减少动态', (tester) async {
    await pump(tester, width: 390, desktop: false);
    tester.view.physicalSize = const Size(390, 700);
    tester.view.padding = const FakeViewPadding(top: 32);
    await tester.pumpAndSettle();
    final search = find.byType(FluxSearchBar);
    final editor = find.byType(EditableText);
    final original = tester.element(editor);
    final start = tester.getRect(search);
    const end = Rect.fromLTWH(12, 38, 314, 44);
    expect(start.top, greaterThan(end.bottom));
    await tester.tap(editor);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    final moving = tester.getRect(search);
    expect(moving.top, greaterThan(end.top));
    expect(moving.top, lessThan(start.top));
    expect(moving.width, greaterThan(end.width));
    expect(moving.width, lessThan(start.width));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.getRect(search), start);
    expect(tester.element(editor), same(original));

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    await tester.tap(editor);
    await tester.pump();
    await tester.pump();
    expect(tester.getRect(search), end);
    await tester.enterText(editor, 'DNS');
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.getRect(search), start);
    expect(tester.element(editor), same(original));
    expect(tester.widget<EditableText>(editor).controller.text, isEmpty);
  });

  testWidgets('桌面设置分栏受宿主实际宽度约束，窄栏保持单页导航', (tester) async {
    await pump(tester, width: 560);
    expect(find.byType(MasterDetailLayout), findsNothing);
    await tester.tap(find.text('阅读设置'));
    await tester.pumpAndSettle();
    expect(find.byType(ReadingSettingsPage), findsOneWidget);
    expect(find.byType(SettingsPage), findsNothing);
    expect(pageSearch(tester), findsNothing);
  });

  testWidgets('桌面目录可用 Ctrl+F 直接聚焦，不影响原有的搜索快捷键', (tester) async {
    await pump(tester);
    final search = find.descendant(
      of: master,
      matching: find.byType(FluxTextField),
    );
    final node = tester.widget<FluxTextField>(search).focusNode!;
    expect(node.hasFocus, isFalse);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(node.hasPrimaryFocus, isTrue);
  });

  testWidgets('搜索动作聚焦设置，回车打开右栏并选中分类，Esc 先退右栏', (tester) async {
    await pump(tester);
    expect(tester.getSize(master).width, 240);
    await tester.sendKeyEvent(LogicalKeyboardKey.slash);
    await tester.pump();
    final search = find.descendant(
      of: master,
      matching: find.byType(FluxTextField),
    );
    expect(tester.widget<FluxTextField>(search).focusNode!.hasFocus, isTrue);
    await tester.enterText(search, 'Boost 弹幕');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ReadingSettingsPage>(find.byType(ReadingSettingsPage))
          .highlightId,
      'boostDanmaku',
    );
    expect(tester.widget<FluxTextField>(search).controller!.text, isEmpty);
    expect(pageSearch(tester), findsNothing);
    tester.view.physicalSize = narrow;
    await tester.pumpAndSettle();
    expect(pageSearch(tester), findsNothing);
    tester.view.physicalSize = wide;
    await tester.pumpAndSettle();
    expect(pageSearch(tester), findsNothing);
    expect(
      tester.getSemantics(category('阅读设置')),
      isSemantics(isSelected: true),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ReadingSettingsPage), findsNothing);
    expect(find.byType(SettingsPage), findsOneWidget);
  });

  testWidgets('宽窄切换保留内栏导航和草稿，切换分类前先询问当前详情', (tester) async {
    await pump(tester);
    await tester.tap(category('阅读设置'));
    await tester.pumpAndSettle();
    final navigator = Navigator.of(
      tester.element(find.byType(ReadingSettingsPage)),
    );
    var allow = false;
    var checks = 0;
    var backAttempts = 0;
    navigator.push(
      InteractionPageRoute<void>(
        builder: (_) => SettingsDetailGuard(
          onWillLeave: () async {
            checks++;
            return allow;
          },
          child: PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) backAttempts++;
            },
            child: const FluxScaffold(
              body: FluxTextField(key: ValueKey('draft')),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final draft = find.byKey(const ValueKey('draft'));
    await tester.enterText(draft, '未保存内容');
    for (final size in [narrow, wide]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(find.text('未保存内容'), findsOneWidget);
      expect(Navigator.of(tester.element(draft)), same(navigator));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(draft, findsOneWidget);
    }
    expect(backAttempts, 2);
    await tester.tap(category('阅读设置'));
    await tester.pumpAndSettle();
    expect(checks, 1);
    expect(draft, findsOneWidget);
    allow = true;
    await tester.tap(category('阅读设置'));
    await tester.pumpAndSettle();
    expect(checks, 2);
    expect(draft, findsNothing);
    expect(find.byType(ReadingSettingsPage), findsOneWidget);
  });
}
