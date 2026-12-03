import 'package:flutter_test/flutter_test.dart';

import '../../tool/release.dart';

void main() {
  group('selectLatestReleaseTag', () {
    test('同主版本正式版高于预发布版，不受 git 默认排序顺序影响', () {
      expect(
        selectLatestReleaseTag([
          'v0.2.32-beta.7',
          'v0.2.32-beta.6',
          'v0.2.32',
          'v0.2.31-beta.10',
          'v0.2.31',
        ]),
        'v0.2.32',
      );
    });

    test('预发布序号按数值排序，且新主版本预发布高于旧正式版', () {
      expect(
        selectLatestReleaseTag([
          'v0.2.32',
          'v0.2.33-beta.2',
          'v0.2.33-beta.10',
          'v0.2.33-beta.9',
        ]),
        'v0.2.33-beta.10',
      );
      expect(
        selectLatestReleaseTag([
          'v0.2.32-beta.9',
          'v0.2.32-rc.0',
        ]),
        'v0.2.32-rc.0',
      );
    });

    test('忽略空行与非语义化标签', () {
      expect(
        selectLatestReleaseTag(['', '  ', 'v-draft', 'v0.2.31', 'vnext']),
        'v0.2.31',
      );
      expect(selectLatestReleaseTag(['', 'v-draft']), isNull);
    });
  });

  group('resolveReleaseBaseline', () {
    test('无标签时使用 pubspec.yaml', () {
      final baseline = resolveReleaseBaseline(
        pubspecVersion: '0.2.32',
        tags: const [],
      );
      expect(baseline.version, '0.2.32');
      expect(baseline.source, 'pubspec.yaml');
      expect(baseline.latestTagName, isNull);
    });

    test('已有同主版本正式标签和预发布标签时，基线为正式标签', () {
      final baseline = resolveReleaseBaseline(
        pubspecVersion: '0.2.32',
        tags: const ['v0.2.32-beta.7', 'v0.2.32', 'v0.2.31'],
      );
      expect(baseline.version, '0.2.32');
      expect(baseline.source, 'latest git tag');
      expect(baseline.latestTagName, 'v0.2.32');
    });

    test('pubspec 领先于同主版本预发布标签时，不回退到旧预发布标签', () {
      final baseline = resolveReleaseBaseline(
        pubspecVersion: '0.2.32',
        tags: const ['v0.2.32-beta.7', 'v0.2.31'],
      );
      expect(baseline.version, '0.2.32');
      expect(baseline.source, 'pubspec.yaml');
      expect(baseline.latestTagName, 'v0.2.32-beta.7');
    });

    test('pubspec 落后于最新正式标签时，采用最新正式标签', () {
      final baseline = resolveReleaseBaseline(
        pubspecVersion: '0.2.32-beta.7',
        tags: const ['v0.2.32-beta.7', 'v0.2.32'],
      );
      expect(baseline.version, '0.2.32');
      expect(baseline.source, 'latest git tag');
      expect(baseline.latestTagName, 'v0.2.32');
    });

    test('pubspec 高于最新标签主版本时，采用 pubspec.yaml', () {
      final baseline = resolveReleaseBaseline(
        pubspecVersion: '0.3.0-beta.0',
        tags: const ['v0.2.32-beta.7', 'v0.2.32'],
      );
      expect(baseline.version, '0.3.0-beta.0');
      expect(baseline.source, 'pubspec.yaml');
      expect(baseline.latestTagName, 'v0.2.32');
    });
  });
}
