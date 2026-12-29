import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'flux_button.dart';
import 'flux_button_group.dart';
import 'flux_date_picker_view.dart';
import 'flux_dialog.dart';
import 'flux_icon_button.dart';
import 'flux_input_decoration.dart';
import 'flux_text_field.dart';
import 'flux_theme.dart';

/// 居中日期对话框，和内联日期选择共用同一份日历及输入校验。
class FluxDatePicker extends StatelessWidget {
  const FluxDatePicker({
    super.key,
    required this.labels,
    required this.initialDate,
    required this.firstDate,
    required this.lastDate,
    this.allowInput = true,
  }) : _end = null;

  FluxDatePicker.range({
    super.key,
    required this.labels,
    required FluxDateRange initialRange,
    required this.firstDate,
    required this.lastDate,
    this.allowInput = true,
  }) : initialDate = initialRange.start,
       _end = initialRange.end;

  final FluxDateLabels labels;
  final DateTime initialDate;
  final DateTime firstDate;
  final DateTime lastDate;
  final bool allowInput;
  final DateTime? _end;

  @override
  Widget build(BuildContext context) {
    if (_end case final end?) {
      return FluxDatePickerView.range(
        labels: labels,
        initialRange: (start: initialDate, end: end),
        firstDate: firstDate,
        lastDate: lastDate,
        allowInput: allowInput,
        onConfirm: (range) => Navigator.pop(context, range),
        builder: _dialog,
      );
    }
    return FluxDatePickerView(
      labels: labels,
      initialDate: initialDate,
      firstDate: firstDate,
      lastDate: lastDate,
      allowInput: allowInput,
      onConfirm: (date) => Navigator.pop(context, date),
      builder: _dialog,
    );
  }

  Widget _dialog(BuildContext context, FluxDatePickerParts parts) =>
      _PickerFrame(
        title: labels.title,
        cancel: labels.cancel,
        confirm: labels.confirm,
        onConfirm: parts.confirm,
        action: parts.inputToggle,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [if (!parts.editing) parts.summary, parts.body],
        ),
      );
}

@immutable
class FluxTime {
  const FluxTime({required this.hour, required this.minute})
    : assert(hour >= 0 && hour < 24),
      assert(minute >= 0 && minute < 60);
  factory FluxTime.fromDateTime(DateTime date) =>
      FluxTime(hour: date.hour, minute: date.minute);
  factory FluxTime.now() => FluxTime.fromDateTime(DateTime.now());
  final int hour;
  final int minute;

  @override
  bool operator ==(Object other) =>
      other is FluxTime && hour == other.hour && minute == other.minute;
  @override
  int get hashCode => Object.hash(hour, minute);
}

typedef FluxTimeLabels = ({
  String title,
  String cancel,
  String confirm,
  String invalid,
  String hour,
  String minute,
  String am,
  String pm,
  bool use24Hours,
  Widget increaseIcon,
  Widget decreaseIcon,
});

/// 小时和分钟都支持触控步进、硬键盘上下键与直接输入。
class FluxTimePicker extends StatefulWidget {
  const FluxTimePicker({
    super.key,
    required this.initialTime,
    required this.labels,
  });
  final FluxTime initialTime;
  final FluxTimeLabels labels;

  @override
  State<FluxTimePicker> createState() => _FluxTimePickerState();
}

class _FluxTimePickerState extends State<FluxTimePicker> {
  FluxTimeLabels get labels => widget.labels;
  late bool _pm = widget.initialTime.hour >= 12;
  late final _hour = TextEditingController(
    text: _two(
      labels.use24Hours
          ? widget.initialTime.hour
          : (widget.initialTime.hour + 11) % 12 + 1,
    ),
  );
  late final _minute = TextEditingController(
    text: _two(widget.initialTime.minute),
  );
  bool _invalid = false;

  String _two(int value) => value.toString().padLeft(2, '0');

  @override
  void dispose() {
    _hour.dispose();
    _minute.dispose();
    super.dispose();
  }

