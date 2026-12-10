import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, VoidCallback, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:flutter_riverpod/legacy.dart';
import 'package:uuid/uuid.dart';

import '../l10n/ai_l10n.dart';
import '../models/ai_chat_attachment.dart';
import '../models/ai_provider.dart';
import '../models/ai_chat_message.dart';
import '../models/prompt_preset.dart';
import '../services/ai_chat_service.dart';
import '../services/ai_chat_storage_service.dart';
import '../services/ai_package_logger.dart';
import '../services/ai_stream_http_client.dart';
import '../services/dio_http_bridge.dart';
import 'ai_provider_providers.dart';

const _lastUsedAiAssistantModelKey = 'ai_assistant_last_model';
const _favoriteAiModelKeys = 'ai_favorite_model_keys';
// 文本 / 图像两种模式各自的"上次使用模型"key。
// 用户切换模式时聊天页会自动应用对应 mode 的模型，不再让两种模式互相覆盖。
const _lastUsedTextAiModelKey = 'ai_assistant_last_text_model';
const _lastUsedImageAiModelKey = 'ai_assistant_last_image_model';

String buildAiModelKey(String providerId, String modelId) =>
    '$providerId:$modelId';

({String providerId, String modelId})? parseAiModelKey(String? key) {
  if (key == null || key.isEmpty) return null;
  final parts = key.split(':');
  if (parts.length < 2) return null;
  return (
    providerId: parts.first,
    modelId: parts.sublist(1).join(':'),
  );
}

({AiProvider provider, AiModel model})? _findAiModelByKey(
  List<({AiProvider provider, AiModel model})> all,
  String? key,
) {
  final parsed = parseAiModelKey(key);
  if (parsed == null) return null;

  for (final item in all) {
    if (item.provider.id == parsed.providerId &&
        item.model.id == parsed.modelId) {
      return item;
    }
  }
  return null;
}

/// 所有可用的 AI 模型列表（供应商 + 模型）
final allAvailableAiModelsProvider =
    Provider<List<({AiProvider provider, AiModel model})>>(
  (ref) {
    final providers = ref.watch(aiProviderListProvider);
    final result = <({AiProvider provider, AiModel model})>[];
    for (final provider in providers) {
      for (final model in provider.models) {
        if (model.enabled) {
          result.add((provider: provider, model: model));
        }
      }
    }
    return result;
  },
);

/// 默认/首选的 AI 模型（通用）
///
/// 取通用 default key；找不到时退到 allModels.first。
final defaultAiModelProvider =
    Provider<({AiProvider provider, AiModel model})?>(
  (ref) {
    final all = ref.watch(allAvailableAiModelsProvider);
    if (all.isEmpty) return null;

    final defaultKey = ref.watch(defaultAiModelKeyProvider);
    return _findAiModelByKey(all, defaultKey) ?? all.first;
  },
);

/// 文本模式默认模型
///
/// 优先级：用户设的文本默认 → 通用默认（如果其 modality 是 text）→
/// allModels 中第一个含 text output 的模型
final defaultTextAiModelProvider =
    Provider<({AiProvider provider, AiModel model})?>(
  (ref) {
    final all = ref.watch(allAvailableAiModelsProvider);
    if (all.isEmpty) return null;
    final key = ref.watch(defaultTextAiModelKeyProvider);
    final explicit = _findAiModelByKey(all, key);
    if (explicit != null) return explicit;
    final generic = ref.watch(defaultAiModelProvider);
    if (generic != null && generic.model.output.contains(Modality.text)) {
      return generic;
    }
    for (final m in all) {
      if (m.model.output.contains(Modality.text)) return m;
    }
    return null;
  },
);

/// 图像模式默认模型
final defaultImageAiModelProvider =
    Provider<({AiProvider provider, AiModel model})?>(
  (ref) {
    final all = ref.watch(allAvailableAiModelsProvider);
    if (all.isEmpty) return null;
    final key = ref.watch(defaultImageAiModelKeyProvider);
    final explicit = _findAiModelByKey(all, key);
    if (explicit != null) return explicit;
    final generic = ref.watch(defaultAiModelProvider);
    if (generic != null && generic.model.output.contains(Modality.image)) {
      return generic;
    }
    for (final m in all) {
      if (m.model.output.contains(Modality.image)) return m;
    }
    return null;
  },
);

/// AI 助手上次使用的模型 key（providerId:modelId）
final lastUsedAiAssistantModelKeyProvider = StateProvider<String?>((ref) {
  final prefs = ref.watch(aiSharedPreferencesProvider);
  return prefs.getString(_lastUsedAiAssistantModelKey);
});

/// 收藏模型 key 列表，按最近收藏在前排序。
final favoriteAiModelKeysProvider = StateProvider<List<String>>((ref) {
  final prefs = ref.watch(aiSharedPreferencesProvider);
  return prefs.getStringList(_favoriteAiModelKeys) ?? const [];
});

/// 全量收藏模型列表，保持持久化顺序，不按模式过滤。
final allFavoriteAiModelsProvider =
    Provider<List<({AiProvider provider, AiModel model})>>((ref) {
  final all = ref.watch(allAvailableAiModelsProvider);
  final keys = ref.watch(favoriteAiModelKeysProvider);

  return [
    for (final key in keys)
      if (_findAiModelByKey(all, key) case final item?) item,
  ];
});

/// 当前模式下可见的收藏模型列表。
final favoriteAiModelsProvider =
    Provider.family<List<({AiProvider provider, AiModel model})>, PromptType>(
        (ref, mode) {
  final favorites = ref.watch(allFavoriteAiModelsProvider);
  bool matchesMode(AiModel model) => mode == PromptType.image
      ? model.output.contains(Modality.image)
      : model.output.contains(Modality.text);

  return [
    for (final item in favorites)
      if (matchesMode(item.model)) item,
  ];
});

List<String> nextFavoriteAiModelKeys(List<String> current, String key) {
  final next = [...current];
  if (next.contains(key)) {
    next.removeWhere((value) => value == key);
  } else {
    next
      ..removeWhere((value) => value == key)
      ..insert(0, key);
  }
  return next;
}

List<String> reorderFavoriteAiModelKeyOrder(
  List<String> current,
  List<String> orderedKeys,
) {
  final currentSet = current.toSet();
  final nextOrdered = <String>[];
  final seen = <String>{};

  for (final key in orderedKeys) {
    if (currentSet.contains(key) && seen.add(key)) {
      nextOrdered.add(key);
    }
  }

  final reorderedSet = nextOrdered.toSet();
  return [
    ...nextOrdered,
    for (final key in current)
      if (!reorderedSet.contains(key)) key,
  ];
}

Future<void> toggleFavoriteAiModel(
  WidgetRef ref,
  String providerId,
  String modelId,
) async {
  final prefs = ref.read(aiSharedPreferencesProvider);
  final key = buildAiModelKey(providerId, modelId);
  final next = nextFavoriteAiModelKeys(
    ref.read(favoriteAiModelKeysProvider),
    key,
  );
  await prefs.setStringList(_favoriteAiModelKeys, next);
  ref.read(favoriteAiModelKeysProvider.notifier).state = next;
}

Future<void> reorderFavoriteAiModelKeys(
  WidgetRef ref,
  List<String> orderedKeys,
) async {
  final prefs = ref.read(aiSharedPreferencesProvider);
  final next = reorderFavoriteAiModelKeyOrder(
    ref.read(favoriteAiModelKeysProvider),
    orderedKeys,
  );
  await prefs.setStringList(_favoriteAiModelKeys, next);
  ref.read(favoriteAiModelKeysProvider.notifier).state = next;
}

/// AI 助手上次使用的模型
final lastUsedAiAssistantModelProvider =
    Provider<({AiProvider provider, AiModel model})?>(
  (ref) {
    final all = ref.watch(allAvailableAiModelsProvider);
    if (all.isEmpty) return null;

    final lastUsedKey = ref.watch(lastUsedAiAssistantModelKeyProvider);
    return _findAiModelByKey(all, lastUsedKey);
  },
);

/// 设置 AI 助手上次使用的模型
///
/// 同时把模型写到对应模式（text/image）的"上次使用"key，
/// 让用户切换模式时能自动恢复上次该模式的模型。
Future<void> setLastUsedAiAssistantModel(
  WidgetRef ref,
  String providerId,
  String modelId, {
  /// 模型属于的模式。null = 不区分模式（仅写通用 key，向后兼容）；
  /// 非 null = 同时写通用 key 和模式专属 key。
  ///
  /// 调用方一般用 `model.output.contains(Modality.image)` 判断后传入。
  bool? isImageMode,
}) async {
  final prefs = ref.read(aiSharedPreferencesProvider);
  final key = buildAiModelKey(providerId, modelId);
  await prefs.setString(_lastUsedAiAssistantModelKey, key);
  ref.read(lastUsedAiAssistantModelKeyProvider.notifier).state = key;
  if (isImageMode == true) {
    await prefs.setString(_lastUsedImageAiModelKey, key);
    ref.read(lastUsedImageAiModelKeyProvider.notifier).state = key;
  } else if (isImageMode == false) {
    await prefs.setString(_lastUsedTextAiModelKey, key);
    ref.read(lastUsedTextAiModelKeyProvider.notifier).state = key;
  }
}

