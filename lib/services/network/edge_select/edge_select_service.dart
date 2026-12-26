import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../log/log_writer.dart';
import '../../network_logger.dart';
import '../core/net_core_bindings.dart';
import '../core/net_core_service.dart';
import 'edge_select_models.dart';
import 'edge_select_preferences.dart';

/// Cloudflare 节点优选服务：管理用户偏好持久化、核心配置同步与前台状态轮询。
class EdgeSelectService {
  EdgeSelectService._()
    : _coreService = NetCoreService.instance,
      _pollInterval = EdgeSelectConstants.pollInterval,
      _fastPollInterval = EdgeSelectConstants.fastPollInterval;

  @visibleForTesting
  EdgeSelectService.forTesting({
    required this._coreService,
    Duration pollInterval = EdgeSelectConstants.pollInterval,
    Duration? fastPollInterval,
  }) : _pollInterval = pollInterval,
       _fastPollInterval =
           fastPollInterval ??
           (pollInterval < EdgeSelectConstants.fastPollInterval
               ? pollInterval
               : EdgeSelectConstants.fastPollInterval);

  static final EdgeSelectService instance = EdgeSelectService._();

  final NetCoreService _coreService;
  final Duration _pollInterval;
  final Duration _fastPollInterval;

  final ValueNotifier<EdgeSelectSettings> settingsNotifier = ValueNotifier(
    const EdgeSelectSettings(),
  );

  final ValueNotifier<EdgeSelectStatus?> statusNotifier = ValueNotifier(null);

  /// 最近一次开启或核心启动时的配置下发是否被网络核心拒绝。
  final ValueNotifier<bool> configSyncFailedNotifier = ValueNotifier(false);

  /// 存储失败与核心拒绝分别提示，避免误报设置已保存。
  final ValueNotifier<bool> configSaveFailedNotifier = ValueNotifier(false);

  EdgeSelectPreferences? _prefs;
  // 回滚也失败时，下一次保存必须重写这些键，不能只比较内存值。
  final _pendingWrites = <String>{};
  Object? _persistedState;
  String? _persistedStateCanonicalJson;
  Timer? _pollTimer;
  Duration? _activePollInterval;
  bool _fastPollPending = false;
  int _statusRevision = 0;
  bool _readingStatus = false;
  bool _isForeground = true;
  bool _listeningCore = false;
  bool _coreSyncPending = false;
  bool _disposed = false;

  EdgeSelectSettings get current => settingsNotifier.value;

  EdgeSelectStatus? get status => statusNotifier.value;

  /// 当前已保存（或尝试开启）的配置是否未被网络核心接受。
  bool get configSyncFailed => configSyncFailedNotifier.value;

  bool get configSaveFailed => configSaveFailedNotifier.value;

  /// 节点优选入口随网络核心一起加载。
  bool get isSupported => _coreService.isAvailable;

  bool get _canPushToCore => !_disposed && isSupported && _coreService.isRunning;

  /// 是否处于前台轮询状态（供测试验证退后台停止轮询）。
  @visibleForTesting
  bool get isPolling => _pollTimer != null && _pollTimer!.isActive;

  /// 当前激活的轮询间隔（未轮询时为 null，供测试验证快/慢轮询切换）。
  @visibleForTesting
  Duration? get currentPollInterval => _activePollInterval;

  /// 当前内存持有的待回传不透明 state（供测试校验）。
  @visibleForTesting
  Object? get persistedState => _persistedState;

  /// 从持久化存储加载配置与上次状态，并挂接网络核心启动/重建通知。
  Future<void> initialize(SharedPreferences prefs) async {
    if (_prefs != null || _disposed) return;
    _prefs = EdgeSelectPreferences(prefs);

    final settings = EdgeSelectPreferences.settingsFrom(prefs.get);
    _loadPersistedState(prefs.getString(EdgeSelectConstants.stateKey));
    settingsNotifier.value = settings;

    if (!_listeningCore) {
      _listeningCore = true;
      _coreService.coreStartedRevision.addListener(_handleCoreStarted);
    }

    // 核心若已完成启动（如延迟初始化场景），立即补推一次配置。
    if (_canPushToCore) {
      final pushed = _pushSettingsToCore(current);
      if (pushed) {
        configSyncFailedNotifier.value = false;
        if (settings.enabled) {
          await refreshStatus();
        }
        _syncPolling();
      } else {
        if (settings.enabled) {
          configSyncFailedNotifier.value = true;
        }
        _stopPolling();
      }
    }
  }

