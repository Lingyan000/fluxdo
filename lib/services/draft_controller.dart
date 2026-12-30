import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../models/draft.dart';
import 'connectivity_service.dart';
import 'discourse/discourse_service.dart';
import 'local_draft_store.dart';

enum DraftSaveStatus { idle, pending, saving, saved, local, conflict, error }

/// 沿用官方在线保存的 2 秒防抖、15 秒最长等待和串行请求。
/// 本地快照独立更新，页面销毁不会中止已交给保存队列的任务。
class DraftController {
  DraftController({
    required this.draftKey,
    DiscourseService? service,
    LocalDraftStore? localStore,
    Future<String?> Function()? accountIdResolver,
    Stream<bool>? connectionStream,
    bool Function()? isConnected,
    this.onRemoteDraftChanged,
    this.currentEditorData,
    this.canAdoptRemote,
  }) : _service = service ?? DiscourseService(),
       _localStore = localStore ?? LocalDraftStore(),
       _accountIdResolver =
           accountIdResolver ??
           (() => (service ?? DiscourseService()).getUsername()),
       _isConnected = isConnected ?? (() => ConnectivityService().isConnected) {
    _connection = (connectionStream ?? ConnectivityService().connectionStream)
        .listen((connected) {
          if (connected) retryPending();
        });
  }

  final String draftKey;
  final DiscourseService _service;
  final LocalDraftStore _localStore;
  final Future<String?> Function() _accountIdResolver;
  final bool Function() _isConnected;
  final ValueChanged<DraftData>? onRemoteDraftChanged;
  final DraftData? Function()? currentEditorData;
  final bool Function()? canAdoptRemote;
  StreamSubscription<bool>? _connection;
  Future<String?>? _accountIdFuture;
  static const _debounceDelay = Duration(seconds: 2);
  static const _maxWait = Duration(seconds: 15);
  final _openedAt = DateTime.now();
  final _statusNotifier = ValueNotifier<DraftSaveStatus>(DraftSaveStatus.idle);
  DraftSaveStatus _primaryStatus = DraftSaveStatus.idle;
  DraftSaveStatus? _checkpointStatus;
  ValueNotifier<DraftSaveStatus> get statusNotifier => _statusNotifier;
  DraftSaveStatus get status => _statusNotifier.value;
  int _sequence = 0;
  int _confirmedSequence = 0;
  int _sequenceEpoch = 0;
  int get sequence => _sequence;
  bool _disposed = false;
  bool _disabled = false;
  bool _conflict = false;
  bool get hasConflict => _conflict;
  bool _needsRemoteCheck = true;
  bool _pendingDelete = false;
  bool _explicitDelete = false;
  bool _requested = false;
  bool _forceNext = false;
  bool _deleting = false;
  bool _loading = false;
  bool _refreshRequested = false;
  bool _reloadRequested = false;
  int _revision = 0;
  DraftData? _latestData;
  Draft? get currentDraft => _latestData?.hasContent == true
      ? Draft(draftKey: draftKey, data: _latestData!, sequence: _sequence)
      : null;
  String? _lastSavedFingerprint;
  String? _lastAttemptFingerprint;
  String? _localFingerprint;
  Timer? _debounceTimer;
  Timer? _maxWaitTimer;
  Future<void>? _saveFuture;
  Future<void>? _remoteCheck;
  Future<void> _localTail = Future.value();
  ({String key, DraftData data})? _checkpoint;
  ({String key, DraftData data})? _writtenCheckpoint;
  String? get checkpointKey => _checkpoint?.key;

  /// 核对旧稿期间先在本机另存一份，不改变原稿的序号、指纹或上传队列。
  /// 复用本控制器的账号和本地队列，关闭页面后仍能写完最后一次输入。
  Future<void> checkpointTopic(DraftData data) {
    if (_disabled || _disposed || kIsWeb) return Future.value();
    if (!data.hasContent) return clearCheckpoint();
    final previous = _checkpoint;
    if (previous?.data.contentFingerprint == data.contentFingerprint &&
        _checkpointStatus != DraftSaveStatus.error) {
      return _localTail;
    }
    final checkpoint = (
      key:
          previous?.key ??
          '${Draft.newTopicKey}_${DateTime.now().microsecondsSinceEpoch}',
      data: data.copyWith(tags: data.tags?.toList(growable: false)),
    );
    _checkpoint = checkpoint;
    return _enqueueLocal(() async {
      if (_checkpoint != checkpoint) return;
      var saved = false;
      try {
        final account = await _resolveAccountId();
        if (account == null) return;
        await _localStore.write(
          accountId: account,
          draftKey: checkpoint.key,
          data: checkpoint.data,
          sequence: 0,
        );
        _writtenCheckpoint = checkpoint;
        saved = true;
      } finally {
        if (_checkpoint == checkpoint) {
          _checkpointStatus = saved
              ? DraftSaveStatus.local
              : DraftSaveStatus.error;
          _publishStatus();
        }
      }
    });
  }

