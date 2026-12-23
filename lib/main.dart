import 'dart:async';
import 'dart:io';

import 'modules/mini_apps/mini_app_window_app.dart';

import 'package:catcher_2/catcher_2.dart';
import 'package:chinese_font_library/chinese_font_library.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart' show SemanticsNode, SemanticsTag;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:native_animated_image/native_animated_image.dart'
    show NativeAnimatedImageProvider;
import 'package:window_manager/legacy.dart';
import 'package:flutter_acrylic/flutter_acrylic.dart' as acrylic;
import 'package:flutter_acrylic/macos/converters/window_effect_to_material_converter.dart'
    show WindowEffectToMaterialConverter;
// flutter_acrylic 1.1.4 在 macOS 分支未返回/await WindowManipulator 的 Future；
// 直接调用底层公开接口确保 macOS 同样按真实平台完成结果驱动去重与失败重试。
// ignore: depend_on_referenced_packages
import 'package:macos_window_utils/window_manipulator.dart'
    show WindowManipulator;

import 'pages/topics_page.dart';
import 'pages/data_management_page.dart';
import 'providers/discourse_providers.dart';
import 'providers/selected_topic_provider.dart';
import 'providers/locale_provider.dart';
import 'widgets/ai/builtin_presets_factory.dart';
import 'providers/message_bus_providers.dart';
import 'providers/chat/chat_notification_alert_provider.dart';
import 'services/auth_issue_notice_service.dart';
import 'services/crash_context_reporter.dart';
import 'providers/app_state_refresher.dart';
import 'services/highlighter_service.dart';
import 'services/launch_splash_handoff.dart';
import 'widgets/common/notification_icon_button.dart';
import 'widgets/common/app_glass_settings.dart';

import 'package:common_ui/common_ui.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'services/network/cookie/csrf_token_service.dart';
import 'services/network/system_proxy_service.dart';
import 'services/network/cookie/cookie_devtools_extension.dart';
import 'services/network/cookie/cookie_jar_service.dart';
import 'services/network/cookie/cookie_store_observer.dart';
import 'services/network/adapters/core_fallback_service.dart';
import 'services/network/core/net_core_bindings.dart';
import 'services/local_notification_service.dart';
import 'services/data_management/cache_size_service.dart';
import 'services/discourse_cache_manager.dart';
import 'services/render_backend_service.dart';
import 'services/toast_service.dart';

import 'l10n/s.dart';

import 'services/network/doh/network_settings_service.dart';
import 'services/network/edge_select/edge_select_service.dart';
import 'services/network/network_lifecycle_coordinator.dart';
import 'services/network/proxy/proxy_settings_service.dart';
import 'services/network/webview/webview_adapter_settings_service.dart';
import 'services/eruda_settings_service.dart';
import 'services/network/vpn_auto_toggle_service.dart';
import 'services/network/doh_proxy/proxy_certificate.dart';
import 'services/cf_challenge_logger.dart';
import 'services/browser_trust_coordinator.dart';
import 'services/fonts/font_catalog.dart';
import 'services/fonts/font_download_service.dart';
import 'services/update_service.dart';
import 'widgets/fonts/font_migration_dialog.dart';
import 'widgets/festival_greeting.dart';
import 'services/update_checker_helper.dart';

import 'package:fluxdo_render/fluxdo_render.dart'
    show AiContentBadge, FlattenCache, ParagraphLayoutCache, FluxdoRenderShapes, SpoilerShader;

import 'services/clipboard_topic_link_service.dart';
import 'services/deep_link_service.dart';
import 'modules/metaverse/plugin/metaverse_plugin_file_service.dart';
import 'services/windows_protocol_registrar_stub.dart'
    if (dart.library.ffi) 'services/windows_protocol_registrar_io.dart';
import 'services/background/background_notification_service.dart';
import 'services/message_bus_service.dart';
import 'services/connectivity_service.dart';
import 'services/log/json_file_handler.dart';
import 'services/log/filtered_catcher_logger.dart';
import 'services/log/log_writer.dart';
import 'services/download_service.dart';
import 'services/migration_service.dart';
import 'services/navigation/app_route_observer.dart';
import 'services/navigation/back_exit_guard.dart';
import 'services/navigation/keyboard_focus_guard.dart';
import 'services/window_state_service.dart';
import 'services/webview_settings.dart';
import 'services/windows_webview_environment_service.dart';
import 'services/user_presence_service.dart';
import 'models/user.dart';
import 'constants.dart';
import 'providers/connectivity_provider.dart';
import 'utils/app_scroll_behavior.dart';
import 'utils/dialog_utils.dart';
import 'utils/frame_jank_monitor.dart';
import 'utils/hashtag_handlers.dart';
import 'utils/idle_task.dart';
import 'utils/image_decode_gate.dart';
import 'widgets/post/post_item/render_parse_cache.dart';
import 'utils/scroll_busy_signal.dart';
import 'theme/app_theme.dart';
import 'theme/festival_calendar.dart';
import 'theme/shape_presets.dart';
import 'theme/theme_registry.dart';
import 'theme/theme_resolver.dart';
import 'theme/theme_style.dart';
import 'widgets/common/app_background_layer.dart';
import 'widgets/common/paper_texture.dart';
import 'widgets/common/theme_decor.dart';
import 'widgets/common/theme_scene_background.dart';
import 'widgets/layout/immersive_insets_hold.dart';
import 'theme/app_background.dart';
import 'utils/time_utils.dart';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_model_manager/ai_model_manager.dart';

import 'services/app_logger.dart';
import 'services/network/adapters/platform_adapter.dart';
import 'providers/preferences_provider.dart';
import 'providers/theme_provider.dart';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:video_player_media_kit/video_player_media_kit.dart';

import 'services/audio/just_audio_gst.dart';
import 'widgets/preheat_gate.dart';
import 'widgets/onboarding_gate.dart';
import 'widgets/layout/adaptive_scaffold.dart';
import 'widgets/layout/adaptive_navigation.dart';
import 'widgets/esc_fallback_observer.dart';
import 'widgets/layout/master_detail_layout.dart';
import 'widgets/layout/pane_projection_back_scope.dart';
import 'widgets/notification/notification_quick_panel.dart';
import 'widgets/topic/category_drawer.dart' show CategoryDrawerHost;
import 'widgets/read_later/read_later_bubble.dart';
import 'widgets/browser/browser_dock_host.dart';
import 'modules/mini_apps/mini_app_tab_session.dart';
import 'modules/mini_apps/mini_app_runner_page.dart';
import 'modules/mini_apps/mini_app_icon.dart';
import 'services/browser_tabs.dart';
import 'services/navigation/browser_dock_observer.dart';
import 'pages/webview_page.dart';
import 'navigation/nav_action_bus.dart';
import 'navigation/nav_entry.dart';
import 'navigation/nav_entry_registry.dart';
import 'navigation/nav_entries_provider.dart';
import 'modules/metaverse/plugin/providers/metaverse_plugin_providers.dart' show metaverseTaskDriverProvider;
import 'modules/metaverse/metaverse_link_router.dart' show metaverseLinkDefaultsProvider;
import 'modules/metaverse/market/metaverse_update_provider.dart';
import 'navigation/navigation_activity_scope.dart';
import 'providers/read_later_provider.dart';
import 'providers/shortcut_provider.dart';
import 'widgets/keyboard_shortcut_handler.dart';
import 'utils/platform_utils.dart';
import 'utils/discourse_url_parser.dart';

/// 应用 Android 屏幕刷新率偏好。
/// 偏好值 0 表示跟随系统（auto），非 0 则按目标刷新率从 supported 中选最匹配的 mode。
/// 失败不阻塞启动。
Future<void> _applyAndroidDisplayMode(SharedPreferences prefs) async {
  final targetRate = prefs.getInt('pref_display_mode_refresh_rate') ?? 0;
  try {
    if (targetRate == 0) {
      await FlutterDisplayMode.setPreferredMode(DisplayMode.auto);
      return;
    }
    final modes = await FlutterDisplayMode.supported;
    final active = await FlutterDisplayMode.active;
    // 优先选分辨率匹配 active 的相同刷新率 mode；否则退化为任意分辨率
    final matches = modes
        .where((m) => m.refreshRate.round() == targetRate)
        .toList();
    if (matches.isEmpty) {
      await FlutterDisplayMode.setPreferredMode(DisplayMode.auto);
      return;
    }
    final picked = matches.firstWhere(
      (m) => m.width == active.width && m.height == active.height,
      orElse: () => matches.first,
    );
    await FlutterDisplayMode.setPreferredMode(picked);
  } catch (e) {
    debugPrint('[Main] 应用屏幕刷新率失败: $e');
  }
}

// Android 新版嵌入层通过 FlutterEngineGroup 按根库函数名启动子引擎，
// 不读取 Activity 的 libraryUri。入口必须实际声明在 main.dart 中。
@pragma('vm:entry-point')
Future<void> androidMiniAppWindowMain() async {
  await miniAppWindowMain();
}

// 桌面窗口恢复仍与 WindowStateService 共用 window_manager 的兼容接口。
// ignore: deprecated_member_use
final _desktopWindowManager = windowManager;

/// 冷启动首帧前后任务编排器：
/// - 首帧前必需任务用 `Future.wait` 并行完成（主题、字体、语言、桌面窗口、基础网络栈）；
/// - 非首帧必需任务统一推迟至首帧光栅化后并行后台执行，绝不阻塞 `runApp()`。
@visibleForTesting
Future<void> runStartupBootstrap({
  required List<Future<void> Function()> preFirstFrameTasks,
  required FutureOr<void> Function() launchApp,
  required Future<void> firstFrameReady,
  required List<Future<void> Function()> postFirstFrameTasks,
  Duration firstFrameFallbackTimeout = const Duration(seconds: 3),
}) async {
  if (preFirstFrameTasks.isNotEmpty) {
    await Future.wait([for (final task in preFirstFrameTasks) task()]);
  }
  await launchApp();
  if (postFirstFrameTasks.isEmpty) return;
  unawaited(() async {
    await Future.any([
      firstFrameReady,
      Future<void>.delayed(firstFrameFallbackTimeout),
    ]);
    await Future.wait([
      for (final task in postFirstFrameTasks)
        () async {
          try {
            await task();
          } catch (e, s) {
            debugPrint('[Main] 首帧后后台初始化任务失败（忽略）: $e\n$s');
          }
        }(),
    ]);
  }());
}

Future<void> _configureInitialLocale(SharedPreferences prefs) async {
  final savedLocale = prefs.getString('pref_locale');
  if (savedLocale != null && savedLocale != 'system') {
    final parts = savedLocale.split('_');
    AiL10n.configureLocale(
      Locale(parts[0], parts.length > 1 ? parts[1] : null),
    );
    await LocaleSettings.setLocaleRaw(savedLocale);
  } else {
    await LocaleSettings.useDeviceLocale();
  }
}

