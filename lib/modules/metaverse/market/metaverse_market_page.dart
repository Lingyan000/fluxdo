import '../plugin/ui/metaverse_expansion_tile.dart';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../l10n/s.dart';
import '../../../services/storage/secret_store.dart';
import '../../../services/toast_service.dart';
import '../../../utils/dialog_utils.dart';
import '../../../utils/link_launcher.dart';
import '../../../widgets/common/image_placeholder.dart';
import '../../../widgets/common/skeleton.dart';
import '../plugin/providers/metaverse_plugin_providers.dart';
import '../plugin/ui/metaverse_plugin_dialogs.dart';
import '../plugin/ui/metaverse_plugin_icon.dart';
import '../plugin/ui/metaverse_plugin_management_page.dart';
import '../plugin/ui/metaverse_plugin_tile.dart';
import '../plugin/ui/metaverse_permission_list.dart';
import 'metaverse_market_catalog.dart';
import 'metaverse_market_provider.dart';
import 'metaverse_update_page.dart';
import 'metaverse_update_provider.dart';
import 'metaverse_update_store.dart';

class MetaverseMarketPage extends ConsumerStatefulWidget {
  const MetaverseMarketPage({super.key, this.scrollController});
  final ScrollController? scrollController;
  @override
  ConsumerState<MetaverseMarketPage> createState() => _MarketPageState();
}

