import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  Directory.current = File.fromUri(Platform.script).parent.parent.parent;
  if (args.length == 1 && args.single == '--generate') {
    exitCode = await _run(Platform.resolvedExecutable, [
      'tool/bridge/generate.dart',
      '--frb-only',
    ]);
    return;
  }
  if (args.isNotEmpty) {
    stderr.writeln('用法：dart tool/bridge/run_probe.dart [--generate]');
    exitCode = 64;
    return;
  }

  final library = await buildDesktopCore(release: false);
  if (library == null) return;
  exitCode = await _run(
    Platform.resolvedExecutable,
    ['tool/bridge/probe.dart'],
    environment: {'FLUTTER_TEST': 'true', 'FLUXDO_TEST_CORE': library},
  );
}

/// 探针和基准沿用 Cargo 工作区的目标目录，不覆盖已部署的应用产物。
Future<String?> buildDesktopCore({required bool release}) async {
  final info = await Process.run(
    'cargo',
    ['metadata', '--format-version', '1', '--locked', '--no-deps'],
    workingDirectory: 'core',
    stdoutEncoding: utf8,
  );
  if (info.exitCode != 0) throw StateError(info.stderr as String);
  final target =
      jsonDecode(info.stdout as String)['target_directory'] as String;
  final library = switch (Platform.operatingSystem) {
    'windows' => 'fluxdo_core.dll',
    'macos' => 'libfluxdo_core.dylib',
    'linux' => 'libfluxdo_core.so',
    _ => throw UnsupportedError('请在 Windows、macOS 或 Linux 主机执行'),
  };
  exitCode = await _run('cargo', [
    'build',
    '--locked',
    if (release) '--release',
    '-p',
    'fluxdo_core',
    '--lib',
  ], workingDirectory: 'core');
  if (exitCode != 0) return null;
  return '$target/${release ? 'release' : 'debug'}/$library';
}

Future<int> _run(
  String command,
  List<String> args, {
  String? workingDirectory,
  Map<String, String>? environment,
}) async {
  final child = await Process.start(
    command,
    args,
    workingDirectory: workingDirectory,
    environment: environment,
    mode: ProcessStartMode.inheritStdio,
  );
  return child.exitCode;
}
