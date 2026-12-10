import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../constants.dart';
import '../../log/log_writer.dart';
import '../cookie/csrf_token_service.dart';

/// WebView 适配器设置服务
///
/// 开启后，主站 API 请求通过设备的 WebView 内核发送，
/// 可改善因 TLS 指纹被 Cloudflare 识别为非浏览器客户端导致的登录失效问题。
///
/// 仅对主域名的 API 请求生效，排除：
/// - CDN 图片请求（cdn.linux.do 等子域名）
/// - MessageBus 长轮询（/message-bus/ 路径）
class WebViewAdapterSettingsService {
  WebViewAdapterSettingsService._internal();

  static final WebViewAdapterSettingsService instance =
      WebViewAdapterSettingsService._internal();

  static const _enabledKey = 'webview_adapter_enabled';
  static const _autoFallbackEnabledKey = 'webview_auto_fallback_enabled';

  /// 请求 `extra` 键：指示分流适配器在实际派发到 WebView 时为尚未确认的
  /// 临时兼容波次登记同代参与者（仅 CF 重试等会负责确认/释放的调用方启用）。
  static const String bindSessionFallbackOnDispatchExtraKey =
      '_bindSessionFallbackOnDispatch';

  /// 请求 `extra` 键：记录当前请求已绑定的临时兼容波次代次编号。
  static const String sessionFallbackGenerationExtraKey =
      '_sessionFallbackGeneration';

  /// 用户持久化的兼容模式开关。
  ///
  /// 设置页只监听这个 notifier，避免把 CF 恢复流程启用的临时兼容模式
  /// 误显示成用户主动修改的永久设置。
  final ValueNotifier<bool> notifier = ValueNotifier(false);

  /// CF 验证放行但原生重试仍被拦截时，是否自动切换到本次会话的 WebView 兼容模式。
  ///
  /// 默认关闭，便于在排查原生通道问题时保留默认询问行为。
  final ValueNotifier<bool> autoFallbackNotifier = ValueNotifier(false);

  /// 当前会话的临时兼容模式开关，不写入 SharedPreferences。
  final ValueNotifier<bool> sessionFallbackNotifier = ValueNotifier(false);

  /// 实际用于请求分流的开关。
  ///
  /// 持久化兼容模式或会话临时兼容模式任一开启时均为 true。
  final ValueNotifier<bool> effectiveNotifier = ValueNotifier(false);

  SharedPreferences? _prefs;
  bool _autoFallbackSuppressedForSession = false;
  int _sessionFallbackGeneration = 0;
  bool _sessionFallbackConfirmed = false;
  bool _sessionFallbackPromptShown = false;
  bool _sessionFallbackAutoActivated = false;
  int _sessionFallbackPendingParticipants = 0;

  /// 用户持久化设置是否开启。
  bool get enabled => notifier.value;

  bool get persistentEnabled => notifier.value;

  /// 是否允许在 CF 验证无效时自动切入临时 WebView 兼容模式（默认 false）。
  bool get autoFallbackEnabled => autoFallbackNotifier.value;

  /// 本次会话当前是否允许自动切换（用户从提示点关闭后，本次会话暂停自动切换）。
  bool get canAutoFallbackThisSession =>
      autoFallbackEnabled && !_autoFallbackSuppressedForSession;

  /// 当前会话是否因 CF 恢复流程临时启用了兼容模式。
  bool get sessionFallbackEnabled => sessionFallbackNotifier.value;

  /// 当前请求是否应允许使用 WebView 适配器。
  bool get effectiveEnabled => effectiveNotifier.value;

  Future<void> initialize(SharedPreferences prefs) async {
    if (_prefs != null) return;
    _prefs = prefs;
    notifier.value = prefs.getBool(_enabledKey) ?? false;
    autoFallbackNotifier.value =
        prefs.getBool(_autoFallbackEnabledKey) ?? false;
    _syncEffectiveEnabled();
  }

  Future<void> setEnabled(bool value) async {
    final prefs = _prefs;
    if (prefs == null || enabled == value) return;
    if (!await prefs.setBool(_enabledKey, value)) {
      throw StateError('保存 WebView 网络设置失败');
    }
    final previous = enabled;
    notifier.value = value;
    _syncEffectiveEnabled();
    _logChange('webview_adapter_enabled', previous, value, persistent: true);
  }

