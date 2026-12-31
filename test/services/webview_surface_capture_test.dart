import 'dart:ui' as ui;

import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/webview_surface_capture.dart';

void main() {
  Future<Uint8List> image(int width, int height) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawColor(FluxSwatches.red, BlendMode.src);
    canvas.drawRect(
      Rect.fromLTWH(0, height / 2, width.toDouble(), height / 2),
      Paint()..color = FluxSwatches.blue,
    );
    final picture = recorder.endRecording();
    final result = await picture.toImage(width, height);
    picture.dispose();
    try {
      final data = (await result.toByteData(format: ui.ImageByteFormat.png))!;
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      result.dispose();
    }
  }

  WebViewController page(
    WidgetTester tester,
    Future<Object?> Function(MethodCall) handler, {
    bool hcpp = false,
  }) {
    final controller = WebViewController.test();
    final channel = MethodChannel('fluxdo/webview/${controller.getViewId()}');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, handler);
    messenger.setMockMethodCallHandler(SystemChannels.platform_views_2, (
      call,
    ) async {
      expect(call.method, 'isSurfaceControlEnabled');
      return hcpp;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform_views_2, null);
    });
    return controller;
  }

  testWidgets('Android 无保活编号也按视口内逻辑坐标取色，横竖屏和越界区域均正确', (tester) async {
    final requests = <Map<Object?, Object?>>[];
    final controller = page(tester, (call) async {
      expect(call.method, 'pixels');
      final args = call.arguments as Map<Object?, Object?>;
      requests.add(args);
      final width = args['pixelWidth']! as int;
      final height =
          (width * (args['height']! as double) / (args['width']! as double))
              .round();
      final pixels = Uint8List(width * height * 4);
      for (var i = 0; i < pixels.length; i += 4) {
        pixels[i + (args['y'] == 0 ? 0 : 2)] = 255;
        pixels[i + 3] = 255;
      }
      return {'width': width, 'height': height, 'pixels': pixels};
    });
    expect(controller.getViewId(), isA<int>());
    await tester.runAsync(() async {
      for (final size in [const Size(400, 800), const Size(800, 400)]) {
        final viewport = const Offset(24, 56) & size;
        for (final (region, expected) in [
          (Rect.fromLTWH(24, 56, size.width, 24), const Color(0xffff0000)),
          (
            Rect.fromLTWH(24, viewport.bottom - 24, size.width, 24),
            const Color(0xff0000ff),
          ),
          (
            Rect.fromLTWH(8, viewport.bottom - 60, 100, 80),
            const Color(0xff0000ff),
          ),
        ]) {
          requests.clear();
          final bounds = viewport.intersect(region);
          final frame = (await WebViewSurfaceCapture.capture(
            controller: controller,
            platform: TargetPlatform.android,
            viewport: viewport,
            region: region,
            devicePixelRatio: 3,
            maxWidth: 48,
            unobscured: true,
          ))!;
          try {
            final rect = bounds.shift(-viewport.topLeft);
            expect(requests.single, {
              'x': rect.left,
              'y': rect.top,
              'width': rect.width,
              'height': rect.height,
              'pixelWidth': 48,
              'window': true,
            });
            expect(frame.globalBounds, bounds);
            expect(frame.image.width, 48);
            expect(frame.image.height, greaterThanOrEqualTo(1));
            expect((await frame.sampleColor())!.color, expected);
            expect(frame.colorSample, isNotNull);
            final decoded = await AdaptiveSurfaceColors.fromImage(frame.image);
            expect(decoded!.color, expected);
          } finally {
            frame.image.dispose();
          }
        }
      }
    });
  });

  testWidgets('同层遮挡禁止读窗口，空交集、窗口不可用或像素残缺时不重画', (tester) async {
    final requests = <Map<Object?, Object?>>[];
    final controller = page(tester, (call) async {
      expect(call.method, 'pixels');
      requests.add(call.arguments as Map<Object?, Object?>);
      if (requests.length == 1) return null;
      return {'width': 48, 'height': 3, 'pixels': Uint8List(4)};
    });
    for (final outside in [true, false, false]) {
      expect(
        await WebViewSurfaceCapture.capture(
          controller: controller,
          platform: TargetPlatform.android,
          viewport: const Rect.fromLTWH(0, 56, 400, 800),
          region: Rect.fromLTWH(outside ? 500 : 380, 700, 80, 80),
          devicePixelRatio: 3,
          maxWidth: 220,
        ),
        isNull,
      );
    }
    expect(requests, hasLength(2));
    expect(requests.first, {
      'x': 380.0,
      'y': 644.0,
      'width': 20.0,
      'height': 80.0,
      'pixelWidth': 60,
      'window': false,
    });
  });

  testWidgets('HCPP 的控件独立合成，取色只读取窗口内指定区域', (tester) async {
    final calls = <MethodCall>[];
    final controller = page(tester, (call) async {
      calls.add(call);
      return null;
    }, hcpp: true);
    expect(
      await WebViewSurfaceCapture.capture(
        controller: controller,
        platform: TargetPlatform.android,
        viewport: const Rect.fromLTWH(0, 56, 400, 800),
        region: const Rect.fromLTWH(40, 56, 320, 8),
        devicePixelRatio: 2,
        maxWidth: 160,
      ),
      isNull,
    );
    expect(calls.single.method, 'pixels');
    expect(calls.single.arguments, {
      'window': true,
      'pixelWidth': 160,
      'x': 40.0,
      'y': 0.0,
      'width': 320.0,
      'height': 8.0,
    });
  });

  testWidgets('普通混合合成停稳后只请求带遮挡检查的窗口取样，被拒时不重绘整页', (tester) async {
    final calls = <MethodCall>[];
    final controller = page(tester, (call) async {
      calls.add(call);
      return null;
    });
    expect(
      await WebViewBackdropSampler().capture(
        controller,
        const Rect.fromLTWH(0, 68, 320, 120),
        2,
        retained: null,
      ),
      isNull,
    );
    expect(calls.single.method, 'pixels');
    expect(calls.single.arguments, {
      'window': true,
      'guardOverlay': true,
      'pixelWidth': 96,
      'x': 0.0,
      'y': 68.0,
      'width': 320.0,
      'height': 120.0,
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
    '非 Android 平台的顶栏不请求窗口取样或回退到整页截图',
    (tester) async {
      final calls = <MethodCall>[];
      final controller = page(tester, (call) async {
        calls.add(call);
        return null;
      });
      expect(
        await WebViewBackdropSampler().capture(
          controller,
          const Rect.fromLTWH(0, 60, 320, 120),
          2,
          retained: null,
        ),
        isNull,
      );
      expect(calls, isEmpty);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    }),
  );

  testWidgets('只在首个监听至最后一个监听之间订阅原生重绘', (tester) async {
    final commands = <Object?>[];
    final controller = page(tester, (call) async {
      expect(call.method, 'watchFrames');
      commands.add(call.arguments);
      return null;
    });
    await tester.runAsync(() async {
      final changes = controller.frameChanges;
      expect(commands, isEmpty);
      final a = changes.listen((_) {});
      final b = controller.frameChanges.listen((_) {});
      await a.cancel();
      expect(commands, [true]);
      await b.cancel();
      expect(commands, [true, false]);
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('同一封面裁短后继续复用，切为暗色重播页才更新底图', (tester) async {
    var replay = false;
    final controller = page(tester, (call) async {
      final args = call.arguments as Map<Object?, Object?>;
      final top = (args['y'] as double).round();
      final h = (args['height'] as double).round();
      final pixels = Uint8List(96 * h * 4);
      for (var i = 0; i < 96 * h; i++) {
        pixels[4 * i] = replay ? 10 : (top + i ~/ 96 < 48 ? 60 : 220);
        pixels[4 * i + 3] = 255;
      }
      return {'width': 96, 'height': h, 'pixels': pixels};
    });
    await tester.runAsync(() async {
      final sampler = WebViewBackdropSampler();
      const full = Rect.fromLTWH(0, 0, 96, 90);
      const part = Rect.fromLTWH(0, 55, 96, 35);
      final cover = (await sampler.capture(
        controller,
        full,
        3,
        retained: null,
      ))!;
      cover.dispose();
      expect(
        await sampler.capture(controller, part, 3, retained: full),
        isNull,
      );
      replay = true;
      final current = (await sampler.capture(
        controller,
        part,
        3,
        retained: full,
      ))!;
      try {
        final pixels = (await current.toByteData())!;
        expect(pixels.getUint8(4 * (96 * 16 + 40)), closeTo(10, 2));
      } finally {
        current.dispose();
      }
      expect(
        await sampler.capture(controller, part, 3, retained: part),
        isNull,
      );
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('HCPP 顶栏只用 PixelCopy 取可见区域的小图，补画前模糊色块交界', (tester) async {
    final calls = <MethodCall>[];
    final controller = page(tester, (call) async {
      calls.add(call);
      const width = 96;
      const height = 54;
      final pixels = Uint8List(width * height * 4);
      for (var i = 0; i < width * height; i++) {
        pixels[i * 4 + (i % width < width ~/ 2 ? 0 : 2)] = 255;
        pixels[i * 4 + 3] = 255;
      }
      return {'width': width, 'height': height, 'pixels': pixels};
    }, hcpp: true);
    await tester.runAsync(() async {
      final backdrop = (await WebViewBackdropSampler().capture(
        controller,
        const Rect.fromLTWH(0, 60, 320, 180),
        2,
        retained: null,
      ))!;
      try {
        expect(calls.single.method, 'pixels');
        expect(calls.single.arguments, {
          'window': true,
          'pixelWidth': 96,
          'x': 0.0,
          'y': 60.0,
          'width': 320.0,
          'height': 180.0,
        });
        expect(backdrop.width, 96);
        expect(backdrop.height, 54);
        final rgba = (await backdrop.toByteData())!;
        final row = (backdrop.height ~/ 2) * backdrop.width * 4;
        final center = row + (backdrop.width ~/ 2) * 4;
        // 交界处应混合红蓝，远离交界处仍保留各自颜色。
        expect(rgba.getUint8(center), inInclusiveRange(60, 195));
        expect(rgba.getUint8(center + 2), inInclusiveRange(60, 195));
        expect(rgba.getUint8(center + 3), greaterThan(250));
        expect(rgba.getUint8(row), greaterThan(250));
        expect(
          rgba.getUint8(row + (backdrop.width - 1) * 4 + 2),
          greaterThan(250),
        );
      } finally {
        backdrop.dispose();
      }
    });
  });

  testWidgets('Windows 预览与裁剪只调用原生截图，不用 CDP 缩放正在显示的网页', (tester) async {
    final calls = <MethodCall>[];
    final controller = page(tester, (call) async {
      calls.add(call);
      return call.method == 'screenshot' ? Uint8List.fromList([1, 2]) : null;
    });
    final preview = await controller.takeScreenshot(
      screenshotConfiguration: const ScreenshotConfiguration(
        snapshotWidth: 320,
        compressFormat: CompressFormat.jpeg,
        quality: 75,
      ),
    );
    expect(preview, [1, 2]);
    await controller.takeScreenshot(
      screenshotConfiguration: const ScreenshotConfiguration(
        rect: Rect.fromLTWH(4, 32, 120, 48),
        snapshotWidth: 60,
      ),
    );
    await controller.takeScreenshot();
    expect(calls.map((call) => call.method), List.filled(3, 'screenshot'));
    expect(calls.first.arguments, {
      'snapshotWidth': 320,
      'jpeg': true,
      'quality': 75,
    });
    expect(calls[1].arguments, {
      'x': 4,
      'y': 32,
      'width': 120,
      'height': 48,
      'snapshotWidth': 60,
      'jpeg': false,
      'quality': 90,
    });
    expect(calls.last.arguments['snapshotWidth'], isNull);
    expect(calls.last.arguments['jpeg'], isFalse);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets(
    'WKWebView 保留局部截图并与 Android 共享取色接口',
    (tester) async {
      final calls = <MethodCall>[];
      await tester.runAsync(() async {
        final bytes = await image(48, 3);
        final controller = page(tester, (call) async {
          calls.add(call);
          return bytes;
        });
        expect(WebView.usesTexture, isFalse);
        expect(await controller.getFrameRevision(), isNull);
        expect(calls, isEmpty);
        final frame = (await WebViewSurfaceCapture.capture(
          controller: controller,
          platform: defaultTargetPlatform,
          viewport: const Rect.fromLTWH(0, 56, 400, 800),
          region: const Rect.fromLTWH(0, 832, 400, 24),
          devicePixelRatio: 3,
          maxWidth: 48,
        ))!;
        try {
          expect(calls.single.method, 'screenshot');
          final args = calls.single.arguments as Map;
          expect(args['x'], 0);
          expect(args['y'], 776);
          expect(args['width'], 400);
          expect(args['height'], 24);
          expect(args['snapshotWidth'], 16);
          expect(frame.colorSample, isNull);
          expect(await frame.sampleColor(), isNotNull);
        } finally {
          frame.image.dispose();
        }
      });
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );

  testWidgets(
    '桌面纹理与 Android 按当前页面查询版本，缺少接口时继续限频取样',
    (tester) async {
      var calls = 0;
      final controller = page(tester, (call) async {
        expect(call.method, 'frameRevision');
        if (++calls == 1) return 42;
        throw MissingPluginException();
      });
      expect(
        WebView.usesTexture,
        defaultTargetPlatform != TargetPlatform.android,
      );
      expect(await controller.getFrameRevision(), 42);
      expect(await controller.getFrameRevision(), isNull);
      expect(calls, 2);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
      TargetPlatform.linux,
    }),
  );
}