  /// 所有入口都在轮到自己时才读取 current，避免用旧配置覆盖刚保存的选项。
  Future<bool> setEnabled(bool enabled) => _serialized(() async {
    if (enabled && !isSupported) return false;
    final result = await _applySettings(
      current.copyWith(enabled: enabled),
      syncEnabled: true,
    );
    return result == EdgeSelectAtlasUrlResult.saved;
  });

  /// 首次开启只向核心下发一次包含所有来源的配置。
  Future<EdgeSelectAtlasUrlResult> enableWithSources({
    required bool atlasEnabled,
    required bool communityEnabled,
    String? rawAtlasUrl,
    bool updateAtlasUrl = false,
  }) => _serialized(() {
    if (!isSupported) return Future.value(EdgeSelectAtlasUrlResult.notReady);
    final next = current.copyWith(
      enabled: true,
      atlasEnabled: atlasEnabled,
      communityEnabled: communityEnabled,
    );
    return updateAtlasUrl
        ? _applyAtlasUrl(next, rawAtlasUrl)
        : _applySettings(next, syncEnabled: true);
  });

  Future<bool> setAtlasEnabled(bool enabled) => _serialized(
    () async =>
        await _applySettings(current.copyWith(atlasEnabled: enabled)) ==
        EdgeSelectAtlasUrlResult.saved,
  );

  Future<bool> setCommunityEnabled(bool enabled) => _serialized(
    () async =>
        await _applySettings(current.copyWith(communityEnabled: enabled)) ==
        EdgeSelectAtlasUrlResult.saved,
  );

  /// 只有用户清空地址或显式恢复默认时，才清除自定义地址。
  Future<EdgeSelectAtlasUrlResult> setAtlasRoutesUrl(String? rawUrl) =>
      _serialized(() => _applyAtlasUrl(current, rawUrl));

  Future<EdgeSelectAtlasUrlResult> resetAtlasRoutesUrl() =>
      setAtlasRoutesUrl(null);

  Future<EdgeSelectAtlasUrlResult> _applyAtlasUrl(
    EdgeSelectSettings settings,
    String? rawUrl,
  ) {
    final trimmed = rawUrl?.trim() ?? '';
    final url = EdgeSelectConstants.parseValidAtlasUrl(trimmed);
    if (trimmed.isNotEmpty && url == null) {
      return Future.value(EdgeSelectAtlasUrlResult.invalidUrl);
    }
    return _applySettings(
      settings.copyWith(
        customAtlasUrl: () =>
            url == EdgeSelectConstants.atlasRoutesUrl ? null : url,
      ),
    );
  }

