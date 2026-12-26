const bindingPath = 'lib/services/native/generated/fluxdo_ffi.g.dart';
const preflightPath = 'lib/services/native/generated/ffi_preflight.g.dart';
const shellPath = 'core/fluxdo_core/src/lib.rs';
const frbRustPath = 'core/fluxdo_core/src/frb_generated.rs';
const frbDartDir = 'lib/services/native/generated/frb';
const frbExportsPath = 'tool/bridge/frb_exports.json';

/// FRB 读取完整依赖图失败时会给默认库名填 UNKNOWN。只从工作区的
/// cdylib 目标确定库名，避免跨平台依赖是否已缓存改变生成结果。
String resolveFrbLibraryStem(String source, Map<String, dynamic> metadata) {
  final targets = [
    for (final package in metadata['packages'] as List)
      for (final target in package['targets'] as List)
        if ((target['kind'] as List).contains('cdylib'))
          target['name'] as String,
  ];
  if (targets.length != 1 || targets.single.isEmpty) {
    throw const FormatException('核心工作区必须有唯一的 cdylib 目标');
  }
  final name = targets.single.replaceAll('-', '_');
  final matches = RegExp(r"ExternalLibraryLoaderConfig\(\s*stem:\s*'([^']*)'")
      .allMatches(source);
  if (matches.length != 1) {
    throw const FormatException('无法唯一确定 FRB 默认库名');
  }
  final match = matches.single;
  final stem = match[1]!;
  if (stem == name) return source;
  if (stem != 'UNKNOWN') {
    throw FormatException('FRB 默认库名 $stem 与 Cargo 目标 $name 不一致');
  }
  return source.replaceRange(
    match.start,
    match.end,
    match[0]!.replaceFirst("'UNKNOWN'", "'$name'"),
  );
}

/// FRB 的运行时入口由依赖包生成。Dart_ 开头的调用由虚拟机提供。
List<String> frbRuntimeSymbols(String bindings) {
  final source = bindings.replaceAll(RegExp(r'//[^\n]*'), '');
  final lookups = RegExp(r"_lookup\s*<[^;]+?>\s*\(\s*'(\w+)'\s*,?\s*\)")
      .allMatches(source)
      .toList();
  final symbols =
      lookups
          .map((match) => match[1]!)
          .where((name) => !name.startsWith('Dart_'))
          .toSet()
          .toList()
        ..sort();
  if (symbols.isEmpty ||
      lookups.length != RegExp(r'_lookup\s*<').allMatches(source).length) {
    throw const FormatException('无法完整提取 FRB 运行时符号，请检查生成绑定格式');
  }
  return symbols;
}

/// 锚点映射到所属平台，null 表示五端共用。整组条件和单项条件同时生效。
Map<String, String?> _exportTargets(String shell, {required bool debug}) {
  ({bool debugOnly, String? platform}) conditions(String attributes) {
    var debugOnly = false;
    String? platform;
    for (final cfg in RegExp(r'#\[cfg[^\]]*\]').allMatches(attributes)) {
      final condition = cfg[0]!.replaceAll(RegExp(r'\s+'), '');
      final target = RegExp(r'^#\[cfg\(target_os="(\w+)"\)\]$')
          .firstMatch(condition);
      if (target != null) {
        if (platform != null && target[1] != platform) {
          throw FormatException('导出锚点的平台条件冲突 $attributes');
        }
        platform = target[1];
      } else if (condition == '#[cfg(debug_assertions)]') {
        debugOnly = true;
      } else {
        throw FormatException('未支持的导出条件 $condition');
      }
    }
    return (debugOnly: debugOnly, platform: platform);
  }

  final groups = RegExp(
    r'((?:#\[[^\]]+\]\s*)*)static\s+\w+\s*:\s*&\[SymbolPtr\]\s*=\s*&\[([\s\S]*?)\];',
  );
  final entries = RegExp(
    r'((?:#\[[^\]]+\]\s*)*)SymbolPtr\(\s*[\w:]+::(\w+)\s+as\s+\*const\s+\(\)\s*,?\s*\)',
  );
  final symbols = <String, String?>{};
  var count = 0;
  // 行注释允许出现在条件和锚点之间。
  final source = shell
      .replaceAll(RegExp(r'//[^\n]*'), '')
      .replaceAll(RegExp(r'struct\s+SymbolPtr\b'), '');
  for (final group in groups.allMatches(source)) {
    for (final entry in entries.allMatches(group[2]!)) {
      count++;
      final cfg = conditions(group[1]! + entry[1]!);
      if (!debug && cfg.debugOnly) continue;
      final name = entry[2]!;
      if (symbols.containsKey(name)) {
        throw FormatException('重复的导出锚点 $name');
      }
      symbols[name] = cfg.platform;
    }
  }
  if (count == 0 ||
      count != RegExp(r'\bSymbolPtr\s*\(').allMatches(source).length) {
    throw const FormatException('无法完整解析打包壳的 SymbolPtr 导出锚点');
  }
  return symbols;
}

