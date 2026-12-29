import 'package:app_icons/app_icons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../l10n/s.dart';
import '../../../services/network/doh/ech_dns_policy.dart';
import '../../../utils/dialog_utils.dart';
import '../../../widgets/common/app_bottom_sheet.dart';
import '../../../widgets/settings/settings_presentation.dart';
import '../../../widgets/settings/settings_section_header.dart';

/// ECH 配置来源与公共入口策略分层展示，域名列表按需展开。
class EchSettingsCard extends StatelessWidget {
  const EchSettingsCard({
    super.key,
    required this.policy,
    required this.serverSelector,
    required this.onChanged,
  });

  final EchDnsPolicy policy;
  final Widget serverSelector;
  final ValueChanged<EchDnsPolicy> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        FluxListGroup(
          children: [
            serverSelector,
            FluxSwitchRow(
              leading: AppIcon(
                AppIcons.topicClosed,
                color: policy.enabled
                    ? context.emphasis.selected
                    : FluxTheme.of(context).colorScheme.onSurfaceVariant,
              ),
              title: Text(l10n.dohDetail_publicEch),
              value: policy.enabled,
              onChanged: (enabled) =>
                  onChanged(policy.copyWith(enabled: enabled)),
            ),
            if (policy.enabled)
              FluxListRow(
                leading: AppIcon(AppIcons.network),
                title: Text(l10n.dohDetail_echDomains),
                value: Text(
                  l10n.dohDetail_echDomainsCount(
                    EchDnsPolicy.builtinDomains.length,
                    policy.customDomains.length,
                  ),
                ),
                trailing: AppIcon(AppIcons.chevronRight),
                onTap: () async {
                  final domains =
                      await AppBottomSheet.showDraggable<List<String>>(
                        context: context,
                        title: l10n.dohDetail_echDomains,
                        initialSize: 0.75,
                        scrollBody: (context, controller, topInset) =>
                            EchDomainsEditor(
                              topInset: topInset,
                              initialDomains: policy.customDomains,
                              scrollController: controller,
                              onSave: (domains) =>
                                  Navigator.pop(context, domains),
                            ),
                      );
                  if (domains != null && context.mounted) {
                    onChanged(policy.copyWith(customDomains: domains));
                  }
                },
              ),
          ],
        ),
        const SizedBox(height: 6),
        SettingsSectionNote(
          policy.enabled
              ? l10n.dohDetail_publicEchDesc
              : l10n.dohDetail_publicEchDisabledDesc,
        ),
      ],
    );
  }
}

/// 域名变更在弹层中暂存，保存时一次应用，避免逐条操作反复重启连接。
class EchDomainsEditor extends StatefulWidget {
  const EchDomainsEditor({
    super.key,
    required this.initialDomains,
    required this.onSave,
    this.scrollController,
    this.topInset = 0,
  });

  final List<String> initialDomains;
  final ValueChanged<List<String>> onSave;
  final ScrollController? scrollController;
  final double topInset;

  @override
  State<EchDomainsEditor> createState() => _EchDomainsEditorState();
}

class _EchDomainsEditorState extends State<EchDomainsEditor> {
  late final List<String> _domains = [...widget.initialDomains];
  // 末尾索引表示新增。编辑期间锁定其他行，防止删除导致索引偏移。
  int? _editingIndex;

  List<String> _existingDomains(int? index) => [
    ...EchDnsPolicy.builtinDomains,
    for (var i = 0; i < _domains.length; i++)
      if (i != index) _domains[i],
  ];

  Future<void> _editDomain([int? index]) async {
    if (SettingsPresentation.defaultContentWidthOf(context) != null) {
      setState(() => _editingIndex = index ?? _domains.length);
      return;
    }
    final result = await showAppDialog<String>(
      context: context,
      builder: (_) => EchDomainDialog(
        initialDomain: index == null ? null : _domains[index],
        existingDomains: _existingDomains(index),
      ),
    );
    if (result == null || !mounted) return;
    _stageDomain(index, result);
  }

  Widget _domainEditor(int? index) {
    final l10n = context.l10n;
    final existing = _existingDomains(index);
    return Padding(
      padding: const EdgeInsets.all(12),
      child: FluxInlineTextEditor(
        label: l10n.dohDetail_domain,
        initialValue: index == null ? '' : _domains[index],
        keyboardType: TextInputType.url,
        hintText: 'example.com',
        helperText: l10n.dohDetail_domainHelper,
        saveLabel: index == null ? l10n.common_add : l10n.common_confirm,
        cancelLabel: l10n.common_cancel,
        validator: (value) => _validateDomain(context, value, existing),
        onSave: (value) async {
          _stageDomain(index, EchDnsPolicy.normalizeDomain(value));
          return true;
        },
        onClose: () => setState(() => _editingIndex = null),
      ),
    );
  }

