import 'dart:io' as io;

const _encodedCookiePrefix = '~enc~';

enum CookieSameSite { unspecified, lax, strict, none }

enum CookieSource { unknown, dioResponse, setCookieHeader, webViewCdp, webViewManager, manualRestore }

class CanonicalCookie {
  CanonicalCookie({
    required this.name,
    required this.value,
    this.domain,
    this.path = '/',
    this.expiresAt,
    this.maxAge,
    this.maxAgeResolved = false,
    this.secure = false,
    this.httpOnly = false,
    this.sameSite = CookieSameSite.unspecified,
    this.hostOnly = true,
    this.persistent = false,
    DateTime? creationTime,
    DateTime? lastAccessTime,
    this.priority,
    this.sameParty = false,
    this.sourceScheme,
    this.sourcePort,
    this.partitionKey,
    this.partitioned = false,
    this.originUrl,
    this.source = CookieSource.unknown,
    this.version = 1,
    this.lastSyncedToWebViewAt,
    this.lastSyncedFromWebViewAt,
    this.rawSetCookie,
  }) : creationTime = creationTime ?? DateTime.now().toUtc(),
       lastAccessTime = lastAccessTime ?? DateTime.now().toUtc();

  final String name;
  final String value;
  final String? domain;
  final String path;
  final DateTime? expiresAt;
  final int? maxAge;
  /// 标记 [expiresAt] 是否已按收到响应时的 `Max-Age` 换算为绝对过期时间。
  /// 为 false 且存在 [maxAge] 时（如旧版磁盘记录或直接构造对象），按 RFC 6265
  /// `Max-Age` 优先于 `Expires` 的规则由 `creationTime + maxAge` 推导。
  final bool maxAgeResolved;
  final bool secure;
  final bool httpOnly;
  final CookieSameSite sameSite;
  final bool hostOnly;
  final bool persistent;
  final DateTime creationTime;
  final DateTime lastAccessTime;
  final String? priority;
  final bool sameParty;
  final String? sourceScheme;
  final int? sourcePort;
  final String? partitionKey;
  final bool partitioned;
  final String? originUrl;
  final CookieSource source;
  final int version;
  final DateTime? lastSyncedToWebViewAt;
  final DateTime? lastSyncedFromWebViewAt;
  final String? rawSetCookie;

  late final String? normalizedDomain = _computeNormalizedDomain();

