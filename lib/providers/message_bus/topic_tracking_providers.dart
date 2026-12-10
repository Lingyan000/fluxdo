import 'dart:async';
import 'dart:collection' show LinkedHashMap, LinkedHashSet, MapBase;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../models/topic.dart';
import '../../services/message_bus_service.dart';
import '../../services/preloaded_data_service.dart';
import '../../services/background/ios_background_fetch.dart';
import '../discourse_providers.dart';
import 'message_bus_service_provider.dart';
import 'topic_list_events.dart';

/// 话题追踪状态元数据 Provider（MessageBus 频道初始 message ID）
final topicTrackingStateMetaProvider = FutureProvider<Map<String, dynamic>?>((ref) async {
  final service = ref.watch(discourseServiceProvider);
  return service.getPreloadedTopicTrackingMeta();
});

// ─── 话题追踪状态（对齐 Discourse 网页版 topic-tracking-state.js）───

/// 单个话题的追踪状态
class TrackedTopicState {
  final int topicId;
  final int? lastReadPostNumber;  // null = 未读过（NEW）
  final int highestPostNumber;
  final int? categoryId;
  final int notificationLevel;  // 0=MUTED, 1=REGULAR, 2=TRACKING, 3=WATCHING
  final bool createdInNewPeriod;
  final bool isSeen;

  /// 话题是否已被软删除（对齐网页版 /delete /recover 频道维护的 deleted 标记）
  ///
  /// 软删除的话题不计入 new/unread 计数，但状态保留：/recover 会把它翻回来，
  /// 此时无需重新拉取即可恢复原有已读游标。
  final bool deleted;

  const TrackedTopicState({
    required this.topicId,
    this.lastReadPostNumber,
    required this.highestPostNumber,
    this.categoryId,
    this.notificationLevel = 1,
    this.createdInNewPeriod = false,
    this.isSeen = false,
    this.deleted = false,
  });

  TrackedTopicState copyWith({
    int? lastReadPostNumber,
    bool clearLastRead = false,
    int? highestPostNumber,
    int? categoryId,
    int? notificationLevel,
    bool? createdInNewPeriod,
    bool? isSeen,
    bool? deleted,
  }) {
    return TrackedTopicState(
      topicId: topicId,
      lastReadPostNumber: clearLastRead ? null : (lastReadPostNumber ?? this.lastReadPostNumber),
      highestPostNumber: highestPostNumber ?? this.highestPostNumber,
      categoryId: categoryId ?? this.categoryId,
      notificationLevel: notificationLevel ?? this.notificationLevel,
      createdInNewPeriod: createdInNewPeriod ?? this.createdInNewPeriod,
      isSeen: isSeen ?? this.isSeen,
      deleted: deleted ?? this.deleted,
    );
  }

  /// 从预加载数据的 JSON 构建
  ///
  /// 注意：Discourse 预加载数据中没有 created_in_new_period 字段，
  /// 该值在网页版由客户端根据 created_at 计算。
  /// 但服务端 SQL 已过滤：last_read_post_number 为 null 的话题
  /// 一定是在用户 treat_as_new_topic_start_date 之后创建的，
  /// 所以此处当 last_read_post_number 为 null 时默认 createdInNewPeriod=true。
  factory TrackedTopicState.fromJson(Map<String, dynamic> json) {
    final lastRead = json['last_read_post_number'] as int?;
    return TrackedTopicState(
      topicId: json['topic_id'] as int,
      lastReadPostNumber: lastRead,
      highestPostNumber: (json['highest_post_number'] as int?) ?? 1,
      categoryId: json['category_id'] as int?,
      notificationLevel: (json['notification_level'] as int?) ?? 1,
      // 服务端已按 new_since 过滤，未读过的话题一定在新话题期限内
      createdInNewPeriod: json['created_in_new_period'] as bool? ?? (lastRead == null),
      isSeen: json['is_seen'] as bool? ?? false,
    );
  }
}

/// 指定分类（null 表示全部）的新话题与未读话题计数快照。
typedef TopicTrackingCounts = ({int newCount, int unreadCount});

/// 话题追踪状态的单次增量变更批次。
///
/// 每次 [TopicTrackingStateNotifier] 状态发生真实变更时递增 [version] 并发布：
/// - [fullSync] 为 true 表示全量重置/异步预加载合并，列表侧需执行一次全量对账；
/// - [fullSync] 为 false 时，仅 [changedTopicIds] 中的话题发生了状态变化，
///   列表侧通过 O(1) 索引定位增量更新，避免每条全站消息触发所有常驻列表线性扫描。
@immutable
class TopicTrackingDelta {
  const TopicTrackingDelta({
    required this.version,
    this.changedTopicIds = const <int>{},
    this.changedCategoryIds = const <int>{},
    this.hasUnknownCategory = false,
    this.changedStates = const <int, TrackedTopicState>{},
    this.fullSync = false,
  });

  final int version;
  final Set<int> changedTopicIds;
  final Set<int> changedCategoryIds;

  /// 本批次中是否包含无分类 ID 的变更话题（用于列表侧保守跳过分类预过滤）。
  final bool hasUnknownCategory;

  /// 本批次发生变更后的最新话题状态，确保即使冷条目刚被容量上限收缩，
  /// 下游列表仍可拿到完整终态（如刚完成的已读/忽略游标）。
  final Map<int, TrackedTopicState> changedStates;
  final bool fullSync;
}

/// 话题追踪增量变更批次 Provider（由 [topicTrackingStateProvider] 派生）。
///
/// 账号切换 / `invalidate(topicTrackingStateProvider)` 重建时随状态重置同步归 `null`，
/// 避免在 `build()` 期跨 provider 写状态，同时彻底杜绝旧账号最后一次 `changedStates` 残留。
final topicTrackingDeltaProvider = Provider<TopicTrackingDelta?>((ref) {
  ref.watch(topicTrackingStateProvider);
  return ref.read(topicTrackingStateProvider.notifier).latestDelta;
});

class _MutedCategorySetCache {
  bool _initialized = false;
  Object? _mutedRef;
  List<int?>? _mutedSnapshot;
  Object? _indirectRef;
  List<int?>? _indirectSnapshot;
  Set<int> _cached = const <int>{};
  int buildCount = 0;

  static bool _matchesRawIntList(
    Object? raw,
    Object? cachedRef,
    List<int?>? snapshot,
  ) {
    if (!identical(raw, cachedRef)) return false;
    if (raw is! List) return snapshot == null;
    if (snapshot == null || raw.length != snapshot.length) return false;
    for (var i = 0; i < raw.length; i++) {
      final item = raw[i];
      if ((item is int ? item : null) != snapshot[i]) return false;
    }
    return true;
  }

  static List<int?>? _captureIntList(Object? raw) {
    if (raw is! List) return null;
    return List<int?>.generate(
      raw.length,
      (i) => raw[i] is int ? raw[i] as int : null,
      growable: false,
    );
  }