  void _stageDomain(int? index, String result) {
    setState(() {
      if (index == null) {
        _domains.add(result);
      } else {
        _domains[index] = result;
      }
    });
    if (index == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final controller = widget.scrollController;
        if (controller == null || !controller.hasClients) return;
        final end = controller.position.maxScrollExtent;
        if (isReducedMotionEnabled(context)) {
          controller.jumpTo(end);
        } else {
          controller.animateTo(
            end,
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
          );
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final inset = SettingsPresentation.pageInsetOf(context);
    final l10n = context.l10n;
    final changed = !listEquals(widget.initialDomains, _domains);
    final editing = _editingIndex != null;
    final adding = _editingIndex == _domains.length;
    return Column(
      children: [
        Expanded(
          child: ListView(
            controller: widget.scrollController,
            padding: EdgeInsets.fromLTRB(inset, widget.topInset + 8, inset, 16),
            children: [
              SettingsSectionHeader(title: l10n.dohDetail_builtinDomains),
              const SizedBox(height: 8),
              FluxListGroup(
                children: [
                  for (final domain in EchDnsPolicy.builtinDomains)
                    FluxListRow(
                      title: Text(domain),
                      trailing: AppIcon(AppIcons.topicClosed, size: 20),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              SettingsSectionNote(l10n.dohDetail_echDomainsHint),
              SizedBox(height: SettingsPresentation.groupGapOf(context)),
              SettingsSectionHeader(
                title: l10n.dohDetail_customDomains,
                wrapActions: true,
                trailing: FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: editing ? null : () => _editDomain(),
                  icon: AppIcon(AppIcons.add, size: 20),
                  child: Text(l10n.common_add),
                ),
              ),
              if (_domains.isEmpty && !adding)
                SettingsSectionNote(l10n.dohDetail_noCustomDomains)
              else
                FluxListGroup(
                  children: [
                    if (adding) _domainEditor(null),
                    for (var index = 0; index < _domains.length; index++)
                      if (index == _editingIndex)
                        _domainEditor(index)
                      else
                        FluxListRow(
                          title: Text(_domains[index]),
                          onTap: editing ? null : () => _editDomain(index),
                          trailing: FluxIconButton(
                            icon: AppIcon(AppIcons.trash),
                            label: l10n.common_delete,
                            onPressed: editing
                                ? null
                                : () =>
                                      setState(() => _domains.removeAt(index)),
                          ),
                        ),
                  ],
                ),
            ],
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: SizedBox(
              width: double.infinity,
              child: FluxButton(
                onPressed: changed && !editing
                    ? () => widget.onSave(List.unmodifiable(_domains))
                    : null,
                child: Text(l10n.common_save),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

String? _validateDomain(
  BuildContext context,
  String value,
  List<String> existingDomains,
) {
  if (!EchDnsPolicy.isValidDomain(value)) {
    return context.l10n.dohDetail_invalidDomain;
  }
  final domain = EchDnsPolicy.normalizeDomain(value);
  if (existingDomains.any(
    (existing) => EchDnsPolicy.covers(existing, domain),
  )) {
    return context.l10n.dohDetail_domainAlreadyCovered;
  }
  return null;
}

class EchDomainDialog extends StatefulWidget {
  const EchDomainDialog({
    super.key,
    this.initialDomain,
    required this.existingDomains,
  });

  final String? initialDomain;
  final List<String> existingDomains;

  @override
  State<EchDomainDialog> createState() => _EchDomainDialogState();
}

class _EchDomainDialogState extends State<EchDomainDialog> {
  final _formKey = GlobalKey<FormState>();
  late final _controller = TextEditingController(text: widget.initialDomain);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    if (_formKey.currentState!.validate()) {
      Navigator.pop(context, EchDnsPolicy.normalizeDomain(_controller.text));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return FluxAlertDialog(
      title: Text(
        widget.initialDomain == null
            ? l10n.dohDetail_addEchDomain
            : l10n.dohDetail_editEchDomain,
      ),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: FluxTextFormField(
            controller: _controller,
            autofocus: true,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.done,
            autovalidateMode: AutovalidateMode.onUserInteraction,
            decoration: FluxInputDecoration(
              floatingLabelBehavior: FluxLabelBehavior.inside,
              labelText: l10n.dohDetail_domain,
              hintText: 'example.com',
              helperText: l10n.dohDetail_domainHelper,
              helperMaxLines: 3,
              errorMaxLines: 3,
            ),
            validator: (value) =>
                _validateDomain(context, value ?? '', widget.existingDomains),
            onFieldSubmitted: (_) => _save(),
          ),
        ),
      ),
      actions: [
        FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.common_cancel),
        ),
        FluxButton(onPressed: _save, child: Text(l10n.common_save)),
      ],
    );
  }
}
