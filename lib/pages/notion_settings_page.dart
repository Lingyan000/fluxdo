import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:common_ui/common_ui.dart'
    show UiShapesContext, showInteractionDialog;
import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../widgets/settings/settings_presentation.dart';
import '../widgets/settings/settings_section_header.dart';
import '../widgets/settings/settings_segment_row.dart';
import '../widgets/settings/settings_tiles.dart';
import '../l10n/s.dart';
import '../providers/cloud_bookmark_providers.dart';
import '../providers/notion_config_provider.dart';
import '../services/notion/notion_bookmark_backend.dart';
import '../services/notion/notion_client.dart';
import '../services/notion/notion_config.dart';
import '../services/notion/notion_sync_service.dart';
import '../services/toast_service.dart';

import '../theme/app_colors.dart';

/// Notion 同步设置页：分步引导 + 配置编辑。
class NotionSettingsPage extends ConsumerStatefulWidget {
  const NotionSettingsPage({super.key});

  @override
  ConsumerState<NotionSettingsPage> createState() => _NotionSettingsPageState();
}

class _NotionSettingsPageState extends ConsumerState<NotionSettingsPage> {
  final _tokenController = TextEditingController();
  final _databaseIdController = TextEditingController();
  bool _obscureToken = true;
  bool _testing = false;
  bool _scanning = false;
  bool _initialized = false;
  bool _editing = false;
  bool? _needsUpgrade; // null = 未检测;true/false = 检测结果
  bool _upgrading = false;
  List<NotionAccessibleObject>? _scannedObjects;

  @override
  void dispose() {
    _tokenController.dispose();
    _databaseIdController.dispose();
    super.dispose();
  }

  void _ensureInitialFromConfig(NotionConfig cfg) {
    // 不再用一次性 _initialized 标记 —— 那会让 username 还在 loading 时
    // 同步进空 cfg 后再也不更新。改为:只要 controller 还是空 + cfg 有值
    // 就同步一次。这样首次 build 拿到的是空 cfg(controller 也空,不冲突),
    // notifier 异步加载完成后 cfg 变为有值,本方法被再次调用时把值灌入。
    // 用户主动清空 controller 想抹掉配置时不会被回填(因为对应 cfg 也会被 clear)。
    if (_tokenController.text.isEmpty &&
        (cfg.integrationToken ?? '').isNotEmpty) {
      _tokenController.text = cfg.integrationToken!;
    }
    if (_databaseIdController.text.isEmpty &&
        (cfg.databaseId ?? '').isNotEmpty) {
      _databaseIdController.text = cfg.databaseId!;
    }
    if (!_initialized && cfg.isComplete) {
      _initialized = true;
      _checkUpgrade(cfg);
    }
  }

  Future<void> _checkUpgrade(NotionConfig cfg) async {
    try {
      final svc = NotionSyncService(config: cfg);
      final ok = await svc.isDatabaseUpToDate();
      if (!mounted) return;
      setState(() => _needsUpgrade = !ok);
    } catch (_) {
      // 检测失败就当不需要升级,不打扰用户
      if (mounted) setState(() => _needsUpgrade = false);
    }
  }

  Future<void> _doUpgrade(NotionConfig cfg) async {
    setState(() => _upgrading = true);
    try {
      final svc = NotionSyncService(config: cfg);
      await svc.upgradeDatabase();
      NotionBookmarkBackend.clearSchemaCache(cfg.databaseId);
      if (!mounted) return;
      setState(() => _needsUpgrade = false);
      ToastService.showSuccess(S.current.notion_upgradeSucceed);
    } on NotionApiException catch (e) {
      ToastService.showError(S.current.notion_upgradeFailed(e.message));
    } catch (e) {
      ToastService.showError(S.current.notion_upgradeFailed(e.toString()));
    } finally {
      if (mounted) setState(() => _upgrading = false);
    }
  }

