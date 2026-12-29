/// 日期、时间段、时区、重复与倒计时。活动表单共用日期范围和时区校验。
///
/// 用途:
/// - 插入菜单「日期时间」→ 空初值弹本对话框 → 确认插入 date 原子;
/// - 编辑器内单击 date chip → 现值弹本对话框 → 确认 replaceAtomAt。
///
/// controller 归本 State 所有(对话框退场动画期存活 —— 外部 pop 后
/// 立即 dispose 会崩,见 rich_composer_editor 的 _MarkdownInputDialog)。
library;

import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show LocalDateRun, PluginBlockNode;

import '../../../l10n/s.dart';
import '../../../utils/dialog_utils.dart';
import '../../../utils/time_utils.dart';

/// 弹日期编辑对话框。返回新 [LocalDateRun];取消返回 null。
Future<LocalDateRun?> showLocalDateEditDialog(
  BuildContext context, {
  LocalDateRun? initial,
}) {
  return showAppDialog<LocalDateRun>(
    context: context,
    builder: (ctx) => _LocalDateEditDialog(initial: initial),
  );
}

Future<String?> showComposerEventDialog(
  BuildContext context,
  String selected, {
  PluginBlockNode? initial,
}) {
  final attrs = initial?.attributes;
  final start = attrs?['start']?.split(' ');
  final end = attrs?['end']?.split(' ');
  return showAppDialog<String>(
    context: context,
    builder: (_) => _LocalDateEditDialog(
      eventBody: initial?.body ?? selected,
      eventBlock: initial,
      initial: start == null ? null : LocalDateRun(
        date: start.first,
        time: start.elementAtOrNull(1),
        endDate: end?.first,
        endTime: end?.elementAtOrNull(1),
        timezone: attrs?['timezone'],
        fallbackText: start.join(' '),
      ),
    ),
  );
}

class _LocalDateEditDialog extends StatefulWidget {
  const _LocalDateEditDialog({this.initial, this.eventBody, this.eventBlock});
  final PluginBlockNode? eventBlock;
  final String? eventBody;
  bool get event => eventBody != null;

  final LocalDateRun? initial;

  @override
  State<_LocalDateEditDialog> createState() => _LocalDateEditDialogState();
}

class _LocalDateEditDialogState extends State<_LocalDateEditDialog> {
  static final _forbiddenControlChars = RegExp(r'["\r\n\[\]]');
  static final _timePattern = RegExp(r'^(\d{1,2}):(\d{2})(?::(\d{2}))?$');