  Set<int> resolve(Map<String, dynamic>? user) {
    final rawMuted = user?['muted_category_ids'];
    final rawIndirect = user?['indirectly_muted_category_ids'];
    if (_initialized &&
        _matchesRawIntList(rawMuted, _mutedRef, _mutedSnapshot) &&
        _matchesRawIntList(rawIndirect, _indirectRef, _indirectSnapshot)) {
      return _cached;
    }
    _initialized = true;
    _mutedRef = rawMuted;
    _mutedSnapshot = _captureIntList(rawMuted);
    _indirectRef = rawIndirect;
    _indirectSnapshot = _captureIntList(rawIndirect);
    assert(() {
      buildCount++;
      return true;
    }());

    final next = <int>{};
    if (rawMuted is List) {
      for (final item in rawMuted) {
        if (item is int) next.add(item);
      }
    }
    if (rawIndirect is List) {
      for (final item in rawIndirect) {
        if (item is int) next.add(item);
      }
    }
    _cached = next.isEmpty ? const <int>{} : Set<int>.unmodifiable(next);
    return _cached;
  }

  void reset({bool clearBuildCount = false}) {
    _initialized = false;
    _mutedRef = null;
    _mutedSnapshot = null;
    _indirectRef = null;
    _indirectSnapshot = null;
    _cached = const <int>{};
    if (clearBuildCount) {
      buildCount = 0;
    }
  }
}

class _MutedTagSetCache {
  bool _initialized = false;
  Object? _tagsRef;
  List<int?>? _tagIdSnapshot;
  Set<int> _cached = const <int>{};
  int buildCount = 0;

  bool _matchesRawTags(Object? rawTags) {
    if (!identical(rawTags, _tagsRef)) return false;
    if (rawTags is! List) return _tagIdSnapshot == null;
    final snapshot = _tagIdSnapshot;
    if (snapshot == null || rawTags.length != snapshot.length) return false;
    for (var i = 0; i < rawTags.length; i++) {
      if (TopicTrackingStateNotifier._extractTagId(rawTags[i]) != snapshot[i]) {
        return false;
      }
    }
    return true;
  }

  Set<int> resolve(Map<String, dynamic>? user) {
    final rawTags = user?['muted_tags'];
    if (_initialized && _matchesRawTags(rawTags)) {
      return _cached;
    }
    _initialized = true;
    _tagsRef = rawTags;
    _tagIdSnapshot = rawTags is List
        ? List<int?>.generate(
            rawTags.length,
            (i) => TopicTrackingStateNotifier._extractTagId(rawTags[i]),
            growable: false,
          )
        : null;
    assert(() {
      buildCount++;
      return true;
    }());

    final next = TopicTrackingStateNotifier._tagIds(rawTags);
    _cached = next.isEmpty ? const <int>{} : Set<int>.unmodifiable(next);
    return _cached;
  }

  void reset() {
    _initialized = false;
    _tagsRef = null;
    _tagIdSnapshot = null;
    _cached = const <int>{};
    buildCount = 0;
  }
}

/// 不可变增量快照：由不可变基线 `_base` 与有界增量补丁 `_patch` 叠加构成。
///
/// 每次发布 `state` 均为彼此独立的不可变快照，不受后续写入或访问顺序变化影响，
/// 同时把常规单条消息的发布复杂度从 O(N) 整表拷贝降为 O(patchSize)。
class _TrackedStateSnapshot extends MapBase<int, TrackedTopicState> {
  _TrackedStateSnapshot(this._base, this._patch, this._length);

  final Map<int, TrackedTopicState> _base;
  final Map<int, TrackedTopicState?> _patch;
  final int _length;

  @override
  int get length => _length;

  @override
  bool get isEmpty => _length == 0;

  @override
  bool get isNotEmpty => _length != 0;

  @override
  TrackedTopicState? operator [](Object? key) {
    if (key is! int) return null;
    if (_patch.containsKey(key)) return _patch[key];
    return _base[key];
  }

  @override
  bool containsKey(Object? key) {
    if (key is! int) return false;
    if (_patch.containsKey(key)) return _patch[key] != null;
    return _base.containsKey(key);
  }

  @override
  Iterable<int> get keys sync* {
    for (final key in _base.keys) {
      if (!_patch.containsKey(key)) {
        yield key;
      }
    }
    for (final entry in _patch.entries) {
      if (entry.value != null) {
        yield entry.key;
      }
    }
  }

  @override
  void operator []=(int key, TrackedTopicState value) {
    throw UnsupportedError('Cannot modify unmodifiable map');
  }

  @override
  TrackedTopicState? remove(Object? key) {
    throw UnsupportedError('Cannot modify unmodifiable map');
  }

  @override
  void clear() {
    throw UnsupportedError('Cannot modify unmodifiable map');
  }
}

/// 全局话题追踪状态 Notifier
/// 对齐 Discourse 网页版的 topic-tracking-state.js
class TopicTrackingStateNotifier extends Notifier<Map<int, TrackedTopicState>> {
  /// 追踪状态表冷条目有界 LRU 上限；活跃 NEW/UNREAD 条目不受此上限淘汰，
  /// 确保任意分类的未读/新话题计数绝不因其他分类高频涌入而被静默丢弃。
  static const int maxTrackedTopics = 2000;

  /// 增量快照补丁达到该阈值后压实为新的不可变基线，平摊 O(1) 构造与查询。
  static const int _snapshotCompactThreshold = 64;

  static final _MutedTagSetCache _mutedTagCache = _MutedTagSetCache();

  @visibleForTesting
  static List<Map<String, dynamic>>? Function()? debugSyncStatesOverride;

  @visibleForTesting
  static Future<List<Map<String, dynamic>>?> Function()? debugAsyncStatesLoader;

  final LinkedHashMap<int, TrackedTopicState> _entries =
      LinkedHashMap<int, TrackedTopicState>();

  /// 仅维护不贡献 NEW/UNREAD 计数的冷条目 LRU 顺序（头部最旧、尾部最新）。
  final LinkedHashSet<int> _coldOrder = LinkedHashSet<int>();

  Map<int, TrackedTopicState> _snapshotBase = const <int, TrackedTopicState>{};
  final Map<int, TrackedTopicState?> _snapshotPatch =
      <int, TrackedTopicState?>{};
  Map<int, TrackedTopicState>? _publishedSnapshot;
  Map<int, TrackedTopicState>? _syncedExternalState;

  int _buildGeneration = 0;
  int _deltaVersion = 0;
  TopicTrackingDelta? _latestDelta;

  /// 当前会话重建代际号，供列表延迟回灌校验避免跨账号污染。
  int get buildGeneration => _buildGeneration;

  /// 最近一次提交的增量变更批次；切号/重建时同步重置为 `null`。
  TopicTrackingDelta? get latestDelta => _latestDelta;

  int _totalNewCount = 0;
  int _totalUnreadCount = 0;
  final Map<int, int> _newCountByCategory = <int, int>{};
  final Map<int, int> _unreadCountByCategory = <int, int>{};

  final _MutedCategorySetCache _mutedCategoryCache = _MutedCategorySetCache();

  bool _loadingPreloadedStates = false;

  /// 临时静音/取消静音的话题（topicId → 登记时间）
  ///
  /// 对齐网页版 currentUser.muted_topics / unmuted_topics：服务端在话题被静音
  /// 时先发一条 muted 消息，随后才是带新内容的 latest/unread。这个表就是
  /// 那段窗口内的“别算进来”名单。只保留 60 秒（网页版同值）：过了这个窗口
  /// 服务端下发的 notification_level 已经是准的，不需要再靠本地记忆。
  final Map<int, DateTime> _mutedTopics = {};
  final Map<int, DateTime> _unmutedTopics = {};

  static const Duration _muteMemoryWindow = Duration(seconds: 60);

  @visibleForTesting
  int get debugMutedCategorySetBuildCount => _mutedCategoryCache.buildCount;

