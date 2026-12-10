import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:hive_ce/hive.dart';

import '../models/cloud_bookmark.dart';
import 'app_database.dart';

typedef CloudBookmarkBoxFactory =
    Future<Box<Map>> Function(String accountId, String backendCode);

/// 本地收藏持久化 DAO：按账号维度隔离存储（纯本地 Hive，开箱即用）。
class CloudBookmarkMirrorDao {
  CloudBookmarkMirrorDao({CloudBookmarkBoxFactory? boxFactory})
    : _customBoxFactory = boxFactory;

  final CloudBookmarkBoxFactory? _customBoxFactory;

  /// 测试钩子：在 `replaceAll` 执行 `box.clear()` 之后、`box.putAll()` 之前触发，
  /// 用于验证切号/登出并发关箱时原子区间保护不被打断。
  @visibleForTesting
  Future<void> Function()? debugBeforeReplaceAllPutAll;

  static const String _kPayload = 'payload';

  Future<T> _withBox<T>(
    String accountId,
    CloudBookmarkBackendType backendType,
    Future<T> Function(Box<Map> box) action,
  ) async {
    final customFactory = _customBoxFactory;
    if (customFactory != null) {
      final box = await customFactory(accountId, backendType.code);
      return action(box);
    }
    return AppDatabase.runWithCloudBookmarkBox(
      accountId,
      backendType.code,
      action,
    );
  }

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
  ]) {
    return _withBox(accountId, backendType, (box) async {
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
    });
  }

  Future<void> replaceAll(
    String accountId,
    CloudBookmarkBackendType backendType,
    List<CloudBookmarkItem> items,
  ) {
    // 先在 clear 之前完成全部序列化，避免中途序列化异常把主库清空。
    final batch = <String, Map<String, dynamic>>{
      for (final item in items)
        item.storageKey: {_kPayload: jsonEncode(item.toCacheJson())},
    };
    return _withBox(accountId, backendType, (box) async {
      await box.clear();
      if (debugBeforeReplaceAllPutAll != null) {
        await debugBeforeReplaceAllPutAll!();
      }
      if (batch.isEmpty) return;
      await box.putAll(batch);
    });
  }

  Future<void> upsertAll(
    String accountId,
    CloudBookmarkBackendType backendType,
    List<CloudBookmarkItem> items,
  ) async {
    if (items.isEmpty) return;
    final batch = <String, Map<String, dynamic>>{
      for (final item in items)
        item.storageKey: {_kPayload: jsonEncode(item.toCacheJson())},
    };
    await _withBox(accountId, backendType, (box) => box.putAll(batch));
  }

  Future<void> upsertOne(
    String accountId,
    CloudBookmarkBackendType backendType,
    CloudBookmarkItem item,
  ) {
    final payload = {_kPayload: jsonEncode(item.toCacheJson())};
    return _withBox(
      accountId,
      backendType,
      (box) => box.put(item.storageKey, payload),
    );
  }

  Future<void> deleteByRemoteIds(
    String accountId,
    CloudBookmarkBackendType backendType,
    Iterable<String> keys,
  ) async {
    final ids = keys.where((id) => id.isNotEmpty).toList();
    if (ids.isEmpty) return;
    await _withBox(accountId, backendType, (box) => box.deleteAll(ids));
  }

  Future<void> clearAccount(
    String accountId, [
    CloudBookmarkBackendType backendType = CloudBookmarkBackendType.local,
  ]) {
    return _withBox(accountId, backendType, (box) => box.clear());
  }
}
