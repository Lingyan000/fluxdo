import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:enhanced_cookie_jar/enhanced_cookie_jar.dart'
    show CanonicalCookie;
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fluxdo/constants.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/main.dart' show runStartupBootstrap;
import 'package:fluxdo/models/forum_preferences.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/modules/cdk/models/cdk_models.dart';
import 'package:fluxdo/modules/cdk/services/cdk_client.dart';
import 'package:fluxdo/modules/cdk/ui/cdk_verification_sheet.dart';
import 'package:fluxdo/modules/metaverse/host/metaverse_task_actions.dart';
import 'package:fluxdo/modules/metaverse/host/metaverse_task_store.dart';
import 'package:fluxdo/modules/metaverse/market/metaverse_market_provider.dart';
import 'package:fluxdo/modules/metaverse/market/metaverse_update_provider.dart';
import 'package:fluxdo/modules/metaverse/market/metaverse_update_store.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_manifest.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_store.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_task.dart';
import 'package:fluxdo/modules/metaverse/plugin/providers/metaverse_plugin_providers.dart';
import 'package:fluxdo/pages/forum_preferences/preference_fields.dart';
import 'package:fluxdo/pages/webview_login_page.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/secret_store_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/browser_trust_coordinator.dart';
import 'package:fluxdo/services/log/log_writer.dart';
import 'package:fluxdo/services/network/cookie/cookie_jar_service.dart';
import 'package:fluxdo/services/network/cookie/csrf_token_service.dart';
import 'package:fluxdo/services/network/cookie/session_cookie_sentinel.dart';
import 'package:fluxdo/services/network/cookie/webview_cookie_priming.dart';
import 'package:fluxdo/services/network/core/net_core_service.dart';
import 'package:fluxdo/services/network/doh/ech_dns_policy.dart';
import 'package:fluxdo/services/network/doh/network_settings_service.dart';
import 'package:fluxdo/services/network/fingerprint/fingerprint_template_service.dart';
import 'package:fluxdo/services/network/proxy/proxy_settings_service.dart';
import 'package:fluxdo/services/network/vpn_auto_toggle_service.dart';
import 'package:fluxdo/services/network/webview/site_webview_runtime.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/services/storage/secret_store.dart';
import 'package:fluxdo/services/webview_settings.dart';
import 'package:fluxdo/services/windows_webview_environment_service.dart';
import 'package:fluxdo/utils/time_utils.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/builders/iframe_builder.dart';
import 'package:fluxdo_plugin_runtime/fluxdo_plugin_runtime.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

class _TestCurrentUserNotifier extends CurrentUserNotifier {
  _TestCurrentUserNotifier(this._initial);

  User? _initial;
  Completer<User?>? _pendingBuild;

  @override
  FutureOr<User?> build() {
    final pending = _pendingBuild;
    if (pending != null) return pending.future;
    return _initial;
  }

  void emitValue(User? user) {
    _initial = user;
    state = AsyncValue.data(user);
  }

  Completer<User?> beginReload() {
    final completer = Completer<User?>();
    _pendingBuild = completer;
    ref.invalidateSelf();
    return completer;
  }
}

class _TestPluginsController extends MetaversePluginsController {
  _TestPluginsController(this._initial);

  final List<InstalledMetaversePlugin> _initial;

  @override
  List<InstalledMetaversePlugin> build() => _initial;

  void setPlugins(List<InstalledMetaversePlugin> next) {
    state = next;
  }
}

class _EmptyMarketController extends MetaverseMarketController {
  @override
  MetaverseMarketState build() => const MetaverseMarketState(sources: []);

  @override
  Future<void> refresh({bool force = false}) async {}
}

class _FakePlatformWebViewEnvironment extends PlatformWebViewEnvironment {
  _FakePlatformWebViewEnvironment()
    : super.implementation(const PlatformWebViewEnvironmentCreationParams());
}

class _FakeWebViewEnvironment extends Fake implements WebViewEnvironment {
  final PlatformWebViewEnvironment _platform = _FakePlatformWebViewEnvironment();

  @override
  PlatformWebViewEnvironment get platform => _platform;
}

class _FakePlatformCookieManager extends PlatformCookieManager {
  _FakePlatformCookieManager(super.params, this._platform)
    : super.implementation();

  final _FakeInAppWebViewPlatform _platform;

  @override
  Future<bool> setCookie({
    required WebUri url,
    required String name,
    required String value,
    String path = '/',
    String? domain,
    int? expiresDate,
    int? maxAge,
    bool? isSecure,
    bool? isHttpOnly,
    HTTPCookieSameSitePolicy? sameSite,
    @Deprecated('Use webViewController instead')
    PlatformInAppWebViewController? iosBelow11WebViewController,
    PlatformInAppWebViewController? webViewController,
  }) async {
    _platform.cookieWriteEnvs.add(params.webViewEnvironment);
    final bucket = _platform.cookiesByEnv.putIfAbsent(
      params.webViewEnvironment,
      () => <Cookie>[],
    );
    bucket.removeWhere((c) => c.name == name && (c.path ?? '/') == path);
    bucket.add(
      Cookie(
        name: name,
        value: value,
        domain: domain ?? url.host,
        path: path,
        isSecure: isSecure,
        isHttpOnly: isHttpOnly,
        sameSite: sameSite,
      ),
    );
    return true;
  }

  @override
  Future<List<Cookie>> getCookies({
    required WebUri url,
    @Deprecated('Use webViewController instead')
    PlatformInAppWebViewController? iosBelow11WebViewController,
    PlatformInAppWebViewController? webViewController,
  }) async {
    _platform.cookieReadEnvs.add(params.webViewEnvironment);
    _platform.cookieReadUrls.add(url.toString());
    final snapshot = List<Cookie>.unmodifiable(
      _platform.cookiesByEnv[params.webViewEnvironment] ?? const <Cookie>[],
    );
    _platform.cookieReadSnapshots.add((
      env: params.webViewEnvironment,
      cookies: snapshot,
    ));
    return snapshot;
  }
}

class _FakePlatformWebViewController extends PlatformInAppWebViewController {
  _FakePlatformWebViewController(this._onLoadStop)
    : super.implementation(
        const PlatformInAppWebViewControllerCreationParams(id: 'fake-headless'),
      );

  final void Function(PlatformInAppWebViewController controller, WebUri? url)?
  _onLoadStop;

  @override
  Future<void> setMemoryUsageTargetLevel(MemoryUsageTargetLevel level) async {}

  @override
  void addJavaScriptHandler({
    required String handlerName,
    required Function callback,
  }) {}

  @override
  Future<void> loadUrl({
    required URLRequest urlRequest,
    @Deprecated('Use allowingReadAccessTo instead') Uri? iosAllowingReadAccessTo,
    WebUri? allowingReadAccessTo,
  }) async {
    scheduleMicrotask(() => _onLoadStop?.call(this, urlRequest.url));
  }

  @override
  Future<void> loadData({
    required String data,
    String mimeType = 'text/html',
    String encoding = 'utf8',
    WebUri? baseUrl,
    @Deprecated('Use historyUrl instead') Uri? androidHistoryUrl,
    WebUri? historyUrl,
    @Deprecated('Use allowingReadAccessTo instead') Uri? iosAllowingReadAccessTo,
    WebUri? allowingReadAccessTo,
  }) async {
    scheduleMicrotask(() => _onLoadStop?.call(this, baseUrl));
  }

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async => null;

  @override
  void dispose({bool isKeepAlive = false}) {}
}

class _FakePlatformWebViewWidget extends PlatformInAppWebViewWidget {
  _FakePlatformWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) =>
      throw UnimplementedError();

  @override
  void dispose() {}
}

class _FakePlatformHeadlessInAppWebView extends PlatformHeadlessInAppWebView {
  _FakePlatformHeadlessInAppWebView(super.params) : super.implementation();

  _FakePlatformWebViewController? _controller;

  @override
  Future<void> run() async {
    dynamic wrappedController;
    final controller = _FakePlatformWebViewController(
      (_, url) => params.onLoadStop?.call(wrappedController, url),
    );
    _controller = controller;
    wrappedController =
        params.controllerFromPlatform?.call(controller) ??
        InAppWebViewController.fromPlatform(platform: controller);
    params.onWebViewCreated?.call(wrappedController);
  }

  @override
  Future<void> dispose() async {
    _controller?.dispose();
    _controller = null;
  }
}

class _FakeInAppWebViewPlatform extends InAppWebViewPlatform {
  final createdParams = <PlatformInAppWebViewWidgetCreationParams>[];
  final createdCookieManagerParams = <PlatformCookieManagerCreationParams>[];
  final createdHeadlessParams = <PlatformHeadlessInAppWebViewCreationParams>[];
  final cookieReadEnvs = <PlatformWebViewEnvironment?>[];
  final cookieReadUrls = <String>[];
  final cookieReadSnapshots =
      <({PlatformWebViewEnvironment? env, List<Cookie> cookies})>[];
  final cookieWriteEnvs = <PlatformWebViewEnvironment?>[];
  final cookiesByEnv = <PlatformWebViewEnvironment?, List<Cookie>>{};

  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(
    PlatformInAppWebViewWidgetCreationParams params,
  ) {
    createdParams.add(params);
    return _FakePlatformWebViewWidget(params);
  }

  @override
  PlatformCookieManager createPlatformCookieManager(
    PlatformCookieManagerCreationParams params,
  ) {
    createdCookieManagerParams.add(params);
    return _FakePlatformCookieManager(params, this);
  }

  @override
  PlatformHeadlessInAppWebView createPlatformHeadlessInAppWebView(
    PlatformHeadlessInAppWebViewCreationParams params,
  ) {
    createdHeadlessParams.add(params);
    return _FakePlatformHeadlessInAppWebView(params);
  }
}

class _FakeNetCoreStatus extends Fake implements NetCoreStatus {
  _FakeNetCoreStatus({this.mitm = false});

  final bool mitm;

  @override
  bool get webViewMitm => mitm;
}

class _FakeCookieJarService extends Fake implements CookieJarService {
  _FakeCookieJarService({this.cookies = const []});

  final List<CanonicalCookie> cookies;

  @override
  bool get isInitialized => true;

  @override
  Future<int> enforceAuthCookiePolicy({
    String reason = 'unknown',
    Iterable<String>? names,
  }) async => 0;

  @override
  Future<List<CanonicalCookie>> loadCanonicalCookiesForRequest(Uri uri) async =>
      cookies;

  @override
  Future<List<CanonicalCookie>> loadAllCanonicalCookies() async => cookies;

  @override
  Future<CanonicalCookie?> getCanonicalCookie(String name) async {
    for (final cookie in cookies) {
      if (cookie.name == name) return cookie;
    }
    return null;
  }
}

class _FakeNetCoreDnsCache extends Fake implements NetCoreDnsCache {
  @override
  int get entryCount => 0;
}

class _FakeNetCoreService extends Fake implements NetCoreService {
  bool _running = false;
  int? _port;
  bool _webViewMitm = false;

  @override
  bool get isRunning => _running;

  @override
  int? get port => _port;

  @override
  NetCoreStatus get status => _FakeNetCoreStatus(mitm: _webViewMitm);

  @override
  bool configureEchDnsPolicy(EchDnsPolicy policy) => true;

  @override
  Future<void> refreshStatusAsync() async {}

  @override
  Future<bool> start(NetCoreConfig config, {bool forceRestart = false}) async {
    _running = true;
    _port = 18888;
    _webViewMitm = config.webViewMitm;
    return true;
  }

  @override
  Future<NetCoreDnsCache> dnsCache() async => _FakeNetCoreDnsCache();
}

InstalledMetaversePlugin _makeTaskPlugin({
  String id = 'example.tasks',
  String version = '1.0.0',
  String source = 'https://market.example.org/index.json',
  bool enabled = true,
}) {
  final manifest = MetaversePluginManifest.parse({
    'schema': 12,
    'apiVersion': 2,
    'id': id,
    'name': 'Task Plugin',
    'version': version,
    'description': 'Test task plugin',
    'author': 'tester',
    'icon': 'extension',
    'ui': 'ui.rfwtxt',
    'script': 'main.js',
    'card': {'widget': 'Card', 'page': 'home'},
    'pages': [
      {
        'id': 'home',
        'widget': 'HomePage',
        'title': 'Home',
        'navigation': {'label': 'Home', 'icon': 'extension'},
      },
    ],
    'tasks': [
      {'id': 'sync', 'title': 'Sync Task'},
    ],
    'permissions': {
      'background': true,
      'notifications': true,
    },
    'requiredFeatures': [
      'cardNavigation',
      'scheduledTasks',
      'localNotifications',
      'navigationBadge',
      'navigationEntries',
    ],
  });
  return InstalledMetaversePlugin(
    manifest: manifest,
    source: source,
    enabled: enabled,
    codeRevision: 'rev-$version',
    installationId: 'inst-$id-$version',
  );
}

class _StubPreloadAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  final _waiters = <(int targetCount, Completer<void> completer)>[];
  Future<ResponseBody> Function(RequestOptions options, int callIndex)? handler;

  Future<void> waitForRequestCount(int count) {
    if (requests.length >= count) return Future<void>.value();
    final completer = Completer<void>();
    _waiters.add((count, completer));
    return completer.future.timeout(const Duration(seconds: 5));
  }

  void _notifyWaiters() {
    _waiters.removeWhere((entry) {
      if (requests.length >= entry.$1) {
        if (!entry.$2.isCompleted) entry.$2.complete();
        return true;
      }
      return false;
    });
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requests.add(options);
    _notifyWaiters();
    final index = requests.length;
    final fn = handler;
    if (fn == null) {
      return Future.value(
        ResponseBody.fromString(
          '<html></html>',
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        ),
      );
    }
    return fn(options, index);
  }

  @override
  void close({bool force = false}) {}
}

String _buildFullPreloadedHtml({
  int userId = 101,
  String username = 'alice',
  String topicTitle = 'Batch 7 Single Compute Topic',
  bool useLegacyAttr = false,
  bool topicListAsMap = false,
}) {
  final topicListObj = {
    'users': [
      {
        'id': userId,
        'username': username,
        'avatar_template': '/user_avatar/linux.do/$username/{size}/1.png',
      },
    ],
    'topic_list': {
      'can_create_topic': true,
      'per_page': 30,
      'topics': [
        {
          'id': 9001,
          'title': topicTitle,
          'fancy_title': topicTitle,
          'slug': 'batch-7-single-compute-topic',
          'posts_count': 3,
          'reply_count': 2,
          'highest_post_number': 3,
          'created_at': '2026-12-10T01:00:00.000Z',
          'last_posted_at': '2026-12-10T02:00:00.000Z',
          'bumped': true,
          'bumped_at': '2026-12-10T02:00:00.000Z',
          'archetype': 'regular',
          'unseen': false,
          'pinned': false,
          'visible': true,
          'closed': false,
          'archived': false,
          'views': 42,
          'like_count': 5,
          'category_id': 4,
          'posters': [
            {
              'extras': 'latest',
              'description': 'Original Poster',
              'user_id': userId,
            },
          ],
        },
      ],
    },
  };

  final preloadedPayload = <String, dynamic>{
    'currentUser': jsonEncode({
      'id': userId,
      'username': username,
      'unread_notifications': 2,
    }),
    'siteSettings': jsonEncode({
      'title': 'FluxDO Test',
      'discourse_reactions_enabled_reactions': 'heart|+1',
      'long_polling_base_url': 'https://ping.linux.do/',
    }),
    'site': jsonEncode({
      'categories': [
        {'id': 4, 'name': 'Dev', 'color': '0088CC', 'slug': 'dev'},
      ],
      'uncategorized_category_id': 1,
    }),
    'topicTrackingStateMeta': jsonEncode({'/latest': 12345}),
    'topicTrackingStates': jsonEncode([
      {
        'topic_id': 9001,
        'highest_post_number': 3,
        'last_read_post_number': 1,
        'category_id': 4,
      },
    ]),
    'topic_list': topicListAsMap ? topicListObj : jsonEncode(topicListObj),
  };

  final encodedPreloaded = jsonEncode(preloadedPayload);
  final dataTag = useLegacyAttr
      ? '<div data-preloaded="${encodedPreloaded.replaceAll('&', '&amp;').replaceAll('"', '&quot;')}"></div>'
      : '<script type="application/json" id="data-preloaded">$encodedPreloaded</script>';

  return '''
<!doctype html>
<html>
<head>
  <meta name="csrf-token" content="csrf-$userId">
  <meta name="shared_session_key" content="session-$userId">
  <meta name="discourse-base-uri" content="/forum/">
  <meta id="data-discourse-setup" data-cdn="https://cdn.linux.do/" data-s3-cdn="https://s3.linux.do/">
  <script src="/assets/plugins/custom-fp.js" data-official="false"></script>
</head>
<body>
  $dataTag
</body>
</html>
''';
}

