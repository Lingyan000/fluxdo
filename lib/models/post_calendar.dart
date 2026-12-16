import '../utils/time_utils.dart';
import 'mention_user.dart';

/// 动态日程由服务端聚合到首帖，楼层号指向实际维护这条日程的回复。
typedef CalendarEntry = ({
  DateTime start,
  DateTime? end,
  String title,
  int? postNumber,
  String? timezone,
  bool weekly,
});

class PostCalendar {
  const PostCalendar({this.entries = const [], this.groups = const {}});

  final List<CalendarEntry> entries;
  final Map<String, Map<String, List<MentionUser>>> groups;

  static PostCalendar? fromPost(Map<String, dynamic> json) {
    final details = json['calendar_details'];
    final members = json['group_timezones'];
    if (details is! List && members is! Map) return null;
    final entries = <CalendarEntry>[];
    if (details is List) {
      for (final row in details.whereType<Map>()) {
        final start = TimeUtils.parseUtcTime(row['from']?.toString());
        if (start == null) continue;
        entries.add((
          start: start,
          end: TimeUtils.parseUtcTime(row['to']?.toString()),
          title:
              [row['message'], row['name'], row['username']]
                  .whereType<String>()
                  .map((s) => s.trim())
                  .where((s) => s.isNotEmpty)
                  .firstOrNull ??
              '',
          postNumber: int.tryParse('${row['post_number']}'),
          timezone: row['timezone']?.toString(),
          weekly: row['recurring'] == '1.weeks' || row['recurring'] == '1.week',
        ));
      }
      entries.sort((a, b) => a.start.compareTo(b.start));
    }
    final groups = <String, Map<String, List<MentionUser>>>{};
    if (members is Map) {
      for (final entry in members.entries) {
        if (entry.key is! String || entry.value is! List) continue;
        final zones = <String, List<MentionUser>>{};
        for (final person in (entry.value as List).whereType<Map>()) {
          final name = person['username'];
          final zone = person['timezone'];
          if (name is! String ||
              name.isEmpty ||
              zone is! String ||
              zone.isEmpty) {
            continue;
          }
          zones
              .putIfAbsent(zone, () => [])
              .add(
                MentionUser(
                  username: name,
                  name: person['name'] as String?,
                  avatarTemplate: person['avatar_template'] as String?,
                ),
              );
        }
        groups[entry.key as String] = zones;
      }
    }
    return entries.isEmpty && groups.isEmpty
        ? null
        : PostCalendar(entries: entries, groups: groups);
  }
}
