import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/widgets.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/editor.dart' show serializeLocalDate;
import 'package:fluxdo_render/fluxdo_render.dart' show PluginBlockNode;
import 'package:shared_preferences/shared_preferences.dart';

import '../../l10n/s.dart';
import '../../services/diagram_renderer.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/time_utils.dart';
import 'calendar_dates_field.dart';
import 'composer_elements.dart';
import 'composer_target.dart';
import 'diagram_preview.dart';
import 'plugin_block_options.dart';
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
String? composerTable(String data, int rows, int columns, String columnLabel) =>
    (_ComposerTable.parse(data) ?? _ComposerTable(rows, columns)).markdown(
      columnLabel,
    );

class _ComposerTable {
  const _ComposerTable(this.rows, this.columns, [this.cells = const []]);

  static const maxRows = 100;
  static const maxColumns = 30;

  // 行数只计数据行。只有表头时，也会补出一行供填写。
  final int rows;
  final int columns;
  final List<List<String>> cells;

  bool get validRows => rows >= 1 && rows <= maxRows;
  bool get validColumns => columns >= 1 && columns <= maxColumns;

  static _ComposerTable? parse(String data) {
    if (data.trim().isEmpty) return null;
    final cells = data
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceFirst(RegExp(r'\n+$'), '')
        .split('\n')
        .map((line) => line.split('\t'))
        .toList();
    final columns = cells.fold<int>(
      0,
      (max, row) => row.length > max ? row.length : max,
    );
    return _ComposerTable(
      cells.length > 1 ? cells.length - 1 : 1,
      columns,
      cells,
    );
  }

  String? markdown(String columnLabel) {
    if (!validRows || !validColumns) return null;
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
}

Future<String?> composeElement(
  BuildContext context,
  ComposerElement element,
  String selected, {
  PluginBlockNode? initial,
  DateTime? addForDay,
  bool saveToPost = false,
}) async {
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
      return showComposerEventDialog(context, selected, initial: initial);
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
    case ComposerElement.imageGrid:
    case ComposerElement.carousel:
      final mode = element == ComposerElement.carousel ? ' mode=carousel' : '';
      return '[grid$mode]\n$selected\n[/grid]';
    case ComposerElement.table:
    case ComposerElement.customTable:
      return showAppDialog<String>(
        context: context,
        builder: (_) =>
            _TableDialog(element.label(s), initial?.body ?? selected),
      );
    case ComposerElement.codeBlock:
    case ComposerElement.details:
    case ComposerElement.math:
    case ComposerElement.inlineMath:
    case ComposerElement.wrap:
    case ComposerElement.policy:
    case ComposerElement.calendar:
      final prefs = element == ComposerElement.codeBlock
          ? await SharedPreferences.getInstance()
          : null;
      if (!context.mounted) return null;
      return showAppDialog<String>(
        context: context,
        builder: (context) => _ElementDialog(
          element,
          selected,
          prefs,
          initial,
          addForDay,
          saveToPost,
        ),
      );
  }
}

class _TableDialog extends StatefulWidget {
  const _TableDialog(this.title, this.selected);

  final String title;
  final String selected;

  @override
  State<_TableDialog> createState() => _TableDialogState();
}

class _TableDialogState extends State<_TableDialog> {
  final _rows = TextEditingController(text: '2');
  final _columns = TextEditingController(text: '2');
  late final _body = TextEditingController(text: widget.selected);
  final _rowsFocus = FocusNode();
  final _columnsFocus = FocusNode();
  final _bodyFocus = FocusNode();
  late _ComposerTable? _pasted = _ComposerTable.parse(widget.selected);
  bool _validateCounts = false;

  _ComposerTable get _table =>
      _pasted ??
      _ComposerTable(
        int.tryParse(_rows.text.trim()) ?? 0,
        int.tryParse(_columns.text.trim()) ?? 0,
      );

  @override
  void dispose() {
    _rows.dispose();
    _columns.dispose();
    _body.dispose();
    _rowsFocus.dispose();
    _columnsFocus.dispose();
    _bodyFocus.dispose();
    super.dispose();
  }

