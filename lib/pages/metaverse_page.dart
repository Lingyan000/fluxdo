import 'package:app_icons/app_icons.dart';
import 'package:file_picker/file_picker.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/s.dart';
import '../navigation/navigation_activity_scope.dart';
import '../navigation/nav_action_bus.dart';
import '../modules/metaverse/market/metaverse_market_provider.dart';
import '../modules/metaverse/market/metaverse_update_provider.dart';
import '../modules/metaverse/core/metaverse_service.dart';
import '../modules/metaverse/metaverse_registry.dart';
import '../modules/metaverse/plugin/metaverse_plugin_installer.dart';
import '../modules/metaverse/plugin/providers/metaverse_plugin_providers.dart';
import '../modules/metaverse/plugin/ui/metaverse_plugin_dialogs.dart';
import '../modules/metaverse/plugin/ui/metaverse_plugin_management_page.dart';
import '../modules/metaverse/market/metaverse_market_page.dart';
import '../services/storage/secret_store.dart';
import '../services/network/exceptions/oauth_exception.dart';
import '../services/toast_service.dart';

/// 元宇宙：官方服务与第三方插件服务的统一入口。
///
/// 页面本身不认识任何具体服务，只遍历 [metaverseServicesProvider]；新增官方
/// 服务或安装第三方插件都不需要改这里。
class MetaversePage extends ConsumerStatefulWidget {
  const MetaversePage({super.key, this.workspace = false});
  final bool workspace;

  @override
  ConsumerState<MetaversePage> createState() => _MetaversePageState();
}

class _MetaversePageState extends ConsumerState<MetaversePage> {
  /// 正在开启/停用/授权的服务。
  final _processing = <String>{};
  bool _installing = false;
  bool _refreshing = false;
  int _tabIndex = 0;
  final _servicesScroll = ScrollController();
  final _marketScroll = ScrollController();

  @override
  void dispose() {
    _servicesScroll.dispose();
    _marketScroll.dispose();
    super.dispose();
  }

