import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/package_patch.dart';

/// 第三方 pub 包补丁架构守卫：
/// 1. 补丁文件必须统一使用 LF 行尾，且具备完整的 `# package:` / `# base-version:` 元信息；
/// 2. 补丁目录与 `pubspec.yaml` 的 `dependency_overrides`、版本约束保持同步；
/// 3. 已迁移为标准补丁机制的包禁止退化为整包复制进 `third_party/`。
void main() {
  test('tool/package_patches/.gitattributes 锁定 *.patch 为 LF 行尾', () {
    final gitattributes = File('$packagePatchesDirPath/.gitattributes');
    expect(
      gitattributes.existsSync(),
      isTrue,
      reason: '缺少 $packagePatchesDirPath/.gitattributes，Windows 检出可能将补丁转为 CRLF',
    );
    final content = gitattributes.readAsStringSync();
    expect(
      content,
      contains('*.patch text eol=lf'),
      reason: '.gitattributes 必须声明 `*.patch text eol=lf`',
    );
  });

  test('全部第三方包补丁均为 LF 行尾、元信息有效，且与 pubspec.yaml 声明同步', () async {
    final specs = discoverPackagePatches(workspaceRoot: Directory.current);
    expect(
      specs,
      isNotEmpty,
      reason: '$packagePatchesDirPath 下应至少包含一份受管补丁',
    );

    final seenPackages = <String>{};
    for (final spec in specs) {
      final rawBytes = spec.patchFile.readAsBytesSync();
      final hasCrlf = _containsCrlf(rawBytes);
      expect(
        hasCrlf,
        isFalse,
        reason: '${spec.patchFile.path} 包含 CRLF，请统一为 LF 行尾',
      );
      expect(
        seenPackages.add(spec.packageName),
        isTrue,
        reason: '同一包 ${spec.packageName} 不得在 $packagePatchesDirPath 中重复维护多份补丁',
      );
      expect(
        Directory('third_party/${spec.packageName}').existsSync(),
        isFalse,
        reason:
            '${spec.packageName} 已由 $packagePatchesDirPath 补丁机制管理，禁止同时整包复制进 third_party/',
      );
    }

    // 复用工具本身的 pubspec 对齐校验（checkOnly 不改写工作区文件）。
    final results = await ensurePackagePatches(
      workspaceRoot: Directory.current,
      checkOnly: true,
      quiet: true,
    );
    expect(results.length, specs.length);
  });
}

bool _containsCrlf(List<int> bytes) {
  for (var i = 0; i + 1 < bytes.length; i++) {
    if (bytes[i] == 0x0d && bytes[i + 1] == 0x0a) {
      return true;
    }
  }
  return false;
}
