import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_permission.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_installer.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_forum_request.dart';
import 'package:fluxdo_plugin_runtime/fluxdo_plugin_runtime.dart';

void main() {
  final sdk = File('test/fixtures/metaverse/sdk/fluxdo.d.ts')
      .readAsStringSync();
  Set<String> union(String name) {
    final source = RegExp('type $name = ([^;]+);').firstMatch(sdk)![1]!;
    return RegExp("'([^']+)'").allMatches(source).map((m) => m[1]!).toSet();
  }

  test('SDK 权限、论坛资源与生产枚举一致，新增类型不能遗漏声明', () {
    expect(
      union('ManagedPermission'),
      MetaversePluginPermission.values
          .where((p) => p.manageable)
          .map((p) => p.name)
          .toSet(),
    );
    expect(
      union('ForumResource'),
      MetaverseForumResource.values.map((v) => v.name).toSet(),
    );
    expect(
      union('ForumAction'),
      MetaverseForumAction.values.map((v) => v.name).toSet(),
    );
  });
  test('SDK 容量限制引用真实安装器，协议方法名唯一', () {
    final contract = jsonDecode(
      File('test/fixtures/metaverse/sdk/contract.json').readAsStringSync(),
    ) as Map;
    expect(contract['limits'], {
      'manifestBytes': MetaversePluginInstaller.maxManifestBytes,
      'uiBytes': MetaversePluginInstaller.maxUiBytes,
      'scriptBytes': MetaversePluginInstaller.maxScriptBytes,
      'bundleBytes': MetaversePluginInstaller.maxBundleBytes,
    });
    expect(
      PluginMethod.values.map((v) => v.wireName).toSet().length,
      PluginMethod.values.length,
    );
    expect(PluginMethod.parse('unregistered'), isNull);
  });
}
