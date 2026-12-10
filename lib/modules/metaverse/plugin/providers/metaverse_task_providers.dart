part of 'metaverse_plugin_providers.dart';

bool _usesTaskControl(InstalledMetaversePlugin plugin) =>
    plugin.manifest.tasks.isNotEmpty ||
    plugin.manifest.capabilities.notifications ||
    plugin.manifest.requiredFeatures.contains('navigationBadge');

final metaverseTaskStoreProvider = FutureProvider((ref) async {
  final store = MetaverseTaskStore(
    await ref.watch(metaversePluginDirectoryProvider.future),
  );
  ref.onDispose(
    () => unawaited(
      store.close().catchError((Object error, StackTrace stackTrace) {
        debugPrint('关闭插件任务存储失败：$error');
      }),
    ),
  );
  return store;
});

Future<void> _dismissTaskNotifications(List<int> ids) async {
  for (final id in ids) {
    try {
      await LocalNotificationService().cancelNotification(id);
    } catch (error) {
      debugPrint('取消插件通知失败：$error');
    }
  }
}

final metaverseTaskDriverProvider = Provider<MetaverseTaskDriver?>((ref) {
  // 精准订阅账号标识，避免未读数、状态、积分等高频字段变动触发重建与 SQLite 同步。
  final (accountId, username) = ref.watch(
    currentUserProvider.select((s) => (s.value?.id, s.value?.username)),
  );
  final waitingInitialUser = ref.watch(
    currentUserProvider.select((s) => s.isLoading && s.value == null),
  );
  final plugins = ref.watch(metaversePluginsProvider);
  final control = ref.watch(metaverseTaskStoreProvider).value;
  if (control == null || waitingInitialUser) return null;
  final driver = MetaverseTaskDriver(
    ref,
    control,
    accountId,
    username: username,
    initialPlugins: plugins,
  );
  driver.start();
  ref.onDispose(driver.close);
  return driver;
});

class MetaverseTaskDriver with WidgetsBindingObserver {
  MetaverseTaskDriver(
    this.ref,
    this.control,
    this.account, {
    this.username,
    this.initialPlugins,
  });

  final Ref ref;
  final MetaverseTaskStore control;
  final int? account;
  final String? username;
  final List<InstalledMetaversePlugin>? initialPlugins;
  int? _syncGeneration;
  final badges = ValueNotifier<Map<String, int>>({});
  final runningPlugins = ValueNotifier<Set<String>>({});
  Timer? _timer;
  bool _open = true, _busy = false;
  bool _changing = false, _rerunChanged = false;
  Completer<void>? _changedIdleCompleter;
  bool? _lastPluginWake;
  int _opGeneration = 0;

  bool get _foreground {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return lifecycle == null ||
        lifecycle == AppLifecycleState.resumed ||
        lifecycle == AppLifecycleState.inactive;
  }

  bool get _desktop =>
      Platform.isLinux || Platform.isMacOS || Platform.isWindows;

  bool _isAccountStale() {
    if (!_open || !ref.mounted) return true;
    return ref.read(currentUserProvider).value?.id != account;
  }

  void start() {
    _syncGeneration ??= control.beginSyncGeneration();
    WidgetsBinding.instance.addObserver(this);
    unawaited(
      _bootstrap().catchError((Object error) => debugPrint('插件调度未就绪：$error')),
    );
    LocalNotificationService().pluginTap.addListener(_queueTap);
    _queueTap();
  }

  Future<void> _bootstrap() async {
    final syncGen = _syncGeneration ?? control.beginSyncGeneration();
    _syncGeneration = syncGen;
    var finalized = false;
    try {
      if (!_open) return;
      final List<InstalledMetaversePlugin> plugins =
          initialPlugins ??
          ref.read<List<InstalledMetaversePlugin>>(metaversePluginsProvider);
      // 零插件且无历史数据库时直接短路，绝不为零插件用户创建/打开/fsync SQLite。
      if (plugins.isEmpty && !await control.hasDatabaseOrPendingWork()) {
        if (!_open || _isAccountStale()) return;
        if (badges.value.isNotEmpty) badges.value = const {};
        return;
      }
      if (!_open || _isAccountStale()) return;
      final dismissed = await control.syncAsync(
        accountId: account,
        username: username,
        plugins: plugins,
        generation: syncGen,
      );
      if (dismissed.isNotEmpty) {
        unawaited(_dismissTaskNotifications(dismissed));
      }
      // 账号与插件控制表已落盘提交，立即放行等待中的插件动作，避免与 changed() 互等。
      finalized = true;
      control.completeSyncGeneration(syncGen);
      if (!_open || _isAccountStale()) return;
      await changed();
    } catch (error, stackTrace) {
      if (!finalized) {
        finalized = true;
        control.failSyncGeneration(syncGen, error, stackTrace);
      }
      rethrow;
    } finally {
      if (!finalized) {
        control.completeSyncGeneration(syncGen);
      }
    }
  }

  void _queueTap() {
    if (account == null || LocalNotificationService().pluginTap.value == null) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_handlePendingTap());
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  Future<void> _handlePendingTap() async {
    if (!_open || !_foreground || _isAccountStale()) return;
    final taps = LocalNotificationService().pluginTap, id = taps.value;
    final context = navigatorKey.currentState?.overlay?.context;
    if (id == null || context == null || !context.mounted) return;
    taps.value = null;
    if (!await control.hasDatabaseOrPendingWork()) return;
    final target = await control.notificationTargetAsync(id);
    if (!_open || !_foreground || !context.mounted || _isAccountStale()) return;
    if (target == null || target['account'] != account) {
      return;
    }
    final plugin = ref
        .read(metaversePluginsProvider.notifier)
        .byId(target['plugin'] as String);
    if (plugin == null ||
        !plugin.enabled ||
        plugin.suspendedReason != null ||
        plugin.manifest.page(target['page'] as String) == null) {
      return;
    }
    unawaited(
      MetaversePluginPage.open(
        context,
        plugin.id,
        target['page'] as String,
        params: (target['params'] as Map).cast<String, Object?>(),
      ),
    );
  }

