import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 统一管理 Windows 平台的 WebView2 Environment。
///
/// 目标：
/// 1. 固定 userDataFolder，避免默认落在 exe 同级目录。
/// 2. 让 CookieManager / InAppWebView / HeadlessInAppWebView 使用同一环境。
/// 3. 支持通过 additionalBrowserArguments 设置代理。
///
/// WebView2 Environment 一旦创建，进程运行期间绝不销毁重建。插件原生层
/// 在仍有活跃 Controller 时 dispose Environment，可能永久堵死 Win32
/// 消息泵，表现为动画仍在播放但窗口无法点击、缩放或关闭。
class WindowsWebViewEnvironmentService {
  WindowsWebViewEnvironmentService._internal();

  static final WindowsWebViewEnvironmentService instance =
      WindowsWebViewEnvironmentService._internal();

  WebViewEnvironment? _environment;
  CookieManager? _cookieManager;
  Future<void>? _initializeFuture;
  String? _userDataFolder;
  String? _activeProxyUrl;
  String? _desiredProxyUrl;

  /// WebView2 Environment 的代理参数只能在创建时确定。运行中修改代理时，
  /// 由设置页持续提示用户重启，避免仅写日志后让用户误以为已经生效。
  final ValueNotifier<bool> proxyRestartRequiredNotifier = ValueNotifier(false);

  static const String _desiredProxyPrefKey =
      'windows_webview_desired_proxy_url';

  /// 本次启动的代理决策(NetworkSettingsService 起完本地代理后调用
  /// [setProxy] 时完成)。本地代理端口每次启动可能不同(上次的端口被
  /// TIME_WAIT / 残留会话占用时会随机漂移),Environment 一旦创建又不能
  /// 重建,拿着上次的旧端口创建会让整个会话的 WebView 全部断网。
  Completer<void> _proxyDecision = Completer<void>();

  /// 冷启动网络与 VPN 自动切换总门禁：未调用 [beginStartupProxyDecision] 时默认放行；
  /// 一旦进入冷启动代理决策窗口，任何对 [initialize] 的并发调用（含指纹探针、模板回调、
  /// 提前打开的页面）均先等待 [completeStartupProxyDecision] 落定最终代理后再创建原生环境。
  Completer<void>? _startupDecisionCompleter;

  bool get isStartupProxyDecisionPending {
    final gate = _startupDecisionCompleter;
    return gate != null && !gate.isCompleted;
  }

  void beginStartupProxyDecision() {
    final existing = _startupDecisionCompleter;
    if (existing == null || existing.isCompleted) {
      _startupDecisionCompleter = Completer<void>();
    }
  }

  void completeStartupProxyDecision() {
    final gate = _startupDecisionCompleter;
    if (gate != null && !gate.isCompleted) {
      gate.complete();
    }
  }

  /// 代理决策的最长等待。超时兜底用上次持久化的期望值,避免代理启动
  /// 失败时卡死 Environment 创建。
  ///
  /// 8s 曾经不够用:本次调用排在 main.dart 启动链路里好几个服务的
  /// 初始化之后——真机复现 8s 内等不到本次会话的真实代理端口,回退用了
  /// 上次持久化的旧端口(端口早已随 TIME_WAIT 漂移到别处),导致
  /// WebView2 在这次会话里全程连着一个不存在的代理，验证怎么也过不去。
  /// 放宽到 15s，盖过前序服务初始化 + 网络核心实际启动耗时的合理上限。
  static const _proxyDecisionTimeout = Duration(seconds: 15);

  @visibleForTesting
  Future<WebViewEnvironment?> Function(WebViewEnvironmentSettings settings)?
  debugCreateEnvironmentOverride;

  @visibleForTesting
  Future<String> Function()? debugUserDataFolderOverride;

  @visibleForTesting
  bool debugForceSupportedForTesting = false;

  @visibleForTesting
  void resetForTesting() {
    _environment = null;
    _cookieManager = null;
    _initializeFuture = null;
    _userDataFolder = null;
    _activeProxyUrl = null;
    _desiredProxyUrl = null;
    _proxyDecision = Completer<void>();
    _startupDecisionCompleter = null;
    proxyRestartRequiredNotifier.value = false;
    debugCreateEnvironmentOverride = null;
    debugUserDataFolderOverride = null;
    debugForceSupportedForTesting = false;
  }

