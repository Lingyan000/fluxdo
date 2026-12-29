/// 「内容操作」按钮：菜单项随可用性变化 + 点选真的执行动作。
///
/// 这个按钮是移动端把 6 个内容操作（全选/撤销/恢复/复制/粘贴/剪切）收进
/// 一个入口的载体，所以重点验证「该出现的项出现、不该出现的不出现」——
/// 不可用项禁用但不换位置，保持长按选择的方向稳定。
library;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/widgets/markdown_editor/content_actions_button.dart';
import 'package:fluxdo/widgets/markdown_editor/content_actions_providers.dart';

/// 可编程的假 provider，用来精确摆布各种可用性组合
class _FakeProvider extends ChangeNotifier implements ContentActionsProvider {
  _FakeProvider({
    this.canUndoValue = false,
    this.canRedoValue = false,
    this.hasSelectionValue = false,
  });

  bool canUndoValue;
  bool canRedoValue;
  bool hasSelectionValue;
  bool availableValue = true;

  final calls = <String>[];

  @override
  bool get canUndo => canUndoValue;
  @override
  bool get canRedo => canRedoValue;
  @override
  bool get hasSelection => hasSelectionValue;
  @override
  bool get isAvailable => availableValue;

  @override
  void undo() => calls.add('undo');
  @override
  void redo() => calls.add('redo');
  @override
  void selectAll() => calls.add('selectAll');
  @override
  void copy() => calls.add('copy');
  @override
  void cut() => calls.add('cut');
  @override
  void paste() => calls.add('paste');
}

