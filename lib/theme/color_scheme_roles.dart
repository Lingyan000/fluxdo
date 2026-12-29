import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 主题文件使用色板角色的公开名称。解析与拼写检查共用同一份定义。
abstract final class ColorSchemeRoles {
  static final _roles = FluxColorRole.values.asNameMap();

  static FluxPalette apply(FluxPalette scheme, Map<String, Color> overrides) =>
      scheme.withRoles({
        for (final entry in overrides.entries) ?_roles[entry.key]: entry.value,
      });

  static Set<String> unknownKeys(Map<String, Color> overrides) =>
      overrides.keys.where((key) => !_roles.containsKey(key)).toSet();
}
