import 'dart:ui' as ui;

import 'package:extended_image_lite/extended_image_lite.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
// workspace 统一提供 flutter_test。
// ignore: depend_on_referenced_packages
import 'package:flutter_test/flutter_test.dart';

const _surface = Color(0xfffafafa);

Widget _host({required Widget home, GlobalKey<NavigatorState>? navigatorKey}) =>
    WidgetsApp(
      color: _surface,
      navigatorKey: navigatorKey,
      pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
        settings: settings,
        pageBuilder: (context, _, _) => builder(context),
      ),
      home: home,
    );

Color _background(Offset offset, Size pageSize) =>
    defaultSlidePageBackgroundHandler(
      offset: offset,
      pageSize: pageSize,
      color: _surface,
    );

Future<ui.Image> _createSolidImage(
  WidgetTester tester,
  Color color, {
  int width = 32,
  int height = 32,
}) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await tester.runAsync(() => picture.toImage(width, height));
  picture.dispose();
  return image!;
}

class _ControllableStreamCompleter extends ImageStreamCompleter {
  int activeListenerCount = 0;

  void emitFrame(ui.Image image, {double scale = 1.0}) {
    setImage(ImageInfo(image: image, scale: scale));
  }

  void emitProgress(int received) {
    reportImageChunkEvent(
      ImageChunkEvent(cumulativeBytesLoaded: received, expectedTotalBytes: 100),
    );
  }

  @override
  void addListener(ImageStreamListener listener) {
    activeListenerCount++;
    super.addListener(listener);
  }

  @override
  void removeListener(ImageStreamListener listener) {
    activeListenerCount--;
    super.removeListener(listener);
  }
}

class _ControllableImageProvider
    extends ImageProvider<_ControllableImageProvider> {
  _ControllableImageProvider(this.completer);

  final _ControllableStreamCompleter completer;

  @override
  Future<_ControllableImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _ControllableImageProvider key,
    ImageDecoderCallback decode,
  ) => completer;

  @override
  void resolveStreamForKey(
    ImageConfiguration configuration,
    ImageStream stream,
    _ControllableImageProvider key,
    ImageErrorListener handleError,
  ) {
    // 绕过全局 ImageCache 的 _PendingImage 监听，精确观测 GestureImageView 自身订阅计数
    if (stream.completer == null) {
      stream.setCompleter(completer);
    }
  }
}

