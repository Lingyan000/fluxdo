import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 单个 Hive box 的全生命周期协调状态。
///
/// 统一持有打开代际、在途打开/关闭任务以及受保护 DAO 原子区间的活跃计数；
/// 当箱子关闭且不再有任何待处理打开、关闭或受保护操作时，由 [AppDatabase]
/// 从静态表中整体驱逐，避免已退出账号的箱名永久滞留内存。
class _BoxCoordinator {
  _BoxCoordinator(this.name);

  final String name;
  int generation = 0;
  String? ownerAccountId;
  Box<Map>? openBox;
  Future<Box<Map>>? opening;
  Future<void>? closing;

  /// 已登记、尚未结束的打开请求数（包含在 `_ensureInitialized()` 或等待关箱阶段）。
  int pendingOpenCount = 0;

  /// 正在执行的受保护 DAO 原子区间计数（如 `replaceAll` 的 clear + putAll）。
  int activeOpCount = 0;

  Completer<void>? _opsDrainedCompleter;

  bool get hasLiveBox => openBox != null && openBox!.isOpen;

  bool get canEvict =>
      !hasLiveBox &&
      opening == null &&
      closing == null &&
      pendingOpenCount == 0 &&
      activeOpCount == 0;

  void beginOp() {
    activeOpCount++;
  }

  void endOp() {
    assert(activeOpCount > 0);
    activeOpCount--;
    if (activeOpCount == 0) {
      final completer = _opsDrainedCompleter;
      _opsDrainedCompleter = null;
      if (completer != null && !completer.isCompleted) {
        completer.complete();
      }
    }
  }

  Future<void> waitForActiveOps() {
    if (activeOpCount == 0) return Future<void>.value();
    return (_opsDrainedCompleter ??= Completer<void>()).future;
  }
}

/// 应用级 Hive 存储初始化与按账号 box 工厂。
///
/// 书签缓存采用「每账号一个 box」的方式做隔离，box 名形如
/// `bookmark_cache_<sanitized_account_id>`。box 中：
/// - key   = `bookmark_id` (int)
/// - value = `Map`，含 `topic_id` / `name_normalized` / `updated_at` /
///   `cached_at` / `payload`（payload 为 normalize 后的 topic-like JSON 字符串）
///
/// 把 `name_normalized`、`updated_at` 拆成顶层字段是为了让聚合 /
/// 增量对账等操作不必再 jsonDecode 整个 payload，发挥 Hive box 的随机访问优势。
///
/// 纯 Dart，无 native 依赖；移动端 / 桌面端 / Web 都可用。
class AppDatabase {
  AppDatabase._();

  static const String _bookmarkBoxPrefix = 'bookmark_cache_';
  static const String _cloudBookmarkBoxPrefix = 'cloud_bookmark_mirror_';
  static const String _exportHistoryBoxPrefix = 'export_history_';
  static const String _chatCacheBoxPrefix = 'chat_cache_';

  static bool _initialized = false;
  static Future<void>? _initializing;
  static final Map<String, _BoxCoordinator> _coordinators =
      <String, _BoxCoordinator>{};

  /// 测试可注入：替换 box 工厂（内存 box / 自定义临时目录等）。
  @visibleForTesting
  static Future<Box<Map>> Function(String accountId)? debugBoxFactory;

  /// 测试可注入：替换云端书签镜像 box 工厂。
  @visibleForTesting
  static Future<Box<Map>> Function(String accountId, String backendCode)?
  debugCloudBookmarkBoxFactory;

  /// 测试可注入：替换导出历史 box 工厂。
  @visibleForTesting
  static Future<Box<Map>> Function(String accountId)?
  debugExportHistoryBoxFactory;

  /// 测试可注入：自定义 Hive 初始化动作（用于模拟 `_ensureInitialized()` 挂起竞态）。
  @visibleForTesting
  static Future<void> Function()? debugInitializer;

  /// 测试用：当前仍缓存在内存中的已打开 box 名称快照。
  @visibleForTesting
  static Set<String> get debugOpenBoxNames => Set<String>.unmodifiable({
    for (final entry in _coordinators.entries)
      if (entry.value.hasLiveBox) entry.key,
  });

  /// 测试用：当前静态协调表中的条目数（关闭且空闲后应自动归零）。
  @visibleForTesting
  static int get debugCoordinatorCount => _coordinators.length;

