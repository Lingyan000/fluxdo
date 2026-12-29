import 'package:ai_model_manager/ai_model_manager.dart' show AiL10n;
import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/ocr_engine_preference.dart';
import 'package:fluxdo/models/translation_engine.dart';
import 'package:fluxdo/navigation/nav_action_bus.dart';
import 'package:fluxdo/pages/reading_settings_page.dart';
import 'package:fluxdo/providers/locale_provider.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/sticker_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/settings/definitions/appearance_defs.dart';
import 'package:fluxdo/settings/definitions/bottom_nav_defs.dart';
import 'package:fluxdo/settings/definitions/language_setting.dart';
import 'package:fluxdo/settings/definitions/preferences_defs.dart';
import 'package:fluxdo/settings/settings_model.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/app_bottom_sheet.dart';
import 'package:fluxdo/widgets/settings/settings_group_page.dart';
import 'package:fluxdo/widgets/settings/settings_section_header.dart';
import 'package:fluxdo/widgets/settings/settings_tiles.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const longDescription =
      '播放动画时，滑动页面会暂停动画。\n'
      '停止滑动后自动恢复播放。\n'
      '进入后台时也会暂停。';
  late ProviderContainer container;
  var changes = 0;

  setUp(() async {
    changes = 0;
    PlatformUtils.debugDesktopOverride = false;
    LocaleSettings.setLocale(AppLocale.zh);
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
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
          subtitle: longDescription,
          compactSubtitle: '滚动时暂停',
          icon: AppIcons.motion,
          getValue: (_) => true,
          onChanged: (_, _) => changes++,
        ),
        SwitchModel(
          id: 'sensitive',
          title: '外部服务',
          subtitle: '第三方可以看到你的 IP\n请仔细确认\n再开启此项',
          descriptionMode: SettingsDescriptionMode.always,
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
    List<SettingsGroup> Function(BuildContext)? groupsBuilder,
    double scale = 1,
    bool dark = false,
    double width = 360,
    String? highlightId,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 760);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            theme: FluxThemeData.standard(
              brightness: dark ? Brightness.dark : Brightness.light,
              platform: PlatformUtils.isDesktop
                  ? TargetPlatform.windows
                  : TargetPlatform.android,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: reading
                ? const ReadingSettingsPage()
                : SettingsGroupPage(
                    title: '偏好',
                    highlightId: highlightId,
                    groupsBuilder: groupsBuilder ?? sample,
                  ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('组标题与行首对齐，省略已显示的名称，但保留自定义组和操作', (tester) async {
    ActionModel action(String label) => ActionModel(
      id: label,
      title: label,
      icon: AppIcons.tune,
      onTap: (_, _) {},
    );
    await pumpPage(
      tester,
      groupsBuilder: (context) => [
        SettingsGroup(
          title: '偏好',
          icon: AppIcons.tune,
          items: [action('用户选项')],
        ),
        SettingsGroup(
          title: '清理',
          icon: AppIcons.tune,
          items: [
            PlatformConditionalModel(
              condition: () => true,
              inner: action('清理'),
            ),
            PlatformConditionalModel(
              condition: () => false,
              inner: action('隐藏项'),
            ),
          ],
          footnote: '整组说明',
        ),
        SettingsGroup(
          title: '预览',
          icon: AppIcons.tune,
          items: [
            CustomModel(
              id: 'preview',
              title: '预览',
              builder: (_, _) => const Text('内容示意'),
            ),
          ],
        ),
        SettingsGroup(
          title: '管理',
          icon: AppIcons.tune,
          trailing: const Text('帮助'),
          items: [action('管理')],
        ),
      ],
    );
    expect(find.byType(SettingsSectionHeader), findsNWidgets(2));
    expect(find.text('清理'), findsOneWidget);
    expect(find.text('隐藏项'), findsNothing);
    expect(find.text('管理'), findsNWidgets(2));
    expect(find.text('帮助'), findsOneWidget);
    expect(find.byType(SettingsSectionNote), findsOneWidget);
    for (final name in ['用户选项', '清理', '整组说明', '预览']) {
      expect(tester.getTopLeft(find.text(name)).dx, 28, reason: name);
    }
    expect(
      tester.getTopLeft(find.text('整组说明')).dy,
      greaterThan(tester.getBottomLeft(find.text('清理')).dy),
    );
  });

  testWidgets('窄屏大字号组操作可换行且只触发一次', (tester) async {
    await pumpPage(
      tester,
      width: 320,
      scale: 1.8,
      groupsBuilder: (_) => [
        SettingsGroup(
          title: '允许使用的服务器',
          icon: AppIcons.tune,
          trailing: FluxButton(
            onPressed: () => changes++,
            child: const Text('批量测速'),
          ),
          items: [
            CustomModel(
              id: 'server',
              title: '列表',
              builder: (_, _) => const Text('条目'),
            ),
          ],
        ),
      ],
    );
    final button = find.text('批量测速');
    expect(
      tester.getTopLeft(button).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.text('允许使用的服务器')).dy),
    );
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(changes, 1);
    expect(tester.takeException(), isNull);
  });

  Finder helpFor(Finder row) =>
      find.descendant(of: row, matching: find.byType(FluxIconButton));

  testWidgets('桌面说明按钮始终显示，点击或回车打开，Esc 退回原按钮', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    await pumpPage(tester, width: 1120);
    final row = find.byType(SettingsSwitchTile).first;
    final info = helpFor(row);
    expect(info.hitTestable(), findsOneWidget);
    expect(tester.getSize(row).width, lessThanOrEqualTo(760));
    final anchor = tester.getRect(info);
    final body = find.text(longDescription);
    for (final keyboard in [false, true]) {
      final focus = Focus.of(tester.element(find.text('自动播放')));
      if (keyboard) {
        focus.requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        await tester.tap(info, kind: PointerDeviceKind.mouse);
      }
      await tester.pumpAndSettle();
      expect(body, findsOneWidget);
      final panel = tester.getRect(
        find.ancestor(of: body, matching: find.byType(SingleChildScrollView)),
      );
      expect(panel.left, anchor.left);
      expect(panel.top - anchor.bottom, inInclusiveRange(0, 8));
      expect(find.byType(FluxBottomSheet), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(body, findsNothing);
      expect(changes, 0);
      if (keyboard) {
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();
        expect(body, findsOneWidget);
        await tester.tapAt(tester.getCenter(row));
        await tester.pumpAndSettle();
        expect(body, findsNothing);
        expect(changes, 0);
      }
    }
    await tester.tap(find.text('自动播放'));
    expect(changes, 1);
  });

  testWidgets('桌面少量单选可用方向键提交，取消不提交，字号预览用居中窗', (tester) async {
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
    expect(find.byType(FluxBottomSheet), findsNothing);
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
    expect(find.byType(FluxDialog), findsOneWidget);
    expect(find.byType(FluxBottomSheet), findsNothing);
    final previewSlider = find.byType(FluxSlider).last;
    expect(tester.getSize(previewSlider).height, FluxSpacing.touchTarget);
    expect(
      tester.getSemantics(previewSlider),
      isSemantics(label: l.reader_fontSize),
    );
    await tester.tap(find.text(l.common_done));
    await tester.pumpAndSettle();
    expect(find.byType(FluxDialog), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) => w is AppIcon && w.icon == AppIcons.magnifier,
      ),
      findsNothing,
    );
  });

  void checkChoice<T extends Enum>(
    String id,
    List<SettingsGroup> Function(BuildContext) build,
    List<T> values,
    T Function(AppPreferences) read, {
    bool conditional = false,
    bool descriptions = false,
  }) {
    testWidgets('单选 $id 保留选项、搜索和偏好回写', (tester) async {
      final back = PredictiveBackCoordinator.instance;
      final enabled = back.enabled;
      addTearDown(() => back.enabled = enabled);
      late ChoiceModel<T> model;
      await pumpPage(
        tester,
        groupsBuilder: (context) {
          final item = build(context)
              .expand((group) => group.items)
              .singleWhere((item) => item.id == id);
          expect(item is PlatformConditionalModel, conditional);
          // 保留平台限制的断言，单独挂载选项以在桌面验证移动平台偏好。
          final inner = item is PlatformConditionalModel ? item.inner : item;
          model = inner as ChoiceModel<T>;
          expect(model.options.keys, orderedEquals(values));
          expect(
            model.optionHelp.keys,
            descriptions ? orderedEquals(values) : isEmpty,
          );
          for (final term in [
            ...model.options.values,
            ...model.optionHelp.values,
          ]) {
            expect(item.matchesQuery(term), isTrue);
          }
          return [
            SettingsGroup(title: '选项', icon: AppIcons.tune, items: [model]),
          ];
        },
      );
      final before = read(container.read(preferencesProvider));
      final next = values.firstWhere((value) => value != before);
      final label = find.text(model.options[next]!);
      expect(find.text(model.options[before]!), findsOneWidget);
      if (descriptions) {
        await tester.tap(helpFor(find.byType(SettingsActionTile)));
        await tester.pumpAndSettle();
        expect(find.byType(FluxMenuPanel), findsNothing);
        for (final note in model.optionHelp.values) {
          expect(find.text(note), findsOneWidget);
        }
        Navigator.of(tester.element(find.text(model.optionHelp[next]!))).pop();
        await tester.pumpAndSettle();
        expect(read(container.read(preferencesProvider)), before);
      }
      await tester.tap(find.text(model.title));
      await tester.pumpAndSettle();
      for (final note in model.optionHelp.values) {
        expect(find.text(note), findsNothing);
      }
      await tester.ensureVisible(label);
      await tester.pumpAndSettle();
      await tester.tap(label);
      await tester.pumpAndSettle();
      expect(read(container.read(preferencesProvider)), next);
      expect(find.byType(FluxMenuPanel), findsNothing);
      expect(label, findsOneWidget);
    });
  }

  checkChoice(
    'bottomSingleTapAction',
    buildBottomNavGroups,
    NavTapAction.values,
    (p) => p.bottomSingleTapAction,
  );
  checkChoice(
    'bottomDoubleTapAction',
    buildBottomNavGroups,
    NavTapAction.values,
    (p) => p.bottomDoubleTapAction,
  );
  checkChoice(
    'pageTransition',
    buildAppearanceSearchGroups,
    PageTransitionStyle.values,
    (p) => p.pageTransitionStyle,
    descriptions: true,
  );
  checkChoice(
    'predictiveBackMode',
    buildAppearanceSearchGroups,
    PredictiveBackMode.values,
    (p) => p.predictiveBackMode,
    conditional: true,
    descriptions: true,
  );
  checkChoice(
    'ocrEngine',
    buildPreferencesGroups,
    OcrEnginePreference.values,
    (p) => p.ocrEngine,
    conditional: true,
    descriptions: true,
  );
  checkChoice(
    'translationEngine',
    buildPreferencesGroups,
    TranslationEngine.values,
    (p) => p.translationEngine,
  );

  testWidgets('语言菜单区分取消和主动选择跟随系统', (tester) async {
    final original = AiL10n.current;
    addTearDown(() => AiL10n.configure(original));
    await pumpPage(
      tester,
      groupsBuilder: (context) => [
        SettingsGroup(
          title: '偏好',
          icon: AppIcons.tune,
          items: [buildLanguageSetting(context)],
        ),
      ],
    );
    final l = S.current;
    await tester.tap(find.text(l.appearance_languageSystem));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.appearance_languageEn));
    await tester.pumpAndSettle();
    expect(container.read(localeProvider), const Locale('en', 'US'));
    expect(AiL10n.current.cancel, 'Cancel');
    await tester.tap(find.text(l.appearance_languageEn));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(2, 700));
    await tester.pumpAndSettle();
    expect(container.read(localeProvider), const Locale('en', 'US'));
    await tester.tap(find.text(l.appearance_languageEn));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.appearance_languageSystem));
    await tester.pumpAndSettle();
    expect(container.read(localeProvider), isNull);
    expect(find.text(l.appearance_languageSystem), findsOneWidget);
  });

  testWidgets('禁止下滑退出的面板不显示拖柄，允许拖动时保留', (tester) async {
    await pumpPage(tester);
    for (final (style, canDrag, visible) in [
      (FluxSheetVariant.edge, true, true),
      (FluxSheetVariant.edge, false, false),
      (FluxSheetVariant.card, true, false),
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
      final sheet = find.byType(FluxSheetScaffold);
      expect(tester.widget<FluxSheetScaffold>(sheet).showDragHandle, visible);
      expect(
        tester.widget<FluxBottomSheet>(find.byType(FluxBottomSheet)).enableDrag,
        visible,
      );
      Navigator.of(tester.element(sheet)).pop();
      await tester.pumpAndSettle();
      await result;
    }
  });

  testWidgets('回复编辑器在手机和桌面都用行尾下拉菜单，按枚举保存', (tester) async {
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
      final row = find.ancestor(
        of: entry,
        matching: find.byType(SettingsActionTile),
      );
      final value = find.descendant(
        of: row,
        matching: find.text(tester.widget<SettingsActionTile>(row).value!),
      );
      final original = tester.getRect(value);
      final input = desktop ? PointerDeviceKind.mouse : PointerDeviceKind.touch;
      await tester.tap(entry, kind: input);
      await tester.pumpAndSettle();
      expect(find.byType(FluxBottomSheet), findsNothing);
      expect(find.byType(FluxMenuPanel), findsOneWidget);
      final menu = find.byType(FluxMenuPanel);
      for (final name in [
        l.appearance_modeAuto,
        l.reading_replyComposerModeQuick,
        l.reading_replyComposerModeFull,
      ]) {
        expect(
          find.descendant(of: menu, matching: find.text(name)),
          findsOneWidget,
        );
      }
      expect(find.text(l.reading_replyComposerModeAuto), findsNothing);
      expect(tester.getRect(value), original);
      final fades = find.ancestor(
        of: value,
        matching: find.byType(FadeTransition),
      );
      expect(
        tester
            .widgetList<FadeTransition>(fades)
            .any((w) => w.opacity.value == 0),
        !desktop,
      );
      final label = desktop
          ? l.reading_replyComposerModeQuick
          : l.reading_replyComposerModeFull;
      await tester.tap(find.text(label), kind: input);
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).replyComposerMode,
        desktop ? ReplyComposerMode.quick : ReplyComposerMode.full,
      );
      expect(find.text(label), findsOneWidget);
    }
  });

  testWidgets('短说明、当前值和风险常显，长说明可单独点击，不切换开关', (tester) async {
    await pumpPage(tester);
    expect(find.text(longDescription), findsNothing);
    expect(find.text('滚动时暂停'), findsOneWidget);
    expect(find.text('第三方可以看到你的 IP\n请仔细确认\n再开启此项'), findsOneWidget);
    expect(find.text('选择常用的位置'), findsOneWidget);
    expect(find.text('首页'), findsOneWidget);
    expect(helpFor(find.byType(SettingsActionTile)), findsNothing);
    final row = find.byType(SettingsSwitchTile).first;
    final info = helpFor(row);
    expect(tester.getSize(info).width, greaterThanOrEqualTo(48));
    expect(tester.getSize(info).height, greaterThanOrEqualTo(48));
    expect(
      tester.getSemantics(info),
      isSemantics(
        label: S.current.common_viewDetails,
        isButton: true,
        hasTapAction: true,
      ),
    );
    await tester.tap(info);
    await tester.pumpAndSettle();
    expect(find.byType(FluxBottomSheet), findsOneWidget);
    expect(find.text(longDescription), findsOneWidget);
    await tester.tap(find.text(S.current.common_gotIt));
    await tester.pumpAndSettle();
    expect(find.text(longDescription), findsNothing);
    expect(changes, 0);
    await tester.tap(find.text('自动播放'));
    await tester.tap(find.text('入口'));
    expect(changes, 2);
  });

  testWidgets('设置内页只接收目录搜索定位，不再提供搜索和列表样式入口', (tester) async {
    await pumpPage(tester, highlightId: 'item10');
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('功能 10').hitTestable(), findsOneWidget);
    expect(find.byType(FluxTextField), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) => w is AppIcon && w.icon == AppIcons.magnifier,
      ),
      findsNothing,
    );
    expect(find.byTooltip('设置列表样式'), findsNothing);
    expect(changes, 0);
  });

  testWidgets('表情插入比例显示实际百分比，密集档位仍可逐格调整并保存', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    await pumpPage(
      tester,
      groupsBuilder: (context) => [
        for (final group in buildPreferencesGroups(context))
          if (group.items.any((item) => item.id == 'stickerInsertScale')) group,
      ],
    );
    final slider = find.byType(FluxSlider);
    expect(find.byType(FluxSliderRow), findsOneWidget);
    await tester.ensureVisible(slider);
    await tester.pumpAndSettle();
    expect(tester.getSize(slider).height, FluxSpacing.touchTarget);
    await tester.tap(slider);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(slider),
      isSemantics(
        label: S.current.preferences_stickerInsertScale,
        value: '55%',
        increasedValue: '56%',
        decreasedValue: '54%',
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('56%'), findsOneWidget);
    expect(container.read(stickerMarketServiceProvider).insertScale, 56);
  });

  testWidgets('阅读页的字号卡片、正文预览与偏好同步，点击说明可查看排版示例', (tester) async {
    await pumpPage(tester, reading: true);
    final l10n = S.current;
    final pageTheme = FluxTheme.of(
      tester.element(find.byType(ReadingSettingsPage)),
    );
    expect(
      FluxTheme.of(tester.element(find.byType(SettingsGroupPage))),
      pageTheme,
    );
    final slider = find.byType(FluxSlider);
    expect(find.semantics.byLabel(l10n.appearance_contentFontSize), findsOne);
    expect(find.semantics.byLabel('100%'), findsNothing);
    expect(
      tester.getSemantics(slider),
      isSemantics(
        label: l10n.appearance_contentFontSize,
        value: '100%',
        isSlider: true,
      ),
    );
    final bounds = tester.getRect(slider);
    expect(
      bounds.left,
      tester.getTopLeft(find.text(l10n.appearance_contentFontSize)).dx,
    );
    expect(bounds.right, tester.getTopRight(find.text('100%')).dx);
    expect(bounds.height, greaterThanOrEqualTo(FluxSpacing.touchTarget));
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
    final enlarged = tester.widget<Text>(preview).style!.fontSize!;
    await tester.tap(slider.last);
    await tester.pumpAndSettle();
    expect(
      container.read(preferencesProvider).contentFontScale,
      closeTo(1.1, .001),
    );
    expect(
      tester.widget<Text>(preview).style!.fontSize!,
      closeTo(enlarged * 1.1 / 1.4, .01),
    );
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
    final spacing = find.widgetWithText(
      SettingsSwitchTile,
      l10n.appearance_panguSpacing,
    );
    expect(find.text(l10n.appearance_panguSpacingDesc), findsNothing);
    await tester.tap(helpFor(spacing));
    await tester.pumpAndSettle();
    expect(find.text(l10n.appearance_panguSpacingDesc), findsOneWidget);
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

  testWidgets('阅读页在组头集中说明，列表不重复解释开关', (tester) async {
    await pumpPage(tester, reading: true);
    final l10n = S.current;
    final value = container.read(preferencesProvider).autoPlayAnimatedSvg;
    expect(find.text(l10n.reading_autoPlayAnimatedSvgDesc), findsNothing);
    expect(find.text(l10n.reading_boostDanmakuDesc), findsNothing);
    final help = find.text(l10n.settings_explanation).first;
    expect(help.hitTestable(), findsOneWidget);
    await tester.tap(help);
    await tester.pumpAndSettle();
    expect(find.text(l10n.reading_autoPlayAnimatedSvgDesc), findsOneWidget);
    expect(find.text(l10n.reading_boostDanmakuDesc), findsOneWidget);
    await tester.tap(find.text(l10n.common_gotIt));
    await tester.pumpAndSettle();
    expect(container.read(preferencesProvider).autoPlayAnimatedSvg, value);
  });

  testWidgets('阅读设置窄屏大字下可以打开字号预览和排版说明', (tester) async {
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
    final spacing = find.widgetWithText(
      SettingsSwitchTile,
      S.current.appearance_panguSpacing,
    );
    await Scrollable.ensureVisible(tester.element(spacing), alignment: .4);
    await tester.pumpAndSettle();
    await tester.tap(helpFor(spacing));
    await tester.pumpAndSettle();
    expect(find.text(S.current.reading_spacingExample), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