/// 文本模式上次使用的模型 key
final lastUsedTextAiModelKeyProvider = StateProvider<String?>((ref) {
  final prefs = ref.watch(aiSharedPreferencesProvider);
  return prefs.getString(_lastUsedTextAiModelKey);
});

/// 文本模式上次使用的模型
final lastUsedTextAiModelProvider =
    Provider<({AiProvider provider, AiModel model})?>(
  (ref) {
    final all = ref.watch(allAvailableAiModelsProvider);
    if (all.isEmpty) return null;
    final key = ref.watch(lastUsedTextAiModelKeyProvider);
    return _findAiModelByKey(all, key);
  },
);

/// 图像模式上次使用的模型 key
final lastUsedImageAiModelKeyProvider = StateProvider<String?>((ref) {
  final prefs = ref.watch(aiSharedPreferencesProvider);
  return prefs.getString(_lastUsedImageAiModelKey);
});

/// 图像模式上次使用的模型
final lastUsedImageAiModelProvider =
    Provider<({AiProvider provider, AiModel model})?>(
  (ref) {
    final all = ref.watch(allAvailableAiModelsProvider);
    if (all.isEmpty) return null;
    final key = ref.watch(lastUsedImageAiModelKeyProvider);
    return _findAiModelByKey(all, key);
  },
);

/// 第一个可用的 AI 模型（向后兼容）
final firstAvailableAiModelProvider =
    Provider<({AiProvider provider, AiModel model})?>(
  (ref) => ref.watch(defaultAiModelProvider),
);

/// 是否有可用的 AI 模型
final hasAvailableAiModelProvider = Provider<bool>(
  (ref) => ref.watch(allAvailableAiModelsProvider).isNotEmpty,
);

/// 话题选中的 AI 模型（独立管理，避免切换时影响消息列表）
final topicSelectedAiModelProvider = StateProvider.autoDispose
    .family<({AiProvider provider, AiModel model})?, int>(
  (ref, topicId) => null, // null 表示使用记忆模型或默认模型
);

/// AI 聊天服务
final aiChatServiceProvider = Provider((ref) {
  final useAppNetwork = ref.watch(aiUseAppNetworkProvider);
  final adapterFactory = ref.watch(aiDioAdapterFactoryProvider);
  final enablePartialImages = ref.watch(aiPartialImagesProvider);
  final http.Client bridgedClient;
  if (useAppNetwork && adapterFactory != null) {
    bridgedClient = DioBackedHttpClient(adapterFactory());
  } else {
    // 默认也走 AiStreamHttpClient：原生 http.Client 在 iOS 真机上 idleTimeout
    // = 15s，模型 thinking 阶段会主动关连接导致「未收到 AI 回复」。
    bridgedClient = AiStreamHttpClient();
  }
  final service = AiChatService(
    bridgedClient: bridgedClient,
    enablePartialImages: enablePartialImages,
  );
  ref.onDispose(() => service.bridgedClient?.close());
  return service;
});

/// 单条 chat 请求用的 http.Client 工厂。
///
/// sendMessage 每次发请求时调一次 factory 产出可独立 close 的 client：
/// - 开「跟随应用网络配置」+ 主应用注入了 adapterFactory：返回
///   [DioBackedHttpClient]（每次包一份新 adapter，close 不影响其它请求）
/// - 否则：返回 [AiStreamHttpClient]（长 idleTimeout 的 dart:io 流式 client）
///
/// 直接 `http.Client()` 会绕过 [AiChatService.bridgedClient]，
/// 让走默认 baseUrl 的 provider（如 Gemini 必经 generativelanguage.googleapis.com）
/// 看不到应用代理设置；且原生 http.Client 在 iOS 真机上 idleTimeout 太短，
/// 长 thinking 阶段会被主动断开。
final aiRequestClientFactoryProvider = Provider<http.Client Function()>((ref) {
  final useAppNetwork = ref.watch(aiUseAppNetworkProvider);
  final adapterFactory = ref.watch(aiDioAdapterFactoryProvider);
  if (useAppNetwork && adapterFactory != null) {
    return () => DioBackedHttpClient(adapterFactory());
  }
  return AiStreamHttpClient.new;
});

/// 标题生成模型 key（providerId:modelId）
final aiTitleModelKeyProvider = StateProvider<String?>((ref) {
  final storageService = ref.watch(aiChatStorageServiceProvider);
  return storageService.getTitleModelKey();
});

/// 标题生成模型
final aiTitleModelProvider = Provider<({AiProvider provider, AiModel model})?>(
  (ref) {
    final all = ref.watch(allAvailableAiModelsProvider);
    if (all.isEmpty) return null;

    final key = ref.watch(aiTitleModelKeyProvider);
    return _findAiModelByKey(all, key);
  },
);

/// 设置标题生成模型
Future<void> setAiTitleModel(
    WidgetRef ref, String? providerId, String? modelId) async {
  final storageService = ref.read(aiChatStorageServiceProvider);
  if (providerId == null || modelId == null) {
    await storageService.setTitleModelKey(null);
    ref.read(aiTitleModelKeyProvider.notifier).state = null;
  } else {
    final key = '$providerId:$modelId';
    await storageService.setTitleModelKey(key);
    ref.read(aiTitleModelKeyProvider.notifier).state = key;
  }
}

/// 图像 prompt 优化模型 key（providerId:modelId）
/// 调 image gen 模型前先用这个聊天模型把话题上下文+用户简短指令
/// 翻译成精炼的 image prompt。未配置则降级直接拼接上下文。
final aiImagePromptOptimizerModelKeyProvider = StateProvider<String?>((ref) {
  final storageService = ref.watch(aiChatStorageServiceProvider);
  return storageService.getImagePromptOptimizerModelKey();
});

/// 图像 prompt 优化模型
final aiImagePromptOptimizerModelProvider =
    Provider<({AiProvider provider, AiModel model})?>(
  (ref) {
    final all = ref.watch(allAvailableAiModelsProvider);
    if (all.isEmpty) return null;
    final key = ref.watch(aiImagePromptOptimizerModelKeyProvider);
    return _findAiModelByKey(all, key);
  },
);

/// 设置图像 prompt 优化模型
Future<void> setAiImagePromptOptimizerModel(
    WidgetRef ref, String? providerId, String? modelId) async {
  final storageService = ref.read(aiChatStorageServiceProvider);
  if (providerId == null || modelId == null) {
    await storageService.setImagePromptOptimizerModelKey(null);
    ref.read(aiImagePromptOptimizerModelKeyProvider.notifier).state = null;
  } else {
    final key = '$providerId:$modelId';
    await storageService.setImagePromptOptimizerModelKey(key);
    ref.read(aiImagePromptOptimizerModelKeyProvider.notifier).state = key;
  }
}

/// 话题 AI 上下文范围（独立管理，避免切换时影响消息列表滚动）
final topicAiContextScopeProvider = StateProvider.autoDispose
    .family<ContextScope, int>((ref, topicId) => ContextScope.first5);

/// 话题 AI 聊天状态
class TopicAiChatState {
  final List<AiChatMessage> messages;
  final bool isGenerating;
  final String? currentSessionId;
  final List<AiChatSession> sessions;

  const TopicAiChatState({
    this.messages = const [],
    this.isGenerating = false,
    this.currentSessionId,
    this.sessions = const [],
  });

  TopicAiChatState copyWith({
    List<AiChatMessage>? messages,
    bool? isGenerating,
    String? currentSessionId,
    List<AiChatSession>? sessions,
  }) {
    return TopicAiChatState(
      messages: messages ?? this.messages,
      isGenerating: isGenerating ?? this.isGenerating,
      currentSessionId: currentSessionId ?? this.currentSessionId,
      sessions: sessions ?? this.sessions,
    );
  }
}

/// 当前流式生成消息的轻量增量快照（独立于整份历史消息列表）。
///
/// 供 UI 正在流式输出的单个消息气泡通过 [TopicAiChatNotifier.streamingContentListenable]
/// 局部订阅，避免节流周期每次 flush 都拷贝整份历史消息列表并触发所有历史气泡重建。
class AiChatStreamingSnapshot {
  final String messageId;
  final String content;
  final String? thinkingContent;