  /// 测试可注入：跳过默认初始化路径，直接走 [debugBoxFactory]。
  @visibleForTesting
  static void debugMarkInitialized() {
    _initialized = true;
  }

  /// 测试用：复位状态。
  @visibleForTesting
  static Future<void> debugReset() async {
    _initialized = false;
    _initializing = null;
    debugBoxFactory = null;
    debugCloudBookmarkBoxFactory = null;
    debugExportHistoryBoxFactory = null;
    debugInitializer = null;
    _coordinators.clear();
  }

  /// 获取某账号对应的书签缓存 box，按需初始化 Hive 并打开。
  /// 一旦打开后会缓存 box 实例，后续调用直接命中缓存（同步路径，仅一次 await）。
  static Future<Box<Map>> bookmarkBox(String accountId) async {
    final factory = debugBoxFactory;
    if (factory != null) {
      return factory(accountId);
    }
    return _openNamedBox(
      _bookmarkBoxName(accountId),
      ownerAccountId: accountId,
    );
  }

  /// 获取某账号 + 后端对应的云端书签本地镜像 box。
  static Future<Box<Map>> cloudBookmarkBox(
    String accountId,
    String backendCode,
  ) async {
    final factory = debugCloudBookmarkBoxFactory;
    if (factory != null) {
      return factory(accountId, backendCode);
    }
    return _openNamedBox(
      _cloudBookmarkBoxName(accountId, backendCode),
      ownerAccountId: accountId,
    );
  }

  /// 在关箱保护的原子区间内访问云端书签镜像 box。
  ///
  /// 区间执行期间，[closeAccountBoxes] / [closeBoxesForAccount] /
  /// [closeCloudBookmarkBox] 会先等待区间完整结束再关闭底层箱子，避免
  /// `replaceAll` 在 `clear()` 与 `putAll()` 之间被中途关箱导致主库置空。
  static Future<T> runWithCloudBookmarkBox<T>(
    String accountId,
    String backendCode,
    Future<T> Function(Box<Map> box) action,
  ) async {
    final factory = debugCloudBookmarkBoxFactory;
    if (factory != null) {
      final box = await factory(accountId, backendCode);
      return action(box);
    }
    return _runWithBoxLock(
      _cloudBookmarkBoxName(accountId, backendCode),
      ownerAccountId: accountId,
      action: action,
    );
  }

  /// 获取某账号对应的导出历史 box。结构同 [bookmarkBox]。
  static Future<Box<Map>> exportHistoryBox(String accountId) async {
    final factory = debugExportHistoryBoxFactory;
    if (factory != null) {
      return factory(accountId);
    }
    return _openNamedBox(
      _exportHistoryBoxName(accountId),
      ownerAccountId: accountId,
    );
  }

  /// 通用命名 box 入口，供图片缓存索引、聊天缓存与本地草稿等基础设施使用。
  ///
  /// [compactionStrategy] 透传给 Hive。高频覆盖写的场景（如缓存 touched
  /// 时间戳回写）需要放宽默认策略，避免频繁全文件 compaction。
  static Future<Box<Map>> namedBox(
    String name, {
    CompactionStrategy? compactionStrategy,
  }) {
    final ownerAccountId = _extractChatCacheOwner(name);
    return _openNamedBox(
      name,
      compactionStrategy: compactionStrategy,
      ownerAccountId: ownerAccountId,
    );
  }

  /// 在关箱保护的原子区间内访问通用命名 box。
  static Future<T> runWithNamedBox<T>(
    String name,
    Future<T> Function(Box<Map> box) action, {
    CompactionStrategy? compactionStrategy,
  }) {
    return _runWithBoxLock(
      name,
      ownerAccountId: _extractChatCacheOwner(name),
      compactionStrategy: compactionStrategy,
      action: action,
    );
  }

  static String _normalizeBoxName(String name) => name.toLowerCase();

  static String _normalizeAccountId(String accountId) =>
      accountId.toLowerCase();

  static String? _extractChatCacheOwner(String rawName) {
    final name = _normalizeBoxName(rawName);
    if (!name.startsWith(_chatCacheBoxPrefix)) return null;
    final owner = name.substring(_chatCacheBoxPrefix.length);
    return owner.isNotEmpty ? owner : null;
  }

  static void _maybeEvict(_BoxCoordinator coord) {
    if (coord.canEvict && identical(_coordinators[coord.name], coord)) {
      _coordinators.remove(coord.name);
    }
  }

