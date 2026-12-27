import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

import '../../tool/_native_artifacts.dart';
import '../../tool/bridge/check_hosts.dart' as hosts;

void main() {
  String read(String path) => File(path).readAsStringSync();

  // 只替换内存中的源码，保留其余真实配置，避免另一套固定样本与工程脱节。
  hosts.ReadSource change(String file, Pattern before, String after) => (path) {
    final original = read(path);
    if (!path.endsWith(file)) return original;
    final updated = original.replaceFirst(before, after);
    expect(updated, isNot(original), reason: '$path 没有命中待替换的内容');
    return updated;
  };

  test('正式宿主能从清单完成 JNI 交接，Runner 的构建配置与静态库产物一致', () {
    hosts.checkAndroidHost(read);
    hosts.checkIosHost(read);
    final matrix = jsonDecode(read('tool/ci/bridge_mobile.json'));
    final ios = (matrix['platforms'] as List).singleWhere(
      (row) => row['platform'] == 'ios',
    );
    expect(
      iosCoreOutputs.keys,
      unorderedEquals((ios['targets'] as String).split(',')),
    );
    expect(iosCoreOutputs.values.toSet(), hasLength(iosCoreOutputs.length));
  });

  test('清单必须注册实际的 Application，注释和其他方法不算启动时交接', () {
    expect(
      () => hosts.checkAndroidHost(
        change('AndroidManifest.xml', 'android:name=".FluxdoApplication"', ''),
      ),
      throwsStateError,
    );
    const init = 'NetCoreBridge.initialize(this)';
    for (final replacement in [
      '// $init',
      'Log.i("test", "$init")',
      'fun later() { $init }',
      'if (false) { $init }',
      'FlutterEngine(this)\n        $init',
    ]) {
      expect(
        () => hosts.checkAndroidHost(
          change('FluxdoApplication.kt', init, replacement),
        ),
        throwsStateError,
        reason: replacement,
      );
    }
  });

  test('Android 必须先加载统一库，再用静态 JNI 方法交接应用上下文', () {
    for (final (before, after) in [
      ('"fluxdo_core"', '"wrong_core"'),
      ('context.applicationContext', 'context'),
      ('@JvmStatic', ''),
      (
        'external fun nativeInit(context: Context)',
        'external fun nativeInit(context: Context): Int',
      ),
      (
        RegExp(
          r'System\.loadLibrary\("fluxdo_core"\)\s*nativeInit\(context\.applicationContext\)',
        ),
        'nativeInit(context.applicationContext)\n            System.loadLibrary("fluxdo_core")',
      ),
    ]) {
      expect(
        () => hosts.checkAndroidHost(change('NetCoreBridge.kt', before, after)),
        throwsStateError,
        reason: after,
      );
    }
  });

  test('Runner 的每份配置都必须为对应 SDK 强制链接唯一的静态库', () {
    const device = r'$(SRCROOT)/rust_libs/device/libfluxdo_core.a';
    const simulator = r'$(SRCROOT)/rust_libs/simulator/libfluxdo_core.a';
    for (final (before, after) in [
      (device, simulator),
      (simulator, device),
      (simulator, '$simulator", "-force_load", "$device'),
      ('"-force_load"', '"-weak_library"'),
      (
        RegExp(
          r'"\$\(SRCROOT\)/rust_libs/device/libfluxdo_core\.a",\s*"-Wl,-export_dynamic"',
        ),
        '"$device"',
      ),
    ]) {
      expect(
        () => hosts.checkIosHost(change(hosts.runnerProject, before, after)),
        throwsStateError,
        reason: '$before',
      );
    }
  });

  test('共享 scheme 不能引用失效的应用目标或遗漏的配置', () {
    for (final (before, after) in [
      (
        RegExp(r'BlueprintIdentifier\s*=\s*"\w+"'),
        'BlueprintIdentifier = "BAD"',
      ),
      ('buildConfiguration = "Release"', 'buildConfiguration = "Missing"'),
    ]) {
      expect(
        () => hosts.checkIosHost(change(hosts.runnerScheme, before, after)),
        throwsStateError,
      );
    }
  });

  test('正式标签构建先检查移动宿主，再编译 Flutter 应用', () {
    final workflow = loadYaml(read('.github/workflows/build.yaml'));
    for (final row in jsonDecode(
      read('tool/ci/bridge_mobile.json'),
    )['platforms']) {
      final platform = row['platform'] as String;
      final steps = workflow['jobs'][platform]['steps'] as List;
      final check = steps.singleWhere(
        (step) => step['run'] == 'dart tool/bridge/check_hosts.dart $platform',
      );
      expect(check['if'], isNull);
      expect(check['continue-on-error'], isNot(true));
      final script = 'scripts/ci/$platform/build.sh';
      final build = steps.singleWhere(
        (step) => (step['run'] as String? ?? '').startsWith('bash $script '),
      );
      expect(steps.indexOf(check), lessThan(steps.indexOf(build)));
      expect(build['if'], isNull);
      expect(build['continue-on-error'], isNot(true));
      expect(read(script), contains('dart tool/flutterw.dart build '));
      expect(
        read(script),
        contains('tool/bridge/check_exports.dart $platform'),
      );
    }
  });
}