class _MarketPageState extends ConsumerState<MetaverseMarketPage>
    with AutomaticKeepAliveClientMixin {
  String _query = '';
  final _searchController = TextEditingController();
  String? _category;
  bool _updatesOnly = false;
  bool _initialRefresh = true;
  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(() async {
      try {
        if (mounted) await ref.read(metaverseMarketProvider.notifier).refresh();
      } finally {
        if (mounted) setState(() => _initialRefresh = false);
      }
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final market = ref.watch(metaverseMarketProvider);
    final installed = {
      for (final plugin in ref.watch(metaversePluginsProvider))
        plugin.id: plugin,
    };
    final l = context.l10n;
    bool hasUpdate(MetaverseMarketEntry entry) {
      final plugin = installed[entry.id];
      return plugin != null &&
          plugin.source == entry.source.id &&
          entry.newerThan(plugin.manifest.version);
    }

    final preview = ref.watch(metaverseUpdatesProvider).value?.preview ?? false;
    final visible = <String, MetaverseMarketEntry>{};
    for (final entry in market.entries.where((e) => !e.withdrawn && (e.channel == 'stable' || preview))) {
      final key = '${entry.source.id}/${entry.id}';
      if (visible[key] == null || entry.newerThan(visible[key]!.version)) visible[key] = entry;
    }
    final query = _query.trim().toLowerCase();
    final hasFilters = query.isNotEmpty || _category != null || _updatesOnly;
    final loadFailed = market.entries.isEmpty && market.errors.isNotEmpty;
    final initialLoading = market.entries.isEmpty && (market.refreshing || _initialRefresh);
    final entries = visible.values
        .where(
          (entry) =>
              (_category == null || entry.categories.contains(_category)) &&
              (!_updatesOnly || hasUpdate(entry)) &&
              '${entry.localized('name', context.l10n.localeName)} ${entry.localized('summary', context.l10n.localeName)} ${entry.author} ${entry.id}'
                  .toLowerCase()
                  .contains(query),
        )
        .toList();
    final categories = {
      for (final entry in visible.values) ...entry.categories,
    }.toList()..sort();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: FluxInputShell(
                  radius: 24,
                  child: FluxTextField(
                    controller: _searchController,
                    textAlignVertical: TextAlignVertical.center,
                    textInputAction: TextInputAction.search,
                    style: FluxTheme.of(context).textTheme.bodyLarge,
                    decoration: FluxInputDecoration(
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 12),
                      hintText: l.metaverse_marketSearch,
                      prefixIcon: AppIcon(AppIcons.magnifier),
                      suffixIcon: _query.isEmpty
                          ? null
                          : FluxIconButton(
                              label: l.common_clear,
                              icon: AppIcon(AppIcons.close),
                              onPressed: () {
                                _searchController.clear();
                                setState(() => _query = '');
                              },
                            ),
                    ),
                    onChanged: (value) => setState(() => _query = value),
                  ),
                ),
              ),
              FluxIconButton(
                icon: AppIcon(AppIcons.folder),
                label: l.metaverse_marketSources,
                onPressed: () => Navigator.of(context).push(
                  InteractionPageRoute(
                    builder: (_) => const MetaverseMarketSourcesPage(),
                  ),
                ),
              ),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            spacing: 8,
            children: [
              FluxFilterChip(
                label: Text(l.metaverse_marketUpdates),
                selected: _updatesOnly,
                onSelected: (value) => setState(() => _updatesOnly = value),
              ),
              for (final category in categories)
                FluxChoiceChip(
                  label: Text(category),
                  selected: _category == category,
                  onSelected: (value) =>
                      setState(() => _category = value ? category : null),
                ),
            ],
          ),
        ),
        if (market.refreshing && !initialLoading) const FluxLinearProgress(),
        if (market.errors.isNotEmpty && market.entries.isNotEmpty)
          FluxListRow(
            leading: AppIcon(AppIcons.cloudOff),
            title: Text(
              market.entries.isEmpty
                  ? l.metaverse_marketRefreshFailed
                  : l.metaverse_marketCached,
            ),
            trailing: FluxIconButton(
              label: l.common_retry,
              icon: AppIcon(AppIcons.reload),
              onPressed: market.refreshing
                  ? null
                  : () => ref
                        .read(metaverseMarketProvider.notifier)
                        .refresh(force: true),
            ),
          ),
        Expanded(
          child: FluxRefreshIndicator(
            onRefresh: () =>
                ref.read(metaverseMarketProvider.notifier).refresh(force: true),
            child: initialLoading
                ? _MarketLoadingList(controller: widget.scrollController)
                : entries.isEmpty
                ? ListView(
                    controller: widget.scrollController,
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 48),
                        child: FluxEmptyState(
                          icon: loadFailed
                              ? AppIcon(AppIcons.cloudOff)
                              : AppEmptyIcon(
                                  hasFilters ? AppIcons.searchEmpty : AppIcons.plugin,
                                ),
                          title: loadFailed
                              ? l.metaverse_marketRefreshFailed
                              : hasFilters ? l.metaverse_marketEmpty : l.metaverse_marketCatalogEmpty,
                          action: loadFailed
                              ? FluxButton(variant: FluxButtonVariant.tonal, onPressed: () => ref.read(metaverseMarketProvider.notifier).refresh(force: true),
                                  child: Text(l.common_retry))
                              : hasFilters ? FluxButton(
                                  variant: FluxButtonVariant.tonal,
                                  onPressed: () { _searchController.clear(); setState(() {
                                    _query = ''; _category = null; _updatesOnly = false;
                                  }); }, child: Text(l.metaverse_clearFilters)) : null,
                        ),
                      ),
                    ],
                  )
                : ListView.builder(
                    controller: widget.scrollController,
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(16),
                    itemCount: entries.length,
                    itemBuilder: (context, index) {
                      final entry = entries[index];
                      return FluxListItem(
                        index: index,
                        count: entries.length,
                        gap: FluxListGroup.defaultGap,
                        color: PageBackgroundScope.contentColor(
                          context,
                          FluxTheme.of(context).colorScheme.surfaceContainerLow,
                        ),
                        child: MetaversePluginTile(
                          name: entry.localized('name', context.l10n.localeName),
                          iconAsset: entry.iconAsset,
                          description: entry.localized('summary', context.l10n.localeName),
                          metadata: '${entry.author} · ${entry.version}',
                          trailing: hasUpdate(entry)
                              ? FluxTooltip(
                                  message: l.metaverse_marketUpdates,
                                  child: AppIcon(
                                    AppIcons.update,
                                    color: context.emphasis.accent,
                                  ),
                                )
                              : installed.containsKey(entry.id)
                              ? FluxTooltip(
                                  message: l.metaverse_marketInstalled,
                                  child: AppIcon(
                                    AppIcons.checkCircle,
                                  ),
                                )
                              : AppIcon(AppIcons.chevronRight),
                          onTap: () => Navigator.of(context).push(
                            InteractionPageRoute(
                              builder: (_) =>
                                  MetaverseMarketDetailPage(entry: entry),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}

class _MarketLoadingList extends StatelessWidget {
  const _MarketLoadingList({this.controller});
  final ScrollController? controller;
  @override
  Widget build(BuildContext context) => Skeleton(
    child: ListView(
      controller: controller, physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      children: [for (var index = 0; index < 4; index++)
        FluxListItem(index: index, count: 4, gap: FluxListGroup.defaultGap,
          color: PageBackgroundScope.contentColor(context, FluxTheme.of(context).colorScheme.surfaceContainerLow),
          child: const Padding(padding: EdgeInsets.all(16), child: Row(children: [
            SkeletonBox(width: 40, height: 40, borderRadius: 12), SizedBox(width: 16),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              FractionallySizedBox(widthFactor: .5, child: SkeletonBox(height: 20)),
              SizedBox(height: 8), SkeletonBox(height: 16), SizedBox(height: 8),
              FractionallySizedBox(widthFactor: .7, child: SkeletonBox(height: 14)),
            ])),
          ]))),
      ],
    ),
  );
}

class MetaverseMarketDetailPage extends ConsumerStatefulWidget {
  const MetaverseMarketDetailPage({super.key, required this.entry});
  final MetaverseMarketEntry entry;
  @override
  ConsumerState<MetaverseMarketDetailPage> createState() =>
      _MarketDetailState();
}

class _MarketDetailState extends ConsumerState<MetaverseMarketDetailPage> {
  bool _installing = false;

  Future<void> _install({bool replace = false}) async {
    if (_installing) return;
    setState(() => _installing = true);
    try {
      await ref.read(metaverseMarketProvider.notifier).refresh(force: true);
      final market = ref.read(metaverseMarketProvider);
      final current = market.entries.where((e) => e.id == widget.entry.id && e.source.id == widget.entry.source.id &&
          e.version == widget.entry.version && e.sha256 == widget.entry.sha256 && e.compatible).firstOrNull;
      if (market.errors.containsKey(widget.entry.source.id) || current == null) throw StateError(S.current.metaverse_updateFailed);
      final package = await ref
          .read(metaverseMarketProvider.notifier)
          .download(widget.entry);
      if (!mounted) return;
      final controller = ref.read(metaversePluginsProvider.notifier);
      final previous = controller.byId(package.manifest.id);
      if (replace) {
        if (previous == null) throw StateError(S.current.metaverse_replaceIdentityChanged);
        controller.validateReplacement(package, previous);
      }
      if (previous != null && previous.source != package.source) {
        final approved = await showAppDialog<bool>(
          context: context,
          builder: (ctx) => FluxAlertDialog(
            title: Text(ctx.l10n.metaverse_pluginSource),
            content: Text(
              ctx.l10n.metaverse_marketSourceChange(
                previous.source,
                package.source,
              ),
            ),
            actions: [
              FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(ctx.l10n.common_cancel),
              ),
              FluxButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(ctx.l10n.common_confirm),
              ),
            ],
          ),
        );
        if (approved != true || !mounted) return;
      }
      final choices = await showMetaversePluginInstallSheet(
        context,
        package.manifest,
        package: package, previous: previous,
        isUpdate: previous != null,
        confirmLabel: replace ? context.l10n.metaverse_replaceConfirm : null,
        notice: replace && previous != null
            ? context.l10n.metaverse_replaceReview(previous.manifest.version, package.manifest.version)
            : null,
        initialBlocked: controller.reviewPermissions(package),
      );
      if (choices == null) {
        return;
      }
      if (replace) {
        await controller.replaceReviewed(package, previous!, choices);
      } else {
        await controller.install(package, choices: choices);
      }
      if (mounted) {
        ToastService.showSuccess(
          context.l10n.metaverse_pluginInstalled(package.manifest.localizedName(context.l10n.localeName)),
        );
      }
    } catch (error) {
      if (mounted) {
        ToastService.showError(
          error is SecretStoreException
              ? context.l10n.metaverse_secretStorageUnavailable
              : '$error',
        );
      }
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final installed = ref
        .watch(metaversePluginsProvider)
        .where((p) => p.id == entry.id)
        .firstOrNull;
    final current =
        installed != null &&
        installed.source == entry.source.id &&
        !entry.newerThan(installed.manifest.version);
    final l = context.l10n;
    final theme = FluxTheme.of(context);
    return FluxScaffold(
      appBar: FluxPageBar(title: Text(entry.localized('name', context.l10n.localeName)), actions: [
        if (current && installed.publisherKey != null && entry.compatible && !entry.withdrawn)
          FluxMenuButton<String>(
            enabled: !_installing,
            onSelected: (_) => _install(replace: true),
            itemBuilder: (_) => [FluxMenuItem(value: 'replace', child: Text(
              installed.manifest.version == entry.version
                  ? l.metaverse_reinstallVersion : l.metaverse_switchVersion(entry.version)))],
          ),
      ]),
      scrollBody: (topInset) => ListView(
        padding: EdgeInsets.fromLTRB(20, 20 + topInset, 20, 20),
        children: [
          Row(
            children: [
              MetaversePluginIcon(
                asset: entry.iconAsset,
                size: 48,
                color: context.emphasis.accent,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(entry.localized('name', context.l10n.localeName), style: theme.textTheme.headlineSmall),
                    Text(
                      '${entry.author} · ${entry.version}',
                      style: theme.textTheme.bodyMedium,
                    ),
                    if (entry.publisherPreviewAvailable && entry.publisherKeyFingerprint != null)
                      Padding(padding: const EdgeInsets.only(top: 6),
                        child: FluxTooltip(message: l.metaverse_previewVerification,
                          child: Row(children: [
                            AppIcon(AppIcons.key, size: 16, color: context.emphasis.accent),
                            const SizedBox(width: 4),
                            Flexible(child: Text(l.metaverse_authorSignature, style: theme.textTheme.labelMedium)),
                          ]))),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Text(entry.localized('summary', context.l10n.localeName), style: theme.textTheme.titleMedium),
          if (entry.screenshots.isNotEmpty) ...[
            const SizedBox(height: 20),
            SizedBox(
              height: 280,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: entry.screenshots.length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (_, index) =>
                    _MarketScreenshot(url: entry.screenshots[index]),
              ),
            ),
          ],
          if (entry.localized('description', context.l10n.localeName).isNotEmpty) ...[
            const SizedBox(height: 20),
            FluxSelectableText(entry.localized('description', context.l10n.localeName)),
          ],
          const SizedBox(height: 20),
          FluxListGroup(color: PageBackgroundScope.contentColor(
            context, theme.colorScheme.surfaceContainerLow), children: [
            MetaverseExpansionTile(leading: AppIcon(entry.publisherKeyFingerprint == null ? AppIcons.about : AppIcons.key),
              title: Text(!entry.publisherPreviewAvailable ? l.metaverse_publisherPending :
                entry.publisherKeyFingerprint == null ? l.metaverse_publisherUnsigned : l.metaverse_publisherSigned),
              subtitle: entry.publisherKeyFingerprint == null ? null : Text('${entry.publisherKeyFingerprint!.substring(0,4)}…${entry.publisherKeyFingerprint!.substring(60)}', maxLines: 1, overflow: TextOverflow.ellipsis),
              children: [
                if (entry.publisherKeyFingerprint case final fingerprint?)
                  FluxListRow(subtitle: FluxSelectableText(fingerprint)),
                FluxListRow(subtitle: Text(l.metaverse_previewVerification)),
              ],
            ),
            MetaverseExpansionTile(title: Text(l.metaverse_permissionPreview),
              subtitle: Text(entry.permissionsSummary == null ? l.metaverse_publisherPending :
                l.metaverse_permissionPreviewCount(entry.permissionsSummary!.permissions.where((p) => p.manageable).length,
                  entry.permissionsSummary!.networkHosts.length)),
              children: [
                if (entry.permissionsSummary case final summary?) ...[
                  Padding(padding: const EdgeInsets.symmetric(horizontal:16,vertical:8), child: Align(alignment: Alignment.centerLeft,
                    child: Wrap(spacing:8,runSpacing:8,children:[for(final p in summary.permissions.where((p)=>p.manageable))
                      FluxChip(label:Text(metaversePermissionLabel(context,p)))]))),
                  if (summary.networkHosts.isNotEmpty) FluxListRow(title: Text(l.metaverse_permissionNetwork), subtitle: FluxSelectableText(summary.networkHosts.join('\n'))),
                  if (summary.linkHosts.isNotEmpty) FluxListRow(title: Text(l.metaverse_permissionLinks), subtitle: FluxSelectableText(summary.linkHosts.join('\n'))),
                ],
                FluxListRow(subtitle: Text(l.metaverse_previewVerification)),
              ]),
          ]),
          const SizedBox(height: 20),
          FluxListGroup(
            color: PageBackgroundScope.contentColor(
              context,
              theme.colorScheme.surfaceContainerLow,
            ),
            children: [
              FluxListRow(
                title: Text(l.metaverse_marketCompatibility),
                subtitle: Text(entry.withdrawn ? '${l.metaverse_updateWithdrawn}\n${entry.reason}' : entry.compatible ? 'API ${entry.apiVersion}${entry.channel == 'preview' ? ' · ${l.metaverse_updatePreview}' : ''}' : l.metaverse_marketRequiresUpdate),
              ),
              FluxListRow(
                title: Text(l.metaverse_pluginSource),
                subtitle: FluxSelectableText(entry.source.url),
              ),
              FluxListRow(
                title: Text(l.metaverse_marketRepository),
                subtitle: Text(entry.repository),
                trailing: AppIcon(AppIcons.openInNew),
                onTap: () => launchExternalLink(context, entry.repository),
              ),
            ],
          ),
          if (entry.localized('changelog', context.l10n.localeName).isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(
              l.metaverse_marketChangelog,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            FluxSelectableText(entry.localized('changelog', context.l10n.localeName)),
          ],
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FluxButton(
            onPressed: _installing || !entry.compatible
                ? null
                : current
                ? () => Navigator.of(context).push(
                    InteractionPageRoute(
                      builder: (_) =>
                          MetaversePluginSettingsPage(pluginId: entry.id),
                    ),
                  )
                : _install,
            icon: _installing
                ? const FluxSpinner(size: 18)
                : AppIcon(
                    current
                        ? AppIcons.settings
                        : AppIcons.download,
                  ),
            child: Text(
              current
                  ? l.metaverse_pluginManage
                  : installed == null
                  ? l.metaverse_marketInstall
                  : l.metaverse_marketUpdate,
            ),
          ),
        ),
      ),
    );
  }
}

final _screenshotProvider = FutureProvider.autoDispose
    .family<Uint8List, String>((ref, url) async {
      final response = await ref
          .read(metaversePluginNetworkProvider)
          .downloadResource(Uri.parse(url), maxBytes: 8 * 1024 * 1024);
      if (response.status != 200) throw StateError('HTTP ${response.status}');
      return response.bytes;
    });

class _MarketScreenshot extends ConsumerWidget {
  const _MarketScreenshot({required this.url});
  final String url;
  @override
  Widget build(BuildContext context, WidgetRef ref) => SizedBox(
    width: 180,
    child: ClipRRect(
      borderRadius: context.shapes.borderRadius(16),
      child: ref
          .watch(_screenshotProvider(url))
          .when(
            data: (bytes) => Image.memory(
              bytes,
              fit: BoxFit.contain,
              cacheWidth: 720,
              errorBuilder: (_, _, _) => ImagePlaceholder(
                onRetry: () => ref.invalidate(_screenshotProvider(url)),
              ),
            ),
            loading: () => const ImagePlaceholder(loading: true),
            error: (_, _) => ImagePlaceholder(
              onRetry: () => ref.invalidate(_screenshotProvider(url)),
            ),
          ),
    ),
  );
}

class MetaverseMarketSourcesPage extends ConsumerStatefulWidget {
  const MetaverseMarketSourcesPage({super.key});
  @override
  ConsumerState<MetaverseMarketSourcesPage> createState() =>
      _MarketSourcesState();
}

class _MarketSourcesState extends ConsumerState<MetaverseMarketSourcesPage> {
  final _input = TextEditingController();
  bool _busy = false;
  String? _inputError;
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await operation();
    } catch (error) {
      if (mounted) {
        ToastService.showError(
          error is SecretStoreException
              ? context.l10n.metaverse_secretStorageUnavailable
              : '$error',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addSource() async {
    if (_busy || _input.text.trim().isEmpty) return;
    try {
      MetaverseMarketSource.fromInput(_input.text);
    } on FormatException {
      setState(() => _inputError = context.l10n.metaverse_marketSourceInvalid);
      return;
    }
    FocusScope.of(context).unfocus();
    await _run(() async {
      await ref.read(metaverseMarketProvider.notifier).addSource(_input.text);
      if (mounted) _input.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final market = ref.watch(metaverseMarketProvider);
    final controller = ref.read(metaverseMarketProvider.notifier);
    final frequency = ref.watch(metaverseUpdatesProvider).value?.frequency ??
        MetaverseUpdateFrequency.daily;
    final l = context.l10n;
    return FluxScaffold(
      appBar: FluxPageBar(title: Text(l.metaverse_marketSources)),
      scrollBody: (topInset) => ListView(
        padding: EdgeInsets.fromLTRB(16, 16 + topInset, 16, 16),
        children: [
          FluxListGroup(children: [FluxListRow(
            leading: AppIcon(AppIcons.update), title: Text(l.metaverse_autoUpdates),
            subtitle: Text(metaverseUpdateFrequencyLabel(context, frequency)),
            trailing: AppIcon(AppIcons.chevronRight),
            onTap: () => Navigator.of(context).push(InteractionPageRoute(builder: (_) => const MetaverseUpdatePage())),
          )]),
          const SizedBox(height: 24),
          Text(
            l.metaverse_marketSourceHint,
            style: FluxTheme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 12),
          FluxInputShell(
            child: FluxTextField(
              controller: _input,
              enabled: !_busy,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              autocorrect: false,
              textAlignVertical: TextAlignVertical.center,
              style: FluxTheme.of(context).textTheme.bodyMedium,
              decoration: FluxInputDecoration(
                isDense: true,
                contentPadding: const EdgeInsets.all(16),
                hintText: 'https://github.com/owner/repo',
                prefixIcon: AppIcon(AppIcons.link),
              ),
              onChanged: (_) => setState(() => _inputError = null),
              onSubmitted: (_) => _addSource(),
            ),
          ),
          if (_inputError != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _inputError!,
                style: TextStyle(color: FluxTheme.of(context).colorScheme.error),
              ),
            ),
          const SizedBox(height: 12),
          FluxButton(
            variant: FluxButtonVariant.tonal,
            onPressed: _busy || _input.text.trim().isEmpty
                ? null
                : _addSource,
            icon: AppIcon(AppIcons.add),
            child: Text(l.metaverse_marketAddSource),
          ),
          if (_busy || market.refreshing) const FluxLinearProgress(minHeight: 4, ),
          const SizedBox(height: 24),
          FluxListGroup(
            color: PageBackgroundScope.contentColor(
              context,
              FluxTheme.of(context).colorScheme.surfaceContainerLow,
            ),
            children: [
              for (final source in market.sources)
                Column(
                  children: [
                    FluxSwitchRow(
                      title: Text(
                        source.displayName,
                        style: FluxTheme.of(context).textTheme.titleSmall,
                      ),
                      subtitle: Text(
                        source.url,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: FluxTheme.of(context).textTheme.bodySmall,
                      ),
                      value: source.enabled,
                      onChanged: _busy
                          ? null
                          : (value) => _run(
                              () => controller.setEnabled(source.id, value),
                            ),
                    ),
                    if (market.errors[source.id] case final error?)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Text(
                          error,
                          style: TextStyle(
                            color: FluxTheme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: FluxButton(
                        variant: FluxButtonVariant.plain,
                        onPressed: _busy
                            ? null
                            : () async {
                                final confirmed = await showAppDialog<bool>(
                                  context: context,
                                  builder: (ctx) => FluxAlertDialog(
                                    title: Text(
                                      ctx.l10n.metaverse_marketSourceRemove,
                                    ),
                                    content: Text(source.url),
                                    actions: [
                                      FluxButton(
                                        variant: FluxButtonVariant.plain,
                                        onPressed: () =>
                                            Navigator.pop(ctx, false),
                                        child: Text(ctx.l10n.common_cancel),
                                      ),
                                      FluxButton(
                                        onPressed: () =>
                                            Navigator.pop(ctx, true),
                                        child: Text(ctx.l10n.common_remove),
                                      ),
                                    ],
                                  ),
                                );
                                if (confirmed == true && mounted) {
                                  await _run(
                                    () => controller.removeSource(source.id),
                                  );
                                }
                              },
                        icon: AppIcon(AppIcons.trash),
                        child: Text(l.common_remove),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ],
      ),
    );
  }
}
