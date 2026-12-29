import 'dart:ui' show FrameTiming;

import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/app_localizations.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart' show timeDilation;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/flux_ui_gallery/gallery.dart';
import '../../tool/flux_ui_gallery/performance.dart';

Future<void> _open(
  WidgetTester tester, {
  Size size = const Size(1320, 840),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(TranslationProvider(child: const FluxGallery()));
  await tester.pumpAndSettle();
}

Finder _preview(Finder matcher) =>
    find.descendant(of: find.byType(GalleryPreviewScope), matching: matcher);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('同宽切换平台和输入，热区、菜单位置、快捷键随各自的策略变化', (tester) async {
    await _open(tester);
    await _tap(tester, find.text(t.gallery_adaptive).first);
    await _tap(tester, find.text(t.gallery_phone));
    final trigger = _preview(find.textContaining(t.gallery_tryPanel));
    final close = _preview(find.text(t.common_close));
    FluxAdaptive snapshot() => FluxAdaptive.of(tester.element(trigger));
    expect(snapshot().viewport, const Size(390, 844));
    expect(snapshot().input, FluxInput.touchOnly);
    expect(snapshot().density.minTarget, 48);
    await _tap(tester, trigger);
    final bottom = tester.getCenter(close).dy;
    expect(_preview(find.text(t.gallery_sheet)), findsNWidgets(2));
    await _tap(tester, close);
    final sliderTab = _preview(find.byTooltip(t.gallery_slider));
    expect(tester.getCenter(sliderTab).dy, greaterThan(bottom));
    await _tap(tester, sliderTab);
    final slider = _preview(find.byType(FluxSlider)).first;
    await tester.tapAt(tester.getRect(slider).centerRight - const Offset(4, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<FluxSlider>(slider).value, 1.4);

    await _tap(tester, find.byTooltip(t.gallery_platform));
    await _tap(tester, find.text('Windows'));
    expect(snapshot().viewport, const Size(390, 844));
    expect(snapshot().input, FluxInput.desktop);
    expect(snapshot().density.minTarget, 40);
    expect(find.textContaining('Ctrl + K'), findsOneWidget);
    await _tap(tester, trigger);
    expect(_preview(find.text(t.gallery_anchor)), findsNWidgets(2));
    expect(tester.getCenter(close).dy, lessThan(bottom - 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(close, findsNothing);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(close, findsOneWidget);
    await _tap(tester, close);

    await _tap(tester, find.byTooltip(t.gallery_input));
    await _tap(tester, find.text(t.gallery_mixed));
    expect(snapshot().input, FluxInput.mixed);
    expect(snapshot().density.minTarget, 48);
    await _tap(tester, find.text(t.gallery_tablet));
    expect(snapshot().platform, TargetPlatform.windows);
    expect(snapshot().input, FluxInput.mixed);
    expect(snapshot().navigation, FluxNavigation.rail);
    expect(
      tester.getCenter(sliderTab).dx,
      lessThan(tester.getTopLeft(trigger).dx),
    );
    expect(tester.widget<FluxSlider>(slider).value, 1.4);
    await _tap(tester, find.byTooltip(t.gallery_rotate));
    expect(snapshot().viewport, const Size(1100, 800));
    await _tap(tester, find.byTooltip(t.gallery_platform));
    await _tap(tester, find.text('iOS'));
    expect(find.textContaining('⌘ K'), findsOneWidget);
    await _tap(tester, find.text(t.gallery_compact));
    expect(snapshot().density.minTarget, 40);
    expect(snapshot().input, FluxInput.mixed);
    await _tap(tester, find.byTooltip(t.gallery_input));
    await _tap(tester, find.text(t.gallery_touchOnly));
    await _tap(tester, trigger);
    expect(_preview(find.text(t.gallery_dialog)), findsNWidgets(2));
    await _tap(tester, close);
    await _tap(tester, find.byTooltip(t.gallery_reset));
    expect(snapshot().input, FluxInput.touchOnly);
    expect(snapshot().density.minTarget, 48);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('模拟视口内输入、移动下拉焦点和切换设备保留同一份值', (tester) async {
    await _open(tester);
    await _tap(tester, find.text(t.gallery_fields).first);
    await _tap(tester, find.text(t.gallery_desktop));
    final input = _preview(find.byType(EditableText));
    final dropdown = _preview(find.byType(FluxDropdown<int>));
    final checkbox = _preview(find.byType(FluxCheckboxRow));
    await tester.enterText(input, 'Flux');
    await tester.pumpAndSettle();
    await _tap(tester, checkbox);
    expect(tester.widget<FluxCheckboxRow>(checkbox).value, isTrue);
    await _tap(tester, dropdown);
    final candidate = _preview(find.text(t.search_sortLikes));
    expect(candidate, findsOneWidget);
    final preview = tester.getRect(find.byType(GalleryPreviewScope));
    expect(preview.contains(tester.getCenter(candidate)), isTrue);
    expect(
      tester.getCenter(candidate).dy,
      greaterThan(tester.getBottomLeft(dropdown).dy),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(candidate, findsNothing);
    expect(tester.widget<FluxDropdown<int>>(dropdown).value, 0);
    await _tap(tester, dropdown);
    await _tap(tester, candidate);
    await _tap(tester, find.text(t.gallery_phone));
    expect(tester.widget<EditableText>(input).controller.text, 'Flux');
    expect(tester.widget<FluxCheckboxRow>(checkbox).value, isTrue);
    expect(tester.widget<FluxDropdown<int>>(dropdown).value, 2);
    await _tap(tester, dropdown);
    await _tap(tester, find.text(t.gallery_disabled));
    expect(_preview(find.text(t.search_sortLatestTopic)), findsNothing);
    expect(tester.widget<FluxDropdown<int>>(dropdown).enabled, isFalse);
    expect(tester.widget<FluxCheckboxRow>(checkbox).onChanged, isNull);
    await _tap(tester, find.byTooltip(t.gallery_reset));
    expect(tester.widget<EditableText>(input).controller.text, isEmpty);
    expect(tester.widget<FluxDropdown<int>>(dropdown).value, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('三种进度反馈共享比例，切换到加载时只在可见预览调度', (tester) async {
    await _open(tester);
    await _tap(tester, find.text(t.gallery_progress).first);
    final spinner = _preview(find.byType(FluxSpinner));
    expect(tester.widget<FluxSpinner>(spinner).progress, 1);
    await tester.tap(_preview(find.text(t.gallery_indeterminate)));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.widget<FluxSpinner>(spinner).progress, isNull);
    expect(tester.hasRunningAnimations, isTrue);
    await _tap(tester, find.text(t.gallery_button).first);
    expect(spinner, findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('按钮组预览使用实际联排控件，切换预设后保留选择', (tester) async {
    await _open(tester);
    await _tap(tester, find.text(t.gallery_group).first);
    final group = _preview(find.byType(FluxButtonGroup<int>));
    await _tap(tester, _preview(find.text(t.gallery_popular)));
    await _tap(tester, find.text(t.gallery_phone));
    expect(tester.widget<FluxButtonGroup<int>>(group).selected, 1);
    await _tap(tester, find.text(t.gallery_disabled));
    await tester.tapAt(tester.getCenter(_preview(find.text(t.gallery_latest))));
    await tester.pumpAndSettle();
    expect(tester.widget<FluxButtonGroup<int>>(group).selected, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('预览密度、圆角、字号和明暗只改变展示，操作值保留，重置时清空', (tester) async {
    await _open(tester);
    final toggle = _preview(find.byType(FluxSwitch)).first;
    expect(tester.widget<FluxSwitch>(toggle).value, isTrue);
    await _tap(tester, toggle);
    expect(tester.widget<FluxSwitch>(toggle).value, isFalse);
    await _tap(tester, find.text(t.gallery_compact));
    await _tap(tester, find.text(t.gallery_square));
    await _tap(tester, find.byTooltip(t.appearance_modeDark));
    final theme = FluxTheme.of(tester.element(toggle));
    expect(theme.density, FluxDensity.compact);
    expect(theme.shapes.max, 0);
    expect(theme.brightness, Brightness.dark);
    expect(tester.widget<FluxSwitch>(toggle).value, isFalse);
    final scale = find.byWidgetPredicate(
      (w) => w is FluxSlider && w.semanticLabel == t.gallery_fontScale,
    );
    await tester.tapAt(tester.getRect(scale).centerRight - const Offset(2, 0));
    await tester.pumpAndSettle();
    expect(MediaQuery.textScalerOf(tester.element(toggle)).scale(10), 20);
    expect(MediaQuery.textScalerOf(tester.element(scale)).scale(10), 10);
    await _tap(tester, find.byTooltip(t.gallery_reset));
    expect(tester.widget<FluxSwitch>(toggle).value, isTrue);
    expect(FluxTheme.of(tester.element(toggle)).density, FluxDensity.touch);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('桌面样例在窄窗中按真实宽度布局，缩放后滑杆气泡跟随鼠标', (tester) async {
    await _open(tester);
    await _tap(tester, find.text(t.gallery_slider).first);
    final slider = _preview(find.byType(FluxSlider)).first;
    for (final (name, width) in [
      (t.gallery_phone, 390),
      (t.gallery_tablet, 800),
      (t.gallery_desktop, 1200),
    ]) {
      await _tap(tester, find.text(name));
      expect(MediaQuery.sizeOf(tester.element(slider)).width, width);
    }
    final box = tester.renderObject<RenderBox>(slider);
    final travel = box.size.width - 16;
    Offset step(int index) =>
        box.localToGlobal(Offset(8 + travel * index / 12, box.size.height / 2));
    final drag = await tester.startGesture(
      step(4),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveTo(step(5));
    await tester.pump();
    final label = _preview(find.text('105%'));
    expect(label, findsNWidgets(2));
    final bubble = find.ancestor(
      of: label,
      matching: find.byType(CustomSingleChildLayout),
    );
    final floatingText = find.descendant(of: bubble, matching: label);
    expect(tester.getCenter(floatingText).dx, closeTo(step(5).dx, 1));
    expect(tester.getBottomLeft(floatingText).dy, lessThan(step(5).dy));
    await drag.up();
    await tester.pumpAndSettle();
    expect(label, findsOneWidget);
    await _tap(tester, find.byTooltip(t.gallery_actualSize));
    expect(tester.getSize(slider).width, greaterThan(1000));
    await _tap(tester, find.byTooltip(t.gallery_fitWidth));
    expect(label, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('导航切换、禁用与加载、慢放和减少动态，离开后还原全局监听和时钟', (tester) async {
    final speed = timeDilation;
    final previous = debugOnRebuildDirtyWidget;
    await _open(tester);
    await _tap(tester, find.byTooltip(t.gallery_pause));
    expect(debugOnRebuildDirtyWidget, previous);
    await _tap(tester, find.byTooltip(t.gallery_resume));
    expect(debugOnRebuildDirtyWidget, isNot(previous));
    await _tap(tester, find.text(t.gallery_button).first);
    await _tap(tester, find.text(t.common_save));
    expect(find.text(t.gallery_saved), findsOneWidget);
    await _tap(tester, find.text(t.gallery_disabled));
    expect(
      tester
          .widget<FluxButton>(_preview(find.byType(FluxButton)).first)
          .onPressed,
      isNull,
    );
    await tester.tap(find.text(t.gallery_loading));
    await tester.pump();
    expect(_preview(find.byType(FluxCircularProgress)), findsOneWidget);
    await _tap(tester, find.text(t.gallery_normal));
    expect(find.text(t.gallery_saved), findsOneWidget);
    await _tap(tester, find.text(t.gallery_spring).first);
    final spring = _preview(find.byType(FluxSelectionMotion));
    final damping = _preview(find.byType(FluxSlider)).first;
    await tester.tapAt(tester.getRect(damping).centerLeft);
    await tester.pumpAndSettle();
    final changed = tester.widget<FluxSelectionMotion>(spring).spring;
    expect(
      changed.damping,
      lessThan(FluxMotion.defaultSpatial.description.damping),
    );
    expect(changed.stiffness, FluxMotion.defaultSpatial.description.stiffness);
    expect(find.textContaining(t.gallery_peak), findsOneWidget);
    await _tap(tester, find.text('0.25×'));
    expect(timeDilation, speed * 4);
    await _tap(tester, find.byType(FluxSwitch));
    expect(MediaQuery.reduceMotionOf(tester.element(spring)), isTrue);
    await _tap(tester, find.text(t.gallery_replay));
    expect(tester.widget<FluxSelectionMotion>(spring).index, 1);
    await _tap(tester, find.text(t.gallery_overview).first);
    expect(find.text(t.gallery_saved), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(timeDilation, speed);
    expect(debugOnRebuildDirtyWidget, previous);
  });

  testWidgets('手机可用抽屉选择组件和编辑预览，切换宽度不溢出', (tester) async {
    await _open(tester, size: const Size(360, 740));
    await _tap(tester, find.byTooltip(t.gallery_catalog));
    await _tap(tester, find.text(t.gallery_radio).hitTestable().first);
    expect(_preview(find.byType(FluxListGroup)), findsOneWidget);
    expect(_preview(find.byType(FluxListItemSurface)), findsNWidgets(3));
    expect(_preview(find.byType(FluxRadioRow<int>)), findsNWidgets(3));
    await _tap(tester, find.byTooltip(t.gallery_preview));
    await _tap(tester, find.text(t.gallery_compact));
    await tester.tapAt(const Offset(4, 350));
    await tester.pumpAndSettle();
    final radio = _preview(find.byType(FluxRadioRow<int>)).first;
    expect(FluxTheme.of(tester.element(radio)).density, FluxDensity.compact);
    for (final width in [320.0, 820.0, 1120.0, 1440.0]) {
      tester.view.physicalSize = Size(width, 740);
      await tester.pumpAndSettle();
      expect(radio, findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('窄窗放大到两倍时，四种语言都能操作预览和性能栏', (tester) async {
    final original = LocaleSettings.currentLocale;
    addTearDown(() => LocaleSettings.setLocaleSync(original));
    await _open(tester);
    final scale = find.byWidgetPredicate(
      (w) => w is FluxSlider && w.semanticLabel == t.gallery_fontScale,
    );
    await tester.tapAt(tester.getRect(scale).centerRight - const Offset(2, 0));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(320, 700);
    for (final locale in AppLocale.values) {
      await tester.runAsync(() => LocaleSettings.setLocale(locale));
      await tester.pumpAndSettle();
      expect(find.byTooltip(t.gallery_catalog), findsOneWidget);
      expect(find.text(t.gallery_builds).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('采样栏刷新不带动示例重建，暂停后保留最后一次读数', (tester) async {
    await _open(tester);
    final control = _preview(find.byType(FluxSwitch)).first;
    final before = tester.widget<FluxSwitch>(control);
    void report(int us) {
      tester.platformDispatcher.onReportTimings?.call([
        for (var i = 0; i < 3; i++)
          FrameTiming(
            vsyncStart: 0,
            buildStart: 0,
            buildFinish: us,
            rasterStart: us,
            rasterFinish: us + 2300,
            rasterFinishWallTime: 10000,
          ),
      ]);
    }

    report(4100);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('4.10 ms'), findsOneWidget);
    expect(find.text('2.30 ms'), findsOneWidget);
    expect(tester.widget<FluxSwitch>(control), same(before));
    await _tap(tester, find.byTooltip(t.gallery_pause));
    report(5700);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('4.10 ms'), findsOneWidget);
    await _tap(tester, find.byTooltip(t.gallery_resume));
    report(5700);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('5.70 ms'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('按实际采样时间统计渲染帧数，分别取 UI 和光栅化的 P95', () {
    final frames = [
      for (var i = 1; i <= 20; i++)
        FrameTiming(
          vsyncStart: 0,
          buildStart: 0,
          buildFinish: i * 100,
          rasterStart: 2100,
          rasterFinish: 2100 + (21 - i) * 200,
          rasterFinishWallTime: 10000,
        ),
    ];
    final result = summarizeFrames(
      frames,
      const Duration(milliseconds: 500),
      15,
    );
    expect(result, (fps: 40.0, uiUs: 1900, rasterUs: 3800, rebuilds: 15));
  });
}
