import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/connect_stats.dart';
import '../services/network/discourse_dio.dart';
import 'core_providers.dart';

typedef ConnectStatsFetcher =
    Future<ConnectStats?> Function(CancelToken cancelToken);

/// 创建 connect.linux.do 统计请求入口。
///
/// 每次请求使用独立 [DiscourseDio]，在 `try/finally` 中确保调用 `dio.close(force: false)`，
/// 防止底层适配器滞留在全局 `WebViewAdapterSettingsService.instance.effectiveNotifier` 监听列表中。
@visibleForTesting
ConnectStatsFetcher createConnectStatsFetcher({
  Dio Function()? dioFactory,
}) {
  final createDio = dioFactory ?? DiscourseDio.create;
  return (cancelToken) async {
    final dio = createDio();
    try {
      final response = await dio.get(
        'https://connect.linux.do/',
        cancelToken: cancelToken,
      );
      if (response.statusCode == 200 && response.data is String) {
        return ConnectStats.fromHtml(response.data as String);
      }
      return null;
    } finally {
      dio.close(force: false);
    }
  };
}

/// 拉取 connect.linux.do 统计数据的底层入口（测试可覆写）
final connectStatsFetcherProvider = Provider<ConnectStatsFetcher>((ref) {
  return createConnectStatsFetcher();
});

/// connect.linux.do 统计 Notifier
///
/// 仅监听当前用户的 username（避免冷启动 preloaded → /u/user.json 刷新导致
/// 重复并发请求 connect.linux.do 并双打 /session/sso_provider），内置单飞去重、
/// CancelToken 取消与本地缓存。
class ConnectStatsNotifier extends AsyncNotifier<ConnectStats?> {
  static const String _cacheKey = 'connect_stats_cache';
  static const String _cacheUserKey = 'connect_stats_cache_username';

  Future<ConnectStats?>? _inFlightFetch;
  CancelToken? _activeCancelToken;
  int _requestGeneration = 0;

  @override
  Future<ConnectStats?> build() async {
    final generation = _requestGeneration;
    ref.onDispose(() {
      _requestGeneration++;
      _inFlightFetch = null;
      _activeCancelToken?.cancel('disposed');
      _activeCancelToken = null;
    });

    final username = ref.watch(
      currentUserProvider.select((value) => value.value?.username),
    );
    if (username == null) return null;

    final prefs = await SharedPreferences.getInstance();
    if (!ref.mounted || generation != _requestGeneration) return null;

    final cachedUser = prefs.getString(_cacheUserKey);
    if (cachedUser != null && cachedUser != username) {
      await _clearCache(prefs);
      if (!ref.mounted || generation != _requestGeneration) return null;
    }

    ConnectStats? cachedStats;
    final cached = prefs.getString(_cacheKey);
    if (cached != null) {
      try {
        final json = jsonDecode(cached) as Map<String, dynamic>;
        cachedStats = ConnectStats.fromCacheJson(json);
        // 先展示本地缓存，再在后台静默更新最新统计
        state = AsyncValue.data(cachedStats);
      } catch (_) {
        // 缓存损坏，忽略
      }
    }

    try {
      final fresh = await _fetchConnectStats();
      if (!ref.mounted || generation != _requestGeneration) {
        return cachedStats;
      }
      if (fresh != null) {
        _saveCache(prefs, fresh, username);
        return fresh;
      }
      return cachedStats;
    } catch (_) {
      if (!ref.mounted || generation != _requestGeneration) {
        return cachedStats;
      }
      if (cachedStats != null) return cachedStats;
      rethrow;
    }
  }

  /// 显式刷新（个人页下拉刷新等）；若已有在途请求则复用，避免并发双打 SSO。
  Future<void> refresh() async {
    final generation = _requestGeneration;
    final previous = state.value;
    final username = ref.read(currentUserProvider).value?.username;
    if (username == null) return;

    try {
      final fresh = await _fetchConnectStats();
      if (!ref.mounted || generation != _requestGeneration) return;
      if (fresh != null) {
        final prefs = await SharedPreferences.getInstance();
        if (!ref.mounted || generation != _requestGeneration) return;
        _saveCache(prefs, fresh, username);
        state = AsyncValue.data(fresh);
      } else if (previous != null) {
        state = AsyncValue.data(previous);
      }
    } catch (e, st) {
      if (!ref.mounted || generation != _requestGeneration) return;
      if (previous != null) {
        state = AsyncValue<ConnectStats?>.error(e, st)
            // ignore: invalid_use_of_internal_member
            .copyWithPrevious(AsyncValue.data(previous));
      } else {
        state = AsyncValue.error(e, st);
      }
    }
  }

  Future<ConnectStats?> _fetchConnectStats() {
    if (_inFlightFetch != null) return _inFlightFetch!;

    final cancelToken = CancelToken();
    _activeCancelToken = cancelToken;
    final fetcher = ref.read(connectStatsFetcherProvider);

    late final Future<ConnectStats?> future;
    future = fetcher(cancelToken).whenComplete(() {
      if (identical(_inFlightFetch, future)) {
        _inFlightFetch = null;
      }
      if (identical(_activeCancelToken, cancelToken)) {
        _activeCancelToken = null;
      }
    });
    return _inFlightFetch = future;
  }

  void _saveCache(
    SharedPreferences prefs,
    ConnectStats stats,
    String username,
  ) {
    prefs.setString(_cacheKey, jsonEncode(stats.toCacheJson()));
    prefs.setString(_cacheUserKey, username);
  }

  Future<void> clearCache() async {
    _requestGeneration++;
    _inFlightFetch = null;
    _activeCancelToken?.cancel('clearCache');
    _activeCancelToken = null;
    final prefs = await SharedPreferences.getInstance();
    await _clearCache(prefs);
  }

  Future<void> _clearCache(SharedPreferences prefs) async {
    await prefs.remove(_cacheKey);
    await prefs.remove(_cacheUserKey);
  }
}

/// connect.linux.do 统计 Provider
final connectStatsProvider =
    AsyncNotifierProvider<ConnectStatsNotifier, ConnectStats?>(
      ConnectStatsNotifier.new,
    );
