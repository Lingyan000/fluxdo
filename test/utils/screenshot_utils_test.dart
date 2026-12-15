import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/utils/long_screenshot_png.dart';
import 'package:fluxdo/utils/screenshot_utils.dart';
import 'package:image/image.dart' as img;

void main() {
  test('长图编码保留半透明像素，拒绝缺失或不完整的像素行', () async {
    Future<Uint8List> encode(int height, List<int> data) =>
        encodeLongScreenshot(
          width: 1,
          height: height,
          pixels: Stream.value(Uint8List.fromList(data)),
        );
    const pixel = [240, 120, 70, 128];
    final image = img.decodePng(await encode(1, pixel))!;
    expect(image.getPixel(0, 0).toList(), pixel);
    await expectLater(encode(2, pixel), throwsStateError);
    await expectLater(encode(1, [1, 2, 3]), throwsStateError);
  });

  testWidgets('长截图保留屏幕外内容、分块接缝和不足一行的底边', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SingleChildScrollView(
          child: Center(
            child: RepaintBoundary(
              key: key,
              child: const SizedBox(
                width: 375,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ColoredBox(
                      color: Color(0xffff0000),
                      child: SizedBox(height: 2048),
                    ),
                    ColoredBox(
                      color: Color(0xff00ff00),
                      child: SizedBox(height: 2048),
                    ),
                    ColoredBox(
                      color: Color(0xff0000ff),
                      child: SizedBox(height: 16.25),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final image = await tester.runAsync(() async {
      final bytes = await ScreenshotUtils.captureWidget(key);
      return img.decodePng(bytes!);
    });
    expect(image!.width, 750);
    expect(image.height, 8225);
    expect(image.getPixel(0, 0).r, 255);
    expect(image.getPixel(749, 4095).r, 255);
    expect(image.getPixel(749, 4096).g, 255);
    expect(image.getPixel(0, 8191).g, 255);
    expect(image.getPixel(0, 8192).b, 255);
    expect(image.getPixel(749, 8223).b, 255);
    expect(image.getPixel(749, 8224).b, 255);
  });
}
