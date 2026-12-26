import 'dart:io';

import 'toolchain.dart';

Future<void> main(List<String> args) async {
  final scope = BridgeScope.parse(args);
  if (scope == null) {
    stderr.writeln('用法：dart tool/bridge/setup.dart [--ffi-only | --frb-only]');
    exitCode = 64;
    return;
  }
  Directory.current = File.fromUri(Platform.script).parent.parent.parent;
  await _run(Platform.resolvedExecutable, [
    'pub',
    'get',
    '--directory=tool/bridge',
    '--enforce-lockfile',
  ]);
  for (final tool in scope.tools) {
    if (tool.local.existsSync() && await tool.problem() == null) {
      stdout.writeln('[OK] ${tool.expected}');
      continue;
    }
    await _run('cargo', [
      'install',
      '--locked',
      '--version',
      '=${tool.version}',
      '--root',
      toolsRoot,
      tool.command,
    ]);
    final problem = await tool.problem();
    if (problem != null) throw StateError(problem);
  }
}

Future<void> _run(String command, List<String> args) async {
  final process = await Process.start(
    command,
    args,
    mode: ProcessStartMode.inheritStdio,
  );
  final status = await process.exitCode;
  if (status != 0) exit(status);
}