  Future<void> changed() async {
    if (!_open || _isAccountStale()) return;
    _opGeneration++;
    if (_changing) {
      _rerunChanged = true;
      final idle = _changedIdleCompleter;
      if (idle != null) await idle.future;
      return;
    }
    _changing = true;
    final idle = _changedIdleCompleter = Completer<void>();
    try {
      while (_open && !_isAccountStale()) {
        _rerunChanged = false;
        final opGen = _opGeneration;
        await _changedOnce(opGen);
        if (!_rerunChanged) break;
      }
    } finally {
      _changing = false;
      if (identical(_changedIdleCompleter, idle)) {
        _changedIdleCompleter = null;
      }
      if (!idle.isCompleted) idle.complete();
    }
  }

  Future<void> _changedOnce(int opGen) async {
    if (!_open || _isAccountStale()) return;
    final plugins = ref.read(metaversePluginsProvider);
    // 零插件且无历史库时直接短路（含切前后台 resumed），零 SQLite 访问。
    if (plugins.isEmpty && !await control.hasDatabaseOrPendingWork()) {
      if (!_open || opGen != _opGeneration || _isAccountStale()) return;
      _timer?.cancel();
      if (badges.value.isNotEmpty) badges.value = const {};
      if (_lastPluginWake == true) {
        _lastPluginWake = false;
        await BackgroundNotificationService().setPluginWake(false);
      }
      return;
    }
    final snapshot = await control.snapshotAsync();
    if (!_open || _isAccountStale()) return;
    if ((snapshot['events'] as List?)?.isNotEmpty == true) {
      final events = await control.takeEventsAsync();
      // 事件已从持久化队列删除，必须全部写盘落日志，绝不因 opGen 更新或关闭而丢弃。
      for (final event in events) {
        LogWriter.instance.write(event, inheritPluginContext: false);
      }
      if (!_open || _isAccountStale()) return;
    }
    if (opGen != _opGeneration) {
      _rerunChanged = true;
      return;
    }
    final jobs = ((snapshot['jobs'] as Map?)?.values ?? const []).where(
      (job) => job['account'] == account,
    );
    final wake = jobs.any((job) => job['background'] == true);
    final eligible = jobs.where(
      (job) => _foreground || (_desktop && job['background'] == true),
    );
    _timer?.cancel();
    if (account != null && !_busy && eligible.isNotEmpty) {
      final next = eligible
          .map(
            (job) => MetaverseTaskStore.dueAt(
              job as Map,
              background: !_foreground,
            ),
          )
          .reduce((a, b) => a < b ? a : b);
      _timer = Timer(
        Duration(milliseconds: (next - control.now).clamp(1000, 86400000)),
        _tick,
      );
    }
    if (account != null) {
      final nextBadges = await control.badgesAsync(account!);
      if (!_open || opGen != _opGeneration || _isAccountStale()) {
        if (_open && !_isAccountStale()) _rerunChanged = true;
        return;
      }
      badges.value = nextBadges;
    }
    if (_lastPluginWake != wake) {
      _lastPluginWake = wake;
      await BackgroundNotificationService().setPluginWake(wake);
    }
  }

  Future<void> _tick() async {
    if (!_open || _busy || account == null || _isAccountStale()) return;
    _busy = true;
    try {
      final hosts = ref.read(metaversePluginHostsProvider);
      final background = !_foreground;
      final id = await dispatchMetaverseTask(
        control: control,
        background: background,
        available: (owner) =>
            _open &&
            (_foreground || (_desktop && background)) &&
            ref.read(currentUserProvider).value?.id == owner,
        installed: () => ref.read(metaversePluginsProvider),
        newHost: (p) {
          runningPlugins.value = {p.id};
          return hosts.newHost(p, worker: true);
        },
      );
      if (_open && !_isAccountStale() && id != null) {
        hosts.notifyTaskUpdated(id);
      }
    } catch (error) {
      debugPrint('插件任务调度失败：$error');
    } finally {
      _busy = false;
      if (_open) runningPlugins.value = {};
      if (_open && !_isAccountStale()) await changed();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_open) return;
    unawaited(
      changed().catchError((Object error) => debugPrint('插件调度未就绪：$error')),
    );
    if (state == AppLifecycleState.resumed) _queueTap();
  }

  Future<void> stopTask(String plugin, String id) async {
    if (account == null || !_open || _isAccountStale()) return;
    await control.cancelAsync(account!, plugin, id);
    await changed();
  }

  Future<void> mute(String plugin) async {
    if (account == null || !_open || _isAccountStale()) return;
    await control.allowNotificationsAsync(account!, plugin, false);
    final ids = await control.notificationIdsAsync(plugin, account: account);
    await control.forgetNotificationsAsync(plugin, account: account);
    await _dismissTaskNotifications(ids);
    await changed();
  }

  void close() {
    _open = false;
    _opGeneration++;
    // 不在此处提前释放 _syncGeneration：_bootstrap() 的 try/finally 会在本轮同步退出或
    // 被新代际取代后精确回收，store.close() 也会立即放行全部等待者，避免 Riverpod 重建
    // provider 时旧 dispose 与新 build 之间的空档提前放行插件动作。
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    LocalNotificationService().pluginTap.removeListener(_queueTap);
    badges.dispose();
    runningPlugins.dispose();
  }
}