  Future<EdgeSelectAtlasUrlResult> _applySettings(
    EdgeSelectSettings next, {
    bool syncEnabled = false,
  }) async {
    final prefs = _prefs;
    if (_disposed || prefs == null) return EdgeSelectAtlasUrlResult.notReady;
    final previous = current;
    if (next == previous &&
        !syncEnabled &&
        !configSyncFailed &&
        !configSaveFailed) {
      return EdgeSelectAtlasUrlResult.saved;
    }
    final push =
        _canPushToCore && (syncEnabled || previous.enabled || next.enabled);
    if (push && !_pushSettingsToCore(next)) {
      if (_pendingWrites.isEmpty) configSaveFailedNotifier.value = false;
      if (syncEnabled || previous.enabled != next.enabled) {
        configSyncFailedNotifier.value = true;
        _stopPolling();
      }
      return EdgeSelectAtlasUrlResult.coreRejected;
    }
    if (push) configSyncFailedNotifier.value = false;

    final before = EdgeSelectPreferences.valuesOf(previous);
    final updates = EdgeSelectPreferences.valuesOf(next)
      ..removeWhere(
        (key, value) => before[key] == value && !_pendingWrites.contains(key),
      );
    final undo = <String, Object?>{};
    for (final MapEntry(:key, :value) in updates.entries) {
      // SharedPreferences 会先修改缓存；返回 false 或抛错的那一项也需要恢复。
      undo[key] = _pendingWrites.contains(key) ? before[key] : prefs.read(key);
      if (!await prefs.write(key, value)) {
        if (prefs.read(key) == undo[key]) undo.remove(key);
        await _recoverSettings(prefs, previous, next, undo, pushed: push);
        return EdgeSelectAtlasUrlResult.saveFailed;
      }
    }

    _pendingWrites.clear();
    configSaveFailedNotifier.value = false;
    settingsNotifier.value = next;
    for (final MapEntry(:key, :value) in updates.entries) {
      if (before[key] != value) _logSettingChange(key, before[key], value);
    }
    if (previous == next && syncEnabled) {
      _syncPolling();
    } else if (!next.enabled) {
      _fastPollPending = false;
      _stopPolling();
      if (!push) {
        _invalidateStatusReads();
        statusNotifier.value = null;
      } else {
        await _readStatus(clearIfMissing: true);
      }
    } else if (push) {
      await refreshStatus();
      _armFastPolling();
    }
    return EdgeSelectAtlasUrlResult.saved;
  }

  /// 撤销本次已尝试的写入。用户刚停用或替换的默认来源不能因回滚重新启用。
  Future<void> _recoverSettings(
    EdgeSelectPreferences prefs,
    EdgeSelectSettings previous,
    EdgeSelectSettings next,
    Map<String, Object?> undo, {
    required bool pushed,
  }) async {
    var restored = previous;
    if (previous.enabled && !next.enabled) {
      restored = next;
      undo[EdgeSelectConstants.enabledKey] = false;
    } else if (previous.enabled &&
        previous.atlasEnabled &&
        previous.isUsingDefaultAtlasUrl &&
        (!next.atlasEnabled || !next.isUsingDefaultAtlasUrl)) {
      restored = previous.copyWith(atlasEnabled: false);
      undo[EdgeSelectConstants.atlasKey] = false;
    }

    // 先撤回已下发的配置，不让核心在等待多次慢写入期间继续使用它。
    if (pushed && _canPushToCore && restored != next) {
      configSyncFailedNotifier.value = !_pushSettingsToCore(restored);
    }
    for (final key in undo.keys.toList().reversed) {
      final value = undo[key];
      if (await prefs.write(key, value)) {
        _pendingWrites.remove(key);
      } else {
        _pendingWrites.add(key);
      }
    }
    // 如果连原设置也无法恢复，尽量关掉总开关，避免下次启动读到半套设置。
    if (_pendingWrites.isNotEmpty) {
      if (restored.enabled) {
        restored = restored.copyWith(enabled: false);
        if (pushed && _canPushToCore) {
          configSyncFailedNotifier.value = !_pushSettingsToCore(restored);
        }
      }
      if (!await prefs.write(EdgeSelectConstants.enabledKey, false)) {
        _pendingWrites.add(EdgeSelectConstants.enabledKey);
      } else {
        _pendingWrites.remove(EdgeSelectConstants.enabledKey);
      }
    }

    settingsNotifier.value = restored;
    configSaveFailedNotifier.value = true;
    NetworkLogger.log('[EdgeSelect] 节点优选设置保存失败', level: 'warning');
    _syncPolling();
    if (!restored.enabled || configSyncFailed) {
      _fastPollPending = false;
      statusNotifier.value = null;
    } else if (_canPushToCore) {
      await refreshStatus();
    }
  }