  Future<void> setAutoFallbackEnabled(bool value) async {
    final prefs = _prefs;
    if (prefs == null || autoFallbackEnabled == value) return;
    if (!await prefs.setBool(_autoFallbackEnabledKey, value)) {
      throw StateError('保存 WebView 自动切换设置失败');
    }
    final previous = autoFallbackEnabled;
    autoFallbackNotifier.value = value;
    if (value) {
      _autoFallbackSuppressedForSession = false;
    }
    _logChange(
      'webview_auto_fallback_enabled',
      previous,
      value,
      persistent: true,
    );
  }

  /// 用户点击提示中的「关闭」后，本次会话不再自动切回兼容模式。
  void suppressAutoFallbackForSession() {
    if (_autoFallbackSuppressedForSession) return;
    _autoFallbackSuppressedForSession = true;
    _logChange(
      'webview_auto_fallback_suppressed',
      false,
      true,
      persistent: false,
    );
  }

  /// 仅在当前应用会话启用临时兼容模式。
  void enableSessionFallback() {
    _setSessionFallbackEnabled(true);
  }

  /// 若当前存在尚未确认的临时兼容波次，将其登记为同代参与者并返回代次；
  /// 已确认、已持久开启或未启用时返回 null。
  int? joinPendingSessionFallbackIfActive() {
    if (persistentEnabled || !sessionFallbackEnabled) return null;
    if (_sessionFallbackConfirmed ||
        _sessionFallbackPendingParticipants <= 0) {
      return null;
    }
    _sessionFallbackPendingParticipants++;
    return _sessionFallbackGeneration;
  }

  /// 在请求实际派发到 WebView 时，确保其绑定到当前激活的临时兼容波次。
  ///
  /// - 若 [existingGeneration] 仍是当前激活代次，直接复用不重复计数；
  /// - 若在准备重试与实际派发之间发生了换代，释放已失效旧代次并加入新的
  ///   未确认波次，避免请求在 B 代走 WebView 成功后仍只确认已关闭的 A 代；
  /// - 若当前无待确认的新波次，返回 null。
  int? ensureBoundToCurrentPendingSessionFallback(int? existingGeneration) {
    if (persistentEnabled || !sessionFallbackEnabled) {
      if (existingGeneration != null) {
        releaseFailedSessionFallback(existingGeneration);
      }
      return null;
    }
    if (_sessionFallbackConfirmed ||
        _sessionFallbackPendingParticipants <= 0) {
      if (existingGeneration != null &&
          existingGeneration != _sessionFallbackGeneration) {
        releaseFailedSessionFallback(existingGeneration);
      }
      return existingGeneration == _sessionFallbackGeneration
          ? existingGeneration
          : null;
    }
    if (existingGeneration == _sessionFallbackGeneration) {
      return existingGeneration;
    }
    if (existingGeneration != null) {
      releaseFailedSessionFallback(existingGeneration);
    }
    _sessionFallbackPendingParticipants++;
    return _sessionFallbackGeneration;
  }

  /// 为当前兼容回退波次激活或加入临时兼容模式，返回本波次的代次编号。
  ///
  /// - 若持久化兼容已开启，或临时兼容在进入前已稳定开启（已确认或外部显式启用），
  ///   返回 null，调用方不重复提示也不在失败时回滚；
  /// - 若当前已有同波次未确认的并发请求正在试探临时兼容，返回同一代次并递增
  ///   参与者计数，确保只有当同代所有参与者全部失败且无一成功时才回滚，同时
  ///   由同代首个成功请求统一负责确认与提示。
  int? joinOrActivateSessionFallback({required bool autoFallback}) {
    if (persistentEnabled) return null;
    if (sessionFallbackEnabled) {
      if (_sessionFallbackConfirmed ||
          _sessionFallbackPendingParticipants <= 0) {
        return null;
      }
      _sessionFallbackPendingParticipants++;
      return _sessionFallbackGeneration;
    }
    enableSessionFallback();
    _sessionFallbackAutoActivated = autoFallback;
    _sessionFallbackPendingParticipants = 1;
    return _sessionFallbackGeneration;
  }

  /// 确认指定代次的临时兼容模式已由真实成功请求验证。
  ///
  /// 仅当该代仍是当前激活代且尚无提示展示过时，返回 `shouldPrompt: true`，
  /// 由首个成功的参与者（无论其是否为最初激活者）负责弹出提示。
  ({bool shouldPrompt, bool autoFallback}) confirmSessionFallback(
    int? generation,
  ) {
    if (generation == null ||
        !sessionFallbackEnabled ||
        generation != _sessionFallbackGeneration) {
      return (shouldPrompt: false, autoFallback: false);
    }
    if (_sessionFallbackPendingParticipants > 0) {
      _sessionFallbackPendingParticipants--;
    }
    _sessionFallbackConfirmed = true;
    if (!persistentEnabled && !_sessionFallbackPromptShown) {
      _sessionFallbackPromptShown = true;
      return (
        shouldPrompt: true,
        autoFallback: _sessionFallbackAutoActivated,
      );
    }
    return (shouldPrompt: false, autoFallback: false);
  }