Future<void> _initializeDesktopWindow(SharedPreferences prefs) async {
  await acrylic.Window.setEffect(
    effect: Platform.isMacOS
        ? acrylic.WindowEffect.sidebar
        : Platform.isWindows
        ? acrylic.WindowEffect.mica
        : acrylic.WindowEffect.disabled,
  );
  final isVisible = await _desktopWindowManager.isVisible();
  await _desktopWindowManager.setPreventClose(true);
  // 立即开始监听窗口事件，确保在 OnboardingPage/PreheatGate 等
  // MainPage 尚未挂载的阶段也能正常响应窗口关闭
  WindowStateService.instance.startListening();
  if (isVisible) {
    // 窗口已可见（热重启，或原生隐藏启动未生效的兜底路径）：
    // macOS 走 restore() 读取并应用保存的窗口状态——attach() 只刷新
    // 最大化缓存不读状态文件，曾导致 macOS 冷启动永远回到 XIB 默认
    // 位置；Windows/Linux 可见说明状态已恢复过，attach 即可。
    if (Platform.isMacOS) {
      await WindowStateService.instance.restore(prefs);
    } else {
      await WindowStateService.instance.attach(prefs);
    }
    if (Platform.isLinux) {
      await _desktopWindowManager.focus();
    }
  } else {
    // 冷启动：窗口保持隐藏，推迟到 Flutter 首帧光栅化后再恢复位置并显示，
    // 避免 main() 后续初始化（迁移/网络栈等）期间露出空白窗口。
    // Future.any 兜底：极端情况下首帧迟迟未到时也要把窗口显示出来。
    unawaited(() async {
      await Future.any([
        WidgetsBinding.instance.waitUntilFirstFrameRasterized,
        Future.delayed(const Duration(seconds: 3)),
      ]);
      await _desktopWindowManager.waitUntilReadyToShow(null, () async {
        await WindowStateService.instance.restore(prefs);
        if (Platform.isLinux) {
          await _desktopWindowManager.focus();
        }
      });
    }());
  }
}

Future<void> _applyPortraitLock(SharedPreferences prefs) async {
  final portraitLock = prefs.getBool('pref_portrait_lock') ?? false;
  if (!portraitLock) return;
  PreferencesNotifier.isPortraitLocked = true;
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
}

Future<void> _initializeAndroidCrashlytics(SharedPreferences prefs) async {
  final crashlyticsEnabled = prefs.getBool('pref_crashlytics') ?? true;
  var crashContextEnabled = false;
  try {
    await const MethodChannel(
      'com.github.lingyan000.fluxdo/crashlytics',
    ).invokeMethod<void>('setCrashlyticsEnabled', {
      'enabled': crashlyticsEnabled,
    });
    crashContextEnabled = crashlyticsEnabled;
  } catch (error) {
    // 崩溃上报不可用时不影响正常运行。
    debugPrint('[Main] Crashlytics 初始化失败: $error');
  }
  // 跟随同一开关:关闭时导航上下文也不再上报
  CrashContextReporter.setEnabled(crashContextEnabled);
}

Future<void> _initializeNetworkBeforeRunApp(SharedPreferences prefs) async {
  // 初始连通性检查不依赖迁移与网络配置，提前并行发起以缩短串行等待链。
  final connectivityFuture = () async {
    try {
      return await ConnectivityService.safeCheckConnectivity();
    } catch (e) {
      debugPrint('[Main] 初始连通性检测失败: $e');
      return null;
    }
  }();

  // 数据迁移：在所有依赖 prefs 的网络相关服务启动之前执行
  await MigrationService.runAll(prefs);

  // 依赖 prefs 的网络配置并行初始化
  await Future.wait([
    CoreFallbackService.instance.initialize(prefs),
    ProxySettingsService.instance.initialize(prefs),
    WebViewAdapterSettingsService.instance.initialize(prefs),
    ErudaSettingsService.instance.initialize(prefs),
  ]);

  // Windows 的系统代理必须先于网络核心读取，核心才能按
  // 「应用代理 > 系统代理 > 直连」选择首次启动的上游出口。
  if (Platform.isWindows) {
    SystemProxyService.instance.start();
  }
  if (WindowsWebViewEnvironmentService.instance.isSupported) {
    WindowsWebViewEnvironmentService.instance.beginStartupProxyDecision();
  }
  try {
    await NetworkSettingsService.instance.initialize(
      prefs,
      deferWebViewEnvironmentStart: true,
    );

    VpnAutoToggleService.instance.initialize(prefs);
    try {
      final initialConnectivity = await connectivityFuture;
      if (initialConnectivity != null) {
        await VpnAutoToggleService.instance.syncInitialState(
          initialConnectivity,
          deferWebViewEnvironment: true,
        );
      }
    } catch (e) {
      debugPrint('[Main] 初始 VPN 状态同步失败: $e');
    }
  } finally {
    WindowsWebViewEnvironmentService.instance.completeStartupProxyDecision();
  }

  // 待 NetworkSettingsService 与 VpnAutoToggleService 的最终代理决策全部落定后，
  // 再按最终代理以非阻塞后台单飞创建 Windows WebView2 Environment，既不阻塞首帧
  // 也不因中间态代理提前固化 Environment。
  if (WindowsWebViewEnvironmentService.instance.isSupported) {
    unawaited(WindowsWebViewEnvironmentService.instance.initialize());
  }

  // 必须等 DoH / 系统代理 / VPN 自动切换全部落定后再预热 Cookie。
  BrowserTrustCoordinator.instance.prepareStartup(reason: 'startup');

  // 初始化下载服务（纯同步构造 Dio，依赖网络栈已就绪）
  DownloadService().initialize();

  // 提前触发预加载数据请求，与 runApp 并行执行。
  // PreheatGate 中的 ensurePreloaded() 会复用这个已在进行的请求。
  unawaited(
    BrowserTrustCoordinator.instance
        .ensurePreloaded(reason: 'startup')
        .catchError((Object _) {}),
  );
}