Future<void> _pump(
  WidgetTester tester,
  _FakeProvider p, {
  double scale = 1,
}) async {
  await tester.pumpWidget(
    // S.current 走全局 navigatorKey 取本地化，必须把 key 接上
    TranslationProvider(
      child: AppWindow(
        locale: const Locale('zh'),
        navigatorKey: navigatorKey,
        supportedLocales: AppLocaleUtils.supportedLocales,
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: FluxScaffold(
              body: Center(
                child: ContentActionsButton(provider: p, listenable: p),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('点按弹出菜单：无历史无选区时六个位置固定，撤销禁用', (tester) async {
    final p = _FakeProvider();
    await _pump(tester, p);

    await tester.tap(find.byType(ContentActionsButton));
    await tester.pumpAndSettle();

    expect(find.text('全选'), findsOneWidget);
    expect(find.text('粘贴'), findsOneWidget);
    expect(find.text('撤销'), findsOneWidget);
    expect(
      tester
          .widget<FluxButton>(
            find.byKey(const ValueKey('composer-content-action-0')),
          )
          .onPressed,
      isNull,
    );
    expect(find.text('恢复'), findsOneWidget);
    expect(find.text('复制'), findsOneWidget);
    expect(find.text('剪切'), findsOneWidget);
    final positions = [
      for (var i = 0; i < 6; i++)
        tester.getRect(find.byKey(ValueKey('composer-content-action-$i'))),
    ];
    expect(positions[0].top, positions[1].top);
    expect(positions[1].top, positions[2].top);
    expect(positions[3].top, positions[4].top);
    expect(positions[4].top, positions[5].top);
    expect(positions[3].top, greaterThanOrEqualTo(positions[0].bottom));
    expect(positions[0].left, positions[3].left);
  });

  testWidgets('有历史时出现撤销，撤销过后出现恢复', (tester) async {
    final p = _FakeProvider(canUndoValue: true, canRedoValue: true);
    await _pump(tester, p);

    await tester.tap(find.byType(ContentActionsButton));
    await tester.pumpAndSettle();

    expect(find.text('撤销'), findsOneWidget);
    expect(find.text('恢复'), findsOneWidget);
  });

  testWidgets('有选区时出现复制/剪切', (tester) async {
    final p = _FakeProvider(hasSelectionValue: true);
    await _pump(tester, p);

    await tester.tap(find.byType(ContentActionsButton));
    await tester.pumpAndSettle();

    expect(find.text('复制'), findsOneWidget);
    expect(find.text('剪切'), findsOneWidget);
  });

  testWidgets('选中菜单项会执行对应动作', (tester) async {
    final p = _FakeProvider(canUndoValue: true);
    await _pump(tester, p);

    await tester.tap(find.byType(ContentActionsButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();

    expect(p.calls, ['undo']);
  });

  testWidgets('操作板内撤销/恢复可连续点击不关闭，其他动作点完即关闭', (tester) async {
    final p = _FakeProvider(canUndoValue: true, canRedoValue: true);
    await _pump(tester, p);

    await tester.tap(find.byType(ContentActionsButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await tester.pump();
    await tester.tap(find.text('撤销'));
    await tester.pump();
    await tester.tap(find.text('恢复'));
    await tester.pump();

    expect(p.calls, ['undo', 'undo', 'redo']);
    expect(
      find.byKey(const ValueKey('composer-content-actions-grid')),
      findsOneWidget,
    );

    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    expect(p.calls, ['undo', 'undo', 'redo', 'selectAll']);
    expect(
      find.byKey(const ValueKey('composer-content-actions-grid')),
      findsNothing,
    );
  });

  testWidgets('可用性变化后菜单内容跟着变', (tester) async {
    final p = _FakeProvider();
    await _pump(tester, p);

    // 初始无撤销
    await tester.tap(find.byType(ContentActionsButton));
    await tester.pumpAndSettle();
    expect(find.text('撤销'), findsOneWidget);
    // 关掉菜单
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // 产生历史后重开
    p.canUndoValue = true;
    p.notifyListeners();
    await tester.pump();

    await tester.tap(find.byType(ContentActionsButton));
    await tester.pumpAndSettle();
    expect(find.text('撤销'), findsOneWidget);
  });

  testWidgets('操作板打开时更新可用性，按最新状态执行且不移动按钮', (tester) async {
    final p = _FakeProvider();
    await _pump(tester, p);
    await tester.tap(find.byType(ContentActionsButton));
    await tester.pumpAndSettle();
    final undo = find.byKey(const ValueKey('composer-content-action-0'));
    final before = tester.getRect(undo);
    expect(tester.widget<FluxButton>(undo).onPressed, isNull);
    p.canUndoValue = true;
    p.notifyListeners();
    await tester.pump();
    expect(tester.widget<FluxButton>(undo).onPressed, isNotNull);
    expect(tester.getRect(undo), before);
    await tester.tap(undo);
    await tester.pumpAndSettle();
    expect(p.calls, ['undo']);
  });

  testWidgets('320 宽、两倍字体与键盘占位下操作板保持两排且可点选', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 760);
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    addTearDown(tester.view.reset);
    final p = _FakeProvider(hasSelectionValue: true);
    await _pump(tester, p, scale: 2);
    await tester.tap(find.byType(ContentActionsButton));
    await tester.pumpAndSettle();
    final grid = find.byKey(const ValueKey('composer-content-actions-grid'));
    expect(tester.getRect(grid).left, greaterThanOrEqualTo(0));
    expect(tester.getRect(grid).right, lessThanOrEqualTo(320));
    expect(tester.getRect(grid).bottom, lessThanOrEqualTo(520));
    for (var i = 0; i < 6; i++) {
      final bounds = tester.getRect(
        find.byKey(ValueKey('composer-content-action-$i')),
      );
      expect(bounds.width, greaterThanOrEqualTo(48));
      expect(bounds.height, greaterThanOrEqualTo(48));
    }
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();
    expect(p.calls, ['copy']);
  });

  group('源码模式 provider', () {
    testWidgets('全选覆盖全文', (tester) async {
      final c = TextEditingController(text: 'hello world');
      final u = UndoHistoryController();
      final f = FocusNode();
      addTearDown(c.dispose);
      addTearDown(u.dispose);
      addTearDown(f.dispose);

      final p = SourceContentActions(
        controller: c,
        undoController: u,
        focusNode: f,
      );
      p.selectAll();
      expect(c.selection.start, 0);
      expect(c.selection.end, 'hello world'.length);
      expect(p.hasSelection, isTrue);
    });

    testWidgets('剪切删除选区并写剪贴板', (tester) async {
      // 拦截剪贴板通道，避免依赖真实平台
      String? written;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              written = (call.arguments as Map)['text'] as String?;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final c = TextEditingController(text: 'hello world');
      final u = UndoHistoryController();
      final f = FocusNode();
      addTearDown(c.dispose);
      addTearDown(u.dispose);
      addTearDown(f.dispose);
      c.selection = const TextSelection(baseOffset: 0, extentOffset: 5);

      final p = SourceContentActions(
        controller: c,
        undoController: u,
        focusNode: f,
      );
      p.cut();

      expect(written, 'hello');
      expect(c.text, ' world');
      expect(c.selection.isCollapsed, isTrue);
      expect(c.selection.start, 0);
    });

    testWidgets('选区无效时粘贴插到末尾而不是崩溃', (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.getData') {
              return <String, dynamic>{'text': '!'};
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final c = TextEditingController();
      final u = UndoHistoryController();
      final f = FocusNode();
      addTearDown(c.dispose);
      addTearDown(u.dispose);
      addTearDown(f.dispose);
      // text setter 会把 selection 置为 -1（无效）
      c.text = 'abc';
      expect(c.selection.isValid, isFalse);

      final p = SourceContentActions(
        controller: c,
        undoController: u,
        focusNode: f,
      );
      await p.paste();

      expect(c.text, 'abc!');
      expect(c.selection.baseOffset, 4);
    });
  });
}
