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

  EdgeSelectSettings get current => settingsNotifier.value;

  EdgeSelectStatus? get status => statusNotifier.value;

  /// 当前原生网络核心是否支持节点优选。
  bool get isSupported => _coreService.supportsEdgeSelect;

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
    if (_coreService.isRunning) {
      _pushConfigToCore();
      if (enabled && isSupported) {
        await refreshStatus();
      }
      _syncPolling();
    }
  }

  /// 开关总开关「Cloudflare 节点优选」。
  Future<bool> setEnabled(bool enabled) async {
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
    if (previous == enabled) {
      _pushConfigToCore();
      _syncPolling();
      return true;
    }

    await prefs.setBool(EdgeSelectConstants.enabledKey, enabled);
    settingsNotifier.value = current.copyWith(enabled: enabled);
    _logSettingChange(EdgeSelectConstants.enabledKey, previous, enabled);

    _pushConfigToCore();
    if (!enabled) {
      _fastPollPending = false;
      _stopPolling();
      final latest = await refreshStatus();
      if (latest == null) {
        statusNotifier.value = null;
      }
    } else {
      await refreshStatus();
      _armFastPolling();
    }
    return true;
  }

  /// 开关子选项「使用 atlas 节点池」。
  Future<void> setAtlasEnabled(bool enabled) async {
    final prefs = _prefs;
    if (prefs == null || _disposed) return;
    final previous = current.atlasEnabled;
    if (previous == enabled) return;

    await prefs.setBool(EdgeSelectConstants.atlasKey, enabled);
    settingsNotifier.value = current.copyWith(atlasEnabled: enabled);
    _logSettingChange(EdgeSelectConstants.atlasKey, previous, enabled);

    if (current.enabled && isSupported) {
      _pushConfigToCore();
      await refreshStatus();
      _armFastPolling();
    }
  }

  /// 设置自定义 Atlas 节点表地址；传 null 或空字符串表示恢复默认地址。
  ///
  /// 非空但不是合法 `https://` 地址时返回 false，不保存也不下发给核心。
  Future<bool> setAtlasRoutesUrl(String? rawUrl) async {
    final prefs = _prefs;
    if (prefs == null || _disposed) return false;
    final trimmed = rawUrl?.trim() ?? '';
    final String? nextCustomUrl;
    if (trimmed.isEmpty) {
      nextCustomUrl = null;
    } else {
      final valid = EdgeSelectConstants.parseValidAtlasUrl(trimmed);
      if (valid == null) return false;
      nextCustomUrl = valid == EdgeSelectConstants.atlasRoutesUrl
          ? null
          : valid;
    }

    final previous = current.customAtlasUrl;
    if (previous == nextCustomUrl) return true;

    if (nextCustomUrl == null) {
      await prefs.remove(EdgeSelectConstants.atlasUrlKey);
    } else {
      await prefs.setString(EdgeSelectConstants.atlasUrlKey, nextCustomUrl);
    }
    settingsNotifier.value = current.copyWith(
      customAtlasUrl: () => nextCustomUrl,
    );
    _logSettingChange(EdgeSelectConstants.atlasUrlKey, previous, nextCustomUrl);

    if (current.enabled && isSupported) {
      _pushConfigToCore();
      await refreshStatus();
      _armFastPolling();
    }
    return true;
  }

  /// 恢复默认 Atlas 节点表地址。
  Future<bool> resetAtlasRoutesUrl() => setAtlasRoutesUrl(null);

  /// 开关子选项「使用社区优选域名」。
  Future<void> setCommunityEnabled(bool enabled) async {
    final prefs = _prefs;
    if (prefs == null || _disposed) return;
    final previous = current.communityEnabled;
    if (previous == enabled) return;

    await prefs.setBool(EdgeSelectConstants.communityKey, enabled);
    settingsNotifier.value = current.copyWith(communityEnabled: enabled);
    _logSettingChange(EdgeSelectConstants.communityKey, previous, enabled);

    if (current.enabled && isSupported) {
      _pushConfigToCore();
      await refreshStatus();
      _armFastPolling();
    }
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

  void _handleCoreStarted() {
    if (_disposed || _prefs == null) return;
    _pushConfigToCore();
    _syncPolling();
    if (isSupported && current.enabled) {
      unawaited(refreshStatus());
    }
  }

  bool _pushConfigToCore() {
    if (_disposed || !isSupported || !_coreService.isRunning) return false;
    final payload = jsonEncode(current.toCoreConfig(state: _persistedState));
    final code = _coreService.setEdgeSelect(payload);
    if (code != 0) {
      NetworkLogger.log(
        '[EdgeSelect] 下发节点优选配置失败 (code=$code, enabled=${current.enabled})',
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
    LogWriter.instance.write({
      'type': 'settings',
      'event': 'network_setting_changed',
      'setting': key,
      'previousValue': previous,
      'value': value,
      'persistent': true,
    });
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
  }
}