  @visibleForTesting
  Set<int> get debugCachedMutedCategoryIds =>
      _mutedCategoryCache.resolve(PreloadedDataService().currentUserSync);

  @visibleForTesting
  int get debugColdEntryCount => _coldOrder.length;

  @visibleForTesting
  static int get debugMutedTagSetBuildCount => _mutedTagCache.buildCount;

  @visibleForTesting
  static Set<int> get debugCachedMutedTagIds =>
      _mutedTagCache.resolve(PreloadedDataService().currentUserSync);

  @visibleForTesting
  static void debugResetMuteCaches() {
    _mutedTagCache.reset();
  }

  void _resetAllInternalState() {
    _buildGeneration++;
    _latestDelta = null;
    _entries.clear();
    _coldOrder.clear();
    _resetCounters();
    _mutedTopics.clear();
    _unmutedTopics.clear();
    _mutedCategoryCache.reset();
    _snapshotBase = const <int, TrackedTopicState>{};
    _snapshotPatch.clear();
    _publishedSnapshot = null;
    _syncedExternalState = null;
    _loadingPreloadedStates = false;
  }

  @override
  Map<int, TrackedTopicState> build() {
    // 每次重建（含账号切换 / 登出 invalidate）必须彻底清零实例内部缓存并递增代际，
    // 防止旧账号状态与在途异步预加载串入新会话。
    _resetAllInternalState();
    final generation = _buildGeneration;
    final preloaded = PreloadedDataService();
    final states = debugSyncStatesOverride != null
        ? debugSyncStatesOverride!()
        : preloaded.topicTrackingStatesSync;
    if (states != null) {
      _loadInitialStates(states);
      return _publishSnapshot(forceCompact: true);
    }
    _loadPreloadedStatesAsync(preloaded, generation: generation);
    return _publishSnapshot(forceCompact: true);
  }

  void _recordSnapshotChange(int topicId, TrackedTopicState? value) {
    if (value == null) {
      if (_snapshotBase.containsKey(topicId)) {
        _snapshotPatch[topicId] = null;
      } else {
        _snapshotPatch.remove(topicId);
      }
      return;
    }
    if (identical(_snapshotBase[topicId], value)) {
      _snapshotPatch.remove(topicId);
    } else {
      _snapshotPatch[topicId] = value;
    }
  }

  Map<int, TrackedTopicState> _publishSnapshot({bool forceCompact = false}) {
    final Map<int, TrackedTopicState> snapshot;
    if (forceCompact || _snapshotPatch.length >= _snapshotCompactThreshold) {
      _snapshotBase = _entries.isEmpty
          ? const <int, TrackedTopicState>{}
          : Map<int, TrackedTopicState>.unmodifiable(_entries);
      _snapshotPatch.clear();
      snapshot = _snapshotBase;
    } else if (_snapshotPatch.isEmpty) {
      snapshot = _TrackedStateSnapshot(
        _snapshotBase,
        const <int, TrackedTopicState?>{},
        _entries.length,
      );
    } else {
      snapshot = _TrackedStateSnapshot(
        _snapshotBase,
        Map<int, TrackedTopicState?>.unmodifiable(_snapshotPatch),
        _entries.length,
      );
    }
    _publishedSnapshot = snapshot;
    _syncedExternalState = null;
    return snapshot;
  }

  void _resetCounters() {
    _totalNewCount = 0;
    _totalUnreadCount = 0;
    _newCountByCategory.clear();
    _unreadCountByCategory.clear();
  }

  void _syncFromStateIfNeeded() {
    final current = state;
    if (identical(current, _publishedSnapshot) ||
        identical(current, _syncedExternalState)) {
      return;
    }
    _entries.clear();
    _coldOrder.clear();
    _resetCounters();
    for (final entry in current.entries) {
      _putEntryInternal(
        entry.key,
        entry.value,
        recordSnapshot: false,
        evict: false,
      );
    }
    _evictColdOverflow(recordSnapshot: false);
    _snapshotBase = _entries.isEmpty
        ? const <int, TrackedTopicState>{}
        : Map<int, TrackedTopicState>.unmodifiable(_entries);
    _snapshotPatch.clear();
    _syncedExternalState = current;
  }

  static void _adjustCategoryCount(
    Map<int, int> counts,
    int? categoryId,
    int delta,
  ) {
    if (categoryId == null) return;
    final next = (counts[categoryId] ?? 0) + delta;
    if (next <= 0) {
      counts.remove(categoryId);
    } else {
      counts[categoryId] = next;
    }
  }

  void _applyCountDelta(
    TrackedTopicState? oldState,
    TrackedTopicState? newState,
  ) {
    if (oldState != null) {
      if (_isNew(oldState)) {
        _totalNewCount--;
        _adjustCategoryCount(_newCountByCategory, oldState.categoryId, -1);
      }
      if (_isUnread(oldState)) {
        _totalUnreadCount--;
        _adjustCategoryCount(_unreadCountByCategory, oldState.categoryId, -1);
      }
    }
    if (newState != null) {
      if (_isNew(newState)) {
        _totalNewCount++;
        _adjustCategoryCount(_newCountByCategory, newState.categoryId, 1);
      }
      if (_isUnread(newState)) {
        _totalUnreadCount++;
        _adjustCategoryCount(_unreadCountByCategory, newState.categoryId, 1);
      }
    }
  }

  bool _isActiveForCounts(TrackedTopicState s) => _isNew(s) || _isUnread(s);

  void _touchLruInternal(int topicId, TrackedTopicState existing) {
    if (_isActiveForCounts(existing)) return;
    if (_coldOrder.remove(topicId)) {
      _coldOrder.add(topicId);
    }
  }

  void _evictColdOverflow({required bool recordSnapshot}) {
    while (_entries.length > maxTrackedTopics && _coldOrder.isNotEmpty) {
      final oldestColdId = _coldOrder.first;
      _coldOrder.remove(oldestColdId);
      final evicted = _entries.remove(oldestColdId);
      if (evicted != null) {
        _applyCountDelta(evicted, null);
        if (recordSnapshot) {
          _recordSnapshotChange(oldestColdId, null);
        }
      }
    }
  }

  void _putEntryInternal(
    int topicId,
    TrackedTopicState value, {
    Set<int>? changedCategoryIds,
    void Function()? onUnknownCategory,
    bool recordSnapshot = true,
    bool evict = true,
  }) {
    final previous = _entries[topicId];
    _entries[topicId] = value;
    _applyCountDelta(previous, value);
    if (recordSnapshot) {
      _recordSnapshotChange(topicId, value);
    }
    if (_isActiveForCounts(value)) {
      _coldOrder.remove(topicId);
    } else {
      _coldOrder.remove(topicId);
      _coldOrder.add(topicId);
    }
    if (changedCategoryIds != null) {
      final prevCat = previous?.categoryId;
      if (prevCat != null) changedCategoryIds.add(prevCat);
      final nextCat = value.categoryId;
      if (nextCat != null) changedCategoryIds.add(nextCat);
    }
    if (onUnknownCategory != null &&
        ((previous != null && previous.categoryId == null) ||
            value.categoryId == null)) {
      onUnknownCategory();
    }
    if (evict) {
      _evictColdOverflow(recordSnapshot: recordSnapshot);
    }
  }

