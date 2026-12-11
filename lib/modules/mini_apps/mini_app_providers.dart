import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../constants.dart';
import '../../providers/core_providers.dart';
import '../../providers/theme_provider.dart';
import 'mini_app.dart';
import 'mini_app_service.dart';
import 'mini_app_window_bridge.dart';

const Duration _miniAppDetailsCacheTtl = Duration(minutes: 5);
const int _miniAppDetailsRetainCap = 64;
const int _miniAppMetadataCacheCap = 128;

final miniAppServiceProvider = Provider((ref) => MiniAppService());

/// 公开元数据 LRU 缓存（按账号隔离，不含运行时配置/令牌）。
/// 用于在详情接口返回前提供首帧预览（SWR），来源包括广场列表、最近使用和历史详情。
class MiniAppMetadataCache {
  final _entries = <String, MiniApp>{};

  MiniApp? lookup(String id) {
    final value = _entries.remove(id);
    if (value != null) _entries[id] = value;
    return value;
  }

  void remember(MiniApp app) {
    _entries.remove(app.id);
    _entries[app.id] = app;
    while (_entries.length > _miniAppMetadataCacheCap) {
      _entries.remove(_entries.keys.first);
    }
  }

  void rememberAll(Iterable<MiniApp> apps) {
    for (final app in apps) {
      remember(app);
    }
  }
}

final miniAppMetadataCacheProvider = Provider<MiniAppMetadataCache>((ref) {
  ref.watch(authStateProvider);
  ref.watch(currentUserProvider.select((v) => v.value?.id));
  return MiniAppMetadataCache();
});

class _MiniAppDetailsRetainer {
  final _closers = <String, VoidCallback>{};

  bool contains(String id) => _closers.containsKey(id);

  void retain(String id, VoidCallback close) {
    final existing = _closers.remove(id);
    if (existing != null && !identical(existing, close)) {
      existing();
    }
    _closers[id] = close;
    while (_closers.length > _miniAppDetailsRetainCap) {
      final oldestKey = _closers.keys.first;
      _closers.remove(oldestKey)?.call();
    }
  }

  void release(String id, VoidCallback close) {
    if (identical(_closers[id], close)) {
      _closers.remove(id);
    }
  }

  void dispose() {
    final closers = _closers.values.toList();
    _closers.clear();
    for (final close in closers) {
      close();
    }
  }
}

final _miniAppDetailsRetainerProvider = Provider<_MiniAppDetailsRetainer>((
  ref,
) {
  ref.watch(authStateProvider);
  ref.watch(currentUserProvider.select((v) => v.value?.id));
  final retainer = _MiniAppDetailsRetainer();
  ref.onDispose(retainer.dispose);
  return retainer;
});

final miniAppDetailsProvider = FutureProvider.autoDispose
    .family<MiniAppDetails, String>((ref, id) async {
      ref.watch(authStateProvider);
      ref.watch(currentUserProvider.select((v) => v.value?.id));
      final service = ref.watch(miniAppServiceProvider);
      final retainer = ref.watch(_miniAppDetailsRetainerProvider);
      final metadataCache = ref.watch(miniAppMetadataCacheProvider);

      final link = ref.keepAlive();
      Timer? expiryTimer;
      var settled = false;
      var succeeded = false;
      var cancelled = false;
      var disposed = false;

      void closeLink() {
        expiryTimer?.cancel();
        expiryTimer = null;
        retainer.release(id, closeLink);
        link.close();
      }

      void scheduleExpiry() {
        if (disposed) return;
        expiryTimer?.cancel();
        expiryTimer = Timer(_miniAppDetailsCacheTtl, closeLink);
      }

      final sub = MiniAppWindowBridge.updates.stream
          .where((value) => value == id)
          .listen((_) => ref.invalidateSelf());

      ref.onCancel(() {
        cancelled = true;
        if (!settled) return;
        if (!succeeded) {
          closeLink();
        } else {
          scheduleExpiry();
        }
      });
      ref.onResume(() {
        cancelled = false;
        expiryTimer?.cancel();
        expiryTimer = null;
      });
      ref.onDispose(() {
        disposed = true;
        sub.cancel();
        expiryTimer?.cancel();
        expiryTimer = null;
        retainer.release(id, closeLink);
      });

      try {
        final details = await service.details(id);
        if (disposed) return details;
        settled = true;
        succeeded = true;
        retainer.retain(id, closeLink);
        metadataCache.remember(details.app);
        if (cancelled) {
          scheduleExpiry();
        }
        return details;
      } catch (_) {
        settled = true;
        if (!disposed) {
          closeLink();
        }
        rethrow;
      }
    });

