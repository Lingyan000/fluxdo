import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:anthropic_sdk_dart/anthropic_sdk_dart.dart' as a;
import 'package:dio/dio.dart' show DioException, DioExceptionType;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:googleai_dart/googleai_dart.dart' as g;
import 'package:http/http.dart' as http;
import 'package:openai_dart/openai_dart.dart' as o;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../l10n/ai_l10n.dart';
import '../models/ai_chat_attachment.dart';
import '../models/ai_chat_message.dart';
import '../utils/api_host_formatter.dart';
import '../utils/model_capabilities.dart';
import 'ai_package_logger.dart';
import '../models/ai_provider.dart';

/// 流式响应中的事件类型（统一各 SDK 输出）
sealed class AiChatChunk {
  const AiChatChunk();
}

/// 正文文本增量
class TextDelta extends AiChatChunk {
  const TextDelta(this.text);
  final String text;
}

/// 思考块（reasoning）文本增量
/// - Anthropic: Extended Thinking 块
/// - OpenAI: reasoning_content / reasoning（DeepSeek R1 / OpenRouter / vLLM 等）
class ThinkingDelta extends AiChatChunk {
  const ThinkingDelta(this.text);
  final String text;
}

/// Token 用量报告，流结束时发送
class UsageReport extends AiChatChunk {
  const UsageReport({this.promptTokens, this.responseTokens, this.cachedTokens});
  final int? promptTokens;
  final int? responseTokens;
  final int? cachedTokens;
}

/// 模型生成的图片（gpt-image / DALL-E 等）
///
/// 字节已写到本地文件，调用方持久化 [localPath] 即可。
///
/// 渐进式生成（partial_images）会先发送若干 [partialImageIndex] != null 的中间帧
/// （草图），最后才发送 [partialImageIndex] == null 的终态图。
/// 上层在收到终态图时应清掉所有 partial 帧。
class ImageGenerated extends AiChatChunk {
  const ImageGenerated({
    required this.localPath,
    required this.mimeType,
    this.partialImageIndex,
  });
  final String localPath;
  final String mimeType;
  final int? partialImageIndex;

  bool get isPartial => partialImageIndex != null;
}

/// 流式请求的诊断统计,sendChatStream 内部各 _stream 方法会写入。
///
/// 关键用途:emptyResponseError 拼诊断信息时区分多个层次:
/// - `httpStatus` / `respBytes`:HTTP 层真实收到的状态码 / 字节数
///   - status=200 bytes=0 → 服务端 200 但 body 立即关流(代理 bug)
///   - status=200 bytes>0 sdkEvents=0 → SDK 解析器跟上游 SSE 格式不兼容
///   - status!=200 → 上游真的报错了
/// - `sdkEvents`:SDK 内部 await for 收到的原始 event 数
/// - 上层 `chunks`:yield 给 UI 的 chunk 数
class ChatStreamStats {
  int sdkEvents = 0;
  int? httpStatus;
  int respBytes = 0;
  String? respContentType;
}

/// AI 聊天服务：直接基于各 LLM provider 的 SDK 实现统一流式接口。
///
/// - OpenAI / OpenAI Responses → `openai_dart` 4.x
/// - Anthropic（含 Extended Thinking）→ `anthropic_sdk_dart`
/// - Gemini → `googleai_dart`
///
/// 所有 SDK 都基于 `package:http`，通过 [bridgedClient] 注入应用 dio 网络栈。
class AiChatService {
  AiChatService({
    this.bridgedClient,
    this.enablePartialImages = false,
  });

  /// 可选 http.Client。传 [DioBackedHttpClient] 即可让所有请求复用应用网络栈。
  final http.Client? bridgedClient;

  /// 是否启用 gpt-image 系列的渐进式生成（partial frames）。
  /// 默认 false；需要 OpenAI 已验证 organization 的账号才能开启，
  /// 未验证账号开启会让服务端立即关流（onDone 时 buffer 空，报错）。
  final bool enablePartialImages;

  /// 仅供单测覆盖生成图落盘目录，不影响生产环境路径。
  @visibleForTesting
  Future<Directory> Function()? debugGeneratedImagesDirProvider;

  /// 仅供单测拦截生成图落盘写入，用于验证写图期间取消订阅不留孤儿文件。
  @visibleForTesting
  Future<void> Function(File file, Uint8List bytes)? debugWriteImageBytes;

  /// 仅供单测在 [ImageGenerated] 即将交付给最终订阅者 `onData` 前触发，
  /// 用于确定性复现「写盘已落盘但在交付给最终消费者前被取消/暂停」场景。
  @visibleForTesting
  void Function(ImageGenerated chunk)? debugBeforeDeliverImageChunk;

  /// 本地附件异步读盘超过该字节阈值时，经 `Isolate.run` 在后台线程执行 Base64 编码。
  @visibleForTesting
  int debugBase64IsolateThresholdBytes = 64 * 1024;

  /// 仅供单测统计/拦截本地附件异步读盘。
  @visibleForTesting
  Future<Uint8List> Function(File file)? debugReadAttachmentBytes;

  /// 仅供单测统计/拦截本地附件 Base64 编码。
  @visibleForTesting
  Future<String> Function(Uint8List bytes)? debugEncodeAttachmentBase64;

  final _LocalAttachmentBase64Cache _attachmentBase64Cache =
      _LocalAttachmentBase64Cache();

  @visibleForTesting
  void debugConfigureAttachmentCache({int? maxEntries, int? maxTotalBytes}) {
    _attachmentBase64Cache.configure(
      maxEntries: maxEntries,
      maxTotalBytes: maxTotalBytes,
    );
  }

  @visibleForTesting
  int get debugAttachmentCacheEntryCount => _attachmentBase64Cache.length;

  @visibleForTesting
  int get debugAttachmentCacheTotalBytes => _attachmentBase64Cache.totalBytes;

  @visibleForTesting
  void debugClearAttachmentCache() => _attachmentBase64Cache.clear();

  /// 供同包调用方判断 [stream] 是否已接管调用方传入的请求级 `http.Client` 生命周期。
  ///
  /// 当返回 `true` 时，由该流在取消/自然结束/异常出口精确调用一次 `client.close()`，
  /// 调用方无需在 `onDone`/`onError` 或取消订阅后重复关闭同一实例。
  static bool streamOwnsRequestClient(Stream<AiChatChunk> stream) =>
      stream is _CancellableAiChatStream && stream._ownsRequestClient;

  /// 包装底层 `async*` 流并透传取消与未交付图片所有权账本：
  /// 1. 异步读盘/Isolate 编码恢复后若消费者已取消，立即中止后续 I/O 与网络请求；
  /// 2. 追踪所有已落盘但尚未真正同步送达最终订阅者 `onData` 的 `ImageGenerated` 路径
  ///    （含 `async*` 内部队列、转发队列或 `pause()` 缓冲中的事件），在 `cancel()` 或
  ///    异常提前终止时由本层串行合流兜底删除，杜绝孤儿图片文件泄漏；
  /// 3. 对调用方显式传入的请求级 [ownedRequestClient]（绝不含共享 [bridgedClient]）
  ///    在流结束或取消时幂等关闭，避免各 SDK 跳过外部 httpClient 关闭导致连接泄漏。
  Stream<AiChatChunk> _runCancellableStream(
    Stream<AiChatChunk> Function(_StreamExecutionContext ctx) buildStream, {
    http.Client? ownedRequestClient,
  }) {
    return _CancellableAiChatStream(
      buildStream: buildStream,
      deleteOrphanFile: _deleteFileQuietly,
      beforeDeliverImage: () => debugBeforeDeliverImageChunk,
      onFinalize: ownedRequestClient?.close,
    );
  }

  Stream<AiChatChunk> sendChatStream({
    required AiProvider provider,
    required String model,
    required String apiKey,
    required List<AiChatMessage> messages,
    String? systemPrompt,
    ThinkingConfig thinkingConfig = const ThinkingConfig(),
    /// 仅图像生成路径使用：话题上下文摘要（含标题+正文楼层），
    /// 会被前置拼接到 image prompt 之前，让生成的图与话题相关。
    /// 文本聊天路径忽略此参数（话题上下文走 [messages] 注入）。
    String? imagePromptContext,
    /// 仅图像生成路径使用：用户在 PromptPreset 维度面板选择的 aspect。
    /// 取值 '1:1' / '16:9' / '9:16' / '4:3' / '3:4'，null = 用模型默认。
    String? imageAspect,
    /// 可取消的 HTTP client。外部 close 后底层 HTTP 连接立即断开，
    /// 不再等 stream 自然结束。未传则 fallback 到 [bridgedClient]。
    http.Client? requestClient,
    /// 可选的诊断统计对象,各 _stream 内部会写入 SDK 收到的原始 event 数。
    ChatStreamStats? stats,
  }) {
    final effectiveClient = requestClient ?? bridgedClient;
    final ownedRequestClient =
        requestClient != null && !identical(requestClient, bridgedClient)
            ? requestClient
            : null;
    // OpenAI 系图像模型（gpt-image-* / dall-e-* / grok-2-image / cogview /
    // qwen-image / sd / flux / midjourney 经 OpenAI 兼容代理等）走
    // /images/generations 端点。
    // 路由判断从「硬编码 prefix」改为「ModelCapabilities.isImageOutputModel
    // 正则」，覆盖所有主流图像生成模型 id。
    if (_isOpenAIImageRoute(provider, model)) {
      return _runCancellableStream(
        (ctx) => _streamOpenAiImageGeneration(
          baseUrl: provider.baseUrl,
          apiKey: apiKey,
          model: model,
          messages: messages,
          contextSummary: imagePromptContext,
          imageAspect: imageAspect,
          httpClient: effectiveClient,
          stats: stats,
          streamContext: ctx,
        ),
        ownedRequestClient: ownedRequestClient,
      );
    }
    if (_isGeminiImageRoute(provider, model)) {
      return _runCancellableStream(
        (ctx) => _streamGeminiImageGeneration(
          baseUrl: provider.baseUrl,
          apiKey: apiKey,
          model: model,
          messages: messages,
          contextSummary: imagePromptContext,
          imageAspect: imageAspect,
          httpClient: effectiveClient,
          stats: stats,
          streamContext: ctx,
        ),
        ownedRequestClient: ownedRequestClient,
      );
    }
    switch (provider.type) {
      case AiProviderType.openai:
        return _runCancellableStream(
          (ctx) => _streamOpenAi(
            baseUrl: provider.baseUrl,
            apiKey: apiKey,
            model: model,
            messages: messages,
            systemPrompt: systemPrompt,
            thinkingConfig: thinkingConfig,
            httpClient: effectiveClient,
            stats: stats,
            isCancelled: ctx.isCancelled,
          ),
          ownedRequestClient: ownedRequestClient,
        );
      case AiProviderType.openaiResponse:
        return _runCancellableStream(
          (ctx) => _streamOpenAiResponses(
            baseUrl: provider.baseUrl,
            apiKey: apiKey,
            model: model,
            messages: messages,
            systemPrompt: systemPrompt,
            httpClient: effectiveClient,
            stats: stats,
            isCancelled: ctx.isCancelled,
          ),
          ownedRequestClient: ownedRequestClient,
        );
      case AiProviderType.gemini:
        return _runCancellableStream(
          (ctx) => _streamGemini(
            baseUrl: provider.baseUrl,
            apiKey: apiKey,
            model: model,
            messages: messages,
            systemPrompt: systemPrompt,
            thinkingConfig: thinkingConfig,
            httpClient: effectiveClient,
            stats: stats,
            isCancelled: ctx.isCancelled,
          ),
          ownedRequestClient: ownedRequestClient,
        );
      case AiProviderType.anthropic:
        return _runCancellableStream(
          (ctx) => _streamAnthropic(
            baseUrl: provider.baseUrl,
            apiKey: apiKey,
            model: model,
            messages: messages,
            systemPrompt: systemPrompt,
            thinkingConfig: thinkingConfig,
            httpClient: effectiveClient,
            stats: stats,
            isCancelled: ctx.isCancelled,
          ),
          ownedRequestClient: ownedRequestClient,
        );
    }
  }

