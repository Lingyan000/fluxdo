import 'dart:io';

import 'abi.dart' show abiPath;
import 'contract.dart';

/// Linux 的目录监听不递归。只遍历各 crate 的源码，跳过 target、vendor 和生成产物。
Iterable<File> _inputs(Directory root) sync* {
  File file(String path) => File('${root.path}/$path');
  yield file('pubspec.yaml');
  yield file('core/Cargo.lock');
  yield file('core/Cargo.toml');
  yield file('core/.cargo/config.toml');
  for (final dir in Directory(
    '${root.path}/core',
  ).listSync(followLinks: false).whereType<Directory>()) {
    final manifest = File('${dir.path}/Cargo.toml');
    if (!manifest.existsSync()) continue;
    yield manifest;
    yield File('${dir.path}/build.rs');
    final src = Directory('${dir.path}/src');
    if (!src.existsSync()) continue;
    for (final source
        in src
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()) {
      if (source.path.endsWith('.rs') &&
          source.uri.pathSegments.last != 'frb_generated.rs') {
        yield source;
      }
    }
  }
  final outputs = {file(abiPath).uri, file(frbExportsPath).uri};
  for (final input in Directory(
    '${root.path}/tool/bridge',
  ).listSync(followLinks: false).whereType<File>()) {
    if (!outputs.contains(input.uri)) yield input;
  }
}

String inputStamp(Directory root) {
  final lines = _inputs(root).map((file) {
    final stat = file.statSync();
    return '${file.path}|${stat.modified.microsecondsSinceEpoch}|${stat.size}';
  }).toList()..sort();
  return lines.join('\n');
}

/// 连续两次采样一致才触发。上一轮生成期间发生的编辑会在下一轮被检测到。
Stream<String> stableChanges(Stream<String> samples) async* {
  String? previous;
  String? generated;
  await for (final current in samples) {
    if (current == previous && current != generated) {
      generated = current;
      yield current;
    }
    previous = current;
  }
}

Stream<String> _samples() async* {
  while (true) {
    try {
      yield inputStamp(Directory.current);
    } on FileSystemException catch (error) {
      // 编辑器替换文件或目录时可能短暂不可读，下一次采样重试。
      stderr.writeln('读取桥接输入失败，将重试：$error');
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
}

Future<void> main() async {
  Directory.current = File.fromUri(Platform.script).parent.parent.parent;
  await for (final _ in stableChanges(_samples())) {
    final process = await Process.start(Platform.resolvedExecutable, [
      'tool/bridge/generate.dart',
    ], mode: ProcessStartMode.inheritStdio);
    if (await process.exitCode != 0) stderr.writeln('生成失败，等待下一次修改');
  }
}
