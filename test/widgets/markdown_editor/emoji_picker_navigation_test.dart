import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/widgets/markdown_editor/emoji_keycap.dart';
import 'package:fluxdo/widgets/markdown_editor/emoji_picker.dart';
import 'package:fluxdo/widgets/markdown_editor/emoji_sticker_panel.dart';
import 'package:fluxdo/widgets/markdown_editor/picker_interaction.dart';
import 'package:fluxdo/widgets/markdown_editor/picker_tab_indicator.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _pumpPicker(
  WidgetTester tester, {
  ValueChanged<Emoji>? select,
  bool reduced = false,
  bool withTabs = false,
  bool recent = false,
}) async {
  SharedPreferences.setMockInitialValues({
    if (recent) 'recent_emojis': ['g1_7'],
  });
  final prefs = await SharedPreferences.getInstance();
  final groups = {
    'empty': <Emoji>[],
    for (var g = 0; g < 7; g++)
      'group$g': [
        for (var i = 0; i < (g == 6 ? 1 : 200); i++)
          Emoji(
            name: 'g${g}_$i',
            url: '/images/emoji/g${g}_$i.png',
            group: 'group$g',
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
          home: Center(
            child: MediaQuery(
              data: MediaQueryData(disableAnimations: reduced),
              child: SizedBox(
                width: 390,
                height: 320,
                child: withTabs
                    ? EmojiStickerPanel(
                        onEmojiSelected: select ?? (_) {},
                        onStickerSelected: (_) {},
                      )
                    : EmojiPicker(onEmojiSelected: select ?? (_) {}),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _tab(int group) => find.byWidgetPredicate(
  (widget) => widget is PickerTabButton && widget.label == 'Group$group',
);

int _active(WidgetTester tester) => tester
    .widget<PickerTabIndicator>(find.byType(PickerTabIndicator).first)
    .activeIndex
    .value;

void _checkAnchor(WidgetTester tester, int group) {
  final grid = tester.getRect(find.byType(CustomScrollView).first);
  final title = tester.getRect(
    find.widgetWithText(PickerSectionHeader, 'Group$group'),
  );
  expect(title.top, closeTo(grid.top, .5));
  expect(_active(tester), group);
}

void main() {
  testWidgets('远跳只为目标附近创建格子，分帧准备，往返后标题均对齐', (tester) async {
    final created = <String>[];
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      final widget = element.widget;
      if (!builtOnce &&
          widget is FluxTooltip &&
          widget.message.startsWith(':g')) {
        created.add(widget.message);
      }
      previous?.call(element, builtOnce);
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);
    await _pumpPicker(tester);
    expect(created.length, lessThan(90));
    for (final group in [5, 0]) {
      created.clear();
      var peak = 0;
      // 点击图标透明边缘，同一格内应当生效。
      await tester.tapAt(tester.getTopLeft(_tab(group)) + const Offset(2, 10));
      expect(_active(tester), group);
      for (var i = 0; i < 40; i++) {
        final before = created.length;
        await tester.pump(const Duration(microseconds: 8333));
        final count = created.length - before;
        if (count > peak) peak = count;
        expect(_active(tester), group);
      }
      _checkAnchor(tester, group);
      expect(created, isNotEmpty);
      // 反向滚动时每段 SliverGrid 可挂载首格用于估算，不能展开沿途的网格。
      expect(
        created.where((name) => name.startsWith(':g2_')),
        everyElement(':g2_0:'),
      );
      expect(created.length, lessThan(115));
      expect(peak, lessThan(48));
    }
  });

  testWidgets('连续切组只响应最后一项，用户按住列表可取消准备中的定位', (tester) async {
    await _pumpPicker(tester);
    await tester.tap(_tab(5));
    await tester.pump();
    await tester.tap(_tab(3));
    await tester.pumpAndSettle();
    _checkAnchor(tester, 3);
    await tester.tap(_tab(0));
    await tester.pump();
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(CustomScrollView)),
    );
    await tester.pumpAndSettle();
    _checkAnchor(tester, 3);
    await gesture.cancel();
    await tester.tap(_tab(6));
    await tester.pumpAndSettle();
    expect(_active(tester), 6);
    expect(find.byTooltip(':g6_0:').hitTestable(), findsOneWidget);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 100));
    await tester.pumpAndSettle();
    expect(_active(tester), 5);
  });

  testWidgets('减弱动态效果时直接定位，最近使用和空分组不影响末组命中', (tester) async {
    await _pumpPicker(tester, reduced: true, recent: true);
    expect(find.byTooltip(':g1_7:').hitTestable(), findsOneWidget);
    await tester.tap(_tab(6));
    await tester.pump();
    expect(_active(tester), 7);
    expect(find.byTooltip(':g6_0:').hitTestable(), findsOneWidget);
  });

  testWidgets('格子落指反馈，滑走不选中，快点只提交和振动一次', (tester) async {
    final names = <String>[];
    await _pumpPicker(tester, select: (e) => names.add(e.name));
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        calls.add(call);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final cell = find.byTooltip(':g0_8:');
    final feedback = find.ancestor(
      of: cell,
      matching: find.byType(PickerCellFeedback),
    );
    double scale() => tester
        .widget<Transform>(
          find.descendant(of: feedback, matching: find.byType(Transform)).first,
        )
        .transform
        .entry(0, 0);
    final gesture = await tester.startGesture(tester.getCenter(cell));
    await tester.pump();
    expect(scale(), lessThan(1));
    expect(names, isEmpty);
    await gesture.moveBy(const Offset(0, -35));
    await tester.pump();
    expect(scale(), 1);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(names, isEmpty);
    await tester.tap(cell);
    expect(names, ['g0_8']);
    await tester.pump();
    expect(scale(), lessThan(1));
    await tester.pumpAndSettle();
    expect(scale(), 1);
    expect(
      calls.where(
        (c) =>
            c.method == 'HapticFeedback.vibrate' &&
            c.arguments == 'HapticFeedbackType.selectionClick',
      ),
      hasLength(1),
    );
  });

  testWidgets('按住显示连体预览，长按不再弹出第二个提示，抬手只插入一次', (tester) async {
    final names = <String>[];
    await _pumpPicker(tester, select: (e) => names.add(e.name));
    final cell = find.byTooltip(':g0_8:');
    final gesture = await tester.startGesture(tester.getCenter(cell));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(EmojiKeycap), findsNothing);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.pump(const Duration(milliseconds: 750));
    expect(names, isEmpty);
    expect(find.text('g0_8'), findsOneWidget);
    expect(find.text(':g0_8:'), findsNothing);
    final cap = tester.getRect(find.byType(EmojiKeycap));
    final tile = tester.getRect(cell);
    expect(cap.contains(tile.center), isTrue);
    expect(cap.top, lessThan(tile.top));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(EmojiKeycap), findsNothing);
    expect(names, ['g0_8']);
  });

  testWidgets('按住跨行滑选只提交落点，经过空白可重新进入，不滚动或切页', (tester) async {
    final names = <String>[];
    await _pumpPicker(tester, select: (e) => names.add(e.name), withTabs: true);
    Offset center(int i) => tester.getCenter(find.byTooltip(':g0_$i:'));
    final down = center(8);
    final gesture = await tester.startGesture(down);
    await tester.pump(const Duration(milliseconds: 140));
    expect(find.text('g0_8'), findsOneWidget);
    final cap = tester.element(find.byType(EmojiKeycap));
    await gesture.moveTo(center(11));
    await tester.pump();
    expect(tester.element(find.byType(EmojiKeycap)), same(cap));
    expect(find.text('g0_11'), findsOneWidget);
    await gesture.moveTo(tester.getCenter(_tab(1)));
    await tester.pump();
    expect(find.byType(EmojiKeycap), findsNothing);
    await gesture.moveTo(center(18));
    await tester.pump();
    expect(find.text('g0_18'), findsOneWidget);
    expect(names, isEmpty);
    expect(center(8), down);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(names, ['g0_18']);
    expect(find.byType(EmojiKeycap), findsNothing);
    expect(center(8), down);
    _checkAnchor(tester, 0);
  });

  testWidgets('滑到悬浮栏松手不选中被遮挡的表情，也不触发切页', (tester) async {
    final names = <String>[];
    await _pumpPicker(tester, select: (e) => names.add(e.name), withTabs: true);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byTooltip(':g0_8:')),
    );
    await tester.pump(const Duration(milliseconds: 140));
    expect(find.byType(EmojiKeycap), findsOneWidget);
    await gesture.moveTo(tester.getCenter(find.text(S.current.sticker_tab)));
    await tester.pump();
    expect(find.byType(EmojiKeycap), findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(names, isEmpty);
    expect(find.byType(EmojiPicker), findsOneWidget);
  });

  testWidgets('移出网格、系统取消和面板卸载均释放预览，不插入表情', (tester) async {
    final names = <String>[];
    await _pumpPicker(tester, select: (e) => names.add(e.name), reduced: true);
    final cell = find.byTooltip(':g0_9:');
    final down = tester.getCenter(cell);
    final gesture = await tester.startGesture(down);
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byType(EmojiKeycap), findsOneWidget);
    await gesture.moveTo(tester.getCenter(_tab(0)));
    await tester.pump();
    expect(find.byType(EmojiKeycap), findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();

    final cancelled = await tester.startGesture(down);
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byType(EmojiKeycap), findsOneWidget);
    await cancelled.cancel();
    await tester.pump();
    expect(find.byType(EmojiKeycap), findsNothing);

    final last = await tester.startGesture(down);
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byType(EmojiKeycap), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await last.up();
    await tester.pumpAndSettle();
    expect(names, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('底部切换入口往返后保留分类和滚动位置', (tester) async {
    await _pumpPicker(tester, withTabs: true);
    await tester.tap(_tab(3));
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.current.sticker_tab));
    await tester.pumpAndSettle();
    expect(find.byType(EmojiPicker), findsNothing);
    await tester.tap(find.text(S.current.emoji_tab));
    await tester.pumpAndSettle();
    _checkAnchor(tester, 3);
  });

  testWidgets('切组不收起内置表情和贴纸的切换入口，准备期间卸载可安全退出', (tester) async {
    await _pumpPicker(tester, withTabs: true);
    await tester.tap(_tab(4));
    await tester.pumpAndSettle();
    _checkAnchor(tester, 4);
    expect(find.text(S.current.sticker_tab).hitTestable(), findsOneWidget);
    await tester.tap(_tab(1));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
