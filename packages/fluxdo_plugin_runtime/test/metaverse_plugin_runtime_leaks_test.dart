import 'package:fluxdo_plugin_runtime/fluxdo_plugin_runtime.dart';
// ignore: depend_on_referenced_packages
import 'package:test/test.dart';

class _MockJsEngine implements MetaverseScriptEngine {
  final codes = <String>[];
  final jsTimers = <int, String>{};
  final firedTimerIds = <int>[];
  final droppedTimerIds = <int>[];
  bool disposed = false;

  static final _timerCall = RegExp(r'^__fluxdoMetaverse\.timer\((\d+)\)$');
  static final _dropTimerCall = RegExp(
    r'^__fluxdoMetaverse\.dropTimer\((\d+)\)$',
  );

  @override
  void Function(Object? message)? onMessage;

  @override
  void Function(String reason)? onFatal;

  /// 模拟 JS 侧 `setTimeout`：先写入 `timers[id]`，再向宿主发注册消息。
  void simulateSetTimeout(int id, {int ms = 5000}) {
    jsTimers[id] = 'closure#$id';
    onMessage?.call({'t': 'timer', 'op': 'set', 'id': id, 'ms': ms});
  }

  /// 模拟 JS 侧 `clearTimeout`：删除本地闭包并通知宿主取消。
  void simulateClearTimeout(int id) {
    if (!jsTimers.containsKey(id)) return;
    jsTimers.remove(id);
    onMessage?.call({'t': 'timer', 'op': 'clear', 'id': id});
  }

  @override
  Future<void> evaluate(String code, {String name = ''}) async {
    codes.add(code);
    final dropMatch = _dropTimerCall.firstMatch(code);
    if (dropMatch != null) {
      final id = int.parse(dropMatch.group(1)!);
      jsTimers.remove(id);
      droppedTimerIds.add(id);
      return;
    }
    final fireMatch = _timerCall.firstMatch(code);
    if (fireMatch != null) {
      final id = int.parse(fireMatch.group(1)!);
      if (jsTimers.remove(id) != null) {
        firedTimerIds.add(id);
      }
    }
  }

  @override
  void dispose() {
    disposed = true;
  }
}

class _RecordingBridge implements MetaversePluginBridge {
  final logs = <(String level, String message)>[];

  @override
  Future<Object?> call(String method, Map<String, Object?> params) async =>
      null;

  @override
  void log(String level, String message) {
    logs.add((level, message));
  }
}

