import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'contract.dart';

const abiPath = 'tool/bridge/abi.json';

/// 只取 ffigen 传给 lookup 的原生类型。Dart 的 int 无法区分符号位、位宽和 size_t。
Map<String, String> nativeSignatures(String bindings) {
  final aliases = {
    for (final match in RegExp(
      r'typedef\s+(\w+)\s*=\s*([^;]+);',
    ).allMatches(bindings))
      match[1]!: match[2]!,
  };
  String canonical(String type) {
    final expanded = type.replaceAllMapped(
      RegExp(r'\b\w+\b'),
      (m) => aliases[m[0]] ?? m[0]!,
    );
    return expanded
        .replaceAll('ffi.', '')
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll(',)', ')')
        .replaceAll('Function(', ' Function(')
        .replaceAll(',', ', ');
  }

  final result = SplayTreeMap<String, String>();
  final lookups = RegExp(
    r"_lookup\s*<\s*ffi\.NativeFunction\s*<([^;]+?)>\s*>\s*\(\s*'(fluxdo_\w+)'\s*,?\s*\)",
  );
  for (final match in lookups.allMatches(bindings)) {
    final symbol = match[2]!;
    if (result.containsKey(symbol)) throw FormatException('重复的原生声明 $symbol');
    result[symbol] = canonical(match[1]!);
  }
  final missing = bindingSymbols(bindings).difference(result.keys.toSet());
  if (result.isEmpty || missing.isNotEmpty) {
    throw FormatException('无法完整提取原生类型 $missing，请检查 ffigen 输出格式');
  }
  return result;
}

/// 可以新增入口，已发布的签名只能通过新符号演进。
void requireCompatible(
  Map<String, String> previous,
  Map<String, String> current,
) {
  if (previous.isEmpty) throw const FormatException('ABI 基线为空');
  final changes = [
    for (final entry in previous.entries)
      if (current[entry.key] != entry.value)
        '${entry.key}  ${entry.value} → ${current[entry.key] ?? "已删除"}',
  ];
  if (changes.isNotEmpty) {
    throw StateError('原生 ABI 不兼容，请保留旧入口并新增版本化符号\n${changes.join("\n")}');
  }
}

String encodeSignatures(Map<String, String> signatures) =>
    '${const JsonEncoder.withIndent("  ").convert(signatures)}\n';

Map<String, String> _read(File file) =>
    (jsonDecode(file.readAsStringSync()) as Map).cast<String, String>();

/// 正常生成时只追加兼容的新入口，检查模式不会更新基线。
String validateAbi(
  String bindings, {
  required bool check,
  String path = abiPath,
}) {
  final current = nativeSignatures(bindings);
  final source = File(path).readAsStringSync().replaceAll('\r\n', '\n');
  final previous = (jsonDecode(source) as Map).cast<String, String>();
  requireCompatible(previous, current);
  final result = encodeSignatures(current);
  if (check && result != source) {
    throw StateError('ABI 基线未同步，请执行 mise r bridge');
  }
  return result;
}

void main(List<String> args) {
  if (args.length > 1) {
    stderr.writeln('用法：dart tool/bridge/abi.dart [历史基线路径]');
    exitCode = 64;
    return;
  }
  try {
    final bindings = File(bindingPath).readAsStringSync();
    final symbols = checkedBindings(
      File(shellPath).readAsStringSync(),
      bindings,
      preflight: File(preflightPath).readAsStringSync(),
    );
    validateAbi(bindings, check: true);
    if (args.isNotEmpty) {
      requireCompatible(_read(File(args.single)), _read(File(abiPath)));
    }
    stdout.writeln('[OK] ${symbols.length} 个 C ABI 签名兼容');
  } catch (error) {
    stderr.writeln('签名校验失败\n$error');
    exitCode = 1;
  }
}
