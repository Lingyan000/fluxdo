import 'dart:async';
import 'dart:convert';

import 'metaverse_plugin_prelude.dart';
import 'metaverse_script_engine.dart';
import 'plugin_execution_context.dart';

/// 宿主向插件脚本提供的能力。所有权限判断都在实现里做。
abstract class MetaversePluginBridge {
  /// 处理脚本发起的调用；失败抛 [MetaversePluginCallException]。
  Future<Object?> call(String method, Map<String, Object?> params);

  void log(String level, String message);
}

/// 调用被拒绝或失败，[message] 会原样交给插件脚本。
class MetaversePluginCallException implements Exception {
  const MetaversePluginCallException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 插件的一块界面：元宇宙页里的卡片，或一个独立页面。
class MetaversePluginSurface {
  MetaversePluginSurface._(this.id, this.kind, this.page, this.params);

  final String id;

  /// `card` 或 `page`。
  final String kind;
  final String? page;
  final Map<String, Object?> params;

  /// 脚本经 `ctx.setData` 写入、界面经 `data.xxx` 读取的数据。
  final Map<String, Object?> _data = {};
  final Map<String, ({int nodes, int textUnits})> _keyUsage = {};
  int _totalDataNodes = 0;
  int _totalDataTextUnits = 0;

  Map<String, Object?> get data => Map.unmodifiable(_data);

  /// 当前界面数据累计占用的节点数。
  int get dataNodeCount => _totalDataNodes;

  /// 当前界面数据累计占用的文本长度（UTF-16 码元数，含全部层级键名与字符串值）。
  int get dataTextUnits => _totalDataTextUnits;

  /// 界面适配器订阅更新，运行时不依赖 Flutter 或组件库。
  void Function(String key, Object? value)? onData;

  void _updateData(String key, Object? value, int nodeCount, int textUnits) {
    final previous = _keyUsage[key];
    _data[key] = value;
    _keyUsage[key] = (nodes: nodeCount, textUnits: textUnits);
    _totalDataNodes = _totalDataNodes - (previous?.nodes ?? 0) + nodeCount;
    _totalDataTextUnits =
        _totalDataTextUnits - (previous?.textUnits ?? 0) + textUnits;
    onData?.call(key, value);
  }

  bool _foreground = true;
  bool _appBackgrounded = false;
  bool get foreground => _foreground;
  bool get appForeground => !_appBackgrounded;

  Map<String, Object?> get _info => {
    'surface': id,
    'kind': kind,
    'page': page,
    'params': params,
  };
}

/// 一个插件的脚本运行时：负责脚本引擎与宿主之间的消息协议。
///
/// 这一层不做权限判断（那是 [MetaversePluginBridge] 的事），只保证协议健壮：
/// 脚本发来的任何消息都当作不可信输入校验，数量也设上限。
class MetaversePluginRuntime {
  MetaversePluginRuntime._(
    this._engine,
    this._bridge,
    this._onFatal,
    this._executionContext, {
    required this._maxDataKeysPerSurface,
    required this._maxDataNodesPerWrite,
    required this._maxDataNodesPerSurface,
    required this._maxDataTextUnitsPerWrite,
    required this._maxDataTextUnitsPerSurface,
  }) {
    _engine
      ..onMessage = _onMessage
      ..onFatal = _handleFatal;
  }

  static const _maxPendingCalls = 32;
  static const maxTimers = 64;
  static const _maxTimerDelay = Duration(minutes: 10);
  static const _maxSurfaces = 16;
  static const maxDataNodesPerWrite = 20000;
  static const maxDataKeysPerSurface = 256;
  static const maxDataNodesPerSurface = 100000;
  static const maxDataTextUnitsPerWrite = 256 * 1024;
  static const maxDataTextUnitsPerSurface = 1024 * 1024;