void main() {
  group('L-P1-18 MetaversePluginRuntime 定时器与 Surface 数据配额回归', () {
    late _MockJsEngine engine;
    late _RecordingBridge bridge;
    late MetaversePluginRuntime runtime;

    setUp(() async {
      engine = _MockJsEngine();
      bridge = _RecordingBridge();
      runtime = await MetaversePluginRuntime.start(
        engineFactory: () async => engine,
        script: '',
        bridge: bridge,
      );
    });

    tearDown(() => runtime.dispose());

    test('前导脚本暴露 __fluxdoMetaverse.dropTimer 以清理超限定时器闭包', () {
      expect(metaversePluginPrelude, contains('dropTimer: function (id)'));
      expect(metaversePluginPrelude, contains('delete timers[id]'));
    });

    test('超过 64 个定时器时回通知 JS 删除超限项（零滞留），不误删已活跃重复 id', () {
      runtime.openSurface(kind: 'card');

      // 注册满 64 个合法定时器
      for (var id = 1; id <= MetaversePluginRuntime.maxTimers; id++) {
        engine.simulateSetTimeout(id, ms: 5000);
      }
      expect(runtime.activeTimerCount, MetaversePluginRuntime.maxTimers);
      expect(engine.jsTimers.length, MetaversePluginRuntime.maxTimers);
      expect(engine.droppedTimerIds, isEmpty);

      // 超过上限的第 65..70 个定时器被拒绝，并回通知 JS 删除 timers[id]
      for (var id = 65; id <= 70; id++) {
        engine.simulateSetTimeout(id, ms: 5000);
      }
      expect(runtime.activeTimerCount, MetaversePluginRuntime.maxTimers);
      expect(engine.jsTimers.length, MetaversePluginRuntime.maxTimers);
      expect(engine.droppedTimerIds, [65, 66, 67, 68, 69, 70]);
      for (var id = 65; id <= 70; id++) {
        expect(engine.jsTimers.containsKey(id), isFalse);
      }
      expect(
        bridge.logs.where((e) => e.$1 == 'warn' && e.$2.contains('定时器数量已达上限')),
        hasLength(6),
      );

      // 重复发送已活跃 id=1 的注册消息时，不误删正在使用的 timers[1]
      engine.onMessage?.call({'t': 'timer', 'op': 'set', 'id': 1, 'ms': 5000});
      expect(engine.jsTimers.containsKey(1), isTrue);
      expect(engine.droppedTimerIds, isNot(contains(1)));

      // 取消一个活跃定时器后，可重新注册新定时器
      engine.simulateClearTimeout(1);
      expect(runtime.activeTimerCount, MetaversePluginRuntime.maxTimers - 1);
      engine.simulateSetTimeout(71, ms: 5000);
      expect(runtime.activeTimerCount, MetaversePluginRuntime.maxTimers);
      expect(engine.jsTimers.containsKey(71), isTrue);
      expect(engine.droppedTimerIds, isNot(contains(71)));
    });

    test('_handleData 限制单 Surface 键数上限，拦截超限新键但允许覆写已有键', () {
      final surface = runtime.openSurface(kind: 'card');
      final notifications = <(String, Object?)>[];
      surface.onData = (key, value) => notifications.add((key, value));

      for (var i = 0; i < MetaversePluginRuntime.maxDataKeysPerSurface; i++) {
        engine.onMessage?.call({
          't': 'data',
          's': surface.id,
          'k': 'k$i',
          'v': i,
        });
      }
      expect(surface.data.length, MetaversePluginRuntime.maxDataKeysPerSurface);
      expect(notifications.length, MetaversePluginRuntime.maxDataKeysPerSurface);

      // 第 257 个新键被拦截并记录错误日志，不写入也不触发 onData
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'overflow_key',
        'v': 'blocked',
      });
      expect(surface.data.containsKey('overflow_key'), isFalse);
      expect(surface.data.length, MetaversePluginRuntime.maxDataKeysPerSurface);
      expect(notifications.length, MetaversePluginRuntime.maxDataKeysPerSurface);
      expect(
        bridge.logs.any(
          (e) => e.$1 == 'error' && e.$2.contains('超出单界面键数上限'),
        ),
        isTrue,
      );

      // 覆写已存在的键仍正常生效
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'k0',
        'v': 'updated',
      });
      expect(surface.data['k0'], 'updated');
      expect(
        notifications.length,
        MetaversePluginRuntime.maxDataKeysPerSurface + 1,
      );
    });

    test('_handleData 限制单 Surface 累计节点配额，覆写按净增量核算且多 Surface 互不影响', () {
      final surfaceA = runtime.openSurface(kind: 'page', page: 'a');
      final surfaceB = runtime.openSurface(kind: 'page', page: 'b');

      // 单次写入恰好 20,000 节点（List 本身 1 + 19,999 个标量），连续写 5 个键达到 100,000 上限
      final maxWriteList = List<int>.filled(
        MetaversePluginRuntime.maxDataNodesPerWrite - 1,
        1,
      );
      for (var i = 0; i < 5; i++) {
        engine.onMessage?.call({
          't': 'data',
          's': surfaceA.id,
          'k': 'batch_$i',
          'v': maxWriteList,
        });
      }
      expect(
        surfaceA.dataNodeCount,
        MetaversePluginRuntime.maxDataNodesPerSurface,
      );

      // 再写入哪怕 1 个节点也会超出 100,000 累计配额，应被拦截并记录日志
      var overflowNotified = false;
      surfaceA.onData = (k, _) {
        if (k == 'overflow_node') overflowNotified = true;
      };
      engine.onMessage?.call({
        't': 'data',
        's': surfaceA.id,
        'k': 'overflow_node',
        'v': 'x',
      });
      expect(surfaceA.data.containsKey('overflow_node'), isFalse);
      expect(overflowNotified, isFalse);
      expect(
        surfaceA.dataNodeCount,
        MetaversePluginRuntime.maxDataNodesPerSurface,
      );
      expect(
        bridge.logs.any(
          (e) => e.$1 == 'error' && e.$2.contains('超出单界面节点配额'),
        ),
        isTrue,
      );

      // 另一块 Surface 配额独立，不受影响
      engine.onMessage?.call({
        't': 'data',
        's': surfaceB.id,
        'k': 'title',
        'v': 'ok',
      });
      expect(surfaceB.data['title'], 'ok');
      expect(surfaceB.dataNodeCount, 1);

      // 覆写大键释放配额后，新键恢复可写
      engine.onMessage?.call({
        't': 'data',
        's': surfaceA.id,
        'k': 'batch_0',
        'v': '',
      });
      expect(
        surfaceA.dataNodeCount,
        MetaversePluginRuntime.maxDataNodesPerSurface -
            MetaversePluginRuntime.maxDataNodesPerWrite +
            1,
      );
      engine.onMessage?.call({
        't': 'data',
        's': surfaceA.id,
        'k': 'overflow_node',
        'v': 'accepted',
      });
      expect(surfaceA.data['overflow_node'], 'accepted');

      // 同键高频覆写按净增量核算，不会累积耗尽配额
      final mediumList = List<int>.filled(9999, 2); // 10,000 节点
      for (var i = 0; i < 15; i++) {
        engine.onMessage?.call({
          't': 'data',
          's': surfaceB.id,
          'k': 'stream',
          'v': mediumList,
        });
      }
      expect(surfaceB.dataNodeCount, 10001);
    });

    test('dispose() 彻底取消所有 Dart Timer 并清理表面与引擎绑定', () async {
      final surface = runtime.openSurface(kind: 'card');
      surface.onData = (_, _) {};

      for (var id = 1; id <= 5; id++) {
        engine.simulateSetTimeout(id, ms: 30);
      }
      expect(runtime.activeTimerCount, 5);

      runtime.dispose();

      expect(runtime.isDisposed, isTrue);
      expect(runtime.activeTimerCount, 0);
      expect(runtime.surfaces, isEmpty);
      expect(surface.onData, isNull);
      expect(engine.onMessage, isNull);
      expect(engine.onFatal, isNull);
      expect(engine.disposed, isTrue);

      // 等待超过原定时器延迟，确认无任何残留 Dart Timer 触发
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(engine.firedTimerIds, isEmpty);
    });
  });

  group('Blocker #12 surface._data 文本与嵌套键名预算', () {
    late _MockJsEngine engine;
    late _RecordingBridge bridge;
    late MetaversePluginRuntime runtime;

    setUp(() async {
      engine = _MockJsEngine();
      bridge = _RecordingBridge();
      runtime = await MetaversePluginRuntime.start(
        engineFactory: () async => engine,
        script: '',
        bridge: bridge,
        maxDataTextUnitsPerWrite: 40,
        maxDataTextUnitsPerSurface: 60,
      );
    });

    tearDown(() => runtime.dispose());

    test('(a) 单次超长字符串被拒，且保持已有原值与预算计数不变', () {
      final surface = runtime.openSurface(kind: 'card');
      final notifications = <(String, Object?)>[];
      surface.onData = (key, value) => notifications.add((key, value));

      // 合法写入：'msg'(3) + 'hello'(5) = 8 <= 40
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'msg',
        'v': 'hello',
      });
      expect(surface.data['msg'], 'hello');
      expect(surface.dataNodeCount, 1);
      expect(surface.dataTextUnits, 8);
      expect(notifications, hasLength(1));

      // 覆写同键超单次文本上限：'msg'(3) + 38 = 41 > 40 -> 拒绝并保持原值不变
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'msg',
        'v': 'a' * 38,
      });
      expect(surface.data['msg'], 'hello');
      expect(surface.dataNodeCount, 1);
      expect(surface.dataTextUnits, 8);
      expect(notifications, hasLength(1));
      expect(
        bridge.logs.any((e) => e.$1 == 'error' && e.$2.contains('文本过大')),
        isTrue,
      );

      // 写入新键超单次文本上限：'big'(3) + 38 = 41 > 40 -> 拒绝且不新增键
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'big',
        'v': 'b' * 38,
      });
      expect(surface.data.containsKey('big'), isFalse);
      expect(surface.dataNodeCount, 1);
      expect(surface.dataTextUnits, 8);
      expect(notifications, hasLength(1));
    });

    test('(b) 嵌套超长键名被拒（含多级嵌套与带 null 值的超大嵌套键）', () {
      final surface = runtime.openSurface(kind: 'card');
      var notified = false;
      surface.onData = (_, _) => notified = true;

      // 多级嵌套键名超单次文本上限：'m'(1) + 'nested'(6) + 35 + '1'(1) = 43 > 40
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'm',
        'v': {
          'nested': {'k' * 35: '1'},
        },
      });
      expect(surface.data.containsKey('m'), isFalse);
      expect(surface.dataNodeCount, 0);
      expect(surface.dataTextUnits, 0);
      expect(notified, isFalse);
      expect(
        bridge.logs.any((e) => e.$1 == 'error' && e.$2.contains('文本过大')),
        isTrue,
      );

      // 即使嵌套键对应值为 null（会被过滤），超长嵌套键名同样在单次校验阶段被拒绝
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'm',
        'v': {'k' * 40: null},
      });
      expect(surface.data.containsKey('m'), isFalse);
      expect(surface.dataNodeCount, 0);
      expect(surface.dataTextUnits, 0);
      expect(notified, isFalse);

      // 合法嵌套 Map 正常写入并精确计入全部层级键名与字符串值：'m'(1)+'ab'(2)+'cd'(2)+'ef'(2)=7
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'm',
        'v': {
          'ab': {'cd': 'ef'},
        },
      });
      expect(surface.data['m'], {
        'ab': {'cd': 'ef'},
      });
      expect(surface.dataNodeCount, 3);
      expect(surface.dataTextUnits, 7);
      expect(notified, isTrue);
    });

    test('(c) 多次合法更新累计超限被拒，且拒收时保持原状态不变', () {
      final surface = runtime.openSurface(kind: 'page', page: 'detail');
      final notifications = <(String, Object?)>[];
      surface.onData = (key, value) => notifications.add((key, value));

      // 写入 'a'(1) + 29 = 30 <= 40，累计 30 <= 60
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'a',
        'v': 'x' * 29,
      });
      // 写入 'b'(1) + 29 = 30 <= 40，累计 60 <= 60
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'b',
        'v': 'y' * 29,
      });
      expect(surface.dataTextUnits, 60);
      expect(notifications, hasLength(2));

      // 新增 'c'(1) + ''(0) = 1 -> 累计 61 > 60，被累计文本配额拒绝
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'c',
        'v': '',
      });
      expect(surface.data.containsKey('c'), isFalse);
      expect(surface.dataTextUnits, 60);
      expect(notifications, hasLength(2));
      expect(
        bridge.logs.any(
          (e) => e.$1 == 'error' && e.$2.contains('超出单界面文本配额'),
        ),
        isTrue,
      );

      // 覆写已有键 'a' 为 30 字符（单次 31 <= 40，但累计 61 > 60）-> 拒绝并保持原值不变
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'a',
        'v': 'x' * 30,
      });
      expect(surface.data['a'], 'x' * 29);
      expect(surface.dataTextUnits, 60);
      expect(notifications, hasLength(2));
    });

    test('(d) 大值被小值覆写或嵌套大键被删除后，节点与文本预算精确恢复并允许新写入', () {
      final surface = runtime.openSurface(kind: 'page', page: 'detail');

      // 'doc'(3) + 'long_section_title'(18) + '1234567890'(10) + 'keep'(4) + 'ok'(2) = 37
      // 节点数：Map(1) + 2 个标量 = 3
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'doc',
        'v': {'long_section_title': '1234567890', 'keep': 'ok'},
      });
      // 'tail'(4) + 19 = 23，累计 60，节点数 4
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'tail',
        'v': 'z' * 19,
      });
      expect(surface.dataTextUnits, 60);
      expect(surface.dataNodeCount, 4);

      // 满配额时新写入被拒绝
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'new',
        'v': '12345',
      });
      expect(surface.data.containsKey('new'), isFalse);

      // 1. 删除嵌套 Map 中的大键（置 null 由 _sanitize 移除）：'doc' 降为 3 + 4 + 2 = 9 字符、2 节点
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'doc',
        'v': {'long_section_title': null, 'keep': 'ok'},
      });
      expect(surface.data['doc'], {'keep': 'ok'});
      expect(surface.dataTextUnits, 32);
      expect(surface.dataNodeCount, 3);

      // 预算恢复后允许写入 'new'(3) + '12345'(5) = 8 -> 累计 40，节点数 4
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'new',
        'v': '12345',
      });
      expect(surface.data['new'], '12345');
      expect(surface.dataTextUnits, 40);
      expect(surface.dataNodeCount, 4);

      // 2. 顶层大值被空串覆写：'tail' 从 23 降至 4 -> 累计 21
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'tail',
        'v': '',
      });
      expect(surface.data['tail'], '');
      expect(surface.dataTextUnits, 21);
      expect(surface.dataNodeCount, 4);

      // 释放出的配额允许继续写入 'next'(4) + 35 = 39 <= 40，累计 21 + 39 = 60 <= 60
      engine.onMessage?.call({
        't': 'data',
        's': surface.id,
        'k': 'next',
        'v': 'w' * 35,
      });
      expect(surface.data['next'], 'w' * 35);
      expect(surface.dataTextUnits, 60);
      expect(surface.dataNodeCount, 5);
    });
  });
}
