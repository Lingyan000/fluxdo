import 'dart:convert';
import 'dart:ffi' show NativeType, Pointer;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/native/fluxdo_core_library.dart';
import 'package:fluxdo/services/native/generated/fluxdo_ffi.g.dart';
import 'package:fluxdo/services/native/generated/frb/runtime_symbols.g.dart';

import '../../tool/bridge/abi.dart'
    show nativeSignatures, requireCompatible, validateAbi;
import '../../tool/bridge/check_exports.dart' show checkExports, readExports;
import '../../tool/bridge/contract.dart';

void main() {
  final shell = File(shellPath).readAsStringSync();

  test('发布库允许 FFI 捕获 panic，已提交的绑定与原生类型基线一致', () {
    final manifest = File('core/Cargo.toml').readAsStringSync();
    final release = manifest.split('[profile.release]').last.split('[').first;
    expect(
      release,
      matches(RegExp(r'^\s*panic\s*=\s*"unwind"', multiLine: true)),
    );
    final bindings = File(bindingPath).readAsStringSync();
    expect(
      nativeSignatures(bindings).keys,
      unorderedEquals(releaseAnchors(shell)),
    );
    validateAbi(bindings, check: true);
  });

  test('预检代码与打包壳同步，修改平台条件后必须重新生成', () {
    final bindings = File(bindingPath).readAsStringSync();
    final preflight = File(preflightPath).readAsStringSync();
    checkedBindings(shell, bindings, preflight: preflight);
    final changed = shell.replaceFirst(
      'target_os = "android"',
      'target_os = "linux"',
    );
    expect(
      () => checkedBindings(changed, bindings, preflight: preflight),
      throwsStateError,
    );
  });

  for (final platform in ['android', 'ios', 'macos', 'windows', 'linux']) {
    final required = exportAnchors(
      shell,
      platform: platform,
    ).where((name) => name.startsWith('fluxdo_'));

    test('$platform 按模块解析发布入口，重复预检复用函数指针', () {
      final all = <String>[];
      for (final module in FluxdoModule.values) {
        final lookups = <String>[];
        final bindings = FluxdoFfi.fromLookup(<T extends NativeType>(
          String name,
        ) {
          lookups.add(name);
          // 仅读取地址，不允许调用原生函数。
          return Pointer<T>.fromAddress(1);
        });
        module.preflight(bindings, platform: platform);
        module.preflight(bindings, platform: platform);
        final prefix = 'fluxdo_${module.name}_';
        expect(
          lookups,
          unorderedEquals(required.where((s) => s.startsWith(prefix))),
        );
        all.addAll(lookups);
      }
      expect(all, unorderedEquals(required));
    });

    test('$platform 逐一缺少任意发布入口时仅对应模块失败', () {
      for (final missing in required) {
        final error = ArgumentError(missing);
        final bindings = FluxdoFfi.fromLookup(<T extends NativeType>(
          String name,
        ) {
          if (name == missing) throw error;
          return Pointer<T>.fromAddress(1);
        });
        for (final module in FluxdoModule.values) {
          final affected = missing.startsWith('fluxdo_${module.name}_');
          expect(
            () => module.preflight(bindings, platform: platform),
            affected ? throwsA(same(error)) : returnsNormally,
            reason: '$missing / $module',
          );
        }
      }
    });
  }

  test('签名基线允许新增入口，拒绝返回类型、参数、指针层级和回调类型的变化', () {
    const source = '''
typedef OnData = ffi.Pointer<ffi.NativeFunction<ffi.Void Function(ffi.Uint8)>>;
final f = _lookup<ffi.NativeFunction<
    ffi.Uint64 Function(ffi.Pointer<ffi.Uint8>, ffi.Size, OnData,)>>('fluxdo_test',);
''';
    final previous = nativeSignatures(source);
    final formatted = source
        .replaceAll('OnData', 'Renamed')
        .replaceAll(',)', ')');
    requireCompatible(previous, nativeSignatures(formatted));
    requireCompatible(previous, {
      ...previous,
      'fluxdo_next': 'Void Function()',
    });
    expect(() => requireCompatible(previous, {}), throwsStateError);
    for (final changed in [
      source.replaceFirst('Uint64', 'Int64'),
      source.replaceFirst('ffi.Size', 'ffi.Uint32'),
      source.replaceFirst('ffi.Pointer<ffi.Uint8>', 'ffi.Uint8'),
      source.replaceFirst(
        'ffi.Void Function(ffi.Uint8)',
        'ffi.Void Function(ffi.Int8)',
      ),
    ]) {
      expect(
        () => requireCompatible(previous, nativeSignatures(changed)),
        throwsStateError,
      );
    }
    expect(
      () => nativeSignatures(source.replaceFirst('_lookup', '_other')),
      throwsFormatException,
    );
    expect(() => nativeSignatures(source + source), throwsFormatException);
  });

  test('打包壳锚定所有子核心的公开函数，包括 JNI 和调试入口', () {
    final declarations = RegExp(
      r'#\[unsafe\(no_mangle\)\]\s*pub\s+(?:unsafe\s+)?extern\s+"(?:C|system)"\s+fn\s+(\w+)',
    );
    final functions = <String>[];
    for (final crate in Directory('core').listSync().whereType<Directory>()) {
      final src = Directory('${crate.path}/src');
      if (!File('${crate.path}/Cargo.toml').existsSync() || !src.existsSync()) {
        continue;
      }
      for (final file
          in src
              .listSync(recursive: true, followLinks: false)
              .whereType<File>()) {
        if (!file.path.endsWith('.rs')) continue;
        functions.addAll(
          declarations.allMatches(file.readAsStringSync()).map((m) => m[1]!),
        );
      }
    }
    expect(exportAnchors(shell, debug: true), unorderedEquals(functions));
  });

  test('宿主按名称查找的 JNI 和 macOS 入口在对应平台保留', () {
    final kotlin = File(
      'android/app/src/main/kotlin/com/github/lingyan000/fluxdo/NetCoreBridge.kt',
    ).readAsStringSync();
    final package = RegExp(r'\bpackage\s+([\w.]+)').firstMatch(kotlin)![1]!;
    final host = RegExp(r'\bobject\s+(\w+)').firstMatch(kotlin)![1]!;
    final jni = RegExp(r'\bexternal\s+fun\s+(\w+)')
        .allMatches(kotlin)
        .map((m) => 'Java_${package.replaceAll('.', '_')}_${host}_${m[1]}');
    expect(jni, isNotEmpty);
    expect(exportAnchors(shell, platform: 'android'), containsAll(jni));
    expect(
      exportAnchors(shell, platform: 'linux').intersection(jni.toSet()),
      isEmpty,
    );

    final swift = File('macos/Runner/NetCoreLibraryHost.swift')
        .readAsStringSync();
    final lookups = RegExp(r'dlsym\([^,]+,\s*"(fluxdo_\w+)"\)')
        .allMatches(swift)
        .map((m) => m[1]!);
    expect(lookups, isNotEmpty);
    expect(exportAnchors(shell, platform: 'macos'), containsAll(lookups));
  });

  const sample = '''
#[used]
static COMMON: &[SymbolPtr] = &[
    SymbolPtr(ffi::fluxdo_init as *const ()),
    #[cfg(debug_assertions)]
    // 调试入口
    SymbolPtr(ffi::fluxdo_debug as *const ()),
];
#[cfg(target_os = "android")]
#[used]
static MOBILE: &[SymbolPtr] = &[
    SymbolPtr(ffi::Java_bridge_init as *const ()),
    SymbolPtr(ffi::fluxdo_mobile as *const ()),
];
''';

  test('共用绑定排除 JNI 和调试入口，实际产物按平台和构建模式判断', () {
    expect(releaseAnchors(sample), {'fluxdo_init', 'fluxdo_mobile'});
    expect(() => checkedBindings(sample, "'fluxdo_init'"), throwsStateError);
    expect(
      () =>
          checkedBindings(sample, "'fluxdo_init' 'fluxdo_mobile' 'fluxdo_old'"),
      throwsStateError,
    );
    final release = exportAnchors(sample, platform: 'windows');
    expect(release, {'fluxdo_init'});
    final debug = exportAnchors(sample, platform: 'windows', debug: true);
    expect(debug, {'fluxdo_init', 'fluxdo_debug'});
    expect(() => checkExports(release, debug), throwsStateError);
    final android = exportAnchors(sample, platform: 'android');
    expect(android, {'fluxdo_init', 'fluxdo_mobile', 'Java_bridge_init'});
    expect(
      () => checkExports(android, releaseAnchors(sample)),
      throwsStateError,
    );
    expect(() => checkExports(release, {}), throwsStateError);
    checkExports(release, {'fluxdo_init'});
  });

  test('无法识别的条件、损坏或重复的锚点不能被静默跳过', () {
    for (final invalid in [
      sample.replaceFirst('debug_assertions', 'feature = "probe"'),
      sample.replaceFirst('as *const ()', 'as *const u8'),
      sample.replaceFirst('fluxdo_mobile', 'fluxdo_init'),
      sample.replaceFirst(
        'SymbolPtr(ffi::fluxdo_mobile',
        '#[cfg(target_os = "ios")]\n    SymbolPtr(ffi::fluxdo_mobile',
      ),
      '',
    ]) {
      expect(() => exportAnchors(invalid), throwsFormatException);
    }
    expect(() => generatePreflight(sample), throwsFormatException);
  });

  test('单项平台条件和多行锚点参与预检，调试及 JNI 入口不参与', () {
    final source = sample
        .replaceFirst('ffi::fluxdo_init', 'ffi::fluxdo_test_init')
        .replaceFirst('SymbolPtr(ffi::fluxdo_mobile as *const ())', '''
          #[cfg(target_os = "android")]
          SymbolPtr(
              ffi::fluxdo_test_mobile as *const (),
          )''');
    final code = generatePreflight(source);
    expect(code, contains('addresses.fluxdo_test_init;'));
    expect(code, contains("if (platform == 'android')"));
    expect(code, contains('addresses.fluxdo_test_mobile;'));
    expect(code, isNot(contains('Java_bridge_init')));
    expect(code, isNot(contains('fluxdo_debug')));
  });

  test('应用预检和发布检查使用相同的 FRB 运行时入口', () {
    final manifest =
        jsonDecode(File(frbExportsPath).readAsStringSync()) as List;
    expect(frbRuntimeExports, isNotEmpty);
    expect(frbRuntimeExports, unorderedEquals(manifest));
  });

  test('发布产物必须保留 FRB 的全部动态查找入口', () {
    const lookups = '''
_lookup<ffi.NativeFunction<ffi.Void Function()>>('Dart_PostCObject');
_lookup<ffi.NativeFunction<ffi.Void Function()>>(
  'frb_read',
);
_lookup<ffi.NativeFunction<ffi.Void Function()>>('install_callback');
// _lookup<ffi.NativeFunction<ffi.Void Function()>>('sample');
''';
    final runtime = frbRuntimeSymbols(lookups).toSet();
    expect(runtime, {'frb_read', 'install_callback'});
    expect(
      () => frbRuntimeSymbols("${lookups}_lookup<Type>(unknown);"),
      throwsFormatException,
    );
    const old = '''
Machine: IMAGE_FILE_MACHINE_AMD64 (0x8664)
IMAGE_FILE_DLL (0x2000)
Export { Name: fluxdo_init RVA: 0xAB0 }
''';
    final required = {'fluxdo_init', ...runtime};
    Set<String> exports(String pe) =>
        readExports('windows', 'x86_64', pe, runtime: runtime);
    expect(() => checkExports(required, exports(old)), throwsStateError);
    checkExports(
      required,
      exports('''
$old
Export { Name: frb_read RVA: 0x100 }
Export { Name: install_callback RVA: 0x200 }
'''),
    );
  });

  test('PE 仅接受对应架构 DLL 的有效导出，忽略导入项和第三方符号', () {
    const pe = '''
Machine: IMAGE_FILE_MACHINE_AMD64 (0x8664)
IMAGE_FILE_DLL (0x2000)
Import { Name: fluxdo_import RVA: 0x8000 }
Export { Name: other RVA: 0x100 }
Export { Name: fluxdo_null RVA: 0x0 }
Export { Name: fluxdo_init RVA: 0xAB0 }
''';
    expect(readExports('windows', 'x86_64', pe), {'fluxdo_init'});
    expect(() => readExports('windows', 'arm64', pe), throwsFormatException);
    expect(
      () =>
          readExports('windows', 'x86_64', pe.replaceAll('IMAGE_FILE_DLL', '')),
      throwsFormatException,
    );
  });

  test('ELF 只认动态表中已定义、可见的全局函数', () {
    const elf = '''
Type: SharedObject (0x3)
Machine: EM_AARCH64 (0xB7)
Symbols [
  Symbol { Name: fluxdo_static Binding: Global Type: Function Other: 0 Section: .text }
]
DynamicSymbols [
  Symbol { Name: fluxdo_init (9) Binding: Global Type: Function Other: 0 Section: .text }
  Symbol { Name: Java_bridge_init Binding: Global Type: Function Other: 0 Section: .text }
  Symbol { Name: fluxdo_import Binding: Global Type: Function Other: 0 Section: Undefined }
  Symbol { Name: fluxdo_hidden Binding: Global Type: Function Other [ STV_HIDDEN ] Section: .text }
  Symbol { Name: fluxdo_local Binding: Local Type: Function Other: 0 Section: .text }
  Symbol { Name: fluxdo_data Binding: Global Type: Object Other: 0 Section: .data }
]
''';
    expect(readExports('android', 'arm64-v8a', elf), {
      'fluxdo_init',
      'Java_bridge_init',
    });
    expect(() => readExports('linux', 'x86_64', elf), throwsFormatException);
  });

  test('Mach-O 区分 Runner 和 dylib，按选中架构检查 dyld 导出表', () {
    const runner = '''
MH_MAGIC_64 ARM64 ALL 0x00 EXECUTE 14 680 NOUNDEFS
0x100000010 _fluxdo_internal
Exports trie:
0x100000000  __mh_execute_header
0x100004000  _fluxdo_init
''';
    expect(readExports('ios', 'arm64', runner), {'fluxdo_init'});
    expect(() => readExports('macos', 'arm64', runner), throwsFormatException);
    expect(() => readExports('ios', 'x86_64', runner), throwsFormatException);
    expect(
      readExports('macos', 'arm64', runner.replaceFirst('EXECUTE', 'DYLIB')),
      {'fluxdo_init'},
    );
  });
}