  void _submit() {
    final table = _table;
    final result = table.markdown(context.l10n.editor_tableColumn);
    if (result != null) {
      Navigator.pop(context, result);
      return;
    }
    setState(() => _validateCounts = true);
    fluxFocusInvalidField(
      _pasted != null
          ? _bodyFocus
          : !table.validRows
          ? _rowsFocus
          : _columnsFocus,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = FluxTheme.of(context);
    final table = _table;
    final pasted = _pasted != null;
    final rowsError = table.validRows
        ? null
        : s.editor_tableRowRange(_ComposerTable.maxRows);
    final columnsError = table.validColumns
        ? null
        : s.editor_tableColumnRange(_ComposerTable.maxColumns);
    Widget count(
      TextEditingController controller,
      FocusNode focus,
      String label,
      String? error,
    ) => Expanded(
      child: FluxTextField(
        controller: controller,
        focusNode: focus,
        keyboardType: TextInputType.number,
        onChanged: (_) {
          if (_validateCounts) setState(() {});
        },
        decoration: FluxInputDecoration(
          labelText: label,
          floatingLabelBehavior: FluxLabelBehavior.inside,
          errorText: _validateCounts ? error : null,
        ),
      ),
    );

    return FluxAlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (pasted)
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              s.editor_tableSize(table.rows, table.columns),
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                          Text(
                            s.editor_tableHeader,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    FluxButton(
                      variant: FluxButtonVariant.plain,
                      onPressed: () {
                        _body.clear();
                        setState(() => _pasted = null);
                      },
                      child: Text(s.common_clear),
                    ),
                  ],
                )
              else
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    count(_rows, _rowsFocus, s.editor_tableRows, rowsError),
                    const SizedBox(width: 12),
                    count(
                      _columns,
                      _columnsFocus,
                      s.editor_tableColumns,
                      columnsError,
                    ),
                  ],
                ),
              const SizedBox(height: 12),
              FluxTextField(
                controller: _body,
                focusNode: _bodyFocus,
                minLines: 3,
                maxLines: 8,
                onChanged: (value) =>
                    setState(() => _pasted = _ComposerTable.parse(value)),
                decoration: FluxInputDecoration(
                  labelText: pasted
                      ? s.editor_tableSource
                      : s.editor_tablePaste,
                  floatingLabelBehavior: FluxLabelBehavior.inside,
                  errorText: pasted ? rowsError ?? columnsError : null,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: () => Navigator.pop(context),
          child: Text(s.common_cancel),
        ),
        FluxButton(onPressed: _submit, child: Text(s.composer_toolsInsert)),
      ],
    );
  }
}

class _ElementDialog extends StatefulWidget {
  const _ElementDialog(
    this.element,
    this.selected,
    this.prefs,
    this.initial,
    this.addForDay,
    this.saveToPost,
  );
  final DateTime? addForDay;
  final bool saveToPost;
  final ComposerElement element;
  final String selected;
  final SharedPreferences? prefs;
  final PluginBlockNode? initial;
  @override
  State<_ElementDialog> createState() => _ElementDialogState();
}

class _ElementDialogState extends State<_ElementDialog> {
  ComposerElement get element => widget.element;
  Map<String, String> get _attrs => widget.initial?.attributes ?? const {};
  late final _value = TextEditingController(
    text: switch (element) {
      ComposerElement.codeBlock => widget.prefs?.getString(_lastLanguage),
      ComposerElement.wrap => 'box',
      ComposerElement.calendar =>
        widget.initial == null
            ? TimeUtils.localTimezone
            : _attrs['defaultTimezone'],
      ComposerElement.policy => _attrs['groups'],
      _ => '',
    },
  );
  late final _version = TextEditingController(text: _attrs['version'] ?? '1');
  late final _renew = TextEditingController(text: _attrs['renew']);
  late final _accept = TextEditingController(text: _attrs['accept']);
  late String _calendarType =
      _attrs['type'] ??
      (widget.initial == null && widget.selected.isNotEmpty
          ? 'static'
          : 'dynamic');
  late String _view = _attrs['defaultView'] ?? '';
  late bool _weekends = _attrs['weekends'] != 'false';
  final _attributes = TextEditingController();
  late final _body = TextEditingController(text: _initialBody());

  String _initialBody() {
    final body = widget.initial?.body ?? widget.selected;
    final day = widget.addForDay;
    if (day == null ||
        element != ComposerElement.calendar ||
        _calendarType != 'static') {
      return body;
    }
    final tag = calendarDateTag(day, _attrs['defaultTimezone']);
    return body.isEmpty ? tag : '$tag\n$body';
  }

  bool _option = false;
  String? _error;
  late final _policyFocus = {
    for (final field in [_value, _version, _renew, _accept]) field: FocusNode(),
  };
  Map<TextEditingController, String>? _policyErrors;

  Set<String> get _policyGroups => _value.text
      .split(RegExp(r'[,，]'))
      .map((g) => g.trim())
      .where((g) => g.isNotEmpty)
      .toSet();