  /// 启动引擎并执行插件脚本。脚本顶层抛错时启动失败。
  static Future<MetaversePluginRuntime> start({
    required MetaverseScriptEngineFactory engineFactory,
    required String script,
    required MetaversePluginBridge bridge,
    void Function(String reason)? onFatal,
    void Function()? onSurfaceReady,
    PluginExecutionContext? executionContext,
    int? maxDataKeysPerSurface,
    int? maxDataNodesPerWrite,
    int? maxDataNodesPerSurface,
    int? maxDataTextUnitsPerWrite,
    int? maxDataTextUnitsPerSurface,
  }) async {
    final resolvedMaxKeys =
        maxDataKeysPerSurface ?? MetaversePluginRuntime.maxDataKeysPerSurface;
    final resolvedMaxNodesPerWrite =
        maxDataNodesPerWrite ?? MetaversePluginRuntime.maxDataNodesPerWrite;
    final resolvedMaxNodesPerSurface =
        maxDataNodesPerSurface ?? MetaversePluginRuntime.maxDataNodesPerSurface;
    final resolvedMaxTextPerWrite =
        maxDataTextUnitsPerWrite ??
        MetaversePluginRuntime.maxDataTextUnitsPerWrite;
    final resolvedMaxTextPerSurface =
        maxDataTextUnitsPerSurface ??
        MetaversePluginRuntime.maxDataTextUnitsPerSurface;
    if (resolvedMaxKeys <= 0) {
      throw ArgumentError.value(resolvedMaxKeys, 'maxDataKeysPerSurface');
    }
    if (resolvedMaxNodesPerWrite <= 0) {
      throw ArgumentError.value(
        resolvedMaxNodesPerWrite,
        'maxDataNodesPerWrite',
      );
    }
    if (resolvedMaxNodesPerSurface <= 0) {
      throw ArgumentError.value(
        resolvedMaxNodesPerSurface,
        'maxDataNodesPerSurface',
      );
    }
    if (resolvedMaxTextPerWrite <= 0) {
      throw ArgumentError.value(
        resolvedMaxTextPerWrite,
        'maxDataTextUnitsPerWrite',
      );
    }
    if (resolvedMaxTextPerSurface <= 0) {
      throw ArgumentError.value(
        resolvedMaxTextPerSurface,
        'maxDataTextUnitsPerSurface',
      );
    }
    final engine = await engineFactory();
    final runtime = MetaversePluginRuntime._(
      engine,
      bridge,
      onFatal,
      executionContext,
      maxDataKeysPerSurface: resolvedMaxKeys,
      maxDataNodesPerWrite: resolvedMaxNodesPerWrite,
      maxDataNodesPerSurface: resolvedMaxNodesPerSurface,
      maxDataTextUnitsPerWrite: resolvedMaxTextPerWrite,
      maxDataTextUnitsPerSurface: resolvedMaxTextPerSurface,
    );
    runtime._onSurfaceReady = onSurfaceReady;
    try {
      await engine.evaluate(metaversePluginPrelude, name: 'fluxdo-prelude.js');
      await engine.evaluate(script, name: 'main.js');
    } catch (_) {
      runtime.dispose();
      rethrow;
    }
    return runtime;
  }

  final MetaverseScriptEngine _engine;
  final MetaversePluginBridge _bridge;
  final void Function(String reason)? _onFatal;
  final PluginExecutionContext? _executionContext;
  final int _maxDataKeysPerSurface;
  final int _maxDataNodesPerWrite;
  final int _maxDataNodesPerSurface;
  final int _maxDataTextUnitsPerWrite;
  final int _maxDataTextUnitsPerSurface;
  void Function()? _onSurfaceReady;

  final _surfaces = <String, MetaversePluginSurface>{};
  final _tasks = <String, Completer<Object?>>{};
  final _timers = <int, _PluginTimer>{};
  int _surfaceSeq = 0;
  int _deliverySeq = 0;
  final _deliveries = <int, ({String surface, Completer<void> done})>{};
  int _pendingCalls = 0;
  bool _disposed = false;

  bool get isDisposed => _disposed;
  int get activeTimerCount => _timers.length;
  final _activeEvents = <int>{};
  bool get isIdle => _pendingCalls == 0 && _activeEvents.isEmpty;
  final _staleCards = <MetaversePluginSurface>{};
  bool _cardRefreshScheduled = false;

  void dispatchVisible(String event) {
    for (final surface in _surfaces.values.toList()) {
      if (surface.foreground && surface.appForeground) {
        dispatch(surface, event, const {});
      }
    }
  }

  /// 凭证发生变化后合并刷新本插件的卡片。等当前业务事件完成再刷新，
  /// 隐藏卡片保留失效标记，恢复时只刷新一次，不赋予交互授权。
  void invalidateCards({bool visibleOnly = false}) {
    _staleCards.addAll(_surfaces.values.where((s) => s.kind == 'card' &&
        (!visibleOnly || (s.foreground && s.appForeground))));
    _refreshStaleCards();
  }

