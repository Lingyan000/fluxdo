import 'dart:convert';

import 'package:hive_ce/hive.dart';

import '../models/cloud_bookmark.dart';
import 'app_database.dart';

typedef CloudBookmarkBoxFactory =
    Future<Box<Map>> Function(String accountId, String backendCode);

/// 本地收藏持久化 DAO：按账号维度隔离存储（纯本地 Hive，开箱即用）。
class CloudBookmarkMirrorDao {
  CloudBookmarkMirrorDao({CloudBookmarkBoxFactory? boxFactory})
    : _boxFactory = boxFactory ?? AppDatabase.cloudBookmarkBox;

  final CloudBookmarkBoxFactory _boxFactory;

  static const String _kPayload = 'payload';

  /// 读取全部未删除收藏。
  Future<List<CloudBookmarkItem>> readAll(
    String accountId, [
    CloudBookmarkBackendType backendType = CloudBookmarkBackendType.local,
  ]) async {
    final all = await readAllIncludingDeleted(accountId, backendType);
    return List.unmodifiable(all.where((item) => !item.isDeleted));
  }

  /// 读取全部收藏（包含软删除墓碑，供 WebDAV 双向同步合并使用）。
  Future<List<CloudBookmarkItem>> readAllIncludingDeleted(
    String accountId, [
    CloudBookmarkBackendType backendType = CloudBookmarkBackendType.local,
  ]) async {
    final box = await _boxFactory(accountId, backendType.code);
    final items = <CloudBookmarkItem>[];
    for (final key in box.keys) {
      final raw = box.get(key);
      if (raw == null) continue;
      final payloadStr = raw[_kPayload] as String?;
      if (payloadStr == null || payloadStr.isEmpty) continue;
      try {
        final decoded = jsonDecode(payloadStr) as Map<String, dynamic>;
        items.add(CloudBookmarkItem.fromCacheJson(decoded));
      } catch (_) {
        // 单条损坏跳过，不拖垮整个收藏表
      }
    }
    items.sort((a, b) => b.bookmarkedAt.compareTo(a.bookmarkedAt));
    return List.unmodifiable(items);
  }

  Future<void> replaceAll(
    String accountId,
    CloudBookmarkBackendType backendType,
    List<CloudBookmarkItem> items,
  ) async {
    final box = await _boxFactory(accountId, backendType.code);
    await box.clear();
    if (items.isEmpty) return;
    final batch = <String, Map<String, dynamic>>{};
    for (final item in items) {
      batch[item.storageKey] = {_kPayload: jsonEncode(item.toCacheJson())};
    }
    await box.putAll(batch);
  }

  Future<void> upsertAll(
    String accountId,
    CloudBookmarkBackendType backendType,
    List<CloudBookmarkItem> items,
  ) async {
    if (items.isEmpty) return;
    final box = await _boxFactory(accountId, backendType.code);
    final batch = <String, Map<String, dynamic>>{};
    for (final item in items) {
      batch[item.storageKey] = {_kPayload: jsonEncode(item.toCacheJson())};
    }
    await box.putAll(batch);
  }

  Future<void> upsertOne(
    String accountId,
    CloudBookmarkBackendType backendType,
    CloudBookmarkItem item,
  ) async {
    final box = await _boxFactory(accountId, backendType.code);
    await box.put(item.storageKey, {_kPayload: jsonEncode(item.toCacheJson())});
  }

  Future<void> deleteByRemoteIds(
    String accountId,
    CloudBookmarkBackendType backendType,
    Iterable<String> keys,
  ) async {
    final ids = keys.where((id) => id.isNotEmpty).toList();
    if (ids.isEmpty) return;
    final box = await _boxFactory(accountId, backendType.code);
    await box.deleteAll(ids);
  }

  Future<void> clearAccount(
    String accountId, [
    CloudBookmarkBackendType backendType = CloudBookmarkBackendType.local,
  ]) async {
    final box = await _boxFactory(accountId, backendType.code);
    await box.clear();
  }
}