  late DateTime _date;
  FluxTime? _time;
  late final TextEditingController _timezoneController;
  late bool _countdown;
  bool _timeChanged = false;
  late final TextEditingController _endDateController;
  late final TextEditingController _endTimeController;
  late bool _range;
  final _name = TextEditingController();
  final _location = TextEditingController();
  final _limit = TextEditingController();
  final _groups = TextEditingController();
  late final _description = TextEditingController(text: widget.eventBody);
  late final TextEditingController _recurring;
  late final TextEditingController _zones;
  late final TextEditingController _format;
  List<String> get _zoneList => _zones.text
      .split(RegExp(r'[,，|]'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toSet()
      .toList();
  String? _timezoneError;
  String? _rangeError;

  AppLocalizations _l10n(BuildContext context) =>
      context.findAncestorWidgetOfExactType<TranslationProvider>() != null
      ? context.l10n
      : t;

  @override
  void initState() {
    super.initState();
    final init = widget.initial;
    final attrs = widget.eventBlock?.attributes;
    _name.text = attrs?['name'] ?? '';
    _location.text = attrs?['location'] ?? '';
    _groups.text = attrs?['allowedGroups'] ?? '';
    _limit.text = attrs?['maxAttendees'] ?? '';
    // 日期 token 是无时区的日历日期，不按 UTC 时间戳解析。
    final parts = (init?.date ?? '').split('-').map(int.tryParse).toList();
    _date = parts.length == 3 && parts.every((v) => v != null)
        ? DateTime(parts[0]!, parts[1]!, parts[2]!)
        : DateTime.now();
    _range = init?.endDate != null;
    _recurring = TextEditingController(text: init?.recurring);
    _zones = TextEditingController(text: init?.timezones.join(', '));
    _format = TextEditingController(text: init?.format);
    _endDateController = TextEditingController(text: init?.endDate);
    _endTimeController = TextEditingController(text: init?.endTime);
    final rawTime = init?.time?.trim();
    if (rawTime != null && rawTime.isNotEmpty) {
      final match = _timePattern.firstMatch(rawTime);
      if (match != null) {
        final h = int.tryParse(match.group(1)!);
        final m = int.tryParse(match.group(2)!);
        if (h != null && m != null && h >= 0 && h <= 23 && m >= 0 && m <= 59) {
          _time = FluxTime(hour: h, minute: m);
        }
      }
    }
    _timezoneController = TextEditingController(
      // 默认作者 IANA 时区，避免 Windows 中文环境产生非标准时区名导致导出失败。
      text: init == null ? TimeUtils.localTimezone : init.timezone ?? '',
    );
    _countdown = init?.countdown ?? false;
  }

  @override
  void dispose() {
    _name.dispose();
    _location.dispose();
    _limit.dispose();
    _groups.dispose();
    _description.dispose();
    _recurring.dispose();
    _zones.dispose();
    _format.dispose();
    _timezoneController.dispose();
    _endDateController.dispose();
    _endTimeController.dispose();
    super.dispose();
  }

  String get _dateStr => TimeUtils.formatIsoDate(_date);

  String? get _timeStr => !_timeChanged && widget.initial != null
      ? widget.initial!.time
      : _time == null
      ? null
      : '${_time!.hour.toString().padLeft(2, '0')}:'
            '${_time!.minute.toString().padLeft(2, '0')}';

  Future<void> _pickDate() async {
    final firstDate = DateTime(math.min(2000, _date.year), 1, 1);
    final lastDate = DateTime(math.max(2100, _date.year), 12, 31);
    final initialDate = _date.isBefore(firstDate)
        ? firstDate
        : _date.isAfter(lastDate)
        ? lastDate
        : _date;
    final picked = await showAppDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: firstDate,
      lastDate: lastDate,
    );
    if (picked != null && mounted) {
      setState(() {
        _date = picked;
        _rangeError = null;
      });
    }
  }

  Future<void> _pickTime() async {
    final picked = await showAppTimePicker(
      context: context,
      initialTime: _time ?? const FluxTime(hour: 12, minute: 0),
    );
    if (picked != null && mounted) {
      setState(() {
        _time = picked;
        _timeChanged = true;
        _rangeError = null;
      });
    }
  }

  DateTime? _parseEndDate() {
    final value = _endDateController.text.trim();
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) return null;
    final parts = value.split('-').map(int.parse).toList();
    final date = DateTime(parts[0], parts[1], parts[2]);
    if (date.year != parts[0] ||
        date.month != parts[1] ||
        date.day != parts[2]) {
      return null;
    }
    return date;
  }

  int? _parseTimeSeconds(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final match = _timePattern.firstMatch(trimmed);
    if (match == null) return null;
    final h = int.tryParse(match.group(1)!);
    final m = int.tryParse(match.group(2)!);
    final s = match.group(3) == null ? 0 : int.tryParse(match.group(3)!);
    if (h == null ||
        m == null ||
        s == null ||
        h < 0 ||
        h > 23 ||
        m < 0 ||
        m > 59 ||
        s < 0 ||
        s > 59) {
      return null;
    }
    return h * 3600 + m * 60 + s;
  }

  LocalDateRun _build() {
    final init = widget.initial;
    final tz = _timezoneController.text
        .replaceAll(_forbiddenControlChars, '')
        .trim();
    return LocalDateRun(
      date: _dateStr,
      time: _timeStr,
      timezone: tz.isEmpty ? null : tz,
      timezones: _zoneList,
      format: _format.text.trim().isEmpty ? null : _format.text.trim(),
      displayedTimezone: init?.displayedTimezone,
      countdown: _countdown,
      countdownRaw: _countdown == init?.countdown
          ? init?.countdownRaw
          : (_countdown ? 'true' : 'false'),
      recurring: _recurring.text.trim().isEmpty ? null : _recurring.text.trim(),
      endDate: _range ? _endDateController.text.trim() : null,
      endTime: !_range || _endTimeController.text.trim().isEmpty
          ? null
          : _endTimeController.text.trim(),
      range: _range ? init?.range : null,
      // 编辑态显示文本:无服务端预渲染,拼本地可读串
      fallbackText: _timeStr == null ? _dateStr : '$_dateStr $_timeStr',
    );
  }

