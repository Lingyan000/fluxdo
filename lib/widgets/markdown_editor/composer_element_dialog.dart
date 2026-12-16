import 'package:common_ui/common_ui.dart'
    show AppDropdownFormField, AppDropdownItem;
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:fluxdo_render/editor.dart' show serializeLocalDate;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../l10n/s.dart';
import '../../services/diagram_renderer.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/time_utils.dart';
import 'composer_elements.dart';
import 'composer_target.dart';
import 'diagram_preview.dart';
import 'rich_composer/local_date_edit_dialog.dart';

const _lastLanguage = 'composer.lastCodeLanguage';

String fencedCode(String body, String language) {
  var size = 3;
  for (final run in RegExp(r'`+').allMatches(body)) {
    if (run.end - run.start >= size) size = run.end - run.start + 1;
  }
  final fence = '`' * size;
  return '$fence$language\n$body\n$fence';
}

/// 数据来自制表符分隔的剪贴板，第一行是表头。空单元格也占一列。
String? composerTable(String data, int rows, int columns, String columnLabel) {
  final cells = data.trim().isEmpty
      ? <List<String>>[]
      : data
            .replaceAll('\r\n', '\n')
            .replaceAll('\r', '\n')
            .replaceFirst(RegExp(r'\n+$'), '')
            .split('\n')
            .map((line) => line.split('\t'))
            .toList();
  if (cells.isNotEmpty) {
    rows = cells.length > 1 ? cells.length - 1 : 1;
    columns = cells.fold<int>(
      0,
      (max, row) => row.length > max ? row.length : max,
    );
  }
  if (rows < 1 || rows > 100 || columns < 1 || columns > 30) return null;
  String row(Iterable<String> values) => '| ${values.join(' | ')} |';
  String cell(int y, int x) {
    if (cells.isEmpty) return y == 0 ? '$columnLabel ${x + 1}' : '';
    if (y >= cells.length || x >= cells[y].length) return '';
    return cells[y][x].trim().replaceAll(r'\', r'\\').replaceAll('|', r'\|');
  }

  return [
    for (var y = 0; y <= rows; y++) ...[
      row(List.generate(columns, (x) => cell(y, x))),
      if (y == 0) row(List.filled(columns, '---')),
    ],
  ].join('\n');
}

Future<String?> composeElement(
  BuildContext context,
  ComposerElement element,
  String selected,
) async {
  final s = context.l10n;
  if (element == ComposerElement.table && selected.isEmpty) {
    return composerTable('', 1, 2, s.editor_tableColumn);
  }
  switch (element) {
    case ComposerElement.hr:
      return '---';
    case ComposerElement.date:
      final date = await showLocalDateEditDialog(context);
      return date == null ? null : serializeLocalDate(date);
    case ComposerElement.event:
      return showComposerEventDialog(context, selected);
    case ComposerElement.quoteReply:
      return ComposerTarget.of(context).quote();
    case ComposerElement.quoteCard:
      return '[quote]\n${selected.isEmpty ? s.toolbar_quotePlaceholder : selected}\n[/quote]';
    case ComposerElement.blockSpoiler:
      return '[spoiler]\n${selected.isEmpty ? s.toolbar_spoilerPlaceholder : selected}\n[/spoiler]';
    case ComposerElement.toc:
      return '<div data-theme-toc="true">\n\n${selected.isEmpty ? s.toolbar_tocPlaceholder : selected}\n\n</div>';
    case ComposerElement.excerpt:
      return '[excerpt]\n${selected.isEmpty ? s.editor_excerptPlaceholder : selected}\n[/excerpt]';
    case ComposerElement.footnote:
      return '^[${selected.isEmpty ? s.editor_footnote : selected}]';
    case ComposerElement.mermaid:
    case ComposerElement.graphviz:
      return showAppDialog<String>(
        context: context,
        builder: (context) => _DiagramDialog(element, selected),
      );
    case ComposerElement.calendar:
      return '[calendar defaultTimezone="${TimeUtils.localTimezone}"]\n$selected\n[/calendar]';
    case ComposerElement.imageGrid:
    case ComposerElement.carousel:
      final mode = element == ComposerElement.carousel ? ' mode=carousel' : '';
      return '[grid$mode]\n$selected\n[/grid]';
    case ComposerElement.table:
    case ComposerElement.customTable:
    case ComposerElement.codeBlock:
    case ComposerElement.details:
    case ComposerElement.math:
    case ComposerElement.inlineMath:
    case ComposerElement.wrap:
    case ComposerElement.policy:
    case ComposerElement.timezones:
      final prefs = element == ComposerElement.codeBlock
          ? await SharedPreferences.getInstance()
          : null;
      if (!context.mounted) return null;
      return showAppDialog<String>(
        context: context,
        builder: (context) => _ElementDialog(element, selected, prefs),
      );
  }
}

class _ElementDialog extends StatefulWidget {
  const _ElementDialog(this.element, this.selected, this.prefs);
  final ComposerElement element;
  final String selected;
  final SharedPreferences? prefs;
  @override
  State<_ElementDialog> createState() => _ElementDialogState();
}

class _ElementDialogState extends State<_ElementDialog> {
  ComposerElement get element => widget.element;
  late final _value = TextEditingController(
    text: switch (element) {
      ComposerElement.codeBlock => widget.prefs?.getString(_lastLanguage),
      ComposerElement.table || ComposerElement.customTable => '2',
      ComposerElement.wrap => 'box',
      _ => '',
    },
  );
  final _columns = TextEditingController(text: '2');
  final _version = TextEditingController(text: '1');
  final _renew = TextEditingController();
  final _accept = TextEditingController();
  final _attributes = TextEditingController();
  late final _body = TextEditingController(text: widget.selected);
  bool _option = false;
  String? _error;

  @override
  void dispose() {
    _value.dispose();
    _columns.dispose();
    _version.dispose();
    _renew.dispose();
    _accept.dispose();
    _attributes.dispose();
    _body.dispose();
    super.dispose();
  }

  String? _buildResult(AppLocalizations s) {
    final value = _value.text.trim();
    final body = _body.text;
    final content = body.isEmpty ? s.toolbar_calloutPlaceholder : body;
    if (RegExp(r'["\[\]\r\n]').hasMatch(value)) return null;
    switch (element) {
      case ComposerElement.table:
      case ComposerElement.customTable:
        return composerTable(
          body,
          int.tryParse(value) ?? 0,
          int.tryParse(_columns.text) ?? 0,
          s.editor_tableColumn,
        );
      case ComposerElement.codeBlock:
        if (!RegExp(r'^[\w+#.-]*$').hasMatch(value)) return null;
        return fencedCode(
          body.isEmpty ? s.toolbar_codePlaceholder : body,
          value,
        );
      case ComposerElement.details:
        final title = value.isEmpty ? s.editor_aiDetailsTitle : value;
        return '[details="$title"${_option ? ' open' : ''}]\n$content\n[/details]';
      case ComposerElement.math:
      case ComposerElement.inlineMath:
        if (body.trim().isEmpty) return null;
        if (element == ComposerElement.inlineMath) return '\$${body.trim()}\$';
        return '\$\$\n${body.trim()}\n\$\$';
      case ComposerElement.wrap:
        if (!RegExp(r'^[\w-]+$').hasMatch(value)) return null;
        final attributes = _attributes.text.trim();
        if (attributes.isNotEmpty &&
            !RegExp(r'^(?:[\w-]+=(?:"[^"\[\]\r\n]*"|[\w.#-]+)(?:\s+|$))+$')
                .hasMatch(attributes)) {
          return null;
        }
        final open = '[wrap=$value${attributes.isEmpty ? '' : ' $attributes'}]';
        return _option ? '$open$content[/wrap]' : '$open\n$content\n[/wrap]';
      case ComposerElement.policy:
        final groups = value
            .split(RegExp(r'[,，]'))
            .map((g) => g.trim())
            .where((g) => g.isNotEmpty)
            .toSet();
        final version = int.tryParse(_version.text.trim()) ?? 0;
        final renew = _renew.text.trim();
        final accept = _accept.text.trim();
        if (groups.isEmpty ||
            groups.any((g) => RegExp(r'[\s=]').hasMatch(g)) ||
            version < 1 ||
            renew.isNotEmpty && (int.tryParse(renew) ?? 0) < 1 ||
            RegExp(r'["\[\]\r\n]').hasMatch(accept)) {
          return null;
        }
        final params = [
          'groups="${groups.join(',')}"',
          'version="$version"',
          if (renew.isNotEmpty) 'renew="$renew"',
          if (accept.isNotEmpty) 'accept="$accept"',
        ];
        return '[policy ${params.join(' ')}]\n$content\n[/policy]';
      case ComposerElement.timezones:
        if (value.isEmpty || RegExp(r'[\s,=]').hasMatch(value)) return null;
        return '[timezones group="$value"]\n[/timezones]';
      default:
        return null;
    }
  }

  void _submit() {
    final s = context.l10n;
    final result = _buildResult(s);
    if (result == null) {
      setState(
        () => _error =
            element == ComposerElement.table ||
                element == ComposerElement.customTable
            ? s.editor_tableLimits
            : s.editor_invalidElement,
      );
      return;
    }
    widget.prefs?.setString(_lastLanguage, _value.text.trim());
    Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final title = element.label(s);
    final math =
        element == ComposerElement.math ||
        element == ComposerElement.inlineMath;
    final table =
        element == ComposerElement.table ||
        element == ComposerElement.customTable;
    final field = switch (element) {
      ComposerElement.details => s.editor_detailsTitle,
      ComposerElement.codeBlock => s.editor_language,
      ComposerElement.wrap => s.editor_wrapName,
      ComposerElement.timezones => s.editor_group,
      ComposerElement.policy => s.editor_policyGroups,
      _ => null,
    };
    final option = switch (element) {
      ComposerElement.details => s.editor_open,
      ComposerElement.wrap => s.editor_inline,
      _ => null,
    };
    Widget count(TextEditingController controller, String label) => Expanded(
      child: TextField(
        controller: controller,
        keyboardType: TextInputType.number,
        enabled: _body.text.trim().isEmpty,
        decoration: InputDecoration(labelText: label),
      ),
    );
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (table)
                Row(
                  children: [
                    count(_value, s.editor_tableRows),
                    const SizedBox(width: 12),
                    count(_columns, s.editor_tableColumns),
                  ],
                ),
              if (field != null)
                TextField(
                  controller: _value,
                  autofocus: true,
                  decoration: InputDecoration(labelText: field),
                ),
              if (element == ComposerElement.wrap)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: TextField(
                    controller: _attributes,
                    decoration: InputDecoration(
                      labelText: s.editor_wrapAttributes,
                    ),
                  ),
                ),
              if (element == ComposerElement.policy)
                for (final (controller, label) in [
                  (_version, s.editor_policyVersion),
                  (_renew, s.editor_policyRenew),
                  (_accept, s.editor_policyAccept),
                ])
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: TextField(
                      controller: controller,
                      keyboardType: controller == _accept
                          ? null
                          : TextInputType.number,
                      decoration: InputDecoration(labelText: label),
                    ),
                  ),
              if (element != ComposerElement.timezones) ...[
                if (field != null || table) const SizedBox(height: 12),
                TextField(
                  controller: _body,
                  autofocus: field == null && !table,
                  minLines: element == ComposerElement.inlineMath ? 1 : 3,
                  maxLines: switch (element) {
                    ComposerElement.inlineMath => 1,
                    ComposerElement.math => 3,
                    _ => 8,
                  },
                  onChanged: table || math ? (_) => setState(() {}) : null,
                  decoration: InputDecoration(
                    labelText: table
                        ? s.editor_tablePaste
                        : math
                        ? 'LaTeX'
                        : s.toolbar_calloutPlaceholder,
                    hintText: math ? 'E=mc^2' : null,
                  ),
                ),
              ],
              if (math)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: SizedBox(
                    height: 64,
                    child: _body.text.trim().isEmpty
                        ? null
                        : SingleChildScrollView(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Math.tex(
                                _body.text,
                                onErrorFallback: (_) =>
                                    Text(s.editor_formulaInvalid),
                              ),
                            ),
                          ),
                  ),
                ),
              if (option != null)
                CheckboxListTile(
                  title: Text(option),
                  value: _option,
                  onChanged: (v) => setState(() => _option = v ?? false),
                  contentPadding: EdgeInsets.zero,
                ),
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.common_cancel),
        ),
        FilledButton(onPressed: _submit, child: Text(s.common_confirm)),
      ],
    );
  }
}