Future<void> main(List<String> arguments) async {
  // 自定义 binding:接管标准图片解码入口,全局限制解码并发(= 限制
  // Impeller 纹理上传并发,图密话题快滚 raster 尖峰的对症闸门,
  // 见 image_decode_gate.dart)。
  FluxdoWidgetsBinding.ensureInitialized();
  // 仅对显式标记的滚动区域去除切换 IgnorePointer 时的重复语义更新。
  if (Platform.isAndroid) {
    SemanticsNode.actionBlockingUpdateScope = const SemanticsTag('FluxDO.scroll');
  }
  // 子引擎只启动完整的微应用运行页，不重复启动消息总线、通知和网络核心。
  if (await startMiniAppWindow()) return;
  MetaversePluginFileService.instance.initialize(arguments);

  // 原生依赖和随包字体的许可不在 pub 自动收集范围内，打开许可页时再读取。
  LicenseRegistry.addLicense(() async* {
    const directory = 'assets/licenses/';
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    for (final path in manifest.listAssets()) {
      if (!path.startsWith(directory) || !path.endsWith('.txt')) continue;
      final name = path.substring(directory.length, path.length - 4);
      yield LicenseEntryWithLineBreaks([name], await rootBundle.loadString(path));
    }
  });

  // just_audio 不自带 Windows/Linux 实现,必须在创建 AudioPlayer 前注册
  // 后端,否则会落回不存在的 MethodChannel 实现。两平台后端不同:
  // - Windows: MediaKit(libmpv-2.dll 随 media_kit_libs_windows_video 打包,
  //   与视频后端共用同一份 dll);
  // - Linux: GStreamer 桥(见 just_audio_gst.dart 注释;音频不改走 mpv,
  //   GStreamer 桥已稳定,换后端无收益)。
  if (!kIsWeb && Platform.isLinux) {
    JustAudioGst.registerWith();
  } else {
    JustAudioMediaKit.ensureInitialized(linux: false);
  }

  // video_player 官方无 Windows/Linux 后端,两平台桥接到 media_kit(libmpv),
  // 必须先于任何 VideoPlayerController 创建。其余平台维持官方后端。
  // Linux 运行期 dlopen libmpv.so.2 失败时,controller.initialize() 抛错,
  // 走播放器的错误卡兜底(「用浏览器打开」),不影响其他功能。
  if (!kIsWeb && (Platform.isWindows || Platform.isLinux)) {
    VideoPlayerMediaKit.ensureInitialized(windows: true, linux: true);
  }

  // Rust 动图管线的首帧(挂载瞬态的裸 RGBA 上传,不经 binding)注入
  // 同一个闸门,与标准路径统一错峰;播放中的后续帧不过闸。
  NativeAnimatedImageProvider.firstFrameGate = ImageDecodeGate.run;

  // FlattenCache / ParagraphLayoutCache miss 的成本上报 span 账单
  // (flat:/tlay: 前缀,与 parse:/lay:/pnt: 同一管道;监控关闭时
  // noteSpan 空操作)。tlay:miss 大量出现 = 直绘布局缓存失效异常。
  FlattenCache.profileHook = (micros) {
    FrameJankMonitor.noteSpan('flat:miss', micros);
  };
  ParagraphLayoutCache.profileHook = (micros) {
    FrameJankMonitor.noteSpan('tlay:miss', micros);
  };

  // 触摸重采样已定案关闭(回归框架默认 false)。曾为治"120Hz 触摸 ×
  // 60Hz 显示"的滚动微抖开启(96a94f1),但 SDK 的重采样偏移是按 60Hz
  // 最坏情况校准的固定 -38ms(gestures/binding.dart _defaultSamplingOffset,
  // 不随刷新率缩放),高刷设备上触摸位置年龄 ≈46ms(≈5.5 帧),延迟代价
  // 远超平滑收益——这正是"比原生/其他 Flutter 应用不跟手"的主导项。
  // 微抖若在低触摸采样率机型复发,回滚方式:
  //   GestureBinding.instance.resamplingEnabled = true;
  //   GestureBinding.instance.samplingOffset = const Duration(milliseconds: -15);
  // (offset 按实际刷新率换算,勿吃 -38 默认值。)

  // 掉帧监控:debug/profile 无条件启用;release 由"性能诊断"设置开关
  // 控制(见下方 prefs 读取处)。Logcat 过滤 "JANK",或在设置 → 性能诊断
  // 页内直接查看与导出。不要用开着 DevTools Performance 页的体感判断
  // 卡顿(观察者效应)。
  if (!kReleaseMode) {
    FrameJankMonitor.start();
  }

  // Widget 级 build profiling 会为每次 build 写 Timeline 事件,对多楼层
  // 首建场景有明显观察者效应。默认关闭;需要深度归因时通过
  // --dart-define=FLUXDO_PROFILE_WIDGET_BUILDS=true 临时开启。
  const profileWidgetBuilds = bool.fromEnvironment(
    'FLUXDO_PROFILE_WIDGET_BUILDS',
  );
  if (!kReleaseMode && profileWidgetBuilds) {
    debugProfileBuildsEnabled = true;
  }

  // Release 模式下禁用 debugPrint 输出：全项目有数百处 debugPrint 调试输出，
  // 它们在 release 下默认仍会写 logcat/console，徒增 I/O 开销。
  // 需要持久化的日志统一走 AppLogger（落盘到统一 JSONL）。
  if (kReleaseMode) {
    debugPrint = (String? message, {int? wrapWidth}) {};
  }

  // Flutter ImageCache 默认 100 MB / 1000 项。两个上限任一超过就 LRU evict。
  //
  // sticker / emoji 场景非常吃缓存:用户订阅 10+ 个表情包 group(每 group
  // 100-300 张)+ Discourse 自带几千个 emoji + 头像 + 贴内图,加起来很容易
  // 超过 5000 项,触发 LRU evict 后滚回去就要重新解码,用户感知卡顿。
  //
  // 256 MB / 30000 项:emoji thumbnail(64px)~16 KB、sticker thumbnail
  // (160px)~100 KB,256 MB 足够装下"全部 emoji + 几个 sticker group +
  // 当前贴图"。之前调过 800 MB,但中端 Android 机上内存压力换来系统级
  // GC / LMK 卡顿,得不偿失 —— 磁盘 PNG 缩略图缓存命中本来就是毫秒级,
  // evict 的重解成本远比内存压力的代价低。
  PaintingBinding.instance.imageCache.maximumSizeBytes = 256 * 1024 * 1024;
  PaintingBinding.instance.imageCache.maximumSize = 30000;

  // 启用 Edge-to-Edge 模式（小白条沉浸式）
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  // Android：临时关闭 WebView DevTools 调试，停用原生 CDP 链路
  if (Platform.isAndroid) {
    InAppWebViewController.setWebContentsDebuggingEnabled(false);
  }

  // 阶段 1：仅并行执行首帧必需且无 prefs 依赖的初始化。
  // 非首帧必需项（TZDB、WebView UA 校验、LogWriter、安全存储 CSRF、
  // Workmanager、WebView 调试工具、Windows 协议注册）统一移至首帧后，
  // 彻底消除冷启动 runApp() 前阻塞链。
  final stage1Futures = <Future<dynamic>>[
    SharedPreferences.getInstance(),
    // 内置固定配色主题（JSON 资产），需在 themeProvider 首次读取前就绪
    ThemeRegistry.loadBuiltins(),
    // 可下载字体目录（随包内置），字体注册依赖它
    FontCatalog.load(),
    // 节日表（随包内置），节日主题判定依赖它
    FestivalCalendar.load(),
    // 启动页首帧要知道原生启动屏是否已画过 logo（Android 13+ 描线交接）
    LaunchSplashHandoff.init(),
    // 迁移与首批预加载请求前置依赖 CookieJar / MITM 证书
    CookieJarService().initialize(),
    ProxyCertificate.initialize(),
    if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) ...[
      _desktopWindowManager.ensureInitialized(),
      acrylic.Window.initialize(),
    ],
  ];
  final stage1Results = await Future.wait(stage1Futures);
  final prefs = stage1Results[0] as SharedPreferences;

  // 同步极速恢复持久化缓存 UA（命中直接用真实 UA，未命中/系统升级用默认 UA），
  // 绝不在 runApp() 前启动 HeadlessInAppWebView；真实 UA 校验在首帧后后台单飞完成。
  AppConstants.initUserAgentFromCache(prefs);

  // release 下按设置开关启用性能监控(debug/profile 已在上方无条件启用)
  if (kReleaseMode && (prefs.getBool(FrameJankMonitor.prefKey) ?? false)) {
    FrameJankMonitor.start();
  }

  final developerMode = prefs.getBool('developer_mode') ?? false;
  CfChallengeLogger.setEnabled(developerMode);
  // 开发者模式下 debug 级日志落盘（高频追踪信息）
  AppLogger.setVerbose(developerMode);
  // 未初始化 Android Crashlytics 前默认关闭导航上下文上报，首帧后按原生回调更新
  CrashContextReporter.setEnabled(false);

  // v0.4.0: 注册 Cookie 引擎 DevTools service extensions (仅 debug/profile 模式)
  // 设计依据: docs/cookie-sync-design-v0.4.0.md §11.4
  CookieDevtoolsExtension.instance.register();

  // v0.4.0 Phase B: 启动 WV cookie store 外部变化观察
  // Apple 平台依赖 native WKHTTPCookieStoreObserver 自动触发,
  // Android 由 WV onLoadStop 等 hook 主动调 notifyExternalChange()。
  CookieStoreObserver.instance.attach();

  // 纯内存同步注入（零 I/O）
  installHashtagHandlers();
  AiContentBadge.descriptionOf = (context) => context.l10n.editor_aiDescription;
  AiToastDelegate.configure((message, {type = AiToastType.info}) {
    switch (type) {
      case AiToastType.success:
        ToastService.showSuccess(message);
      case AiToastType.error:
        ToastService.showError(message);
      case AiToastType.info:
        ToastService.showInfo(message);
    }
  });
  // 把 ai_model_manager 包内的诊断日志桥接到主应用 AppLogger,
  // 让 release 模式下也能写到日志文件供反馈用户提交排查。
  AiPackageLogger.handler = (level, tag, message) {
    switch (level) {
      case 'error':
        AppLogger.error(message, tag: tag);
      case 'warning':
        AppLogger.warning(message, tag: tag);
      default:
        AppLogger.info(message, tag: tag);
    }
  };

  // 过滤 Flutter 框架已知 bug（https://github.com/flutter/flutter/issues/115787）
  // SelectionArea + CustomScrollView 拖选时触发的断言错误，仅 debug 模式出现
  bool filterKnownFrameworkBugs(Report report) {
    final error = report.error;
    if (error is AssertionError &&
        error.message?.toString().contains(
              'Drag target size is larger than scrollable size',
            ) ==
            true) {
      return false;
    }
    return true;
  }

  // 配置 Catcher2 全局异常捕获
  final debugConfig = Catcher2Options(
    SilentReportMode(),
    [ConsoleHandler(), JsonFileHandler()],
    handlerTimeout: 10000,
    filterFunction: filterKnownFrameworkBugs,
    logger: FilteredCatcherLogger(),
  );
  final releaseConfig = Catcher2Options(
    SilentReportMode(),
    [JsonFileHandler()],
    handlerTimeout: 10000,
    filterFunction: filterKnownFrameworkBugs,
    logger: FilteredCatcherLogger(),
  );

  // 阶段 2（首帧前并行）→ 启动首帧 → 首帧光栅化后执行全部非首帧必需后台初始化
  await runStartupBootstrap(
    preFirstFrameTasks: [
      () => AuthIssueNoticeService.instance.initialize(prefs),
      // 已下载字体：扫描安装目录并在首帧前注册已选字体，避免先闪系统字体
      () async {
        await FontDownloadService.instance.initialize(prefs);
        await ThemeNotifier.preloadFonts(prefs);
      },
      // 语言配置：首帧前完成，避免先闪默认语言再切换
      () => _configureInitialLocale(prefs),
      if (Platform.isMacOS || Platform.isWindows || Platform.isLinux)
        () => _initializeDesktopWindow(prefs),
      if (Platform.isIOS || Platform.isAndroid)
        () => _applyPortraitLock(prefs),
      () => _initializeNetworkBeforeRunApp(prefs),
    ],
    launchApp: () {
      Catcher2(
        navigatorKey: navigatorKey,
        rootWidget: ProviderScope(
          // 禁用 Riverpod 3 默认的自动重试机制
          // 默认会对所有失败的异步 provider 指数退避重试 10 次，
          // 在网络不通时会造成大量无意义的重复请求
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            aiSharedPreferencesProvider.overrideWithValue(prefs),
            aiDialogPresenterProvider.overrideWithValue(showAppDialog),
            aiBottomSheetPresenterProvider.overrideWithValue(
              showAppBottomSheet,
            ),
            aiDioAdapterFactoryProvider.overrideWithValue(
              createExternalHttpAdapter,
            ),
            // 内置 PromptPreset 列表：在 override 函数内 watch localeProvider，
            // locale 切换时整个 builtInPresetsProvider 重建 → 下游
            // promptPresetListProvider 的 StateNotifier 重新构造 → preset i18n
            // 文本随之刷新。
            builtInPresetsProvider.overrideWith((ref) {
              ref.watch(localeProvider);
              return BuiltInPresetsFactory.create();
            }),
          ],
          child: const MainApp(),
        ),
        debugConfig: debugConfig,
        releaseConfig: releaseConfig,
        profileConfig: releaseConfig,
        enableLogger: kDebugMode,
      );
    },
    firstFrameReady: WidgetsBinding.instance.waitUntilFirstFrameRasterized,
    postFirstFrameTasks: [
      // 日志落盘与启动日志（LogWriter 初始化前的日志已自动缓存在内存中，init 后自动 flush）
      () async {
        await LogWriter.init();
        // 网络核心在首帧前就初始化了，那时日志还没就绪、核心日志回调没有绑上。
        // 这里补绑，否则核心的建连、选址、DNS 日志只进系统日志，导出的应用日志里没有。
        NetCoreBindings.instance.ensureLoggingBound();
        LogWriter.instance.write({
          'timestamp': DateTime.now().toIso8601String(),
          'level': 'info',
          'type': 'lifecycle',
          'event': 'app_start',
          'message': '应用启动',
        });
      },
      // 完整时区库（latest_all）与设备本地时区首帧后后台初始化（首帧前按需懒加载兜底，0ms 阻塞）
      () => TimeUtils.initialize(),
      // 后台单飞校验刷新真实 WebView UA（变更时更新持久化缓存、内存与已注册 Dio headers）
      () async {
        await AppConstants.refreshUserAgentInBackground(prefs: prefs);
      },
      // 安全存储恢复 CSRF（首页预加载 skipCsrf 且会从 HTML 提取最新 token）
      () => CsrfTokenService().init(),
      // 后台通知与 Workmanager 仅在退后台时使用
      () => BackgroundNotificationService().initialize(),
      // 仅预热已启用的 WebView 调试工具
      () => WebViewSettings.preloadScripts(),
      // 语法高亮与本地通知权限预热（分别 await，由编排器统一隔离异常）
      () => HighlighterService.instance.initialize(),
      () => LocalNotificationService().initialize(),
      if (Platform.isWindows) () => ensureWindowsProtocolsRegistered(),
      if (Platform.isAndroid) () => _initializeAndroidCrashlytics(prefs),
      if (Platform.isAndroid) () => _applyAndroidDisplayMode(prefs),
      if (prefs.getBool('pref_clear_cache_on_exit') == true)
        () async {
          await BlobImageCache.clearAll();
          await CacheSizeService.deleteImageCacheDirs();
        },
      // 后台维护:迁移 trash 目录清扫(v7/v8 rename 出来的待删区)+
      // blob 缓存过期扫描(24h 节流)。首帧渲染完 + 60s 空闲后跑,
      // 返回真实 Future 使异常统一进入编排器 catch 隔离。
      () async {
        await Future<void>.delayed(const Duration(seconds: 60));
        await MigrationService.purgeTrash();
        await BlobImageCache.sweep(prefs);
      },
    ],
  );
}

/// 只给 textTheme/primaryTextTheme 注入中文 fallback，保留 ThemeData 原本的
/// fontFamily 与 weight 配置（避免覆盖 Android OEM 字体导致视觉变粗）。
///
/// 已有 fallback 的样式（主题的宋体 / 等宽标题）保留原链，系统中文字体接在后面。
ThemeData _withChineseFallback(ThemeData base) {
  final fallback = SystemChineseFont.fontFamilyFallback;
  TextStyle? merge(TextStyle? style) => style?.copyWith(
    fontFamilyFallback: [...?style.fontFamilyFallback, ...fallback],
  );
  TextTheme apply(TextTheme t) => t.copyWith(
    displayLarge: merge(t.displayLarge),
    displayMedium: merge(t.displayMedium),
    displaySmall: merge(t.displaySmall),
    headlineLarge: merge(t.headlineLarge),
    headlineMedium: merge(t.headlineMedium),
    headlineSmall: merge(t.headlineSmall),
    titleLarge: merge(t.titleLarge),
    titleMedium: merge(t.titleMedium),
    titleSmall: merge(t.titleSmall),
    bodyLarge: merge(t.bodyLarge),
    bodyMedium: merge(t.bodyMedium),
    bodySmall: merge(t.bodySmall),
    labelLarge: merge(t.labelLarge),
    labelMedium: merge(t.labelMedium),
    labelSmall: merge(t.labelSmall),
  );
  return base.copyWith(
    textTheme: apply(base.textTheme),
    primaryTextTheme: apply(base.primaryTextTheme),
  );
}