  void _refreshStaleCards() {
    if (_disposed || !isIdle || _staleCards.isEmpty || _cardRefreshScheduled) return;
    // 凭证变更与入口刷新共用一次调度，避免同一轮多个失效来源并发刷新。
    _cardRefreshScheduled = true;
    scheduleMicrotask(() {
      _cardRefreshScheduled = false;
      if (!_disposed && isIdle) _flushStaleCards();
    });
  }

  void _flushStaleCards() {
    for (final surface in _staleCards.toList()) {
      if (!owns(surface)) {
        _staleCards.remove(surface);
      } else if (surface.foreground && surface.appForeground) {
        _staleCards.remove(surface);
        dispatch(surface, 'card.refresh', const {});
      }
    }
  }

  Iterable<MetaversePluginSurface> get surfaces => _surfaces.values;
  bool owns(MetaversePluginSurface surface) =>
      identical(_surfaces[surface.id], surface);

  void setForeground(
    MetaversePluginSurface surface,
    bool foreground, {
    bool appForeground = true,
  }) {
    if (!owns(surface)) return;
    // 被上层路由遮住时也记录应用切后台，返回该页面后再通知恢复原因。
    surface._appBackgrounded |= !appForeground;
    if (surface._foreground == foreground) return;
    surface._foreground = foreground;
    _syncTimers();
    dispatch(surface, '${surface.kind}.${foreground ? 'resume' : 'hide'}', {
      'reason': surface._appBackgrounded ? 'app' : 'route',
    });
    if (foreground) surface._appBackgrounded = false;
    if (foreground) _refreshStaleCards();
  }

  /// 打开一块界面并通知脚本（`card.load` / `page.open`）。
  MetaversePluginSurface openSurface({
    required String kind,
    String? page,
    Map<String, Object?> params = const {},
  }) {
    if (_surfaces.length >= _maxSurfaces) {
      throw StateError('插件同时打开的界面过多');
    }
    final surface = MetaversePluginSurface._(
      's${++_surfaceSeq}',
      kind,
      page,
      params,
    );
    _surfaces[surface.id] = surface;
    _syncTimers();
    dispatch(surface, kind == 'card' ? 'card.load' : 'page.open', const {});
    return surface;
  }

  /// 任务拥有受限上下文，无界面与用户点击激活，超时由宿主中断实例。
  Future<Object?> runTask(String id, {required bool background, Duration timeout = const Duration(seconds: 20),
      String event = 'task.run', Map<String, Object?>? arguments}) async {
    if (_tasks.isNotEmpty) throw StateError('已有执行中的任务');
    final surface = MetaversePluginSurface._('t${++_surfaceSeq}', 'task', null, {'id': id, 'background': background});
    final done = Completer<Object?>();
    _surfaces[surface.id] = surface;
    _tasks[surface.id] = done;
    try {
      _dispatchRaw(surface, event, arguments ?? {'id': id, 'background': background});
      return await done.future.timeout(timeout);
    } finally {
      _tasks.remove(surface.id);
      _surfaces.remove(surface.id);
    }
  }

  void closeSurface(MetaversePluginSurface surface) {
    if (!identical(_surfaces[surface.id], surface)) return;
    if (_surfaces.remove(surface.id) == null) return;
    _staleCards.remove(surface);
    surface.onData = null;
    for (final delivery in _deliveries.values.where((v) => v.surface == surface.id)) {
      if (!delivery.done.isCompleted) delivery.done.completeError(const MetaversePluginCallException('stream_cancelled'));
    }
    _syncTimers();
    _dispatchRaw(surface, 'surface.close', const {});
  }

  /// 把界面事件交给脚本里 `fluxdo.on(name, ...)` 注册的处理器。
  void dispatch(
    MetaversePluginSurface surface,
    String name,
    Map<String, Object?> args,
  ) {
    if (!owns(surface)) return;
    _dispatchRaw(surface, name, args);
  }

