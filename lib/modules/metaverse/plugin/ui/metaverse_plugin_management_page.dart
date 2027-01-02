import '../../core/metaverse_link_rule.dart';
import '../../metaverse_registry.dart';
import '../../metaverse_link_router.dart';
import 'metaverse_plugin_page.dart';
import 'metaverse_plugin_status.dart';
import 'metaverse_card_layout_page.dart';
import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../l10n/s.dart';
import '../../../../pages/app_logs_page.dart';
import '../../../../services/log/log_writer.dart';
import '../../../../services/storage/secret_store.dart';
import '../../../../services/toast_service.dart';
import '../../../../utils/dialog_utils.dart';
import '../../developer/metaverse_developer_page.dart';
import '../../market/metaverse_update_page.dart';
import '../../market/metaverse_update_provider.dart';
import '../../market/metaverse_market_provider.dart';
import '../providers/metaverse_plugin_providers.dart';
import 'metaverse_plugin_dialogs.dart';
import 'metaverse_restore_page.dart';
import 'metaverse_plugin_tile.dart';
import 'metaverse_permission_list.dart';
import '../metaverse_plugin_permission.dart';
import '../../../../utils/time_utils.dart';
import '../metaverse_plugin_store.dart';
import '../metaverse_approval_change.dart';
import '../../../../widgets/common/app_bottom_sheet.dart';

Widget _emptyPlugins(BuildContext context, double topInset) => Padding(
  padding: EdgeInsets.only(top: topInset),
  child: FluxEmptyState(
    icon: AppEmptyIcon(AppIcons.plugin),
    title: context.l10n.metaverse_marketEmpty,
  ),
);

class MetaversePluginManagementPage extends ConsumerWidget {
  const MetaversePluginManagementPage({super.key});