  static Future<T> _runWithBoxLock<T>(
    String rawName, {
    String? ownerAccountId,
    CompactionStrategy? compactionStrategy,
    required Future<T> Function(Box<Map> box) action,
  }) async {
    final name = _normalizeBoxName(rawName);
    final normalizedOwner =
        (ownerAccountId != null && ownerAccountId.isNotEmpty)
            ? _normalizeAccountId(ownerAccountId)
            : null;
    while (true) {
      final coord = _coordinators.putIfAbsent(name, () => _BoxCoordinator(name));
      // 若正在关箱，先在门外等待本轮关箱结束再登记活跃操作，杜绝与 _closeBox 互相等待死锁。
      if (coord.closing != null) {
        await coord.closing;
        continue;
      }
      if (normalizedOwner != null) {
        coord.ownerAccountId = normalizedOwner;
      }
      coord.beginOp();
      try {
        final box = await _openNamedBox(
          name,
          compactionStrategy: compactionStrategy,
          ownerAccountId: normalizedOwner,
        );
        return await action(box);
      } finally {
        coord.endOp();
        _maybeEvict(coord);
      }
    }
  }

  static Future<Box<Map>> _openNamedBox(
    String rawName, {
    CompactionStrategy? compactionStrategy,
    String? ownerAccountId,
  }) async {
    // 统一以 Hive 内部一致的规范小写箱名作为唯一键，避免混合大小写绕过协调器或漏驱逐。
    final name = _normalizeBoxName(rawName);
    final normalizedOwner =
        (ownerAccountId != null && ownerAccountId.isNotEmpty)
            ? _normalizeAccountId(ownerAccountId)
            : null;
    // 在任何 await（含 _ensureInitialized）之前同步登记协调器与代际，
    // 保证初始化挂起期触发关箱也能准确命中并取消本次旧箱打开。
    final coord = _coordinators.putIfAbsent(name, () => _BoxCoordinator(name));
    if (normalizedOwner != null) {
      coord.ownerAccountId = normalizedOwner;
    }
    final requestGeneration = coord.generation;
    coord.pendingOpenCount++;
    try {
      await _ensureInitialized();
      if (coord.generation != requestGeneration) {
        throw HiveError('Box "$name" was closed before opening completed.');
      }

      // 若目标 box 正在关闭，先等待关闭收尾；若等待期间再次触发关箱，立即取消。
      while (coord.closing != null) {
        await coord.closing;
        if (coord.generation != requestGeneration) {
          throw HiveError('Box "$name" was closed before opening completed.');
        }
      }

      final cached = coord.openBox;
      if (cached != null && cached.isOpen) {
        if (normalizedOwner != null) {
          coord.ownerAccountId = normalizedOwner;
        }
        return cached;
      }
      coord.openBox = null;

      final pending = coord.opening;
      if (pending != null) {
        final box = await pending;
        if (coord.generation != requestGeneration || !box.isOpen) {
          throw HiveError('Box "$name" was closed before opening completed.');
        }
        return box;
      }

      final openGeneration = coord.generation;
      final opening = _openBoxWithRecovery(name, compactionStrategy);
      coord.opening = opening;
      try {
        final box = await opening;
        if (coord.generation != openGeneration) {
          // 打开在途期间触发了关箱：不写入缓存；若关箱流程未接手则在此立即关闭。
          if (box.isOpen && coord.closing == null) {
            try {
              await box.close();
            } on HiveError catch (e) {
              debugPrint('[AppDatabase] 丢弃过期 box "$name" 时忽略 HiveError: $e');
            }
          }
          throw HiveError('Box "$name" was closed while opening.');
        }
        if (box.isOpen) {
          coord.openBox = box;
          if (normalizedOwner != null) {
            coord.ownerAccountId = normalizedOwner;
          }
        }
        return box;
      } finally {
        if (identical(coord.opening, opening)) {
          coord.opening = null;
        }
      }
    } finally {
      coord.pendingOpenCount--;
      _maybeEvict(coord);
    }
  }

