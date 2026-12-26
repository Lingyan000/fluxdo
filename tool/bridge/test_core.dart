import 'dart:convert';
import 'dart:io';

const coreTestVariable = 'FLUXDO_TEST_CORE';

/// 收集直接读取测试库路径的套件，独立于需要外网的实测开关。
List<String> discoverCoreTests(Directory root) {
  final lookup = RegExp('''\\[\\s*['"]$coreTestVariable['"]\\s*\\]''');
  final tests = [
    for (final file in root.listSync(recursive: true, followLinks: false))
      if (file is File &&
          file.path.endsWith('_test.dart') &&
          lookup.hasMatch(file.readAsStringSync()))
        file.path,
  ]..sort();
  if (tests.isEmpty) throw StateError('没有找到读取 $coreTestVariable 的测试');
  return tests;
}

/// 加载文件也会产生成功记录，跳过的用例也可能标成 success。
/// 按套件统计可见的成功用例，避免其他文件通过时掩盖漏跑。
Map<String, int> verifyCoreTests(List<String> paths, Iterable<String> lines) {
  final files = {for (final path in paths) File(path).absolute.uri: path};
  final counts = {for (final path in paths) path: 0};
  final suites = <int, String>{};
  final running = <int, ({String path, String name})>{};
  var complete = false;
  for (final line in lines) {
    final event = jsonDecode(line) as Map<String, dynamic>;
    switch (event['type']) {
      case 'suite':
        final suite = event['suite'] as Map<String, dynamic>;
        final path = suite['path'] as String;
        suites[suite['id'] as int] =
            files[File(path).absolute.uri] ??
            (throw StateError('意外的测试文件 $path'));
      case 'testStart':
        final test = event['test'] as Map<String, dynamic>;
        running[test['id'] as int] = (
          path: suites[test['suiteID']]!,
          name: test['name'] as String,
        );
      case 'testDone':
        final test = running.remove(event['testID'])!;
        if (event['result'] != 'success' || event['skipped'] != false) {
          throw StateError('用例失败或跳过 ${test.path} / ${test.name}');
        }
        if (event['hidden'] == false) {
          counts[test.path] = counts[test.path]! + 1;
        }
      case 'done':
        complete = event['success'] == true;
    }
  }
  if (!complete || running.isNotEmpty) throw StateError('测试未成功结束或报告不完整');
  final missing = paths.where((path) => counts[path] == 0);
  if (paths.isEmpty || missing.isNotEmpty) {
    throw StateError('没有执行有效用例 ${missing.join(', ')}');
  }
  return counts;
}

Future<void> main(List<String> args) async {
  Directory.current = File.fromUri(Platform.script).parent.parent.parent;
  if (args.length != 1) {
    stderr.writeln('用法 dart tool/bridge/test_core.dart <桌面核心动态库路径>');
    exitCode = 64;
    return;
  }
  final library = File(args.single);
  if (!library.existsSync() || library.lengthSync() == 0) {
    stderr.writeln('测试核心不存在或为空 ${library.path}');
    exitCode = 1;
    return;
  }
  final tests = discoverCoreTests(Directory('test'));
  final path = library.resolveSymbolicLinksSync();
  final temp = (Directory('build')..createSync()).createTempSync('core-tests-');
  final report = File('${temp.path}/events.jsonl');
  try {
    stdout.writeln('用 $path 运行 ${tests.length} 个测试文件');
    final child = await Process.start(
      Platform.resolvedExecutable,
      [
        'tool/flutterw.dart',
        'test',
        '--no-pub',
        '--no-test-assets',
        '--concurrency=2',
        '--reporter=expanded',
        '--file-reporter=json:${report.path}',
        ...tests,
      ],
      environment: {coreTestVariable: path, 'FLUXDO_LIVE': '0'},
      mode: ProcessStartMode.inheritStdio,
    );
    exitCode = await child.exitCode;
    if (exitCode != 0) return;
    final counts = verifyCoreTests(tests, report.readAsLinesSync());
    for (final entry in counts.entries) {
      stdout.writeln('[通过] ${entry.value} 项  ${entry.key}');
    }
    stdout.writeln('共通过 ${counts.values.reduce((a, b) => a + b)} 项，无跳过');
  } finally {
    if (report.existsSync()) report.deleteSync();
    temp.deleteSync();
  }
}
