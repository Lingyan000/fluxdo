import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/webview_surface_capture.dart';

void main() {
  Future<Uint8List> image(int width, int height) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawColor(Colors.red, BlendMode.src);
    canvas.drawRect(
      Rect.fromLTWH(0, height / 2, width.toDouble(), height / 2),
      Paint()..color = Colors.blue,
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

  testWidgets('HCPP 的控件独立合成，弹窗可直接读取干净的窗口', (tester) async {
    final calls = <MethodCall>[];
    final controller = page(tester, (call) async {
      calls.add(call);
      return null;
    }, hcpp: true);
    expect(
      await WebViewSurfaceCapture.androidSnapshot(controller, width: 360),
      isNull,
    );
    expect(calls.single.method, 'pixels');
    expect(calls.single.arguments, {'window': true, 'pixelWidth': 360});
  });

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
