import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:sqlite3/sqlite3.dart';

import '../plugin/metaverse_plugin_store.dart';

enum MetaverseUpdateFrequency {
  disabled(Duration.zero),
  sixHours(Duration(hours: 6)),
  daily(Duration(days: 1)),
  weekly(Duration(days: 7));

  const MetaverseUpdateFrequency(this.interval);
  final Duration interval;
}

class MetaverseUpdateState {
  const MetaverseUpdateState({
    this.frequency = MetaverseUpdateFrequency.daily,
    this.excluded = const {},
    this.reports = const {},
    this.lastCheck,
    this.nextCheck = 0,
    this.retryAt = 0,
    this.checking = false,
    this.failed = false,
    this.preview = false,
  });
  final MetaverseUpdateFrequency frequency;
  final Set<String> excluded;
  final Map<String, Map<String, dynamic>> reports;
  final int? lastCheck;
  final int nextCheck, retryAt;
  final bool checking, failed;
  final bool preview;
  bool get enabled => frequency != MetaverseUpdateFrequency.disabled;
  bool allows(InstalledMetaversePlugin plugin) =>
      !excluded.contains(keyFor(plugin));
  static String keyFor(InstalledMetaversePlugin plugin) =>
      jsonEncode([plugin.id, plugin.source]);
}

/// 更新计划与待安装包不属于插件数据。短事务隔离前台和系统唤醒，后台不改安装索引。
///
/// UI / 驱动侧异步读写统一经后台常驻单写者 Isolate 复用持久化 WAL 连接，
/// 写操作无实质状态变更时跳过 COMMIT 减少 fsync。
class MetaverseUpdateStore {
  MetaverseUpdateStore(Directory directory, {DateTime Function()? clock})
    : path = '${directory.path}/updates.sqlite',
      _clock = clock ?? DateTime.now;

  final String path;
  final DateTime Function() _clock;
  int get now => _clock().millisecondsSinceEpoch;

  _UpdateStoreIsolateWorker? _worker;
  Future<void>? _workerStartupTask;
  Future<void>? _workerCloseTask;
  Future<void>? _closingFuture;
  final Set<Future<void>> _exitingWorkers = <Future<void>>{};
  Future<void> _enqueueChain = Future<void>.value();
  bool _closed = false;
  bool _hasPendingOrCommittedWrite = false;
  int _workerEpoch = 0;
  int _catalogVersion = 0;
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
  void Function()? debugAfterTakeEvents;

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
  void Function()? debugOnReconcileWriteLockBusy;

  @visibleForTesting
  void Function()? debugBeforeReconcileCommit;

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
  int get openWorkerPortCountForTesting => _openWorkerPortCount;

  /// Store 级单调递增目录代际，重建 driver 时永不回绕，彻底避免合法 reconcile 被误判过期。
  int get catalogVersion => _catalogVersion;

  int allocateCatalogVersion() => ++_catalogVersion;

  /// 异步检查磁盘上是否已存在历史更新控制库，严禁在 UI build 中同步查盘。
  Future<bool> databaseExists() => File(path).exists();

