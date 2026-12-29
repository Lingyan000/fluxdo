import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

void main() {
  test('同宽手机和窄桌面都用单栏，输入决定锚点与默认热区', () {
    const size = Size(390, 844);
    const phone = FluxAdaptive(
      viewport: size,
      platform: TargetPlatform.android,
      input: FluxInput.touchOnly,
    );
    const desktop = FluxAdaptive(
      viewport: size,
      platform: TargetPlatform.windows,
      input: FluxInput.desktop,
    );
    for (final value in [phone, desktop]) {
      expect(value.navigation, FluxNavigation.bottom);
      expect(value.canSplit(masterWidth: 380, minDetailWidth: 400), isFalse);
    }
    expect(phone.presentation.useAnchoredPanel, isFalse);
    expect(phone.presentation.useDialog, isFalse);
    expect(phone.density.minTarget, 48);
    expect(desktop.presentation.useAnchoredPanel, isTrue);
    expect(desktop.presentation.useDetailPage, isTrue);
    expect(desktop.density.minTarget, 40);
    expect(desktop.input.keyboard, isTrue);
    expect(desktop.usesMetaKey, isFalse);
  });

  test('平板分栏取决于内容要求，混合输入保留触控尺寸', () {
    const tablet = FluxAdaptive(
      viewport: Size(800, 1100),
      platform: TargetPlatform.iOS,
      input: FluxInput.mixed,
    );
    expect(tablet.canSplit(masterWidth: 380, minDetailWidth: 420), isTrue);
    expect(tablet.canSplit(masterWidth: 440, minDetailWidth: 480), isFalse);
    expect(tablet.navigation, FluxNavigation.rail);
    expect(tablet.presentation.useAnchoredPanel, isTrue);
    expect(tablet.density.minTarget, 48);
    expect(tablet.usesMetaKey, isTrue);
  });

  test('低矮横屏减少常驻导航，锚点需满足宽高下限', () {
    const small = FluxAdaptive(
      viewport: Size(568, 280),
      platform: TargetPlatform.android,
      input: FluxInput.touchOnly,
    );
    expect(small.navigation, FluxNavigation.menu);
    expect(small.presentation.useDialog, isTrue);
    for (final size in [
      const Size(319, 600),
      const Size(640, 239),
      const Size(320, 240),
    ]) {
      final policy = FluxPresentation(available: size, preciseInput: true);
      expect(policy.useAnchoredPanel, size == const Size(320, 240));
    }
  });

  testWidgets('局部视口不覆盖输入、就近的密度和减弱动态', (tester) async {
    late FluxAdaptive local;
    late FluxAdaptive window;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(1200, 800),
          disableAnimations: true,
        ),
        child: FluxAdaptiveScope(
          platform: TargetPlatform.macOS,
          input: FluxInput.mixed,
          child: FluxTheme(
            data: testTheme.copyWith(density: FluxDensity.compact),
            child: Builder(
              builder: (context) {
                window = FluxAdaptive.of(context);
                local = FluxAdaptive.of(
                  context,
                  viewport: const Size(390, 700),
                );
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      ),
    );
    expect(window.navigation, FluxNavigation.rail);
    expect(local.navigation, FluxNavigation.bottom);
    expect(local.density, FluxDensity.compact);
    expect(local.motion, FluxMotionPreference.reduced);
    expect(local.input.touch, isTrue);
    expect(local.presentation.useAnchoredPanel, isTrue);
    expect(local.usesMetaKey, isTrue);
  });

  testWidgets('鼠标热插拔与键盘独立，移动指针不重建订阅者', (tester) async {
    final seen = <FluxInput>[];
    await tester.pumpWidget(
      FluxInputTracker(
        platform: TargetPlatform.iOS,
        child: Builder(
          builder: (context) {
            seen.add(FluxAdaptiveScope.maybeOf(context)!.input);
            return const SizedBox.expand();
          },
        ),
      ),
    );
    expect(seen.single, FluxInput.touchOnly);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(16, 16));
    await tester.pump();
    expect(seen.last, const FluxInput(touch: true, pointer: true));
    for (var i = 0; i < 12; i++) {
      await mouse.moveTo(Offset(i * 10, 20));
      await tester.pump();
    }
    expect(seen, hasLength(2));
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.pump();
    expect(seen.last, FluxInput.mixed);
    await mouse.removePointer();
    await tester.pump();
    expect(seen.last, const FluxInput(touch: true, keyboard: true));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await mouse.addPointer();
    await mouse.removePointer();
    expect(tester.takeException(), isNull);
  });

  testWidgets('触屏桌面完成首次触控或笔操作后仍有键鼠', (tester) async {
    final seen = <FluxInput>[];
    await tester.pumpWidget(
      FluxInputTracker(
        platform: TargetPlatform.linux,
        child: Builder(
          builder: (context) {
            seen.add(FluxAdaptiveScope.maybeOf(context)!.input);
            return const SizedBox.expand();
          },
        ),
      ),
    );
    expect(seen.single, FluxInput.desktop);
    await tester.tapAt(const Offset(45, 45));
    await tester.pump();
    expect(seen.last, FluxInput.mixed);
    await tester.tapAt(const Offset(45, 45));
    await tester.pump();
    expect(seen, hasLength(2));
    final pen = await tester.startGesture(
      const Offset(60, 30),
      kind: PointerDeviceKind.stylus,
    );
    await pen.up();
    await tester.pump();
    expect(seen.last.stylus, isTrue);
    expect(seen.last.keyboard, isTrue);
    expect(seen.last.pointer, isTrue);
    expect(seen.last.defaultDensity, FluxDensity.touch);
  });
}
