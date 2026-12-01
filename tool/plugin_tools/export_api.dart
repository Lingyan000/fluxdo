import 'dart:convert';
import 'dart:io';

import 'package:fluxdo_plugin_runtime/fluxdo_plugin_runtime.dart';

/// 直接读取运行时类型，SDK 校验不再用正则猜测 Dart 枚举语法。
void main() {
  stdout.writeln(
    jsonEncode({
      'features': PluginFeatures.supported.toList()..sort(),
      'methods': {
        for (final method in PluginMethod.values)
          method.wireName: {'taskAllowed': method.taskAllowed},
      },
    }),
  );
}