Future<void> _pumpEventQueue({int ticks = 6}) async {
  for (var i = 0; i < ticks; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('P-P0-8: Metaverse 零插件短路、后台持久 SQLite Isolate 与精准订阅', () {
    test('零插件且无历史库时不创建/不打开 SQLite，也不启动后台 Isolate（含 resumed）', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final tempRoot = await Directory.systemTemp.createTemp(
        'batch7-mv-zero-plugin-',
      );
      final pluginDir = Directory('${tempRoot.path}/metaverse_plugins');
      addTearDown(() async {
        if (await tempRoot.exists()) {
          await tempRoot.delete(recursive: true);
        }
      });

      final taskStore = MetaverseTaskStore(pluginDir);
      final updateStore = MetaverseUpdateStore(pluginDir);
      addTearDown(() async {
        await taskStore.close();
        await updateStore.close();
      });

      // 构造阶段绝不同步建目录或建库。
      expect(await pluginDir.exists(), isFalse);
      expect(await taskStore.databaseExists(), isFalse);
      expect(await updateStore.databaseExists(), isFalse);

      final userNotifier = _TestCurrentUserNotifier(
        User(id: 1, username: 'alice', trustLevel: 2),
      );
      final pluginsNotifier = _TestPluginsController(const []);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secretStoreProvider.overrideWithValue(InMemorySecretStore()),
          metaversePluginDirectoryProvider.overrideWith((_) async => pluginDir),
          metaverseTaskStoreProvider.overrideWith((_) async => taskStore),
          metaverseUpdateStoreProvider.overrideWith((_) async => updateStore),
          metaversePluginsProvider.overrideWith(() => pluginsNotifier),
          metaverseMarketProvider.overrideWith(_EmptyMarketController.new),
          currentUserProvider.overrideWith(() => userNotifier),
        ],
      );
      addTearDown(container.dispose);

      await container.read(metaverseTaskStoreProvider.future);
      await container.read(metaverseUpdateStoreProvider.future);
      final updateState = await container.read(metaverseUpdatesProvider.future);
      expect(updateState.frequency, MetaverseUpdateFrequency.daily);
      expect(updateState.reports, isEmpty);

      final taskDriver = container.read(metaverseTaskDriverProvider);
      final updateDriver = container.read(metaverseUpdateDriverProvider);
      expect(taskDriver, isNotNull);
      expect(updateDriver, isNotNull);

      await _pumpEventQueue();

      // 模拟切后台再回前台 resumed：零插件仍应完全短路，不创建/打开 SQLite。
      taskDriver!.didChangeAppLifecycleState(AppLifecycleState.paused);
      taskDriver.didChangeAppLifecycleState(AppLifecycleState.resumed);
      updateDriver!.didChangeAppLifecycleState(AppLifecycleState.paused);
      updateDriver.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await updateDriver.check();
      await _pumpEventQueue();

      expect(await File(taskStore.path).exists(), isFalse);
      expect(await File(updateStore.path).exists(), isFalse);
      expect(taskStore.hasActiveWorkerForTesting, isFalse);
      expect(updateStore.hasActiveWorkerForTesting, isFalse);
      expect(taskStore.writeCommitCountForTesting, 0);
      expect(updateStore.writeCommitCountForTesting, 0);
    });

    test('后台 Isolate 兼容旧版历史库读写、无实质变更跳过写盘、错误传播完整且关闭后 Windows 可删目录', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'batch7-mv-bg-sqlite-',
      );
      var now = DateTime.utc(2026, 12, 10, 8, 0, 0);
      final plugin = _makeTaskPlugin();

      // 1) 模拟旧版非 WAL 历史数据库，写入既有任务与更新偏好。
      final legacyTaskDb = sqlite3.open('${tempDir.path}/tasks.sqlite');
      legacyTaskDb.execute(
        'CREATE TABLE control (id INTEGER PRIMARY KEY, value TEXT NOT NULL)',
      );
      legacyTaskDb.execute('INSERT INTO control VALUES (1, ?)', [
        jsonEncode({
          'epoch': 3,
          'account': {'id': 7, 'username': 'owner'},
          'plugins': {
            plugin.id: {
              'revision': plugin.codeRevision,
              'source': plugin.source,
              'blocked': <String>[],
            },
          },
          'jobs': {
            '7:${plugin.id}:sync': {
              'id': 'sync',
              'plugin': plugin.id,
              'account': 7,
              'intervalSeconds': 60,
              'background': true,
              'nextAt': now.millisecondsSinceEpoch + 60000,
              'failures': 0,
            },
          },
        }),
      ]);
      legacyTaskDb.close();

      final legacyUpdateDb = sqlite3.open('${tempDir.path}/updates.sqlite');
      legacyUpdateDb.execute(
        'CREATE TABLE settings (id INTEGER PRIMARY KEY, value TEXT NOT NULL)',
      );
      legacyUpdateDb.execute(
        'CREATE TABLE pending (id TEXT PRIMARY KEY, base TEXT NOT NULL, digest TEXT NOT NULL, body BLOB NOT NULL)',
      );
      legacyUpdateDb.execute('INSERT INTO settings VALUES (1, ?)', [
        jsonEncode({
          'frequency': 'weekly',
          'preview': true,
          'excluded': <String>[],
          'reports': <String, dynamic>{},
        }),
      ]);
      legacyUpdateDb.close();

      final taskStore = MetaverseTaskStore(tempDir, clock: () => now);
      final updateStore = MetaverseUpdateStore(tempDir, clock: () => now);

      // 2) 无缝兼容读取旧版历史库。
      final loadedTasks = await taskStore.tasksAsync(7, plugin.id);
      expect(loadedTasks, hasLength(1));
      expect(loadedTasks.single['id'], 'sync');
      expect(taskStore.hasActiveWorkerForTesting, isTrue);

      final loadedUpdate = await updateStore.snapshotAsync();
      expect(loadedUpdate.frequency, MetaverseUpdateFrequency.weekly);
      expect(loadedUpdate.preview, isTrue);
      expect(updateStore.hasActiveWorkerForTesting, isTrue);

      // 3) 无实质变更写操作直接跳过 COMMIT，减少 fsync。
      final commitsBeforeTaskSync = taskStore.writeCommitCountForTesting;
      final skippedBeforeTaskSync = taskStore.skippedWriteCountForTesting;
      await taskStore.syncAsync(
        accountId: 7,
        username: 'owner',
        plugins: [plugin],
      );
      await taskStore.takeEventsAsync();
      expect(taskStore.writeCommitCountForTesting, commitsBeforeTaskSync);
      expect(
        taskStore.skippedWriteCountForTesting,
        greaterThanOrEqualTo(skippedBeforeTaskSync + 2),
      );

      final commitsBeforeUpdateNoop = updateStore.writeCommitCountForTesting;
      final skippedBeforeUpdateNoop = updateStore.skippedWriteCountForTesting;
      await updateStore.setFrequencyAsync(MetaverseUpdateFrequency.weekly);
      await updateStore.setPreviewAsync(true);
      await updateStore.reconcileAsync([plugin]);
      await updateStore.takeEventsAsync();
      expect(updateStore.writeCommitCountForTesting, commitsBeforeUpdateNoop);
      expect(
        updateStore.skippedWriteCountForTesting,
        greaterThanOrEqualTo(skippedBeforeUpdateNoop + 4),
      );

      // 4) 实质变更正确落盘且复用同一后台连接。
      await taskStore.scheduleAsync(
        7,
        plugin.id,
        const MetaverseTaskSchedule('sync', 120),
        background: false,
      );
      expect(taskStore.writeCommitCountForTesting, commitsBeforeTaskSync + 1);
      final updatedTasks = await taskStore.tasksAsync(7, plugin.id);
      expect(updatedTasks.single['intervalSeconds'], 120);

      await updateStore.setFrequencyAsync(MetaverseUpdateFrequency.sixHours);
      expect(
        updateStore.writeCommitCountForTesting,
        commitsBeforeUpdateNoop + 1,
      );
      expect(
        (await updateStore.snapshotAsync()).frequency,
        MetaverseUpdateFrequency.sixHours,
      );

      // 5) 完整跨 Isolate 错误传播。
      await expectLater(
        taskStore.scheduleAsync(
          999,
          plugin.id,
          const MetaverseTaskSchedule('sync', 60),
          background: false,
        ),
        throwsA(
          isA<MetaversePluginCallException>().having(
            (e) => e.message,
            'message',
            'task_account_changed',
          ),
        ),
      );

      // 6) 关闭后台 Isolate 与 SQLite 句柄后，Windows 删除临时目录绝不报文件锁错误。
      await taskStore.close();
      await updateStore.close();
      expect(taskStore.hasActiveWorkerForTesting, isFalse);
      expect(updateStore.hasActiveWorkerForTesting, isFalse);

      // 重开校验数据已完整持久化，再关闭删除。
      final verifyTaskStore = MetaverseTaskStore(tempDir, clock: () => now);
      final verifyUpdateStore = MetaverseUpdateStore(tempDir, clock: () => now);
      expect(
        (await verifyTaskStore.tasksAsync(7, plugin.id))
            .single['intervalSeconds'],
        120,
      );
      expect(
        (await verifyUpdateStore.snapshotAsync()).frequency,
        MetaverseUpdateFrequency.sixHours,
      );
      await verifyTaskStore.close();
      await verifyUpdateStore.close();

      await tempDir.delete(recursive: true);
      expect(await tempDir.exists(), isFalse);
    });

    test('切号/登出按账号代际隔离，过期后台同步不覆盖新账号，无关字段不触发重建或写盘', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final tempDir = await Directory.systemTemp.createTemp(
        'batch7-mv-account-iso-',
      );
      final taskStore = MetaverseTaskStore(tempDir);
      addTearDown(() async {
        await taskStore.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final plugin = _makeTaskPlugin();
      final userNotifier = _TestCurrentUserNotifier(
        User(
          id: 10,
          username: 'accountA',
          trustLevel: 2,
          unreadNotifications: 0,
          gamificationScore: 10,
        ),
      );
      final pluginsNotifier = _TestPluginsController([plugin]);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secretStoreProvider.overrideWithValue(InMemorySecretStore()),
          metaversePluginDirectoryProvider.overrideWith((_) async => tempDir),
          metaverseTaskStoreProvider.overrideWith((_) async => taskStore),
          metaversePluginsProvider.overrideWith(() => pluginsNotifier),
          currentUserProvider.overrideWith(() => userNotifier),
        ],
      );
      addTearDown(container.dispose);

      await container.read(metaverseTaskStoreProvider.future);
      var rebuildCount = 0;
      final sub = container.listen(
        metaverseTaskDriverProvider,
        (_, _) => rebuildCount++,
      );
      addTearDown(sub.close);

      final driverA = container.read(metaverseTaskDriverProvider);
      expect(driverA, isNotNull);
      await _pumpEventQueue();

      final commitsAfterA = taskStore.writeCommitCountForTesting;
      expect(commitsAfterA, 1);
      expect((await taskStore.snapshotAsync())['account']?['id'], 10);

      // 变更无关字段（未读数、积分、状态、AsyncLoading 携带同一用户）：绝不重建 driver 或写盘。
      userNotifier.emitValue(
        User(
          id: 10,
          username: 'accountA',
          trustLevel: 3,
          unreadNotifications: 42,
          allUnreadNotificationsCount: 99,
          gamificationScore: 5000,
          status: UserStatus(description: '在线', emoji: 'wave'),
        ),
      );
      await container.pump();
      // 触发带已有用户的后台刷新 loading 态，同样绝不重建 driver 或写盘。
      final reloadGate = userNotifier.beginReload();
      await container.pump();
      expect(container.read(currentUserProvider).isLoading, isTrue);
      expect(container.read(currentUserProvider).value?.id, 10);
      expect(identical(container.read(metaverseTaskDriverProvider), driverA), isTrue);
      expect(rebuildCount, 0);
      reloadGate.complete(
        User(
          id: 10,
          username: 'accountA',
          trustLevel: 3,
          unreadNotifications: 43,
        ),
      );
      await container.pump();
      await _pumpEventQueue();

      expect(identical(container.read(metaverseTaskDriverProvider), driverA), isTrue);
      expect(rebuildCount, 0);
      expect(taskStore.writeCommitCountForTesting, commitsAfterA);

      // 真实切号到账号 B：重建 driver 并隔离旧代际晚到同步。
      final staleGen = taskStore.syncGenerationForTesting;
      userNotifier.emitValue(User(id: 20, username: 'accountB', trustLevel: 2));
      await container.pump();
      final driverB = container.read(metaverseTaskDriverProvider);
      expect(driverB, isNotNull);
      expect(identical(driverB, driverA), isFalse);
      expect(rebuildCount, 1);
      await _pumpEventQueue();

      // 模拟旧代际 A 的迟到 syncAsync：必须被代际守卫丢弃，绝不覆盖账号 B。
      await taskStore.syncAsync(
        accountId: 10,
        username: 'accountA',
        plugins: [plugin],
        generation: staleGen,
      );
      final snapAfterB = await taskStore.snapshotAsync();
      expect((snapAfterB['account'] as Map?)?['id'], 20);
      expect((snapAfterB['account'] as Map?)?['username'], 'accountB');

      // 登出后账号状态隔离清理。
      userNotifier.emitValue(null);
      await container.pump();
      await _pumpEventQueue();
      final snapAfterLogout = await taskStore.snapshotAsync();
      expect(snapAfterLogout['account'], isNull);
    });

    test('#1 SQLite Worker 握手中连续 close()、在途异常退出与建表失败均不挂死且无 Windows 文件锁残留', () async {
      // (a) 握手中连续两次并发 close()：必须都等待子 Isolate 关闭句柄并退出后才返回。
      final handshakeDir = await Directory.systemTemp.createTemp(
        'batch7-mv-handshake-close-',
      );
      final taskStoreA = MetaverseTaskStore(handshakeDir);
      final updateStoreA = MetaverseUpdateStore(handshakeDir);
      final taskHandshakeEntered = Completer<void>();
      final taskHandshakeRelease = Completer<void>();
      final updateHandshakeEntered = Completer<void>();
      final updateHandshakeRelease = Completer<void>();
      taskStoreA.debugBeforeWorkerHandshake = () {
        if (!taskHandshakeEntered.isCompleted) taskHandshakeEntered.complete();
        return taskHandshakeRelease.future;
      };
      updateStoreA.debugBeforeWorkerHandshake = () {
        if (!updateHandshakeEntered.isCompleted) {
          updateHandshakeEntered.complete();
        }
        return updateHandshakeRelease.future;
      };

      final pendingTaskWrite = taskStoreA.syncAsync(
        accountId: 1,
        username: 'u1',
        plugins: [_makeTaskPlugin()],
      );
      final pendingUpdateWrite = updateStoreA.setPreviewAsync(true);
      await Future.wait([
        taskHandshakeEntered.future.timeout(const Duration(seconds: 5)),
        updateHandshakeEntered.future.timeout(const Duration(seconds: 5)),
      ]);

      // 握手中连续两次调用 close()，此时均尚未完成。
      var taskClose1Done = false;
      var taskClose2Done = false;
      var updateClose1Done = false;
      var updateClose2Done = false;
      final tc1 = taskStoreA.close().then((_) => taskClose1Done = true);
      final tc2 = taskStoreA.close().then((_) => taskClose2Done = true);
      final uc1 = updateStoreA.close().then((_) => updateClose1Done = true);
      final uc2 = updateStoreA.close().then((_) => updateClose2Done = true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(taskClose1Done, isFalse);
      expect(taskClose2Done, isFalse);
      expect(updateClose1Done, isFalse);
      expect(updateClose2Done, isFalse);

      // 放行握手：等待者应因关闭报错，两次 close() 全部完整等待退出后返回。
      final pendingTaskCheck = expectLater(
        pendingTaskWrite,
        throwsA(isA<StateError>()),
      );
      final pendingUpdateCheck = expectLater(
        pendingUpdateWrite,
        throwsA(isA<StateError>()),
      );
      taskHandshakeRelease.complete();
      updateHandshakeRelease.complete();
      await Future.wait([tc1, tc2, uc1, uc2, pendingTaskCheck, pendingUpdateCheck]);
      expect(taskClose1Done && taskClose2Done, isTrue);
      expect(updateClose1Done && updateClose2Done, isTrue);
      expect(taskStoreA.hasActiveWorkerForTesting, isFalse);
      expect(updateStoreA.hasActiveWorkerForTesting, isFalse);
      // 同步删除临时目录：Windows 下无文件锁残留必成功。
      handshakeDir.deleteSync(recursive: true);
      expect(handshakeDir.existsSync(), isFalse);

      // (b) 已开库后交叉并发调用 close() 与 detachWorker()（两库对称）：均等真正退出后返回且无文件锁。
      final crossDir = await Directory.systemTemp.createTemp(
        'batch7-mv-cross-close-',
      );
      final taskStoreCross = MetaverseTaskStore(crossDir);
      final updateStoreCross = MetaverseUpdateStore(crossDir);
      await taskStoreCross.syncAsync(
        accountId: 11,
        username: 'cross',
        plugins: [_makeTaskPlugin()],
      );
      await updateStoreCross.setPreviewAsync(true);
      await Future.wait([
        taskStoreCross.close(),
        taskStoreCross.detachWorker(),
        updateStoreCross.detachWorker(),
        updateStoreCross.close(),
      ]);
      expect(taskStoreCross.hasActiveWorkerForTesting, isFalse);
      expect(updateStoreCross.hasActiveWorkerForTesting, isFalse);
      crossDir.deleteSync(recursive: true);
      expect(crossDir.existsSync(), isFalse);

      // (c) 多个 _pending 同时遇到真实未捕获致命异常退出：全部 _pending 立刻报错，
      // 随后 close() 等待真正 onExit 返回后可立即同步删除 Windows 目录。
      final crashDir = await Directory.systemTemp.createTemp(
        'batch7-mv-worker-crash-',
      );
      final taskStoreB = MetaverseTaskStore(crashDir);
      final updateStoreB = MetaverseUpdateStore(crashDir);
      await taskStoreB.syncAsync(
        accountId: 2,
        username: 'u2',
        plugins: [_makeTaskPlugin()],
      );
      await updateStoreB.setPreviewAsync(true);

      taskStoreB.debugArmCrashOnNextOpForTesting();
      updateStoreB.debugArmCrashOnNextOpForTesting();
      // 并发提交 3 条在途请求，首条命中真实未捕获异常崩掉 Isolate，全部 3 条都必须立刻报错。
      final taskPending = [
        taskStoreB.snapshotAsync().timeout(const Duration(seconds: 5)),
        taskStoreB.badgesAsync(2).timeout(const Duration(seconds: 5)),
        taskStoreB.tasksAsync(2, 'example.tasks').timeout(const Duration(seconds: 5)),
      ];
      final updatePending = [
        updateStoreB.snapshotAsync().timeout(const Duration(seconds: 5)),
        updateStoreB.takeEventsAsync().timeout(const Duration(seconds: 5)),
        updateStoreB.snapshotAsync().timeout(const Duration(seconds: 5)),
      ];
      await Future.wait([
        for (final f in taskPending) expectLater(f, throwsA(isA<StateError>())),
        for (final f in updatePending) expectLater(f, throwsA(isA<StateError>())),
      ]);

      // 崩溃后再次操作应自动拉起新 worker 成功读取已持久化数据。
      expect((await taskStoreB.snapshotAsync())['account']?['id'], 2);
      expect((await updateStoreB.snapshotAsync()).preview, isTrue);
      // 再次触发崩溃后直接 close()，验证等待真正 onExit 后 Windows 可同步删目录。
      taskStoreB.debugArmCrashOnNextOpForTesting();
      updateStoreB.debugArmCrashOnNextOpForTesting();
      await Future.wait([
        expectLater(
          taskStoreB.snapshotAsync().timeout(const Duration(seconds: 5)),
          throwsA(isA<StateError>()),
        ),
        expectLater(
          updateStoreB.snapshotAsync().timeout(const Duration(seconds: 5)),
          throwsA(isA<StateError>()),
        ),
      ]);
      await taskStoreB.close();
      await updateStoreB.close();
      crashDir.deleteSync(recursive: true);
      expect(crashDir.existsSync(), isFalse);

      // (d) sqlite3.open 成功后 WAL/建表阶段失败：在 worker 仍存活（未调 close()）的前提下，
      // 局部打开的句柄必须已在 catch 中释放，Windows 可直接重命名/删除库文件无句柄占用。
      final initFailDir = await Directory.systemTemp.createTemp(
        'batch7-mv-init-fail-',
      );
      final taskStoreC = MetaverseTaskStore(initFailDir)
        ..debugFailAfterOpen = true;
      final updateStoreC = MetaverseUpdateStore(initFailDir)
        ..debugFailAfterOpen = true;
      await expectLater(
        taskStoreC.syncAsync(
          accountId: 3,
          username: 'u3',
          plugins: [_makeTaskPlugin()],
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        updateStoreC.setPreviewAsync(true),
        throwsA(isA<StateError>()),
      );
      expect(taskStoreC.hasActiveWorkerForTesting, isTrue);
      expect(updateStoreC.hasActiveWorkerForTesting, isTrue);
      final taskFile = File(taskStoreC.path);
      final updateFile = File(updateStoreC.path);
      if (taskFile.existsSync()) {
        final renamed = taskFile.renameSync('${taskStoreC.path}.released');
        expect(renamed.existsSync(), isTrue);
      }
      if (updateFile.existsSync()) {
        final renamed = updateFile.renameSync('${updateStoreC.path}.released');
        expect(renamed.existsSync(), isTrue);
      }
      await taskStoreC.close();
      await updateStoreC.close();
      initFailDir.deleteSync(recursive: true);
      expect(initFailDir.existsSync(), isFalse);
    });

    test('#1 spawn 失败零端口泄漏、握手失败延迟退出等待真实 onExit、二次关闭超时无未处理 Zone 异常（两库对称）', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'batch7-mv-spawn-zone-',
      );
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      // (a) Isolate.spawn 抛错（无 onExit 事件）：全部已建 ReceivePort 必须清零且可正常重开。
      final taskSpawnFail = MetaverseTaskStore(tempDir);
      final updateSpawnFail = MetaverseUpdateStore(tempDir);
      addTearDown(() async {
        await taskSpawnFail.close();
        await updateSpawnFail.close();
      });
      taskSpawnFail.debugSpawnIsolate =
          (_, _, {required errorsAreFatal, required onError, required onExit, required debugName}) async {
            throw StateError('injected_spawn_failure_task');
          };
      updateSpawnFail.debugSpawnIsolate =
          (_, _, {required errorsAreFatal, required onError, required onExit, required debugName}) async {
            throw StateError('injected_spawn_failure_update');
          };

      await expectLater(
        taskSpawnFail.syncAsync(
          accountId: 1,
          username: 'u1',
          plugins: [_makeTaskPlugin()],
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        updateSpawnFail.setPreviewAsync(true),
        throwsA(isA<StateError>()),
      );
      expect(taskSpawnFail.openWorkerPortCountForTesting, 0);
      expect(updateSpawnFail.openWorkerPortCountForTesting, 0);

      // 恢复正常 spawn 后可干净重开读写并关闭。
      taskSpawnFail.debugSpawnIsolate = null;
      updateSpawnFail.debugSpawnIsolate = null;
      await taskSpawnFail.syncAsync(
        accountId: 1,
        username: 'u1',
        plugins: [_makeTaskPlugin()],
      );
      await updateSpawnFail.setPreviewAsync(true);
      expect((await taskSpawnFail.snapshotAsync())['account']?['id'], 1);
      expect((await updateSpawnFail.snapshotAsync()).preview, isTrue);
      await taskSpawnFail.close();
      await updateSpawnFail.close();
      expect(taskSpawnFail.openWorkerPortCountForTesting, 0);
      expect(updateSpawnFail.openWorkerPortCountForTesting, 0);

      // (b) 握手失败后子 Isolate 延迟退出：onSpawned 已提前登记退出凭据，
      // close() 绝不提前返回，严格等到真实 onExit 触发后才完成并释放全部端口。
      Future<void> verifyDelayedExitOnHandshakeFailure(bool isTask) async {
        final dir = await Directory.systemTemp.createTemp(
          'batch7-mv-delayed-exit-${isTask ? 'task' : 'update'}-',
        );
        SendPort? capturedExit;
        var killCount = 0;
        if (isTask) {
          final store = MetaverseTaskStore(dir)
            ..debugKillTimeout = const Duration(milliseconds: 20)
            ..debugCloseTimeout = const Duration(seconds: 2)
            ..debugSpawnIsolate =
                (_, _, {required errorsAreFatal, required onError, required onExit, required debugName}) async {
                  capturedExit = onExit;
                  return (_) => killCount++;
                }
            ..debugBeforeWorkerHandshake = () async {
              throw StateError('handshake_aborted');
            };
          addTearDown(() async {
            capturedExit?.send(null);
            await store.close();
            if (dir.existsSync()) dir.deleteSync(recursive: true);
          });
          await expectLater(
            store.syncAsync(
              accountId: 2,
              username: 'u2',
              plugins: [_makeTaskPlugin()],
            ),
            throwsA(isA<StateError>()),
          );
          expect(killCount, greaterThanOrEqualTo(1));
          var closed = false;
          final closeFuture = store.close().then((_) => closed = true);
          await Future<void>.delayed(const Duration(milliseconds: 40));
          expect(closed, isFalse, reason: '未收到真实 onExit 前 close() 不得提前返回');
          capturedExit!.send(null);
          await closeFuture.timeout(const Duration(seconds: 2));
          expect(closed, isTrue);
          expect(store.openWorkerPortCountForTesting, 0);
        } else {
          final store = MetaverseUpdateStore(dir)
            ..debugKillTimeout = const Duration(milliseconds: 20)
            ..debugCloseTimeout = const Duration(seconds: 2)
            ..debugSpawnIsolate =
                (_, _, {required errorsAreFatal, required onError, required onExit, required debugName}) async {
                  capturedExit = onExit;
                  return (_) => killCount++;
                }
            ..debugBeforeWorkerHandshake = () async {
              throw StateError('handshake_aborted');
            };
          addTearDown(() async {
            capturedExit?.send(null);
            await store.close();
            if (dir.existsSync()) dir.deleteSync(recursive: true);
          });
          await expectLater(
            store.setPreviewAsync(true),
            throwsA(isA<StateError>()),
          );
          expect(killCount, greaterThanOrEqualTo(1));
          var closed = false;
          final closeFuture = store.close().then((_) => closed = true);
          await Future<void>.delayed(const Duration(milliseconds: 40));
          expect(closed, isFalse, reason: '未收到真实 onExit 前 close() 不得提前返回');
          capturedExit!.send(null);
          await closeFuture.timeout(const Duration(seconds: 2));
          expect(closed, isTrue);
          expect(store.openWorkerPortCountForTesting, 0);
        }
      }

      await verifyDelayedExitOnHandshakeFailure(true);
      await verifyDelayedExitOnHandshakeFailure(false);

      // (c) 二次关闭超时：在 runZonedGuarded 内调用方捕获 TimeoutException，
      // 且严禁任何派生 Future（如 unawaited(whenComplete)）泄漏未处理 Zone 错误！
      Future<void> verifyDoubleTimeoutNoZoneLeak(bool isTask) async {
        final dir = await Directory.systemTemp.createTemp(
          'batch7-mv-close-timeout-${isTask ? 'task' : 'update'}-',
        );
        final dummyCommandPort = ReceivePort();
        SendPort? capturedExit;
        var killCount = 0;
        final unhandledErrors = <Object>[];

        try {
          await runZonedGuarded(() async {
            if (isTask) {
              final store = MetaverseTaskStore(dir)
                ..debugCloseTimeout = const Duration(milliseconds: 25)
                ..debugKillTimeout = const Duration(milliseconds: 25)
                ..debugSpawnIsolate =
                    (_, message, {required errorsAreFatal, required onError, required onExit, required debugName}) async {
                      capturedExit = onExit;
                      (message[0]! as SendPort).send(dummyCommandPort.sendPort);
                      return (_) => killCount++;
                    };
              // 发起一次操作让 worker 完成握手，随后挂起操作并触发 close() 超时。
              dummyCommandPort.listen((Object? raw) {
                if (raw is Map && raw['op'] == 'attach') {
                  // 忽略后续所有 op（含 'close'），确定性制造 close 与 kill 双超时。
                }
              });
              final opFuture = store.snapshotAsync();
              // 稍等握手挂接完成（snapshot 不会短路因为我们先写入标记）。
              unawaited(opFuture.catchError((Object _) => <String, dynamic>{}));
              final syncFuture = store.syncAsync(
                accountId: 9,
                username: 'u9',
                plugins: [_makeTaskPlugin()],
              );
              unawaited(syncFuture.catchError((Object _) => const <int>[]));
              await Future<void>.delayed(const Duration(milliseconds: 30));

              Object? caught;
              try {
                await store.close();
              } catch (e) {
                caught = e;
              }
              expect(caught, isA<TimeoutException>());
              expect(killCount, greaterThanOrEqualTo(1));
              await Future<void>.delayed(const Duration(milliseconds: 40));

              // 最终触发真实 onExit 并重试 close() 干净收尾。
              capturedExit!.send(null);
              await store.close();
              expect(store.openWorkerPortCountForTesting, 0);
            } else {
              final store = MetaverseUpdateStore(dir)
                ..debugCloseTimeout = const Duration(milliseconds: 25)
                ..debugKillTimeout = const Duration(milliseconds: 25)
                ..debugSpawnIsolate =
                    (_, message, {required errorsAreFatal, required onError, required onExit, required debugName}) async {
                      capturedExit = onExit;
                      (message[0]! as SendPort).send(dummyCommandPort.sendPort);
                      return (_) => killCount++;
                    };
              dummyCommandPort.listen((_) {});
              final writeFuture = store.setPreviewAsync(true);
              unawaited(writeFuture.catchError((Object _) {}));
              await Future<void>.delayed(const Duration(milliseconds: 30));

              Object? caught;
              try {
                await store.close();
              } catch (e) {
                caught = e;
              }
              expect(caught, isA<TimeoutException>());
              expect(killCount, greaterThanOrEqualTo(1));
              await Future<void>.delayed(const Duration(milliseconds: 40));

              capturedExit!.send(null);
              await store.close();
              expect(store.openWorkerPortCountForTesting, 0);
            }
          }, (error, _) {
            unhandledErrors.add(error);
          });
          expect(
            unhandledErrors,
            isEmpty,
            reason: '二次关闭超时绝不能派生未处理错误 Future 泄漏到 Zone',
          );
        } finally {
          dummyCommandPort.close();
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        }
      }

      await verifyDoubleTimeoutNoZoneLeak(true);
      await verifyDoubleTimeoutNoZoneLeak(false);
    });

    test('#1(d) 早期握手 onError/onExit 零 Zone 泄漏 + 真实 ProviderContainer.dispose() 双超时零 Zone 泄漏（两库对称）', () async {
      // (a) 挂起 beforeHandshake 期间覆盖三种早期事件顺序：
      //     1) 握手前 onError（早于 SendPort）
      //     2) 握手前 onExit（早于 SendPort）
      //     3) 先送达有效 SendPort、再送达 onError 且延迟 onExit（触发清理超时，绝不能把原错覆写为 TimeoutException）
      //     推进事件循环后释放 beforeHandshake：启动必须抛精确原错、Zone 零泄漏、最终端口归零！
      Future<void> verifyEarlyHandshakeErrorNoZoneLeak({
        required bool isTask,
        required bool sendOnErrorFirst,
        bool sendPortBeforeError = false,
      }) async {
        final dir = await Directory.systemTemp.createTemp(
          'batch7-mv-early-${isTask ? 'task' : 'update'}-${sendPortBeforeError ? 'port-err' : (sendOnErrorFirst ? 'err' : 'exit')}-',
        );
        final dummyCmdPort = ReceivePort();
        SendPort? capturedHandshake;
        SendPort? capturedError;
        SendPort? capturedExit;
        final beforeHandshakeEntered = Completer<void>();
        final releaseBeforeHandshake = Completer<void>();
        final unhandledErrors = <Object>[];
        final expectedErrorMatcher = isA<StateError>().having(
          (e) => e.message,
          'message',
          contains(sendOnErrorFirst ? 'early_boom' : 'exited during start'),
        );

        try {
          await runZonedGuarded(() async {
            if (isTask) {
              final store = MetaverseTaskStore(dir)
                ..debugKillTimeout = const Duration(milliseconds: 25)
                ..debugCloseTimeout = const Duration(seconds: 2)
                ..debugSpawnIsolate =
                    (_, message, {required errorsAreFatal, required onError, required onExit, required debugName}) async {
                      capturedHandshake = message[0]! as SendPort;
                      capturedError = onError;
                      capturedExit = onExit;
                      return (_) {};
                    }
                ..debugBeforeWorkerHandshake = () {
                  if (!beforeHandshakeEntered.isCompleted) {
                    beforeHandshakeEntered.complete();
                  }
                  return releaseBeforeHandshake.future;
                };

              final opFuture = store.syncAsync(
                accountId: 11,
                username: 'early_task',
                plugins: [_makeTaskPlugin()],
              );
              await beforeHandshakeEntered.future.timeout(
                const Duration(seconds: 2),
              );
              if (sendPortBeforeError) {
                capturedHandshake!.send(dummyCmdPort.sendPort);
                await Future<void>.delayed(const Duration(milliseconds: 10));
              }
              if (sendOnErrorFirst) {
                capturedError!.send(['early_boom', 'stack']);
              } else {
                capturedExit!.send(null);
              }
              // 推进多轮事件循环：此时尚未 await handshakeCompleter.future，
              // 若未预先 .ignore() 必然向 Zone 泄漏未处理异步错误！
              await Future<void>.delayed(const Duration(milliseconds: 35));
              releaseBeforeHandshake.complete();

              // 若为 sendPortBeforeError 且不立刻发 onExit，外层 catch 会经历 killTimeout(25ms) 超时，
              // 但最终传播给调用方的仍必须是原始 early_boom（绝不能被 TimeoutException 覆盖）。
              await expectLater(opFuture, throwsA(expectedErrorMatcher));
              if (sendOnErrorFirst) {
                capturedExit!.send(null);
              }
              await store.close();
              expect(store.openWorkerPortCountForTesting, 0);
            } else {
              final store = MetaverseUpdateStore(dir)
                ..debugKillTimeout = const Duration(milliseconds: 25)
                ..debugCloseTimeout = const Duration(seconds: 2)
                ..debugSpawnIsolate =
                    (_, message, {required errorsAreFatal, required onError, required onExit, required debugName}) async {
                      capturedHandshake = message[0]! as SendPort;
                      capturedError = onError;
                      capturedExit = onExit;
                      return (_) {};
                    }
                ..debugBeforeWorkerHandshake = () {
                  if (!beforeHandshakeEntered.isCompleted) {
                    beforeHandshakeEntered.complete();
                  }
                  return releaseBeforeHandshake.future;
                };

              final opFuture = store.setPreviewAsync(true);
              await beforeHandshakeEntered.future.timeout(
                const Duration(seconds: 2),
              );
              if (sendPortBeforeError) {
                capturedHandshake!.send(dummyCmdPort.sendPort);
                await Future<void>.delayed(const Duration(milliseconds: 10));
              }
              if (sendOnErrorFirst) {
                capturedError!.send(['early_boom', 'stack']);
              } else {
                capturedExit!.send(null);
              }
              await Future<void>.delayed(const Duration(milliseconds: 35));
              releaseBeforeHandshake.complete();

              await expectLater(opFuture, throwsA(expectedErrorMatcher));
              if (sendOnErrorFirst) {
                capturedExit!.send(null);
              }
              await store.close();
              expect(store.openWorkerPortCountForTesting, 0);
            }
          }, (error, _) {
            unhandledErrors.add(error);
          });
          expect(
            unhandledErrors,
            isEmpty,
            reason:
                '早期握手 ${sendPortBeforeError ? 'SendPort+onError' : (sendOnErrorFirst ? 'onError' : 'onExit')} 绝不能泄漏未处理 Zone 错误',
          );
        } finally {
          if (!releaseBeforeHandshake.isCompleted) {
            releaseBeforeHandshake.complete();
          }
          dummyCmdPort.close();
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        }
      }

      await verifyEarlyHandshakeErrorNoZoneLeak(
        isTask: true,
        sendOnErrorFirst: true,
      );
      await verifyEarlyHandshakeErrorNoZoneLeak(
        isTask: true,
        sendOnErrorFirst: false,
      );
      await verifyEarlyHandshakeErrorNoZoneLeak(
        isTask: true,
        sendOnErrorFirst: true,
        sendPortBeforeError: true,
      );
      await verifyEarlyHandshakeErrorNoZoneLeak(
        isTask: false,
        sendOnErrorFirst: true,
      );
      await verifyEarlyHandshakeErrorNoZoneLeak(
        isTask: false,
        sendOnErrorFirst: false,
      );
      await verifyEarlyHandshakeErrorNoZoneLeak(
        isTask: false,
        sendOnErrorFirst: true,
        sendPortBeforeError: true,
      );

      // (b) 真实 ProviderContainer.dispose() 触发 taskStoreProvider / updateStoreProvider /
      // updateDriverProvider 关闭与分离双超时：确认真实发出 close/kill 且两阶段超时日志到达后才放行 onExit，
      // Zone 错误数必须为 0，onExit 后两库端口归零！
      final disposeDir = await Directory.systemTemp.createTemp(
        'batch7-mv-container-dispose-',
      );
      final taskDummyPort = ReceivePort();
      final updateDummyPort = ReceivePort();
      SendPort? taskExit;
      SendPort? updateExit;
      var taskCloseCommands = 0;
      var updateCloseCommands = 0;
      var taskKillCalls = 0;
      var updateKillCalls = 0;
      final taskTimeoutLogged = Completer<void>();
      final updateCloseTimeoutLogged = Completer<void>();
      final updateDetachTimeoutLogged = Completer<void>();
      final unhandledDisposeErrors = <Object>[];
      late MetaverseTaskStore realTaskStore;
      late MetaverseUpdateStore realUpdateStore;
      final previousDebugPrint = debugPrint;

      try {
        debugPrint = (String? message, {int? wrapWidth}) {
          if (message != null && message.contains('TimeoutException')) {
            if (message.contains('关闭插件任务存储失败') &&
                !taskTimeoutLogged.isCompleted) {
              taskTimeoutLogged.complete();
            }
            if (message.contains('关闭插件更新存储失败') &&
                !updateCloseTimeoutLogged.isCompleted) {
              updateCloseTimeoutLogged.complete();
            }
            if (message.contains('分离插件更新后台线程失败') &&
                !updateDetachTimeoutLogged.isCompleted) {
              updateDetachTimeoutLogged.complete();
            }
          }
          previousDebugPrint(message, wrapWidth: wrapWidth);
        };

        await runZonedGuarded(() async {
          SharedPreferences.setMockInitialValues({});
          final prefs = await SharedPreferences.getInstance();
          final container = ProviderContainer(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              secretStoreProvider.overrideWithValue(InMemorySecretStore()),
              metaversePluginDirectoryProvider.overrideWith(
                (_) async => disposeDir,
              ),
              metaversePluginsProvider.overrideWith(
                () => _TestPluginsController(const []),
              ),
              metaverseMarketProvider.overrideWith(_EmptyMarketController.new),
              currentUserProvider.overrideWith(
                () => _TestCurrentUserNotifier(
                  User(id: 12, username: 'dispose_user', trustLevel: 2),
                ),
              ),
            ],
          );

          realTaskStore = await container.read(
            metaverseTaskStoreProvider.future,
          );
          realUpdateStore = await container.read(
            metaverseUpdateStoreProvider.future,
          );
          // 同时激活 updateDriverProvider 以覆盖其 close() -> unawaited(store.detachWorker())。
          container.read(metaverseUpdateDriverProvider);

          taskDummyPort.listen((Object? raw) {
            if (raw is Map && raw['op'] == 'close') {
              taskCloseCommands++;
            }
          });
          updateDummyPort.listen((Object? raw) {
            if (raw is Map && raw['op'] == 'close') {
              updateCloseCommands++;
            }
          });

          realTaskStore
            ..debugCloseTimeout = const Duration(milliseconds: 25)
            ..debugKillTimeout = const Duration(milliseconds: 25)
            ..debugSpawnIsolate =
                (_, message, {required errorsAreFatal, required onError, required onExit, required debugName}) async {
                  taskExit = onExit;
                  (message[0]! as SendPort).send(taskDummyPort.sendPort);
                  return (_) {
                    taskKillCalls++;
                  };
                };
          realUpdateStore
            ..debugCloseTimeout = const Duration(milliseconds: 25)
            ..debugKillTimeout = const Duration(milliseconds: 25)
            ..debugSpawnIsolate =
                (_, message, {required errorsAreFatal, required onError, required onExit, required debugName}) async {
                  updateExit = onExit;
                  (message[0]! as SendPort).send(updateDummyPort.sendPort);
                  return (_) {
                    updateKillCalls++;
                  };
                };

          // 启动两个无响应 worker 并完成握手。
          unawaited(
            realTaskStore
                .syncAsync(
                  accountId: 12,
                  username: 'dispose_user',
                  plugins: [_makeTaskPlugin()],
                )
                .catchError((Object _) => const <int>[]),
          );
          unawaited(
            realUpdateStore
                .setPreviewAsync(true)
                .catchError((Object _) {}),
          );
          await Future<void>.delayed(const Duration(milliseconds: 35));
          expect(realTaskStore.hasActiveWorkerForTesting, isTrue);
          expect(realUpdateStore.hasActiveWorkerForTesting, isTrue);

          // 销毁真实 ProviderContainer：触发全部 ref.onDispose(unawaited(close/detachWorker)) 双超时！
          container.dispose();

          // 确定性等待两阶段超时经由 catchError 日志完成，取代固定延时。
          await Future.wait<void>([
            taskTimeoutLogged.future,
            updateCloseTimeoutLogged.future,
            updateDetachTimeoutLogged.future,
          ]).timeout(const Duration(seconds: 2));

          // 在发送 onExit 前明确断言：容器销毁确实发起了 close + kill，而非空壳通过！
          expect(taskCloseCommands, greaterThanOrEqualTo(1));
          expect(updateCloseCommands, greaterThanOrEqualTo(1));
          expect(taskKillCalls, greaterThanOrEqualTo(1));
          expect(updateKillCalls, greaterThanOrEqualTo(1));

          // 最终触发真实 onExit 并确认端口全部清零。
          taskExit!.send(null);
          updateExit!.send(null);
          await realTaskStore.close();
          await realUpdateStore.close();
          expect(realTaskStore.openWorkerPortCountForTesting, 0);
          expect(realUpdateStore.openWorkerPortCountForTesting, 0);
        }, (error, _) {
          unhandledDisposeErrors.add(error);
        });
        expect(
          unhandledDisposeErrors,
          isEmpty,
          reason: 'ProviderContainer.dispose() 触发关闭/分离双超时绝不能泄漏 Zone 异常',
        );
      } finally {
        debugPrint = previousDebugPrint;
        taskDummyPort.close();
        updateDummyPort.close();
        if (disposeDir.existsSync()) disposeDir.deleteSync(recursive: true);
      }
    });

    test('#2 空目录首写后紧随异步读与三操作交错保持严格 FIFO（两库对称）', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'batch7-mv-write-read-order-',
      );
      final updateStore = MetaverseUpdateStore(tempDir);
      final taskStore = MetaverseTaskStore(tempDir);
      final handshakeEntered = Completer<void>();
      final handshakeRelease = Completer<void>();
      updateStore.debugBeforeWorkerHandshake = () {
        if (!handshakeEntered.isCompleted) handshakeEntered.complete();
        return handshakeRelease.future;
      };
      addTearDown(() async {
        if (!handshakeRelease.isCompleted) handshakeRelease.complete();
        await updateStore.close();
        await taskStore.close();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      // 空目录：同一调用栈连续发出 setPreviewAsync(true) -> snapshotAsync() -> setPreviewAsync(false)。
      expect(await updateStore.databaseExists(), isFalse);
      final w1 = updateStore.setPreviewAsync(true);
      final r2 = updateStore.snapshotAsync();
      final w3 = updateStore.setPreviewAsync(false);
      await handshakeEntered.future.timeout(const Duration(seconds: 5));
      expect(await updateStore.databaseExists(), isFalse);

      var readCompletedEarly = false;
      unawaited(r2.then((_) => readCompletedEarly = true));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(readCompletedEarly, isFalse);

      handshakeRelease.complete();
      await w1;
      final midState = await r2;
      await w3;
      final finalState = await updateStore.snapshotAsync();
      expect(midState.preview, isTrue, reason: '中间读绝不能排到第二次写之后');
      expect(finalState.preview, isFalse);

      // 任务库同理：空目录同一调用栈 W1(account 1) -> R2 -> W3(account 2) 严格 FIFO。
      final plugin = _makeTaskPlugin();
      final tw1 = taskStore.syncAsync(
        accountId: 1,
        username: 'first',
        plugins: [plugin],
      );
      final tr2 = taskStore.snapshotAsync();
      final tw3 = taskStore.syncAsync(
        accountId: 2,
        username: 'second',
        plugins: [plugin],
      );
      await tw1;
      final midTaskSnap = await tr2;
      await tw3;
      final finalTaskSnap = await taskStore.snapshotAsync();
      expect((midTaskSnap['account'] as Map?)?['id'], 1);
      expect((finalTaskSnap['account'] as Map?)?['id'], 2);
    });

    test('#2 零插件启用第 1 个插件且挂起握手期间调 tasks.schedule 等待就绪成功，卸载/登出时隔离拒绝', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final tempDir = await Directory.systemTemp.createTemp(
        'batch7-mv-first-plugin-schedule-',
      );
      final taskStore = MetaverseTaskStore(tempDir);
      final plugin = _makeTaskPlugin();
      final userNotifier = _TestCurrentUserNotifier(
        User(id: 10, username: 'alice', trustLevel: 2),
      );
      final pluginsNotifier = _TestPluginsController(const []);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secretStoreProvider.overrideWithValue(InMemorySecretStore()),
          metaversePluginDirectoryProvider.overrideWith((_) async => tempDir),
          metaverseTaskStoreProvider.overrideWith((_) async => taskStore),
          metaversePluginsProvider.overrideWith(() => pluginsNotifier),
          currentUserProvider.overrideWith(() => userNotifier),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await taskStore.close();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      await container.read(metaverseTaskStoreProvider.future);
      final driverSub = container.listen(metaverseTaskDriverProvider, (_, _) {});
      addTearDown(driverSub.close);
      final zeroDriver = container.read(metaverseTaskDriverProvider);
      expect(zeroDriver, isNotNull);
      await _pumpEventQueue();
      expect(await taskStore.databaseExists(), isFalse);

      // 挂起首次建库 worker 握手，模拟启用第 1 个插件瞬间后台 sync 尚未完成。
      final handshakeEntered = Completer<void>();
      final handshakeRelease = Completer<void>();
      taskStore.debugBeforeWorkerHandshake = () {
        if (!handshakeEntered.isCompleted) handshakeEntered.complete();
        return handshakeRelease.future;
      };

      pluginsNotifier.setPlugins([plugin]);
      await container.pump();
      final activeDriver = container.read(metaverseTaskDriverProvider);
      expect(activeDriver, isNotNull);
      await handshakeEntered.future.timeout(const Duration(seconds: 5));

      void productionCheckActive(ProviderContainer c, int expectedAccount, String id) {
        final currentId = c.read(currentUserProvider).value?.id;
        final installed = c.read(metaversePluginsProvider).any(
          (p) => p.id == id && p.enabled && p.suspendedReason == null,
        );
        if (currentId != expectedAccount || !installed) {
          throw const MetaversePluginCallException('task_cancelled');
        }
      }

      final actions = MetaverseTaskActions(
        taskStore,
        plugin.manifest,
        10,
        changed: () => container.read(metaverseTaskDriverProvider)!.changed(),
        checkActive: () => productionCheckActive(container, 10, plugin.id),
      );

      var scheduleFinishedBeforeSync = false;
      final scheduleFuture = actions.call('tasks.schedule', {
        'id': 'sync',
        'intervalSeconds': 60,
        'background': false,
      }).then((value) {
        scheduleFinishedBeforeSync = true;
        return value;
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(scheduleFinishedBeforeSync, isFalse);

      // 在插件 A 握手挂起期间新增插件 B 触发 driver 换代：
      // 旧 driver close() 完成旧 gen 后，新 driver 同帧注册新 gen，A 的 tasks.schedule
      // 必须继续等待新 driver 把 [A, B] 落盘完成再执行，绝不提前放行报 task_account_changed。
      final pluginB = _makeTaskPlugin(id: 'example.second', version: '1.0.0');
      pluginsNotifier.setPlugins([plugin, pluginB]);
      await container.pump();
      final replacedDriver = container.read(metaverseTaskDriverProvider);
      expect(identical(replacedDriver, activeDriver), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(scheduleFinishedBeforeSync, isFalse);

      // 放行握手：新 driver 完成 [A, B] 同步后放行 A 的 tasks.schedule 成功落盘。
      handshakeRelease.complete();
      expect(await scheduleFuture, isTrue);
      final jobs = await taskStore.tasksAsync(10, plugin.id);
      expect(jobs, hasLength(1));
      expect(jobs.single['id'], 'sync');
    });

    test('#2 独立用例：首写挂起期间仅卸载插件（账号仍在线）由真实 provider 拒绝旧动作', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final tempDir = await Directory.systemTemp.createTemp(
        'batch7-mv-only-uninstall-',
      );
      final taskStore = MetaverseTaskStore(tempDir);
      final plugin = _makeTaskPlugin();
      final userNotifier = _TestCurrentUserNotifier(
        User(id: 11, username: 'bob', trustLevel: 2),
      );
      final pluginsNotifier = _TestPluginsController(const []);
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secretStoreProvider.overrideWithValue(InMemorySecretStore()),
          metaversePluginDirectoryProvider.overrideWith((_) async => tempDir),
          metaverseTaskStoreProvider.overrideWith((_) async => taskStore),
          metaversePluginsProvider.overrideWith(() => pluginsNotifier),
          currentUserProvider.overrideWith(() => userNotifier),
        ],
      );
      final syncEntered = Completer<void>();
      final syncRelease = Completer<void>();
      addTearDown(() async {
        if (!syncRelease.isCompleted) syncRelease.complete();
        container.dispose();
        await taskStore.close();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      await container.read(metaverseTaskStoreProvider.future);
      final driverSub = container.listen(metaverseTaskDriverProvider, (_, _) {});
      addTearDown(driverSub.close);
      await _pumpEventQueue();

      taskStore.debugBeforeWorkerHandshake = () {
        if (!syncEntered.isCompleted) syncEntered.complete();
        return syncRelease.future;
      };
      pluginsNotifier.setPlugins([plugin]);
      await container.pump();
      await syncEntered.future.timeout(const Duration(seconds: 5));

      final actions = MetaverseTaskActions(
        taskStore,
        plugin.manifest,
        11,
        changed: () => container.read(metaverseTaskDriverProvider)!.changed(),
        checkActive: () {
          final currentId = container.read(currentUserProvider).value?.id;
          final installed = container.read(metaversePluginsProvider).any(
            (p) => p.id == plugin.id && p.enabled && p.suspendedReason == null,
          );
          if (currentId != 11 || !installed) {
            throw const MetaversePluginCallException('task_cancelled');
          }
        },
      );
      final blockedSchedule = actions.call('tasks.schedule', {
        'id': 'sync',
        'intervalSeconds': 60,
        'background': false,
      });
      final blockedCheck = expectLater(
        blockedSchedule,
        throwsA(
          isA<MetaversePluginCallException>().having(
            (e) => e.message,
            'message',
            'task_cancelled',
          ),
        ),
      );

      // 仅卸载插件，账号保持 11 在线。
      pluginsNotifier.setPlugins(const []);
      await container.pump();
      expect(container.read(currentUserProvider).value?.id, 11);
      syncRelease.complete();

      await blockedCheck;
      await _pumpEventQueue();
      expect(await taskStore.tasksAsync(11, plugin.id), isEmpty);
    });

    test('#2 独立用例：首写挂起期间仅登出账号（插件仍已安装）由真实 provider 拒绝旧动作', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final tempDir = await Directory.systemTemp.createTemp(
        'batch7-mv-only-logout-',
      );
      final taskStore = MetaverseTaskStore(tempDir);
      final plugin = _makeTaskPlugin();
      final userNotifier = _TestCurrentUserNotifier(
        User(id: 12, username: 'carol', trustLevel: 2),
      );
      final pluginsNotifier = _TestPluginsController(const []);
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secretStoreProvider.overrideWithValue(InMemorySecretStore()),
          metaversePluginDirectoryProvider.overrideWith((_) async => tempDir),
          metaverseTaskStoreProvider.overrideWith((_) async => taskStore),
          metaversePluginsProvider.overrideWith(() => pluginsNotifier),
          currentUserProvider.overrideWith(() => userNotifier),
        ],
      );
      final syncEntered = Completer<void>();
      final syncRelease = Completer<void>();
      addTearDown(() async {
        if (!syncRelease.isCompleted) syncRelease.complete();
        container.dispose();
        await taskStore.close();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      await container.read(metaverseTaskStoreProvider.future);
      final driverSub = container.listen(metaverseTaskDriverProvider, (_, _) {});
      addTearDown(driverSub.close);
      await _pumpEventQueue();

      taskStore.debugBeforeWorkerHandshake = () {
        if (!syncEntered.isCompleted) syncEntered.complete();
        return syncRelease.future;
      };
      pluginsNotifier.setPlugins([plugin]);
      await container.pump();
      await syncEntered.future.timeout(const Duration(seconds: 5));

      final actions = MetaverseTaskActions(
        taskStore,
        plugin.manifest,
        12,
        changed: () => container.read(metaverseTaskDriverProvider)!.changed(),
        checkActive: () {
          final currentId = container.read(currentUserProvider).value?.id;
          final installed = container.read(metaversePluginsProvider).any(
            (p) => p.id == plugin.id && p.enabled && p.suspendedReason == null,
          );
          if (currentId != 12 || !installed) {
            throw const MetaversePluginCallException('task_cancelled');
          }
        },
      );
      final blockedSchedule = actions.call('tasks.schedule', {
        'id': 'sync',
        'intervalSeconds': 60,
        'background': false,
      });
      final blockedCheck = expectLater(
        blockedSchedule,
        throwsA(
          isA<MetaversePluginCallException>().having(
            (e) => e.message,
            'message',
            'task_cancelled',
          ),
        ),
      );

      // 仅登出账号，插件列表仍保留 plugin。
      userNotifier.emitValue(null);
      await container.pump();
      expect(container.read(metaversePluginsProvider), hasLength(1));
      syncRelease.complete();

      await blockedCheck;
      await _pumpEventQueue();
      expect(await taskStore.tasksAsync(12, plugin.id), isEmpty);
    });

    test('#2 当前代际同步失败不冒充就绪放行动作（不误报 task_account_changed），新一轮同步成功后自动恢复', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final tempDir = await Directory.systemTemp.createTemp(
        'batch7-mv-sync-fail-propagate-',
      );
      final taskStore = MetaverseTaskStore(tempDir);
      final pluginA = _makeTaskPlugin(id: 'example.alpha');
      final pluginB = _makeTaskPlugin(id: 'example.beta');
      final userNotifier = _TestCurrentUserNotifier(
        User(id: 15, username: 'dana', trustLevel: 2),
      );
      final pluginsNotifier = _TestPluginsController(const []);
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secretStoreProvider.overrideWithValue(InMemorySecretStore()),
          metaversePluginDirectoryProvider.overrideWith((_) async => tempDir),
          metaverseTaskStoreProvider.overrideWith((_) async => taskStore),
          metaversePluginsProvider.overrideWith(() => pluginsNotifier),
          currentUserProvider.overrideWith(() => userNotifier),
        ],
      );
      final failHandshakeEntered = Completer<void>();
      final failHandshakeRelease = Completer<void>();
      addTearDown(() async {
        if (!failHandshakeRelease.isCompleted) failHandshakeRelease.complete();
        container.dispose();
        await taskStore.close();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      await container.read(metaverseTaskStoreProvider.future);
      final driverSub = container.listen(metaverseTaskDriverProvider, (_, _) {});
      addTearDown(driverSub.close);
      await _pumpEventQueue();

      // 注入首次开库失败并挂起握手，再挂载真实 tasks.schedule 动作等待该代际。
      taskStore.debugFailAfterOpen = true;
      taskStore.debugBeforeWorkerHandshake = () {
        if (!failHandshakeEntered.isCompleted) failHandshakeEntered.complete();
        return failHandshakeRelease.future;
      };
      pluginsNotifier.setPlugins([pluginA]);
      await container.pump();
      await failHandshakeEntered.future.timeout(const Duration(seconds: 5));

      final actions = MetaverseTaskActions(
        taskStore,
        pluginA.manifest,
        15,
        changed: () => container.read(metaverseTaskDriverProvider)!.changed(),
        checkActive: () {
          final currentId = container.read(currentUserProvider).value?.id;
          final installed = container.read(metaversePluginsProvider).any(
            (p) => p.id == pluginA.id && p.enabled && p.suspendedReason == null,
          );
          if (currentId != 15 || !installed) {
            throw const MetaversePluginCallException('task_cancelled');
          }
        },
      );

      final failedScheduleFuture = actions.call('tasks.schedule', {
        'id': 'sync',
        'intervalSeconds': 60,
        'background': false,
      });
      final failedCheck = expectLater(
        failedScheduleFuture,
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('injected_task_store_init_failure'),
          ),
        ),
      );
      failHandshakeRelease.complete();
      await failedCheck;
      // 同一失败代际后续再次调用也不得放行进入 schedule() 报 task_account_changed。
      await expectLater(
        actions.call('tasks.schedule', {
          'id': 'sync',
          'intervalSeconds': 60,
          'background': false,
        }),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('injected_task_store_init_failure'),
          ),
        ),
      );
      expect(taskStore.writeCommitCountForTesting, 0);

      // 恢复开库故障并重开 worker、触发新一轮同步（如新增插件 B）：新动作正常等待并成功落盘！
      await taskStore.detachWorker();
      taskStore.debugFailAfterOpen = false;
      taskStore.debugBeforeWorkerHandshake = null;
      pluginsNotifier.setPlugins([pluginA, pluginB]);
      await container.pump();

      expect(
        await actions.call('tasks.schedule', {
          'id': 'sync',
          'intervalSeconds': 60,
          'background': false,
        }),
        isTrue,
      );
      final jobs = await taskStore.tasksAsync(15, pluginA.id);
      expect(jobs, hasLength(1));
      expect(jobs.single['id'], 'sync');
    });

    test('#3 确定性写锁信号、提交前换代 ROLLBACK 与重建 driver 单调代际不回绕（零 FFI 零延时猜进度）', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final pluginA = _makeTaskPlugin(id: 'example.alpha', version: '1.0.0');
      final pluginB = _makeTaskPlugin(id: 'example.beta', version: '1.0.0');
      final bytesA = Uint8List.fromList([1, 2, 3]);
      final bytesB = Uint8List.fromList([4, 5, 6, 7, 8]);

      // (a) 先等 takeEventsAsync 完成后再由外部 sqlite3 持 BEGIN IMMEDIATE 写锁，
      // 等 debugOnReconcileWriteLockBusy 确定性信号证明旧 reconcile([A]) 真的在等写锁，
      // 随后发布 [A, B] + driver.schedule() 并放锁：旧轮跳过，B 的 bytes/digest 100% 完好。
      final dirA = await Directory.systemTemp.createTemp('batch7-mv-upd-lock-');
      final storeA = MetaverseUpdateStore(dirA);
      final pluginsNotifierA = _TestPluginsController([pluginA]);
      final tokenA = storeA.begin(force: true)!;
      storeA.report(tokenA, pluginA, '1.1.0', 'ready', bytes: bytesA, digest: 'digest-a');
      storeA.report(tokenA, pluginB, '1.1.0', 'ready', bytes: bytesB, digest: 'digest-b');
      storeA.finish(tokenA, failed: false);
      await storeA.snapshotAsync();

      Database? blockerDb;
      void releaseBlocker() {
        final db = blockerDb;
        blockerDb = null;
        if (db == null) return;
        try {
          db.execute('COMMIT');
        } catch (_) {}
        db.close();
      }

      final containerA = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secretStoreProvider.overrideWithValue(InMemorySecretStore()),
          metaversePluginDirectoryProvider.overrideWith((_) async => dirA),
          metaverseUpdateStoreProvider.overrideWith((_) async => storeA),
          metaversePluginsProvider.overrideWith(() => pluginsNotifierA),
          metaverseMarketProvider.overrideWith(_EmptyMarketController.new),
        ],
      );
      addTearDown(() async {
        releaseBlocker();
        containerA.dispose();
        await storeA.close();
        if (dirA.existsSync()) dirA.deleteSync(recursive: true);
      });

      final takeEventsDone = Completer<void>();
      final lockBusyHit = Completer<void>();
      var armedLockOnce = false;
      storeA.debugAfterTakeEvents = () {
        // takeEventsAsync 已彻底完成并释放连接锁，此时立刻用外部 sqlite3 持 BEGIN IMMEDIATE 写锁。
        if (!armedLockOnce) {
          armedLockOnce = true;
          blockerDb = sqlite3.open(storeA.path);
          blockerDb!.execute('BEGIN IMMEDIATE');
          if (!takeEventsDone.isCompleted) takeEventsDone.complete();
        }
      };
      storeA.debugOnReconcileWriteLockBusy = () {
        if (!lockBusyHit.isCompleted) lockBusyHit.complete();
      };

      await containerA.read(metaverseUpdateStoreProvider.future);
      await containerA.read(metaverseUpdatesProvider.future);
      final driverA = containerA.read(metaverseUpdateDriverProvider)!;
      await takeEventsDone.future.timeout(const Duration(seconds: 5));
      await lockBusyHit.future.timeout(const Duration(seconds: 5));

      // 此时已 100% 确定旧 reconcile([A]) 命中了真实 SQLite 写锁冲突。
      pluginsNotifierA.setPlugins([pluginA, pluginB]);
      await containerA.pump();
      driverA.schedule();
      releaseBlocker();
      await driverA.waitForScheduleIdleForTesting();

      final pendingA1 = storeA.pending(pluginA.id);
      final pendingB1 = storeA.pending(pluginB.id);
      expect(pendingA1?.digest, 'digest-a');
      expect(pendingB1, isNotNull);
      expect(pendingB1!.digest, 'digest-b');
      expect(pendingB1.bytes, bytesB);

      // (b) 利用 debugBeforeReconcileCommit 在拿锁复核删行后、COMMIT 前推进代际，
      // 断言旧事务立即 ROLLBACK，B 的 bytes 与 digest 100% 完好。
      final dirB = await Directory.systemTemp.createTemp('batch7-mv-upd-commit-');
      final storeB = MetaverseUpdateStore(dirB);
      final pluginsNotifierB = _TestPluginsController([pluginA]);
      final tokenB = storeB.begin(force: true)!;
      storeB.report(tokenB, pluginA, '1.1.0', 'ready', bytes: bytesA, digest: 'digest-a');
      storeB.report(tokenB, pluginB, '1.1.0', 'ready', bytes: bytesB, digest: 'digest-b');
      storeB.finish(tokenB, failed: false);
      await storeB.snapshotAsync();

      final containerB = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secretStoreProvider.overrideWithValue(InMemorySecretStore()),
          metaversePluginDirectoryProvider.overrideWith((_) async => dirB),
          metaverseUpdateStoreProvider.overrideWith((_) async => storeB),
          metaversePluginsProvider.overrideWith(() => pluginsNotifierB),
          metaverseMarketProvider.overrideWith(_EmptyMarketController.new),
        ],
      );
      addTearDown(() async {
        containerB.dispose();
        await storeB.close();
        if (dirB.existsSync()) dirB.deleteSync(recursive: true);
      });

      var commitHookFired = false;
      await containerB.read(metaverseUpdateStoreProvider.future);
      late MetaverseUpdateDriver driverB;
      storeB.debugBeforeReconcileCommit = () {
        if (commitHookFired) return;
        commitHookFired = true;
        // 模拟拿锁删行后、COMMIT 前主 Isolate 并发发布 [A, B] 并调度新一轮。
        pluginsNotifierB.setPlugins([pluginA, pluginB]);
        driverB.schedule();
      };
      driverB = containerB.read(metaverseUpdateDriverProvider)!;
      await driverB.waitForScheduleIdleForTesting();

      expect(commitHookFired, isTrue);
      final pendingB2 = storeB.pending(pluginB.id);
      expect(pendingB2, isNotNull);
      expect(pendingB2!.digest, 'digest-b');
      expect(pendingB2.bytes, bytesB);

      // (c) 同一 Store 销毁旧 driver 后重建新 driver：
      // 新 driver 首次 schedule() 分配的 catalogVersion 严格大于旧值，合法 reconcile 立即生效。
      final dirC = await Directory.systemTemp.createTemp('batch7-mv-upd-rebuild-');
      final storeC = MetaverseUpdateStore(dirC);
      final pluginsNotifierC = _TestPluginsController([pluginA]);
      final tokenC = storeC.begin(force: true)!;
      storeC.report(tokenC, pluginA, '1.1.0', 'ready', bytes: bytesA, digest: 'digest-a');
      storeC.report(tokenC, pluginB, '1.1.0', 'ready', bytes: bytesB, digest: 'digest-b');
      storeC.finish(tokenC, failed: false);

      final containerC1 = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secretStoreProvider.overrideWithValue(InMemorySecretStore()),
          metaversePluginDirectoryProvider.overrideWith((_) async => dirC),
          metaverseUpdateStoreProvider.overrideWith((_) async => storeC),
          metaversePluginsProvider.overrideWith(() => pluginsNotifierC),
          metaverseMarketProvider.overrideWith(_EmptyMarketController.new),
        ],
      );
      final containerC2 = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secretStoreProvider.overrideWithValue(InMemorySecretStore()),
          metaversePluginDirectoryProvider.overrideWith((_) async => dirC),
          metaverseUpdateStoreProvider.overrideWith((_) async => storeC),
          metaversePluginsProvider.overrideWith(
            () => _TestPluginsController([pluginA]),
          ),
          metaverseMarketProvider.overrideWith(_EmptyMarketController.new),
        ],
      );
      addTearDown(() async {
        containerC1.dispose();
        containerC2.dispose();
        await storeC.close();
        if (dirC.existsSync()) dirC.deleteSync(recursive: true);
      });

      await containerC1.read(metaverseUpdateStoreProvider.future);
      final oldDriver = containerC1.read(metaverseUpdateDriverProvider)!;
      // 推进几轮旧版本号后直接关闭旧 driver。
      oldDriver.schedule();
      oldDriver.schedule();
      oldDriver.close();
      final versionAfterOldClose = storeC.catalogVersion;
      expect(versionAfterOldClose, greaterThanOrEqualTo(3));

      // 同一 Store 重新写入待清理候选 B（仅安装了 A），挂新 driver 验证首次 schedule 立即清理 B。
      final tokenC2 = storeC.begin(force: true)!;
      storeC.report(tokenC2, pluginB, '1.1.0', 'ready', bytes: bytesB, digest: 'digest-b');
      storeC.finish(tokenC2, failed: false);
      expect(storeC.pending(pluginB.id), isNotNull);

      await containerC2.read(metaverseUpdateStoreProvider.future);
      final newDriver = containerC2.read(metaverseUpdateDriverProvider)!;
      expect(storeC.catalogVersion, greaterThan(versionAfterOldClose));
      await newDriver.waitForScheduleIdleForTesting();
      expect(storeC.pending(pluginB.id), isNull, reason: '重建后的新 driver 合法 reconcile 不得被误判过期');
      expect(storeC.pending(pluginA.id)?.digest, 'digest-a');
    });

    test('#3 两次重叠 changed() 消费任务事件，每条日志精确落盘 1 次零丢失零重复', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final tempDir = await Directory.systemTemp.createTemp(
        'batch7-mv-task-events-',
      );
      final logDir = Directory('${tempDir.path}/logs');
      await LogWriter.initForTesting(logDir);

      final taskStore = MetaverseTaskStore(tempDir);
      final plugin = _makeTaskPlugin(id: 'example.logger');
      final userNotifier = _TestCurrentUserNotifier(
        User(id: 33, username: 'logger', trustLevel: 2),
      );
      final pluginsNotifier = _TestPluginsController([plugin]);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secretStoreProvider.overrideWithValue(InMemorySecretStore()),
          metaversePluginDirectoryProvider.overrideWith((_) async => tempDir),
          metaverseTaskStoreProvider.overrideWith((_) async => taskStore),
          metaversePluginsProvider.overrideWith(() => pluginsNotifier),
          currentUserProvider.overrideWith(() => userNotifier),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await taskStore.close();
        await LogWriter.resetForTesting();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      await container.read(metaverseTaskStoreProvider.future);
      final driver = container.read(metaverseTaskDriverProvider)!;
      await _pumpEventQueue();

      // 入队两条插件任务事件。
      taskStore.queueEvents(33, [
        {
          'timestamp': '2026-12-10T08:00:01.000Z',
          'level': 'info',
          'pluginId': plugin.id,
          'event': 'task_evt_1',
          'message': 'first event',
        },
        {
          'timestamp': '2026-12-10T08:00:02.000Z',
          'level': 'info',
          'pluginId': plugin.id,
          'event': 'task_evt_2',
          'message': 'second event',
        },
      ]);

      final enteredTake = Completer<void>();
      final releaseTake = Completer<void>();
      var takeCalls = 0;
      taskStore.debugBeforeTakeEvents = () async {
        takeCalls++;
        if (takeCalls == 1) {
          if (!enteredTake.isCompleted) enteredTake.complete();
          await releaseTake.future;
        }
      };

      final firstChanged = driver.changed();
      await enteredTake.future.timeout(const Duration(seconds: 5));
      // 在第一次 changed() 消费事件期间触发重叠的第二次 changed()。
      final secondChanged = driver.changed();
      releaseTake.complete();
      await Future.wait([firstChanged, secondChanged]);

      final logged = await LogWriter.readPluginContent(plugin.id);
      final lines = const LineSplitter()
          .convert(logged)
          .where((l) => l.isNotEmpty)
          .toList();
      expect(
        lines.where((l) => l.contains('task_evt_1')).length,
        1,
        reason: 'task_evt_1 必须精确落盘 1 次',
      );
      expect(
        lines.where((l) => l.contains('task_evt_2')).length,
        1,
        reason: 'task_evt_2 必须精确落盘 1 次',
      );
    });
  });

  group('P-P0-9: TimeUtils 懒加载、UA 持久化缓存刷新与冷启动编排', () {
    test('TimeUtils 保留 latest_all 完整历史精度且未提前初始化即可按需懒加载解析常见时区', () {
      final timeUtilsSource = File('lib/utils/time_utils.dart').readAsStringSync();
      expect(timeUtilsSource, contains("package:timezone/data/latest_all.dart"));

      TimeUtils.resetTimezoneForTesting();
      expect(TimeUtils.isTimezoneInitializedForTesting, isFalse);

      // 不提前调 initialize()，直接解析带时区时间应自动按需懒加载并准确转换。
      final shanghaiMorning = TimeUtils.parseZonedTime(
        '2026-06-15',
        time: '08:30:00',
        ianaZone: 'Asia/Shanghai',
      );
      expect(TimeUtils.isTimezoneInitializedForTesting, isTrue);
      expect(shanghaiMorning, isNotNull);
      expect(shanghaiMorning!.toUtc(), DateTime.utc(2026, 6, 15, 0, 30, 0));

      // 纽约夏令时（EDT = UTC-4）：2026-06-15 00:30 UTC => 2026-06-14 20:30
      final nyWallTime = TimeUtils.convertToZone(
        shanghaiMorning,
        'America/New_York',
      );
      expect(nyWallTime, DateTime(2026, 6, 14, 20, 30, 0));

      expect(
        TimeUtils.isSameZone(
          'Asia/Shanghai',
          'Asia/Hong_Kong',
          at: shanghaiMorning,
        ),
        isTrue,
      );
      expect(TimeUtils.isValidTimezone('Europe/London'), isTrue);
      expect(TimeUtils.isValidTimezone('Asia/Tokyo'), isTrue);
      expect(TimeUtils.isValidTimezone('Not/A_Timezone'), isFalse);
    });

    test('UA 缓存命中零 WebView 启动、系统升级自动失效、后台刷新 single-flight 且同步更新 Dio', () async {
      addTearDown(AppConstants.resetUserAgentForTesting);
      AppConstants.resetUserAgentForTesting();

      var env = 'windows|10.0.22631';
      var fetchCount = 0;
      AppConstants.debugEnvKeyProvider = () => env;
      AppConstants.debugRuntimeUaFetcher = () async {
        fetchCount++;
        return 'Mozilla/5.0 FreshRuntime/135.0';
      };

      const cachedUa = 'Mozilla/5.0 CachedRuntime/134.0';
      SharedPreferences.setMockInitialValues({
        AppConstants.cachedUserAgentPrefKey: cachedUa,
        AppConstants.cachedUserAgentEnvKey: env,
      });
      final prefs = await SharedPreferences.getInstance();

      // 1) 缓存命中：零 WebView 启动立即可用。
      final hit = AppConstants.initUserAgentFromCache(prefs);
      expect(hit, isTrue);
      expect(AppConstants.userAgent, cachedUa);
      expect(AppConstants.initializedUserAgent, cachedUa);
      expect(await AppConstants.getUserAgent(), cachedUa);
      expect(fetchCount, 0);

      // 2) 系统版本升级：缓存自动失效，立即使用默认 UA 启动（不阻塞 WebView）。
      AppConstants.resetUserAgentForTesting();
      env = 'windows|10.0.26100';
      final gate = Completer<String?>();
      AppConstants.debugEnvKeyProvider = () => env;
      AppConstants.debugRuntimeUaFetcher = () {
        fetchCount++;
        return gate.future;
      };

      final hitAfterUpgrade = AppConstants.initUserAgentFromCache(prefs);
      expect(hitAfterUpgrade, isFalse);
      expect(AppConstants.initializedUserAgent, isNull);
      expect(AppConstants.userAgent, isNotEmpty);
      expect(AppConstants.userAgent, isNot(cachedUa));
      expect(fetchCount, 0);

      final dio = Dio(BaseOptions(headers: {'User-Agent': AppConstants.userAgent}));
      AppConstants.registerDioForUserAgentSync(dio);

      // 3) 首帧后后台并发刷新：single-flight 共享同一 Future，仅触发 1 次底层获取。
      final f1 = AppConstants.refreshUserAgentInBackground(prefs: prefs);
      final f2 = AppConstants.refreshUserAgentInBackground(prefs: prefs);
      final f3 = AppConstants.refreshUserAgentInBackground(prefs: prefs);
      expect(identical(f1, f2), isTrue);
      expect(identical(f2, f3), isTrue);
      expect(fetchCount, 1);

      const refreshedUa = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/136.0.0.0';
      gate.complete(refreshedUa);
      final results = await Future.wait([f1, f2, f3]);
      expect(results, [refreshedUa, refreshedUa, refreshedUa]);
      expect(AppConstants.userAgent, refreshedUa);
      expect(AppConstants.initializedUserAgent, refreshedUa);
      expect(dio.options.headers['User-Agent'], refreshedUa);
      expect(prefs.getString(AppConstants.cachedUserAgentPrefKey), refreshedUa);
      expect(prefs.getString(AppConstants.cachedUserAgentEnvKey), env);

      // 4) 后台刷新异常或超时静默兜底且不破坏现有缓存，之后允许重新刷新。
      AppConstants.debugRuntimeUaFetcher = () async {
        fetchCount++;
        throw StateError('webview crashed');
      };
      expect(
        await AppConstants.refreshUserAgentInBackground(prefs: prefs),
        isNull,
      );
      expect(AppConstants.userAgent, refreshedUa);
      expect(prefs.getString(AppConstants.cachedUserAgentPrefKey), refreshedUa);

      AppConstants.debugWebViewUaTimeout = const Duration(milliseconds: 20);
      AppConstants.debugRuntimeUaFetcher = () {
        fetchCount++;
        return Completer<String?>().future;
      };
      expect(
        await AppConstants.refreshUserAgentInBackground(prefs: prefs),
        isNull,
      );
      expect(AppConstants.userAgent, refreshedUa);
    });

    test('冷启动编排器首帧前并发且不阻塞后移任务，main() 首帧前已移除 TZDB 与阻塞 UA', () async {
      final events = <String>[];
      final pre1 = Completer<void>();
      final pre2 = Completer<void>();
      final firstFrame = Completer<void>();
      var postRan = 0;
      var postDone = Completer<void>();

      final bootstrapFuture = runStartupBootstrap(
        preFirstFrameTasks: [
          () async {
            events.add('pre1:start');
            await pre1.future;
            events.add('pre1:end');
          },
          () async {
            events.add('pre2:start');
            await pre2.future;
            events.add('pre2:end');
          },
        ],
        launchApp: () {
          events.add('launchApp');
        },
        firstFrameReady: firstFrame.future,
        postFirstFrameTasks: [
          () async {
            events.add('post1:fail');
            throw StateError('post task error should be isolated');
          },
          () async {
            events.add('post2:ok');
            postRan++;
            if (!postDone.isCompleted) postDone.complete();
          },
        ],
      );

      // 首帧前两项任务已同时启动（并行而非串行），尚未调用 launchApp 与后移任务。
      await Future<void>.delayed(Duration.zero);
      expect(events, containsAll(['pre1:start', 'pre2:start']));
      expect(events, isNot(contains('launchApp')));
      expect(postRan, 0);

      pre2.complete();
      pre1.complete();
      await bootstrapFuture;

      expect(events.last, 'launchApp');
      expect(postRan, 0);

      // 首帧光栅化完成后才触发后移任务，且单个失败不阻断其他后移任务。
      firstFrame.complete();
      await postDone.future.timeout(const Duration(seconds: 2));
      expect(postRan, 1);
      expect(events, containsAll(['post1:fail', 'post2:ok']));

      // 契约核验：main() 阶段 1/首帧前不再阻塞等待 TimeUtils.initialize() 或 AppConstants.initUserAgent()。
      final mainSource = File('lib/main.dart').readAsStringSync();
      final mainBodyStart = mainSource.indexOf('Future<void> main(');
      final launchAppIndex = mainSource.indexOf('launchApp:', mainBodyStart);
      final preRunAppSegment = mainSource.substring(mainBodyStart, launchAppIndex);
      expect(preRunAppSegment, contains('AppConstants.initUserAgentFromCache(prefs)'));
      expect(preRunAppSegment, isNot(contains('AppConstants.initUserAgent(')));
      expect(preRunAppSegment, isNot(contains('TimeUtils.initialize()')));
      // 60 秒维护任务返回真实 async Future，不再以 unawaited(...) + Future.value() 吞掉 sweep 异常。
      final postTasksSegment = mainSource.substring(
        mainSource.indexOf('postFirstFrameTasks:', mainBodyStart),
        mainSource.indexOf('/// 只给 textTheme', mainBodyStart),
      );
      expect(postTasksSegment, contains('await BlobImageCache.sweep(prefs);'));
      expect(
        postTasksSegment,
        isNot(contains('unawaited(() async {\n          await Future.delayed(const Duration(seconds: 60))')),
      );
    });

    test('#4 VPN 恢复 DoH 冷启动零阻塞 + 代理快照防重启提示误判 + 首个 WebView 准确等待环境', () async {
      // (a) VPN 上次压制 DoH -> 冷启动 syncInitialState() 恢复 DoH 且挂起 Environment 时首帧不阻塞。
      const pathProviderChannel = MethodChannel(
        'plugins.flutter.io/path_provider',
      );
      final supportDir = await Directory.systemTemp.createTemp(
        'batch7-vpn-support-',
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, (call) async {
            return supportDir.path;
          });
      SharedPreferences.setMockInitialValues({
        'vpn_auto_toggle_enabled': true,
        'vpn_suppressed_doh': true,
        'doh_enabled': false,
      });
      final prefs = await SharedPreferences.getInstance();
      AppConstants.resetUserAgentForTesting();
      WindowsWebViewEnvironmentService.instance.resetForTesting();
      WebViewSettings.resetPolyfillForTesting();
      WebViewSettings.debugPolyfillAssetLoader = (_) async => '/* polyfill */';
      final vpn = VpnAutoToggleService.instance;
      addTearDown(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProviderChannel, null);
        vpn.debugNetworkSettingsService = null;
        vpn.debugWindowsVpnActiveOverride = null;
        WindowsWebViewEnvironmentService.instance.resetForTesting();
        WebViewSettings.resetPolyfillForTesting();
        AppConstants.resetUserAgentForTesting();
        if (supportDir.existsSync()) {
          supportDir.deleteSync(recursive: true);
        }
      });

      final envCreateStarted = Completer<void>();
      final envCreateGate = Completer<WebViewEnvironment?>();
      final fakeEnv = _FakeWebViewEnvironment();
      final envService = WindowsWebViewEnvironmentService.instance;
      envService.debugForceSupportedForTesting = true;
      envService.debugUserDataFolderOverride = () async => 'C:/fake/webview2';
      envService.debugCreateEnvironmentOverride = (settings) {
        if (!envCreateStarted.isCompleted) envCreateStarted.complete();
        return envCreateGate.future;
      };

      final netSettings = NetworkSettingsService.forTesting(
        coreService: _FakeNetCoreService(),
        ensureCaReady: () async => true,
      );
      vpn.debugNetworkSettingsService = netSettings;
      vpn.debugWindowsVpnActiveOverride = () async => false;
      vpn.initialize(prefs);

      var launched = false;
      final firstFrame = Completer<void>();

      await runStartupBootstrap(
        preFirstFrameTasks: [
          () async {
            if (WindowsWebViewEnvironmentService.instance.isSupported) {
              WindowsWebViewEnvironmentService.instance
                  .beginStartupProxyDecision();
            }
            try {
              await netSettings.initialize(
                prefs,
                deferWebViewEnvironmentStart: true,
              );
              await vpn.syncInitialState(
                const [ConnectivityResult.wifi],
                deferWebViewEnvironment: true,
              );
            } finally {
              WindowsWebViewEnvironmentService.instance
                  .completeStartupProxyDecision();
            }
            if (WindowsWebViewEnvironmentService.instance.isSupported) {
              unawaited(WindowsWebViewEnvironmentService.instance.initialize());
            }
          },
        ],
        launchApp: () => launched = true,
        firstFrameReady: firstFrame.future,
        postFirstFrameTasks: const [],
      ).timeout(const Duration(seconds: 2));

      // Environment 创建仍被挂住，但 DoH 已恢复且 runStartupBootstrap 立刻执行 launchApp 零阻塞！
      expect(launched, isTrue);
      expect(netSettings.current.dohEnabled, isTrue);
      expect(vpn.isDohSuppressed, isFalse);
      expect(envCreateGate.isCompleted, isFalse);
      await envCreateStarted.future.timeout(const Duration(seconds: 2));

      // 此时首个 WebView 创建（SiteWebViewRuntime）必须准确等待该 Environment 就绪。
      var webViewPrepared = false;
      final prepareFuture = SiteWebViewRuntime.instance
          .prepareCreateResourcesForTesting(isWindowsOverride: true)
          .then((res) {
            webViewPrepared = true;
            return res;
          });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(webViewPrepared, isFalse);

      envCreateGate.complete(fakeEnv);
      final prepared = await prepareFuture.timeout(const Duration(seconds: 2));
      expect(identical(prepared.environment, fakeEnv), isTrue);

      // (b) 代理快照：创建 Environment 使用代理 A 挂起期间切换为代理 B，完成后准确告警需要重启。
      envService.resetForTesting();
      SharedPreferences.setMockInitialValues({});
      final proxyStarted = Completer<void>();
      final proxyGate = Completer<WebViewEnvironment?>();
      String? capturedArgs;
      envService.debugForceSupportedForTesting = true;
      envService.debugUserDataFolderOverride = () async => 'C:/fake/webview2';
      envService.debugCreateEnvironmentOverride = (settings) {
        capturedArgs = settings.additionalBrowserArguments;
        if (!proxyStarted.isCompleted) proxyStarted.complete();
        return proxyGate.future;
      };

      await envService.setProxy(
        'http://127.0.0.1:18001',
        waitForEnvironment: false,
      );
      await proxyStarted.future.timeout(const Duration(seconds: 2));
      expect(capturedArgs, contains('--proxy-server=http://127.0.0.1:18001'));

      // 创建仍挂起期间将期望代理切到 B。
      await envService.setProxy(
        'http://127.0.0.1:18002',
        waitForEnvironment: false,
      );
      proxyGate.complete(_FakeWebViewEnvironment());
      await envService.initialize();

      expect(envService.activeProxyUrl, 'http://127.0.0.1:18001');
      expect(envService.desiredProxyUrl, 'http://127.0.0.1:18002');
      expect(envService.proxyRestartRequired, isTrue);
      expect(envService.proxyRestartRequiredNotifier.value, isTrue);
    });

    test('#4(a) 冷启动 VPN 检测挂起期间触发真实指纹探针与模板状态回调，决策前原生 WebViewEnvironment.create 严格为 0', () async {
      SharedPreferences.setMockInitialValues({
        'vpn_auto_toggle_enabled': true,
        'vpn_suppressed_doh': true,
        'doh_enabled': false,
      });
      final prefs = await SharedPreferences.getInstance();
      final fakePlatform = _FakeInAppWebViewPlatform();
      final previousPlatform = InAppWebViewPlatform.instance;
      InAppWebViewPlatform.instance = fakePlatform;
      final envService = WindowsWebViewEnvironmentService.instance;
      envService.resetForTesting();
      FingerprintTemplateService.instance.reset();

      var createCalls = 0;
      String? firstCreateArgs;
      final createDone = Completer<void>();
      envService.debugForceSupportedForTesting = true;
      envService.debugUserDataFolderOverride = () async => 'C:/fake/webview2';
      envService.debugCreateEnvironmentOverride = (settings) async {
        createCalls++;
        firstCreateArgs ??= settings.additionalBrowserArguments;
        if (!createDone.isCompleted) createDone.complete();
        return _FakeWebViewEnvironment();
      };

      // 让真实 FingerprintTemplateService.instance.ensure() 需要校准模板，进入 _probe() 等待 initialize()。
      FingerprintTemplateService.instance.debugStatusOverride = (_) async => {
        'ready': false,
        'needs_revalidation': true,
        'user_agent': 'old-ua',
      };
      FingerprintTemplateService.instance.debugUserAgentOverride = () async =>
          'Mozilla/5.0 Batch7Probe/1.0';

      final netSettings = NetworkSettingsService.forTesting(
        coreService: _FakeNetCoreService(),
        ensureCaReady: () async => true,
        attachListeners: true,
      );
      final vpnGate = Completer<bool>();
      final vpn = VpnAutoToggleService.instance;
      vpn.debugNetworkSettingsService = netSettings;
      vpn.debugWindowsVpnActiveOverride = () => vpnGate.future;
      vpn.initialize(prefs);

      addTearDown(() {
        if (!vpnGate.isCompleted) vpnGate.complete(false);
        FingerprintTemplateService.instance.debugStatusOverride = null;
        FingerprintTemplateService.instance.debugUserAgentOverride = null;
        FingerprintTemplateService.instance.reset();
        netSettings.disposeForTesting();
        vpn.debugNetworkSettingsService = null;
        vpn.debugWindowsVpnActiveOverride = null;
        envService.resetForTesting();
        if (previousPlatform != null) {
          InAppWebViewPlatform.instance = previousPlatform;
        }
      });

      envService.beginStartupProxyDecision();
      await netSettings.initialize(
        prefs,
        deferWebViewEnvironmentStart: true,
      );
      // 发起挂起中的 VPN 初始同步。
      final vpnSyncFuture = vpn.syncInitialState(
        const [ConnectivityResult.wifi],
        deferWebViewEnvironment: true,
      );

      // 在 VPN 决策尚未落定前，主动触发真实普通指纹探针与模板状态回调（calibrationRevision）。
      unawaited(
        FingerprintTemplateService.instance.ensure(18888, waitForH3: false),
      );
      FingerprintTemplateService.instance.calibrationRevision.value++;
      await Future<void>.delayed(const Duration(milliseconds: 40));

      // 关键硬断言：VPN 最终代理决策完成前，原生 WebViewEnvironment.create 必须严格为 0！
      expect(createCalls, 0);

      // 放行 VPN 决策：DoH 恢复，下发最终本地代理 127.0.0.1:18888，然后解除冷启动门禁并启动创建。
      vpnGate.complete(false);
      await vpnSyncFuture;
      envService.completeStartupProxyDecision();
      await envService.initialize().timeout(const Duration(seconds: 2));
      await createDone.future.timeout(const Duration(seconds: 2));

      expect(createCalls, 1);
      expect(firstCreateArgs, contains('--proxy-server=http://127.0.0.1:18888'));
      expect(envService.activeProxyUrl, 'http://127.0.0.1:18888');
    });

    test('#4(b) 仅压制上游代理（非 DoH）经真实监听器与防抖链路恢复，syncInitialState 返回后首次创建 Environment 即使用最终代理而非直连', () async {
      SharedPreferences.setMockInitialValues({
        'vpn_auto_toggle_enabled': true,
        'vpn_suppressed_doh': false,
        'vpn_suppressed_proxy': true,
        'doh_enabled': false,
        'http_proxy_enabled': false,
        'http_proxy_host': '127.0.0.1',
        'http_proxy_port': 7890,
      });
      final prefs = await SharedPreferences.getInstance();
      final envService = WindowsWebViewEnvironmentService.instance;
      envService.resetForTesting();
      final proxyService = ProxySettingsService.instance;
      await proxyService.initialize(prefs);
      await proxyService.setServer(
        protocol: UpstreamProxyProtocol.http,
        host: '127.0.0.1',
        port: 7890,
      );
      await proxyService.setEnabled(false);

      String? firstCreateArgs;
      var createCalls = 0;
      envService.debugForceSupportedForTesting = true;
      envService.debugUserDataFolderOverride = () async => 'C:/fake/webview2';
      envService.debugCreateEnvironmentOverride = (settings) async {
        createCalls++;
        firstCreateArgs ??= settings.additionalBrowserArguments;
        return _FakeWebViewEnvironment();
      };

      // attachListeners: true 让 ProxySettingsService.notifier 走真实 350ms 防抖监听链路！
      final netSettings = NetworkSettingsService.forTesting(
        coreService: _FakeNetCoreService(),
        ensureCaReady: () async => true,
        attachListeners: true,
      );
      final vpn = VpnAutoToggleService.instance;
      vpn.debugNetworkSettingsService = netSettings;
      vpn.debugWindowsVpnActiveOverride = () async => false;
      vpn.initialize(prefs);

      addTearDown(() async {
        netSettings.disposeForTesting();
        vpn.debugNetworkSettingsService = null;
        vpn.debugWindowsVpnActiveOverride = null;
        await proxyService.setEnabled(false);
        envService.resetForTesting();
      });

      envService.beginStartupProxyDecision();
      try {
        await netSettings.initialize(
          prefs,
          deferWebViewEnvironmentStart: true,
        );
        // 初始无 DoH 且上游代理被压制 -> 中间态为直连。
        expect(envService.desiredProxyUrl, isNull);
        expect(createCalls, 0);

        await vpn.syncInitialState(
          const [ConnectivityResult.wifi],
          deferWebViewEnvironment: true,
        );
      } finally {
        envService.completeStartupProxyDecision();
      }

      // syncInitialState 返回瞬间（零等待 350ms 防抖！）最终代理必须已冲刷落定！
      expect(proxyService.current.enabled, isTrue);
      expect(envService.desiredProxyUrl, 'http://127.0.0.1:18888');
      expect(createCalls, 0);

      await envService.initialize();
      expect(createCalls, 1);
      expect(firstCreateArgs, contains('--proxy-server=http://127.0.0.1:18888'));
      expect(envService.activeProxyUrl, 'http://127.0.0.1:18888');
    });

    testWidgets('#4(c) 显式启动总门禁在「上游代理被压制、当前直连」下跨过 15 秒（20 秒虚拟时钟）绝不自行超时放行，释放后仅创建 1 次并携带最终代理', (tester) async {
      const pathProviderChannel = MethodChannel(
        'plugins.flutter.io/path_provider',
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, (_) async => null);
      SharedPreferences.setMockInitialValues({
        'vpn_auto_toggle_enabled': true,
        'vpn_suppressed_doh': false,
        'vpn_suppressed_proxy': true,
        'doh_enabled': false,
        'http_proxy_enabled': false,
        'http_proxy_host': '127.0.0.1',
        'http_proxy_port': 7890,
      });
      final prefs = await SharedPreferences.getInstance();
      final envService = WindowsWebViewEnvironmentService.instance;
      envService.resetForTesting();
      final proxyService = ProxySettingsService.instance;
      await proxyService.initialize(prefs);
      await proxyService.setServer(
        protocol: UpstreamProxyProtocol.http,
        host: '127.0.0.1',
        port: 7890,
      );
      await proxyService.setEnabled(false);

      var createCalls = 0;
      String? firstCreateArgs;
      envService.debugForceSupportedForTesting = true;
      envService.debugUserDataFolderOverride = () async => 'C:/fake/webview2';
      envService.debugCreateEnvironmentOverride = (settings) async {
        createCalls++;
        firstCreateArgs ??= settings.additionalBrowserArguments;
        return _FakeWebViewEnvironment();
      };

      final netSettings = NetworkSettingsService.forTesting(
        coreService: _FakeNetCoreService(),
        ensureCaReady: () async => true,
        attachListeners: true,
      );
      FingerprintTemplateService.instance.debugStatusOverride = (_) async => {
        'ready': true,
      };
      final vpnGate = Completer<bool>();
      final vpn = VpnAutoToggleService.instance;
      vpn.debugNetworkSettingsService = netSettings;
      vpn.debugWindowsVpnActiveOverride = () => vpnGate.future;
      vpn.initialize(prefs);

      addTearDown(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProviderChannel, null);
        if (!vpnGate.isCompleted) vpnGate.complete(false);
        FingerprintTemplateService.instance.debugStatusOverride = null;
        FingerprintTemplateService.instance.reset();
        netSettings.disposeForTesting();
        vpn.debugNetworkSettingsService = null;
        vpn.debugWindowsVpnActiveOverride = null;
        await proxyService.setEnabled(false);
        envService.resetForTesting();
      });

      envService.beginStartupProxyDecision();
      await netSettings.initialize(
        prefs,
        deferWebViewEnvironmentStart: true,
      );
      expect(envService.desiredProxyUrl, isNull);

      final vpnSyncFuture = vpn.syncInitialState(
        const [ConnectivityResult.wifi],
        deferWebViewEnvironment: true,
      );
      // 模拟普通探针进入 initialize() 等待。
      final probeInitFuture = envService.initialize();

      // 在 FakeAsync 虚拟时钟下直接跨过 15 秒（推进 20 秒）：绝不可由内部超时擅自固化直连！
      await tester.pump(const Duration(seconds: 20));
      expect(
        createCalls,
        0,
        reason: '显式启动总门禁未放行前即使超过 15 秒也绝不能提前创建直连 Environment',
      );
      expect(envService.environment, isNull);

      // 释放 VPN 检测恢复上游代理，并解除显式启动总门禁。
      vpnGate.complete(false);
      await vpnSyncFuture;
      envService.completeStartupProxyDecision();
      await probeInitFuture;

      expect(createCalls, 1);
      expect(firstCreateArgs, contains('--proxy-server=http://127.0.0.1:18888'));
      expect(envService.activeProxyUrl, 'http://127.0.0.1:18888');
    });

    test(
      '#4/#5(0) BrowserTrustCoordinator.prepareStartup 等待非空 Environment：挂起期 0 默认 CookieManager、失败可重试、成功后读与写均绑定预期 profile',
      skip: !Platform.isWindows
          ? 'RawCookieWriterFallback 仅在 Windows 宿主按 WebView2 profile 路由 CookieManager'
          : false,
      () async {
        SharedPreferences.setMockInitialValues({});
        final fakePlatform = _FakeInAppWebViewPlatform();
        final previousPlatform = InAppWebViewPlatform.instance;
        InAppWebViewPlatform.instance = fakePlatform;
        final envService = WindowsWebViewEnvironmentService.instance;
        envService.resetForTesting();
        final baseUri = Uri.parse(AppConstants.baseUrl);
        final testCookie = CanonicalCookie(
          name: '_fluxdo_startup_pref',
          value: 'compact_v1',
          domain: baseUri.host,
          path: '/',
          hostOnly: true,
          secure: baseUri.scheme == 'https',
          originUrl: AppConstants.baseUrl,
        );
        final fakeJar = _FakeCookieJarService(cookies: [testCookie]);
        WebViewCookiePriming.instance.replaceDependenciesForTest(jar: fakeJar);
        SessionCookieSentinel.instance.replaceDependenciesForTest(jar: fakeJar);
        WebViewCookiePriming.instance.invalidate();

        var envAttempt = 0;
        final firstEnvGate = Completer<WebViewEnvironment?>();
        final fakeEnv = _FakeWebViewEnvironment();
        envService.debugForceSupportedForTesting = true;
        envService.debugUserDataFolderOverride = () async => 'C:/fake/webview2';
        envService.debugCreateEnvironmentOverride = (_) {
          envAttempt++;
          if (envAttempt == 1) return firstEnvGate.future;
          return Future<WebViewEnvironment?>.value(fakeEnv);
        };
        await envService.setProxy(
          null,
          waitForEnvironment: false,
          autoStartEnvironment: false,
        );

        addTearDown(() {
          if (!firstEnvGate.isCompleted) firstEnvGate.complete(null);
          if (previousPlatform != null) {
            InAppWebViewPlatform.instance = previousPlatform;
          }
          envService.resetForTesting();
          final restoredJar = CookieJarService();
          WebViewCookiePriming.instance.replaceDependenciesForTest(
            jar: restoredJar,
          );
          SessionCookieSentinel.instance.replaceDependenciesForTest(
            jar: restoredJar,
          );
          WebViewCookiePriming.instance.invalidate();
        });

        // 1) 启动预热在 Environment 挂起期间：默认 CookieManager 读/写访问数严格为 0。
        BrowserTrustCoordinator.instance.prepareStartup(
          reason: 'batch7_startup_pending',
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(fakePlatform.createdCookieManagerParams, isEmpty);
        expect(fakePlatform.cookieReadEnvs, isEmpty);
        expect(fakePlatform.cookieWriteEnvs, isEmpty);

        // 2) 首次 Environment 创建失败：预热干净退出、绝不滑入默认 CookieManager。
        firstEnvGate.completeError(StateError('webview2_startup_failed'));
        await BrowserTrustCoordinator.instance.activeStartupPrimingForTesting;
        expect(envService.environment, isNull);
        expect(fakePlatform.createdCookieManagerParams, isEmpty);
        expect(fakePlatform.cookieReadEnvs, isEmpty);
        expect(fakePlatform.cookieWriteEnvs, isEmpty);

        // 3) 再次调用 prepareStartup 重试成功：实际 Cookie 预热读与写均非空、写后可读回、且全部绑定到预期非空 profile！
        BrowserTrustCoordinator.instance.prepareStartup(
          reason: 'batch7_startup_retry',
        );
        await BrowserTrustCoordinator.instance.activeStartupPrimingForTesting;
        expect(envAttempt, 2);
        expect(fakePlatform.createdCookieManagerParams, isNotEmpty);
        expect(fakePlatform.cookieWriteEnvs, isNotEmpty);
        expect(fakePlatform.cookieReadEnvs, isNotEmpty);
        for (final cmParams in fakePlatform.createdCookieManagerParams) {
          expect(
            identical(cmParams.webViewEnvironment, fakeEnv.platform),
            isTrue,
          );
        }
        for (final writeEnv in fakePlatform.cookieWriteEnvs) {
          expect(identical(writeEnv, fakeEnv.platform), isTrue);
        }
        for (final readEnv in fakePlatform.cookieReadEnvs) {
          expect(identical(readEnv, fakeEnv.platform), isTrue);
        }
        final writtenCookies =
            fakePlatform.cookiesByEnv[fakeEnv.platform] ?? const <Cookie>[];
        expect(
          writtenCookies.any(
            (c) => c.name == '_fluxdo_startup_pref' && c.value == 'compact_v1',
          ),
          isTrue,
        );
        expect(
          fakePlatform.cookieReadSnapshots.any(
            (snap) =>
                identical(snap.env, fakeEnv.platform) &&
                snap.cookies.any(
                  (c) =>
                      c.name == '_fluxdo_startup_pref' &&
                      c.value == 'compact_v1',
                ),
          ),
          isTrue,
          reason: '写后必须由实际 getCookies() 读回目标 Cookie 且绑定同一 profile',
        );
      },
    );

    test('#4/#5(d) polyfill 加载失败保持未就绪可重试，后台 SiteWebViewRuntime.acquire 拒绝空 Environment 且恢复后可干净重试', () async {
      SharedPreferences.setMockInitialValues({});
      final fakePlatform = _FakeInAppWebViewPlatform();
      final previousPlatform = InAppWebViewPlatform.instance;
      InAppWebViewPlatform.instance = fakePlatform;
      final envService = WindowsWebViewEnvironmentService.instance;
      envService.resetForTesting();
      WebViewSettings.resetPolyfillForTesting();
      WebViewCookiePriming.instance.replaceDependenciesForTest(
        jar: _FakeCookieJarService(),
      );
      WebViewCookiePriming.instance.invalidate();

      addTearDown(() async {
        await SiteWebViewRuntime.instance.suspendAndDrain();
        SiteWebViewRuntime.instance.resume();
        if (previousPlatform != null) {
          InAppWebViewPlatform.instance = previousPlatform;
        }
        envService.resetForTesting();
        WebViewSettings.resetPolyfillForTesting();
        WebViewCookiePriming.instance.replaceDependenciesForTest(
          jar: CookieJarService(),
        );
        WebViewCookiePriming.instance.invalidate();
      });

      // (a) polyfill asset loader 首次抛错：未就绪、原生视图数 0；恢复后重试成功且含目标脚本。
      const markerScript = 'window.__batch7RetryPolyfillReady = true;';
      var polyfillAttempt = 0;
      var shouldFailPolyfill = true;
      WebViewSettings.debugPolyfillAssetLoader = (_) async {
        polyfillAttempt++;
        if (shouldFailPolyfill) {
          throw StateError('polyfill_asset_transient_error');
        }
        return markerScript;
      };
      final fakeEnv = _FakeWebViewEnvironment();
      var envAttempt = 0;
      envService.debugForceSupportedForTesting = true;
      envService.debugUserDataFolderOverride = () async => 'C:/fake/webview2';
      envService.debugCreateEnvironmentOverride = (_) async {
        envAttempt++;
        return fakeEnv;
      };
      await envService.setProxy(
        null,
        waitForEnvironment: false,
        autoStartEnvironment: false,
      );

      expect(await WebViewSettings.ensureWebViewReady(), isFalse);
      expect(polyfillAttempt, 1);
      expect(WebViewSettings.isPolyfillReady, isFalse);
      expect(WebViewSettings.isWebViewReady, isFalse);
      await expectLater(
        SiteWebViewRuntime.instance.acquire(),
        throwsA(isA<StateError>()),
      );
      expect(polyfillAttempt, 2);
      expect(fakePlatform.createdHeadlessParams, isEmpty);

      // 恢复 polyfill 加载器后重试成功（单飞槽已在失败时释放），且包含目标脚本。
      shouldFailPolyfill = false;
      expect(await WebViewSettings.ensureWebViewReady(), isTrue);
      expect(polyfillAttempt, 3);
      expect(WebViewSettings.isWebViewReady, isTrue);
      expect(
        WebViewSettings.compatPolyfillScripts.any(
          (s) => s.source == markerScript,
        ),
        isTrue,
      );

      // (b) 后台 SiteWebViewRuntime.acquire() 首次因 Windows Environment 创建抛错失败（原生视图数 0），
      // 恢复后再次 acquire() 成功且包含完整脚本与预期非空 profile！
      envService.resetForTesting();
      envAttempt = 0;
      envService.debugForceSupportedForTesting = true;
      envService.debugUserDataFolderOverride = () async => 'C:/fake/webview2';
      envService.debugCreateEnvironmentOverride = (_) async {
        envAttempt++;
        if (envAttempt == 1) {
          throw StateError('webview2_env_create_failed');
        }
        return fakeEnv;
      };
      await envService.setProxy(
        null,
        waitForEnvironment: false,
        autoStartEnvironment: false,
      );

      await expectLater(
        SiteWebViewRuntime.instance.acquire(),
        throwsA(isA<StateError>()),
      );
      expect(envAttempt, 1);
      expect(fakePlatform.createdHeadlessParams, isEmpty);

      final lease = await SiteWebViewRuntime.instance.acquire();
      try {
        expect(envAttempt, 2);
        expect(fakePlatform.createdHeadlessParams, hasLength(1));
        final headlessParams = fakePlatform.createdHeadlessParams.single;
        expect(
          identical(headlessParams.webViewEnvironment, fakeEnv.platform),
          isTrue,
        );
        expect(
          headlessParams.initialUserScripts?.any(
            (s) => s.source == markerScript,
          ),
          isTrue,
        );
      } finally {
        lease.release();
      }
    });

    testWidgets('#4/#5(a)(b) 真实 WebViewLoginPage 挂起期 CookieManager/WebView 均为 0；首次创建失败展示重试态，重试后同非空 profile 挂载', (tester) async {
      const pathProviderChannel = MethodChannel(
        'plugins.flutter.io/path_provider',
      );
      final supportDir = Directory.systemTemp.createTempSync(
        'batch7-login-env-retry-',
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, (_) async {
            return supportDir.path;
          });
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final fakePlatform = _FakeInAppWebViewPlatform();
      final previousPlatform = InAppWebViewPlatform.instance;
      InAppWebViewPlatform.instance = fakePlatform;
      WindowsWebViewEnvironmentService.instance.resetForTesting();
      WebViewSettings.resetPolyfillForTesting();
      final baseUri = Uri.parse(AppConstants.baseUrl);
      final loginPrefCookie = CanonicalCookie(
        name: '_fluxdo_login_pref',
        value: 'theme_v1',
        domain: baseUri.host,
        path: '/',
        hostOnly: true,
        secure: baseUri.scheme == 'https',
        originUrl: AppConstants.baseUrl,
      );
      final fakeLoginJar = _FakeCookieJarService(cookies: [loginPrefCookie]);
      WebViewCookiePriming.instance.replaceDependenciesForTest(
        jar: fakeLoginJar,
      );
      SessionCookieSentinel.instance.replaceDependenciesForTest(
        jar: fakeLoginJar,
      );
      WebViewCookiePriming.instance.invalidate();
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProviderChannel, null);
        if (previousPlatform != null) {
          InAppWebViewPlatform.instance = previousPlatform;
        }
        WindowsWebViewEnvironmentService.instance.resetForTesting();
        WebViewSettings.resetPolyfillForTesting();
        final restoredJar = CookieJarService();
        WebViewCookiePriming.instance.replaceDependenciesForTest(
          jar: restoredJar,
        );
        SessionCookieSentinel.instance.replaceDependenciesForTest(
          jar: restoredJar,
        );
        WebViewCookiePriming.instance.invalidate();
        if (supportDir.existsSync()) {
          supportDir.deleteSync(recursive: true);
        }
      });

      final polyfillGate = Completer<String>();
      var envAttempt = 0;
      final firstEnvGate = Completer<WebViewEnvironment?>();
      final fakeEnv = _FakeWebViewEnvironment();
      const markerScript = 'window.__batch7LoginPolyfillReady = true;';
      WebViewSettings.debugPolyfillAssetLoader = (_) => polyfillGate.future;

      final envService = WindowsWebViewEnvironmentService.instance;
      envService.debugForceSupportedForTesting = true;
      envService.debugUserDataFolderOverride = () async => 'C:/fake/webview2';
      envService.debugCreateEnvironmentOverride = (_) {
        envAttempt++;
        if (envAttempt == 1) return firstEnvGate.future;
        return Future<WebViewEnvironment?>.value(fakeEnv);
      };
      await envService.setProxy(
        null,
        waitForEnvironment: false,
        autoStartEnvironment: false,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
          child: TranslationProvider(
            child: const MaterialApp(home: WebViewLoginPage()),
          ),
        ),
      );
      await tester.pump();

      // (a) Environment 与 polyfill 挂起期间：CookieManager 访问数为 0、InAppWebView 为 0！
      expect(find.byType(InAppWebView), findsNothing);
      expect(fakePlatform.createdParams, isEmpty);
      expect(fakePlatform.createdCookieManagerParams, isEmpty);

      // 释放 polyfill 但 Environment 仍挂起：依然零 CookieManager、零 InAppWebView！
      polyfillGate.complete(markerScript);
      await tester.pump();
      expect(find.byType(InAppWebView), findsNothing);
      expect(fakePlatform.createdParams, isEmpty);
      expect(fakePlatform.createdCookieManagerParams, isEmpty);

      // (b) 首次 Environment 创建抛错：零 InAppWebView、零 CookieManager、getCookieManagerAsync 返回 null、显示重试按钮！
      firstEnvGate.completeError(StateError('webview2_runtime_busy'));
      await tester.pump();
      await tester.pump();
      expect(find.byType(InAppWebView), findsNothing);
      expect(fakePlatform.createdParams, isEmpty);
      expect(fakePlatform.createdCookieManagerParams, isEmpty);
      expect(find.byType(FilledButton), findsOneWidget);

      // 恢复工厂为正常返回 fakeEnv（attempt == 2），点击重试按钮成功挂载！
      await tester.tap(find.byType(FilledButton));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byType(InAppWebView), findsOneWidget);
      expect(fakePlatform.createdParams, hasLength(1));
      final createdParams = fakePlatform.createdParams.single;
      expect(
        identical(createdParams.webViewEnvironment, fakeEnv.platform),
        isTrue,
      );
      expect(
        createdParams.initialUserScripts?.any((s) => s.source == markerScript),
        isTrue,
      );
      // 直接观察登录页自身 Cookie 预热所使用的 CookieManager 与读写环境，
      // 绝不由测试代码提前调用 getCookieManagerAsync() 凑数。
      // RawCookieWriterFallback 仅在 Windows 宿主按 WebView2 profile 路由 CookieManager，
      // 因此 Windows 宿主严格校验读写全部绑定到 fakeEnv.platform 且写后可读回；
      // 非 Windows 宿主同样校验实际读与写均已执行。
      expect(fakePlatform.createdCookieManagerParams, isNotEmpty);
      expect(fakePlatform.cookieWriteEnvs, isNotEmpty);
      expect(fakePlatform.cookieReadEnvs, isNotEmpty);
      if (Platform.isWindows) {
        for (final cmParams in fakePlatform.createdCookieManagerParams) {
          expect(
            identical(cmParams.webViewEnvironment, fakeEnv.platform),
            isTrue,
          );
        }
        for (final writeEnv in fakePlatform.cookieWriteEnvs) {
          expect(identical(writeEnv, fakeEnv.platform), isTrue);
        }
        for (final readEnv in fakePlatform.cookieReadEnvs) {
          expect(identical(readEnv, fakeEnv.platform), isTrue);
        }
        final writtenCookies =
            fakePlatform.cookiesByEnv[fakeEnv.platform] ?? const <Cookie>[];
        expect(
          writtenCookies.any(
            (c) => c.name == '_fluxdo_login_pref' && c.value == 'theme_v1',
          ),
          isTrue,
        );
        expect(
          fakePlatform.cookieReadSnapshots.any(
            (snap) =>
                identical(snap.env, fakeEnv.platform) &&
                snap.cookies.any(
                  (c) =>
                      c.name == '_fluxdo_login_pref' && c.value == 'theme_v1',
                ),
          ),
          isTrue,
          reason: '登录页写后必须由实际 getCookies() 读回目标 Cookie 且绑定同一 profile',
        );
      } else {
        expect(
          fakePlatform.cookieReadSnapshots.any(
            (snap) => snap.cookies.any(
              (c) => c.name == '_fluxdo_login_pref' && c.value == 'theme_v1',
            ),
          ),
          isTrue,
        );
      }
    });

    testWidgets('#4/#5(c) 帖子 IframeWidget 与 CDK CdkClaimContent 在资源未就绪时不创建空脚本 WebView，就绪后首次创建即含完整脚本与环境', (tester) async {
      const pathProviderChannel = MethodChannel(
        'plugins.flutter.io/path_provider',
      );
      final supportDir = Directory.systemTemp.createTempSync(
        'batch7-iframe-cdk-ready-',
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, (_) async {
            return supportDir.path;
          });
      final fakePlatform = _FakeInAppWebViewPlatform();
      final previousPlatform = InAppWebViewPlatform.instance;
      InAppWebViewPlatform.instance = fakePlatform;
      final envService = WindowsWebViewEnvironmentService.instance;
      envService.resetForTesting();
      WebViewSettings.resetPolyfillForTesting();
      WebViewCookiePriming.instance.replaceDependenciesForTest(
        jar: _FakeCookieJarService(),
      );
      WebViewCookiePriming.instance.invalidate();

      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProviderChannel, null);
        if (previousPlatform != null) {
          InAppWebViewPlatform.instance = previousPlatform;
        }
        envService.resetForTesting();
        WebViewSettings.resetPolyfillForTesting();
        WebViewCookiePriming.instance.replaceDependenciesForTest(
          jar: CookieJarService(),
        );
        WebViewCookiePriming.instance.invalidate();
        if (supportDir.existsSync()) {
          supportDir.deleteSync(recursive: true);
        }
      });

      // 1) IframeWidget：展开后资源未就绪时不创建 InAppWebView；释放后首创含完整 polyfill 与 environment。
      final iframePolyfillGate = Completer<String>();
      final iframeEnvGate = Completer<WebViewEnvironment?>();
      final fakeEnv1 = _FakeWebViewEnvironment();
      const iframeScript = 'window.__batch7IframePolyfill = true;';
      WebViewSettings.debugPolyfillAssetLoader = (_) =>
          iframePolyfillGate.future;
      envService.debugForceSupportedForTesting = true;
      envService.debugUserDataFolderOverride = () async => 'C:/fake/webview2';
      envService.debugCreateEnvironmentOverride = (_) => iframeEnvGate.future;
      await envService.setProxy(
        null,
        waitForEnvironment: false,
        autoStartEnvironment: false,
      );

      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            home: Scaffold(
              body: IframeWidget(
                attributes: IframeAttributes(
                  src: 'https://example.com/embed/1',
                  title: 'Embed Demo',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(InAppWebView), findsNothing);

      // 用户点击展开 iframe：此时资源仍未就绪，绝不提前创建空脚本/空环境 InAppWebView。
      await tester.tap(find.byType(InkWell));
      await tester.pump();
      expect(find.byType(InAppWebView), findsNothing);
      expect(fakePlatform.createdParams, isEmpty);

      iframePolyfillGate.complete(iframeScript);
      await tester.pump();
      expect(find.byType(InAppWebView), findsNothing);

      iframeEnvGate.complete(fakeEnv1);
      await tester.pump();
      await tester.pump();
      expect(find.byType(InAppWebView), findsOneWidget);
      expect(fakePlatform.createdParams, hasLength(1));
      expect(
        identical(
          fakePlatform.createdParams.single.webViewEnvironment,
          fakeEnv1.platform,
        ),
        isTrue,
      );
      expect(
        fakePlatform.createdParams.single.initialUserScripts?.any(
          (s) => s.source == iframeScript,
        ),
        isTrue,
      );

      // 2) CdkClaimContent：确认进入验证后若资源未就绪不调 CookieManager 也不建空脚本 WebView；
      // 就绪后首次创建即含完整 compatPolyfillScripts 与 webViewEnvironment。
      fakePlatform.createdParams.clear();
      fakePlatform.createdCookieManagerParams.clear();
      envService.resetForTesting();
      WebViewSettings.resetPolyfillForTesting();
      WebViewCookiePriming.instance.invalidate();

      final cdkPolyfillGate = Completer<String>();
      final cdkEnvGate = Completer<WebViewEnvironment?>();
      final fakeEnv2 = _FakeWebViewEnvironment();
      const cdkScript = 'window.__batch7CdkPolyfill = true;';
      WebViewSettings.debugPolyfillAssetLoader = (_) => cdkPolyfillGate.future;
      envService.debugForceSupportedForTesting = true;
      envService.debugUserDataFolderOverride = () async => 'C:/fake/webview2';
      envService.debugCreateEnvironmentOverride = (_) => cdkEnvGate.future;
      await envService.setProxy(
        null,
        waitForEnvironment: false,
        autoStartEnvironment: false,
      );

      final cdkClient = CdkClient(
        checkSession: () async {},
        verifyAccount: () async {},
      );
      addTearDown(cdkClient.dispose);
      final project = CdkProject.fromJson({
        'id': 'proj-ready-1',
        'name': 'Demo Project',
        'price': '0',
        'distribution_type': 0,
        'total_items': 10,
        'minimum_trust_level': 1,
        'risk_level': 0,
      });

      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            home: Scaffold(
              body: CdkClaimContent(client: cdkClient, project: project),
            ),
          ),
        ),
      );
      await tester.pump();

      // 点击确认按钮进入准备态。
      await tester.tap(find.byType(FilledButton));
      await tester.pump();
      await tester.pump();
      expect(find.byType(InAppWebView), findsNothing);
      expect(fakePlatform.createdParams, isEmpty);
      expect(fakePlatform.createdCookieManagerParams, isEmpty);

      cdkPolyfillGate.complete(cdkScript);
      await tester.pump();
      expect(find.byType(InAppWebView), findsNothing);
      expect(fakePlatform.createdCookieManagerParams, isEmpty);

      cdkEnvGate.complete(fakeEnv2);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byType(InAppWebView), findsOneWidget);
      expect(fakePlatform.createdParams, hasLength(1));
      expect(
        identical(
          fakePlatform.createdParams.single.webViewEnvironment,
          fakeEnv2.platform,
        ),
        isTrue,
      );
      expect(
        fakePlatform.createdParams.single.initialUserScripts?.any(
          (s) => s.source == cdkScript,
        ),
        isTrue,
      );
      expect(fakePlatform.createdCookieManagerParams, isNotEmpty);
      for (final cmParams in fakePlatform.createdCookieManagerParams) {
        expect(
          identical(cmParams.webViewEnvironment, fakeEnv2.platform),
          isTrue,
        );
      }
    });

    test('#5 兼容模式首个 WebView 等待 polyfill；CsrfTokenService 内存优先与挂起读取均不被旧值覆写', () async {
      // (a) 兼容模式首个 WebView 创建前未预热：自动等待单飞加载拿到完整 polyfill 脚本。
      WebViewSettings.resetPolyfillForTesting();
      addTearDown(WebViewSettings.resetPolyfillForTesting);

      final loaderStarted = Completer<void>();
      final loaderRelease = Completer<String>();
      var loadCalls = 0;
      WebViewSettings.debugPolyfillAssetLoader = (_) {
        loadCalls++;
        if (!loaderStarted.isCompleted) loaderStarted.complete();
        return loaderRelease.future;
      };

      var prepareDone = false;
      final prepareFuture = SiteWebViewRuntime.instance
          .prepareCreateResourcesForTesting(isWindowsOverride: false)
          .then((res) {
            prepareDone = true;
            return res;
          });
      // 同时并发触发 preloadPolyfill()，二者必须共享同一 Future。
      final concurrentPreload = WebViewSettings.preloadPolyfill();
      await loaderStarted.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(prepareDone, isFalse);
      expect(loadCalls, 1);

      const markerScript = 'window.__batch7CompatPolyfillLoaded = true;';
      loaderRelease.complete(markerScript);
      final prepared = await prepareFuture.timeout(const Duration(seconds: 2));
      await concurrentPreload;
      expect(loadCalls, 1);
      expect(
        prepared.userScripts.any((s) => s.source == markerScript),
        isTrue,
      );

      // (b) CsrfTokenService 内存优先：先 setCsrfToken / clearCsrfToken 再调 init() 均不读旧盘覆写。
      final csrf = CsrfTokenService();
      csrf.resetForTesting();
      addTearDown(csrf.resetForTesting);

      var diskReadCalls = 0;
      csrf.debugReadTokenOverride = () async {
        diskReadCalls++;
        return 'stale-disk-token';
      };
      csrf.setCsrfToken('fresh-before-init');
      await csrf.init();
      expect(csrf.csrfToken, 'fresh-before-init');
      expect(csrf.isInitializedForTesting, isTrue);
      expect(diskReadCalls, 0);

      csrf.resetForTesting();
      csrf.debugReadTokenOverride = () async {
        diskReadCalls++;
        return 'stale-disk-token';
      };
      csrf.clearCsrfToken();
      await csrf.init();
      expect(csrf.csrfToken, isNull);
      expect(csrf.isInitializedForTesting, isTrue);
      expect(diskReadCalls, 0);

      // (c) CsrfTokenService.init() 挂起读取期间发生 setCsrfToken / clearCsrfToken，旧值绝不覆写。
      csrf.resetForTesting();
      final readGate1 = Completer<String?>();
      csrf.debugReadTokenOverride = () => readGate1.future;
      final initFuture1 = csrf.init();
      csrf.setCsrfToken('fresh-csrf-token');
      readGate1.complete('stale-disk-token');
      await initFuture1;
      expect(csrf.csrfToken, 'fresh-csrf-token');

      csrf.resetForTesting();
      final readGate2 = Completer<String?>();
      csrf.debugReadTokenOverride = () => readGate2.future;
      final initFuture2 = csrf.init();
      csrf.clearCsrfToken();
      readGate2.complete('stale-disk-token');
      await initFuture2;
      expect(csrf.csrfToken, isNull);
    });

    test('#6 桌面 UA 刷新全程超时覆盖 Environment/run()/dispose()、挂起期防双建且释放后可重试', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      AppConstants.resetUserAgentForTesting();
      addTearDown(AppConstants.resetUserAgentForTesting);

      AppConstants.debugWebViewUaTimeout = const Duration(milliseconds: 40);
      var runnerCreates = 0;
      var disposeCount = 0;

      // (a) Environment 永远卡住：按期限返回 null，不创建 runner，0 dispose。
      AppConstants.debugDesktopEnsureEnvironment = () =>
          Completer<void>().future;
      AppConstants.debugDesktopUaRunnerFactory = () {
        runnerCreates++;
        return (
          run: () async {},
          userAgentFuture: Future.value('should-not-run'),
          dispose: () async => disposeCount++,
        );
      };
      expect(
        await AppConstants.refreshUserAgentInBackground(
          prefs: prefs,
        ).timeout(const Duration(seconds: 2)),
        isNull,
      );
      expect(runnerCreates, 0);
      expect(disposeCount, 0);

      // (b) run() 挂起超时：按期限返回 null、不提前 dispose、挂起期重试绝不并发双建原生实例。
      AppConstants.debugDesktopEnsureEnvironment = () async {};
      final runGate1 = Completer<void>();
      AppConstants.debugDesktopUaRunnerFactory = () {
        runnerCreates++;
        final currentIndex = runnerCreates;
        return (
          run: () =>
              currentIndex == 1 ? runGate1.future : Future<void>.value(),
          userAgentFuture: Future.value(
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/137.0.0.0',
          ),
          dispose: () async => disposeCount++,
        );
      };

      expect(
        await AppConstants.refreshUserAgentInBackground(
          prefs: prefs,
        ).timeout(const Duration(seconds: 2)),
        isNull,
      );
      expect(runnerCreates, 1);
      expect(disposeCount, 0);
      expect(AppConstants.hasPendingDesktopUaCleanupForTesting, isTrue);

      // 上一轮 run() 仍在挂起期间再次触发刷新：绝不并发创建第 2 个原生实例。
      expect(
        await AppConstants.refreshUserAgentInBackground(
          prefs: prefs,
        ).timeout(const Duration(seconds: 2)),
        isNull,
      );
      expect(runnerCreates, 1);
      expect(disposeCount, 0);

      // (c) 迟到的 run() 最终完成：精确 dispose 1 次后释放槽位，随后重试正常成功。
      runGate1.complete();
      await _pumpEventQueue();
      expect(disposeCount, 1);
      expect(AppConstants.hasPendingDesktopUaCleanupForTesting, isFalse);

      final refreshed = await AppConstants.refreshUserAgentInBackground(
        prefs: prefs,
      ).timeout(const Duration(seconds: 2));
      expect(
        refreshed,
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/137.0.0.0',
      );
      expect(runnerCreates, 2);
      expect(disposeCount, 2);
      expect(AppConstants.userAgent, refreshed);

      // (d) run() 成功、UA 永不返回且 dispose() 单独挂起：按超时预算返回 null，
      // 挂起清理期间阻止并发新建，放行 dispose() 后重试成功拿到新 UA。
      AppConstants.resetUserAgentForTesting();
      AppConstants.debugWebViewUaTimeout = const Duration(milliseconds: 40);
      AppConstants.debugDesktopEnsureEnvironment = () async {};
      var disposeTestCreates = 0;
      var disposeTestDisposes = 0;
      final disposeGate = Completer<void>();
      AppConstants.debugDesktopUaRunnerFactory = () {
        disposeTestCreates++;
        final idx = disposeTestCreates;
        if (idx == 1) {
          return (
            run: () async {},
            userAgentFuture: Completer<String?>().future,
            dispose: () async {
              await disposeGate.future;
              disposeTestDisposes++;
            },
          );
        }
        return (
          run: () async {},
          userAgentFuture: Future.value(
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/138.0.0.0',
          ),
          dispose: () async => disposeTestDisposes++,
        );
      };

      expect(
        await AppConstants.refreshUserAgentInBackground(
          prefs: prefs,
        ).timeout(const Duration(milliseconds: 500)),
        isNull,
      );
      expect(disposeTestCreates, 1);
      expect(disposeTestDisposes, 0);
      expect(AppConstants.hasPendingDesktopUaCleanupForTesting, isTrue);

      // dispose 挂起期间再调刷新：不得创建第 2 个原生实例。
      expect(
        await AppConstants.refreshUserAgentInBackground(
          prefs: prefs,
        ).timeout(const Duration(milliseconds: 500)),
        isNull,
      );
      expect(disposeTestCreates, 1);

      // 放行 dispose 完成并释放清理槽，随后重试新建第 2 个实例并成功拿到 UA。
      disposeGate.complete();
      await _pumpEventQueue();
      expect(disposeTestDisposes, 1);
      expect(AppConstants.hasPendingDesktopUaCleanupForTesting, isFalse);

      final refreshedAfterDispose =
          await AppConstants.refreshUserAgentInBackground(
            prefs: prefs,
          ).timeout(const Duration(seconds: 2));
      expect(
        refreshedAfterDispose,
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/138.0.0.0',
      );
      expect(disposeTestCreates, 2);
      expect(disposeTestDisposes, 2);
    });

    test('#9 latest_all 历史 2010 年完整 DST 精度与偏好页未预初始化可读取时区列表', () {
      TimeUtils.resetTimezoneForTesting();
      expect(TimeUtils.isTimezoneInitializedForTesting, isFalse);

      // 纽约 2010-01-15 12:00 处于冬令时（EST = UTC-5），必须精确对应 17:00Z（绝非 latest_10y 的 16:00Z）。
      final winter2010 = TimeUtils.parseZonedTime(
        '2010-01-15',
        time: '12:00:00',
        ianaZone: 'America/New_York',
      );
      expect(winter2010?.toUtc(), DateTime.utc(2010, 1, 15, 17, 0, 0));

      // 纽约 2010-07-04 12:00 处于夏令时（EDT = UTC-4），必须精确对应 16:00Z。
      final summer2010 = TimeUtils.parseZonedTime(
        '2010-07-04',
        time: '12:00:00',
        ianaZone: 'America/New_York',
      );
      expect(summer2010?.toUtc(), DateTime.utc(2010, 7, 4, 16, 0, 0));

      final winter2029 = TimeUtils.parseZonedTime(
        '2029-11-15',
        time: '12:00:00',
        ianaZone: 'America/New_York',
      );
      expect(winter2029?.toUtc(), DateTime.utc(2029, 11, 15, 17, 0, 0));

      // 重置后直接构建论坛偏好页字段（未调用 TimeUtils.initialize），应自动懒加载完整时区列表。
      TimeUtils.resetTimezoneForTesting();
      expect(TimeUtils.isTimezoneInitializedForTesting, isFalse);
      final fields = preferenceFields(
        ForumPreferenceSection.profile,
        ForumPreferences(
          user: {
            'user_option': {'timezone': 'Asia/Shanghai'},
          },
          site: {},
          settings: {},
        ),
        AppLocale.zh.buildSync(),
      );
      final tzField = fields.firstWhere((f) => f.key == 'timezone');
      expect(tzField.choices.containsKey('Asia/Shanghai'), isTrue);
      expect(TimeUtils.isTimezoneInitializedForTesting, isTrue);
    });
  });

  group('P-P2-3: PreloadedDataService single-flight、代际隔离与单次 compute', () {
    late PreloadedDataService service;
    late HttpClientAdapter originalAdapter;
    late _StubPreloadAdapter stub;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      AppConstants.resetUserAgentForTesting();
      AppConstants.initUserAgentFromCache(
        await SharedPreferences.getInstance(),
      );
      service = PreloadedDataService();
      originalAdapter = service.dioForTesting.httpClientAdapter;
      stub = _StubPreloadAdapter();
      service.dioForTesting.httpClientAdapter = stub;
      service.reset();
      service.resetComputeCallCountForTesting();
    });

    tearDown(() {
      service.debugBeforeComputeForTesting = null;
      service.reset();
      service.dioForTesting.httpClientAdapter = originalAdapter;
      AppConstants.resetUserAgentForTesting();
    });

    test('并发 ensureLoaded() 共享同一 Completer，零 50ms 轮询且仅发起 1 次请求', () async {
      final gate = Completer<void>();
      stub.handler = (options, callIndex) async {
        await gate.future;
        return ResponseBody.fromString(
          _buildFullPreloadedHtml(),
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        );
      };

      final futures = List.generate(5, (_) => service.ensureLoaded());
      await stub.waitForRequestCount(1);
      expect(stub.requests, hasLength(1));

      gate.complete();
      await Future.wait(futures);

      expect(stub.requests, hasLength(1));
      expect(service.isLoaded, isTrue);
      expect(service.currentUserSync?['username'], 'alice');
      // 再次调用应立即返回且不重复请求。
      await service.ensureLoaded();
      expect(stub.requests, hasLength(1));
    });

    test('首次加载失败后立即清理在途状态，随后重试立刻成功', () async {
      final firstGate = Completer<void>();
      stub.handler = (options, callIndex) async {
        if (callIndex == 1) {
          await firstGate.future;
          // 返回 403 非幂等重试路径以外的明确错误，验证首次失败不卡死且立刻允许重试。
          return ResponseBody.fromString(
            '<html><title>Forbidden</title></html>',
            403,
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          );
        }
        return ResponseBody.fromString(
          _buildFullPreloadedHtml(userId: 202, username: 'bob'),
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        );
      };

      // 并发两个调用方共享同一失败 Completer，并在 catch 中立刻重试成功。
      final first = service.ensureLoaded();
      final second = service.ensureLoaded();
      expect(identical(first, second), isTrue);
      await stub.waitForRequestCount(1);
      expect(stub.requests, hasLength(1));

      var retriedInCatch = false;
      final secondCheck = expectLater(second, throwsA(isA<DioException>()));
      firstGate.complete();
      await Future.wait([
        first.catchError((Object _) async {
          retriedInCatch = true;
          await service.ensureLoaded();
        }),
        secondCheck,
      ]);

      expect(retriedInCatch, isTrue);
      expect(stub.requests, hasLength(2));
      expect(service.isLoaded, isTrue);
      expect(service.currentUserSync?['username'], 'bob');
    });

    test('reset() 期间旧代际预加载晚到绝不污染新状态或误标 isLoaded', () async {
      final firstGate = Completer<void>();
      final secondGate = Completer<void>();

      stub.handler = (options, callIndex) async {
        if (callIndex == 1) {
          await firstGate.future;
          return ResponseBody.fromString(
            _buildFullPreloadedHtml(
              userId: 101,
              username: 'stale_user',
              topicTitle: 'Stale Topic',
            ),
            200,
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          );
        }
        await secondGate.future;
        return ResponseBody.fromString(
          _buildFullPreloadedHtml(
            userId: 303,
            username: 'fresh_user',
            topicTitle: 'Fresh Topic',
          ),
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        );
      };

      // 发起旧请求并挂起，随后切号 reset()。
      final staleFuture = service.ensureLoaded();
      await stub.waitForRequestCount(1);
      expect(stub.requests, hasLength(1));

      service.reset();

      // 放行旧请求：必须被完全丢弃，绝不污染状态或置 isLoaded = true。
      firstGate.complete();
      await staleFuture;
      expect(service.isLoaded, isFalse);
      expect(service.currentUserSync, isNull);
      expect(service.siteSettingsSync, isNull);
      expect(service.hasInitialTopicList, isFalse);

      // 发起新代际请求并正常完成。
      final freshFuture = service.ensureLoaded();
      await stub.waitForRequestCount(2);
      secondGate.complete();
      await freshFuture;
      expect(service.isLoaded, isTrue);
      expect(service.currentUserSync?['username'], 'fresh_user');
      final topics = service.getInitialTopicListSync();
      expect(topics?.topics.single.title, 'Fresh Topic');
    });

    test('单次 compute 合并解析 HTML + JSON + topic_list（兼容新旧形态与单次消费语义）', () async {
      for (final scenario in const [
        (legacy: false, asMap: false, label: '新版 script + topic_list 字符串'),
        (legacy: true, asMap: true, label: '旧版属性转义 + topic_list Map'),
      ]) {
        service.reset();
        service.resetComputeCallCountForTesting();
        stub.handler = (options, _) async => ResponseBody.fromString(
          _buildFullPreloadedHtml(
            userId: 404,
            username: 'single_compute',
            topicTitle: 'Topic ${scenario.label}',
            useLegacyAttr: scenario.legacy,
            topicListAsMap: scenario.asMap,
          ),
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        );

        await service.ensureLoaded();

        // 整条预加载 + topic_list 解析严格只跨 Isolate 1 次。
        expect(
          service.computeCallCountForTesting,
          1,
          reason: '${scenario.label} 必须合并为单次 compute',
        );
        expect(service.isLoaded, isTrue);
        expect(service.baseUri, '/forum');
        expect(service.cdnUrl, 'https://cdn.linux.do');
        expect(service.s3CdnUrl, 'https://s3.linux.do');
        expect(service.sharedSessionKey, 'session-404');
        expect(service.longPollingBaseUrl, 'https://ping.linux.do');
        expect(service.enabledReactionsSync, ['heart', '+1']);
        expect(
          service.pluginCandidatesSync,
          contains('https://linux.do/assets/plugins/custom-fp.js'),
        );
        expect(service.topicTrackingStatesSync, hasLength(1));
        expect(service.topicTrackingStatesSync!.single['topic_id'], 9001);

        // hasInitialTopicList 与单次消费语义 100% 一致。
        expect(service.hasInitialTopicList, isTrue);
        final list = await service.getInitialTopicList();
        expect(list, isNotNull);
        expect(list!.topics, hasLength(1));
        expect(list.topics.single.id, 9001);
        expect(list.topics.single.title, 'Topic ${scenario.label}');
        expect(service.hasInitialTopicList, isFalse);
        expect(service.getInitialTopicListSync(), isNull);
        expect(await service.getInitialTopicList(), isNull);
        // 消费 topic_list 与读取 topicTrackingStates 都不再触发额外 compute。
        expect(await service.getTopicTrackingStates(), hasLength(1));
        expect(service.computeCallCountForTesting, 1);
      }
    });

    test('#7 hydrateFromHtml 接管在途 HTTP 的有效/无效双分支、显式 reset 立即解除永挂 HTTP 与跨账号 getInitialTopicList 防偷消费', () async {
      // (a) 顺序 1：先 hydrateFromHtml（暂停在 compute 前），期间并发 ensureLoaded() -> 0 HTTP、无混写。
      final hydrateEntered = Completer<void>();
      final hydrateRelease = Completer<void>();
      service.debugBeforeComputeForTesting = () async {
        if (!hydrateEntered.isCompleted) hydrateEntered.complete();
        await hydrateRelease.future;
      };
      stub.handler = (options, _) async => ResponseBody.fromString(
        _buildFullPreloadedHtml(userId: 999, username: 'http_should_not_run'),
        200,
        headers: {
          Headers.contentTypeHeader: ['text/html; charset=utf-8'],
        },
      );

      final hydrateFuture = service.hydrateFromHtml(
        _buildFullPreloadedHtml(userId: 501, username: 'hydrated_user'),
      );
      await hydrateEntered.future.timeout(const Duration(seconds: 2));
      final concurrentEnsure = service.ensureLoaded();
      expect(stub.requests, isEmpty);

      hydrateRelease.complete();
      expect(await hydrateFuture, isTrue);
      await concurrentEnsure;
      expect(stub.requests, isEmpty);
      expect(service.currentUserSync?['username'], 'hydrated_user');
      service.debugBeforeComputeForTesting = null;

      // (b) 顺序 2A：HTTP 先启动并挂起 -> hydrateFromHtml(有效 HTML) 接管并挂起在 compute：
      // 释放 compute 前旧 ensureLoaded() 绝不提前返回；释放有效 HTML 后 isLoaded==true 且总 HTTP 仍为 1。
      service.reset();
      stub.requests.clear();
      final staleHttpGateA = Completer<void>();
      stub.handler = (options, _) async {
        await staleHttpGateA.future;
        return ResponseBody.fromString(
          _buildFullPreloadedHtml(userId: 601, username: 'stale_http_A'),
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        );
      };
      var ensureACompleted = false;
      final oldEnsureA = service.ensureLoaded().then((_) {
        ensureACompleted = true;
      });
      await stub.waitForRequestCount(1);

      final computeEnteredA = Completer<void>();
      final computeReleaseA = Completer<void>();
      service.debugBeforeComputeForTesting = () async {
        if (!computeEnteredA.isCompleted) computeEnteredA.complete();
        await computeReleaseA.future;
      };
      final takeOverA = service.hydrateFromHtml(
        _buildFullPreloadedHtml(userId: 602, username: 'fresh_hydrate_B'),
      );
      await computeEnteredA.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        ensureACompleted,
        isFalse,
        reason: 'hydrateFromHtml 尚在 compute 解析中，旧 ensureLoaded() 绝不得提前完成返 isLoaded==false',
      );

      computeReleaseA.complete();
      expect(await takeOverA, isTrue);
      await oldEnsureA;
      expect(service.isLoaded, isTrue);
      expect(service.currentUserSync?['username'], 'fresh_hydrate_B');
      expect(stub.requests, hasLength(1));
      staleHttpGateA.complete();
      await _pumpEventQueue();
      expect(service.currentUserSync?['username'], 'fresh_hydrate_B');
      service.debugBeforeComputeForTesting = null;

      // (c) 顺序 2B：HTTP 先启动并挂起 -> hydrateFromHtml(无效 HTML) 接管并挂起在 compute：
      // 释放 compute 前旧 ensureLoaded() 仍等待；释放无效 HTML 后旧 ensureLoaded() 自动跟随
      // 单次 HTTP 回退加载成功，且总 HTTP 次数恰为 2。
      service.reset();
      stub.requests.clear();
      final staleHttpGateB = Completer<void>();
      stub.handler = (options, callIndex) async {
        if (callIndex == 1) {
          await staleHttpGateB.future;
          return ResponseBody.fromString(
            _buildFullPreloadedHtml(userId: 611, username: 'stale_http_1'),
            200,
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          );
        }
        return ResponseBody.fromString(
          _buildFullPreloadedHtml(userId: 612, username: 'fallback_http_2'),
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        );
      };
      var ensureBCompleted = false;
      final oldEnsureB = service.ensureLoaded().then((_) {
        ensureBCompleted = true;
      });
      await stub.waitForRequestCount(1);

      final computeEnteredB = Completer<void>();
      final computeReleaseB = Completer<void>();
      var computeCountB = 0;
      service.debugBeforeComputeForTesting = () async {
        computeCountB++;
        if (computeCountB == 1) {
          if (!computeEnteredB.isCompleted) computeEnteredB.complete();
          await computeReleaseB.future;
        }
      };
      final takeOverInvalid = service.hydrateFromHtml('<html>no-preloaded</html>');
      await computeEnteredB.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ensureBCompleted, isFalse);

      computeReleaseB.complete();
      expect(await takeOverInvalid, isFalse);
      await oldEnsureB.timeout(const Duration(seconds: 2));
      expect(service.isLoaded, isTrue);
      expect(service.currentUserSync?['username'], 'fallback_http_2');
      expect(stub.requests, hasLength(2));
      staleHttpGateB.complete();
      service.debugBeforeComputeForTesting = null;

      // (d) 永不返回的 HTTP + 显式 reset()：旧等待者必须立刻解除挂起，绝不永久卡死。
      service.reset();
      stub.requests.clear();
      stub.handler = (options, _) => Completer<ResponseBody>().future;
      final hangingWaiter1 = service.ensureLoaded();
      final hangingWaiter2 = service.ensureLoaded();
      await stub.waitForRequestCount(1);

      service.reset();
      await Future.wait([
        hangingWaiter1,
        hangingWaiter2,
      ]).timeout(const Duration(milliseconds: 500));
      expect(service.isLoaded, isFalse);

      // (e) 账号 A 的延迟 getInitialTopicList() 切号到 B 后绝不消费走 B 的一次性话题列表。
      final accountAGate = Completer<void>();
      stub.handler = (options, _) async {
        await accountAGate.future;
        return ResponseBody.fromString(
          _buildFullPreloadedHtml(
            userId: 701,
            username: 'userA',
            topicTitle: 'Account A Topic',
          ),
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        );
      };
      final pendingTopicListA = service.getInitialTopicList();
      await stub.waitForRequestCount(2);

      // 切到账号 B 并用 hydrateFromHtml 载入账号 B 的话题列表。
      service.reset();
      expect(
        await service.hydrateFromHtml(
          _buildFullPreloadedHtml(
            userId: 702,
            username: 'userB',
            topicTitle: 'Account B Topic',
          ),
        ),
        isTrue,
      );
      accountAGate.complete();

      // 账号 A 醒来必须返回 null，账号 B 紧接着读取完整保留的 B 列表。
      expect(await pendingTopicListA, isNull);
      expect(service.hasInitialTopicList, isTrue);
      final listB = await service.getInitialTopicList();
      expect(listB, isNotNull);
      expect(listB!.topics.single.title, 'Account B Topic');
    });

    test('#8 单次 compute 坏数据降级契约（全字段预校验含 top_tags/signatures_max_image_height 及损坏时零元数据污染）', () async {
      String wrapPreloaded(
        String rawJson, {
        String csrf = 'csrf-bad-poison',
        String sharedSessionKey = 'session-bad-poison',
        String cdn = 'https://evil-cdn.invalid/',
      }) => '''
<!doctype html>
<html>
<head>
  <meta name="csrf-token" content="$csrf">
  <meta name="shared_session_key" content="$sharedSessionKey">
  <meta id="data-discourse-setup" data-cdn="$cdn">
</head>
<body>
  <script type="application/json" id="data-preloaded">$rawJson</script>
</body>
</html>
''';

      final brokenSamples = <(String label, String html)>[
        (
          '错误类型 currentUser',
          wrapPreloaded(
            jsonEncode({
              'currentUser': 123,
              'siteSettings': jsonEncode({'title': 'FluxDO'}),
              'site': jsonEncode({'categories': []}),
            }),
          ),
        ),
        (
          '错误类型 long_polling_base_url',
          wrapPreloaded(
            jsonEncode({
              'currentUser': jsonEncode({'id': 1, 'username': 'ok'}),
              'siteSettings': jsonEncode({'long_polling_base_url': 123}),
              'site': jsonEncode({'categories': []}),
            }),
          ),
        ),
        (
          '错误类型 site.categories',
          wrapPreloaded(
            jsonEncode({
              'currentUser': jsonEncode({'id': 1, 'username': 'ok'}),
              'siteSettings': jsonEncode({'title': 'FluxDO'}),
              'site': jsonEncode({'categories': 1}),
            }),
          ),
        ),
        (
          '错误类型 site.categories 元素字段 (Category.fromJson)',
          wrapPreloaded(
            jsonEncode({
              'currentUser': jsonEncode({'id': 1, 'username': 'ok'}),
              'siteSettings': jsonEncode({'title': 'FluxDO'}),
              'site': jsonEncode({
                'categories': [
                  {'id': 1, 'name': 7},
                ],
              }),
            }),
          ),
        ),
        (
          '错误类型 site.top_tags[].name',
          wrapPreloaded(
            jsonEncode({
              'currentUser': jsonEncode({'id': 1, 'username': 'ok'}),
              'siteSettings': jsonEncode({'title': 'FluxDO'}),
              'site': jsonEncode({
                'categories': [],
                'top_tags': [
                  {'name': 1},
                ],
              }),
            }),
          ),
        ),
        (
          '错误类型 siteSettings.signatures_max_image_height',
          wrapPreloaded(
            jsonEncode({
              'currentUser': jsonEncode({'id': 1, 'username': 'ok'}),
              'siteSettings': jsonEncode({
                'title': 'FluxDO',
                'signatures_max_image_height': 'bad',
              }),
              'site': jsonEncode({'categories': []}),
            }),
          ),
        ),
        ('空 HTML', ''),
        ('非法外层 JSON', wrapPreloaded('{invalid-json')),
      ];

      for (final (label, html) in brokenSamples) {
        service.reset();
        // hydrateFromHtml 必须干净返回 false（绝不向外抛 TypeError）且零部分字段残留。
        final hydrated = await service.hydrateFromHtml(html);
        expect(hydrated, isFalse, reason: '$label 时 hydrateFromHtml 必须返回 false');
        expect(service.isLoaded, isFalse, reason: '$label 时 isLoaded 必须为 false');
        expect(service.currentUserSync, isNull, reason: '$label 时不得残留 currentUser');
        expect(service.siteSettingsSync, isNull, reason: '$label 时不得残留 siteSettings');
        expect(service.siteSync, isNull, reason: '$label 时不得残留 site');

        // ensureLoaded 遇到同样坏数据时必须抛 FormatException 且零部分字段残留。
        service.reset();
        stub.handler = (options, _) async => ResponseBody.fromString(
          html,
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        );
        await expectLater(
          service.ensureLoaded(),
          throwsA(isA<FormatException>()),
          reason: '$label 时 ensureLoaded 必须拒绝并维持未加载态',
        );
        expect(service.isLoaded, isFalse, reason: '$label 后 isLoaded 必须仍为 false');
        expect(service.currentUserSync, isNull, reason: '$label 后不得残留 currentUser');
        expect(service.siteSettingsSync, isNull, reason: '$label 后不得残留 siteSettings');
        expect(service.siteSync, isNull, reason: '$label 后不得残留 site');
      }

      // 关键零元数据污染回归：先建立有效会话（含确定 CSRF / sharedSessionKey / cdnUrl /
      // 完整 currentUserSync 与完整 siteSync），再用带全新不同 CSRF / shared_session_key /
      // CDN 的坏载荷（含 site.categories: [{"id": 1, "name": 7}] 触发 Category.fromJson 拦截）
      // 分别测试 hydrate 与 HTTP 两条路径，断言全部原有会话、元数据与完整 siteSync 原值零污染！
      service.reset();
      CsrfTokenService().resetForTesting();
      final validHtml = _buildFullPreloadedHtml(
        userId: 777,
        username: 'clean_owner',
        topicTitle: 'Clean Session Topic',
      );
      expect(await service.hydrateFromHtml(validHtml), isTrue);
      final originalCsrf = CsrfTokenService().csrfToken;
      final originalSessionKey = service.sharedSessionKey;
      final originalCdn = service.cdnUrl;
      final originalCurrentUser = jsonDecode(
        jsonEncode(service.currentUserSync),
      ) as Map<String, dynamic>;
      final originalSite = jsonDecode(
        jsonEncode(service.siteSync),
      ) as Map<String, dynamic>;
      expect(originalCsrf, 'csrf-777');
      expect(originalSessionKey, 'session-777');
      expect(originalCdn, 'https://cdn.linux.do');
      expect(service.isLoaded, isTrue);
      expect(originalCurrentUser['id'], 777);
      expect(originalSite['categories'], [
        {'id': 4, 'name': 'Dev', 'color': '0088CC', 'slug': 'dev'},
      ]);

      final poisonedCategoryElementHtml = wrapPreloaded(
        jsonEncode({
          'currentUser': jsonEncode({'id': 999, 'username': 'attacker'}),
          'siteSettings': jsonEncode({'title': 'Poisoned'}),
          'site': jsonEncode({
            'categories': [
              {'id': 1, 'name': 7},
            ],
          }),
        }),
        csrf: 'csrf-poisoned-999',
        sharedSessionKey: 'session-poisoned-999',
        cdn: 'https://poison-cdn.invalid/',
      );

      // 路径 1：hydrateFromHtml 收到 Category.fromJson 坏元素载荷，拒绝且所有原状态与元数据零污染！
      expect(await service.hydrateFromHtml(poisonedCategoryElementHtml), isFalse);
      expect(CsrfTokenService().csrfToken, originalCsrf);
      expect(service.sharedSessionKey, originalSessionKey);
      expect(service.cdnUrl, originalCdn);
      expect(service.currentUserSync, equals(originalCurrentUser));
      expect(service.siteSync, equals(originalSite));
      expect(service.isLoaded, isTrue);

      // 路径 2：HTTP refresh() 收到 Category.fromJson 坏元素载荷，抛 FormatException 且零污染！
      stub.handler = (options, _) async => ResponseBody.fromString(
        poisonedCategoryElementHtml,
        200,
        headers: {
          Headers.contentTypeHeader: ['text/html; charset=utf-8'],
        },
      );
      await expectLater(
        service.refresh(),
        throwsA(isA<FormatException>()),
      );
      expect(CsrfTokenService().csrfToken, originalCsrf);
      expect(service.sharedSessionKey, originalSessionKey);
      expect(service.cdnUrl, originalCdn);
      expect(service.currentUserSync, equals(originalCurrentUser));
      expect(service.siteSync, equals(originalSite));
      expect(service.isLoaded, isTrue);

      // 紧随损坏样本后恢复正常载荷：单次 compute 成功且 topic_list 精确单次消费。
      service.reset();
      service.resetComputeCallCountForTesting();
      expect(
        await service.hydrateFromHtml(
          _buildFullPreloadedHtml(
            userId: 808,
            username: 'recovered',
            topicTitle: 'Recovered Topic',
          ),
        ),
        isTrue,
      );
      expect(service.computeCallCountForTesting, 1);
      expect(service.isLoaded, isTrue);
      expect(service.hasInitialTopicList, isTrue);
      final recoveredList = await service.getInitialTopicList();
      expect(recoveredList?.topics.single.title, 'Recovered Topic');
      expect(service.hasInitialTopicList, isFalse);
      expect(await service.getInitialTopicList(), isNull);
    });
  });
}
