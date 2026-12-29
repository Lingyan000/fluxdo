import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flux_ui/flux_ui_testing.dart';

// 常规 Transform.translate 会在绘制时折叠为偏移，这里显式提交合成层。
class _WithLayer extends SingleChildRenderObjectWidget {
  _WithLayer(this.create, {required super.child})
    : super(key: ObjectKey(create));
  final ContainerLayer Function() create;
  @override
  RenderObject createRenderObject(BuildContext context) => _PaintLayer(create);
}

class _PaintLayer extends RenderProxyBox {
  _PaintLayer(this.create);
  final ContainerLayer Function() create;
  @override
  bool get alwaysNeedsCompositing => true;
  @override
  void paint(PaintingContext context, Offset offset) {
    context.pushLayer(create(), super.paint, offset);
  }
}

void main() {
  testWidgets('圆角卡片与头像滚入顶栏时保留裁剪，局部合成与全窗一致', (tester) async {
    if (!ui.ImageFilter.isShaderFilterSupported) {
      markTestSkipped('需要开启 Impeller 才能验证局部取样');
      return;
    }
    const dpr = 3.0;
    tester.view.devicePixelRatio = dpr;
    tester.view.physicalSize = const Size(320, 480) * dpr;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    final scroll = ScrollController(initialScrollOffset: 100);
    addTearDown(scroll.dispose);
    final program = await tester.runAsync(() async {
      try {
        return await BarVariableBlur.load();
      } on Exception {
        return ui.FragmentProgram.fromAsset('shaders/bar_variable_blur.frag');
      }
    });
    BarRegionLayer region() => tester.layers.whereType<BarRegionLayer>().single;
    final translated = _WithLayer(
      () => TransformLayer(
        transform: Matrix4.translationValues(2.5, 3, 0),
        offset: const Offset(5, 26),
      ),
      child: const ColoredBox(color: Color(0xff0088ff)),
    );

    Future<void> show(ContainerLayer Function() create, Widget second) async {
      final page = FluxScaffold(
        appBar: const FluxPageBar(
          title: Text('列表'),
          backgroundMode: FluxBarBackground.blur,
        ),
        scrollBody: (top) => ListView(
          controller: scroll,
          padding: EdgeInsets.only(top: top),
          children: [
            SizedBox(height: 180, child: _WithLayer(create, child: translated)),
            SizedBox(height: 120, child: second),
            const SizedBox(height: 900),
          ],
        ),
      );
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: MediaQueryData.fromView(
              tester.view,
            ).copyWith(padding: const EdgeInsets.only(top: 28)),
            child: FluxTheme(
              data: FluxThemeData.standard(brightness: Brightness.dark),
              child: BarBlurScope(
                program: program,
                child: RepaintBoundary(key: key, child: page),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<Uint8List> capture() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(key),
      );
      return (await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: dpr);
        final bytes = (await image.toByteData())!.buffer.asUint8List();
        image.dispose();
        return bytes;
      }))!;
    }

    // 子图本身越过顶栏。绕开裁剪直接重放会使整个顶栏变黄。
    const overflow = RepaintBoundary(
      child: OverflowBox(
        minHeight: 560,
        maxHeight: 560,
        child: ColoredBox(color: Color(0xffffff00)),
      ),
    );
    final radius = BorderRadius.circular(20);
    OpacityLayer opaque() => OpacityLayer(alpha: 255);
    for (final clip in [
      const ClipRect(child: overflow),
      ClipRRect(borderRadius: radius, child: overflow),
      ClipRSuperellipse(borderRadius: radius, child: overflow),
      ClipRSuperellipse(
        borderRadius: radius,
        child: const Padding(
          padding: EdgeInsets.all(6),
          child: ClipOval(child: overflow),
        ),
      ),
    ]) {
      await show(opaque, clip);
      expect(region().variableSampled, isTrue);
      final edge =
          tester.getTopLeft(find.byWidget(clip)).dy - region().sample.bottom;
      for (final delta in [0.0, edge - .25 / dpr, edge + 20, edge + 82, 0.0]) {
        scroll.jumpTo(100 + delta);
        await tester.pump();
        expect(region().variableSampled, isTrue);
        final local = await capture();
        final end =
            ((region().visible.bottom + region().extension) * dpr).round() *
            tester.view.physicalSize.width.toInt() *
            4;
        // 普通容器没有视觉效果，但不会被展平，可作同场景全窗对照。
        await show(ContainerLayer.new, clip);
        expect(region().sampled, isFalse);
        final full = await capture();
        var maxDifference = 0;
        for (var i = 0; i < local.length; i++) {
          final diff = (local[i] - full[i]).abs();
          if (diff == 0) continue;
          if (i >= end) fail('正文像素发生变化，位置 $i');
          if (diff > maxDifference) maxDifference = diff;
        }
        expect(maxDifference, lessThanOrEqualTo(2), reason: '$clip @ $delta');
        await show(opaque, clip);
      }
    }

    for (final create in <ContainerLayer Function()>[
      () => OpacityLayer(alpha: 128),
      () => TransformLayer(transform: Matrix4.diagonal3Values(.9, .8, 1)),
    ]) {
      await show(create, const SizedBox.expand());
      expect(region().sampled, isFalse);
    }
    final backdrop = BackdropFilter(
      filter: ui.ImageFilter.blur(sigmaX: 8, sigmaY: 8),
      child: const SizedBox.expand(),
    );
    for (final clip in [
      ClipRect(child: backdrop),
      ClipRRect(borderRadius: radius, child: backdrop),
    ]) {
      await show(opaque, clip);
      expect(region().sampled, isFalse);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
