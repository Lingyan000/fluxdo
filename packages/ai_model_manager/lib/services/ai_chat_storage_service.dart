import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/ai_chat_message.dart';
import '../models/ai_provider.dart';

/// AI 聊天记录持久化存储服务
///
/// 存储结构：
/// - `ai_chat_topic_sessions_{topicId}` — 某话题的会话列表（按 updatedAt 降序）
/// - `ai_chat_session_messages_{sessionId}` — 某会话的消息列表
/// - `ai_chat_all_sessions_index` — 全局会话索引（用于上限清理）
/// - `ai_chat_max_sessions` — 最大会话总数
/// - `ai_chat_title_model` — 标题生成模型 key
class AiChatStorageService {
  static const generatedImagesDirName = 'ai_generated_images';
  static final RegExp _generatedImageFileNamePattern = RegExp(
    r'^\d{10,16}_[0-9a-f]{8}\.(png|jpg|jpeg|webp|gif)$',
    caseSensitive: false,
  );
  static const _allSessionsIndexKey = 'ai_chat_all_sessions_index';
  static const _maxSessionsKey = 'ai_chat_max_sessions';
  static const _titleModelKey = 'ai_chat_title_model';
  static const _imagePromptOptimizerModelKey = 'ai_image_prompt_optimizer_model';
  static const _thinkingLevelKey = 'ai_thinking_level';
  static const _topicSessionsKeyPrefix = 'ai_chat_topic_sessions_';
  static const _sessionMessagesKeyPrefix = 'ai_chat_session_messages_';
  static const _defaultMaxSessions = 50;

  /// 进程内按 SharedPreferences 实例共享的串行互斥与路径保护协调器（弱引用 Expando，不造成静态泄漏），
  /// 避免多入口各自构造 `AiChatStorageService(prefs)` 时队列与受保护路径互不可见而竞态误删。
  static final Expando<_AiChatStorageCoordinator> _sharedCoordinators =
      Expando<_AiChatStorageCoordinator>('ai_chat_storage_coordinator');

  final SharedPreferences _prefs;
  final Future<Directory> Function()? _generatedImagesDirProvider;
  Directory? _cachedGeneratedImagesDir;
  late final _AiChatStorageCoordinator _coordinator;

  /// 仅供单测在候选扫描完成、真正执行删除前注入并发屏障。
  @visibleForTesting
  Future<void> Function(File file)? debugBeforeDeleteFile;

  /// 仅供单测注入受信任的系统根级别名映射（`逻辑前缀 -> 真实前缀`），
  /// 用于在 Windows/Linux 上复现 macOS `/var -> /private/var` 合法系统根级别名路径。
  @visibleForTesting
  Map<String, String>? debugTrustedSystemRootAliases;

  AiChatStorageService(
    this._prefs, {
    Directory? generatedImagesDir,
    Future<Directory> Function()? generatedImagesDirProvider,
  })  : _cachedGeneratedImagesDir = generatedImagesDir,
        _generatedImagesDirProvider = generatedImagesDirProvider {
    _coordinator =
        _sharedCoordinators[_prefs] ??= _AiChatStorageCoordinator();
  }

  /// 仅供单测等待当前共享互斥队列中所有已提交变更与清理任务排空。
  @visibleForTesting
  Future<void> debugWaitForPendingMutations() async {
    while (true) {
      final tail = _coordinator.mutationQueue;
      try {
        await tail;
      } catch (_) {
        // 忽略前序任务异常，仅等待队列推进
      }
      if (identical(_coordinator.mutationQueue, tail)) {
        break;
      }
    }
  }

  /// 判断文件名是否符合本包生成图片的命名规范（`<timestamp>_<hex8>.<ext>`）。
  static bool isGeneratedImageFileName(String fileName) {
    return _generatedImageFileNamePattern.hasMatch(fileName);
  }

