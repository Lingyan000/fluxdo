import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart'
    show UiEmphasisContext, UiShapesContext, showInteractionDialog;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/settings/settings_presentation.dart';
import '../l10n/s.dart';
import '../providers/cloud_bookmark_providers.dart';
import '../services/toast_service.dart';
import '../services/webdav/webdav_client.dart';
import '../services/webdav/webdav_config.dart';

/// WebDAV 书签同步设置页。
class WebDavBookmarkSettingsPage extends ConsumerStatefulWidget {
  const WebDavBookmarkSettingsPage({super.key});

  @override
  ConsumerState<WebDavBookmarkSettingsPage> createState() =>
      _WebDavBookmarkSettingsPageState();
}

class _WebDavBookmarkSettingsPageState
    extends ConsumerState<WebDavBookmarkSettingsPage> {
  final _urlController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _pathController = TextEditingController();

  bool _syncArticles = true;
  bool _obscurePassword = true;
  bool _hydrated = false;
  bool _testing = false;
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    Future.microtask(() async {
      await ref.read(webDavConfigProvider.notifier).ensureLoaded();
      if (!mounted) return;
      _hydrateFromConfig(ref.read(webDavConfigProvider));
    });
  }

  @override
  void dispose() {
    _urlController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _pathController.dispose();
    super.dispose();
  }

  void _hydrateFromConfig(WebDavConfig cfg) {
    if (_hydrated) return;
    _hydrated = true;
    _urlController.text = cfg.serverUrl;
    _usernameController.text = cfg.username;
    _passwordController.text = cfg.password;
    _pathController.text = cfg.remotePath.isNotEmpty
        ? cfg.remotePath
        : WebDavConfig.defaultRemotePath;
    setState(() => _syncArticles = cfg.syncArticles);
  }

  WebDavConfig _buildDraftConfig() {
    final rawPath = _pathController.text.trim();
    return WebDavConfig(
      serverUrl: _urlController.text.trim(),
      username: _usernameController.text.trim(),
      password: _passwordController.text,
      remotePath: rawPath.isEmpty ? WebDavConfig.defaultRemotePath : rawPath,
      syncArticles: _syncArticles,
    );
  }

  Future<void> _testAndSave() async {
    final draft = _buildDraftConfig();
    if (!draft.isComplete) {
      ToastService.showError(S.current.bookmarkSync_webdavFieldsRequired);
      return;
    }
    setState(() => _testing = true);
    try {
      final client = WebDavClient(draft);
      await client.testConnection();
      await client.ensureDirectory(draft.remotePathSegments);
      await ref.read(webDavConfigProvider.notifier).update(draft);
      if (mounted) {
        ToastService.showSuccess(S.current.bookmarkSync_webdavTestOk);
      }
    } catch (e) {
      if (mounted) {
        ToastService.showError(
          S.current.bookmarkSync_webdavTestFailed(formatBookmarkErrorMessage(e)),
        );
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _syncNow() async {
    final draft = _buildDraftConfig();
    if (!draft.isComplete) {
      ToastService.showError(S.current.bookmarkSync_webdavFieldsRequired);
      return;
    }
    setState(() => _syncing = true);
    try {
      await ref.read(webDavConfigProvider.notifier).update(draft);
      final report = await ref
          .read(cloudBookmarksProvider.notifier)
          .syncWithWebDav();
      if (mounted) {
        ToastService.showSuccess(
          S.current.bookmarkSync_webdavSyncSuccess(
            report.totalActive,
            report.uploadedArticles,
            report.downloadedArticles,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ToastService.showError(
          S.current.bookmarkSync_webdavSyncFailed(formatBookmarkErrorMessage(e)),
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _confirmClear() async {
    final confirmed = await showInteractionDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.l10n.bookmarkSync_webdavClearTitle),
        content: Text(ctx.l10n.bookmarkSync_webdavClearConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(ctx.l10n.common_cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(ctx.l10n.common_confirm),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(webDavConfigProvider.notifier).clear();
    _urlController.clear();
    _usernameController.clear();
    _passwordController.clear();
    _pathController.text = WebDavConfig.defaultRemotePath;
    setState(() => _syncArticles = true);
    ToastService.showSuccess(S.current.bookmarkSync_webdavCleared);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final cfg = ref.watch(webDavConfigProvider);
    final busy = _testing || _syncing;

    return Scaffold(
      appBar: SettingsPresentation.appBar(
        context,
        title: l10n.bookmarkSync_webdavTitle,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerLow,
              borderRadius: context.shapes.borderRadius(14),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppIcon(
                  AppIcons.sync,
                  size: 24,
                  color: context.emphasis.accent,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    l10n.bookmarkSync_webdavIntro,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      height: 1.45,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          TextField(
            controller: _urlController,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: l10n.bookmarkSync_webdavUrlLabel,
              hintText: 'https://dav.jianguoyun.com/dav/',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _usernameController,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: l10n.bookmarkSync_webdavUserLabel,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _passwordController,
            obscureText: _obscurePassword,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: l10n.bookmarkSync_webdavPasswordLabel,
              helperText: l10n.bookmarkSync_webdavPasswordHint,
              suffixIcon: IconButton(
                icon: AppIcon(
                  _obscurePassword ? AppIcons.visibilityOff : AppIcons.preview,
                  size: 18,
                ),
                onPressed: () =>
                    setState(() => _obscurePassword = !_obscurePassword),
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _pathController,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: l10n.bookmarkSync_webdavPathLabel,
              hintText: WebDavConfig.defaultRemotePath,
            ),
          ),
          const SizedBox(height: 16),

          SegmentedCardGroup(
            children: [
              SwitchListTile(
                title: Text(l10n.bookmarkSync_webdavSyncArticles),
                subtitle: Text(l10n.bookmarkSync_webdavSyncArticlesDesc),
                value: _syncArticles,
                onChanged: busy
                    ? null
                    : (val) => setState(() => _syncArticles = val),
              ),
            ],
          ),
          const SizedBox(height: 20),

          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: busy ? null : _testAndSave,
                  icon: _testing
                      ? const LoadingSpinner(size: 16)
                      : AppIcon(AppIcons.checkCircle, size: 18),
                  label: Text(l10n.bookmarkSync_webdavTestAndSave),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: busy ? null : _syncNow,
                  icon: _syncing
                      ? const LoadingSpinner(size: 16)
                      : AppIcon(AppIcons.sync, size: 18),
                  label: Text(l10n.bookmarkSync_syncNow),
                ),
              ),
            ],
          ),

          if (cfg.isComplete) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: busy ? null : _confirmClear,
                icon: AppIcon(
                  AppIcons.trash,
                  size: 18,
                  color: theme.colorScheme.error,
                ),
                label: Text(
                  l10n.bookmarkSync_webdavClearButton,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
