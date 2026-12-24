import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/cf_auto_tap/cf_native_click.dart';
import 'package:fluxdo/services/cf_auto_tap/cf_auto_tapper.dart';
import 'package:fluxdo/services/cf_auto_tap/cf_tap_policy.dart';

const _point = CfTapLocation.point(nx: 0.3, ny: 0.4, source: 'iframe');

/// 可控的假环境：定位结果按队列给出；「等反馈」的窗口由测试决定何时到点，
/// 其他等待立即结束。
class _Harness {
  _Harness({
    List<CfTapLocation>? locations,
    this.dispatchResult = const CfTapDispatch.ok(),
  }) : locations = locations ?? [_point];

  final List<CfTapLocation> locations;
  CfTapDispatch dispatchResult;
  bool canTap = true;
  int locateCalls = 0;
  final taps = <(double, double)>[];
  final logs = <String>[];
  final effectWindows = <Completer<void>>[];

  /// 送出点按时 Turnstile 是否立即响应
  bool turnstileReacts = false;

  late final CfAutoTapper tapper = CfAutoTapper(
    locate: () async {
      final i = locateCalls++;
      return locations[i < locations.length ? i : locations.length - 1];
    },
    dispatch: (nx, ny) async {
      taps.add((nx, ny));
      if (dispatchResult.ok && turnstileReacts) {
        scheduleMicrotask(tapper.interactionEnded);
      }
      return dispatchResult;
    },
    canTap: () => canTap,
    log: logs.add,
    delay: (duration) {
      if (duration != CfTapPolicy.effectWindow) return Future<void>.value();
      final window = Completer<void>();
      effectWindows.add(window);
      return window.future;
    },
  );

  /// 让所有挂着的「等反馈」窗口到点
  Future<void> elapseEffectWindows() async {
    for (var round = 0; round < 10; round++) {
      await pumpEventQueue();
      final open = effectWindows.where((w) => !w.isCompleted).toList();
      if (open.isEmpty) return;
      for (final w in open) {
        w.complete();
      }
    }
  }
}

