import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:fluxdo_plugin_runtime/fluxdo_plugin_runtime.dart';
import 'package:sqlite3/sqlite3.dart';

import '../plugin/metaverse_plugin_permission.dart';
import '../plugin/metaverse_plugin_store.dart';
import '../plugin/metaverse_task.dart';

/// 宿主控制记录独立于插件数据。短事务提供跨引擎调度租约与撤销边界。
///
/// UI / 驱动侧的异步方法统一经后台常驻单写者 Isolate 复用持久化 WAL 连接，
/// 写操作在无实质状态变更时跳过落盘，避免主线程高频 open/COMMIT/close 阻塞。
class MetaverseTaskStore {
  MetaverseTaskStore(Directory root, {DateTime Function()? clock})
    : path = '${root.path}/tasks.sqlite',
      _clock = clock ?? DateTime.now;

  final String path;
  final DateTime Function() _clock;
  int get now => _clock().millisecondsSinceEpoch;

  _TaskStoreIsolateWorker? _worker;
  Future<void>? _workerStartupTask;
  Future<void>? _workerCloseTask;
  Future<void>? _closingFuture;
  final Set<Future<void>> _exitingWorkers = <Future<void>>{};
  Future<void> _enqueueChain = Future<void>.value();
  bool _closed = false;
  bool _hasPendingOrCommittedWrite = false;
  int _workerEpoch = 0;
  int _syncGeneration = 0;
  final Map<int, Completer<void>> _activeSyncCompleters = {};
  int? _failedSyncGeneration;
  Object? _failedSyncError;
  StackTrace? _failedSyncStackTrace;
  int _openWorkerPortCount = 0;

  int _writeCommitCount = 0;
  int _skippedWriteCount = 0;

  @visibleForTesting
  Future<void> Function()? debugBeforeWorkerHandshake;

  @visibleForTesting
  bool debugFailAfterOpen = false;

  @visibleForTesting
  Future<void> Function()? debugBeforeTakeEvents;

  @visibleForTesting
  Future<void Function(int priority)> Function(
    void Function(List<Object?>) entry,
    List<Object?> message, {
    required bool errorsAreFatal,
    required SendPort onError,
    required SendPort onExit,
    required String debugName,
  })?
  debugSpawnIsolate;

  @visibleForTesting
  Duration debugCloseTimeout = const Duration(seconds: 5);

  @visibleForTesting
  Duration debugKillTimeout = const Duration(seconds: 2);

  @visibleForTesting
  int get writeCommitCountForTesting => _writeCommitCount;

  @visibleForTesting
  int get skippedWriteCountForTesting => _skippedWriteCount;

  @visibleForTesting
  bool get hasActiveWorkerForTesting =>
      _worker != null || _workerStartupTask != null;

  @visibleForTesting
  int get syncGenerationForTesting => _syncGeneration;

  @visibleForTesting
  int get openWorkerPortCountForTesting => _openWorkerPortCount;

  /// 异步检查磁盘上是否已存在历史任务控制库，严禁在 UI build 中同步查盘。
  Future<bool> databaseExists() => File(path).exists();

  /// 判断磁盘上是否已有数据库或已有在途写入/活跃后台连接，用于防止写后即读误短路。
  Future<bool> hasDatabaseOrPendingWork() async {
    if (_hasPendingOrCommittedWrite ||
        _worker != null ||
        _workerStartupTask != null) {
      return true;
    }
    return databaseExists();
  }

  void _clearSyncFailure() {
    _failedSyncGeneration = null;
    _failedSyncError = null;
    _failedSyncStackTrace = null;
  }

  /// 开启一轮新的账号/插件同步代际，用于切号或登出时淘汰在途旧写入。
  ///
  /// 当 [expectAsyncSync] 为 true 时，调用方必须在同步结束后调用
  /// [completeSyncGeneration] 或 [failSyncGeneration] 通知等待中的插件动作。
  int beginSyncGeneration({bool expectAsyncSync = true}) {
    final gen = ++_syncGeneration;
    _clearSyncFailure();
    if (expectAsyncSync && !_closed) {
      _activeSyncCompleters[gen] = Completer<void>();
    }
    return gen;
  }

  /// 递增并返回新的账号/插件同步代际（不挂起等待，供外部同步路径使用）。
  int nextSyncGeneration() => beginSyncGeneration(expectAsyncSync: false);