  String? _computeNormalizedDomain() {
    final trimmed = domain?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      if (!hostOnly) return null;
      final originHost = Uri.tryParse(originUrl ?? '')?.host.trim();
      if (originHost == null || originHost.isEmpty) return null;
      return originHost.toLowerCase();
    }
    return trimmed.startsWith('.') ? trimmed.substring(1).toLowerCase() : trimmed.toLowerCase();
  }

  /// 有效绝对过期时间（UTC）。
  ///
  /// - 新版解析器在收到响应时已将 `Max-Age` 换算进 [expiresAt] 并置 [maxAgeResolved] 为 true，
  ///   后续替换同名 Cookie 继承旧 [creationTime] 时直接取 [expiresAt]，不重算；
  /// - 旧版持久化数据或直接构造对象未标记 [maxAgeResolved] 时，按 RFC 6265 §5.3
  ///   `Max-Age` 优先于原始 `Expires` 的规则由 `creationTime + maxAge` 计算。
  DateTime? get effectiveExpiresAt {
    if (maxAge != null && !maxAgeResolved) {
      return maxAge! <= 0
          ? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
          : creationTime.toUtc().add(Duration(seconds: maxAge!));
    }
    if (expiresAt != null) return expiresAt!.toUtc();
    if (maxAge != null) {
      return maxAge! <= 0
          ? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
          : creationTime.toUtc().add(Duration(seconds: maxAge!));
    }
    return null;
  }

  bool get isExpired {
    final expiry = effectiveExpiresAt;
    if (expiry == null) return false;
    return !expiry.isAfter(DateTime.now().toUtc());
  }

  /// Cookie 唯一标识为 (name, normalizedDomain, path, partitionKey)。
  /// 故意不含 hostOnly：同域名同名 cookie 只保留一份，新的替换旧的。
  /// 虽然 RFC 6265bis 将 host-only-flag 纳入 identity，但各平台 WebView API
  /// 无法可靠还原 hostOnly，保留它会导致同名 cookie 以不同 hostOnly 共存（多副本 bug）。
  ///
  /// 仅用于内存去重与索引（不写入磁盘）：采用长度前缀双射编码替代 `jsonEncode`，
  /// 严格区分 `null` 与 `""` 且对含 `:` / `|` 等特殊字符无碰撞；实例不可变，惰性缓存。
  late final String storageKey = _buildStorageKey();

  String _buildStorageKey() {
    final d = normalizedDomain;
    final pk = partitionKey;
    final dPart = d == null ? '-' : '${d.length}:$d';
    final pkPart = pk == null ? '-' : '${pk.length}:$pk';
    return '${name.length}:$name|$dPart|${path.length}:$path|$pkPart';
  }

  /// 同 storageKey 覆盖决策：本 cookie 是否比 [other] 更应保留（更新鲜）。
  ///
  /// 判定顺序：version 更高 > expiresAt 更晚 > creationTime 更晚。
  /// 用于防止 WebView 泛读到的旧值覆盖 jar 中由可信来源（dio Set-Cookie /
  /// CF challenge）写入的权威新值。
  bool isFresherThan(CanonicalCookie other) {
    if (version != other.version) return version > other.version;
    final a = effectiveExpiresAt;
    final b = other.effectiveExpiresAt;
    if (a != null && b != null) {
      if (a != b) return a.isAfter(b);
    } else if (a != null || b != null) {
      // 有过期时间的视为更完整/更新，优先保留
      return a != null;
    }
    return creationTime.isAfter(other.creationTime);
  }

  /// 从字段重建 Set-Cookie 头字符串
  /// 如果有 rawSetCookie 原始头则直接返回，否则从字段拼接
  String toSetCookieHeader() {
    if (rawSetCookie != null && rawSetCookie!.isNotEmpty) {
      return rawSetCookie!;
    }
    final buf = StringBuffer('$name=$value');
    if (!hostOnly && domain != null && domain!.isNotEmpty) {
      buf.write('; Domain=$domain');
    }
    if (path.isNotEmpty && path != '/') {
      buf.write('; Path=$path');
    } else {
      buf.write('; Path=/');
    }
    if (expiresAt != null) {
      buf.write('; Expires=${io.HttpDate.format(expiresAt!)}');
    }
    if (maxAge != null) {
      buf.write('; Max-Age=$maxAge');
    }
    if (secure) buf.write('; Secure');
    if (httpOnly) buf.write('; HttpOnly');
    switch (sameSite) {
      case CookieSameSite.lax:
        buf.write('; SameSite=Lax');
      case CookieSameSite.strict:
        buf.write('; SameSite=Strict');
      case CookieSameSite.none:
        buf.write('; SameSite=None');
      case CookieSameSite.unspecified:
        break;
    }
    if (partitioned) buf.write('; Partitioned');
    return buf.toString();
  }

  io.Cookie toIoCookie() {
    late final io.Cookie cookie;
    try {
      cookie = io.Cookie(name, value);
    } catch (_) {
      cookie = io.Cookie(name, '$_encodedCookiePrefix${Uri.encodeComponent(value)}');
    }
    cookie
      ..path = path
      ..secure = secure
      ..httpOnly = httpOnly;
    if (!hostOnly && domain != null && domain!.trim().isNotEmpty) {
      cookie.domain = domain!.trim();
    }
    if (expiresAt != null) cookie.expires = expiresAt!.toUtc();
    if (maxAge != null) cookie.maxAge = maxAge;
    return cookie;
  }

  CanonicalCookie copyWith({
    String? value,
    String? domain,
    String? path,
    DateTime? expiresAt,
    int? maxAge,
    bool? maxAgeResolved,
    bool? secure,
    bool? httpOnly,
    CookieSameSite? sameSite,
    bool? hostOnly,
    bool? persistent,
    DateTime? creationTime,
    DateTime? lastAccessTime,
    String? priority,
    bool? sameParty,
    String? sourceScheme,
    int? sourcePort,
    String? partitionKey,
    bool? partitioned,
    String? originUrl,
    CookieSource? source,
    int? version,
    DateTime? lastSyncedToWebViewAt,
    DateTime? lastSyncedFromWebViewAt,
    String? rawSetCookie,
  }) {
    return CanonicalCookie(
      name: name,
      value: value ?? this.value,
      domain: domain ?? this.domain,
      path: path ?? this.path,
      expiresAt: expiresAt ?? this.expiresAt,
      maxAge: maxAge ?? this.maxAge,
      maxAgeResolved: maxAgeResolved ?? this.maxAgeResolved,
      secure: secure ?? this.secure,
      httpOnly: httpOnly ?? this.httpOnly,
      sameSite: sameSite ?? this.sameSite,
      hostOnly: hostOnly ?? this.hostOnly,
      persistent: persistent ?? this.persistent,
      creationTime: creationTime ?? this.creationTime,
      lastAccessTime: lastAccessTime ?? this.lastAccessTime,
      priority: priority ?? this.priority,
      sameParty: sameParty ?? this.sameParty,
      sourceScheme: sourceScheme ?? this.sourceScheme,
      sourcePort: sourcePort ?? this.sourcePort,
      partitionKey: partitionKey ?? this.partitionKey,
      partitioned: partitioned ?? this.partitioned,
      originUrl: originUrl ?? this.originUrl,
      source: source ?? this.source,
      version: version ?? this.version,
      lastSyncedToWebViewAt: lastSyncedToWebViewAt ?? this.lastSyncedToWebViewAt,
      lastSyncedFromWebViewAt: lastSyncedFromWebViewAt ?? this.lastSyncedFromWebViewAt,
      rawSetCookie: rawSetCookie ?? this.rawSetCookie,
    );
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'value': value,
    'domain': domain,
    'path': path,
    'expiresAt': expiresAt?.toUtc().toIso8601String(),
    'maxAge': maxAge,
    if (maxAgeResolved) 'maxAgeResolved': true,
    'secure': secure,
    'httpOnly': httpOnly,
    'sameSite': sameSite.name,
    'hostOnly': hostOnly,
    'persistent': persistent,
    'creationTime': creationTime.toUtc().toIso8601String(),
    'lastAccessTime': lastAccessTime.toUtc().toIso8601String(),
    'priority': priority,
    'sameParty': sameParty,
    'sourceScheme': sourceScheme,
    'sourcePort': sourcePort,
    'partitionKey': partitionKey,
    'partitioned': partitioned,
    'originUrl': originUrl,
    'source': source.name,
    'version': version,
    'lastSyncedToWebViewAt': lastSyncedToWebViewAt?.toUtc().toIso8601String(),
    'lastSyncedFromWebViewAt': lastSyncedFromWebViewAt?.toUtc().toIso8601String(),
    'rawSetCookie': rawSetCookie,
  };

  factory CanonicalCookie.fromJson(Map<String, dynamic> json) {
    final parsedCreationTime =
        _parseDateTime(json['creationTime']) ?? DateTime.now().toUtc();
    final parsedMaxAge = json['maxAge'] as int?;
    final rawExpiresAt = _parseDateTime(json['expiresAt']);
    final alreadyResolved = _wasMaxAgeAlreadyApplied(
      json: json,
      parsedCreationTime: parsedCreationTime,
      parsedMaxAge: parsedMaxAge,
      rawExpiresAt: rawExpiresAt,
    );
    // 旧版未换算记录的 expiresAt 可能为空或保留原始 Expires 头，升级读入时按
    // RFC 6265 Max-Age 优先规则由 creationTime + maxAge 迁移；已由新版/中间版
    // 按收到响应时刻换算过 expiresAt 的记录直接保留其绝对到期时间。
    final migratedExpiresAt = (!alreadyResolved && parsedMaxAge != null)
        ? (parsedMaxAge <= 0
            ? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
            : parsedCreationTime.add(Duration(seconds: parsedMaxAge)))
        : rawExpiresAt;

    return CanonicalCookie(
      name: json['name'] as String,
      value: json['value'] as String? ?? '',
      domain: json['domain'] as String?,
      path: json['path'] as String? ?? '/',
      expiresAt: migratedExpiresAt,
      maxAge: parsedMaxAge,
      maxAgeResolved: alreadyResolved || parsedMaxAge != null,
      secure: json['secure'] as bool? ?? false,
      httpOnly: json['httpOnly'] as bool? ?? false,
      sameSite: _parseSameSite(json['sameSite'] as String?),
      hostOnly: json['hostOnly'] as bool? ?? true,
      persistent: json['persistent'] as bool? ?? false,
      creationTime: parsedCreationTime,
      lastAccessTime: _parseDateTime(json['lastAccessTime']) ?? DateTime.now().toUtc(),
      priority: json['priority'] as String?,
      sameParty: json['sameParty'] as bool? ?? false,
      sourceScheme: json['sourceScheme'] as String?,
      sourcePort: json['sourcePort'] as int?,
      partitionKey: json['partitionKey'] as String?,
      partitioned: json['partitioned'] as bool? ?? false,
      originUrl: json['originUrl'] as String?,
      source: _parseSource(json['source'] as String?),
      version: json['version'] as int? ?? 1,
      lastSyncedToWebViewAt: _parseDateTime(json['lastSyncedToWebViewAt']),
      lastSyncedFromWebViewAt: _parseDateTime(json['lastSyncedFromWebViewAt']),
      rawSetCookie: json['rawSetCookie'] as String?,
    );
  }

  static bool _wasMaxAgeAlreadyApplied({
    required Map<String, dynamic> json,
    required DateTime parsedCreationTime,
    required int? parsedMaxAge,
    required DateTime? rawExpiresAt,
  }) {
    if (json['maxAgeResolved'] == true) return true;
    if (rawExpiresAt == null) return false;
    final rawHeader = json['rawSetCookie'] as String?;
    if (rawHeader != null && rawHeader.isNotEmpty) {
      final headerExpires = _extractHeaderExpires(rawHeader);
      return headerExpires == null || headerExpires != rawExpiresAt;
    }
    if (json['source'] == CookieSource.dioResponse.name &&
        parsedMaxAge != null &&
        parsedMaxAge > 0) {
      final initialExpiry = parsedCreationTime.add(
        Duration(seconds: parsedMaxAge),
      );
      // 走 saveFromResponse(io.Cookie) 时磁盘无 rawSetCookie：
      // - 旧版 fromIoCookie 只原样拷贝整秒级 HttpDate（纯 Max-Age 时 rawExpiresAt 为 null）；
      // - 中间版 fromIoCookie 以 DateTime.now().add(Max-Age) 换算写入非空到期时刻，
      //   续期后晚于 initialExpiry 且带系统时钟亚秒精度。
      if (rawExpiresAt.isAfter(initialExpiry) &&
          (rawExpiresAt.millisecond != 0 || rawExpiresAt.microsecond != 0)) {
        return true;
      }
    }
    return false;
  }

  static DateTime? _extractHeaderExpires(String rawSetCookie) {
    for (final rawAttribute in rawSetCookie.split(';').skip(1)) {
      final attribute = rawAttribute.trim();
      final index = attribute.indexOf('=');
      if (index <= 0) continue;
      final key = attribute.substring(0, index).trim().toLowerCase();
      if (key != 'expires') continue;
      final attrValue = attribute.substring(index + 1).trim();
      try {
        return io.HttpDate.parse(attrValue).toUtc();
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  static DateTime? _parseDateTime(Object? value) {
    if (value is! String || value.isEmpty) return null;
    return DateTime.tryParse(value)?.toUtc();
  }

  static CookieSameSite _parseSameSite(String? value) {
    for (final item in CookieSameSite.values) {
      if (item.name == value) return item;
    }
    return CookieSameSite.unspecified;
  }

  static CookieSource _parseSource(String? value) {
    for (final item in CookieSource.values) {
      if (item.name == value) return item;
    }
    return CookieSource.unknown;
  }
}