  void _commitState({
    Set<int> changedTopicIds = const <int>{},
    Set<int> changedCategoryIds = const <int>{},
    bool hasUnknownCategory = false,
    Map<int, TrackedTopicState> changedStates = const <int, TrackedTopicState>{},
    bool fullSync = false,
    bool forceCompact = false,
  }) {
    _latestDelta = TopicTrackingDelta(
      version: ++_deltaVersion,
      changedTopicIds: changedTopicIds,
      changedCategoryIds: changedCategoryIds,
      hasUnknownCategory: hasUnknownCategory,
      changedStates: changedStates,
      fullSync: fullSync,
    );
    state = _publishSnapshot(forceCompact: forceCompact);
  }

  void _loadInitialStates(List<Map<String, dynamic>> states) {
    _entries.clear();
    _coldOrder.clear();
    _resetCounters();
    for (final json in states) {
      final tracked = TrackedTopicState.fromJson(json);
      _putEntryInternal(
        tracked.topicId,
        tracked,
        recordSnapshot: false,
        evict: false,
      );
    }
    _evictColdOverflow(recordSnapshot: false);
    // 调试：打印首条数据的字段和计数
    if (states.isNotEmpty) {
      debugPrint('[TopicTrackingState] 首条原始数据 keys: ${states.first.keys.toList()}');
      debugPrint('[TopicTrackingState] 首条原始数据: ${states.first}');
    }
    debugPrint(
      '[TopicTrackingState] 从预加载数据初始化 ${_entries.length} 条追踪状态, '
      'new=$_totalNewCount, unread=$_totalUnreadCount',
    );
  }

  void _loadPreloadedStatesAsync(
    PreloadedDataService preloaded, {
    required int generation,
  }) {
    if (_loadingPreloadedStates) return;
    _loadingPreloadedStates = true;
    final loader = debugAsyncStatesLoader != null
        ? debugAsyncStatesLoader!()
        : preloaded.getTopicTrackingStates();
    unawaited(
      loader.then((states) {
        // 代际过期（已发生切号/重建）或 provider 已销毁时直接丢弃旧请求结果。
        if (generation != _buildGeneration || !ref.mounted) return;
        _loadingPreloadedStates = false;
        if (states == null) return;
        _syncFromStateIfNeeded();
        // 仅保留本代际等待期间到达的实时更新，放到新预加载状态之后覆盖旧条目。
        final existing = List<MapEntry<int, TrackedTopicState>>.of(
          _entries.entries,
        );
        _loadInitialStates(states);
        for (final entry in existing) {
          _putEntryInternal(
            entry.key,
            entry.value,
            recordSnapshot: false,
            evict: false,
          );
        }
        _evictColdOverflow(recordSnapshot: false);
        _commitState(fullSync: true, forceCompact: true);
      }).catchError((Object e, StackTrace st) {
        if (generation == _buildGeneration) {
          _loadingPreloadedStates = false;
        }
        debugPrint('[TopicTrackingState] 异步加载预加载追踪状态失败: $e');
      }),
    );
  }

  /// 读取单条话题追踪状态并刷新其 LRU 顺序。
  TrackedTopicState? getTrackedState(int topicId) {
    _syncFromStateIfNeeded();
    final existing = _entries[topicId];
    if (existing != null) {
      _touchLruInternal(topicId, existing);
    }
    return existing;
  }

  /// 获取指定分类（null 表示全部）的新话题与未读话题计数（O(1) 查表）。
  TopicTrackingCounts countsFor({int? categoryId}) => (
    newCount: countNew(categoryId: categoryId),
    unreadCount: countUnread(categoryId: categoryId),
  );

  /// 统计 NEW 话题数量（对齐网页版 countNew）
  int countNew({int? categoryId}) {
    _syncFromStateIfNeeded();
    if (categoryId == null) return _totalNewCount;
    return _newCountByCategory[categoryId] ?? 0;
  }

  /// 统计 UNREAD 话题数量（对齐网页版 countUnread）
  int countUnread({int? categoryId}) {
    _syncFromStateIfNeeded();
    if (categoryId == null) return _totalUnreadCount;
    return _unreadCountByCategory[categoryId] ?? 0;
  }

  /// 判断是否为 NEW 话题（对齐网页版 isNew）
  /// 条件：未读过 + 在新话题期限内创建 + 未被删除 +
  ///   (非静音且未看过 或 TRACKING 及以上)
  bool _isNew(TrackedTopicState s) {
    return s.lastReadPostNumber == null &&
        s.createdInNewPeriod &&
        !s.deleted &&
        ((s.notificationLevel != 0 && !s.isSeen) ||
            s.notificationLevel >= 2);
  }

  /// 判断是否为 UNREAD 话题（对齐网页版 isUnread）
  /// 条件：已读过 + 有新帖子 + 未被删除 + TRACKING 或以上
  bool _isUnread(TrackedTopicState s) {
    return s.lastReadPostNumber != null &&
        s.lastReadPostNumber! < s.highestPostNumber &&
        !s.deleted &&
        s.notificationLevel >= 2;
  }