  Future<void> _refreshServices() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      ref.read(metaversePluginHostsProvider).refreshVisibleCards();
      final container = _container;
      await Future.wait([
        for (final service in ref.read(metaverseServicesProvider))
          service.refresh(container, isActive: () => mounted && _tabIndex == 0 && NavigationActivityScope.isActive(context)),
      ]);
    } finally { _refreshing = false; }
  }

  ProviderContainer get _container =>
      ProviderScope.containerOf(context, listen: false);

  @override
  void initState() {
    super.initState();
    // 每次进入页面时刷新已开启服务的数据。
    final container = ProviderScope.containerOf(context, listen: false);
    for (final service in ref.read(metaverseServicesProvider)) {
      service.refresh(container, isActive: () => mounted);
    }
  }

  /// 串行化同一服务上的操作，并统一处理提示。
  Future<void> _run(
    MetaverseService service,
    Future<String?> Function() action,
  ) async {
    if (_processing.contains(service.id)) return;
    setState(() => _processing.add(service.id));
    try {
      final message = await action();
      if (message != null && mounted) ToastService.showSuccess(message);
    } catch (e) {
      if (mounted) {
        if (OAuthErrorPolicy.isCfChallenge(e)) {
          ToastService.showInfo(S.current.cf_dataBlockedByChallenge);
        } else {
          ToastService.showError(S.current.metaverse_authFailed(e.toString()));
        }
      }
    } finally {
      if (mounted) setState(() => _processing.remove(service.id));
    }
  }

  Future<void> _enable(MetaverseService service) => _run(service, () async {
    final enabled = await service.enable(context, _container);
    return enabled ? service.enabledMessage() : null;
  });

  Future<void> _disable(MetaverseService service) => _run(service, () async {
    await service.disable(_container);
    return null;
  });

  Future<void> _reauthorize(MetaverseService service) =>
      _run(service, () async {
        final done = await service.reauthorize(context, _container);
        return done ? service.reauthorizedMessage() : null;
      });

  Future<void> _remove(MetaverseService service) => _run(service, () async {
    await service.remove(_container);
    return null;
  });

  Future<void> _installPlugin() async {
    if (_installing) return;
    setState(() => _installing = true);
    try {
      final installer = MetaversePluginInstaller(
        network: ref.read(metaversePluginNetworkProvider),
        reservedHosts: ref.read(metaversePluginStoreProvider).reservedHosts,
      );
      final MetaversePluginPackage package;
      final choice = await showMetaversePluginPicker(context);
      if (choice == null || !mounted) return;
      if (choice.url case final String address) {
        package = await installer.fetch(address);
      } else {
        final file = await FilePicker.pickFile();
        if (file == null) return;
        package = await installer.importBundle(file.readAsByteStream());
      }
      if (!mounted) return;
      final controller = ref.read(metaversePluginsProvider.notifier);
      final choices = await showMetaversePluginInstallSheet(
        context,
        package.manifest,
        package: package, previous: controller.byId(package.manifest.id),
        isUpdate: controller.byId(package.manifest.id) != null,
        initialBlocked: controller.reviewPermissions(package),
      );
      if (choices == null) return;
      await controller.install(package, choices: choices);
      if (mounted) {
        ToastService.showSuccess(
          S.current.metaverse_pluginInstalled(package.manifest.name),
        );
      }
    } catch (e) {
      if (mounted) {
        ToastService.showError(
          e is SecretStoreException
              ? S.current.metaverse_secretStorageUnavailable
              : S.current.metaverse_pluginInstallFailed(e.toString()),
        );
      }
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = NavigationActivityScope.isActive(context);
    ref.listen(navActionBusProvider, (_, event) {
      if (!widget.workspace || !active || event?.targetId != NavEntryIds.metaverse ||
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      final scroll = _tabIndex == 0 ? _servicesScroll : _marketScroll;
      if (scroll.hasClients) {
        scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
      if (event!.action == NavAction.refresh) {
        if (_tabIndex == 0) {
          _refreshServices();
        } else {
          ref.read(metaverseMarketProvider.notifier).refresh(force: true);
        }
      }
    });
    final theme = FluxTheme.of(context);
    final services = ref.watch(metaverseServicesProvider);
    final cardLayout = ref.watch(metaverseCardLayoutProvider);
    final attention = ref.watch(metaverseAttentionProvider);
    final container = _container;

    return FluxDefaultTabController(
      length: 2,
      child: FluxScaffold(
          appBar: FluxPageBar(
            title: Text(context.l10n.metaverse_title),
            centerTitle: widget.workspace ? false : null,
            automaticallyImplyLeading: !widget.workspace,
            actions: [
              FluxIconButton(
                icon: FluxBadge.count(count: attention.length, isLabelVisible: attention.isNotEmpty,
                  child: AppIcon(AppIcons.plugin)),
                label: context.l10n.metaverse_pluginManage,
                onPressed: () => Navigator.of(context).push(InteractionPageRoute(
                  builder: (_) => const MetaversePluginManagementPage(),
                )),
              ),
            ],
            bottom: FluxTabBar.segmented(tabs: [
              FluxTab(text: context.l10n.metaverse_myServices),
              FluxTab(text: context.l10n.metaverse_market),
            ]),
          ),
      body: Builder(builder: (context) {
        final tabs = FluxDefaultTabController.of(context);
        final active = NavigationActivityScope.isActive(context);
        return AnimatedBuilder(animation: tabs, builder: (context, _) {
        _tabIndex = tabs.index;
        return DirectionalTabBarView(children: [
        NavigationActivityScope(active: active && tabs.index == 0, child: CustomScrollView(
        key: const PageStorageKey('metaverse-services'),
        controller: _servicesScroll,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                Padding(
                  padding: const EdgeInsets.only(bottom: 16, top: 8),
                  child: Text(
                    context.l10n.metaverse_builtinServices,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ),
                for (final service in services.where((s) => !s.isThirdParty))
                  ..._buildService(context, service, container),
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 8, 0, 12),
                  child: Text(
                    context.l10n.metaverse_thirdPartyServices,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                for (final item in cardLayout.where((item) => item.visible))
                  for (final service in services.where((s) => s.isThirdParty && s.id == item.id))
                    ..._buildService(context, service, container),
                if (!services.any((service) => service.isThirdParty)) ...[
                  FluxListGroup(
                    color: PageBackgroundScope.contentColor(context, theme.colorScheme.surfaceContainerLow),
                    children: [FluxListRow(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      leading: AppIcon(AppIcons.compass, color: context.emphasis.accent),
                      title: Text(context.l10n.metaverse_discoverPlugins),
                      subtitle: Text(context.l10n.metaverse_discoverPluginsNote),
                      trailing: AppIcon(AppIcons.chevronRight),
                      onTap: () => tabs.animateTo(1),
                    )],
                  ),
                  const SizedBox(height: 12),
                ],
                _buildAddServiceItem(theme),
                SizedBox(height: 24 + MediaQuery.paddingOf(context).bottom),
              ]),
            ),
          ),
        ],
      ),
      ),
      MetaverseMarketPage(scrollController: _marketScroll),
      ]); });
      }),
      ),
    );
  }

  List<Widget> _buildService(
    BuildContext context,
    MetaverseService service,
    ProviderContainer container,
  ) {
    final isProcessing = _installing || _processing.contains(service.id);
    if (!service.isEnabled(container)) {
      return [
        _buildConnectCard(context, service, isProcessing),
        const SizedBox(height: 16),
      ];
    }
    final extras = service.buildExtras(context);
    return [
      KeyedSubtree(
        key: ValueKey('metaverse-service-${service.id}'),
        child: service.buildCard(
          context,
          MetaverseCardHost(
            isProcessing: isProcessing,
            onDisable: () => _disable(service),
            onReauthorize: () => _reauthorize(service),
            onRemove: service.canRemove ? () => _remove(service) : null,
          ),
        ),
      ),
      const SizedBox(height: 16),
      if (extras != null) ...[extras, const SizedBox(height: 16)],
    ];
  }

  /// 未开启状态：展示连接卡片。
  Widget _buildConnectCard(
    BuildContext context,
    MetaverseService service,
    bool isProcessing,
  ) {
    final theme = FluxTheme.of(context);
    final scheme = theme.colorScheme;
    final shape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(24),
    );
    return FluxCard(
      color: scheme.surfaceContainerHigh,
      shape: shape,
      child: FluxPressable(
        onTap: isProcessing ? null : () => _enable(service),
        shape: shape,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Row(
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: ShapeDecoration(
                  color: service.useTertiaryTone
                      ? scheme.tertiaryContainer
                      : scheme.primaryContainer,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: context.shapes.borderRadius(16),
                  ),
                ),
                child: service.buildIcon(
                  context,
                  size: 32,
                  color: service.useTertiaryTone
                      ? scheme.onTertiaryContainer
                      : scheme.onPrimaryContainer,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      service.title(context),
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      service.isThirdParty
                          ? '${context.l10n.metaverse_thirdParty} · '
                                '${service.description(context)}'
                          : service.description(context),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (isProcessing)
                const FluxSpinner(size: 24)
              else ...[
                if (service.canRemove)
                  FluxIconButton(
                    label: context.l10n.common_remove,
                    icon: AppIcon(AppIcons.trash),
                    onPressed: () => _confirmRemove(service),
                  ),
                FluxButton(
                  onPressed: () => _enable(service),
                  style: FluxButtonStyle.fixed(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    density: FluxDensity.compact,
                  ),
                  child: Text(context.l10n.common_enable),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmRemove(MetaverseService service) async {
    final plugin = ref.read(metaversePluginsProvider.notifier).byId(service.id);
    if (plugin == null) return;
    if (await showMetaversePluginRemoveDialog(context, plugin.manifest)) {
      await _remove(service);
    }
  }

  /// 添加第三方服务的入口。
  Widget _buildAddServiceItem(FluxThemeData theme) {
    final shape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(16),
    );
    return FluxCard(
      margin: EdgeInsets.zero,
      color: PageBackgroundScope.contentColor(
        context,
        theme.colorScheme.surfaceContainerLow,
      ),
      shape: shape,
      child: FluxPressable(
        onTap: _installing ? null : _installPlugin,
        shape: shape,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              if (_installing)
                const FluxSpinner(size: 24)
              else
                AppIcon(
                  AppIcons.plusCircle,
                  size: 28,
                  color: context.emphasis.accent,
                ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.l10n.metaverse_addService,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      context.l10n.metaverse_addServiceDesc,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              AppIcon(AppIcons.chevronRight, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}
