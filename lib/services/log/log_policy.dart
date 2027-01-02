import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// 同一次脱敏的结果。订阅者读取字段，文件缓冲直接使用带换行符的 UTF-8 快照。
final class PreparedLog {
  PreparedLog._(this.entry) : line = utf8.encode('${jsonEncode(entry)}\n');

  final Map<String, dynamic> entry;
  final Uint8List line;
}

/// 落盘与导出共用的边界：稳定字段、敏感值过滤、单条容量。
class LogPolicy {
  static final String sessionId =
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${Random.secure().nextInt(1 << 32).toRadixString(36)}';
  static int _sequence = 0;
  static int get sequence => _sequence;
  static String newTraceId() => '$sessionId-${++_sequence}';
  static final _secret = RegExp(
    r'^(authorization|proxy-authorization|cookie|set-cookie|password|pay_key|verifier|code_verifier|token|access_token|refresh_token|api_key|apikey|secret|tls_session_cache_key|x-csrf-token)$',
    caseSensitive: false,
  );
  static final _url = RegExp(r'https?://[^\s<>"\x27]+');
  // 自定义解析地址与节点表地址可能把密钥放在路径中；设备名称与代理地址也不属于公开诊断信息。
  static final _privateField = RegExp(
    r'^(computer_?name|user_?name|proxy_?(host|address|url)|doh_?(server(_?ech)?|url)|(custom_?)?atlas(_?routes)?_?url|edge_select_atlas_url)$',
    caseSensitive: false,
  );
  static final _request = RegExp(
    r'(\bRequest\s+[A-Z]+)\s+(?:https?://|/)[^\s]+',
  );
  static final _invalidDoh = RegExp(
    r'(Invalid DOH URL|Unsupported DOH URL scheme|Missing host in DOH URL|Missing URL scheme)[^\r\n]*',
    caseSensitive: false,
  );
  static final _doh = RegExp(
    r'\bDoH\s+https?://[^\s，,）)]+',
    caseSensitive: false,
  );
  static final _proxy = RegExp(
    r'((?:应用|系统)?代理|\bproxy)\s+(?:(?:https?|socks5?h?|ss)://)?(?:[^\s，,）)]+@)?(?:\[[0-9a-f:]+\]|[a-z0-9_.:-]+):\d+',
    caseSensitive: false,
  );
  static final _user = RegExp(r'(/u/)[^/\s?#<>"\x27]+', caseSensitive: false);
  static final _avatar = RegExp(
    r'(/user_avatar/[^/\s]+/)[^/\s?#<>"\x27]+',
    caseSensitive: false,
  );
  static final _bearer = RegExp(r'Bearer\s+[^\s,;]+', caseSensitive: false);
  static final _assignment = RegExp(
    r'(authorization|cookie|set-cookie|password|pay_key|code_verifier|token|api_key|x-csrf-token)\s*[:=]\s*[^\r\n]+',
    caseSensitive: false,
  );
  static final _verifier = RegExp(
    r'\b(verifier)\s*=\s*[^\r\n]+',
    caseSensitive: false,
  );

  static final _delimiter = RegExp(r'[/=:\s]');

  static String cleanText(String text) {
    var value = text.length > 8192 ? text.substring(0, 8192) : text;
    // 所有规则至少需要斜杠、赋值符、冒号或空白，普通字段名可直接保留。
    // 仍需限制长文本，空白覆盖制表符和 Unicode 空白。
    if (value.length <= 4096 && !_delimiter.hasMatch(value)) return value;
    if (value.contains('Request') && value.contains('/')) {
      value = value.replaceAllMapped(_request, (m) => '${m[1]} [redacted]');
    }
    if (value.contains(' ') && _invalidDoh.hasMatch(value)) {
      value = value.replaceAllMapped(_invalidDoh, (m) => '${m[1]}: [redacted]');
    }
    if (value.contains('://')) {
      value = value.replaceAllMapped(_doh, (_) => 'DoH [redacted]');
    }
    if (value.contains(':') && _proxy.hasMatch(value)) {
      value = value.replaceAllMapped(_proxy, (m) => '${m[1]} [redacted]');
    }
    if (value.contains('://')) {
      value = value.replaceAllMapped(_url, (m) {
        final uri = Uri.tryParse(m[0]!);
        if (uri == null) return '[invalid-url]';
        return '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}${uri.path}';
      });
    }
    if (value.contains('/')) {
      value = value
          .replaceAllMapped(
            _user,
            (m) => '${m[1]}[user]${m[0]!.endsWith('.json') ? '.json' : ''}',
          )
          .replaceAllMapped(_avatar, (m) => '${m[1]}[user]');
    }
    if (_bearer.hasMatch(value)) {
      value = value.replaceAll(_bearer, 'Bearer [redacted]');
    }
    if (value.contains('=') || value.contains(':')) {
      value = value.replaceAllMapped(_assignment, (m) => '${m[1]}=[redacted]');
    }
    // 裸 verifier 只按参数赋值脱敏，保留平台证书校验器的诊断正文。
    if (value.contains('=')) {
      value = value.replaceAllMapped(_verifier, (m) => '${m[1]}=[redacted]');
    }
    return value.length > 4096
        ? '${value.substring(0, 4096)}…[truncated]'
        : value;
  }

