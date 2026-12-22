import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/cf_auto_tap/cf_tap_policy.dart';

void main() {
  group('shouldAttempt', () {
    bool attempt({
      bool enabled = true,
      bool interactiveSignaled = true,
      bool done = false,
    }) => CfTapPolicy.shouldAttempt(
      enabled: enabled,
      interactiveSignaled: interactiveSignaled,
      done: done,
    );

    test('已开启、要人工操作、未结束：点', () {
      expect(attempt(), isTrue);
    });

    test('没开启或平台不支持 / 还在转圈 / 已结束：不点', () {
      expect(attempt(enabled: false), isFalse);
      expect(attempt(interactiveSignaled: false), isFalse);
      expect(attempt(done: true), isFalse);
    });
  });

  test('整个验证页最多点 4 次', () {
    expect(
      CfTapPolicy.hasBudget(
        roundAttempts: 0,
        documentAttempts: 0,
        pageAttempts: 3,
      ),
      isTrue,
    );
    expect(
      CfTapPolicy.hasBudget(
        roundAttempts: 0,
        documentAttempts: 0,
        pageAttempts: 4,
      ),
      isFalse,
    );
  });

  test('点击额度：每回合 2 次、每文档 3 次', () {
    expect(
      CfTapPolicy.hasBudget(roundAttempts: 0, documentAttempts: 0),
      isTrue,
    );
    expect(
      CfTapPolicy.hasBudget(roundAttempts: 1, documentAttempts: 2),
      isTrue,
    );
    expect(
      CfTapPolicy.hasBudget(roundAttempts: 2, documentAttempts: 2),
      isFalse,
    );
    expect(
      CfTapPolicy.hasBudget(roundAttempts: 0, documentAttempts: 3),
      isFalse,
    );
  });

  group('checkboxOffset', () {
    test('标准 300x65 widget：点左侧勾选框，而不是正中间', () {
      final offset = CfTapPolicy.checkboxOffset(300, 65)!;
      expect(offset.dx, 32);
      expect(offset.dy, 32.5);
    });

    test('窄一点的标准 widget 按比例缩', () {
      final offset = CfTapPolicy.checkboxOffset(200, 65)!;
      expect(offset.dx, closeTo(24, 1e-9));
    });

    test('compact / 整页这类布局不确定的尺寸不点', () {
      expect(CfTapPolicy.checkboxOffset(150, 140), isNull);
      expect(CfTapPolicy.checkboxOffset(400, 400), isNull);
      expect(CfTapPolicy.checkboxOffset(120, 65), isNull);
    });
  });
}
