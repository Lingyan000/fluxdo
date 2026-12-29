import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:intl/date_symbol_data_local.dart' show initializeDateFormatting;
import 'package:intl/intl.dart' show DateFormat;

part 'control_labels.g.dart';

/// 操作名称与应用使用同一组 ARB。每个语言作用域只在首次使用某种日期时
/// 构造格式器，页面与弹层共享，切换语言后旧实例可以随作用域释放。
class ControlLocalizations {
  ControlLocalizations._(Locale locale)
    : _text =
          _controlText[locale.toString()] ??
          _controlText['${locale.languageCode}_${locale.countryCode}'] ??
          (locale.scriptCode == 'Hant' ? _controlText['zh_TW'] : null) ??
          _controlText[locale.languageCode] ??
          _controlText['zh']!,
      _locale = _dateLocale(locale);

  static String _dateLocale(Locale locale) {
    final regional = '${locale.languageCode}_${locale.countryCode}';
    if (DateFormat.localeExists(locale.toString())) return locale.toString();
    if (DateFormat.localeExists(regional)) return regional;
    if (DateFormat.localeExists(locale.languageCode)) {
      return locale.languageCode;
    }
    return 'zh';
  }

  final _ControlText _text;
  final String _locale;

  static const delegates = <LocalizationsDelegate<dynamic>>[
    GlobalWidgetsLocalizations.delegate,
    _ControlDelegate(),
  ];

  static ControlLocalizations of(BuildContext context) =>
      Localizations.of<ControlLocalizations>(context, ControlLocalizations)!;

  String get backButtonTooltip => _text.back;
  String get cancelButtonLabel => _text.cancel;
  String get okButtonLabel => _text.confirm;
  String get closeButtonTooltip => _text.close;
  String get closeButtonLabel => _text.close;
  String get deleteButtonTooltip => _text.delete;
  String get moreButtonTooltip => _text.more;
  String get refreshIndicatorSemanticLabel => _text.refresh;
  String get searchFieldLabel => _text.search;
  String get modalBarrierDismissLabel => _text.dismiss;
  String get popupMenuLabel => _text.menu;
  String get showMenuTooltip => _text.openMenu;
  String get menuDismissLabel => _text.dismissMenu;
  String get bottomSheetLabel => _text.bottomSheet;
  String get previousPageTooltip => _text.previousPage;
  String get nextPageTooltip => _text.nextPage;

  late final _year = DateFormat.y(_locale);
  late final _compact = DateFormat.yMd(_locale);
  late final _month = DateFormat.yMMMM(_locale);
  late final _medium = DateFormat.MMMEd(_locale);
  late final _short = DateFormat.MMMd(_locale);
  late final _full = DateFormat.yMMMMEEEEd(_locale);
  late final _clock = DateFormat.jm(_locale);

  String formatYear(DateTime date) => _year.format(date);
  String formatCompactDate(DateTime date) => _compact.format(date);
  String formatMonthYear(DateTime date) => _month.format(date);
  String formatMediumDate(DateTime date) => _medium.format(date);
  String formatShortMonthDay(DateTime date) => _short.format(date);
  String formatFullDate(DateTime date) => _full.format(date);
  DateTime? parseCompactDate(String value) =>
      _compact.tryParseStrict(value.trim());

  /// 日期选择器和日历以星期日为 0，CLDR 以星期一为 0。
  int get firstDayOfWeekIndex => (_full.dateSymbols.FIRSTDAYOFWEEK + 1) % 7;
  List<String> get narrowWeekdays => _full.dateSymbols.NARROWWEEKDAYS;

  static FluxDateLabels datePicker(
    BuildContext context, {
    String? title,
    String? cancel,
    String? confirm,
  }) {
    final l = of(context);
    final text = l._text;
    return (
      title: title ?? text.chooseDate,
      cancel: cancel ?? text.cancel,
      confirm: confirm ?? text.confirm,
      start: text.startDate,
      end: text.endDate,
      date: text.date,
      invalid: text.invalidDate,
      outOfRange: text.dateOutOfRange,
      invalidRange: text.invalidDateRange,
      edit: text.typeDate,
      calendar: text.showCalendar,
      previous: text.previousMonth,
      next: text.nextMonth,
      year: text.chooseYear,
      firstWeekday: l.firstDayOfWeekIndex,
      weekdays: l.narrowWeekdays,
      monthName: l.formatMonthYear,
      fullDate: l.formatFullDate,
      shortDate: l.formatCompactDate,
      parse: l.parseCompactDate,
      previousIcon: AppIcon(AppIcons.chevronLeft),
      nextIcon: AppIcon(AppIcons.chevronRight),
      editIcon: AppIcon(AppIcons.keyboard),
      calendarIcon: AppIcon(AppIcons.calendar),
    );
  }

  static FluxTimeLabels timePicker(BuildContext context) {
    final l = of(context);
    final text = l._text;
    final periods = l._clock.dateSymbols.AMPMS;
    final clock = l._clock.pattern ?? '';
    return (
      title: text.chooseTime,
      cancel: text.cancel,
      confirm: text.confirm,
      invalid: text.invalidTime,
      hour: text.hour,
      minute: text.minute,
      am: periods.first,
      pm: periods.last,
      use24Hours:
          MediaQuery.alwaysUse24HourFormatOf(context) ||
          clock.contains('H') ||
          clock.contains('k'),
      increaseIcon: AppIcon(AppIcons.chevronUp),
      decreaseIcon: AppIcon(AppIcons.chevronDown),
    );
  }
}

class _ControlDelegate extends LocalizationsDelegate<ControlLocalizations> {
  const _ControlDelegate();

  // 本地 CLDR 符号表同步注册，无需在首帧等待文件或网络。
  static final _dateData = initializeDateFormatting();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<ControlLocalizations> load(Locale locale) {
    unawaited(_dateData);
    return SynchronousFuture(ControlLocalizations._(locale));
  }

  @override
  bool shouldReload(_ControlDelegate old) => false;
}
