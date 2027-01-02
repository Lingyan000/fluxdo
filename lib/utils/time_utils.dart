import 'package:flutter/foundation.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:intl/intl.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../l10n/s.dart';

/// 时间工具类 - 统一处理时间格式化和时区转换
class TimeUtils {
  TimeUtils._();

  static String _localTimezone = 'UTC';
  static bool _tzInitialized = false;
  static bool _localTzLoaded = false;
  static Future<void>? _initFuture;

  /// 设备本地 IANA 时区名（如 "Asia/Shanghai"）
  ///
  /// `initialize()` 执行前返回 "UTC"。
  static String get localTimezone => _localTimezone;

  /// 是否已完成时区数据库按需加载（供测试验证冷启动前未同步解包 TZDB）。
  @visibleForTesting
  static bool get isTimezoneInitializedForTesting =>
      _tzInitialized && tz.timeZoneDatabase.locations.isNotEmpty;

  /// 按需懒加载完整时区数据库（latest_all），首帧前 0ms 阻塞且完整保留任意历史年份 DST 精度。
  ///
  /// 幂等且可重复调用；所有依赖 `tz.*` 的转换方法在调用前均会自动触发本方法。
  static void ensureTimezoneInitialized() {
    if (_tzInitialized && tz.timeZoneDatabase.locations.isNotEmpty) return;
    tzdata.initializeTimeZones();
    _tzInitialized = true;
  }

  /// 仅供测试重置时区数据库初始化标记。
  @visibleForTesting
  static void resetTimezoneForTesting() {
    tz.timeZoneDatabase.clear();
    _tzInitialized = false;
    _localTzLoaded = false;
    _localTimezone = 'UTC';
    _initFuture = null;
  }

