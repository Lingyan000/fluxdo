import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';
import 'package:collection/collection.dart';
import 'package:fluxdo_plugin_runtime/fluxdo_plugin_runtime.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../services/storage/secret_store.dart';
import '../../../services/plugin_image_cache.dart';
import 'metaverse_plugin_icons.dart';
import 'metaverse_plugin_manifest.dart';
import 'metaverse_plugin_permission.dart';
import 'metaverse_credential.dart';
import 'migrations/metaverse_legacy_storage.dart';

part 'metaverse_plugin_recovery.dart';

/// 已安装的第三方插件。
@immutable
class InstalledMetaversePlugin {
  const InstalledMetaversePlugin({
    required this.manifest,
    required this.source,
    this.enabled = false,
    this.suspendedReason,
    this.codeRevision,
    this.blockedPermissions = const {},
    this.publisherKey,
    this.installationId,
    this.shellIcons = const MetaversePluginIconSet.empty(),
  });

  final MetaversePluginManifest manifest;

  /// 清单地址，也是更新来源。
  final String source;
  final String? codeRevision;
  final String? publisherKey;
  final String? installationId;
  final MetaversePluginIconSet shellIcons;
  static String newInstallationId() => "${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}";
  final Set<MetaversePluginPermission> blockedPermissions;

  static Iterable<String?> shellIconNamesOf(MetaversePluginManifest manifest) =>
      [manifest.icon, for (final page in manifest.pages) page.navigation?.icon];
  List<String> get blockedPermissionNames => blockedPermissions.map((p) => p.name).toList()..sort();

  bool allows(MetaversePluginPermission permission) =>
      permission.declaredBy(manifest) && !blockedPermissions.contains(permission);

  /// 老版本已审阅的能力沿用原选择。新安装、换源或新增声明按宿主默认值开始。
  static Set<MetaversePluginPermission> reviewPermissions(
    MetaversePluginManifest manifest, InstalledMetaversePlugin? sameSource,
  ) => {
    ...?sameSource?.blockedPermissions,
    for (final permission in manifest.declaredPermissions)
      if (permission.manageable && !permission.initiallyAllowed &&
          (sameSource == null || !permission.declaredBy(sameSource.manifest))) permission,
  };

  /// 用户是否已开启（并完成授权）。
  final bool enabled;

  /// 非空表示因脚本无响应被宿主暂停，需用户手动恢复。
  final String? suspendedReason;

  String get id => manifest.id;

  InstalledMetaversePlugin copyWith({
    bool? enabled,
    String? suspendedReason,
    bool clearSuspended = false,
    Set<MetaversePluginPermission>? blockedPermissions,
  }) => InstalledMetaversePlugin(
    manifest: manifest,
    source: source,
    codeRevision: codeRevision,
    publisherKey: publisherKey,
    installationId: installationId,
    shellIcons: shellIcons,
    enabled: enabled ?? this.enabled,
    blockedPermissions: blockedPermissions ?? this.blockedPermissions,
    suspendedReason: clearSuspended
        ? null
        : (suspendedReason ?? this.suspendedReason),
  );

  Map<String, dynamic> toJson() => {
    'source': source,
    'codeRevision': ?codeRevision,
    'publisherKey': ?publisherKey,
    'installationId': ?installationId,
    if (shellIcons.isNotEmpty) 'shellIcons': shellIcons.toJson(),
    'enabled': enabled,
    'blockedPermissions': blockedPermissionNames,
    'suspended': ?suspendedReason,
    'manifest': manifest.raw,
  };

  static InstalledMetaversePlugin fromJson(Map<String, dynamic> value, {List<String> reservedHosts = const []}) {
    final manifest = MetaversePluginManifest.parse(value['manifest'], reservedHosts: reservedHosts, allowLegacyMetadata: true);
    MetaversePluginIconSet shellIcons = const MetaversePluginIconSet.empty();
    try {
      shellIcons = MetaversePluginIconSet.parse(value['shellIcons']);
    } on FormatException {
      shellIcons = const MetaversePluginIconSet.empty();
    }
    return InstalledMetaversePlugin(manifest: manifest, source: value['source'] as String,
      installationId: value['installationId'] as String?, codeRevision: value['codeRevision'] as String?, publisherKey: value['publisherKey'] as String?, shellIcons: shellIcons, enabled: value['enabled'] == true,
      suspendedReason: value['suspended'] as String?, blockedPermissions: Set.unmodifiable({
        for (final p in MetaversePluginPermission.values)
          if (p.manageable && (value['blockedPermissions'] is! List || (value['blockedPermissions'] as List).contains(p.name))) p,
      }));
  }
}

