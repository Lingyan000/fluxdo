import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';

import '../support/webview_messenger.dart';

void main() {
  for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
    testWidgets('${platform.name} 点击和重建不重复重设纹理尺寸，布局和 DPI 改变仍更新', (
      tester,
    ) async {
      final native = WebViewMessenger(platform);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      Future<void> scene(double width) async {
        await tester.pumpWidget(
          MediaQuery.fromView(
            view: tester.view,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                height: 240,
                child: WebView(config: WebViewConfig()),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
      }

      List<Object?> sizes() => [
        for (final call in native.calls('bounds'))
          [
            call.arguments['width'],
            call.arguments['height'],
            call.arguments['scale'],
          ],
      ];
      await scene(320);
      if (platform == TargetPlatform.windows) {
        for (final button in [kBackMouseButton, kForwardMouseButton]) {
          await tester.tapAt(
            const Offset(60, 100),
            kind: PointerDeviceKind.mouse,
            buttons: button,
          );
        }
        expect(
          native.calls('focus').where((e) => e.arguments == true),
          isEmpty,
        );
        expect(
          native.calls('pointer').where((e) => e.arguments['type'] == 'down'),
          isEmpty,
        );
      }
      for (var i = 0; i < 4; i++) {
        await tester.tapAt(
          const Offset(60, 100),
          kind: PointerDeviceKind.mouse,
        );
        await scene(320);
      }
      expect(
        native.calls('pointer').where((e) => e.arguments['type'] == 'down'),
        hasLength(4),
      );
      expect(sizes(), [
        [320, 240, 1],
      ]);
      await scene(420);
      for (final scale in [1.5, 2.0]) {
        tester.view.devicePixelRatio = scale;
        await tester.pump();
        await tester.pump();
      }
      expect(sizes(), [
        [320, 240, 1],
        [420, 240, 1],
        [420, 240, 1.5],
        [420, 240, 2],
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(native.closed, [native.id]);
    });
  }
}
