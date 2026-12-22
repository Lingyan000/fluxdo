import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../../utils/time_utils.dart';

/// Cloudflare 节点优选的常量与持久化键名。
class EdgeSelectConstants {
  EdgeSelectConstants._();

  static const List<String> defaultHosts = ['linux.do', 'ldstatic.com'];
  static const String defaultProbeHost = 'linux.do';
  static const String atlasRoutesUrl = 'https://atlas.1molchuan.top/v1/routes';
  static const Duration pollInterval = Duration(seconds: 20);
  static const Duration fastPollInterval = Duration(seconds: 1);

  /// SharedPreferences 持久化键名（与 Rust/Dart 接口约定保持一致）。
  static const String enabledKey = 'edge_select_enabled';
  static const String atlasKey = 'edge_select_atlas';
  static const String atlasUrlKey = 'edge_select_atlas_url';
  static const String communityKey = 'edge_select_community';
  static const String stateKey = 'edge_select_state';

  /// 校验并规范化自定义 Atlas 节点表地址；不合法时返回 null。
  ///
  /// 与核心侧校验规则保持一致：先去除首尾空白，仅接受 `https://`、
  /// 非空主机名、合法端口（1..65535，拒绝空端口与非数字端口）、
  /// 不含 userinfo、不含空白/非 ASCII 字符与 fragment。
  static String? parseValidAtlasUrl(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.codeUnits.any((c) => c <= 0x20 || c >= 0x7f)) return null;
    if (!trimmed.toLowerCase().startsWith('https://')) return null;
    final normalized = 'https://${trimmed.substring('https://'.length)}';
    if (normalized.contains('#')) return null;

    // 显式校验 authority 与端口，补齐 Dart Uri.tryParse 对端口 0、超 65535 及空端口的宽松行为。
    final rest = normalized.substring('https://'.length);
    final authorityEnd = rest.indexOf(RegExp(r'[/?#]'));
    final authority = authorityEnd == -1
        ? rest
        : rest.substring(0, authorityEnd);
    if (authority.isEmpty || authority.contains('@')) return null;

    final String portPart;
    if (authority.startsWith('[')) {
      final closeBracket = authority.indexOf(']');
      if (closeBracket <= 1) return null;
      final afterBracket = authority.substring(closeBracket + 1);
      if (afterBracket.isEmpty) {
        portPart = '';
      } else if (afterBracket.startsWith(':')) {
        portPart = afterBracket.substring(1);
        if (portPart.isEmpty) return null;
      } else {
        return null;
      }
    } else {
      final colonIndex = authority.indexOf(':');
      if (colonIndex == -1) {
        portPart = '';
      } else {
        if (colonIndex == 0 || authority.indexOf(':', colonIndex + 1) != -1) {
          return null;
        }
        portPart = authority.substring(colonIndex + 1);
        if (portPart.isEmpty) return null;
      }
    }

    if (portPart.isNotEmpty) {
      if (!RegExp(r'^\d+$').hasMatch(portPart)) return null;
      final port = int.tryParse(portPart);
      if (port == null || port < 1 || port > 65535) return null;
    }

    final uri = Uri.tryParse(normalized);
    if (uri == null ||
        uri.scheme != 'https' ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      return null;
    }
    if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) {
      return null;
    }
    return normalized;
  }

  /// 只有未设置或明确指定默认地址才使用默认服务。保留损坏的配置供用户修正。
  static String? normalizeCustomAtlasUrl(String? raw) {
    if (raw == null) return null;
    final valid = parseValidAtlasUrl(raw);
    return valid == atlasRoutesUrl ? null : valid ?? raw;
  }
}

/// Cloudflare 节点优选用户配置。
@immutable
class EdgeSelectSettings {
  const EdgeSelectSettings({
    this.enabled = false,
    this.atlasEnabled = true,
    this.communityEnabled = true,
    this.customAtlasUrl,
  });

