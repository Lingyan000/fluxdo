import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

import '../../tool/bridge/test_core.dart' as regression;

void main() {
  test('自动收集读取本机核心路径的测试，不混入外网实测和辅助文件', () {
    final root = Directory.systemTemp.createTempSync('fluxdo_test_discovery_');
    addTearDown(() => root.deleteSync(recursive: true));
    File put(String path, String content) {
      final file = File('${root.path}/$path');
      file.parent.createSync(recursive: true);
      return file..writeAsStringSync(content);
    }

    const key = regression.coreTestVariable;
    put('live_test.dart', "Platform.environment['FLUXDO_LIVE']");
    put('helper.dart', "env['$key']");
    expect(() => regression.discoverCoreTests(root), throwsStateError);
    final first = put('a_test.dart', "Platform.environment['$key']");
    final second = put('sub/b_test.dart', 'env[ "$key" ]');
    expect(
      regression.discoverCoreTests(root).map((path) => File(path).absolute.uri),
      [first.absolute.uri, second.absolute.uri],
    );
  });

  const path = 'test/network_test.dart';
  final suite = jsonEncode({
    'type': 'suite',
    'suite': {'id': 0, 'path': File(path).absolute.path.replaceAll('\\', '/')},
  });
  String start(int id) => jsonEncode({
    'type': 'testStart',
    'test': {'id': id, 'suiteID': 0, 'name': '用例 $id'},
  });
  String finish(int id, {bool hidden = false, bool skipped = false}) =>
      jsonEncode({
        'type': 'testDone',
        'testID': id,
        'result': 'success',
        'hidden': hidden,
        'skipped': skipped,
      });
  const done = '{"type":"done","success":true}';
  final loaded = [suite, start(1), finish(1, hidden: true)];
  final passed = [...loaded, start(2), finish(2)];

  test('按文件统计可见用例，加载成功或其他套件通过不能代替执行', () {
    final report = [...passed, done];
    expect(regression.verifyCoreTests([path], report), {path: 1});
    expect(
      () => regression.verifyCoreTests([path], [...loaded, done]),
      throwsStateError,
    );
    expect(
      () => regression.verifyCoreTests([path, 'test/other_test.dart'], report),
      throwsStateError,
    );
  });

  test('同一文件内有成功用例时仍拒绝跳过、未完成和失败报告', () {
    for (final report in [
      [...passed, start(3), finish(3, skipped: true), done],
      [...passed, start(3), done],
      passed,
      [...passed, '{"type":"done","success":false}'],
    ]) {
      expect(
        () => regression.verifyCoreTests([path], report),
        throwsStateError,
      );
    }
  });

  final workflow = loadYaml(
    File('.github/workflows/native-bridge.yaml').readAsStringSync(),
  );
  final hosts = jsonDecode(
    File('tool/ci/bridge_mobile.json').readAsStringSync(),
  );

  test('日常桥接保留绑定和探针，手动验收和发版覆盖桌面三端', () {
    final build = loadYaml(
      File('.github/workflows/build.yaml').readAsStringSync(),
    );
    expect(workflow['on'], contains('workflow_dispatch'));
    expect(workflow['on']['push']['tags'], build['on']['push']['tags']);
    final jobs = workflow['jobs'];
    expect(jobs['ffi']['if'], isNull);
    expect(jobs['probe']['if'], isNull);
    expect(
      jobs['release']['if'],
      "github.event_name == 'workflow_dispatch' || github.ref_type == 'tag'",
    );
    expect(
      jobs['release']['strategy']['matrix']['os'],
      unorderedEquals(['ubuntu-24.04', 'windows-2022', 'macos-15']),
    );
  });

  test('PR 整体替换，分支推送仅取消同类探针或同平台的过期任务', () {
    final workflowGroup = workflow['concurrency'];
    expect(workflowGroup['cancel-in-progress'], isTrue);
    expect(
      workflowGroup['group'],
      contains('github.event.pull_request.number || github.run_id'),
    );
    final jobs = workflow['jobs'];
    for (final job in ['probe', 'mobile']) {
      final concurrency = jobs[job]['concurrency'];
      expect(concurrency['cancel-in-progress'], isTrue);
      expect(
        concurrency['group'],
        contains(
          "github.event_name == 'push' && github.ref_type == 'branch' "
          '&& github.ref || github.run_id',
        ),
      );
    }
    expect(jobs['mobile']['concurrency']['group'], contains('matrix.platform'));
  });

  test('原生桥接 PR 和推送覆盖真实核心套件与移动端宿主输入', () {
    final inputs = [
      ...regression.discoverCoreTests(Directory('test')),
      ...(hosts['shared'] as List).cast<String>(),
      for (final row in hosts['platforms'])
        ...(row['inputs'] as List).cast<String>(),
    ];
    for (final trigger in ['pull_request', 'push']) {
      final paths = (workflow['on'][trigger]['paths'] as List).cast<String>();
      for (final file in inputs) {
        final path = file.replaceAll('\\', '/');
        expect(
          paths.any(
            (rule) =>
                rule == path ||
                rule.endsWith('/**') &&
                    path.startsWith(rule.substring(0, rule.length - 2)),
          ),
          isTrue,
          reason: '$trigger 未覆盖 $path',
        );
      }
    }
  });

  test('移动冒烟任务使用完整历史选择平台，空矩阵跳过且不得忽略失败', () {
    final jobs = workflow['jobs'];
    final changes = jobs['mobile_changes'];
    final steps = changes['steps'] as List;
    final checkout = steps.singleWhere(
      (step) => step['uses']?.startsWith('actions/checkout@') == true,
    );
    expect(checkout['with']['fetch-depth'], 0);
    final plan = steps.singleWhere((step) => step['id'] == 'plan');
    expect(plan['run'], 'node tool/ci/bridge_mobile.mjs');
    for (final key in ['matrix', 'has_mobile']) {
      expect(changes['outputs'][key], contains('steps.plan.outputs.$key'));
    }
    final mobile = jobs['mobile'];
    expect(mobile['needs'], containsAll(['mobile_changes', 'ffi']));
    final preflight = (jobs['ffi']['steps'] as List).singleWhere(
      (step) => step['run'] == 'dart tool/bridge/check_hosts.dart',
    );
    expect(preflight['continue-on-error'], isNot(true));
    expect(preflight['if'], isNull);
    expect(mobile['if'], "needs.mobile_changes.outputs.has_mobile == 'true'");
    expect(
      mobile['strategy']['matrix'],
      contains('fromJSON(needs.mobile_changes.outputs.matrix)'),
    );
    expect(mobile['continue-on-error'], isNot(true));
  });

  test('先构建移动宿主，再给各端模拟器单独设置十分钟超时', () {
    final steps = workflow['jobs']['mobile']['steps'] as List;
    for (final row in hosts['platforms']) {
      final platform = row['platform'];
      final script = 'tool/bridge/${platform}_smoke.sh';
      expect(row['inputs'], contains(script));
      expect(File(script).existsSync(), isTrue);
      final build = steps.singleWhere(
        (step) => (step['run'] as String? ?? '').contains(
          'bash tool/bridge/mobile_smoke.sh $platform',
        ),
      );
      final run = steps.singleWhere(
        (step) => (step['run'] ?? step['with']?['script']) == 'bash $script',
      );
      expect(steps.indexOf(build), lessThan(steps.indexOf(run)));
      expect(build['if'], "matrix.platform == '$platform'");
      expect(run['if'], build['if']);
      expect(run['timeout-minutes'], 10);
      expect(run['continue-on-error'], isNot(true));
    }
  });

  test('探针和发布检查复用各自的核心库，Flutter 回归必须成功', () {
    const command = 'dart tool/bridge/test_core.dart';
    final jobs = workflow['jobs'];
    for (final job in ['probe', 'release']) {
      final steps = jobs[job]['steps'] as List;
      final run = steps.singleWhere(
        (step) => (step['run'] as String? ?? '').startsWith('$command '),
      );
      final flutter = steps.singleWhere(
        (step) => step['uses']?.startsWith('subosito/flutter-action@') == true,
      );
      final prepare = steps.singleWhere(
        (step) => step['run'] == 'dart tool/project_prep.dart test',
      );
      expect(steps.indexOf(prepare), greaterThan(steps.indexOf(flutter)));
      expect(steps.indexOf(prepare), lessThan(steps.indexOf(run)));
      expect(prepare['if'], isNull);
      expect(prepare['continue-on-error'], isNot(true));
      expect(run['continue-on-error'], isNot(true));
      expect(run['if'], isNull);
      if (job == 'probe') {
        expect(run['run'], contains('core/target/debug/libfluxdo_core.so'));
      } else {
        final smoke = steps.singleWhere(
          (step) => step['id'] == 'release_library',
        );
        expect(
          smoke['run'],
          contains(r'echo "path=$library_path" >> "$GITHUB_OUTPUT"'),
        );
        expect(
          run['run'],
          contains(r'${{ steps.release_library.outputs.path }}'),
        );
      }
    }
  });
}