  /// 流式事件逐条等待处理完成，避免慢消费者积压原生和 JS 消息队列。
  Future<void> dispatchAndWait(MetaversePluginSurface surface, String name, Map<String, Object?> args) async {
    if (_disposed || !owns(surface)) throw const MetaversePluginCallException('stream_cancelled');
    final id = ++_deliverySeq;
    final done = Completer<void>();
    _deliveries[id] = (surface: surface.id, done: done);
    _run('__fluxdoMetaverse.dispatch(${jsonEncode(name)}, ${_literal(surface._info)}, ${_literal(args)}, $id)');
    try { await done.future.timeout(const Duration(seconds: 10)); }
    on TimeoutException { throw const MetaversePluginCallException('stream_consumer_timeout'); }
    finally { _deliveries.remove(id); }
  }

  void _dispatchRaw(
    MetaversePluginSurface surface,
    String name,
    Map<String, Object?> args,
  ) {
    _run(
      '__fluxdoMetaverse.dispatch(${jsonEncode(name)}, '
      '${_literal(surface._info)}, ${_literal(args)})',
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    for (final surface in _surfaces.values) {
      surface.onData = null;
    }
    _surfaces.clear();
    _staleCards.clear();
    _activeEvents.clear();
    _onSurfaceReady = null;
    _cardRefreshScheduled = false;
    for (final pending in _tasks.values) {
      if (!pending.isCompleted) pending.completeError(const MetaversePluginCallException('task_cancelled'));
    }
    _tasks.clear();
    for (final entry in _deliveries.values) {
      if (!entry.done.isCompleted) entry.done.completeError(const MetaversePluginCallException('stream_cancelled'));
    }
    _deliveries.clear();
    _engine
      ..onMessage = null
      ..onFatal = null
      ..dispose();
  }

  void _handleFatal(String reason) {
    if (_disposed) return;
    dispose();
    _onFatal?.call(reason);
  }

  /// 把一个值编码成 JS 字符串字面量，内容是它的 JSON。
  ///
  /// 界面事件的参数来自 rfw，理论上只有 JSON 值；万一混进别的对象就编码成
  /// null，不能让手势回调因此抛错。
  static String _literal(Object? value) =>
      jsonEncode(jsonEncode(value, toEncodable: (_) => null));

  void _run(String code) {
    if (_disposed) return;
    unawaited(
      _engine.evaluate(code, name: 'fluxdo-host.js').catchError((Object error) {
        if (!_disposed) _bridge.log('error', error.toString());
      }),
    );
  }

  void _onMessage(Object? message) {
    if (_disposed || message is! Map) return;
    final owner = _executionContext;
    if (owner == null) {
      _processMessage(message);
      return;
    }
    final surface = _surfaces[message['s']];
    PluginExecutionContext(
      pluginId: owner.pluginId,
      pluginVersion: owner.pluginVersion,
      runtimeId: owner.runtimeId,
      surfaceId: surface?.id,
      emitter: message['t'] == 'log' || message['t'] == 'error'
          ? 'plugin'
          : 'framework',
    ).run(() => _processMessage(message));
  }

  void _processMessage(Map message) {
    switch (message['t']) {
      case 'surface.ready':
        if (message['ok'] == true) { _onSurfaceReady?.call(); _onSurfaceReady = null; }
      case 'delivery.done':
        final delivery = _deliveries[message['d']];
        if (delivery != null && !delivery.done.isCompleted) delivery.done.complete();
      case 'event':
        final id = message['id'];
        if (id is! int) return;
        if (message['phase'] == 'start') {
          if (_activeEvents.length >= 256) return _handleFatal('插件事件过多');
          _activeEvents.add(id);
        } else {
          _activeEvents.remove(id);
          _refreshStaleCards();
        }
      case 'task.done':
        final done = _tasks[message['s']];
        if (done != null && !done.isCompleted) {
          if (message['ok'] == true) { done.complete(message['result']); }
          else { done.completeError(MetaversePluginCallException(_text(message['error'], 200))); }
        }
      case 'call':
        _handleCall(message);
      case 'data':
        _handleData(message);
      case 'timer':
        _handleTimer(message);
      case 'log':
        _bridge.log(_text(message['level'], 16), _text(message['message']));
      case 'error':
        _bridge.log(
          'error',
          '[${_text(message['where'], 64)}] ${_text(message['message'])}'
              '\n${_text(message['stack'])}',
        );
    }
  }

  static String _text(Object? value, [int max = 4000]) {
    final text = value is String ? value : '$value';
    return text.length > max ? '${text.substring(0, max)}…' : text;
  }

  Future<void> _handleCall(Map<dynamic, dynamic> message) async {
    final id = message['id'];
    final method = message['m'];
    if (id is! int || method is! String) return;
    if (message['s'] != null && !_surfaces.containsKey(message['s'])) {
      return _settle(id, false, '插件界面已关闭');
    }
    if (_pendingCalls >= _maxPendingCalls) {
      return _settle(id, false, '同时进行的调用过多');
    }
    final rawParams = message['p'];
    final params = rawParams is Map
        ? rawParams.cast<String, Object?>()
        : const <String, Object?>{};
    _pendingCalls++;
    try {
      _settle(id, true, await _bridge.call(method, params));
    } on MetaversePluginCallException catch (error) {
      _settle(id, false, error.message);
    } catch (error, stack) {
      // 宿主内部错误不带细节地交还，避免向插件泄露路径、堆栈等信息。
      _bridge.log('error', '$method 处理失败: $error\n$stack');
      _settle(id, false, '宿主处理失败');
    } finally {
      _pendingCalls--;
      _refreshStaleCards();
    }
  }

  void _settle(int id, bool ok, Object? value) {
    _run('__fluxdoMetaverse.settle($id, $ok, ${_literal(value)})');
  }

  void _handleData(Map<dynamic, dynamic> message) {
    final surface = _surfaces[message['s']];
    final key = message['k'];
    if (surface == null || surface.kind == 'task' || key is! String || key.isEmpty || key.length > 64) {
      return;
    }
    final isNewKey = !surface._data.containsKey(key);
    if (isNewKey && surface._data.length >= _maxDataKeysPerSurface) {
      _bridge.log(
        'error',
        'setData("$key") 超出单界面键数上限($_maxDataKeysPerSurface)，已忽略',
      );
      return;
    }
    final budget = _DataBudget(
      maxNodes: _maxDataNodesPerWrite,
      maxTextUnits: _maxDataTextUnitsPerWrite,
    );
    if (!budget.takeText(key.length)) {
      _bridge.log(
        'error',
        'setData("$key") 文本过大（单次上限 $_maxDataTextUnitsPerWrite 字符），已忽略',
      );
      return;
    }
    final value = _sanitize(message['v'], budget);
    if (budget.exceeded) {
      if (budget.textExceeded) {
        _bridge.log(
          'error',
          'setData("$key") 文本过大（单次上限 $_maxDataTextUnitsPerWrite 字符），已忽略',
        );
      } else {
        // 界面在主线程构建：一次塞进几十万个节点会卡死整个页面，直接拒收。
        _bridge.log('error', 'setData("$key") 数据过大，已忽略');
      }
      return;
    }
    final normalized = value ?? '';
    final measured = _measureData(normalized);
    final nextNodes = measured.nodes;
    final nextTextUnits = key.length + measured.textUnits;
    final previous = surface._keyUsage[key];
    final projectedNodes =
        surface._totalDataNodes - (previous?.nodes ?? 0) + nextNodes;
    if (projectedNodes > _maxDataNodesPerSurface) {
      _bridge.log(
        'error',
        'setData("$key") 超出单界面节点配额($_maxDataNodesPerSurface)，已忽略',
      );
      return;
    }
    final projectedTextUnits =
        surface._totalDataTextUnits -
        (previous?.textUnits ?? 0) +
        nextTextUnits;
    if (projectedTextUnits > _maxDataTextUnitsPerSurface) {
      _bridge.log(
        'error',
        'setData("$key") 超出单界面文本配额($_maxDataTextUnitsPerSurface 字符)，已忽略',
      );
      return;
    }
    surface._updateData(key, normalized, nextNodes, nextTextUnits);
  }

  static ({int nodes, int textUnits}) _measureData(Object? value) {
    if (value is String) {
      return (nodes: 1, textUnits: value.length);
    }
    if (value is List) {
      var nodes = 1;
      var textUnits = 0;
      for (final item in value) {
        final child = _measureData(item);
        nodes += child.nodes;
        textUnits += child.textUnits;
      }
      return (nodes: nodes, textUnits: textUnits);
    }
    if (value is Map) {
      var nodes = 1;
      var textUnits = 0;
      for (final entry in value.entries) {
        final rawKey = entry.key;
        final entryKey = rawKey is String ? rawKey : '$rawKey';
        final child = _measureData(entry.value);
        nodes += child.nodes;
        textUnits += entryKey.length + child.textUnits;
      }
      return (nodes: nodes, textUnits: textUnits);
    }
    return (nodes: 1, textUnits: 0);
  }

  /// 把 JSON 值规整成界面数据能接受的形态。
  ///
  /// rfw 的数据树只接受 map/list/int/double/bool/String，不接受 null：
  /// map 里的 null 项直接丢掉（界面里读到的是"缺失"），列表里的 null 换成
  /// 空串以保持下标不变。
  static Object? _sanitize(Object? value, _DataBudget budget, [int depth = 0]) {
    if (depth > 32) {
      budget.depthExceeded = true;
      return null;
    }
    if (!budget.takeNode()) {
      return null;
    }
    if (value is String) {
      if (!budget.takeText(value.length)) {
        return null;
      }
      return value;
    }
    if (value is List) {
      final result = <Object?>[];
      for (final item in value) {
        result.add(_sanitize(item, budget, depth + 1) ?? '');
        if (budget.exceeded) return null;
      }
      return result;
    }
    if (value is Map) {
      final result = <String, Object?>{};
      for (final entry in value.entries) {
        final rawKey = entry.key;
        final entryKey = rawKey is String ? rawKey : '$rawKey';
        if (!budget.takeText(entryKey.length)) {
          return null;
        }
        final item = _sanitize(entry.value, budget, depth + 1);
        if (budget.exceeded) return null;
        if (item != null) result[entryKey] = item;
      }
      return result;
    }
    return value;
  }

  void _syncTimers() {
    final visible = _surfaces.values.any((s) => s.kind != 'task' && s.foreground);
    for (final timer in _timers.values) {
      if (visible) { timer.resume(); } else { timer.pause(); }
    }
  }

  void _handleTimer(Map<dynamic, dynamic> message) {
    final id = message['id'];
    if (id is! int) return;
    if (message['op'] == 'clear') {
      _timers.remove(id)?.cancel();
      return;
    }
    if (_timers.containsKey(id)) return;
    if (_timers.length >= maxTimers) {
      _bridge.log('warn', '定时器数量已达上限($maxTimers)，已忽略定时器 #$id');
      _run('__fluxdoMetaverse.dropTimer($id)');
      return;
    }
    final ms = message['ms'];
    final requested = Duration(milliseconds: ms is num ? ms.toInt() : 0);
    final delay = requested.isNegative
        ? Duration.zero
        : (requested > _maxTimerDelay ? _maxTimerDelay : requested);
    _timers[id] = _PluginTimer(delay, () {
      _timers.remove(id);
      _run('__fluxdoMetaverse.timer($id)');
    });
    _syncTimers();
  }
}

/// 单次 `setData` 允许的节点数与文本长度（UTF-16 码元数）预算。
class _DataBudget {
  _DataBudget({required int maxNodes, required int maxTextUnits})
    : _remainingNodes = maxNodes,
      _remainingTextUnits = maxTextUnits;