  Map<TextEditingController, String> _validatePolicy() {
    final s = context.l10n;
    final groups = _policyGroups;
    final renew = _renew.text.trim();
    final reserved = RegExp(r'["\[\]\r\n]');
    return {
      if (groups.isEmpty)
        _value: s.editor_policyGroupsRequired
      else if (reserved.hasMatch(_value.text) ||
          groups.any((g) => RegExp(r'[\s=]').hasMatch(g)))
        _value: s.editor_invalidPolicyGroups,
      if ((int.tryParse(_version.text.trim(), radix: 10) ?? 0) < 1)
        _version: s.editor_invalidPolicyVersion,
      if (renew.isNotEmpty && (int.tryParse(renew, radix: 10) ?? 0) < 1)
        _renew: s.editor_invalidPolicyRenew,
      if (reserved.hasMatch(_accept.text))
        _accept: s.editor_invalidPolicyAccept,
    };
  }

  void _revalidatePolicy(String _) {
    if (_policyErrors == null) return;
    final next = _validatePolicy();
    if (!mapEquals(next, _policyErrors)) setState(() => _policyErrors = next);
  }

  @override
  void dispose() {
    if (element == ComposerElement.policy) {
      for (final node in _policyFocus.values) {
        node.dispose();
      }
    }
    _value.dispose();
    _version.dispose();
    _renew.dispose();
    _accept.dispose();
    _attributes.dispose();
    _body.dispose();
    super.dispose();
  }

  /// 已有标签的缺省选项保持缺省，不在仅修改一项时重写整段 BBCode。
  String _pluginResult(Map<String, String?> options, String body) {
    final initial = widget.initial;
    if (initial != null) return initial.updateSource(options, body: body);
    final attrs = [
      for (final entry in options.entries)
        if (entry.value != null) ' ${entry.key}="${entry.value}"',
    ].join();
    return '[${element.name}$attrs]\n${body.isEmpty ? '' : '$body\n'}[/${element.name}]';
  }

  String? _buildResult(AppLocalizations s) {
    final value = _value.text.trim();
    final body = _body.text;
    final content = body.isEmpty ? s.toolbar_calloutPlaceholder : body;
    if (RegExp(r'["\[\]\r\n]').hasMatch(value)) return null;
    switch (element) {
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
        final version = int.parse(_version.text.trim(), radix: 10);
        final renew = _renew.text.trim();
        final accept = _accept.text.trim();
        return _pluginResult({
          if (value != _attrs['groups']) 'groups': _policyGroups.join(','),
          if (widget.initial == null ||
              _attrs.containsKey('version') ||
              version != 1)
            'version': '$version',
          'renew': renew.isEmpty ? null : renew,
          'accept': accept.isEmpty ? null : accept,
        }, widget.initial == null ? content : body);
      case ComposerElement.calendar:
        return _pluginResult({
          'defaultTimezone': value.isEmpty ? null : value,
          if (_calendarType != 'dynamic' || _attrs.containsKey('type'))
            'type': _calendarType,
          'defaultView': _view.isEmpty ? null : _view,
          if (!_weekends || _attrs.containsKey('weekends'))
            'weekends': '$_weekends',
        }, body);
      default:
        return null;
    }
  }