  /// 手动触发重新优选。
  Future<EdgeSelectReselectResult> reselect({String reason = 'manual'}) async {
    if (_disposed || !isSupported) {
      return EdgeSelectReselectResult.unsupported;
    }
    final code = _coreService.reselectEdge(reason);
    if (code == 0) {
      _invalidateStatusReads();
      await refreshStatus();
      _armFastPolling();
      return EdgeSelectReselectResult.started;
    }
    if (code == 1) {
      return EdgeSelectReselectResult.cooldown;
    }
    if (code == NetCoreBindings.edgeSelectUnsupported) {
      return EdgeSelectReselectResult.unsupported;
    }
    NetworkLogger.log('[EdgeSelect] 手动重新优选失败 (code=$code)', level: 'warning');
    return EdgeSelectReselectResult.failed;
  }

  /// 拉取一次核心节点优选状态，并在 `state` 变化时持久化到 SharedPreferences。
  Future<EdgeSelectStatus?> refreshStatus() => _readStatus();

  // 配置变化或发起新查询后，旧快照不能发布或覆盖缓存。
  void _invalidateStatusReads() {
    _statusRevision++;
    _readingStatus = false;
  }

  Future<EdgeSelectStatus?> _readStatus({bool clearIfMissing = false}) async {
    if (_disposed || !isSupported || configSyncFailed) return null;
    // 重启后的配置下发可能排在慢写入之后。此时新核心默认停用，
    // 不能让临时的空状态覆盖稍后要回传的优选缓存。
    if (_coreSyncPending && current.enabled) return null;
    final revision = ++_statusRevision;
    _readingStatus = true;
    try {
      final parsed = await _coreService.readEdgeSelectStatus();
      if (_disposed || revision != _statusRevision) return null;
      if (parsed == null) {
        if (clearIfMissing) statusNotifier.value = null;
        return null;
      }

      statusNotifier.value = parsed;
      if (parsed.phase != EdgeSelectPhase.unknown) {
        // racing 由阶段本身维持短间隔，稳定态则恢复常规间隔。
        _fastPollPending = false;
      }
      _syncPolling();
      await _persistStateIfChanged(parsed.state);
      return parsed;
    } finally {
      if (revision == _statusRevision) _readingStatus = false;
    }
  }

  /// 同步应用前后台状态：退到后台时停止轮询，回到前台时恢复轮询并立即刷新一次。
  void setForeground(bool foreground) {
    if (_disposed || _isForeground == foreground) return;
    _isForeground = foreground;
    if (!foreground) {
      if (current.enabled) _invalidateStatusReads();
      _stopPolling();
      return;
    }
    _syncPolling();
    if (_prefs != null && isSupported && current.enabled) {
      unawaited(refreshStatus());
    }
  }

  /// 配置更新和核心重启同步均要等前一次操作落盘并更新 [current]。
  Future<T> _serialized<T>(Future<T> Function() action) =>
      _prefs?.serialized(action) ?? action();

  void _handleCoreStarted() {
    _invalidateStatusReads();
    _coreSyncPending = true;
    unawaited(_serialized(_syncAfterCoreStarted));
  }

  Future<void> _syncAfterCoreStarted() async {
    _coreSyncPending = false;
    if (_disposed || _prefs == null || !_canPushToCore) return;
    final pushed = _pushSettingsToCore(current);
    if (pushed) {
      configSyncFailedNotifier.value = false;
      _syncPolling();
      if (current.enabled) {
        unawaited(refreshStatus());
      }
    } else {
      if (current.enabled) {
        configSyncFailedNotifier.value = true;
      }
      _stopPolling();
    }
  }

  bool _pushSettingsToCore(EdgeSelectSettings settings) {
    if (!_canPushToCore) return false;
    final payload = jsonEncode(settings.toCoreConfig(state: _persistedState));
    _invalidateStatusReads();
    final code = _coreService.setEdgeSelect(payload);
    if (code != 0) {
      NetworkLogger.log(
        '[EdgeSelect] 下发节点优选配置失败 (code=$code, enabled=${settings.enabled})',
        level: 'warning',
      );
      return false;
    }
    return true;
  }

