import 'dart:io';

import '../_native_artifacts.dart';
import 'contract.dart';
import 'xcode_project.dart';

typedef ReadSource = String Function(String path);
const runnerProject = 'ios/Runner.xcodeproj/project.pbxproj';
const runnerScheme =
    'ios/Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme';

void main(List<String> args) {
  final root = File.fromUri(Platform.script).parent.parent.parent;
  String read(String path) => File('${root.path}/$path').readAsStringSync();
  final checks = {'android': checkAndroidHost, 'ios': checkIosHost};
  if (args.any((platform) => !checks.containsKey(platform))) {
    stderr.writeln('用法 dart tool/bridge/check_hosts.dart [android|ios]');
    exitCode = 64;
    return;
  }
  for (final platform in args.isEmpty ? checks.keys : args) {
    try {
      checks[platform]!(read);
      stdout.writeln('[通过] $platform 正式宿主接入');
    } catch (error) {
      stderr.writeln('$platform 正式宿主接入检查失败\n$error');
      exitCode = 1;
    }
  }
}

RegExpMatch _one(String text, String pattern, String label) {
  final matches = RegExp(pattern, multiLine: true).allMatches(text);
  if (matches.length != 1) {
    throw StateError('$label 应有一处，实际找到 ${matches.length} 处');
  }
  return matches.single;
}

String _xml(String text) => text.replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');

// 保留库名和包名，屏蔽注释、示例代码和日志字符串中的伪调用。
String _kotlin(String text) => text.replaceAllMapped(
  RegExp(
    r'''"""[\s\S]*?"""|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|//[^\r\n]*|/\*[\s\S]*?\*/''',
  ),
  (match) => RegExp(r'^"[\w.]+"$').hasMatch(match[0]!) ? match[0]! : ' ',
);

String _body(String text, String header, String label) {
  final start = _one(text, '$header\\s*\\{', label).end;
  var depth = 1;
  for (final m in RegExp('[{}]').allMatches(text, start)) {
    depth += m[0] == '{' ? 1 : -1;
    if (depth == 0) return text.substring(start, m.start);
  }
  throw StateError('$label 缺少结束括号');
}

/// 从正式清单解析 Application，避免只检查独立测试宿主的 MainActivity。
void checkAndroidHost(ReadSource read) {
  final gradle = _kotlin(read('android/app/build.gradle.kts'));
  final namespace = _one(
    gradle,
    r'\bnamespace\s*=\s*"([\w.]+)"',
    'Android namespace',
  )[1]!;
  final manifest = _xml(read('android/app/src/main/AndroidManifest.xml'));
  final application = _one(
    manifest,
    r'<application\b[^>]*>',
    'Android application',
  )[0]!;
  final name = _one(
    application,
    r'''android:name\s*=\s*["']([\w.]+)["']''',
    'Application 类名',
  )[1]!;
  final qualified = name.startsWith('.') ? '$namespace$name' : name;
  final dot = qualified.lastIndexOf('.');
  if (dot <= 0) throw StateError('无法解析 Application 类名 $name');
  final package = qualified.substring(0, dot);
  final className = qualified.substring(dot + 1);
  String source(String type) {
    final path =
        'android/app/src/main/kotlin/${package.replaceAll('.', '/')}/$type.kt';
    final text = _kotlin(read(path));
    _one(text, '^[ \\t]*package\\s+${RegExp.escape(package)}\\b', '$type 包名');
    return text;
  }

  final app = _body(
    source(className),
    'class\\s+$className\\s*:\\s*Application\\s*\\(\\s*\\)',
    qualified,
  );
  final create = _body(
    app,
    r'override\s+fun\s+onCreate\s*\(\s*\)',
    '$className.onCreate',
  );
  final init = _one(
    create,
    r'^[ \t]*NetCoreBridge\s*\.\s*initialize\s*\(\s*this\s*\)',
    'Application.onCreate 的 JNI 交接',
  );
  final before = create.substring(0, init.start);
  if (!RegExp(r'\bsuper\s*\.\s*onCreate\s*\(\s*\)').hasMatch(before) ||
      RegExp(r'\b(?:return|FlutterEngine|FlutterEngineGroup|FlutterInjector)\b')
          .hasMatch(before) ||
      '{'.allMatches(before).length != '}'.allMatches(before).length) {
    throw StateError(
      '请在 super.onCreate() 后、Flutter 引擎启动前直接交接 Application Context',
    );
  }

  final bridge = _body(
    source('NetCoreBridge'),
    r'\bobject\s+NetCoreBridge',
    'NetCoreBridge',
  );
  const signature = r'\bfun\s+initialize\s*\(\s*(\w+)\s*:\s*Context\s*\)';
  final parameter = _one(bridge, signature, 'NetCoreBridge.initialize')[1]!;
  final initialize = _body(bridge, signature, 'NetCoreBridge.initialize');
  final load = _one(
    initialize,
    '\\bSystem\\s*\\.\\s*loadLibrary\\s*\\(\\s*"$mobileCoreName"\\s*\\)',
    '加载 $androidCoreFile',
  );
  final call = _one(
    initialize,
    '\\bnativeInit\\s*\\(\\s*$parameter\\s*\\.\\s*applicationContext\\s*\\)',
    'nativeInit 的 Application Context',
  );
  if (load.end > call.start) {
    throw StateError('必须先加载 $androidCoreFile 再调用 nativeInit');
  }
  _one(
    bridge,
    r'@JvmStatic\s+(?:private\s+)?external\s+fun\s+nativeInit\s*\(\s*\w+\s*:\s*Context\s*\)\s*(?::\s*Unit\s*)?(?=;|$)',
    '静态 JNI nativeInit(Context)',
  );
  final jni = 'Java_${package.replaceAll('.', '_')}_NetCoreBridge_nativeInit';
  final anchors = exportAnchors(read(shellPath), platform: 'android');
  if (!anchors.contains(jni) || !anchors.contains('fluxdo_net_android_ready')) {
    throw StateError('Android 发布库缺少 $jni 或就绪查询入口');
  }
}

