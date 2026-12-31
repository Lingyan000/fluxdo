import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/models/sticker.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/sticker_favorites_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/utils/emoji_shortcodes.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/emoji_sticker_panel.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/emoji_dialog.dart';
import 'package:fluxdo/widgets/markdown_editor/picker_search_header.dart';
import 'package:fluxdo/widgets/markdown_editor/sticker_preview.dart';
import 'package:fluxdo/widgets/post/inline_emoji_panel.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_icon_finder.dart';

Future<void> _pumpPanel(
  WidgetTester tester, {
  Widget? panel,
  bool desktop = false,
  bool empty = false,
  double safeBottom = 0,
  VoidCallback? onBackspace,
  ValueChanged<Emoji>? onSelected,
}) async {
  PlatformUtils.debugDesktopOverride = desktop;
  addTearDown(() => PlatformUtils.debugDesktopOverride = null);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final groups = {
    'faces': [
      for (var i = 0; i < (empty ? 0 : 120); i++)
        Emoji(
          name: 'face_$i',
          url: '/images/emoji/face_$i.png',
          group: 'faces',
        ),
    ],
  };
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        emojiGroupsProvider.overrideWith((ref) => Stream.value(groups)),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: Center(
            child: MediaQuery(
              data: MediaQueryData(
                viewPadding: EdgeInsets.only(bottom: safeBottom),
                gestureSettings: const DeviceGestureSettings(touchSlop: 8),
              ),
              child: SizedBox(
                width: 320,
                height: desktop ? 260 : 320,
                child:
                    panel ??
                    EmojiStickerPanel(
                      compact: desktop,
                      inlineSearch: desktop,
                      onEmojiSelected: onSelected ?? (_) {},
                      onStickerSelected: (_) {},
                      onBackspace: onBackspace,
                    ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('表情分组全空时显示紧凑提示，避开底部工具栏', (tester) async {
    await _pumpPanel(tester, empty: true, safeBottom: 34);
    final empty = find.widgetWithText(AppEmptyState, S.current.emoji_notFound);
    final state = tester.widget<AppEmptyState>(empty);
    expect(state.layout, FluxEmptyStateLayout.compact);
    expect(state.icon, AppIcons.smile);
    expect(state.animate, isFalse);
    expect(
      tester.getBottomLeft(empty).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.text(S.current.emoji_tab)).dy),
    );
  });

  testWidgets('图片编辑器搜索无匹配时提示，退出搜索后可继续选表情', (tester) async {
    String? selected;
    await _pumpPanel(
      tester,
      panel: PhotoEmojiPicker(
        side: false,
        initialPacks: false,
        onSelected: (value, _) => selected = value,
        onImage: (_, _) {},
        onCancel: () {},
      ),
    );
    await tester.tap(find.byTooltip(S.current.emoji_searchTooltip));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), '不存在的表情');
    await tester.pumpAndSettle();
    final empty = find.widgetWithText(
      AppEmptyState,
      S.current.emoji_searchNotFound,
    );
    expect(tester.widget<AppEmptyState>(empty).icon, AppIcons.searchEmpty);
    await tester.tap(findAppIcon(AppIcons.back));
    await tester.pumpAndSettle();
    expect(empty, findsNothing);
    await tester.tap(find.text('😀').hitTestable());
    await tester.pumpAndSettle();
    expect(selected, '😀');
  });

  testWidgets('轻点退格一次，按住连续删除完整表情，松手不补删', (tester) async {
    final text = TextEditingController(text: '留住👩‍💻:wave:t3:哈！');
    addTearDown(text.dispose);
    await _pumpPanel(
      tester,
      onBackspace: () => deleteBackwardWithEmojiShortcodes(text),
    );
    final key = findAppIconButton(AppIcons.backspace);
    await tester.tap(key);
    await tester.pumpAndSettle();
    expect(text.text, '留住👩‍💻:wave:t3:哈');
    final finger = await tester.startGesture(tester.getCenter(key));
    await tester.pump(kLongPressTimeout);
    expect(text.text, '留住👩‍💻:wave:t3:');
    await tester.pump(const Duration(milliseconds: 100));
    expect(text.text, '留住👩‍💻');
    await tester.pump(const Duration(milliseconds: 100));
    expect(text.text, '留住');
    await finger.up();
    await tester.pump(const Duration(seconds: 1));
    expect(text.text, '留住');
  });

  testWidgets('表情包页长按退格，滑出、系统取消和关闭面板都会停止', (tester) async {
    var count = 0;
    await _pumpPanel(tester, onBackspace: () => count++);
    await tester.tap(find.text(S.current.sticker_tab));
    await tester.pumpAndSettle();
    final key = findAppIconButton(AppIcons.backspace);
    Future<TestGesture> hold() async {
      final before = count;
      final finger = await tester.startGesture(tester.getCenter(key));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 200));
      expect(count, greaterThan(before + 1));
      return finger;
    }

    final moved = await hold();
    final atExit = count;
    await moved.moveBy(const Offset(-50, 0));
    await moved.moveBy(const Offset(50, 0));
    await tester.pump(const Duration(milliseconds: 300));
    await moved.up();
    expect(count, atExit);

    final cancelled = await hold();
    final atCancel = count;
    await cancelled.cancel();
    await tester.pump(const Duration(milliseconds: 300));
    expect(count, atCancel);

    final interrupted = await hold();
    final atInterrupt = count;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 300));
    await interrupted.up();
    expect(count, atInterrupt);

    final closing = await hold();
    final atClose = count;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 300));
    await closing.up();
    expect(count, atClose);
  });

  testWidgets('短输入面板删空后禁用，手指未松开时重新输入也不续删', (tester) async {
    final text = TextEditingController(text: '甲乙丙');
    addTearDown(text.dispose);
    await _pumpPanel(
      tester,
      panel: ValueListenableBuilder<TextEditingValue>(
        valueListenable: text,
        builder: (_, value, _) => InlineEmojiPanel(
          height: 320,
          onEmojiSelected: (_) {},
          onDelete: value.text.isEmpty
              ? null
              : () => deleteBackwardWithEmojiShortcodes(text),
        ),
      ),
    );
    final key = findAppIcon(AppIcons.backspace);
    final finger = await tester.startGesture(tester.getCenter(key));
    await tester.pump(kLongPressTimeout);
    expect(text.text, '甲乙');
    await tester.pump(const Duration(milliseconds: 100));
    expect(text.text, '甲');
    await tester.pump(const Duration(milliseconds: 100));
    expect(text.text, isEmpty);
    text.text = '新内容';
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await finger.up();
    expect(text.text, '新内容');
    await tester.tap(key);
    expect(text.text, '新内');
  });

  testWidgets('窄屏悬浮底栏避开安全区，上滑收起、下滑恢复后可退格和切页', (tester) async {
    var deletions = 0;
    const safeBottom = 34.0;
    await _pumpPanel(
      tester,
      safeBottom: safeBottom,
      onBackspace: () => deletions++,
    );
    final grid = find.byType(CustomScrollView);
    final search = findAppIconButton(AppIcons.magnifier);
    final emoji = find.text(S.current.emoji_tab);
    final sticker = find.text(S.current.sticker_tab);
    final backspace = findAppIconButton(AppIcons.backspace);
    final controls = [search, emoji, sticker, backspace];
    final positions = controls.map(tester.getCenter).toList();
    for (var i = 1; i < positions.length; i++) {
      expect(positions[i].dx, greaterThan(positions[i - 1].dx));
    }
    final panel = tester.getRect(find.byType(EmojiStickerPanel));
    final viewport = tester.getRect(grid);
    expect(viewport.bottom, panel.bottom);
    for (final control in controls) {
      final rect = tester.getRect(control);
      expect(viewport.contains(rect.center), isTrue);
      expect(rect.bottom, lessThanOrEqualTo(panel.bottom - safeBottom));
    }

    // 落指后立即越过触摸阈值，在同一次拖动中分别检查两个方向的门槛。
    final drag = await tester.startGesture(viewport.center);
    await drag.moveBy(const Offset(0, -20));
    await drag.moveBy(const Offset(0, -50));
    await tester.pumpAndSettle();
    expect(sticker.hitTestable(), findsOneWidget);
    await drag.moveBy(const Offset(0, -45));
    await tester.pumpAndSettle();
    expect(find.byTooltip(':face_0:').hitTestable(), findsNothing);
    for (final control in controls) {
      expect(control.hitTestable(), findsNothing);
    }
    await drag.moveBy(const Offset(0, 25));
    await tester.pumpAndSettle();
    expect(sticker.hitTestable(), findsNothing);
    await drag.moveBy(const Offset(0, 30));
    await drag.up();
    await tester.pumpAndSettle();
    expect(controls.map(tester.getCenter), positions);
    await tester.tap(backspace);
    await tester.tap(sticker);
    await tester.pumpAndSettle();
    expect(
      find.text(S.current.sticker_addFromMarket).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(backspace);
    expect(deletions, 2);
  });

  testWidgets('定位到首尾时恢复悬浮栏，最后一格完整露出且能点选', (tester) async {
    final selected = <String>[];
    await _pumpPanel(
      tester,
      safeBottom: 34,
      onBackspace: () {},
      onSelected: (emoji) => selected.add(emoji.name),
    );
    final position = Scrollable.of(tester.element(find.byTooltip(':face_0:')))
        .position;
    final modes = find.text(S.current.sticker_tab).hitTestable();
    for (final end in [position.minScrollExtent, position.maxScrollExtent]) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(modes, findsNothing);
      position.jumpTo(end);
      await tester.pumpAndSettle();
      expect(modes, findsOneWidget);
    }
    final last = find.byTooltip(':face_119:');
    final search = findAppIconButton(AppIcons.magnifier);
    expect(
      tester.getRect(last).bottom,
      lessThanOrEqualTo(tester.getRect(search).top),
    );
    await tester.tap(last.hitTestable());
    await tester.pumpAndSettle();
    expect(selected, ['face_119']);
  });

  testWidgets('手机底栏打开搜索弹层，选中表情后回到面板', (tester) async {
    final selected = <String>[];
    await _pumpPanel(tester, onSelected: (emoji) => selected.add(emoji.name));
    await tester.tap(findAppIcon(AppIcons.magnifier));
    await tester.pumpAndSettle();
    expect(find.byType(PickerSearchSheetHeader), findsOneWidget);
    expect(find.text(S.current.emoji_searchPrompt), findsOneWidget);
    await tester.enterText(find.byType(EditableText), '不存在的表情');
    await tester.pumpAndSettle();
    final empty = find.widgetWithText(
      AppEmptyState,
      S.current.emoji_searchNotFound,
    );
    expect(tester.widget<AppEmptyState>(empty).icon, AppIcons.searchEmpty);
    await tester.enterText(find.byType(EditableText), 'face_119');
    await tester.pumpAndSettle();
    expect(empty, findsNothing);
    await tester.tap(find.byTooltip(':face_119:').hitTestable());
    await tester.pumpAndSettle();
    expect(selected, ['face_119']);
    expect(find.byType(PickerSearchSheetHeader), findsNothing);
    expect(find.text(S.current.sticker_tab).hitTestable(), findsOneWidget);
  });

  testWidgets('桌面紧凑面板按当前页内联搜索，空贴纸页收藏后恢复搜索', (tester) async {
    await _pumpPanel(tester, desktop: true, onBackspace: () {});
    expect(findAppIcon(AppIcons.backspace), findsNothing);
    final search = findAppIcon(AppIcons.magnifier);
    final header = find.byType(PickerSearchInlineHeader);
    await tester.tap(search);
    await tester.pumpAndSettle();
    expect(
      tester.widget<PickerSearchInlineHeader>(header).hintText,
      S.current.emoji_searchHint,
    );
    expect(find.text(S.current.emoji_searchPrompt), findsOneWidget);
    await tester.enterText(find.byType(EditableText), '不存在的表情');
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(AppEmptyState, S.current.emoji_searchNotFound),
      findsOneWidget,
    );
    await tester.tap(findAppIcon(AppIcons.back));
    await tester.pumpAndSettle();

    await tester.timedDrag(
      find.byType(CustomScrollView),
      const Offset(-240, 0),
      const Duration(milliseconds: 300),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(S.current.sticker_addFromMarket).hitTestable(),
      findsOneWidget,
    );
    expect(
      tester.getSemantics(
        find.bySemanticsLabel(S.current.sticker_searchTooltip),
      ),
      isSemantics(hasEnabledState: true, isEnabled: false, hasTapAction: false),
    );

    final container = ProviderScope.containerOf(
      tester.element(find.byType(EmojiStickerPanel)),
      listen: false,
    );
    await container
        .read(stickerFavoritesProvider.notifier)
        .add(
          const StickerItem(
            id: 'cat',
            name: 'cat.png',
            url: 'https://sticker-picker.invalid/cat.png',
            width: 100,
            height: 100,
            groupId: 'animals',
          ),
        );
    await tester.pumpAndSettle();
    await tester.tap(search);
    await tester.pumpAndSettle();
    expect(
      tester.widget<PickerSearchInlineHeader>(header).hintText,
      S.current.sticker_searchHint,
    );
    await tester.enterText(find.byType(EditableText), 'cat');
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(StickerGridCell).hitTestable(), findsOneWidget);
  });
}
