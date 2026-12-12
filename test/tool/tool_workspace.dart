import 'dart:io';

/// 复制 tool 根目录的 Dart 脚本，保留相对导入，再由各测试覆盖需要模拟的入口。
void copyToolScripts(Directory workspace) {
  final target = Directory('${workspace.path}/tool')..createSync();
  for (final script in Directory('tool').listSync(followLinks: false)) {
    if (script is File && script.path.endsWith('.dart')) {
      script.copySync('${target.path}/${script.uri.pathSegments.last}');
    }
  }
}