void main() {
  group('CfAutoTapper', () {
    test('点下去后 Turnstile 响应：算点中，只点一次', () async {
      final h = _Harness()..turnstileReacts = true;
      final outcome = await h.tapper.run();
      expect(outcome, CfTapOutcome.effective);
      expect(h.taps, [(0.3, 0.4)]);
    });

    test('没反馈：本回合重试到额度用完', () async {
      final h = _Harness();
      final future = h.tapper.run();
      await h.elapseEffectWindows();
      expect(await future, CfTapOutcome.noEffect);
      expect(h.taps.length, CfTapPolicy.maxAttemptsPerRound);
    });

    test('新回合（interactiveTimeout 后）能再点，但整页不超过上限', () async {
      final h = _Harness();
      for (var round = 0; round < 3; round++) {
        h.tapper.newRound();
        final future = h.tapper.run();
        await h.elapseEffectWindows();
        await future;
      }
      expect(h.taps.length, CfTapPolicy.maxAttemptsPerDocument);
    });

    test('取消正在等反馈的回合不算点中，也不返还已用的次数', () async {
      final h = _Harness();
      for (var i = 0; i < CfTapPolicy.maxAttemptsPerDocument; i++) {
        h.tapper.newRound();
        final pending = h.tapper.run();
        await pumpEventQueue();
        expect(h.taps, hasLength(i + 1));
        h.tapper.cancelRound();
        expect(await pending, CfTapOutcome.skipped);
        expect(h.tapper.effectiveAt, isNull);
      }
      h.tapper.newRound();
      expect(await h.tapper.run(), CfTapOutcome.skipped);
      expect(h.taps, hasLength(CfTapPolicy.maxAttemptsPerDocument));
    });

    test('点中后 Cloudflare 重发挑战：点中达到上限就不再继续自动点', () async {
      final h = _Harness()..turnstileReacts = true;
      for (var i = 0; i < CfTapPolicy.maxEffectivePerPage; i++) {
        h.tapper.newDocument();
        expect(await h.tapper.run(), CfTapOutcome.effective);
      }
      h.tapper.newDocument();
      expect(await h.tapper.run(), CfTapOutcome.skipped);
      expect(h.taps, hasLength(CfTapPolicy.maxEffectivePerPage));
    });

    test('新文档：文档额度清零（未耗尽整页上限时可继续点）', () async {
      final h = _Harness();
      final pending = h.tapper.run();
      await pumpEventQueue();
      expect(h.tapper.documentAttempts, 1);
      h.tapper.newDocument();
      await h.elapseEffectWindows();
      await pending;
      expect(h.tapper.documentAttempts, 0);
      h.turnstileReacts = true;
      final future = h.tapper.run();
      expect(await future, CfTapOutcome.effective);
    });

    test('被遮罩盖住：等一会儿再定位，揭开后再点', () async {
      final h = _Harness(
        locations: const [
          CfTapLocation.unavailable('masked'),
          CfTapLocation.unavailable('masked'),
          _point,
        ],
      )..turnstileReacts = true;
      expect(await h.tapper.run(), CfTapOutcome.effective);
      expect(h.locateCalls, 3);
      expect(h.taps.length, 1);
    });

    test('一直定位不到：不点，也不占额度', () async {
      final h = _Harness(
        locations: const [CfTapLocation.unavailable('occluded')],
      );
      expect(await h.tapper.run(), CfTapOutcome.notLocated);
      expect(h.locateCalls, CfTapPolicy.locateAttempts);
      expect(h.taps, isEmpty);
      expect(h.tapper.documentAttempts, 0);
      expect(h.logs.last, contains('occluded'));
    });

    test('原生端找不到目标 WebView：不重试', () async {
      final h = _Harness(
        dispatchResult: const CfTapDispatch.failed('view_not_found'),
      );
      expect(await h.tapper.run(), CfTapOutcome.dispatchFailed);
      expect(h.taps.length, 1);
    });

    test('条件不满足（纯后台轮次等）：什么都不做', () async {
      final h = _Harness()..canTap = false;
      expect(await h.tapper.run(), CfTapOutcome.skipped);
      expect(h.locateCalls, 0);
    });

    test('等反馈期间换了文档：放弃，不再重试', () async {
      final h = _Harness();
      final future = h.tapper.run();
      await pumpEventQueue();
      h.tapper.newDocument();
      await h.elapseEffectWindows();
      expect(await future, CfTapOutcome.skipped);
      expect(h.taps.length, 1);
    });

    test('用户自己点了（interactiveEnd）：本回合不再点', () async {
      final h = _Harness();
      h.tapper.interactionEnded();
      expect(await h.tapper.run(), CfTapOutcome.skipped);
      expect(h.taps, isEmpty);
    });

    test('running / effectiveAt：点中记时刻，换文档清空', () async {
      final h = _Harness()..turnstileReacts = true;
      expect(h.tapper.effectiveAt, isNull);
      final future = h.tapper.run();
      expect(h.tapper.running, isTrue);
      await future;
      expect(h.tapper.running, isFalse);
      expect(h.tapper.effectiveAt, isNotNull);
      h.tapper.newDocument();
      expect(h.tapper.effectiveAt, isNull);
    });

    test('没点中不记 effectiveAt', () async {
      final h = _Harness();
      final future = h.tapper.run();
      await h.elapseEffectWindows();
      await future;
      expect(h.tapper.effectiveAt, isNull);
    });

    test('并发调用共享同一个流程', () async {
      final h = _Harness()..turnstileReacts = true;
      final results = await Future.wait([h.tapper.run(), h.tapper.run()]);
      expect(results, everyElement(CfTapOutcome.effective));
      expect(h.taps.length, 1);
    });

    test('首次点击前等待反应延迟，期间取消或交互结束时不派发点按', () async {
      final reaction = Completer<void>();
      final delays = <Duration>[];
      final taps = <(double, double)>[];
      late CfAutoTapper tapper;
      tapper = CfAutoTapper(
        locate: () async => _point,
        dispatch: (nx, ny) async {
          taps.add((nx, ny));
          return const CfTapDispatch.ok();
        },
        canTap: () => true,
        delay: (duration) {
          delays.add(duration);
          return reaction.future;
        },
      );
      final pending = tapper.run();
      await pumpEventQueue();
      expect(delays, hasLength(1));
      expect(delays.single >= CfTapPolicy.reactionDelayMin, isTrue);
      expect(delays.single <= CfTapPolicy.reactionDelayMax, isTrue);
      expect(taps, isEmpty);

      tapper.interactionEnded();
      reaction.complete();
      expect(await pending, CfTapOutcome.skipped);
      expect(taps, isEmpty);
    });
  });

  group('CfNativeClick.decodeLocation', () {
    test('Android 双层 JSON 字符串', () {
      const raw =
          '"{\\"ok\\":true,\\"x\\":120,\\"y\\":200,\\"vw\\":400,\\"vh\\":800,\\"source\\":\\"iframe\\"}"';
      final location = CfNativeClick.decodeLocation(raw);
      expect(location.found, isTrue);
      expect(location.nx, closeTo(0.3, 1e-9));
      expect(location.ny, closeTo(0.25, 1e-9));
      expect(location.source, 'iframe');
    });

    test('脚本报告的原因原样带回', () {
      final location = CfNativeClick.decodeLocation(
        '{"ok":false,"reason":"masked"}',
      );
      expect(location.found, isFalse);
      expect(location.reason, 'masked');
    });

    test('坏数据 / 缺字段 / 视口为 0 / 点在视口外都不点', () {
      expect(CfNativeClick.decodeLocation(null).reason, 'bad_result');
      expect(CfNativeClick.decodeLocation('not json').reason, 'bad_result');
      expect(
        CfNativeClick.decodeLocation({'ok': true, 'x': 1, 'y': 1}).reason,
        'bad_result',
      );
      expect(
        CfNativeClick.decodeLocation({
          'ok': true,
          'x': 1,
          'y': 1,
          'vw': 0,
          'vh': 10,
        }).reason,
        'bad_result',
      );
      expect(
        CfNativeClick.decodeLocation({
          'ok': true,
          'x': 500,
          'y': 1,
          'vw': 400,
          'vh': 800,
        }).reason,
        'out_of_viewport',
      );
    });
  });

  group('CfAutoTap', () {
    tearDown(() {
      CfAutoTap.enabled = false;
      CfAutoTap.debugSupportedOverride = null;
    });

    test('默认关闭；开启且平台支持才生效', () {
      expect(CfAutoTap.enabled, isFalse);
      CfAutoTap.debugSupportedOverride = true;
      expect(CfAutoTap.active, isFalse);
      CfAutoTap.enabled = true;
      expect(CfAutoTap.active, isTrue);
      CfAutoTap.debugSupportedOverride = false;
      expect(CfAutoTap.active, isFalse);
    });

    test('平台不支持时不调原生通道', () async {
      CfAutoTap.debugSupportedOverride = false;
      final result = await CfNativeClick.tap(viewId: 1, nx: 0.5, ny: 0.5);
      expect(result.ok, isFalse);
      expect(result.reason, 'unsupported');
    });
  });

  test('优先精确匹配交互 iframe，closed shadow root 时回退到宿主 div 并过滤干扰元素', () async {
    final result = await Process.run('node', [
      '-e',
      '''
const assert = require('node:assert/strict');
const sender = {};
const window = {_cf_chl_opt: {}, __fluxdoCfInteractionSource: sender};
const innerWidth = 400, innerHeight = 800;
const getComputedStyle = () => ({});
const rect = () => ({left: 0, top: 0, width: 300, height: 65});
const thinRect = () => ({left: 0, top: 0, width: 300, height: 20});
const thinSpacerDiv = {
  children: [],
  textContent: '',
  getBoundingClientRect: thinRect,
  contains: () => false,
};
const textDiv = {
  children: [],
  textContent: '请完成验证',
  getBoundingClientRect: rect,
  contains: () => false,
};
const pageDiv = {
  children: [],
  textContent: '',
  getBoundingClientRect: rect,
  contains: () => false,
};
const stageHostDiv = {
  children: [],
  textContent: '',
  getBoundingClientRect: rect,
  contains: () => false,
};
const otherFrame = {
  contentWindow: {},
  getBoundingClientRect: rect,
  contains: () => false,
};
const nestedFrame = {
  contentWindow: {},
  getBoundingClientRect: rect,
  contains: () => false,
};
let challengeFrames = [];
let fallbackFrames = [];
let stageDivs = [];
let divs = [];
let hit = null;
const document = {
  querySelectorAll: selector => {
    if (selector === 'iframe[src^="https://challenges.cloudflare.com/"]') {
      return challengeFrames;
    }
    if (selector === '.cf-turnstile div') {
      return stageDivs;
    }
    if (selector === 'div') return divs;
    return fallbackFrames;
  },
  elementFromPoint: () => hit,
};
function locate() { return JSON.parse(${CfNativeClick.locatorScript}); }

// 1. 没有本轮交互源时一律不点
window.__fluxdoCfInteractionSource = null;
divs = [stageHostDiv];
hit = stageHostDiv;
assert.equal(locate().ok, false);
window.__fluxdoCfInteractionSource = sender;

// 2. closed shadow root 场景：过滤无关 iframe、细条占位 div 和带文本 div，优先挑战容器内宿主 div
challengeFrames = [otherFrame];
fallbackFrames = [otherFrame];
stageDivs = [stageHostDiv];
divs = [thinSpacerDiv, textDiv, pageDiv, stageHostDiv];
hit = otherFrame;
assert.equal(locate().ok, false);
hit = thinSpacerDiv;
assert.equal(locate().ok, false);
hit = textDiv;
assert.equal(locate().ok, false);
hit = stageHostDiv;
const shadowHit = locate();
assert.equal(shadowHit.ok, true);
assert.equal(shadowHit.source, 'shadow-host');
assert.ok(shadowHit.x >= 32 - 3.5 && shadowHit.x <= 32 + 3.5);
assert.ok(shadowHit.y >= 32.5 - 3.5 && shadowHit.y <= 32.5 + 3.5);

// 3. 容器类名变动时回退到全页空 div
stageDivs = [];
hit = pageDiv;
const pageHostHit = locate();
assert.equal(pageHostHit.ok, true);
assert.equal(pageHostHit.source, 'shadow-host');

// 4. 嵌套 iframe 兜底（非 challenges.cloudflare.com 直出）可命中
fallbackFrames = [otherFrame, nestedFrame];
hit = nestedFrame;
const nestedHit = locate();
assert.equal(nestedHit.ok, true);
assert.equal(nestedHit.source, 'iframe');

// 5. light DOM 精确匹配到交互 iframe：只认它，被遮挡时不回退到宿主 div
const matchedFrame = {
  contentWindow: sender,
  getBoundingClientRect: rect,
  contains: () => false,
};
challengeFrames = [otherFrame, matchedFrame];
fallbackFrames = [otherFrame, matchedFrame];
stageDivs = [stageHostDiv];
divs = [stageHostDiv];
hit = matchedFrame;
const exactHit = locate();
assert.equal(exactHit.ok, true);
assert.equal(exactHit.source, 'iframe');
hit = stageHostDiv;
const exactOccluded = locate();
assert.equal(exactOccluded.ok, false);
assert.equal(exactOccluded.reason, 'occluded');
''',
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  });

  test('定位脚本不查询会触发 Cloudflare 重发挑战的 #challenge-* 选择器', () {
    expect(CfNativeClick.locatorScript, isNot(contains('#challenge-stage')));
    expect(CfNativeClick.locatorScript, isNot(contains('#challenge-form')));
    expect(CfNativeClick.locatorScript, isNot(contains('#challenge-running')));
  });

  test('定位脚本认的 DOM 遮罩与验证页注入的一致', () {
    final service = File('lib/services/cf_challenge_service.dart')
        .readAsStringSync();
    expect(service, contains("mask.id = '__fluxdoCfMask'"));
    expect(service, contains('window.__fluxdoHideCfMask = function'));
    expect(CfNativeClick.locatorScript, contains("'__fluxdoCfMask'"));
    expect(CfNativeClick.locatorScript, contains('__fluxdoHideCfMask'));
  });
}
