import 'package:fluxdo/pages/topic_detail_page/widgets/topic_scrub_mapping.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TopicScrubTracker tracker({
    int start = 6686,
    int total = 10000,
    double startX = 210,
  }) => TopicScrubTracker(
    startIndex: start,
    totalCount: total,
    surfaceWidth: 320,
    startX: startX,
  );

  test('从不同位置起手，同样的短拖相对当前楼层移动相同距离', () {
    for (final x in [64.0, 256.0]) {
      final t = tracker(start: 5001, total: 10001, startX: x);
      expect(t.index, 5001);
      expect(t.thumbX, 160);
      t.update(x + 16, 0);
      expect(t.index, 5501);
      expect(t.thumbX, 176);
      t.update(x - 16, 0);
      expect(t.index, 4501);
      t.update(x - 16, 76);
      expect(t.index, 4501);
      t.update(x - 2, 76);
      expect(t.index, 4502);
      expect(t.rulerOrigin + t.thumbX * t.floorsPerPixel, closeTo(4502, .001));
    }
    final edge = tracker(start: 5001, total: 10001, startX: 4)..update(0, 0);
    expect(edge.index, 4876);
  });

  test('全帖长扫直达首末楼，落点与采样次数无关，到边可立刻反向', () {
    int? expected;
    for (final samples in [1, 8, 120]) {
      final t = tracker(start: 8001, total: 10001, startX: 110);
      for (var i = 1; i <= samples; i++) {
        t.update(110 - 86 * i / samples, 0);
      }
      expected ??= t.index;
      expect(t.index, expected);
      expect(t.index, inExclusiveRange(1, 5314));
      t.update(0, 0);
      expect(t.index, 1);
      t.update(3, 0);
      expect(t.index, greaterThan(1));
      t.update(320, 0);
      expect(t.index, 10001);
    }
  });

  test('斜着换档保留楼号，同一笔内逐楼、反向并回到全帖', () {
    final t = tracker();
    t.update(213, 38);
    expect(t.scale, TopicScrubScale.nearby);
    expect(t.index, 6686);
    t.update(216, 76);
    expect(t.scale, TopicScrubScale.single);
    expect(t.index, 6686);
    t.update(202, 76);
    expect(t.index, 6685);
    t.update(230, 76);
    expect(t.index, 6687);
    t.update(235, 0);
    expect(t.scale, TopicScrubScale.whole);
    expect(t.index, 6687);
    t.update(0, 0);
    expect(t.index, 1);
    t.update(3, 76);
    t.update(17, 76);
    expect(t.index, 2);
  });

  test('档位交界处有余量，局部刻度比全帖移动得慢', () {
    final t = tracker();
    t.update(211, 38);
    t.update(211, 20);
    expect(t.scale, TopicScrubScale.nearby);
    t.update(225, 20);
    expect(t.index - 6686, inExclusiveRange(1, 100));
    t.update(225, 76);
    t.update(225, 57);
    expect(t.scale, TopicScrubScale.single);
  });

  test('按可用行程和话题长度提供必要档位', () {
    expect(tracker(total: 1).scales, [TopicScrubScale.whole]);
    expect(tracker(total: 8).scales, [TopicScrubScale.whole]);
    expect(tracker(total: 80).scales, [
      TopicScrubScale.whole,
      TopicScrubScale.single,
    ]);
    final single = tracker(total: 1)..update(1000, 80);
    expect(single.index, 1);
  });

  test('停稳后抬手微漂移会回退到停稳楼层，同向和反向滚动都能稳住', () {
    for (final drift in [9.0, -9.0]) {
      final t = TopicScrubTracker(
        startIndex: 5001,
        totalCount: 10001,
        surfaceWidth: 320,
        startX: 200,
        startTime: Duration.zero,
      );
      t.update(140, 0, timeStamp: const Duration(milliseconds: 120));
      final aimed = t.index;
      // 停稳约 140ms（包含微小抖动），随后在离屏前 60ms 内指腹滚动 9px。
      t.update(140.5, 0, timeStamp: const Duration(milliseconds: 190));
      t.update(140, 0, timeStamp: const Duration(milliseconds: 260));
      t.update(140 + drift * .4, 0, timeStamp: const Duration(milliseconds: 290));
      t.update(140 + drift, 0, timeStamp: const Duration(milliseconds: 310));
      expect(t.index, isNot(aimed));
      expect(t.settleRelease(const Duration(milliseconds: 320)), isTrue);
      expect(t.index, aimed);
    }
  });

  test('快速扫到首楼后抬手向右回弹仍提交首楼，常规快扫不被回退', () {
    final bounce = TopicScrubTracker(
      startIndex: 9001,
      totalCount: 10001,
      surfaceWidth: 320,
      startX: 300,
      startTime: Duration.zero,
    );
    bounce.update(200, 0, timeStamp: const Duration(milliseconds: 30));
    bounce.update(100, 0, timeStamp: const Duration(milliseconds: 60));
    bounce.update(0, 0, timeStamp: const Duration(milliseconds: 90));
    expect(bounce.index, 1);
    bounce.update(4, 0, timeStamp: const Duration(milliseconds: 110));
    bounce.update(9, 0, timeStamp: const Duration(milliseconds: 125));
    expect(bounce.index, greaterThan(1));
    expect(bounce.settleRelease(const Duration(milliseconds: 135)), isTrue);
    expect(bounce.index, 1);

    final sweep = TopicScrubTracker(
      startIndex: 1001,
      totalCount: 10001,
      surfaceWidth: 320,
      startX: 40,
      startTime: Duration.zero,
    );
    sweep.update(110, 0, timeStamp: const Duration(milliseconds: 32));
    sweep.update(180, 0, timeStamp: const Duration(milliseconds: 64));
    sweep.update(250, 0, timeStamp: const Duration(milliseconds: 96));
    final landed = sweep.index;
    expect(sweep.settleRelease(const Duration(milliseconds: 110)), isFalse);
    expect(sweep.index, landed);
  });

  test('逐楼档抬手下垂掉档并偏移时保留逐楼目标，翻楼边界有回差防抖', () {
    final t = TopicScrubTracker(
      startIndex: 6686,
      totalCount: 10001,
      surfaceWidth: 320,
      startX: 200,
      startTime: Duration.zero,
    );
    t.update(202, 76, timeStamp: const Duration(milliseconds: 80));
    expect(t.scale, TopicScrubScale.single);
    // 刚跨过翻楼阈值（约 +9.5px）后微抖 -3px 不会立刻退回上一楼。
    t.update(212, 76, timeStamp: const Duration(milliseconds: 160));
    expect(t.index, 6687);
    t.update(209, 76, timeStamp: const Duration(milliseconds: 220));
    expect(t.index, 6687);
    // 抬手时拇指下垂掉回全帖并横向滚偏 8px，松手仍锁定 6687 且档位不闪烁。
    t.update(211, 40, timeStamp: const Duration(milliseconds: 260));
    t.update(213, 6, timeStamp: const Duration(milliseconds: 280));
    t.update(221, 4, timeStamp: const Duration(milliseconds: 300));
    expect(t.scale, TopicScrubScale.whole);
    expect(t.index, greaterThan(6700));
    expect(t.settleRelease(const Duration(milliseconds: 315)), isTrue);
    expect(t.index, 6687);
    expect(t.scale, TopicScrubScale.single);
  });

  test('静止超过抬手窗口后干净松手和逐楼主动挪一楼均不被吞掉', () {
    final clean = TopicScrubTracker(
      startIndex: 5001,
      totalCount: 10001,
      surfaceWidth: 320,
      startX: 160,
      startTime: Duration.zero,
    );
    clean.update(200, 0, timeStamp: const Duration(milliseconds: 80));
    final landed = clean.index;
    expect(clean.settleRelease(const Duration(milliseconds: 240)), isFalse);
    expect(clean.index, landed);

    final singleStep = TopicScrubTracker(
      startIndex: 5001,
      totalCount: 10001,
      surfaceWidth: 320,
      startX: 160,
      startTime: Duration.zero,
    );
    singleStep.update(160, 76, timeStamp: const Duration(milliseconds: 20));
    singleStep.update(174, 76, timeStamp: const Duration(milliseconds: 260));
    expect(singleStep.index, 5002);
    expect(singleStep.settleRelease(const Duration(milliseconds: 270)), isFalse);
    expect(singleStep.index, 5002);
  });
}