  void _submit() {
    final s = context.l10n;
    if (element == ComposerElement.policy) {
      final errors = _validatePolicy();
      if (errors.isNotEmpty) {
        setState(() => _policyErrors = errors);
        fluxFocusInvalidField(_policyFocus[errors.keys.first]!);
        return;
      }
    }
    if (element == ComposerElement.calendar &&
        _value.text.trim().isNotEmpty &&
        !TimeUtils.isValidTimezone(_value.text)) {
      setState(() => _error = s.editor_invalidTimezone);
      return;
    }
    final result = _buildResult(s);
    if (result == null) {
      setState(() => _error = s.editor_invalidElement);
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
    final field = switch (element) {
      ComposerElement.details => s.editor_detailsTitle,
      ComposerElement.codeBlock => s.editor_language,
      ComposerElement.wrap => s.editor_wrapName,
      ComposerElement.calendar => s.editor_timezone,
      ComposerElement.policy => s.editor_policyGroups,
      _ => null,
    };
    final option = switch (element) {
      ComposerElement.details => s.editor_open,
      ComposerElement.wrap => s.editor_inline,
      _ => null,
    };
    Widget choice(
      String title,
      String value,
      Map<String, String> options,
      ValueChanged<String> change,
    ) => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: FluxDropdownFormField<String>(
        initialValue: value,
        label: title,
        items: [
          for (final entry in options.entries)
            FluxDropdownItem(value: entry.key, label: entry.value),
          if (!options.containsKey(value))
            FluxDropdownItem(value: value, label: value),
        ],
        onChanged: (next) {
          if (next != null) setState(() => change(next));
        },
      ),
    );
    return FluxAlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (field != null && element != ComposerElement.policy)
                FluxTextField(
                  controller: _value,
                  autofocus: element != ComposerElement.calendar,
                  onChanged: (_) {
                    if (_error != null) setState(() => _error = null);
                  },
                  decoration: FluxInputDecoration(labelText: field),
                ),
              if (element == ComposerElement.calendar) ...[
                choice(
                  s.editor_calendarType,
                  _calendarType,
                  calendarTypes(s),
                  (v) => _calendarType = v,
                ),
                choice(
                  s.editor_calendarView,
                  _view,
                  calendarViews(s),
                  (v) => _view = v,
                ),
                FluxSwitchRow(
                  title: Text(s.editor_calendarWeekends),
                  value: _weekends,
                  onChanged: (value) => setState(() => _weekends = value),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                ),
                if (_calendarType == 'static')
                  CalendarDatesField(
                    controller: _body,
                    timezone: _value,
                    initialDay: widget.addForDay,
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      s.editor_calendarReplyHint,
                      style: FluxTheme.of(context).textTheme.bodySmall,
                    ),
                  ),
              ],
              if (element == ComposerElement.wrap)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: FluxTextField(
                    controller: _attributes,
                    decoration: FluxInputDecoration(
                      labelText: s.editor_wrapAttributes,
                    ),
                  ),
                ),
              if (element == ComposerElement.policy)
                for (final (controller, label) in [
                  (_value, s.editor_policyGroups),
                  (_version, s.editor_policyVersion),
                  (_renew, s.editor_policyRenew),
                  (_accept, s.editor_policyAccept),
                ])
                  Padding(
                    padding: EdgeInsets.only(
                      top: controller == _value ? 0 : 12,
                    ),
                    child: FluxTextField(
                      controller: controller,
                      focusNode: _policyFocus[controller],
                      autofocus: controller == _value,
                      keyboardType:
                          controller == _version || controller == _renew
                          ? TextInputType.number
                          : null,
                      onChanged: _revalidatePolicy,
                      decoration: FluxInputDecoration(
                        labelText: label,
                        errorText: _policyErrors?[controller],
                      ),
                    ),
                  ),
              if (element != ComposerElement.calendar) ...[
                if (field != null) const SizedBox(height: 12),
                FluxTextField(
                  controller: _body,
                  autofocus: field == null,
                  minLines: element == ComposerElement.inlineMath ? 1 : 3,
                  maxLines: switch (element) {
                    ComposerElement.inlineMath => 1,
                    ComposerElement.math => 3,
                    _ => 8,
                  },
                  onChanged: math ? (_) => setState(() {}) : null,
                  decoration: FluxInputDecoration(
                    labelText: math ? 'LaTeX' : s.toolbar_calloutPlaceholder,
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
                FluxCheckboxRow(
                  title: Text(option),
                  value: _option,
                  onChanged: (v) => setState(() => _option = v),
                  contentPadding: EdgeInsets.zero,
                ),
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(
                    color: FluxTheme.of(context).colorScheme.error,
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: () => Navigator.pop(context),
          child: Text(s.common_cancel),
        ),
        FluxButton(
          onPressed: _submit,
          child: Text(
            widget.saveToPost ? s.editor_calendarSavePost : s.common_confirm,
          ),
        ),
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
    return FluxAlertDialog(
      title: Text(widget.element.label(s)),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_graphviz) ...[
                FluxDropdownFormField<String>(
                  initialValue: _engine,
                  label: s.editor_diagramEngine,
                  items: [
                    for (final engine in DiagramRenderer.graphvizEngines)
                      FluxDropdownItem(value: engine, label: engine),
                  ],
                  onChanged: (engine) {
                    if (engine != null) setState(() => _engine = engine);
                  },
                ),
                const SizedBox(height: 12),
              ],
              FluxTextField(
                controller: _body,
                autofocus: true,
                minLines: 5,
                maxLines: 5,
                autocorrect: false,
                enableSuggestions: false,
                smartDashesType: SmartDashesType.disabled,
                smartQuotesType: SmartQuotesType.disabled,
                style: FluxTheme.of(context).textTheme.bodyMedium
                    ?.copyWith(fontFamily: 'monospace'),
                onChanged: (_) => setState(() {}),
                decoration: FluxInputDecoration(
                  hintText: s.editor_diagramSource,
                ),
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
        FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: () => Navigator.pop(context),
          child: Text(s.common_cancel),
        ),
        FluxButton(
          onPressed: text.trim().isEmpty ? null : _submit,
          child: Text(s.common_confirm),
        ),
      ],
    );
  }
}