  /// 手动恢复旧稿时，新输入成为独立的本机草稿。后续编辑或提交旧稿
  /// 都不能再清理它。写入失败或等待期间继续输入时，留在当前编辑器。
  Future<bool> retainCheckpoint() async {
    final checkpoint = _checkpoint;
    if (checkpoint == null) return true;
    await _localTail;
    if (_disposed ||
        _disabled ||
        _checkpoint != checkpoint ||
        _writtenCheckpoint != checkpoint) {
      return false;
    }
    if (checkpoint.data.contentFingerprint == _latestData?.contentFingerprint) {
      await clearCheckpoint();
      return true;
    }
    _checkpoint = null;
    _writtenCheckpoint = null;
    _checkpointStatus = null;
    _publishStatus();
    return true;
  }

  /// 只清理本编辑器写入的版本，不能删掉已经从草稿箱打开并更新的内容。
  Future<void> clearCheckpoint() {
    if (_checkpoint == null) return _localTail;
    _checkpoint = null;
    return _enqueueLocal(_removeWrittenCheckpoint);
  }

  // 末次输入可能还在排队就已清空，按真正落盘的快照清理。
  Future<void> _removeWrittenCheckpoint() async {
    _checkpointStatus = null;
    _publishStatus();
    final written = _writtenCheckpoint;
    _writtenCheckpoint = null;
    if (written == null) return;
    final account = await _resolveAccountId();
    if (account == null) return;
    await _localStore.deleteIfMatches(
      accountId: account,
      draftKey: written.key,
      data: written.data,
    );
  }

  void _setStatus(DraftSaveStatus value) {
    if (value == DraftSaveStatus.conflict) _cancelTimers();
    if (!_disposed && (!_disabled || value == DraftSaveStatus.idle)) {
      _primaryStatus = value;
      _publishStatus();
    }
  }

  // 旧稿的云端回执不代表用户刚写的新内容已同步。冲突提示仍需优先展示。
  void _publishStatus() {
    if (_disposed) return;
    _statusNotifier.value =
        _disabled || _primaryStatus == DraftSaveStatus.conflict
        ? _primaryStatus
        : _checkpointStatus ?? _primaryStatus;
  }

  bool get _dirty =>
      _pendingDelete ||
      (_latestData?.hasContent == true &&
          _latestData!.contentFingerprint != _lastSavedFingerprint);

  DraftSaveStatus get _unsyncedStatus =>
      _localFingerprint == _latestData?.contentFingerprint
      ? DraftSaveStatus.local
      : DraftSaveStatus.error;

