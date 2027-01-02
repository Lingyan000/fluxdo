import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'directional_paging.dart';
import 'flux_adaptive.dart';
import 'flux_button.dart';
import 'flux_icon_button.dart';
import 'flux_input_decoration.dart';
import 'flux_motion.dart';
import 'flux_pressable.dart';
import 'flux_text_field.dart';
import 'flux_input_tracker.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 语言与图标由宿主注入，日历只处理本地民用日期，不参与网络时间换算。
typedef FluxDateLabels = ({
  String title,
  String cancel,
  String confirm,
  String start,
  String end,
  String date,
  String invalid,
  String outOfRange,
  String invalidRange,
  String edit,
  String calendar,
  String previous,
  String next,
  String year,
  int firstWeekday,
  List<String> weekdays,
  String Function(DateTime) monthName,
  String Function(DateTime) fullDate,
  String Function(DateTime) shortDate,
  DateTime? Function(String) parse,
  Widget previousIcon,
  Widget nextIcon,
  Widget editIcon,
  Widget calendarIcon,
});

typedef FluxDateRange = ({DateTime start, DateTime end});

DateTime _day(DateTime date) => DateTime(date.year, date.month, date.day);
int _monthId(DateTime date) => 12 * date.year + date.month - 1;
int _daysInMonth(DateTime month) =>
    DateTime(month.year, month.month + 1, 0).day;

/// 宿主可以重排摘要、编辑按钮和正文。日期范围还缺结束日期时 `confirm` 为空。
typedef FluxDatePickerParts = ({
  Widget summary,
  Widget? inputToggle,
  Widget body,
  bool editing,
  VoidCallback? confirm,
});

/// 日期草稿与校验。默认提供可滚动的内联布局，也可用 [builder] 自行安排操作区。
class FluxDatePickerView extends StatefulWidget {
  const FluxDatePickerView({
    super.key,
    required this.labels,
    required this.initialDate,
    required this.firstDate,
    required this.lastDate,
    required ValueChanged<DateTime> onConfirm,
    this.allowInput = true,
    this.builder,
  }) : _confirmDate = onConfirm,
       _confirmRange = null,
       _end = null;

  FluxDatePickerView.range({
    super.key,
    required this.labels,
    required FluxDateRange initialRange,
    required this.firstDate,
    required this.lastDate,
    required ValueChanged<FluxDateRange> onConfirm,
    this.allowInput = true,
    this.builder,
  }) : _confirmDate = null,
       _confirmRange = onConfirm,
       initialDate = initialRange.start,
       _end = initialRange.end;

  final FluxDateLabels labels;
  final DateTime initialDate;
  final DateTime firstDate;
  final DateTime lastDate;
  final bool allowInput;
  final Widget Function(BuildContext, FluxDatePickerParts)? builder;
  final ValueChanged<DateTime>? _confirmDate;
  final ValueChanged<FluxDateRange>? _confirmRange;
  final DateTime? _end;
  bool get _range => _confirmRange != null;

  @override
  State<FluxDatePickerView> createState() => _FluxDatePickerViewState();
}

class _FluxDatePickerViewState extends State<FluxDatePickerView> {
  late final DateTime _first = _day(widget.firstDate);
  late final DateTime _last = _day(widget.lastDate);
  late DateTime _start = _limit(widget.initialDate);
  late DateTime? _end = widget._end == null ? null : _limit(widget._end!);
  late DateTime _cursor = _start;
  late PageController _pages = PageController(
    initialPage: _index(_start),
    keepPage: false,
  );
  final _startText = TextEditingController();
  final _endText = TextEditingController();
  final _gridFocus = FocusNode();
  final _today = _day(DateTime.now());
  bool _years = false;
  bool _typing = false;
  String? _error;

  FluxDateLabels get labels => widget.labels;
  int _index(DateTime date) => _monthId(date) - _monthId(_first);
  DateTime _month(int index) => DateTime(_first.year, _first.month + index);
  DateTime _limit(DateTime date) {
    final value = _day(date);
    return value.isBefore(_first)
        ? _first
        : value.isAfter(_last)
        ? _last
        : value;
  }

  @override
  void initState() {
    super.initState();
    assert(!_last.isBefore(_first));
    if (_end?.isBefore(_start) ?? false) _end = _start;
  }

  @override
  void dispose() {
    _pages.dispose();
    _startText.dispose();
    _endText.dispose();
    _gridFocus.dispose();
    super.dispose();
  }

  void _go(DateTime date, {bool animate = true}) {
    final target = _limit(date);
    final diff = _index(target) - _index(_cursor);
    if (_years && !_pages.hasClients) {
      _pages.dispose();
      _pages = PageController(initialPage: _index(target), keepPage: false);
    }
    setState(() {
      _cursor = target;
      _years = false;
    });
    if (diff == 0 || !_pages.hasClients) return;
    if (!animate || diff.abs() > 1 || isReducedMotionEnabled(context)) {
      _pages.jumpToPage(_index(target));
    } else {
      _pages.animateToPage(
        _index(target),
        duration: FluxMotion.controlDuration,
        curve: FluxMotion.controlCurve,
      );
    }
  }