  /// 检测是否为 OpenAI 系（含 OpenAI 兼容代理）图像生成模型。
  /// 覆盖：gpt-image-* / chatgpt-image-* / dall-e-* / grok-2-image /
  /// cogview / qwen-image / sd / flux / midjourney 等所有走
  /// /v1/images/generations 端点的模型。
  ///
  /// Gemini 自己的 image 模型（gemini-*-image / imagen-*）走 [_isGeminiImageRoute]。
  bool _isOpenAIImageRoute(AiProvider provider, String modelId) {
    if (provider.type != AiProviderType.openai &&
        provider.type != AiProviderType.openaiResponse) {
      return false;
    }
    return ModelCapabilities.isImageOutputModel(modelId);
  }

  /// 检测是否为 Google 原生图像生成模型。
  /// 覆盖：gemini-2.5-flash-image / gemini-3-(flash|pro)-image / imagen-* 等。
  bool _isGeminiImageRoute(AiProvider provider, String modelId) {
    if (provider.type != AiProviderType.gemini) return false;
    return ModelCapabilities.isImageOutputModel(modelId);
  }

  // ────────────────────────── OpenAI Chat Completions ──────────────────────────

  Stream<AiChatChunk> _streamOpenAi({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiChatMessage> messages,
    String? systemPrompt,
    ThinkingConfig thinkingConfig = const ThinkingConfig(),
    http.Client? httpClient,
    ChatStreamStats? stats,
    required bool Function() isCancelled,
  }) async* {
    final client = _createOpenAIClient(baseUrl, apiKey, httpClient: httpClient);
    try {
      final openAiMessages = await _toOpenAiMessages(
        systemPrompt,
        messages,
        isCancelled: isCancelled,
      );
      if (isCancelled()) return;
      final request = o.ChatCompletionCreateRequest(
        model: model,
        messages: openAiMessages,
        streamOptions: const o.StreamOptions(includeUsage: true),
        reasoningEffort: _toOpenAiReasoningEffort(thinkingConfig),
      );
      int? promptTokens;
      int? responseTokens;
      int? cachedTokens;
      try {
        await for (final event in client.chat.completions.createStream(
          request,
        )) {
          stats?.sdkEvents++;
          final delta = event.choices?.firstOrNull?.delta;
          if (delta != null) {
            final text = delta.content;
            if (text != null && text.isNotEmpty) yield TextDelta(text);
            final reasoning = delta.reasoningContent ?? delta.reasoning;
            if (reasoning != null && reasoning.isNotEmpty) {
              yield ThinkingDelta(reasoning);
            }
          }
          final usage = event.usage;
          if (usage != null) {
            promptTokens = usage.promptTokens;
            responseTokens = usage.completionTokens;
            cachedTokens = usage.promptTokensDetails?.cachedTokens;
          }
        }
      } catch (e) {
        if (isCancelled()) return;
        throw _mapError(e);
      }
      if (promptTokens != null || responseTokens != null) {
        yield UsageReport(
          promptTokens: promptTokens,
          responseTokens: responseTokens,
          cachedTokens: cachedTokens,
        );
      }
    } finally {
      client.close();
    }
  }