  /// 处理 MessageBus 频道消息，更新追踪状态
  /// 对齐 Discourse JS topic-tracking-state.js 的 _processChannelPayload
  void processChannelPayload(MessageBusMessage message) {
    final data = message.data;
    if (data is! Map<String, dynamic>) return;

    final messageType = data['message_type'] as String?;
    debugPrint('[TopicTrackingState] 处理消息: type=$messageType, channel=${message.channel}, data=$data');

    // muted / unmuted：只登记不改计数，直接返回
    // （对齐网页版 _processChannelPayload 的第一个分支）
    if (messageType == 'muted' || messageType == 'unmuted') {
      _trackMutedOrUnmutedTopic(data, muted: messageType == 'muted');
      return;
    }

    _pruneOldMutedAndUnmutedTopics();

    // 静音过滤：话题级 → 全局默认静音 → 分类级 → 标签级
    // 顺序与网页版一致；命中任一条则这条消息不应影响未读/新帖计数。
    final topicIdForMute = data['topic_id'] as int?;
    if (topicIdForMute != null && _isMutedTopic(topicIdForMute)) {
      return;
    }
    if (_muteAllCategoriesByDefault &&
        topicIdForMute != null &&
        !_isUnmutedTopic(topicIdForMute)) {
      return;
    }
    if (messageType == 'new_topic' || messageType == 'latest') {
      if (_isMutedByCategory(data) || _isMutedByTags(data)) {
        return;
      }
    }

    _syncFromStateIfNeeded();

    final topicId = data['topic_id'] as int?;
    final old = topicId == null ? null : _entries[topicId];
    if (topicId != null &&
        (messageType == 'latest' || messageType == 'new_topic' ||
            (messageType == 'unread' &&
                (old == null || old.highestPostNumber == old.lastReadPostNumber)))) {
      final payload = data['payload'] as Map<String, dynamic>? ?? {};
      ref.read(topicListEventsProvider.notifier).publish(TopicListEvent(
        topicId: topicId,
        type: messageType!,
        categoryId: payload['category_id'] as int? ?? old?.categoryId,
        tags: payload['tags'] as List? ?? const [],
      ));
    }

    // dismiss_new / dismiss_new_posts 单独处理
    if (messageType == 'dismiss_new') {
      _handleDismissNew(data);
      return;
    }
    if (messageType == 'dismiss_new_posts') {
      _handleDismissNewPosts(data);
      return;
    }

    // /delete /recover 频道：只翻 deleted 标记，不动其余字段
    // （对齐网页版 onDeleteMessage / onRecoverMessage 的 modifyStateProp）
    if (message.channel == '/delete') {
      _setTopicDeleted(data, true);
      return;
    }
    if (message.channel == '/recover') {
      _setTopicDeleted(data, false);
      return;
    }

    // new_topic / unread / read 统一处理（对齐网页版）
    if (messageType == 'new_topic' || messageType == 'unread' || messageType == 'read') {
      final topicId = data['topic_id'] as int?;
      if (topicId == null) return;

      final existing = _entries[topicId];

      // 合并 payload 到已有 state（对齐 deepMerge(old, data.payload)）
      final payload = data['payload'] as Map<String, dynamic>? ?? {};

      // 对于 unread 消息，补全缺失字段（对齐网页版推断逻辑）
      final highest = (payload['highest_post_number'] as int?) ?? existing?.highestPostNumber ?? 1;
      int? lastRead = payload['last_read_post_number'] as int?;
      int? notifLevel = payload['notification_level'] as int?;

      if (messageType == 'unread') {
        // /unread 频道的 payload 不含 last_read_post_number 和 notification_level
        // 推断：大概落后 1 个帖子，通知级别至少是 TRACKING
        lastRead ??= existing?.lastReadPostNumber ?? (highest - 1);
        notifLevel ??= existing?.notificationLevel ?? 2; // TRACKING
      } else {
        lastRead ??= existing?.lastReadPostNumber;
        notifLevel ??= existing?.notificationLevel ?? 1;
      }

      final categoryId = (payload['category_id'] as int?) ?? existing?.categoryId;
      final createdInNewPeriod = payload['created_in_new_period'] as bool?
          ?? existing?.createdInNewPeriod
          ?? (lastRead == null); // 未读过则视为新话题
      final isSeen = existing?.isSeen ?? false;

      final next = TrackedTopicState(
        topicId: topicId,
        lastReadPostNumber: lastRead,
        highestPostNumber: highest,
        categoryId: categoryId,
        notificationLevel: notifLevel,
        createdInNewPeriod: createdInNewPeriod,
        isSeen: isSeen,
      );
      if (_sameState(existing, next)) {
        _touchLruInternal(topicId, existing!);
        return;
      }

      final changedCategories = <int>{};
      var hasUnknownCategory = false;
      _putEntryInternal(
        topicId,
        next,
        changedCategoryIds: changedCategories,
        onUnknownCategory: () => hasUnknownCategory = true,
      );
      _commitState(
        changedTopicIds: {topicId},
        changedCategoryIds: changedCategories,
        hasUnknownCategory: hasUnknownCategory,
        changedStates: {topicId: next},
      );
      return;
    }
  }

  /// 登记一条 muted / unmuted 消息
  void _trackMutedOrUnmutedTopic(
    Map<String, dynamic> data, {
    required bool muted,
  }) {
    final topicId = data['topic_id'] as int?;
    if (topicId == null) return;
    final now = DateTime.now();
    if (muted) {
      _mutedTopics[topicId] = now;
      _unmutedTopics.remove(topicId);
    } else {
      _unmutedTopics[topicId] = now;
      _mutedTopics.remove(topicId);
    }
  }

  /// 清理超过时间窗口的静音记录（对齐网页版 pruneOldMutedAndUnmutedTopics）
  void _pruneOldMutedAndUnmutedTopics() {
    if (_mutedTopics.isEmpty && _unmutedTopics.isEmpty) return;
    final cutoff = DateTime.now().subtract(_muteMemoryWindow);
    _mutedTopics.removeWhere((_, at) => at.isBefore(cutoff));
    _unmutedTopics.removeWhere((_, at) => at.isBefore(cutoff));
  }

  bool _isMutedTopic(int topicId) => _mutedTopics.containsKey(topicId);

  bool _isUnmutedTopic(int topicId) => _unmutedTopics.containsKey(topicId);

  /// 站点设置：默认静音所有分类
  bool get _muteAllCategoriesByDefault {
    final value =
        PreloadedDataService().siteSettingsSync?['mute_all_categories_by_default'];
    if (value is bool) return value;
    if (value is String) return value.toLowerCase() == 'true';
    return false;
  }

  /// 分类级静音：muted_category_ids + indirectly_muted_category_ids
  bool _isMutedByCategory(Map<String, dynamic> data) {
    final payload = data['payload'] as Map<String, dynamic>?;
    final categoryId = payload?['category_id'] as int?;
    if (categoryId == null) return false;

    final muted = _mutedCategoryCache.resolve(
      PreloadedDataService().currentUserSync,
    );
    final category = ref.read(categoryMapProvider).value?[categoryId];
    final override = ref.read(categoryNotificationOverridesProvider)[categoryId];
    final isMuted = override != null
        ? override == 0
        : muted.contains(categoryId) || category?.notificationLevel == 0;
    if (!isMuted) return false;

    // 用户刚手动取消静音过这个话题时，分类静音让位
    final topicId = data['topic_id'] as int?;
    if (topicId != null && _isUnmutedTopic(topicId)) return false;
    return true;
  }

  /// 标签级静音（对齐网页版 hasMutedTags）
  ///
  /// remove_muted_tags_from_latest：
  /// - always：命中任一静音标签就过滤
  /// - only_muted：所有标签都是静音标签才过滤
  /// - never：不过滤
  bool _isMutedByTags(Map<String, dynamic> data) =>
      isMutedByTagsPayload(data['payload'] as Map<String, dynamic>?);

  /// 标签静音判定。
  static bool isMutedByTagsPayload(Map<String, dynamic>? payload) {
    final rawTags = payload?['tags'];
    if (rawTags is! List || rawTags.isEmpty) return false;

    final mutedTagIds = _mutedTagCache.resolve(
      PreloadedDataService().currentUserSync,
    );
    if (mutedTagIds.isEmpty) return false;

    final mode = PreloadedDataService()
            .siteSettingsSync?['remove_muted_tags_from_latest']
            ?.toString() ??
        'always';
    if (mode == 'never') return false;

    if (mode == 'only_muted') {
      var hasAnyTagId = false;
      for (final item in rawTags) {
        final tagId = _extractTagId(item);
        if (tagId == null) continue;
        hasAnyTagId = true;
        if (!mutedTagIds.contains(tagId)) return false;
      }
      return hasAnyTagId;
    }

    for (final item in rawTags) {
      final tagId = _extractTagId(item);
      if (tagId != null && mutedTagIds.contains(tagId)) {
        return true;
      }
    }
    return false;
  }

  static int? _extractTagId(dynamic item) {
    if (item is int) return item;
    if (item is Map && item['id'] is int) return item['id'] as int;
    return null;
  }

  /// 从 `[{id: 1}, ...]` 或 `[1, ...]` 两种形态里抽标签 ID
  ///
  /// 追踪 payload 给的是 `[{id: ...}]`，muted_tags 给的是
  /// `[{id, name, slug}]`，但不同版本/插件下有可能退化成纯 ID 数组，
  /// 两种都吃下比抽风险小。
  static Set<int> _tagIds(dynamic raw) {
    if (raw is! List) return const {};
    final ids = <int>{};
    for (final item in raw) {
      final id = _extractTagId(item);
      if (id != null) ids.add(id);
    }
    return ids;
  }