  Future<T> _runExclusive<T>(Future<T> Function() action) {
    final coordinator = _coordinator;
    final previous = coordinator.mutationQueue;
    final completer = Completer<void>();
    coordinator.mutationQueue = completer.future;
    // 在同步入队瞬间即递增待执行计数，阻止同步清理在已排队写入落盘前插队竞态。
    coordinator.pendingMutationCount++;

    Future<T> run() async {
      try {
        try {
          await previous;
        } catch (_) {
          // 前序任务的异常由其调用方自行处理，不阻塞后续队列
        }
        return await action();
      } finally {
        coordinator.pendingMutationCount--;
        if (!completer.isCompleted) {
          completer.complete();
        }
      }
    }

    return run();
  }

  List<String> _acquireProtectedPaths(Iterable<String> rawPaths) {
    final refCounts = _coordinator.protectedPathRefCounts;
    final tokens = <String>[];
    for (final raw in rawPaths) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      tokens.add(trimmed);
      refCounts[trimmed] = (refCounts[trimmed] ?? 0) + 1;
      if (p.isAbsolute(trimmed)) {
        final normalized = p.canonicalize(trimmed);
        if (normalized != trimmed) {
          tokens.add(normalized);
          refCounts[normalized] = (refCounts[normalized] ?? 0) + 1;
        }
      }
    }
    return tokens;
  }

  void _releaseProtectedPaths(List<String> tokens) {
    final refCounts = _coordinator.protectedPathRefCounts;
    for (final token in tokens) {
      final count = refCounts[token];
      if (count == null || count <= 1) {
        refCounts.remove(token);
      } else {
        refCounts[token] = count - 1;
      }
    }
  }

  // ===== 最大会话数管理 =====

  /// 获取最大会话总数
  int getMaxSessions() {
    return _prefs.getInt(_maxSessionsKey) ?? _defaultMaxSessions;
  }

  /// 设置最大会话总数
  Future<void> setMaxSessions(int value) async {
    await _runExclusive(() async {
      await _prefs.setInt(_maxSessionsKey, value);
      await _enforceLimitLocked();
    });
  }

  // ===== 标题生成模型 =====

  /// 获取标题生成模型 key（providerId:modelId）
  String? getTitleModelKey() {
    return _prefs.getString(_titleModelKey);
  }

  /// 设置标题生成模型 key
  Future<void> setTitleModelKey(String? key) async {
    if (key == null) {
      await _prefs.remove(_titleModelKey);
    } else {
      await _prefs.setString(_titleModelKey, key);
    }
  }

  // ===== 图像 Prompt 优化模型 =====
  // 用于在调 image gen 模型前先用一个聊天模型把话题上下文+用户简短指令
  // 翻译成精炼的 image prompt（200 词内、视觉化、英文常见关键词）。

  String? getImagePromptOptimizerModelKey() {
    return _prefs.getString(_imagePromptOptimizerModelKey);
  }

  Future<void> setImagePromptOptimizerModelKey(String? key) async {
    if (key == null) {
      await _prefs.remove(_imagePromptOptimizerModelKey);
    } else {
      await _prefs.setString(_imagePromptOptimizerModelKey, key);
    }
  }

  // ===== 思考深度 =====

  static const _thinkingCustomBudgetKey = 'ai_thinking_custom_budget';

  ThinkingConfig getThinkingConfig() {
    final idx = _prefs.getInt(_thinkingLevelKey);
    final level = (idx != null && idx >= 0 && idx < ThinkingLevel.values.length)
        ? ThinkingLevel.values[idx]
        : ThinkingLevel.off;
    final budget = _prefs.getInt(_thinkingCustomBudgetKey) ?? 8192;
    return ThinkingConfig(level: level, customBudget: budget);
  }

  Future<void> setThinkingConfig(ThinkingConfig config) async {
    await _prefs.setInt(_thinkingLevelKey, config.level.index);
    await _prefs.setInt(_thinkingCustomBudgetKey, config.customBudget);
  }

  // ===== 话题会话列表操作 =====

  /// 获取某话题的所有会话（按 updatedAt 降序）
  List<AiChatSession> getTopicSessions(int topicId) {
    final raw = _prefs.getString('$_topicSessionsKeyPrefix$topicId');
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .map((e) => AiChatSession.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// 保存某话题的会话列表
  Future<void> _saveTopicSessions(
      int topicId, List<AiChatSession> sessions) async {
    final json = sessions.map((s) => s.toJson()).toList();
    await _prefs.setString(
        '$_topicSessionsKeyPrefix$topicId', jsonEncode(json));
  }

  // ===== 会话消息操作 =====

  /// 加载某会话的消息
  List<AiChatMessage> loadSessionMessages(String sessionId) {
    final raw = _prefs.getString('$_sessionMessagesKeyPrefix$sessionId');
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .map((e) => AiChatMessage.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// 保存某会话的消息，并更新会话索引
  Future<void> saveSessionMessages(
    int topicId,
    String sessionId,
    List<AiChatMessage> messages, {
    String? topicTitle,
  }) async {
    // 仅过滤出实际会被持久化的已完成消息；绝不将即将被丢弃的 streaming/sending
    // 临时 partial 附件登记进受保护路径表，避免 autoDispose 销毁时阻塞临时图清理。
    final toSave = messages
        .where(
          (m) =>
              m.status != MessageStatus.streaming &&
              m.status != MessageStatus.sending,
        )
        .toList(growable: false);
    final persistablePaths = extractLocalPaths(toSave);
    final protectedTokens = _acquireProtectedPaths(persistablePaths);
    try {
      await _runExclusive(
        () => _saveSessionMessagesLocked(
          topicId,
          sessionId,
          toSave,
          persistablePaths: persistablePaths,
          topicTitle: topicTitle,
        ),
      );
    } finally {
      _releaseProtectedPaths(protectedTokens);
    }
  }

  Future<void> _saveSessionMessagesLocked(
    int topicId,
    String sessionId,
    List<AiChatMessage> toSave, {
    required Set<String> persistablePaths,
    String? topicTitle,
  }) async {
    final previousPaths = extractLocalPaths(loadSessionMessages(sessionId));

    if (toSave.isEmpty) {
      await _deleteSessionLocked(topicId, sessionId);
      return;
    }

    // 保存消息
    final json = toSave.map((m) => m.toJson()).toList();
    await _prefs.setString(
        '$_sessionMessagesKeyPrefix$sessionId', jsonEncode(json));

    // 更新话题会话列表
    final sessions = getTopicSessions(topicId);
    final now = DateTime.now();
    final existingIndex = sessions.indexWhere((s) => s.id == sessionId);
    if (existingIndex >= 0) {
      // 更新时间并移到最前面
      final updated = sessions[existingIndex].copyWith(updatedAt: now);
      sessions.removeAt(existingIndex);
      sessions.insert(0, updated);
    } else {
      // 新会话，插入最前面
      sessions.insert(
          0, AiChatSession(id: sessionId, createdAt: now, updatedAt: now));
    }
    await _saveTopicSessions(topicId, sessions);

    // 更新全局索引
    await _updateGlobalIndex(topicId, sessionId, topicTitle: topicTitle);

    // 检查上限
    await _enforceLimitLocked();

    // 清理被覆写/移除的旧消息所引用、且不再被任何会话引用的生成图
    final removedPaths = previousPaths.difference(persistablePaths);
    if (removedPaths.isNotEmpty) {
      await _cleanupUnreferencedGeneratedImagesLocked(
        removedPaths,
        extraReferencedPaths: persistablePaths,
      );
    }
  }

  /// 更新会话标题
  Future<void> updateSessionTitle(
      int topicId, String sessionId, String title) async {
    await _runExclusive(() async {
      final sessions = getTopicSessions(topicId);
      final index = sessions.indexWhere((s) => s.id == sessionId);
      if (index < 0) return;

      sessions[index] = sessions[index].copyWith(title: title);
      await _saveTopicSessions(topicId, sessions);
    });
  }

  /// 删除某个会话
  Future<void> deleteSession(int topicId, String sessionId) async {
    await _runExclusive(() => _deleteSessionLocked(topicId, sessionId));
  }

  Future<void> _deleteSessionLocked(
    int topicId,
    String sessionId, {
    Iterable<String> extraReferencedPaths = const [],
  }) async {
    final removedPaths = extractLocalPaths(loadSessionMessages(sessionId));

    // 删除消息
    await _prefs.remove('$_sessionMessagesKeyPrefix$sessionId');

    // 从话题会话列表中移除
    final sessions = getTopicSessions(topicId);
    sessions.removeWhere((s) => s.id == sessionId);
    if (sessions.isEmpty) {
      await _prefs.remove('$_topicSessionsKeyPrefix$topicId');
    } else {
      await _saveTopicSessions(topicId, sessions);
    }

    // 从全局索引中移除
    await _removeFromGlobalIndex(sessionId);

    if (removedPaths.isNotEmpty) {
      await _cleanupUnreferencedGeneratedImagesLocked(
        removedPaths,
        extraReferencedPaths: extraReferencedPaths,
      );
    }
  }

  /// 删除某话题的所有会话
  Future<void> deleteAllTopicSessions(int topicId) async {
    await _runExclusive(() => _deleteAllTopicSessionsLocked(topicId));
  }

  Future<void> _deleteAllTopicSessionsLocked(int topicId) async {
    final sessions = getTopicSessions(topicId);
    final removedPaths = <String>{};
    for (final session in sessions) {
      removedPaths.addAll(extractLocalPaths(loadSessionMessages(session.id)));
      await _prefs.remove('$_sessionMessagesKeyPrefix${session.id}');
      await _removeFromGlobalIndex(session.id);
    }
    await _prefs.remove('$_topicSessionsKeyPrefix$topicId');

    if (removedPaths.isNotEmpty) {
      await _cleanupUnreferencedGeneratedImagesLocked(removedPaths);
    }
  }

  /// 删除所有话题的所有会话
  Future<void> deleteAllSessions() async {
    await _runExclusive(_deleteAllSessionsLocked);
  }

  Future<void> _deleteAllSessionsLocked() async {
    final index = _loadGlobalIndex();
    final topicIds = <int>{};
    final removedPaths = <String>{};

    for (final item in index) {
      final sessionId = item['sessionId'] as String;
      final topicId = item['topicId'] as int;
      removedPaths.addAll(extractLocalPaths(loadSessionMessages(sessionId)));
      await _prefs.remove('$_sessionMessagesKeyPrefix$sessionId');
      topicIds.add(topicId);
    }

    for (final topicId in topicIds) {
      await _prefs.remove('$_topicSessionsKeyPrefix$topicId');
    }

    await _prefs.remove(_allSessionsIndexKey);

    if (removedPaths.isNotEmpty) {
      await _cleanupUnreferencedGeneratedImagesLocked(removedPaths);
    }
  }

  // ===== 全局索引与上限管理 =====

  /// 获取所有话题的会话分组列表（按最新更新时间降序）
  List<TopicSessionGroup> getAllTopicsWithSessions() {
    final index = _loadGlobalIndex();
    // 按 topicId 分组，保持顺序
    final topicOrder = <int>[];
    final topicTitles = <int, String?>{};
    final topicSessionIds = <int, List<String>>{};

    for (final item in index) {
      final topicId = item['topicId'] as int;
      final topicTitle = item['topicTitle'] as String?;
      if (!topicOrder.contains(topicId)) {
        topicOrder.add(topicId);
        topicTitles[topicId] = topicTitle;
      }
      // 更新为最新的标题
      if (topicTitle != null) {
        topicTitles[topicId] = topicTitle;
      }
      topicSessionIds.putIfAbsent(topicId, () => []);
    }

    final result = <TopicSessionGroup>[];
    for (final topicId in topicOrder) {
      final sessions = getTopicSessions(topicId);
      if (sessions.isNotEmpty) {
        result.add(TopicSessionGroup(
          topicId: topicId,
          topicTitle: topicTitles[topicId],
          sessions: sessions,
        ));
      }
    }
    return result;
  }

  /// 获取全局会话总数
  int getTotalSessionCount() {
    return _loadGlobalIndex().length;
  }

  /// 全局会话索引结构: [{topicId, topicTitle?, sessionId, updatedAt}]
  List<Map<String, dynamic>> _loadGlobalIndex() {
    final raw = _prefs.getString(_allSessionsIndexKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list.cast<Map<String, dynamic>>();
    } catch (_) {
      return [];
    }
  }

  Future<void> _saveGlobalIndex(List<Map<String, dynamic>> index) async {
    await _prefs.setString(_allSessionsIndexKey, jsonEncode(index));
  }

  /// 更新全局索引（将指定会话移到最前面）
  Future<void> _updateGlobalIndex(
    int topicId,
    String sessionId, {
    String? topicTitle,
  }) async {
    final index = _loadGlobalIndex();
    // 获取旧记录中的 topicTitle（如果本次没传入的话保留旧值）
    if (topicTitle == null) {
      final old = index.where((e) => e['topicId'] == topicId).firstOrNull;
      topicTitle = old?['topicTitle'] as String?;
    }
    index.removeWhere((e) => e['sessionId'] == sessionId);
    index.insert(0, {
      'topicId': topicId,
      'sessionId': sessionId,
      if (topicTitle != null) 'topicTitle': topicTitle,
      'updatedAt': DateTime.now().toIso8601String(),
    });
    await _saveGlobalIndex(index);
  }

  /// 从全局索引中移除
  Future<void> _removeFromGlobalIndex(String sessionId) async {
    final index = _loadGlobalIndex();
    index.removeWhere((e) => e['sessionId'] == sessionId);
    await _saveGlobalIndex(index);
  }

  /// 当全局会话总数超过上限时，删除最旧的会话
  Future<void> enforceLimit() async {
    await _runExclusive(_enforceLimitLocked);
  }

  Future<void> _enforceLimitLocked() async {
    final index = _loadGlobalIndex();
    final maxSessions = getMaxSessions();

    if (index.length <= maxSessions) return;

    // index 按 updatedAt 降序排列，删除尾部多余的
    final toRemove = index.sublist(maxSessions);
    final removedPaths = <String>{};
    for (final item in toRemove) {
      final topicId = item['topicId'] as int;
      final sessionId = item['sessionId'] as String;

      removedPaths.addAll(extractLocalPaths(loadSessionMessages(sessionId)));

      // 删除消息
      await _prefs.remove('$_sessionMessagesKeyPrefix$sessionId');

      // 从话题会话列表中移除
      final sessions = getTopicSessions(topicId);
      sessions.removeWhere((s) => s.id == sessionId);
      if (sessions.isEmpty) {
        await _prefs.remove('$_topicSessionsKeyPrefix$topicId');
      } else {
        await _saveTopicSessions(topicId, sessions);
      }
    }

    // 只保留上限内的索引
    final kept = index.sublist(0, maxSessions);
    await _saveGlobalIndex(kept);

    if (removedPaths.isNotEmpty) {
      await _cleanupUnreferencedGeneratedImagesLocked(removedPaths);
    }
  }

  // ===== AI 生成图孤儿文件清理 =====

  /// 提取消息列表中所有附件的本地路径。
  static Set<String> extractLocalPaths(Iterable<AiChatMessage> messages) {
    final paths = <String>{};
    for (final msg in messages) {
      final attachments = msg.attachments;
      if (attachments == null || attachments.isEmpty) continue;
      for (final att in attachments) {
        final path = att.localPath;
        if (path != null && path.isNotEmpty) {
          paths.add(path);
        }
      }
    }
    return paths;
  }

  /// 预热并缓存专属生成图目录，便于后续中断/取消路径同步完成边界校验与清理。
  Future<void> warmUpGeneratedImagesDir() async {
    await _resolveGeneratedImagesDir();
  }

  /// 异步安全清理不再被任何剩余会话引用的 `ai_generated_images/` 本地文件。
  ///
  /// 严格限制仅删除专属生成图真实目录直接顶层内、符合本包生成图命名规范的普通文件
  /// （含根目录/父目录/文件非符号链接与路径归一化校验），绝不误删用户相册或其他目录文件，
  /// 也绝不删除仍被其他会话、并发保存或 [extraReferencedPaths] 引用的文件。
  Future<void> cleanupUnreferencedGeneratedImages(
    Iterable<String> candidatePaths, {
    Iterable<String> extraReferencedPaths = const [],
  }) async {
    final candidates = candidatePaths
        .where((path) => path.trim().isNotEmpty)
        .toList();
    if (candidates.isEmpty) return;

    await _runExclusive(
      () => _cleanupUnreferencedGeneratedImagesLocked(
        candidates,
        extraReferencedPaths: extraReferencedPaths,
      ),
    );
  }

  Future<void> _cleanupUnreferencedGeneratedImagesLocked(
    Iterable<String> candidatePaths, {
    Iterable<String> extraReferencedPaths = const [],
  }) async {
    final candidates = candidatePaths
        .where((path) => path.trim().isNotEmpty)
        .toList();
    if (candidates.isEmpty) return;

    final managedDir = await _resolveGeneratedImagesDir();
    if (managedDir == null) return;
    await _deleteUnreferencedInDirAsyncLocked(
      managedDir,
      candidates,
      extraReferencedPaths: extraReferencedPaths,
    );
  }

  /// 同步优先清理未引用的临时生成图：若当前无在途异步写入/清理且专属目录已缓存则
  /// 立即同步删除，否则排队进入串行互斥队列异步清理（不抛异常，不阻塞调用方）。
  void cleanupUnreferencedGeneratedImagesImmediate(
    Iterable<String> candidatePaths, {
    Iterable<String> extraReferencedPaths = const [],
  }) {
    final candidates = candidatePaths
        .where((path) => path.trim().isNotEmpty)
        .toList();
    if (candidates.isEmpty) return;

    final cachedDir = _cachedGeneratedImagesDir;
    if (cachedDir != null && _coordinator.pendingMutationCount == 0) {
      _deleteUnreferencedInDirSync(
        cachedDir,
        candidates,
        extraReferencedPaths: extraReferencedPaths,
      );
      return;
    }

    unawaited(
      cleanupUnreferencedGeneratedImages(
        candidates,
        extraReferencedPaths: extraReferencedPaths,
      ),
    );
  }

  Future<Directory?> _resolveGeneratedImagesDir() async {
    final cached = _cachedGeneratedImagesDir;
    if (cached != null) return cached;
    try {
      final override = _generatedImagesDirProvider;
      final dir = override != null
          ? await override()
          : Directory(
              p.join(
                (await getApplicationDocumentsDirectory()).path,
                generatedImagesDirName,
              ),
            );
      _cachedGeneratedImagesDir = dir;
      return dir;
    } catch (_) {
      return null;
    }
  }

  Map<String, File> _findDeletableManagedFiles(
    ({String logicalRoot, String resolvedRoot}) roots,
    Iterable<String> candidatePaths, {
    required Iterable<String> extraReferencedPaths,
  }) {
    final managedCandidates = <String, File>{};
    for (final rawPath in candidatePaths) {
      final resolved = _resolveSafeManagedFile(rawPath, roots);
      if (resolved != null) {
        managedCandidates[resolved.key] = resolved.file;
      }
    }
    if (managedCandidates.isEmpty) return const {};

    final referencedKeys = _collectAllReferencedKeys(
      roots,
      extraReferencedPaths: extraReferencedPaths,
    );
    managedCandidates.removeWhere((key, _) => referencedKeys.contains(key));
    return managedCandidates;
  }

  Future<void> _deleteUnreferencedInDirAsyncLocked(
    Directory managedDir,
    Iterable<String> candidatePaths, {
    required Iterable<String> extraReferencedPaths,
  }) async {
    final roots = _resolveSafeManagedRoots(managedDir);
    if (roots == null) return;
    final toDelete = _findDeletableManagedFiles(
      roots,
      candidatePaths,
      extraReferencedPaths: extraReferencedPaths,
    );
    for (final entry in toDelete.entries) {
      final key = entry.key;
      final file = entry.value;
      try {
        final hook = debugBeforeDeleteFile;
        if (hook != null) {
          await hook(file);
        }
        // 在同一个无 await 的同步段内完成目录/祖先安全性复核、最新引用与共享保护表复核
        // 及同步 deleteSync()，杜绝复核与删除之间再次让出执行权引发的目录掉包 TOCTOU 窗口。
        final latestRoots = _resolveSafeManagedRoots(managedDir);
        if (latestRoots == null) return;
        final latestReferenced = _collectAllReferencedKeys(
          latestRoots,
          extraReferencedPaths: extraReferencedPaths,
        );
        if (latestReferenced.contains(key)) continue;
        final revalidated = _resolveSafeManagedFile(file.path, latestRoots);
        if (revalidated == null || latestReferenced.contains(revalidated.key)) {
          continue;
        }
        revalidated.file.deleteSync();
      } on PathNotFoundException {
        // 文件已不存在，静默跳过
      } on FileSystemException {
        // 清理失败静默忽略，避免影响主流程
      } catch (_) {
        // 清理失败静默忽略，避免影响主流程
      }
    }
  }

  void _deleteUnreferencedInDirSync(
    Directory managedDir,
    Iterable<String> candidatePaths, {
    required Iterable<String> extraReferencedPaths,
  }) {
    final roots = _resolveSafeManagedRoots(managedDir);
    if (roots == null) return;
    final toDelete = _findDeletableManagedFiles(
      roots,
      candidatePaths,
      extraReferencedPaths: extraReferencedPaths,
    );
    for (final file in toDelete.values) {
      try {
        file.deleteSync();
      } on PathNotFoundException {
        // 文件已不存在，静默跳过
      } on FileSystemException {
        // 清理失败静默忽略，避免影响主流程
      } catch (_) {
        // 清理失败静默忽略，避免影响主流程
      }
    }
  }

  /// 校验专属生成图目录自身及向上的全部祖先路径段均为真实目录（非符号链接/重解析点）。
  ///
  /// 仅放行明确受信任的平台系统根级别名（例如 macOS/iOS `/var -> /private/var`），
  /// 其余任意一级（根目录、直接父目录、祖父目录或更高祖先）若发生符号链接重定向，
  /// 一律返回 null 拒绝任何自动删除。
  ({String logicalRoot, String resolvedRoot})? _resolveSafeManagedRoots(
    Directory managedDir,
  ) {
    try {
      // 必须先去掉尾部路径分隔符再执行 lstat，避免 POSIX 上 `link/` 跟随符号链接。
      final normalizedRaw = p.normalize(p.absolute(managedDir.path));
      final segmentsToCheck = <String>[];
      var current = normalizedRaw;
      while (true) {
        final parent = p.dirname(current);
        if (parent == current) break;
        segmentsToCheck.add(current);
        current = parent;
      }
      if (segmentsToCheck.isEmpty) return null;

      for (var i = 0; i < segmentsToCheck.length; i++) {
        final segment = segmentsToCheck[i];
        final isLink =
            FileSystemEntity.isLinkSync(segment) || Link(segment).existsSync();
        final type = FileSystemEntity.typeSync(segment, followLinks: false);
        if (isLink || type != FileSystemEntityType.directory) {
          // 受管目录自身（i == 0）绝不允许为符号链接；
          // 祖先段仅当命中受信任的系统根级别名时才允许放行。
          if (i == 0 || !_isTrustedSystemRootAlias(segment)) {
            return null;
          }
        }
      }

      final logicalRoot = p.canonicalize(normalizedRaw);
      final resolvedRoot = p.canonicalize(
        Directory(normalizedRaw).resolveSymbolicLinksSync(),
      );
      // 即使经过受信任系统根级别名，真实目录末端名称仍与逻辑名称一致。
      if (!p.equals(p.basename(logicalRoot), p.basename(resolvedRoot))) {
        return null;
      }
      return (logicalRoot: logicalRoot, resolvedRoot: resolvedRoot);
    } catch (_) {
      return null;
    }
  }

  bool _isTrustedSystemRootAlias(String segment) {
    final normalized = p.canonicalize(segment);
    final testAliases = debugTrustedSystemRootAliases;
    if (testAliases != null) {
      for (final entry in testAliases.entries) {
        if (p.equals(p.canonicalize(entry.key), normalized)) {
          try {
            final resolved = p.canonicalize(
              Directory(segment).resolveSymbolicLinksSync(),
            );
            return p.equals(p.canonicalize(entry.value), resolved);
          } catch (_) {
            return false;
          }
        }
      }
    }

    // 仅放行 Apple 平台根下第一级已知系统只读别名（绝不放行用户目录内任何符号链接）。
    if (Platform.isMacOS || Platform.isIOS) {
      const trustedAppleAliases = <String, String>{
        '/var': '/private/var',
        '/tmp': '/private/tmp',
        '/etc': '/private/etc',
      };
      final expectedTarget = trustedAppleAliases[normalized];
      if (expectedTarget != null) {
        try {
          final resolved = p.canonicalize(
            Directory(segment).resolveSymbolicLinksSync(),
          );
          return p.equals(expectedTarget, resolved);
        } catch (_) {
          return false;
        }
      }
    }
    return false;
  }

  ({String key, File file})? _resolveSafeManagedFile(
    String rawPath,
    ({String logicalRoot, String resolvedRoot}) roots,
  ) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty || !p.isAbsolute(trimmed)) return null;
    try {
      final normalized = p.canonicalize(trimmed);
      final parent = p.dirname(normalized);
      final inManagedTopLevel =
          p.equals(parent, roots.logicalRoot) ||
          p.equals(parent, roots.resolvedRoot);
      // 严格限定仅位于专属目录直接顶层，杜绝子目录与路径穿越。
      if (!inManagedTopLevel) return null;

      // 仅允许清理符合本包生成图命名规范的文件，避免误删用户手工放入的普通照片。
      final logicalName = p.basename(normalized);
      if (!isGeneratedImageFileName(logicalName)) return null;

      if (FileSystemEntity.isLinkSync(normalized) ||
          Link(normalized).existsSync()) {
        return null;
      }
      final entityType = FileSystemEntity.typeSync(
        normalized,
        followLinks: false,
      );
      // 仅允许删除普通文件，绝不删除目录或跟随符号链接删除目录外文件。
      if (entityType != FileSystemEntityType.file) return null;

      final file = File(normalized);
      final resolvedCanonical = p.canonicalize(file.resolveSymbolicLinksSync());
      if (!p.equals(p.dirname(resolvedCanonical), roots.resolvedRoot)) {
        return null;
      }
      if (!p.equals(p.basename(resolvedCanonical), logicalName)) {
        return null;
      }
      return (key: resolvedCanonical, file: file);
    } catch (_) {
      return null;
    }
  }

  String? _canonicalReferenceKey(
    String rawPath,
    ({String logicalRoot, String resolvedRoot}) roots,
  ) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty || !p.isAbsolute(trimmed)) return null;
    try {
      final normalized = p.canonicalize(trimmed);
      final parent = p.dirname(normalized);
      final inManagedTopLevel =
          p.equals(parent, roots.logicalRoot) ||
          p.equals(parent, roots.resolvedRoot);
      if (!inManagedTopLevel) return null;
      final entityType = FileSystemEntity.typeSync(
        normalized,
        followLinks: false,
      );
      if (entityType == FileSystemEntityType.file) {
        return p.canonicalize(File(normalized).resolveSymbolicLinksSync());
      }
      return p.canonicalize(p.join(roots.resolvedRoot, p.basename(normalized)));
    } catch (_) {
      return null;
    }
  }

  Set<String> _collectAllReferencedKeys(
    ({String logicalRoot, String resolvedRoot}) roots, {
    required Iterable<String> extraReferencedPaths,
  }) {
    final keys = <String>{};

    void recordPath(String rawPath) {
      final key = _canonicalReferenceKey(rawPath, roots);
      if (key != null) keys.add(key);
    }

    for (final prefsKey in _prefs.getKeys()) {
      if (!prefsKey.startsWith(_sessionMessagesKeyPrefix)) continue;
      final sessionId = prefsKey.substring(_sessionMessagesKeyPrefix.length);
      for (final path in extractLocalPaths(loadSessionMessages(sessionId))) {
        recordPath(path);
      }
    }
    for (final path in extraReferencedPaths) {
      recordPath(path);
    }
    for (final path in _coordinator.protectedPathRefCounts.keys) {
      recordPath(path);
    }
    return keys;
  }
}

class _AiChatStorageCoordinator {
  Future<void> mutationQueue = Future<void>.value();
  int pendingMutationCount = 0;
  final Map<String, int> protectedPathRefCounts = {};
}