/// 页面背景构建器需保持同一实例：[PageBackgroundScope] 按引用比较，
/// 换实例会通知所有路由重建背景（顶层函数的引用恒定）。
final _tiledBackgrounds = <TextureStyle, WidgetBuilder>{};

WidgetBuilder _tileBuilder(TextureStyle texture) =>
    _tiledBackgrounds[texture] ??= (context) => PaperBackground(
      color: Theme.of(context).colorScheme.surface.withValues(alpha: 1),
      grain: texture == TextureStyle.grain,
    );

final Map<ThemeScene, WidgetBuilder> _sceneBackgrounds = {};

WidgetBuilder _sceneBackgroundBuilder(ThemeScene scene) =>
    _sceneBackgrounds[scene] ??= (context) => ThemeSceneBackground(
      scene: scene,
      scheme: Theme.of(context).colorScheme,
    );

(AppBackground, WidgetBuilder)? _userBackground;

WidgetBuilder _userBackgroundBuilder(AppBackground background) {
  final cached = _userBackground;
  if (cached != null && identical(cached.$1, background)) return cached.$2;
  Widget builder(BuildContext _) => AppBackgroundLayer(background: background);
  _userBackground = (background, builder);
  return builder;
}

final _routeInteractionObserver = RouteInteractionObserver();

typedef WindowEffectApplier =
    Future<void> Function({
      required acrylic.WindowEffect effect,
      required Color color,
      required bool dark,
    });

typedef MacOSBrightnessApplier = Future<void> Function({required bool dark});

typedef _WindowEffectParams = ({
  acrylic.WindowEffect effect,
  Color color,
  bool dark,
});

/// 桌面窗口效果参数去重器。
///
/// `MaterialApp.builder` 在 `AnimatedTheme` 过渡期间每帧都会被调用，
/// 相同的 `(effect, color, dark)` 或 `dark` 不重复跨平台通道调用原生接口。
/// 仅在调用成功且代际匹配时写入已生效状态；失败时清在途状态允许后续同参重试，
/// 乱序晚到的旧请求不会覆盖新请求的状态。
@visibleForTesting
class WindowEffectDeduplicator {
  WindowEffectDeduplicator({
    WindowEffectApplier? applyEffect,
    MacOSBrightnessApplier? applyMacOSBrightness,
  }) : _applyEffect = applyEffect ?? _defaultApplyEffect,
       _applyMacOSBrightness =
           applyMacOSBrightness ?? _defaultApplyMacOSBrightness;

  static Future<void> _defaultApplyEffect({
    required acrylic.WindowEffect effect,
    required Color color,
    required bool dark,
  }) {
    if (Platform.isMacOS) {
      final material =
          WindowEffectToMaterialConverter.convertWindowEffectToMaterial(effect);
      return WindowManipulator.setMaterial(material);
    }
    return acrylic.Window.setEffect(effect: effect, color: color, dark: dark);
  }

  static Future<void> _defaultApplyMacOSBrightness({required bool dark}) =>
      WindowManipulator.overrideMacOSBrightness(dark: dark);

  final WindowEffectApplier _applyEffect;
  final MacOSBrightnessApplier _applyMacOSBrightness;

  _WindowEffectParams? _appliedEffect;
  _WindowEffectParams? _inFlightEffect;
  int _effectGen = 0;

  bool? _appliedMacOSDark;
  bool? _inFlightMacOSDark;
  int _macOSBrightnessGen = 0;

  Future<void>? setEffect({
    required acrylic.WindowEffect effect,
    Color color = Colors.transparent,
    bool dark = true,
  }) {
    final next = (effect: effect, color: color, dark: dark);
    final effectiveTarget = _inFlightEffect ?? _appliedEffect;
    if (effectiveTarget == next) return null;
    final gen = ++_effectGen;
    // 发起新目标时原生状态即将变迁，立即清除旧已生效快照，避免后续回切失败时误判命中旧态。
    _appliedEffect = null;
    _inFlightEffect = next;
    return _runEffect(gen, next);
  }

  Future<void> _runEffect(int gen, _WindowEffectParams next) async {
    try {
      await _applyEffect(
        effect: next.effect,
        color: next.color,
        dark: next.dark,
      );
      if (gen == _effectGen) {
        _appliedEffect = next;
        _inFlightEffect = null;
      }
    } catch (_) {
      if (gen == _effectGen) {
        _appliedEffect = null;
        _inFlightEffect = null;
      }
      rethrow;
    }
  }

  Future<void>? overrideMacOSBrightness({required bool dark}) {
    final effectiveTarget = _inFlightMacOSDark ?? _appliedMacOSDark;
    if (effectiveTarget == dark) return null;
    final gen = ++_macOSBrightnessGen;
    _appliedMacOSDark = null;
    _inFlightMacOSDark = dark;
    return _runMacOSBrightness(gen, dark);
  }

  Future<void> _runMacOSBrightness(int gen, bool dark) async {
    try {
      await _applyMacOSBrightness(dark: dark);
      if (gen == _macOSBrightnessGen) {
        _appliedMacOSDark = dark;
        _inFlightMacOSDark = null;
      }
    } catch (_) {
      if (gen == _macOSBrightnessGen) {
        _appliedMacOSDark = null;
        _inFlightMacOSDark = null;
      }
      rethrow;
    }
  }

  void reset() {
    _effectGen++;
    _appliedEffect = null;
    _inFlightEffect = null;
    _macOSBrightnessGen++;
    _appliedMacOSDark = null;
    _inFlightMacOSDark = null;
  }
}

/// 修复小米 HyperOS 小窗(freeform)页面空白只剩底栏:
/// 引擎(API 35+)把 viewPaddingTop 抬到 WindowInsets captionBar
/// boundingRect.bottom(flutter/engine#54294),HyperOS 小窗上报的
/// rect 坐标系错误,padding.top 可达 600+(flutter/flutter#161086),
/// SafeArea/AppBar 内容被整体推出可视区。top padding 超过窗口
/// 高度 30% 必为异常值(真实状态栏 <100dp),钳回合理值。
///
/// 独立为子组件并仅在轻包裹节点按需判断：正常态直接透传 [child]，不创建新的
/// MediaQuery，也不触发 MaterialApp.builder 根壳或下游内容子树重建。
@visibleForTesting
class AndroidHyperOsInsetsClamp extends StatelessWidget {
  const AndroidHyperOsInsetsClamp({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.heightOf(context);
    final threshold = height * 0.3;
    final padTop = MediaQuery.paddingOf(context).top;
    final viewTop = MediaQuery.viewPaddingOf(context).top;
    if (padTop <= threshold && viewTop <= threshold) {
      return child;
    }
    return _AndroidHyperOsInsetsClampOverride(
      threshold: threshold,
      child: child,
    );
  }
}

class _AndroidHyperOsInsetsClampOverride extends StatelessWidget {
  const _AndroidHyperOsInsetsClampOverride({
    required this.threshold,
    required this.child,
  });

  final double threshold;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final padTop = mq.padding.top;
    final viewTop = mq.viewPadding.top;
    if (padTop <= threshold && viewTop <= threshold) {
      return child;
    }
    return MediaQuery(
      data: mq.copyWith(
        padding: mq.padding.copyWith(
          top: padTop > threshold ? 20.0 : padTop,
        ),
        viewPadding: mq.viewPadding.copyWith(
          top: viewTop > threshold ? 20.0 : viewTop,
        ),
      ),
      child: child,
    );
  }
}

class MainApp extends ConsumerStatefulWidget {
  const MainApp({
    super.key,
    this.windowHome,
    this.windowTitle = 'FluxDO',
    @visibleForTesting this.debugWindowEffectApplier,
    @visibleForTesting this.debugEnableDesktopWindowEffect,
  });
  final Widget? windowHome;
  final String windowTitle;
  @visibleForTesting
  final WindowEffectApplier? debugWindowEffectApplier;
  @visibleForTesting
  final bool? debugEnableDesktopWindowEffect;

  @override
  ConsumerState<MainApp> createState() => _MainAppState();
}

class _MainAppState extends ConsumerState<MainApp> {
  // JankNavObserver 给 [JANK] 日志加导航归因(debug/profile 观测用)
  // KeyboardFocusGuard 压掉浮层关闭后键盘自弹(移动端)
  // EscFallbackObserver 登记全屏页,桌面 ESC 路由级自动兜底
  // 崩溃/ANR 现场带上当前页面与最近导航轨迹(Crashlytics custom keys)
  final _jankNavObserver = JankNavObserver();
  final _escFallbackObserver = EscFallbackObserver();
  final _crashContextNavObserver = CrashContextNavObserver();
  late final List<NavigatorObserver> _navigatorObservers = [
    _routeInteractionObserver,
    browserDockObserver,
    appRouteObserver,
    contentPageRouteObserver,
    keyboardFocusGuard,
    _jankNavObserver,
    _escFallbackObserver,
    _crashContextNavObserver,
  ];
  late final _windowEffectDeduplicator = WindowEffectDeduplicator(
    applyEffect: widget.debugWindowEffectApplier,
  );

