import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/search_result.dart';
import 'core_providers.dart';
import 'theme_provider.dart';

/// 搜索结果 Provider
/// 使用 autoDispose 在页面销毁时自动清理
/// family 参数为搜索关键词
final searchResultProvider = FutureProvider.autoDispose
    .family<SearchResult?, String>((ref, query) async {
  if (query.trim().isEmpty) return null;
  final service = ref.read(discourseServiceProvider);
  return service.search(query: query);
});

/// 最近搜索记录状态
@immutable
class RecentSearchesState {
  final List<String> items;

  /// 是否已命中本账号本地缓存或完成过至少一次拉取。
  final bool hasLoaded;

  /// 是否正在后台拉取服务端记录。
  final bool isLoading;

  /// 是否正在提交清空请求。
  final bool isClearing;

  const RecentSearchesState({
    this.items = const [],
    this.hasLoaded = false,
    this.isLoading = false,
    this.isClearing = false,
  });

  /// 首次无缓存冷加载中（尚未完成首轮同步且无缓存可展示；超过阈值才展示轻量骨架）。
  bool get isInitialLoading => !hasLoaded && items.isEmpty;

  RecentSearchesState copyWith({
    List<String>? items,
    bool? hasLoaded,
    bool? isLoading,
    bool? isClearing,
  }) {
    return RecentSearchesState(
      items: items ?? this.items,
      hasLoaded: hasLoaded ?? this.hasLoaded,
      isLoading: isLoading ?? this.isLoading,
      isClearing: isClearing ?? this.isClearing,
    );
  }
}

/// 最近搜索记录 Notifier：按账号隔离缓存 + 静默刷新（stale-while-revalidate）。
class RecentSearchesNotifier extends Notifier<RecentSearchesState> {
  static const String _cacheKey = 'recent_searches_cache';
  static const String _cacheUserKey = 'recent_searches_cache_username';
  static const int _maxCachedItems = 10;

  String? _activeUsername;
  int _requestGeneration = 0;
  Future<void>? _inFlightRefresh;
  Future<void> _persistChain = Future<void>.value();
  Completer<bool>? _pendingClear;

  void _resolveClear(bool confirm) {
    final pending = _pendingClear;
    _pendingClear = null;
    pending?.complete(confirm);
  }

  void undoClear() => _resolveClear(false);

  @override
  RecentSearchesState build() {
    ref.onDispose(undoClear);
    final username = ref.watch(
      currentUserProvider.select((value) => value.value?.username),
    );
    _activeUsername = username;
    _requestGeneration++;
    _inFlightRefresh = null;

    if (username == null) {
      return const RecentSearchesState(hasLoaded: true);
    }

    final prefs = ref.read(sharedPreferencesProvider);
    final cachedUser = prefs.getString(_cacheUserKey);
    if (cachedUser == username && prefs.containsKey(_cacheKey)) {
      final cached = prefs.getStringList(_cacheKey) ?? const <String>[];
      return RecentSearchesState(
        items: List<String>.unmodifiable(cached),
        hasLoaded: true,
      );
    }

    // 账号变化时立即清掉上一账号残留的本地历史，避免跨号串显。
    if (cachedUser != null && cachedUser != username) {
      _scheduleRemoveLocalCache(prefs, _requestGeneration);
    }
    return const RecentSearchesState();
  }

  /// 静默刷新最近搜索记录；已有缓存时保留原列表无感更新，网络失败不清空缓存。
  Future<void> refresh() {
    final username = _activeUsername;
    if (username == null || state.isClearing) return Future.value();
    final existing = _inFlightRefresh;
    if (existing != null) return existing;

    final generation = _requestGeneration;
    state = state.copyWith(isLoading: true);

    final future = () async {
      try {
        final service = ref.read(discourseServiceProvider);
        final searches = await service.getRecentSearches(throwOnError: true);
        if (!ref.mounted ||
            generation != _requestGeneration ||
            _activeUsername != username) {
          return;
        }
        final nextItems = List<String>.unmodifiable(searches);
        final prefs = ref.read(sharedPreferencesProvider);
        _scheduleSaveLocalCache(prefs, username, nextItems, generation);
        state = state.copyWith(
          items: listEquals(state.items, nextItems) ? state.items : nextItems,
          hasLoaded: true,
          isLoading: false,
        );
      } catch (_) {
        if (!ref.mounted ||
            generation != _requestGeneration ||
            _activeUsername != username) {
          return;
        }
        state = state.copyWith(hasLoaded: true, isLoading: false);
      } finally {
        if (generation == _requestGeneration) {
          _inFlightRefresh = null;
        }
      }
    }();

    _inFlightRefresh = future;
    return future;
  }

