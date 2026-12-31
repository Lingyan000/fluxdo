import 'package:common_ui/common_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/core_providers.dart';
import '../../models/user.dart';

import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../settings/settings_model.dart';
import '../../widgets/settings/settings_group_page.dart';
import '../../widgets/settings/settings_presentation.dart';
import '../../models/forum_preferences.dart';
import '../../services/discourse/discourse_service.dart';
import '../../services/toast_service.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/error_utils.dart';
import '../../widgets/common/error_view.dart';
import '../../widgets/layout/pane_filmstrip.dart';
import 'preference_actions.dart';
import 'preference_controls.dart';
import 'preference_fields.dart';

export '../../models/forum_preferences.dart' show ForumPreferenceSection;

class ForumPreferencesPage extends ConsumerStatefulWidget {
  const ForumPreferencesPage({
    super.key,
    required this.username,
    this.initialSection,
  });
  final String username;
  final ForumPreferenceSection? initialSection;
  @override
  ConsumerState<ForumPreferencesPage> createState() =>
      _ForumPreferencesPageState();
}

class _ForumPreferencesPageState extends ConsumerState<ForumPreferencesPage> {
  final _service = DiscourseService();
  var _formKey = GlobalKey<FormState>();
  final _searchController = TextEditingController();
  late String _username = widget.username;
  late ForumPreferenceSection? _section = widget.initialSection;
  ForumPreferences? _data;
  ForumPreferenceDraft? _draft;
  Object? _loadError;
  String? _saveError;
  bool _loading = true;
  bool _saving = false;
  bool _operationBusy = false;
  bool _changed = false;
  bool _allowPop = false;
  int _revision = 0;
  int _loadGeneration = 0;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load({bool preserveDraft = false}) async {
    final generation = ++_loadGeneration;
    try {
      final data = await _service.getForumPreferences(_username);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        final previous = _draft;
        _data = data;
        _loadError = null;
        _loading = false;
        _createDraft();
        if (preserveDraft && previous != null && _draft != null) {
          for (final field in previous.fields.where(previous.isChanged)) {
            if (_draft!.values.containsKey(field.id)) {
              _draft!.values[field.id] = previous.values[field.id];
            }
          }
        }
      });
    } catch (error) {
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _loadError = error;
          _loading = false;
        });
      }
    }
  }

  void _createDraft() {
    final section = _section;
    final data = _data;
    _draft = section == null || data == null
        ? null
        : ForumPreferenceDraft(
            preferenceFields(section, data, context.l10n),
            data.user,
          );
    _revision++;
    _saveError = null;
  }

  Future<bool> _canLeave() async {
    if (_saving || _operationBusy) return false;
    if (_draft?.dirty != true) return true;
    return showAppConfirmation(
      context: context,
      title: context.l10n.forumPrefs_leaveTitle,
      message: context.l10n.forumPrefs_leaveBody,
      confirmText: context.l10n.common_discard,
      destructive: true,
    );
  }

  Future<void> _select(ForumPreferenceSection section) async {
    if (_section == section || !await _canLeave() || !mounted) return;
    setState(() {
      _section = section;
      _formKey = GlobalKey<FormState>();
      _createDraft();
    });
  }

  Future<void> _back({bool exit = false}) async {
    if (!await _canLeave() || !mounted) return;
    if (!exit && _section != null && widget.initialSection == null) {
      setState(() {
        _section = null;
        _createDraft();
      });
      return;
    }
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop(_changed ? _username : null);
    });
  }

  Future<void> _save() async {
    final draft = _draft;
    if (_saving ||
        _operationBusy ||
        draft == null ||
        !draft.dirty ||
        !_formKey.currentState!.validate()) {
      return;
    }
    for (final field in draft.fields.where((field) => field.required)) {
      final value = draft.values[field.id];
      if (value == null ||
          value == '' ||
          value == false ||
          (value is List && value.isEmpty)) {
        setState(
          () => _saveError =
              '${field.label}\n${context.l10n.forumPrefs_required}',
        );
        return;
      }
    }
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final flairChanged = draft.fields.any(
        (field) =>
            field.kind == ForumPreferenceKind.flair && draft.isChanged(field),
      );
      await _service.saveForumPreferences(_username, draft.payload);
      if (!mounted) return;
      _loadGeneration++;
      // PUT 已成功就推进本地基线，后续读取失败不会把成功保存当成失败。
      for (final field in draft.fields.where(draft.isChanged).toList()) {
        final value = draft.values[field.id];
        if (field.container == null) {
          draft.user[field.key] = value;
        } else {
          (draft.user.putIfAbsent(field.container!, () => <String, dynamic>{})
                  as Map)[field.key] =
              value;
        }
      }
      setState(() => _changed = true);
      if (flairChanged) {
        final group = _data!
            .records('groups')
            .where((group) => group['id'] == draft.user['flair_group_id'])
            .firstOrNull;
        draft.user.addAll({
          'flair_group_id': group?['id'],
          'flair_url': group?['flair_url'],
          'flair_name': group?['name'],
          'flair_bg_color': group?['flair_bg_color'],
          'flair_color': group?['flair_color'],
        });
        await ref
            .read(currentUserProvider.notifier)
            .updateIdentity(_username, identity: User.fromJson(draft.user));
      }
      if (mounted) ToastService.showSuccess(context.l10n.forumPrefs_saved);
    } catch (error) {
      if (mounted) {
        setState(() => _saveError = ErrorUtils.getErrorInfo(error).message);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _afterAction({
    String? username,
    bool signedOut = false,
    bool reload = true,
  }) async {
    if (!mounted) return;
    _changed = true;
    if (username != null) _username = username;
    if (signedOut) {
      setState(() => _allowPop = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).pop(_username);
      });
      return;
    }
    if (reload) await _load(preserveDraft: true);
  }

  List<ForumPreferenceSection> get _sections =>
      ForumPreferenceSection.values.where((section) {
        if (section == ForumPreferenceSection.chat &&
            _data?.settings['chat_enabled'] != true) {
          return false;
        }
        final query = _query.trim().toLowerCase();
        return preferenceSectionLabel(
              section,
              context.l10n,
            ).toLowerCase().contains(query) ||
            preferenceSectionDescription(
              section,
              context.l10n,
            ).toLowerCase().contains(query) ||
            (_data != null &&
                preferenceFields(
                  section,
                  _data!,
                  context.l10n,
                ).any((field) => field.label.toLowerCase().contains(query)));
      }).toList();

  Widget _navigation(double topInset, {required bool compact}) => ListView(
    key: const PageStorageKey('forum-preferences-navigation'),
    padding: EdgeInsets.symmetric(
      horizontal: SettingsPresentation.pageInsetOf(context),
    ).copyWith(top: topInset + 8, bottom: 8),
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 12),
        child: FluxInputShell(
          radius: 24,
          color: FluxTheme.of(context).colorScheme.surfaceContainerHighest
              .withValues(alpha: 0.4),
          child: FluxTextField(
            controller: _searchController,
            textAlignVertical: TextAlignVertical.center,
            decoration: FluxInputDecoration(
              hintText: context.l10n.forumPrefs_search,
              prefixIcon: AppIcon(AppIcons.magnifier, size: 20),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 16,
              ),
              suffixIcon: _query.isEmpty
                  ? null
                  : FluxIconButton(
                      label: context.l10n.common_clear,
                      icon: AppIcon(AppIcons.close, size: 20),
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
      FluxListGroup(
        children: [
          for (final section in _sections)
            FluxListRow(
              key: ValueKey(section),
              leading: AppIcon(
                preferenceSectionIcon(section),
                fill: _section == section ? 1 : 0,
                color: context.emphasis.accent,
              ),
              selected: _section == section,
              selectedFill: context.emphasis.selected.withValues(alpha: 0.1),
              title: Text(preferenceSectionLabel(section, context.l10n)),
              subtitle: Text(
                preferenceSectionDescription(section, context.l10n),
                maxLines: compact ? 1 : 2,
                overflow: TextOverflow.ellipsis,
                style: compact
                    ? FluxTheme.of(context).textTheme.bodySmall
                    : null,
              ),
              trailing: AppIcon(AppIcons.chevronRight, size: 20),
              onTap: _saving || _operationBusy ? null : () => _select(section),
            ),
        ],
      ),
      if (_sections.isEmpty)
        FluxEmptyState(
          icon: AppEmptyIcon(AppIcons.searchEmpty),
          title: context.l10n.search_noResults,
        ),
    ],
  );

  SettingsGroup _imageGroup(
    List<ForumPreferenceField> fields,
    Widget Function(ForumPreferenceField) control,
  ) => SettingsGroup(
    title: fields.first.group,
    icon: AppIcons.photo,
    wrapInCard: false,
    items: [
      CustomModel(
        id:
            fields
                .where(
                  (field) => field.label.toLowerCase().contains(
                    _query.trim().toLowerCase(),
                  ),
                )
                .firstOrNull
                ?.id ??
            fields.first.id,
        title: fields.first.group,
        builder: (_, _) => LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth >= 560
                ? (constraints.maxWidth - 12) / 2
                : constraints.maxWidth;
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final field in fields)
                  SizedBox(
                    key: ValueKey(field.id),
                    width: width,
                    child: FluxListGroup(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: control(field),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    ],
  );

  Widget Function(double) _editor({required bool wide}) {
    // 切换分区后旧窗格还会参与退场布局，保留它自己的表单和草稿。
    final formKey = _formKey;
    final revision = _revision;
    final data = _data!;
    final section = _section!;
    final draft = _draft!;
    Widget control(ForumPreferenceField field) => PreferenceControl(
      key: ValueKey('$revision/${field.id}'),
      field: field,
      value: draft.values[field.id],
      data: data,
      onChanged: (value) => setState(() {
        draft.update(field, value);
        _saveError = null;
      }),
      onBusy: (busy) {
        if (mounted) setState(() => _operationBusy = busy);
      },
    );
    final fieldGroups = <String, List<ForumPreferenceField>>{};
    for (final field in draft.fields) {
      if (field.enabledBy != null && draft.values[field.enabledBy] != true) {
        continue;
      }
      fieldGroups.putIfAbsent(field.group, () => []).add(field);
    }
    Widget content(double topInset) => Column(
      children: [
        if (wide)
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        AppIcon(
                          preferenceSectionIcon(section),
                          color: context.emphasis.accent,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            preferenceSectionLabel(section, context.l10n),
                            style: FluxTheme.of(context).textTheme.titleLarge,
                          ),
                        ),
                        if (draft.fields.isNotEmpty) _saveButton(),
                      ],
                    ),
                    if (_saveError != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          _saveError!,
                          style: TextStyle(
                            color: FluxTheme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        Expanded(
          child: AbsorbPointer(
            absorbing: _saving || _operationBusy,
            child: Form(
              key: formKey,
              child: SettingsGroupPage(
                key: ValueKey(section),
                title: preferenceSectionLabel(section, context.l10n),
                embedded: true,
                topInset: topInset,
                maxContentWidth: 720,
                highlightId: _query.trim().isEmpty
                    ? null
                    : draft.fields
                          .where(
                            (field) => field.label.toLowerCase().contains(
                              _query.trim().toLowerCase(),
                            ),
                          )
                          .firstOrNull
                          ?.id,
                groupsBuilder: (context) => [
                  if (_loadError != null)
                    SettingsGroup(
                      title: '',
                      icon: AppIcons.error,
                      items: [
                        ActionModel(
                          id: 'forum-reload',
                          title: ErrorUtils.getErrorInfo(_loadError!).message,
                          icon: AppIcons.reload,
                          onTap: (_, _) => _load(preserveDraft: true),
                        ),
                      ],
                    ),
                  for (final group in fieldGroups.entries)
                    if (group.value.every(
                      (field) => field.kind == ForumPreferenceKind.image,
                    ))
                      _imageGroup(group.value, control)
                    else
                      SettingsGroup(
                        // 部分分组的首个开关已标明整组功能，展开子项时不重复标题。
                        title: group.value.first.label == group.key
                            ? ''
                            : group.key,
                        icon: preferenceSectionIcon(section),
                        items: [
                          for (final field in group.value)
                            if (field.kind == ForumPreferenceKind.toggle)
                              SwitchModel(
                                id: field.id,
                                title: field.label,
                                subtitle: field.help,
                                icon: preferenceSectionIcon(section),
                                getValue: (_) =>
                                    draft.values[field.id] == true ||
                                    draft.values[field.id] == 'true',
                                onChanged: (_, value) => setState(() {
                                  draft.update(field, value);
                                  _saveError = null;
                                }),
                              )
                            else
                              CustomModel(
                                id: field.id,
                                title: field.label,
                                builder: (_, _) => Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 10,
                                  ),
                                  child: control(field),
                                ),
                              ),
                        ],
                      ),
                  SettingsGroup(
                    title: '',
                    icon: preferenceSectionIcon(section),
                    wrapInCard: false,
                    items: [
                      CustomModel(
                        id: 'forum-actions-${section.name}',
                        title: '',
                        builder: (_, _) => PreferenceActions(
                          key: ValueKey('$_username/${section.name}'),
                          section: section,
                          data: data,
                          onChanged: _afterAction,
                          onBusy: (busy) {
                            if (mounted) setState(() => _operationBusy = busy);
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        if (!wide && draft.fields.isNotEmpty)
          PageBackdrop(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_saveError != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            _saveError!,
                            style: TextStyle(
                              color: FluxTheme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                      _saveButton(),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
    return (topInset) => SafeArea(top: wide, child: content(topInset));
  }

  Widget _saveButton() => FluxButton(
    onPressed: _draft?.dirty == true && !_saving && !_operationBusy
        ? _save
        : null,
    icon: _saving
        ? const FluxSpinner(size: 18)
        : AppIcon(AppIcons.check, size: 18),
    child: Text(
      _saving ? context.l10n.common_loading : context.l10n.common_save,
    ),
  );

  @override
  Widget build(BuildContext context) {
    return PopScope<String>(
      canPop: _allowPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 860;
          Widget body;
          if (_loading) {
            body = const Center(child: FluxSpinner());
          } else if (_data == null) {
            body = ErrorView(
              error: _loadError!,
              onRetry: () {
                setState(() => _loading = true);
                _load();
              },
            );
          } else if (!_data!.canEdit) {
            body = AppEmptyState.guide(
              icon: AppIcons.topicClosed,
              title: context.l10n.forumPrefs_readOnly,
              animate: true,
            );
          } else {
            return PaneFilmstrip(
              masterWidth: wide ? 280 : constraints.maxWidth,
              viewportPanes: wide ? 2 : 1,
              animate:
                  !(MediaQuery.disableAnimationsOf(context) ||
                      MediaQuery.reduceMotionOf(context)),
              dividerColor: wide
                  ? FluxTheme.of(context).colorScheme.outlineVariant
                  : null,
              master: FluxScaffold(
                appBar: FluxPageBar(
                  backgroundMode: wide ? FluxBarBackground.solid : null,
                  leading: AppBackButton(onPressed: () => _back(exit: true)),
                  title: Text(context.l10n.userProfile_forumPreferences),
                ),
                scrollBody: (topInset) => SafeArea(
                  top: false,
                  child: _navigation(topInset, compact: wide),
                ),
              ),
              emptyPane: PageBackdrop(
                child: AppEmptyState.guide(
                  icon: AppIcons.settings,
                  detail: true,
                  title: context.l10n.settings_selectHint,
                ),
              ),
              panes: [
                if (_section != null)
                  TweenAnimationBuilder<double>(
                    key: ValueKey(('forum-preferences-pane', _section!)),
                    tween: Tween(begin: wide ? 0 : 1, end: 1),
                    duration:
                        wide &&
                            !(MediaQuery.disableAnimationsOf(context) ||
                                MediaQuery.reduceMotionOf(context))
                        ? const Duration(milliseconds: 220)
                        : Duration.zero,
                    curve: FluxMotion.defaultEffects.curveFor(
                      const Duration(milliseconds: 220),
                    ),
                    builder: (_, value, child) => Opacity(
                      key: const ValueKey('forum-preferences-opacity'),
                      opacity: value,
                      child: child,
                    ),
                    child: FluxScaffold(
                      key: ValueKey(('forum-preferences-editor', _section!)),
                      appBar: wide
                          ? null
                          : FluxPageBar(
                              leading: AppBackButton(onPressed: _back),
                              title: Text(
                                preferenceSectionLabel(_section!, context.l10n),
                              ),
                            ),
                      scrollBody: _editor(wide: wide),
                    ),
                  ),
              ],
            );
          }
          return FluxScaffold(
            appBar: FluxPageBar(
              leading: AppBackButton(onPressed: () => _back(exit: wide)),
              title: Text(
                wide || _section == null
                    ? context.l10n.userProfile_forumPreferences
                    : preferenceSectionLabel(_section!, context.l10n),
              ),
            ),
            body: SafeArea(top: false, child: body),
          );
        },
      ),
    );
  }
}