  /// 标记指定同步代际已成功落盘或被新代际/关闭正常替代。
  void completeSyncGeneration(int generation) {
    if (_failedSyncGeneration == generation) {
      _clearSyncFailure();
    }
    final completer = _activeSyncCompleters.remove(generation);
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  /// 标记指定同步代际因开库/落盘异常失败：
  /// 若仍为当前代际，记录失败态并唤醒等待者向调用方传播原同步错误，绝不冒充就绪放行；
  /// 若已被新代际取代或 Store 已关闭，仅释放旧槽让等待者继续等待新代际。
  void failSyncGeneration(
    int generation,
    Object error,
    StackTrace stackTrace,
  ) {
    if (!_closed && generation == _syncGeneration) {
      _failedSyncGeneration = generation;
      _failedSyncError = error;
      _failedSyncStackTrace = stackTrace;
    }
    final completer = _activeSyncCompleters.remove(generation);
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  void _completeAllPendingSyncs() {
    _clearSyncFailure();
    if (_activeSyncCompleters.isEmpty) return;
    final pending = List<Completer<void>>.of(_activeSyncCompleters.values);
    _activeSyncCompleters.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
  }

  /// 等待全部在途同步代际就绪（含 Riverpod 同帧换代新注册的同步代际）。
  /// 若当前最新同步代际失败，则直接抛出原同步错误，绝不放行进入 schedule() 误报。
  Future<void> waitForSyncReady() async {
    while (!_closed) {
      if (_activeSyncCompleters.isNotEmpty) {
        final snapshot = List<Future<void>>.of(
          _activeSyncCompleters.values.map((c) => c.future),
        );
        await Future.wait(snapshot);
        continue;
      }
      if (_failedSyncGeneration == _syncGeneration && _failedSyncError != null) {
        Error.throwWithStackTrace(
          _failedSyncError!,
          _failedSyncStackTrace ?? StackTrace.current,
        );
      }
      return;
    }
  }

  void _trackWorkerExitFuture(Future<void> exitFuture) {
    if (!_exitingWorkers.add(exitFuture)) return;
    unawaited(
      exitFuture.then(
        (_) => _exitingWorkers.remove(exitFuture),
        onError: (_, _) => _exitingWorkers.remove(exitFuture),
      ),
    );
  }

  void _onWorkerFatalExit(_TaskStoreIsolateWorker worker) {
    if (identical(_worker, worker)) {
      _worker = null;
    }
  }

  Future<_TaskStoreIsolateWorker> _ensureWorker({int? expectedEpoch}) async {
    while (true) {
      if (_closed) {
        throw StateError('MetaverseTaskStore is closed');
      }
      if (expectedEpoch != null && expectedEpoch != _workerEpoch) {
        throw StateError('MetaverseTaskStore worker detached');
      }
      final closing = _workerCloseTask;
      if (closing != null) {
        await closing;
        continue;
      }
      final existing = _worker;
      if (existing != null && !existing.isClosed) return existing;
      final startup = _workerStartupTask;
      if (startup != null) {
        await startup;
        continue;
      }
      final epoch = _workerEpoch;
      final startupDone = Completer<void>();
      _workerStartupTask = startupDone.future;
      try {
        final spawned = await _TaskStoreIsolateWorker.start(
          path,
          beforeHandshake: debugBeforeWorkerHandshake,
          failAfterOpen: debugFailAfterOpen,
          spawnIsolate: debugSpawnIsolate,
          closeTimeout: debugCloseTimeout,
          killTimeout: debugKillTimeout,
          onSpawned: _trackWorkerExitFuture,
          onPortOpened: () => _openWorkerPortCount++,
          onPortClosed: () => _openWorkerPortCount--,
          onFatalExit: _onWorkerFatalExit,
        );
        _trackWorkerExitFuture(spawned.exitFuture);
        if (_closed || epoch != _workerEpoch) {
          await spawned.close();
          if (_closed) {
            throw StateError('MetaverseTaskStore is closed');
          }
          if (expectedEpoch != null && expectedEpoch != _workerEpoch) {
            throw StateError('MetaverseTaskStore worker detached');
          }
          continue;
        }
        _worker = spawned;
        return spawned;
      } finally {
        if (identical(_workerStartupTask, startupDone.future)) {
          _workerStartupTask = null;
        }
        if (!startupDone.isCompleted) {
          startupDone.complete();
        }
      }
    }
  }

  /// 所有异步读写入口均在首个 await 前同步通过本方法占用 FIFO 派发槽位，
  /// 确保同一调用栈的交错读写（如 W1 -> R2 -> W3）严格按调用顺序送入单写者 Isolate，
  /// 同时在已占位回调内做零插件/无库短路而不触发 worker 启动。
  Future<T> _enqueueOp<T>({
    required Future<
      ({bool bypass, T? fallback, Future<Map<String, Object?>>? reply})
    >
    Function()
    dispatch,
    required T Function(Object? raw) decode,
  }) async {
    final previous = _enqueueChain;
    final dispatched = Completer<void>();
    _enqueueChain = dispatched.future;
    late final ({
      bool bypass,
      T? fallback,
      Future<Map<String, Object?>>? reply,
    })
    outcome;
    try {
      await previous;
      outcome = await dispatch();
    } finally {
      if (!dispatched.isCompleted) dispatched.complete();
    }
    if (outcome.bypass) {
      return outcome.fallback as T;
    }
    final response = await outcome.reply!;
    if (response['committed'] == true) {
      _writeCommitCount++;
    } else if (response['skippedWrite'] == true) {
      _skippedWriteCount++;
    }
    return decode(response['result']);
  }

  @visibleForTesting
  void debugArmCrashOnNextOpForTesting() {
    final worker = _worker;
    if (worker != null && !worker.isClosed) {
      worker.armCrashOnNextOpForTesting();
    }
  }

  /// 统一串行关闭并等待所有启动中、运行中与已报错退出中的子 Isolate 真正收到 onExit。
  /// 清理逻辑置于同一条返回 Future 的 try/finally 内，绝不派生未处理错误 Future。
  Future<void> _drainAndCloseWorker() {
    final activeClose = _workerCloseTask;
    if (activeClose != null) return activeClose;
    if (_worker == null &&
        _workerStartupTask == null &&
        _exitingWorkers.isEmpty) {
      return Future<void>.value();
    }
    var finished = false;
    Future<void>? self;
    Future<void> run() async {
      try {
        while (true) {
          final startup = _workerStartupTask;
          if (startup != null) {
            try {
              await startup;
            } catch (_) {}
            continue;
          }
          final worker = _worker;
          _worker = null;
          if (worker != null) {
            await worker.close();
            continue;
          }
          if (_exitingWorkers.isNotEmpty) {
            await Future.wait(
              List<Future<void>>.of(_exitingWorkers),
            ).timeout(debugCloseTimeout + debugKillTimeout);
            continue;
          }
          break;
        }
      } finally {
        finished = true;
        if (identical(_workerCloseTask, self)) {
          _workerCloseTask = null;
        }
      }
    }

    final future = run();
    self = future;
    if (!finished) {
      _workerCloseTask = future;
    }
    return future;
  }

  /// 释放当前后台常驻 Isolate 与 SQLite 句柄但不永久锁死 Store 实例。
  /// 与 [close] 共享同一 [_workerCloseTask]，确保交叉并发调用均严格等到真正退出。
  Future<void> detachWorker() async {
    _workerEpoch++;
    await _drainAndCloseWorker();
  }

  /// 优雅关闭后台常驻 Isolate 与 SQLite 连接句柄，释放文件锁（幂等）。
  ///
  /// 无论在握手中、运行中还是与 [detachWorker] 交叉调用，均等待后台句柄关闭与
  /// Isolate 真正收到 onExit 后才返回；若超时无法确认退出则抛出异常绝不吞错。
  Future<void> close() {
    if (_closingFuture != null) return _closingFuture!;
    _closed = true;
    _workerEpoch++;
    _syncGeneration++;
    _completeAllPendingSyncs();
    var failed = false;
    Future<void>? self;
    Future<void> run() async {
      try {
        while (true) {
          await _drainAndCloseWorker();
          if (_worker == null &&
              _workerStartupTask == null &&
              _exitingWorkers.isEmpty) {
            break;
          }
        }
      } catch (_) {
        failed = true;
        if (identical(_closingFuture, self)) {
          _closingFuture = null;
        }
        rethrow;
      }
    }

    final future = run();
    self = future;
    if (!failed) {
      _closingFuture = future;
    }
    return future;
  }

  /// 同步事务入口（保留供后台系统唤醒、插件动作与同步单测直接复用）。
  T transaction<T>(
    T Function(Map<String, dynamic> state) action, {
    bool readOnly = false,
  }) {
    final file = File(path);
    if (readOnly && !file.existsSync()) {
      return action(<String, dynamic>{});
    }
    file.parent.createSync(recursive: true);
    final db = sqlite3.open(path);
    try {
      db.execute('PRAGMA busy_timeout = 3000');
      db.execute(
        'CREATE TABLE IF NOT EXISTS control (id INTEGER PRIMARY KEY, value TEXT NOT NULL)',
      );
      db.execute(readOnly ? 'BEGIN' : 'BEGIN IMMEDIATE');
      try {
        final rows = db.select('SELECT value FROM control WHERE id = 1');
        final previousRaw = rows.isEmpty ? null : rows.single['value'] as String;
        final state = previousRaw == null
            ? <String, dynamic>{}
            : jsonDecode(previousRaw) as Map<String, dynamic>;
        final result = action(state);
        if (!readOnly) {
          final nextRaw = jsonEncode(state);
          if ((previousRaw == null && state.isEmpty) ||
              (previousRaw != null && nextRaw == previousRaw)) {
            db.execute('ROLLBACK');
            _skippedWriteCount++;
            return result;
          }
          db.execute('INSERT OR REPLACE INTO control VALUES (1, ?)', [nextRaw]);
          db.execute('COMMIT');
          _writeCommitCount++;
        } else {
          db.execute('COMMIT');
        }
        return result;
      } catch (_) {
        try {
          db.execute('ROLLBACK');
        } catch (_) {}
        rethrow;
      }
    } finally {
      db.close();
    }
  }

  static Map<String, dynamic> map(Map<String, dynamic> s, String key) =>
      (s[key] ??= <String, dynamic>{}) as Map<String, dynamic>;

  static Map<String, dynamic>? _existingMap(
    Map<String, dynamic> s,
    String key,
  ) {
    final value = s[key];
    return value is Map<String, dynamic> ? value : null;
  }

  static List<Map<String, Object?>> _serializePluginsForSync(
    List<InstalledMetaversePlugin> plugins,
  ) => [
    for (final p in plugins)
      if (p.enabled &&
          p.suspendedReason == null &&
          p.manifest.runtimeSupported &&
          (p.manifest.tasks.isNotEmpty ||
              p.manifest.capabilities.notifications ||
              p.manifest.requiredFeatures.contains('navigationBadge')))
        {
          'id': p.id,
          'revision': p.codeRevision,
          'source': p.source,
          'blocked': List<String>.of(p.blockedPermissionNames),
        },
  ];

  /// 后台 Isolate 异步同步账号与插件控制表。
  ///
  /// - 首个 await 前同步占用 FIFO 队列槽位，防止交错读写乱序；
  /// - 零插件且无历史库时直接短路，绝不创建/打开 SQLite；
  /// - [generation] 若已过期（切号/登出）则直接丢弃，不覆盖新账号状态。
  Future<List<int>> syncAsync({
    required int? accountId,
    required String? username,
    required List<InstalledMetaversePlugin> plugins,
    int? generation,
  }) {
    final serialized = _serializePluginsForSync(plugins);
    final callEpoch = _workerEpoch;
    final stillLatestAtCall =
        generation == null || generation == _syncGeneration;
    if (plugins.isNotEmpty && stillLatestAtCall && !_closed) {
      _hasPendingOrCommittedWrite = true;
    }
    return _enqueueOp<List<int>>(
      dispatch: () async {
        if ((generation != null && generation != _syncGeneration) ||
            _closed ||
            callEpoch != _workerEpoch) {
          return (bypass: true, fallback: const <int>[], reply: null);
        }
        if (plugins.isEmpty && !await hasDatabaseOrPendingWork()) {
          return (bypass: true, fallback: const <int>[], reply: null);
        }
        if ((generation != null && generation != _syncGeneration) ||
            _closed ||
            callEpoch != _workerEpoch) {
          return (bypass: true, fallback: const <int>[], reply: null);
        }
        final effectiveGen = generation ?? ++_syncGeneration;
        final worker = await _ensureWorker(expectedEpoch: callEpoch);
        if ((generation != null && generation != _syncGeneration) ||
            _closed ||
            callEpoch != _workerEpoch) {
          return (bypass: true, fallback: const <int>[], reply: null);
        }
        return (
          bypass: false,
          fallback: null,
          reply: worker.send('sync', {
            'accountId': accountId,
            'username': username,
            'plugins': serialized,
            'generation': effectiveGen,
            'now': now,
          }),
        );
      },
      decode: (raw) => (raw as List<Object?>).cast<int>(),
    );
  }

  Future<Map<String, dynamic>> snapshotAsync() {
    final callEpoch = _workerEpoch;
    return _enqueueOp<Map<String, dynamic>>(
      dispatch: () async {
        if (_closed || callEpoch != _workerEpoch) {
          return (bypass: true, fallback: <String, dynamic>{}, reply: null);
        }
        if (!await hasDatabaseOrPendingWork()) {
          return (bypass: true, fallback: <String, dynamic>{}, reply: null);
        }
        if (_closed || callEpoch != _workerEpoch) {
          return (bypass: true, fallback: <String, dynamic>{}, reply: null);
        }
        final worker = await _ensureWorker(expectedEpoch: callEpoch);
        return (
          bypass: false,
          fallback: null,
          reply: worker.send('snapshot', {'now': now}),
        );
      },
      decode: (raw) => _deepCastMap(raw! as Map<Object?, Object?>),
    );
  }

  Future<List<Map<String, dynamic>>> takeEventsAsync() {
    final callEpoch = _workerEpoch;
    return _enqueueOp<List<Map<String, dynamic>>>(
      dispatch: () async {
        if (_closed || callEpoch != _workerEpoch) {
          return (
            bypass: true,
            fallback: const <Map<String, dynamic>>[],
            reply: null,
          );
        }
        if (!await hasDatabaseOrPendingWork()) {
          return (
            bypass: true,
            fallback: const <Map<String, dynamic>>[],
            reply: null,
          );
        }
        final beforeTake = debugBeforeTakeEvents;
        if (beforeTake != null) {
          await beforeTake();
        }
        if (_closed || callEpoch != _workerEpoch) {
          return (
            bypass: true,
            fallback: const <Map<String, dynamic>>[],
            reply: null,
          );
        }
        final worker = await _ensureWorker(expectedEpoch: callEpoch);
        return (
          bypass: false,
          fallback: null,
          reply: worker.send('takeEvents', {'now': now}),
        );
      },
      decode: (raw) => [
        for (final item in raw! as List<Object?>)
          _deepCastMap(item! as Map<Object?, Object?>),
      ],
    );
  }

  Future<Map<String, int>> badgesAsync(int account) {
    final callEpoch = _workerEpoch;
    return _enqueueOp<Map<String, int>>(
      dispatch: () async {
        if (_closed || callEpoch != _workerEpoch) {
          return (bypass: true, fallback: const <String, int>{}, reply: null);
        }
        if (!await hasDatabaseOrPendingWork()) {
          return (bypass: true, fallback: const <String, int>{}, reply: null);
        }
        if (_closed || callEpoch != _workerEpoch) {
          return (bypass: true, fallback: const <String, int>{}, reply: null);
        }
        final worker = await _ensureWorker(expectedEpoch: callEpoch);
        return (
          bypass: false,
          fallback: null,
          reply: worker.send('badges', {'account': account, 'now': now}),
        );
      },
      decode: (raw) => {
        for (final entry in (raw! as Map<Object?, Object?>).entries)
          entry.key as String: entry.value as int,
      },
    );
  }

  Future<Map<String, dynamic>?> notificationTargetAsync(int id) {
    final callEpoch = _workerEpoch;
    return _enqueueOp<Map<String, dynamic>?>(
      dispatch: () async {
        if (_closed || callEpoch != _workerEpoch) {
          return (bypass: true, fallback: null, reply: null);
        }
        if (!await hasDatabaseOrPendingWork()) {
          return (bypass: true, fallback: null, reply: null);
        }
        if (_closed || callEpoch != _workerEpoch) {
          return (bypass: true, fallback: null, reply: null);
        }
        final worker = await _ensureWorker(expectedEpoch: callEpoch);
        return (
          bypass: false,
          fallback: null,
          reply: worker.send('notificationTarget', {'id': id, 'now': now}),
        );
      },
      decode: (raw) =>
          raw == null ? null : _deepCastMap(raw as Map<Object?, Object?>),
    );
  }

  Future<Map<String, dynamic>> scheduleAsync(
    int account,
    String plugin,
    MetaverseTaskSchedule request, {
    required bool background,
  }) {
    _hasPendingOrCommittedWrite = true;
    final callEpoch = _workerEpoch;
    return _enqueueOp<Map<String, dynamic>>(
      dispatch: () async {
        final worker = await _ensureWorker(expectedEpoch: callEpoch);
        return (
          bypass: false,
          fallback: null,
          reply: worker.send('schedule', {
            'account': account,
            'plugin': plugin,
            'id': request.id,
            'intervalSeconds': request.intervalSeconds,
            'background': background,
            'now': now,
          }),
        );
      },
      decode: (raw) => _deepCastMap(raw! as Map<Object?, Object?>),
    );
  }

  Future<void> cancelAsync(int account, String plugin, String id) {
    final callEpoch = _workerEpoch;
    return _enqueueOp<void>(
      dispatch: () async {
        if (_closed || callEpoch != _workerEpoch) {
          return (bypass: true, fallback: null, reply: null);
        }
        if (!await hasDatabaseOrPendingWork()) {
          return (bypass: true, fallback: null, reply: null);
        }
        if (_closed || callEpoch != _workerEpoch) {
          return (bypass: true, fallback: null, reply: null);
        }
        final worker = await _ensureWorker(expectedEpoch: callEpoch);
        return (
          bypass: false,
          fallback: null,
          reply: worker.send('cancel', {
            'account': account,
            'plugin': plugin,
            'id': id,
            'now': now,
          }),
        );
      },
      decode: (_) {},
    );
  }

  Future<List<Map<String, dynamic>>> tasksAsync(
    int account,
    String plugin,
  ) {
    final callEpoch = _workerEpoch;
    return _enqueueOp<List<Map<String, dynamic>>>(
      dispatch: () async {
        if (_closed || callEpoch != _workerEpoch) {
          return (
            bypass: true,
            fallback: const <Map<String, dynamic>>[],
            reply: null,
          );
        }
        if (!await hasDatabaseOrPendingWork()) {
          return (
            bypass: true,
            fallback: const <Map<String, dynamic>>[],
            reply: null,
          );
        }
        if (_closed || callEpoch != _workerEpoch) {
          return (
            bypass: true,
            fallback: const <Map<String, dynamic>>[],
            reply: null,
          );
        }
        final worker = await _ensureWorker(expectedEpoch: callEpoch);
        return (
          bypass: false,
          fallback: null,
          reply: worker.send('tasks', {
            'account': account,
            'plugin': plugin,
            'now': now,
          }),
        );
      },
      decode: (raw) => [
        for (final item in raw! as List<Object?>)
          _deepCastMap(item! as Map<Object?, Object?>),
      ],
    );
  }

  Future<void> allowNotificationsAsync(
    int account,
    String plugin,
    bool value,
  ) {
    _hasPendingOrCommittedWrite = true;
    final callEpoch = _workerEpoch;
    return _enqueueOp<void>(
      dispatch: () async {
        final worker = await _ensureWorker(expectedEpoch: callEpoch);
        return (
          bypass: false,
          fallback: null,
          reply: worker.send('allowNotifications', {
            'account': account,
            'plugin': plugin,
            'value': value,
            'now': now,
          }),
        );
      },
      decode: (_) {},
    );
  }

  Future<List<int>> notificationIdsAsync(
    String plugin, {
    int? account,
    String? key,
  }) {
    final callEpoch = _workerEpoch;
    return _enqueueOp<List<int>>(
      dispatch: () async {
        if (_closed || callEpoch != _workerEpoch) {
          return (bypass: true, fallback: const <int>[], reply: null);
        }
        if (!await hasDatabaseOrPendingWork()) {
          return (bypass: true, fallback: const <int>[], reply: null);
        }
        if (_closed || callEpoch != _workerEpoch) {
          return (bypass: true, fallback: const <int>[], reply: null);
        }
        final worker = await _ensureWorker(expectedEpoch: callEpoch);
        return (
          bypass: false,
          fallback: null,
          reply: worker.send('notificationIds', {
            'plugin': plugin,
            'account': account,
            'key': key,
            'now': now,
          }),
        );
      },
      decode: (raw) => (raw! as List<Object?>).cast<int>(),
    );
  }

  Future<void> forgetNotificationsAsync(
    String plugin, {
    int? account,
    String? key,
  }) {
    final callEpoch = _workerEpoch;
    return _enqueueOp<void>(
      dispatch: () async {
        if (_closed || callEpoch != _workerEpoch) {
          return (bypass: true, fallback: null, reply: null);
        }
        if (!await hasDatabaseOrPendingWork()) {
          return (bypass: true, fallback: null, reply: null);
        }
        if (_closed || callEpoch != _workerEpoch) {
          return (bypass: true, fallback: null, reply: null);
        }
        final worker = await _ensureWorker(expectedEpoch: callEpoch);
        return (
          bypass: false,
          fallback: null,
          reply: worker.send('forgetNotifications', {
            'plugin': plugin,
            'account': account,
            'key': key,
            'now': now,
          }),
        );
      },
      decode: (_) {},
    );
  }

  Future<void> revokeAsync(String id) {
    final callEpoch = _workerEpoch;
    return _enqueueOp<void>(
      dispatch: () async {
        if (_closed || callEpoch != _workerEpoch) {
          return (bypass: true, fallback: null, reply: null);
        }
        if (!await hasDatabaseOrPendingWork()) {
          return (bypass: true, fallback: null, reply: null);
        }
        if (_closed || callEpoch != _workerEpoch) {
          return (bypass: true, fallback: null, reply: null);
        }
        final worker = await _ensureWorker(expectedEpoch: callEpoch);
        return (
          bypass: false,
          fallback: null,
          reply: worker.send('revoke', {'id': id, 'now': now}),
        );
      },
      decode: (_) {},
    );
  }

  List<int> sync({
    required int? accountId,
    required String? username,
    required List<InstalledMetaversePlugin> plugins,
  }) => transaction(
    (s) => _applySyncState(
      s,
      accountId: accountId,
      username: username,
      approvedEntries: _serializePluginsForSync(plugins),
    ),
  );

  static Map<String, Object?> _registration(InstalledMetaversePlugin plugin) => {
    'revision': plugin.codeRevision,
    'source': plugin.source,
    'blocked': plugin.blockedPermissionNames,
  };

  /// 单插件策略在与租约、通知目标相同的事务里生效。
  List<int> applyPermissions(InstalledMetaversePlugin plugin) =>
      transaction((s) {
        final installed = _existingMap(s, 'plugins');
        if (installed?[plugin.id]?['source'] != plugin.source) return <int>[];
        final dismissed = _applyPermissionsRaw(
          s,
          plugin.id,
          plugin.blockedPermissionNames,
        );
        final nextReg = _registration(plugin);
        if (!_registrationEquals(installed![plugin.id], nextReg)) {
          installed[plugin.id] = nextReg;
        }
        return dismissed;
      });

  static bool _blocked(
    Map<String, dynamic> s,
    String plugin,
    MetaversePluginPermission permission,
  ) =>
      (_existingMap(s, 'plugins')?[plugin]?['blocked'] as List?)?.contains(
        permission.name,
      ) ==
      true;

  static void _removePlugin(Map<String, dynamic> s, String id) {
    final events = s['events'] as List?;
    if (events != null) {
      events.removeWhere((event) => event['pluginId'] == id);
      if (events.isEmpty) s.remove('events');
    }
    for (final kind in const ['jobs', 'badges', 'notifications', 'grants']) {
      _existingMap(s, kind)?.removeWhere(
        (_, value) => (value as Map)['plugin'] == id,
      );
    }
  }

  void revoke(String id) => transaction((s) {
    _removePlugin(s, id);
    _existingMap(s, 'plugins')?.remove(id);
  });

  Map<String, dynamic> snapshot() => transaction((s) => s, readOnly: true);
  static String _key(int account, String plugin, String id) =>
      '$account:$plugin:$id';

  static int dueAt(Map job, {required bool background}) {
    final due = job['nextAt'] as int, os = job['backgroundAfter'] as int? ?? 0;
    return background && os > due ? os : due;
  }

  Map<String, dynamic> schedule(
    int account,
    String plugin,
    MetaverseTaskSchedule request, {
    required bool background,
  }) => transaction(
    (s) => _applyScheduleState(
      s,
      account: account,
      plugin: plugin,
      id: request.id,
      intervalSeconds: request.intervalSeconds,
      background: background,
      nowMs: now,
    ),
  );

  void cancel(int account, String plugin, String id) => transaction((s) {
    _existingMap(s, 'jobs')?.remove(_key(account, plugin, id));
  });

  List<Map<String, dynamic>> tasks(int account, String plugin) => transaction(
    (s) => _readTasksState(s, account, plugin),
    readOnly: true,
  );

  /// 安装索引提交期间阻止新任务领取，避免后台刚好读到旧版本继续运行。
  int? holdForUpdate(String plugin) => transaction((s) {
    if ((_existingMap(s, 'jobs')?.values ?? const []).any(
      (v) => v['plugin'] == plugin && (v['leaseUntil'] as int? ?? 0) > now,
    )) {
      return null;
    }
    final holds = map(s, 'updates');
    if ((holds[plugin] as int? ?? 0) > now) return null;
    final until = now + const Duration(seconds: 30).inMilliseconds;
    holds[plugin] = until;
    return until;
  });

  bool updateHeld(String plugin, int token) => transaction(
    (s) => _existingMap(s, 'updates')?[plugin] == token && token > now,
    readOnly: true,
  );

  void releaseUpdate(String plugin, int token) => transaction((s) {
    final holds = _existingMap(s, 'updates');
    if (holds?[plugin] == token) holds!.remove(plugin);
  });

  /// 全局每次执行一项；持久化租约防止两个 Flutter engine 重复执行。
  Map<String, dynamic>? claim({required bool background}) => transaction((s) {
    final account = (s['account'] as Map?)?['id'];
    if (account == null) return null;
    final jobs = _existingMap(s, 'jobs');
    if (jobs == null || jobs.isEmpty) return null;
    if (jobs.values.any((v) => (v['leaseUntil'] as int? ?? 0) > now)) {
      return null;
    }
    final plugins = _existingMap(s, 'plugins') ?? const <String, dynamic>{};
    final updates = _existingMap(s, 'updates') ?? const <String, dynamic>{};
    final candidates =
        jobs.entries.where((entry) {
          final v = entry.value as Map;
          return v['account'] == account &&
              plugins.containsKey(v['plugin']) &&
              (updates[v['plugin']] as int? ?? 0) <= now &&
              (!background || v['background'] == true) &&
              dueAt(v, background: background) <= now;
        }).toList()..sort(
          (a, b) =>
              (a.value['nextAt'] as int).compareTo(b.value['nextAt'] as int),
        );
    if (candidates.isEmpty) return null;
    final selected = candidates.first;
    final job = selected.value as Map<String, dynamic>;
    s['sequence'] = (s['sequence'] as int? ?? 0) + 1;
    final token = [s['epoch'], now, s['sequence']].join(':');
    job['lease'] = token;
    job['leaseUntil'] = now + 30000;
    // 进程被终止时不会立即重复执行；不补发积压周期。
    final interval = (job['intervalSeconds'] as int) * 1000;
    job['nextAt'] = now + interval;
    if (background) {
      job['backgroundAfter'] = now + (interval < 900000 ? 900000 : interval);
    }
    return {
      ...job,
      'key': selected.key,
      'epoch': s['epoch'],
      'installed': plugins[job['plugin']],
      'username': s['account']['username'],
    };
  });

  bool active(Map<String, dynamic> lease) => transaction((s) {
    final job = _existingMap(s, 'jobs')?[lease['key']] as Map?;
    return s['epoch'] == lease['epoch'] &&
        (s['account'] as Map?)?['id'] == lease['account'] &&
        job?['lease'] == lease['lease'] &&
        (job?['leaseUntil'] as int? ?? 0) > now &&
        jsonEncode(_existingMap(s, 'plugins')?[lease['plugin']]) ==
            jsonEncode(lease['installed']);
  }, readOnly: true);

  void finish(Map<String, dynamic> lease, {String? error}) => transaction((s) {
    final job = _existingMap(s, 'jobs')?[lease['key']] as Map?;
    if (job == null ||
        job['lease'] != lease['lease'] ||
        s['epoch'] != lease['epoch'] ||
        jsonEncode(_existingMap(s, 'plugins')?[lease['plugin']]) !=
            jsonEncode(lease['installed'])) {
      return;
    }
    job.remove('lease');
    job.remove('leaseUntil');
    job['lastAt'] = now;
    if (error == null) job['lastSuccessAt'] = now;
    job['error'] = error;
    final failures = error == null
        ? 0
        : ((job['failures'] as int? ?? 0) + 1).clamp(1, 8);
    job['failures'] = failures;
    if (failures > 0) {
      final retry =
          now + (60000 * (1 << (failures - 1))).clamp(60000, 3600000);
      if (retry > job['nextAt']) job['nextAt'] = retry;
    }
  });

  // 由前台唯一写入方轮转日志文件；后台只暂存已经脱敏的记录。
  void queueEvents(int account, List<Map<String, dynamic>> events) =>
      transaction((s) {
        if (events.isEmpty || (s['account'] as Map?)?['id'] != account) return;
        final plugins = _existingMap(s, 'plugins');
        if (plugins == null) return;
        final matching = [
          for (final event in events)
            if (plugins.containsKey(event['pluginId'])) event,
        ];
        if (matching.isEmpty) return;
        final queue = (s['events'] ??= <dynamic>[]) as List;
        queue.addAll(matching);
        while (queue.length > 64 ||
            utf8.encode(jsonEncode(queue)).length > 128 * 1024) {
          queue.removeAt(0);
        }
      });

  List<Map<String, dynamic>> takeEvents() => transaction(_takeEventsState);

  void setBadge(int account, String plugin, String page, int count) =>
      transaction((s) {
        _requireOwner(s, account, plugin);
        map(s, 'badges')[_key(account, plugin, page)] = {
          'account': account,
          'plugin': plugin,
          'page': page,
          'count': count,
        };
      });

  Map<String, int> badges(int account) => transaction(
    (s) => _readBadgesState(s, account),
    readOnly: true,
  );

  bool notificationsAllowed(int account, String plugin) => transaction(
    (s) =>
        (_existingMap(s, 'grants')?[_key(account, plugin, 'notifications')]
            as Map?)?['allowed'] ==
        true,
    readOnly: true,
  );

  void allowNotifications(int account, String plugin, bool value) =>
      transaction(
        (s) => _applyAllowNotificationsState(s, account, plugin, value),
      );

  /// 通知使用宿主分配的稳定整数 ID；相同业务键更新同一条，不刷屏。
  Map<String, dynamic> notification(
    int account,
    String plugin,
    String key, {
    required String page,
    required Map<String, Object?> params,
  }) => transaction((s) {
    _requireOwner(s, account, plugin);
    if ((_existingMap(s, 'grants')?[_key(account, plugin, 'notifications')]
            as Map?)?['allowed'] !=
        true) {
      throw const MetaversePluginCallException(
        'notification_permission_denied',
      );
    }
    final entries = map(s, 'notifications'), full = _key(account, plugin, key);
    final existing = entries[full] as Map?;
    if (entries.values
            .where(
              (v) => v['plugin'] == plugin && now - (v['at'] as int) < 60000,
            )
            .length >=
        3) {
      return {'deliver': false};
    }
    if (existing == null &&
        entries.values.where((v) => v['plugin'] == plugin).length >= 64) {
      throw const MetaversePluginCallException('notification_limit');
    }
    final id =
        existing?['id'] ??
        (1000000 +
            ((s['notificationSequence'] as int? ?? 0) + 1) % 1000000000);
    if (existing == null) {
      s['notificationSequence'] = (s['notificationSequence'] as int? ?? 0) + 1;
    }
    final data = {
      'id': id,
      'plugin': plugin,
      'account': account,
      'page': page,
      'params': params,
      'at': now,
      'key': key,
    };
    final deliver = existing == null || now - (existing['at'] as int) >= 60000;
    if (deliver) entries[full] = data;
    return {...data, 'deliver': deliver};
  });

  List<int> notificationIds(String plugin, {int? account, String? key}) =>
      transaction(
        (s) => _readNotificationIdsState(
          s,
          plugin,
          account: account,
          key: key,
        ),
        readOnly: true,
      );

  void forgetNotifications(String plugin, {int? account, String? key}) =>
      transaction(
        (s) => _applyForgetNotificationsState(
          s,
          plugin,
          account: account,
          key: key,
        ),
      );

  Map<String, dynamic>? notificationTarget(int id) => transaction(
    (s) => _readNotificationTargetState(s, id),
    readOnly: true,
  );

  static void _requireOwner(
    Map<String, dynamic> s,
    int account,
    String plugin,
  ) {
    if ((s['account'] as Map?)?['id'] != account ||
        !(_existingMap(s, 'plugins')?.containsKey(plugin) ?? false)) {
      throw const MetaversePluginCallException('task_account_changed');
    }
  }

  static bool _registrationEquals(Object? previous, Map<String, Object?> next) {
    if (previous is! Map) return false;
    return previous['revision'] == next['revision'] &&
        previous['source'] == next['source'] &&
        const ListEquality<Object?>().equals(
          previous['blocked'] as List?,
          next['blocked'] as List?,
        );
  }

  static List<int> _applyPermissionsRaw(
    Map<String, dynamic> s,
    String pluginId,
    List<String> blockedNames,
  ) {
    final previous =
        (_existingMap(s, 'plugins')?[pluginId]?['blocked'] as List?) ??
        const [];
    if (const ListEquality<Object?>().equals(previous, blockedNames)) {
      return const <int>[];
    }
    final allowsBackground =
        !blockedNames.contains(MetaversePluginPermission.background.name);
    final allowsNotifications =
        !blockedNames.contains(MetaversePluginPermission.notifications.name);
    final jobs = _existingMap(s, 'jobs');
    if (jobs != null) {
      for (final job in jobs.values.where((v) => v['plugin'] == pluginId)) {
        job.remove('lease');
        job.remove('leaseUntil');
        if (!allowsBackground) job['background'] = false;
      }
    }
    if (allowsNotifications) return const <int>[];
    _existingMap(s, 'grants')?.removeWhere((_, row) => row['plugin'] == pluginId);
    final rows = _existingMap(s, 'notifications');
    if (rows == null || rows.isEmpty) return const <int>[];
    final ids = [
      for (final row in rows.values)
        if (row['plugin'] == pluginId) row['id'] as int,
    ];
    rows.removeWhere((_, row) => row['plugin'] == pluginId);
    return ids;
  }

  static List<int> _applySyncState(
    Map<String, dynamic> s, {
    required int? accountId,
    required String? username,
    required List<Map<String, Object?>> approvedEntries,
  }) {
    final dismissed = <int>[];
    final currentAccount = s['account'] as Map?;
    if (currentAccount?['id'] != accountId) {
      final notifications = _existingMap(s, 'notifications');
      if (notifications != null && notifications.isNotEmpty) {
        dismissed.addAll(notifications.values.map((v) => v['id'] as int));
      }
      for (final kind in const ['jobs', 'notifications', 'grants', 'badges']) {
        _existingMap(s, kind)?.clear();
      }
      s.remove('events');
      s['epoch'] = (s['epoch'] as int? ?? 0) + 1;
      s['account'] = accountId == null
          ? null
          : {'id': accountId, 'username': username};
    } else if (accountId != null && currentAccount?['username'] != username) {
      s['account'] = {'id': accountId, 'username': username};
    }

    final approved = <String, Map<String, Object?>>{
      for (final entry in approvedEntries)
        entry['id'] as String: {
          'revision': entry['revision'],
          'source': entry['source'],
          'blocked': entry['blocked'],
        },
    };

    final previous = _existingMap(s, 'plugins');
    if (previous != null) {
      for (final id in previous.keys.toList()) {
        if (!approved.containsKey(id) ||
            approved[id]?['source'] != previous[id]['source']) {
          final notifications = _existingMap(s, 'notifications');
          if (notifications != null) {
            dismissed.addAll(
              notifications.values
                  .where((v) => v['plugin'] == id)
                  .map((v) => v['id'] as int),
            );
          }
          _removePlugin(s, id);
        }
      }
    }

    for (final entry in approvedEntries) {
      final pluginId = entry['id'] as String;
      final blocked = (entry['blocked'] as List).cast<String>();
      dismissed.addAll(_applyPermissionsRaw(s, pluginId, blocked));
    }

    var pluginsChanged = previous == null
        ? approved.isNotEmpty
        : previous.length != approved.length;
    if (!pluginsChanged && previous != null) {
      for (final entry in approved.entries) {
        if (!_registrationEquals(previous[entry.key], entry.value)) {
          pluginsChanged = true;
          break;
        }
      }
    }
    if (pluginsChanged) {
      s['plugins'] = approved;
    }
    return dismissed;
  }

  static Map<String, dynamic> _applyScheduleState(
    Map<String, dynamic> s, {
    required int account,
    required String plugin,
    required String id,
    required int intervalSeconds,
    required bool background,
    required int nowMs,
  }) {
    _requireOwner(s, account, plugin);
    if (background && _blocked(s, plugin, MetaversePluginPermission.background)) {
      throw const MetaversePluginCallException('permission_denied:background');
    }
    final key = _key(account, plugin, id);
    final job = <String, dynamic>{
      'id': id,
      'plugin': plugin,
      'account': account,
      'intervalSeconds': intervalSeconds,
      'background': background,
      'nextAt': nowMs + intervalSeconds * 1000,
      'failures': 0,
    };
    map(s, 'jobs')[key] = job;
    return Map<String, dynamic>.of(job);
  }

  static List<Map<String, dynamic>> _readTasksState(
    Map<String, dynamic> s,
    int account,
    String plugin,
  ) {
    final jobs = _existingMap(s, 'jobs');
    if (jobs == null || jobs.isEmpty) return const <Map<String, dynamic>>[];
    return jobs.values
        .where((v) => v['account'] == account && v['plugin'] == plugin)
        .map(
          (v) => {
            for (final key in const [
              'id',
              'intervalSeconds',
              'background',
              'nextAt',
              'lastAt',
              'lastSuccessAt',
              'error',
            ])
              key: v[key],
          },
        )
        .toList();
  }

  static List<Map<String, dynamic>> _takeEventsState(Map<String, dynamic> s) {
    final raw = s['events'] as List?;
    if (raw == null || raw.isEmpty) {
      if (raw != null) s.remove('events');
      return const <Map<String, dynamic>>[];
    }
    s.remove('events');
    return [for (final event in raw) Map<String, dynamic>.from(event as Map)];
  }

  static Map<String, int> _readBadgesState(
    Map<String, dynamic> s,
    int account,
  ) {
    final badges = _existingMap(s, 'badges');
    final plugins = _existingMap(s, 'plugins');
    if (badges == null || badges.isEmpty || plugins == null) {
      return const <String, int>{};
    }
    return {
      for (final badge in badges.values)
        if (badge['account'] == account &&
            plugins.containsKey(badge['plugin']))
          ['plugin', badge['plugin'], badge['page']].join(':'):
              badge['count'] as int,
    };
  }

  static void _applyAllowNotificationsState(
    Map<String, dynamic> s,
    int account,
    String plugin,
    bool value,
  ) {
    _requireOwner(s, account, plugin);
    if (value && _blocked(s, plugin, MetaversePluginPermission.notifications)) {
      throw const MetaversePluginCallException('permission_denied:notifications');
    }
    map(s, 'grants')[_key(account, plugin, 'notifications')] = {
      'plugin': plugin,
      'account': account,
      'allowed': value,
    };
  }

  static List<int> _readNotificationIdsState(
    Map<String, dynamic> s,
    String plugin, {
    int? account,
    String? key,
  }) {
    final notifications = _existingMap(s, 'notifications');
    if (notifications == null || notifications.isEmpty) return const <int>[];
    return notifications.values
        .where(
          (v) =>
              v['plugin'] == plugin &&
              (account == null || v['account'] == account) &&
              (key == null || v['key'] == key),
        )
        .map((v) => v['id'] as int)
        .toList();
  }

  static void _applyForgetNotificationsState(
    Map<String, dynamic> s,
    String plugin, {
    int? account,
    String? key,
  }) {
    _existingMap(s, 'notifications')?.removeWhere(
      (_, v) =>
          v['plugin'] == plugin &&
          (account == null || v['account'] == account) &&
          (key == null || v['key'] == key),
    );
  }

  static Map<String, dynamic>? _readNotificationTargetState(
    Map<String, dynamic> s,
    int id,
  ) {
    final account = (s['account'] as Map?)?['id'];
    final notifications = _existingMap(s, 'notifications');
    final grants = _existingMap(s, 'grants');
    final plugins = _existingMap(s, 'plugins');
    if (account == null ||
        notifications == null ||
        grants == null ||
        plugins == null) {
      return null;
    }
    for (final item in notifications.values) {
      if (item['id'] == id &&
          item['account'] == account &&
          (grants[_key(account as int, item['plugin'] as String, 'notifications')]
                  as Map?)?['allowed'] ==
              true &&
          plugins.containsKey(item['plugin'])) {
        return Map<String, dynamic>.from(item as Map);
      }
    }
    return null;
  }

  static Map<String, dynamic> _deepCastMap(Map<Object?, Object?> source) {
    return <String, dynamic>{
      for (final entry in source.entries)
        entry.key as String: _deepCastValue(entry.value),
    };
  }

  static Object? _deepCastValue(Object? value) {
    if (value is Map<Object?, Object?>) return _deepCastMap(value);
    if (value is List<Object?>) {
      return [for (final item in value) _deepCastValue(item)];
    }
    return value;
  }
}

class _TaskStoreIsolateWorker {
  _TaskStoreIsolateWorker._(
    this._killIsolate,
    this._receivePort,
    this._errorPort,
    this._exitPort,
    this._sendPort,
    this._exitCompleter,
    this._closeTimeout,
    this._killTimeout,
    this._closePort,
    this._onFatalExit,
  ) {
    _receivePort.listen(_onMessage);
  }

  final void Function(int priority) _killIsolate;
  final ReceivePort _receivePort;
  final ReceivePort _errorPort;
  final ReceivePort _exitPort;
  final SendPort _sendPort;
  final Completer<void> _exitCompleter;
  final Duration _closeTimeout;
  final Duration _killTimeout;
  final void Function(ReceivePort port) _closePort;
  final void Function(_TaskStoreIsolateWorker worker) _onFatalExit;
  final Map<int, Completer<Map<String, Object?>>> _pending = {};
  int _nextId = 0;
  bool _closed = false;
  bool _portsClosed = false;
  Completer<void>? _closeAck;
  Future<void>? _closeFuture;

  bool get isClosed => _closed;
  Future<void> get exitFuture => _exitCompleter.future;

  static Future<_TaskStoreIsolateWorker> start(
    String dbPath, {
    Future<void> Function()? beforeHandshake,
    bool failAfterOpen = false,
    Future<void Function(int priority)> Function(
      void Function(List<Object?>) entry,
      List<Object?> message, {
      required bool errorsAreFatal,
      required SendPort onError,
      required SendPort onExit,
      required String debugName,
    })?
    spawnIsolate,
    required Duration closeTimeout,
    required Duration killTimeout,
    required void Function(Future<void> exitFuture) onSpawned,
    required void Function() onPortOpened,
    required void Function() onPortClosed,
    required void Function(_TaskStoreIsolateWorker worker) onFatalExit,
  }) async {
    final openPorts = <ReceivePort>{};
    ReceivePort createPort() {
      final port = ReceivePort();
      openPorts.add(port);
      onPortOpened();
      return port;
    }

    void closePort(ReceivePort? port) {
      if (port != null && openPorts.remove(port)) {
        port.close();
        onPortClosed();
      }
    }

    final handshake = createPort();
    // 从 Isolate.spawn 起即保留单一持久 errorPort / exitPort 与 exitCompleter，
    // 绝不在 onError 中关闭 exitPort 或提前完成退出凭据，确保严格等到真正 onExit。
    final errorPort = createPort();
    final exitPort = createPort();
    final exitCompleter = Completer<void>();
    final handshakeCompleter = Completer<SendPort>();
    // 在挂载 errorPort/exitPort 监听前预先标记忽略未直接监听阶段的错误，
    // 防止 beforeHandshake 期间抢先 completeError 泄漏未处理 Zone 错误；
    // 后续 await handshakeCompleter.future 仍会完整向调用方传播原始错误。
    handshakeCompleter.future.ignore();
    var handshakeAbandoned = false;
    _TaskStoreIsolateWorker? attachedWorker;
    ReceivePort? responsePort;
    Object? earlyError;

    late final StreamSubscription<Object?> handshakeSub;
    handshakeSub = handshake.listen((Object? message) {
      if (message is SendPort && !handshakeCompleter.isCompleted) {
        handshakeCompleter.complete(message);
      }
    });

    errorPort.listen((Object? error) {
      final err = StateError('MetaverseTaskStore worker error: $error');
      earlyError ??= err;
      if (!handshakeAbandoned && !handshakeCompleter.isCompleted) {
        handshakeCompleter.completeError(err);
      }
      attachedWorker?._onIsolateError(err);
    });

    exitPort.listen((_) {
      if (!exitCompleter.isCompleted) {
        exitCompleter.complete();
      }
      if (!handshakeAbandoned && !handshakeCompleter.isCompleted) {
        handshakeCompleter.completeError(
          earlyError ?? StateError('MetaverseTaskStore worker exited during start'),
        );
      }
      final worker = attachedWorker;
      if (worker != null) {
        worker._onIsolateExited();
      } else {
        closePort(responsePort);
        closePort(errorPort);
        closePort(exitPort);
      }
    });

    void Function(int priority)? killIsolate;
    try {
      final spawner = spawnIsolate ??
          (
            void Function(List<Object?>) entry,
            List<Object?> message, {
            required bool errorsAreFatal,
            required SendPort onError,
            required SendPort onExit,
            required String debugName,
          }) async {
            final iso = await Isolate.spawn(
              entry,
              message,
              errorsAreFatal: errorsAreFatal,
              onError: onError,
              onExit: onExit,
              debugName: debugName,
            );
            return (int priority) => iso.kill(priority: priority);
          };
      killIsolate = await spawner(
        _taskStoreIsolateEntry,
        [handshake.sendPort, dbPath, failAfterOpen],
        errorsAreFatal: true,
        onError: errorPort.sendPort,
        onExit: exitPort.sendPort,
        debugName: 'metaverse_task_store',
      );
      // spawn 成功立即向 Store 登记退出凭据，即使后续握手失败或延迟退出也绝不丢失追踪。
      onSpawned(exitCompleter.future);
      if (beforeHandshake != null) {
        await beforeHandshake();
      }
      final sendPort = await handshakeCompleter.future;
      await handshakeSub.cancel();
      closePort(handshake);

      if (exitCompleter.isCompleted || earlyError != null) {
        // 直接抛出原始错误，交由外层 catch 统一执行有界 kill/退出等待并原样 rethrow，
        // 绝不在抛出前等待超时把 earlyError 覆盖成 TimeoutException。
        throw earlyError ??
            StateError('MetaverseTaskStore worker exited during start');
      }

      responsePort = createPort();
      final worker = _TaskStoreIsolateWorker._(
        killIsolate,
        responsePort,
        errorPort,
        exitPort,
        sendPort,
        exitCompleter,
        closeTimeout,
        killTimeout,
        closePort,
        onFatalExit,
      );
      attachedWorker = worker;
      sendPort.send({'op': 'attach', 'replyTo': responsePort.sendPort});
      return worker;
    } catch (_) {
      handshakeAbandoned = true;
      await handshakeSub.cancel();
      closePort(handshake);
      if (killIsolate == null) {
        // spawn 自身失败无 onExit 事件，立即释放全部已建 ReceivePort 杜绝端口泄漏。
        closePort(responsePort);
        closePort(errorPort);
        closePort(exitPort);
      } else if (!exitCompleter.isCompleted) {
        killIsolate(Isolate.immediate);
        try {
          await exitCompleter.future.timeout(killTimeout);
        } catch (_) {}
      }
      if (exitCompleter.isCompleted) {
        closePort(responsePort);
        closePort(errorPort);
        closePort(exitPort);
      }
      rethrow;
    }
  }

  Future<Map<String, Object?>> send(String op, Map<String, Object?> args) {
    if (_closed) {
      return Future<Map<String, Object?>>.error(
        StateError('MetaverseTaskStore worker is closed'),
      );
    }
    final id = ++_nextId;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;
    _sendPort.send({'id': id, 'op': op, 'args': args});
    return completer.future;
  }

  void armCrashOnNextOpForTesting() {
    if (_closed) return;
    _sendPort.send({'op': 'armCrashOnNextOp'});
  }

  void _failPending(Object error) {
    if (_pending.isEmpty) return;
    final pending = List.of(_pending.values);
    _pending.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(error);
      }
    }
  }

