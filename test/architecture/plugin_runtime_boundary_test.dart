import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

void main() {
  test('插件服务域名留在插件资源，宿主能力不携带具体服务地址', () {
    final hosts = <String>{};
    for (final file in Directory(
      'test/fixtures/metaverse',
    ).listSync(recursive: true).whereType<File>()) {
      if (path.basename(file.path) != 'plugin.json') continue;
      final raw = jsonDecode(file.readAsStringSync()) as Map;
      hosts.addAll(
        ((raw['permissions'] as Map)['network'] as List).cast<String>(),
      );
    }
    expect(hosts, isNotEmpty, reason: '必须从已跟踪的插件夹具读取服务域名');
    final violations = <String>[];
    for (final file in Directory(
      'lib/modules/metaverse/plugin',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final source = file.readAsStringSync();
      for (final host in hosts) {
        if (source.contains(host)) violations.add('${file.path} → $host');
      }
    }
    expect(violations, isEmpty);
  });

  test('正式业务包的身份和服务地址不能进入宿主模块或纯运行时', () {
    final business = <String>{};
    for (final file in Directory('test/fixtures/metaverse/release').listSync().whereType<File>()) {
      if (!file.path.endsWith('.fluxplugin')) continue;
      final manifest = (jsonDecode(file.readAsStringSync()) as Map)['manifest'] as Map;
      business.add(manifest['id'] as String);
      business.addAll(((manifest['permissions'] as Map)['network'] as List? ?? const []).cast<String>());
    }
    expect(business, isNotEmpty);
    for (final directory in ['lib/modules/metaverse', 'packages/fluxdo_plugin_runtime/lib']) {
      for (final file in Directory(directory).listSync(recursive:true).whereType<File>()) {
        if (!file.path.endsWith('.dart')) continue;
        final source=file.readAsStringSync();
        for(final value in business) {
          expect(source, isNot(contains(value)), reason:'${file.path} 不应携带第三方业务身份 $value');
        }
      }
    }
  });

  test('宿主桥与脚本 SDK 仅导出公共能力，服务查询和订单由插件实现', () {
    final sources = [
      File('lib/modules/metaverse/plugin/metaverse_plugin_host.dart'),
      File('lib/modules/metaverse/plugin/metaverse_plugin_network.dart'),
      File(
        'packages/fluxdo_plugin_runtime/lib/src/metaverse_plugin_prelude.dart',
      ),
    ];
    for (final file in sources) {
      expect(
        file.readAsStringSync(),
        isNot(
          matches(
            r'auth\.query|checkout\.|MetaverseServiceSession|MetaverseOrderIntent',
          ),
        ),
        reason: file.path,
      );
    }
  });

  test('插件运行时仅依赖 Dart 与自身协议，应用和界面适配留在宿主', () {
    final root = Directory('packages/fluxdo_plugin_runtime/lib').absolute;
    final directives = RegExp(r'''(?:import|export)\s+['"]([^'"]+)['"]''');
    final violations = <String>[];
    for (final file in root.listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      for (final match in directives.allMatches(file.readAsStringSync())) {
        final target = match[1]!;
        final uri = Uri.parse(target);
        final allowed =
            uri.scheme == 'dart' ||
            (uri.scheme == 'package' &&
                uri.pathSegments.first == 'fluxdo_plugin_runtime') ||
            (!uri.hasScheme &&
                path.isWithin(
                  root.path,
                  path.normalize(path.join(file.parent.path, target)),
                ));
        if (!allowed) violations.add('${file.path} → $target');
      }
    }
    expect(violations, isEmpty);
  });
}
