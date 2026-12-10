import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paper_shaders/paper_shaders.dart';

import 'package:fluxdo/widgets/common/paper_texture.dart';
import 'package:fluxdo/widgets/festival/festival_pattern.dart';

Future<ui.Image> _makeTinyTestImage() async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    const Rect.fromLTWH(0, 0, 4, 4),
    Paint()..color = const Color(0xFF112233),
  );
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(4, 4);
  } finally {
    picture.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    FestivalPattern.debugGenerator = null;
    FestivalPattern.debugOnObtainHandle = null;
    FestivalPattern.clearCache();
  });

  test('FestivalPattern 严格遵守 LRU 上限，驱逐时释放 master 且不破坏活跃 clone 句柄', () async {
    FestivalPattern.clearCache();

    const kind = FestivalPatternKind.clouds;
    const firstColor = Color(0x12000001);

    final activeHandle = await FestivalPattern.obtain(kind, firstColor);
    final firstMaster = FestivalPattern.debugPeekMaster(kind, firstColor);
    expect(firstMaster, isNotNull);
    expect(firstMaster!.debugDisposed, isFalse);
    expect(activeHandle.debugDisposed, isFalse);
    expect(FestivalPattern.debugCacheLength, 1);
    expect(FestivalPattern.debugPendingCount, 0);

    // 写入 maxCacheEntries 个新颜色，将 firstColor 挤出 LRU 缓存
    for (var i = 0; i < FestivalPattern.maxCacheEntries; i++) {
      final color = Color(0x12001000 + i);
      final handle = await FestivalPattern.obtain(kind, color);
      expect(handle.debugDisposed, isFalse);
      handle.dispose();
      expect(handle.debugDisposed, isTrue);
    }

    expect(FestivalPattern.debugCacheLength, FestivalPattern.maxCacheEntries);
    expect(FestivalPattern.debugPendingCount, 0);
    expect(FestivalPattern.debugPeekMaster(kind, firstColor), isNull);
    expect(
      firstMaster.debugDisposed,
      isTrue,
      reason: 'LRU 驱逐旧纹理时必须释放缓存持有的 master GPU 纹理',
    );
    expect(
      activeHandle.debugDisposed,
      isFalse,
      reason: '外部已获得的 clone 句柄在缓存驱逐后必须保持有效，杜绝 Use-After-Free',
    );

    // 验证活跃 clone 句柄仍可安全用于 ImageShader 绘制
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 64, 64),
      Paint()
        ..shader = ui.ImageShader(
          activeHandle,
          TileMode.repeated,
          TileMode.repeated,
          Matrix4.identity().storage,
        ),
    );
    final picture = recorder.endRecording();
    picture.dispose();

    activeHandle.dispose();
    expect(activeHandle.debugDisposed, isTrue);
  });

  test('FestivalPattern.cached 命中续命至 LRU 队尾，并发 obtain 返回各自独立句柄', () async {
    FestivalPattern.clearCache();

    const kind = FestivalPatternKind.waves;
    const c0 = Color(0x14010000);
    const c1 = Color(0x14010001);

    // 并发请求同一 key，应复用生成任务但返回互不干扰的独立 clone 句柄
    final concurrent = await Future.wait([
      FestivalPattern.obtain(kind, c0),
      FestivalPattern.obtain(kind, c0),
    ]);
    expect(FestivalPattern.debugPendingCount, 0);
    expect(FestivalPattern.debugCacheLength, 1);
    concurrent[0].dispose();
    expect(concurrent[0].debugDisposed, isTrue);
    expect(concurrent[1].debugDisposed, isFalse);
    concurrent[1].dispose();

    final master0 = FestivalPattern.debugPeekMaster(kind, c0)!;
    final h1 = await FestivalPattern.obtain(kind, c1);
    h1.dispose();
    final master1 = FestivalPattern.debugPeekMaster(kind, c1)!;

    for (var i = 2; i < FestivalPattern.maxCacheEntries; i++) {
      final h = await FestivalPattern.obtain(kind, Color(0x14010000 + i));
      h.dispose();
    }
    expect(FestivalPattern.debugCacheLength, FestivalPattern.maxCacheEntries);

    // 访问 c0 续命至队尾
    final touched = FestivalPattern.cached(kind, c0);
    expect(touched, isNotNull);
    touched!.dispose();

    // 插入新色后应驱逐最久未访问的 c1，而非刚续命的 c0
    final overflow = await FestivalPattern.obtain(kind, const Color(0x1401FFFF));
    overflow.dispose();

    expect(FestivalPattern.debugCacheLength, FestivalPattern.maxCacheEntries);
    expect(master1.debugDisposed, isTrue);
    expect(master0.debugDisposed, isFalse);
  });

  testWidgets('FestivalPatternBackground 快速换色与卸载不触发 Use-After-Free 且缓存有界', (
    tester,
  ) async {
    FestivalPattern.clearCache();

    // 模拟 AnimatedTheme 过渡期间连续 24 帧颜色插值
    for (var i = 0; i < FestivalPattern.maxCacheEntries + 8; i++) {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 120,
            height: 120,
            child: FestivalPatternBackground(
              kind: FestivalPatternKind.stars,
              color: const Color(0xFFFFFFFF),
              ink: Color(0x12002000 + i),
            ),
          ),
        ),
      );
    }

    // 有限轮询等待全部后台 toImage 完成并回填 UI，避免固定睡眠在慢机上误报
    for (var i = 0; i < 100 && FestivalPattern.debugPendingCount > 0; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(
      FestivalPattern.debugCacheLength,
      lessThanOrEqualTo(FestivalPattern.maxCacheEntries),
    );
    expect(FestivalPattern.debugPendingCount, 0);

    // 卸载组件释放 State 持有的句柄
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('FestivalPatternBackground 先卸载或换色后收到迟到异步 clone 时立即释放该句柄', (
    tester,
  ) async {
    FestivalPattern.clearCache();

    final gates = <int, Completer<ui.Image>>{};
    final issuedByColor = <int, List<ui.Image>>{};
    int? activeCaptureColor;

    FestivalPattern.debugGenerator = (kind, color) {
      final argb = color.toARGB32();
      return gates.putIfAbsent(argb, () => Completer<ui.Image>()).future;
    };
    FestivalPattern.debugOnObtainHandle = (handle) {
      final colorKey = activeCaptureColor;
      if (colorKey != null) {
        (issuedByColor[colorKey] ??= []).add(handle);
      }
    };

    const lateUnmountColor = Color(0x1200AA01);
    const staleColorA = Color(0x1200AA02);
    const activeColorB = Color(0x1200AA03);

    late ui.Image masterLate;
    late ui.Image masterA;
    late ui.Image masterB;
    await tester.runAsync(() async {
      masterLate = await _makeTinyTestImage();
      masterA = await _makeTinyTestImage();
      masterB = await _makeTinyTestImage();
    });

    // 场景 1：组件先卸载，随后异步生成完成派发迟到 clone，回调必须立即 dispose 该句柄
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 120,
          height: 120,
          child: FestivalPatternBackground(
            kind: FestivalPatternKind.clouds,
            color: Color(0xFFFFFFFF),
            ink: lateUnmountColor,
          ),
        ),
      ),
    );
    expect(FestivalPattern.debugPendingCount, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    activeCaptureColor = lateUnmountColor.toARGB32();
    gates[lateUnmountColor.toARGB32()]!.complete(masterLate);
    await tester.pump();

    final lateHandles = issuedByColor[lateUnmountColor.toARGB32()]!;
    expect(lateHandles, hasLength(1));
    expect(
      lateHandles.single.debugDisposed,
      isTrue,
      reason: '组件先卸载后收到迟到的 clone 句柄必须立即释放，不能泄漏 GPU 句柄',
    );
    expect(
      FestivalPattern.debugPeekMaster(
        FestivalPatternKind.clouds,
        lateUnmountColor,
      )!.debugDisposed,
      isFalse,
      reason: '释放迟到 clone 不得误释放缓存中的 master',
    );

    // 场景 2：从颜色 A 快速切换到颜色 B，B 先就绪、A 迟到时，A 的迟到 clone 必须立即释放
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 120,
          height: 120,
          child: FestivalPatternBackground(
            kind: FestivalPatternKind.clouds,
            color: Color(0xFFFFFFFF),
            ink: staleColorA,
          ),
        ),
      ),
    );
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 120,
          height: 120,
          child: FestivalPatternBackground(
            kind: FestivalPatternKind.clouds,
            color: Color(0xFFFFFFFF),
            ink: activeColorB,
          ),
        ),
      ),
    );
    expect(FestivalPattern.debugPendingCount, 2);

    activeCaptureColor = activeColorB.toARGB32();
    gates[activeColorB.toARGB32()]!.complete(masterB);
    await tester.pump();
    final handleB = issuedByColor[activeColorB.toARGB32()]!.single;
    expect(handleB.debugDisposed, isFalse);

    activeCaptureColor = staleColorA.toARGB32();
    gates[staleColorA.toARGB32()]!.complete(masterA);
    await tester.pump();
    final handleA = issuedByColor[staleColorA.toARGB32()]!.single;
    expect(
      handleA.debugDisposed,
      isTrue,
      reason: '旧颜色 A 的迟到 clone 句柄必须立即释放',
    );
    expect(handleB.debugDisposed, isFalse);

    // 最终卸载后，当前活跃句柄 B 也必须释放
    await tester.pumpWidget(const SizedBox.shrink());
    expect(handleB.debugDisposed, isTrue);
    expect(tester.takeException(), isNull);
  });

  test('PaperTexture.obtain 正常生成并缓存纸张纹理', () async {
    final image = await PaperTexture.obtain(Brightness.light);
    expect(image.debugDisposed, isFalse);
    expect(image.width, PaperTexture.tileSize);
    expect(image.height, PaperTexture.tileSize);
    expect(identical(PaperTexture.cached(Brightness.light), image), isTrue);
  });

  testWidgets('GrainGradient 卸载直接释放独立噪声纹理 clone 与 shader 且二次挂载可复用全局纹理', (
    tester,
  ) async {
    Future<void> pumpGradient() async {
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 120,
            height: 120,
            child: GrainGradient(
              colors: const [Color(0xFF3366FF), Color(0xFF99CCFF)],
              animated: false,
            ),
          ),
        ),
      );
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (find
            .descendant(
              of: find.byType(GrainGradient),
              matching: find.byType(CustomPaint),
            )
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }
    }

    await pumpGradient();
    expect(
      find.descendant(
        of: find.byType(GrainGradient),
        matching: find.byType(CustomPaint),
      ),
      findsOneWidget,
    );
    final state1 = tester.state(find.byType(GrainGradient));
    final noiseHandle1 = GrainGradient.debugNoiseTextureOf(state1);
    final shader1 = GrainGradient.debugShaderOf(state1);
    expect(noiseHandle1, isNotNull);
    expect(noiseHandle1!.debugDisposed, isFalse);
    expect(shader1, isNotNull);
    expect(shader1!.debugDisposed, isFalse);
    expect(tester.takeException(), isNull);

    // 卸载第一个实例，直接验证其持有的独立 _noiseTexture clone 与 _shader 均已释放
    await tester.pumpWidget(const SizedBox.shrink());
    expect(
      noiseHandle1.debugDisposed,
      isTrue,
      reason: 'State.dispose() 必须释放自身持有的噪声纹理 clone 句柄',
    );
    expect(
      shader1.debugDisposed,
      isTrue,
      reason: 'State.dispose() 必须释放自身持有的 FragmentShader',
    );
    expect(tester.takeException(), isNull);

    // 二次挂载仍可安全复用共享噪声纹理生成新 clone，不会触发 Image has been disposed
    await pumpGradient();
    expect(
      find.descendant(
        of: find.byType(GrainGradient),
        matching: find.byType(CustomPaint),
      ),
      findsOneWidget,
    );
    final state2 = tester.state(find.byType(GrainGradient));
    final noiseHandle2 = GrainGradient.debugNoiseTextureOf(state2);
    final shader2 = GrainGradient.debugShaderOf(state2);
    expect(noiseHandle2, isNotNull);
    expect(identical(noiseHandle2, noiseHandle1), isFalse);
    expect(noiseHandle2!.debugDisposed, isFalse);
    expect(shader2, isNotNull);
    expect(shader2!.debugDisposed, isFalse);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(noiseHandle2.debugDisposed, isTrue);
    expect(shader2.debugDisposed, isTrue);
  });
}
