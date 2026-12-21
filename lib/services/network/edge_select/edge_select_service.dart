import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../log/log_writer.dart';
import '../../network_logger.dart';
import '../core/net_core_bindings.dart';
import '../core/net_core_service.dart';
import 'edge_select_models.dart';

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

  SharedPreferences? _prefs;
  Object? _persistedState;
  String? _persistedStateCanonicalJson;
  Timer? _pollTimer;
  Duration? _activePollInterval;
  bool _fastPollPending = false;
  int _fastPollGeneration = 0;
  bool _isForeground = true;
  bool _listeningCore = false;
  bool _disposed = false;

  /// 配置更新队列的队尾；空闲时为 null。见 [_serialized]。
  Future<void>? _configQueueTail;

  EdgeSelectSettings get current => settingsNotifier.value;

  EdgeSelectStatus? get status => statusNotifier.value;

  /// 当前已保存（或尝试开启）的配置是否未被网络核心接受。
  bool get configSyncFailed => configSyncFailedNotifier.value;

  /// 当前原生网络核心是否支持节点优选。
  bool get isSupported => _coreService.supportsEdgeSelect;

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
    _prefs = prefs;

    final enabled = prefs.getBool(EdgeSelectConstants.enabledKey) ?? false;
    final atlasEnabled = prefs.getBool(EdgeSelectConstants.atlasKey) ?? true;
    final communityEnabled =
        prefs.getBool(EdgeSelectConstants.communityKey) ?? true;
    final customAtlasUrl = EdgeSelectConstants.normalizeCustomAtlasUrl(
      prefs.getString(EdgeSelectConstants.atlasUrlKey),
    );
    _loadPersistedState(prefs.getString(EdgeSelectConstants.stateKey));

    settingsNotifier.value = EdgeSelectSettings(
      enabled: enabled,
      atlasEnabled: atlasEnabled,
      communityEnabled: communityEnabled,
      customAtlasUrl: customAtlasUrl,
    );

    if (!_listeningCore) {
      _listeningCore = true;
      _coreService.coreStartedRevision.addListener(_handleCoreStarted);
    }

    // 核心若已完成启动（如延迟初始化场景），立即补推一次配置。
    if (_canPushToCore) {
      final pushed = _pushSettingsToCore(current);
      if (pushed) {
        configSyncFailedNotifier.value = false;
        if (enabled) {
          await refreshStatus();
        }
        _syncPolling();
      } else {
        if (enabled) {
          configSyncFailedNotifier.value = true;
        }
        _stopPolling();
      }
    }
  }

  /// 开关总开关「Cloudflare 节点优选」。
  ///
  /// 核心在运行时会先下发配置，核心接受后才落盘并更新状态；
  /// 核心拒绝时保留原状态并标记配置未被核心接受，避免界面误显示为已生效。
  Future<bool> setEnabled(bool enabled) =>
      _serialized(() => _setEnabled(enabled));

  Future<bool> _setEnabled(bool enabled) async {
    final prefs = _prefs;
    if (prefs == null || _disposed) return false;
    if (enabled && !isSupported) {
      NetworkLogger.log(
        '[EdgeSelect] 当前网络核心不支持节点优选，忽略开启',
        level: 'warning',
      );
      return false;
    }
    final previous = current.enabled;
    final nextSettings = current.copyWith(enabled: enabled);
    if (previous == enabled) {
      if (_canPushToCore) {
        final pushed = _pushSettingsToCore(nextSettings);
        if (!pushed) {
          if (enabled) {
            configSyncFailedNotifier.value = true;
          }
          _stopPolling();
          return false;
        }
        configSyncFailedNotifier.value = false;
      }
      _syncPolling();
      return true;
    }

    if (_canPushToCore) {
      final pushed = _pushSettingsToCore(nextSettings);
      if (!pushed) {
        configSyncFailedNotifier.value = true;
        return false;
      }
      configSyncFailedNotifier.value = false;
    }

    await prefs.setBool(EdgeSelectConstants.enabledKey, enabled);
    settingsNotifier.value = nextSettings;
    _logSettingChange(EdgeSelectConstants.enabledKey, previous, enabled);

    if (!enabled) {
      _fastPollPending = false;
      _stopPolling();
      if (_canPushToCore) {
        final latest = await refreshStatus();
        if (latest == null) {
          statusNotifier.value = null;
        }
      } else {
        statusNotifier.value = null;
      }
    } else if (_canPushToCore) {
      await refreshStatus();
      _armFastPolling();
    }
    return true;
  }

  /// 合并候选来源设置并开启节点优选，确保首次下发给核心的配置即为调整后的来源。
  ///
  /// 核心在运行时先下发再落盘；若核心拒绝，则不开启、不落盘，并标记
  /// [configSyncFailedNotifier] 供界面提示。
  Future<EdgeSelectAtlasUrlResult> enableWithSources({
    required bool atlasEnabled,
    required bool communityEnabled,
    String? rawAtlasUrl,
    bool updateAtlasUrl = false,
  }) => _serialized(
    () => _enableWithSources(
      atlasEnabled: atlasEnabled,
      communityEnabled: communityEnabled,
      rawAtlasUrl: rawAtlasUrl,
      updateAtlasUrl: updateAtlasUrl,
    ),
  );

  Future<EdgeSelectAtlasUrlResult> _enableWithSources({
    required bool atlasEnabled,
    required bool communityEnabled,
    String? rawAtlasUrl,
    bool updateAtlasUrl = false,
  }) async {
    final prefs = _prefs;
    if (prefs == null || _disposed) return EdgeSelectAtlasUrlResult.notReady;
    if (!isSupported) {
      NetworkLogger.log(
        '[EdgeSelect] 当前网络核心不支持节点优选，忽略开启',
        level: 'warning',
      );
      return EdgeSelectAtlasUrlResult.notReady;
    }

    final String? nextCustomUrl;
    if (!updateAtlasUrl) {
      nextCustomUrl = current.customAtlasUrl;
    } else {
      final trimmed = rawAtlasUrl?.trim() ?? '';
      if (trimmed.isEmpty) {
        nextCustomUrl = null;
      } else {
        final valid = EdgeSelectConstants.parseValidAtlasUrl(trimmed);
        if (valid == null) return EdgeSelectAtlasUrlResult.invalidUrl;
        nextCustomUrl = valid == EdgeSelectConstants.atlasRoutesUrl
            ? null
            : valid;
      }
    }

    final previous = current;
    final nextSettings = EdgeSelectSettings(
      enabled: true,
      atlasEnabled: atlasEnabled,
      communityEnabled: communityEnabled,
      customAtlasUrl: nextCustomUrl,
    );

    if (_canPushToCore) {
      final pushed = _pushSettingsToCore(nextSettings);
      if (!pushed) {
        configSyncFailedNotifier.value = true;
        return EdgeSelectAtlasUrlResult.coreRejected;
      }
      configSyncFailedNotifier.value = false;
    }

    if (previous.atlasEnabled != atlasEnabled) {
      await prefs.setBool(EdgeSelectConstants.atlasKey, atlasEnabled);
      _logSettingChange(
        EdgeSelectConstants.atlasKey,
        previous.atlasEnabled,
        atlasEnabled,
      );
    }
    if (previous.customAtlasUrl != nextCustomUrl) {
      if (nextCustomUrl == null) {
        await prefs.remove(EdgeSelectConstants.atlasUrlKey);
      } else {
        await prefs.setString(EdgeSelectConstants.atlasUrlKey, nextCustomUrl);
      }
      _logSettingChange(
        EdgeSelectConstants.atlasUrlKey,
        previous.customAtlasUrl,
        nextCustomUrl,
      );
    }
    if (previous.communityEnabled != communityEnabled) {
      await prefs.setBool(EdgeSelectConstants.communityKey, communityEnabled);
      _logSettingChange(
        EdgeSelectConstants.communityKey,
        previous.communityEnabled,
        communityEnabled,
      );
    }
    if (!previous.enabled) {
      await prefs.setBool(EdgeSelectConstants.enabledKey, true);
      _logSettingChange(EdgeSelectConstants.enabledKey, previous.enabled, true);
    }

    settingsNotifier.value = nextSettings;
    if (_canPushToCore) {
      await refreshStatus();
      _armFastPolling();
    }
    return EdgeSelectAtlasUrlResult.saved;
  }

  /// 开关子选项「使用 atlas 节点池」。
  ///
  /// 优选已开启且核心在运行时，先下发、核心接受后再落盘与更新界面；
  /// 核心拒绝时返回 false 并保持原值。
  Future<bool> setAtlasEnabled(bool enabled) =>
      _serialized(() => _setAtlasEnabled(enabled));

  Future<bool> _setAtlasEnabled(bool enabled) async {
    final prefs = _prefs;
    if (prefs == null || _disposed) return false;
    final previous = current.atlasEnabled;
    if (previous == enabled && !configSyncFailed) return true;

    final nextSettings = current.copyWith(atlasEnabled: enabled);
    if (current.enabled && _canPushToCore) {
      final pushed = _pushSettingsToCore(nextSettings);
      if (!pushed) return false;
      configSyncFailedNotifier.value = false;
    }

    if (previous != enabled) {
      await prefs.setBool(EdgeSelectConstants.atlasKey, enabled);
      settingsNotifier.value = nextSettings;
      _logSettingChange(EdgeSelectConstants.atlasKey, previous, enabled);
    }

    if (current.enabled && _canPushToCore) {
      await refreshStatus();
      _armFastPolling();
    }
    return true;
  }

  /// 设置自定义 Atlas 节点表地址；传 null 或空字符串表示恢复默认地址。
  ///
  /// - 非空但不是合法 `https://` 地址时返回 [EdgeSelectAtlasUrlResult.invalidUrl]；
  /// - 优选已开启且核心在运行时先下发，核心拒绝时保留旧地址、不落盘并返回
  ///   [EdgeSelectAtlasUrlResult.coreRejected]；
  /// - 优选未开启或核心未运行时仅按 Dart 校验保存，待后续开启或核心启动时下发。
  Future<EdgeSelectAtlasUrlResult> setAtlasRoutesUrl(String? rawUrl) =>
      _serialized(() => _setAtlasRoutesUrl(rawUrl));

  Future<EdgeSelectAtlasUrlResult> _setAtlasRoutesUrl(String? rawUrl) async {
    final prefs = _prefs;
    if (prefs == null || _disposed) return EdgeSelectAtlasUrlResult.notReady;
    final trimmed = rawUrl?.trim() ?? '';
    final String? nextCustomUrl;
    if (trimmed.isEmpty) {
      nextCustomUrl = null;
    } else {
      final valid = EdgeSelectConstants.parseValidAtlasUrl(trimmed);
      if (valid == null) return EdgeSelectAtlasUrlResult.invalidUrl;
      nextCustomUrl = valid == EdgeSelectConstants.atlasRoutesUrl
          ? null
          : valid;
    }

    final previous = current.customAtlasUrl;
    if (previous == nextCustomUrl && !configSyncFailed) {
      return EdgeSelectAtlasUrlResult.saved;
    }

    final nextSettings = current.copyWith(
      customAtlasUrl: () => nextCustomUrl,
    );
    if (current.enabled && _canPushToCore) {
      final pushed = _pushSettingsToCore(nextSettings);
      if (!pushed) return EdgeSelectAtlasUrlResult.coreRejected;
      configSyncFailedNotifier.value = false;
    }

    if (previous != nextCustomUrl) {
      if (nextCustomUrl == null) {
        await prefs.remove(EdgeSelectConstants.atlasUrlKey);
      } else {
        await prefs.setString(EdgeSelectConstants.atlasUrlKey, nextCustomUrl);
      }
      settingsNotifier.value = nextSettings;
      _logSettingChange(
        EdgeSelectConstants.atlasUrlKey,
        previous,
        nextCustomUrl,
      );
    }

    if (current.enabled && _canPushToCore) {
      await refreshStatus();
      _armFastPolling();
    }
    return EdgeSelectAtlasUrlResult.saved;
  }

  /// 恢复默认 Atlas 节点表地址。
  Future<EdgeSelectAtlasUrlResult> resetAtlasRoutesUrl() =>
      setAtlasRoutesUrl(null);

  /// 开关子选项「使用社区优选域名」。
  ///
  /// 优选已开启且核心在运行时，先下发、核心接受后再落盘与更新界面；
  /// 核心拒绝时返回 false 并保持原值。
  Future<bool> setCommunityEnabled(bool enabled) =>
      _serialized(() => _setCommunityEnabled(enabled));

  Future<bool> _setCommunityEnabled(bool enabled) async {
    final prefs = _prefs;
    if (prefs == null || _disposed) return false;
    final previous = current.communityEnabled;
    if (previous == enabled && !configSyncFailed) return true;

    final nextSettings = current.copyWith(communityEnabled: enabled);
    if (current.enabled && _canPushToCore) {
      final pushed = _pushSettingsToCore(nextSettings);
      if (!pushed) return false;
      configSyncFailedNotifier.value = false;
    }

    if (previous != enabled) {
      await prefs.setBool(EdgeSelectConstants.communityKey, enabled);
      settingsNotifier.value = nextSettings;
      _logSettingChange(EdgeSelectConstants.communityKey, previous, enabled);
    }

    if (current.enabled && _canPushToCore) {
      await refreshStatus();
      _armFastPolling();
    }
    return true;
  }

  /// 手动触发重新优选。
  Future<EdgeSelectReselectResult> reselect({String reason = 'manual'}) async {
    if (_disposed || !isSupported) {
      return EdgeSelectReselectResult.unsupported;
    }
    final code = _coreService.reselectEdge(reason);
    if (code == 0) {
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
  Future<EdgeSelectStatus?> refreshStatus() async {
    if (_disposed || !isSupported) return null;
    final rawJson = _coreService.readEdgeSelectStatusJson();
    if (rawJson == null || rawJson.trim().isEmpty) return null;

    final parsed = EdgeSelectStatus.tryParseJson(rawJson);
    if (parsed == null) {
      NetworkLogger.log('[EdgeSelect] 解析状态 JSON 失败，已忽略本次快照', level: 'warning');
      return null;
    }

    statusNotifier.value = parsed;
    if (parsed.phase != EdgeSelectPhase.unknown) {
      // 已观测到明确阶段：racing 由 phase 本身维持短间隔，稳定态则恢复常规间隔。
      _fastPollPending = false;
    }
    _syncPolling();
    await _persistStateIfChanged(parsed.state);
    return parsed;
  }

  /// 同步应用前后台状态：退到后台时停止轮询，回到前台时恢复轮询并立即刷新一次。
  void setForeground(bool foreground) {
    if (_disposed || _isForeground == foreground) return;
    _isForeground = foreground;
    if (!foreground) {
      _stopPolling();
      return;
    }
    _syncPolling();
    if (_prefs != null && isSupported && current.enabled) {
      unawaited(refreshStatus());
    }
  }

  /// 让配置更新一个接一个地执行。
  ///
  /// 每个操作都是「读 [current] 生成完整配置 → 下发核心 → 落盘 → 更新 [current]」，
  /// 落盘要等待。等待期间别的操作或核心重启若读到还没更新的 [current]，
  /// 会用旧配置把刚做的修改覆盖掉，所以后来者要等前一个完整结束后才读取。
  ///
  /// 队列空闲时 [action] 立即同步开始，和不排队时一样及时。
  /// 某个操作抛异常只影响它自己的调用方，不会卡住后面的操作。
  Future<T> _serialized<T>(Future<T> Function() action) {
    final previous = _configQueueTail;
    final done = Completer<void>();
    final tail = done.future;
    _configQueueTail = tail;

    Future<T> run() async {
      try {
        return await action();
      } finally {
        if (identical(_configQueueTail, tail)) _configQueueTail = null;
        done.complete();
      }
    }

    return previous == null ? run() : previous.then((_) => run());
  }

  void _handleCoreStarted() => unawaited(_serialized(_syncAfterCoreStarted));

  Future<void> _syncAfterCoreStarted() async {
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
    _fastPollGeneration++;
    _syncPolling();
  }

  void _syncPolling() {
    if (_disposed ||
        _prefs == null ||
        !isSupported ||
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
    final generation = _fastPollGeneration;
    final latest = await refreshStatus();
    if (_disposed) return;
    if (_fastPollPending &&
        _fastPollGeneration == generation &&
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
    await prefs.setString(EdgeSelectConstants.stateKey, jsonEncode(nextState));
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
    _stopPolling();
    if (_listeningCore) {
      _listeningCore = false;
      _coreService.coreStartedRevision.removeListener(_handleCoreStarted);
    }
    settingsNotifier.dispose();
    statusNotifier.dispose();
    configSyncFailedNotifier.dispose();
  }
}
