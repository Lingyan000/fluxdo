import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/editor.dart' show TextBlock, serializeLocalDate;
import 'package:fluxdo_render/fluxdo_render.dart'
    show LocalDateRun, PluginBlockNode;
import 'package:fluxdo_render/semantic_editor.dart'
    show SemanticEditorProjection;
import 'package:flutter/widgets.dart';

import '../../l10n/s.dart';
import '../../services/toast_service.dart';
import '../../utils/time_utils.dart';
import 'rich_composer/local_date_edit_dialog.dart';
import 'rich_composer/semantic_composer_codec.dart';

String calendarDateTag(DateTime day, String? zone) => serializeLocalDate(
  LocalDateRun(
    date: TimeUtils.formatIsoDate(day),
    timezone: zone?.isNotEmpty == true ? zone : TimeUtils.localTimezone,
    fallbackText: '',
  ),
);

/// 静态日历按行存放标题和日期。只替换用户点选的日期，保留同一行的其他标记。
class CalendarDatesField extends StatefulWidget {
  const CalendarDatesField({
    super.key,
    required this.controller,
    required this.timezone,
    this.initialDay,
  });
  final TextEditingController timezone;
  final DateTime? initialDay;

  final TextEditingController controller;

  @override
  State<CalendarDatesField> createState() => _CalendarDatesFieldState();
}

class _CalendarLine {
  _CalendarLine(String raw) {
    final start =
        PluginBlockNode.dateTags(raw).firstOrNull?.start ?? raw.length;
    title = raw.substring(0, start).trimRight();
    suffix = raw.substring(title.length);
  }

  late String title;
  late String suffix;
  Iterable<RegExpMatch> get dates => PluginBlockNode.dateTags(suffix);
  String get raw =>
      title.isNotEmpty && !title.endsWith(' ') && suffix.startsWith('[')
      ? '$title $suffix'
      : '$title$suffix';
}

class _CalendarDatesFieldState extends State<CalendarDatesField> {
  late final _rows = [
    if (widget.controller.text.isNotEmpty)
      for (final line in widget.controller.text.split('\n'))
        _CalendarLine(line),
  ];
  final _dates = <String, LocalDateRun>{};

  void _sync() {
    widget.controller.text = _rows.map((row) => row.raw).join('\n');
  }

  Future<LocalDateRun?> _readDate(String raw) async {
    if (_dates[raw] case final cached?) return cached;
    final doc = (await SemanticComposerCodec().import(
      raw,
      guarded: false,
    )).document;
    if (doc == null) return null;
    final text = SemanticEditorProjection.project(doc).blocks
        .whereType<TextBlock>()
        .firstOrNull;
    return text?.content.toInlines().whereType<LocalDateRun>().firstOrNull;
  }

  Future<void> _edit({_CalendarLine? row, RegExpMatch? token}) async {
    final initial = token == null ? null : await _readDate(token[0]!);
    if (!mounted) return;
    if (token != null && initial == null) {
      ToastService.showError(context.l10n.editor_invalidElement);
      return;
    }
    final zone = widget.timezone.text.trim();
    final day =
        widget.initialDay ??
        TimeUtils.convertToZone(DateTime.now(), zone) ??
        DateTime.now();
    final date = await showLocalDateEditDialog(
      context,
      initial:
          initial ??
          LocalDateRun(
            date: TimeUtils.formatIsoDate(day),
            timezone: zone.isEmpty ? TimeUtils.localTimezone : zone,
            fallbackText: '',
          ),
    );
    if (!mounted || date == null) return;
    final tag = serializeLocalDate(date);
    if (initial != null && tag == serializeLocalDate(initial)) return;
    _dates[tag] = date;
    setState(() {
      if (row == null) {
        _rows.add(_CalendarLine(tag));
      } else if (token == null) {
        row.suffix = ' $tag';
      } else {
        row.suffix = row.suffix.replaceRange(token.start, token.end, tag);
      }
      _sync();
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final row in _rows)
          if (row.raw.trim().isNotEmpty)
            Padding(
              key: ObjectKey(row),
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: FluxTextFormField(
                          initialValue: row.title,
                          autofocus:
                              widget.initialDay != null && row == _rows.first,
                          decoration: FluxInputDecoration(
                            labelText: s.editor_eventName,
                          ),
                          onChanged: (value) {
                            row.title = value;
                            _sync();
                          },
                        ),
                      ),
                      FluxIconButton(
                        label: s.common_delete,
                        onPressed: () => setState(() {
                          _rows.remove(row);
                          _sync();
                        }),
                        icon: AppIcon(AppIcons.trash),
                      ),
                    ],
                  ),
                  if (row.dates.isEmpty)
                    FluxButton(
                      variant: FluxButtonVariant.plain,
                      onPressed: () => _edit(row: row),
                      child: Text(s.editor_calendarAddDate),
                    ),
                  for (final token in row.dates)
                    FluxButton(
                      variant: FluxButtonVariant.plain,
                      onPressed: () => _edit(row: row, token: token),
                      icon: AppIcon(AppIcons.calendar),
                      child: Text(_calendarDateLabel(token[0]!, s)),
                    ),
                ],
              ),
            ),
        FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: () => _edit(),
          icon: AppIcon(AppIcons.add),
          child: Text(s.editor_calendarAddDate),
        ),
      ],
    );
  }
}

String _calendarDateLabel(String source, AppLocalizations s) {
  final values = RegExp(r'\d{4}-\d{2}-\d{2}|\d{1,2}:\d{2}(?::\d{2})?')
      .allMatches(source)
      .map((match) => match[0]!);
  return values.isEmpty ? s.editor_dateTime : values.join(' ');
}
