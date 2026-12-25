import 'package:app_icons/app_icons.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/reading_settings_page.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/settings_list_style_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/settings/settings_model.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/app_bottom_sheet.dart';
import 'package:fluxdo/widgets/settings/settings_group_page.dart';
import 'package:fluxdo/widgets/settings/settings_list_style.dart';
import 'package:fluxdo/widgets/settings/settings_tiles.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late SharedPreferences preferences;
  late ProviderContainer container;
  var changes = 0;

  setUp(() async {
    changes = 0;
    PlatformUtils.debugDesktopOverride = false;
    LocaleSettings.setLocale(AppLocale.zh);
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(preferences)],
    );
  });
  tearDown(() {
    container.dispose();
    PlatformUtils.debugDesktopOverride = null;
  });

  List<SettingsGroup> sample(BuildContext context) => [
    SettingsGroup(
      title: '内容',
      icon: AppIcons.tune,
      items: [
        SwitchModel(
          id: 'first',
          title: '自动播放',
          subtitle: '这是完整说明',
          compactSubtitle: '滚动时暂停',
          icon: AppIcons.motion,
          getValue: (_) => true,
          onChanged: (_, _) => changes++,
        ),
        SwitchModel(
          id: 'sensitive',
          title: '外部服务',
          subtitle: '第三方可以看到你的 IP',
          alwaysShowSubtitle: true,
          icon: AppIcons.privacy,
          getValue: (_) => false,
          onChanged: (_, _) => changes++,
        ),
        ActionModel(
          id: 'option',
          title: '入口',
          subtitle: '选择常用的位置',
          getDynamicSubtitle: (_) => '首页',
          icon: AppIcons.tune,
          onTap: (_, _) => changes++,
        ),
      ],
    ),
    for (var i = 0; i < 15; i++)
      SettingsGroup(
        title: '分组 $i',
        icon: AppIcons.tune,
        items: [
          SwitchModel(
            id: 'item$i',
            title: '功能 $i',
            subtitle: '开关说明 $i，开启后会在详情页显示更多的信息。',
            icon: AppIcons.tune,
            getValue: (_) => false,
            onChanged: (_, _) => changes++,
          ),
        ],
      ),
  ];

  Future<void> pumpPage(
    WidgetTester tester, {
    bool reading = false,
    double scale = 1,
    bool dark = false,
    double width = 360,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 760);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: AppLocaleUtils.supportedLocales,
            theme: dark ? ThemeData.dark() : ThemeData.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: reading
                ? const ReadingSettingsPage()
                : SettingsGroupPage(title: '偏好', groupsBuilder: sample),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String label) async {
    await tester.tap(find.byType(SettingsListStyleButton));
    await tester.pumpAndSettle();
    expect(find.text('长按设置项可查看详情'), findsOneWidget);
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  Rect helpBounds(WidgetTester tester, Finder body) => tester.getRect(
    find.ancestor(of: body, matching: find.byType(SingleChildScrollView)),
  );

  testWidgets('桌面操作行的说明贴近标题后的按钮，点击和长按位置一致', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    await pumpPage(tester, width: 1120);
    final row = find.byType(SettingsActionTile).first;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(row));
    await tester.pumpAndSettle();
    final info = find.descendant(of: row, matching: find.byType(IconButton));
    final anchor = tester.getRect(info);
    final body = find.text('选择常用的位置');
    for (final click in [true, false]) {
      if (click) {
        await tester.tap(info);
      } else {
        await tester.longPress(find.text('入口'));
      }
      await tester.pumpAndSettle();
      final panel = helpBounds(tester, body);
      expect(panel.left, anchor.left);
      expect(panel.top - anchor.bottom, inInclusiveRange(0, 8));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(body, findsNothing);
      expect(changes, 0);
    }
  });

  testWidgets('桌面说明原位打开，焦点和右键都能使用，退出不改开关', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    await pumpPage(tester, width: 1120);
    final row = find.byType(SettingsSwitchTile).first;
    final bounds = tester.getRect(row);
    expect(bounds.width, lessThanOrEqualTo(760));
    expect(bounds.height, 64);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    addTearDown(mouse.removePointer);
    await mouse.moveTo(bounds.center);
    await tester.pumpAndSettle();
    final info = find.descendant(
      of: row,
      matching: find.byTooltip(S.current.common_viewDetails),
    );
    expect(info.hitTestable(), findsOneWidget);
    final anchor = tester.getRect(
      find.descendant(of: row, matching: find.byType(IconButton)),
    );
    await tester.tap(info);
    await tester.pumpAndSettle();
    final body = find.text('这是完整说明');
    expect(body, findsOneWidget);
    final panel = helpBounds(tester, body);
    expect(panel.right, anchor.right);
    expect(panel.top - anchor.bottom, inInclusiveRange(0, 8));
    expect(tester.getRect(body).top, greaterThanOrEqualTo(bounds.bottom));
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text(S.current.common_gotIt), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(body, findsNothing);
    await tester.tap(
      find.text('自动播放'),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(body, findsOneWidget);
    expect(helpBounds(tester, body), panel);
    await tester.tapAt(tester.getCenter(find.text('外部服务')));
    await tester.pumpAndSettle();
    expect(body, findsNothing);
    expect(changes, 0);
    final focus = Focus.of(tester.element(find.text('自动播放')));
    focus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(body, findsOneWidget);
    expect(helpBounds(tester, body), panel);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(changes, 1);
  });

  testWidgets('桌面少量单选可用方向键提交，取消不提交，字号预览和搜索用居中窗', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    await pumpPage(tester, reading: true, width: 1040);
    final l = S.current;
    final later = find.text(l.readLater_entry);
    if (later.hitTestable().evaluate().isEmpty) {
      await tester.ensureVisible(later);
    }
    await tester.pumpAndSettle();
    final focus = Focus.of(tester.element(later));
    focus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text(l.readLater_homeFeed), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(container.read(preferencesProvider).readLaterInFeed, isFalse);
    expect(focus.hasFocus, isTrue);
    await tester.tap(later);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(container.read(preferencesProvider).readLaterInFeed, isTrue);
    await tester.drag(find.byType(ListView).first, const Offset(0, 820));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.reading_fontSample));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    await tester.tap(find.text(l.common_done));
    await tester.pumpAndSettle();
    await tester.tap(
      find
          .byWidgetPredicate(
            (w) => w is AppIcon && w.icon == AppIcons.magnifier,
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    await tester.enterText(find.byType(TextField), l.readLater_entry);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    expect(find.byType(Dialog), findsNothing);
    expect(later.hitTestable(), findsOneWidget);
  });

  testWidgets('禁止下滑退出的面板不显示拖柄，允许拖动时保留', (tester) async {
    await pumpPage(tester);
    for (final (style, canDrag, visible) in [
      (AppSheetStyle.edge, true, true),
      (AppSheetStyle.edge, false, false),
      (AppSheetStyle.card, true, false),
    ]) {
      final result = AppBottomSheet.show<void>(
        context: tester.element(find.byType(SettingsGroupPage)),
        style: style,
        enableDrag: canDrag,
        showDragHandle: true,
        title: '面板',
        builder: (_) => const Text('内容'),
      );
      await tester.pumpAndSettle();
      final sheet = find.byType(AppSheetScaffold);
      expect(tester.widget<AppSheetScaffold>(sheet).showDragHandle, visible);
      expect(
        tester.widget<BottomSheet>(find.byType(BottomSheet)).enableDrag,
        visible,
      );
      Navigator.of(tester.element(sheet)).pop();
      await tester.pumpAndSettle();
      await result;
    }
  });

  testWidgets('回复编辑器菜单按枚举保存，手机用底部面板，桌面原位选择', (tester) async {
    for (final desktop in [false, true]) {
      PlatformUtils.debugDesktopOverride = desktop;
      await pumpPage(tester, reading: true, width: desktop ? 1040 : 375);
      final l = S.current;
      final entry = find.text(l.reading_replyComposerMode);
      await tester.scrollUntilVisible(
        entry,
        220,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), desktop ? findsNothing : findsOneWidget);
      final label = desktop
          ? l.reading_replyComposerModeQuick
          : l.reading_replyComposerModeFull;
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).replyComposerMode,
        desktop ? ReplyComposerMode.quick : ReplyComposerMode.full,
      );
      expect(find.text(label), findsOneWidget);
    }
  });

  testWidgets('精简保留提示、隐私与当前值，选择带说明后跨页面和容器恢复', (tester) async {
    await pumpPage(tester);
    expect(find.text('这是完整说明'), findsNothing);
    expect(find.text('滚动时暂停'), findsOneWidget);
    expect(find.text('第三方可以看到你的 IP'), findsOneWidget);
    expect(find.text('选择常用的位置'), findsNothing);
    expect(find.text('首页'), findsOneWidget);
    expect(find.text('长按设置项可查看详情'), findsNothing);
    await choose(tester, '带说明');
    expect(find.text('这是完整说明'), findsOneWidget);
    expect(find.text('选择常用的位置'), findsOneWidget);
    expect(find.text('首页'), findsOneWidget);
    expect(find.text('滚动时暂停'), findsNothing);
    final fresh = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(preferences)],
    );
    addTearDown(fresh.dispose);
    expect(fresh.read(settingsDescriptionsProvider), isTrue);
    await pumpPage(tester, reading: true);
    expect(find.text(S.current.appearance_panguSpacingDesc), findsOneWidget);
    await choose(tester, '精简');
    expect(find.text(S.current.appearance_panguSpacingDesc), findsNothing);
    expect(find.text(S.current.reading_svgPauseHint), findsOneWidget);
    expect(container.read(settingsDescriptionsProvider), isFalse);
  });

  testWidgets('长按和右键查看单项详情不触发开关或跳转，普通点击仍有效', (tester) async {
    await pumpPage(tester);
    await tester.longPress(find.text('自动播放'));
    await tester.pumpAndSettle();
    expect(find.text('这是完整说明'), findsOneWidget);
    await tester.tap(find.text(S.current.common_gotIt));
    await tester.pumpAndSettle();
    expect(find.text('这是完整说明'), findsNothing);
    final tile = tester.getRect(find.byType(SettingsSwitchTile).first);
    await tester.longPressAt(Offset(tile.right - 42, tile.center.dy));
    await tester.pumpAndSettle();
    expect(find.text('这是完整说明'), findsOneWidget);
    await tester.tap(find.text(S.current.common_gotIt));
    await tester.pumpAndSettle();
    await tester.tap(
      find.text('入口'),
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('选择常用的位置'), findsOneWidget);
    await tester.tap(find.text(S.current.common_gotIt));
    await tester.pumpAndSettle();
    expect(container.read(settingsDescriptionsProvider), isFalse);
    expect(changes, 0);
    await tester.tap(find.text('自动播放'));
    await tester.tap(find.text('入口'));
    expect(changes, 2);
  });

  testWidgets('桌面页内搜索跟随键盘滚动，停在末项，提交当前结果', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    await pumpPage(tester, width: 800);
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is AppIcon && w.icon == AppIcons.magnifier,
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    final dialog = find.byType(Dialog);
    final input = tester.widget<TextField>(field);
    void check(int index) {
      final row = find.descendant(of: dialog, matching: find.text('功能 $index'));
      expect(row.hitTestable(), findsOneWidget);
      expect(
        tester
            .widget<ListTile>(
              find.ancestor(of: row, matching: find.byType(ListTile)),
            )
            .selected,
        isTrue,
      );
      expect(input.focusNode!.hasPrimaryFocus, isTrue);
    }

    await tester.enterText(field, '功能');
    await tester.pumpAndSettle();
    check(0);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowDown);
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    check(14);
    await tester.enterText(field, '开关说明');
    await tester.pumpAndSettle();
    check(0);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    check(1);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    expect(dialog, findsNothing);
    expect(find.text('功能 1').hitTestable(), findsOneWidget);
    expect(changes, 0);
  });

  testWidgets('在收起的说明中搜索，定位到屏幕外分组，再切换样式保留可见项', (tester) async {
    await pumpPage(tester);
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is AppIcon && w.icon == AppIcons.magnifier,
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '开关说明 10');
    await tester.pumpAndSettle();
    await tester.tap(find.text('功能 10'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('功能 10').hitTestable(), findsOneWidget);
    final visible = find.byType(SettingsSwitchTile).hitTestable().first;
    final title = tester.widget<SettingsSwitchTile>(visible).title;
    await choose(tester, '带说明');
    expect(find.text(title).hitTestable(), findsOneWidget);
    expect(changes, 0);
  });

  testWidgets('桌面菜单只提示右键入口，放大文字后仍可选中样式', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    await pumpPage(tester, scale: 1.6);
    await tester.tap(find.byType(SettingsListStyleButton));
    await tester.pumpAndSettle();
    expect(find.text('右键点击设置项可查看详情'), findsOneWidget);
    expect(find.text('长按设置项可查看详情'), findsNothing);
    await tester.tap(find.text('带说明'));
    await tester.pumpAndSettle();
    expect(container.read(settingsDescriptionsProvider), isTrue);
    expect(find.text('右键点击设置项可查看详情'), findsNothing);
  });

  testWidgets('阅读页的字号卡片、正文预览与偏好同步，长按可查看排版示例', (tester) async {
    await pumpPage(tester, reading: true);
    final l10n = S.current;
    final pageTheme = Theme.of(
      tester.element(find.byType(ReadingSettingsPage)),
    );
    expect(Theme.of(tester.element(find.byType(SettingsGroupPage))), pageTheme);
    final slider = find.byType(Slider);
    expect(SliderTheme.of(tester.element(slider)), pageTheme.sliderTheme);
    final bounds = tester.getRect(slider);
    expect(tester.widget<Slider>(slider).padding, EdgeInsets.zero);
    expect(
      bounds.left,
      tester.getTopLeft(find.text(l10n.appearance_contentFontSize)).dx,
    );
    expect(bounds.right, tester.getTopRight(find.text('100%')).dx);
    expect(bounds.height, greaterThanOrEqualTo(kMinInteractiveDimension));
    await tester.tapAt(bounds.centerLeft + const Offset(1, 0));
    await tester.pumpAndSettle();
    expect(
      container.read(preferencesProvider).contentFontScale,
      closeTo(.8, .001),
    );
    await tester.tapAt(bounds.centerRight - const Offset(1, 0));
    await tester.pumpAndSettle();
    expect(
      container.read(preferencesProvider).contentFontScale,
      closeTo(1.4, .001),
    );
    await tester.tap(find.text(l10n.reading_fontSample));
    await tester.pumpAndSettle();
    final preview = find.text(l10n.reading_fontPreviewText);
    expect(SliderTheme.of(tester.element(slider.last)), pageTheme.sliderTheme);
    expect(tester.widget<Slider>(slider.last).padding, isNull);
    final enlarged = tester.widget<Text>(preview).style!.fontSize!;
    await tester.tap(find.text(l10n.common_restoreDefault));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(preview).style!.fontSize!,
      closeTo(enlarged / 1.4, .01),
    );
    await tester.tap(find.text(l10n.common_done));
    await tester.pumpAndSettle();
    expect(preview, findsNothing);
    expect(find.text('100%'), findsOneWidget);

    final original = container.read(preferencesProvider).displayPanguSpacing;
    await tester.longPress(find.text(l10n.appearance_panguSpacing));
    await tester.pumpAndSettle();
    expect(find.text(l10n.reading_spacingExampleTitle), findsOneWidget);
    expect(find.text(l10n.reading_spacingExample), findsOneWidget);
    expect(find.text(l10n.reading_spacingNote), findsOneWidget);
    expect(container.read(preferencesProvider).displayPanguSpacing, original);
    await tester.tap(find.text(l10n.common_gotIt));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.appearance_panguSpacing));
    await tester.pumpAndSettle();
    expect(container.read(preferencesProvider).displayPanguSpacing, !original);
  });

  testWidgets('阅读设置窄屏大字下可以打开字号预览和列表样式菜单', (tester) async {
    await pumpPage(tester, reading: true, scale: 1.4, dark: true);
    tester.view.physicalSize = const Size(320, 620);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Aa'));
    await tester.pumpAndSettle();
    expect(find.text(S.current.reading_fontPreviewText), findsOneWidget);
    await tester.tap(find.text(S.current.common_restoreDefault));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.text(S.current.reading_fontPreviewText)))
        .pop();
    await tester.pumpAndSettle();
    await choose(tester, '带说明');
    expect(tester.takeException(), isNull);
  });
}