  /// 打开 box；若因文件损坏（append-only 日志被写坏、`unknown typeId` 等）
  /// 打开失败，删除损坏文件后重开一次。
  ///
  /// 这些 box 全是可重建的本地缓存（书签 / 导出历史 / 图片索引 / 草稿），
  /// Hive 对中段损坏「无法自动恢复」，删库重建是唯一可行且语义安全的兜底：
  /// 最坏只是丢一次缓存、重新拉取，远好于整个功能崩溃甚至弹全局报错。
  static Future<Box<Map>> _openBoxWithRecovery(
    String name,
    CompactionStrategy? compactionStrategy,
  ) async {
    Future<Box<Map>> open() => compactionStrategy == null
        ? Hive.openBox<Map>(name)
        : Hive.openBox<Map>(name, compactionStrategy: compactionStrategy);
    try {
      return await open();
    } catch (e) {
      debugPrint('[AppDatabase] box "$name" 打开失败，判定为损坏，删库重建: $e');
      await Hive.deleteBoxFromDisk(name);
      return open();
    }
  }

  static Future<void> _ensureInitialized() {
    if (_initialized) return Future.value();
    return _initializing ??= _initialize().whenComplete(
      () => _initializing = null,
    );
  }

  static Future<void> _initialize() async {
    final customInitializer = debugInitializer;
    if (customInitializer != null) {
      await customInitializer();
      _initialized = true;
      return;
    }
    if (kIsWeb) {
      // Web 暂时不走本地缓存——上层 BookmarksNotifier 在 username 为空时
      // 直接返回空表，这里抛错是为了在被错误地引入到 Web 构建时尽早暴露。
      throw UnsupportedError(
        'AppDatabase 暂不支持 Web 平台：书签本地缓存仅在移动端与桌面端启用。',
      );
    }
    final directory = await getApplicationDocumentsDirectory();
    Hive.init(p.join(directory.path, 'hive'));
    _initialized = true;
  }

  static String _bookmarkBoxName(String accountId) {
    return _normalizeBoxName('$_bookmarkBoxPrefix${_sanitize(accountId)}');
  }

  static String _cloudBookmarkBoxName(String accountId, String backendCode) {
    return _normalizeBoxName(
      '$_cloudBookmarkBoxPrefix${_sanitize(backendCode)}_${_sanitize(accountId)}',
    );
  }

  static String _exportHistoryBoxName(String accountId) {
    return _normalizeBoxName('$_exportHistoryBoxPrefix${_sanitize(accountId)}');
  }

  static String _sanitize(String accountId) {
    // Hive box 名只允许字母/数字/下划线/连字符；把其它字符（如 @、空格、中文）
    // 替换为 `_`，避免某些平台底层文件系统不接受。
    return accountId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  }

  /// 仅供 [BookmarkCacheDao.clearAccount] 在删除账号后顺手释放句柄。
  static Future<void> closeBookmarkBox(String accountId) async {
    if (debugBoxFactory != null) return; // 测试自行管理生命周期
    await _closeBox(_bookmarkBoxName(accountId));
  }

  /// 释放某账号对应云端书签镜像 box 句柄。
  static Future<void> closeCloudBookmarkBox(
    String accountId,
    String backendCode,
  ) async {
    if (debugCloudBookmarkBoxFactory != null) return;
    await _closeBox(_cloudBookmarkBoxName(accountId, backendCode));
  }

  /// 释放某账号的导出历史 box 句柄。
  static Future<void> closeExportHistoryBox(String accountId) async {
    if (debugExportHistoryBoxFactory != null) return;
    await _closeBox(_exportHistoryBoxName(accountId));
  }

  /// 释放某账号的聊天列表缓存 box 句柄。
  static Future<void> closeChatCacheBox(String accountId) async {
    if (accountId.isEmpty) return;
    final rawTarget = _normalizeBoxName('$_chatCacheBoxPrefix$accountId');
    final sanitizedTarget = _normalizeBoxName(
      '$_chatCacheBoxPrefix${_sanitize(accountId)}',
    );
    await _closeBox(rawTarget);
    if (sanitizedTarget != rawTarget) {
      await _closeBox(sanitizedTarget);
    }
  }

  /// 判断 box 是否为按账号隔离的缓存 box（排除全局共享 box 如 `local_drafts`）。
  static bool _isAccountBoxName(String rawName) {
    final name = _normalizeBoxName(rawName);
    final coord = _coordinators[name];
    return coord?.ownerAccountId != null ||
        name.startsWith(_bookmarkBoxPrefix) ||
        name.startsWith(_cloudBookmarkBoxPrefix) ||
        name.startsWith(_exportHistoryBoxPrefix) ||
        name.startsWith(_chatCacheBoxPrefix);
  }