  /// 对 5xx 错误自动重试（含 502/503/504 上游代理超时）。
  ///
  /// openai_dart 4.x 默认只对幂等方法（GET/PUT/DELETE 等）重试 5xx，
  /// POST 不重试。而代理服务器（one-api / aihubmix）的 504 通常不是
  /// OpenAI 真的故障，重试一下大概率能成功。Cherry Studio 用的 Vercel AI SDK
  /// 默认对 POST 也重试 5xx，体验更好。
  Future<T> _withServerErrorRetry<T>(
    Future<T> Function() task, {
    int maxAttempts = 3,
    bool Function()? isCancelled,
  }) async {
    Object? lastError;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        return await task();
      } catch (e) {
        lastError = e;
        if (isCancelled?.call() == true) rethrow;
        final shouldRetry = _isTransientServerError(e) && attempt < maxAttempts;
        if (!shouldRetry) rethrow;
        // 指数退避：2s, 4s, 8s（最多 8s）
        final waitSec = 1 << attempt;
        await Future<void>.delayed(Duration(seconds: waitSec.clamp(2, 8)));
        if (isCancelled?.call() == true) rethrow;
      }
    }
    throw lastError!;
  }

  bool _isTransientServerError(Object e) {
    if (e is o.InternalServerException) {
      // 502 / 503 / 504 是典型的上游瞬时问题，500 可能是 OpenAI 真的故障也重试
      return e.statusCode >= 500 && e.statusCode < 600;
    }
    if (e is a.ApiException) {
      // Anthropic 走代理同样会遇到 5xx 瞬时问题(one-api / 自建反代)
      final code = e.statusCode;
      return code >= 500 && code < 600;
    }
    return false;
  }

  // ────────────────────────── OpenAI Images API（gpt-image / DALL-E） ──────────────────────────

  Stream<AiChatChunk> _streamOpenAiImageGeneration({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiChatMessage> messages,
    String? contextSummary,
    String? imageAspect,
    http.Client? httpClient,
    ChatStreamStats? stats,
    required _StreamExecutionContext streamContext,
  }) async* {
    // 提取最后一条 user 消息作为 prompt
    AiChatMessage? lastUser;
    for (var i = messages.length - 1; i >= 0; i--) {
      if (messages[i].role == ChatRole.user) {
        lastUser = messages[i];
        break;
      }
    }
    final userPrompt = (lastUser?.content ?? '').trim();
    if (userPrompt.isEmpty) {
      throw Exception(AiL10n.current.emptyResponseError);
    }
    // 拼接话题上下文（如果有），让生成的图与话题相关
    final prompt = _buildImagePrompt(contextSummary, userPrompt);
    final size = _aspectToOpenAiSize(imageAspect);

    final inputAttachments = lastUser?.attachments ?? const [];
    final hasInput = inputAttachments.isNotEmpty;

    final client = _createOpenAIClient(baseUrl, apiKey, httpClient: httpClient);
    try {
      // gpt-image 系列原生支持流式 partial frames（先发草图后发终态）。
      // dall-e-2/3 不支持 stream，会被 SDK 自动忽略 stream 参数走非流式。
      // 用 partialImages: 2 让用户更早看到雏形（5-10s 出第一张草图，30s 出终态）。
      final supportsPartial = _supportsPartialImages(model);
      final partialImages = supportsPartial ? 2 : null;

      try {
        if (hasInput) {
          final att = inputAttachments.first;
          final bytes = await _attachmentBytes(att);
          if (streamContext.isCancelled()) return;
          if (supportsPartial) {
            yield* _consumeImageEditStream(
              client.images.editStream(
                o.ImageEditRequest(
                  model: model,
                  prompt: prompt,
                  image: bytes,
                  imageFilename: 'input.${_extFromMime(att.mimeType)}',
                  partialImages: partialImages,
                  size: size,
                ),
              ),
              stats: stats,
              unhandedImagePaths: streamContext.unhandedImagePaths,
            );
          } else {
            // 504/502/503 自动重试 3 次（绕过 openai_dart 4.x 对 POST 不重试的限制）
            final response = await _withServerErrorRetry(
              () => client.images.edit(
                o.ImageEditRequest(
                  model: model,
                  prompt: prompt,
                  image: bytes,
                  imageFilename: 'input.${_extFromMime(att.mimeType)}',
                  size: size,
                ),
              ),
              isCancelled: streamContext.isCancelled,
            );
            if (streamContext.isCancelled()) return;
            yield* _emitImageResponse(
              response,
              unhandedImagePaths: streamContext.unhandedImagePaths,
            );
          }
        } else {
          if (supportsPartial) {
            yield* _consumeImageGenStream(
              client.images.generateStream(
                o.ImageGenerationRequest(
                  model: model,
                  prompt: prompt,
                  partialImages: partialImages,
                  size: size,
                ),
              ),
              stats: stats,
              unhandedImagePaths: streamContext.unhandedImagePaths,
            );
          } else {
            final response = await _withServerErrorRetry(
              () => client.images.generate(
                o.ImageGenerationRequest(
                  model: model,
                  prompt: prompt,
                  size: size,
                ),
              ),
              isCancelled: streamContext.isCancelled,
            );
            if (streamContext.isCancelled()) return;
            yield* _emitImageResponse(
              response,
              unhandedImagePaths: streamContext.unhandedImagePaths,
            );
          }
        }
      } catch (e) {
        if (streamContext.isCancelled()) return;
        throw _mapError(e);
      }
    } finally {
      client.close();
    }
  }

  /// 把 PromptPreset 的 aspect ('1:1' / '16:9' / ...) 映射到 OpenAI ImageSize。
  ///
  /// gpt-image-1 / chatgpt-image 支持 `auto` + 1024x1024 / 1536x1024 / 1024x1536。
  /// dall-e-3 支持 1024x1024 / 1792x1024 / 1024x1792。
  /// dall-e-2 仅 256/512/1024 方图。
  ///
  /// 我们用一个尽量兼容的映射：1:1 → 1024，16:9/4:3 偏宽 → 1792x1024，
  /// 9:16/3:4 偏高 → 1024x1792。null 或未识别值返回 null（用模型默认）。
  o.ImageSize? _aspectToOpenAiSize(String? aspect) {
    if (aspect == null || aspect.isEmpty) return null;
    switch (aspect) {
      case '1:1':
        return o.ImageSize.size1024x1024;
      case '16:9':
      case '4:3':
        return o.ImageSize.size1792x1024;
      case '9:16':
      case '3:4':
        return o.ImageSize.size1024x1792;
      default:
        return null;
    }
  }

  /// 是否启用 streaming + partial_images。
  ///
  /// 默认关闭（构造时 [enablePartialImages] 默认 false）：
  /// - OpenAI gpt-image streaming 要求 organization 完成 verification，
  ///   未验证的 org 会收到 200 响应但 stream 立即关闭、无任何事件
  /// - 用户在设置里主动启用后才走 stream 路径
  /// - 仅 gpt-image-* / chatgpt-image-* 系列支持，dall-e 系列即使开启也走非流式
  bool _supportsPartialImages(String modelId) {
    if (!enablePartialImages) return false;
    final id = modelId.toLowerCase();
    return id.startsWith('gpt-image-') || id.startsWith('chatgpt-image-');
  }

  /// 消费 generateStream 事件流，把 partial 帧和终态帧统一映射成 [ImageGenerated]
  Stream<AiChatChunk> _consumeImageGenStream(
    Stream<o.ImageGenStreamEvent> stream, {
    ChatStreamStats? stats,
    Set<String>? unhandedImagePaths,
  }) async* {
    await for (final event in stream) {
      stats?.sdkEvents++;
      switch (event) {
        case o.ImageGenPartialImageEvent e:
          final mime = _outputFormatToMime(e.outputFormat);
          yield* _saveAndEmitImage(
            loadBytes: () async => _decodeBase64Image(e.b64Json),
            mime: mime,
            partialImageIndex: e.partialImageIndex,
            unhandedImagePaths: unhandedImagePaths,
          );
        case o.ImageGenCompletedEvent e:
          final mime = _outputFormatToMime(e.outputFormat);
          yield* _saveAndEmitImage(
            loadBytes: () async => _decodeBase64Image(e.b64Json),
            mime: mime,
            unhandedImagePaths: unhandedImagePaths,
          );
          yield UsageReport(
            promptTokens: e.usage.inputTokens,
            responseTokens: e.usage.outputTokens,
          );
        case o.ImageGenUnknownEvent _:
          break;
      }
    }
  }

  /// 消费 editStream 事件流，同 [_consumeImageGenStream] 风格
  Stream<AiChatChunk> _consumeImageEditStream(
    Stream<o.ImageEditStreamEvent> stream, {
    ChatStreamStats? stats,
    Set<String>? unhandedImagePaths,
  }) async* {
    await for (final event in stream) {
      stats?.sdkEvents++;
      switch (event) {
        case o.ImageEditPartialImageEvent e:
          final mime = _outputFormatToMime(e.outputFormat);
          yield* _saveAndEmitImage(
            loadBytes: () async => _decodeBase64Image(e.b64Json),
            mime: mime,
            partialImageIndex: e.partialImageIndex,
            unhandedImagePaths: unhandedImagePaths,
          );
        case o.ImageEditCompletedEvent e:
          final mime = _outputFormatToMime(e.outputFormat);
          yield* _saveAndEmitImage(
            loadBytes: () async => _decodeBase64Image(e.b64Json),
            mime: mime,
            unhandedImagePaths: unhandedImagePaths,
          );
          yield UsageReport(
            promptTokens: e.usage.inputTokens,
            responseTokens: e.usage.outputTokens,
          );
        case o.ImageEditUnknownEvent _:
          break;
      }
    }
  }

  String _outputFormatToMime(o.ImageOutputFormat fmt) {
    switch (fmt.toJson()) {
      case 'jpeg':
      case 'jpg':
        return 'image/jpeg';
      case 'webp':
        return 'image/webp';
      case 'png':
      default:
        return 'image/png';
    }
  }

  Uint8List _decodeBase64Image(String b64) {
    final cleaned = b64.replaceAll(RegExp(r'\s'), '');
    try {
      return base64Decode(cleaned);
    } catch (e) {
      throw Exception('Failed to decode image base64: $e');
    }
  }

  /// 将生成图字节安全落盘并发射 [ImageGenerated]。
  ///
  /// 若消费者在下载/解码/写盘期间取消订阅，写盘返回后立即删除未交付的本地文件；
  /// 同时在落盘瞬间将路径登记进 [unhandedImagePaths]，直到最终下游订阅者真正收到
  /// `onData(ImageGenerated)` 才核销所有权，避免 `async*` 或暂停队列在取消时漏删孤儿。
  Stream<AiChatChunk> _saveAndEmitImage({
    required Future<Uint8List> Function() loadBytes,
    required String mime,
    int? partialImageIndex,
    bool ignoreError = false,
    Set<String>? unhandedImagePaths,
  }) {
    var cancelled = false;
    var delivered = false;
    String? savedPath;
    final done = Completer<void>();

    late final StreamController<AiChatChunk> controller;
    controller = StreamController<AiChatChunk>(
      sync: true,
      onListen: () {
        unawaited(() async {
          try {
            final bytes = await loadBytes();
            if (cancelled) return;
            final localPath = await _saveImageBytes(bytes, mime);
            savedPath = localPath;
            unhandedImagePaths?.add(localPath);
            if (cancelled || controller.isClosed) return;
            delivered = true;
            controller.add(
              ImageGenerated(
                localPath: localPath,
                mimeType: mime,
                partialImageIndex: partialImageIndex,
              ),
            );
          } catch (e, st) {
            if (!cancelled && !ignoreError && !controller.isClosed) {
              controller.addError(e, st);
            }
          } finally {
            final pathToDelete = savedPath;
            if (!delivered && pathToDelete != null) {
              unhandedImagePaths?.remove(pathToDelete);
              await _deleteFileQuietly(pathToDelete);
            }
            if (!controller.isClosed) {
              unawaited(controller.close());
            }
            if (!done.isCompleted) {
              done.complete();
            }
          }
        }());
      },
      onCancel: () {
        cancelled = true;
        return done.future;
      },
    );

    return controller.stream;
  }

  /// 非流式响应回退：dall-e 系列走这里
  Stream<AiChatChunk> _emitImageResponse(
    o.ImageResponse response, {
    Set<String>? unhandedImagePaths,
  }) async* {
    final outputMime = _imageResponseMime(response);
    for (final image in response.data) {
      final url = image.url;
      if (url != null && url.isNotEmpty) {
        yield* _saveAndEmitImage(
          loadBytes: () => _downloadImage(url),
          mime: outputMime,
          unhandedImagePaths: unhandedImagePaths,
        );
        continue;
      }
      final b64 = image.b64Json;
      if (b64 == null || b64.isEmpty) continue;
      yield* _saveAndEmitImage(
        loadBytes: () async => _decodeBase64Image(b64),
        mime: outputMime,
        unhandedImagePaths: unhandedImagePaths,
      );
    }
    final usage = response.usage;
    if (usage != null) {
      yield UsageReport(
        promptTokens: usage.inputTokens,
        responseTokens: usage.outputTokens,
      );
    }
  }

  Future<Uint8List> _attachmentBytes(AiChatAttachment att) async {
    final base64Data = att.base64Data;
    if (base64Data != null && base64Data.isNotEmpty) {
      return base64Decode(base64Data.replaceAll(RegExp(r'\s'), ''));
    }
    final localPath = att.localPath;
    if (localPath != null && localPath.isNotEmpty) {
      return File(localPath).readAsBytes();
    }
    final remoteUrl = att.remoteUrl;
    if (remoteUrl != null && remoteUrl.isNotEmpty) {
      return _downloadImage(remoteUrl);
    }
    throw Exception('Attachment has no usable image source');
  }

  Future<Uint8List> _downloadImage(String url) async {
    final client = bridgedClient ?? http.Client();
    try {
      final resp = await client.get(Uri.parse(url));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw Exception('Failed to download image: HTTP ${resp.statusCode}');
      }
      return resp.bodyBytes;
    } finally {
      // 仅当 fallback http.Client() 时关闭；bridgedClient 由外部管理
      if (bridgedClient == null) client.close();
    }
  }

  Future<String> _saveImageBytes(Uint8List bytes, String mime) async {
    final dirProvider = debugGeneratedImagesDirProvider;
    final imagesDir = dirProvider != null
        ? await dirProvider()
        : Directory(
            p.join(
              (await getApplicationDocumentsDirectory()).path,
              'ai_generated_images',
            ),
          );
    if (!imagesDir.existsSync()) imagesDir.createSync(recursive: true);
    final ext = _extFromMime(mime);
    final filename = '${DateTime.now().millisecondsSinceEpoch}_'
        '${const Uuid().v4().substring(0, 8)}.$ext';
    final file = File(p.join(imagesDir.path, filename));
    try {
      final writer = debugWriteImageBytes;
      if (writer != null) {
        await writer(file, bytes);
      } else {
        await file.writeAsBytes(bytes);
      }
      return file.path;
    } catch (_) {
      await _deleteFileQuietly(file.path);
      rethrow;
    }
  }

  Future<void> _deleteFileQuietly(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // 清理失败静默忽略，避免掩盖主流程或取消流程
    }
  }

  String _imageResponseMime(o.ImageResponse response) {
    final fmt = response.outputFormat?.toJson();
    switch (fmt) {
      case 'jpeg':
      case 'jpg':
        return 'image/jpeg';
      case 'webp':
        return 'image/webp';
      case 'png':
        return 'image/png';
    }
    // gpt-image 系列默认 png
    return 'image/png';
  }

  String _extFromMime(String mime) {
    switch (mime.toLowerCase()) {
      case 'image/jpeg':
      case 'image/jpg':
        return 'jpg';
      case 'image/webp':
        return 'webp';
      case 'image/gif':
        return 'gif';
      case 'image/png':
      default:
        return 'png';
    }
  }

  // ────────────────────────── OpenAI Responses API ──────────────────────────

  Stream<AiChatChunk> _streamOpenAiResponses({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiChatMessage> messages,
    String? systemPrompt,
    http.Client? httpClient,
    ChatStreamStats? stats,
    required bool Function() isCancelled,
  }) async* {
    final client = _createOpenAIClient(baseUrl, apiKey, httpClient: httpClient);
    try {
      final responsesInput = await _toResponsesInput(
        messages,
        isCancelled: isCancelled,
      );
      if (isCancelled()) return;
      final request = o.CreateResponseRequest(
        model: model,
        input: responsesInput,
        instructions: systemPrompt,
      );
      int? promptTokens;
      int? responseTokens;
      try {
        await for (final event in client.responses.createStream(request)) {
          stats?.sdkEvents++;
          switch (event) {
            case final o.OutputTextDeltaEvent e:
              if (e.delta.isNotEmpty) yield TextDelta(e.delta);
            case final o.ResponseCompletedEvent e:
              promptTokens = e.response.usage?.inputTokens;
              responseTokens = e.response.usage?.outputTokens;
            case final o.ResponseFailedEvent e:
              throw Exception(
                e.response.error?.message ?? 'Responses API failed',
              );
            default:
              break;
          }
        }
      } catch (e) {
        if (isCancelled()) return;
        throw _mapError(e);
      }
      if (promptTokens != null || responseTokens != null) {
        yield UsageReport(
          promptTokens: promptTokens,
          responseTokens: responseTokens,
        );
      }
    } finally {
      client.close();
    }
  }

  o.OpenAIClient _createOpenAIClient(String baseUrl, String apiKey,
      {http.Client? httpClient}) {
    return o.OpenAIClient(
      config: o.OpenAIConfig(
        authProvider: o.ApiKeyProvider(apiKey),
        baseUrl: ApiHostFormatter.format(baseUrl),
      ),
      httpClient: httpClient ?? bridgedClient,
    );
  }

  // ────────────────────────── Gemini ──────────────────────────

  Stream<AiChatChunk> _streamGemini({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiChatMessage> messages,
    String? systemPrompt,
    ThinkingConfig thinkingConfig = const ThinkingConfig(),
    http.Client? httpClient,
    ChatStreamStats? stats,
    required bool Function() isCancelled,
  }) async* {
    final client = g.GoogleAIClient(
      config: g.GoogleAIConfig(
        authProvider: g.ApiKeyProvider(apiKey),
        // googleai_dart 自己拼 /v1beta,baseUrl 不能含版本号。
        // 先 format(supportApiVersion=false) 处理 # 转义 + 去尾斜杠,
        // 再 _stripGeminiVersion 去掉用户可能配的 /v1beta。
        baseUrl: baseUrl.isEmpty
            ? 'https://generativelanguage.googleapis.com'
            : _stripGeminiVersion(
                ApiHostFormatter.format(baseUrl, supportApiVersion: false),
              ),
        apiMode: g.ApiMode.googleAI,
      ),
      httpClient: httpClient ?? bridgedClient,
    );
    try {
      final geminiContents = await _toGeminiContents(
        messages,
        isCancelled: isCancelled,
      );
      if (isCancelled()) return;
      final request = g.GenerateContentRequest(
        contents: geminiContents,
        systemInstruction: systemPrompt == null
            ? null
            : g.Content(parts: [g.Part.text(systemPrompt)]),
        generationConfig: thinkingConfig.level == ThinkingLevel.off
            ? null
            : g.GenerationConfig(
                thinkingConfig: _toGeminiThinkingConfig(thinkingConfig),
              ),
      );
      int? promptTokens;
      int? responseTokens;
      try {
        await for (final response in client.models.streamGenerateContent(
          model: model,
          request: request,
        )) {
          stats?.sdkEvents++;
          final parts = response.candidates?.firstOrNull?.content?.parts ?? [];
          for (final part in parts) {
            if (part is g.TextPart && part.text.isNotEmpty) {
              if (part.thought == true) {
                yield ThinkingDelta(part.text);
              } else {
                yield TextDelta(part.text);
              }
            }
          }
          final usage = response.usageMetadata;
          if (usage != null) {
            promptTokens = usage.promptTokenCount;
            responseTokens = usage.candidatesTokenCount;
          }
        }
      } catch (e) {
        if (isCancelled()) return;
        throw _mapError(e);
      }
      if (promptTokens != null || responseTokens != null) {
        yield UsageReport(
          promptTokens: promptTokens,
          responseTokens: responseTokens,
        );
      }
    } finally {
      client.close();
    }
  }

  // ────────────────────────── Gemini Image (gemini-*-image / imagen-*) ──────────────────────────

  /// Google 原生图像生成。
  ///
  /// 跟 Chat 不同：走 `streamGenerateContent` + `generationConfig.responseModalities=[image,text]`，
  /// 响应里 candidates[0].content.parts 含 [InlineDataPart]（mime + base64）。
  ///
  /// gemini-2.5-flash-image / gemini-3-flash-image 系列原生支持流式，
  /// 可能边描述边出图（多个 part）；imagen-* 走 Vertex 端点不在本路径覆盖。
  Stream<AiChatChunk> _streamGeminiImageGeneration({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiChatMessage> messages,
    String? contextSummary,
    String? imageAspect,
    http.Client? httpClient,
    ChatStreamStats? stats,
    required _StreamExecutionContext streamContext,
  }) async* {
    AiChatMessage? lastUser;
    for (var i = messages.length - 1; i >= 0; i--) {
      if (messages[i].role == ChatRole.user) {
        lastUser = messages[i];
        break;
      }
    }
    final userPrompt = (lastUser?.content ?? '').trim();
    if (userPrompt.isEmpty) {
      throw Exception(AiL10n.current.emptyResponseError);
    }
    // Gemini 通过修改 messages 注入 context 比较麻烦，
    // 我们直接把 contextSummary 拼到最后一条 user prompt 前。
    // 同时要把这条 user content 改成增强版，重建 contents。
    final prompt = _buildImagePrompt(contextSummary, userPrompt);

    final client = g.GoogleAIClient(
      config: g.GoogleAIConfig(
        authProvider: g.ApiKeyProvider(apiKey),
        // googleai_dart 自己拼 /v1beta,baseUrl 不能含版本号。
        // 先 format(supportApiVersion=false) 处理 # 转义 + 去尾斜杠,
        // 再 _stripGeminiVersion 去掉用户可能配的 /v1beta。
        baseUrl: baseUrl.isEmpty
            ? 'https://generativelanguage.googleapis.com'
            : _stripGeminiVersion(
                ApiHostFormatter.format(baseUrl, supportApiVersion: false),
              ),
        apiMode: g.ApiMode.googleAI,
      ),
      httpClient: httpClient ?? bridgedClient,
    );

    try {
      // 复用普通 chat 的消息转换（带附件作为输入图，也支持 image edit 场景）；
      // 但要把最后一条 user 文本替换成增强版 prompt（拼了话题上下文）
      final messagesWithEnhancedPrompt = _replaceLastUserContent(messages, prompt);
      final contents = await _toGeminiContents(
        messagesWithEnhancedPrompt,
        isCancelled: streamContext.isCancelled,
      );
      if (streamContext.isCancelled()) return;
      final request = g.GenerateContentRequest(
        contents: contents,
        generationConfig: g.GenerationConfig(
          // 关键：要求模型同时输出图像和文本（image-only 会拒绝纯文本 prompt）
          responseModalities: const [g.ResponseModality.image, g.ResponseModality.text],
          // aspect ratio 用 imageConfig.aspectRatio 透传（gemini-3-image preview 支持）
          imageConfig: imageAspect != null
              ? g.ImageConfig(aspectRatio: imageAspect)
              : null,
        ),
      );

      int? promptTokens;
      int? responseTokens;
      try {
        await for (final response in client.models.streamGenerateContent(
          model: model,
          request: request,
        )) {
          stats?.sdkEvents++;
          final parts =
              response.candidates?.firstOrNull?.content?.parts ?? const [];
          for (final part in parts) {
            if (part is g.TextPart && part.text.isNotEmpty) {
              yield TextDelta(part.text);
            } else if (part is g.InlineDataPart) {
              final blob = part.inlineData;
              final mime = blob.mimeType.isEmpty ? 'image/png' : blob.mimeType;
              yield* _saveAndEmitImage(
                loadBytes: () async => base64Decode(
                  blob.data.replaceAll(RegExp(r'\s'), ''),
                ),
                mime: mime,
                ignoreError: true,
                unhandedImagePaths: streamContext.unhandedImagePaths,
              );
            }
          }
          final usage = response.usageMetadata;
          if (usage != null) {
            promptTokens = usage.promptTokenCount;
            responseTokens = usage.candidatesTokenCount;
          }
        }
      } catch (e) {
        if (streamContext.isCancelled()) return;
        throw _mapError(e);
      }

      if (promptTokens != null || responseTokens != null) {
        yield UsageReport(
          promptTokens: promptTokens,
          responseTokens: responseTokens,
        );
      }
    } finally {
      client.close();
    }
  }

  // ────────────────────────── Anthropic（含 Extended Thinking） ──────────────────────────

  Stream<AiChatChunk> _streamAnthropic({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiChatMessage> messages,
    String? systemPrompt,
    ThinkingConfig thinkingConfig = const ThinkingConfig(),
    http.Client? httpClient,
    ChatStreamStats? stats,
    required bool Function() isCancelled,
  }) async* {
    final effectiveClient = httpClient ?? bridgedClient;
    final base = ApiHostFormatter.format(baseUrl);
    final uri = Uri.parse(base.isEmpty ? 'https://api.anthropic.com/v1' : base);
    final endpoint = uri.replace(path: '${uri.path}/messages');
    final transport = effectiveClient ?? http.Client();
    final client = a.AnthropicClient(
      config: a.AnthropicConfig(
        baseUrl: uri.origin,
        apiVersion: a.AnthropicConfig.legacyApiVersion,
        authProvider: a.ApiKeyProvider(apiKey),
        retryPolicy: const a.RetryPolicy(maxRetries: 0),
      ),
      httpClient: _AnthropicMessagesClient(transport, stats, endpoint),
    );

    final budgetTokens = _toAnthropicBudget(thinkingConfig);

    int? promptTokens;
    int? responseTokens;
    int? cachedTokens;
    try {
      final anthropicMessages = await _toAnthropicMessages(
        messages,
        isCancelled: isCancelled,
      );
      if (isCancelled()) return;
      final request = a.MessageCreateRequest(
        model: model,
        messages: anthropicMessages,
        maxTokens: thinkingConfig.isEnabled ? 16384 : 8192,
        system: systemPrompt == null
            ? null
            : a.SystemPrompt.blocks([
                a.SystemTextBlock(
                  text: systemPrompt,
                  cacheControl: const a.CacheControlEphemeral(),
                ),
              ]),
        thinking: budgetTokens != null
            ? a.ThinkingConfig.enabled(
                budgetTokens: budgetTokens,
              )
            : null,
      );
      // 5xx 自动重试,仅在 yield 任何 chunk 之前重试。一旦上层收到第一个
      // text/thinking,重试就会让 UI 文本回滚重出,体验差;所以用 hasYielded
      // 标记,触发 yield 之后再失败就直接抛。
      var hasYielded = false;
      Object? lastError;
      const maxAttempts = 3;
      for (var i = 1; i <= maxAttempts; i++) {
        try {
          await for (final event
              in client.messages.createStream(request)) {
            stats?.sdkEvents++;
            switch (event) {
              case final a.MessageStartEvent e:
                promptTokens = e.message.usage.inputTokens;
                responseTokens = e.message.usage.outputTokens;
                cachedTokens = e.message.usage.cacheReadInputTokens;
              case final a.ContentBlockDeltaEvent e:
                switch (e.delta) {
                  case final a.TextDelta d:
                    if (d.text.isNotEmpty) {
                      hasYielded = true;
                      yield TextDelta(d.text);
                    }
                  case final a.ThinkingDelta d:
                    if (d.thinking.isNotEmpty) {
                      hasYielded = true;
                      yield ThinkingDelta(d.thinking);
                    }
                  default:
                    break;
                }
              case final a.ErrorEvent e:
                throw Exception(e.message);
              case final a.MessageDeltaEvent e:
                // MessageDelta 阶段的 usage 是 output 的最终值
                responseTokens = e.usage.outputTokens;
              default:
                break;
            }
          }
          lastError = null;
          break;
        } catch (e) {
          if (isCancelled()) return;
          lastError = e;
          final canRetry =
              !hasYielded && i < maxAttempts && _isTransientServerError(e);
          if (!canRetry) break;
          await Future<void>.delayed(Duration(seconds: (1 << i).clamp(2, 8)));
          if (isCancelled()) return;
        }
      }
      if (isCancelled()) return;
      if (lastError != null) throw _mapError(lastError);
    } finally {
      client.close();
      if (effectiveClient == null) transport.close();
    }

    if (promptTokens != null || responseTokens != null) {
      yield UsageReport(
        promptTokens: promptTokens,
        responseTokens: responseTokens,
        cachedTokens: cachedTokens,
      );
    }
  }

  // ────────────────────────── 本地附件异步读盘 + LRU Base64 编码缓存 ──────────────────────────

  static String _encodeBase64Bytes(Uint8List bytes) => base64Encode(bytes);

  static Future<String> _encodeBase64InIsolate(Uint8List bytes) =>
      Isolate.run(() => _encodeBase64Bytes(bytes));

  /// 异步读取本地图片并编码为 Base64，带 `(canonicalPath, size, mtime)` 有界 LRU 缓存。
  ///
  /// - 文件不存在或读盘失败时自动清理旧缓存并安全返回 `null`（跳过该附件而非抛错崩溃）；
  /// - 文件修改后因 `size` 或 `modified` 变化自动失效并覆盖旧缓存条目；
  /// - 字节数达到 [debugBase64IsolateThresholdBytes]（默认 64KB）时交由 `Isolate.run`
  ///   在后台编码避免阻塞 UI 主线程；
  /// - 每次异步恢复后均核对 [isCancelled]，取消后立即退出不再继续读盘/编码。
  Future<String?> _readAndEncodeLocalAttachment(
    String localPath, {
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) return null;
    final file = File(localPath);
    final normalizedAbs = p.normalize(file.absolute.path);
    final FileStat stat;
    try {
      stat = await file.stat();
    } catch (_) {
      _attachmentBase64Cache.removeByPath(normalizedAbs);
      _attachmentBase64Cache.removeByPath(localPath);
      return null;
    }
    if (isCancelled?.call() == true) return null;
    if (stat.type != FileSystemEntityType.file) {
      _attachmentBase64Cache.removeByPath(normalizedAbs);
      _attachmentBase64Cache.removeByPath(localPath);
      return null;
    }

    String canonicalPath;
    try {
      canonicalPath = await file.resolveSymbolicLinks();
    } catch (_) {
      canonicalPath = normalizedAbs;
    }
    if (isCancelled?.call() == true) return null;

    final cacheKey = _LocalAttachmentCacheKey(
      canonicalPath: canonicalPath,
      size: stat.size,
      modifiedMicros: stat.modified.microsecondsSinceEpoch,
    );
    final cached = _attachmentBase64Cache.get(cacheKey);
    if (cached != null) return cached;

    final Uint8List bytes;
    try {
      final reader = debugReadAttachmentBytes;
      bytes = reader != null ? await reader(file) : await file.readAsBytes();
    } catch (_) {
      _attachmentBase64Cache.removeByPath(canonicalPath);
      _attachmentBase64Cache.removeByPath(normalizedAbs);
      _attachmentBase64Cache.removeByPath(localPath);
      return null;
    }
    if (isCancelled?.call() == true) return null;

    final String encoded;
    final encoder = debugEncodeAttachmentBase64;
    if (encoder != null) {
      encoded = await encoder(bytes);
    } else if (bytes.lengthInBytes >= debugBase64IsolateThresholdBytes) {
      encoded = await _encodeBase64InIsolate(bytes);
    } else {
      encoded = base64Encode(bytes);
    }
    if (isCancelled?.call() == true) return null;

    _attachmentBase64Cache.put(
      cacheKey,
      encoded,
      aliases: [normalizedAbs, localPath],
    );
    return encoded;
  }

  // ────────────────────────── 消息转换：OpenAI Chat Completions ──────────────────────────

  Future<List<o.ChatMessage>> _toOpenAiMessages(
    String? systemPrompt,
    List<AiChatMessage> history, {
    required bool Function() isCancelled,
  }) async {
    final result = <o.ChatMessage>[];
    if (systemPrompt != null && systemPrompt.isNotEmpty) {
      result.add(o.ChatMessage.system(systemPrompt));
    }
    for (final msg in history) {
      if (isCancelled()) return result;
      switch (msg.role) {
        case ChatRole.system:
          result.add(o.ChatMessage.system(msg.content));
        case ChatRole.user:
          final attachments = msg.attachments;
          if (attachments == null || attachments.isEmpty) {
            result.add(o.ChatMessage.user(msg.content));
          } else {
            final parts = <o.ContentPart>[
              if (msg.content.isNotEmpty) o.ContentPart.text(msg.content),
            ];
            for (final att in attachments) {
              if (isCancelled()) return result;
              final part = await _openAiImagePart(
                att,
                isCancelled: isCancelled,
              );
              if (isCancelled()) return result;
              if (part != null) parts.add(part);
            }
            if (parts.isEmpty) continue;
            result.add(o.ChatMessage.user(parts));
          }
        case ChatRole.assistant:
          if (msg.content.isEmpty) continue;
          result.add(o.ChatMessage.assistant(content: msg.content));
      }
    }
    return result;
  }

  Future<o.ContentPart?> _openAiImagePart(
    AiChatAttachment att, {
    required bool Function() isCancelled,
  }) async {
    final remote = att.remoteUrl;
    if (remote != null && remote.isNotEmpty) {
      return o.ContentPart.imageUrl(remote);
    }
    final base64Data = att.base64Data;
    if (base64Data != null && base64Data.isNotEmpty) {
      return o.ContentPart.imageBase64(
        data: base64Data,
        mediaType: att.mimeType,
      );
    }
    final localPath = att.localPath;
    if (localPath != null && localPath.isNotEmpty) {
      final encoded = await _readAndEncodeLocalAttachment(
        localPath,
        isCancelled: isCancelled,
      );
      if (encoded == null) return null;
      return o.ContentPart.imageBase64(
        data: encoded,
        mediaType: att.mimeType,
      );
    }
    return null;
  }

  // ────────────────────────── 消息转换：OpenAI Responses ──────────────────────────

  Future<o.ResponseInput> _toResponsesInput(
    List<AiChatMessage> history, {
    required bool Function() isCancelled,
  }) async {
    if (history.length == 1 && history.first.role == ChatRole.user) {
      final only = history.first;
      if (only.attachments == null || only.attachments!.isEmpty) {
        return o.ResponseInput.text(only.content);
      }
    }
    final items = <o.Item>[];
    for (final msg in history) {
      if (isCancelled()) return o.ResponseInput.items(items);
      switch (msg.role) {
        case ChatRole.system:
          items.add(o.MessageItem.systemText(msg.content));
        case ChatRole.user:
          final attachments = msg.attachments ?? const [];
          if (attachments.isEmpty) {
            items.add(o.MessageItem.userText(msg.content));
          } else {
            final contents = <o.InputContent>[
              if (msg.content.isNotEmpty) o.InputContent.text(msg.content),
            ];
            for (final att in attachments) {
              if (isCancelled()) return o.ResponseInput.items(items);
              final content = await _responsesImageContent(
                att,
                isCancelled: isCancelled,
              );
              if (isCancelled()) return o.ResponseInput.items(items);
              if (content != null) contents.add(content);
            }
            if (contents.isEmpty) continue;
            items.add(o.MessageItem.user(contents));
          }
        case ChatRole.assistant:
          if (msg.content.isEmpty) continue;
          items.add(o.MessageItem.assistantText(msg.content));
      }
    }
    return o.ResponseInput.items(items);
  }

  Future<o.InputContent?> _responsesImageContent(
    AiChatAttachment att, {
    required bool Function() isCancelled,
  }) async {
    final remote = att.remoteUrl;
    if (remote != null && remote.isNotEmpty) {
      return o.InputContent.imageUrl(remote);
    }
    final base64Data = att.base64Data;
    if (base64Data != null && base64Data.isNotEmpty) {
      return o.InputContent.imageUrl(
        'data:${att.mimeType};base64,$base64Data',
      );
    }
    final localPath = att.localPath;
    if (localPath != null && localPath.isNotEmpty) {
      final encoded = await _readAndEncodeLocalAttachment(
        localPath,
        isCancelled: isCancelled,
      );
      if (encoded == null) return null;
      return o.InputContent.imageUrl(
        'data:${att.mimeType};base64,$encoded',
      );
    }
    return null;
  }

  // ────────────────────────── 消息转换：Gemini ──────────────────────────

  Future<List<g.Content>> _toGeminiContents(
    List<AiChatMessage> history, {
    required bool Function() isCancelled,
  }) async {
    final result = <g.Content>[];
    for (final msg in history) {
      if (isCancelled()) return result;
      switch (msg.role) {
        case ChatRole.system:
          // Gemini 用顶层 systemInstruction，跳过历史中的 system
          continue;
        case ChatRole.user:
          final parts = <g.Part>[
            if (msg.content.isNotEmpty) g.Part.text(msg.content),
          ];
          for (final att in msg.attachments ?? const []) {
            if (isCancelled()) return result;
            final part = await _geminiImagePart(
              att,
              isCancelled: isCancelled,
            );
            if (isCancelled()) return result;
            if (part != null) parts.add(part);
          }
          if (parts.isEmpty) continue;
          result.add(g.Content(role: 'user', parts: parts));
        case ChatRole.assistant:
          if (msg.content.isEmpty) continue;
          result.add(
            g.Content(role: 'model', parts: [g.Part.text(msg.content)]),
          );
      }
    }
    return result;
  }

  Future<g.Part?> _geminiImagePart(
    AiChatAttachment att, {
    required bool Function() isCancelled,
  }) async {
    final base64Data = att.base64Data;
    if (base64Data != null && base64Data.isNotEmpty) {
      return g.Part.base64(base64Data, att.mimeType);
    }
    final localPath = att.localPath;
    if (localPath != null && localPath.isNotEmpty) {
      final encoded = await _readAndEncodeLocalAttachment(
        localPath,
        isCancelled: isCancelled,
      );
      if (encoded == null) return null;
      return g.Part.base64(encoded, att.mimeType);
    }
    final remote = att.remoteUrl;
    if (remote != null && remote.isNotEmpty) {
      // Gemini 不支持外链图片直传，需要先用 Files API 上传，本期降级为不带
      return null;
    }
    return null;
  }

  // ────────────────────────── 消息转换：Anthropic ──────────────────────────

  Future<List<a.InputMessage>> _toAnthropicMessages(
    List<AiChatMessage> history, {
    required bool Function() isCancelled,
  }) async {
    final result = <a.InputMessage>[];
    for (final msg in history) {
      if (isCancelled()) return result;
      final isContext = msg.id == 'context-user' || msg.id == 'context-assistant';
      switch (msg.role) {
        case ChatRole.system:
          continue;
        case ChatRole.user:
          final content = await _toAnthropicContent(
            msg,
            cache: isContext,
            isCancelled: isCancelled,
          );
          if (isCancelled()) return result;
          result.add(
            a.InputMessage(
              role: a.MessageRole.user,
              content: content,
            ),
          );
        case ChatRole.assistant:
          if (msg.content.isEmpty) continue;
          result.add(
            a.InputMessage(
              role: a.MessageRole.assistant,
              content: isContext
                  ? a.MessageContent.blocks([
                      a.InputContentBlock.text(
                        msg.content,
                        cacheControl: const a.CacheControlEphemeral(),
                      ),
                    ])
                  : a.MessageContent.text(msg.content),
            ),
          );
      }
    }
    return result;
  }

  Future<a.MessageContent> _toAnthropicContent(
    AiChatMessage msg, {
    bool cache = false,
    required bool Function() isCancelled,
  }) async {
    final attachments = msg.attachments;
    if (attachments == null || attachments.isEmpty) {
      if (cache) {
        return a.MessageContent.blocks([
          a.InputContentBlock.text(
            msg.content,
            cacheControl: const a.CacheControlEphemeral(),
          ),
        ]);
      }
      return a.MessageContent.text(msg.content);
    }
    final blocks = <a.InputContentBlock>[
      if (msg.content.isNotEmpty)
        a.InputContentBlock.text(
          msg.content,
          cacheControl: cache ? const a.CacheControlEphemeral() : null,
        ),
    ];
    for (final att in attachments) {
      if (isCancelled()) return a.MessageContent.text(msg.content);
      final block = await _anthropicImageBlock(
        att,
        isCancelled: isCancelled,
      );
      if (isCancelled()) return a.MessageContent.text(msg.content);
      if (block != null) blocks.add(block);
    }
    if (blocks.isEmpty) return a.MessageContent.text(msg.content);
    return a.MessageContent.blocks(blocks);
  }

  Future<a.InputContentBlock?> _anthropicImageBlock(
    AiChatAttachment att, {
    required bool Function() isCancelled,
  }) async {
    final mediaType = _toAnthropicMediaType(att.mimeType);
    if (mediaType == null) return null;
    final remote = att.remoteUrl;
    if (remote != null && remote.isNotEmpty) {
      return a.InputContentBlock.image(
        a.ImageSource.url(remote),
      );
    }
    final base64Data = att.base64Data;
    if (base64Data != null && base64Data.isNotEmpty) {
      return a.InputContentBlock.image(
        a.ImageSource.base64(
          mediaType: mediaType,
          data: base64Data,
        ),
      );
    }
    final localPath = att.localPath;
    if (localPath != null && localPath.isNotEmpty) {
      final encoded = await _readAndEncodeLocalAttachment(
        localPath,
        isCancelled: isCancelled,
      );
      if (encoded == null) return null;
      return a.InputContentBlock.image(
        a.ImageSource.base64(
          mediaType: mediaType,
          data: encoded,
        ),
      );
    }
    return null;
  }

  a.ImageMediaType? _toAnthropicMediaType(String mime) {
    switch (mime.toLowerCase()) {
      case 'image/jpeg':
      case 'image/jpg':
        return a.ImageMediaType.jpeg;
      case 'image/png':
        return a.ImageMediaType.png;
      case 'image/gif':
        return a.ImageMediaType.gif;
      case 'image/webp':
        return a.ImageMediaType.webp;
    }
    return null;
  }

  // ────────────────────────── 错误映射 ──────────────────────────

  Exception _mapError(Object error) {
    final l10n = AiL10n.current;
    if (error is http.ClientException || error is SocketException) {
      return Exception(l10n.networkConnectionFailed);
    }
    if (error is DioException) {
      switch (error.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.transformTimeout:
          return Exception(l10n.connectionTimeoutError);
        case DioExceptionType.connectionError:
          return Exception(l10n.cannotConnectError);
        case DioExceptionType.cancel:
          return Exception(l10n.requestCancelled);
        case DioExceptionType.badCertificate:
          return Exception(l10n.sslCertificateError);
        case DioExceptionType.badResponse:
          return Exception(_statusCodeMessage(error.response?.statusCode));
        case DioExceptionType.unknown:
          return Exception(l10n.unknownNetworkError);
      }
    }
    if (error is o.OpenAIException) {
      // openai_dart 4.x 的 ApiException 体系：按 HTTP status 给具体提示
      if (error is o.AuthenticationException) {
        return Exception(l10n.apiKeyInvalidError);
      }
      if (error is o.PermissionDeniedException) {
        return Exception(l10n.noAccessPermissionError);
      }
      if (error is o.NotFoundException) {
        return Exception(l10n.endpointNotFoundError);
      }
      if (error is o.RateLimitException) {
        return Exception(l10n.tooManyRequestsError);
      }
      if (error is o.BadRequestException) {
        // 400 通常含模型/参数级别的具体原因，把 OpenAI 原始 message 透出来
        return Exception(error.message);
      }
      if (error is o.InternalServerException) {
        return Exception(_serverErrorMessage(error.statusCode, error.message));
      }
      if (error is o.RequestTimeoutException) {
        return Exception(l10n.connectionTimeoutError);
      }
      if (error is o.ConnectionException) {
        return Exception(l10n.cannotConnectError);
      }
      // 兜底：包含 status 信息的通用错误
      return Exception(error.toString());
    }
    if (error is a.ApiException) {
      return _mapAnthropicError(error);
    }
    return Exception(error.toString());
  }

  Exception _mapAnthropicError(a.ApiException error) {
    final l10n = AiL10n.current;
    final code = error.statusCode;
    final upstreamMsg = error.message;
    final suffix = upstreamMsg.isEmpty ? '' : ': $upstreamMsg';
    AiPackageLogger.warning('AiChat', 'anthropicError code=$code msg=$upstreamMsg');
    switch (code) {
      case 401:
        return Exception(l10n.apiKeyInvalidError);
      case 403:
        return Exception(l10n.noAccessPermissionError);
      case 404:
        return Exception(l10n.endpointNotFoundError);
      case 429:
        return Exception('${l10n.tooManyRequestsError}$suffix');
      case 400:
        return Exception(upstreamMsg);
      case 500:
      case 502:
      case 503:
      case 504:
        return Exception(_serverErrorMessage(code, upstreamMsg));
      default:
        return Exception('HTTP $code$suffix');
    }
  }

  /// 5xx 错误细分。代理服务器（one-api / aihubmix / 自建反代）转 OpenAI 时
  /// 经常返回 502/504，gpt-image 这种慢请求尤其容易触发。
  String _serverErrorMessage(int code, String? raw) {
    final l10n = AiL10n.current;
    switch (code) {
      case 502:
        return l10n.upstreamBadGatewayError;
      case 503:
        return l10n.upstreamUnavailableError;
      case 504:
        return l10n.upstreamGatewayTimeoutError;
    }
    return l10n.serverInternalError(code);
  }

  String _statusCodeMessage(int? code) {
    final l10n = AiL10n.current;
    switch (code) {
      case 401:
        return l10n.apiKeyInvalidError;
      case 403:
        return l10n.noAccessPermissionError;
      case 404:
        return l10n.endpointNotFoundError;
      case 429:
        return l10n.tooManyRequestsError;
    }
    if (code != null && code >= 500) return _serverErrorMessage(code, null);
    return l10n.requestFailed(code ?? 0);
  }

  // ────────────────────────── 图像 prompt 工具 ──────────────────────────

  /// 把话题上下文摘要拼到用户的 image prompt 之前，让生成的图与话题相关。
  /// 模板含「不要在图中嵌字」的指令避免乱出文字。
  /// 上下文为空时直接返回原 prompt。
  String _buildImagePrompt(String? contextSummary, String userPrompt) {
    final ctx = contextSummary?.trim() ?? '';
    if (ctx.isEmpty) return userPrompt;
    // 防止 context 过长爆 prompt 限额（OpenAI gpt-image 单 prompt 32000 字符
    // 上限，但太长 image 模型容易跑偏；安全截断 4000 字符）
    final trimmedCtx = ctx.length > 4000 ? '${ctx.substring(0, 4000)}…' : ctx;
    return AiL10n.current.imageContextPromptTemplate(trimmedCtx, userPrompt);
  }

  /// 把 messages 列表里**最后一条** user 消息的 content 替换成新值。
  /// 用于 Gemini image gen 路径：把拼了话题上下文的 prompt 替换进去，
  /// 不影响其他消息（含附件等）。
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

  // ────────────────────────── URL 处理 ──────────────────────────

  String _trimTrailingSlash(String url) =>
      url.endsWith('/') ? url.substring(0, url.length - 1) : url;

  /// googleai_dart 的 baseUrl 不应包含 `/v1beta` 路径，它会自己加。
  String _stripGeminiVersion(String url) {
    final trimmed = _trimTrailingSlash(url);
    for (final suffix in const ['/v1beta', '/v1']) {
      if (trimmed.endsWith(suffix)) {
        return trimmed.substring(0, trimmed.length - suffix.length);
      }
    }
    return trimmed;
  }

  // ────────────────────────── ThinkingLevel 映射 ──────────────────────────

  static o.ReasoningEffort? _toOpenAiReasoningEffort(ThinkingConfig config) {
    return switch (config.level) {
      ThinkingLevel.off => null,
      ThinkingLevel.auto => o.ReasoningEffort.medium,
      ThinkingLevel.low => o.ReasoningEffort.low,
      ThinkingLevel.medium => o.ReasoningEffort.medium,
      ThinkingLevel.high => o.ReasoningEffort.high,
      ThinkingLevel.custom => o.ReasoningEffort.high,
    };
  }

  static g.ThinkingConfig? _toGeminiThinkingConfig(ThinkingConfig config) {
    if (config.level == ThinkingLevel.off) return null;
    if (config.level == ThinkingLevel.custom) {
      return g.ThinkingConfig(
        includeThoughts: true,
        thinkingBudget: config.customBudget,
      );
    }
    return g.ThinkingConfig(
      includeThoughts: true,
      thinkingLevel: switch (config.level) {
        ThinkingLevel.auto => g.ThinkingLevel.unspecified,
        ThinkingLevel.low => g.ThinkingLevel.low,
        ThinkingLevel.medium => g.ThinkingLevel.medium,
        ThinkingLevel.high => g.ThinkingLevel.high,
        _ => g.ThinkingLevel.unspecified,
      },
    );
  }

  static int? _toAnthropicBudget(ThinkingConfig config) {
    return switch (config.level) {
      ThinkingLevel.off => null,
      ThinkingLevel.auto => 8192,
      ThinkingLevel.low => 1024,
      ThinkingLevel.medium => 8192,
      ThinkingLevel.high => 32000,
      ThinkingLevel.custom => config.customBudget,
    };
  }
}