  const AiChatStreamingSnapshot({
    required this.messageId,
    required this.content,
    this.thinkingContent,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AiChatStreamingSnapshot &&
          other.messageId == messageId &&
          other.content == content &&
          other.thinkingContent == thinkingContent;

  @override
  int get hashCode => Object.hash(messageId, content, thinkingContent);
}

/// 话题帖子数据接口（避免直接依赖 Topic 模型）
class TopicContext {
  final String title;
  final List<TopicPostContext> posts;

  const TopicContext({required this.title, required this.posts});
}

class TopicPostContext {
  final int postNumber;
  final String username;
  final String cooked; // HTML 内容

  const TopicPostContext({
    required this.postNumber,
    required this.username,
    required this.cooked,
  });
}

/// 获取上下文帖子的回调类型
/// 返回指定范围的帖子列表，由外部（使用 DiscourseService）实现
typedef ContextPostsFetcher = Future<List<TopicPostContext>> Function(
  int topicId,
  ContextScope scope,
);

/// 话题 AI 聊天状态管理（per-topic，autoDispose）
final topicAiChatProvider = StateNotifierProvider.autoDispose
    .family<TopicAiChatNotifier, TopicAiChatState, int>(
  (ref, topicId) {
    final chatService = ref.watch(aiChatServiceProvider);
    final storageService = ref.watch(aiChatStorageServiceProvider);
    final titleModel = ref.read(aiTitleModelProvider);
    final imagePromptOptimizerModel =
        ref.read(aiImagePromptOptimizerModelProvider);
    final requestClientFactory = ref.watch(aiRequestClientFactoryProvider);
    final notifier = TopicAiChatNotifier(
      chatService: chatService,
      storageService: storageService,
      topicId: topicId,
      titleModel: titleModel,
      imagePromptOptimizerModel: imagePromptOptimizerModel,
      requestClientFactory: requestClientFactory,
    );
    ref.onDispose(() {
      notifier.saveBeforeDispose();
    });
    return notifier;
  },
);

class TopicAiChatNotifier extends StateNotifier<TopicAiChatState> {
  static const _uuid = Uuid();

  /// 流式增量文本/思考内容的默认节流刷新周期（避免逐 token 触发 O(L²) 字符串拷贝与重建）。
  static const Duration defaultStreamFlushInterval = Duration(milliseconds: 40);

  final AiChatService chatService;
  final AiChatStorageService storageService;
  final int topicId;
  final ({AiProvider provider, AiModel model})? titleModel;
  final ({AiProvider provider, AiModel model})? imagePromptOptimizerModel;

  /// 每条 chat 请求独立创建的可 close http.Client。
  /// 默认是原生 [http.Client]；当主应用开启「跟随应用网络配置」时由
  /// [aiRequestClientFactoryProvider] 注入为 [DioBackedHttpClient]。
  final http.Client Function() requestClientFactory;
  final Future<String?> Function(String providerId) _apiKeyLoader;
  final Duration streamFlushInterval;

  final ValueNotifier<AiChatStreamingSnapshot?> _streamingSnapshot =
      ValueNotifier<AiChatStreamingSnapshot?>(null);
  bool _streamingSnapshotDisposed = false;

  /// 当前流式消息的轻量增量通道（仅在流式输出期间非 null）。
  ValueListenable<AiChatStreamingSnapshot?> get streamingContentListenable =>
      _streamingSnapshot;

  /// 若 [message] 正在流式输出且存在尚未刷出或已发布的流式增量，返回合并后的最新视图。
  ///
  /// 直接同步读取当前流式缓冲区的最新文本与思考内容（不触发整表通知），
  /// 确保在 40ms 节流窗口内发起导出等只读操作时也不会漏掉尾段字符。
  AiChatMessage resolveStreamingMessage(AiChatMessage message) {
    final liveSnapshot = _extractActiveStreamSnapshot?.call();
    final snapshot =
        liveSnapshot != null && liveSnapshot.messageId == message.id
        ? liveSnapshot
        : _streamingSnapshot.value;
    if (snapshot == null || snapshot.messageId != message.id) return message;
    return message.copyWith(
      content: snapshot.content,
      thinkingContent: snapshot.thinkingContent ?? message.thinkingContent,
    );
  }

  StreamSubscription<AiChatChunk>? _streamSubscription;
  http.Client? _requestClient;
  final Expando<bool> _closedRequestClients =
      Expando<bool>('closedRequestClients');
  VoidCallback? _activeSubTaskCancel;
  VoidCallback? _activeStreamFlushCancel;
  AiChatStreamingSnapshot? Function()? _extractActiveStreamSnapshot;
  Set<String> Function()? _pendingGeneratedImagesCleanup;
  final Map<String, List<AiChatMessage>> _pendingPersistedSessions = {};
  int _activeFlushTimerCount = 0;
  int _requestGeneration = 0;
  bool _isGeneratingTitle = false;

  /// 仅供单测断言当前是否仍存在未取消的节流 flush Timer。
  @visibleForTesting
  bool get debugHasActiveFlushTimer => _activeFlushTimerCount > 0;

  void _setStreamingSnapshot(AiChatStreamingSnapshot? snapshot) {
    if (_streamingSnapshotDisposed) return;
    if (_streamingSnapshot.value != snapshot) {
      _streamingSnapshot.value = snapshot;
    }
  }

  bool _isCurrentRequest(int requestGen) =>
      mounted && requestGen == _requestGeneration;

  /// 安全取消流订阅并接管取消后 `async*` 重抛回 `cancel()` Future 的传输错误，
  /// 避免在关闭 client 打断底层流时向 Zone 泄漏未捕获异步异常。
  void _cancelSubscriptionSafely(StreamSubscription<AiChatChunk>? sub) {
    if (sub == null) return;
    unawaited(sub.cancel().catchError((Object _, StackTrace __) {}));
  }

  ({
    Set<String> removedImagePaths,
    AiChatStreamingSnapshot? pendingSnapshot,
  }) _cancelActiveRequest() {
    final extractSnapshot = _extractActiveStreamSnapshot;
    _extractActiveStreamSnapshot = null;
    final pendingSnapshot = extractSnapshot?.call();
    final cancelFlush = _activeStreamFlushCancel;
    _activeStreamFlushCancel = null;
    cancelFlush?.call();
    _setStreamingSnapshot(null);

    final cancelSubTask = _activeSubTaskCancel;
    _activeSubTaskCancel = null;
    cancelSubTask?.call();
    final sub = _streamSubscription;
    _streamSubscription = null;
    _cancelSubscriptionSafely(sub);
    _closeRequestClient();
    final cleanupImages = _pendingGeneratedImagesCleanup;
    _pendingGeneratedImagesCleanup = null;
    return (
      removedImagePaths: cleanupImages?.call() ?? const <String>{},
      pendingSnapshot: pendingSnapshot,
    );
  }

  Set<String> _collectStateAttachmentPaths({
    String? excludingMessageId,
    Set<String> excludingPaths = const {},
    Iterable<AiChatAttachment> extraAttachments = const [],
  }) {
    final paths = <String>{};
    if (mounted) {
      for (final msg in state.messages) {
        if (excludingMessageId != null && msg.id == excludingMessageId) {
          continue;
        }
        final attachments = msg.attachments;
        if (attachments == null || attachments.isEmpty) continue;
        for (final att in attachments) {
          final path = att.localPath;
          if (path != null &&
              path.isNotEmpty &&
              !excludingPaths.contains(path)) {
            paths.add(path);
          }
        }
      }
    }
    for (final att in extraAttachments) {
      final path = att.localPath;
      if (path != null && path.isNotEmpty && !excludingPaths.contains(path)) {
        paths.add(path);
      }
    }
    return paths;
  }

  List<AiChatMessage> _finishStreamingMessages(
    List<AiChatMessage> source, {
    Set<String> removedAttachmentPaths = const {},
    AiChatStreamingSnapshot? streamingSnapshot,
  }) {
    final messages = [...source];
    for (int i = messages.length - 1; i >= 0; i--) {
      if (messages[i].status == MessageStatus.streaming) {
        List<AiChatAttachment>? updatedAttachments;
        if (removedAttachmentPaths.isNotEmpty &&
            messages[i].attachments != null &&
            messages[i].attachments!.isNotEmpty) {
          updatedAttachments = messages[i]
              .attachments!
              .where((att) => !removedAttachmentPaths.contains(att.localPath))
              .toList(growable: false);
        }
        final matchedSnapshot =
            streamingSnapshot != null &&
                streamingSnapshot.messageId == messages[i].id
            ? streamingSnapshot
            : null;
        messages[i] = messages[i].copyWith(
          content: matchedSnapshot?.content,
          thinkingContent: matchedSnapshot?.thinkingContent,
          status: MessageStatus.completed,
          attachments: updatedAttachments,
        );
      }
    }
    return messages;
  }

  /// 缓存的上下文帖子（通过 fetchContextPosts 加载）
  List<TopicPostContext>? _cachedContextPosts;
  String? _cachedTitle;

  TopicAiChatNotifier({
    required this.chatService,
    required this.storageService,
    required this.topicId,
    this.titleModel,
    this.imagePromptOptimizerModel,
    http.Client Function()? requestClientFactory,
    this.streamFlushInterval = defaultStreamFlushInterval,
    @visibleForTesting Future<String?> Function(String providerId)? apiKeyLoader,
  })  : requestClientFactory = requestClientFactory ?? AiStreamHttpClient.new,
        _apiKeyLoader = apiKeyLoader ?? AiProviderListNotifier.getApiKey,
        super(const TopicAiChatState()) {
    _loadFromStorage();
  }

  /// 从存储加载：读取话题会话列表，默认加载最新会话
  void _loadFromStorage() {
    final sessions = storageService.getTopicSessions(topicId);
    if (sessions.isEmpty) return;

    final latestSession = sessions.first;
    final messages = storageService.loadSessionMessages(latestSession.id);
    state = state.copyWith(
      sessions: sessions,
      currentSessionId: latestSession.id,
      messages: messages,
    );
  }

  /// 保存当前消息到存储
  Future<void> _saveToStorage() async {
    if (!mounted) return;
    final sessionId = state.currentSessionId;
    if (sessionId == null) return;
    try {
      await storageService.saveSessionMessages(
        topicId,
        sessionId,
        state.messages,
        topicTitle: _cachedTitle,
      );
      if (!mounted) return;
      // 刷新会话列表
      state = state.copyWith(sessions: storageService.getTopicSessions(topicId));
    } catch (e) {
      AiPackageLogger.warning('AiChat', 'saveToStorage failed: $e');
    }
  }

  /// dispose 前收口并保存（由 ref.onDispose 调用）
  ///
  /// Riverpod `autoDispose` 销毁时会先执行 `ref.onDispose` 再执行 `notifier.dispose()`：
  /// 必须先递增代际、取消在途请求并清理尚未提交的临时/partial 生成图，再持久化剩余
  /// 已完成消息，避免未提交 partial 图在保存保护窗口中漏删。
  void saveBeforeDispose() {
    _requestGeneration++;
    _cancelActiveRequest();
    final sessionId = state.currentSessionId;
    if (sessionId == null || state.messages.isEmpty) return;
    final persistable = state.messages
        .where(
          (m) =>
              m.status != MessageStatus.streaming &&
              m.status != MessageStatus.sending,
        )
        .toList(growable: false);
    if (persistable.isEmpty) return;
    unawaited(
      storageService
          .saveSessionMessages(
            topicId,
            sessionId,
            persistable,
            topicTitle: _cachedTitle,
          )
          .catchError((Object e, StackTrace _) {
            AiPackageLogger.warning('AiChat', 'saveBeforeDispose failed: $e');
          }),
    );
  }

  /// 切走当前会话前，将已收口并清理过未提交 partial 附件的旧会话快照落盘，
  /// 避免在流式中断后切换/新建会话导致刚收口的正文丢失。
  void _persistSessionBeforeLeave() {
    final oldSessionId = state.currentSessionId;
    if (oldSessionId == null || state.messages.isEmpty) return;
    final persistable = <AiChatMessage>[];
    for (final msg in state.messages) {
      if (msg.status == MessageStatus.streaming ||
          msg.status == MessageStatus.sending) {
        continue;
      }
      final attachments = msg.attachments;
      if (attachments != null && attachments.any((a) => a.isPartial)) {
        final cleaned = attachments
            .where((a) => !a.isPartial)
            .toList(growable: false);
        persistable.add(msg.copyWith(attachments: cleaned));
      } else {
        persistable.add(msg);
      }
    }
    if (persistable.isEmpty) return;
    _pendingPersistedSessions[oldSessionId] = persistable;
    unawaited(
      storageService
          .saveSessionMessages(
            topicId,
            oldSessionId,
            persistable,
            topicTitle: _cachedTitle,
          )
          .then((_) {
            if (identical(
              _pendingPersistedSessions[oldSessionId],
              persistable,
            )) {
              _pendingPersistedSessions.remove(oldSessionId);
            }
            if (!mounted) return;
            state = state.copyWith(
              sessions: storageService.getTopicSessions(topicId),
            );
          })
          .catchError((Object e, StackTrace _) {
            if (identical(
              _pendingPersistedSessions[oldSessionId],
              persistable,
            )) {
              _pendingPersistedSessions.remove(oldSessionId);
            }
            AiPackageLogger.warning(
              'AiChat',
              'persistSessionBeforeLeave failed: $e',
            );
          }),
    );
  }

  /// 创建新会话
  void createNewSession() {
    stopGeneration();
    _persistSessionBeforeLeave();
    final sessionId = _uuid.v4();
    state = state.copyWith(
      currentSessionId: sessionId,
      messages: [],
    );
  }

  /// 切换到指定会话
  void switchSession(String sessionId) {
    if (sessionId == state.currentSessionId) return;
    stopGeneration();
    _persistSessionBeforeLeave();
    final messages =
        _pendingPersistedSessions[sessionId] ??
        storageService.loadSessionMessages(sessionId);
    state = state.copyWith(
      currentSessionId: sessionId,
      messages: messages,
    );
  }

  /// 删除指定会话
  Future<void> deleteSession(String sessionId) async {
    _pendingPersistedSessions.remove(sessionId);
    await storageService.deleteSession(topicId, sessionId);
    final sessions = storageService.getTopicSessions(topicId);

    if (sessionId == state.currentSessionId) {
      // 删除的是当前会话，切换到最新的或清空
      if (sessions.isNotEmpty) {
        final latest = sessions.first;
        final messages =
            _pendingPersistedSessions[latest.id] ??
            storageService.loadSessionMessages(latest.id);
        state = state.copyWith(
          sessions: sessions,
          currentSessionId: latest.id,
          messages: messages,
        );
      } else {
        state = const TopicAiChatState();
      }
    } else {
      state = state.copyWith(sessions: sessions);
    }
  }

  /// 设置上下文帖子缓存（由外部在加载完成后调用）
  void setContextPosts(String title, List<TopicPostContext> posts) {
    _cachedTitle = title;
    _cachedContextPosts = posts;
  }

  /// 发送消息
  ///
  /// [imageAspect] 仅图像生成路径有效：'1:1' / '16:9' / '9:16' / '4:3' / '3:4'，
  /// 由调用方（PromptPreset 维度面板或编辑页 aspectRatio 字段）传入。
  Future<void> sendMessage(
    String content,
    ContextScope contextScope, {
    required ({AiProvider provider, AiModel model}) selectedModel,
    List<AiChatAttachment>? attachments,
    ThinkingConfig thinkingConfig = const ThinkingConfig(),
    String? imageAspect,
  }) async {
    if (content.trim().isEmpty &&
        (attachments == null || attachments.isEmpty)) {
      return;
    }

    // 为本次请求分配独立代际，作废前序所有尚未结束的异步请求，并清理旧订阅、旧 client
    // 及旧占位消息的 streaming 态（同时清理旧请求未落盘的临时生成图与未触发的 flush Timer）。
    final requestGen = ++_requestGeneration;
    final cancelled = _cancelActiveRequest();

    // 添加用户消息
    final userMessage = AiChatMessage(
      id: _uuid.v4(),
      role: ChatRole.user,
      content: content.trim(),
      createdAt: DateTime.now(),
      attachments: attachments,
    );

    // 添加 AI 占位消息
    // 图像生成模型（output 含 image）会预先标记，UI 在第一帧到达前就能显示
    // 「正在生成图片」占位（带 shimmer + 计时）
    final isImageGen = selectedModel.model.output.contains(Modality.image);
    final assistantMessage = AiChatMessage(
      id: _uuid.v4(),
      role: ChatRole.assistant,
      content: '',
      createdAt: DateTime.now(),
      status: MessageStatus.streaming,
      isImageGeneration: isImageGen,
    );

    final previousMessages = _finishStreamingMessages(
      state.messages,
      removedAttachmentPaths: cancelled.removedImagePaths,
      streamingSnapshot: cancelled.pendingSnapshot,
    );
    state = state.copyWith(
      currentSessionId: state.currentSessionId ?? _uuid.v4(),
      messages: [...previousMessages, userMessage, assistantMessage],
      isGenerating: true,
    );

    http.Client? requestClient;
    var clientOwnedByStream = false;
    Set<String> Function()? myImagesCleanup;
    VoidCallback? myStreamFlushCancel;
    try {
      // 获取 API Key
      final apiKey = await _apiKeyLoader(selectedModel.provider.id);
      if (!_isCurrentRequest(requestGen)) return;
      // null / 空白都视为未配置;避免空 key 发出去触发上游「200 + 空流」
      // 的诡异失败(比如 anthropic_sdk_dart 检测到空 key 时根本不带
      // x-api-key header,国内代理收到无 auth 请求会返回 200 空 body)。
      if (apiKey == null || apiKey.trim().isEmpty) {
        _updateAssistantMessage(
          assistantMessage.id,
          content: '',
          status: MessageStatus.error,
          errorMessage: AiL10n.current.apiKeyNotFoundError,
          isGenerating: false,
        );
        return;
      }

      // 构建上下文
      final topicContext = _cachedContextPosts != null && _cachedTitle != null
          ? TopicContext(title: _cachedTitle!, posts: _cachedContextPosts!)
          : null;

      // 构建消息列表
      final chatMessages = _buildChatMessages(topicContext, contextScope);

      // 图像生成路径
      final isImageGeneration =
          selectedModel.model.output.contains(Modality.image);
      final rawImageContext = isImageGeneration && topicContext != null
          ? _buildImageContextSummary(topicContext, contextScope)
          : null;

      // 两步生成：如果配了 imagePromptOptimizerModel，先调聊天模型把
      // (话题上下文 + 用户简短指令) 翻译成精炼的 image prompt。
      // 失败 / 未配置则降级使用 rawImageContext 直接拼接。
      List<AiChatMessage> messagesForGen = chatMessages;
      String? imagePromptContext = rawImageContext;
      if (isImageGeneration &&
          imagePromptOptimizerModel != null &&
          rawImageContext != null) {
        _updateAssistantMessage(
          assistantMessage.id,
          content: '',
          status: MessageStatus.streaming,
          loadingStage: 'optimizing_prompt',
        );
        try {
          final refined = await _refineImagePrompt(
            contextSummary: rawImageContext,
            userPrompt: content.trim(),
            optimizer: imagePromptOptimizerModel!,
            requestGen: requestGen,
          );
          if (!_isCurrentRequest(requestGen)) return;
          if (refined.isNotEmpty) {
            // 用 refined prompt 替换最后一条 user content，
            // 同时把 imagePromptContext 设为 null（避免双重拼接）
            messagesForGen = _replaceLastUserContent(chatMessages, refined);
            imagePromptContext = null;
            // 把 refined prompt 写到 message，UI 用折叠块展示让用户验证
            _updateAssistantMessage(
              assistantMessage.id,
              content: '',
              status: MessageStatus.streaming,
              loadingStage: 'generating_image',
              optimizedPrompt: refined,
              optimizerModelName: imagePromptOptimizerModel!.model.name ??
                  imagePromptOptimizerModel!.model.id,
            );
          } else {
            _updateAssistantMessage(
              assistantMessage.id,
              content: '',
              status: MessageStatus.streaming,
              loadingStage: 'generating_image',
            );
          }
        } catch (_) {
          if (!_isCurrentRequest(requestGen)) return;
          // fallback：optimizer 失败不影响生图，沿用 rawImageContext 拼接
          _updateAssistantMessage(
            assistantMessage.id,
            content: '',
            status: MessageStatus.streaming,
            loadingStage: 'generating_image',
          );
        }
      }

      if (!_isCurrentRequest(requestGen)) return;

      // 为本次请求创建独立 HTTP client，stop 时 close 可立即断开连接。
      // factory 在开「跟随应用网络配置」时会包装应用网络栈，
      // 避免直接 http.Client() 绕过代理。
      final currentClient = requestClientFactory();
      requestClient = currentClient;
      _requestClient = currentClient;
      final stats = ChatStreamStats();
      final stream = chatService.sendChatStream(
        provider: selectedModel.provider,
        model: selectedModel.model.id,
        apiKey: apiKey,
        messages: messagesForGen,
        systemPrompt: _buildSystemPrompt(topicContext),
        thinkingConfig: thinkingConfig,
        imagePromptContext: imagePromptContext,
        imageAspect: imageAspect,
        requestClient: currentClient,
        stats: stats,
      );
      final serviceOwnsClient = AiChatService.streamOwnsRequestClient(stream);

      final textBuffer = StringBuffer();
      final thinkingBuffer = StringBuffer();
      final generatedImages = <AiChatAttachment>[];
      var generatedImagesCommitted = false;
      int? promptTokens;
      int? responseTokens;
      int? cachedTokens;

      // 流式增量脏标记 + 节流定时 flush：
      // - 连续高频 token 仅追加 StringBuffer，按 streamFlushInterval 合并刷入轻量流式通道；
      // - 首帧 token、首段正文、图片事件、完成、错误、停止或替换时立即同步 flush，绝不丢字或乱序。
      var textDirty = false;
      var thinkingDirty = false;
      var flushedFirstTokenToState = false;
      var lastFlushedText = '';
      String? lastFlushedThinking;
      VoidCallback? cancelPendingTimer;

      AiChatStreamingSnapshot buildCurrentSnapshot() {
        if (textDirty) {
          lastFlushedText = textBuffer.toString();
          textDirty = false;
        }
        if (thinkingDirty) {
          lastFlushedThinking =
              thinkingBuffer.isEmpty ? null : thinkingBuffer.toString();
          thinkingDirty = false;
        }
        return AiChatStreamingSnapshot(
          messageId: assistantMessage.id,
          content: lastFlushedText,
          thinkingContent: lastFlushedThinking,
        );
      }

      AiChatStreamingSnapshot? extractSnapshot() {
        if (textBuffer.isEmpty && thinkingBuffer.isEmpty) return null;
        return buildCurrentSnapshot();
      }

      void cancelFlushTimer() {
        final cancel = cancelPendingTimer;
        cancelPendingTimer = null;
        cancel?.call();
      }

      void clearStreamChannelIfOwned() {
        cancelFlushTimer();
        if (identical(_activeStreamFlushCancel, cancelFlushTimer)) {
          _activeStreamFlushCancel = null;
        }
        if (identical(_extractActiveStreamSnapshot, extractSnapshot)) {
          _extractActiveStreamSnapshot = null;
        }
        if (!_streamingSnapshotDisposed &&
            _streamingSnapshot.value?.messageId == assistantMessage.id) {
          _setStreamingSnapshot(null);
        }
      }

      void flushToChannel() {
        cancelFlushTimer();
        if (!_isCurrentRequest(requestGen)) return;
        _setStreamingSnapshot(buildCurrentSnapshot());
      }

      void scheduleFlush() {
        if (cancelPendingTimer != null) return;
        var active = true;
        _activeFlushTimerCount++;
        final timer = Timer(streamFlushInterval, () {
          if (active) {
            active = false;
            _activeFlushTimerCount--;
          }
          cancelPendingTimer = null;
          if (!_isCurrentRequest(requestGen)) return;
          _setStreamingSnapshot(buildCurrentSnapshot());
        });
        cancelPendingTimer = () {
          if (active) {
            active = false;
            _activeFlushTimerCount--;
          }
          timer.cancel();
        };
      }

      myStreamFlushCancel = clearStreamChannelIfOwned;
      _activeStreamFlushCancel = cancelFlushTimer;
      _extractActiveStreamSnapshot = extractSnapshot;

      Set<String> cleanupUncommittedGeneratedImages() {
        if (generatedImagesCommitted || generatedImages.isEmpty) {
          return const <String>{};
        }
        final orphanPaths = <String>{
          for (final att in generatedImages)
            if (att.localPath != null && att.localPath!.isNotEmpty)
              att.localPath!,
        };
        generatedImages.clear();
        if (orphanPaths.isEmpty) return const <String>{};
        final activeReferenced = _collectStateAttachmentPaths(
          excludingMessageId: assistantMessage.id,
          excludingPaths: orphanPaths,
        );
        storageService.cleanupUnreferencedGeneratedImagesImmediate(
          orphanPaths,
          extraReferencedPaths: activeReferenced,
        );
        return orphanPaths;
      }

      myImagesCleanup = cleanupUncommittedGeneratedImages;
      _pendingGeneratedImagesCleanup = cleanupUncommittedGeneratedImages;

      // 诊断指标：用于 emptyResponseError 时拼到错误消息里，让真机用户截图反馈
      // 能直接看出是「网络没连上」「连上没收 chunk」还是「收到 chunk 但解析为空」。
      final streamStartedAt = DateTime.now();
      DateTime? firstChunkAt;
      int chunkCount = 0;
      void recordChunk() {
        chunkCount++;
        firstChunkAt ??= DateTime.now();
      }

      StreamSubscription<AiChatChunk>? subscription;
      var streamEnded = false;
      subscription = stream.listen(
        (chunk) {
          if (!_isCurrentRequest(requestGen)) {
            if (chunk is ImageGenerated && chunk.localPath.isNotEmpty) {
              storageService.cleanupUnreferencedGeneratedImagesImmediate(
                [chunk.localPath],
                extraReferencedPaths: _collectStateAttachmentPaths(),
              );
            }
            return;
          }
          recordChunk();
          switch (chunk) {
            case final TextDelta d:
              textBuffer.write(d.text);
              textDirty = true;
              if (!flushedFirstTokenToState) {
                flushedFirstTokenToState = true;
                cancelFlushTimer();
                final snap = buildCurrentSnapshot();
                _setStreamingSnapshot(snap);
                _updateAssistantMessage(
                  assistantMessage.id,
                  content: snap.content,
                  status: MessageStatus.streaming,
                  thinkingContent: snap.thinkingContent,
                  attachments: generatedImages.isEmpty
                      ? null
                      : List.unmodifiable(generatedImages),
                );
              } else if (lastFlushedText.isEmpty) {
                // 思考阶段刚切入正文首段时立即同步刷到轻量流式通道
                flushToChannel();
              } else {
                scheduleFlush();
              }
            case final ThinkingDelta d:
              thinkingBuffer.write(d.text);
              thinkingDirty = true;
              if (!flushedFirstTokenToState) {
                flushedFirstTokenToState = true;
                cancelFlushTimer();
                final snap = buildCurrentSnapshot();
                _setStreamingSnapshot(snap);
                _updateAssistantMessage(
                  assistantMessage.id,
                  content: snap.content,
                  status: MessageStatus.streaming,
                  thinkingContent: snap.thinkingContent,
                  attachments: generatedImages.isEmpty
                      ? null
                      : List.unmodifiable(generatedImages),
                );
              } else {
                scheduleFlush();
              }
            case final ImageGenerated img:
              unawaited(storageService.warmUpGeneratedImagesDir());
              final replacedPartialPaths = <String>[];
              if (img.isPartial) {
                // 渐进帧：按 partialImageIndex 替换，没有就 append
                final newAtt = AiChatAttachment(
                  mimeType: img.mimeType,
                  localPath: img.localPath,
                  partialImageIndex: img.partialImageIndex,
                );
                final existingIdx = generatedImages.indexWhere(
                  (a) => a.partialImageIndex == img.partialImageIndex,
                );
                if (existingIdx >= 0) {
                  // 同一个 partial slot 的更高保真版本，覆盖旧的
                  final oldPath = generatedImages[existingIdx].localPath;
                  if (oldPath != null && oldPath.isNotEmpty) {
                    replacedPartialPaths.add(oldPath);
                  }
                  generatedImages[existingIdx] = newAtt;
                } else {
                  generatedImages.add(newAtt);
                }
              } else {
                // 终态图：清掉所有 partial 帧（包括其本地文件），加入终态
                for (final a in generatedImages.where((a) => a.isPartial)) {
                  final oldPath = a.localPath;
                  if (oldPath != null && oldPath.isNotEmpty) {
                    replacedPartialPaths.add(oldPath);
                  }
                }
                generatedImages.removeWhere((a) => a.isPartial);
                generatedImages.add(AiChatAttachment(
                  mimeType: img.mimeType,
                  localPath: img.localPath,
                ));
              }
              if (replacedPartialPaths.isNotEmpty) {
                storageService.cleanupUnreferencedGeneratedImagesImmediate(
                  replacedPartialPaths,
                  extraReferencedPaths: _collectStateAttachmentPaths(
                    excludingMessageId: assistantMessage.id,
                    extraAttachments: generatedImages,
                  ),
                );
              }
              cancelFlushTimer();
              final snap = buildCurrentSnapshot();
              if (textBuffer.isNotEmpty || thinkingBuffer.isNotEmpty) {
                _setStreamingSnapshot(snap);
              }
              _updateAssistantMessage(
                assistantMessage.id,
                content: snap.content,
                status: MessageStatus.streaming,
                thinkingContent: snap.thinkingContent,
                attachments: List.unmodifiable(generatedImages),
              );
            case final UsageReport u:
              promptTokens = u.promptTokens;
              responseTokens = u.responseTokens;
              cachedTokens = u.cachedTokens;
          }
        },
        onDone: () {
          streamEnded = true;
          clearStreamChannelIfOwned();
          if (subscription != null &&
              identical(_streamSubscription, subscription)) {
            _streamSubscription = null;
          }
          if (identical(
              _pendingGeneratedImagesCleanup, cleanupUncommittedGeneratedImages)) {
            _pendingGeneratedImagesCleanup = null;
          }
          if (serviceOwnsClient) {
            _detachRequestClient(currentClient);
          } else {
            _closeRequestClient(currentClient);
          }
          if (!_isCurrentRequest(requestGen)) {
            cleanupUncommittedGeneratedImages();
            return;
          }
          // onDone 时清理残留 partial（如果流提前结束没收到 final，
          // 把最后一张草图升级为终态，避免持久化 partial）
          final finalized = <AiChatAttachment>[];
          for (final a in generatedImages) {
            if (a.isPartial) {
              // 升级为终态（去掉 partialImageIndex），以便持久化与 UI 不再显示草图角标
              finalized.add(a.copyWith().withoutPartialIndex());
            } else {
              finalized.add(a);
            }
          }
          // 图像模型可能正文为空但 attachments 有内容，也算成功
          final hasOutput = textBuffer.isNotEmpty ||
              thinkingBuffer.isNotEmpty ||
              finalized.isNotEmpty;
          if (!hasOutput) {
            cleanupUncommittedGeneratedImages();
            _updateAssistantMessage(
              assistantMessage.id,
              content: '',
              status: MessageStatus.error,
              errorMessage: _buildEmptyResponseError(
                provider: selectedModel.provider,
                model: selectedModel.model.id,
                apiKey: apiKey,
                startedAt: streamStartedAt,
                firstChunkAt: firstChunkAt,
                chunkCount: chunkCount,
                stats: stats,
              ),
              isGenerating: false,
            );
          } else {
            generatedImagesCommitted = true;
            final finalSnap = buildCurrentSnapshot();
            _updateAssistantMessage(
              assistantMessage.id,
              content: finalSnap.content,
              status: MessageStatus.completed,
              thinkingContent: finalSnap.thinkingContent,
              attachments:
                  finalized.isEmpty ? null : List.unmodifiable(finalized),
              promptTokens: promptTokens,
              responseTokens: responseTokens,
              cachedTokens: cachedTokens,
              isGenerating: false,
            );
            _saveToStorage();
            _tryGenerateTitle();
          }
        },
        onError: (error) {
          streamEnded = true;
          clearStreamChannelIfOwned();
          if (subscription != null &&
              identical(_streamSubscription, subscription)) {
            _streamSubscription = null;
          }
          if (identical(
              _pendingGeneratedImagesCleanup, cleanupUncommittedGeneratedImages)) {
            _pendingGeneratedImagesCleanup = null;
          }
          if (serviceOwnsClient) {
            _detachRequestClient(currentClient);
          } else {
            _closeRequestClient(currentClient);
          }
          cleanupUncommittedGeneratedImages();
          if (!_isCurrentRequest(requestGen)) return;
          final finalSnap = buildCurrentSnapshot();
          _updateAssistantMessage(
            assistantMessage.id,
            content: finalSnap.content,
            thinkingContent: finalSnap.thinkingContent,
            status: MessageStatus.error,
            errorMessage: error.toString(),
            attachments: const [],
            isGenerating: false,
          );
        },
        cancelOnError: true,
      );
      clientOwnedByStream = serviceOwnsClient;
      if (clientOwnedByStream) {
        _detachRequestClient(currentClient);
      }
      if (!streamEnded) {
        if (_isCurrentRequest(requestGen)) {
          _streamSubscription = subscription;
        } else {
          clearStreamChannelIfOwned();
          if (identical(
              _pendingGeneratedImagesCleanup, cleanupUncommittedGeneratedImages)) {
            _pendingGeneratedImagesCleanup = null;
          }
          _cancelSubscriptionSafely(subscription);
          if (!clientOwnedByStream) {
            _closeRequestClient(currentClient);
          }
          cleanupUncommittedGeneratedImages();
        }
      }
    } catch (e) {
      myStreamFlushCancel?.call();
      if (requestClient != null && !clientOwnedByStream) {
        _closeRequestClient(requestClient);
      } else if (requestClient != null) {
        _detachRequestClient(requestClient);
      }
      if (myImagesCleanup != null) {
        if (identical(_pendingGeneratedImagesCleanup, myImagesCleanup)) {
          _pendingGeneratedImagesCleanup = null;
        }
        myImagesCleanup();
      }
      if (!_isCurrentRequest(requestGen)) return;
      _updateAssistantMessage(
        assistantMessage.id,
        content: '',
        status: MessageStatus.error,
        errorMessage: e.toString(),
        attachments: const [],
        isGenerating: false,
      );
    }
  }

  /// 解除 notifier 对已移交 [AiChatService] 托管的请求级 client 引用，并标记
  /// 本 notifier 关闭配额已结清，防止任何出口重复触发 close。
  void _detachRequestClient(http.Client target) {
    if (identical(_requestClient, target)) {
      _requestClient = null;
    }
    _closedRequestClients[target] = true;
  }

  /// 安全关闭并清空请求级 HTTP client（按实例幂等，同一 client 绝不被重复 close）。
  ///
  /// 传入 [target] 时只关闭该次请求创建的实例，并在 `_requestClient` 仍指向它时置空，
  /// 避免旧请求回调误伤新一轮请求的 client。
  void _closeRequestClient([http.Client? target]) {
    final client = target ?? _requestClient;
    if (client == null) return;
    if (identical(_requestClient, client)) {
      _requestClient = null;
    }
    if (_closedRequestClients[client] == true) return;
    _closedRequestClients[client] = true;
    client.close();
  }

  /// 停止生成
  void stopGeneration() {
    _requestGeneration++;
    final cancelled = _cancelActiveRequest();

    if (!mounted) return;

    // 将进行中的 streaming 消息标记为 completed，合并挂起的流式增量并剥离已清理的临时生成图
    final messages = _finishStreamingMessages(
      state.messages,
      removedAttachmentPaths: cancelled.removedImagePaths,
      streamingSnapshot: cancelled.pendingSnapshot,
    );
    state = state.copyWith(messages: messages, isGenerating: false);
  }

  /// 清空当前会话的消息
  void clearMessages() {
    final existingPaths = AiChatStorageService.extractLocalPaths(state.messages);
    stopGeneration();
    final sessionId = state.currentSessionId;
    if (sessionId != null) {
      _pendingPersistedSessions.remove(sessionId);
      unawaited(
        storageService.deleteSession(topicId, sessionId).then((_) {
          if (existingPaths.isNotEmpty) {
            return storageService.cleanupUnreferencedGeneratedImages(
              existingPaths,
            );
          }
        }),
      );
    } else if (existingPaths.isNotEmpty) {
      storageService.cleanupUnreferencedGeneratedImagesImmediate(existingPaths);
    }
    final sessions = storageService.getTopicSessions(topicId);
    state = state.copyWith(
      messages: [],
      currentSessionId: null,
      sessions: sessions,
    );
  }

  /// 重试最后一条失败消息
  ///
  /// 上层应该把当前的 thinkingConfig / imageAspect 透传进来,否则会用
  /// `sendMessage` 的默认值(ThinkingConfig.off / null aspect),跟原请求
  /// 配置不一致,排查起来很迷:用户感觉「点重试就好」其实是 thinking 被
  /// 静默关掉了,而不是上游恢复了。
  void retryLastMessage(
    ContextScope contextScope, {
    required ({AiProvider provider, AiModel model}) selectedModel,
    ThinkingConfig thinkingConfig = const ThinkingConfig(),
    String? imageAspect,
  }) {
    final messages = [...state.messages];
    if (messages.length < 2) return;

    // 找到最后的 error 消息和它前面的用户消息
    final lastMsg = messages.last;
    if (lastMsg.status != MessageStatus.error) return;

    final userMsg = messages[messages.length - 2];
    final userContent = userMsg.content;
    final userAttachments = userMsg.attachments;
    final failedPaths = AiChatStorageService.extractLocalPaths([lastMsg]);
    // 移除最后两条消息（用户消息 + AI 错误消息）
    messages.removeRange(messages.length - 2, messages.length);
    state = state.copyWith(messages: messages);

    if (failedPaths.isNotEmpty) {
      storageService.cleanupUnreferencedGeneratedImagesImmediate(
        failedPaths,
        extraReferencedPaths: _collectStateAttachmentPaths(
          extraAttachments: userAttachments ?? const [],
        ),
      );
    }

    // 重新发送,带上原消息的附件 + 调用方传入的 thinkingConfig / imageAspect。
    sendMessage(
      userContent,
      contextScope,
      selectedModel: selectedModel,
      attachments: userAttachments == null || userAttachments.isEmpty
          ? null
          : userAttachments,
      thinkingConfig: thinkingConfig,
      imageAspect: imageAspect,
    );
  }

  void _updateAssistantMessage(
    String messageId, {
    required String content,
    required MessageStatus status,
    String? errorMessage,
    String? thinkingContent,
    List<AiChatAttachment>? attachments,
    int? promptTokens,
    int? responseTokens,
    int? cachedTokens,
    String? loadingStage,
    String? optimizedPrompt,
    String? optimizerModelName,
    bool? isGenerating,
  }) {
    if (!mounted) return;
    final messages = state.messages.map((m) {
      if (m.id == messageId) {
        return m.copyWith(
          content: content,
          status: status,
          errorMessage: errorMessage,
          thinkingContent: thinkingContent,
          attachments: attachments,
          promptTokens: promptTokens,
          responseTokens: responseTokens,
          cachedTokens: cachedTokens,
          loadingStage: loadingStage,
          optimizedPrompt: optimizedPrompt,
          optimizerModelName: optimizerModelName,
        );
      }
      return m;
    }).toList();
    state = state.copyWith(
      messages: messages,
      isGenerating: isGenerating,
    );
  }

  /// 构建系统提示
  String _buildSystemPrompt(TopicContext? topicContext) {
    final l10n = AiL10n.current;
    final buffer = StringBuffer();
    buffer.writeln(l10n.systemPromptIntro);
    if (topicContext != null) {
      buffer.writeln(l10n.systemPromptTopicTitle(topicContext.title));
      buffer.writeln(l10n.systemPromptContextHint);
    }
    buffer.writeln(l10n.systemPromptMarkdown);
    return buffer.toString();
  }

  /// 构建聊天消息列表（包含上下文）
  List<AiChatMessage> _buildChatMessages(
    TopicContext? topicContext,
    ContextScope contextScope,
  ) {
    final result = <AiChatMessage>[];
    final now = DateTime.now();

    // 注入上下文：用一对 user/assistant 消息把帖子上下文塞进对话历史
    // 这种 hack 对所有 provider 都有效，避免 systemPrompt 过长被截断
    if (topicContext != null) {
      final contextText = _buildContextText(topicContext, contextScope);
      if (contextText.isNotEmpty) {
        result.add(AiChatMessage(
          id: 'context-user',
          role: ChatRole.user,
          content: AiL10n.current.contextContentPrefix(contextText),
          createdAt: now,
        ));
        result.add(AiChatMessage(
          id: 'context-assistant',
          role: ChatRole.assistant,
          content: AiL10n.current.contextReadyResponse,
          createdAt: now,
        ));
      }
    }

    // 添加历史消息（排除 system 和空 assistant 消息）
    for (final msg in state.messages) {
      if (msg.role == ChatRole.system) continue;
      if (msg.content.isEmpty &&
          msg.role == ChatRole.assistant &&
          (msg.attachments == null || msg.attachments!.isEmpty)) {
        continue;
      }
      result.add(msg);
    }

    return result;
  }

  /// 用聊天模型把 (话题上下文 + 用户简短指令) 翻译成精炼的 image prompt。
  /// 限制 ≤ 200 词，视觉化 + 风格关键词，避免在图中嵌入文字。
  /// 15s timeout；失败抛错由调用方 catch 后 fallback。
  Future<String> _refineImagePrompt({
    required String contextSummary,
    required String userPrompt,
    required ({AiProvider provider, AiModel model}) optimizer,
    required int requestGen,
  }) async {
    final apiKey = await _apiKeyLoader(optimizer.provider.id);
    if (!_isCurrentRequest(requestGen)) return '';
    if (apiKey == null || apiKey.trim().isEmpty) {
      throw Exception('Optimizer API key not found');
    }

    final systemPrompt = '你是图像生成 prompt 工程师。根据下面的话题内容和用户的画图需求，'
        '输出一段精炼的英文 image prompt（≤200 词），描述具体的视觉元素、风格、'
        '构图、光线、色调、媒介。不要在 prompt 中要求嵌入文字。'
        '直接输出 prompt 文本，不要任何解释或前缀。';

    final userMsg = AiChatMessage(
      id: 'optimizer-input',
      role: ChatRole.user,
      content: '话题上下文：\n$contextSummary\n\n用户画图需求：$userPrompt',
      createdAt: DateTime.now(),
    );

    final optimizerClient = requestClientFactory();
    _requestClient = optimizerClient;
    final completer = Completer<String>();
    final buf = StringBuffer();
    StreamSubscription<AiChatChunk>? subscription;
    var ended = false;
    var clientClosed = false;
    var clientOwnedByStream = false;
    Timer? timeoutTimer;

    void closeOptimizerClient() {
      if (clientClosed) return;
      clientClosed = true;
      if (clientOwnedByStream) {
        _detachRequestClient(optimizerClient);
      } else {
        _closeRequestClient(optimizerClient);
      }
    }

    void finishSuccess() {
      if (ended) return;
      ended = true;
      timeoutTimer?.cancel();
      if (subscription != null && identical(_streamSubscription, subscription)) {
        _streamSubscription = null;
      }
      closeOptimizerClient();
      if (!completer.isCompleted) {
        completer.complete(buf.toString().trim());
      }
    }

    void finishError(Object error, StackTrace stackTrace) {
      if (ended) return;
      ended = true;
      timeoutTimer?.cancel();
      if (subscription != null && identical(_streamSubscription, subscription)) {
        _streamSubscription = null;
      }
      closeOptimizerClient();
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    }

    void cancelFromOwner() {
      if (ended) return;
      ended = true;
      timeoutTimer?.cancel();
      final sub = subscription;
      subscription = null;
      if (sub != null && identical(_streamSubscription, sub)) {
        _streamSubscription = null;
      }
      _cancelSubscriptionSafely(sub);
      closeOptimizerClient();
      if (!completer.isCompleted) {
        completer.complete('');
      }
    }

    _activeSubTaskCancel = cancelFromOwner;
    try {
      final stream = chatService.sendChatStream(
        provider: optimizer.provider,
        model: optimizer.model.id,
        apiKey: apiKey,
        messages: [userMsg],
        systemPrompt: systemPrompt,
        requestClient: optimizerClient,
      );
      final serviceOwnsClient = AiChatService.streamOwnsRequestClient(stream);
      timeoutTimer = Timer(const Duration(seconds: 15), () {
        if (ended) return;
        final sub = subscription;
        subscription = null;
        _cancelSubscriptionSafely(sub);
        finishError(
          TimeoutException('Image prompt optimization timed out'),
          StackTrace.current,
        );
      });
      subscription = stream.listen(
        (chunk) {
          if (!_isCurrentRequest(requestGen)) {
            cancelFromOwner();
            return;
          }
          if (chunk is TextDelta) buf.write(chunk.text);
        },
        onDone: finishSuccess,
        onError: finishError,
        cancelOnError: true,
      );
      clientOwnedByStream = serviceOwnsClient;
      if (clientOwnedByStream) {
        _detachRequestClient(optimizerClient);
      }
      if (!ended) {
        if (_isCurrentRequest(requestGen)) {
          _streamSubscription = subscription;
        } else {
          cancelFromOwner();
        }
      }
      return await completer.future;
    } catch (_) {
      ended = true;
      timeoutTimer?.cancel();
      final sub = subscription;
      subscription = null;
      if (sub != null && identical(_streamSubscription, sub)) {
        _streamSubscription = null;
      }
      _cancelSubscriptionSafely(sub);
      closeOptimizerClient();
      rethrow;
    } finally {
      if (identical(_activeSubTaskCancel, cancelFromOwner)) {
        _activeSubTaskCancel = null;
      }
      timeoutTimer?.cancel();
      closeOptimizerClient();
    }
  }

  /// 把 messages 列表里**最后一条** user 消息的 content 替换成新值
  List<AiChatMessage> _replaceLastUserContent(
    List<AiChatMessage> messages,
    String newContent,
  ) {
    final result = [...messages];
    for (var i = result.length - 1; i >= 0; i--) {
      if (result[i].role == ChatRole.user) {
        result[i] = result[i].copyWith(content: newContent);
        break;
      }
    }
    return result;
  }

  /// 给图像生成路径用的上下文摘要：含标题 + 楼层正文，
  /// 由 AiChatService 拼到 image prompt 之前，让图像反映话题内容。
  String _buildImageContextSummary(
    TopicContext topicContext,
    ContextScope contextScope,
  ) {
    final body = _buildContextText(topicContext, contextScope);
    if (body.isEmpty) return '【话题】${topicContext.title}';
    return '【话题】${topicContext.title}\n\n$body';
  }

  /// 根据 ContextScope 构建上下文文本
  String _buildContextText(
    TopicContext topicContext,
    ContextScope contextScope,
  ) {
    final posts = topicContext.posts;
    if (posts.isEmpty) return '';

    List<TopicPostContext> selectedPosts;
    switch (contextScope) {
      case ContextScope.firstPostOnly:
        selectedPosts = posts.take(1).toList();
      case ContextScope.first5:
        selectedPosts = posts.take(5).toList();
      case ContextScope.first10:
        selectedPosts = posts.take(10).toList();
      case ContextScope.first20:
        selectedPosts = posts.take(20).toList();
      case ContextScope.all:
        selectedPosts = posts;
    }

    final buffer = StringBuffer();
    for (final post in selectedPosts) {
      buffer.writeln('#${post.postNumber} @${post.username}:');
      buffer.writeln(_stripHtml(post.cooked));
      buffer.writeln();
    }
    return buffer.toString();
  }

  /// 简单的 HTML 转纯文本
  static String _stripHtml(String html) {
    return html
        .replaceAll(RegExp(r'<br\s*/?>'), '\n')
        .replaceAll(RegExp(r'<p>'), '')
        .replaceAll(RegExp(r'</p>'), '\n')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll(RegExp(r'&amp;'), '&')
        .replaceAll(RegExp(r'&lt;'), '<')
        .replaceAll(RegExp(r'&gt;'), '>')
        .replaceAll(RegExp(r'&quot;'), '"')
        .replaceAll(RegExp(r'&#39;'), "'")
        .replaceAll(RegExp(r'&nbsp;'), ' ')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  /// 首次回复完成后自动生成会话标题
  Future<void> _tryGenerateTitle() async {
    final sessionId = state.currentSessionId;
    if (sessionId == null || _isGeneratingTitle) return;

    // 检查是否已有标题
    final sessions = state.sessions;
    final session = sessions.where((s) => s.id == sessionId).firstOrNull;
    if (session?.title != null) return;

    // 只在首次对话完成时生成（用户消息 + AI 回复 = 2条）
    final completedMessages = state.messages
        .where(
            (m) => m.status == MessageStatus.completed && m.content.isNotEmpty)
        .toList();
    if (completedMessages.length != 2) return;

    final model = titleModel;
    if (model == null) return;

    _isGeneratingTitle = true;

    try {
      final apiKey = await AiProviderListNotifier.getApiKey(model.provider.id);
      if (apiKey == null || !mounted) return;

      final userMsg =
          completedMessages.firstWhere((m) => m.role == ChatRole.user).content;

      final titleStream = chatService.sendChatStream(
        provider: model.provider,
        model: model.model.id,
        apiKey: apiKey,
        messages: [
          AiChatMessage(
            id: 'title-prompt',
            role: ChatRole.user,
            content: userMsg,
            createdAt: DateTime.now(),
          ),
        ],
        systemPrompt: AiL10n.current.titleGenerationPrompt,
      );

      final buffer = StringBuffer();
      await for (final chunk in titleStream) {
        if (chunk is TextDelta) {
          buffer.write(chunk.text);
        }
        // 标题生成忽略 thinking / usage
      }

      final title = buffer.toString().trim();
      if (title.isNotEmpty && mounted) {
        await storageService.updateSessionTitle(topicId, sessionId, title);
        state =
            state.copyWith(sessions: storageService.getTopicSessions(topicId));
      }
    } catch (_) {
      // 标题生成失败不影响正常使用
    } finally {
      _isGeneratingTitle = false;
    }
  }

  /// 拼接 emptyResponseError 的诊断后缀。
  ///
  /// 出现这个错说明 HTTP 流走到了 onDone 但一个 chunk 都没解析出有效内容。
  /// 用户截图反馈时这些字段能直接定位到真实根因:
  /// - `httpStatus=200 respBytes=0`:上游 200 但 body 立即关流(代理 bug,
  ///   常见于 model 名不存在 / 上游计费 / auth 失败但代理吞错误)
  /// - `httpStatus=200 respBytes>0 sdkEvents=0`:SDK SSE 解析器跟上游
  ///   格式不兼容(上游用了非标准 SSE 格式,如缺 data: 行)
  /// - `httpStatus>=400`:上游真错,但 SDK 没正确抛(走了 onDone)
  /// - `chunks=0 sdkEvents>0`:SDK 收到 event 但全被 default: break 吃了
  /// - `apiKeyLen=0`:apiKey 是空串(Keychain 失效后读空 / 用户没配)
  ///
  /// 诊断信息同时写到应用日志文件,debugPrint 在 release 下看不见,
  /// 必须走 AppLogger 才能让用户提日志反馈时能查。
  String _buildEmptyResponseError({
    required AiProvider provider,
    required String model,
    required String apiKey,
    required DateTime startedAt,
    required DateTime? firstChunkAt,
    required int chunkCount,
    required ChatStreamStats stats,
  }) {
    final base = AiL10n.current.emptyResponseError;
    final now = DateTime.now();
    final durationMs = now.difference(startedAt).inMilliseconds;
    final ttfbMs = firstChunkAt?.difference(startedAt).inMilliseconds;
    final ttfb = ttfbMs == null ? 'null' : '${ttfbMs}ms';
    final httpStatus = stats.httpStatus ?? 'null';
    final ct = stats.respContentType ?? 'null';
    final diag = 'provider=${provider.type.name} model=$model '
        'duration=${durationMs}ms ttfb=$ttfb '
        'http=$httpStatus bytes=${stats.respBytes} ct=$ct '
        'chunks=$chunkCount sdkEvents=${stats.sdkEvents} '
        'apiKeyLen=${apiKey.length} platform=${_platformTag()}';
    AiPackageLogger.warning('AiChat', 'emptyResponse $diag');
    return '$base\n\n[diag] $diag';
  }

  String _platformTag() {
    if (Platform.isIOS) return 'ios';
    if (Platform.isAndroid) return 'android';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isWindows) return 'windows';
    if (Platform.isLinux) return 'linux';
    return 'other';
  }

  @override
  void dispose() {
    _requestGeneration++;
    _cancelActiveRequest();
    _streamingSnapshotDisposed = true;
    _streamingSnapshot.dispose();
    super.dispose();
  }
}

/// 工具：去除 partialImageIndex 字段（onDone 时把残留 partial 升级为终态）
extension _AttachmentPartialUpgrade on AiChatAttachment {
  AiChatAttachment withoutPartialIndex() {
    if (partialImageIndex == null) return this;
    return AiChatAttachment(
      mimeType: mimeType,
      base64Data: base64Data,
      localPath: localPath,
      remoteUrl: remoteUrl,
      // partialImageIndex omitted → 升级为终态
    );
  }
}