  bool get isSupported =>
      debugForceSupportedForTesting || (!kIsWeb && Platform.isWindows);

  bool get _isSupported => isSupported;

  WebViewEnvironment? get environment => _environment;

  String? get userDataFolder => _userDataFolder;
  String? get activeProxyUrl => _activeProxyUrl;
  String? get desiredProxyUrl => _desiredProxyUrl;
  bool get proxyRestartRequired =>
      _environment != null && _activeProxyUrl != _desiredProxyUrl;
  int? get activeLocalProxyPort => parseLocalProxyPort(_activeProxyUrl);

  @visibleForTesting
  static int? parseLocalProxyPort(String? proxyUrl) {
    final uri = proxyUrl == null ? null : Uri.tryParse(proxyUrl);
    if (uri == null || uri.scheme != 'http' || !uri.hasPort) return null;
    final host = uri.host.toLowerCase();
    if (host != '127.0.0.1' && host != 'localhost' && host != '::1') {
      return null;
    }
    return uri.port;
  }

  static bool shouldRetainLocalProxy({
    required bool clearApplied,
    required int? activeEnvironmentPort,
    required int? runningProxyPort,
  }) {
    return !clearApplied &&
        activeEnvironmentPort != null &&
        activeEnvironmentPort == runningProxyPort;
  }

  void _syncProxyRestartRequired() {
    final value = proxyRestartRequired;
    if (proxyRestartRequiredNotifier.value != value) {
      proxyRestartRequiredNotifier.value = value;
    }
  }

  CookieManager get cookieManager {
    if (_isSupported && _environment != null) {
      return _cookieManager ??= CookieManager.instance(
        webViewEnvironment: _environment,
      );
    }
    return CookieManager.instance();
  }

  /// 异步获取绑定当前 WebView2 Environment 的 [CookieManager]。
  ///
  /// Windows 平台当 `_environment` 尚未就绪时先等待 [initialize] 完成；
  /// 若创建仍失败（`_environment == null`），返回 `null` 而绝不回退默认
  /// `CookieManager.instance()` 污染另一 profile。
  Future<CookieManager?> getCookieManagerAsync() async {
    if (!_isSupported) {
      return CookieManager.instance();
    }
    if (_environment == null) {
      await initialize();
    }
    final env = _environment;
    if (env == null) return null;
    return _cookieManager ??= CookieManager.instance(webViewEnvironment: env);
  }

  Future<void> initialize() {
    if (!_isSupported || _environment != null) {
      return Future.value();
    }
    return _initializeFuture ??= _createEnvironment();
  }

  /// 登记期望代理。Environment 已创建时不在运行期重建，变更将在下次
  /// 启动时生效。返回 true 表示当前 Environment 已经（或即将）使用该代理。
  ///
  /// 当 [waitForEnvironment] 为 false 时（如冷启动首帧前网络初始化），
  /// 仅登记代理决策而不阻塞调用方等待 WebView2 Environment；
  /// 若 [autoStartEnvironment] 为 false，则等待后续最终网络决策落定后再统一触发 [initialize]。
  Future<bool> setProxy(
    String? proxyUrl, {
    bool waitForEnvironment = true,
    bool autoStartEnvironment = true,
  }) async {
    if (!_isSupported) return true;
    _desiredProxyUrl = proxyUrl;
    final prefs = await SharedPreferences.getInstance();
    if (proxyUrl == null) {
      await prefs.remove(_desiredProxyPrefKey);
    } else {
      await prefs.setString(_desiredProxyPrefKey, proxyUrl);
    }

    // 放行等待中的 Environment 创建(见 _proxyDecision 注释)。
    if (!_proxyDecision.isCompleted) {
      _proxyDecision.complete();
    }

    if (!waitForEnvironment) {
      if (autoStartEnvironment &&
          _environment == null &&
          _initializeFuture == null) {
        unawaited(initialize());
      }
      final applied = _environment == null || _activeProxyUrl == proxyUrl;
      _syncProxyRestartRequired();
      if (!applied) {
        debugPrint(
          '[WebViewEnv] proxy change deferred until restart: '
          'active=${_activeProxyUrl ?? 'direct'}, '
          'desired=${proxyUrl ?? 'direct'}',
        );
      }
      return applied;
    }

    // 尚未开始创建时，可以直接让首次 Environment 使用最新期望值。
    if (_environment == null && _initializeFuture == null) {
      await initialize();
    } else if (_initializeFuture != null) {
      // 创建可能正在等待本次决策,等它完成再判断是否已生效。
      await _initializeFuture;
    }
    final applied = _environment != null && _activeProxyUrl == proxyUrl;
    _syncProxyRestartRequired();
    if (!applied) {
      debugPrint(
        '[WebViewEnv] proxy change deferred until restart: '
        'active=${_activeProxyUrl ?? 'direct'}, '
        'desired=${proxyUrl ?? 'direct'}',
      );
    }
    return applied;
  }

