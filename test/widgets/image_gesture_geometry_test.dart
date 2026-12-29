import 'dart:ui' as ui;

import 'package:extended_image_lite/extended_image_lite.dart';
import 'package:flux_ui/flux_ui.dart' show FluxTheme;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _makeImage(WidgetTester tester) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    const Rect.fromLTWH(0, 0, 800, 400),
    Paint()..color = const Color(0xFF000000),
  );
  final picture = recorder.endRecording();
  final image = await tester.runAsync(() => picture.toImage(800, 400));
  picture.dispose();
  addTearDown(image!.dispose);
  return image;
}

void _expectRect(Rect? actual, Rect expected) {
  expect(actual, isNotNull);
  expect(actual!.left, closeTo(expected.left, 0.001));
  expect(actual.top, closeTo(expected.top, 0.001));
  expect(actual.width, closeTo(expected.width, 0.001));
  expect(actual.height, closeTo(expected.height, 0.001));
}

void main() {
  testWidgets('滑退默认读取表面色，图片查看器指定的背景回调优先', (tester) async {
    Widget host({SlidePageBackgroundHandler? background}) => Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: const MediaQueryData(size: Size(400, 800)),
        child: ExtendedImageSlidePage(
            slidePageBackgroundHandler: background,
            child: const SizedBox.expand(),
          ),
      ),
    );
    await tester.pumpWidget(host());
    final slide = find.byType(ExtendedImageSlidePage);
    final colors = FluxTheme.of(tester.element(slide)).colors;
    Color? pageColor() => tester
        .widget<Container>(
          find.descendant(of: slide, matching: find.byType(Container)),
        )
        .color;
    expect(pageColor(), colors.surface);
    await tester.pumpWidget(host(background: (_, _) => colors.accent));
    expect(pageColor(), colors.accent);
  });

  for (final isolated in [false, true]) {
    testWidgets('绘制${isolated ? '独立分层' : '带偏移'}时图片范围包含父级位移和缩放', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(500, 900);
      addTearDown(tester.view.reset);
      final image = await _makeImage(tester);
      final controller = ImageGestureController();
      addTearDown(controller.dispose);
      final targetKey = GlobalKey();

      Widget build(Offset translation, double scale) {
        Widget raw = RawGestureImage(
          controller: controller,
          image: image,
          fit: BoxFit.contain,
        );
        if (isolated) raw = RepaintBoundary(child: raw);
        return Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned(
                left: 40,
                top: 60,
                width: 400,
                height: 800,
                child: Transform.translate(
                  offset: translation,
                  child: Transform.scale(scale: scale, child: raw),
                ),
              ),
              SizedBox.expand(key: targetKey),
            ],
          ),
        );
      }

      await tester.pumpWidget(build(Offset.zero, 1));
      final target = targetKey.currentContext!.findRenderObject()! as RenderBox;
      _expectRect(
        controller.imageRectIn(target),
        const Rect.fromLTWH(40, 360, 400, 200),
      );

      // 模拟画廊横向位移，控制器中的缩放和平移均未改变。
      await tester.pumpWidget(build(const Offset(100, 0), 1));
      _expectRect(
        controller.imageRectIn(target),
        const Rect.fromLTWH(140, 360, 400, 200),
      );

      // 模拟下滑关闭时图片外层同时平移和缩小。
      controller.updateSlide(const Offset(80, 120), 0.8);
      await tester.pumpWidget(
        build(controller.slideOffset, controller.slideScale),
      );
      _expectRect(
        controller.imageRectIn(target),
        const Rect.fromLTWH(160, 500, 320, 160),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      expect(controller.imageRectIn(target), isNull);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('缩放与平移尚未绘制时查询即匹配下一帧画布，且不修改手势状态', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    final image = await _makeImage(tester);
    final controller = ImageGestureController();
    addTearDown(controller.dispose);
    final targetKey = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          child: Stack(
            fit: StackFit.expand,
            children: [
              RawGestureImage(
                controller: controller,
                image: image,
                fit: BoxFit.contain,
              ),
              SizedBox.expand(key: targetKey),
            ],
          ),
        ),
      ),
    );
    final target = targetKey.currentContext!.findRenderObject()! as RenderBox;
    final raw = tester.renderObject<RenderRawGestureImage>(
      find.byType(RawGestureImage),
    );

    for (final (scale, offset) in [
      (2.0, const Offset(-400, 0)),
      (2.0, const Offset(-200, 0)),
      (1.0, Offset.zero),
    ]) {
      controller.details = GestureDetails(
        totalScale: scale,
        offset: offset,
        gestureDetails: controller.details,
      );
      final before = controller.details!.copy();
      final predicted = controller.imageRectIn(target);
      expect(controller.details, before, reason: '查询不能修改图片的缩放、边界或偏移');
      expect(
        raw,
        paints..something((method, arguments) {
          if (method != #drawImageRect) return false;
          _expectRect(predicted, arguments[2] as Rect);
          return true;
        }),
      );
      await tester.pump();
    }
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('缩略图交接与控制器更换后，只查询仍挂载的可见图片', (tester) async {
    final image = await _makeImage(tester);
    final first = ImageGestureController();
    final second = ImageGestureController();
    final opacity = AlwaysStoppedAnimation<double>(0);
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    final targetKey = GlobalKey();

    Widget build(ImageGestureController controller) => Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        fit: StackFit.expand,
        children: [
          RawGestureImage(
            controller: controller,
            image: image,
            fit: BoxFit.contain,
          ),
          Positioned(
            left: 100,
            top: 100,
            width: 100,
            height: 100,
            child: RawGestureImage(
              controller: controller,
              image: image,
              opacity: opacity,
              fit: BoxFit.contain,
            ),
          ),
          SizedBox.expand(key: targetKey),
        ],
      ),
    );

    await tester.pumpWidget(build(first));
    final target = targetKey.currentContext!.findRenderObject()! as RenderBox;
    _expectRect(
      first.imageRectIn(target),
      const Rect.fromLTWH(0, 100, 800, 400),
    );
    await tester.pumpWidget(build(second));
    expect(first.imageRectIn(target), isNull);
    _expectRect(
      second.imageRectIn(target),
      const Rect.fromLTWH(0, 100, 800, 400),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    expect(second.imageRectIn(target), isNull);
    expect(tester.takeException(), isNull);
  });
}
