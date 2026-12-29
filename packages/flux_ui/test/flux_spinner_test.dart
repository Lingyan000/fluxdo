import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

import 'support.dart';

void main() {
  for (final indicator in const [
    FluxSpinner(color: FluxSwatches.red),
    FluxCircularProgress(color: FluxSwatches.red),
    FluxLinearProgress(color: FluxSwatches.red),
  ]) {
    testWidgets('${indicator.runtimeType} 减少动态时保留可见静帧，恢复后继续', (tester) async {
      Future<void> pump(MediaQueryData data) => tester.pumpWidget(
        progressHost(MediaQuery(data: data, child: indicator)),
      );

      for (final data in const [
        MediaQueryData(reduceMotion: true),
        MediaQueryData(disableAnimations: true),
      ]) {
        await pump(data);
        expect(tester.hasRunningAnimations, isFalse);
        final widget = find.byWidget(indicator);
        expect(
          find.descendant(of: widget, matching: find.byType(CustomPaint)),
          paints..path(color: FluxSwatches.red),
        );
        expect(tester.getSemantics(widget).value, isEmpty);
        await pump(const MediaQueryData());
        expect(tester.hasRunningAnimations, isTrue);
      }
    });
  }

  testWidgets('标准分页加载完整周期保留留白且图形大于紧凑尺寸', (tester) async {
    await tester.pumpWidget(progressHost(const FluxSpinner.standard()));
    expect(tester.getSize(find.byType(FluxSpinner)), const Size(48, 48));
    final paintFinder = find.descendant(
      of: find.byType(FluxSpinner),
      matching: find.byType(CustomPaint),
    );
    // 在更大的透明画布上绘制，检查旋转和弹簧过冲时是否越出容器。
    var largestWidth = 0;
    for (var frame = 0; frame < 50; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
      final painter = tester.widget<CustomPaint>(paintFinder).painter!;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..translate(24, 24);
      painter.paint(canvas, const Size(48, 48));
      final picture = recorder.endRecording();
      final image = picture.toImageSync(96, 96);
      final bytes = await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      var minX = 96;
      var maxX = -1;
      for (var y = 0; y < 96; y++) {
        for (var x = 0; x < 96; x++) {
          if (bytes!.getUint8((y * 96 + x) * 4 + 3) < 16) continue;
          expect(x, inInclusiveRange(25, 70));
          expect(y, inInclusiveRange(25, 70));
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
        }
      }
      final width = maxX - minX + 1;
      expect(width, greaterThan(0));
      if (width > largestWidth) largestWidth = width;
      image.dispose();
      picture.dispose();
    }
    expect(largestWidth, greaterThan(24));
    expect(tester.takeException(), isNull);
  });

  testWidgets('形状加载在完整周期内正常绘制', (tester) async {
    await tester.pumpWidget(progressHost(const FluxSpinner()));

    // 覆盖多个 650ms 形状变化周期(含形状指针步进与闭环回绕),
    // 验证 7 段轮廓 的构造与路径生成都不抛错。
    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);

    // 自定义尺寸与颜色。
    await tester.pumpWidget(
      progressHost(const FluxSpinner(size: 16, color: FluxSwatches.white)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
  });

  testWidgets('确定态随进度绘制且不驱动帧，可与不定态互相切换', (tester) async {
    Future<void> pumpSpinner(double? progress) =>
        tester.pumpWidget(progressHost(FluxSpinner(progress: progress)));

    for (final progress in [0.0, 0.3, 0.5, 1.0, 1.6]) {
      await pumpSpinner(progress);
      expect(tester.hasRunningAnimations, isFalse);
    }
    await pumpSpinner(null);
    expect(tester.hasRunningAnimations, isTrue);
    expect(find.byType(FluxCircularProgress), findsNothing);
    await pumpSpinner(0.4);
    expect(tester.getSemantics(find.byType(FluxSpinner)).value, '40%');
    expect(tester.hasRunningAnimations, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('连续绘制和跳帧后处在同一轮廓和角度', (tester) async {
    Future<ui.Image> render(int frames, int ms) async {
      await tester.pumpWidget(progressHost(FluxSpinner(key: ValueKey(frames))));
      for (var i = 0; i < frames; i++) {
        await tester.pump(Duration(milliseconds: ms));
      }
      final painter = tester
          .widget<CustomPaint>(find.byType(CustomPaint))
          .painter!;
      final recorder = ui.PictureRecorder();
      painter.paint(Canvas(recorder), const Size.square(48));
      final picture = recorder.endRecording();
      final image = picture.toImageSync(48, 48);
      picture.dispose();
      return image;
    }

    final regular = await render(93, 50);
    final fast = await render(465, 10);
    final skipped = await render(1, 4650);
    addTearDown(regular.dispose);
    addTearDown(fast.dispose);
    addTearDown(skipped.dispose);
    await expectLater(skipped, matchesReferenceImage(regular));
    await expectLater(fast, matchesReferenceImage(regular));
  });

  testWidgets('主题装饰只接管等待，给出实际进度后静态绘制并保留语义', (tester) async {
    Future<void> pump(double? value) => tester.pumpWidget(
      progressHost(
        FluxSpinnerTheme(
          builder: (context, size, {color}) => const Text('等待'),
          child: FluxSpinner(size: 26, progress: value, semanticLabel: '上传'),
        ),
      ),
    );
    await pump(null);
    expect(find.text('等待'), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
    await pump(1.5);
    expect(find.text('等待'), findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
    final node = tester.getSemantics(find.byType(FluxSpinner));
    expect(node.label, '上传');
    expect(node.value, '100%');
    await pump(null);
    expect(find.text('等待'), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
  });
}