  @override
  void dispose() {
    _escFallbackObserver.detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final themeState = ref.watch(themeProvider);
    final fullscreenSwipeBack = ref.watch(
      preferencesProvider.select((p) => p.fullscreenSwipeBack),
    );
    final pageTransitionStyle = ref.watch(
      preferencesProvider.select((p) => p.pageTransitionStyle),
    );
    final predictiveBackMode = ref.watch(
      preferencesProvider.select((p) => p.predictiveBackMode),
    );
    final contentDisplayStyle = ref.watch(
      preferencesProvider.select((p) => p.contentDisplayStyle),
    );
    PredictiveBackCoordinator.instance.enabled = predictiveBackMode.isEnabled;
    ref.listen<Locale?>(localeProvider, (_, next) {
      unawaited(_syncSlangLocale(next));
    });

    return DynamicColorBuilder(
      builder: (lightDynamic, darkDynamic) {
        // 把系统动态色原始 primary 存到 ThemeState 中；
        // 明暗两套齐全才采用，缺一侧回退种子色（沿用原逻辑）
        final rawDynamicPrimary = lightDynamic != null && darkDynamic != null
            ? lightDynamic.primary
            : null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          ref.read(themeProvider.notifier).setDynamicPrimary(rawDynamicPrimary);
        });

        // 主题与纯黑/透明修饰由 ThemeResolver 合成（Material 主题默认走
        // 完整 fromSeed，表面带种子色相）。
        // 动态色路径只取系统动态色 primary 当种子，不用 OEM 原始 scheme。
        // 配色取生效主题（节日期间为节日配色），圆角与字体仍跟随用户主题
        final colorSpec = themeState.effectiveColorSpec;
        final resolvedTheme = ThemeResolver.resolve(
          spec: colorSpec,
          accentId: themeState.accentFor(colorSpec),
          mode: themeState.mode,
          black: themeState.blackEnabled,
          seed: themeState.effectiveSeedColor,
          variant: themeState.schemeVariant,
        );
        // 形状 token：注入 ThemeData，并同步给拿不到 context 的绘制代码
        final shapes = themeState.effectiveShapes;
        UiShapes.current = shapes;
        FluxdoRenderShapes.current = shapes.render;
        final lightScheme = resolvedTheme.light;
        final darkScheme = resolvedTheme.dark;

        return TranslationProvider(
          child: Builder(
            builder: (context) => MaterialApp(
              scrollBehavior: appScrollBehavior,
              navigatorKey: navigatorKey,
              navigatorObservers: _navigatorObservers,
              title: widget.windowTitle,
              locale: TranslationProvider.of(context).flutterLocale,
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              supportedLocales: AppLocaleUtils.supportedLocales,
              themeMode: resolvedTheme.mode,
              // 仅注入 fontFamilyFallback，不替换 textTheme，避免覆盖 Android OEM
              // 系统字体（chinese_font_library 自带的 ThemeData.useSystemChineseFont
              // 会强制改为 Roboto，导致字体显得比之前粗）。
              theme: _withChineseFallback(
                buildAppTheme(
                  lightScheme,
                  resolvedTheme.lightColors,
                  shapes,
                  themeState,
                  fullscreenSwipeBack: fullscreenSwipeBack,
                  pageTransitionStyle: pageTransitionStyle,
                  predictiveBackMode: predictiveBackMode,
                  pageBackground: themeState.hasPageBackground,
                  style: themeState.effectiveStyle,
                  contentDisplayStyle: contentDisplayStyle,
                ),
              ),
              darkTheme: _withChineseFallback(
                buildAppTheme(
                  darkScheme,
                  resolvedTheme.darkColors,
                  shapes,
                  themeState,
                  fullscreenSwipeBack: fullscreenSwipeBack,
                  pageTransitionStyle: pageTransitionStyle,
                  predictiveBackMode: predictiveBackMode,
                  pageBackground: themeState.hasPageBackground,
                  style: themeState.effectiveStyle,
                  contentDisplayStyle: contentDisplayStyle,
                ),
              ),
              builder: (context, child) {
                final theme = Theme.of(context);
                final brightness = theme.brightness;
                // 用户背景图优先，场景只装饰顶栏，卡片和正文保留底色。
                final scene = themeState.pageScene;
                final tile = themeState.tiledTexture;
                final WidgetBuilder? pageBackground =
                    themeState.isTransparentActive
                    ? _userBackgroundBuilder(themeState.background)
                    : scene != null
                    ? _sceneBackgroundBuilder(scene)
                    : tile != null
                    ? _tileBuilder(tile)
                    : null;
                final iconBrightness = brightness == Brightness.light
                    ? Brightness.dark
                    : Brightness.light;
                // 桌面平台：跟随应用主题明暗切换窗口效果（参数去重，避免 AnimatedTheme 逐帧跨通道调用）
                final enableDesktopWindowEffect =
                    widget.debugEnableDesktopWindowEffect ??
                    (widget.windowHome == null &&
                        (Platform.isMacOS ||
                            Platform.isWindows ||
                            Platform.isLinux));
                if (enableDesktopWindowEffect) {
                  final isDark = brightness == Brightness.dark;
                  final effect = themeState.hasPageBackground
                      // 有页面背景（自定义背景、主题纹理）时禁用系统窗口
                      // 效果，避免桌面壁纸与页面背景叠在一起
                      ? acrylic.WindowEffect.disabled
                      : Platform.isMacOS
                      ? acrylic.WindowEffect.sidebar
                      : Platform.isWindows
                      ? acrylic.WindowEffect.mica
                      : acrylic.WindowEffect.disabled;
                  final effectFuture = _windowEffectDeduplicator.setEffect(
                    effect: effect,
                    dark: isDark,
                  );
                  if (effectFuture != null) {
                    unawaited(effectFuture.catchError((Object _) {}));
                  }
                  if (Platform.isMacOS &&
                      widget.debugEnableDesktopWindowEffect == null) {
                    final brightnessFuture = _windowEffectDeduplicator
                        .overrideMacOSBrightness(dark: isDark);
                    if (brightnessFuture != null) {
                      unawaited(brightnessFuture.catchError((Object _) {}));
                    }
                  }
                }
                // 自绘顶栏没有 AppBar，沿用主题为普通页面选定的状态栏明暗。
                final overlay = theme.appBarTheme.systemOverlayStyle;
                Widget result = AnnotatedRegion<SystemUiOverlayStyle>(
                  value: SystemUiOverlayStyle(
                    statusBarColor: Colors.transparent,
                    statusBarIconBrightness:
                        overlay?.statusBarIconBrightness ?? iconBrightness,
                    statusBarBrightness: overlay?.statusBarBrightness,
                    systemNavigationBarIconBrightness: iconBrightness,
                    systemNavigationBarColor: Colors.transparent,
                    // Android 28 上 dividerColor 不能完全透明，用 withAlpha(1) 兼容
                    systemNavigationBarDividerColor: Colors.transparent
                        .withAlpha(1),
                    // 关闭系统自动 scrim，实现完全沉浸
                    systemNavigationBarContrastEnforced: false,
                  ),
                  child: BrowserDockHost(
                    enabled: widget.windowHome == null,
                    blurEnabled: ref.watch(
                      preferencesProvider.select((p) => p.dialogBlur),
                    ),
                    controller: ref.read(browserTabsProvider),
                    observer: browserDockObserver,
                    iconBuilder: (context, session, size) =>
                        session is MiniAppTabSession
                        ? MiniAppIcon(session.details.app, size: size)
                        : const Icon(Icons.language_rounded),
                    subtitleBuilder: (context, session) =>
                        session is MiniAppTabSession
                        ? [
                            context.l10n.miniApp_contentLabel,
                            session.details.app.author,
                          ].where((s) => s.isNotEmpty).join(' · ')
                        : session.url,
                    onRestore: (session) {
                      final navigator = navigatorKey.currentState;
                      if (navigator != null) {
                        if (session is MiniAppTabSession) {
                          unawaited(
                            MiniAppRunnerPage.restore(navigator, session),
                          );
                        } else {
                          WebViewPage.restore(navigator, session);
                        }
                      } else {
                        unawaited(session.close());
                      }
                    },
                    child: Stack(
                      fit: StackFit.passthrough,
                      children: [
                        // 根背景只兜底路由间隙；各普通页面独立铺壁纸，隔离前后页。
                        if (pageBackground != null)
                          Positioned.fill(child: pageBackground(context)),
                        PageBackgroundScope(
                          backgroundBuilder: pageBackground,
                          transparentContent: themeState.transparentContent,
                          child: ThemeDecor(
                            scene: scene,
                            dial: themeState.useDialLoading,
                            child: child!,
                          ),
                        ),
                        if (widget.windowHome == null) const ReadLaterBubble(),
                      ],
                    ),
                  ),
                );

                result = Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (event) {
                    if (widget.windowHome == null) {
                      UserPresenceService().markUserActivity();
                    }
                    // 鼠标侧键返回（第 4 按钮，bit flag 0x08）
                    if (PlatformUtils.isDesktop && event.buttons & 0x08 != 0) {
                      navigatorKey.currentState?.maybePop();
                    }
                  },
                  onPointerMove: (_) {
                    if (widget.windowHome == null) {
                      UserPresenceService().markUserActivity();
                    }
                  },
                  onPointerSignal: (_) {
                    if (widget.windowHome == null) {
                      UserPresenceService().markUserActivity();
                    }
                  },
                  child: result,
                );

                // 全局滚动繁忙信号:后台维护任务(WebView cookie 轮询等
                // 平台主线程 IPC)据此在滚动中让路,见 ScrollBusySignal
                result = NotificationListener<ScrollNotification>(
                  onNotification: (notification) {
                    ScrollBusySignal.onScrollNotification(notification);
                    FrameJankMonitor.noteScroll(notification);
                    return false;
                  },
                  child: result,
                );

                // 桌面端：全局键盘快捷键（HardwareKeyboard）
                if (PlatformUtils.isDesktop && widget.windowHome == null) {
                  result = KeyboardShortcutHandler(
                    navigatorKey: navigatorKey,
                    child: result,
                  );
                }

                // 图片查看器沉浸期间冻结安全区,底下页面不跟着塌陷;
                // 须在 HyperOS 钳位之内,读到的是钳过的值
                result = ImmersiveInsetsHoldScope(child: result);

                if (Platform.isAndroid) {
                  result = AndroidHyperOsInsetsClamp(child: result);
                }

                return AppThemeBridge(
                  child: AppGlassSettings(
                    // 玻璃的背景统一在这里每帧截取一次，包住导航与弹层
                    child: Builder(
                      builder: (context) => GlassCaptureHost(
                        enabled: GlassSettingsScope.of(context).allowsBlur(
                          highContrast: MediaQuery.highContrastOf(context),
                        ),
                        child: result,
                      ),
                    ),
                  ),
                );
              },
              home:
                  widget.windowHome ??
                  const OnboardingGate(child: PreheatGate(child: MainPage())),
            ),
          ),
        );
      },
    );
  }
}

Future<void> _syncSlangLocale(Locale? locale) async {
  if (locale == null) {
    await LocaleSettings.useDeviceLocale();
    return;
  }

  final rawLocale = locale.countryCode?.isNotEmpty == true
      ? '${locale.languageCode}_${locale.countryCode}'
      : locale.languageCode;
  await LocaleSettings.setLocaleRaw(rawLocale);
}

class MainPage extends ConsumerStatefulWidget {
  const MainPage({super.key});

  @override
  ConsumerState<MainPage> createState() => _MainPageState();
}

enum _AuthErrorDialogAction { confirm, clearData }

