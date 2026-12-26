import 'dart:convert';
import 'dart:io';

import 'abi.dart' show abiPath, validateAbi;
import 'contract.dart';

Future<void> main(List<String> args) async {
  if (args.length != 3 && !(args.length == 4 && args.last == '--debug')) {
    stderr.writeln(
      '用法：dart tool/bridge/check_exports.dart <平台> <架构> <文件> [--debug]',
    );
    exitCode = 64;
    return;
  }
  final [platform, arch, path, ...] = args;
  final debug = args.length == 4;
  final label = '$platform/$arch ${debug ? "Debug" : "Release"} $path';
  try {
    final file = File(path).absolute;
    if (!file.existsSync()) throw FileSystemException('找不到原生产物', path);
    final root = File.fromUri(Platform.script).parent.parent.parent;
    final shell = File('${root.path}/$shellPath').readAsStringSync();
    final bindings = File('${root.path}/$bindingPath').readAsStringSync();
    checkedBindings(
      shell,
      bindings,
      preflight: File('${root.path}/$preflightPath').readAsStringSync(),
    );
    validateAbi(bindings, check: true, path: '${root.path}/$abiPath');
    final expected = exportAnchors(shell, platform: platform, debug: debug);
    final manifest = File('${root.path}/$frbExportsPath').readAsStringSync();
    final runtime = (jsonDecode(manifest) as List).cast<String>().toSet();
    if (runtime.isEmpty) throw const FormatException('FRB 运行时符号清单为空');
    final output = await _inspect(platform, arch, file);
    final actual = readExports(platform, arch, output, runtime: runtime);
    checkExports({...expected, ...runtime}, actual);
    stdout.writeln('导出校验通过 $label（${actual.length} 个符号）');
  } catch (error) {
    stderr.writeln('导出校验失败 $label\n$error');
    exitCode = 1;
  }
}

Future<String> _inspect(String platform, String arch, File file) async {
  final apple = platform == 'ios' || platform == 'macos';
  final command = <String>[
    if (apple) ...[
      if (Platform.isMacOS) 'xcrun',
      'llvm-objdump',
      '--macho',
      '--arch=$arch',
      '--private-header',
      '--exports-trie',
    ] else ...[
      'llvm-readobj',
      '--file-headers',
      platform == 'windows' ? '--coff-exports' : '--dyn-symbols',
    ],
    file.path,
  ];
  final result = await Process.run(command.first, command.sublist(1));
  if (result.exitCode != 0) {
    throw ProcessException(
      command.first,
      command.sublist(1),
      '${result.stderr}',
      result.exitCode,
    );
  }
  return result.stdout as String;
}

/// 校验本项目的公开入口和 Dart 绑定实际查找的运行时符号，忽略其他依赖。
Set<String> readExports(
  String platform,
  String arch,
  String output, {
  Set<String> runtime = const {},
}) {
  final names = switch (platform) {
    'windows' => _pe(arch, output),
    'linux' || 'android' => _elf(arch, output),
    'macos' || 'ios' => _macho(platform, arch, output),
    _ => throw ArgumentError('未知平台 $platform'),
  };
  return names
      .where(
        (name) =>
            name.startsWith('fluxdo_') ||
            name.startsWith('Java_') ||
            runtime.contains(name),
      )
      .toSet();
}

Iterable<String> _pe(String arch, String output) sync* {
  final machine = switch (arch) {
    'x86_64' => 'IMAGE_FILE_MACHINE_AMD64',
    'arm64' => 'IMAGE_FILE_MACHINE_ARM64',
    _ => throw ArgumentError('未知 Windows 架构 $arch'),
  };
  if (!output.contains('Machine: $machine ') ||
      !output.contains('IMAGE_FILE_DLL ')) {
    throw FormatException('需要 $arch 的 Windows DLL');
  }
  for (final entry in RegExp(r'\bExport \{([^}]*)\}').allMatches(output)) {
    final body = entry[1]!;
    final name = RegExp(r'\bName: (\w+)\s').firstMatch(body)?[1];
    if (name != null && RegExp(r'\bRVA: 0x0*[1-9A-Fa-f]').hasMatch(body)) {
      yield name;
    }
  }
}

Iterable<String> _elf(String arch, String output) sync* {
  final machine = switch (arch) {
    'arm64-v8a' || 'arm64' => 'EM_AARCH64',
    'armeabi-v7a' => 'EM_ARM',
    'x86_64' => 'EM_X86_64',
    'x86' => 'EM_386',
    _ => throw ArgumentError('未知 ELF 架构 $arch'),
  };
  if (!output.contains('Machine: $machine ') ||
      !output.contains('Type: SharedObject ')) {
    throw FormatException('需要 $arch 的 ELF 共享库');
  }
  // .dynsym 同时包含导入项，且隐藏符号和数据符号不能作为 FFI 函数调用。
  final start = output.indexOf('DynamicSymbols [');
  if (start < 0) throw const FormatException('找不到 ELF 动态符号表');
  for (final entry in RegExp(
    r'\bSymbol \{([^}]*)\}',
  ).allMatches(output, start)) {
    final body = entry[1]!;
    final name = RegExp(r'\bName: (\w+)(?:@@\S+)?\s').firstMatch(body)?[1];
    if (name != null &&
        body.contains('Type: Function ') &&
        RegExp(r'Binding: (Global|Weak) ').hasMatch(body) &&
        RegExp(r'Section: \.').hasMatch(body) &&
        (RegExp(r'Other: 0\s').hasMatch(body) ||
            body.contains('STV_PROTECTED'))) {
      yield name;
    }
  }
}

Iterable<String> _macho(String platform, String arch, String output) {
  final type = platform == 'ios' ? 'EXECUTE' : 'DYLIB';
  final cpu = switch (arch) {
    'arm64' => 'ARM64',
    'x86_64' => 'X86_64',
    _ => throw ArgumentError('未知 Apple 架构 $arch'),
  };
  if (!RegExp('MH_MAGIC_64\\s+$cpu\\s+\\S+\\s+\\S+\\s+$type\\b')
      .hasMatch(output)) {
    throw FormatException('需要 $arch 的 Mach-O $type');
  }
  // iOS 检查链接后 Runner 的 dyld 导出表，静态库或普通符号表不能证明 dlsym 可见。
  final start = output.indexOf('Exports trie:');
  if (start < 0) throw const FormatException('找不到 Mach-O 导出表');
  return RegExp(
    r'^0x[\da-fA-F]+\s+_(\w+)\b',
    multiLine: true,
  ).allMatches(output, start).map((m) => m[1]!);
}

void checkExports(Set<String> expected, Set<String> actual) {
  if (expected.isEmpty) throw const FormatException('没有找到预期导出');
  final missing = expected.difference(actual).toList()..sort();
  final extra = actual.difference(expected).toList()..sort();
  if (missing.isNotEmpty || extra.isNotEmpty) {
    throw StateError(
      [
        if (missing.isNotEmpty) '缺少导出 ${missing.join(", ")}',
        if (extra.isNotEmpty) '意外导出 ${extra.join(", ")}',
      ].join('\n'),
    );
  }
}