/// 插件包的两个代码文件。
typedef MetaversePluginCode = ({String ui, String script});
typedef MetaversePluginCodeBundle = ({
  MetaversePluginCode code,
  MetaversePluginIconSet icons,
});

/// 第三方插件的本地持久化。
///
/// - 索引（来源、开关、清单原文）放 SharedPreferences：链接路由要同步拿到
///   已开启插件的规则，不能等文件 IO。
/// - 界面描述、脚本、插件自己的键值数据放应用支持目录下的独立文件夹。
/// - 访问凭证放系统安全存储，不允许降级到明文。
///
/// 清单每次读取都重新校验：站点域名等校验规则变严后，旧清单不会绕过。
class MetaversePluginStore {
  MetaversePluginStore({
    required this._preferences,
    required this._secretStore,
    required this._rootDirectory,
    this.reservedHosts = const [],
    this.isolated = false,
    this.imageCache,
  });

  static const indexKey = 'metaverse_plugins_v1';
  static const cardsKey = 'metaverse_cards_v1';
  static const maxStorageBytes = 2 * 1024 * 1024;
  static const _secretNamespace = 'metaverse_plugin';

  /// 开发会话不读取或写入正式安装索引，凭证由独立 SecretStore 提供。
  final bool isolated;
  final PluginImageCache? imageCache;
  final SharedPreferences _preferences;
  final SecretStore _secretStore;
  final Future<Directory> Function() _rootDirectory;
  final List<String> reservedHosts;
  final _operations = PluginOperationQueue();
  final _stagedCode = <String, String>{};
  final _credentialGenerations = <String, int>{};

  int tokenRevision(String id) => _operations.generation(id);

  (int, int) credentialRevision(String id, String name) =>
      (tokenRevision(id), _credentialGenerations['$id/$name'] ?? 0);

  /// 读取已安装插件；清单已不合法的条目直接跳过。
  List<InstalledMetaversePlugin> loadIndex() {
    if (isolated) return const [];
    final encoded = _preferences.getString(indexKey);
    if (encoded == null) return const [];
    final Object? decoded;
    try {
      decoded = jsonDecode(encoded);
    } catch (_) {
      return const [];
    }
    if (decoded is! List) return const [];
    final plugins = <InstalledMetaversePlugin>[];
    for (final item in decoded) {
      if (item is! Map<String, dynamic>) continue;
      final source = item['source'];
      if (source is! String) continue;
      try {
        final manifest = MetaversePluginManifest.parse(
          item['manifest'],
          reservedHosts: reservedHosts,
          allowLegacyMetadata: true,
        );
        if (plugins.any((plugin) => plugin.id == manifest.id)) continue;
        final blocks = item['blockedPermissions'];
        // 缺字段是旧索引；新字段损坏时不得恢复敏感权限。
        final valid = blocks is List && blocks.every((entry) => entry is String);
        MetaversePluginIconSet shellIcons = const MetaversePluginIconSet.empty();
        try {
          shellIcons = MetaversePluginIconSet.parse(item['shellIcons']);
        } on FormatException {
          shellIcons = const MetaversePluginIconSet.empty();
        }
        plugins.add(
          InstalledMetaversePlugin(
            manifest: manifest,
            source: source,
            publisherKey: item['publisherKey'] as String?,
            installationId: item['installationId'] as String?,
            shellIcons: shellIcons,
            codeRevision: item['codeRevision'] is String
                ? item['codeRevision'] as String
                : null,
            enabled: item['enabled'] == true,
            blockedPermissions: Set.unmodifiable({
              for (final p in MetaversePluginPermission.values)
                if (p.manageable && item.containsKey('blockedPermissions') &&
                    (!valid || blocks.contains(p.name))) p,
            }),
            suspendedReason: item['suspended'] is String
                ? item['suspended'] as String
                : null,
          ),
        );
      } on Object catch (error) {
        debugPrint('[Metaverse] 跳过不合法的已安装插件: $error');
      }
    }
    return plugins;
  }

