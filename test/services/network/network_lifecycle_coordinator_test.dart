import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/network/network_lifecycle_coordinator.dart';

void main() {
  testWidgets('回前台立即暂停轮询，按顺序等待保活停止、网络和会话恢复', (tester) async {
    final harness = _LifecycleHarness();
    addTearDown(harness.coordinator.dispose);
    final disable = harness.block('disable');
    final network = harness.block('network');
    final session = harness.block('session');

    harness.send(AppLifecycleState.hidden);
    await tester.pump();
    harness.events.clear();

    harness.send(AppLifecycleState.resumed);
    expect(harness.events, ['pause']);
    await tester.pump(const Duration(milliseconds: 499));
    expect(harness.events, ['pause']);
    await tester.pump(const Duration(milliseconds: 1));
    expect(harness.events, ['pause', 'disable']);

    disable.complete();
    await tester.pump();
    expect(harness.events, ['pause', 'disable', 'network']);
    network.complete();
    await tester.pump();
    expect(harness.events, ['pause', 'disable', 'network', 'session']);
    expect(harness.paused, isTrue);

    session.complete();
    await tester.pump();
    expect(harness.events, [
      'pause',
      'disable',
      'network',
      'session',
      'ready',
      'release',
    ]);
    expect(harness.paused, isFalse);
  });

  testWidgets('后台保活仍在启动时，前台恢复必须等启动结束再停止', (tester) async {
    final harness = _LifecycleHarness();
    addTearDown(harness.coordinator.dispose);
    final enable = harness.block('enable');

    harness.send(AppLifecycleState.hidden);
    await tester.pump();
    harness.send(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 500));
    expect(harness.events, ['background', 'enable', 'pause']);

    enable.complete();
    await tester.pump();
    expect(harness.events, [
      'background',
      'enable',
      'pause',
      'disable',
      'network',
      'session',
      'ready',
      'release',
    ]);
  });

  testWidgets('恢复中退后台，等待在途网络准备结束再放行后台轮询', (tester) async {
    final harness = _LifecycleHarness();
    addTearDown(harness.coordinator.dispose);
    final network = harness.block('network');

    harness.send(AppLifecycleState.hidden);
    await tester.pump();
    harness.send(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 500));
    harness.events.clear();

    harness.send(AppLifecycleState.hidden);
    await tester.pump();
    expect(harness.events, ['background']);
    expect(harness.paused, isTrue);

    network.complete();
    await tester.pump();
    expect(harness.events, ['background', 'enable', 'release']);
    expect(harness.paused, isFalse);
  });

  testWidgets('快速往返前后台，过期恢复不能提前释放新一轮的暂停', (tester) async {
    final harness = _LifecycleHarness();
    addTearDown(harness.coordinator.dispose);
    final firstNetwork = harness.block('network');

    harness.send(AppLifecycleState.hidden);
    await tester.pump();
    harness.send(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 500));
    harness.events.clear();

    harness.send(AppLifecycleState.hidden);
    harness.send(AppLifecycleState.resumed);
    final secondNetwork = harness.block('network');
    firstNetwork.complete();
    await tester.pump();
    expect(harness.events, ['background']);
    expect(harness.paused, isTrue);

    await tester.pump(const Duration(milliseconds: 500));
    expect(harness.events, ['background', 'disable', 'network']);
    expect(harness.paused, isTrue);

    secondNetwork.complete();
    await tester.pump();
    expect(harness.events, [
      'background',
      'disable',
      'network',
      'session',
      'ready',
      'release',
    ]);
    expect(harness.paused, isFalse);
  });

  testWidgets('防抖期间退后台取消恢复，并释放暂停以继续后台轮询', (tester) async {
    final harness = _LifecycleHarness();
    addTearDown(harness.coordinator.dispose);
    harness.send(AppLifecycleState.hidden);
    await tester.pump();
    harness.events.clear();

    harness.send(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 250));
    harness.send(AppLifecycleState.hidden);
    await tester.pump(const Duration(seconds: 1));
    expect(harness.events, ['pause', 'background', 'enable', 'release']);
    expect(harness.paused, isFalse);
  });

  testWidgets('弹层失焦不重置网络，同次后台和前台的重复通知不重复恢复', (tester) async {
    final harness = _LifecycleHarness();
    addTearDown(harness.coordinator.dispose);
    harness.send(AppLifecycleState.inactive);
    harness.send(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 1));
    expect(harness.events, isEmpty);

    harness.send(AppLifecycleState.hidden);
    harness.send(AppLifecycleState.paused);
    harness.send(AppLifecycleState.detached);
    await tester.pump();
    expect(harness.events, ['background', 'enable']);
    harness.send(AppLifecycleState.resumed);
    harness.send(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 500));
    expect(harness.events, [
      'background',
      'enable',
      'pause',
      'disable',
      'network',
      'session',
      'ready',
      'release',
    ]);
  });

  testWidgets('准备步骤抛错会记录阶段，并继续恢复以免永久暂停', (tester) async {
    final harness = _LifecycleHarness();
    addTearDown(harness.coordinator.dispose);
    harness.failures.addAll(['enable', 'disable', 'network', 'session']);
    harness.send(AppLifecycleState.hidden);
    await tester.pump();
    harness.send(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 500));
    expect(harness.errors, [
      'enable_background',
      'disable_background',
      'restore_network',
      'reload_session',
    ]);
    expect(harness.events, [
      'background',
      'enable',
      'pause',
      'disable',
      'network',
      'session',
      'ready',
      'release',
    ]);
    expect(harness.paused, isFalse);
  });

  testWidgets('前台刷新抛错也释放暂停，不影响下一次恢复', (tester) async {
    final harness = _LifecycleHarness();
    addTearDown(harness.coordinator.dispose);
    harness.failures.add('ready');
    harness.send(AppLifecycleState.hidden);
    await tester.pump();
    harness.send(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 500));
    expect(harness.errors, ['lifecycle']);
    expect(harness.paused, isFalse);

    harness.failures.clear();
    harness.events.clear();
    harness.send(AppLifecycleState.hidden);
    await tester.pump();
    harness.send(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 500));
    expect(harness.events, [
      'background',
      'enable',
      'pause',
      'disable',
      'network',
      'session',
      'ready',
      'release',
    ]);
  });

  testWidgets('恢复中销毁，等在途准备结束再释放且不执行前台刷新', (tester) async {
    final harness = _LifecycleHarness();
    final network = harness.block('network');
    harness.send(AppLifecycleState.hidden);
    await tester.pump();
    harness.send(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 500));
    harness.events.clear();

    harness.coordinator.dispose();
    harness.coordinator.dispose();
    harness.send(AppLifecycleState.hidden);
    harness.send(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 1));
    expect(harness.events, isEmpty);
    expect(harness.paused, isTrue);

    network.complete();
    await tester.pump();
    expect(harness.events, ['release']);
    expect(harness.paused, isFalse);
  });

  testWidgets('防抖期间销毁也释放暂停，后续定时器不再恢复', (tester) async {
    final harness = _LifecycleHarness();
    harness.send(AppLifecycleState.hidden);
    await tester.pump();
    harness.events.clear();
    harness.send(AppLifecycleState.resumed);
    harness.coordinator.dispose();
    await tester.pump(const Duration(seconds: 1));
    expect(harness.events, ['pause', 'release']);
    expect(harness.paused, isFalse);
  });
}

class _LifecycleHarness {
  final events = <String>[];
  final errors = <String>[];
  final failures = <String>{};
  final _gates = <String, Completer<void>>{};
  bool paused = false;

  late final coordinator = NetworkLifecycleCoordinator(
    enterBackground: () => events.add('background'),
    enableBackground: () => _step('enable'),
    disableBackground: () => _step('disable'),
    restoreNetwork: () => _step('network'),
    reloadSession: () => _step('session'),
    suspendPolling: () {
      paused = true;
      events.add('pause');
      return () {
        paused = false;
        events.add('release');
      };
    },
    foregroundReady: () {
      events.add('ready');
      if (failures.contains('ready')) throw StateError('ready');
    },
    onError: (stage, error, stack) => errors.add(stage),
  );

  void send(AppLifecycleState state) =>
      coordinator.didChangeAppLifecycleState(state);

  Completer<void> block(String stage) => _gates[stage] = Completer<void>();

  Future<void> _step(String stage) async {
    events.add(stage);
    await _gates[stage]?.future;
    if (failures.contains(stage)) throw StateError(stage);
  }
}
