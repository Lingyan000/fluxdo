import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/package_patch.dart';

const _samplePubspec = '''
name: demo_workspace
environment:
  sdk: ^3.8.0
dependencies:
  demo_pkg: ^1.2.3
dependency_overrides:
  demo_pkg:
    path: .tooling/patched_packages/demo_pkg
''';

const _samplePatchV1 = '''# package: demo_pkg
# base-version: 1.2.3
# description: 导出扩展钩子
diff --git a/lib/demo_pkg.dart b/lib/demo_pkg.dart
--- a/lib/demo_pkg.dart
+++ b/lib/demo_pkg.dart
@@ -1 +1,2 @@
 String greeting() => 'hello';
+String hooked() => 'v1';
''';

const _samplePatchV2 = '''# package: demo_pkg
# base-version: 1.2.3
# description: 导出扩展钩子 v2
diff --git a/lib/demo_pkg.dart b/lib/demo_pkg.dart
--- a/lib/demo_pkg.dart
+++ b/lib/demo_pkg.dart
@@ -1 +1,2 @@
 String greeting() => 'hello';
+String hooked() => 'v2';
''';

void main() {
  late Directory tempRoot;
  late Directory workspace;
  late Directory fakePubCache;
  late File originalLibFile;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('fluxdo_pkg_patch_test_');
    workspace = Directory('${tempRoot.path}/workspace')..createSync();
    fakePubCache = Directory('${tempRoot.path}/pub_cache')..createSync();

    // 构造伪造的 PUB_CACHE 原包目录。
    final cachedPkg = Directory(
      '${fakePubCache.path}/hosted/pub.dev/demo_pkg-1.2.3/lib',
    )..createSync(recursive: true);
    File('${fakePubCache.path}/hosted/pub.dev/demo_pkg-1.2.3/pubspec.yaml')
        .writeAsStringSync('name: demo_pkg\nversion: 1.2.3\n');
    originalLibFile = File('${cachedPkg.path}/demo_pkg.dart')
      ..writeAsStringSync("String greeting() => 'hello';\n");

    // 构造伪造工作区。
    File('${workspace.path}/pubspec.yaml').writeAsStringSync(_samplePubspec);
    Directory('${workspace.path}/$packagePatchesDirPath')
        .createSync(recursive: true);
    File('${workspace.path}/$packagePatchesDirPath/demo_pkg.patch')
        .writeAsStringSync(_samplePatchV1);
  });

  tearDown(() {
    if (tempRoot.existsSync()) {
      tempRoot.deleteSync(recursive: true);
    }
  });

  test('首次检查 missing、应用补丁生效且不污染 PUB_CACHE、二次执行幂等跳过、补丁修改后自动重建', () async {
    // 1. 首次 checkOnly 应报告 missing。
    final initialCheck = await ensurePackagePatches(
      workspaceRoot: workspace,
      pubCacheDir: fakePubCache,
      checkOnly: true,
      quiet: true,
    );
    expect(initialCheck, hasLength(1));
    expect(initialCheck.first.status, PackagePatchStatus.missing);

    // 2. 执行应用：应返回 applied，产物含补丁内容，且原 PUB_CACHE 毫发未损。
    final firstApply = await ensurePackagePatches(
      workspaceRoot: workspace,
      pubCacheDir: fakePubCache,
      quiet: true,
    );
    expect(firstApply, hasLength(1));
    expect(firstApply.first.status, PackagePatchStatus.applied);

    final patchedLib = File(
      '${workspace.path}/$patchedPackagesRootPath/demo_pkg/lib/demo_pkg.dart',
    );
    expect(patchedLib.existsSync(), isTrue);
    expect(patchedLib.readAsStringSync(), contains("String hooked() => 'v1';"));
    expect(
      originalLibFile.readAsStringSync(),
      equals("String greeting() => 'hello';\n"),
      reason: '严禁修改全局 PUB_CACHE 中的原始包文件',
    );

    // 3. 再次执行与 checkOnly 均返回 upToDate。
    final secondApply = await ensurePackagePatches(
      workspaceRoot: workspace,
      pubCacheDir: fakePubCache,
      quiet: true,
    );
    expect(secondApply.first.status, PackagePatchStatus.upToDate);

    final upToDateCheck = await ensurePackagePatches(
      workspaceRoot: workspace,
      pubCacheDir: fakePubCache,
      checkOnly: true,
      quiet: true,
    );
    expect(upToDateCheck.first.status, PackagePatchStatus.upToDate);

    // 4. 修改补丁文件后，checkOnly 报 stale，重新应用自动重建到新版本内容。
    File('${workspace.path}/$packagePatchesDirPath/demo_pkg.patch')
        .writeAsStringSync(_samplePatchV2);

    final staleCheck = await ensurePackagePatches(
      workspaceRoot: workspace,
      pubCacheDir: fakePubCache,
      checkOnly: true,
      quiet: true,
    );
    expect(staleCheck.first.status, PackagePatchStatus.stale);

    final reApply = await ensurePackagePatches(
      workspaceRoot: workspace,
      pubCacheDir: fakePubCache,
      quiet: true,
    );
    expect(reApply.first.status, PackagePatchStatus.applied);
    expect(patchedLib.readAsStringSync(), contains("String hooked() => 'v2';"));
  });

  test('pubspec.yaml 版本约束与 base-version 不兼容或缺少 dependency_overrides 时报错', () async {
    // 场景 A：pubspec 升级到 ^2.0.0，但补丁仍停留在 1.2.3。
    File('${workspace.path}/pubspec.yaml').writeAsStringSync('''
name: demo_workspace
dependencies:
  demo_pkg: ^2.0.0
dependency_overrides:
  demo_pkg:
    path: .tooling/patched_packages/demo_pkg
''');

    await expectLater(
      () => ensurePackagePatches(
        workspaceRoot: workspace,
        pubCacheDir: fakePubCache,
        checkOnly: true,
        quiet: true,
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          allOf(contains('demo_pkg'), contains('1.2.3'), contains('^2.0.0')),
        ),
      ),
    );

    // 场景 B：缺少 dependency_overrides 映射。
    File('${workspace.path}/pubspec.yaml').writeAsStringSync('''
name: demo_workspace
dependencies:
  demo_pkg: ^1.2.3
''');

    await expectLater(
      () => ensurePackagePatches(
        workspaceRoot: workspace,
        pubCacheDir: fakePubCache,
        checkOnly: true,
        quiet: true,
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('dependency_overrides'),
        ),
      ),
    );
  });
}
