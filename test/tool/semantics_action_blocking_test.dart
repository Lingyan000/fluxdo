import 'dart:ui' as ui;

import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/utils/scroll_semantics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SemanticsOwner owner;
  late SemanticsNode node;
  const scope = SemanticsTag('测试滚动列表');

  setUp(() {
    final original = SemanticsNode.actionBlockingUpdateScope;
    addTearDown(() => SemanticsNode.actionBlockingUpdateScope = original);
    SemanticsNode.actionBlockingUpdateScope = scope;
    owner = SemanticsOwner(onSemanticsUpdate: (update) => update.dispose());
    node = SemanticsNode.root(owner: owner)
      ..tags = {scope}
      ..rect = const Rect.fromLTWH(0, 0, 50, 50);
    addTearDown(owner.dispose);
  });

  SemanticsConfiguration text({bool blocked = false}) =>
      SemanticsConfiguration()
        ..isSemanticBoundary = true
        ..textDirection = TextDirection.ltr
        ..label = '正文'
        ..isBlockingUserActions = blocked;

  void send(SemanticsConfiguration config) {
    node.updateWith(config: config);
    owner.sendSemanticsUpdate();
    expect(node.debugIsDirty, isFalse);
  }

  test('未启用时沿用框架原有的更新规则且不包装列表', () {
    SemanticsNode.actionBlockingUpdateScope = null;
    const child = SizedBox();
    expect(scopeScrollSemantics(child), same(child));
    send(text());
    node.updateWith(config: text(blocked: true));
    expect(node.debugIsDirty, isTrue);
  });

  test('只对标记下的后代去重，相邻子树沿用原行为', () {
    node.tags = null;
    SemanticsNode makeChild() => SemanticsNode()
      ..rect = const Rect.fromLTWH(0, 0, 40, 40)
      ..updateWith(config: text());
    final leaf = makeChild();
    final list = makeChild()
      ..tags = {scope}
      ..updateWith(config: text(), childrenInInversePaintOrder: [leaf]);
    final other = makeChild();
    node.updateWith(config: text(), childrenInInversePaintOrder: [list, other]);
    owner.sendSemanticsUpdate();
    leaf.updateWith(config: text(blocked: true));
    other.updateWith(config: text(blocked: true));
    expect(leaf.debugIsDirty, isFalse);
    expect(other.debugIsDirty, isTrue);
  });

  testWidgets('列表内跨语义边界保留标记，不影响列表外文本', (tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: [
            Expanded(
              child: scopeScrollSemantics(
                ListView(children: const [Text('列表内')]),
              ),
            ),
            const Text('列表外'),
          ],
        ),
      ),
    );
    bool tagged(String label) {
      SemanticsNode? current = tester.getSemantics(find.text(label));
      while (current != null) {
        if (current.isTagged(scope)) return true;
        current = current.parent;
      }
      return false;
    }

    expect(tagged('列表内'), isTrue);
    expect(tagged('列表外'), isFalse);
  });

  test('纯文本不重复发送，但记录每次阻止与恢复', () {
    send(text());
    for (final blocked in [true, false]) {
      node.updateWith(config: text(blocked: blocked));
      expect(node.areUserActionsBlocked, blocked);
      expect(node.debugIsDirty, isFalse);
    }
  });

  test('点击和长按随滚动禁用与恢复，读屏焦点保留且使用最新回调', () {
    var calls = 0;
    SemanticsConfiguration interactive(bool blocked) => text(blocked: blocked)
      ..onTap = () {}
      ..onLongPress = () {}
      ..onDidGainAccessibilityFocus = () => calls++;

    send(interactive(false));
    node.updateWith(config: interactive(true));
    expect(node.debugIsDirty, isTrue);
    final blocked = node.getSemanticsData();
    expect(blocked.hasAction(ui.SemanticsAction.tap), isFalse);
    expect(blocked.hasAction(ui.SemanticsAction.longPress), isFalse);
    expect(
      blocked.hasAction(ui.SemanticsAction.didGainAccessibilityFocus),
      isTrue,
    );
    send(interactive(true));
    node.updateWith(config: interactive(false));
    expect(node.debugIsDirty, isTrue);
    final active = node.getSemanticsData();
    expect(active.hasAction(ui.SemanticsAction.tap), isTrue);
    expect(active.hasAction(ui.SemanticsAction.longPress), isTrue);

    send(text()..onDidGainAccessibilityFocus = () => calls++);
    node.updateWith(
      config: text(blocked: true)
        ..onDidGainAccessibilityFocus = () => calls += 2,
    );
    expect(node.debugIsDirty, isFalse);
    owner.performAction(node.id, ui.SemanticsAction.didGainAccessibilityFocus);
    expect(calls, 2);
  });

  test('阻止状态变化不能掩盖文案、标识、位置和滚动信息变化', () {
    for (final config in [
      text(blocked: true)..label = '新内容',
      text(blocked: true)..identifier = '新标识',
      text(blocked: true)..scrollIndex = 2,
      text(blocked: true)..locale = const Locale('zh'),
    ]) {
      send(text());
      node.updateWith(config: config);
      expect(node.debugIsDirty, isTrue);
    }
    send(text());
    node.rect = const Rect.fromLTWH(0, 8, 50, 50);
    node.updateWith(config: text(blocked: true));
    expect(node.debugIsDirty, isTrue);
  });

  test('父节点合并的后代操作同样受阻止状态控制', () {
    final child = SemanticsNode()
      ..rect = const Rect.fromLTWH(0, 0, 40, 40)
      ..updateWith(config: text()..onTap = () {});
    void merge(bool blocked) {
      node.updateWith(
        config: text(blocked: blocked)..isMergingSemanticsOfDescendants = true,
        childrenInInversePaintOrder: [child],
      );
    }

    merge(false);
    owner.sendSemanticsUpdate();
    expect(node.getSemanticsData().hasAction(ui.SemanticsAction.tap), isTrue);
    merge(true);
    expect(node.debugIsDirty, isTrue);
    expect(node.getSemanticsData().hasAction(ui.SemanticsAction.tap), isFalse);
  });
}
