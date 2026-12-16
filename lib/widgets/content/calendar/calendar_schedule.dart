import 'package:fluxdo_render/fluxdo_render.dart'
    show PluginBlockNode, LocalDateRun;

import '../../../models/post_calendar.dart';
import '../../../utils/time_utils.dart';

/// 日期计算用日历上的年月日作为键，避免跨夏令时的一天只有 23 小时。
DateTime calendarDay(DateTime value, [int offset = 0]) =>
    DateTime.utc(value.year, value.month, value.day + offset);

DateTime _inZone(DateTime value, String? zone) => zone == null || zone.isEmpty
    ? value
    : TimeUtils.convertToZone(value, zone) ?? value;

bool _midnight(DateTime time) =>
    time.hour == 0 && time.minute == 0 && time.second == 0;

/// 已转换到日历所选时区的日程。全天日程的结束日期包含当天。
class CalendarEvent {
  CalendarEvent({
    required this.title,
    required this.start,
    required this.end,
    required this.allDay,
    this.postNumber,
    this.weekly = false,
  });

  final String title;
  final DateTime start;
  final DateTime? end;
  final bool allDay;
  final int? postNumber;
  final bool weekly;

  late final first = calendarDay(start);
  late final last = _lastDay();
  DateTime _lastDay() {
    final stop = end;
    if (stop == null || !stop.isAfter(start)) return first;
    return calendarDay(stop, !allDay && _midnight(stop) ? -1 : 0);
  }

  bool visibleBetween(
    DateTime from,
    DateTime until,
    bool Function(DateTime) visible,
  ) {
    final startDay = first.isBefore(from) ? from : first;
    for (var i = 0; i < 7; i++) {
      final day = calendarDay(startDay, i);
      if (day.isAfter(last) || day.isAfter(until)) return false;
      if (visible(day)) return true;
    }
    return false;
  }

  bool includes(DateTime day) => !day.isBefore(first) && !day.isAfter(last);

  CalendarEvent _shift(int days) {
    DateTime shift(DateTime date) => DateTime(
      date.year,
      date.month,
      date.day + days,
      date.hour,
      date.minute,
      date.second,
    );
    return CalendarEvent(
      title: title,
      start: shift(start),
      end: end == null ? null : shift(end!),
      allDay: allDay,
      postNumber: postNumber,
    );
  }

  Iterable<CalendarEvent> between(DateTime from, DateTime until) sync* {
    if (first.isAfter(until)) return;
    if (!weekly) {
      if (!last.isBefore(from)) yield this;
      return;
    }
    final skip = from.difference(last).inDays;
    for (
      int offset = skip > 0 ? ((skip + 6) ~/ 7) * 7 : 0;
      offset <= until.difference(first).inDays;
      offset += 7
    ) {
      yield _shift(offset);
    }
  }
}

class CalendarSchedule {
  CalendarSchedule(PluginBlockNode node, PostCalendar? data, {String? firstDay})
    : zone = node.attributes['defaultTimezone'],
      isStatic = node.attributes['type'] == 'static',
      firstWeekday = switch (firstDay) {
        'sunday' => 0,
        'saturday' => 6,
        _ => 1,
      } {
    final attrs = node.attributes;
    final hidden = {
      if (attrs['weekends'] == 'false') ...[0, 6],
      ...?attrs['hiddenDays']
          ?.split(',')
          .map((s) => int.tryParse(s.trim()))
          .whereType<int>(),
    };
    final weekdays = List.generate(7, (i) => (i + firstWeekday) % 7);
    final showing = weekdays.where((d) => !hidden.contains(d)).toList();
    visibleWeekdays = showing.isEmpty ? weekdays : showing;
    final fullDay = attrs['fullDay'] == 'true';
    if (isStatic) {
      for (final row in node.calendarRows) {
        final allDay =
            fullDay || (row.start.time == null && row.end?.time == null);
        DateTime? parse(LocalDateRun date) {
          final value = TimeUtils.parseZonedTime(
            date.date,
            time: date.time,
            ianaZone: date.timezone ?? zone,
          );
          return value == null
              ? null
              : _inZone(value, allDay ? date.timezone ?? zone ?? 'UTC' : zone);
        }

        final start = parse(row.start);
        if (start == null) continue;
        final end = row.end == null ? null : parse(row.end!);
        events.add(
          CalendarEvent(
            title: row.title,
            start: start,
            end: end,
            allDay: allDay,
            weekly:
                row.start.recurring == '1.weeks' ||
                row.start.recurring == '1.week',
          ),
        );
      }
    } else {
      for (final item in data?.entries ?? const <CalendarEntry>[]) {
        final originalZone = item.timezone ?? 'UTC';
        final allDay =
            fullDay ||
            (_midnight(_inZone(item.start, originalZone)) &&
                (item.end == null ||
                    _midnight(_inZone(item.end!, originalZone))));
        final targetZone = allDay ? originalZone : zone;
        events.add(
          CalendarEvent(
            title: item.title,
            start: _inZone(item.start, targetZone),
            end: item.end == null ? null : _inZone(item.end!, targetZone),
            allDay: allDay,
            postNumber: item.postNumber,
            weekly: item.weekly,
          ),
        );
      }
    }
    events.sort((a, b) => a.start.compareTo(b.start));
  }

  final String? zone;
  final bool isStatic;
  final int firstWeekday;
  late final List<int> visibleWeekdays;
  final events = <CalendarEvent>[];

  DateTime get today => calendarDay(_inZone(DateTime.now(), zone));
  bool visible(DateTime date) => visibleWeekdays.contains(date.weekday % 7);
  DateTime weekStart(DateTime date) =>
      calendarDay(date, -((date.weekday - firstWeekday) % 7));
  DateTime nextVisible(DateTime date, [int direction = 1]) {
    while (!visible(date)) {
      date = calendarDay(date, direction);
    }
    return date;
  }

  List<CalendarEvent> between(DateTime from, DateTime until) =>
      [for (final event in events) ...event.between(from, until)]
        ..sort((a, b) => a.start.compareTo(b.start));

  DateTime initialDay() {
    final now = today;
    if (events.isEmpty ||
        events.any((event) => event.includes(now) || event.weekly)) {
      return nextVisible(now);
    }
    final upcoming = events.where(
      (e) => !e.first.isBefore(now) && visible(e.first),
    );
    final initial =
        upcoming.firstOrNull ??
        events.where((e) => visible(e.first)).lastOrNull;
    return initial?.first ?? nextVisible(now);
  }
}
