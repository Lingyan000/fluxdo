import 'dart:async';

import 'package:connectivity_plus_platform_interface/connectivity_plus_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/connectivity_service.dart';
import 'package:fluxdo/services/network/core/net_core_service.dart';

const _wifi = [ConnectivityResult.wifi];
const _mobile = [ConnectivityResult.mobile];
const _none = [ConnectivityResult.none];

class _Platform extends ConnectivityPlatform {
  final events = StreamController<List<ConnectivityResult>>.broadcast(
    sync: true,
  );
  Future<List<ConnectivityResult>> Function() read = () async => _wifi;

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged => events.stream;

  @override
  Future<List<ConnectivityResult>> checkConnectivity() => read();
}

class _Core extends Fake implements NetCoreService {
  int? key = 1;
  Future<int?> Function()? sample;
  Future<void> Function()? reset;
  final resets = <bool>[];

  @override
  Future<int?> readRouteKey() async => sample == null ? key : await sample!();

  @override
  Future<void> resetConnections({
    String reason = '',
    bool clearRouteHistory = false,
  }) async {
    resets.add(clearRouteHistory);
    await reset?.call();
  }
}

void main() {
  late _Core core;
  late _Platform platform;
  late ConnectivityService service;
  late List<List<ConnectivityResult>> vpn;
  late List<bool> states;

  // 在各测试自己的时钟域里创建异步队列和平台流。
  void initialize() {
    final previous = ConnectivityPlatform.instance;
    platform = _Platform();
    ConnectivityPlatform.instance = platform;
    core = _Core();
    vpn = [];
    states = [];
    service = ConnectivityService.forTesting(
      netCoreService: core,
      onConnectivityForVpn: vpn.add,
    );
    service.connectionStream.listen(states.add);
    addTearDown(() async {
      service.dispose();
      ConnectivityPlatform.instance = previous;
      await platform.events.close();
    });
  }

  testWidgets('原始平台通知能识别 Wi-Fi 换 Wi-Fi，同一出口重复通知只处理一次', (tester) async {
    initialize();
    service.init();
    await tester.pump();
    expect(core.resets, isEmpty);
    platform.events.add(_wifi);
    await tester.pump();
    core.key = 2;
    platform.events.add(_wifi);
    await tester.pump();
    platform.events.add(_wifi);
    await tester.pump();
    expect(core.resets, [true]);
    expect(vpn, [_wifi, _wifi]);
    expect(states, isEmpty);
  });

  test('组合顺序、重复类型和混入的 none 不触发重置，VPN 变化仍然生效', () async {
    initialize();
    final send = service.handleConnectivityChangedForTesting;
    await send(_wifi);
    await send(const [ConnectivityResult.none, ..._wifi, ..._wifi]);
    await send(const [..._wifi, ConnectivityResult.vpn]);
    await send(const [ConnectivityResult.vpn, ..._wifi]);
    expect(core.resets, [true]);
    expect(vpn, [
      _wifi,
      [..._wifi, ConnectivityResult.vpn],
    ]);
    await send(_mobile);
    expect(core.resets, [true, true]);
  });

  testWidgets('短暂断网恢复时立即撤销定时器，出口采样耗时不制造假断网', (tester) async {
    initialize();
    final send = service.handleConnectivityChangedForTesting;
    await send(_wifi);
    await send(_none);
    await tester.pump(const Duration(milliseconds: 499));
    final pending = Completer<int?>();
    core.sample = () => pending.future;
    final reconnect = send(_wifi);
    await tester.pump(const Duration(milliseconds: 500));
    pending.complete(1);
    await reconnect;
    expect(states, isEmpty);
    expect(vpn, [_wifi]);
    expect(core.resets, isEmpty);
  });

  testWidgets('重复断线不延迟确认，自动重试先清路由，再发布恢复状态', (tester) async {
    initialize();
    final send = service.handleConnectivityChangedForTesting;
    await send(_wifi);
    await send(_none);
    await tester.pump(const Duration(milliseconds: 400));
    await send(const []);
    await tester.pump(const Duration(milliseconds: 100));
    expect(states, [false]);
    final pending = Completer<void>();
    core.reset = () => pending.future;
    await tester.pump(const Duration(seconds: 1));
    expect(core.resets, [true]);
    expect(states, [false]);
    pending.complete();
    await tester.pump();
    await send(_wifi);
    expect(states, [false, true]);
    expect(vpn, [_wifi, _none, _wifi]);
    expect(core.resets, [true]);
  });

  testWidgets('重置尚未完成时再次断网，保留下次恢复所需的重连记录', (tester) async {
    initialize();
    final send = service.handleConnectivityChangedForTesting;
    await send(_wifi);
    final pending = Completer<void>();
    core.reset = () => pending.future;
    final switching = send(_mobile);
    await tester.pump();
    expect(core.resets, [true]);
    final lost = send(_none);
    await tester.pump(const Duration(milliseconds: 500));
    pending.complete();
    await Future.wait([switching, lost]);
    expect(states, [false]);
    await send(_mobile);
    expect(core.resets, [true, true]);
    expect(service.isConnected, isTrue);
  });

  test('前台恢复复用同一出口，未知时仅清连接，再次采样仍可识别真实切换', () async {
    initialize();
    await service.check();
    await service.check(backgroundDuration: const Duration(seconds: 1));
    expect(core.resets, isEmpty);
    core.key = null;
    await service.check();
    expect(core.resets, isEmpty);
    await service.check(backgroundDuration: const Duration(seconds: 1));
    expect(core.resets, [false]);
    core.key = 2;
    await service.check(backgroundDuration: const Duration(seconds: 1));
    await service.handleConnectivityChangedForTesting(_wifi);
    expect(core.resets, [false, true]);
  });

  test('长时间后台挂起仅清过期连接，真实切网时只重置一次', () async {
    initialize();
    await service.check();
    await service.check(backgroundDuration: const Duration(seconds: 89));
    expect(core.resets, isEmpty);
    await service.check(backgroundDuration: const Duration(seconds: 90));
    expect(core.resets, [false]);
    core.key = 2;
    await service.check(backgroundDuration: const Duration(minutes: 3));
    expect(core.resets, [false, true]);
  });

  testWidgets('前台检查被更新的系统通知取代时，等待最新重置完成才返回', (tester) async {
    initialize();
    final send = service.handleConnectivityChangedForTesting;
    await send(_wifi);
    final old = Completer<int?>();
    core.sample = () => old.future;
    var ready = false;
    final resume = service
        .check(backgroundDuration: const Duration(seconds: 1))
        .then((_) => ready = true);
    await tester.pump();
    final reset = Completer<void>();
    core.reset = () => reset.future;
    core.sample = null;
    final update = send(_mobile);
    old.complete(1);
    await tester.pump();
    expect(core.resets, [true]);
    expect(ready, isFalse);
    reset.complete();
    await Future.wait<void>([resume, update]);
    expect(ready, isTrue);
  });

  test('采样不可用时仍能根据网络类型切换，不能跨类型沿用之前的出口', () async {
    initialize();
    final send = service.handleConnectivityChangedForTesting;
    await send(_wifi);
    core.key = null;
    await send(_mobile);
    core.key = 2;
    await send(_mobile);
    expect(core.resets, [true]);
    platform.read = () async => throw StateError('unavailable');
    await service.check();
    await service.check(backgroundDuration: const Duration(seconds: 1));
    await send(_mobile);
    expect(core.resets, [true, false]);
    expect(vpn, [_wifi, _mobile]);
  });

  testWidgets('初始检查晚于平台通知时不会覆盖已确认的网络', (tester) async {
    initialize();
    final initial = Completer<List<ConnectivityResult>>();
    platform.read = () => initial.future;
    service.init();
    platform.events.add(_mobile);
    await tester.pump();
    initial.complete(_wifi);
    await tester.pump();
    expect(core.resets, isEmpty);
    expect(vpn, [_mobile]);
  });

  testWidgets('过期采样不会清池，连续事件只采用最新的出口', (tester) async {
    initialize();
    final send = service.handleConnectivityChangedForTesting;
    await send(_wifi);
    final stale = Completer<int?>();
    core.sample = () => stale.future;
    final old = send(_mobile);
    await tester.pump();
    core.sample = null;
    final latest = send(_wifi);
    stale.complete(100);
    await Future.wait([old, latest]);
    expect(core.resets, isEmpty);
    expect(vpn, [_wifi]);
  });

  testWidgets('销毁后丢弃在途采样与断线重试', (tester) async {
    initialize();
    final send = service.handleConnectivityChangedForTesting;
    await send(_wifi);
    final pending = Completer<int?>();
    core.sample = () => pending.future;
    final switching = send(_mobile);
    await tester.pump();
    service.dispose();
    pending.complete(2);
    await switching;
    await tester.pump(const Duration(seconds: 2));
    expect(core.resets, isEmpty);
    expect(vpn, [_wifi]);
  });
}
