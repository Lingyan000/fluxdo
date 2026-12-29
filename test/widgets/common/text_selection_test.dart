import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show SelectionViewportInsetsScope;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const _text = 'alpha bravo charlie\ndelta echo foxtrot';
const _span = TextSpan(
  style: TextStyle(fontSize: 20, height: 1.4),
  children: [TextSpan(text: _text)],
);

Future<EditableTextState> _mount(
  WidgetTester tester, {
  TargetPlatform platform = TargetPlatform.android,
  Size viewport = const Size(480, 720),
  Widget child = const FluxSelectableText.rich(_span),
  FluxInput? input,
  Map<String, String> tools = const {},
  ValueChanged<MethodCall>? onProcess,
  String? replacement,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = viewport;
  addTearDown(tester.view.reset);
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.processText, (call) async {
    if (call.method == 'ProcessText.queryTextActions') return tools;
    onProcess?.call(call);
    return replacement;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.processText, null),
  );
  await tester.pumpWidget(
    AppWindow(
      debugShowCheckedModeBanner: false,
      theme: FluxThemeData.standard(platform: platform),
      builder: (context, child) => AppThemeBridge(
        child: input == null
            ? child!
            : FluxAdaptiveScope(
                platform: platform,
                input: input,
                child: child!,
              ),
      ),
      home: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: child,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester.state<EditableTextState>(find.byType(EditableText));
}

Offset _at(EditableTextState field, int i) {
  final box = field.renderEditable;
  return box.localToGlobal(
    box.getLocalRectForCaret(TextPosition(offset: i)).center +
        const Offset(3, 0),
  );
}

void main() {
  final more = find.byKey(StandardComponentType.moreButton.key);
  final back = find.byKey(StandardComponentType.backButton.key);

  testWidgets('长按跨行选择沿用系统操作，菜单按宽度展开并传递选中文字', (tester) async {
    final calls = <MethodCall>[];
    final field = await _mount(
      tester,
      tools: {for (var i = 1; i <= 10; i++) 'id$i': 'T$i'},
      onProcess: calls.add,
    );
    final gesture = await tester.startGesture(_at(field, 2));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.byType(RawMagnifier), findsOneWidget);
    expect(field.textEditingValue.selection.textInside(_text), 'alpha');
    await gesture.moveTo(_at(field, _text.indexOf('echo') + 1));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(RawMagnifier), findsNothing);
    final selected = field.textEditingValue.selection.textInside(_text);
    expect(selected, contains('charlie\ndelta'));
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('T1'), findsOneWidget);
    expect(find.text('T10'), findsNothing);
    expect(more, findsOneWidget);
    expect(
      tester.getRect(more).bottom,
      lessThan(tester.getTopLeft(find.byType(EditableText)).dy),
    );
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(back, findsOneWidget);
    expect(field.widget.focusNode.hasFocus, isTrue);
    expect(field.textEditingValue.selection.textInside(_text), selected);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(more, findsOneWidget);
    expect(calls, isEmpty);
    await tester.tap(more);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -450));
    await tester.pumpAndSettle();
    await tester.tap(find.text('T10'));
    await tester.pumpAndSettle();
    expect(calls.single.method, 'ProcessText.processTextAction');
    expect(calls.single.arguments, ['id10', selected, true]);
    expect(more, findsNothing);
    expect(back, findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('宽度足够直接显示系统扩展，编辑框接收返回文本并保留输入连接', (tester) async {
    final controller = TextEditingController(text: _text);
    addTearDown(controller.dispose);
    final calls = <MethodCall>[];
    final field = await _mount(
      tester,
      viewport: const Size(880, 610),
      onProcess: calls.add,
      replacement: 'replaced',
      tools: const {'tool': 'Translate'},
      child: FluxTextField(controller: controller, maxLines: null),
    );
    await tester.longPressAt(_at(field, 2));
    await tester.pumpAndSettle();
    expect(more, findsNothing);
    expect(field.widget.focusNode.hasFocus, isTrue);
    expect(find.text('Translate'), findsOneWidget);
    await tester.tap(find.text('Translate'));
    await tester.pumpAndSettle();
    expect(calls.single.arguments, ['tool', 'alpha', false]);
    expect(controller.text, 'replaced bravo charlie\ndelta echo foxtrot');
    expect(field.widget.focusNode.hasFocus, isTrue);
  });

  testWidgets('桌面右键使用紧凑纵向菜单，不出现触屏手柄与放大镜', (tester) async {
    final field = await _mount(tester, platform: TargetPlatform.windows);
    final location = _at(field, 1);
    await tester.tapAt(
      location,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.byType(FluxSelectionToolbar), findsOneWidget);
    expect(find.byType(RawMagnifier), findsNothing);
    expect(field.widget.showSelectionHandles, isFalse);
    expect(more, findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is CustomSingleChildLayout &&
            w.delegate is DesktopTextSelectionToolbarLayoutDelegate,
      ),
      findsOneWidget,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('混合输入右键后再长按，工具栏跟随当前选区，重建后放大镜仍然可用', (tester) async {
    final revision = ValueNotifier(0);
    addTearDown(revision.dispose);
    final field = await _mount(
      tester,
      input: FluxInput.mixed,
      child: ValueListenableBuilder(
        valueListenable: revision,
        builder: (context, value, _) => FluxSelectableText.rich(
          TextSpan(
            text: _text,
            style: TextStyle(
              fontSize: 20,
              height: 1.4,
              fontWeight: value == 0 ? FontWeight.normal : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
    final desktop = find.byWidgetPredicate(
      (w) =>
          w is CustomSingleChildLayout &&
          w.delegate is DesktopTextSelectionToolbarLayoutDelegate,
    );
    await tester.tapAt(
      _at(field, 2),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(desktop, findsOneWidget);
    field.hideToolbar();
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(
      _at(field, _text.indexOf('echo') + 1),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    final lens = tester.element(find.byType(RawMagnifier));
    revision.value++;
    await tester.pumpAndSettle();
    expect(tester.element(find.byType(RawMagnifier)), same(lens));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(field.textEditingValue.selection.textInside(_text), 'echo');
    expect(find.byType(FluxSelectionToolbar), findsOneWidget);
    expect(desktop, findsNothing);
    expect(find.text('Copy'), findsOneWidget);
    expect(
      tester.getBottomLeft(find.text('Copy')).dy,
      lessThan(_at(field, _text.indexOf('echo')).dy),
    );
    field.hideToolbar(false);
    await tester.pumpAndSettle();
    await tester.tapAt(
      _at(field, _text.indexOf('echo') + 1),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(desktop, findsOneWidget);
    expect(field.widget.showSelectionHandles, isFalse);
    expect(field.textEditingValue.selection.textInside(_text), 'echo');
  });

  testWidgets('停靠编辑器与软键盘的遮挡取较大值，展开菜单仍在可见范围内', (tester) async {
    final field = await _mount(
      tester,
      viewport: const Size(390, 740),
      tools: {for (var i = 0; i < 12; i++) 'id$i': 'T$i'},
      child: SelectionViewportInsetsScope(
        insetsBuilder: () => const EdgeInsets.only(bottom: 310),
        child: const Align(
          alignment: Alignment(0, -.60),
          child: FluxSelectableText.rich(_span),
        ),
      ),
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 180);
    await tester.pumpAndSettle();
    await tester.longPressAt(_at(field, 2));
    await tester.pumpAndSettle();
    await tester.tap(more);
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.byType(ListView));
    expect(rect.bottom, lessThanOrEqualTo(430));
    expect(rect.bottom, greaterThan(250));
  });

  testWidgets('iOS 只读长按可连续翻页，手柄和放大镜与当前行高匹配', (tester) async {
    final field = await _mount(
      tester,
      platform: TargetPlatform.iOS,
      viewport: const Size(290, 640),
      tools: {for (var i = 0; i < 5; i++) 'id$i': 'Tool$i'},
    );
    final gesture = await tester.startGesture(_at(field, 1));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.byType(RawMagnifier), findsOneWidget);
    final controls = field.widget.selectionControls!;
    final height = field.renderEditable.preferredLineHeight;
    expect(controls.getHandleSize(height).height, greaterThan(height));
    expect(
      controls.getHandleAnchor(TextSelectionHandleType.left, height).dy,
      greaterThan(
        controls.getHandleAnchor(TextSelectionHandleType.right, height).dy,
      ),
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(RawMagnifier), findsNothing);
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Tool4'), findsNothing);
    final labels = ControlLocalizations.of(field.context);
    Finder button(String name) => find.byWidgetPredicate(
      (w) => w is Semantics && w.properties.label == name,
    );
    final selection = field.textEditingValue.selection;
    final next = button(labels.moreButtonTooltip);
    final previous = button(labels.backButtonTooltip);
    expect(next, findsOneWidget);
    for (var j = 0; j < 12 && next.evaluate().isNotEmpty; j++) {
      await tester.tap(next);
      await tester.pumpAndSettle();
    }
    expect(find.text('Tool4'), findsOneWidget);
    expect(previous, findsOneWidget);
    await tester.tap(previous);
    await tester.pumpAndSettle();
    expect(next, findsOneWidget);
    expect(field.textEditingValue.selection, selection);
    expect(field.widget.focusNode.hasFocus, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
    '点标题外的正文和按钮收起只读选区，原点击只触发一次',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      var taps = 0;
      final field = await _mount(
        tester,
        platform: defaultTargetPlatform,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const FluxSelectableText.rich(_span),
            const SizedBox(height: 92),
            const Text('正文'),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => taps++,
              child: const SizedBox(
                height: 56,
                child: Center(child: Text('回复')),
              ),
            ),
          ],
        ),
      );
      for (final target in ['正文', '回复']) {
        await tester.longPressAt(_at(field, 2));
        await tester.pumpAndSettle();
        expect(field.textEditingValue.selection.isCollapsed, isFalse);
        expect(field.widget.focusNode.hasFocus, isTrue);
        await tester.tap(find.text(target));
        await tester.pumpAndSettle();
        expect(field.textEditingValue.selection.isCollapsed, isTrue);
        expect(field.widget.focusNode.hasFocus, isFalse);
        expect(find.byType(FluxSelectionToolbar), findsNothing);
        expect(taps, target == '回复' ? 1 : 0);
      }
    },
    variant: TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('拖动标题选区手柄不会被视作外部点击', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final field = await _mount(tester);
    await tester.longPressAt(_at(field, 2));
    await tester.pumpAndSettle();
    final box = field.renderEditable;
    final selected = field.textEditingValue.selection;
    final handle = box.getEndpointsForSelection(selected).last.point;
    final gesture = await tester.startGesture(
      box.localToGlobal(handle) + const Offset(0, 5),
    );
    await tester.pump();
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(50, 0));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(field.widget.focusNode.hasFocus, isTrue);
    expect(field.textEditingValue.selection.end, greaterThan(selected.end));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('标题长按后调用系统全选、复制并关闭菜单', (tester) async {
    final field = await _mount(tester);
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.longPressAt(_at(field, 2));
    await tester.pumpAndSettle();
    final labels = WidgetsLocalizations.of(field.context);
    await tester.tap(find.text(labels.selectAllButtonLabel));
    await tester.pumpAndSettle();
    expect(field.textEditingValue.selection.textInside(_text), _text);
    await tester.tap(find.text(labels.copyButtonLabel));
    await tester.pumpAndSettle();
    expect(copied, _text);
    expect(find.byType(FluxSelectionToolbar), findsNothing);
  });

  testWidgets('选区避开安全区与键盘，同方向改宽度重新排版，旋转由系统关闭菜单', (tester) async {
    final field = await _mount(
      tester,
      viewport: const Size(390, 740),
      tools: {for (var i = 0; i < 6; i++) 'id$i': 'T$i'},
    );
    tester.view.padding = const FakeViewPadding(top: 74, left: 12, right: 18);
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    await tester.pumpAndSettle();
    await tester.longPressAt(_at(field, 2));
    await tester.pumpAndSettle();
    expect(more, findsOneWidget);
    final selected = field.textEditingValue.selection;
    await tester.tap(more);
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.byType(ListView));
    expect(rect.top, greaterThanOrEqualTo(74));
    expect(rect.bottom, lessThanOrEqualTo(520));
    expect(rect.left, greaterThanOrEqualTo(12));
    expect(rect.right, lessThanOrEqualTo(372));
    tester.view.physicalSize = const Size(730, 740);
    await tester.pumpAndSettle();
    expect(more, findsNothing);
    expect(back, findsNothing);
    expect(find.text('T5'), findsOneWidget);
    expect(field.textEditingValue.selection, selected);
    tester.view.physicalSize = const Size(900, 740);
    await tester.pumpAndSettle();
    expect(find.byType(FluxSelectionToolbar), findsNothing);
    expect(field.textEditingValue.selection, selected);
  });
}