  /// 判断 box 是否归属于指定账号。
  static bool _belongsToAccount(String rawName, String accountId) {
    final name = _normalizeBoxName(rawName);
    final normalizedAccount = _normalizeAccountId(accountId);
    final owner = _coordinators[name]?.ownerAccountId;
    if (owner != null) {
      return owner == normalizedAccount;
    }
    final sanitizedLower = _normalizeAccountId(_sanitize(accountId));
    return name == _bookmarkBoxName(accountId) ||
        name == _exportHistoryBoxName(accountId) ||
        name == _normalizeBoxName('$_chatCacheBoxPrefix$accountId') ||
        name == _normalizeBoxName('$_chatCacheBoxPrefix${_sanitize(accountId)}') ||
        (name.startsWith(_cloudBookmarkBoxPrefix) &&
            name.endsWith('_$sanitizedLower'));
  }

  /// 关闭账号级已打开（及正在初始化/正在打开）的 Hive box（幂等、等待受保护原子区间完成、防并发抛 HiveError）。
  ///
  /// - [keepAccountId] 为 null（登出场景）：关闭全部账号级 box，保留全局共享 box；
  /// - [keepAccountId] 非空（切号场景）：仅关闭不属于该账号的旧账号 box。
  static Future<void> closeAccountBoxes({String? keepAccountId}) async {
    final normalizedKeep =
        (keepAccountId != null && keepAccountId.isNotEmpty)
            ? _normalizeAccountId(keepAccountId)
            : null;
    final candidates = List<String>.of(_coordinators.keys);
    final targets = <String>[
      for (final name in candidates)
        if (_isAccountBoxName(name) &&
            (normalizedKeep == null || !_belongsToAccount(name, normalizedKeep)))
          name,
    ];
    await Future.wait([for (final name in targets) _closeBox(name)]);
  }

  /// 关闭指定账号打开的全部账号级 Hive box（含书签、云书签镜像、导出历史、聊天缓存）。
  static Future<void> closeBoxesForAccount(String accountId) async {
    if (accountId.isEmpty) return;
    final candidates = <String>{
      ..._coordinators.keys,
      _bookmarkBoxName(accountId),
      _exportHistoryBoxName(accountId),
      _normalizeBoxName('$_chatCacheBoxPrefix$accountId'),
      _normalizeBoxName('$_chatCacheBoxPrefix${_sanitize(accountId)}'),
    };
    final targets = <String>[
      for (final name in candidates)
        if (_belongsToAccount(name, accountId)) name,
    ];
    await Future.wait([for (final name in targets) _closeBox(name)]);
  }

  static Future<void> _closeBox(String rawName) async {
    final name = _normalizeBoxName(rawName);
    final coord = _coordinators[name];
    if (coord == null) {
      if (Hive.isBoxOpen(name)) {
        try {
          await Hive.box<Map>(name).close();
        } on HiveError catch (e) {
          debugPrint('[AppDatabase] 关闭 box "$name" 时忽略 HiveError: $e');
        }
      }
      return;
    }

    final existingClose = coord.closing;
    if (existingClose != null) {
      await existingClose;
      return;
    }

    // 推进代际并立刻摘除缓存引用，使尚未完成的旧打开请求作废；
    // 底层 close() 会等待当前活跃的受保护 DAO 原子区间全部完成后再执行。
    coord.generation++;
    final cachedBox = coord.openBox;
    coord.openBox = null;

    final closing = () async {
      await coord.waitForActiveOps();

      final pendingOpen = coord.opening;
      Box<Map>? openedBox;
      if (pendingOpen != null) {
        try {
          openedBox = await pendingOpen;
        } catch (_) {
          // 打开本身已失败，无需再关
        }
      }

      final boxToClose = cachedBox ??
          openedBox ??
          (Hive.isBoxOpen(name) ? Hive.box<Map>(name) : null);
      if (boxToClose != null && boxToClose.isOpen) {
        try {
          await boxToClose.close();
        } on HiveError catch (e) {
          debugPrint('[AppDatabase] 关闭 box "$name" 时忽略 HiveError: $e');
        }
      }
    }();

    coord.closing = closing;
    try {
      await closing;
    } finally {
      if (identical(coord.closing, closing)) {
        coord.closing = null;
      }
      _maybeEvict(coord);
    }
  }
}
