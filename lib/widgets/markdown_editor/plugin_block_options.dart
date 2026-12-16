import '../../l10n/s.dart';

Map<String, String> calendarTypes(AppLocalizations s) => {
  'dynamic': s.editor_calendarDynamic,
  'static': s.editor_calendarStatic,
};

Map<String, String> calendarViews(AppLocalizations s) => {
  '': s.editor_timezoneAuto,
  'dayGridMonth': s.editor_calendarMonth,
  'timeGridWeek': s.editor_calendarWeek,
  'timeGridDay': s.editor_calendarDay,
  'listYear': s.editor_calendarYear,
};