class _DiagramDialog extends StatefulWidget {
  const _DiagramDialog(this.element, this.selected);
  final ComposerElement element;
  final String selected;

  @override
  State<_DiagramDialog> createState() => _DiagramDialogState();
}

class _DiagramDialogState extends State<_DiagramDialog> {
  bool get _graphviz => widget.element == ComposerElement.graphviz;
  String _engine = DiagramRenderer.graphvizEngines.first;
  late final _body = TextEditingController.fromValue(_initialValue());

  TextEditingValue _initialValue() {
    final text = widget.selected.isNotEmpty
        ? widget.selected
        : _graphviz
        ? 'digraph G {\n  A -> B\n  A -> C\n  B -> D\n  C -> D\n}'
        : 'flowchart LR\n  A --> B{B}\n  B --> C\n  B --> D';
    return TextEditingValue(
      text: text,
      selection: TextSelection(
        baseOffset: widget.selected.isEmpty ? 0 : text.length,
        extentOffset: text.length,
      ),
    );
  }

  @override
  void dispose() {
    _body.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _body.text.trimRight();
    final engine = _engine == 'dot' ? '' : ' engine=$_engine';
    Navigator.pop(
      context,
      _graphviz
          ? '[graphviz$engine]\n$text\n[/graphviz]'
          : fencedCode(text, 'mermaid'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final text = _body.text;
    return AlertDialog(
      title: Text(widget.element.label(s)),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_graphviz) ...[
                AppDropdownFormField<String>(
                  initialValue: _engine,
                  decoration: InputDecoration(
                    labelText: s.editor_diagramEngine,
                  ),
                  items: [
                    for (final engine in DiagramRenderer.graphvizEngines)
                      AppDropdownItem(value: engine, label: engine),
                  ],
                  onChanged: (engine) {
                    if (engine != null) setState(() => _engine = engine);
                  },
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: _body,
                autofocus: true,
                minLines: 5,
                maxLines: 5,
                autocorrect: false,
                enableSuggestions: false,
                smartDashesType: SmartDashesType.disabled,
                smartQuotesType: SmartQuotesType.disabled,
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(fontFamily: 'monospace'),
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(hintText: s.editor_diagramSource),
              ),
              const SizedBox(height: 12),
              DiagramPreview(
                source: text,
                engine: _graphviz ? _engine : null,
                showSourceButton: false,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.common_cancel),
        ),
        FilledButton(
          onPressed: text.trim().isEmpty ? null : _submit,
          child: Text(s.common_confirm),
        ),
      ],
    );
  }
}
