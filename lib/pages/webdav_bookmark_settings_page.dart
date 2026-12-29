import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart' show showInteractionDialog;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';

import '../widgets/settings/settings_presentation.dart';
import '../widgets/settings/settings_section_header.dart';
import '../widgets/settings/settings_tiles.dart';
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
          S.current.bookmarkSync_webdavTestFailed(
            formatBookmarkErrorMessage(e),
          ),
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
          S.current.bookmarkSync_webdavSyncFailed(
            formatBookmarkErrorMessage(e),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _confirmClear() async {
    final confirmed = await showInteractionDialog<bool>(
      context: context,
      builder: (ctx) => FluxAlertDialog(
        title: Text(ctx.l10n.bookmarkSync_webdavClearTitle),
        content: Text(ctx.l10n.bookmarkSync_webdavClearConfirm),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(ctx.l10n.common_cancel),
          ),
          FluxButton(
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
    final theme = FluxTheme.of(context);
    final l10n = context.l10n;
    final cfg = ref.watch(webDavConfigProvider);
    final busy = _testing || _syncing;
    final inset = SettingsPresentation.pageInsetOf(context);

    return SettingsScaffold(
      title: l10n.bookmarkSync_webdavTitle,
      scrollBody: (topInset) => ListView(
        padding: EdgeInsets.fromLTRB(inset, topInset + 12, inset, 36),
        children: [
          FluxTextField(
            controller: _urlController,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: FluxInputDecoration(
              labelText: l10n.bookmarkSync_webdavUrlLabel,
              hintText: 'https://dav.jianguoyun.com/dav/',
            ),
          ),
          const SizedBox(height: 12),
          FluxTextField(
            controller: _usernameController,
            autocorrect: false,
            decoration: FluxInputDecoration(
              labelText: l10n.bookmarkSync_webdavUserLabel,
            ),
          ),
          const SizedBox(height: 12),
          FluxTextField(
            controller: _passwordController,
            obscureText: _obscurePassword,
            autocorrect: false,
            enableSuggestions: false,
            decoration: FluxInputDecoration(
              labelText: l10n.bookmarkSync_webdavPasswordLabel,
              helperText: l10n.bookmarkSync_webdavPasswordHint,
              suffixIcon: FluxIconButton(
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
          FluxTextField(
            controller: _pathController,
            autocorrect: false,
            decoration: FluxInputDecoration(
              labelText: l10n.bookmarkSync_webdavPathLabel,
              hintText: WebDavConfig.defaultRemotePath,
            ),
          ),
          const SizedBox(height: 6),
          SettingsSectionNote(l10n.bookmarkSync_webdavIntro),
          SizedBox(height: SettingsPresentation.groupGapOf(context)),

          FluxListGroup(
            children: [
              SettingsSwitchTile(
                title: l10n.bookmarkSync_webdavSyncArticles,
                value: _syncArticles,
                onChanged: busy
                    ? null
                    : (val) => setState(() => _syncArticles = val),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SettingsSectionNote(l10n.bookmarkSync_webdavSyncArticlesDesc),
          const SizedBox(height: 20),

          Row(
            children: [
              Expanded(
                child: FluxButton(
                  variant: FluxButtonVariant.outlined,
                  onPressed: busy ? null : _testAndSave,
                  icon: _testing
                      ? const FluxSpinner(size: 16)
                      : AppIcon(AppIcons.checkCircle, size: 18),
                  child: Text(l10n.bookmarkSync_webdavTestAndSave),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FluxButton(
                  onPressed: busy ? null : _syncNow,
                  icon: _syncing
                      ? const FluxSpinner(size: 16)
                      : AppIcon(AppIcons.sync, size: 18),
                  child: Text(l10n.bookmarkSync_syncNow),
                ),
              ),
            ],
          ),

          if (cfg.isComplete) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: busy ? null : _confirmClear,
                icon: AppIcon(
                  AppIcons.trash,
                  size: 18,
                  color: theme.colorScheme.error,
                ),
                child: Text(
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