void main() {
  testWidgets('下载进度只更新进度层，延迟期间和显示后都不重建 Hero', (tester) async {
    final stream = _ControllableStreamCompleter();
    final controller = ImageGestureController();
    addTearDown(controller.dispose);
    var heroBuilds = 0;
    await tester.pumpWidget(
      _host(
        home: GestureImageView(
          controller: controller,
          image: _ControllableImageProvider(stream),
          placeholder: _ControllableImageProvider(
            _ControllableStreamCompleter(),
          ),
          heroBuilder: (child) {
            heroBuilds++;
            return child;
          },
          progressBuilder:
              (_, event) => Text('${event?.cumulativeBytesLoaded}'),
        ),
      ),
    );
    final initialBuilds = heroBuilds;
    for (var i = 1; i <= 10; i++) {
      stream.emitProgress(i);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.text('10'), findsNothing);
    expect(heroBuilds, initialBuilds);
    await tester.pump(const Duration(milliseconds: 70));
    expect(find.text('10'), findsOneWidget);
    final visibleBuilds = heroBuilds;
    stream.emitProgress(80);
    await tester.pump();
    expect(find.text('80'), findsOneWidget);
    expect(heroBuilds, visibleBuilds);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('切至 contentBuilder != null 时退订缩略图流并释放缩略图 ui.Image', (
    tester,
  ) async {
    final mainCompleter = _ControllableStreamCompleter();
    final placeholderCompleter = _ControllableStreamCompleter();
    final mainProvider = _ControllableImageProvider(mainCompleter);
    final placeholderProvider = _ControllableImageProvider(
      placeholderCompleter,
    );
    final controller = ImageGestureController();
    addTearDown(controller.dispose);

    final thumbImage = await _createSolidImage(tester, const Color(0xFF112233));
    addTearDown(() {
      if (!thumbImage.debugDisposed) thumbImage.dispose();
    });

    await tester.pumpWidget(
      _host(
        home: GestureImageView(
          image: mainProvider,
          placeholder: placeholderProvider,
          controller: controller,
        ),
      ),
    );
    placeholderCompleter.emitFrame(thumbImage.clone());
    await tester.pump();
    // 清理 completer 自身持有的 currentImage 句柄，由 GestureImageView 独占验证释放
    // （发射给 listener 时 completer 会 clone，因此直接观察 GestureImageView 的 RawGestureImage 句柄）
    final rawBefore = tester.widget<RawGestureImage>(
      find.byType(RawGestureImage),
    );
    final heldByView = rawBefore.image!;
    expect(placeholderCompleter.activeListenerCount, 1);
    expect(heldByView.debugDisposed, isFalse);

    // 切换为矢量 contentBuilder
    await tester.pumpWidget(
      _host(
        home: GestureImageView(
          image: mainProvider,
          placeholder: placeholderProvider,
          controller: controller,
          contentBuilder: (_, _) => const Text('vector'),
        ),
      ),
    );
    // 推进两帧让延迟清场的 _retireInfo 完成 dispose
    await tester.pump();
    await tester.pump();

    expect(find.text('vector'), findsOneWidget);
    expect(mainCompleter.activeListenerCount, 0);
    expect(placeholderCompleter.activeListenerCount, 0);
    expect(heldByView.debugDisposed, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('原图淡入完成后立即退订缩略图流并释放缩略图 ui.Image', (tester) async {
    final mainCompleter = _ControllableStreamCompleter();
    final placeholderCompleter = _ControllableStreamCompleter();
    final mainProvider = _ControllableImageProvider(mainCompleter);
    final placeholderProvider = _ControllableImageProvider(
      placeholderCompleter,
    );
    final controller = ImageGestureController();
    addTearDown(controller.dispose);

    final thumbSource = await _createSolidImage(tester, const Color(0xFF334455));
    final mainSource = await _createSolidImage(tester, const Color(0xFF667788));
    addTearDown(() {
      if (!thumbSource.debugDisposed) thumbSource.dispose();
      if (!mainSource.debugDisposed) mainSource.dispose();
    });

    await tester.pumpWidget(
      _host(
        home: GestureImageView(
          image: mainProvider,
          placeholder: placeholderProvider,
          controller: controller,
        ),
      ),
    );
    placeholderCompleter.emitFrame(thumbSource.clone());
    await tester.pump();
    final thumbHeld = tester
        .widget<RawGestureImage>(find.byType(RawGestureImage))
        .image!;
    expect(placeholderCompleter.activeListenerCount, 1);
    expect(thumbHeld.debugDisposed, isFalse);

    // 推送原图首帧并跑完 150ms 淡入动画
    mainCompleter.emitFrame(mainSource.clone());
    await tester.pump(); // 首帧渲染 + 排程 post-frame forward
    await tester.pump(const Duration(milliseconds: 50)); // 淡入进行中
    expect(placeholderCompleter.activeListenerCount, 1);

    await tester.pump(const Duration(milliseconds: 200)); // 淡入完成
    // 推进两帧让 _retireInfo 彻底释放旧缩略图 ImageInfo
    await tester.pump();
    await tester.pump();

    expect(placeholderCompleter.activeListenerCount, 0);
    expect(thumbHeld.debugDisposed, isTrue);
    final remainingRaw = tester.widget<RawGestureImage>(
      find.byType(RawGestureImage),
    );
    expect(remainingRaw.image!.debugDisposed, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('动图逐帧刷新仅局部重绘且尊重 TickerMode 启停', (tester) async {
    final mainCompleter = _ControllableStreamCompleter();
    final mainProvider = _ControllableImageProvider(mainCompleter);
    final controller = ImageGestureController();
    addTearDown(controller.dispose);

    final frames = <ui.Image>[
      for (final c in const [
        Color(0xFFFF0000),
        Color(0xFF00FF00),
        Color(0xFF0000FF),
        Color(0xFFFFFF00),
      ])
        await _createSolidImage(tester, c),
    ];
    addTearDown(() {
      for (final f in frames) {
        if (!f.debugDisposed) f.dispose();
      }
    });

    var outerHeroBuilds = 0;
    Widget buildTree({required bool tickerEnabled}) {
      return _host(
        home: TickerMode(
          enabled: tickerEnabled,
          child: GestureImageView(
            image: mainProvider,
            controller: controller,
            heroBuilder: (child) {
              outerHeroBuilds++;
              return child;
            },
          ),
        ),
      );
    }

    await tester.pumpWidget(buildTree(tickerEnabled: true));
    mainCompleter.emitFrame(frames[0].clone());
    await tester.pump();
    await tester.pumpAndSettle(); // 跑完首帧 150ms 淡入动画

    final buildsAfterFirstFrame = outerHeroBuilds;
    final firstHeld = tester
        .widget<RawGestureImage>(find.byType(RawGestureImage))
        .image!;

    // 连续推送动图第 2、3 帧：仅局部原图层更新，外层 heroBuilder 零重建
    mainCompleter.emitFrame(frames[1].clone());
    await tester.pump();
    mainCompleter.emitFrame(frames[2].clone());
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(outerHeroBuilds, buildsAfterFirstFrame);
    expect(firstHeld.debugDisposed, isTrue);
    final thirdHeld = tester
        .widget<RawGestureImage>(find.byType(RawGestureImage))
        .image!;
    expect(thirdHeld.isCloneOf(frames[2]), isTrue);

    // 关闭 TickerMode：退订流暂停动图驱动，但保留当前静帧不黑屏
    await tester.pumpWidget(buildTree(tickerEnabled: false));
    await tester.pump();
    expect(mainCompleter.activeListenerCount, 0);
    expect(
      tester.widget<RawGestureImage>(find.byType(RawGestureImage)).image,
      same(thirdHeld),
    );
    expect(thirdHeld.debugDisposed, isFalse);

    // 恢复 TickerMode：自动重新订阅流，后续帧恢复刷新
    await tester.pumpWidget(buildTree(tickerEnabled: true));
    await tester.pump();
    expect(mainCompleter.activeListenerCount, 1);
    mainCompleter.emitFrame(frames[3].clone());
    await tester.pump();
    final fourthHeld = tester
        .widget<RawGestureImage>(find.byType(RawGestureImage))
        .image!;
    expect(fourthHeld.isCloneOf(frames[3]), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('隔离缩放与滑动监听：纯缩放不触发 slide Transform 包装层重建', (
    tester,
  ) async {
    final mainCompleter = _ControllableStreamCompleter();
    final mainProvider = _ControllableImageProvider(mainCompleter);
    final controller = ImageGestureController();
    addTearDown(controller.dispose);

    final mainImage = await _createSolidImage(tester, const Color(0xFFABCDEF));
    addTearDown(() {
      if (!mainImage.debugDisposed) mainImage.dispose();
    });

    await tester.pumpWidget(
      _host(
        home: GestureImageView(
          image: mainProvider,
          controller: controller,
          enableSlideOutPage: true,
        ),
      ),
    );
    mainCompleter.emitFrame(mainImage.clone());
    await tester.pump();
    await tester.pumpAndSettle();

    final slideTransformElement = tester.element(
      find
          .descendant(
            of: find.byType(GestureImageView),
            matching: find.byType(Transform),
          )
          .first,
    );
    final widgetBeforeZoom = slideTransformElement.widget;

    // 多次纯缩放与平移：slideOffset/slideScale 未变，外层 slide Transform 不得重建
    controller.zoomTo(2.0);
    await tester.pump();
    controller.zoomTo(3.0);
    await tester.pump();
    expect(identical(slideTransformElement.widget, widgetBeforeZoom), isTrue);

    // 触发真实 slide 位移：此时应精确重建 Transform
    controller.updateSlide(const Offset(0, 48), 0.9);
    await tester.pump();
    expect(identical(slideTransformElement.widget, widgetBeforeZoom), isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('ExtendedImageSlidePageState 及时清理 _gestureController 且不误清新控制器', (
    tester,
  ) async {
    final mainCompleter = _ControllableStreamCompleter();
    final mainProvider = _ControllableImageProvider(mainCompleter);
    final remountProvider = _ControllableImageProvider(
      _ControllableStreamCompleter(),
    );
    final slideKey = GlobalKey<ExtendedImageSlidePageState>();
    final c1 = ImageGestureController();
    final c2 = ImageGestureController();
    final c3 = ImageGestureController();
    addTearDown(() {
      c2.dispose();
      c3.dispose();
    });

    Widget buildWith(
      ImageGestureController? activeController, {
      ImageProvider? provider,
    }) {
      return _host(
        home: ExtendedImageSlidePage(
          slidePageBackgroundHandler: _background,
          key: slideKey,
          slideType: SlideType.onlyImage,
          child: activeController == null
              ? const SizedBox.shrink()
              : GestureImageView(
                  image: provider ?? mainProvider,
                  controller: activeController,
                  enableSlideOutPage: true,
                ),
        ),
      );
    }

    await tester.pumpWidget(buildWith(c1));
    await tester.pump();

    // 1. 滑动 c1 后切换为 c2：旧控制器引用被清理
    slideKey.currentState!.slide(const Offset(0, 30), controller: c1);
    expect(slideKey.currentState!.debugGestureController, same(c1));

    await tester.pumpWidget(buildWith(c2));
    await tester.pump();
    expect(slideKey.currentState!.debugGestureController, isNull);
    c1.dispose();

    // 2. 滑动 c2 后调用 detachGestureController(c1)：校验同一对象不误清 c2
    slideKey.currentState!.slide(const Offset(0, 25), controller: c2);
    expect(slideKey.currentState!.debugGestureController, same(c2));
    slideKey.currentState!.detachGestureController(c1);
    expect(slideKey.currentState!.debugGestureController, same(c2));

    // 3. 卸载子 GestureImageView：立即解绑 c2，且后续帧无残留异常
    await tester.pumpWidget(buildWith(null));
    await tester.pump();
    expect(slideKey.currentState!.debugGestureController, isNull);

    // 4. 回弹动画结束后自动释放 _gestureController 引用
    await tester.pumpWidget(buildWith(c3, provider: remountProvider));
    await tester.pump();
    slideKey.currentState!.slide(const Offset(0, 20), controller: c3);
    expect(slideKey.currentState!.debugGestureController, same(c3));
    slideKey.currentState!.endSlide(ScaleEndDetails());
    await tester.pumpAndSettle();
    expect(slideKey.currentState!.debugGestureController, isNull);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('下滑中途解绑后复用同一个 ImageGestureController 重挂时复位偏移与缩放', (
    tester,
  ) async {
    final mainCompleter = _ControllableStreamCompleter();
    final mainProvider = _ControllableImageProvider(mainCompleter);
    final remountCompleter = _ControllableStreamCompleter();
    final remountProvider = _ControllableImageProvider(remountCompleter);
    final slideKey = GlobalKey<ExtendedImageSlidePageState>();
    final sharedController = ImageGestureController();
    addTearDown(sharedController.dispose);

    final mainImage = await _createSolidImage(tester, const Color(0xFF4488CC));
    addTearDown(() {
      if (!mainImage.debugDisposed) mainImage.dispose();
    });

    Widget buildTree({required bool mountView, ImageProvider? provider}) {
      return _host(
        home: ExtendedImageSlidePage(
          slidePageBackgroundHandler: _background,
          key: slideKey,
          slideType: SlideType.onlyImage,
          child: mountView
              ? GestureImageView(
                  image: provider ?? mainProvider,
                  controller: sharedController,
                  enableSlideOutPage: true,
                )
              : const SizedBox.shrink(),
        ),
      );
    }

    await tester.pumpWidget(buildTree(mountView: true));
    mainCompleter.emitFrame(mainImage.clone());
    await tester.pump();
    await tester.pumpAndSettle();

    // 下滑中途产生明显偏移与缩放
    slideKey.currentState!.slide(
      const Offset(0, 80),
      controller: sharedController,
    );
    await tester.pump();
    expect(sharedController.slideOffset, isNot(Offset.zero));
    expect(sharedController.slideScale, lessThan(1.0));

    // 不触发 endSlide 直接移除 GestureImageView：应立即解绑并复位控制器位姿
    await tester.pumpWidget(buildTree(mountView: false));
    await tester.pump();
    expect(slideKey.currentState!.debugGestureController, isNull);
    expect(sharedController.slideOffset, Offset.zero);
    expect(sharedController.slideScale, 1.0);

    // 复用同一个 ImageGestureController 重新挂载：不得残留旧偏移/缩放，Transform 为单位矩阵
    await tester.pumpWidget(
      buildTree(mountView: true, provider: remountProvider),
    );
    remountCompleter.emitFrame(mainImage.clone());
    await tester.pump();
    await tester.pumpAndSettle();
    expect(sharedController.slideOffset, Offset.zero);
    expect(sharedController.slideScale, 1.0);

    final transforms = tester.widgetList<Transform>(
      find.descendant(
        of: find.byType(GestureImageView),
        matching: find.byType(Transform),
      ),
    );
    expect(transforms, isNotEmpty);
    for (final t in transforms) {
      expect(t.transform, Matrix4.identity());
    }

    // 再次下滑中途直接销毁整个 ExtendedImageSlidePage：同样复位控制器位姿
    slideKey.currentState!.slide(
      const Offset(0, 60),
      controller: sharedController,
    );
    await tester.pump();
    expect(sharedController.slideOffset, isNot(Offset.zero));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(sharedController.slideOffset, Offset.zero);
    expect(sharedController.slideScale, 1.0);
  });

  testWidgets('滑退成功触发真实 Navigator.pop 过场动画后复用同一控制器重挂时复位偏移与缩放', (
    tester,
  ) async {
    final mainCompleter = _ControllableStreamCompleter();
    final mainProvider = _ControllableImageProvider(mainCompleter);
    final remountCompleter = _ControllableStreamCompleter();
    final remountProvider = _ControllableImageProvider(remountCompleter);
    final slideKey = GlobalKey<ExtendedImageSlidePageState>();
    final navigatorKey = GlobalKey<NavigatorState>();
    final showReusedOnHome = ValueNotifier<bool>(false);
    final sharedController = ImageGestureController();
    addTearDown(() {
      showReusedOnHome.dispose();
      sharedController.dispose();
    });

    final mainImage = await _createSolidImage(tester, const Color(0xFF55AA77));
    addTearDown(() {
      if (!mainImage.debugDisposed) mainImage.dispose();
    });

    await tester.pumpWidget(
      _host(
        navigatorKey: navigatorKey,
        home: ValueListenableBuilder<bool>(
          valueListenable: showReusedOnHome,
          builder: (context, showReused, _) {
            if (!showReused) return const SizedBox.shrink();
            return ExtendedImageSlidePage(
              slidePageBackgroundHandler: _background,
              slideType: SlideType.onlyImage,
              child: GestureImageView(
                image: remountProvider,
                controller: sharedController,
                enableSlideOutPage: true,
              ),
            );
          },
        ),
      ),
    );
    await tester.pump();

    // 推入带真实 200ms 过场动画的滑退查看页路由
    navigatorKey.currentState!.push<void>(
      PageRouteBuilder<void>(
        opaque: false,
        transitionDuration: const Duration(milliseconds: 200),
        reverseTransitionDuration: const Duration(milliseconds: 200),
        pageBuilder: (_, _, _) => ExtendedImageSlidePage(
          slidePageBackgroundHandler: _background,
          key: slideKey,
          slideType: SlideType.onlyImage,
          child: GestureImageView(
            image: mainProvider,
            controller: sharedController,
            enableSlideOutPage: true,
          ),
        ),
        transitionsBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
    await tester.pumpAndSettle();
    mainCompleter.emitFrame(mainImage.clone());
    await tester.pump();
    await tester.pumpAndSettle();

    // 下滑超过默认退出阈值，触发真实 Navigator.pop 过场退场
    slideKey.currentState!.slide(
      const Offset(0, 260),
      controller: sharedController,
    );
    await tester.pump();
    expect(sharedController.slideOffset, isNot(Offset.zero));
    expect(sharedController.slideScale, lessThan(1.0));

    slideKey.currentState!.endSlide(ScaleEndDetails());
    // 过场退场中途仍保持松手位姿，维持原有退场视觉不闪跳
    await tester.pump(const Duration(milliseconds: 50));
    expect(sharedController.slideOffset, isNot(Offset.zero));

    // 等待真实路由退场动画彻底结束并卸载路由子树：控制器位姿必须已复位
    await tester.pumpAndSettle();
    expect(sharedController.slideOffset, Offset.zero);
    expect(sharedController.slideScale, 1.0);

    // 使用同一个 ImageGestureController 重新挂载 GestureImageView：零残留偏移/缩放
    showReusedOnHome.value = true;
    await tester.pump();
    remountCompleter.emitFrame(mainImage.clone());
    await tester.pump();
    await tester.pumpAndSettle();

    expect(sharedController.slideOffset, Offset.zero);
    expect(sharedController.slideScale, 1.0);
    final transforms = tester.widgetList<Transform>(
      find.descendant(
        of: find.byType(GestureImageView),
        matching: find.byType(Transform),
      ),
    );
    expect(transforms, isNotEmpty);
    for (final t in transforms) {
      expect(t.transform, Matrix4.identity());
    }

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
