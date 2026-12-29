import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:common_ui/common_ui.dart'
    show UiShapesContext, showInteractionDialog;
import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../widgets/settings/settings_connection_button.dart';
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
  final _form = GlobalKey<FormState>();
  final _tokenField = GlobalKey<FormFieldState<String>>();
  final _tokenController = TextEditingController();
  final _databaseIdController = TextEditingController();
  bool _obscureToken = true;
  bool _testing = false;
  bool _scanning = false;
  bool _initialized = false;
  bool _editing = false;
  bool _saved = false;
  Timer? _collapse;
  String? _error;
  bool? _needsUpgrade; // null = 未检测;true/false = 检测结果
  bool _upgrading = false;
  List<NotionAccessibleObject>? _scannedObjects;

  bool get _busy => !_initialized || _testing || _scanning || _upgrading;

  @override
  void dispose() {
    _collapse?.cancel();
    _tokenController.dispose();
    _databaseIdController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _loadConfig();
  }

  Future<void> _loadConfig() async {
    await ref.read(notionConfigProvider.notifier).ensureLoaded();
    if (!mounted) return;
    final cfg = ref.read(notionConfigProvider);
    if (!cfg.isComplete) _fillFromConfig(cfg);
    setState(() => _initialized = true);
    if (cfg.isComplete) _checkUpgrade(cfg);
  }

  // 只在开始编辑时写入一次。清空令牌或数据库地址也属于有效草稿。
  void _fillFromConfig(NotionConfig cfg) {
    _tokenController.text = cfg.integrationToken ?? '';
    _databaseIdController.text = cfg.databaseId ?? '';
    _obscureToken = true;
  }

  bool _validateToken() {
    final field = _tokenField.currentState!;
    if (field.validate()) return true;
    revealSettingsError(field);
    return false;
  }

  String? _validateId(String? value) {
    if (value == null || value.trim().isEmpty) {
      return context.l10n.settings_requiredField;
    }
    return extractNotionIdFromInput(value) == null
        ? context.l10n.notion_invalidId
        : null;
  }

  void _resetFeedback() {
    if (!_saved && _error == null) return;
    _collapse?.cancel();
    setState(() {
      _saved = false;
      _error = null;
    });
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
    if (_busy || _saved || !validateSettingsForm(_form.currentState!)) return;
    final token = _tokenController.text.trim();
    final dbId = extractNotionIdFromInput(_databaseIdController.text)!;
    setState(() {
      _testing = true;
      _editing = true;
      _error = null;
    });
    try {
      final svc = NotionSyncService(
        config: NotionConfig(integrationToken: token, databaseId: dbId),
      );
      final title = await svc.testConnection();
      if (!mounted) return;
      // 自动为老库增量补齐书签字段（失败不阻塞绑定）。
      try {
        await svc.upgradeDatabase();
      } catch (_) {}
      if (!mounted) return;
      NotionBookmarkBackend.clearSchemaCache(dbId);
      final next = ref
          .read(notionConfigProvider)
          .copyWith(integrationToken: token, databaseId: dbId);
      final saved = await ref.read(notionConfigProvider.notifier).update(next);
      if (!mounted) return;
      if (!saved) {
        _error = context.l10n.settings_saveFailed;
        return;
      }
      _databaseIdController.text = dbId;
      _needsUpgrade = false;
      _saved = true;
      ToastService.showSuccess(S.current.notion_testOk(title));
    } on NotionApiException catch (e) {
      _error = S.current.notion_testFailed(e.message);
    } catch (e) {
      _error = S.current.notion_testFailed(e.toString());
    } finally {
      if (mounted) setState(() => _testing = false);
    }
    if (!mounted || !_saved) return;
    // 成功态先在原位显示，用户马上继续修改时保留新的草稿。
    _collapse = Timer(const Duration(seconds: 1), () {
      setState(() {
        _editing = false;
        _saved = false;
      });
    });
  }

  Future<void> _detectTokenFromClipboard() async {
    final data = await Clipboard.getData('text/plain');
    if (!mounted || _busy) return;
    final text = data?.text?.trim() ?? '';
    final match = RegExp(r'(?:ntn_|secret_)[A-Za-z0-9_-]{16,}')
        .firstMatch(text);
    if (match == null) {
      ToastService.showError(S.current.cloudBookmark_clipboardNoToken);
      return;
    }
    _tokenController.text = match.group(0)!;
    await _scanAccessibleResources();
  }

  Future<void> _scanAccessibleResources() async {
    if (_busy || !_validateToken()) return;
    final token = _tokenController.text.trim();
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
    if (_busy) return;
    _databaseIdController.text = dbId;
    await _saveAndTest();
  }

  Future<void> _createDatabaseInParentPage(String parentPageId) async {
    if (_busy || !_validateToken()) return;
    final token = _tokenController.text.trim();
    setState(() => _testing = true);
    try {
      final client = NotionClient(token);
      final created = await client.createDatabaseForExport(
        parentPageId: parentPageId,
        title: 'FluxDO 书签',
      );
      final dbId = created['id'] as String?;
      if (dbId == null) throw NotionApiException('No id in response');
      if (!mounted) return;
      _databaseIdController.text = dbId;
    } on NotionApiException catch (e) {
      ToastService.showError(S.current.notion_dbCreateFailed(e.message));
      return;
    } catch (e) {
      ToastService.showError(S.current.notion_dbCreateFailed(e.toString()));
      return;
    } finally {
      if (mounted) setState(() => _testing = false);
    }
    if (mounted) await _saveAndTest();
  }

  Future<void> _disconnect() async {
    NotionBookmarkBackend.clearSchemaCache();
    await ref.read(notionConfigProvider.notifier).clear();
    if (!mounted) return;
    _form.currentState?.reset();
    _resetFeedback();
    _scannedObjects = null;
    _tokenController.clear();
    _databaseIdController.clear();
    ToastService.show(S.current.notion_disconnected);
  }

  Future<void> _openIntegrationsPage() async {
    final uri = Uri.parse('https://www.notion.so/my-integrations');
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _createTemplateDatabase() async {
    if (_busy || !_validateToken()) return;
    final parentId = await _askParentPageId();
    if (!mounted || parentId == null) return;
    await _createDatabaseInParentPage(parentId);
  }

  Future<String?> _askParentPageId() async {
    final field = GlobalKey<FormFieldState<String>>();
    return showInteractionDialog<String>(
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
            FluxTextFormField(
              key: field,
              validator: _validateId,
              autovalidateMode: AutovalidateMode.onUserInteractionIfError,
              autofocus: true,
              decoration: FluxInputDecoration(
                floatingLabelBehavior: FluxLabelBehavior.inside,
                labelText: ctx.l10n.notion_parentPageId,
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
            onPressed: () {
              if (!field.currentState!.validate()) return;
              Navigator.pop(
                ctx,
                extractNotionIdFromInput(field.currentState!.value!),
              );
            },
            child: Text(S.current.common_confirm),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final cfg = ref.watch(notionConfigProvider);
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
            onPressed: _busy ? null : _disconnect,
            child: Text(context.l10n.notion_disconnect),
          ),
      ],
      scrollBody: (topInset) => SettingsConnectionForm(
        maxWidth: SettingsPresentation.defaultContentWidthOf(context),
        formKey: _form,
        onChanged: _resetFeedback,
        padding: EdgeInsets.fromLTRB(inset, topInset + 12, inset, 32),
        children: [
          if (!showSteps && _needsUpgrade == true) ...[
            _UpgradeBanner(
              upgrading: _upgrading,
              onUpgrade: () => _doUpgrade(cfg),
            ),
            const SizedBox(height: 16),
          ],

          if (!showSteps) ...[
            _ConfiguredBanner(
              onEdit: _busy
                  ? null
                  : () {
                      _fillFromConfig(cfg);
                      setState(() => _editing = true);
                    },
            ),
            const SizedBox(height: 12),
            FluxButton(
              onPressed: _busy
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
              done: _saved,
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
                      onPressed: _busy ? null : _detectTokenFromClipboard,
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
                FluxTextFormField(
                  key: _tokenField,
                  enabled: !_busy,
                  controller: _tokenController,
                  validator: (value) => value == null || value.trim().isEmpty
                      ? context.l10n.notion_tokenRequired
                      : null,
                  onChanged: (_) {
                    if (_scannedObjects != null) {
                      setState(() => _scannedObjects = null);
                    }
                  },
                  textInputAction: TextInputAction.next,
                  obscureText: _obscureToken,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: FluxInputDecoration(
                    floatingLabelBehavior: FluxLabelBehavior.inside,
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
              done: _saved,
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
                      onPressed: _busy ? null : _scanAccessibleResources,
                      style: FluxButtonStyle.fixed(
                        density: FluxDensity.compact,
                      ),
                      child: Text(context.l10n.cloudBookmark_scanResources),
                    ),
                    FluxButton(
                      variant: FluxButtonVariant.outlined,
                      icon: AppIcon(AppIcons.assistant, size: 16),
                      onPressed: _busy ? null : _createTemplateDatabase,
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
                FluxTextFormField(
                  enabled: !_busy,
                  controller: _databaseIdController,
                  validator: _validateId,
                  onFieldSubmitted: (_) => _saveAndTest(),
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: FluxInputDecoration(
                    floatingLabelBehavior: FluxLabelBehavior.inside,
                    labelText: context.l10n.notion_databaseSection,
                    hintText: context.l10n.cloudBookmark_pasteUrlOrId,
                    suffixIcon: FluxIconButton(
                      label: context.l10n.common_paste,
                      icon: AppIcon(AppIcons.clipboard, size: 18),
                      onPressed: () async {
                        final data = await Clipboard.getData('text/plain');
                        if (!mounted || _busy) return;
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
              done: _saved,
              children: [
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: SettingsConnectionButton(
                    testing: _testing,
                    saved: _saved,
                    onPressed: _busy || _saved ? null : _saveAndTest,
                  ),
                ),
                if (_error case final message?)
                  SettingsConnectionError(message),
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
                  onChanged: _busy
                      ? null
                      : (v) {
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
                  onChanged: _busy
                      ? null
                      : (v) {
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
                    onSelected: _busy
                        ? null
                        : (scope) => ref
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
                onPressed: _busy ? null : () => _bindDatabaseDirectly(db.id),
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
                onPressed: _busy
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

  final VoidCallback? onEdit;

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
