import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_package_identity.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_package_signature.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_installer.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_manifest.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_store.dart';

void main() {
  final raw = jsonDecode(
    File('test/fixtures/metaverse/api1_token.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final manifest = MetaversePluginManifest.parse(raw);
  const source = 'https://example.org/index.json';
  InstalledMetaversePlugin previous(String? key) => InstalledMetaversePlugin(
    manifest: manifest,
    source: source,
    publisherKey: key,
  );
  MetaversePluginPackage candidate(
    String? key, {
    String? from,
    String origin = source,
    String? id,
  }) => MetaversePluginPackage(
    manifest: id == null
        ? manifest
        : MetaversePluginManifest.parse({...raw, 'id': id}),
    source: origin,
    code: (ui: '', script: ''),
    signature: key == null
        ? null
        : MetaversePackageSignature(key, previousFingerprint: from),
  );

  test('无签名来源可手动首次签署，但自动更新仍要求审阅', () {
    expect(candidate(null).canRetainDataFrom(previous(null)), isTrue);
    expect(
      candidate(null).canUpdateIdentityWithoutApproval(previous(null)),
      isTrue,
    );
    expect(candidate('new').canRetainDataFrom(previous(null)), isTrue);
    expect(
      candidate('new').canUpdateIdentityWithoutApproval(previous(null)),
      isFalse,
    );
    expect(candidate('new').hasContinuousSignature(previous(null)), isFalse);
  });
  test('原作者与已验证轮换继承身份，丢失或更换签名不能继承', () {
    for (final package in [candidate('old'), candidate('new', from: 'old')]) {
      expect(package.hasContinuousSignature(previous('old')), isTrue);
      expect(package.canUpdateIdentityWithoutApproval(previous('old')), isTrue);
      expect(package.canRetainDataFrom(previous('old')), isTrue);
    }
    for (final package in [
      candidate(null),
      candidate('new'),
      candidate('new', from: 'other'),
    ]) {
      expect(package.hasContinuousSignature(previous('old')), isFalse);
      expect(
        package.canUpdateIdentityWithoutApproval(previous('old')),
        isFalse,
      );
      expect(package.canRetainDataFrom(previous('old')), isFalse);
    }
  });
  test('同签名的跨来源或跨插件包也不能接管数据和授权', () {
    for (final package in [
      candidate('old', origin: 'file:${manifest.id}'),
      candidate('old', id: 'example.other'),
    ]) {
      expect(package.canRetainDataFrom(previous('old')), isFalse);
      expect(
        package.canUpdateIdentityWithoutApproval(previous('old')),
        isFalse,
      );
      expect(package.hasContinuousSignature(previous('old')), isFalse);
    }
  });
}