  Future<void> saveIndex(List<InstalledMetaversePlugin> plugins) async {
    if (isolated) throw StateError('开发会话不能修改安装索引');
    final saved = await _preferences.setString(
      indexKey,
      jsonEncode([for (final plugin in plugins) plugin.toJson()]),
    );
    if (!saved) throw StateError('插件索引保存失败');
  }

  /// 展示偏好与安装身份分离，排序或隐藏不会重启插件、改权限。
  List<({String id, bool visible})> cardLayout([List<InstalledMetaversePlugin>? plugins]) => [
    for (final item in _cardPositions(plugins)) (id: item.id, visible: item.visible),
  ];

  List<({String id, bool visible, int order})> _cardPositions([List<InstalledMetaversePlugin>? plugins]) {
    final ids = (plugins ?? loadIndex()).map((p) => p.id).toSet();
    final result = <({String id, bool visible, int order})>[];
    try {
      final raw = jsonDecode(_preferences.getString(cardsKey) ?? '[]');
      if (raw is List && raw.length <= 32) {
        for (final item in raw) {
          if (item is Map && ids.remove(item['id'])) {
            final order = item['order'];
            result.add((id: item['id'] as String, visible: item['visible'] != false,
              order: order is int && order >= 0 && order <= 1024 ? order : result.length));
          }
        }
      }
    } catch (_) {}
    // 未安装的备份条目不进入卡片列表；保留绝对顺序，分批恢复时仍能比较。
    var nextOrder = result.fold(0, (next, item) => item.order >= next ? item.order + 1 : next);
    result.addAll([for (final id in ids) (id: id, visible: true, order: nextOrder++)]);
    final original = {for (final (index, item) in result.indexed) item.id: index};
    result.sort((a, b) {
      final order = a.order.compareTo(b.order);
      return order != 0 ? order : original[a.id]!.compareTo(original[b.id]!);
    });
    return result;
  }

  Future<void> saveCardLayout(List<({String id, bool visible})> layout) async {
    if (isolated) return;
    final ids = loadIndex().map((plugin) => plugin.id).toSet();
    if (!await _preferences.setString(cardsKey, jsonEncode([
      for (final item in layout) if (ids.remove(item.id)) {'id': item.id, 'visible': item.visible},
      for (final id in ids) {'id': id, 'visible': true},
    ]))) { throw StateError('插件卡片设置保存失败'); }
  }

  Future<void> restoreCardLayout(String id, Map? presentation) async {
    if (presentation == null || isolated) return;
    final positions = _cardPositions();
    if (!positions.any((item) => item.id == id)) return;
    positions.removeWhere((item) => item.id == id);
    positions.add((id: id, visible: presentation['visible'] as bool, order: presentation['order'] as int));
    if (!await _preferences.setString(cardsKey, jsonEncode([
      for (final item in positions) {
        'id': item.id,
        'visible': item.visible,
        'order': item.order,
      },
    ]))) { throw StateError('插件卡片设置保存失败'); }
  }

  Future<Directory> _directory(String id) async {
    // id 已由清单校验限制为 [a-z0-9._-]，这里再防一道目录穿越。
    if (id.length > 64 || !RegExp(r'^[a-z0-9]+([._-][a-z0-9]+)+$').hasMatch(id)) {
      throw ArgumentError.value(id, 'id');
    }
    return Directory(p.join((await _rootDirectory()).path, id));
  }

  static String revisionOf(
    MetaversePluginCode code, {
    MetaversePluginIconSet icons = const MetaversePluginIconSet.empty(),
  }) => sha256
      .convert(
        utf8.encode(
          jsonEncode({
            'ui': code.ui,
            'script': code.script,
            if (icons.isNotEmpty) 'icons': icons.toJson(),
          }),
        ),
      )
      .toString();

  Future<void> writeCode(
    String id,
    MetaversePluginCode code, {
    MetaversePluginIconSet icons = const MetaversePluginIconSet.empty(),
  }) => _operations.run(id, () async {
    final dir = await _directory(id);
    await dir.create(recursive: true);
    final revision = revisionOf(code, icons: icons);
    await _atomicWrite(
      File(p.join(dir.path, 'code-$revision.json')),
      jsonEncode({
        'ui': code.ui,
        'script': code.script,
        if (icons.isNotEmpty) 'icons': icons.toJson(),
      }),
    );
    _stagedCode[id] = revision;
  });

  Future<MetaversePluginCode> readCode(String id) async =>
      (await readCodeBundle(id)).code;

  Future<MetaversePluginCode> readCodeRevision(String id, String revision) async =>
      (await readCodeBundle(id, revision: revision)).code;

