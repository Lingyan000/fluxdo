import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show FluxdoTableStyle, FluxdoTableWidthMode;

/// 帖子正文内容展示样式配置。
///
/// 统一承载正文内各类富内容元素的展示偏好，通过 [FluxdoRenderStyle]
/// 注入渲染引擎。采用 JSON 对象持久化，后续扩展代码块、引用块、剧透、
/// 图片网格等展示选项时只需新增字段并提供默认值，向后兼容。
@immutable
class ContentDisplayStyle {
  /// 表格视觉风格（极简横线 / 卡片网格）。
  final FluxdoTableStyle tableStyle;

  /// 表格列宽分配方式（自适应 / 固定限宽）。
  final FluxdoTableWidthMode tableWidthMode;

  const ContentDisplayStyle({
    this.tableStyle = FluxdoTableStyle.minimal,
    this.tableWidthMode = FluxdoTableWidthMode.auto,
  });

  static const ContentDisplayStyle defaults = ContentDisplayStyle();

  bool get isDefault => this == defaults;

  ContentDisplayStyle copyWith({
    FluxdoTableStyle? tableStyle,
    FluxdoTableWidthMode? tableWidthMode,
  }) {
    return ContentDisplayStyle(
      tableStyle: tableStyle ?? this.tableStyle,
      tableWidthMode: tableWidthMode ?? this.tableWidthMode,
    );
  }

  /// 解析持久化 JSON；缺键或未知值回退默认，保证版本间兼容。
  factory ContentDisplayStyle.fromJsonString(String? raw) {
    if (raw == null || raw.isEmpty) return defaults;
    try {
      final json = jsonDecode(raw);
      if (json is! Map<String, dynamic>) return defaults;
      return ContentDisplayStyle(
        tableStyle: _parseTableStyle(json['tableStyle'] as String?),
        tableWidthMode: _parseTableWidthMode(json['tableWidthMode'] as String?),
      );
    } catch (_) {
      return defaults;
    }
  }

  String toJsonString() => jsonEncode({
    'tableStyle': tableStyle.name,
    'tableWidthMode': tableWidthMode.name,
  });

  static FluxdoTableStyle _parseTableStyle(String? value) {
    for (final v in FluxdoTableStyle.values) {
      if (v.name == value) return v;
    }
    return defaults.tableStyle;
  }

  static FluxdoTableWidthMode _parseTableWidthMode(String? value) {
    for (final v in FluxdoTableWidthMode.values) {
      if (v.name == value) return v;
    }
    return defaults.tableWidthMode;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ContentDisplayStyle &&
          other.tableStyle == tableStyle &&
          other.tableWidthMode == tableWidthMode;

  @override
  int get hashCode => Object.hash(tableStyle, tableWidthMode);
}
