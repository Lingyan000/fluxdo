import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/editor.dart' show serializeLocalDate;
import 'package:fluxdo_render/fluxdo_render.dart'
    show PluginBlockNode, LocalDateRun;

import '../../../l10n/s.dart';
import '../../../models/topic.dart';
import '../../../services/preloaded_data_service.dart';
import '../../../services/toast_service.dart';
import '../../../utils/time_utils.dart';
import '../../markdown_editor/plugin_block_options.dart';
import '../../markdown_editor/rich_composer/local_date_edit_dialog.dart';
import 'calendar_post_scope.dart';
import 'calendar_schedule.dart';

typedef EditCalendar = Future<void> Function(DateTime? addForDay);

/// 正文、源码预览和富文本共用。仅受托的宿主能修改日历或回复。
class CalendarView extends StatefulWidget {
  const CalendarView({super.key, required this.node, this.post, this.onEdit});

  final PluginBlockNode node;
  final Post? post;
  final EditCalendar? onEdit;

  @override
  State<CalendarView> createState() => _CalendarViewState();
}

class _CalendarViewState extends State<CalendarView> {
  late CalendarSchedule _schedule;
  late DateTime _day;
  late String _view;
  bool _expanded = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
    _day = _schedule.initialDay();
    _view = _defaultView;
  }

  String get _defaultView => switch (widget.node.attributes['defaultView']) {
    'timeGridWeek' || 'week' => 'timeGridWeek',
    'timeGridDay' || 'day' => 'timeGridDay',
    'listYear' || 'list' => 'listYear',
    _ => 'dayGridMonth',
  };

  void _load() {
    _schedule = CalendarSchedule(
      widget.node,
      widget.post?.calendar,
      firstDay:
          PreloadedDataService().siteSettingsSync?['calendar_first_day_of_week']
              as String?,
    );
  }

  @override
  void didUpdateWidget(CalendarView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changedPost = widget.post?.id != oldWidget.post?.id;
    if (!changedPost &&
        widget.node == oldWidget.node &&
        identical(widget.post?.calendar, oldWidget.post?.calendar)) {
      return;
    }
    final previous = _schedule;
    _load();
    if (changedPost ||
        widget.node.attributes['defaultView'] !=
            oldWidget.node.attributes['defaultView']) {
      _view = _defaultView;
    }
    if (changedPost ||
        previous.isStatic != _schedule.isStatic ||
        (previous.events.isEmpty && _schedule.events.isNotEmpty)) {
      _day = _schedule.initialDay();
    } else {
      _day = _schedule.nextVisible(_day);
    }
    _expanded = false;
  }

  void _select(DateTime date) => setState(() {
    _day = date;
    _expanded = false;
  });

  void _move(int delta) {
    if (_view == 'timeGridDay' || _view == 'timeGridWeek') {
      _select(
        _schedule.nextVisible(
          calendarDay(_day, delta * (_view == 'timeGridDay' ? 1 : 7)),
          delta,
        ),
      );
      return;
    }
    final month = DateTime.utc(
      _day.year,
      _day.month + (_view == 'listYear' ? 12 : 1) * delta,
    );
    final last = DateTime.utc(month.year, month.month + 1, 0);
    final target = DateTime.utc(
      month.year,
      month.month,
      _day.day.clamp(1, last.day),
    );
    final next = _schedule.nextVisible(target);
    _select(next.isAfter(last) ? _schedule.nextVisible(last, -1) : next);
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) {
        ToastService.showError(
          error.toString().replaceFirst('Exception: ', ''),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reply(ValueChanged<String> onReply) async {
    final date = await showLocalDateEditDialog(
      context,
      initial: LocalDateRun(
        date: TimeUtils.formatIsoDate(_day),
        timezone: _schedule.zone ?? TimeUtils.localTimezone,
        fallbackText: '',
      ),
    );
    if (mounted && date != null) onReply(serializeLocalDate(date));
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final s = context.l10n;
    final localizations = ControlLocalizations.of(context);
    final post = widget.post;
    final actions = CalendarPostScope.forPost(context, post);
    final EditCalendar? edit =
        widget.onEdit ??
        (actions != null &&
                actions.onEdit != null &&
                post != null &&
                post.canEdit
            ? (day) => actions.editCalendar(context, post, day)
            : null);
    final reply = actions?.onReply;
    final add = _schedule.isStatic
        ? (edit == null ? null : () => _run(() => edit(_day)))
        : (reply == null ? null : () => _run(() => _reply(reply)));
    final month = DateTime.utc(_day.year, _day.month);
    final week = _schedule.weekStart(_day);
    final yearView = _view == 'listYear';
    final monthView = _view == 'dayGridMonth';
    final weekView = _view == 'timeGridWeek';
    final start = yearView
        ? DateTime.utc(_day.year)
        : monthView
        ? _schedule.weekStart(month)
        : weekView
        ? week
        : _day;
    final end = yearView
        ? DateTime.utc(_day.year, 12, 31)
        : calendarDay(
            start,
            monthView
                ? 41
                : weekView
                ? 6
                : 0,
          );
    final events = _schedule.between(start, end);
    final agenda = events
        .where(
          (e) => yearView || weekView
              ? e.visibleBetween(start, end, _schedule.visible)
              : e.includes(_day),
        )
        .toList();
    final title = yearView
        ? localizations.formatYear(_day)
        : _view == 'timeGridDay'
        ? localizations.formatMediumDate(_day)
        : weekView
        ? '${localizations.formatShortMonthDay(week)} – ${localizations.formatShortMonthDay(end)}'
        : localizations.formatMonthYear(_day);
    final today = _schedule.today;
    return FluxSurface(
      color: PageBackgroundScope.contentColor(
        context,
        colors.surfaceContainerLow,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: context.shapes.borderRadius(14),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: .65)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(title, today, edit, add),
            if (monthView || weekView) ...[
              const SizedBox(height: 8),
              _CalendarGrid(
                start: start,
                active: _day,
                today: today,
                weeks: monthView ? 6 : 1,
                days: _schedule.visibleWeekdays,
                firstWeekday: _schedule.firstWeekday,
                events: events,
                onSelect: (day) {
                  _select(day);
                  if (weekView) setState(() => _view = 'timeGridDay');
                },
              ),
            ],
            const FluxDivider.list(height: 16),
            if (monthView)
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
                child: Text(
                  localizations.formatMediumDate(_day),
                  style: theme.textTheme.labelLarge,
                ),
              ),
            if (agenda.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
                child: Text(
                  !_schedule.isStatic &&
                          _schedule.events.isEmpty &&
                          (edit != null || reply != null)
                      ? s.editor_calendarReplyHint
                      : s.editor_calendarEmpty,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            for (final event in _expanded ? agenda : agenda.take(4))
              _entry(event, actions, edit, showDate: yearView || weekView),
            if (agenda.length > 4)
              FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: () => setState(() => _expanded = !_expanded),
                icon: AppIcon(
                  _expanded
                      ? AppIcons.chevronUp
                      : AppIcons.chevronDown,
                ),
                child: Text(
                  _expanded
                      ? s.post_quoteCollapse
                      : '${s.editor_calendarMore} (+${agenda.length - 4})',
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _header(
    String title,
    DateTime today,
    EditCalendar? edit,
    VoidCallback? add,
  ) {
    final s = context.l10n;
    final theme = FluxTheme.of(context);
    final views = calendarViews(s)..remove('');
    final zone = _schedule.zone;
    final heading = Expanded(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.centerStart,
        child: Text(title, style: theme.textTheme.titleMedium),
      ),
    );
    final navigation = [
      _button(
        s.editor_calendarPrevious,
        AppIcons.chevronLeft,
        () => _move(-1),
      ),
      FluxButton(
        variant: FluxButtonVariant.plain,
        style: FluxButtonStyle.fixed(
          minimumSize: const Size(40, 36),
          padding: const EdgeInsets.symmetric(horizontal: 6),
          target: FluxDensity.compact,
        ),
        onPressed: () => _select(_schedule.nextVisible(today)),
        child: Text(s.time_today),
      ),
      _button(
        s.editor_calendarNext,
        AppIcons.chevronRight,
        () => _move(1),
      ),
    ];
    final dropdown = FluxDropdown<String>(
      value: _view,
      compact: true,
      isDense: true,
      items: [
        for (final view in views.entries)
          FluxDropdownItem(value: view.key, label: view.value),
      ],
      onChanged: (value) {
        if (value == null) return;
        setState(() {
          _view = value;
          _expanded = false;
        });
      },
    );
    final timezone = zone == null
        ? const SizedBox.shrink()
        : FluxTooltip(
            message: zone,
            child: Text(
              zone,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          );
    final actions = [
      if (edit != null)
        _button(
          s.editor_calendarEdit,
          AppIcons.compose,
          _busy ? null : () => _run(() => edit(null)),
        ),
      if (add != null)
        _button(
          s.editor_calendarAddEvent,
          AppIcons.add,
          _busy ? null : add,
        ),
    ];
    return LayoutBuilder(
      builder: (context, bounds) {
        final wide =
            bounds.maxWidth >= 600 &&
            MediaQuery.textScalerOf(context).scale(14) <= 18;
        if (wide) {
          return Row(
            children: [
              ...navigation,
              const SizedBox(width: 12),
              heading,
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 155),
                child: timezone,
              ),
              const SizedBox(width: 8),
              dropdown,
              const SizedBox(width: 6),
              ...actions,
            ],
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(children: [const SizedBox(width: 6), heading, ...navigation]),
            Row(
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: bounds.maxWidth * .46),
                  child: dropdown,
                ),
                const SizedBox(width: 6),
                Expanded(child: timezone),
                ...actions,
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _button(String label, AppIconSpec icon, VoidCallback? onTap) =>
      FluxIconButton(
        label: label,
        constraints: const BoxConstraints.tightFor(width: 36, height: 36),
        padding: EdgeInsets.zero,
        style: FluxButtonStyle.fixed(
          target: FluxDensity.compact,
        ),
        density: FluxDensity.touch,
        iconSize: 19,
        onPressed: onTap,
        icon: AppIcon(icon),
      );

  Widget _entry(
    CalendarEvent event,
    CalendarPostScope? actions,
    EditCalendar? edit, {
    required bool showDate,
  }) {
    final s = context.l10n;
    final theme = FluxTheme.of(context);
    final number = event.postNumber;
    final source = number == null ? null : actions?.find(number);
    final canEditReply = actions?.onEdit != null && source?.canEdit == true;
    final multi = event.first != event.last;
    String when(DateTime time) => [
      if (showDate || multi) TimeUtils.formatShortDate(time),
      if (!event.allDay) TimeUtils.formatClockTime(time),
    ].join(' ');
    final label = [
      if (event.allDay) s.editor_calendarAllDay,
      if (when(event.start).isNotEmpty)
        [
          when(event.start),
          if (event.end != null && (!event.allDay || multi)) when(event.end!),
        ].join(' – '),
    ].join(' · ');
    final open = number != null && actions != null
        ? () => _run(() => actions.openEntry(context, number))
        : _schedule.isStatic && edit != null
        ? () => _run(() => edit(null))
        : null;
    return FluxPressable(
      borderRadius: context.shapes.borderRadius(8),
      onTap: open,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 6),
        child: Row(
          children: [
            Container(
              width: 3,
              height: 30,
              decoration: BoxDecoration(
                color: context.emphasis.accent,
                borderRadius: context.shapes.borderRadius(2),
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    event.title.isEmpty ? s.editor_event : event.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium,
                  ),
                  Text(
                    label,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (canEditReply)
              _button(
                s.editor_calendarEditEvent,
                AppIcons.compose,
                () => actions!.onEdit!(source!),
              ),
            if (number != null && actions != null)
              _button(
                s.editor_calendarViewPost,
                AppIcons.arrowOut,
                () => actions.onJump(number),
              ),
          ],
        ),
      ),
    );
  }
}

class _CalendarGrid extends StatelessWidget {
  const _CalendarGrid({
    required this.start,
    required this.active,
    required this.today,
    required this.weeks,
    required this.days,
    required this.firstWeekday,
    required this.events,
    required this.onSelect,
  });

  final DateTime start, active, today;
  final int weeks, firstWeekday;
  final List<int> days;
  final List<CalendarEvent> events;
  final ValueChanged<DateTime> onSelect;

  @override
  Widget build(BuildContext context) {
    final l = ControlLocalizations.of(context);
    final theme = FluxTheme.of(context);
    return LayoutBuilder(
      builder: (context, bounds) {
        final wide = bounds.maxWidth / days.length >= 78;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                for (final day in days)
                  Expanded(
                    child: Center(
                      child: Text(
                        l.narrowWeekdays[day],
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            for (var w = 0; w < weeks; w++)
              Row(
                children: [
                  for (final weekday in days)
                    Expanded(
                      child: _cell(
                        context,
                        calendarDay(
                          start,
                          w * 7 + (weekday - firstWeekday) % 7,
                        ),
                        wide,
                      ),
                    ),
                ],
              ),
          ],
        );
      },
    );
  }

  Widget _cell(BuildContext context, DateTime date, bool wide) {
    final selected = date == active;
    final current = date == today;
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final emphasis = context.emphasis.selected;
    final entries = events.where((e) => e.includes(date)).toList();
    final muted = weeks > 1 && date.month != active.month;
    final radius = context.shapes.borderRadius(9);
    return Semantics(
      label: [
        ControlLocalizations.of(context).formatFullDate(date),
        for (final e in entries) e.title,
      ].join(', '),
      selected: selected,
      button: true,
      child: Padding(
        padding: const EdgeInsets.all(1),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            color: selected ? emphasis.withValues(alpha: .15) : null,
            border: current ? Border.all(color: emphasis) : null,
          ),
          child: FluxPressable(
            key: ValueKey('calendar-day-${TimeUtils.formatIsoDate(date)}'),
            onTap: () => onSelect(date),
            borderRadius: radius,
            child: ExcludeSemantics(
              child: SizedBox(
                height: wide ? 56 : 41,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '${date.day}',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: selected || current
                                ? FontWeight.w700
                                : null,
                            color: current || selected
                                ? emphasis
                                : muted
                                ? colors.outline
                                : colors.onSurface,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 3),
                    SizedBox(
                      height: wide ? 18 : 5,
                      child: entries.isEmpty
                          ? null
                          : _markers(context, entries, wide),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _markers(
    BuildContext context,
    List<CalendarEvent> entries,
    bool wide,
  ) {
    final color = context.emphasis.selected;
    if (!wide) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (final _ in entries.take(3))
            Container(
              width: 4,
              height: 4,
              margin: const EdgeInsets.symmetric(horizontal: 1),
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
        ],
      );
    }
    final title = entries.first.title;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 2),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .10),
        borderRadius: context.shapes.borderRadius(5),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: Text(
              title.isEmpty ? context.l10n.editor_event : title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: FluxTheme.of(context).textTheme.labelSmall
                  ?.copyWith(color: color),
            ),
          ),
          if (entries.length > 1)
            Text(
              ' +${entries.length - 1}',
              style: FluxTheme.of(context).textTheme.labelSmall,
            ),
        ],
      ),
    );
  }
}