  /// 翻转话题的软删除标记（/delete、/recover 频道）
  ///
  /// 对齐网页版 modifyStateProp：仅当本地已有该话题的追踪状态时才改，
  /// 不为一个从未跟踪过的话题凭空造条目（否则删除广播会把大量
  /// 与当前用户无关的话题灌进状态表）。
  void _setTopicDeleted(Map<String, dynamic> data, bool deleted) {
    final topicId = data['topic_id'] as int?;
    if (topicId == null) return;

    _syncFromStateIfNeeded();
    final existing = _entries[topicId];
    if (existing == null || existing.deleted == deleted) return;

    final changedCategories = <int>{};
    var hasUnknownCategory = false;
    final next = existing.copyWith(deleted: deleted);
    _putEntryInternal(
      topicId,
      next,
      changedCategoryIds: changedCategories,
      onUnknownCategory: () => hasUnknownCategory = true,
    );
    _commitState(
      changedTopicIds: {topicId},
      changedCategoryIds: changedCategories,
      hasUnknownCategory: hasUnknownCategory,
      changedStates: {topicId: next},
    );
  }

  /// 批量忽略新话题：设置 isSeen=true
  ///
  /// 对齐网页版 _dismissNewTopics：只处理 payload 点名的话题。服务端
  /// 自 2021 起 payload 只有 topic_ids（旧版按 category_id 的形态已废弃），
  /// 空列表即"没有话题被忽略"，不能兜底成全量忽略。
  void _handleDismissNew(Map<String, dynamic> data) {
    final payload = data['payload'] as Map<String, dynamic>?;
    final topicIds = payload?['topic_ids'] as List?;
    if (topicIds == null || topicIds.isEmpty) return;

    dismissNewTopicIds(topicIds.whereType<int>());
  }

  /// 本地主动忽略指定新话题，与 MessageBus dismiss_new 使用相同语义。
  void dismissNewTopicIds(Iterable<int> topicIds) {
    if (topicIds.isEmpty) return;
    _syncFromStateIfNeeded();
    final changedIds = <int>{};
    final changedCategories = <int>{};
    final changedStates = <int, TrackedTopicState>{};
    var hasUnknownCategory = false;
    for (final id in topicIds) {
      final existing = _entries[id];
      if (existing != null && !existing.isSeen) {
        final next = existing.copyWith(isSeen: true);
        _putEntryInternal(
          id,
          next,
          changedCategoryIds: changedCategories,
          onUnknownCategory: () => hasUnknownCategory = true,
          evict: false,
        );
        changedIds.add(id);
        changedStates[id] = next;
      }
    }
    if (changedIds.isEmpty) return;
    _evictColdOverflow(recordSnapshot: true);
    _commitState(
      changedTopicIds: changedIds,
      changedCategoryIds: changedCategories,
      hasUnknownCategory: hasUnknownCategory,
      changedStates: changedStates,
    );
  }

  /// 批量忽略未读帖子：将 lastReadPostNumber 设为 highestPostNumber
  ///
  /// 对齐网页版 _dismissNewPosts。空 topic_ids 必须是空操作：服务端
  /// reset_new 在范围内没有未读时照样发布 `topic_ids: []`（dismiss_posts
  /// 不判空），旧逻辑把它当"全量忽略"，会把所有分类的未读一并清掉，
  /// 再经列表单调合并把首页卡片的未读角标全部抹掉。
  void _handleDismissNewPosts(Map<String, dynamic> data) {
    final payload = data['payload'] as Map<String, dynamic>?;
    final topicIds = payload?['topic_ids'] as List?;
    if (topicIds == null || topicIds.isEmpty) return;

    _syncFromStateIfNeeded();
    final changedIds = <int>{};
    final changedCategories = <int>{};
    final changedStates = <int, TrackedTopicState>{};
    var hasUnknownCategory = false;
    for (final id in topicIds.whereType<int>()) {
      final existing = _entries[id];
      if (existing != null && _isUnread(existing)) {
        final next = existing.copyWith(
          lastReadPostNumber: existing.highestPostNumber,
        );
        _putEntryInternal(
          id,
          next,
          changedCategoryIds: changedCategories,
          onUnknownCategory: () => hasUnknownCategory = true,
          evict: false,
        );
        changedIds.add(id);
        changedStates[id] = next;
      }
    }
    if (changedIds.isEmpty) return;
    _evictColdOverflow(recordSnapshot: true);
    _commitState(
      changedTopicIds: changedIds,
      changedCategoryIds: changedCategories,
      hasUnknownCategory: hasUnknownCategory,
      changedStates: changedStates,
    );
  }

  // ─── 列表加载后的对账（对齐网页版 TopicTrackingState.sync）───
  //
  // 网页版每次加载列表第一页都调用 sync(list)：先修正列表里服务端还没
  // 感知的本地已读，再用列表数据回灌追踪状态，最后对"完整的新话题/未读
  // 列表"做缺失补偿——这是计数唯一的自我纠正途径（MessageBus 积压被
  // 截断、离线期间漏消息都靠它兜底）。这里拆成两步，调用方在中间把列表
  // 落地：[fixDelayedServerState] 是纯函数，[syncFromTopicList] 改状态。

  /// 对齐网页版 _fixDelayedServerState：本地已读过、服务端列表却还当
  /// 新话题的（列表缓存或阅读计时尚未上报），在顶层「新话题」列表里移除，
  /// 其他列表里取消 unseen。
  List<Topic> fixDelayedServerState(
    List<Topic> topics, {
    required bool isNewList,
  }) {
    _syncFromStateIfNeeded();
    final newNewView = _newNewViewEnabled;
    var changed = false;
    final result = <Topic>[];
    for (final topic in topics) {
      final tracked = _entries[topic.id];
      if (tracked != null) {
        _touchLruInternal(topic.id, tracked);
      }
      final delayed =
          tracked != null &&
          (tracked.lastReadPostNumber ?? 0) > 0 &&
          (topic.lastReadPostNumber == 0 || !newNewView);
      if (!delayed) {
        result.add(topic);
      } else if (isNewList) {
        changed = true;
      } else if (topic.unseen) {
        changed = true;
        result.add(topic.copyWith(unseen: false));
      } else {
        result.add(topic);
      }
    }
    return changed ? result : topics;
  }

  /// 用列表第一页回灌追踪状态（对齐网页版 sync 的 loadStates +
  /// _correctMissingState）。
  ///
  /// [compensate] 仅在列表是完整的顶层新话题/未读列表时传入（无分类、
  /// 无标签、无 subset 等额外参数、没有下一页，对齐 _shouldCompensateState）：
  /// 追踪状态里有、列表里却没有的话题，按该列表语义视为已读/已看过。
  void syncFromTopicList(List<Topic> topics, {TopicListFilter? compensate}) {
    _syncFromStateIfNeeded();
    final changedIds = <int>{};
    final changedCategories = <int>{};
    final changedStates = <int, TrackedTopicState>{};
    var hasUnknownCategory = false;

    for (final topic in topics) {
      final fromList = _stateFromListTopic(topic);
      if (fromList == null || _sameState(_entries[topic.id], fromList)) {
        continue;
      }
      _putEntryInternal(
        topic.id,
        fromList,
        changedCategoryIds: changedCategories,
        onUnknownCategory: () => hasUnknownCategory = true,
        evict: false,
      );
      changedIds.add(topic.id);
      changedStates[topic.id] = fromList;
    }

    if (compensate == TopicListFilter.newTopics ||
        compensate == TopicListFilter.unread) {
      final listed = {for (final topic in topics) topic.id};
      final corrections = <int, TrackedTopicState>{};
      for (final entry in _entries.entries) {
        if (listed.contains(entry.key)) continue;
        final s = entry.value;
        if (compensate == TopicListFilter.unread && _isUnread(s)) {
          corrections[entry.key] = s.copyWith(
            lastReadPostNumber: s.highestPostNumber,
          );
        } else if (compensate == TopicListFilter.newTopics && _isNew(s)) {
          corrections[entry.key] = s.copyWith(lastReadPostNumber: 1);
        }
      }
      for (final entry in corrections.entries) {
        _putEntryInternal(
          entry.key,
          entry.value,
          changedCategoryIds: changedCategories,
          onUnknownCategory: () => hasUnknownCategory = true,
          evict: false,
        );
        changedIds.add(entry.key);
        changedStates[entry.key] = entry.value;
      }
    }

    if (changedIds.isNotEmpty) {
      _evictColdOverflow(recordSnapshot: true);
      _commitState(
        changedTopicIds: changedIds,
        changedCategoryIds: changedCategories,
        hasUnknownCategory: hasUnknownCategory,
        changedStates: changedStates,
      );
    }
  }

