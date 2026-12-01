import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:jovial_svg/jovial_svg.dart';

/// 随插件包或市场条目提供的单个静态 SVG 图标资源。
///
/// 在解析阶段即执行体积、危险标签与 `jovial_svg` 合法性校验，
/// 并惰性缓存解析后的 [ScalableImage]，避免列表滚动时重复解析 XML。
class MetaversePluginIconAsset {
  MetaversePluginIconAsset._({
    required this.svg,
    required this.monochrome,
    this.filledSvg,
  });

  static const maxSvgBytes = 8 * 1024;
  static final _namePattern = RegExp(r'^[a-z0-9_]+(?::[a-z0-9_-]+)?$');
  static final _forbiddenSvg = RegExp(
    r'<\s*(?:script|foreignObject|image|iframe|object|embed|use)\b|'
    r'\b(?:xlink:)?href\s*=|'
    r'\bon[a-z]+\s*=|'
    r'javascript\s*:|'
    r'url\s*\(',
    caseSensitive: false,
  );

  final String svg;
  final String? filledSvg;
  final bool monochrome;

  ScalableImage? _cachedNormal;
  ScalableImage? _cachedFilled;

  static bool isValidName(String name) =>
      name.isNotEmpty && name.length <= 64 && _namePattern.hasMatch(name);

  static String validateSvg(Object? raw) {
    if (raw is! String) throw const FormatException('图标 SVG 须为字符串');
    final trimmed = raw.trim();
    if (trimmed.isEmpty || utf8.encode(trimmed).length > maxSvgBytes) {
      throw const FormatException('图标 SVG 为空或超过大小限制');
    }
    if (!RegExp(r'^<svg\b', caseSensitive: false).hasMatch(trimmed) ||
        !RegExp(r'</svg>\s*$', caseSensitive: false).hasMatch(trimmed) ||
        _forbiddenSvg.hasMatch(trimmed)) {
      throw const FormatException('图标 SVG 包含不允许的标签或外部引用');
    }
    try {
      ScalableImage.fromSvgString(trimmed, warnF: (_) {});
    } catch (_) {
      throw const FormatException('图标 SVG 无法解析');
    }
    return trimmed;
  }

  factory MetaversePluginIconAsset.parse(Object? raw) {
    if (raw is! Map) throw const FormatException('图标定义无效');
    for (final key in raw.keys) {
      if (!const {'svg', 'filledSvg', 'monochrome'}.contains(key)) {
        throw FormatException('图标包含未知字段: $key');
      }
    }
    final svg = validateSvg(raw['svg']);
    final filledRaw = raw['filledSvg'];
    final filledSvg = filledRaw == null ? null : validateSvg(filledRaw);
    final monochromeRaw = raw['monochrome'];
    if (monochromeRaw != null && monochromeRaw is! bool) {
      throw const FormatException('图标 monochrome 字段须为布尔值');
    }
    return MetaversePluginIconAsset._(
      svg: svg,
      filledSvg: filledSvg,
      monochrome: monochromeRaw as bool? ?? true,
    );
  }

  factory MetaversePluginIconAsset.fromSvg(
    String svg, {
    String? filledSvg,
    bool monochrome = true,
  }) => MetaversePluginIconAsset._(
    svg: validateSvg(svg),
    filledSvg: filledSvg == null ? null : validateSvg(filledSvg),
    monochrome: monochrome,
  );

  ScalableImage resolveImage({bool filled = false}) {
    if (filled && filledSvg != null) {
      return _cachedFilled ??= ScalableImage.fromSvgString(
        filledSvg!,
        warnF: (_) {},
      );
    }
    return _cachedNormal ??= ScalableImage.fromSvgString(svg, warnF: (_) {});
  }

  Map<String, Object?> toJson() => {
    'svg': svg,
    if (filledSvg != null) 'filledSvg': filledSvg,
    'monochrome': monochrome,
  };

  @override
  bool operator ==(Object other) =>
      other is MetaversePluginIconAsset &&
      other.svg == svg &&
      other.filledSvg == filledSvg &&
      other.monochrome == monochrome;

  @override
  int get hashCode => Object.hash(svg, filledSvg, monochrome);
}

/// 插件携带的静态图标集合（单插件最多 64 个）。
@immutable
class MetaversePluginIconSet {
  const MetaversePluginIconSet._(this._entries);

  const MetaversePluginIconSet.empty() : _entries = const {};

  static const maxIcons = 64;

  final Map<String, MetaversePluginIconAsset> _entries;

  bool get isEmpty => _entries.isEmpty;
  bool get isNotEmpty => _entries.isNotEmpty;
  int get length => _entries.length;
  Iterable<String> get names => _entries.keys;

  MetaversePluginIconAsset? resolve(String? name) =>
      name == null ? null : _entries[name];

  factory MetaversePluginIconSet.fromMap(
    Map<String, MetaversePluginIconAsset> entries,
  ) {
    if (entries.length > maxIcons) {
      throw const FormatException('插件图标数量超过上限');
    }
    for (final name in entries.keys) {
      if (!MetaversePluginIconAsset.isValidName(name)) {
        throw FormatException('插件图标名称无效: $name');
      }
    }
    return MetaversePluginIconSet._(Map.unmodifiable(entries));
  }

  static MetaversePluginIconSet parse(Object? raw) {
    if (raw == null) return const MetaversePluginIconSet.empty();
    if (raw is! Map) throw const FormatException('插件图标集合格式无效');
    if (raw.length > maxIcons) throw const FormatException('插件图标数量超过上限');
    final parsed = <String, MetaversePluginIconAsset>{};
    for (final entry in raw.entries) {
      final name = entry.key;
      if (name is! String || !MetaversePluginIconAsset.isValidName(name)) {
        throw FormatException('插件图标名称无效: $name');
      }
      parsed[name] = MetaversePluginIconAsset.parse(entry.value);
    }
    return MetaversePluginIconSet._(Map.unmodifiable(parsed));
  }

  /// 仅抽取卡片/底栏等同步外壳所需的少量图标，避免安装索引膨胀。
  MetaversePluginIconSet pick(Iterable<String?> names) {
    if (_entries.isEmpty) return const MetaversePluginIconSet.empty();
    final picked = <String, MetaversePluginIconAsset>{};
    for (final name in names) {
      if (name != null && _entries.containsKey(name)) {
        picked[name] = _entries[name]!;
      }
    }
    return picked.isEmpty
        ? const MetaversePluginIconSet.empty()
        : MetaversePluginIconSet._(Map.unmodifiable(picked));
  }

  Map<String, Object?> toJson() {
    final keys = _entries.keys.toList()..sort();
    return {for (final key in keys) key: _entries[key]!.toJson()};
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! MetaversePluginIconSet ||
        other._entries.length != _entries.length) {
      return false;
    }
    for (final entry in _entries.entries) {
      if (other._entries[entry.key] != entry.value) return false;
    }
    return true;
  }

  @override
  int get hashCode {
    final keys = _entries.keys.toList()..sort();
    return Object.hashAll([for (final k in keys) Object.hash(k, _entries[k])]);
  }
}