/// 后台受控预取贴内小程序详情，减少用户滚到卡片时的加载等待。
class MiniAppDetailsPrefetcher {
  MiniAppDetailsPrefetcher._(this._ref, this._retainer);

  static const int _maxConcurrent = 2;
  static const int _maxQueued = 8;

  final Ref _ref;
  final _MiniAppDetailsRetainer _retainer;
  final _queue = Queue<String>();
  final _pending = <String>{};
  int _active = 0;
  bool _disposed = false;

  void prefetch(Iterable<String> appIds) {
    if (_disposed) return;
    for (final id in appIds) {
      if (_queue.length >= _maxQueued) break;
      if (_pending.contains(id) || _retainer.contains(id)) continue;
      _pending.add(id);
      _queue.add(id);
    }
    _pump();
  }

  void _pump() {
    while (!_disposed && _active < _maxConcurrent && _queue.isNotEmpty) {
      final id = _queue.removeFirst();
      if (_retainer.contains(id)) {
        _pending.remove(id);
        continue;
      }
      _active++;
      unawaited(_run(id));
    }
  }

  Future<void> _run(String id) async {
    try {
      await _ref.read(miniAppDetailsProvider(id).future);
    } catch (_) {
      // 预取失败静默忽略；卡片真正挂载时会重新发起请求并展示错误态。
    } finally {
      _pending.remove(id);
      _active--;
      _pump();
    }
  }

  void dispose() {
    _disposed = true;
    _queue.clear();
    _pending.clear();
  }
}

final miniAppDetailsPrefetcherProvider = Provider<MiniAppDetailsPrefetcher>((
  ref,
) {
  ref.watch(authStateProvider);
  ref.watch(currentUserProvider.select((v) => v.value?.id));
  final retainer = ref.watch(_miniAppDetailsRetainerProvider);
  final prefetcher = MiniAppDetailsPrefetcher._(ref, retainer);
  ref.onDispose(prefetcher.dispose);
  return prefetcher;
});

final miniAppRecentsProvider = Provider.autoDispose<MiniAppRecents>((ref) {
  final userId = ref.watch(currentUserProvider.select((v) => v.value?.id));
  final metadataCache = ref.watch(miniAppMetadataCacheProvider);
  final store = MiniAppRecents(
    ref.watch(sharedPreferencesProvider),
    '${AppConstants.baseUrl}|${userId ?? 'guest'}',
    metadataCache.remember,
  );
  metadataCache.rememberAll(store.apps);
  ref.onDispose(store.dispose);
  return store;
});

/// 同步查找小程序公开元数据预览（SWR），优先读内存缓存，未命中时兜底读最近使用。
MiniApp? lookupMiniAppPreview(WidgetRef ref, String id) {
  final cached = ref.read(miniAppMetadataCacheProvider).lookup(id);
  if (cached != null) return cached;
  try {
    for (final app in ref.read(miniAppRecentsProvider).apps) {
      if (app.id == id) return app;
    }
  } on UnimplementedError {
    // 独立单测未注入 sharedPreferencesProvider 时直接跳过本地最近记录。
  }
  return null;
}

class MiniAppRecents extends ChangeNotifier {
  MiniAppRecents(this._prefs, String account, [this._onRemember])
    : _key = 'mini_app_recents_$account' {
    try {
      final json = jsonDecode(_prefs.getString(_key) ?? '[]') as List;
      apps = json
          .take(12)
          .map((e) => MiniApp.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      apps = [];
    }
  }
  final SharedPreferences _prefs;
  final String _key;
  final void Function(MiniApp)? _onRemember;
  List<MiniApp> apps = [];
  void record(MiniApp app) {
    apps = [app, ...apps.where((e) => e.id != app.id)].take(12).toList();
    _prefs.setString(_key, jsonEncode(apps.map((e) => e.toJson()).toList()));
    _onRemember?.call(app);
    notifyListeners();
  }
}