  /// 对齐网页版 _newStateFromListTopic：只回灌新话题/有未读的话题；
  /// 已读完的话题不动（官方只在状态表超限时才把它们移除）。
  TrackedTopicState? _stateFromListTopic(Topic topic) {
    final int? lastRead;
    if (topic.unseen) {
      lastRead = null;
    } else if (topic.unread > 0) {
      lastRead = topic.highestPostNumber - topic.unread;
    } else {
      return null;
    }

    final existing = _entries[topic.id];
    final categoryId = int.tryParse(topic.categoryId);
    final level = topic.notificationLevel;
    return TrackedTopicState(
      topicId: topic.id,
      lastReadPostNumber: lastRead,
      highestPostNumber: topic.highestPostNumber > 0
          ? topic.highestPostNumber
          : (existing?.highestPostNumber ?? 1),
      categoryId: categoryId != null && categoryId > 0
          ? categoryId
          : existing?.categoryId,
      // 官方 `if (topic.notification_level)`：0（静音）是假值，不覆盖
      notificationLevel: level != null && level != 0
          ? level
          : (existing?.notificationLevel ?? 1),
      // 列表不带以下字段：沿用已有状态；首次出现的话题按官方缺省
      // （created_in_new_period 缺失 → 不计入新话题）
      createdInNewPeriod: existing?.createdInNewPeriod ?? false,
      isSeen: existing?.isSeen ?? false,
      deleted: existing?.deleted ?? false,
    );
  }

  static bool _sameState(TrackedTopicState? a, TrackedTopicState b) =>
      a != null &&
      a.lastReadPostNumber == b.lastReadPostNumber &&
      a.highestPostNumber == b.highestPostNumber &&
      a.categoryId == b.categoryId &&
      a.notificationLevel == b.notificationLevel &&
      a.createdInNewPeriod == b.createdInNewPeriod &&
      a.isSeen == b.isSeen &&
      a.deleted == b.deleted;

  bool get _newNewViewEnabled =>
      PreloadedDataService().currentUserSync?['new_new_view_enabled'] == true;

  /// 本地阅读话题后更新追踪状态（减少 new/unread 计数）
  void updateTopicRead(int topicId, int lastReadPostNumber, int highestPostNumber) {
    _syncFromStateIfNeeded();
    final existing = _entries[topicId];
    if (existing == null) return;
    final updated = existing.copyWith(
      lastReadPostNumber: lastReadPostNumber,
      highestPostNumber: highestPostNumber,
      isSeen: true,
    );
    if (_sameState(existing, updated)) {
      _touchLruInternal(topicId, existing);
      return;
    }
    final changedCategories = <int>{};
    var hasUnknownCategory = false;
    _putEntryInternal(
      topicId,
      updated,
      changedCategoryIds: changedCategories,
      onUnknownCategory: () => hasUnknownCategory = true,
    );
    _commitState(
      changedTopicIds: {topicId},
      changedCategoryIds: changedCategories,
      hasUnknownCategory: hasUnknownCategory,
      changedStates: {topicId: updated},
    );
  }

  /// 标记话题为未读:游标显式回退(对齐服务端 PostTiming.destroy_last_for
  /// 的语义:last_read = highest - 1,不足 1 则清空)。列表侧的单调合并
  /// 只认前进方向,回退必须 tracking 与列表两头同时显式写,否则任一侧
  /// 残留的旧游标会在下一次合并时把状态顶回已读。
  /// [all] = true 对齐 destroy_for(不带 last=1):清空整个已读游标,
  /// 话题回 NEW 语义(isSeen 一并复位;createdInNewPeriod 保持服务端
  /// 口径,老话题不会因此虚增 NEW 计数)。
  void markTopicUnread(
    int topicId, {
    required int highestPostNumber,
    int? categoryId,
    int? notificationLevel,
    bool all = false,
  }) {
    _syncFromStateIfNeeded();
    final existing = _entries[topicId];
    final highest = existing != null && existing.highestPostNumber > highestPostNumber
        ? existing.highestPostNumber
        : highestPostNumber;
    final lastRead = all ? null : (highest > 1 ? highest - 1 : null);
    final next = TrackedTopicState(
      topicId: topicId,
      lastReadPostNumber: lastRead,
      highestPostNumber: highest,
      categoryId: categoryId ?? existing?.categoryId,
      notificationLevel: notificationLevel ?? existing?.notificationLevel ?? 1,
      createdInNewPeriod: existing?.createdInNewPeriod ?? all,
      isSeen: all ? false : (existing?.isSeen ?? true),
    );
    if (_sameState(existing, next)) {
      _touchLruInternal(topicId, existing!);
      return;
    }
    final changedCategories = <int>{};
    var hasUnknownCategory = false;
    _putEntryInternal(
      topicId,
      next,
      changedCategoryIds: changedCategories,
      onUnknownCategory: () => hasUnknownCategory = true,
    );
    _commitState(
      changedTopicIds: {topicId},
      changedCategoryIds: changedCategories,
      hasUnknownCategory: hasUnknownCategory,
      changedStates: {topicId: next},
    );
  }

  /// 忽略所有新话题（本地调用，用于 dismissAll 同步）
  void dismissNewTopics({int? categoryId}) {
    _syncFromStateIfNeeded();
    final updates = <int, TrackedTopicState>{};
    for (final entry in _entries.entries) {
      if (_isNew(entry.value) &&
          (categoryId == null || entry.value.categoryId == categoryId)) {
        updates[entry.key] = entry.value.copyWith(isSeen: true);
      }
    }
    if (updates.isEmpty) return;
    final changedCategories = <int>{};
    var hasUnknownCategory = false;
    for (final entry in updates.entries) {
      _putEntryInternal(
        entry.key,
        entry.value,
        changedCategoryIds: changedCategories,
        onUnknownCategory: () => hasUnknownCategory = true,
        evict: false,
      );
    }
    _evictColdOverflow(recordSnapshot: true);
    _commitState(
      changedTopicIds: updates.keys.toSet(),
      changedCategoryIds: changedCategories,
      hasUnknownCategory: hasUnknownCategory,
      changedStates: updates,
    );
  }