  void _closePortsAfterExit() {
    if (_portsClosed) return;
    _portsClosed = true;
    _closePort(_receivePort);
    _closePort(_errorPort);
    _closePort(_exitPort);
  }

  /// 收到 onError 时立即报错全部在途请求并摘除活跃槽位，但绝不关闭 exitPort，
  /// 等待真正 onExit 到达后再释放端口并完成退出凭据。
  void _onIsolateError(Object error) {
    _closed = true;
    _onFatalExit(this);
    _failPending(error);
    if (!_exitCompleter.isCompleted) {
      _killIsolate(Isolate.immediate);
    }
  }

  void _onIsolateExited() {
    _closed = true;
    _onFatalExit(this);
    final ack = _closeAck;
    if (ack != null && !ack.isCompleted) ack.complete();
    _failPending(StateError('MetaverseTaskStore worker exited'));
    _closePortsAfterExit();
  }

  Future<void> close() {
    if (_closeFuture != null) return _closeFuture!;
    _closed = true;
    var failed = false;
    Future<void>? self;
    Future<void> run() async {
      try {
        final ack = _closeAck = Completer<void>();
        if (!_exitCompleter.isCompleted) {
          _sendPort.send({'op': 'close'});
          try {
            await Future.wait([
              ack.future,
              _exitCompleter.future,
            ]).timeout(_closeTimeout);
          } on TimeoutException {
            if (!_exitCompleter.isCompleted) {
              _killIsolate(Isolate.immediate);
              // 二次等待仍超时时必须显式抛出 TimeoutException，绝不吞错假装完成。
              await _exitCompleter.future.timeout(_killTimeout);
            }
          }
        }
        _failPending(StateError('MetaverseTaskStore worker closed'));
        _closePortsAfterExit();
      } catch (_) {
        failed = true;
        if (identical(_closeFuture, self)) {
          _closeFuture = null;
        }
        rethrow;
      }
    }

    final future = run();
    self = future;
    if (!failed) {
      _closeFuture = future;
    }
    return future;
  }