/// HTTP 层字节统计包装,把 status / content-type / 响应字节数写到 [stats]。
///
/// 用于诊断「未收到 AI 回复」时区分:
/// - status=200 respBytes=0       → 上游 200 但 body 立即关流(代理 bug)
/// - status=200 respBytes>0 sdkEvents=0 → SDK SSE 解析器跟上游格式不兼容
/// - status>=400                  → 上游真的返回了错误,但 SDK 没正确抛
///
/// 字节统计是流式累加,不缓冲响应体。
class _AnthropicMessagesClient extends http.BaseClient {
  _AnthropicMessagesClient(this._inner, this._stats, this.endpoint);

  final http.Client _inner;
  final ChatStreamStats? _stats;
  final Uri endpoint;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    // SDK 固定追加 /v1/messages；保留用户已配置的版本和代理路径。
    if (request.url != endpoint) {
      if (request is! http.Request || request.url.origin != endpoint.origin ||
          request.url.path != '/v1/messages') {
        throw StateError('Unexpected Anthropic endpoint');
      }
      final forwarded = http.AbortableRequest(request.method, endpoint,
          abortTrigger: request is http.Abortable ? (request as http.Abortable).abortTrigger : null)
        ..followRedirects = request.followRedirects
        ..maxRedirects = request.maxRedirects
        ..persistentConnection = request.persistentConnection
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
      request = forwarded;
    }
    final response = await _inner.send(request);
    final stats = _stats;
    if (stats == null) return response;
    stats.httpStatus = response.statusCode;
    stats.respContentType = response.headers['content-type'];
    final countedStream = response.stream.map<List<int>>((chunk) {
      stats.respBytes += chunk.length;
      return chunk;
    });
    return http.StreamedResponse(
      countedStream,
      response.statusCode,
      contentLength: response.contentLength,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  @override
  void close() {
    // 不关 _inner:它通常是 sendChatStream 传入的 effectiveClient,
    // 生命周期归调用方管理(自然结束时不应 close,会截断后续请求)。
  }
}

class _LocalAttachmentCacheKey {
  const _LocalAttachmentCacheKey({
    required this.canonicalPath,
    required this.size,
    required this.modifiedMicros,
  });

