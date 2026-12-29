import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui_testing.dart';

/// 在真实页面滚入顶栏后，模拟充足的光栅预算。只有已提交的分支算生效，
/// 仅检查 BackdropFilter 会把普通固定模糊也当作成功。
Future<void> expectScrollingBarBlur(WidgetTester tester) async {
  Iterable<BarBackdropLayer> layers() =>
      tester.layers.whereType<BarBackdropLayer>();
  if (defaultTargetPlatform != TargetPlatform.android ||
      !ui.ImageFilter.isShaderFilterSupported) {
    expect(layers(), isEmpty);
    expect(find.byType(BackdropFilter), findsWidgets);
    return;
  }

  final timing = ui.FrameTiming(
    vsyncStart: 1,
    buildStart: 2,
    buildFinish: 3,
    rasterStart: 4,
    rasterFinish: 1204,
    rasterFinishWallTime: 1204,
  );
  await tester.runAsync(() async {
    tester.platformDispatcher.onReportTimings!(List.filled(12, timing));
    await Future<void>.delayed(Duration.zero);
  });
  for (var i = 0; i < 100 && layers().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(layers(), hasLength(1));
  expect(layers().single.variable, isTrue);
}