  final bool enabled;
  final bool atlasEnabled;
  final bool communityEnabled;

  /// 用户自定义的 Atlas 节点表地址；为 null 时使用默认地址。
  final String? customAtlasUrl;

  /// 当前是否使用默认 Atlas 地址。
  bool get isUsingDefaultAtlasUrl => customAtlasUrl == null;

  /// 自定义地址无效时只暂停 Atlas，其他来源仍可参与优选。
  String? get effectiveAtlasUrl => isUsingDefaultAtlasUrl
      ? EdgeSelectConstants.atlasRoutesUrl
      : EdgeSelectConstants.parseValidAtlasUrl(customAtlasUrl);

  EdgeSelectSettings copyWith({
    bool? enabled,
    bool? atlasEnabled,
    bool? communityEnabled,
    String? Function()? customAtlasUrl,
  }) {
    return EdgeSelectSettings(
      enabled: enabled ?? this.enabled,
      atlasEnabled: atlasEnabled ?? this.atlasEnabled,
      communityEnabled: communityEnabled ?? this.communityEnabled,
      customAtlasUrl: customAtlasUrl != null
          ? customAtlasUrl()
          : this.customAtlasUrl,
    );
  }

  /// 构造下发给网络核心 `fluxdo_net_set_edge_select` 的配置 JSON 对象。
  Map<String, dynamic> toCoreConfig({
    Object? state,
    List<String> hosts = EdgeSelectConstants.defaultHosts,
    String probeHost = EdgeSelectConstants.defaultProbeHost,
    String? atlasRoutesUrl,
  }) {
    return {
      'enabled': enabled,
      'hosts': hosts,
      'probeHost': probeHost,
      'atlasRoutesUrl': (enabled && atlasEnabled)
          ? (atlasRoutesUrl ?? effectiveAtlasUrl)
          : null,
      'communityDomains': enabled && communityEnabled,
      'state': state,
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is EdgeSelectSettings &&
        other.enabled == enabled &&
        other.atlasEnabled == atlasEnabled &&
        other.communityEnabled == communityEnabled &&
        other.customAtlasUrl == customAtlasUrl;
  }

  @override
  int get hashCode =>
      Object.hash(enabled, atlasEnabled, communityEnabled, customAtlasUrl);
}

/// 节点优选运行阶段。
enum EdgeSelectPhase {
  idle,
  racing,
  ready,
  failed,
  unknown;

  static EdgeSelectPhase fromJsonValue(Object? raw) {
    if (raw is! String) return EdgeSelectPhase.unknown;
    return switch (raw.trim().toLowerCase()) {
      'idle' => EdgeSelectPhase.idle,
      'racing' => EdgeSelectPhase.racing,
      'ready' => EdgeSelectPhase.ready,
      'failed' => EdgeSelectPhase.failed,
      _ => EdgeSelectPhase.unknown,
    };
  }
}

/// 当前选出的最优边缘节点。
@immutable
class EdgeSelectWinner {
  const EdgeSelectWinner({
    required this.ip,
    this.family,
    this.rttMs,
    this.selectedAt,
  });

  final String ip;
  final String? family;
  final int? rttMs;
  final DateTime? selectedAt;

  static EdgeSelectWinner? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final ipRaw = raw['ip'];
    if (ipRaw is! String) return null;
    final ip = ipRaw.trim();
    if (ip.isEmpty) return null;

    final familyRaw = raw['family'];
    final family = familyRaw is String && familyRaw.trim().isNotEmpty
        ? familyRaw.trim()
        : null;

    final rttRaw = raw['rttMs'];
    final rttMs = rttRaw is num && rttRaw.isFinite ? rttRaw.round() : null;

    final selectedAtRaw = raw['selectedAt'];
    final selectedAt = selectedAtRaw is String
        ? TimeUtils.parseUtcTime(selectedAtRaw)
        : null;