  Future<void> _createEnvironment() async {
    try {
      final startupGate = _startupDecisionCompleter;
      if (startupGate != null && !startupGate.isCompleted) {
        await startupGate.future;
      }

      final prefs = await SharedPreferences.getInstance();
      _desiredProxyUrl ??= prefs.getString(_desiredProxyPrefKey);

      // 上次会话在用本地代理 → 本次大概率也会起代理,但端口可能变化。
      // 等 setProxy 带来本次的实际地址再创建;超时则退回持久化的旧值。
      if (_desiredProxyUrl != null && !_proxyDecision.isCompleted) {
        try {
          await _proxyDecision.future.timeout(_proxyDecisionTimeout);
        } on TimeoutException {
          debugPrint(
            '[WebViewEnv] 等待代理决策超时，使用上次持久化的代理地址: '
            '$_desiredProxyUrl',
          );
        }
      }
      if (_userDataFolder == null) {
        final folderOverride = debugUserDataFolderOverride;
        if (folderOverride != null) {
          _userDataFolder = await folderOverride();
        } else {
          final supportDirectory = await getApplicationSupportDirectory();
          _userDataFolder = path.join(supportDirectory.path, 'webview2');
          final userDataDirectory = Directory(_userDataFolder!);
          if (!await userDataDirectory.exists()) {
            await userDataDirectory.create(recursive: true);
          }
        }
      }

      // 在原生创建前捕获不可变代理快照：若创建挂起期间 _desiredProxyUrl 变更为新值，
      // 创建完成后 _activeProxyUrl 必须反映真实创建参数，确保 proxyRestartRequired 准确告警。
      final createProxyUrl = _desiredProxyUrl;

      // 动态 SVG 等帖子内容会频繁创建/销毁 CompositionController。WebView2
      // 默认会为这些 data 页面保留大量独立 renderer，实机曾累计到 20+
      // 个存活进程并拖慢系统消息泵。限制的是 renderer 数量，不影响浏览器、
      // GPU、网络服务等基础子进程；6 个也足够登录/CF 与帖子内容并行。
      final browserArguments = <String>['--renderer-process-limit=6'];
      if (createProxyUrl != null) {
        browserArguments.add('--proxy-server=$createProxyUrl');
      }
      final additionalBrowserArguments = browserArguments.join(' ');
      final envSettings = WebViewEnvironmentSettings(
        userDataFolder: _userDataFolder,
        additionalBrowserArguments: additionalBrowserArguments,
      );

      final createOverride = debugCreateEnvironmentOverride;
      _environment = createOverride != null
          ? await createOverride(envSettings)
          : await WebViewEnvironment.create(settings: envSettings);
      _activeProxyUrl = createProxyUrl;
      _syncProxyRestartRequired();
      if (createOverride == null && _environment != null) {
        _cookieManager = CookieManager.instance(
          webViewEnvironment: _environment,
        );
      }

      debugPrint(
        '[WebViewEnv] Windows WebView2 environment initialized: '
        'userDataFolder=$_userDataFolder'
        '${createProxyUrl != null ? ', proxy=$_activeProxyUrl' : ''}, '
        'rendererLimit=6',
      );
    } catch (e, stackTrace) {
      debugPrint('[WebViewEnv] Windows environment init failed: $e');
      debugPrintStack(
        label: '[WebViewEnv] initialize stack',
        stackTrace: stackTrace,
      );
      _environment = null;
      _cookieManager = null;
      _activeProxyUrl = null;
      _syncProxyRestartRequired();
      _initializeFuture = null;
    }
  }
}