/// 按工程对象引用找到实际的 Runner 构建配置，不借用同名的项目级或测试配置。
void checkIosHost(ReadSource read) {
  final project = readXcodeProject(read(runnerProject));
  final objects = project['objects'] as Map;
  Map resolve(Object? id, String type) {
    final object = objects[id];
    if (object is! Map || object['isa'] != type) {
      throw StateError('Runner 引用的 $type 对象无效 $id');
    }
    return object;
  }

  final scheme = _xml(read(runnerScheme));
  final ids = {
    for (final tag in RegExp(r'<BuildableReference\b[^>]*>').allMatches(scheme))
      if (RegExp(r'\bBuildableName\s*=\s*"Runner\.app"').hasMatch(tag[0]!))
        _one(
          tag[0]!,
          r'\bBlueprintIdentifier\s*=\s*"(\w+)"',
          'Runner 目标编号',
        )[1]!,
  };
  final root = resolve(project['rootObject'], 'PBXProject');
  if (ids.length != 1 || !(root['targets'] as List).contains(ids.single)) {
    throw StateError('共享 scheme 必须指向工程中唯一的 Runner.app 目标');
  }
  final runner = resolve(ids.single, 'PBXNativeTarget');
  if (runner['productType'] != 'com.apple.product-type.application') {
    throw StateError('Runner.app 必须指向应用目标');
  }
  final list = resolve(runner['buildConfigurationList'], 'XCConfigurationList');
  final configs = <String>{};
  for (final id in list['buildConfigurations'] as List) {
    final config = resolve(id, 'XCBuildConfiguration');
    final name = config['name'] as String;
    if (!configs.add(name)) throw StateError('Runner 构建配置重复 $name');
    final settings = config['buildSettings'] as Map;
    for (final entry in iosCoreOutputs.entries) {
      final sdk = entry.key.endsWith('-sim') ? 'iphonesimulator' : 'iphoneos';
      final library = entry.value.replaceFirst('ios/', r'$(SRCROOT)/');
      final flags = settings['OTHER_LDFLAGS[sdk=$sdk*]'];
      final label = 'Runner $name $sdk';
      if (flags is! List ||
          !flags.contains(r'$(inherited)') ||
          !flags.contains('-Wl,-export_dynamic')) {
        throw StateError('$label 需要继承链接设置并保留动态导出');
      }
      final index = flags.indexOf(library);
      if (index < 1 ||
          flags[index - 1] != '-force_load' ||
          flags
                  .whereType<String>()
                  .where((arg) => arg.endsWith('/$iosCoreFile'))
                  .length !=
              1) {
        throw StateError('$label 必须且只能链接一份 -force_load $library');
      }
    }
  }
  final required = RegExp(r'\bbuildConfiguration\s*=\s*"([^"]+)"')
      .allMatches(scheme)
      .map((m) => m[1]!)
      .toSet();
  final missing = required.difference(configs);
  if (required.isEmpty || missing.isNotEmpty) {
    throw StateError('Runner 未覆盖共享 scheme 的构建配置 $missing');
  }
}