  final String canonicalPath;
  final int size;
  final int modifiedMicros;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _LocalAttachmentCacheKey &&
          other.canonicalPath == canonicalPath &&
          other.size == size &&
          other.modifiedMicros == modifiedMicros;

  @override
  int get hashCode => Object.hash(canonicalPath, size, modifiedMicros);
}

/// 本地附件 Base64 编码结果有界 LRU 缓存。
///
/// 按 `(canonicalPath, stat.size, stat.modified.microsecondsSinceEpoch)` 建键，
/// 支持条目数上限与总字节数上限双控，并在文件变更或删除时自动失效旧条目。
class _LocalAttachmentBase64Cache {
  int _maxEntries = 24;
  int _maxTotalBytes = 24 * 1024 * 1024;

  final LinkedHashMap<_LocalAttachmentCacheKey, String> _entries =
      LinkedHashMap<_LocalAttachmentCacheKey, String>();
  final Map<String, _LocalAttachmentCacheKey> _keyByPath = {};
  final Map<String, String> _aliasToCanonical = {};
  int _totalBytes = 0;

  int get length => _entries.length;
  int get totalBytes => _totalBytes;

  void configure({int? maxEntries, int? maxTotalBytes}) {
    if (maxEntries != null) {
      assert(maxEntries > 0);
      _maxEntries = maxEntries;
    }
    if (maxTotalBytes != null) {
      assert(maxTotalBytes > 0);
      _maxTotalBytes = maxTotalBytes;
    }
    _evictIfNeeded(incomingSize: 0, forInsert: false);
  }