  int _remainingNodes;
  int _remainingTextUnits;
  bool nodesExceeded = false;
  bool textExceeded = false;
  bool depthExceeded = false;

  bool get exceeded => nodesExceeded || textExceeded || depthExceeded;

  bool takeNode() {
    if (_remainingNodes <= 0) {
      nodesExceeded = true;
      return false;
    }
    _remainingNodes--;
    return true;
  }

  bool takeText(int units) {
    if (units < 0) return true;
    if (units > _remainingTextUnits) {
      textExceeded = true;
      return false;
    }
    _remainingTextUnits -= units;
    return true;
  }
}

/// 保留剩余时间；不让常驻的隐藏标签继续轮询网络。
class _PluginTimer {
  _PluginTimer(this.remaining, this.callback);
  Duration remaining;
  final void Function() callback;
  Timer? _timer;
  bool _cancelled = false;
  final _elapsed = Stopwatch();
  void resume() {
    if (_cancelled || _timer != null) return;
    _elapsed..reset()..start();
    _timer = Timer(remaining, () {
      _timer = null;
      if (_cancelled) return;
      callback();
    });
  }
  void pause() {
    if (_timer == null) return;
    _elapsed.stop();
    remaining -= _elapsed.elapsed;
    if (remaining.isNegative) remaining = Duration.zero;
    _timer!.cancel();
    _timer = null;
  }
  void cancel() {
    _cancelled = true;
    _timer?.cancel();
    _timer = null;
    _elapsed.stop();
  }
}
