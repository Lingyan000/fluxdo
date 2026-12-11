import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// `core/` 原生核心架构守卫：
/// - `core/` 必须是统一 Cargo Workspace，共享根目录 `Cargo.lock` 与 `.cargo/config.toml`；
/// - 只有 `core/fluxdo_core` 产出五端 `cdylib` / `staticlib`（`libfluxdo_core`）；
/// - 其余功能子 crate 必须各司其职为纯 `rlib`，不得私自产动态/静态库，也不得互相混挂；
/// - Dart 代码统一经 `FluxdoCoreLibrary` 加载 `libfluxdo_core`，禁止残留 `libfluxdo_net` 产物引用。
void main() {
  test('core/ 是统一 Cargo Workspace 且收录全部子 crate', () {
    final rootToml = File('core/Cargo.toml');
    expect(rootToml.existsSync(), isTrue, reason: '缺少 core/Cargo.toml workspace 配置');
    expect(
      File('core/Cargo.lock').existsSync(),
      isTrue,
      reason: 'workspace 应共用唯一的 core/Cargo.lock',
    );
    expect(
      File('core/.cargo/config.toml').existsSync(),
      isTrue,
      reason: '交叉编译配置应位于 workspace 根 core/.cargo/config.toml',
    );

    final rootText = rootToml.readAsStringSync();
    expect(rootText, contains('[workspace]'));

    final memberDirs = Directory('core')
        .listSync(followLinks: false)
        .whereType<Directory>()
        .where((dir) {
          final name = dir.uri.pathSegments.where((s) => s.isNotEmpty).last;
          return name != 'target' &&
              !name.startsWith('.') &&
              File('${dir.path}/Cargo.toml').existsSync();
        })
        .map((dir) => dir.uri.pathSegments.where((s) => s.isNotEmpty).last)
        .toList()
      ..sort();

    expect(memberDirs, contains('fluxdo_core'));
    for (final member in memberDirs) {
      expect(
        rootText,
        contains('"$member"'),
        reason: 'core/$member 必须纳入 core/Cargo.toml 的 workspace members',
      );
      expect(
        File('core/$member/Cargo.lock').existsSync(),
        isFalse,
        reason: 'core/$member 不得保留独立 Cargo.lock，请共用 core/Cargo.lock',
      );
      expect(
        File('core/$member/.cargo/config.toml').existsSync(),
        isFalse,
        reason: 'core/$member 不得保留独立 .cargo/config.toml，请共用 core/.cargo/config.toml',
      );
    }
  });

  test('只有 core/fluxdo_core 产出 cdylib/staticlib，功能子 crate 仅做纯 rlib', () {
    final shellToml = File('core/fluxdo_core/Cargo.toml').readAsStringSync();
    expect(shellToml, contains('name = "fluxdo_core"'));
    expect(shellToml, contains('cdylib'));
    expect(shellToml, contains('staticlib'));

    final subCrates = Directory('core')
        .listSync(followLinks: false)
        .whereType<Directory>()
        .where((dir) {
          final name = dir.uri.pathSegments.where((s) => s.isNotEmpty).last;
          return name != 'target' &&
              name != 'fluxdo_core' &&
              !name.startsWith('.') &&
              File('${dir.path}/Cargo.toml').existsSync();
        })
        .toList();

    expect(subCrates, isNotEmpty);
    final crateTypeRe = RegExp(r'crate-type\s*=\s*\[([^\]]*)\]');
    final siblingDepRe = RegExp(r'path\s*=\s*"\.\./([^"/]+)"');

    for (final dir in subCrates) {
      final name = dir.uri.pathSegments.where((s) => s.isNotEmpty).last;
      final text = File('${dir.path}/Cargo.toml').readAsStringSync();

      for (final match in crateTypeRe.allMatches(text)) {
        final types = match.group(1)!;
        expect(
          types.contains('cdylib') || types.contains('staticlib'),
          isFalse,
          reason: 'core/$name 不得单独产出 cdylib/staticlib，请统一经 core/fluxdo_core 打包导出',
        );
      }

      for (final match in siblingDepRe.allMatches(text)) {
        final target = match.group(1)!;
        fail(
          'core/$name 不得直接依赖同级子核心 core/$target；各子核心应独立为 rlib，由 core/fluxdo_core 聚合',
        );
      }
    }
  });

  test('Dart 网络绑定引用的 C 符号在统一打包壳内显式保留', () {
    final bindings = File('lib/services/network/core/net_core_bindings.dart')
        .readAsStringSync();
    final shell = File('core/fluxdo_core/src/lib.rs').readAsStringSync();
    final symbols = RegExp(r"'(fluxdo_net_\w+)'")
        .allMatches(bindings)
        .map((match) => match[1]!)
        .toSet();
    expect(symbols, isNotEmpty);
    for (final symbol in symbols) {
      expect(
        shell,
        contains('fluxdo_net::ffi::$symbol as *const ()'),
        reason: symbol,
      );
    }
  });

  test('lib/ 不再硬编码旧产物名 libfluxdo_net / fluxdo_net.dll', () {
    final legacyArtifactRe = RegExp(r'libfluxdo_net\.(so|dylib|a)|fluxdo_net\.dll');
    final violations = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final text = entity.readAsStringSync();
      if (legacyArtifactRe.hasMatch(text)) {
        violations.add(entity.path);
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '原生库已统一为 libfluxdo_core，请经 FluxdoCoreLibrary 加载',
    );
  });
}