  DateTime _sameDayIn(DateTime month) => DateTime(
    month.year,
    month.month,
    math.min(_cursor.day, _daysInMonth(month)),
  );

  void _changeMonth(int by) => _go(_sameDayIn(_month(_index(_cursor) + by)));
  void _step(int by) =>
      _go(DateTime(_cursor.year, _cursor.month, _cursor.day + by));

  void _choose(DateTime day) {
    setState(() {
      _cursor = day;
      if (!widget._range || _end != null || day.isBefore(_start)) {
        _start = day;
        _end = null;
      } else {
        _end = day;
      }
    });
  }

  void _toggleInput() {
    if (_typing) {
      _applyInput(showCalendar: true);
      return;
    }
    setState(() {
      _typing = true;
      _years = false;
      _error = null;
      _startText.text = labels.shortDate(_start);
      _endText.text = _end == null ? '' : labels.shortDate(_end!);
    });
  }

  // 切回日历只更新草稿。范围还未选完时，可以继续在日历上选结束日期。
  bool _applyInput({bool showCalendar = false}) {
    final start = labels.parse(_startText.text.trim());
    final endText = _endText.text.trim();
    final end = widget._range ? labels.parse(endText) : null;
    final needsEnd = widget._range && (!showCalendar || endText.isNotEmpty);
    if (start == null || (needsEnd && end == null)) {
      setState(() => _error = labels.invalid);
      return false;
    }
    if (_limit(start) != _day(start) ||
        (end != null && _limit(end) != _day(end))) {
      setState(() => _error = labels.outOfRange);
      return false;
    }
    if (end != null && end.isBefore(start)) {
      setState(() => _error = labels.invalidRange);
      return false;
    }
    setState(() {
      _error = null;
      _cursor = _start = _day(start);
      _end = end == null ? null : _day(end);
      if (showCalendar) {
        _typing = false;
        _pages.dispose();
        _pages = PageController(initialPage: _index(_cursor), keepPage: false);
      }
    });
    return true;
  }

  void _confirm() {
    if (_typing && !_applyInput()) return;
    if (widget._confirmDate case final confirm?) {
      confirm(_start);
    } else if (_end case final end?) {
      widget._confirmRange!((start: _start, end: end));
    }
  }

