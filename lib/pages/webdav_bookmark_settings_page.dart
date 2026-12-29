import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart' show showInteractionDialog;
import 'package:flutter/services.dart' show TextInputAction;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';

import '../widgets/settings/settings_connection_button.dart';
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
  const WebDavBookmarkSettingsPage({
    super.key,
    this.createClient = WebDavClient.new,
  });

  final WebDavClient Function(WebDavConfig) createClient;

  @override
  ConsumerState<WebDavBookmarkSettingsPage> createState() =>
      _WebDavBookmarkSettingsPageState();
}

class _WebDavBookmarkSettingsPageState
    extends ConsumerState<WebDavBookmarkSettingsPage> {
  final _form = GlobalKey<FormState>();
  final _passwordField = GlobalKey<FormFieldState<String>>();
  final _urlController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _pathController = TextEditingController();

  bool _syncArticles = true;
  bool _obscurePassword = true;
  bool _hydrated = false;
  bool _testing = false;
  bool _syncing = false;
  bool _clearing = false;
  bool _saved = false;
  bool _invalidCredentials = false;
  String? _error;

  bool get _busy => !_hydrated || _testing || _syncing || _clearing;

  void _resetFeedback() {
    if (!_saved && !_invalidCredentials && _error == null) return;
    setState(() {
      _saved = false;
      _invalidCredentials = false;
      _error = null;
    });
  }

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

  Future<void> _submit({bool sync = false}) async {
    if (_busy || !validateSettingsForm(_form.currentState!)) return;
    final draft = _buildDraftConfig();
    final current = ref.read(webDavConfigProvider);
    final changed =
        draft.serverUrl != current.serverUrl ||
        draft.username != current.username ||
        draft.password != current.password ||
        draft.remotePath != current.remotePath;
    setState(() {
      _testing = !sync;
      _syncing = sync;
      _error = null;
      _invalidCredentials = false;
      _saved = false;
    });
    try {
      // 直接同步一份新配置时也先验证，避免用错误的凭据覆盖可用配置。
      if (!sync || changed) {
        final client = widget.createClient(draft);
        await client.testConnection();
        await client.ensureDirectory(draft.remotePathSegments);
        if (!mounted) return;
      }
      await ref.read(webDavConfigProvider.notifier).update(draft);
      if (!mounted) return;
      if (sync) {
        final report = await ref
            .read(cloudBookmarksProvider.notifier)
            .syncWithWebDav();
        if (!mounted) return;
        ToastService.showSuccess(
          S.current.bookmarkSync_webdavSyncSuccess(
            report.totalActive,
            report.uploadedArticles,
            report.downloadedArticles,
          ),
        );
      }
      _saved = true;
    } catch (e) {
      if (!mounted) return;
      if (e is WebDavException && e.statusCode == 401) {
        _invalidCredentials = true;
        revealSettingsError(_passwordField.currentState!);
        return;
      }
      final message = formatBookmarkErrorMessage(e);
      _error = sync
          ? context.l10n.bookmarkSync_webdavSyncFailed(message)
          : context.l10n.bookmarkSync_webdavTestFailed(message);
    } finally {
      if (mounted) {
        setState(() {
          _testing = false;
          _syncing = false;
        });
      }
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
    setState(() => _clearing = true);
    try {
      await ref.read(webDavConfigProvider.notifier).clear();
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
    if (!mounted) return;
    _form.currentState?.reset();
    _resetFeedback();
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
    final busy = _busy;
    final inset = SettingsPresentation.pageInsetOf(context);

    return SettingsScaffold(
      title: l10n.bookmarkSync_webdavTitle,
      scrollBody: (topInset) => SettingsConnectionForm(
        maxWidth: SettingsPresentation.defaultContentWidthOf(context),
        padding: EdgeInsets.fromLTRB(inset, topInset + 12, inset, 36),
        formKey: _form,
        onChanged: _resetFeedback,
        children: [
          FluxTextFormField(
            enabled: !busy,
            controller: _urlController,
            textInputAction: TextInputAction.next,
            validator: (value) {
              final url = Uri.tryParse(value?.trim() ?? '');
              if (url == null ||
                  (url.scheme != 'https' && url.scheme != 'http') ||
                  url.host.isEmpty ||
                  url.host.contains('%20')) {
                return l10n.bookmarkSync_webdavInvalidUrl;
              }
              return null;
            },
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: FluxInputDecoration(
              floatingLabelBehavior: FluxLabelBehavior.inside,
              labelText: l10n.bookmarkSync_webdavUrlLabel,
              hintText: 'https://dav.jianguoyun.com/dav/',
            ),
          ),
          const SizedBox(height: 12),
          FluxTextFormField(
            enabled: !busy,
            controller: _usernameController,
            textInputAction: TextInputAction.next,
            validator: (value) => value == null || value.trim().isEmpty
                ? l10n.settings_requiredField
                : null,
            autocorrect: false,
            decoration: FluxInputDecoration(
              floatingLabelBehavior: FluxLabelBehavior.inside,
              labelText: l10n.bookmarkSync_webdavUserLabel,
            ),
          ),
          const SizedBox(height: 12),
          FluxTextFormField(
            key: _passwordField,
            enabled: !busy,
            controller: _passwordController,
            textInputAction: TextInputAction.next,
            validator: (value) => value == null || value.isEmpty
                ? l10n.settings_requiredField
                : null,
            obscureText: _obscurePassword,
            autocorrect: false,
            enableSuggestions: false,
            decoration: FluxInputDecoration(
              floatingLabelBehavior: FluxLabelBehavior.inside,
              labelText: l10n.bookmarkSync_webdavPasswordLabel,
              errorText: _invalidCredentials
                  ? l10n.login_invalidCredentials
                  : null,
              helperText: l10n.bookmarkSync_webdavPasswordHint,
              helperMaxLines: 4,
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
          FluxTextFormField(
            enabled: !busy,
            controller: _pathController,
            onFieldSubmitted: (_) => _submit(),
            autocorrect: false,
            decoration: FluxInputDecoration(
              floatingLabelBehavior: FluxLabelBehavior.inside,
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
                    : (val) {
                        _resetFeedback();
                        setState(() => _syncArticles = val);
                      },
              ),
            ],
          ),
          const SizedBox(height: 6),
          SettingsSectionNote(l10n.bookmarkSync_webdavSyncArticlesDesc),
          const SizedBox(height: 20),

          LayoutBuilder(
            builder: (context, constraints) {
              final test = SettingsConnectionButton(
                variant: FluxButtonVariant.outlined,
                onPressed: busy ? null : _submit,
                testing: _testing,
                saved: _saved,
              );
              final sync = FluxButton(
                onPressed: busy ? null : () => _submit(sync: true),
                icon: _syncing
                    ? const FluxSpinner(size: 18)
                    : AppIcon(AppIcons.sync, size: 18),
                child: Text(l10n.bookmarkSync_syncNow),
              );
              // 两个按钮均需容纳完整标签、图标和左右留白。
              final labelWidth =
                  [
                        l10n.settings_testAndSave,
                        l10n.settings_testing,
                        l10n.settings_saved,
                        l10n.bookmarkSync_syncNow,
                      ]
                      .map(
                        (label) => TextPainter.computeWidth(
                          text: TextSpan(text: label, style: theme.text.label),
                          textScaler: MediaQuery.textScalerOf(context),
                          textDirection: Directionality.of(context),
                        ),
                      )
                      .reduce((a, b) => a > b ? a : b);
              if (constraints.maxWidth <
                  2 *
                          (labelWidth +
                              FluxSpacing.large * 2 +
                              18 +
                              FluxSpacing.small) +
                      12) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [test, sync],
                );
              }
              return Row(
                spacing: 12,
                children: [
                  Expanded(child: test),
                  Expanded(child: sync),
                ],
              );
            },
          ),
          if (_error case final message?) SettingsConnectionError(message),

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
