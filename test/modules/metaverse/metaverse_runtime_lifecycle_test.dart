import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo_plugin_runtime/fluxdo_plugin_runtime.dart';

class _Engine implements MetaverseScriptEngine {
  final codes = <String>[];
  @override
  void Function(Object?)? onMessage;
  @override
  void Function(String)? onFatal;
  @override
  Future<void> evaluate(String code, {String name = ''}) async =>
      codes.add(code);
  @override
  void dispose() {}
}

class _Bridge implements MetaversePluginBridge {
  @override
  Future<Object?> call(String method, Map<String, Object?> params) async =>
      null;
  @override
  void log(String level, String message) {}
}

void main() {
  late _Engine engine;
  late MetaversePluginRuntime runtime;
  setUp(() async {
    engine = _Engine();
    runtime = await MetaversePluginRuntime.start(
      engineFactory: () async => engine,
      script: '',
      bridge: _Bridge(),
    );
  });
  tearDown(() => runtime.dispose());
  Future<void> flush() => Future<void>.delayed(Duration.zero);
  int refreshes() =>
      engine.codes.where((s) => s.contains('"card.refresh"')).length;

  test('入口和凭证失效在同轮合并，事件结束后才刷新', () async {
    runtime.openSurface(kind: 'card');
    engine.onMessage!({'t': 'event', 'phase': 'start', 'id': 1});
    runtime.invalidateCards();
    runtime.invalidateCards(visibleOnly: true);
    await flush();
    expect(refreshes(), 0);
    engine.onMessage!({'t': 'event', 'phase': 'end', 'id': 1});
    runtime.invalidateCards();
    await flush();
    expect(refreshes(), 1);
  });
  test('隐藏失效仅恢复一次，普通恢复和入口刷新不唤醒隐藏卡片', () async {
    final card = runtime.openSurface(kind: 'card');
    runtime.setForeground(card, false);
    runtime.invalidateCards(visibleOnly: true);
    runtime.setForeground(card, true);
    await flush();
    expect(refreshes(), 0);
    runtime.setForeground(card, false);
    runtime.invalidateCards();
    runtime.invalidateCards();
    await flush();
    expect(refreshes(), 0);
    runtime.setForeground(card, true);
    await flush();
    expect(refreshes(), 1);
    runtime.setForeground(card, false);
    runtime.setForeground(card, true);
    await flush();
    expect(refreshes(), 1);
  });
  test('关闭和销毁拒绝已经排队的刷新，广播只交给前台界面', () async {
    final card = runtime.openSurface(kind: 'card');
    final page = runtime.openSurface(kind: 'page', page: 'details');
    runtime.setForeground(page, false, appForeground: false);
    runtime.dispatchVisible('task.updated');
    expect(
      engine.codes.where((s) => s.contains('"task.updated"')),
      hasLength(1),
    );
    runtime.invalidateCards();
    runtime.closeSurface(card);
    await flush();
    expect(refreshes(), 0);
    runtime.openSurface(kind: 'card');
    runtime.invalidateCards();
    runtime.dispose();
    await flush();
    expect(refreshes(), 0);
  });
}