  static Object? sanitize(Object? value) {
    var remaining = 256;
    Object? walk(Object? item, int depth) {
      if (--remaining < 0) return '[node-limit]';
      if (depth > 6) return '[depth-limit]';
      if (item is Map) {
        final isAtlasUrlSetting = item['setting'] == 'edge_select_atlas_url';
        final result = <String, dynamic>{};
        for (final e in item.entries.take(64)) {
          final key = e.key.toString();
          final redact =
              _secret.hasMatch(key) ||
              _privateField.hasMatch(key) ||
              (isAtlasUrlSetting &&
                  (e.key == 'value' || e.key == 'previousValue') &&
                  e.value is String &&
                  e.value != 'default' &&
                  e.value != 'custom');
          result[cleanText(key)] = redact
              ? '[redacted]'
              : walk(e.value, depth + 1);
        }
        return result;
      }
      if (item is Iterable) {
        return item.take(64).map((v) => walk(v, depth + 1)).toList();
      }
      if (item == null || item is num || item is bool) return item;
      return cleanText(item.toString());
    }

    return walk(value, 0);
  }

  static Map<String, dynamic> normalize(Map<String, dynamic> source) =>
      prepare(source).entry;

  static PreparedLog prepare(Map<String, dynamic> source) {
    final entry = sanitize(source) as Map<String, dynamic>;
    // 公共字段可能排在第 64 个键之后，补取时也要先过脱敏边界。
    Object? metadata(String key) {
      final value = entry[key];
      if (value != null) return value;
      final original = source[key];
      return original == null ? null : sanitize(original);
    }

    final level = metadata('level');
    final type = metadata('type');
    entry['schemaVersion'] = 2;
    entry['sessionId'] = sessionId;
    entry['seq'] = ++_sequence;
    entry['timestamp'] =
        metadata('timestamp') ?? DateTime.now().toIso8601String();
    entry['level'] = level == 'warn' ? 'warning' : level ?? 'info';
    entry['type'] = type ?? 'general';
    entry['event'] = metadata('event') ?? type ?? 'message';
    final prepared = PreparedLog._(entry);
    // 单条容量按 JSON 本身计算，换行只计入队列和文件大小。
    if (prepared.line.length - 1 > 16 * 1024) {
      final retained = <String, dynamic>{
        for (final key in [
          'schemaVersion',
          'sessionId',
          'seq',
          'timestamp',
          'level',
          'type',
          'event',
          'message',
          'traceId',
          'attemptId',
          'coreRequestId',
          'errorType',
          'pluginId',
          'pluginVersion',
          'runtimeId',
          'surfaceId',
          'emitter',
        ])
          if (entry.containsKey(key)) key: entry[key],
      };
      retained['truncated'] = true;
      return PreparedLog._(retained);
    }
    return prepared;
  }

  /// 损坏行在列表中跳过，导出时仍需计入诊断摘要。
  static Map<String, dynamic>? decodeLine(String line) {
    try {
      final row = jsonDecode(line);
      return row is Map<String, dynamic> ? row : null;
    } on FormatException {
      return null;
    }
  }

  /// 默认导出仍在本地保留的历史；需要当前启动时显式传 fullHistory: false。
  static String export(
    String content, {
    bool fullHistory = true,
    Iterable<Map<String, dynamic>> headers = const [],
  }) => exportRows(
    LineSplitter.split(content).map(decodeLine),
    currentSessionId: sessionId,
    fullHistory: fullHistory,
    headers: headers,
  );

  /// 后台导出复用排序时解析的记录，启动标识由写日志的 isolate 提供。
  static String exportRows(
    Iterable<Map<String, dynamic>?> rows, {
    required String currentSessionId,
    required bool fullHistory,
    required Iterable<Map<String, dynamic>> headers,
  }) {
    final body = StringBuffer();
    final levels = <String, int>{};
    final events = <String, int>{};
    var count = 0;
    var invalid = 0;
    for (final entry in rows) {
      if (entry == null) {
        invalid++;
        continue;
      }
      if (!fullHistory && entry['sessionId'] != currentSessionId) continue;
      final Map<String, dynamic> row;
      try {
        row = sanitize(entry) as Map<String, dynamic>;
        body.writeln(jsonEncode(row));
      } catch (_) {
        invalid++;
        continue;
      }
      count++;
      levels.update('${row['level']}', (n) => n + 1, ifAbsent: () => 1);
      events.update(
        '${row['event'] ?? row['type']}',
        (n) => n + 1,
        ifAbsent: () => 1,
      );
    }
    final prefix = headers
        .map((header) => '${jsonEncode(sanitize(header))}\n')
        .join();
    final summary = jsonEncode({
      '_header': 'diagnostic_summary',
      'schemaVersion': 2,
      'sessionId': currentSessionId,
      'scope': fullHistory ? 'retained_history' : 'current_session',
      'entries': count,
      'levels': levels,
      'events': events,
      'invalidLines': invalid,
    });
    return '$prefix$summary\n${body.isEmpty ? '\n' : body}';
  }
}