  void _submit() {
    final l10n = _l10n(context);
    final tz = _timezoneController.text.trim();
    if ((tz.isNotEmpty && !TimeUtils.isValidTimezone(tz)) ||
        _zoneList.any((zone) => !TimeUtils.isValidTimezone(zone))) {
      setState(() => _timezoneError = l10n.editor_invalidTimezone);
      return;
    }
    final repeat = _recurring.text.trim();
    if (repeat.isNotEmpty &&
        repeat != widget.initial?.recurring &&
        !RegExp(r'^[1-9]\d*\.(?:days|weeks|months|years)$').hasMatch(repeat)) {
      setState(() => _timezoneError = l10n.editor_invalidElement);
      return;
    }
    if (_range) {
      final endDate = _parseEndDate();
      final endTimeRaw = _endTimeController.text.trim();
      final endTimeSec = endTimeRaw.isEmpty
          ? null
          : _parseTimeSeconds(endTimeRaw);
      if (endDate == null || (endTimeRaw.isNotEmpty && endTimeSec == null)) {
        setState(() => _rangeError = l10n.editor_invalidDateRange);
        return;
      }
      final startDate = DateTime(_date.year, _date.month, _date.day);
      if (endDate.isBefore(startDate)) {
        setState(() => _rangeError = l10n.editor_invalidDateRange);
        return;
      }
      if (endDate == startDate) {
        final startTimeSec = _parseTimeSeconds(_timeStr);
        if (startTimeSec != null &&
            endTimeSec != null &&
            endTimeSec < startTimeSec) {
          setState(() => _rangeError = l10n.editor_invalidDateRange);
          return;
        }
      }
    }
    final date = _build();
    if (!widget.event) {
      Navigator.pop(context, date);
      return;
    }
    final groups = _groups.text
        .split(RegExp(r'[,，]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet();
    final limit = _limit.text.trim();
    if ((limit.isNotEmpty && (int.tryParse(limit) ?? 0) < 1) ||
        groups.any((e) => RegExp(r'[\s=]').hasMatch(e)) ||
        (date.time == null && date.endTime != null)) {
      setState(() => _timezoneError = l10n.editor_invalidElement);
      return;
    }
    final allDay = date.time == null;
    final attributes = {
      'start': allDay ? date.date : '${date.date} ${date.time}',
      if (date.endDate != null)
        'end': allDay
            ? date.endDate!
            : '${date.endDate} ${date.endTime ?? '23:59'}',
      if (allDay) 'allDay': 'true',
      'timezone': date.timezone ?? TimeUtils.localTimezone,
      'status': groups.isEmpty ? 'public' : 'private',
      if (groups.isNotEmpty) 'allowedGroups': groups.join(','),
      if (_name.text.trim().isNotEmpty) 'name': _name.text.trim(),
      if (_location.text.trim().isNotEmpty) 'location': _location.text.trim(),
      if (limit.isNotEmpty) 'maxAttendees': limit,
    };
    final event = widget.eventBlock;
    if (event != null) {
      final previous = widget.initial;
      final options = <String, String?>{
        if (date.date != previous?.date || date.time != previous?.time)
          'start': attributes['start'],
        if (date.endDate != previous?.endDate || date.endTime != previous?.endTime)
          'end': attributes['end'],
        if (allDay != (previous?.time == null)) 'allDay': attributes['allDay'],
        if (date.timezone != previous?.timezone) 'timezone': date.timezone,
        if (_groups.text != (event.attributes['allowedGroups'] ?? '')) ...{
          'allowedGroups': attributes['allowedGroups'],
          'status': attributes['status'],
        },
        for (final key in ['name', 'location', 'maxAttendees'])
          key: attributes[key],
      };
      Navigator.pop(context, event.updateSource(options, body: _description.text));
      return;
    }
    final attrs = attributes.entries
        .map((e) => '${e.key}="${e.value}"')
        .join(' ');
    final body = _description.text.trim();
    Navigator.pop(
      context,
      '[event $attrs]\n${body.isEmpty ? '' : '$body\n'}[/event]',
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = _l10n(context);
    final scheme = FluxTheme.of(context).colorScheme;
    final hasTime = _timeStr != null && _timeStr!.trim().isNotEmpty;
    return FluxAlertDialog(
      title: Text(widget.event ? l10n.editor_event : l10n.editor_dateTime),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.event)
              for (final (controller, label) in [
                (_name, l10n.editor_eventName),
                (_location, l10n.editor_eventLocation),
                (_groups, l10n.editor_eventGroups),
                (_limit, l10n.editor_eventLimit),
                (_description, l10n.editor_eventDescription),
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: FluxTextField(
                    controller: controller,
                    maxLines: controller == _description ? 4 : 1,
                    minLines: controller == _description ? 2 : 1,
                    keyboardType: controller == _limit
                        ? TextInputType.number
                        : null,
                    inputFormatters: controller == _description
                        ? null
                        : [
                            FilteringTextInputFormatter.deny(
                              _forbiddenControlChars,
                            ),
                          ],
                    decoration: FluxInputDecoration(
                      labelText: label,
                      isDense: true,
                    ),
                  ),
                ),
            Row(
              children: [
                Expanded(
                  child: FluxButton(
                    variant: FluxButtonVariant.outlined,
                    icon: AppIcon(AppIcons.calendar, size: 16),
                    onPressed: _pickDate,
                    child: Text(_dateStr),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FluxButton(
                    variant: FluxButtonVariant.outlined,
                    icon: AppIcon(AppIcons.clock, size: 16),
                    onPressed: _pickTime,
                    child: Text(_timeStr ?? l10n.editor_dateAllDay),
                  ),
                ),
                if (hasTime)
                  FluxIconButton(
                    label: l10n.editor_clearTime,
                    icon: AppIcon(AppIcons.close, size: 16),
                    onPressed: () => setState(() {
                      _time = null;
                      _timeChanged = true;
                      _rangeError = null;
                    }),
                  ),
              ],
            ),
            FluxCheckboxRow(
              value: _range,
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(l10n.editor_endDate),
              controlPosition: FluxControlPosition.leading,
              onChanged: (value) => setState(() {
                _range = value;
                if (_range && _endDateController.text.isEmpty) {
                  _endDateController.text = _dateStr;
                }
                _rangeError = null;
              }),
            ),
            if (_range) ...[
              const SizedBox(height: 12),
              FluxTextField(
                controller: _endDateController,
                inputFormatters: [
                  FilteringTextInputFormatter.deny(_forbiddenControlChars),
                ],
                onChanged: (_) {
                  if (_rangeError != null) setState(() => _rangeError = null);
                },
                decoration: FluxInputDecoration(
                  labelText: '${l10n.editor_endDate} (YYYY-MM-DD)',
                ),
              ),
              FluxTextField(
                controller: _endTimeController,
                inputFormatters: [
                  FilteringTextInputFormatter.deny(_forbiddenControlChars),
                ],
                onChanged: (_) {
                  if (_rangeError != null) setState(() => _rangeError = null);
                },
                decoration: FluxInputDecoration(
                  labelText: '${l10n.editor_endTime} (HH:mm)',
                ),
              ),
              if (_rangeError != null) ...[
                const SizedBox(height: 6),
                Text(
                  _rangeError!,
                  style: FluxTheme.of(context).textTheme.bodySmall
                      ?.copyWith(color: scheme.error),
                ),
              ],
            ],
            const SizedBox(height: 12),
            FluxTextField(
              controller: _timezoneController,
              inputFormatters: [
                FilteringTextInputFormatter.deny(_forbiddenControlChars),
              ],
              onChanged: (_) {
                if (_timezoneError != null) {
                  setState(() => _timezoneError = null);
                }
              },
              decoration: FluxInputDecoration(
                labelText: l10n.editor_timezone,
                hintText: 'Asia/Shanghai',
                errorText: _timezoneError,
                isDense: true,
              ),
            ),
            const SizedBox(height: 4),
            if (!widget.event)
              for (final (controller, label) in [
                (_zones, l10n.editor_zones),
                (_recurring, l10n.editor_repeat),
                (_format, l10n.editor_dateFormat),
              ])
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: FluxTextField(
                    controller: controller,
                    inputFormatters: [
                      FilteringTextInputFormatter.deny(_forbiddenControlChars),
                    ],
                    decoration: FluxInputDecoration(
                      labelText: label,
                      isDense: true,
                    ),
                    onChanged: (_) {
                      if (_timezoneError != null) {
                        setState(() => _timezoneError = null);
                      }
                    },
                  ),
                ),
            if (!widget.event)
              FluxCheckboxRow(
                value: _countdown,
                onChanged: (v) => setState(() => _countdown = v),
                title: Text(
                  l10n.editor_countdown,
                  style: const TextStyle(fontSize: 14),
                ),
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlPosition: FluxControlPosition.leading,
              ),
          ],
        ),
      ),
      actions: [
        FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.common_cancel),
        ),
        FluxButton(onPressed: _submit, child: Text(l10n.composer_toolsApply)),
      ],
    );
  }
}