  /// 代码和图标来自同一份已校验的版本文件，旧安装仍可读取分开的代码文件。
  Future<MetaversePluginCodeBundle> readCodeBundle(String id, {String? revision}) async {
    final dir = await _directory(id);
    if (revision == null) {
      for (final installed in loadIndex()) {
        if (installed.id == id) {
          revision = installed.codeRevision;
          break;
        }
      }
      revision ??= _stagedCode[id];
    }
    if (revision == null) {
      return (
        code: (
          ui: await File(p.join(dir.path, 'ui.rfwtxt')).readAsString(),
          script: await File(p.join(dir.path, 'main.js')).readAsString(),
        ),
        icons: const MetaversePluginIconSet.empty(),
      );
    }
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(revision)) {
      throw const FormatException('插件代码版本无效');
    }
    final decoded =
        jsonDecode(
              await File(p.join(dir.path, 'code-$revision.json')).readAsString(),
            )
            as Map<String, dynamic>;
    final code = (
      ui: decoded['ui'] as String,
      script: decoded['script'] as String,
    );
    final icons = MetaversePluginIconSet.parse(decoded['icons']);
    if (revisionOf(code, icons: icons) != revision) {
      throw const FormatException('插件代码摘要不匹配');
    }
    return (code: code, icons: icons);
  }

  /// 事务在一个同步区间完成，前台与系统后台 isolate 不能覆盖彼此的键。
  Future<T> _dataTransaction<T>(String id, T Function(Database db) run) async {
    final directory = await _directory(id);
    await directory.create(recursive: true);
    final db = sqlite3.open(p.join(directory.path, 'data.sqlite'));
    try {
      db.execute('PRAGMA busy_timeout = 3000');
      db.execute('BEGIN IMMEDIATE');
      try {
        db.execute('CREATE TABLE IF NOT EXISTS data (id INTEGER PRIMARY KEY, value TEXT NOT NULL)');
        if (db.select('SELECT id FROM data WHERE id = 1').isEmpty) {
          final legacy = File(p.join(directory.path, 'storage.json'));
          final raw = legacy.existsSync() ? legacy.readAsStringSync() : '{}';
          if (jsonDecode(raw) is! Map<String, dynamic>) throw const FormatException('插件数据损坏');
          db.execute('INSERT INTO data VALUES (1, ?)', [raw]);
        }
        final result = run(db);
        db.execute('COMMIT');
        return result;
      } catch (_) { db.execute('ROLLBACK'); rethrow; }
    } finally { db.close(); }
  }

  Map<String, Object?> _readData(Database db) =>
      (jsonDecode(db.select('SELECT value FROM data WHERE id = 1').single['value'] as String) as Map).cast<String, Object?>();

  void _saveData(Database db, Map<String, Object?> data) {
    final encoded = jsonEncode(data);
    if (utf8.encode(encoded).length > maxStorageBytes) throw StateError('插件存储超出容量上限');
    db.execute('UPDATE data SET value = ? WHERE id = 1', [encoded]);
  }

  Future<Map<String, Object?>> readStorage(String id) => _dataTransaction(id, _readData);

  /// 比较和替换在同一写事务中完成，可协调页面和系统唤醒。
  Future<bool> compareAndSet(String id, String key, Object? expected, Object? next,
      {required void Function() checkActive}) => _operations.run(id, () => _dataTransaction(id, (db) {
    checkActive();
    final data = _readData(db);
    if (!const DeepCollectionEquality().equals(data[key], expected)) return false;
    if (next == null) { data.remove(key); } else { data[key] = next; }
    _saveData(db, data);
    return true;
  }));

  Future<void> writeStorage(String id, Map<String, Object?> data) =>
      _operations.run(id, () => _writeStorage(id, data));

  /// 隔离迁移结束后比较整个快照，避免另一个引擎或进程的写入被覆盖。
  Future<bool> commitStorageMigration(String id, Map<String, Object?> expected,
      Map<String, Object?> next, {required void Function() checkActive}) =>
      _operations.run(id, () => _dataTransaction(id, (db) {
        checkActive();
        if (!const DeepCollectionEquality().equals(_readData(db), expected)) return false;
        _saveData(db, next);
        return true;
      }));

  Future<Map<String, Object?>> updateStorage(String id, String key, Object? value, {bool Function()? isActive}) =>
      updateStorageEntries(id, {key: value}, isActive: isActive);

  Future<Map<String, Object?>> updateStorageEntries(String id, Map<String, Object?> entries, {bool Function()? isActive}) =>
      _operations.run(id, () => _dataTransaction(id, (db) {
        if (isActive != null && !isActive()) throw const PluginOperationCancelled();
        final data = _readData(db);
        for (final entry in entries.entries) {
          if (entry.value == null) { data.remove(entry.key); } else { data[entry.key] = entry.value; }
        }
        _saveData(db, data);
        return data;
      }));

  Future<void> importLegacyStorage(String id) => _operations.run(id, () async {
    final previous = await readStorage(id);
    final migrated = await exportLegacyPluginStorage(_secretStore, id, previous);
    if (!identical(previous, migrated)) await _writeStorage(id, migrated);
  });

  Future<void> _writeStorage(String id, Map<String, Object?> data) =>
      _dataTransaction(id, (db) => _saveData(db, data));

  Future<void> _atomicWrite(File file, String content) async {
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(content, flush: true);
    await temporary.rename(file.path);
  }

  Future<void> clearStorage(String id) => _operations.reset(id, () async {
    final file = File(p.join((await _directory(id)).path, 'storage.json'));
    if (await file.exists()) await file.delete();
    await _writeStorage(id, {});
  });

  Future<void> resetData(String id) => _operations.reset(id, () async {
    await imageCache?.clear(id);
    final file = File(p.join((await _directory(id)).path, 'storage.json'));
    if (await file.exists()) await file.delete();
    await _writeStorage(id, {});
    await _deleteToken(id);
    await clearLegacyPluginRecords(_secretStore, id);
  });

  Future<int> localBytes(String id) async {
    final directory = await _directory(id);
    var bytes = await imageCache?.size(id) ?? 0;
    if (!await directory.exists()) return bytes;
    await for (final entity in directory.list(recursive: true, followLinks: false)) {
      if (entity is File) bytes += await entity.length();
    }
    return bytes;
  }

  /// 删除插件的全部本地文件。
  Future<void> deleteFiles(String id) => _operations.reset(id, () async {
    await imageCache?.clear(id);
    final dir = await _directory(id);
    if (await dir.exists()) await dir.delete(recursive: true);
    _stagedCode.remove(id);
  });

  SecretKey _tokenKey(String id) =>
      SecretKey(namespace: _secretNamespace, name: '$id:token');

  Future<String?> readToken(String id) => _secretStore.read(_tokenKey(id));

  Future<void> writeToken(String id, String token) =>
      _operations.run(id, () => _secretStore.write(_tokenKey(id), token));

  SecretKey _sessionKey(String id) =>
      SecretKey(namespace: _secretNamespace, name: '$id:serviceSession');

  Future<void> clearLegacyRecords(String id) =>
      _operations.run(id, () =>
          clearLegacyPluginRecords(_secretStore, id));

  Future<void> deleteToken(String id) => _operations.reset(id, () => _deleteToken(id));

  Future<void> _deleteToken(String id) async {
    await Future.wait([
      _secretStore.delete(_tokenKey(id)),
      _secretStore.delete(_sessionKey(id)),
      _secretStore.deleteScope(SecretScope(namespace: 'metaverse_credentials:$id')),
    ]);
  }

  SecretKey _credentialKey(String id, String name) =>
      SecretKey(namespace: 'metaverse_credentials:$id', name: name);

  Future<MetaverseCredential?> readCredential(String id, String name) async {
    final encoded = await _secretStore.read(_credentialKey(id, name));
    if (encoded == null) return null;
    try {
      return MetaverseCredential.parse(jsonDecode(encoded));
    } on FormatException {
      return null;
    }
  }

  Future<void> writeCredential(
    String id,
    String name,
    MetaverseCredential credential, {
    required bool Function() isActive,
    required (int, int) revision,
  }) => _operations.run(id, () async {
    if (!isActive() || credentialRevision(id, name) != revision) {
      throw const PluginOperationCancelled();
    }
    await _secretStore.write(_credentialKey(id, name), jsonEncode(credential.toJson()));
  });

  Future<void> removeCredential(String id, String name) {
    final key = '$id/$name';
    _credentialGenerations[key] = (_credentialGenerations[key] ?? 0) + 1;
    return _operations.run(id, () => _secretStore.delete(_credentialKey(id, name)));
  }
}