  Future<void> _resetLinkDefaults(BuildContext context, WidgetRef ref) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => FluxAlertDialog(
        title: Text(dialogContext.l10n.metaverse_resetLinkDefaults),
        content: Text(dialogContext.l10n.metaverse_resetLinkDefaultsConfirm),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(dialogContext.l10n.common_cancel),
          ),
          FluxButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(dialogContext.l10n.common_reset),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await ref.read(metaverseLinkDefaultsProvider.notifier).clearAll();
      if (context.mounted) {
        ToastService.showSuccess(context.l10n.metaverse_linkDefaultsReset);
      }
    } catch (_) {
      if (context.mounted) {
        ToastService.showError(context.l10n.metaverse_linkDefaultsResetFailed);
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final installed = ref.watch(metaversePluginsProvider);
    final pendingRestore = ref.watch(metaversePendingRestoreProvider).value ?? const [];
    final reports = ref.watch(metaverseUpdatesProvider).value?.reports ?? const {};
    final hasLinkDefaults = ref.watch(metaverseLinkDefaultsProvider).isNotEmpty;
    void resetLinkDefaults() => _resetLinkDefaults(context, ref);
    return FluxScaffold(
      appBar: FluxPageBar(
        title: Text(context.l10n.metaverse_pluginManage),
        actions: [
          if (pendingRestore.isNotEmpty) FluxButton(
            variant: FluxButtonVariant.plain,
            icon: AppIcon(AppIcons.history), child: Text(context.l10n.metaverse_restorePlugins),
            onPressed: () => Navigator.of(context).push(InteractionPageRoute(builder: (_) => const MetaverseRestorePage())),
          ),
          FluxMenuButton<VoidCallback>(
            onSelected: (action) => action(),
            itemBuilder: (context) => [
              FluxMenuItem(value: () => Navigator.of(context).push(InteractionPageRoute(builder: (_) => const MetaverseCardLayoutPage())),
                child: Text(context.l10n.metaverse_arrangeCards)),
              FluxMenuItem(value: () => Navigator.of(context).push(InteractionPageRoute(builder: (_) => const MetaverseUpdatePage())),
                child: Text(context.l10n.metaverse_autoUpdates)),
              if (hasLinkDefaults)
                FluxMenuItem(
                  value: resetLinkDefaults,
                  child: Text(context.l10n.metaverse_resetLinkDefaults),
                ),
              FluxMenuItem(
                value: () => Navigator.of(context).push(
                  InteractionPageRoute(
                    builder: (_) => const MetaverseDeveloperPage(),
                  ),
                ),
                child: Text(context.l10n.metaverse_developerCenter),
              ),
            ],
          ),
        ],
      ),
      scrollBody: (topInset) => installed.isEmpty
          ? _emptyPlugins(context, topInset)
          : ListView.builder(
              padding: EdgeInsets.fromLTRB(16, 16 + topInset, 16, 16),
              itemCount: installed.length,
              itemBuilder: (context, index) {
                final plugin = installed[index];
                return FluxListItem(
                  index: index,
                  count: installed.length,
                  gap: FluxListGroup.defaultGap,
                  color: PageBackgroundScope.contentColor(
                    context,
                    FluxTheme.of(context).colorScheme.surfaceContainerLow,
                  ),
                  child: MetaversePluginTile(
                    name: plugin.manifest.localizedName(context.l10n.localeName),
                    iconAsset: plugin.shellIcons.resolve(plugin.manifest.icon),
                    metadata: '${plugin.manifest.author} · ${plugin.manifest.version}',
                    status: MetaversePluginStatus(plugin: plugin, report: reports[plugin.id]),
                    trailing: AppIcon(AppIcons.chevronRight),
                    onTap: () => Navigator.of(context).push(
                      InteractionPageRoute(
                        builder: (_) =>
                            MetaversePluginSettingsPage(pluginId: plugin.id),
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }
}

class MetaversePluginSettingsPage extends ConsumerStatefulWidget {
  const MetaversePluginSettingsPage({super.key, required this.pluginId});
  final String pluginId;

  @override
  ConsumerState<MetaversePluginSettingsPage> createState() =>
      _PluginSettingsState();
}

class _PluginSettingsState extends ConsumerState<MetaversePluginSettingsPage> {
  bool _busy = false;
  late Future<int> _size;

  @override
  void initState() {
    super.initState();
    _size = ref.read(metaversePluginStoreProvider).localBytes(widget.pluginId);
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) {
        setState(() {
          _size = ref
              .read(metaversePluginStoreProvider)
              .localBytes(widget.pluginId);
        });
      }
    } catch (error) {
      LogWriter.instance.write({
        'type': 'plugin',
        'event': 'plugin_settings_action_failed',
        'level': 'error',
        'message': '插件管理操作失败',
        'pluginId': widget.pluginId,
        'errorType': error.runtimeType.toString(),
        if (error is SecretStoreException) ...{
          'secretOperation': error.operation,
          'causeType': error.cause.runtimeType.toString(),
        },
      }, inheritPluginContext: false);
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

  Future<void> _reset(String name) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => FluxAlertDialog(
        title: Text(dialogContext.l10n.metaverse_resetPluginData),
        content: Text(
          dialogContext.l10n.metaverse_resetPluginDataConfirm(name),
        ),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(dialogContext.l10n.common_cancel),
          ),
          FluxButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(dialogContext.l10n.common_confirm),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _run(
        () => ref
            .read(metaversePluginsProvider.notifier)
            .resetData(widget.pluginId),
      );
    }
  }

  Future<void> _preference(InstalledMetaversePlugin plugin, String key, Object value) => _run(() async {
    final current = ref.read(metaversePluginsProvider.notifier).byId(plugin.id);
    if (!identical(current, plugin)) return;
    await ref.read(metaversePluginStoreProvider).setPreference(plugin.manifest, key, value);
    ref.read(metaversePluginHostsProvider).notifyConfiguration('preferences.changed', pluginId: plugin.id);
  });

  @override
  Widget build(BuildContext context) {
    final installed = ref.watch(metaversePluginsProvider);
    final matches = installed.where((plugin) => plugin.id == widget.pluginId);
    final plugin = matches.firstOrNull;
    final driver = plugin != null && (plugin.manifest.tasks.isNotEmpty || plugin.manifest.capabilities.notifications)
        ? ref.watch(metaverseTaskDriverProvider) : null;
    final layout = plugin == null ? null : ref.watch(metaverseCardLayoutProvider);
    final updateStatus = plugin == null
        ? null
        : ref.watch(metaverseUpdatesProvider).value?.reports[plugin.id]?['status'];
    final store = ref.read(metaversePluginStoreProvider);
    final preferences = plugin != null && plugin.manifest.preferences.isNotEmpty
        ? store.preferences(plugin.manifest)
        : null;
    final releaseStatus = plugin == null ? null : store.releaseStatus(plugin.id);
    final l = context.l10n;
    return FluxScaffold(
      appBar: FluxPageBar(
        title: Text(plugin?.manifest.localizedName(context.l10n.localeName) ?? l.metaverse_pluginManage),
      ),
      scrollBody: (topInset) => plugin == null
          ? _emptyPlugins(context, topInset)
          : ListView(
              padding: EdgeInsets.fromLTRB(16, 16 + topInset, 16, 16),
              children: [
                Text(
                  plugin.manifest.localizedDescription(context.l10n.localeName),
                  style: FluxTheme.of(context).textTheme.bodyLarge,
                ),
                if (preferences != null) FutureBuilder<Map<String, Object?>>(
                  future: preferences,
                  builder: (context, snapshot) {
                    final values = snapshot.data;
                    if (values == null) return const SizedBox.shrink();
                    return Padding(padding: const EdgeInsets.only(top: 16), child: FluxListGroup(children: [
                      for (final field in plugin.manifest.preferences)
                        if (field.type == 'toggle') FluxSwitchRow(title: Text(plugin.manifest.text('preferences.${field.key}.title', field.title, context.l10n.localeName)), value: values[field.key] as bool,
                          onChanged: _busy ? null : (value) => _preference(plugin, field.key, value))
                        else FluxListRow(title: Text(plugin.manifest.text('preferences.${field.key}.title', field.title, context.l10n.localeName)), subtitle: Text(plugin.manifest.text('preferences.${field.key}.options.${values[field.key]}', field.options[values[field.key]] ?? '${values[field.key]}', context.l10n.localeName)),
                          trailing: AppIcon(AppIcons.chevronRight), onTap: _busy ? null : () async {
                            final Object? value;
                            if (field.type == 'choice') {
                              value = await AppBottomSheet.show<String>(context: context, title: plugin.manifest.text('preferences.${field.key}.title', field.title, context.l10n.localeName), builder: (ctx) => SingleChildScrollView(
                                child: FluxListGroup(children: [for (final option in field.options.entries)
                                  FluxListRow(title: Text(plugin.manifest.text('preferences.${field.key}.options.${option.key}', option.value, context.l10n.localeName)), selected: values[field.key] == option.key,
                                    onTap: () => Navigator.pop(ctx, option.key))])));
                            } else {
                              value = await showAppDialog<String>(context: context, builder: (_) => _PreferenceInput(title: plugin.manifest.text('preferences.${field.key}.title', field.title, context.l10n.localeName), value: values[field.key] as String));
                            }
                            if (value != null && mounted) await _preference(plugin, field.key, value);
                          }),
                    ]));
                  }),
                const SizedBox(height: 16),
                FutureBuilder<Map<String, dynamic>>(
                  future: releaseStatus,
                  builder: (context, snapshot) => Column(children: [
                    if (snapshot.data?['reason'] == 'rollback') Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(l.metaverse_rolledBack)),
                    if (snapshot.data?['previous'] != null) FluxListRow(
                      leading: AppIcon(AppIcons.history), title: Text(l.metaverse_rollback),
                      onTap: _busy ? null : () async {
                        final confirmed = await showAppDialog<bool>(context: context, builder: (ctx) => FluxAlertDialog(
                          title: Text(l.metaverse_rollback), content: Text(l.metaverse_rollbackNote), actions: [
                            FluxButton(variant: FluxButtonVariant.plain, onPressed: () => Navigator.pop(ctx, false), child: Text(l.common_cancel)),
                            FluxButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l.common_confirm)),
                          ]));
                        if (confirmed != true || !mounted) return;
                        final previous = await ref.read(metaversePluginStoreProvider).previousRelease(plugin);
                        if (previous == null || !context.mounted) return;
                        Map<MetaversePluginPermission, bool> choices = {};
                        if (!previous.manifest.canUpdateWithoutApproval(plugin.manifest) || previous.publisherKey != plugin.publisherKey) {
                          final selected = await showMetaversePluginInstallSheet(context, previous.manifest,
                            isUpdate: true, previous: plugin, confirmLabel: l.metaverse_rollback,
                            restoredRelease: previous, notice: l.metaverse_rollbackNote,
                            initialBlocked: {...previous.blockedPermissions, ...plugin.blockedPermissions,
                              ...previous.manifest.declaredPermissions.where((p) => p.manageable)});
                          if (selected == null || !mounted) return;
                          choices = selected;
                        }
                        await _run(() => ref.read(metaversePluginsProvider.notifier).rollback(plugin.id,
                          expected: plugin.manifest, reviewed: true, choices: choices));
                      }),
                  ]),
                ),
                FluxListGroup(
                  color: PageBackgroundScope.contentColor(
                    context,
                    FluxTheme.of(context).colorScheme.surfaceContainerLow,
                  ),
                  children: [
                    FluxSwitchRow(
                      title: Text(l.common_enable),
                      value: plugin.enabled,
                      onChanged: _busy
                          ? null
                          : (value) => _run(
                              () => ref
                                  .read(metaversePluginsProvider.notifier)
                                  .setEnabled(plugin.id, enabled: value),
                            ),
                    ),
                    if (plugin.suspendedReason != null)
                      SizedBox(
                        width: double.infinity,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          child: MetaversePluginStatus(plugin: plugin),
                        ),
                      ),
                    if (plugin.enabled && plugin.suspendedReason == null && plugin.manifest.pages.isNotEmpty)
                      FluxListRow(leading: AppIcon(AppIcons.openInNew), title: Text(l.metaverse_openPlugin),
                        trailing: AppIcon(AppIcons.chevronRight), onTap: () => MetaversePluginPage.open(context, plugin.id,
                          plugin.manifest.cardPage ?? plugin.manifest.pages.first.id)),
                    FluxSwitchRow(title: Text(l.metaverse_showCard),
                      value: layout?.where((item) => item.id == plugin.id).firstOrNull?.visible ?? true,
                      onChanged: _busy ? null : (value) => _run(() => ref.read(metaverseCardLayoutProvider.notifier).setVisible(plugin.id, value))),
                    FluxListRow(
                      title: Text(
                        l.metaverse_pluginAuthor(
                          plugin.manifest.author,
                          plugin.manifest.version,
                        ),
                      ),
                    ),
                    FluxListRow(
                      title: Text(l.metaverse_pluginSource),
                      subtitle: FluxSelectableText(plugin.source),
                    ),
                    if (plugin.publisherKey != null) FluxListRow(title: Text(l.metaverse_publisherKey), subtitle: FluxSelectableText(plugin.publisherKey!)),
                    Consumer(builder: (context, ref, _) {
                      final updates = ref.watch(metaverseUpdatesProvider).value;
                      final supported = ref.watch(metaverseMarketProvider).sources.any((s) => s.enabled && s.id == plugin.source);
                      return FluxSwitchRow(title: Text(l.metaverse_updateParticipation),
                        subtitle: !supported ? Text(l.metaverse_updateNoSource) : null,
                        value: supported && (updates?.allows(plugin) ?? true),
                        onChanged: _busy || !supported || updates == null ? null : (value) => _run(() =>
                          ref.read(metaverseUpdatesProvider.notifier).setAllowed(plugin, value)));
                    }),
                    if (updateStatus case final String status)
                      if (status == 'ready' || status == 'review' || status == 'failed') FluxListRow(
                        title: Text(l.metaverse_updateView),
                        subtitle: Text(status == 'ready' ? l.metaverse_updateReady : status == 'review' ? l.metaverse_updateReview : l.metaverse_updateFailed),
                        trailing: AppIcon(AppIcons.chevronRight),
                        onTap: () => Navigator.of(context).push(InteractionPageRoute(builder: (_) => const MetaverseUpdatePage())),
                      ),
                    FluxListRow(
                      leading: AppIcon(AppIcons.shield),
                      title: Text(l.metaverse_permissionSettings),
                      trailing: AppIcon(AppIcons.chevronRight),
                      onTap: () => Navigator.of(context).push(InteractionPageRoute(
                        builder: (_) => MetaversePluginPermissionsPage(pluginId: plugin.id),
                      )),
                    ),
                    FluxListRow(
                      leading: AppIcon(AppIcons.receipt),
                      title: Text(l.metaverse_pluginLogs),
                      trailing: AppIcon(AppIcons.chevronRight),
                      onTap: () => Navigator.of(context).push(
                        InteractionPageRoute(
                          builder: (_) => AppLogsPage(
                            pluginId: plugin.id,
                            pluginName: plugin.manifest.localizedName(context.l10n.localeName),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                if (driver != null && driver.account != null && plugin.enabled)
                  ValueListenableBuilder<Map<String, int>>(
                    valueListenable: driver.badges,
                    builder: (context, _, _) {
                      final jobs = driver.control.tasks(driver.account!, plugin.id);
                      if (jobs.isEmpty) return const SizedBox.shrink();
                      return Padding(padding: const EdgeInsets.only(bottom: 24), child: FluxListGroup(children: [
                        for (final job in jobs) FluxListRow(
                          title: Text(plugin.manifest.tasks.where((spec) => spec.id == job['id']).firstOrNull?.title ?? job['id']),
                          subtitle: Text([
                            switch (job['error']) {
                              'forum_auth_required' => l.metaverse_taskAuth,
                              'forum_rate_limited' || 'forum_forbidden' => l.metaverse_taskLimited,
                              final String _ => l.metaverse_taskRetrying,
                              _ => job['background'] == true ? l.metaverse_taskWaiting : l.metaverse_foregroundTasks,
                            },
                            '${l.metaverse_taskLastSuccess}: ${job['lastSuccessAt'] is int ? TimeUtils.formatDetailTime(DateTime.fromMillisecondsSinceEpoch(job['lastSuccessAt'] as int)) : l.metaverse_updateNotChecked}',
                            '${l.metaverse_taskNext}: ${TimeUtils.formatDetailTime(DateTime.fromMillisecondsSinceEpoch(job['nextAt'] as int))}',
                          ].join('\n')),
                          trailing: FluxIconButton(icon: AppIcon(AppIcons.stop), label: l.metaverse_stopTask,
                            onPressed: _busy ? null : () => _run(() => driver.stopTask(plugin.id, job['id']))),
                        ),
                      ]));
                    },
                  ),
                FluxListGroup(
                  color: PageBackgroundScope.contentColor(
                    context,
                    FluxTheme.of(context).colorScheme.surfaceContainerLow,
                  ),
                  children: [
                    FutureBuilder<int>(
                      future: _size,
                      builder: (context, snapshot) => FluxListRow(
                        leading: AppIcon(AppIcons.storage),
                        title: Text(l.metaverse_pluginData),
                        subtitle: snapshot.hasData
                            ? Text(
                                l.metaverse_pluginStorageSize(
                                  '${(snapshot.data! / 1024).toStringAsFixed(1)} KiB',
                                ),
                              )
                            : null,
                      ),
                    ),
                    FluxListRow(
                      leading: AppIcon(AppIcons.reset),
                      title: Text(l.metaverse_resetPluginData),
                      onTap: _busy ? null : () => _reset(plugin.manifest.localizedName(context.l10n.localeName)),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                FluxListGroup(
                  children: [
                    FluxListRow(
                      leading: AppIcon(AppIcons.trash),
                      title: Text(l.common_remove),
                      onTap: _busy
                          ? null
                          : () async {
                              if (await showMetaversePluginRemoveDialog(
                                    context,
                                    plugin.manifest,
                                  ) &&
                                  mounted) {
                                await _run(
                                  () => ref
                                      .read(metaversePluginsProvider.notifier)
                                      .remove(plugin.id),
                                );
                              }
                            },
                    ),
                  ],
                ),
                if (_busy) const FluxLinearProgress(minHeight: 4, ),
              ],
            ),
    );
  }
}

class _PreferenceInput extends StatefulWidget {
  const _PreferenceInput({required this.title, required this.value});
  final String title, value;
  @override
  State<_PreferenceInput> createState() => _PreferenceInputState();
}
class _PreferenceInputState extends State<_PreferenceInput> {
  late final controller = TextEditingController(text: widget.value);
  @override
  void dispose() { controller.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => FluxAlertDialog(title: Text(widget.title),
    scrollable: true,
    content: FluxTextField(controller: controller, maxLength: 512, autofocus: true), actions: [
      FluxButton(variant: FluxButtonVariant.plain, onPressed: () => Navigator.pop(context), child: Text(context.l10n.common_cancel)),
      FluxButton(onPressed: () => Navigator.pop(context, controller.text), child: Text(context.l10n.common_confirm)),
    ]);
}

class MetaversePluginPermissionsPage extends ConsumerStatefulWidget {
  const MetaversePluginPermissionsPage({super.key, required this.pluginId});
  final String pluginId;

  @override
  ConsumerState<MetaversePluginPermissionsPage> createState() => _PluginPermissionsState();
}

class _PluginPermissionsState extends ConsumerState<MetaversePluginPermissionsPage> {
  bool _saving = false;

  Future<void> _change(MetaversePluginPermission permission, bool allowed) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await ref.read(metaversePluginsProvider.notifier).setPermission(widget.pluginId, permission, allowed);
      if (mounted && allowed && permission == MetaversePluginPermission.links) {
        final plugin = ref.read(metaversePluginsProvider.notifier).byId(widget.pluginId);
        final container = ProviderScope.containerOf(context, listen: false);
        if (plugin != null && ref.read(metaverseServicesProvider).any((s) => s.id != plugin.id && s.isEnabled(container) &&
            s.linkRules.any((rule) => plugin.manifest.links.any((own) => MetaverseHostPattern.overlaps(own.host, rule.host))))) {
          ToastService.showInfo(context.l10n.metaverse_linksOverlap);
        }
      }
    } catch (_) {
      if (mounted) ToastService.showError(context.l10n.metaverse_permissionSaveFailed);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final plugin = ref.watch(metaversePluginsProvider).where((p) => p.id == widget.pluginId).firstOrNull;
    return FluxScaffold(
      appBar: FluxPageBar(title: Text(context.l10n.metaverse_permissionSettings)),
      scrollBody: (topInset) => plugin == null
          ? _emptyPlugins(context, topInset)
          : ListView(padding: EdgeInsets.fromLTRB(16, 16 + topInset, 16, 16), children: [
              Text(plugin.manifest.localizedName(context.l10n.localeName), style: FluxTheme.of(context).textTheme.titleMedium),
              const SizedBox(height: 16),
              MetaversePermissionList(manifest: plugin.manifest, blocked: plugin.blockedPermissions,
                busy: _saving, onChanged: _change),
            ]),
    );
  }
}