  void _onMessage(Object? message) {
    if (message is! Map) return;
    if (message['closed'] == true) {
      final ack = _closeAck;
      if (ack != null && !ack.isCompleted) ack.complete();
      return;
    }
    final id = message['id'] as int?;
    if (id == null) return;
    final completer = _pending.remove(id);
    if (completer == null || completer.isCompleted) return;
    final errorKind = message['errorKind'] as String?;
    if (errorKind != null) {
      final errorMessage = message['errorMessage'] as String? ?? 'unknown';
      final stackText = message['stack'] as String?;
      final stack = stackText == null
          ? StackTrace.current
          : StackTrace.fromString(stackText);
      if (errorKind == 'MetaversePluginCallException') {
        completer.completeError(
          MetaversePluginCallException(errorMessage),
          stack,
        );
      } else {
        completer.completeError(StateError(errorMessage), stack);
      }
      return;
    }
    completer.complete({
      'result': message['result'],
      'committed': message['committed'] == true,
      'skippedWrite': message['skippedWrite'] == true,
    });
  }
}

void _taskStoreIsolateEntry(List<Object?> init) {
  final bootstrapPort = init[0]! as SendPort;
  final dbPath = init[1]! as String;
  final failAfterOpen = init.length > 2 && init[2] == true;
  final commandPort = ReceivePort();
  bootstrapPort.send(commandPort.sendPort);

  SendPort? replyPort;
  Database? db;
  var latestSyncGeneration = 0;
  var crashOnNextOp = false;

  Database openDb() {
    final existing = db;
    if (existing != null) return existing;
    File(dbPath).parent.createSync(recursive: true);
    final opened = sqlite3.open(dbPath);
    try {
      opened.execute('PRAGMA busy_timeout = 3000');
      opened.execute('PRAGMA journal_mode = WAL');
      opened.execute('PRAGMA synchronous = NORMAL');
      opened.execute(
        'CREATE TABLE IF NOT EXISTS control (id INTEGER PRIMARY KEY, value TEXT NOT NULL)',
      );
      if (failAfterOpen) {
        throw StateError('injected_task_store_init_failure');
      }
      db = opened;
      return opened;
    } catch (_) {
      try {
        opened.close();
      } catch (_) {}
      rethrow;
    }
  }

  Map<String, Object?> runTx(
    Object? Function(Map<String, dynamic> state) action, {
    bool readOnly = false,
  }) {
    if (readOnly && db == null && !File(dbPath).existsSync()) {
      return {
        'result': action(<String, dynamic>{}),
        'committed': false,
        'skippedWrite': false,
      };
    }
    final conn = openDb();
    conn.execute(readOnly ? 'BEGIN' : 'BEGIN IMMEDIATE');
    try {
      final rows = conn.select('SELECT value FROM control WHERE id = 1');
      final previousRaw = rows.isEmpty ? null : rows.single['value'] as String;
      final state = previousRaw == null
          ? <String, dynamic>{}
          : jsonDecode(previousRaw) as Map<String, dynamic>;
      final result = action(state);
      if (readOnly) {
        conn.execute('COMMIT');
        return {'result': result, 'committed': false, 'skippedWrite': false};
      }
      final nextRaw = jsonEncode(state);
      if ((previousRaw == null && state.isEmpty) ||
          (previousRaw != null && nextRaw == previousRaw)) {
        conn.execute('ROLLBACK');
        return {'result': result, 'committed': false, 'skippedWrite': true};
      }
      conn.execute('INSERT OR REPLACE INTO control VALUES (1, ?)', [nextRaw]);
      conn.execute('COMMIT');
      return {'result': result, 'committed': true, 'skippedWrite': false};
    } catch (_) {
      try {
        conn.execute('ROLLBACK');
      } catch (_) {}
      rethrow;
    }
  }

  commandPort.listen((Object? raw) {
    if (raw is! Map) return;
    final op = raw['op'] as String?;
    if (op == 'attach') {
      replyPort = raw['replyTo'] as SendPort?;
      return;
    }
    if (op == 'armCrashOnNextOp') {
      crashOnNextOp = true;
      return;
    }
    if (op == 'close') {
      try {
        final opened = db;
        if (opened != null) {
          opened.close();
          db = null;
        }
      } finally {
        replyPort?.send({'closed': true});
        commandPort.close();
      }
      return;
    }

    if (crashOnNextOp) {
      crashOnNextOp = false;
      // 模拟真实未捕获致命异常（绝不提前 db.close() 或关 port），验证 onError/onExit 闭环。
      Timer.run(() => throw StateError('injected_task_worker_crash'));
      return;
    }

    final id = raw['id'] as int;
    final args = (raw['args'] as Map?)?.cast<String, Object?>() ?? const {};
    final nowMs = args['now'] as int? ?? DateTime.now().millisecondsSinceEpoch;
    try {
      late final Map<String, Object?> outcome;
      switch (op) {
        case 'sync':
          final generation = args['generation'] as int? ?? 0;
          if (generation < latestSyncGeneration) {
            outcome = {
              'result': const <int>[],
              'committed': false,
              'skippedWrite': true,
            };
          } else {
            latestSyncGeneration = generation;
            final rawPlugins = (args['plugins'] as List? ?? const [])
                .map((e) => (e as Map).cast<String, Object?>())
                .toList();
            outcome = runTx(
              (s) => MetaverseTaskStore._applySyncState(
                s,
                accountId: args['accountId'] as int?,
                username: args['username'] as String?,
                approvedEntries: rawPlugins,
              ),
            );
          }
        case 'snapshot':
          outcome = runTx((s) => s, readOnly: true);
        case 'takeEvents':
          outcome = runTx(MetaverseTaskStore._takeEventsState);
        case 'badges':
          outcome = runTx(
            (s) => MetaverseTaskStore._readBadgesState(
              s,
              args['account'] as int,
            ),
            readOnly: true,
          );
        case 'notificationTarget':
          outcome = runTx(
            (s) => MetaverseTaskStore._readNotificationTargetState(
              s,
              args['id'] as int,
            ),
            readOnly: true,
          );
        case 'schedule':
          outcome = runTx(
            (s) => MetaverseTaskStore._applyScheduleState(
              s,
              account: args['account'] as int,
              plugin: args['plugin'] as String,
              id: args['id'] as String,
              intervalSeconds: args['intervalSeconds'] as int,
              background: args['background'] as bool,
              nowMs: nowMs,
            ),
          );
        case 'cancel':
          outcome = runTx((s) {
            MetaverseTaskStore._existingMap(s, 'jobs')?.remove(
              MetaverseTaskStore._key(
                args['account'] as int,
                args['plugin'] as String,
                args['id'] as String,
              ),
            );
            return null;
          });
        case 'tasks':
          outcome = runTx(
            (s) => MetaverseTaskStore._readTasksState(
              s,
              args['account'] as int,
              args['plugin'] as String,
            ),
            readOnly: true,
          );
        case 'allowNotifications':
          outcome = runTx((s) {
            MetaverseTaskStore._applyAllowNotificationsState(
              s,
              args['account'] as int,
              args['plugin'] as String,
              args['value'] as bool,
            );
            return null;
          });
        case 'notificationIds':
          outcome = runTx(
            (s) => MetaverseTaskStore._readNotificationIdsState(
              s,
              args['plugin'] as String,
              account: args['account'] as int?,
              key: args['key'] as String?,
            ),
            readOnly: true,
          );
        case 'forgetNotifications':
          outcome = runTx((s) {
            MetaverseTaskStore._applyForgetNotificationsState(
              s,
              args['plugin'] as String,
              account: args['account'] as int?,
              key: args['key'] as String?,
            );
            return null;
          });
        case 'revoke':
          outcome = runTx((s) {
            final pluginId = args['id'] as String;
            MetaverseTaskStore._removePlugin(s, pluginId);
            MetaverseTaskStore._existingMap(s, 'plugins')?.remove(pluginId);
            return null;
          });
        default:
          throw StateError('Unknown task store op: $op');
      }
      replyPort?.send({'id': id, ...outcome});
    } on MetaversePluginCallException catch (error, stack) {
      replyPort?.send({
        'id': id,
        'errorKind': 'MetaversePluginCallException',
        'errorMessage': error.message,
        'stack': stack.toString(),
      });
    } catch (error, stack) {
      replyPort?.send({
        'id': id,
        'errorKind': error.runtimeType.toString(),
        'errorMessage': error.toString(),
        'stack': stack.toString(),
      });
    }
  });
}
