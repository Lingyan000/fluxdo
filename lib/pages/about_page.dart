import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, PlatformException;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/app_logger.dart';
import '../services/cf_challenge_logger.dart';
import '../services/toast_service.dart';
import '../services/update_checker_helper.dart';
import '../services/update_service.dart';
import '../l10n/s.dart';
import '../widgets/about/about_contributors.dart';
import '../widgets/about/about_header.dart';
import '../widgets/settings/settings_presentation.dart';
import '../widgets/settings/settings_tiles.dart';
import '../utils/dialog_utils.dart';
import 'app_logs_page.dart';
import 'license_page.dart';
import 'perf_diagnostics_page.dart';
import 'update_release_notes_page.dart';

class AboutPage extends StatefulWidget {
  const AboutPage({super.key, this.updateService});

  final UpdateService? updateService;

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  late final _updateService = widget.updateService ?? UpdateService();
  AsyncSnapshot<UpdateInfo> _update = const AsyncSnapshot.nothing();
  int _checkId = 0;
  final _scroll = ScrollController();
  final _barState = ValueNotifier((title: false, collapsed: false));

  @override
  void dispose() {
    _barState.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String _version = '0.1.0';
  String _githubProxy = '';
  bool? _checkBetaUpdates;
  int _versionTapCount = 0;
  DateTime? _lastVersionTapTime;
  bool _developerMode = false;

  @override
  void initState() {
    super.initState();
    _loadVersion();
    _loadDeveloperMode();
    _loadGithubProxy();
    _loadCheckBetaUpdates();
  }

  void _onVersionTap() {
    final now = DateTime.now();
    if (_lastVersionTapTime != null &&
        now.difference(_lastVersionTapTime!) > const Duration(seconds: 2)) {
      _versionTapCount = 0; // 超时重置
    }
    _lastVersionTapTime = now;
    _versionTapCount++;

    if (_versionTapCount == 7) {
      _versionTapCount = 0;
      _enableDeveloperMode();
    }
  }

  Future<void> _enableDeveloperMode() async {
    final prefs = await SharedPreferences.getInstance();
    final alreadyEnabled = prefs.getBool('developer_mode') ?? false;
    if (alreadyEnabled) {
      if (!mounted) return;
      setState(() => _developerMode = true);
      ToastService.showInfo(S.current.about_developerModeAlreadyEnabled);
      return;
    }
    await _setDeveloperMode(true);
  }

  Future<void> _setDeveloperMode(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('developer_mode', enabled);
    CfChallengeLogger.setEnabled(enabled);
    // 开发者模式控制 debug 级日志是否落盘
    AppLogger.setVerbose(enabled);
    if (mounted) {
      setState(() => _developerMode = enabled);
    }
    if (!mounted) return;
    ToastService.showSuccess(
      enabled
          ? S.current.about_developerModeEnabled
          : S.current.about_developerModeClosed,
    );
  }

  Future<void> _loadVersion() async {
    final version = await _updateService.getCurrentVersion();
    if (!mounted) return;
    setState(() {
      _version = version;
    });
  }

  Future<void> _copyVersion() async {
    try {
      await Clipboard.setData(ClipboardData(text: 'v$_version'));
      if (mounted) {
        ToastService.showSuccess(context.l10n.common_copiedToClipboard);
      }
    } on PlatformException {
      if (mounted) ToastService.showError(context.l10n.share_copyFailed);
    }
  }

  Future<void> _loadDeveloperMode() async {
    final prefs = await SharedPreferences.getInstance();
    final enabled = prefs.getBool('developer_mode') ?? false;
    if (mounted) {
      setState(() => _developerMode = enabled);
    }
  }

  Future<void> _loadGithubProxy() async {
    final proxy = await UpdateService.getGithubProxy();
    if (mounted) {
      setState(() => _githubProxy = proxy);
    }
  }

  Future<void> _loadCheckBetaUpdates() async {
    final enabled = await _updateService.getCheckBetaUpdates();
    if (mounted) {
      setState(() => _checkBetaUpdates = enabled);
    }
  }

  Future<void> _setCheckBetaUpdates(bool enabled) async {
    // 切换渠道后，即使再切回来，也不能显示上一次检查的结果。
    setState(() {
      _checkId++;
      _update = const AsyncSnapshot.nothing();
      _checkBetaUpdates = null;
    });
    try {
      await _updateService.setCheckBetaUpdates(enabled);
    } finally {
      if (mounted) await _loadCheckBetaUpdates();
    }
  }

  Future<void> _showGithubProxyDialog() async {
    final result = await showAppDialog<String>(
      context: context,
      builder: (_) => _GithubProxyDialog(initialValue: _githubProxy),
    );

    if (result == null) return;

    await UpdateService.setGithubProxy(result);
    await _loadGithubProxy();
    ToastService.showSuccess(
      result.isEmpty
          ? S.current.update_githubProxyCleared
          : S.current.update_githubProxySaved,
    );
  }

  Future<void> _checkForUpdate() async {
    if (_checkBetaUpdates == null ||
        _update.connectionState == ConnectionState.waiting) {
      return;
    }
    final id = ++_checkId;
    setState(() => _update = const AsyncSnapshot.waiting());
    AsyncSnapshot<UpdateInfo> result;
    try {
      final info = await _updateService.checkForUpdate();
      result = AsyncSnapshot.withData(ConnectionState.done, info);
    } catch (error, stack) {
      result = AsyncSnapshot.withError(ConnectionState.done, error, stack);
    }
    if (!mounted || id != _checkId) return;
    setState(() => _update = result);
  }

  /// 在浏览器中打开
  void _openInBrowser(String url) {
    launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final l = context.l10n;
    final desktopWidth = SettingsPresentation.defaultContentWidthOf(context);
    final desktop = desktopWidth != null;
    final bar = SettingsPresentation.appBar(
      context,
      title: l.about_title,
      centerTitle: !desktop,
    );
    final background =
        FluxBarTheme.of(context).backgroundMode ?? FluxBarBackground.blur;
    final reduceMotion = isReducedMotionEnabled(context);
    final gap = SettingsPresentation.groupGapOf(context);
    final dark = theme.brightness == Brightness.dark;
    final listColor = desktop
        ? null
        : MediaQuery.highContrastOf(context)
        ? theme.colors.panel
        : dark
        ? theme.colors.foreground.withValues(alpha: .08)
        : theme.colorScheme.surfaceContainerLowest.withValues(alpha: .55);
    final license = SettingsActionTile(
      title: l.about_openSourceLicense,
      onTap: () => Navigator.of(context).push(
        InteractionPageRoute<void>(
          builder: (_) => LicensePage(version: _version),
        ),
      ),
    );
    final diagnostics = [
      if (_developerMode)
        SettingsSwitchTile(
          title: l.about_developerMode,
          description: l.about_tapToDisableDeveloperMode,
          value: true,
          onChanged: (value) {
            if (!value) _setDeveloperMode(false);
          },
        ),
      SettingsActionTile(
        title: l.about_appLogs,
        onTap: () => Navigator.push(
          context,
          InteractionPageRoute<void>(builder: (_) => const AppLogsPage()),
        ),
      ),
      SettingsActionTile(
        title: l.about_diagnostics,
        onTap: () => Navigator.push(
          context,
          InteractionPageRoute<void>(
            builder: (_) => const PerfDiagnosticsPage(),
          ),
        ),
      ),
    ];
    final external = desktop
        ? AppIcon(AppIcons.openInNew, size: 17, color: theme.colors.outline)
        : null;
    return FluxScaffold(
      appBar: !desktop && bar is FluxPageBar
          ? PreferredSize(
              preferredSize: Size.fromHeight(bar.heightOf(context)),
              child: ValueListenableBuilder(
                valueListenable: _barState,
                builder: (context, state, title) => FluxPageBar(
                  mode: FluxPageBarMode.floating,
                  backgroundMode: state.collapsed ? background : null,
                  backgroundColor: state.collapsed
                      ? null
                      : FluxSwatches.transparent,
                  title: AnimatedOpacity(
                    duration: reduceMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 200),
                    curve: Curves.fastOutSlowIn,
                    opacity: state.title ? 1 : 0,
                    child: title,
                  ),
                  centerTitle: true,
                ),
                child: bar.title,
              ),
            )
          : bar,
      scrollBody: (topInset) => AboutHeader(
        topInset: topInset,
        desktopWidth: desktopWidth,
        scroll: _scroll,
        onProgress: (progress) => _barState.value = (
          title: progress >= .45,
          collapsed: progress >= 1,
        ),
        version: _version,
        onVersionTap: _onVersionTap,
        onCopyVersion: _copyVersion,
        update: _update,
        onCheck: _checkBetaUpdates == null ? null : _checkForUpdate,
        onUpdate: (info) => UpdateCheckerHelper.handleUpdate(context, info),
        onContributors: () => SettingsPresentation.showPanel<void>(
          context: context,
          title: l.about_contributors,
          scrollBuilder: (_, topInset) => AboutContributors(
            openUrl: _openInBrowser,
            topInset: topInset,
          ),
        ),
        settings: Column(
          children: [
            _UpdateDetails(
              update: _update,
              color: listColor,
              openUrl: _openInBrowser,
            ),
            FluxListGroup(
              color: listColor,
              children: [
                SettingsSwitchTile(
                  title: l.about_checkBetaUpdates,
                  value: _checkBetaUpdates ?? false,
                  onChanged: _checkBetaUpdates == null
                      ? null
                      : _setCheckBetaUpdates,
                ),
                SettingsActionTile(
                  title: l.update_githubProxy,
                  value: _githubProxy.isEmpty
                      ? l.update_githubProxyDirect
                      : _githubProxy,
                  onTap: _showGithubProxyDialog,
                ),
                if (!desktop) license,
              ],
            ),
            SizedBox(height: gap),
            FluxListGroup(
              color: listColor,
              children: [
                SettingsActionTile(
                  title: l.about_sourceCode,
                  value: 'GitHub',
                  trailing: external,
                  onTap: () =>
                      _openInBrowser('https://github.com/Lingyan000/fluxdo'),
                ),
                SettingsActionTile(
                  title: l.about_feedback,
                  trailing: external,
                  onTap: () => _openInBrowser(
                    'https://github.com/Lingyan000/fluxdo/issues',
                  ),
                ),
                if (desktop) license else ...diagnostics,
              ],
            ),
            if (desktop) ...[
              SizedBox(height: gap),
              FluxListGroup(children: diagnostics),
            ],
            SizedBox(height: desktop ? 22 : 32),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 5,
              children: [
                Text(
                  l.about_madeWithFlutter,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colors.secondary,
                  ),
                ),
                FluxShapeView(
                  shape: FluxShape.heart,
                  size: 14,
                  color: theme.colors.accent,
                ),
              ],
            ),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }
}

/// 日志只在阅读页解析，关于页始终只占一个入口。
class _UpdateDetails extends StatelessWidget {
  const _UpdateDetails({
    required this.update,
    required this.color,
    required this.openUrl,
  });

  final AsyncSnapshot<UpdateInfo> update;
  final Color? color;
  final ValueChanged<String> openUrl;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final info = update.data;
    final hasNotes = info?.releaseNotes.trim().isNotEmpty ?? false;
    final error = update.error;
    final content = error == null && (info == null || !info.hasUpdate)
        ? const SizedBox(width: double.infinity)
        : Padding(
            padding: EdgeInsets.only(
              bottom: SettingsPresentation.groupGapOf(context),
            ),
            child: FluxListGroup(
              color: color,
              children: [
                if (error != null)
                  FluxExpansionRow(
                    title: Semantics(
                      liveRegion: true,
                      child: Text(l.about_checkUpdateFailed),
                    ),
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(l.about_checkUpdateError(error.toString())),
                    ],
                  ),
                if (info != null)
                  SettingsActionTile(
                    title: hasNotes ? l.update_changelog : l.common_viewDetails,
                    value: 'v${info.remoteVersion}',
                    trailing: hasNotes
                        ? null
                        : AppIcon(AppIcons.openInNew, size: 18),
                    onTap: () {
                      if (!hasNotes) {
                        openUrl(info.releaseUrl);
                        return;
                      }
                      Navigator.of(context).push(
                        InteractionPageRoute<void>(
                          builder: (_) => UpdateReleaseNotesPage(
                            info: info,
                            onOpenRelease: () => openUrl(info.releaseUrl),
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          );
    if (isReducedMotionEnabled(context)) return content;
    return AnimatedSize(
      alignment: Alignment.topCenter,
      duration: FluxMotion.controlDuration,
      curve: FluxMotion.controlCurve,
      child: content,
    );
  }
}

/// GitHub 反代配置弹窗
///
/// controller 由弹窗自身 State 持有，随路由真正销毁时才 dispose，
/// 避免退场动画期间外部提前 dispose 导致重建崩溃。
class _GithubProxyDialog extends StatefulWidget {
  const _GithubProxyDialog({required this.initialValue});

  final String initialValue;

  @override
  State<_GithubProxyDialog> createState() => _GithubProxyDialogState();
}

class _GithubProxyDialogState extends State<_GithubProxyDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return FluxAlertDialog(
      scrollable: true,
      title: Text(context.l10n.update_githubProxy),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            context.l10n.update_githubProxyDesc,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          FluxTextField(
            controller: _controller,
            decoration: FluxInputDecoration(
              labelText: context.l10n.update_githubProxy,
              hintText: context.l10n.update_githubProxyHint,
            ),
            keyboardType: TextInputType.url,
            autofocus: true,
          ),
        ],
      ),
      actions: [
        FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.common_cancel),
        ),
        FluxButton(
          onPressed: () {
            final value = _controller.text.trim();
            if (value.isNotEmpty && !UpdateService.isValidGithubProxy(value)) {
              ToastService.showError(S.current.update_githubProxyInvalid);
              return;
            }
            Navigator.pop(context, value);
          },
          child: Text(context.l10n.common_save),
        ),
      ],
    );
  }
}
