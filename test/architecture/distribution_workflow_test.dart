import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

void main() {
  final workflow = loadYaml(
    File('.github/workflows/build.yaml').readAsStringSync(),
  );
  final jobs = workflow['jobs'] as YamlMap;
  final publish = jobs['publish'];

  test('工作流的跨行命令显式使用块标量，避免 YAML 把下一行拼进脚本参数', () {
    final violations = <String>[];
    for (final file in Directory(
      '.github/workflows',
    ).listSync().whereType<File>()) {
      if (!RegExp(r'\.ya?ml$').hasMatch(file.path)) continue;
      final config = loadYaml(file.readAsStringSync()) as YamlMap;
      for (final job in (config['jobs'] as YamlMap).values) {
        for (final step in (job['steps'] as YamlList?) ?? const []) {
          final run = (step as YamlMap).nodes['run'];
          if (run is YamlScalar &&
              run.style == ScalarStyle.PLAIN &&
              run.span.start.line != run.span.end.line) {
            violations.add(
              '${file.path}:${run.span.start.line + 1} ${run.value}',
            );
          }
        }
      }
    }
    expect(violations, isEmpty, reason: '多行命令请使用 run: | 或 run: >');
  });

  test('所有安装包任务都必须成功后才能发布', () {
    final producers = <String>[];
    for (final job in jobs.keys.cast<String>()) {
      for (final step in jobs[job]['steps']) {
        if (!(step['uses']?.startsWith('actions/upload-artifact@') ?? false)) {
          continue;
        }
        final options = step['with'];
        expect(options['if-no-files-found'], 'error', reason: job);
        if (options['name'].startsWith('artifact-')) producers.add(job);
      }
    }
    expect(producers, isNotEmpty);
    expect(
      publish['needs'],
      unorderedEquals(['release_metadata', ...producers]),
    );
    expect(publish['permissions'], {'contents': 'write'});
    expect(publish['concurrency']['group'], contains('outputs.core_version'));
    expect(publish['concurrency']['queue'], 'max');
    expect(publish['concurrency']['cancel-in-progress'], isFalse);
    expect(publish['services'], isNull);
  });

  test('发布后的任务彼此独立，跳过旧标签时也不能发通知或写回', () {
    for (final name in ['altstore', 'changelog', 'telegram']) {
      final job = jobs[name];
      expect(job['needs'], unorderedEquals(['release_metadata', 'publish']));
      expect(job['if'], contains("needs.publish.outputs.published == 'true'"));
      if (name != 'telegram') {
        expect(job['if'], contains("outputs.channel == 'stable'"));
      }
    }
    expect(workflow['permissions'], {'contents': 'read'});
    expect(jobs['telegram']['permissions'], isNull);
    expect(jobs['telegram']['if'], contains("outputs.telegram == 'true'"));
  });
}