  /// 忽略所有未读帖子（本地调用，用于 dismissAll 同步）
  void dismissUnreadTopics({int? categoryId}) {
    _syncFromStateIfNeeded();
    final updates = <int, TrackedTopicState>{};
    for (final entry in _entries.entries) {
      if (_isUnread(entry.value) &&
          (categoryId == null || entry.value.categoryId == categoryId)) {
        updates[entry.key] = entry.value.copyWith(
          lastReadPostNumber: entry.value.highestPostNumber,
        );
      }
    }
    if (updates.isEmpty) return;
    final changedCategories = <int>{};
    var hasUnknownCategory = false;
    for (final entry in updates.entries) {
      _putEntryInternal(
        entry.key,
        entry.value,
        changedCategoryIds: changedCategories,
        onUnknownCategory: () => hasUnknownCategory = true,
        evict: false,
      );
    }
    _evictColdOverflow(recordSnapshot: true);
    _commitState(
      changedTopicIds: updates.keys.toSet(),
      changedCategoryIds: changedCategories,
      hasUnknownCategory: hasUnknownCategory,
      changedStates: updates,
    );
  }
}

final topicTrackingStateProvider =
    NotifierProvider<TopicTrackingStateNotifier, Map<int, TrackedTopicState>>(
  TopicTrackingStateNotifier.new,
);

/// 按分类（null 表示全部）精准派生的 (newCount, unreadCount) Provider。
///
/// 借助 Record 值相等语义短路：只有指定分类的新话题或未读话题计数真实变化时
/// 才通知下游，结合 `.select` 杜绝下拉筛选菜单因无关话题状态变更反复重绘。
final topicTrackingCountsProvider =
    Provider.autoDispose.family<TopicTrackingCounts, int?>((ref, categoryId) {
      ref.watch(topicTrackingStateProvider);
      return ref
          .read(topicTrackingStateProvider.notifier)
          .countsFor(categoryId: categoryId);
    });

/// MessageBus 初始化 Notifier
/// 统一管理所有频道的批量订阅，避免串行等待
class MessageBusInitNotifier extends Notifier<void> {
  final Map<String, MessageBusCallback> _allCallbacks = {};
  
  @override
  void build() {
    final messageBus = ref.watch(messageBusServiceProvider);
    // 只认身份：currentUser 每次刷新都 emit 新对象（启动渐进 emit、
    // refreshSilently、错误态），整份 watch 会让这里反复退订重订，频道
    // 位点被倒回预加载 meta，服务端随即回放整段积压——横幅虚增、
    // read 回放把已读游标往回拽。重订只应发生在换号/meta 换代时。
    final currentUserId = ref.watch(
      currentUserProvider.select((value) => value.value?.id),
    );
    final metaAsync = ref.watch(topicTrackingStateMetaProvider);
    
    // 清理之前的订阅
    if (_allCallbacks.isNotEmpty) {
      debugPrint('[MessageBusInit] 清理旧订阅: ${_allCallbacks.keys}');
      for (final entry in _allCallbacks.entries) {
        messageBus.unsubscribe(entry.key, entry.value);
      }
      _allCallbacks.clear();
    }
    
    // 对齐 Discourse：long_polling_base_url 对匿名和登录用户都生效，
    // sharedSessionKey 仅在登录且跨域长轮询时存在。
    final preloaded = PreloadedDataService();
    messageBus.configure(
      baseUrl: preloaded.longPollingBaseUrl,
      sharedSessionKey: preloaded.sharedSessionKey,
    );

    // 同步保存到 SharedPreferences 供 iOS 后台任务使用
    saveBackgroundMessageBusConfig(
      longPollingBaseUrl: preloaded.longPollingBaseUrl,
      sharedSessionKey: preloaded.sharedSessionKey,
    );

    // 公开频道也供访客使用；元数据尚未到达时从新消息开始订阅。
    final meta = <String, dynamic>{
      '/latest': -1,
      '/delete': -1,
      '/recover': -1,
      '/destroy': -1,
      if (currentUserId != null) ...{
        '/new': -1,
        '/unread': -1,
        '/unread/$currentUserId': -1,
      },
      ...?metaAsync.value,
    };
    
    // 逐个订阅话题追踪频道
    // 注意: /notification/ 和 /notification-alert/ 频道由专门的
    // NotificationChannelNotifier 和 NotificationAlertChannelNotifier 管理，
    // 此处只负责话题追踪频道
    debugPrint('[MessageBusInit] 订阅 ${meta.length} 个频道: ${meta.keys}');
    for (final entry in meta.entries) {
      final channel = entry.key;
      // meta 值理论上恒为 int，但它来自服务端 JSON；硬转换一旦遇到
      // 非预期类型会直接抛，把整个追踪初始化带崩（所有频道都不订阅）。
      // 降级为 -1（只要新消息）比整体失效安全。
      final messageId = switch (entry.value) {
        final int v => v,
        final String v => int.tryParse(v) ?? -1,
        _ => -1,
      };

      void onTopicTracking(MessageBusMessage message) {
        debugPrint('[TopicTracking] 收到消息: ${message.channel} #${message.messageId}');

        // /destroy：话题已不可逆销毁，登记后由详情页自行退出
        if (message.channel == '/destroy') {
          final data = message.data;
          final topicId =
              data is Map<String, dynamic> ? data['topic_id'] as int? : null;
          if (topicId != null) {
            ref.read(destroyedTopicsProvider.notifier).markDestroyed(topicId);
          }
        }

        // 转发给 TopicTrackingStateNotifier 更新追踪计数
        ref.read(topicTrackingStateProvider.notifier).processChannelPayload(message);
      }

      _allCallbacks[channel] = onTopicTracking;
      messageBus.subscribeWithMessageId(channel, onTopicTracking, messageId);
    }
    
    ref.onDispose(() {
      debugPrint('[MessageBusInit] 取消所有订阅: ${_allCallbacks.keys}');
      for (final entry in _allCallbacks.entries) {
        messageBus.unsubscribe(entry.key, entry.value);
      }
      _allCallbacks.clear();
    });
  }
}

final messageBusInitProvider = NotifierProvider<MessageBusInitNotifier, void>(
  MessageBusInitNotifier.new,
);

/// 被彻底销毁的话题 ID 集合（/destroy 频道）
///
/// 与 /delete 的区别：/delete 是软删除（可恢复，在 [TrackedTopicState.deleted]
/// 上打标记）；/destroy 是不可逆销毁，话题已不存在，停留在详情页的
/// 用户必须被送走（对齐网页版 onDestroyMessage 的 redirectTo("/")）。
///
/// 这里只做“事实登记”，不在 provider 里直接导航：路由栈归页面管，
/// 由详情页 listen 到自己的 topicId 入集后自行退出，同时兼容嵌入式布局。
class DestroyedTopicsNotifier extends Notifier<Set<int>> {
  /// 只保留最近一段的销毁记录，避免长会话下集合无限增长。
  /// 详情页是即时消费的，超过上限的老记录已无人关心。
  static const int _maxTracked = 200;

  @override
  Set<int> build() => const {};

  void markDestroyed(int topicId) {
    if (state.contains(topicId)) return;
    final next = {...state, topicId};
    if (next.length > _maxTracked) {
      // Set 保持插入顺序，从头丢最早的
      final trimmed = next.skip(next.length - _maxTracked).toSet();
      state = trimmed;
      return;
    }
    state = next;
  }

  bool isDestroyed(int topicId) => state.contains(topicId);
}

final destroyedTopicsProvider =
    NotifierProvider<DestroyedTopicsNotifier, Set<int>>(
  DestroyedTopicsNotifier.new,
);