  /// 判断磁盘上是否已有数据库或已有在途写入/活跃后台连接，用于防止首写后即读误短路。
  Future<bool> hasDatabaseOrPendingWork() async {
    if (_hasPendingOrCommittedWrite ||
        _worker != null ||
        _workerStartupTask != null) {
      return true;
    }
    return databaseExists();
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

  void _onWorkerFatalExit(_UpdateStoreIsolateWorker worker) {
    if (identical(_worker, worker)) {
      _worker = null;
    }
  }

  Future<_UpdateStoreIsolateWorker> _ensureWorker({int? expectedEpoch}) async {
    while (true) {
      if (_closed) {
        throw StateError('MetaverseUpdateStore is closed');
      }
      if (expectedEpoch != null && expectedEpoch != _workerEpoch) {
        throw StateError('MetaverseUpdateStore worker detached');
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
        final spawned = await _UpdateStoreIsolateWorker.start(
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
            throw StateError('MetaverseUpdateStore is closed');
          }
          if (expectedEpoch != null && expectedEpoch != _workerEpoch) {
            throw StateError('MetaverseUpdateStore worker detached');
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

  /// 所有异步读写入口均在首个 await 前同步占用 FIFO 派发槽位，
  /// 确保同一调用栈的交错读写严格保序，同时保留零插件无库短路。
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

  /// 优雅关闭后台常驻 Isolate 与 SQLite 连接句柄，释放文件锁（幂等）。
  ///
  /// 无论在握手中、运行中还是与 [detachWorker] 交叉调用，均等待后台句柄关闭与
  /// Isolate 真正收到 onExit 后才返回；若超时无法确认退出则抛出异常绝不吞错。
  Future<void> close() {
    if (_closingFuture != null) return _closingFuture!;
    _closed = true;
    _workerEpoch++;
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

  /// 释放当前后台常驻 Isolate 与 SQLite 句柄但不永久锁死 Store 实例：
  /// 与 [close] 共享同一 [_workerCloseTask]，确保交叉并发调用均严格等到真正退出。
  Future<void> detachWorker() async {
    _workerEpoch++;
    await _drainAndCloseWorker();
  }

  T _transaction<T>(
    T Function(Database db, Map<String, dynamic> state, void Function() markDbMutated)
    action, {
    bool readOnly = false,
  }) {
    final file = File(path);
    file.parent.createSync(recursive: true);
    final db = sqlite3.open(path);
    try {
      db.execute('PRAGMA busy_timeout = 3000');
      db.execute(
        'CREATE TABLE IF NOT EXISTS settings (id INTEGER PRIMARY KEY, value TEXT NOT NULL)',
      );
      db.execute(
        'CREATE TABLE IF NOT EXISTS pending (id TEXT PRIMARY KEY, base TEXT NOT NULL, digest TEXT NOT NULL, body BLOB NOT NULL)',
      );
      db.execute(readOnly ? 'BEGIN' : 'BEGIN IMMEDIATE');
      try {
        final rows = db.select('SELECT value FROM settings WHERE id = 1');
        final previousRaw = rows.isEmpty ? null : rows.single['value'] as String;
        final state = previousRaw == null
            ? <String, dynamic>{}
            : jsonDecode(previousRaw) as Map<String, dynamic>;
        var dbMutated = false;
        final result = action(db, state, () => dbMutated = true);
        if (!readOnly) {
          final nextRaw = jsonEncode(state);
          final stateChanged = previousRaw == null
              ? state.isNotEmpty
              : nextRaw != previousRaw;
          if (!stateChanged && !dbMutated) {
            db.execute('ROLLBACK');
            _skippedWriteCount++;
            return result;
          }
          if (stateChanged) {
            db.execute('INSERT OR REPLACE INTO settings VALUES (1, ?)', [
              nextRaw,
            ]);
          }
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

  static String baseOf(InstalledMetaversePlugin plugin) => jsonEncode([
    plugin.source,
    plugin.manifest.version,
    plugin.codeRevision,
    plugin.installationId,
  ]);

  static MetaverseUpdateFrequency _frequency(Map<String, dynamic> s) =>
      MetaverseUpdateFrequency.values
          .where((v) => v.name == s['frequency'])
          .firstOrNull ??
      MetaverseUpdateFrequency.daily;

  static Map<String, dynamic> _reports(Map<String, dynamic> s) =>
      (s['reports'] ??= <String, dynamic>{}) as Map<String, dynamic>;

  static Map<String, dynamic>? _existingReports(Map<String, dynamic> s) {
    final value = s['reports'];
    return value is Map<String, dynamic> ? value : null;
  }

  static MetaverseUpdateState _stateFromRaw(
    Map<String, dynamic> s,
    int nowMs,
  ) {
    final reports = _existingReports(s);
    return MetaverseUpdateState(
      frequency: _frequency(s),
      excluded: Set<String>.from(s['excluded'] as List? ?? const []),
      reports: {
        if (reports != null)
          for (final entry in reports.entries)
            entry.key: Map<String, dynamic>.from(entry.value as Map),
      },
      lastCheck: s['lastCheck'] as int?,
      nextCheck: s['nextCheck'] as int? ?? 0,
      retryAt: s['retryAt'] as int? ?? 0,
      checking: (s['leaseUntil'] as int? ?? 0) > nowMs,
      failed: s['failed'] == true,
      preview: s['preview'] == true,
    );
  }

  static List<Map<String, String>> _serializePluginsForReconcile(
    List<InstalledMetaversePlugin> installed,
  ) => [
    for (final plugin in installed)
      {
        'id': plugin.id,
        'source': plugin.source,
        'base': baseOf(plugin),
        'key': MetaverseUpdateState.keyFor(plugin),
      },
  ];

  // ==================== 后台 Isolate 异步 API ====================

  Future<MetaverseUpdateState> snapshotAsync() {
    final callEpoch = _workerEpoch;
    return _enqueueOp<MetaverseUpdateState>(
      dispatch: () async {
        if (_closed || callEpoch != _workerEpoch) {
          return (
            bypass: true,
            fallback: const MetaverseUpdateState(),
            reply: null,
          );
        }
        if (!await hasDatabaseOrPendingWork()) {
          return (
            bypass: true,
            fallback: const MetaverseUpdateState(),
            reply: null,
          );
        }
        if (_closed || callEpoch != _workerEpoch) {
          return (
            bypass: true,
            fallback: const MetaverseUpdateState(),
            reply: null,
          );
        }
        final worker = await _ensureWorker(expectedEpoch: callEpoch);
        return (
          bypass: false,
          fallback: null,
          reply: worker.send('snapshot', {
            'now': now,
            'nowIso': _clock().toIso8601String(),
          }),
        );
      },
      decode: (raw) =>
          _stateFromRaw(_deepCastMap(raw! as Map<Object?, Object?>), now),
    );
  }

  Future<void> setPreviewAsync(bool value) {
    _hasPendingOrCommittedWrite = true;
    final callEpoch = _workerEpoch;
    return _enqueueOp<void>(
      dispatch: () async {
        final worker = await _ensureWorker(expectedEpoch: callEpoch);
        return (
          bypass: false,
          fallback: null,
          reply: worker.send('setPreview', {
            'value': value,
            'now': now,
            'nowIso': _clock().toIso8601String(),
          }),
        );
      },
      decode: (_) {},
    );
  }

  Future<void> setFrequencyAsync(MetaverseUpdateFrequency value) {
    _hasPendingOrCommittedWrite = true;
    final callEpoch = _workerEpoch;
    return _enqueueOp<void>(
      dispatch: () async {
        final worker = await _ensureWorker(expectedEpoch: callEpoch);
        return (
          bypass: false,
          fallback: null,
          reply: worker.send('setFrequency', {
            'frequency': value.name,
            'now': now,
            'nowIso': _clock().toIso8601String(),
          }),
        );
      },
      decode: (_) {},
    );
  }

  Future<void> setAllowedAsync(
    InstalledMetaversePlugin plugin,
    bool allowed,
  ) {
    _hasPendingOrCommittedWrite = true;
    final callEpoch = _workerEpoch;
    return _enqueueOp<void>(
      dispatch: () async {
        final worker = await _ensureWorker(expectedEpoch: callEpoch);
        return (
          bypass: false,
          fallback: null,
          reply: worker.send('setAllowed', {
            'id': plugin.id,
            'key': MetaverseUpdateState.keyFor(plugin),
            'allowed': allowed,
            'now': now,
            'nowIso': _clock().toIso8601String(),
          }),
        );
      },
      decode: (_) {},
    );
  }

  /// 对齐当前已安装插件列表与控制库：
  /// 1) 后台 worker 执行只读扫描（99.9% 无变更场景直接返回，零写锁零主线程 I/O）；
  /// 2) 仅当确实存在需清理的 `pending` / 元数据时回到主 Isolate，以 `busy_timeout = 0`
  ///    非阻塞尝试获取写锁，并在拿锁后与 `COMMIT` 前各复核一次单调代际，彻底消除
  ///    跨 Isolate 竞态与 FFI 指针风险。
  /// 返回 `true` 表示已完成或无需写入，`false` 表示已过期/关闭被跳过。
  Future<bool> reconcileAsync(
    List<InstalledMetaversePlugin> installed, {
    int? expectedVersion,
  }) async {
    final callEpoch = _workerEpoch;
    final serialized = _serializePluginsForReconcile(installed);
    if (installed.isNotEmpty && !_closed) {
      _hasPendingOrCommittedWrite = true;
    }
    final previous = _enqueueChain;
    final done = Completer<void>();
    _enqueueChain = done.future;
    try {
      await previous;
      if (_closed || callEpoch != _workerEpoch) return false;
      if (expectedVersion != null && expectedVersion != _catalogVersion) {
        return false;
      }
      if (installed.isEmpty && !await hasDatabaseOrPendingWork()) {
        return true;
      }
      if (_closed || callEpoch != _workerEpoch) return false;
      if (expectedVersion != null && expectedVersion != _catalogVersion) {
        return false;
      }
      final worker = await _ensureWorker(expectedEpoch: callEpoch);
      if (_closed || callEpoch != _workerEpoch) return false;
      if (expectedVersion != null && expectedVersion != _catalogVersion) {
        return false;
      }
      final check = await worker.send('checkReconcileNeeded', {
        'installed': serialized,
        'now': now,
      });
      if (_closed || callEpoch != _workerEpoch) return false;
      if (expectedVersion != null && expectedVersion != _catalogVersion) {
        return false;
      }
      if (check['result'] != true) {
        _skippedWriteCount++;
        return true;
      }
      return await _commitReconcileOnMainIsolate(
        serialized,
        expectedVersion: expectedVersion,
        callEpoch: callEpoch,
      );
    } finally {
      if (!done.isCompleted) done.complete();
    }
  }

  Future<bool> _commitReconcileOnMainIsolate(
    List<Map<String, String>> installed, {
    required int? expectedVersion,
    required int callEpoch,
  }) async {
    bool isStale() =>
        _closed ||
        callEpoch != _workerEpoch ||
        (expectedVersion != null && expectedVersion != _catalogVersion);

    final deadline = DateTime.now().add(const Duration(milliseconds: 3000));
    while (true) {
      if (isStale()) return false;
      if (!File(path).existsSync()) return true;

      var busy = false;
      final conn = sqlite3.open(path);
      var txStarted = false;
      try {
        conn.execute('PRAGMA busy_timeout = 0');
        try {
          conn.execute('BEGIN IMMEDIATE');
          txStarted = true;
        } on SqliteException catch (e) {
          if (e.resultCode == 5 || e.resultCode == 6) {
            busy = true;
          } else {
            rethrow;
          }
        }
        if (!busy) {
          // 拿到写锁后的同一无 await 主 Isolate 同步帧内首次复核代际。
          if (isStale()) {
            conn.execute('ROLLBACK');
            txStarted = false;
            return false;
          }
          conn.execute(
            'CREATE TABLE IF NOT EXISTS settings (id INTEGER PRIMARY KEY, value TEXT NOT NULL)',
          );
          conn.execute(
            'CREATE TABLE IF NOT EXISTS pending (id TEXT PRIMARY KEY, base TEXT NOT NULL, digest TEXT NOT NULL, body BLOB NOT NULL)',
          );
          final rows = conn.select('SELECT value FROM settings WHERE id = 1');
          final previousRaw = rows.isEmpty
              ? null
              : rows.single['value'] as String;
          final state = previousRaw == null
              ? <String, dynamic>{}
              : jsonDecode(previousRaw) as Map<String, dynamic>;
          var dbMutated = false;
          _applyReconcile(
            conn,
            state,
            installed: installed,
            markDbMutated: () => dbMutated = true,
          );
          final nextRaw = jsonEncode(state);
          final stateChanged = previousRaw == null
              ? state.isNotEmpty
              : nextRaw != previousRaw;
          if (!stateChanged && !dbMutated) {
            conn.execute('ROLLBACK');
            txStarted = false;
            _skippedWriteCount++;
            return true;
          }
          if (stateChanged) {
            conn.execute('INSERT OR REPLACE INTO settings VALUES (1, ?)', [
              nextRaw,
            ]);
          }
          debugBeforeReconcileCommit?.call();
          // COMMIT 前最后一次同步复核代际，若失配立刻 ROLLBACK 零删除返回 false。
          if (isStale()) {
            conn.execute('ROLLBACK');
            txStarted = false;
            return false;
          }
          conn.execute('COMMIT');
          txStarted = false;
          _writeCommitCount++;
          return true;
        }
      } catch (_) {
        if (txStarted) {
          try {
            conn.execute('ROLLBACK');
          } catch (_) {}
        }
        rethrow;
      } finally {
        conn.close();
      }

      if (busy) {
        debugOnReconcileWriteLockBusy?.call();
        if (isStale()) return false;
        if (!DateTime.now().isBefore(deadline)) {
          throw SqliteException(
            extendedResultCode: 5,
            message:
                'MetaverseUpdateStore reconcile timed out waiting for write lock',
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }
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
          reply: worker.send('takeEvents', {
            'now': now,
            'nowIso': _clock().toIso8601String(),
          }),
        );
      },
      decode: (raw) {
        final events = [
          for (final item in raw! as List<Object?>)
            _deepCastMap(item! as Map<Object?, Object?>),
        ];
        debugAfterTakeEvents?.call();
        return events;
      },
    );
  }

  // ==================== 同步兼容 API ====================

  MetaverseUpdateState snapshot() {
    if (!File(path).existsSync()) return const MetaverseUpdateState();
    return _transaction((db, s, _) => _stateFromRaw(s, now), readOnly: true);
  }

  void setPreview(bool value) => _transaction(
    (db, s, markMutated) =>
        _applySetPreview(db, s, value: value, markDbMutated: markMutated),
  );

  void setFrequency(MetaverseUpdateFrequency value) => _transaction(
    (db, s, _) => _applySetFrequency(s, value: value, nowMs: now),
  );

  void setAllowed(InstalledMetaversePlugin plugin, bool allowed) =>
      _transaction(
        (db, s, markMutated) => _applySetAllowed(
          db,
          s,
          pluginId: plugin.id,
          key: MetaverseUpdateState.keyFor(plugin),
          allowed: allowed,
          markDbMutated: markMutated,
        ),
      );

  static void _cancel(Map<String, dynamic> s) {
    s['generation'] = (s['generation'] as int? ?? 0) + 1;
    s.remove('lease');
    s.remove('leaseUntil');
  }

  /// 清理已卸载、换源及已被手动更新的候选，不依靠后台缓存的安装列表提交更新。
  void reconcile(List<InstalledMetaversePlugin> installed) {
    if (installed.isEmpty && !File(path).existsSync()) return;
    _transaction(
      (db, s, markMutated) => _applyReconcile(
        db,
        s,
        installed: _serializePluginsForReconcile(installed),
        markDbMutated: markMutated,
      ),
    );
  }

  int? begin({bool force = false}) => _transaction((db, s, _) {
    if ((s['leaseUntil'] as int? ?? 0) > now ||
        (s['retryAt'] as int? ?? 0) > now ||
        (!force &&
            (_frequency(s) == MetaverseUpdateFrequency.disabled ||
                (s['nextCheck'] as int? ?? 0) > now))) {
      return null;
    }
    final token = (s['generation'] as int? ?? 0) + 1;
    s['generation'] = token;
    s['lease'] = token;
    s['leaseUntil'] = now + const Duration(minutes: 5).inMilliseconds;
    return token;
  });

  bool _active(Map<String, dynamic> s, int token) =>
      s['lease'] == token && (s['leaseUntil'] as int? ?? 0) > now;

  bool active(int token) {
    if (!File(path).existsSync()) return false;
    return _transaction((db, s, _) => _active(s, token), readOnly: true);
  }

  void report(
    int token,
    InstalledMetaversePlugin plugin,
    String version,
    String status, {
    Uint8List? bytes,
    String? digest,
    String? reason,
    bool installedWithdrawn = false,
  }) => _transaction((db, s, markMutated) {
    if (!_active(s, token)) return;
    _reports(s)[plugin.id] = {
      'source': plugin.source,
      'version': version,
      'status': status,
      'at': now,
      'reason': ?reason,
      'installedWithdrawn': installedWithdrawn,
    };
    if (bytes != null && digest != null) {
      db.execute('INSERT OR REPLACE INTO pending VALUES (?, ?, ?, ?)', [
        plugin.id,
        baseOf(plugin),
        digest,
        bytes,
      ]);
      s['pendingWriteSeq'] = (s['pendingWriteSeq'] as int? ?? 0) + 1;
      markMutated();
    } else if (status != 'failed') {
      db.execute('DELETE FROM pending WHERE id = ?', [plugin.id]);
      if (db.updatedRows > 0) markMutated();
    }
  });

  void finish(int token, {required bool failed, int notBefore = 0}) =>
      _transaction((db, s, _) {
        if (!_active(s, token)) return;
        s.remove('lease');
        s.remove('leaseUntil');
        s['lastCheck'] = now;
        s['failed'] = failed;
        final failures = failed ? (s['failures'] as int? ?? 0) + 1 : 0;
        s['failures'] = failures;
        final retry = Duration(
          minutes: (15 * (1 << (failures - 1).clamp(0, 5))).clamp(15, 360),
        );
        final localRetry = now + retry.inMilliseconds;
        s['retryAt'] = failed
            ? (notBefore > localRetry ? notBefore : localRetry)
            : 0;
        s['nextCheck'] = failed
            ? s['retryAt']
            : now + _frequency(s).interval.inMilliseconds;
      });

  ({String base, String digest, Uint8List bytes})? pending(String id) {
    if (!File(path).existsSync()) return null;
    return _transaction((db, s, _) {
      final rows = db.select('SELECT * FROM pending WHERE id = ?', [id]);
      if (rows.isEmpty) return null;
      final row = rows.single;
      return (
        base: row['base'] as String,
        digest: row['digest'] as String,
        bytes: row['body'] as Uint8List,
      );
    }, readOnly: true);
  }

  bool rejected(InstalledMetaversePlugin plugin, String digest) {
    if (!File(path).existsSync()) return false;
    return _transaction(
      (db, s, _) =>
          ((s['rejected'] as Map?)?[MetaverseUpdateState.keyFor(plugin)]
                  as List? ??
              const [])
              .contains(digest),
      readOnly: true,
    );
  }

  void reject(InstalledMetaversePlugin plugin, String digest) =>
      _transaction((db, s, markMutated) {
        final map = s['rejected'] as Map? ?? <String, Object?>{};
        final key = MetaverseUpdateState.keyFor(plugin);
        map[key] = <String>{
          ...List<String>.from(map[key] as List? ?? const []),
          digest,
        }.toList().reversed.take(16).toList();
        s['rejected'] = map;
        db.execute('DELETE FROM pending WHERE id = ?', [plugin.id]);
        if (db.updatedRows > 0) markMutated();
        if (_existingReports(s)?[plugin.id] case final Map report) {
          report['status'] = 'rejected';
        }
      });

  void applied(InstalledMetaversePlugin plugin) =>
      _transaction((db, s, markMutated) {
        db.execute('DELETE FROM pending WHERE id = ?', [plugin.id]);
        if (db.updatedRows > 0) markMutated();
        _reports(s)[plugin.id] = {
          'source': plugin.source,
          'version': plugin.manifest.version,
          'status': 'updated',
          'at': now,
        };
      });

  /// 后台引擎可能没有日志文件句柄，先持久化，再由前台归入各插件日志。
  void queueEvent(Map<String, dynamic> event) => _transaction((db, s, _) {
    final events = List<dynamic>.from(s['events'] as List? ?? const []);
    events.add({...event, 'timestamp': _clock().toIso8601String()});
    s['events'] = events
        .skip((events.length - 64).clamp(0, events.length))
        .toList();
  });

  List<Map<String, dynamic>> takeEvents() {
    if (!File(path).existsSync()) return const <Map<String, dynamic>>[];
    return _transaction((db, s, _) => _takeEventsState(s));
  }

  void discard(String id, {String? status}) =>
      _transaction((db, s, markMutated) {
        db.execute('DELETE FROM pending WHERE id = ?', [id]);
        if (db.updatedRows > 0) markMutated();
        final reports = _existingReports(s);
        if (reports == null) return;
        if (status == null) {
          reports.remove(id);
        } else if (reports[id] case final Map report) {
          report['status'] = status;
        }
      });

  // ==================== 纯状态迁移逻辑（主/后台共享） ====================

  static void _applySetPreview(
    Database db,
    Map<String, dynamic> s, {
    required bool value,
    required void Function() markDbMutated,
  }) {
    if ((s['preview'] == true) == value) return;
    s['preview'] = value;
    _cancel(s);
    db.execute('DELETE FROM pending');
    if (db.updatedRows > 0) markDbMutated();
    _existingReports(s)?.clear();
    s['nextCheck'] = s['retryAt'] as int? ?? 0;
  }

  static void _applySetFrequency(
    Map<String, dynamic> s, {
    required MetaverseUpdateFrequency value,
    required int nowMs,
  }) {
    if (_frequency(s) == value) return;
    s['frequency'] = value.name;
    _cancel(s);
    final next = (s['lastCheck'] as int? ?? nowMs) + value.interval.inMilliseconds;
    final retry = s['retryAt'] as int? ?? 0;
    s['nextCheck'] = next > retry ? next : retry;
  }

  static void _applySetAllowed(
    Database db,
    Map<String, dynamic> s, {
    required String pluginId,
    required String key,
    required bool allowed,
    required void Function() markDbMutated,
  }) {
    final excluded = Set<String>.from(s['excluded'] as List? ?? const []);
    final alreadyAllowed = !excluded.contains(key);
    if (alreadyAllowed == allowed) return;
    if (allowed) {
      excluded.remove(key);
    } else {
      excluded.add(key);
    }
    s['excluded'] = excluded.toList();
    _cancel(s);
    if (!allowed) {
      db.execute('DELETE FROM pending WHERE id = ?', [pluginId]);
      if (db.updatedRows > 0) markDbMutated();
      _existingReports(s)?.remove(pluginId);
    }
  }

  static void _applyReconcile(
    Database db,
    Map<String, dynamic> s, {
    required List<Map<String, String>> installed,
    required void Function() markDbMutated,
  }) {
    final plugins = {for (final plugin in installed) plugin['id']!: plugin};
    final reports = _existingReports(s);
    for (final row in db.select('SELECT id, base FROM pending')) {
      final id = row['id'] as String;
      final plugin = plugins[id];
      if (plugin == null || plugin['base'] != row['base']) {
        db.execute('DELETE FROM pending WHERE id = ?', [id]);
        if (db.updatedRows > 0) markDbMutated();
        reports?.remove(id);
      }
    }
    reports?.removeWhere(
      (id, report) =>
          plugins[id] == null || plugins[id]!['source'] != report['source'],
    );
    final valid = {for (final plugin in installed) plugin['key']!};
    final rejected = s['rejected'] as Map?;
    if (rejected != null) {
      rejected.removeWhere((key, _) => !valid.contains(key));
    }
    final previousExcluded = s['excluded'] as List?;
    if (previousExcluded != null) {
      final filtered = previousExcluded.where(valid.contains).toList();
      if (!const ListEquality<Object?>().equals(previousExcluded, filtered)) {
        s['excluded'] = filtered;
      }
    }
  }

  static bool _needsReconcile(
    Database db,
    Map<String, dynamic> s, {
    required List<Map<String, String>> installed,
  }) {
    final plugins = {for (final plugin in installed) plugin['id']!: plugin};
    for (final row in db.select('SELECT id, base FROM pending')) {
      final id = row['id'] as String;
      final plugin = plugins[id];
      if (plugin == null || plugin['base'] != row['base']) {
        return true;
      }
    }
    final reports = _existingReports(s);
    if (reports != null) {
      for (final entry in reports.entries) {
        final plugin = plugins[entry.key];
        final report = entry.value;
        if (plugin == null ||
            report is! Map ||
            plugin['source'] != report['source']) {
          return true;
        }
      }
    }
    final valid = {for (final plugin in installed) plugin['key']!};
    final rejected = s['rejected'] as Map?;
    if (rejected != null) {
      for (final key in rejected.keys) {
        if (!valid.contains(key)) return true;
      }
    }
    final previousExcluded = s['excluded'] as List?;
    if (previousExcluded != null) {
      for (final key in previousExcluded) {
        if (!valid.contains(key)) return true;
      }
    }
    return false;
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

class _UpdateStoreIsolateWorker {
  _UpdateStoreIsolateWorker._(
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
  final void Function(_UpdateStoreIsolateWorker worker) _onFatalExit;
  final Map<int, Completer<Map<String, Object?>>> _pending = {};
  int _nextId = 0;
  bool _closed = false;
  bool _portsClosed = false;
  Completer<void>? _closeAck;
  Future<void>? _closeFuture;

  bool get isClosed => _closed;
  Future<void> get exitFuture => _exitCompleter.future;

  static Future<_UpdateStoreIsolateWorker> start(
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
    required void Function(_UpdateStoreIsolateWorker worker) onFatalExit,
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
    // 从 Isolate.spawn 起保留单一持久 errorPort / exitPort / exitCompleter，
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
    _UpdateStoreIsolateWorker? attachedWorker;
    ReceivePort? responsePort;
    Object? earlyError;

    late final StreamSubscription<Object?> handshakeSub;
    handshakeSub = handshake.listen((Object? message) {
      if (message is SendPort && !handshakeCompleter.isCompleted) {
        handshakeCompleter.complete(message);
      }
    });

    errorPort.listen((Object? error) {
      final err = StateError('MetaverseUpdateStore worker error: $error');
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
          earlyError ??
              StateError('MetaverseUpdateStore worker exited during start'),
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
        _updateStoreIsolateEntry,
        [handshake.sendPort, dbPath, failAfterOpen],
        errorsAreFatal: true,
        onError: errorPort.sendPort,
        onExit: exitPort.sendPort,
        debugName: 'metaverse_update_store',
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
            StateError('MetaverseUpdateStore worker exited during start');
      }

      responsePort = createPort();
      final worker = _UpdateStoreIsolateWorker._(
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
        StateError('MetaverseUpdateStore worker is closed'),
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

  /// onError 仅立即报错全部在途请求并摘除活跃槽位，绝不提前关闭 exitPort。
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
    _failPending(StateError('MetaverseUpdateStore worker exited'));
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
        _failPending(StateError('MetaverseUpdateStore worker closed'));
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
    final errorMessage = message['errorMessage'] as String?;
    if (errorMessage != null) {
      final stackText = message['stack'] as String?;
      final stack = stackText == null
          ? StackTrace.current
          : StackTrace.fromString(stackText);
      completer.completeError(StateError(errorMessage), stack);
      return;
    }
    completer.complete({
      'result': message['result'],
      'committed': message['committed'] == true,
      'skippedWrite': message['skippedWrite'] == true,
    });
  }
}

void _updateStoreIsolateEntry(List<Object?> init) {
  final bootstrapPort = init[0]! as SendPort;
  final dbPath = init[1]! as String;
  final failAfterOpen = init.length > 2 && init[2] == true;

  final commandPort = ReceivePort();
  bootstrapPort.send(commandPort.sendPort);

  SendPort? replyPort;
  Database? db;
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
        'CREATE TABLE IF NOT EXISTS settings (id INTEGER PRIMARY KEY, value TEXT NOT NULL)',
      );
      opened.execute(
        'CREATE TABLE IF NOT EXISTS pending (id TEXT PRIMARY KEY, base TEXT NOT NULL, digest TEXT NOT NULL, body BLOB NOT NULL)',
      );
      if (failAfterOpen) {
        throw StateError('injected_update_store_init_failure');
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
    Object? Function(
      Database conn,
      Map<String, dynamic> state,
      void Function() markDbMutated,
    )
    action, {
    bool readOnly = false,
    Object? missingDbResult,
  }) {
    if (readOnly && db == null && !File(dbPath).existsSync()) {
      return {
        'result': missingDbResult ?? <String, dynamic>{},
        'committed': false,
        'skippedWrite': false,
      };
    }
    final conn = openDb();
    conn.execute(readOnly ? 'BEGIN' : 'BEGIN IMMEDIATE');
    try {
      final rows = conn.select('SELECT value FROM settings WHERE id = 1');
      final previousRaw = rows.isEmpty ? null : rows.single['value'] as String;
      final state = previousRaw == null
          ? <String, dynamic>{}
          : jsonDecode(previousRaw) as Map<String, dynamic>;
      var dbMutated = false;
      final result = action(conn, state, () => dbMutated = true);
      if (readOnly) {
        conn.execute('COMMIT');
        return {'result': result, 'committed': false, 'skippedWrite': false};
      }
      final nextRaw = jsonEncode(state);
      final stateChanged = previousRaw == null
          ? state.isNotEmpty
          : nextRaw != previousRaw;
      if (!stateChanged && !dbMutated) {
        conn.execute('ROLLBACK');
        return {'result': result, 'committed': false, 'skippedWrite': true};
      }
      if (stateChanged) {
        conn.execute('INSERT OR REPLACE INTO settings VALUES (1, ?)', [
          nextRaw,
        ]);
      }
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
      Timer.run(() => throw StateError('injected_update_worker_crash'));
      return;
    }

    final id = raw['id'] as int;
    final args = (raw['args'] as Map?)?.cast<String, Object?>() ?? const {};
    final nowMs = args['now'] as int? ?? DateTime.now().millisecondsSinceEpoch;
    try {
      late final Map<String, Object?> outcome;
      switch (op) {
        case 'snapshot':
          outcome = runTx((conn, s, _) => s, readOnly: true);
        case 'setPreview':
          outcome = runTx((conn, s, markMutated) {
            MetaverseUpdateStore._applySetPreview(
              conn,
              s,
              value: args['value'] as bool,
              markDbMutated: markMutated,
            );
            return null;
          });
        case 'setFrequency':
          final freqName = args['frequency'] as String;
          final freq =
              MetaverseUpdateFrequency.values
                  .where((v) => v.name == freqName)
                  .firstOrNull ??
              MetaverseUpdateFrequency.daily;
          outcome = runTx((conn, s, _) {
            MetaverseUpdateStore._applySetFrequency(
              s,
              value: freq,
              nowMs: nowMs,
            );
            return null;
          });
        case 'setAllowed':
          outcome = runTx((conn, s, markMutated) {
            MetaverseUpdateStore._applySetAllowed(
              conn,
              s,
              pluginId: args['id'] as String,
              key: args['key'] as String,
              allowed: args['allowed'] as bool,
              markDbMutated: markMutated,
            );
            return null;
          });
        case 'checkReconcileNeeded':
          final installed = (args['installed'] as List? ?? const [])
              .map((e) => (e as Map).cast<String, String>())
              .toList();
          outcome = runTx(
            (conn, s, _) => MetaverseUpdateStore._needsReconcile(
              conn,
              s,
              installed: installed,
            ),
            readOnly: true,
            missingDbResult: false,
          );
        case 'takeEvents':
          outcome = runTx(
            (conn, s, _) => MetaverseUpdateStore._takeEventsState(s),
          );
        default:
          throw StateError('Unknown update store op: $op');
      }
      replyPort?.send({'id': id, ...outcome});
    } catch (error, stack) {
      replyPort?.send({
        'id': id,
        'errorMessage': error.toString(),
        'stack': stack.toString(),
      });
    }
  });
}