  /// 校验字符串是否为有效的 IANA 时区名（如 "Asia/Shanghai"、"UTC"）。
  ///
  /// 未提前调用 [initialize] 时自动懒加载时区库，避免单测或冷启动早期误判。
  static bool isValidTimezone(String timezone) {
    final trimmed = timezone.trim();
    if (trimmed.isEmpty || RegExp(r'[\s"\r\n\[\]]').hasMatch(trimmed)) {
      return false;
    }
    ensureTimezoneInitialized();
    try {
      tz.getLocation(trimmed);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 初始化时区数据库和设备本地时区（single-flight，失败回退 UTC，不抛异常）。
  ///
  /// 冷启动阶段应在首帧渲染后异步调用，绝不阻塞 `runApp()` 前首帧绘制。
  static Future<void> initialize() {
    if (_localTzLoaded && _tzInitialized && tz.timeZoneDatabase.locations.isNotEmpty) {
      return Future<void>.value();
    }
    return _initFuture ??= _initializeInternal();
  }

  static Future<void> _initializeInternal() async {
    ensureTimezoneInitialized();
    try {
      final info = await FlutterTimezone.getLocalTimezone();
      final name = info.identifier;
      tz.setLocalLocation(tz.getLocation(name));
      _localTimezone = name;
      _localTzLoaded = true;
    } catch (e) {
      debugPrint('[TimeUtils] 获取本地时区失败，回退 UTC: $e');
    } finally {
      _initFuture = null;
    }
  }

  /// 解析 UTC 时间字符串并转换为本地时间
  /// Discourse API 返回的时间是 UTC 格式
  static DateTime? parseUtcTime(String? timeString) {
    if (timeString == null || timeString.isEmpty) return null;

    try {
      // 解析为 UTC 时间
      final utcTime = DateTime.parse(timeString);
      // 转换为本地时间
      return utcTime.toLocal();
    } catch (e) {
      // ISO-8601 解不了时再试 HTTP-date（见 [parseHttpDate] 的说明）
      return parseHttpDate(timeString);
    }
  }

  /// 解析 RFC 7231 HTTP-date（形如 `Wed, 21 Oct 2015 07:28:00 GMT`）
  ///
  /// Discourse 绝大多数时间字段是 ISO-8601，但少数接口用 Ruby 的 `httpdate`
  /// 输出（如 MessageBus `/do-not-disturb/:id` 的 `ends_at`）。这种格式
  /// `DateTime.parse` 直接抛异常 —— 若静默当成 null，勿扰模式会被误判为
  /// 未开启，照常弹通知。
  ///
  /// 返回本地时间（与 [parseUtcTime] 一致）。
  static DateTime? parseHttpDate(String? timeString) {
    if (timeString == null || timeString.isEmpty) return null;
    try {
      // HTTP-date 固定用英文星期/月份缩写且始终是 GMT，
      // 锁死 en_US 避免跟随设备区域变化
      final format = DateFormat('EEE, dd MMM yyyy HH:mm:ss', 'en_US');
      final trimmed = timeString.trim();
      final withoutZone = trimmed.endsWith('GMT')
          ? trimmed.substring(0, trimmed.length - 3).trim()
          : trimmed;
      return format.parseUtc(withoutZone).toLocal();
    } catch (e) {
      return null;
    }
  }

  /// 解析带 IANA 时区的日期时间，返回本地 DateTime
  ///
  /// - [date]: "YYYY-MM-DD" 格式
  /// - [time]: "HH:mm:ss" / "HH:mm" 格式，可选
  /// - [ianaZone]: IANA 时区名（如 "Asia/Shanghai"），不识别或为空时按 UTC 处理
  ///
  /// 用于解析 `discourse-local-date` 的 `data-date` + `data-time` + `data-timezone`。
  static DateTime? parseZonedTime(
    String? date, {
    String? time,
    String? ianaZone,
  }) {
    if (date == null || date.isEmpty) return null;
    try {
      final dateParts = date.split('-');
      if (dateParts.length < 3) return null;
      final y = int.parse(dateParts[0]);
      final m = int.parse(dateParts[1]);
      final d = int.parse(dateParts[2]);

      var hour = 0, minute = 0, second = 0;
      if (time != null && time.isNotEmpty) {
        final tp = time.split(':');
        if (tp.isNotEmpty) hour = int.tryParse(tp[0]) ?? 0;
        if (tp.length > 1) minute = int.tryParse(tp[1]) ?? 0;
        if (tp.length > 2) second = int.tryParse(tp[2]) ?? 0;
      }

      ensureTimezoneInitialized();
      tz.Location location;
      try {
        location = tz.getLocation(
          (ianaZone == null || ianaZone.isEmpty) ? 'Etc/UTC' : ianaZone,
        );
      } catch (_) {
        location = tz.getLocation('Etc/UTC');
      }

      final tzDt = tz.TZDateTime(location, y, m, d, hour, minute, second);
      return DateTime.fromMillisecondsSinceEpoch(tzDt.millisecondsSinceEpoch);
    } catch (_) {
      return null;
    }
  }

  /// 将本地 DateTime 以指定 IANA 时区格式化
  ///
  /// 用于多时区预览（如 tooltip 里显示东京、纽约对应时间）。
  static DateTime? convertToZone(DateTime? time, String ianaZone) {
    if (time == null) return null;
    ensureTimezoneInitialized();
    try {
      final loc = tz.getLocation(ianaZone);
      final tzDt = tz.TZDateTime.from(time, loc);
      // 使用 TZDateTime 的 year/month/day/... 字段构造一个“墙上时间”DateTime
      return DateTime(
        tzDt.year,
        tzDt.month,
        tzDt.day,
        tzDt.hour,
        tzDt.minute,
        tzDt.second,
      );
    } catch (_) {
      return null;
    }
  }

  /// 判断两个 IANA 时区在给定时刻是否等价
  ///
  /// 对齐 Discourse `_isEqualZones`：
  /// 1. 字符串相等或包含关系（如 "Asia/Shanghai" 与 "Shanghai"）
  /// 2. 在指定时刻的 UTC 偏移相同（考虑 DST）
  ///
  /// [at] 不传则用当前时刻，与 moment.tz(zone).utcOffset() 的行为一致。
  static bool isSameZone(String? a, String? b, {DateTime? at}) {
    if (a == null || b == null) return false;
    if (a.isEmpty || b.isEmpty) return false;
    if (a == b) return true;
    if (a.contains(b) || b.contains(a)) return true;
    ensureTimezoneInitialized();
    try {
      final locA = tz.getLocation(a);
      final locB = tz.getLocation(b);
      final ms = (at ?? DateTime.now()).millisecondsSinceEpoch;
      return locA.timeZone(ms).offset == locB.timeZone(ms).offset;
    } catch (_) {
      return false;
    }
  }

  /// 格式化时间为相对时间（刚刚、X分钟前、X小时前等）
  /// 适用于列表页等需要简洁显示的场景
  static String formatRelativeTime(DateTime? time) {
    if (time == null) return '';

    final now = DateTime.now();
    final diff = now.difference(time);

    if (diff.inSeconds < 60) return S.current.time_justNow;
    if (diff.inMinutes < 60) return S.current.time_minutesAgo(diff.inMinutes);
    if (diff.inHours < 24) return S.current.time_hoursAgo(diff.inHours);
    if (diff.inDays < 7) return S.current.time_daysAgo(diff.inDays);
    if (diff.inDays < 30) return S.current.time_weeksAgo((diff.inDays / 7).floor());
    if (diff.inDays < 365) return S.current.time_monthsAgo((diff.inDays / 30).floor());
    return S.current.time_yearsAgo((diff.inDays / 365).floor());
  }

  /// 格式化时间为详细时间字符串
  /// 格式：2024-01-15 14:30
  /// 适用于详情页等需要精确时间的场景
  static String formatDetailTime(DateTime? time) {
    if (time == null) return '';

    final formatter = DateFormat('yyyy-MM-dd HH:mm');
    return formatter.format(time);
  }

  /// 格式化时间为短日期
  /// 格式：1月15日
  static String formatShortDate(DateTime? time) {
    if (time == null) return '';

    return S.current.time_shortDate(time.month, time.day);
  }

  /// 格式化时间为完整日期
  /// 格式：2024年1月15日
  static String formatFullDate(DateTime? time) {
    if (time == null) return '';

    return S.current.time_fullDate(time.year, time.month, time.day);
  }

  /// 格式化时间为 Tooltip 精确时间
  /// 格式：2024年1月15日 14:30:25
  /// 适用于长按显示精确时间的场景
  static String formatTooltipTime(DateTime? time) {
    if (time == null) return '';

    final hh = time.hour.toString().padLeft(2, '0');
    final mm = time.minute.toString().padLeft(2, '0');
    final ss = time.second.toString().padLeft(2, '0');
    return S.current.time_tooltipTime(time.year, time.month, time.day, hh, mm, ss);
  }

  /// 格式化时间为智能日期标签
  /// 今天显示"今天"、昨天显示"昨天"、同年显示"1月15日"、跨年显示"2024年1月15日"
  static String formatSmartDate(DateTime? time) {
    if (time == null) return '';

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final date = DateTime(time.year, time.month, time.day);

    if (date == today) return S.current.time_today;
    if (date == today.subtract(const Duration(days: 1))) return S.current.time_yesterday;
    if (time.year == now.year) return S.current.time_shortDate(time.month, time.day);
    return S.current.time_fullDate(time.year, time.month, time.day);
  }

  /// 格式化时间为紧凑格式
  /// 格式：01-15 14:30
  /// 适用于聊天引用等空间有限的场景
  static String formatCompactTime(DateTime? time) {
    if (time == null) return '';

    final formatter = DateFormat('MM-dd HH:mm');
    return formatter.format(time);
  }

  /// 用于日期标签的日历日期，不转换时区。
  static String formatIsoDate(DateTime time) =>
      '${time.year.toString().padLeft(4, '0')}-'
      '${time.month.toString().padLeft(2, '0')}-'
      '${time.day.toString().padLeft(2, '0')}';

  /// 时:分(聊天气泡内联时间;日期已由分隔线承载)
  static String formatClockTime(DateTime? time) {
    if (time == null) return '';
    return DateFormat('HH:mm').format(time);
  }

  /// 等宽时间列，精确到秒。
  static String formatClockTimeWithSeconds(DateTime? time) {
    if (time == null) return '';
    return '${time.hour.toString().padLeft(2, '0')}:'
        '${time.minute.toString().padLeft(2, '0')}:'
        '${time.second.toString().padLeft(2, '0')}';
  }

  /// 日志跨天分隔的短日期。
  static String formatMonthDay(DateTime time) => '${time.month}-${time.day}';
}