  /// 乐观记录新提交的搜索词，回到空态时即可看到最新历史。
  void recordSearch(String query) {
    final username = _activeUsername;
    final trimmed = query.trim();
    if (username == null || trimmed.isEmpty) return;
    _resolveClear(true);

    _requestGeneration++;
    final generation = _requestGeneration;
    _inFlightRefresh = null;
    final next = <String>[
      trimmed,
      for (final item in state.items)
        if (item != trimmed) item,
    ];
    final capped = List<String>.unmodifiable(
      next.length > _maxCachedItems ? next.sublist(0, _maxCachedItems) : next,
    );
    state = state.copyWith(
      items: capped,
      hasLoaded: true,
      isLoading: false,
      isClearing: false,
    );
    final prefs = ref.read(sharedPreferencesProvider);
    _scheduleSaveLocalCache(prefs, username, capped, generation);
  }

  /// 撤销期间只隐藏旧记录，确认后再更新服务端的历史起点。
  Future<void> clear({Duration undoWindow = Duration.zero}) async {
    final username = _activeUsername;
    if (username == null || state.isClearing) return;

    final previousItems = state.items;
    _requestGeneration++;
    _inFlightRefresh = null;
    final generation = _requestGeneration;

    state = state.copyWith(
      items: const <String>[],
      hasLoaded: true,
      isLoading: false,
      isClearing: true,
    );

    try {
      if (undoWindow > Duration.zero) {
        final pending = _pendingClear = Completer<bool>();
        final timer = Timer(undoWindow, () => _resolveClear(true));
        final confirm = await pending.future;
        timer.cancel();
        if (!ref.mounted || _activeUsername != username) return;
        if (!confirm) {
          if (generation == _requestGeneration) {
            state = state.copyWith(items: previousItems, isClearing: false);
          }
          return;
        }
      }
      final service = ref.read(discourseServiceProvider);
      await service.clearRecentSearches();
      if (!ref.mounted ||
          generation != _requestGeneration ||
          _activeUsername != username) {
        return;
      }
      final prefs = ref.read(sharedPreferencesProvider);
      _scheduleSaveLocalCache(prefs, username, const <String>[], generation);
      state = state.copyWith(isClearing: false);
    } catch (_) {
      if (ref.mounted &&
          generation == _requestGeneration &&
          _activeUsername == username) {
        state = state.copyWith(
          items: previousItems,
          isClearing: false,
        );
      }
      rethrow;
    }
  }

  /// 登出时清理内存状态与本地缓存。
  void clearCache() {
    undoClear();
    _requestGeneration++;
    final generation = _requestGeneration;
    _inFlightRefresh = null;
    _activeUsername = null;
    final prefs = ref.read(sharedPreferencesProvider);
    _scheduleRemoveLocalCache(prefs, generation);
    state = const RecentSearchesState(hasLoaded: true);
  }

  void _enqueuePersist(Future<void> Function() task) {
    _persistChain = _persistChain.then((_) => task()).catchError((_) {});
  }

  void _scheduleSaveLocalCache(
    SharedPreferences prefs,
    String username,
    List<String> items,
    int generation,
  ) {
    _enqueuePersist(() async {
      if (generation != _requestGeneration) return;
      await prefs.setString(_cacheUserKey, username);
      if (generation != _requestGeneration) return;
      await prefs.setStringList(_cacheKey, items);
    });
  }

  void _scheduleRemoveLocalCache(SharedPreferences prefs, int generation) {
    _enqueuePersist(() async {
      if (generation != _requestGeneration) return;
      await prefs.remove(_cacheKey);
      await prefs.remove(_cacheUserKey);
    });
  }
}

/// 最近搜索记录 Provider
final recentSearchesProvider =
    NotifierProvider<RecentSearchesNotifier, RecentSearchesState>(
      RecentSearchesNotifier.new,
    );
