import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/native/network_status_bridge.dart'
    show NetCoreStartFailureKind;
import 'package:fluxdo/services/native/network_upload.dart';
import 'package:fluxdo/services/network/core/net_core_bindings.dart';

import '../../tool/bridge/contract.dart';
import '../../tool/bridge/toolchain.dart';

// 从实际枚举读取约定值，新增成员必须显式编号，避免插入成员造成静默错位。
Map<String, int> _rustDiscriminants(
  String source,
  String name, {
  String? declaration,
}) {
  final body = source
      .replaceAll(RegExp(r'//[^\n]*'), '')
      .split(declaration ?? 'enum $name {')[1]
      .split('}')
      .first;
  final result = <String, int>{};
  for (final item
      in body.split(',').map((v) => v.trim()).where((v) => v.isNotEmpty)) {
    final parts = item.split('=');
    expect(parts, hasLength(2), reason: '$name.$item 缺少显式编号');
    result[parts.first.trim().toLowerCase()] = int.parse(parts.last.trim());
  }
  expect(result, isNotEmpty);
  return result;
}

/// `core/` 原生核心架构守卫：
/// - `core/` 必须是统一 Cargo Workspace，共享根目录 `Cargo.lock` 与 `.cargo/config.toml`；
/// - 只有 `core/fluxdo_core` 产出五端 `cdylib` / `staticlib`（`libfluxdo_core`）；
/// - 其余功能子 crate 必须各司其职为纯 `rlib`，不得私自产动态/静态库，也不得互相混挂；
/// - Dart 代码统一经 `FluxdoCoreLibrary` 加载 `libfluxdo_core`，禁止残留 `libfluxdo_net` 产物引用。
void main() {
  test('core/ 是统一 Cargo Workspace 且收录全部子 crate', () {
    final rootToml = File('core/Cargo.toml');
    expect(
      rootToml.existsSync(),
      isTrue,
      reason: '缺少 core/Cargo.toml workspace 配置',
    );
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

    final memberDirs =
        Directory('core')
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
        reason:
            'core/$member 不得保留独立 .cargo/config.toml，请共用 core/.cargo/config.toml',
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

      expect(
        text,
        isNot(contains('flutter_rust_bridge')),
        reason: 'core/$name 的原生能力不能依赖 Flutter 桥接，桥接类型放在打包壳',
      );
      for (final match in crateTypeRe.allMatches(text)) {
        final types = match.group(1)!;
        expect(
          types.contains('cdylib') || types.contains('staticlib'),
          isFalse,
          reason:
              'core/$name 不得单独产出 cdylib/staticlib，请统一经 core/fluxdo_core 打包导出',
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

  test('应用、工具和 Rust 打包壳使用同一版结构化桥接', () {
    String version(String path, RegExp pattern) =>
        pattern.firstMatch(File(path).readAsStringSync())![1]!;
    final dartVersion = RegExp(
      r'^  flutter_rust_bridge: ([^\s]+)',
      multiLine: true,
    );
    final expected = version('tool/bridge/pubspec.yaml', dartVersion);
    expect(version('pubspec.yaml', dartVersion), expected);
    expect(BridgeTool.frb.version, expected);
    expect(
      version(
        'core/fluxdo_core/Cargo.toml',
        RegExp(r'flutter_rust_bridge\s*=\s*"=([^"]+)"'),
      ),
      expected,
    );
    expect(
      version(
        'lib/services/native/generated/frb/frb_generated.dart',
        RegExp(r"String get codegenVersion => '([^']+)'"),
      ),
      expected,
    );
    expect(
      version(
        'core/fluxdo_core/src/frb_generated.rs',
        RegExp(r'CODEGEN_VERSION: &str = "([^"]+)"'),
      ),
      expected,
    );
  });

  test('生成的 C ABI 与打包壳保留的发布符号完全一致', () {
    final bindings = File('lib/services/native/generated/fluxdo_ffi.g.dart')
        .readAsStringSync();
    final shell = File('core/fluxdo_core/src/lib.rs').readAsStringSync();
    final symbols = bindingSymbols(bindings);
    final anchors = releaseAnchors(shell);
    expect(symbols, isNotEmpty);
    expect(
      symbols,
      unorderedEquals(anchors),
      reason: '请检查导出锚点并执行 mise r bridge',
    );
  });

  test('网络结构化查询只走 FRB，发布库不重复导出 JSON 查询', () {
    final shell = File('core/fluxdo_core/src/lib.rs').readAsStringSync();
    final queries = releaseAnchors(shell).where(
      (symbol) => symbol.startsWith('fluxdo_net_') && symbol.endsWith('_json'),
    );
    expect(queries, isEmpty, reason: '通过原生核心的结构化查询接口返回状态和缓存');
  });

  test('宿主控制指令和事件回调不再借用启动配置或全局回调', () {
    final service = File('lib/services/network/core/net_core_service.dart')
        .readAsStringSync();
    final bindings = File('lib/services/network/core/net_core_bindings.dart')
        .readAsStringSync();
    expect('$service\n$bindings', isNot(contains('_control_op')));
    expect(bindings, isNot(contains('fluxdo_net_set_event_callback')));
  });

  test('启动错误码与生成的类型一一对应，过期宿主在启动和条件关停时使用相同返回码', () {
    final failures = _rustDiscriminants(
      File('core/net_core/src/core.rs').readAsStringSync(),
      'StartFailure',
      declaration: 'start_failures! {',
    );
    expect(failures.values, everyElement(isNegative));
    expect(failures.values.toSet(), hasLength(failures.length));
    expect(
      failures.keys,
      unorderedEquals(
        NetCoreStartFailureKind.values.map((kind) => kind.name.toLowerCase()),
      ),
    );
    final rust = File('core/net_core/src/ffi.rs').readAsStringSync();
    expect(
      rust,
      matches(
        RegExp(
          r'const CONTROL_STALE_HOST_GENERATION:\s*\w+\s*=\s*'
          r'StartFailure::StaleHost\s+as\s+\w+;',
        ),
      ),
    );
    expect(
      failures[NetCoreStartFailureKind.staleHost.name.toLowerCase()],
      NetCoreControlBindings.staleHostGeneration,
    );
  });

  test('Dart 网络响应和日志通知只走消息端口，适配器不持有原生缓冲区', () {
    final bindings = File('lib/services/network/core/net_core_bindings.dart')
        .readAsStringSync();
    final adapter = File('lib/services/network/core/net_core_http_adapter.dart')
        .readAsStringSync();
    final port = File('lib/services/native/network_event_port.dart')
        .readAsStringSync();
    expect(adapter, isNot(contains('dart:ffi')));
    expect(adapter, isNot(contains('package:ffi/')));
    expect(port, contains('NativeApi.postCObject'));
    expect(port, contains('fluxdo_net_ack_event'));
    expect(bindings, contains('NetworkLogPort.tryOpen'));
    for (final kind in ['event', 'log']) {
      expect(port, contains('fluxdo_net_register_${kind}_port'));
      expect(port, contains('fluxdo_net_finalize_${kind}_port'));
    }
    final smoke = File('tool/bridge/smoke.dart').readAsStringSync();
    final dart = '$bindings\n$adapter\n$port\n$smoke';
    expect(
      dart,
      isNot(matches(RegExp(r'\bNativeCallable\b[^;{}]*\.listener\b'))),
    );
    expect(
      dart,
      isNot(
        matches(
          RegExp(
            r'\bfluxdo_net_(register_(event|log|log_batch)_host|set_(event|log)_callback|buffer_free)\b',
          ),
        ),
      ),
    );
  });

  test('网络事件、写入背压返回值和语法高亮色槽与 Rust 一致', () {
    final net = File('core/net_core/src/ffi.rs').readAsStringSync();
    expect(_rustDiscriminants(net, 'EventKind'), {
      for (final event in NetCoreEventKind.values) event.name: event.code,
    });
    final writeCode = RegExp(r'const WRITE_WOULD_BLOCK:\s*\w+\s*=\s*(\d+);')
        .firstMatch(net);
    expect(writeCode, isNotNull);
    expect(int.parse(writeCode![1]!), NetCoreBindings.writeWouldBlock);
    final fillCode = RegExp(r'const WRITE_FILL_FAILED:\s*\w+\s*=\s*(-?\d+);')
        .firstMatch(net);
    expect(fillCode, isNotNull);
    expect(int.parse(fillCode![1]!), NetworkUploadWriter.fillFailed);

    final slots = _rustDiscriminants(
      File('core/highlight_core/src/lib.rs').readAsStringSync(),
      'HighlightSlot',
    );
    final dart = File('lib/services/highlight/highlight_native_bindings.dart')
        .readAsStringSync()
        .split('class HighlightSlot {')[1]
        .split('}')
        .first;
    final values = <String, int>{
      for (final match in RegExp(
        r'const int (\w+)\s*=\s*(\d+);',
      ).allMatches(dart))
        match[1]!: int.parse(match[2]!),
    };
    expect(values.remove('count'), slots.length);
    expect(values, slots);
  });

  test('原生核心适配层只使用生成的函数签名，业务层不直接导入绑定', () {
    final violations = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final source = entity.readAsStringSync();
      final path = entity.path.replaceAll('\\', '/');
      if ((source.contains('generated/frb/') ||
              source.contains('package:flutter_rust_bridge/')) &&
          !path.startsWith('lib/services/native/')) {
        violations.add(path);
      }
      if (source.contains('fluxdo_ffi.g.dart') &&
          !path.startsWith('lib/services/')) {
        violations.add(path);
      }
      // 业务适配层只选择模块。符号集由打包壳生成，禁止另行探测或绕过预检。
      if (!path.startsWith('lib/services/native/') &&
          (source.contains('FluxdoCoreLibrary') ||
              source.contains('fluxdo_ffi.g.dart')) &&
          (source.contains('.providesSymbol') ||
              source.contains('.addresses') ||
              source.contains('FluxdoFfi(') ||
              source.contains('FluxdoFfi.fromLookup('))) {
        violations.add(path);
      }
      if ((source.contains('FluxdoCoreLibrary') ||
              source.contains("'fluxdo_")) &&
          source.contains('lookupFunction')) {
        violations.add(path);
      }
    }
    expect(violations, isEmpty);
  });

  test('lib/ 不再硬编码旧产物名 libfluxdo_net / fluxdo_net.dll', () {
    final legacyArtifactRe = RegExp(
      r'libfluxdo_net\.(so|dylib|a)|fluxdo_net\.dll',
    );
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