  Widget _field(TextEditingController controller, String label, bool first) =>
      FluxTextField(
        controller: controller,
        autofocus: first,
        selectAllOnFocus: true,
        keyboardType: TextInputType.datetime,
        textInputAction: widget._range && first
            ? TextInputAction.next
            : TextInputAction.done,
        onSubmitted: widget._range && first ? null : (_) => _confirm(),
        decoration: FluxInputDecoration(labelText: label),
      );

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final selection = widget._range
        ? [
            labels.shortDate(_start),
            _end == null ? '…' : labels.shortDate(_end!),
          ].join(' – ')
        : labels.fullDate(_start);
    final toggle = widget.allowInput
        ? FluxIconButton(
            label: _typing ? labels.calendar : labels.edit,
            icon: _typing ? labels.calendarIcon : labels.editIcon,
            onPressed: _toggleInput,
          )
        : null;
    final summary = Text(
      selection,
      style: theme.textTheme.titleLarge,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
    final parts = (
      summary: summary,
      inputToggle: toggle,
      editing: _typing,
      confirm: !widget._range || _end != null || _typing ? _confirm : null,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_typing) ...[
            const SizedBox(height: 8),
            _field(
              _startText,
              widget._range ? labels.start : labels.date,
              true,
            ),
            if (widget._range) ...[
              const SizedBox(height: 12),
              _field(_endText, labels.end, false),
            ],
            if (_error case final error?)
              Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  style: theme.text.detail.copyWith(color: theme.colors.danger),
                ),
              ),
          ] else ...[
            const SizedBox(height: 8),
            _header(),
            _calendar(theme),
          ],
        ],
      ),
    );
    if (widget.builder case final builder?) return builder(context, parts);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: summary),
                    ?toggle,
                  ],
                ),
                parts.body,
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FluxButton(
            onPressed: parts.confirm,
            child: Text(labels.confirm),
          ),
        ),
      ],
    );
  }

  Widget _header() {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return Row(
      children: [
        Expanded(
          child: FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: _years
                ? () => _go(_cursor)
                : () => setState(() => _years = true),
            child: Semantics(
              liveRegion: true,
              hint: labels.year,
              child: Text(labels.monthName(_cursor)),
            ),
          ),
        ),
        FluxIconButton(
          label: labels.previous,
          icon: rtl ? labels.nextIcon : labels.previousIcon,
          onPressed: _years || _index(_cursor) == 0
              ? null
              : () => _changeMonth(-1),
        ),
        FluxIconButton(
          label: labels.next,
          icon: rtl ? labels.previousIcon : labels.nextIcon,
          onPressed: _years || _index(_cursor) == _index(_last)
              ? null
              : () => _changeMonth(1),
        ),
      ],
    );
  }

  Widget _calendar(FluxThemeData theme) {
    final height = math.max(
      theme.density.minTarget,
      MediaQuery.textScalerOf(context).scale(16) + 12,
    );
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final grid = CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _step(rtl ? 1 : -1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _step(rtl ? -1 : 1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _step(-7),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => _step(7),
        const SingleActivator(LogicalKeyboardKey.pageUp): () =>
            _changeMonth(-1),
        const SingleActivator(LogicalKeyboardKey.pageDown): () =>
            _changeMonth(1),
        const SingleActivator(LogicalKeyboardKey.enter): () => _choose(_cursor),
        const SingleActivator(LogicalKeyboardKey.space): () => _choose(_cursor),
      },
      child: Focus(
        focusNode: _gridFocus,
        autofocus: FluxAdaptive.of(context).input.keyboard,
        onFocusChange: (_) {
          if (mounted) setState(() {});
        },
        child: Column(
          children: [
            SizedBox(
              height: height * .72,
              child: Row(
                children: [
                  for (int i = 0; i < 7; i++)
                    Expanded(
                      child: Center(
                        child: Text(
                          labels.weekdays[(i + labels.firstWeekday) % 7],
                          style: theme.text.detail.copyWith(
                            color: theme.colors.secondary,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: DirectionalPageView.builder(
                controller: _pages,
                onPageChanged: (index) {
                  if (_index(_cursor) != index) {
                    setState(() => _cursor = _limit(_sameDayIn(_month(index))));
                  }
                },
                itemCount: _index(_last) + 1,
                itemBuilder: (context, index) =>
                    _monthGrid(_month(index), theme),
              ),
            ),
          ],
        ),
      ),
    );
    return SizedBox(
      height: height * 6.72,
      child: _years
          ? _YearGrid(
              first: _first.year,
              last: _last.year,
              year: _cursor.year,
              onChoose: (year) => _go(
                _sameDayIn(DateTime(year, _cursor.month)),
                animate: false,
              ),
            )
          : grid,
    );
  }

  Widget _monthGrid(DateTime month, FluxThemeData theme) {
    final lead = (month.weekday - labels.firstWeekday) % 7;
    final count = _daysInMonth(month);
    return Column(
      children: [
        for (int row = 0; row < 6; row++)
          Expanded(
            child: Row(
              children: [
                for (int col = 0; col < 7; col++)
                  Expanded(
                    child: Builder(
                      builder: (_) {
                        final number = row * 7 + col - lead + 1;
                        if (number < 1 || number > count) {
                          return const SizedBox.shrink();
                        }
                        final day = DateTime(month.year, month.month, number);
                        return _cell(day, theme);
                      },
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _cell(DateTime day, FluxThemeData theme) {
    final active = day == _start || day == _end;
    final valid = !day.isBefore(_first) && !day.isAfter(_last);
    final inside = _end != null && day.isAfter(_start) && day.isBefore(_end!);
    final focused = _gridFocus.hasFocus && day == _cursor;
    final focus = focused && FluxInputTracker.showFocusOf(context);
    final colors = theme.colors;
    final shape = theme.shapes.circle(
      side: focus || (!active && day == _today)
          ? BorderSide(
              color: active ? colors.onSelected : colors.accentForeground,
              width: focus ? 2 : 1,
            )
          : BorderSide.none,
    );
    return Semantics(
      selected: active || inside,
      label: labels.fullDate(day),
      focused: focused,
      child: FluxPressable(
        canRequestFocus: false,
        onTap: valid ? () => _choose(day) : null,
        shape: shape,
        child: ExcludeSemantics(
          child: Center(
            child: AspectRatio(
              aspectRatio: 1,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  shape: shape,
                  color: active
                      ? colors.selected
                      : inside
                      ? colors.tonal
                      : null,
                ),
                child: Center(
                  // 每周固定七列，大字号时让两位日期整体适配圆形格子。
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      day.day.toString(),
                      style: theme.text.body.copyWith(
                        color: !valid
                            ? colors.disabled
                            : active
                            ? colors.onSelected
                            : inside
                            ? colors.onTonal
                            : colors.foreground,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _YearGrid extends StatefulWidget {
  const _YearGrid({
    required this.first,
    required this.last,
    required this.year,
    required this.onChoose,
  });
  final int first, last, year;
  final ValueChanged<int> onChoose;
  @override
  State<_YearGrid> createState() => _YearGridState();
}

class _YearGridState extends State<_YearGrid> {
  late final _scroll = ScrollController(
    initialScrollOffset:
        math.max(0, (widget.year - widget.first) ~/ 3 - 2) * 56.0,
  );

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GridView.builder(
    controller: _scroll,
    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: 3,
      mainAxisExtent: 56,
      crossAxisSpacing: 4,
    ),
    itemCount: widget.last - widget.first + 1,
    itemBuilder: (context, index) {
      final year = widget.first + index;
      return Center(
        child: FluxButton(
          variant: year == widget.year
              ? FluxButtonVariant.filled
              : FluxButtonVariant.plain,
          onPressed: () => widget.onChoose(year),
          child: FittedBox(fit: BoxFit.scaleDown, child: Text(year.toString())),
        ),
      );
    },
  );
}