  void clear() {
    _entries.clear();
    _keyByPath.clear();
    _aliasToCanonical.clear();
    _totalBytes = 0;
  }

  String? get(_LocalAttachmentCacheKey key) {
    final value = _entries.remove(key);
    if (value == null) return null;
    // 移至队尾刷新 LRU 顺序
    _entries[key] = value;
    return value;
  }

  void put(
    _LocalAttachmentCacheKey key,
    String encoded, {
    Iterable<String> aliases = const [],
  }) {
    removeByPath(key.canonicalPath);
    final size = encoded.length;
    if (size > _maxTotalBytes) return;
    _evictIfNeeded(incomingSize: size, forInsert: true);
    _entries[key] = encoded;
    _keyByPath[key.canonicalPath] = key;
    for (final alias in aliases) {
      if (alias.isNotEmpty && alias != key.canonicalPath) {
        _aliasToCanonical[alias] = key.canonicalPath;
      }
    }
    _totalBytes += size;
  }

  void removeByPath(String path) {
    if (path.isEmpty) return;
    final canonical = _aliasToCanonical.remove(path) ?? path;
    final key = _keyByPath.remove(canonical);
    if (key == null) return;
    final removed = _entries.remove(key);
    if (removed != null) {
      _totalBytes -= removed.length;
    }
    _aliasToCanonical.removeWhere((_, target) => target == canonical);
  }

