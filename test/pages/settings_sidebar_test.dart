import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/appearance_page.dart';
import 'package:fluxdo/pages/reading_settings_page.dart';
import 'package:fluxdo/pages/settings_page.dart';
import 'package:fluxdo/providers/selected_topic_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/esc_fallback_observer.dart';
import 'package:fluxdo/widgets/keyboard_shortcut_handler.dart';
import 'package:fluxdo/widgets/layout/draggable_divider.dart';
import 'package:fluxdo/widgets/layout/master_detail_layout.dart';
import 'package:fluxdo/widgets/settings/settings_detail_guard.dart';
import 'package:fluxdo/widgets/settings/settings_presentation.dart';
import 'package:fluxdo/widgets/settings/settings_section_header.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const wide = Size(1280, 800);
  const narrow = Size(550, 800);
  final master = find.byKey(const ValueKey('master-pane'));
  Finder pageSearch(WidgetTester tester) => find.byTooltip(
    MaterialLocalizations.of(tester.element(find.byType(ReadingSettingsPage)))
        .searchFieldLabel,
  );
  void expectDialogClose(WidgetTester tester) {
    final settings = find.byType(SettingsPage);
    final close = find.byTooltip(
      MaterialLocalizations.of(tester.element(settings)).closeButtonTooltip,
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
      matching: find.byType(TextField),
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
    VisualDensity? density,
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
    final nav = GlobalKey<NavigatorState>();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: nav,
            theme: density == null ? null : ThemeData(visualDensity: density),
            navigatorObservers: [EscFallbackObserver()],
            locale: const Locale('zh'),
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: AppLocaleUtils.supportedLocales,
            builder: (context, child) => AppThemeBridge(
              child: KeyboardShortcutHandler(navigatorKey: nav, child: child!),
            ),
            home: entry
                ? Scaffold(
                    body: Builder(
                      builder: (context) => TextButton(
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
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.byType(AppearancePage), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AppearancePage),
        matching: find.byType(AppBar),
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
    final listStyle = find.byTooltip('设置列表样式');
    expect(listStyle, findsOneWidget);
    await tester.tap(listStyle);
    await tester.pumpAndSettle();
    await tester.tap(find.text('带说明'));
    await tester.pumpAndSettle();
    expect(tester.getCenter(settings), wide.center(Offset.zero));
    expect(tester.getSize(settings), const Size(980, 740));
    expectDialogClose(tester);
    expect(tester.getSize(master).width, 240);
    expect(find.byType(DraggableDivider), findsNothing);
    await openShortcut(tester);
    expect(find.byType(Dialog), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.slash);
    await tester.pumpAndSettle();
    final search = find.descendant(
      of: master,
      matching: find.byType(TextField),
    );
    expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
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
    expect(find.byType(Dialog), findsOneWidget);
    expect(settings, findsOneWidget);
    await tester.tapAt(const Offset(4, 290));
    await tester.pumpAndSettle();
    expect(settings, findsNothing);
  });

  testWidgets('桌面设置用中性分组标题，右栏滚动只改变下沿分隔线', (tester) async {
    await pump(tester, entry: true, density: VisualDensity.compact);
    await openShortcut(tester);
    final bar = find.byType(FluxAppBar);
    final theme = Theme.of(tester.element(bar));
    final header = find.byType(SettingsSectionHeader).first;
    final title = find.descendant(of: header, matching: find.byType(Text));
    final icon = find.descendant(of: header, matching: find.byType(AppIcon));
    expect(
      tester.widget<Text>(title).style!.color,
      theme.colorScheme.onSurface,
    );
    expect(
      tester.widget<AppIcon>(icon).color,
      theme.colorScheme.onSurfaceVariant,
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
        tester.widget<ColoredBox>(background).color,
        theme.scaffoldBackgroundColor,
      );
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
    await pump(tester, entry: true, density: VisualDensity.compact);
    await openShortcut(tester);
    final search = find.descendant(
      of: master,
      matching: find.byType(TextField),
    );
    final shell = find.ancestor(
      of: search,
      matching: find.byType(InputFieldShell),
    );
    final scheme = Theme.of(tester.element(search)).colorScheme;
    expect(
      tester.widget<InputFieldShell>(shell).color,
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
      find.descendant(of: search, matching: find.byType(IconButton)),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);
    checkAlignment();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets('目录搜索用方向键切换结果，保留输入焦点，回车进入当前项', (tester) async {
    await pump(tester, entry: true, density: VisualDensity.compact);
    await openShortcut(tester);
    final field = find.descendant(of: master, matching: find.byType(TextField));
    final input = tester.widget<TextField>(field);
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

  testWidgets('回车打开设置结果后可再次用搜索快捷键连续搜索', (tester) async {
    await pump(tester, entry: true, density: VisualDensity.compact);
    await openShortcut(tester);
    final field = find.descendant(of: master, matching: find.byType(TextField));
    for (final query in ['Boost 弹幕', '自动', 'Boost 弹幕']) {
      if (query == '自动') {
        // 保留当前弹窗和路由，模拟调试中热重载后继续搜索。
        tester.binding.buildOwner!.reassemble(tester.binding.rootElement!);
        await tester.pumpAndSettle();
      }
      final input = tester.widget<TextField>(field);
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
    final field = find.descendant(of: master, matching: find.byType(TextField));
    for (var i = 0; i < 2; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.slash);
      await tester.pumpAndSettle();
      expect(field.hitTestable(), findsOneWidget);
      expect(
        tester.widget<TextField>(field).focusNode!.hasPrimaryFocus,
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
    final field = find.descendant(of: master, matching: find.byType(TextField));
    final input = tester.widget<TextField>(field);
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
    await pump(tester, entry: true, density: VisualDensity.compact);
    tester.view.physicalSize = const Size(800, 600);
    await openShortcut(tester);
    final field = find.descendant(of: master, matching: find.byType(TextField));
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
    expect(tester.widget<TextField>(field).focusNode!.hasPrimaryFocus, isTrue);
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
        find.descendant(of: settings, matching: find.byType(AppBar)),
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
      final dialog = find.byType(AlertDialog);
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
      matching: find.byType(TextField),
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
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(AppearancePage), findsOneWidget);
    expect(find.byType(BackButton), findsNothing);
    expectDialogClose(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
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
          builder: (context, update) => Scaffold(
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
      matching: find.byType(TextField),
    );
    await tester.enterText(input, 'linux.do');
    await tester.pumpAndSettle();
    expectDialogClose(tester);
    await tester.tap(find.byTooltip(l10n.common_clear));
    await tester.pumpAndSettle();
    expect(controller.text, isEmpty);
    expect(input, findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text(l10n.appLogs_title), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(AppearancePage), findsOneWidget);
    expectDialogClose(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });

  testWidgets('关闭按钮和遮罩均保护编辑草稿，Esc 优先退出右侧子页', (tester) async {
    await pump(tester, entry: true);
    await openShortcut(tester);
    final settings = find.byType(SettingsPage);
    final closeButton = find.byTooltip(
      MaterialLocalizations.of(tester.element(settings)).closeButtonTooltip,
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
          child: Scaffold(
            appBar: AppBar(
              title: const Text('编辑'),
              actions: [
                TextButton(onPressed: () => saves++, child: const Text('保存')),
              ],
            ),
            body: const Text('编辑内容'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expectDialogClose(tester);
    expect(find.byType(BackButton).hitTestable(), findsOneWidget);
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
    expect(find.byType(Dialog), findsNothing);
    expect(tester.getSize(master).width, 380);
    expect(find.byType(DraggableDivider), findsNothing);
    tester.view.physicalSize = narrow;
    await tester.pumpAndSettle();
    expect(find.byType(MasterDetailLayout), findsNothing);
    expect(find.text('阅读设置'), findsOneWidget);
  });

  testWidgets('桌面设置分栏受宿主实际宽度约束，窄栏保持单页导航', (tester) async {
    await pump(tester, width: 560);
    expect(find.byType(MasterDetailLayout), findsNothing);
    await tester.tap(find.text('阅读设置'));
    await tester.pumpAndSettle();
    expect(find.byType(ReadingSettingsPage), findsOneWidget);
    expect(find.byType(SettingsPage), findsNothing);
    expect(pageSearch(tester), findsOneWidget);
  });

  testWidgets('搜索动作聚焦设置，回车打开右栏并选中分类，Esc 先退右栏', (tester) async {
    await pump(tester);
    expect(tester.getSize(master).width, 240);
    await tester.sendKeyEvent(LogicalKeyboardKey.slash);
    await tester.pump();
    final search = find.descendant(
      of: master,
      matching: find.byType(TextField),
    );
    expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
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
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);
    expect(pageSearch(tester), findsNothing);
    tester.view.physicalSize = narrow;
    await tester.pumpAndSettle();
    expect(pageSearch(tester), findsOneWidget);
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
            child: const Scaffold(body: TextField(key: ValueKey('draft'))),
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