class _MainPageState extends ConsumerState<MainPage>
    with WidgetsBindingObserver {
  // 当前活跃 tab 按稳定 id 跟踪，不用 pageEntries 数字下标：登录态变化
  // 会增删 requiresLogin 的 entry（退出登录即触发过滤、重新登录后恢复），
  // 下标会漂移指向错误页面（曾表现为退出/重新登录后底栏跳到第二个）。
  String _currentEntryId = NavEntryIds.home;
  ProviderSubscription<AsyncValue<String>>? _authErrorSub;
  ProviderSubscription<AsyncValue<void>>? _authStateSub;
  ProviderSubscription<AsyncValue<User?>>? _currentUserSub;
  ProviderSubscription<void>? _messageBusSub;
  ProviderSubscription<void>? _notificationChannelSub;
  ProviderSubscription<void>? _notificationAlertChannelSub;
  ProviderSubscription<void>? _chatAlertChannelSub;
  ProviderSubscription<void>? _logoutChannelSub;
  ProviderSubscription<bool>? _siteReadOnlySub;
  ProviderSubscription<PmIncomingState>? _pmTrackingSub;
  ProviderSubscription<DateTime?>? _doNotDisturbSub;
  ProviderSubscription<Map<int, UserStatus?>>? _userStatusSub;
  ProviderSubscription<int?>? _userDraftCountSub;
  ProviderSubscription<ReviewableCountsState>? _reviewableCountsSub;
  ProviderSubscription<void>? _siteChangesSub;
  ProviderSubscription<AsyncValue<bool>>? _connectivitySub;
  ProviderSubscription<Object?>? _metaverseTaskDriverSub;
  ProviderSubscription<Object?>? _metaverseLinkDefaultsSub;
  ProviderSubscription<Object?>? _metaverseUpdateDriverSub;
  bool _messageBusInitialized = false;
  int? _lastTappedIndex;
  DateTime? _lastTapTime;
  Timer? _pendingSingleTap;
  List<NavEntry> _lastResolvedEntries = const [];
  late final NetworkLifecycleCoordinator _networkLifecycle;
  final BackExitGuard _backExitGuard = BackExitGuard();
  bool _doubleBackExitArmed = false;
  Timer? _doubleBackExitTimer;
  bool _clipboardCheckInFlight = false;

  // 不能是 const，需要传入 isActive

  @override
  void initState() {
    super.initState();
    _networkLifecycle = NetworkLifecycleCoordinator(
      enterBackground: _enterBackground,
      enableBackground: () async {
        if (!mounted) return;
        final user = ref.read(currentUserProvider).value;
        if (user != null) {
          await BackgroundNotificationService().enable(user.id);
        }
      },
      disableBackground: BackgroundNotificationService().disable,
      restoreNetwork: NetworkSettingsService.instance.ensureProxyAlive,
      reloadSession: () async {
        // iOS 后台 isolate 可能轮换 Cookie，恢复请求前先吸收磁盘上的新值。
        if (Platform.isIOS) await CookieJarService().reloadPersistedCookies();
      },
      suspendPolling: MessageBusService().suspendForNetworkRecovery,
      foregroundReady: _resumeFromBackground,
      onError: (stage, error, stack) {
        AppLogger.warning(
          '网络生命周期恢复失败: $stage',
          tag: 'NetworkLifecycle',
          fields: {
            'stage': stage,
            'error': error.toString(),
            'stackTrace': stack.toString(),
          },
        );
      },
    );
    WidgetsBinding.instance.addObserver(this);
    UserPresenceService().setForeground(true, countAsActivity: true);
    HardwareKeyboard.instance.addHandler(_handlePresenceKeyEvent);
    if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
      WindowStateService.instance.startListening();
    }

    // 设置导航 context（用于 CF 验证弹窗）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // 标记应用已就绪（MainPage 在 PreheatGate 之后才挂载）
      ref.read(appReadyProvider.notifier).state = true;
      BrowserTrustCoordinator.instance.setNavigatorContext(context);

      // 初始化 Deep Link 服务
      DeepLinkService.instance.initialize(context);
      _precacheShaders();
      unawaited(
        _runStartupUiTasks().catchError((Object e, StackTrace s) {
          debugPrint('[MainPage] 启动 UI 任务失败: $e\n$s');
        }).whenComplete(() {
          if (mounted) MetaversePluginFileService.instance.attach(context);
        }),
      );
    });
    // 监听登录失效事件
    _authErrorSub = ref.listenManual<AsyncValue<String>>(authErrorProvider, (
      _,
      next,
    ) {
      next.whenData((message) => _handleAuthError(message));
    });

    // 站点只读模式：/site/read-only 是公开频道，匿名也能收，
    // 所以不放进下面那个以登录为前提的订阅块
    _siteReadOnlySub?.close();
    _siteReadOnlySub = ref.listenManual<bool>(siteReadOnlyProvider, (_, _) {});

    // 分类/站点设置变更同样是公开频道，匿名也需要跟进
    _siteChangesSub?.close();
    _siteChangesSub = ref.listenManual<void>(siteChangesProvider, (_, _) {});

    // Metaverse 后台驱动使用 listenManual 保活，避免状态更新触发整棵 MainPage 重建
    _metaverseTaskDriverSub?.close();
    _metaverseTaskDriverSub = ref.listenManual(
      metaverseTaskDriverProvider,
      (_, _) {},
    );
    _metaverseLinkDefaultsSub?.close();
    _metaverseLinkDefaultsSub = ref.listenManual(
      metaverseLinkDefaultsProvider,
      (_, _) {},
    );
    _metaverseUpdateDriverSub?.close();
    _metaverseUpdateDriverSub = ref.listenManual(
      metaverseUpdateDriverProvider,
      (_, _) {},
    );

    // 初始化连通性检测服务
    ConnectivityService().init();

    // 全局监听连接状态变化，弹 Toast 通知用户
    _connectivitySub = ref.listenManual<AsyncValue<bool>>(isConnectedProvider, (
      prev,
      next,
    ) {
      final wasConnected = prev?.value ?? true;
      final isNow = next.value;
      if (isNow == false && wasConnected) {
        ToastService.showError(S.current.toast_networkDisconnected);
      } else if (isNow == true && prev?.value == false) {
        ToastService.showSuccess(S.current.toast_networkRestored);
      }
    });

    // 提前捕获 container:登录成功广播可能落在本元素 deactivate/重挂载
    // 窗口内,届时 containerOf(context) 会抛错把刷新链掐死(登录后无
    // 登录态)。container 与根 ProviderScope 同生命周期,不受元素影响。
    final appContainer = ProviderScope.containerOf(context, listen: false);
    _authStateSub = ref.listenManual<AsyncValue<void>>(authStateProvider, (
      _,
      next,
    ) {
      next.whenData((_) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          AppStateRefresher.refreshAll(appContainer);
        });
      });
    });
    _currentUserSub = ref.listenManual<AsyncValue<User?>>(currentUserProvider, (
      previous,
      next,
    ) {
      final previousUser = previous?.value;
      final user = next.value;
      if (previousUser == null && user != null) {
        BrowserTrustCoordinator.instance.startClearanceRefresh(
          reason: 'current_user_ready',
        );
      }
      if (user != null && !_messageBusInitialized) {
        _messageBusInitialized = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _messageBusSub?.close();
          _messageBusSub = ref.listenManual<void>(
            messageBusInitProvider,
            (_, _) {},
          );
          _notificationChannelSub?.close();
          _notificationChannelSub = ref.listenManual<void>(
            notificationChannelProvider,
            (_, _) {},
          );
          _notificationAlertChannelSub?.close();
          _notificationAlertChannelSub = ref.listenManual<void>(
            notificationAlertChannelProvider,
            (_, _) {},
          );
          _chatAlertChannelSub?.close();
          _chatAlertChannelSub = ref.listenManual<void>(
            chatNotificationAlertProvider,
            (_, _) {},
          );
          _logoutChannelSub?.close();
          _logoutChannelSub = ref.listenManual<void>(
            logoutChannelProvider,
            (_, _) {},
          );
          _pmTrackingSub?.close();
          _pmTrackingSub = ref.listenManual<PmIncomingState>(
            pmTrackingProvider,
            (_, _) {},
          );
          _doNotDisturbSub?.close();
          _doNotDisturbSub = ref.listenManual<DateTime?>(
            doNotDisturbProvider,
            (_, _) {},
          );
          _userStatusSub?.close();
          _userStatusSub = ref.listenManual<Map<int, UserStatus?>>(
            userStatusProvider,
            (_, _) {},
          );
          _userDraftCountSub?.close();
          _userDraftCountSub = ref.listenManual<int?>(
            userDraftCountProvider,
            (_, _) {},
          );
          _reviewableCountsSub?.close();
          _reviewableCountsSub = ref.listenManual<ReviewableCountsState>(
            reviewableCountsProvider,
            (_, _) {},
          );
        });
      } else if (user == null) {
        _messageBusInitialized = false;
        _messageBusSub?.close();
        _messageBusSub = null;
        _notificationChannelSub?.close();
        _notificationChannelSub = null;
        _notificationAlertChannelSub?.close();
        _notificationAlertChannelSub = null;
        _chatAlertChannelSub?.close();
        _chatAlertChannelSub = null;
        _logoutChannelSub?.close();
        _logoutChannelSub = null;
        _pmTrackingSub?.close();
        _pmTrackingSub = null;
        _doNotDisturbSub?.close();
        _doNotDisturbSub = null;
        _userStatusSub?.close();
        _userStatusSub = null;
        _userDraftCountSub?.close();
        _userDraftCountSub = null;
        _reviewableCountsSub?.close();
        _reviewableCountsSub = null;
      }
    }, fireImmediately: true);
  }

  Future<void> _autoCheckUpdate() async {
    final prefs = ref.read(sharedPreferencesProvider);
    final updateService = UpdateService(prefs: prefs);
    await UpdateCheckerHelper.checkUpdateOnStartup(context, updateService);
  }

  /// 首个玻璃组件、首个剧透出现时要加载 shader：`FragmentProgram.fromAsset`
  /// 实际在 UI 线程上同步读资产并交给渲染后端，首次可达数百毫秒，会卡在
  /// 它所在页面的入场动画里（如编辑器工具岛、首页之外的第一个提示条）。
  /// 首屏稳定后趁空闲逐个提前加载，两次加载分开礼让，不叠在同一刻；
  /// 只加载、不提前离屏渲染，不在冷启动时抢光栅线程编译管线
  void _precacheShaders() {
    const patience = Duration(seconds: 10);
    final glass = GlassSettingsScope.of(context).allowsOptics(
      shaderSupported: GlassSurface.opticalEdgeAvailable,
      highContrast: MediaQuery.highContrastOf(context),
    );
    scheduleIdleTask(() {
      if (glass) GlassSurface.precacheProgram();
      scheduleIdleTask(
        () => unawaited(SpoilerShader.ensureLoaded()),
        maxDeferral: patience,
      );
    }, maxDeferral: patience);
  }

  Future<void> _runStartupUiTasks() async {
    // 启动弹窗先于剪贴板提示，避免 SnackBar 被弹窗遮挡后仍被记为已提示。
    await _autoCheckUpdate();
    if (!mounted) return;

    // MiSans 已移出安装包：旧版选了它的用户引导下载（只弹一次）
    await FontMigrationPrompt.maybeShow(context, ref);
    if (!mounted) return;

    // 节日主题：开启跨零点 / 回前台判定，节日期间首次打开问候一次
    ref.read(themeProvider.notifier).startFestivalClock();
    FestivalGreeting.maybeShow(context, ref);

    // 一次性数据收集告知（仅 Android）
    if (Platform.isAndroid) {
      await _showCrashlyticsNotice();
      if (!mounted) return;

      // 疑似 Mali/Vulkan 渲染崩溃时建议开启兼容模式。
      // 放在数据收集告知之后：那个是必须先看到的一次性声明。
      await _maybeSuggestRenderCompatMode();
      if (!mounted) return;
    }

    await _checkClipboardTopicLink();
  }

  /// 上次进程疑似因 Mali/Vulkan 驱动崩溃时，建议开启渲染兼容模式。
  ///
  /// 判定完全在原生侧完成（见 RenderCrashDetector.kt），这里只负责呈现。
  /// 用户选「暂不开启」后不再自动弹窗，但设置项上会保留建议标记。
  Future<void> _maybeSuggestRenderCompatMode() async {
    // 已经开着了就不用建议了（原生侧也会做这个判断，这里是快速短路）
    if (ref.read(preferencesProvider).renderGlesBackend) return;

    final shouldSuggest = await RenderBackendService.shouldSuggestCompatMode();
    if (!shouldSuggest || !mounted) return;

    final enable = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(S.current.preferences_renderGlesDetectedTitle),
        content: Text(S.current.preferences_renderGlesDetectedBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(S.current.preferences_renderGlesDetectedDismiss),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(S.current.preferences_renderGlesDetectedEnable),
          ),
        ],
      ),
    );

    if (enable == true) {
      await ref.read(preferencesProvider.notifier).setRenderGlesBackend(true);
      if (!mounted) return;
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(S.current.preferences_renderGlesRestartTitle),
          content: Text(S.current.preferences_renderGlesRestartBody),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(S.current.common_gotIt),
            ),
          ],
        ),
      );
    } else {
      // 明确拒绝（含点遮罩关闭）后不再自动弹窗
      await RenderBackendService.dismissSuggestion();
    }
  }

  Future<void> _showCrashlyticsNotice() async {
    final prefs = ref.read(sharedPreferencesProvider);
    if (prefs.getBool('crashlytics_notice_shown') ?? false) return;
    await prefs.setBool('crashlytics_notice_shown', true);
    if (!mounted) return;
    await showAppDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text(S.current.preferences_enableCrashlyticsTitle),
        content: Text(S.current.preferences_enableCrashlyticsContent),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: Text(S.current.common_confirm),
          ),
        ],
      ),
    );
  }

  void _onDestinationSelected(int index) {
    if (index < 0 || index >= _lastResolvedEntries.length) return;
    final entry = _lastResolvedEntries[index];

    // 非 page kind：直接触发对应回调，不改 _currentEntryId
    if (entry.kind == NavEntryKind.panel) {
      _cancelPendingSingleTap();
      entry.onPanelTap?.call(context, ref);
      return;
    }
    if (entry.kind == NavEntryKind.action) {
      _cancelPendingSingleTap();
      entry.onAction?.call(context, ref);
      return;
    }

    // page kind（kind 已确认，这里仅做防御性映射校验）
    if (_pageIndexOfBottom(index) < 0) return;

    final now = DateTime.now();

    // 切换 tab：只记录时间戳，不走手势分流
    if (entry.id != _currentEntryId) {
      _cancelPendingSingleTap();
      _lastTappedIndex = index;
      _lastTapTime = now;
      ref.read(barVisibilityProvider.notifier).state = 1.0;
      setState(() => _currentEntryId = entry.id);
      return;
    }

    // 点击已选中 tab（主要走侧栏路径；底栏在 AdaptiveBottomNavigation 内已自行分流）
    final prefs = ref.read(preferencesProvider);
    final single = prefs.bottomSingleTapAction;
    final doubleAction = prefs.bottomDoubleTapAction;

    final hasSingle = single != NavTapAction.none;
    final hasDouble = doubleAction != NavTapAction.none;
    if (!hasSingle && !hasDouble) return;

    final id = entry.id;

    final isDoubleTap =
        hasDouble &&
        _lastTappedIndex == index &&
        _lastTapTime != null &&
        now.difference(_lastTapTime!).inMilliseconds < 300;

    if (isDoubleTap) {
      _cancelPendingSingleTap();
      final navAction = doubleAction.toNavAction();
      if (navAction != null) {
        ref.dispatchNavAction(id, navAction);
      }
      _lastTappedIndex = null;
      _lastTapTime = null;
      return;
    }

    _lastTappedIndex = index;
    _lastTapTime = now;

    if (!hasSingle) return;
    final navAction = single.toNavAction();
    if (navAction == null) return;

    if (hasDouble) {
      _cancelPendingSingleTap();
      _pendingSingleTap = Timer(const Duration(milliseconds: 300), () {
        _pendingSingleTap = null;
        if (!mounted) return;
        ref.dispatchNavAction(id, navAction);
        if (_lastTappedIndex == index) {
          _lastTappedIndex = null;
          _lastTapTime = null;
        }
      });
    } else {
      ref.dispatchNavAction(id, navAction);
    }
  }

  void _cancelPendingSingleTap() {
    _pendingSingleTap?.cancel();
    _pendingSingleTap = null;
  }

  /// 底栏 index 对应的 page 维度 index；不是 page kind 返回 -1
  int _pageIndexOfBottom(int bottomIndex) {
    int pageIdx = 0;
    for (int i = 0; i < _lastResolvedEntries.length; i++) {
      final e = _lastResolvedEntries[i];
      if (i == bottomIndex) {
        return e.kind == NavEntryKind.page ? pageIdx : -1;
      }
      if (e.kind == NavEntryKind.page) pageIdx++;
    }
    return -1;
  }

  void _armDoubleBackExit() {
    _doubleBackExitTimer?.cancel();
    if (!_doubleBackExitArmed && mounted) {
      setState(() => _doubleBackExitArmed = true);
    }
    _doubleBackExitTimer = Timer(_backExitGuard.timeout, () {
      _doubleBackExitTimer = null;
      if (mounted && _doubleBackExitArmed) {
        setState(() => _doubleBackExitArmed = false);
      }
    });
  }

  void _disarmDoubleBackExit() {
    _doubleBackExitTimer?.cancel();
    _doubleBackExitTimer = null;
    _backExitGuard.reset();
    if (_doubleBackExitArmed && mounted) {
      setState(() => _doubleBackExitArmed = false);
    }
  }

  @override
  void dispose() {
    MetaversePluginFileService.instance.detach(context);
    if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
      WindowStateService.instance.stopListening();
    }
    HardwareKeyboard.instance.removeHandler(_handlePresenceKeyEvent);
    WidgetsBinding.instance.removeObserver(this);
    _networkLifecycle.dispose();
    _doubleBackExitTimer?.cancel();
    _pendingSingleTap?.cancel();
    _authErrorSub?.close();
    _authStateSub?.close();
    _currentUserSub?.close();
    _messageBusSub?.close();
    _notificationChannelSub?.close();
    _notificationAlertChannelSub?.close();
    _chatAlertChannelSub?.close();
    _logoutChannelSub?.close();
    _siteReadOnlySub?.close();
    _pmTrackingSub?.close();
    _doNotDisturbSub?.close();
    _userStatusSub?.close();
    _userDraftCountSub?.close();
    _reviewableCountsSub?.close();
    _siteChangesSub?.close();
    _connectivitySub?.close();
    _metaverseTaskDriverSub?.close();
    _metaverseLinkDefaultsSub?.close();
    _metaverseUpdateDriverSub?.close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);

    if (state == AppLifecycleState.resumed) {
      _disarmDoubleBackExit();
      UserPresenceService().setForeground(true, countAsActivity: true);
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _disarmDoubleBackExit();
      UserPresenceService().setForeground(false);
    }

    _networkLifecycle.didChangeAppLifecycleState(state);
  }

  @override
  void didHaveMemoryPressure() {
    super.didHaveMemoryPressure();
    // 系统内存压力统一入口:iOS 内存警告 / Android onTrimMemory /
    // 金标联盟公平运行内存 TRIM 广播(FairMemoryReceiver 翻译成同一
    // memoryPressure 通道)。imageCache(最大头,256MB 上限)由框架
    // PaintingBinding.handleMemoryPressure 自清,这里补自建缓存:
    // - RenderParseCache:纯数据,清空安全;
    // - FlattenCache:引用计数设计,在用条目标 dead 延迟释放,安全;
    // - ParagraphLayoutCache 刻意不清:evictAll 会 dispose 在屏
    //   RenderObject 仍持有的 ui.Paragraph(paint 不重走 layout,
    //   仅 reassemble 全量重建场景安全),且量级仅数 MB 不值得冒险。
    RenderParseCache.clear();
    FlattenCache.evictAll();
    // 公平内存机制下持续增长会触达查杀线,先把监控现场落盘(未启用
    // 或无记录时内部直接返回,静默失败)。
    unawaited(FrameJankMonitor.persistSnapshot());
    debugPrint('[MainPage] 内存压力:已清理解析/flatten 缓存');
  }

  void _resumeFromBackground() {
    if (!mounted) return;
    // 等连接池、系统代理和 Cookie 的恢复步骤结束，再恢复信任维护和前台请求。
    BrowserTrustCoordinator.instance.resumeFromBackground(reason: 'resume');
    EdgeSelectService.instance.setForeground(true);
    MessageBusService().exitBackgroundMode();
    ref.invalidate(notificationListProvider);
    unawaited(ConnectivityService().check());
    unawaited(_checkClipboardTopicLink());
  }

  bool _handlePresenceKeyEvent(KeyEvent event) {
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      UserPresenceService().markUserActivity();
    }
    return false;
  }

  Future<void> _checkClipboardTopicLink() async {
    // 重入防护:启动和「假 resume」(系统配置变更等触发的
    // didChangeAppLifecycleState resumed)可能在短窗口内先后调用本方法
    // 两次,不加锁会各自读到同一个 candidate、各弹一次提示。
    if (_clipboardCheckInFlight) return;
    _clipboardCheckInFlight = true;
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      final clipboardTopicLinkService = ClipboardTopicLinkService.instance;
      final candidate = await clipboardTopicLinkService.checkClipboard(
        enabled: ref.read(preferencesProvider).clipboardTopicLinkDetection,
        lastPromptedHash: prefs.getInt(
          ClipboardTopicLinkService.lastPromptedHashPrefsKey,
        ),
      );
      if (!mounted || candidate == null) return;

      // ToastService 而不是 ScaffoldMessenger:设置页宽屏下是主从双栏,
      // 两侧各有一个独立 Scaffold,ScaffoldMessenger 在这种多 Scaffold
      // 场景下会两边都弹一条——ToastService 是单例 OverlayEntry,不挂靠
      // 任何 Scaffold,天然只有一份。
      unawaited(
        clipboardTopicLinkService.markPrompted(candidate, prefs: prefs),
      );
      ToastService.show(
        context.l10n.preferences_clipboardTopicLink_detected,
        duration: const Duration(seconds: 8),
        actionLabel: context.l10n.preferences_clipboardTopicLink_open,
        // 宽屏且能解析成话题链接就进首页平行视界（选中 + 切 tab）；
        // 窄屏没有「写栈 → 推详情」的桥（同通知入口的窄屏问题），
        // 和解析失败一样退回深链通道全屏打开
        onAction: () {
          final topic = DiscourseUrlParser.parseTopic(candidate.uri.toString());
          if (topic != null &&
              MasterDetailLayout.canShowBothPanesFor(context)) {
            ref
                .read(selectedTopicProvider.notifier)
                .select(
                  topicId: topic.topicId,
                  initialTitle: topic.slug,
                  scrollToPostNumber: topic.postNumber,
                );
            ref.requestNavDestination(NavEntryIds.home);
          } else {
            DeepLinkService.instance.handleUri(candidate.uri);
          }
        },
      );
    } finally {
      _clipboardCheckInFlight = false;
    }
  }

  /// 立即登记后台模式；保活服务的异步交接由网络生命周期协调器串行执行。
  void _enterBackground() {
    MessageBusService().enterBackgroundMode();
    EdgeSelectService.instance.setForeground(false);
    BrowserTrustCoordinator.instance.pauseForBackground();
    // 清后台图片内存缓存按平台分派:
    // - 桌面端跳过——最小化即触发本回调,一次性并发销毁大量 GPU 贴图
    //   (SkImage_Ganesh/GrTextureProxy)疑撞 Skia disposal 问题
    //   (discourse_cache_manager.dart 里动图那块引用过的 Flutter
    //   #85831 同一类坑),聊天页同屏头像/emoji 最多最易踩中;桌面
    //   也不存在后台 OOM 击杀,清空只省一点驻留,不值得冒崩溃风险。
    // - 移动端保留——降后台驻留配合保活,降低 LMKD 击杀概率(被杀
    //   = 通知轮询没了);LMKD 不总先发 memory pressure,框架自清
    //   兜不住这个场景。
    if (!PlatformUtils.isDesktop) {
      PaintingBinding.instance.imageCache.clear();
    }

    // 诊断快照落盘:进程随后被杀时环形缓冲现场不再全丢(监控未启用
    // 或无记录时内部直接返回;静默失败,不干扰退后台路径)
    unawaited(FrameJankMonitor.persistSnapshot());
  }

  Future<void> _handleAuthError(String message) async {
    if (!mounted) return;

    final advice = AuthIssueNoticeService.instance
        .consumeLatestPassiveLogoutAdvice();
    final content = _buildAuthErrorDialogMessage(message, advice);

    final action = await showAppDialog<_AuthErrorDialogAction>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text(S.current.auth_loginExpiredTitle),
        content: Text(content),
        actions: [
          if (advice.suggestClearData)
            TextButton(
              onPressed: () =>
                  Navigator.pop(context, _AuthErrorDialogAction.clearData),
              child: Text(S.current.auth_clearDataAction),
            ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, _AuthErrorDialogAction.confirm),
            child: Text(S.current.common_confirm),
          ),
        ],
      ),
    );

    if (mounted) {
      await AppStateRefresher.resetForLogout(
        ProviderScope.containerOf(context, listen: false),
      );
    }
    if (mounted) {
      setState(() => _currentEntryId = NavEntryIds.home);
      Navigator.of(context).popUntil((route) => route.isFirst);
      navigatorKey.currentState?.popUntil((route) => route.isFirst);
    }
    if (mounted && action == _AuthErrorDialogAction.clearData) {
      await Navigator.of(
        context,
      ).push(InteractionPageRoute(builder: (_) => const DataManagementPage()));
    }
  }

  String _buildAuthErrorDialogMessage(
    String message,
    PassiveLogoutAdvice advice,
  ) {
    final buffer = StringBuffer(message);

    if (advice.mentionCookieRepair) {
      buffer.write('\n\n${S.current.auth_cookieRepairLogoutHint}');
    }

    if (advice.suggestClearData) {
      buffer.write('\n\n${S.current.auth_frequentLogoutClearDataHint}');
    }

    return buffer.toString();
  }

  @override
  Widget build(BuildContext context) {
    // 仅订阅登录态布尔值，避免未读数/积分等高频字段变化触发整棵 MainPage 重建
    final isLoggedIn = ref.watch(
      currentUserProvider.select((s) => s.value != null),
    );

    // 从偏好读取底栏布局，按注册表解析为 entry 列表（含所有 kind）
    final bottomNavIds = ref.watch(
      preferencesProvider.select((p) => p.bottomNavIds),
    );
    final entries = _resolveEntries(
      bottomNavIds,
      isLoggedIn,
      ref.watch(navEntriesProvider),
    );
    _lastResolvedEntries = entries;

    // page kind 的子集用于 IndexedStack
    final pageEntries = entries
        .where((e) => e.kind == NavEntryKind.page)
        .toList();

    // 按稳定 id 定位当前页；当前页被过滤（如退出登录后 requiresLogin
    // entry 消失）时回退到第一个 page，下标绝不残留旧语义
    var safePageIndex = pageEntries.indexWhere((e) => e.id == _currentEntryId);
    if (safePageIndex < 0) {
      safePageIndex = 0;
      _currentEntryId = pageEntries.first.id;
    }

    // 底栏 selectedIndex 是当前激活 page 在 entries（含 panel/action）中的位置
    final selectedBottomIndex = pageEntries.isEmpty
        ? 0
        : entries.indexOf(pageEntries[safePageIndex]);

    // 监听外部 tab 切换信号（快捷键触发），index 维度是 pageEntries
    ref.listen(switchTabProvider, (_, index) {
      if (index < 0 || index >= pageEntries.length) return;
      final id = pageEntries[index].id;
      if (id == _currentEntryId) return;
      ref.read(barVisibilityProvider.notifier).state = 1.0;
      setState(() => _currentEntryId = id);
    });

    // 通知、深链等外部入口按稳定 id 切换工作区，避免用户重排底栏后
    // 数字下标指向错误页面。
    ref.listen(navDestinationRequestProvider, (_, request) {
      if (request == null) return;
      final index = pageEntries.indexWhere(
        (entry) => entry.id == request.targetId,
      );
      if (index < 0 || request.targetId == _currentEntryId) return;
      ref.read(barVisibilityProvider.notifier).state = 1.0;
      setState(() => _currentEntryId = request.targetId);
    });

    final destinations = [
      for (final e in entries)
        AdaptiveDestination(
          id: e.id,
          // 自定义图标内部会 watch 未读数/用户头像，下沉到局部 Consumer 隔离订阅，
          // 防止未读数或用户字段变动触发整棵 MainPage 重建。
          icon: e.customIconBuilder != null
              ? Consumer(
                  builder: (context, ref, _) =>
                      e.customIconBuilder!(context, ref),
                )
              : Icon(e.iconData),
          selectedIcon: e.customSelectedIconBuilder != null
              ? Consumer(
                  builder: (context, ref, _) =>
                      e.customSelectedIconBuilder!(context, ref),
                )
              // 同一 IconData 用 fill:1 表达选中态，避免不同字形错位
              : Icon(e.selectedIconData, fill: 1),
          label: e.label(context),
        ),
    ];

    // 通知入口在桌面侧栏可能出现两处：
    // 1) 用户把 notifications 加入底栏布局，作为 NavEntry 渲染
    // 2) railBottomLeading 默认提供的 NotificationIconButton
    // 已在底栏配置时不再额外渲染，避免重复。
    final hasNotificationEntry = entries.any(
      (e) => e.id == NavEntryIds.notifications,
    );
    // 深层平行视界隐藏 Rail 的旧联动已砍:抽掉 72px 侧栏 = 内容区
    // 瞬间变宽,这发生在布局动画体系之外,快照底板盖不住,是压/退栈
    // "必闪"的外部几何跳变源(还会触发编排撞帧取消)。Rail 恒定,
    // 栏宽恒定,层间过渡才是纯内容平移(iPad 三栏同款前提)。
    const hideNavigationRail = false;
    final exitOnSingleBack = ref.watch(
      preferencesProvider.select((preferences) => preferences.exitOnSingleBack),
    );
    final predictiveBackEnabled = ref.watch(
      preferencesProvider.select(
        (preferences) => preferences.predictiveBackMode.isEnabled,
      ),
    );
    final requireDoubleBackToExit = Platform.isAndroid && !exitOnSingleBack;
    final allowSystemExitPreview = !Platform.isAndroid || predictiveBackEnabled;
    final routeCanPopInternally = ModalRoute.canPopOf(context) ?? false;

    // 首页的 FAB 由 TopicsScreen 内部处理，避免切换时闪烁。
    // 开启预测返回时：单次退出或双击退出 2 秒窗口内放开 canPop 支持系统退回桌面缩放；
    // 关闭预测返回时：拦截根路由并在回调内直接 SystemNavigator.pop()，避免系统缩放预演。
    Widget page = ValueListenableBuilder<bool>(
      valueListenable: NotificationQuickPanel.visible,
      builder: (context, notificationPanelVisible, _) =>
          ValueListenableBuilder<bool>(
            // 平行视界投影态(窄屏详情全宽盖在 tab 体内)开着时返回由
            // PaneProjectionBackScope 消费,根层完全让位:不弹退出 toast。
            valueListenable: PaneProjectionBackScope.hasActiveProjection,
            builder: (context, paneProjectionOpen, _) => PopScope(
              canPop:
                  routeCanPopInternally ||
                  (!notificationPanelVisible &&
                      !paneProjectionOpen &&
                      allowSystemExitPreview &&
                      (!requireDoubleBackToExit || _doubleBackExitArmed)),
              onPopInvokedWithResult: (bool didPop, dynamic result) {
                if (didPop) return;
                // 分类侧栏通过 LocalHistoryEntry 消费返回；这里保留兜底，覆盖
                // 抽屉正在收尾动画等 LocalHistory 尚未同步的短暂状态。
                if (CategoryDrawerHost.isOpen) {
                  CategoryDrawerHost.close();
                  return;
                }
                if (NotificationQuickPanel.isVisible) {
                  NotificationQuickPanel.dismiss();
                  return;
                }
                // 投影态:PaneProjectionBackScope 的 PopEntry 自己消费本次
                // 返回(关投影层),根层不做双击退出。
                if (PaneProjectionBackScope.hasActiveProjection.value) {
                  return;
                }
                if (requireDoubleBackToExit) {
                  if (_backExitGuard.shouldExit()) {
                    _disarmDoubleBackExit();
                    SystemNavigator.pop();
                  } else {
                    _armDoubleBackExit();
                    ToastService.showInfo(S.current.toast_pressAgainToExit);
                  }
                } else {
                  SystemNavigator.pop();
                }
              },
              child: AdaptiveScaffold(
                selectedIndex: selectedBottomIndex,
                onDestinationSelected: _onDestinationSelected,
                destinations: destinations,
                railBottomLeading: (isLoggedIn && !hasNotificationEntry)
                    ? const NotificationIconButton()
                    : null,
                hideNavigationRail: hideNavigationRail,
                // 投影态底栏隐藏:详情全宽盖在 tab 体内,底栏还留着会像
                // "详情页悬在 tab 骨架上";合成路由时代盖住一切,投影态
                // 用显式谓词达成同样观感。
                hideBottomNavigation: paneProjectionOpen,
                body: IndexedStack(
                  index: safePageIndex,
                  children: [
                    for (int i = 0; i < pageEntries.length; i++)
                      KeyedSubtree(
                        key: ValueKey('nav-entry-${pageEntries[i].id}'),
                        child: TickerMode(
                          enabled: safePageIndex == i,
                          child: ExcludeFocus(
                            excluding: safePageIndex != i,
                            child: KeyboardInsetIsolation(
                              active: safePageIndex == i,
                              child: _NavTabActivityScope(
                                entryId: pageEntries[i].id,
                                active: safePageIndex == i,
                                child: pageEntries[i].lazy
                                    ? LazyNavigationPage(
                                        active: safePageIndex == i,
                                        builder: (context) => pageEntries[i]
                                            .pageBuilder!(
                                          context,
                                          safePageIndex == i,
                                        ),
                                      )
                                    : pageEntries[i].pageBuilder!(
                                        context,
                                        safePageIndex == i,
                                      ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
    );

    // 桌面端需要 Focus 以接收全局快捷键
    if (PlatformUtils.isDesktop) {
      page = Focus(autofocus: true, child: page);
    }

    return HomeSceneScope(
      active: _currentEntryId == NavEntryIds.home,
      child: page,
    );
  }

  /// 按偏好的顺序解析 entry 列表（含所有 kind）
  ///
  /// - 移除注册表里不存在的 id
  /// - 未登录时过滤掉 requiresLogin 的 entry
  /// - 去重
  /// - 补齐 locked entry（防御；正常情况编辑器已保证包含）
  List<NavEntry> _resolveEntries(
    List<String> ids,
    bool loggedIn,
    List<NavEntry> all,
  ) {
    final resolved = resolveNavigationEntries(all, ids, loggedIn: loggedIn);
    return PlatformUtils.isDesktop
        ? NavEntryRegistry.desktopEntries(resolved)
        : resolved;
  }
}

/// 单 Tab 局部导航动作作用域：仅订阅目标为 [entryId] 的动作，
/// 避免单次导航动作唤醒整棵 MainPage 或其他 Tab 重建。
class _NavTabActivityScope extends ConsumerWidget {
  const _NavTabActivityScope({
    required this.entryId,
    required this.active,
    required this.child,
  });

  final String entryId;
  final bool active;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final action = ref.watch(navActionForProvider(entryId));
    return NavigationActivityScope(
      active: active,
      action: action,
      child: child,
    );
  }
}