  void _evictIfNeeded({required int incomingSize, required bool forInsert}) {
    final maxAllowedBeforeInsert = forInsert ? _maxEntries - 1 : _maxEntries;
    while (_entries.isNotEmpty &&
        (_entries.length > maxAllowedBeforeInsert ||
            _totalBytes + incomingSize > _maxTotalBytes)) {
      final oldest = _entries.keys.first;
      final removed = _entries.remove(oldest);
      if (removed != null) {
        _totalBytes -= removed.length;
      }
      if (_keyByPath[oldest.canonicalPath] == oldest) {
        _keyByPath.remove(oldest.canonicalPath);
        _aliasToCanonical.removeWhere(
          (_, target) => target == oldest.canonicalPath,
        );
      }
    }
  }
}

class _StreamExecutionContext {
  _StreamExecutionContext(this.isCancelled);

  final bool Function() isCancelled;
  final Set<String> unhandedImagePaths = <String>{};
}

class _PendingErrorSignal {
  const _PendingErrorSignal(this.error, this.stackTrace);

  final Object error;
  final StackTrace stackTrace;
}

class _CancellableAiChatStream extends Stream<AiChatChunk> {
  _CancellableAiChatStream({
    required this.buildStream,
    required this.deleteOrphanFile,
    required this.beforeDeliverImage,
    this.onFinalize,
  });

