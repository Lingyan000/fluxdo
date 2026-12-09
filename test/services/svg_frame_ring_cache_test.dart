// ignore_for_file: implementation_imports

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/svg_frame_ring_cache.dart';
import 'package:fluxdo/utils/svg_animation_parser.dart';
import 'package:full_svg_flutter/src/animation/svg_parser.dart';

Future<ui.Image> _solidImage(int w, int h, ui.Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    ui.Paint()..color = color,
  );
  final pic = recorder.endRecording();
  final img = await pic.toImage(w, h);
  pic.dispose();
  return img;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(SvgFrameRingCache.clear);

  test('短循环小尺寸签名/徽章自动获得帧环规格', () {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="64" viewBox="0 0 200 64">
  <rect width="20" height="64" fill="red">
    <animate attributeName="x" values="0;180;0" dur="2s" repeatCount="indefinite"/>
  </rect>
</svg>''';
    final doc = SvgParser.parse(svg);
    addTearDown(doc.dispose);
    final anims = parseSvgAnimations(doc);

    final spec = SvgFrameRingSpec.tryCreate(
      animations: anims,
      pixelWidth: 256,
      pixelHeight: 80,
    );
    expect(spec, isNotNull);
    expect(spec!.period, const Duration(seconds: 2));
    expect(spec.sampleFps, 30, reason: '连续位移动画在显存预算内应自动选用 60Hz 整除档 30 FPS');
    expect(spec.frameCount, greaterThanOrEqualTo(6));
    expect(spec.frameCount, lessThanOrEqualTo(90));
    expect(spec.slotForElapsed(Duration.zero), 0);
    expect(
      spec.slotForElapsed(const Duration(seconds: 1)),
      spec.frameCount ~/ 2,
    );

    // 纯慢速单程 > 4s 渐变或离散跳变动画：自动保持低采样率 15 FPS（60Hz 整除档），不浪费显存。
    const slowOpacitySvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="64" viewBox="0 0 200 64">
  <rect width="200" height="64" fill="blue">
    <animate attributeName="opacity" values="0.3;1" dur="4.2s" repeatCount="indefinite"/>
  </rect>
</svg>''';
    final slowDoc = SvgParser.parse(slowOpacitySvg);
    addTearDown(slowDoc.dispose);
    final slowSpec = SvgFrameRingSpec.tryCreate(
      animations: parseSvgAnimations(slowDoc),
      pixelWidth: 256,
      pixelHeight: 80,
    );
    expect(slowSpec, isNotNull);
    expect(slowSpec!.sampleFps, 15);
  });

  test('长周期、有限动画或大尺寸 SVG 自动排除帧环缓存', () {
    const longLoop = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="64">
  <rect width="20" height="64" fill="red">
    <animate attributeName="x" values="0;180;0" dur="10s" repeatCount="indefinite"/>
  </rect>
</svg>''';
    final longDoc = SvgParser.parse(longLoop);
    addTearDown(longDoc.dispose);
    expect(
      SvgFrameRingSpec.tryCreate(
        animations: parseSvgAnimations(longDoc),
        pixelWidth: 200,
        pixelHeight: 64,
      ),
      isNull,
    );

    const finite = '''
<svg xmlns="http://www.w3.org/2000/svg" width="200" height="64">
  <rect width="20" height="64" fill="red">
    <animate attributeName="x" values="0;180" dur="1s" repeatCount="1" fill="freeze"/>
  </rect>
</svg>''';
    final finiteDoc = SvgParser.parse(finite);
    addTearDown(finiteDoc.dispose);
    expect(
      SvgFrameRingSpec.tryCreate(
        animations: parseSvgAnimations(finiteDoc),
        pixelWidth: 200,
        pixelHeight: 64,
      ),
      isNull,
    );

    const shortLoop = '''
<svg xmlns="http://www.w3.org/2000/svg" width="800" height="400">
  <rect width="20" height="400" fill="red">
    <animate attributeName="x" values="0;700;0" dur="2s" repeatCount="indefinite"/>
  </rect>
</svg>''';
    final bigDoc = SvgParser.parse(shortLoop);
    addTearDown(bigDoc.dispose);
    expect(
      SvgFrameRingSpec.tryCreate(
        animations: parseSvgAnimations(bigDoc),
        pixelWidth: 800,
        pixelHeight: 400,
      ),
      isNull,
    );
  });

  testWidgets('同 key 多实例共享同一帧环、防止重复烤制并准确统计显存与释放', (
    tester,
  ) async {
    const spec = SvgFrameRingSpec(
      period: Duration(milliseconds: 500),
      frameCount: 6,
      pixelWidth: 32,
      pixelHeight: 16,
    );
    final key = SvgFrameRingCache.keyFor(42, 32, 16);
    final ringA = SvgFrameRingCache.obtain(key, spec);
    final ringB = SvgFrameRingCache.obtain(key, spec);
    expect(identical(ringA, ringB), isTrue);

    expect(ringA.tryClaimBake(0), isTrue);
    expect(ringB.tryClaimBake(0), isFalse, reason: '同一槽位不应被并发重复烤制');

    for (var i = 0; i < spec.frameCount; i++) {
      if (i > 0) expect(ringA.tryClaimBake(i), isTrue);
      final img = await tester.runAsync(
        () => _solidImage(32, 16, const ui.Color(0xFF00FF00)),
      );
      ringA.commitFrame(i, img!);
    }

    expect(ringA.isComplete, isTrue);
    expect(SvgFrameRingCache.debugEntryCount, 1);
    expect(SvgFrameRingCache.debugTotalBytes, spec.estimatedTotalBytes);

    final cloned = ringB.cloneFrame(3);
    expect(cloned, isNotNull);
    cloned!.dispose();

    SvgFrameRingCache.clear();
    expect(ringA.isDisposed, isTrue);
    expect(SvgFrameRingCache.debugEntryCount, 0);
    expect(SvgFrameRingCache.debugTotalBytes, 0);
  });

  testWidgets('LRU 队首条目在超显存预算时 commitFrame 不自毁、刷新活跃度并淘汰非活跃条目', (
    tester,
  ) async {
    const mib = 1 << 20;
    // 每帧 4 MiB，全局预算为 24 MiB。
    const spec = SvgFrameRingSpec(
      period: Duration(milliseconds: 500),
      frameCount: 6,
      pixelWidth: 1024,
      pixelHeight: 1024,
    );
    expect(spec.bytesPerFrame, 4 * mib);

    Future<ui.Image> bakeFrame(ui.Color color) async {
      final img = await tester.runAsync(() => _solidImage(1024, 1024, color));
      return img!;
    }

    final keyA = SvgFrameRingCache.keyFor(101, 1024, 1024);
    final keyB = SvgFrameRingCache.keyFor(102, 1024, 1024);
    final keyC = SvgFrameRingCache.keyFor(103, 1024, 1024);

    // 顺序 obtain：LRU 队首 -> 队尾 为 [A, B, C]，总显存刚好填满 24 MiB 边界。
    final ringA = SvgFrameRingCache.obtain(keyA, spec);
    ringA.commitFrame(0, await bakeFrame(const ui.Color(0xFFFF0000)));

    final ringB = SvgFrameRingCache.obtain(keyB, spec);
    final ringBFrames = <ui.Image>[];
    for (var i = 0; i < 3; i++) {
      final frame = await bakeFrame(const ui.Color(0xFF00FF00));
      ringBFrames.add(frame);
      ringB.commitFrame(i, frame);
    }

    final ringC = SvgFrameRingCache.obtain(keyC, spec);
    for (var i = 0; i < 2; i++) {
      ringC.commitFrame(i, await bakeFrame(const ui.Color(0xFF0000FF)));
    }

    expect(SvgFrameRingCache.debugEntryCount, 3);
    expect(SvgFrameRingCache.debugTotalBytes, 24 * mib);

    var notifyCount = 0;
    var frameReadableInListener = false;
    var totalBytesInListener = -1;
    void onRingAUpdated() {
      notifyCount++;
      final inCallback = ringA.cloneFrame(1);
      if (inCallback != null) {
        frameReadableInListener = true;
        inCallback.dispose();
      }
      totalBytesInListener = SvgFrameRingCache.debugTotalBytes;
    }

    ringA.addListener(onRingAUpdated);

    // 队首条目 A 此时提交新帧，使总显存达到 28 MiB > 24 MiB：
    // 必须保护 A 不自毁、不抛 ChangeNotifier disposed 异常，并淘汰非活跃的 B。
    final newFrame = await bakeFrame(const ui.Color(0xFFFFFF00));
    expect(() => ringA.commitFrame(1, newFrame), returnsNormally);

    expect(ringA.isDisposed, isFalse);
    expect(ringA.bakedCount, 2);
    expect(ringA.allocatedBytes, 8 * mib);
    expect(notifyCount, 1);
    expect(frameReadableInListener, isTrue);
    expect(totalBytesInListener, 16 * mib);
    expect(newFrame.debugDisposed, isFalse);

    expect(ringB.isDisposed, isTrue);
    expect(ringB.bakedCount, 0);
    expect(ringB.isComplete, isFalse);
    for (final frame in ringBFrames) {
      expect(frame.debugDisposed, isTrue);
    }
    expect(ringC.isDisposed, isFalse);
    expect(SvgFrameRingCache.debugEntryCount, 2);
    expect(SvgFrameRingCache.debugTotalBytes, 16 * mib);

    final cloned = ringA.cloneFrame(1);
    expect(cloned, isNotNull);
    cloned!.dispose();

    // 验证 A 在 commitFrame 时已刷新到 LRU 队尾（当前顺序为 [C, A]）：
    // 再加入新条目 D 触发 24 MiB 预算淘汰时，应淘汰更早的 C 而保留 A。
    final keyD = SvgFrameRingCache.keyFor(104, 1024, 1024);
    final ringD = SvgFrameRingCache.obtain(keyD, spec);
    for (var i = 0; i < 3; i++) {
      ringD.commitFrame(i, await bakeFrame(const ui.Color(0xFFFF00FF)));
    }

    expect(ringC.isDisposed, isTrue);
    expect(ringA.isDisposed, isFalse);
    expect(ringD.isDisposed, isFalse);
    expect(SvgFrameRingCache.debugEntryCount, 2);
    expect(SvgFrameRingCache.debugTotalBytes, 20 * mib);

    ringA.removeListener(onRingAUpdated);
  });

  testWidgets('单条目超预算不自毁、已 dispose 条目提交帧立即释放且覆盖写入不重复计费', (
    tester,
  ) async {
    const mib = 1 << 20;
    const hugeSpec = SvgFrameRingSpec(
      period: Duration(milliseconds: 500),
      frameCount: 2,
      pixelWidth: 2048,
      pixelHeight: 3584,
    );
    // 单帧 28 MiB，直接超过全局 24 MiB 预算。
    expect(hugeSpec.bytesPerFrame, 28 * mib);

    Future<ui.Image> tinyFrame(ui.Color color) async {
      final img = await tester.runAsync(() => _solidImage(8, 8, color));
      return img!;
    }

    final keyOld = SvgFrameRingCache.keyFor(201, 2048, 3584);
    final keyOther = SvgFrameRingCache.keyFor(202, 2048, 3584);
    final ringOld = SvgFrameRingCache.obtain(keyOld, hugeSpec);
    final ringOther = SvgFrameRingCache.obtain(keyOther, hugeSpec);

    // 队首 ringOld 提交单帧即超过 24 MiB：淘汰 ringOther，但保留最后一个活跃条目 ringOld。
    final firstImg = await tinyFrame(const ui.Color(0xFF112233));
    expect(() => ringOld.commitFrame(0, firstImg), returnsNormally);
    expect(ringOther.isDisposed, isTrue);
    expect(ringOld.isDisposed, isFalse);
    expect(SvgFrameRingCache.debugEntryCount, 1);
    expect(SvgFrameRingCache.debugTotalBytes, 28 * mib);

    // 覆盖已有槽位：释放旧帧，不重复累加字节。
    final replaceImg = await tinyFrame(const ui.Color(0xFF445566));
    ringOld.commitFrame(0, replaceImg);
    expect(firstImg.debugDisposed, isTrue);
    expect(replaceImg.debugDisposed, isFalse);
    expect(ringOld.bakedCount, 1);
    expect(ringOld.allocatedBytes, 28 * mib);
    expect(SvgFrameRingCache.debugTotalBytes, 28 * mib);

    // 已 dispose 的条目收到延迟提交帧：立即释放传入 ui.Image，不抛异常、不污染字节统计。
    final lateImg = await tinyFrame(const ui.Color(0xFF778899));
    expect(() => ringOther.commitFrame(0, lateImg), returnsNormally);
    expect(lateImg.debugDisposed, isTrue);
    expect(SvgFrameRingCache.debugTotalBytes, 28 * mib);
  });

  testWidgets('被淘汰或清空的条目重置 bakedCount 与 isComplete', (tester) async {
    const spec = SvgFrameRingSpec(
      period: Duration(milliseconds: 500),
      frameCount: 2,
      pixelWidth: 32,
      pixelHeight: 16,
    );
    final ring = SvgFrameRingCache.obtain(
      SvgFrameRingCache.keyFor(301, 32, 16),
      spec,
    );
    final img0 = (await tester.runAsync(
      () => _solidImage(32, 16, const ui.Color(0xFF111111)),
    ))!;
    final img1 = (await tester.runAsync(
      () => _solidImage(32, 16, const ui.Color(0xFF222222)),
    ))!;
    ring.commitFrame(0, img0);
    ring.commitFrame(1, img1);
    expect(ring.isComplete, isTrue);
    expect(ring.bakedCount, 2);

    SvgFrameRingCache.clear();
    expect(ring.isDisposed, isTrue);
    expect(img0.debugDisposed, isTrue);
    expect(img1.debugDisposed, isTrue);
    expect(ring.allocatedBytes, 0);
    expect(ring.bakedCount, 0);
    expect(ring.isComplete, isFalse);
  });

  testWidgets('未在册孤儿条目 commitFrame 不污染全局预算且不干扰同名在册条目', (
    tester,
  ) async {
    const mib = 1 << 20;
    const spec = SvgFrameRingSpec(
      period: Duration(milliseconds: 500),
      frameCount: 6,
      pixelWidth: 1024,
      pixelHeight: 1024,
    );
    Future<ui.Image> tinyFrame(ui.Color color) async =>
        (await tester.runAsync(() => _solidImage(8, 8, color)))!;

    // 独立孤儿条目不污染全局字节数。
    final orphan = SvgFrameRingEntry(key: 'orphan-key', spec: spec);
    final orphanImg = await tinyFrame(const ui.Color(0xFFAA0000));
    orphan.commitFrame(0, orphanImg);
    expect(SvgFrameRingCache.debugEntryCount, 0);
    expect(SvgFrameRingCache.debugTotalBytes, 0);

    // 同名 key 孤儿条目不误淘汰其他在册条目、不污染总字节。
    final keyA = SvgFrameRingCache.keyFor(401, 1024, 1024);
    final keyB = SvgFrameRingCache.keyFor(402, 1024, 1024);
    final ringA = SvgFrameRingCache.obtain(keyA, spec);
    for (var i = 0; i < 3; i++) {
      ringA.commitFrame(i, await tinyFrame(const ui.Color(0xFF00AA00)));
    }
    final ringB = SvgFrameRingCache.obtain(keyB, spec);
    for (var i = 0; i < 3; i++) {
      ringB.commitFrame(i, await tinyFrame(const ui.Color(0xFF0000AA)));
    }
    expect(SvgFrameRingCache.debugTotalBytes, 24 * mib);

    final collidingOrphan = SvgFrameRingEntry(key: keyA, spec: spec);
    final collidingImg = await tinyFrame(const ui.Color(0xFFAAAAAA));
    collidingOrphan.commitFrame(0, collidingImg);

    expect(ringA.isDisposed, isFalse);
    expect(ringB.isDisposed, isFalse);
    expect(SvgFrameRingCache.debugEntryCount, 2);
    expect(SvgFrameRingCache.debugTotalBytes, 24 * mib);

    orphan.dispose();
    collidingOrphan.dispose();
    expect(orphanImg.debugDisposed, isTrue);
    expect(collidingImg.debugDisposed, isTrue);
  });

  testWidgets('直接调用公开 dispose() 释放图像、安全摘除缓存且不触发二次释放崩溃', (
    tester,
  ) async {
    const spec = SvgFrameRingSpec(
      period: Duration(milliseconds: 500),
      frameCount: 2,
      pixelWidth: 32,
      pixelHeight: 16,
    );
    final key = SvgFrameRingCache.keyFor(501, 32, 16);
    final ring = SvgFrameRingCache.obtain(key, spec);
    final img = (await tester.runAsync(
      () => _solidImage(32, 16, const ui.Color(0xFF334455)),
    ))!;
    ring.commitFrame(0, img);
    expect(SvgFrameRingCache.debugEntryCount, 1);
    expect(SvgFrameRingCache.debugTotalBytes, spec.bytesPerFrame);

    ring.dispose();
    expect(ring.isDisposed, isTrue);
    expect(img.debugDisposed, isTrue);
    expect(SvgFrameRingCache.debugEntryCount, 0);
    expect(SvgFrameRingCache.debugTotalBytes, 0);
    expect(SvgFrameRingCache.peek(key), isNull);
    expect(SvgFrameRingCache.clear, returnsNormally);
    expect(ring.dispose, returnsNormally);
  });

  testWidgets('覆盖已有槽位同样刷新 LRU 活跃度', (tester) async {
    const mib = 1 << 20;
    const spec = SvgFrameRingSpec(
      period: Duration(milliseconds: 500),
      frameCount: 6,
      pixelWidth: 1024,
      pixelHeight: 1024,
    );
    Future<ui.Image> tinyFrame(ui.Color color) async =>
        (await tester.runAsync(() => _solidImage(8, 8, color)))!;

    final ringA = SvgFrameRingCache.obtain(
      SvgFrameRingCache.keyFor(601, 1024, 1024),
      spec,
    );
    ringA.commitFrame(0, await tinyFrame(const ui.Color(0xFF110000)));
    final ringB = SvgFrameRingCache.obtain(
      SvgFrameRingCache.keyFor(602, 1024, 1024),
      spec,
    );
    for (var i = 0; i < 3; i++) {
      ringB.commitFrame(i, await tinyFrame(const ui.Color(0xFF001100)));
    }
    final ringC = SvgFrameRingCache.obtain(
      SvgFrameRingCache.keyFor(603, 1024, 1024),
      spec,
    );
    for (var i = 0; i < 2; i++) {
      ringC.commitFrame(i, await tinyFrame(const ui.Color(0xFF000011)));
    }
    expect(SvgFrameRingCache.debugTotalBytes, 24 * mib);

    // 队首 A 覆盖已有槽位 0：应刷新 A 至队尾 [B, C, A]。
    ringA.commitFrame(0, await tinyFrame(const ui.Color(0xFF220000)));
    expect(SvgFrameRingCache.debugTotalBytes, 24 * mib);

    // 新条目 D 超出预算时应淘汰 B，而非刚活跃过的 A。
    final ringD = SvgFrameRingCache.obtain(
      SvgFrameRingCache.keyFor(604, 1024, 1024),
      spec,
    );
    ringD.commitFrame(0, await tinyFrame(const ui.Color(0xFF222222)));

    expect(ringB.isDisposed, isTrue);
    expect(ringA.isDisposed, isFalse);
    expect(ringC.isDisposed, isFalse);
    expect(ringD.isDisposed, isFalse);
  });

  testWidgets('notifyListeners 回调内重入 clear() 不崩溃、释放全部帧并延迟完成 dispose', (
    tester,
  ) async {
    const spec = SvgFrameRingSpec(
      period: Duration(milliseconds: 500),
      frameCount: 2,
      pixelWidth: 32,
      pixelHeight: 16,
    );
    final ring = SvgFrameRingCache.obtain(
      SvgFrameRingCache.keyFor(701, 32, 16),
      spec,
    );
    var firstCalled = 0;
    var secondSawDisposed = false;
    ring.addListener(() {
      firstCalled++;
      SvgFrameRingCache.clear();
    });
    ring.addListener(() {
      secondSawDisposed = ring.isDisposed && ring.cloneFrame(0) == null;
    });
    final img = (await tester.runAsync(
      () => _solidImage(32, 16, const ui.Color(0xFF998877)),
    ))!;

    expect(() => ring.commitFrame(0, img), returnsNormally);
    expect(firstCalled, 1);
    expect(secondSawDisposed, isTrue);
    expect(ring.isDisposed, isTrue);
    expect(ring.bakedCount, 0);
    expect(ring.isComplete, isFalse);
    expect(img.debugDisposed, isTrue);
    expect(SvgFrameRingCache.debugEntryCount, 0);
    expect(SvgFrameRingCache.debugTotalBytes, 0);
    // 通知结束后底层 ChangeNotifier 已完成 dispose，再次 addListener 应触发已释放断言。
    expect(() => ring.addListener(() {}), throwsFlutterError);
  });
}
