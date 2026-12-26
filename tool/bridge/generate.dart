import 'dart:convert';
import 'dart:io';

import 'package:ffigen/ffigen.dart';

import '../project_tasks.dart' show findLoadableLibclang;
import 'abi.dart' show abiPath, validateAbi;
import 'contract.dart';
import 'generate_frb.dart';
import 'outputs.dart';
import 'toolchain.dart';

Future<String> _run(String command, List<String> args) async {
  final result = await Process.run(command, args, stdoutEncoding: utf8);
  if (result.exitCode != 0) {
    throw ProcessException(command, args, '${result.stderr}', result.exitCode);
  }
  return result.stdout as String;
}

Future<void> main(List<String> args) async {
  final options = args.toList();
  final check = options.remove('--check');
  final scope = BridgeScope.parse(options);
  if (scope == null) {
    stderr.writeln(
      '用法：dart tool/bridge/generate.dart [--check] [--ffi-only | --frb-only]',
    );
    exitCode = 64;
    return;
  }
  Directory.current = File.fromUri(Platform.script).parent.parent.parent;
  final dir = Directory('.dart_tool/fluxdo_tooling')
    ..createSync(recursive: true);
  final temp = dir.createTempSync('bridge-');
  try {
    for (final tool in scope.tools) {
      final problem = await tool.problem();
      if (problem != null) throw StateError(problem);
    }
    final outputs = <String, String>{
      if (scope != BridgeScope.frb) ...await _generateFfi(temp),
      if (scope != BridgeScope.ffi) ...await generateFrb(temp),
    };
    final changes = syncOutputs(
      outputs,
      root: Directory.current,
      temp: temp,
      check: check,
    );
    if (check && changes.isNotEmpty) {
      stderr.writeln('${changes.join('\n')}\n请运行 mise r bridge');
      exitCode = 1;
      return;
    }
    stdout.writeln('[OK] 已校验 ${outputs.length} 个桥接文件，更新 ${changes.length} 个');
  } catch (error) {
    stderr.writeln('桥接生成失败\n$error');
    exitCode = 1;
  } finally {
    temp.deleteSync(recursive: true);
  }
}

Future<Map<String, String>> _generateFfi(Directory temp) async {
  final clang = await findLoadableLibclang(Platform.environment);
  if (clang == null) throw StateError('请将 LIBCLANG_PATH 指向 libclang 所在目录');

  // 仅需工作区成员的源文件和依赖关系，避免解析时下载所有平台的依赖。
  final metadata = File('${temp.path}/metadata.json');
  metadata.writeAsStringSync(
    await _run('cargo', [
      'metadata',
      '--no-deps',
      '--locked',
      '--format-version',
      '1',
      '--manifest-path',
      'core/Cargo.toml',
    ]),
  );
  final header = File('${temp.path}/fluxdo.h');
  // 由创建临时目录的进程写入，子进程只需读取 Rust 源码和元数据。
  header.writeAsStringSync(
    await _run(BridgeTool.cbindgen.executable, [
      '--quiet',
      '--metadata',
      metadata.path,
      '--config',
      'tool/bridge/cbindgen.toml',
      '--crate',
      'fluxdo_core',
      'core',
    ]),
  );
  final generated = File('${temp.path}/fluxdo_ffi.g.dart');
  await FfiGenerator(
    input: Input(
      entryPoints: [header.absolute.uri],
      include: (uri) => uri.pathSegments.last == 'fluxdo.h',
      // 一份声明覆盖五端。仅由 Android 宿主在运行时查找平台专属入口。
      compilerOptions: ['-DFLUXDO_ANDROID'],
    ),
    output: Output(
      dart: DartOutput(path: generated.absolute.uri),
      style: const DynamicLibraryBindings(wrapperName: 'FluxdoFfi'),
      preamble: '// 由 mise r bridge 从 Rust 导出生成，请勿手动修改。',
    ),
    visitors: [
      Visitor(
        typealias: (node) {
          if (node.originalName.endsWith('Callback')) {
            node.isIncluded = TypealiasInclude.ifUsed;
          }
        },
        func: (node) {
          node.isIncluded = node.originalName.startsWith('fluxdo_');
          node.exposeSymbolAddress = node.isIncluded;
        },
      ),
    ],
  ).generate(libclangDylib: File(clang).uri);

  final result = generated.readAsStringSync().replaceAll('\r\n', '\n');
  // 生成器可能跳过无法表达的声明。缺失时保留原绑定，避免带着不完整的接口继续构建。
  final shell = File(shellPath).readAsStringSync();
  final actual = checkedBindings(shell, result);
  // 这里始终拒绝破坏性签名改动。兼容新增与其余文件一起比较、写入。
  final abi = validateAbi(result, check: false);
  stdout.writeln('[C ABI] ${actual.length} 个发布符号');
  return {
    bindingPath: result,
    preflightPath: generatePreflight(shell),
    abiPath: abi,
  };
}