  final Stream<AiChatChunk> Function(_StreamExecutionContext ctx) buildStream;
  final Future<void> Function(String path) deleteOrphanFile;
  final void Function(ImageGenerated chunk)? Function() beforeDeliverImage;
  final void Function()? onFinalize;
  bool _listened = false;

  bool get _ownsRequestClient => onFinalize != null;

  @override
  StreamSubscription<AiChatChunk> listen(
    void Function(AiChatChunk event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    if (_listened) {
      throw StateError('Stream has already been listened to.');
    }
    _listened = true;
    final sub = _CancellableAiChatSubscription(
      onData: onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError ?? false,
      deleteOrphanFile: deleteOrphanFile,
      beforeDeliverImage: beforeDeliverImage,
      onFinalize: onFinalize,
    );
    sub.start(buildStream);
    return sub;
  }
}

class _CancellableAiChatSubscription implements StreamSubscription<AiChatChunk> {
  _CancellableAiChatSubscription({
    required void Function(AiChatChunk event)? onData,
    required Function? onError,
    required void Function()? onDone,
    required bool cancelOnError,
    required Future<void> Function(String path) deleteOrphanFile,
    required void Function(ImageGenerated chunk)? Function() beforeDeliverImage,
    this.onFinalize,
  })  : _onData = onData,
        _onError = onError,
        _onDone = onDone,
        _cancelOnError = cancelOnError,
        _deleteOrphanFile = deleteOrphanFile,
        _beforeDeliverImage = beforeDeliverImage {
    _context = _StreamExecutionContext(() => _cancelled);
  }

  void Function(AiChatChunk event)? _onData;
  Function? _onError;
  void Function()? _onDone;
  final bool _cancelOnError;
  final Future<void> Function(String path) _deleteOrphanFile;
  final void Function(ImageGenerated chunk)? Function() _beforeDeliverImage;
  final void Function()? onFinalize;
  late final _StreamExecutionContext _context;

  StreamSubscription<AiChatChunk>? _innerSub;
  final Queue<Object> _pausedQueue = Queue<Object>();
  int _pauseCount = 0;
  bool _cancelled = false;
  bool _innerDone = false;
  bool _doneDelivered = false;
  bool _drainScheduled = false;
  bool _finalized = false;
  Future<void>? _pendingCleanup;
  Future<void>? _cancelFuture;

  void _finalizeOnce() {
    if (_finalized) return;
    _finalized = true;
    onFinalize?.call();
  }

  void start(
    Stream<AiChatChunk> Function(_StreamExecutionContext ctx) buildStream,
  ) {
    final Stream<AiChatChunk> inner;
    try {
      inner = buildStream(_context);
    } catch (e, st) {
      scheduleMicrotask(() {
        if (!_cancelled) {
          _dispatchError(e, st);
          if (!_cancelled) _dispatchDone();
        }
      });
      return;
    }
    _innerSub = inner.listen(
      _handleInnerData,
      onError: _handleInnerError,
      onDone: _handleInnerDone,
      cancelOnError: false,
    );
    if (_pauseCount > 0) {
      _innerSub?.pause();
    }
  }

  void _handleInnerData(AiChatChunk chunk) {
    if (_cancelled) {
      if (chunk is ImageGenerated && chunk.localPath.isNotEmpty) {
        _context.unhandedImagePaths.add(chunk.localPath);
        unawaited(_cleanupUnhandedImages());
      }
      return;
    }
    if (_pauseCount > 0 || _drainScheduled || _pausedQueue.isNotEmpty) {
      if (chunk is ImageGenerated && chunk.localPath.isNotEmpty) {
        _context.unhandedImagePaths.add(chunk.localPath);
      }
      _pausedQueue.addLast(chunk);
      return;
    }
    _deliverChunk(chunk);
  }

  void _handleInnerError(Object error, StackTrace stackTrace) {
    if (_cancelled) return;
    if (_pauseCount > 0 || _drainScheduled || _pausedQueue.isNotEmpty) {
      _pausedQueue.addLast(_PendingErrorSignal(error, stackTrace));
      return;
    }
    _dispatchError(error, stackTrace);
  }

  void _handleInnerDone() {
    _innerDone = true;
    if (_cancelled) return;
    if (_pauseCount > 0 || _drainScheduled || _pausedQueue.isNotEmpty) return;
    _dispatchDone();
  }

  void _deliverChunk(AiChatChunk chunk) {
    if (_cancelled) {
      if (chunk is ImageGenerated && chunk.localPath.isNotEmpty) {
        _context.unhandedImagePaths.add(chunk.localPath);
        unawaited(_cleanupUnhandedImages());
      }
      return;
    }
    if (_pauseCount > 0) {
      if (chunk is ImageGenerated && chunk.localPath.isNotEmpty) {
        _context.unhandedImagePaths.add(chunk.localPath);
      }
      _pausedQueue.addFirst(chunk);
      return;
    }
    if (chunk is ImageGenerated) {
      _beforeDeliverImage()?.call(chunk);
      if (_cancelled) {
        if (chunk.localPath.isNotEmpty) {
          _context.unhandedImagePaths.add(chunk.localPath);
          unawaited(_cleanupUnhandedImages());
        }
        return;
      }
      if (_pauseCount > 0) {
        if (chunk.localPath.isNotEmpty) {
          _context.unhandedImagePaths.add(chunk.localPath);
        }
        _pausedQueue.addFirst(chunk);
        return;
      }
      final handler = _onData;
      if (handler == null) {
        if (chunk.localPath.isNotEmpty) {
          _context.unhandedImagePaths.add(chunk.localPath);
        }
        return;
      }
      _context.unhandedImagePaths.remove(chunk.localPath);
      handler(chunk);
      return;
    }
    _onData?.call(chunk);
  }

  void _dispatchError(Object error, StackTrace stackTrace) {
    if (_cancelled) return;
    if (_cancelOnError) {
      _cancelled = true;
      unawaited(cancel().catchError((Object _, StackTrace __) {}));
    }
    final handler = _onError;
    if (handler == null) {
      Zone.current.handleUncaughtError(error, stackTrace);
      return;
    }
    if (handler is void Function(Object, StackTrace)) {
      handler(error, stackTrace);
    } else if (handler is void Function(Object)) {
      handler(error);
    } else {
      Function.apply(handler, [error, stackTrace]);
    }
  }

  void _dispatchDone() {
    if (_doneDelivered || _cancelled) return;
    _doneDelivered = true;
    if (_context.unhandedImagePaths.isNotEmpty) {
      unawaited(_cleanupUnhandedImages());
    }
    _finalizeOnce();
    _onDone?.call();
  }

  void _scheduleDrain() {
    if (_drainScheduled) return;
    _drainScheduled = true;
    scheduleMicrotask(() {
      _drainScheduled = false;
      while (!_cancelled && _pauseCount == 0 && _pausedQueue.isNotEmpty) {
        final next = _pausedQueue.removeFirst();
        if (next is AiChatChunk) {
          _deliverChunk(next);
        } else if (next is _PendingErrorSignal) {
          _dispatchError(next.error, next.stackTrace);
        }
      }
      if (_cancelled || _pauseCount > 0) return;
      if (_innerDone) {
        _dispatchDone();
      } else {
        _innerSub?.resume();
      }
    });
  }

  /// 串行合流清理所有未交付孤儿生成图，确保在途清理与后续 `cancel()` 共享完成屏障，
  /// 绝不出现先发起的异步删除清空集合后 `await cancel()` 提前返回导致竞态残留。
  Future<void> _cleanupUnhandedImages() {
    final previous = _pendingCleanup;
    Future<void> run() async {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {}
      }
      while (_context.unhandedImagePaths.isNotEmpty) {
        final batch = _context.unhandedImagePaths.toList(growable: false);
        _context.unhandedImagePaths.clear();
        for (final path in batch) {
          if (path.isNotEmpty) {
            await _deleteOrphanFile(path);
          }
        }
      }
    }

    late final Future<void> current;
    current = run().whenComplete(() {
      if (identical(_pendingCleanup, current)) {
        _pendingCleanup = null;
      }
    });
    _pendingCleanup = current;
    return current;
  }

  @override
  bool get isPaused => _pauseCount > 0;

  @override
  void pause([Future<void>? resumeSignal]) {
    if (_cancelled) return;
    _pauseCount++;
    if (_pauseCount == 1) {
      _innerSub?.pause();
    }
    resumeSignal?.whenComplete(resume);
  }

  @override
  void resume() {
    if (_cancelled || _pauseCount == 0) return;
    _pauseCount--;
    if (_pauseCount == 0) {
      if (_pausedQueue.isNotEmpty || _innerDone) {
        _scheduleDrain();
      } else {
        _innerSub?.resume();
      }
    }
  }

  @override
  Future<void> cancel() {
    if (_cancelFuture != null) return _cancelFuture!;
    _cancelled = true;
    _pausedQueue.clear();
    // 先幂等关闭请求级 client，立即打断正在等待非流式 HTTP 响应的在途请求，
    // 再 await 内层订阅取消与未交付图片清理，防止 await sub.cancel() 卡等超时。
    _finalizeOnce();
    final sub = _innerSub;
    _innerSub = null;
    _cancelFuture = () async {
      Object? innerError;
      StackTrace? innerStack;
      try {
        if (sub != null) {
          try {
            await sub.cancel();
          } catch (e, st) {
            innerError = e;
            innerStack = st;
          }
        }
        await _cleanupUnhandedImages();
      } finally {
        _finalizeOnce();
      }
      if (innerError != null) {
        Error.throwWithStackTrace(innerError, innerStack!);
      }
    }();
    return _cancelFuture!;
  }

  @override
  void onData(void Function(AiChatChunk data)? handleData) {
    _onData = handleData;
  }

  @override
  void onError(Function? handleError) {
    _onError = handleError;
  }

  @override
  void onDone(void Function()? handleDone) {
    _onDone = handleDone;
  }

  @override
  Future<E> asFuture<E>([E? futureValue]) {
    final completer = Completer<E>();
    onError((Object error, StackTrace stackTrace) {
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
      unawaited(cancel().catchError((Object _, StackTrace __) {}));
    });
    onDone(() {
      if (!completer.isCompleted) {
        completer.complete(futureValue as E);
      }
    });
    return completer.future;
  }
}