/// 生成共用绑定时合并各平台，校验打包产物时只取目标平台的符号。
Set<String> exportAnchors(
  String shell, {
  String? platform,
  bool debug = false,
}) => {
  for (final entry in _exportTargets(shell, debug: debug).entries)
    if (platform == null || entry.value == null || entry.value == platform)
      entry.key,
};

/// 调试探针和 JNI 入口不属于 Dart 的发布绑定。
Set<String> releaseAnchors(String shell) =>
    exportAnchors(shell).where((name) => name.startsWith('fluxdo_')).toSet();

Set<String> bindingSymbols(String bindings) =>
    RegExp(r"'(fluxdo_\w+)'").allMatches(bindings).map((m) => m[1]!).toSet();

/// 按发布符号的模块前缀生成检查，直接预热 ffigen 缓存的函数指针。
String generatePreflight(String shell) {
  final targets = _exportTargets(shell, debug: false);
  final modules = <String, List<String>>{};
  for (final name in targets.keys.toList()..sort()) {
    if (!name.startsWith('fluxdo_')) continue;
    final module = RegExp(r'^fluxdo_([a-z][a-z0-9]*)_\w+$').firstMatch(name);
    if (module == null) throw FormatException('无法识别原生模块 $name');
    (modules[module[1]!] ??= []).add(name);
  }
  if (modules.isEmpty) throw const FormatException('缺少原生模块');
  final output = StringBuffer()
    ..writeln('// 由 mise r bridge 从 Rust 导出生成，请勿手动修改。')
    ..writeln("import 'fluxdo_ffi.g.dart';")
    ..writeln()
    ..writeln('enum FluxdoModule {')
    ..writeln('  ${modules.keys.join(',\n  ')};')
    ..writeln()
    ..writeln('  void preflight(FluxdoFfi ffi, {required String platform}) {')
    ..writeln('    final addresses = ffi.addresses;')
    ..writeln('    switch (this) {');
  for (final module in modules.entries) {
    output.writeln('      case FluxdoModule.${module.key}:');
    for (final name in module.value) {
      final platform = targets[name];
      if (platform == null) {
        output.writeln('        addresses.$name;');
      } else {
        output
          ..writeln("        if (platform == '$platform') {")
          ..writeln('          addresses.$name;')
          ..writeln('        }');
      }
    }
  }
  return (output
        ..writeln('    }')
        ..writeln('  }')
        ..writeln('}'))
      .toString();
}

/// 生成与打包共用同一项检查，避免发布时漏掉未同步的 Dart 声明。
Set<String> checkedBindings(
  String shell,
  String bindings, {
  String? preflight,
}) {
  final expected = releaseAnchors(shell);
  final actual = bindingSymbols(bindings);
  final missing = expected.difference(actual);
  final extra = actual.difference(expected);
  if (actual.isEmpty || missing.isNotEmpty || extra.isNotEmpty) {
    throw StateError('生成绑定与导出锚点不一致，缺少 $missing，未锚定 $extra，请执行 mise r bridge');
  }
  if (preflight != null &&
      preflight.replaceAll('\r\n', '\n') != generatePreflight(shell)) {
    throw StateError('原生入口预检与打包壳不一致，请执行 mise r bridge');
  }
  return actual;
}