  /// 释放一个失败或取消的同代参与者；仅当同代所有参与者都已结束且无一成功时
  /// 回滚关闭临时兼容模式，避免并发先败的一方打断仍在途的同伴，也避免跨代误关。
  ///
  /// 注意：即使用户在试用期间开启了持久化开关，也必须完成计数递减并在全员失败时
  /// 清理内部临时标志，避免用户随后关闭持久化开关后残留未确认的临时兼容态。
  bool releaseFailedSessionFallback(int? generation) {
    if (generation == null) return false;
    if (!sessionFallbackEnabled) return false;
    if (generation != _sessionFallbackGeneration) return false;
    if (_sessionFallbackPendingParticipants > 0) {
      _sessionFallbackPendingParticipants--;
    }
    if (_sessionFallbackConfirmed || _sessionFallbackPendingParticipants > 0) {
      return false;
    }
    disableSessionFallback();
    return true;
  }

  /// 退出当前会话的临时兼容模式。
  void disableSessionFallback() {
    _setSessionFallbackEnabled(false);
  }

  /// 在登录会话结束时清除临时兼容状态。
  ///
  /// 该操作不会修改用户持久化的兼容模式设置。
  void resetSessionFallback() {
    _autoFallbackSuppressedForSession = false;
    _setSessionFallbackEnabled(false);
  }

  /// 判断请求是否应走 WebView 适配器
  bool shouldUseWebView(Uri uri) {
    if (!effectiveEnabled) return false;
    return canUseWebView(uri);
  }

  /// 判断目标地址是否属于 WebView 适配器可覆盖的范围，不考虑当前是否启用。
  bool canUseWebView(Uri uri) {
    final baseHost = Uri.parse(AppConstants.baseUrl).host;
    // 仅主域名（排除 CDN、ping 等子域名）
    if (uri.host != baseHost) return false;
    // 排除 MessageBus 长轮询
    if (uri.path.startsWith('/message-bus/')) return false;
    return true;
  }

  void _setSessionFallbackEnabled(bool value) {
    if (sessionFallbackNotifier.value == value) return;
    final previous = sessionFallbackNotifier.value;
    if (value) {
      _sessionFallbackGeneration++;
      _sessionFallbackConfirmed = false;
      _sessionFallbackPromptShown = false;
      _sessionFallbackAutoActivated = false;
      _sessionFallbackPendingParticipants = 0;
    } else {
      _sessionFallbackConfirmed = false;
      _sessionFallbackPromptShown = false;
      _sessionFallbackAutoActivated = false;
      _sessionFallbackPendingParticipants = 0;
    }
    sessionFallbackNotifier.value = value;
    _syncEffectiveEnabled();
    _logChange('webview_session_fallback', previous, value, persistent: false);
  }

  void _logChange(
    String setting,
    bool previous,
    bool value, {
    required bool persistent,
  }) {
    LogWriter.instance.write({
      'type': 'settings',
      'event': 'network_setting_changed',
      'setting': setting,
      'previousValue': previous,
      'value': value,
      'persistent': persistent,
      'effectiveWebViewEnabled': effectiveEnabled,
    });
  }

  void _syncEffectiveEnabled() {
    final next = enabled || sessionFallbackEnabled;
    final changed = effectiveNotifier.value != next;
    effectiveNotifier.value = next;
    if (changed) {
      // 切换网络通道（core ↔ webview）后清空缓存的 CSRF token 及冷却状态，
      // 避免拿旧通道取到的 token 去配新通道里的 _forum_session。
      final csrf = CsrfTokenService();
      if (csrf.csrfToken != null || csrf.lastFailureAt != null) {
        csrf.clearCsrfToken();
      }
    }
  }

  /// 重置单例内部状态，仅用于测试，使 initialize() 可重新执行。
  @visibleForTesting
  void resetForTest() {
    _prefs = null;
    _autoFallbackSuppressedForSession = false;
    _sessionFallbackGeneration = 0;
    _sessionFallbackConfirmed = false;
    _sessionFallbackPromptShown = false;
    _sessionFallbackAutoActivated = false;
    _sessionFallbackPendingParticipants = 0;
    notifier.value = false;
    autoFallbackNotifier.value = false;
    sessionFallbackNotifier.value = false;
    effectiveNotifier.value = false;
  }
}