    return EdgeSelectWinner(
      ip: ip,
      family: family,
      rttMs: rttMs,
      selectedAt: selectedAt,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is EdgeSelectWinner &&
        other.ip == ip &&
        other.family == family &&
        other.rttMs == rttMs &&
        other.selectedAt == selectedAt;
  }

  @override
  int get hashCode => Object.hash(ip, family, rttMs, selectedAt);
}

/// 网络核心返回的节点优选状态快照。
@immutable
class EdgeSelectStatus {
  const EdgeSelectStatus({
    required this.enabled,
    required this.phase,
    this.winner,
    this.tested = 0,
    this.passed = 0,
    this.lastError,
    this.lastRaceAt,
    this.state,
  });

  final bool enabled;
  final EdgeSelectPhase phase;
  final EdgeSelectWinner? winner;
  final int tested;
  final int passed;
  final String? lastError;
  final DateTime? lastRaceAt;

  /// 核心返回的不透明状态对象，供 Dart 落盘并在下次配置时原样回传。
  final Object? state;

  /// 容错解析核心返回的状态 JSON；非法 JSON 或非对象载荷返回 null。
  static EdgeSelectStatus? tryParseJson(String? rawJson) {
    if (rawJson == null || rawJson.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map) return null;
      return EdgeSelectStatus.fromJson(decoded.cast<String, dynamic>());
    } catch (_) {
      return null;
    }
  }

  factory EdgeSelectStatus.fromJson(Map<String, dynamic> json) {
    final testedRaw = json['tested'];
    final passedRaw = json['passed'];
    final lastErrorRaw = json['lastError'];
    final lastRaceAtRaw = json['lastRaceAt'];

    return EdgeSelectStatus(
      enabled: json['enabled'] == true,
      phase: EdgeSelectPhase.fromJsonValue(json['phase']),
      winner: EdgeSelectWinner.tryFromJson(json['winner']),
      tested: testedRaw is num && testedRaw.isFinite ? testedRaw.toInt() : 0,
      passed: passedRaw is num && passedRaw.isFinite ? passedRaw.toInt() : 0,
      lastError: lastErrorRaw is String && lastErrorRaw.trim().isNotEmpty
          ? lastErrorRaw.trim()
          : null,
      lastRaceAt: lastRaceAtRaw is String
          ? TimeUtils.parseUtcTime(lastRaceAtRaw)
          : null,
      state: json['state'],
    );
  }
}

/// 保存或下发自定义 Atlas 节点表地址的结果。
enum EdgeSelectAtlasUrlResult {
  /// 已保存（优选开启且核心运行时，同时已被网络核心接受）。
  saved,

  /// 地址格式不合法（未保存、未下发）。
  invalidUrl,

  /// 网络核心拒绝该配置（已保留原配置、未落盘）。
  coreRejected,

  /// 本地存储未能保存设置。
  saveFailed,

  /// 服务未初始化、当前核心不支持或已释放。
  notReady,
}

/// 手动触发重新优选的结果。
enum EdgeSelectReselectResult {
  /// 核心已接受并开始新一轮测速优选（返回码 0）。
  started,

  /// 仍在手动重测冷却期内（返回码 1）。
  cooldown,

  /// 当前原生核心不支持节点优选。
  unsupported,

  /// 调用失败（返回负值或核心未就绪）。
  failed,
}

/// 对任意 JSON 值按排序后的键做规范化序列化，用于稳定判断 `state` 是否有变化。
String canonicalEdgeSelectJson(Object? value) {
  return jsonEncode(_normalizeJsonValue(value));
}

Object? _normalizeJsonValue(Object? value) {
  if (value is Map) {
    final entries = value.entries.toList()
      ..sort((a, b) => a.key.toString().compareTo(b.key.toString()));
    return <String, Object?>{
      for (final entry in entries)
        entry.key.toString(): _normalizeJsonValue(entry.value),
    };
  }
  if (value is List) {
    return [for (final item in value) _normalizeJsonValue(item)];
  }
  return value;
}
