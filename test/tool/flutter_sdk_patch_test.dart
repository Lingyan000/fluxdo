import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/flutter_sdk_patch.dart';

void main() {
  const revision = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  late Directory sdk;
  late File version;
  late File source;
  late File patch;

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('fluxdo_sdk_patch_');
    addTearDown(() => root.delete(recursive: true));
    // 离线 SDK 可能位于项目仓库中，git apply 必须在 SDK 根目录修改文件。
    final init = await Process.run('git', ['init', '--quiet', root.path]);
    expect(init.exitCode, 0, reason: init.stderr as String);
    sdk = Directory.fromUri(root.uri.resolve('staged/flutter-sdk/'));
    version = File.fromUri(sdk.uri.resolve('bin/cache/flutter.version.json'));
    await version.create(recursive: true);
    await version.writeAsString(jsonEncode({'frameworkRevision': revision}));
    source = File.fromUri(sdk.uri.resolve('framework.dart'));
    await source.writeAsString('original\n');
    patch = File.fromUri(root.uri.resolve('test.patch'));
    await patch.writeAsString('''base-commit: $revision

diff --git a/framework.dart b/framework.dart
--- a/framework.dart
+++ b/framework.dart
@@ -1 +1 @@
-original
+patched
''');
  });

  test('只读检查不写入，首次应用后重复执行保留工作树', () async {
    expect(await ensureFlutterSdkPatch(sdk, patch, checkOnly: true), isTrue);
    expect(await source.readAsString(), 'original\n');
    expect(await ensureFlutterSdkPatch(sdk, patch), isTrue);
    expect(await source.readAsLines(), ['patched']);
    expect(await ensureFlutterSdkPatch(sdk, patch), isFalse);
    expect(await ensureFlutterSdkPatch(sdk, patch, checkOnly: true), isFalse);
  });

  test('遇到补丁冲突或其他框架版本时保留本地内容', () async {
    await source.writeAsString('local\n');
    await expectLater(ensureFlutterSdkPatch(sdk, patch), throwsStateError);
    expect(await source.readAsString(), 'local\n');
    await source.writeAsString('original\n');
    await version.writeAsString(jsonEncode({'frameworkRevision': 'other'}));
    await expectLater(ensureFlutterSdkPatch(sdk, patch), throwsStateError);
    expect(await source.readAsString(), 'original\n');
  });

  test('顺序应用多个补丁，重复执行保持幂等', () async {
    final secondSource = File.fromUri(sdk.uri.resolve('second.dart'));
    await secondSource.writeAsString('before\n');
    final secondPatch = File.fromUri(patch.parent.uri.resolve('second.patch'));
    await secondPatch.writeAsString('''base-commit: $revision

diff --git a/second.dart b/second.dart
--- a/second.dart
+++ b/second.dart
@@ -1 +1 @@
-before
+after
''');

    expect(
      await ensureFlutterSdkPatches(sdk, [patch, secondPatch], checkOnly: true),
      isTrue,
    );
    expect(await ensureFlutterSdkPatches(sdk, [patch, secondPatch]), isTrue);
    expect(await source.readAsLines(), ['patched']);
    expect(await secondSource.readAsLines(), ['after']);
    expect(await ensureFlutterSdkPatches(sdk, [patch, secondPatch]), isFalse);
  });
}