  void _confirm() {
    final hour = int.tryParse(_hour.text);
    final minute = int.tryParse(_minute.text);
    if (hour == null ||
        minute == null ||
        minute >= 60 ||
        (labels.use24Hours ? hour >= 24 : (hour < 1 || hour > 12))) {
      setState(() => _invalid = true);
      return;
    }
    Navigator.of(context).pop(
      FluxTime(
        hour: labels.use24Hours ? hour : hour % 12 + (_pm ? 12 : 0),
        minute: minute,
      ),
    );
  }

  Widget _unit(bool hour) {
    final control = hour ? _hour : _minute;
    final label = hour ? labels.hour : labels.minute;
    void step(int delta) {
      final raw = int.tryParse(control.text) ?? 0;
      final offset = hour && !labels.use24Hours ? 1 : 0;
      final length = !hour
          ? 60
          : labels.use24Hours
          ? 24
          : 12;
      final value = _two((raw - offset + delta) % length + offset);
      control.value = TextEditingValue(
        text: value,
        selection: TextSelection(baseOffset: 0, extentOffset: value.length),
      );
      if (_invalid) setState(() => _invalid = false);
    }

    return Expanded(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FluxIconButton(
            label: '+1 $label',
            icon: labels.increaseIcon,
            onPressed: () => step(1),
          ),
          CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.arrowUp): () => step(1),
              const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                  step(-1),
            },
            child: FluxTextField(
              controller: control,
              selectAllOnFocus: true,
              textAlign: TextAlign.center,
              keyboardType: TextInputType.number,
              textInputAction: hour
                  ? TextInputAction.next
                  : TextInputAction.done,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(2),
              ],
              style: FluxTheme.of(context).textTheme.headlineMedium,
              decoration: FluxInputDecoration(labelText: label),
              onSubmitted: hour ? null : (_) => _confirm(),
            ),
          ),
          FluxIconButton(
            label: '−1 $label',
            icon: labels.decreaseIcon,
            onPressed: () => step(-1),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => _PickerFrame(
    title: labels.title,
    cancel: labels.cancel,
    confirm: labels.confirm,
    onConfirm: _confirm,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            children: [
              _unit(true),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  ':',
                  style: FluxTheme.of(context).textTheme.headlineSmall,
                ),
              ),
              _unit(false),
            ],
          ),
        ),
        if (!labels.use24Hours)
          FluxButtonGroup<bool>.connected(
            items: [
              FluxButtonGroupItem(value: false, label: Text(labels.am)),
              FluxButtonGroupItem(value: true, label: Text(labels.pm)),
            ],
            selected: _pm,
            onSelected: (pm) => setState(() => _pm = pm),
          ),
        if (_invalid)
          Semantics(
            liveRegion: true,
            child: Text(
              labels.invalid,
              style: TextStyle(color: FluxTheme.of(context).colors.danger),
            ),
          ),
      ],
    ),
  );
}

class _PickerFrame extends StatelessWidget {
  const _PickerFrame({
    required this.title,
    required this.cancel,
    required this.confirm,
    required this.onConfirm,
    this.action,
    required this.child,
  });
  final String title, cancel, confirm;
  final VoidCallback? onConfirm;
  final Widget? action;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return FluxDialog(
      constraints: const BoxConstraints(maxWidth: 384),
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: SingleChildScrollView(
              primary: false,
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          header: true,
                          namesRoute: true,
                          child: Text(
                            title,
                            style: theme.text.label.copyWith(
                              color: theme.colors.secondary,
                            ),
                          ),
                        ),
                      ),
                      ?action,
                    ],
                  ),
                  child,
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: OverflowBar(
              alignment: MainAxisAlignment.end,
              spacing: 8,
              children: [
                FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: () => Navigator.maybePop(context),
                  child: Text(cancel),
                ),
                FluxButton(onPressed: onConfirm, child: Text(confirm)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