  Duration get _desiredPollInterval =>
      (_fastPollPending || status?.phase == EdgeSelectPhase.racing)
      ? _fastPollInterval
      : _pollInterval;

  void _armFastPolling() {
    if (_disposed || !current.enabled || !isSupported) return;
    _fastPollPending = true;
    _syncPolling();
  }

  void _syncPolling() {
    if (_disposed ||
        _prefs == null ||
        !isSupported ||
        configSyncFailed ||
        !current.enabled ||
        !_isForeground) {
      _stopPolling();
      return;
    }
    final desired = _desiredPollInterval;
    if (_pollTimer != null &&
        _pollTimer!.isActive &&
        _activePollInterval == desired) {
      return;
    }
    _pollTimer?.cancel();
    _activePollInterval = desired;
    _pollTimer = Timer.periodic(desired, (_) {
      unawaited(_handlePollTick());
    });
  }

  Future<void> _handlePollTick() async {
    if (_disposed || !isSupported || !current.enabled || !_isForeground) {
      _stopPolling();
      return;
    }
    // 控制队列繁忙时不积压定时任务，用户主动刷新仍可获取最新状态。
    if (_readingStatus) return;
    final query = refreshStatus();
    final revision = _statusRevision;
    final latest = await query;
    if (_disposed || revision != _statusRevision) return;
    if (_fastPollPending &&
        (latest == null || latest.phase != EdgeSelectPhase.racing)) {
      _fastPollPending = false;
      _syncPolling();
    }
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _activePollInterval = null;
  }

  void _loadPersistedState(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      _persistedState = null;
      _persistedStateCanonicalJson = null;
      return;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded == null) {
        _persistedState = null;
        _persistedStateCanonicalJson = null;
        return;
      }
      _persistedState = decoded;
      _persistedStateCanonicalJson = canonicalEdgeSelectJson(decoded);
    } catch (_) {
      // 持久化状态损坏时忽略，避免阻塞启动或下发非法 JSON。
      _persistedState = null;
      _persistedStateCanonicalJson = null;
    }
  }

  Future<void> _persistStateIfChanged(Object? nextState) async {
    if (nextState == null) return;
    final canonical = canonicalEdgeSelectJson(nextState);
    if (canonical == _persistedStateCanonicalJson) return;
    _persistedState = nextState;
    _persistedStateCanonicalJson = canonical;
    final prefs = _prefs;
    if (prefs == null) return;
    // 运行状态是可重建的缓存。写入失败不影响已生效的用户配置，下次轮询重试。
    final saved = await prefs.write(
      EdgeSelectConstants.stateKey,
      jsonEncode(nextState),
    );
    if (!saved && _persistedStateCanonicalJson == canonical) {
      _persistedStateCanonicalJson = null;
    }
  }

  void _logSettingChange(String key, Object? previous, Object? value) {
    if (!LogWriter.isInitialized) return;
    final isAtlasUrl = key == EdgeSelectConstants.atlasUrlKey;
    LogWriter.instance.write({
      'type': 'settings',
      'event': 'network_setting_changed',
      'setting': key,
      'previousValue': isAtlasUrl ? _atlasUrlLogTag(previous) : previous,
      'value': isAtlasUrl ? _atlasUrlLogTag(value) : value,
      'persistent': true,
    });
  }

  /// 自定义 Atlas 地址可能包含路径凭证，日志仅记录是否使用自定义地址。
  String _atlasUrlLogTag(Object? raw) {
    if (raw == null) return 'default';
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty || trimmed == 'default') return 'default';
      return 'custom';
    }
    return 'custom';
  }

  @visibleForTesting
  void disposeForTesting() {
    _disposed = true;
    _invalidateStatusReads();
    _stopPolling();
    if (_listeningCore) {
      _listeningCore = false;
      _coreService.coreStartedRevision.removeListener(_handleCoreStarted);
    }
    settingsNotifier.dispose();
    statusNotifier.dispose();
    configSyncFailedNotifier.dispose();
    configSaveFailedNotifier.dispose();
  }
}
