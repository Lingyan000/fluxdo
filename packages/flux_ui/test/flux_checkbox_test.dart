import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/gestures.dart' show kPressTimeout;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

void main() {
  final control = find.byType(FluxCheckbox);
  final row = find.byType(FluxCheckboxRow);
  final indicator = find.byType(FluxCheckboxIndicator);

  testWidgets('触控和紧凑密度分别使用 26 和 20 的圆形标记，热区独立保留', (tester) async {
    for (final density in FluxDensity.values) {
      final size = density == FluxDensity.touch ? 26.0 : 20.0;
      await tester.pumpWidget(
        progressHost(
          FluxTheme(
            data: testTheme.copyWith(density: density),
            child: Column(
              children: [
                FluxCheckbox(value: true, onChanged: (_) {}),
                FluxCheckboxRow(
                  title: const Text('已解决'),
                  value: true,
                  onChanged: (_) {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(control), Size.square(density.minTarget));
      expect(tester.getCenter(control), tester.getCenter(indicator.first));
      expect(indicator, findsNWidgets(2));
      for (final mark in [indicator.first, indicator.last]) {
        expect(tester.getSize(mark), Size.square(size));
        expect(
          mark,
          paints..path(
            color: testTheme.colors.selected,
            includes: [Offset(1, size / 2), Offset(size / 2, 1)],
            excludes: const [Offset(2, 2)],
          ),
        );
      }
    }
  });

  testWidgets('独立标记可定制尺寸，复选框和整行透传轮廓、描边与选中色', (tester) async {
    const shape = RoundedRectangleBorder();
    const side = BorderSide(color: Color(0xff9e311f), width: 2);
    const color = Color(0xff156196);
    await tester.pumpWidget(
      progressHost(
        Column(
          children: [
            const FluxCheckboxIndicator(value: true, size: 32),
            FluxCheckbox(
              density: FluxDensity.compact,
              value: true,
              shape: shape,
              side: side,
              activeColor: color,
              onChanged: (_) {},
            ),
            FluxCheckboxRow(
              title: const Text('只搜标题'),
              value: true,
              shape: shape,
              side: side,
              activeColor: color,
              onChanged: (_) {},
            ),
          ],
        ),
      ),
    );
    expect(tester.getSize(indicator.first), const Size.square(32));
    expect(tester.getSize(indicator.at(1)), const Size.square(20));
    for (final mark in [indicator.at(1), indicator.last]) {
      expect(tester.widget<FluxCheckboxIndicator>(mark).side, side);
      expect(mark, paints..path(color: color, includes: const [Offset(1, 1)]));
    }
  });

  testWidgets('混合态行只有一个复选语义，标题、说明和标记均请求全选，等待宿主确认', (tester) async {
    final changes = <bool>[];
    Widget host({required bool mixed, bool enabled = true}) => progressHost(
      FluxCheckboxRow(
        title: const Text('全选'),
        subtitle: const Text('全部分类'),
        controlPosition: FluxControlPosition.leading,
        value: !mixed,
        mixed: mixed,
        onChanged: enabled ? changes.add : null,
      ),
    );
    await tester.pumpWidget(host(mixed: true));
    expect(
      tester.getCenter(indicator).dx,
      lessThan(tester.getTopLeft(find.text('全选')).dx),
    );
    final rowLabel = find.bySemanticsLabel(RegExp(r'全选\s*全部分类'));
    final semantics = tester.getSemantics(rowLabel);
    expect(semantics.childrenCount, 0);
    expect(
      semantics,
      isSemantics(
        hasCheckedState: true,
        isCheckStateMixed: true,
        hasTapAction: true,
      ),
    );
    await tester.tap(find.text('全选'));
    await tester.tap(find.text('全部分类'));
    await tester.tap(indicator);
    await tester.pumpAndSettle();
    expect(changes, [true, true, true]);
    expect(tester.getSemantics(rowLabel), isSemantics(isCheckStateMixed: true));
    expect(tester.widget<FluxCheckboxIndicator>(indicator).mixed, isTrue);
    await tester.pumpWidget(host(mixed: false));
    await tester.tap(row);
    expect(changes.last, isFalse);
    await tester.pumpWidget(host(mixed: false, enabled: false));
    await tester.pumpAndSettle();
    await tester.tap(row);
    expect(changes, [true, true, true, false]);
    expect(tester.widget<FluxCheckboxIndicator>(indicator).enabled, isFalse);
    expect(
      tester.getSemantics(rowLabel),
      isSemantics(isChecked: true, isEnabled: false, hasTapAction: false),
    );
  });

  testWidgets('独立复选框支持键盘与混合语义，禁用后不响应激活', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    final changes = <bool>[];
    Widget host(bool enabled) => progressHost(
      FluxCheckbox(
        value: false,
        mixed: true,
        semanticLabel: '选择分类',
        focusNode: focus,
        onChanged: enabled ? changes.add : null,
      ),
    );
    await tester.pumpWidget(host(true));
    final label = find.bySemanticsLabel('选择分类');
    expect(
      tester.getSemantics(label),
      isSemantics(label: '选择分类', isCheckStateMixed: true),
    );
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(changes, [true, true]);
    await tester.pumpWidget(host(false));
    await tester.pumpAndSettle();
    await tester.tap(control);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(changes, [true, true]);
    expect(
      tester.getSemantics(label),
      isSemantics(
        isCheckStateMixed: true,
        isEnabled: false,
        hasTapAction: false,
      ),
    );
  });

  testWidgets('按下只缩小标记，取消后恢复，行标题和热区不移动', (tester) async {
    final changes = <bool>[];
    for (final standalone in [true, false]) {
      await tester.pumpWidget(
        progressHost(
          standalone
              ? FluxCheckbox(value: false, onChanged: changes.add)
              : FluxCheckboxRow(
                  title: const Text('全选'),
                  value: false,
                  onChanged: changes.add,
                ),
        ),
      );
      final target = standalone ? control : row;
      final hit = tester.getRect(target);
      final title = standalone ? null : tester.getRect(find.text('全选'));
      final mark = tester.getCenter(indicator);
      double scale() => tester
          .widget<ScaleTransition>(
            find.descendant(of: target, matching: find.byType(ScaleTransition)),
          )
          .scale
          .value;
      final press = await tester.startGesture(hit.center);
      await tester.pump(kPressTimeout);
      await tester.pump(const Duration(milliseconds: 48));
      expect(scale(), lessThan(1));
      expect(tester.getRect(target), hit);
      expect(tester.getCenter(indicator).dx, closeTo(mark.dx, .01));
      if (title != null) expect(tester.getRect(find.text('全选')), title);
      await press.cancel();
      await tester.pumpAndSettle();
      expect(scale(), closeTo(1, .01));
      expect(changes, isEmpty);
    }
  });

  testWidgets('选中动画持续 300ms，减弱动效时两种信号都可立即切换', (tester) async {
    Future<void> show(
      bool value, [
      MediaQueryData media = const MediaQueryData(),
    ]) => tester.pumpWidget(
      progressHost(
        MediaQuery(
          data: media,
          child: FluxCheckboxIndicator(value: value),
        ),
      ),
    );
    await show(false);
    await show(true);
    await tester.pump(const Duration(milliseconds: 299));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pump(const Duration(milliseconds: 2));
    expect(tester.hasRunningAnimations, isFalse);
    for (final media in const [
      MediaQueryData(reduceMotion: true),
      MediaQueryData(disableAnimations: true),
    ]) {
      await show(false, media);
      expect(tester.hasRunningAnimations, isFalse);
      await show(true, media);
      expect(tester.hasRunningAnimations, isFalse);
      expect(indicator, paints..path(color: testTheme.colors.selected));
    }
  });
}