  Future<void> _saveAndTest() async {
    final token = _tokenController.text.trim();
    final rawDb = _databaseIdController.text.trim();
    final dbId = extractNotionIdFromInput(rawDb) ?? rawDb;
    if (token.isEmpty || dbId.isEmpty) {
      ToastService.showError(S.current.notion_fillTokenAndDb);
      return;
    }
    _databaseIdController.text = dbId;
    setState(() => _testing = true);
    try {
      final svc = NotionSyncService(
        config: NotionConfig(integrationToken: token, databaseId: dbId),
      );
      final title = await svc.testConnection();
      // 自动为老库增量补齐书签字段（失败不阻塞绑定）
      try {
        await svc.upgradeDatabase();
      } catch (_) {}
      NotionBookmarkBackend.clearSchemaCache(dbId);
      await ref
          .read(notionConfigProvider.notifier)
          .update(
            ref
                .read(notionConfigProvider)
                .copyWith(integrationToken: token, databaseId: dbId),
          );
      if (!mounted) return;
      setState(() => _needsUpgrade = false);
      ToastService.showSuccess(S.current.notion_testOk(title));
    } on NotionApiException catch (e) {
      ToastService.showError(S.current.notion_testFailed(e.message));
    } catch (e) {
      ToastService.showError(S.current.notion_testFailed(e.toString()));
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _detectTokenFromClipboard() async {
    final data = await Clipboard.getData('text/plain');
    final text = data?.text?.trim() ?? '';
    final match = RegExp(r'(?:ntn_|secret_)[A-Za-z0-9_-]{16,}')
        .firstMatch(text);
    if (match == null) {
      ToastService.showError(S.current.cloudBookmark_clipboardNoToken);
      return;
    }
    _tokenController.text = match.group(0)!;
    if (mounted) {
      await _scanAccessibleResources();
    }
  }

  Future<void> _scanAccessibleResources() async {
    final token = _tokenController.text.trim();
    if (token.isEmpty) {
      ToastService.showError(S.current.notion_tokenRequired);
      return;
    }
    setState(() {
      _scanning = true;
      _scannedObjects = null;
    });
    try {
      final client = NotionClient(token);
      final found = await client.searchAccessibleObjects();
      if (!mounted) return;
      setState(() => _scannedObjects = found);
      if (found.isEmpty) {
        ToastService.showInfo(S.current.cloudBookmark_scanEmpty);
      }
    } on NotionApiException catch (e) {
      ToastService.showError(S.current.notion_testFailed(e.message));
    } catch (e) {
      ToastService.showError(S.current.notion_testFailed(e.toString()));
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _bindDatabaseDirectly(String dbId) async {
    _databaseIdController.text = dbId;
    await _saveAndTest();
    if (mounted && ref.read(notionConfigProvider).isComplete) {
      setState(() => _editing = false);
    }
  }

  Future<void> _createDatabaseInParentPage(String parentPageId) async {
    final token = _tokenController.text.trim();
    if (token.isEmpty) {
      ToastService.showError(S.current.notion_tokenRequired);
      return;
    }
    setState(() => _testing = true);
    try {
      final client = NotionClient(token);
      final created = await client.createDatabaseForExport(
        parentPageId: parentPageId,
        title: 'FluxDO 书签',
      );
      final dbId = created['id'] as String?;
      if (dbId == null) throw NotionApiException('No id in response');
      _databaseIdController.text = dbId;
      if (!mounted) return;
      ToastService.showSuccess(S.current.notion_databaseCreated);
      await _saveAndTest();
      if (mounted && ref.read(notionConfigProvider).isComplete) {
        setState(() => _editing = false);
      }
    } on NotionApiException catch (e) {
      ToastService.showError(S.current.notion_dbCreateFailed(e.message));
    } catch (e) {
      ToastService.showError(S.current.notion_dbCreateFailed(e.toString()));
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _disconnect() async {
    NotionBookmarkBackend.clearSchemaCache();
    await ref.read(notionConfigProvider.notifier).clear();
    if (!mounted) return;
    _tokenController.clear();
    _databaseIdController.clear();
    ToastService.show(S.current.notion_disconnected);
  }

  Future<void> _openIntegrationsPage() async {
    final uri = Uri.parse('https://www.notion.so/my-integrations');
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _createTemplateDatabase() async {
    final token = _tokenController.text.trim();
    if (token.isEmpty) {
      ToastService.showError(S.current.notion_tokenRequired);
      return;
    }
    final rawParent = await _askParentPageId();
    if (rawParent == null || rawParent.isEmpty) return;
    final parentId = extractNotionIdFromInput(rawParent) ?? rawParent;
    await _createDatabaseInParentPage(parentId);
  }

  Future<String?> _askParentPageId() async {
    final controller = TextEditingController();
    final result = await showInteractionDialog<String>(
      context: context,
      builder: (ctx) => FluxAlertDialog(
        scrollable: true,
        title: Text(S.current.notion_pickParentPage),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              S.current.notion_pickParentPageHint,
              style: FluxTheme.of(ctx).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            FluxTextField(
              controller: controller,
              autofocus: true,
              decoration: const FluxInputDecoration(
                labelText: 'Parent Page ID',
                hintText: 'xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx',
              ),
            ),
          ],
        ),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(ctx),
            child: Text(S.current.common_cancel),
          ),
          FluxButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: Text(S.current.common_confirm),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final cfg = ref.watch(notionConfigProvider);
    _ensureInitialFromConfig(cfg);
    // 已完整配置且没有点"编辑"时,把步骤折叠成一行徽标。
    final showSteps = !cfg.isComplete || _editing;
    final inset = SettingsPresentation.pageInsetOf(context);
    final gap = SettingsPresentation.groupGapOf(context);

    return SettingsScaffold(
      title: context.l10n.notion_title,
      actions: [
        if (cfg.isComplete)
          FluxButton(
            variant: FluxButtonVariant.plain,
            icon: AppIcon(AppIcons.linkOff, size: 16),
            onPressed: _testing ? null : _disconnect,
            child: Text(context.l10n.notion_disconnect),
          ),
      ],
      scrollBody: (topInset) => ListView(
        padding: EdgeInsets.fromLTRB(inset, topInset + 12, inset, 32),
        children: [
          if (cfg.isComplete && _needsUpgrade == true) ...[
            _UpgradeBanner(
              upgrading: _upgrading,
              onUpgrade: () => _doUpgrade(cfg),
            ),
            const SizedBox(height: 16),
          ],

          if (!showSteps) ...[
            _ConfiguredBanner(onEdit: () => setState(() => _editing = true)),
            const SizedBox(height: 12),
            FluxButton(
              onPressed: _testing
                  ? null
                  : () async {
                      setState(() => _testing = true);
                      try {
                        final report = await ref
                            .read(cloudBookmarksProvider.notifier)
                            .syncAllWithNotion();
                        if (mounted) {
                          ToastService.showSuccess(
                            S.current.bookmarkSync_notionSyncSuccess(
                              report.pulled,
                              report.pushed,
                              report.totalActive,
                            ),
                          );
                        }
                      } catch (e) {
                        if (mounted) {
                          ToastService.showError(
                            S.current.notion_syncFailed(
                              formatBookmarkErrorMessage(e),
                            ),
                          );
                        }
                      } finally {
                        if (mounted) setState(() => _testing = false);
                      }
                    },
              icon: _testing
                  ? const FluxSpinner(size: 16)
                  : AppIcon(AppIcons.sync, size: 18),
              child: Text(context.l10n.bookmarkSync_syncWithLocal),
            ),
            const SizedBox(height: 6),
            SettingsSectionNote(context.l10n.cloudBookmark_readyToMigrateDesc),
          ] else ...[
            SettingsSectionNote(context.l10n.notion_subtitle),
            SizedBox(height: gap),
            // 令牌安全提示放在令牌输入框下方。
            _StepCard(
              index: 1,
              title: context.l10n.notion_step1Title,
              body: context.l10n.notion_step1Body,
              done:
                  cfg.integrationToken != null &&
                  cfg.integrationToken!.isNotEmpty,
              children: [
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FluxButton(
                      variant: FluxButtonVariant.outlined,
                      icon: AppIcon(AppIcons.openInNew, size: 16),
                      onPressed: _openIntegrationsPage,
                      style: FluxButtonStyle.fixed(
                        density: FluxDensity.compact,
                      ),
                      child: Text(context.l10n.notion_openIntegrationsPage),
                    ),
                    FluxButton(
                      variant: FluxButtonVariant.tonal,
                      icon: AppIcon(AppIcons.clipboardGo, size: 16),
                      onPressed: (_testing || _scanning)
                          ? null
                          : _detectTokenFromClipboard,
                      style: FluxButtonStyle.fixed(
                        density: FluxDensity.compact,
                      ),
                      child: Text(
                        context.l10n.cloudBookmark_pasteFromClipboard,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                FluxTextField(
                  controller: _tokenController,
                  obscureText: _obscureToken,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: FluxInputDecoration(
                    labelText: context.l10n.notion_tokenSection,
                    hintText: 'ntn_ / secret_xxxxxxxxxxxxxxxx',
                    suffixIcon: FluxIconButton(
                      icon: AppIcon(
                        _obscureToken
                            ? AppIcons.visibilityOff
                            : AppIcons.preview,
                        size: 18,
                      ),
                      onPressed: () =>
                          setState(() => _obscureToken = !_obscureToken),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SettingsSectionNote(context.l10n.notion_tokenSecurityNote),
            SizedBox(height: gap),

            // 自动扫描选库或选父页建库，也支持粘贴完整 URL。
            _StepCard(
              index: 2,
              title: context.l10n.notion_step2Title,
              body: context.l10n.notion_step2Body,
              done: cfg.databaseId != null && cfg.databaseId!.isNotEmpty,
              children: [
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FluxButton(
                      variant: FluxButtonVariant.tonal,
                      icon: _scanning
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: FluxCircularProgress(
                                size: 36,
                                strokeWidth: 2,
                              ),
                            )
                          : AppIcon(AppIcons.magnifier, size: 16),
                      onPressed: (_testing || _scanning)
                          ? null
                          : _scanAccessibleResources,
                      style: FluxButtonStyle.fixed(
                        density: FluxDensity.compact,
                      ),
                      child: Text(context.l10n.cloudBookmark_scanResources),
                    ),
                    FluxButton(
                      variant: FluxButtonVariant.outlined,
                      icon: AppIcon(AppIcons.assistant, size: 16),
                      onPressed: _testing ? null : _createTemplateDatabase,
                      style: FluxButtonStyle.fixed(
                        density: FluxDensity.compact,
                      ),
                      child: Text(context.l10n.notion_createTemplateDb),
                    ),
                  ],
                ),
                if (_scannedObjects != null && _scannedObjects!.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  ..._buildScannedPickers(theme, _scannedObjects!),
                ],
                const SizedBox(height: 12),
                FluxTextField(
                  controller: _databaseIdController,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: FluxInputDecoration(
                    labelText: context.l10n.notion_databaseSection,
                    hintText: context.l10n.cloudBookmark_pasteUrlOrId,
                    suffixIcon: FluxIconButton(
                      label: context.l10n.common_paste,
                      icon: AppIcon(AppIcons.clipboard, size: 18),
                      onPressed: () async {
                        final data = await Clipboard.getData('text/plain');
                        final text = data?.text?.trim();
                        if (text != null && text.isNotEmpty) {
                          _databaseIdController.text =
                              extractNotionIdFromInput(text) ?? text;
                        }
                      },
                    ),
                  ),
                ),
              ],
            ),
            SizedBox(height: gap),

            _StepCard(
              index: 3,
              title: context.l10n.notion_step3Title,
              body: context.l10n.notion_step3Body,
              done: cfg.isComplete && !_editing,
              children: [
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FluxButton(
                    icon: _testing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: FluxCircularProgress(
                              size: 36,
                              strokeWidth: 2,
                              color: FluxSwatches.white,
                            ),
                          )
                        : AppIcon(AppIcons.checkCircle, size: 18),
                    onPressed: _testing
                        ? null
                        : () async {
                            await _saveAndTest();
                            if (mounted &&
                                ref.read(notionConfigProvider).isComplete) {
                              setState(() => _editing = false);
                            }
                          },
                    style: FluxButtonStyle.fixed(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    child: Text(context.l10n.notion_saveAndTest),
                  ),
                ),
              ],
            ),
          ],

          if (cfg.isComplete) ...[
            SizedBox(height: gap),
            SettingsSectionHeader(title: context.l10n.notion_syncOptions),
            const SizedBox(height: 8),
            FluxListGroup(
              children: [
                SettingsSwitchTile(
                  title: context.l10n.cloudBookmark_followOfficialBookmark,
                  description:
                      context.l10n.cloudBookmark_followOfficialBookmarkDesc,
                  value: cfg.autoSyncOnBookmark,
                  onChanged: (v) {
                    ref
                        .read(notionConfigProvider.notifier)
                        .update(cfg.copyWith(autoSyncOnBookmark: v));
                  },
                ),
                SettingsSwitchTile(
                  title: context.l10n.cloudBookmark_syncContentOnBookmark,
                  description:
                      context.l10n.cloudBookmark_syncContentOnBookmarkDesc,
                  value: cfg.syncContentOnBookmark,
                  onChanged: (v) {
                    ref
                        .read(notionConfigProvider.notifier)
                        .update(cfg.copyWith(syncContentOnBookmark: v));
                  },
                ),
                SettingsSegmentRow(
                  label: context.l10n.notion_syncScope,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: FluxSegmentedControl<NotionSyncScope>(
                    items: [
                      FluxSegment(
                        value: NotionSyncScope.firstPostOnly,
                        label: context.l10n.export_firstPostOnly,
                      ),
                      FluxSegment(
                        value: NotionSyncScope.allPosts,
                        label: context.l10n.common_all,
                      ),
                    ],
                    selected: cfg.syncScope,
                    onSelected: (scope) => ref
                        .read(notionConfigProvider.notifier)
                        .update(cfg.copyWith(syncScope: scope)),
                  ),
                ),
              ],
            ),
          ],

          if (!showSteps) ...[
            SizedBox(height: gap),
            SettingsSectionNote(context.l10n.notion_tokenSecurityNote),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildScannedPickers(
    FluxThemeData theme,
    List<NotionAccessibleObject> objects,
  ) {
    final databases = objects.where((o) => o.isDatabase).toList();
    final pages = objects.where((o) => o.isPage).toList();
    return [
      if (databases.isNotEmpty) ...[
        Text(
          context.l10n.cloudBookmark_selectExistingDb,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final db in databases)
              FluxActionChip(
                avatar: AppIcon(
                  db.hasBookmarkSchema
                      ? AppIcons.checkCircle
                      : AppIcons.database,
                  size: 16,
                ),
                label: Text(db.title),
                onPressed: _testing ? null : () => _bindDatabaseDirectly(db.id),
              ),
          ],
        ),
        const SizedBox(height: 10),
      ],
      if (pages.isNotEmpty) ...[
        Text(
          context.l10n.cloudBookmark_selectParentPage,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final page in pages.take(12))
              FluxActionChip(
                avatar: AppIcon(AppIcons.plusCircle, size: 16),
                label: Text(page.title),
                onPressed: _testing
                    ? null
                    : () => _createDatabaseInParentPage(page.id),
              ),
          ],
        ),
      ],
    ];
  }
}

/// Database 缺少新版字段时显示的升级 banner。
class _UpgradeBanner extends StatelessWidget {
  const _UpgradeBanner({required this.upgrading, required this.onUpgrade});

  final bool upgrading;
  final VoidCallback onUpgrade;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final accent = context.appColors.amber.shade700;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: accent.withValues(alpha: 0.12),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(14),
          side: BorderSide(color: accent.withValues(alpha: 0.45)),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              AppIcon(AppIcons.update, color: accent, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  context.l10n.notion_upgradeAvailable,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: accent,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            context.l10n.notion_upgradeMessage,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.85),
              height: 1.5,
            ),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: FluxButton(
              icon: upgrading
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: FluxCircularProgress(
                        size: 36,
                        strokeWidth: 2,
                        color: FluxSwatches.white,
                      ),
                    )
                  : AppIcon(AppIcons.lightning, size: 16),
              onPressed: upgrading ? null : onUpgrade,
              style: FluxButtonStyle.fixed(
                backgroundColor: accent,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
              ),
              child: Text(context.l10n.notion_upgradeAction),
            ),
          ),
        ],
      ),
    );
  }
}

/// 已配置完成状态下显示的紧凑徽标,替代 3 张步骤卡。
/// 点"修改"可重新展开编辑。
class _ConfiguredBanner extends StatelessWidget {
  const _ConfiguredBanner({required this.onEdit});

  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: ShapeDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(14),
          side: BorderSide(
            color: theme.colorScheme.primary.withValues(alpha: 0.35),
          ),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: ShapeDecoration(
              color: theme.colorScheme.primary,
              shape: context.shapes.circle(),
            ),
            alignment: Alignment.center,
            child: AppIcon(
              AppIcons.check,
              size: 18,
              color: theme.colorScheme.onPrimary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              context.l10n.notion_configured,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          FluxButton(
            variant: FluxButtonVariant.plain,
            icon: AppIcon(AppIcons.compose, size: 16),
            onPressed: onEdit,
            child: Text(context.l10n.notion_editConfig),
          ),
        ],
      ),
    );
  }
}

/// 步骤卡片。step done 时左上角圆圈显示 ✓。
class _StepCard extends StatelessWidget {
  const _StepCard({
    required this.index,
    required this.title,
    required this.body,
    required this.done,
    required this.children,
  });

  final int index;
  final String title;
  final String body;
  final bool done;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
      decoration: ShapeDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(14),
          side: BorderSide(
            color: done
                ? theme.colorScheme.primary.withValues(alpha: 0.4)
                : theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
            width: done ? 1.2 : 1,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 24,
                height: 24,
                decoration: ShapeDecoration(
                  color: done
                      ? theme.colorScheme.primary
                      : theme.colorScheme.surfaceContainerHighest,
                  shape: context.shapes.circle(),
                ),
                alignment: Alignment.center,
                child: done
                    ? AppIcon(
                        AppIcons.check,
                        size: 16,
                        color: theme.colorScheme.onPrimary,
                      )
                    : Text(
                        '$index',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            body,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              height: 1.6,
            ),
          ),
          ...children,
        ],
      ),
    );
  }
}
