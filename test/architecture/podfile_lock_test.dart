import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

void main() {
  test('CocoaPods 锁文件移除最后一个依赖后不能保留空仓库', () {
    final locks = Directory.current
        .listSync(followLinks: false)
        .whereType<Directory>()
        .map((dir) => File('${dir.path}/Podfile.lock'))
        .where((file) => file.existsSync());
    expect(locks, isNotEmpty);
    for (final lock in locks) {
      final contents = loadYaml(lock.readAsStringSync()) as YamlMap;
      if (!contents.containsKey('SPEC REPOS')) continue;
      final repos = contents['SPEC REPOS'];
      expect(repos, allOf(isA<YamlMap>(), isNotEmpty), reason: lock.path);
      for (final entry in (repos as YamlMap).entries) {
        expect(
          entry.value,
          allOf(isA<YamlList>(), isNotEmpty),
          reason: '${lock.path} 的 ${entry.key} 应列出依赖或移除该仓库',
        );
      }
    }
  });
}
