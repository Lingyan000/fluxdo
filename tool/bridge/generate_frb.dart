import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'contract.dart';
import 'outputs.dart';
import 'toolchain.dart';

Future<Map<String, String>> generateFrb(Directory temp) async {
  final metadata = await Process.run('cargo', [
    'metadata',
    '--locked',
    '--no-deps',
    '--format-version',
    '1',
    '--manifest-path',
    'core/Cargo.toml',
  ], stdoutEncoding: utf8);
  if (metadata.exitCode != 0) {
    throw StateError('无法读取核心工作区元数据 ${metadata.stderr}');
  }
  final workspace =
      jsonDecode(metadata.stdout as String) as Map<String, dynamic>;
  // FRB 必须从 crate 的 src 推导 Rust 模块名。单独生成到未挂载的临时子目录，
  // 保持模块文件名不变，并且不改写当前构建使用的 frb_generated.rs。
  final rustDir = File(frbRustPath).parent.createTempSync('bridge_tmp_');
  final rust = File('${rustDir.path}/frb_generated.rs');
  try {
    final dart = Directory('${temp.path}/frb')..createSync();
    // Windows 的 flutter/bin/dart.bat 可能仍持有缓存锁。FRB 还会调用
    // fvm 和 dart format，子进程直接复用当前 SDK，避免再次进入启动脚本。
    final path = [
      Directory('$toolsRoot/bin').absolute.path,
      File(Platform.resolvedExecutable).parent.path,
      ?Platform.environment['PATH'],
    ].join(Platform.isWindows ? ';' : ':');
    final child = await Process.start(
      BridgeTool.frb.executable,
      [
        'generate',
        '--rust-input',
        'crate::api',
        '--rust-root',
        'core/fluxdo_core',
        '--rust-output',
        _rustOutput(rustDir),
        '--dart-root',
        'tool/bridge',
        '--dart-output',
        dart.path,
        '--no-auto-upgrade-dependency',
        '--no-add-mod-to-lib',
        '--no-web',
        '--no-build-runner',
        '--no-dart-fix',
        '--type-64bit-int',
        '--stop-on-error',
      ],
      environment: {'PATH': path},
      mode: ProcessStartMode.inheritStdio,
    );
    if (await child.exitCode != 0) throw StateError('FRB 生成失败');

    final files = dartSources(dart);
    if (!files.containsKey('frb_generated.dart') ||
        !files.containsKey('api.dart') ||
        !rust.existsSync() ||
        rust.lengthSync() == 0) {
      throw StateError('FRB 未生成完整的 Rust 和 Dart 入口');
    }
    // 同一份工具包绑定派生发布检查和控制 isolate 所需的符号，运行时不读取文件。
    final uri = await Isolate.resolvePackageUri(
      Uri.parse(
        'package:flutter_rust_bridge/src/ffigen_generated/multi_package.dart',
      ),
    );
    if (uri == null) throw StateError('请运行 mise r bridge:setup 准备桥接依赖');
    final symbols = frbRuntimeSymbols(File.fromUri(uri).readAsStringSync());
    stdout.writeln('[FRB] ${symbols.length} 个运行时符号');
    return {
      frbRustPath: rust.readAsStringSync(),
      for (final entry in files.entries)
        '$frbDartDir/${entry.key}': entry.key == 'frb_generated.dart'
            ? resolveFrbLibraryStem(entry.value.readAsStringSync(), workspace)
            : entry.value.readAsStringSync(),
      frbExportsPath:
          '${const JsonEncoder.withIndent("  ").convert(symbols)}\n',
      '$frbDartDir/runtime_symbols.g.dart': [
        '// 由 mise r bridge 生成，请勿手动修改。',
        'const frbRuntimeExports = <String>{',
        for (final symbol in symbols) "  '$symbol',",
        '};',
        '',
      ].join('\n'),
    };
  } finally {
    rustDir.deleteSync(recursive: true);
  }
}

// FRB 用规范化后的 crate 路径匹配输出路径。Windows 的 Rust canonicalize
// 会保留扩展路径前缀，普通盘符路径无法通过前缀匹配。
String _rustOutput(Directory dir) {
  final path = dir.resolveSymbolicLinksSync();
  if (!Platform.isWindows) return '$path/frb_generated.rs';
  const prefix = r'\\?\';
  final root = path.startsWith(prefix)
      ? path
      : path.startsWith(r'\\')
      ? '${prefix}UNC\\${path.substring(2)}'
      : '$prefix$path';
  return '$root\\frb_generated.rs';
}