  void _cancelTimers() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _maxWaitTimer?.cancel();
    _maxWaitTimer = null;
  }

  /// 在线时先核对云端；离线或请求失败时恢复本地未上传内容及缓存。
  Future<Draft?> loadDraft({
    Future<Draft?>? preloadedDraftFuture,
    // 交接前最后一次尝试保存的正文。本地快照不可用时也能认出自己的云端回写。
    DraftData? previousAttempt,
    // 本地序号和指纹就绪后可接收交接期间的输入，云端核对仍能识别其他设备的修改。
    VoidCallback? onLocalReady,
  }) async {
    // 尽早接住预加载请求的异常，避免读取本地期间形成未处理 Future。
    var preloadFailed = false;
    final remote = preloadedDraftFuture?.then<Draft?>(
      (value) => value,
      onError: (Object error) {
        preloadFailed = true;
        return null;
      },
    );
    _loading = true;
    if (previousAttempt != null) {
      _lastAttemptFingerprint = previousAttempt.contentFingerprint;
    }
    final revision = _revision;
    try {
      final local = await _readLocalDraft();
      if (_disposed) return null;
      if (local != null && revision == _revision) {
        _latestData = local.data;
        _localFingerprint = local.data.contentFingerprint;
        _sequence = _confirmedSequence = local.sequence;
        _lastSavedFingerprint = local.synced
            ? _localFingerprint
            : local.baseFingerprint;
        _pendingDelete = !local.data.hasContent;
        _setStatus(
          local.synced ? DraftSaveStatus.saved : DraftSaveStatus.local,
        );
      }
      onLocalReady?.call();
      if (_isConnected()) {
        _remoteCheck = _checkRemote(
          preloaded: remote,
          preloadFailed: () => preloadFailed,
        );
        await _remoteCheck;
      }
      if (!_disposed &&
          !_disabled &&
          !_conflict &&
          !_needsRemoteCheck &&
          _dirty) {
        unawaited(_requestSave());
      }
      return currentDraft;
    } finally {
      _loading = false;
    }
  }

  Future<LocalDraftEntry?> _readLocalDraft() async {
    if (kIsWeb) return null;
    try {
      final account = await _resolveAccountId();
      if (account == null) return null;
      return await _localStore.read(account, draftKey);
    } catch (e) {
      debugPrint('[DraftController] load local draft failed: $e');
      return null;
    }
  }

  bool _accept(DraftData data) {
    if (_latestData?.contentFingerprint == data.contentFingerprint) {
      if (_checkpoint != null && _localFingerprint == data.contentFingerprint) {
        unawaited(clearCheckpoint());
      }
      return false;
    }
    final hadContent = _latestData?.hasContent == true;
    _explicitDelete = false;
    _latestData = data.copyWith(
      tags: data.tags == null ? null : List.unmodifiable(data.tags!),
      recipients: data.recipients == null
          ? null
          : List.unmodifiable(data.recipients!),
    );
    _revision++;
    _pendingDelete =
        !data.hasContent &&
        (hadContent || _lastSavedFingerprint != null || _pendingDelete);
    if (data.hasContent || _pendingDelete) unawaited(_persistLatest());
    return true;
  }

  void scheduleSave(DraftData data) {
    if (_disposed || _disabled || !_accept(data)) return;
    if (_conflict) {
      _setStatus(DraftSaveStatus.conflict);
      return;
    }
    if (!_dirty) {
      _cancelTimers();
      _requested =
          _saveFuture != null &&
          (_deleting || _lastAttemptFingerprint != data.contentFingerprint);
      _setStatus(
        data.hasContent ? DraftSaveStatus.saved : DraftSaveStatus.idle,
      );
      return;
    }
    _setStatus(
      !data.hasContent
          ? DraftSaveStatus.idle
          : _isConnected()
          ? DraftSaveStatus.pending
          : _unsyncedStatus,
    );
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounceDelay, () => unawaited(_requestSave()));
    _maxWaitTimer ??= Timer(_maxWait, () => unawaited(_requestSave()));
  }

  Future<void> saveNow(DraftData data, {bool forceSave = false}) {
    if (_disposed || _disabled) return Future.value();
    _accept(data);
    _forceNext |= forceSave;
    if (forceSave && !data.hasContent) _pendingDelete = true;
    return _requestSave();
  }

  /// 恢复网络/回到前台时，即使本机没有修改也核对其他设备的最新版本。
  Future<void> retryPending() {
    if (_disposed || _disabled) return Future.value();
    _refreshRequested = true;
    return _requestSave();
  }

  /// 用户明确选择使用云端版本；与保存串行，失败时保留本地内容。
  Future<bool> reloadFromRemote() async {
    if (_disposed || _disabled) return false;
    _reloadRequested = true;
    _needsRemoteCheck = true;
    _forceNext = false;
    await _requestSave();
    return !_needsRemoteCheck && !_conflict && !_dirty;
  }

  Future<void> _requestSave() {
    _cancelTimers();
    if (_disabled && !_pendingDelete) return Future.value();
    _requested = true;
    if (_saveFuture != null) return _saveFuture!;
    // 在任何 await 之前占用队列，连同本地写入一起串行化。
    final done = Completer<void>();
    _saveFuture = done.future;
    unawaited(() async {
      var rebases = 0;
      try {
        while (_requested && (!_disabled || _pendingDelete)) {
          _requested = false;
          await _remoteCheck;
          if (!await _accountMatches()) {
            _setStatus(_unsyncedStatus);
            break;
          }
          if (_reloadRequested) {
            _reloadRequested = false;
            if (_isConnected()) {
              await _checkRemote(replaceLocal: true);
            } else {
              _needsRemoteCheck = true;
              _setStatus(_unsyncedStatus);
            }
            break;
          }
          if (_refreshRequested) {
            _refreshRequested = false;
            _needsRemoteCheck = true;
          }
          if (_needsRemoteCheck && _isConnected() && !_forceNext) {
            await _checkRemote();
          }
          await _localTail;
          if ((!_dirty && !_forceNext) || (_disabled && !_pendingDelete)) {
            continue;
          }
          if (_conflict && !_forceNext) {
            _setStatus(DraftSaveStatus.conflict);
            break;
          }
          if (!_isConnected() || (_needsRemoteCheck && !_forceNext)) {
            _setStatus(_unsyncedStatus);
            break;
          }
          final data = _latestData!;
          final revision = _revision;
          if (_pendingDelete) {
            if (!await _deleteRemote(revision)) break;
            continue;
          }
          final force = _forceNext;
          _forceNext = false;
          final sentSequence = _sequence;
          final epoch = _sequenceEpoch;
          _sequence = sentSequence + 1;
          _lastAttemptFingerprint = data.contentFingerprint;
          _setStatus(DraftSaveStatus.saving);
          try {
            final next = await _service.saveDraft(
              draftKey: draftKey,
              sequence: sentSequence,
              data: data.copyWith(
                composerTime: DateTime.now()
                    .difference(_openedAt)
                    .inMilliseconds,
              ),
              forceSave: force,
            );
            _sequence = epoch == _sequenceEpoch
                ? next
                : math.max(next, _sequence);
            _confirmedSequence = _sequence;
            _lastSavedFingerprint = data.contentFingerprint;
            _conflict = false;
            _needsRemoteCheck = false;
            await _persistLatest(confirmOnly: true);
            if (!_disabled) {
              _setStatus(
                _latestData?.hasContent != true
                    ? DraftSaveStatus.idle
                    : _dirty
                    ? DraftSaveStatus.pending
                    : DraftSaveStatus.saved,
              );
            }
          } on DraftSequenceConflictException {
            if (epoch == _sequenceEpoch) _sequence = sentSequence;
            _conflict = true;
            _needsRemoteCheck = true;
            await _checkRemote();
            if (!_dirty && !_conflict) continue;
            if (!_conflict &&
                !_needsRemoteCheck &&
                _sequence != sentSequence &&
                rebases++ == 0) {
              _requested = true;
              continue;
            }
            _conflict = true;
            _setStatus(DraftSaveStatus.conflict);
            if (_requested) continue;
            break;
          } catch (e) {
            if (epoch == _sequenceEpoch) _sequence = sentSequence;
            _needsRemoteCheck = true;
            debugPrint('[DraftController] save failed: $e');
            _setStatus(_unsyncedStatus);
            if (_requested) continue;
            break;
          }
        }
      } catch (e, stack) {
        debugPrint('[DraftController] save queue failed: $e\n$stack');
        _setStatus(_unsyncedStatus);
      } finally {
        _saveFuture = null;
        done.complete();
      }
    }());
    return done.future;
  }

  Future<void> _checkRemote({
    Future<Draft?>? preloaded,
    bool Function()? preloadFailed,
    bool replaceLocal = false,
  }) async {
    final epoch = _sequenceEpoch;
    final revision = _revision;
    try {
      if (!await _accountMatches()) return;
      final remote = await (preloaded ?? _service.getDraft(draftKey));
      if (epoch != _sequenceEpoch || !await _accountMatches()) return;
      if (preloadFailed?.call() == true) {
        _needsRemoteCheck = true;
        _setStatus(_unsyncedStatus);
        return;
      }
      // 富文本镜像有防抖；远端返回时再收一次当前正文，不能漏掉等待期间的输入。
      // 舍弃后编辑器仍保留旧正文，不能用它覆盖已排队的删除意图。
      // 严格区分未传 currentEditorData（视为就绪）与回调返回 null（编辑器未就绪）。
      var editorReady = true;
      if (!_loading && !_disposed && !_disabled && !_explicitDelete) {
        final reader = currentEditorData;
        if (reader != null) {
          final current = reader();
          if (current != null) {
            _accept(current);
          } else {
            editorReady = false;
          }
        }
      }
      final adoptAllowed = editorReady && (canAdoptRemote?.call() ?? true);
      if (replaceLocal && revision != _revision) {
        _conflict = true;
        _needsRemoteCheck = true;
        _setStatus(DraftSaveStatus.conflict);
        return;
      }
      final latest = _latestData;
      if (!replaceLocal &&
          !_loading &&
          !_disposed &&
          !_disabled &&
          (!editorReady || (!_dirty && !adoptAllowed))) {
        _needsRemoteCheck = true;
        if (remote != null) {
          final fingerprint = remote.data.contentFingerprint;
          final acknowledged =
              fingerprint == latest?.contentFingerprint ||
              fingerprint == _lastSavedFingerprint ||
              fingerprint == _lastAttemptFingerprint;
          if (!acknowledged) {
            _conflict = true;
            _setStatus(DraftSaveStatus.conflict);
          }
        } else if (_lastSavedFingerprint != null && !_pendingDelete) {
          _conflict = true;
          _setStatus(DraftSaveStatus.conflict);
        }
        return;
      }
      if (replaceLocal || (!_dirty && !_disabled && !_disposed)) {
        await _adoptRemote(remote);
        return;
      }
      if (remote != null) {
        final fingerprint = remote.data.contentFingerprint;
        final acknowledged =
            fingerprint == latest?.contentFingerprint ||
            fingerprint == _lastSavedFingerprint ||
            fingerprint == _lastAttemptFingerprint;
        if (!acknowledged) {
          _conflict = true;
          _needsRemoteCheck = true;
          _setStatus(DraftSaveStatus.conflict);
          return;
        }
        _sequence = _confirmedSequence = remote.sequence;
        _sequenceEpoch++;
        _lastSavedFingerprint = fingerprint;
        _conflict = false;
        await _persistLatest(confirmOnly: true);
        if (!_dirty && !_disabled) _setStatus(DraftSaveStatus.saved);
      } else if (_lastSavedFingerprint != null && !_pendingDelete) {
        // 其他设备已发送或删除草稿，本机未上传修改不能自动复活它。
        _conflict = true;
        _needsRemoteCheck = true;
        _setStatus(DraftSaveStatus.conflict);
        return;
      } else {
        _conflict = false;
      }
      _needsRemoteCheck = false;
    } catch (e) {
      _needsRemoteCheck = true;
      debugPrint('[DraftController] check remote draft failed: $e');
      _setStatus(_conflict ? DraftSaveStatus.conflict : _unsyncedStatus);
    }
  }

  Future<void> _adoptRemote(Draft? remote) async {
    final previous = _latestData;
    final data = remote?.data ?? const DraftData();
    // 空编辑器的 action/category 等元数据不代表远端正文发生变化。
    // 原生选图器返回触发刷新时，空 -> 空不能重建宿主，丢掉待确认的上传。
    final changed =
        (previous?.hasContent == true || data.hasContent) &&
        previous?.contentFingerprint != data.contentFingerprint;
    _latestData = data;
    _revision++;
    final revision = _revision;
    _sequenceEpoch++;
    if (remote != null) _sequence = _confirmedSequence = remote.sequence;
    _lastSavedFingerprint = remote?.data.contentFingerprint;
    _lastAttemptFingerprint = null;
    _pendingDelete = false;
    _explicitDelete = false;
    _conflict = false;
    _needsRemoteCheck = false;
    if (changed && !_loading && !_disposed && !_disabled) {
      onRemoteDraftChanged?.call(data);
    }
    if (remote != null) {
      await _persistLatest(
        confirmOnly: true,
        replacingFingerprint: previous?.contentFingerprint,
      );
    } else if (previous != null) {
      await _enqueueLocal(() async {
        final account = await _resolveAccountId();
        if (account != null) {
          await _localStore.deleteIfMatches(
            accountId: account,
            draftKey: draftKey,
            data: previous,
          );
        }
      });
      if (_revision == revision) _localFingerprint = null;
    }
    if (!_dirty) {
      _setStatus(
        data.hasContent ? DraftSaveStatus.saved : DraftSaveStatus.idle,
      );
    }
  }

  Future<void> deleteDraft() {
    _cancelTimers();
    _explicitDelete = true;
    _latestData = const DraftData();
    _revision++;
    _pendingDelete = true;
    _conflict = false;
    unawaited(_persistLatest());
    return _requestSave();
  }

  Future<bool> _deleteRemote(int revision) async {
    _deleting = true;
    try {
      final remote = await _service.getDraft(draftKey);
      if (_revision != revision) return true;
      if (remote != null) {
        final fingerprint = remote.data.contentFingerprint;
        if (!_forceNext &&
            remote.sequence != _confirmedSequence &&
            fingerprint != _lastSavedFingerprint &&
            fingerprint != _lastAttemptFingerprint) {
          _conflict = true;
          _setStatus(DraftSaveStatus.conflict);
          return false;
        }
        _sequence = _confirmedSequence = remote.sequence;
      }
      _forceNext = false;
      await _service.deleteDraft(draftKey, sequence: _sequence);
      _lastSavedFingerprint = null;
      if (_revision == revision && _pendingDelete) {
        await _enqueueLocal(() async {
          final account = await _resolveAccountId();
          if (account != null) await _localStore.delete(account, draftKey);
        });
        _pendingDelete = false;
        _localFingerprint = null;
        _lastSavedFingerprint = null;
        _setStatus(DraftSaveStatus.idle);
      }
      return true;
    } catch (e) {
      debugPrint('[DraftController] delete failed: $e');
      _setStatus(DraftSaveStatus.error);
      return false;
    } finally {
      _deleting = false;
    }
  }

  Future<void> _persistLatest({
    bool confirmOnly = false,
    String? replacingFingerprint,
  }) {
    if (kIsWeb || _latestData == null) return Future.value();
    final data = _latestData!;
    final revision = _revision;
    final sequence = _confirmedSequence;
    final checkpoint = _checkpoint;
    final synced =
        !_pendingDelete && data.contentFingerprint == _lastSavedFingerprint;
    final base = _lastSavedFingerprint;
    return _enqueueLocal(() async {
      final account = await _resolveAccountId();
      if (account == null || revision != _revision) return;
      if (confirmOnly) {
        final recorded = await _localStore.recordSync(
          accountId: account,
          draftKey: draftKey,
          data: data,
          sequence: sequence,
          synced: synced,
          baseFingerprint: base,
          expectedFingerprint: replacingFingerprint,
        );
        if (!recorded) return;
      } else {
        await _localStore.write(
          accountId: account,
          draftKey: draftKey,
          data: data,
          sequence: sequence,
          synced: synced,
          baseFingerprint: base,
        );
        // 普通保存接管后再清理临时稿。云端回执和旧稿缓存不能触发清理。
        if (checkpoint != null &&
            checkpoint == _checkpoint &&
            revision == _revision) {
          _checkpoint = null;
          await _removeWrittenCheckpoint();
        }
      }
      if (revision == _revision) {
        _localFingerprint = data.contentFingerprint;
        if (!_isConnected() && _dirty && !_conflict) {
          _setStatus(DraftSaveStatus.local);
        }
      }
    });
  }

  Future<void> _enqueueLocal(Future<void> Function() operation) {
    final previous = _localTail;
    return _localTail = () async {
      await previous;
      try {
        await operation();
      } catch (e) {
        debugPrint('[DraftController] local draft operation failed: $e');
      }
    }();
  }

  Future<String?> _resolveAccountId() async {
    final account = await (_accountIdFuture ??= _accountIdResolver());
    return account == null || account.isEmpty ? null : account;
  }

  Future<bool> _accountMatches() async =>
      await _resolveAccountId() == await _accountIdResolver();

  void disable() {
    _disabled = true;
    _cancelTimers();
    _requested = false;
    _setStatus(DraftSaveStatus.idle);
  }

  void enable() {
    _disabled = false;
    _publishStatus();
    if (_dirty && !_disposed) {
      _debounceTimer = Timer(_debounceDelay, () => unawaited(retryPending()));
    }
  }

  void syncSequence(int sequence) {
    _sequenceEpoch++;
    _sequence = _confirmedSequence = sequence;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelTimers();
    unawaited(_connection?.cancel());
    // 队列继续完成已经接收的最后快照，只停止界面通知和新调度。
    _statusNotifier.dispose();
  }
}
