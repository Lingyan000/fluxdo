/// 本地日期编辑对话框(官方 local-dates-create modal 的精简版):
/// 日期 + 可选时间 + 时区 + 倒计时开关。
///
/// 用途:
/// - 插入菜单「日期时间」→ 空初值弹本对话框 → 确认插入 date 原子;
/// - 编辑器内单击 date chip → 现值弹本对话框 → 确认 replaceAtomAt。
///
/// controller 归本 State 所有(对话框退场动画期存活 —— 外部 pop 后
/// 立即 dispose 会崩,见 rich_composer_editor 的 _MarkdownInputDialog)。
library;

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show LocalDateRun;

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

class _LocalDateEditDialog extends StatefulWidget {
  const _LocalDateEditDialog({this.initial});

  final LocalDateRun? initial;

  @override
  State<_LocalDateEditDialog> createState() => _LocalDateEditDialogState();
}

class _LocalDateEditDialogState extends State<_LocalDateEditDialog> {
  static final _forbiddenControlChars = RegExp(r'["\r\n\[\]]');
  static final _timePattern = RegExp(r'^(\d{1,2}):(\d{2})(?::(\d{2}))?$');

  late DateTime _date;
  TimeOfDay? _time;
  late final TextEditingController _timezoneController;
  late bool _countdown;
  bool _timeChanged = false;
  late final TextEditingController _endDateController;
  late final TextEditingController _endTimeController;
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
    // 日期 token 是无时区的日历日期，不按 UTC 时间戳解析。
    final parts = (init?.date ?? '').split('-').map(int.tryParse).toList();
    _date = parts.length == 3 && parts.every((v) => v != null)
        ? DateTime(parts[0]!, parts[1]!, parts[2]!)
        : DateTime.now();
    _endDateController = TextEditingController(text: init?.endDate);
    _endTimeController = TextEditingController(text: init?.endTime);
    final rawTime = init?.time?.trim();
    if (rawTime != null && rawTime.isNotEmpty) {
      final match = _timePattern.firstMatch(rawTime);
      if (match != null) {
        final h = int.tryParse(match.group(1)!);
        final m = int.tryParse(match.group(2)!);
        if (h != null && m != null && h >= 0 && h <= 23 && m >= 0 && m <= 59) {
          _time = TimeOfDay(hour: h, minute: m);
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
    _timezoneController.dispose();
    _endDateController.dispose();
    _endTimeController.dispose();
    super.dispose();
  }

  String get _dateStr =>
      '${_date.year.toString().padLeft(4, '0')}-'
      '${_date.month.toString().padLeft(2, '0')}-'
      '${_date.day.toString().padLeft(2, '0')}';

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
    final picked = await showDatePicker(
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
    final picked = await showTimePicker(
      context: context,
      initialTime: _time ?? const TimeOfDay(hour: 12, minute: 0),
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
      // 未在本对话框暴露的字段原样保留(format/timezones/…)
      timezones: init?.timezones ?? const [],
      format: init?.format,
      displayedTimezone: init?.displayedTimezone,
      countdown: _countdown,
      countdownRaw: _countdown == init?.countdown
          ? init?.countdownRaw
          : (_countdown ? 'true' : 'false'),
      recurring: init?.recurring,
      endDate: init?.endDate == null ? null : _endDateController.text.trim(),
      endTime: _endTimeController.text.trim().isEmpty
          ? null
          : _endTimeController.text.trim(),
      range: init?.range,
      // 编辑态显示文本:无服务端预渲染,拼本地可读串
      fallbackText: _timeStr == null ? _dateStr : '$_dateStr $_timeStr',
    );
  }

  void _submit() {
    final l10n = _l10n(context);
    final tz = _timezoneController.text.trim();
    if (tz.isNotEmpty && !TimeUtils.isValidTimezone(tz)) {
      setState(() => _timezoneError = l10n.editor_invalidTimezone);
      return;
    }
    if (widget.initial?.endDate != null) {
      final endDate = _parseEndDate();
      final endTimeRaw = _endTimeController.text.trim();
      final endTimeSec = endTimeRaw.isEmpty
          ? null
          : _parseTimeSeconds(endTimeRaw);
      if (endDate == null || (endTimeRaw.isNotEmpty && endTimeSec == null)) {
        setState(() => _rangeError = '请填写有效的结束日期和时间');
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
    Navigator.pop(context, _build());
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasTime = _timeStr != null && _timeStr!.trim().isNotEmpty;
    return AlertDialog(
      title: Text(widget.initial == null ? '插入日期时间' : '编辑日期时间'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.calendar_today_outlined, size: 16),
                    label: Text(_dateStr),
                    onPressed: _pickDate,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.schedule_outlined, size: 16),
                    label: Text(_timeStr ?? '全天'),
                    onPressed: _pickTime,
                  ),
                ),
                if (hasTime)
                  IconButton(
                    tooltip: '清除时间',
                    icon: const Icon(Icons.close, size: 16),
                    onPressed: () => setState(() {
                      _time = null;
                      _timeChanged = true;
                      _rangeError = null;
                    }),
                  ),
              ],
            ),
            if (widget.initial?.endDate != null) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _endDateController,
                inputFormatters: [
                  FilteringTextInputFormatter.deny(_forbiddenControlChars),
                ],
                onChanged: (_) {
                  if (_rangeError != null) setState(() => _rangeError = null);
                },
                decoration: const InputDecoration(
                  labelText: '结束日期（YYYY-MM-DD）',
                ),
              ),
              TextField(
                controller: _endTimeController,
                inputFormatters: [
                  FilteringTextInputFormatter.deny(_forbiddenControlChars),
                ],
                onChanged: (_) {
                  if (_rangeError != null) setState(() => _rangeError = null);
                },
                decoration: const InputDecoration(
                  labelText: '结束时间（HH:mm，可留空）',
                ),
              ),
              if (_rangeError != null) ...[
                const SizedBox(height: 6),
                Text(
                  _rangeError!,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: scheme.error),
                ),
              ],
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _timezoneController,
              inputFormatters: [
                FilteringTextInputFormatter.deny(_forbiddenControlChars),
              ],
              onChanged: (_) {
                if (_timezoneError != null) {
                  setState(() => _timezoneError = null);
                }
              },
              decoration: InputDecoration(
                labelText: '时区',
                hintText: 'Asia/Shanghai',
                errorText: _timezoneError,
                isDense: true,
              ),
            ),
            const SizedBox(height: 4),
            CheckboxListTile(
              value: _countdown,
              onChanged: (v) => setState(() => _countdown = v ?? false),
              title: const Text('倒计时', style: TextStyle(fontSize: 14)),
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('应用')),
      ],
    );
  }
}
