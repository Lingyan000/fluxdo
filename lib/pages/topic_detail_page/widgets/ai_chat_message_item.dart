import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:ai_model_manager/ai_model_manager.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'package:m3e_ui/m3e_ui.dart';

import '../../../l10n/s.dart';
import '../../../pages/image_viewer_page.dart';
import '../../../services/toast_service.dart';
import '../../../utils/image_save_utils.dart';

import '../../../widgets/markdown_editor/markdown_renderer.dart';

/// 图像比例自适应下采样模式。
enum AiImageResizeMode {
  /// 封面裁切（BoxFit.cover）：按 `max(targetW/srcW, targetH/srcH)` 下采样，
  /// 仅当 `< 1.0` 时缩放，确保超宽/超高图裁切后短边保持目标清晰度不发糊。
  cover,

  /// 等比包含（BoxFit.contain）：按 `min(targetW/srcW, targetH/srcH)` 下采样，
  /// 仅当 `< 1.0` 时缩放，确保超高/超宽图宽与高均不过度解码。
  contain,
}

/// [AiAdaptiveResizeImage] 的缓存键（公开以兼容 `ImageProvider<T>` 类型约束）。
@immutable
class AiAdaptiveResizeImageKey {
  const AiAdaptiveResizeImageKey._(
    this._providerCacheKey,
    this.targetWidth,
    this.targetHeight,
    this.mode,
  );

  final Object _providerCacheKey;
  final int targetWidth;
  final int targetHeight;
  final AiImageResizeMode mode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AiAdaptiveResizeImageKey &&
          other._providerCacheKey == _providerCacheKey &&
          other.targetWidth == targetWidth &&
          other.targetHeight == targetHeight &&
          other.mode == mode;

  @override
  int get hashCode =>
      Object.hash(_providerCacheKey, targetWidth, targetHeight, mode);
}

/// 基于 `ui.ImageDescriptor.encoded` 原图尺寸做比例自适应下采样的 `ImageProvider`。
///
/// 在解码前先读取自然宽高 `(srcW, srcH)`，结合渲染盒的 `BoxFit.cover` / `BoxFit.contain`
/// 语义计算等比目标解码尺寸，杜绝固定单边 `cacheWidth` 导致的超宽 cover 模糊与超高 contain 过解码。
class AiAdaptiveResizeImage extends ImageProvider<AiAdaptiveResizeImageKey> {
  const AiAdaptiveResizeImage(
    this.imageProvider, {
    required this.targetWidth,
    required this.targetHeight,
    required this.mode,
  }) : assert(targetWidth > 0),
       assert(targetHeight > 0);

  final ImageProvider imageProvider;
  final int targetWidth;
  final int targetHeight;
  final AiImageResizeMode mode;

  /// 根据原图自然宽高与目标物理像素盒计算不放大、等比下采样后的解码尺寸。
  static ui.TargetImageSize computeTargetSize({
    required int srcWidth,
    required int srcHeight,
    required int targetWidth,
    required int targetHeight,
    required AiImageResizeMode mode,
  }) {
    if (srcWidth <= 0 || srcHeight <= 0) {
      return ui.TargetImageSize(width: targetWidth, height: targetHeight);
    }
    final scaleW = targetWidth / srcWidth;
    final scaleH = targetHeight / srcHeight;
    final scale = mode == AiImageResizeMode.cover
        ? math.max(scaleW, scaleH)
        : math.min(scaleW, scaleH);
    if (scale >= 1.0) {
      return ui.TargetImageSize(width: srcWidth, height: srcHeight);
    }
    final outW = (srcWidth * scale).round().clamp(1, srcWidth);
    final outH = (srcHeight * scale).round().clamp(1, srcHeight);
    return ui.TargetImageSize(width: outW, height: outH);
  }

  @override
  Future<AiAdaptiveResizeImageKey> obtainKey(
    ImageConfiguration configuration,
  ) {
    Completer<AiAdaptiveResizeImageKey>? completer;
    SynchronousFuture<AiAdaptiveResizeImageKey>? result;
    imageProvider.obtainKey(configuration).then((Object key) {
      final resolved = AiAdaptiveResizeImageKey._(
        key,
        targetWidth,
        targetHeight,
        mode,
      );
      if (completer == null) {
        result = SynchronousFuture<AiAdaptiveResizeImageKey>(resolved);
      } else {
        completer!.complete(resolved);
      }
    }, onError: (Object error, StackTrace stackTrace) {
      completer ??= Completer<AiAdaptiveResizeImageKey>();
      completer!.completeError(error, stackTrace);
    });
    if (result != null) {
      return result!;
    }
    completer ??= Completer<AiAdaptiveResizeImageKey>();
    return completer!.future;
  }

  @override
  ImageStreamCompleter loadImage(
    AiAdaptiveResizeImageKey key,
    ImageDecoderCallback decode,
  ) {
    Future<ui.Codec> decodeAdaptive(
      ui.ImmutableBuffer buffer, {
      ui.TargetImageSizeCallback? getTargetSize,
    }) async {
      var targetSizeInvoked = false;
      try {
        return await decode(
          buffer,
          getTargetSize: (int intrinsicWidth, int intrinsicHeight) {
            targetSizeInvoked = true;
            return computeTargetSize(
              srcWidth: intrinsicWidth,
              srcHeight: intrinsicHeight,
              targetWidth: targetWidth,
              targetHeight: targetHeight,
              mode: mode,
            );
          },
        );
      } on Object {
        // ui.instantiateImageCodecWithSize 中 ImageDescriptor.encoded(buffer)
        // 位于 try/finally 之外，损坏字节在进入 getTargetSize 前抛错不会释放 buffer；
        // 仅在尚未进入 getTargetSize 且 buffer 尚未释放时补调 dispose，避免双释放。
        var alreadyDisposed = false;
        assert(() {
          alreadyDisposed = buffer.debugDisposed;
          return true;
        }());
        if (!targetSizeInvoked && !alreadyDisposed) {
          buffer.dispose();
        }
        rethrow;
      }
    }

    return imageProvider.loadImage(key._providerCacheKey, decodeAdaptive);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AiAdaptiveResizeImage &&
          other.imageProvider == imageProvider &&
          other.targetWidth == targetWidth &&
          other.targetHeight == targetHeight &&
          other.mode == mode;

  @override
  int get hashCode =>
      Object.hash(imageProvider, targetWidth, targetHeight, mode);
}

/// AI 聊天 Base64 图片解码有界 LRU 缓存（热缓存同步只读 + 冷缓存后台异步 single-flight 解码）。
///
/// - `peekMemoryImage` / `peekBytes` 仅查热缓存，绝不在 `build()` 中执行同步 `base64Decode`；
/// - `loadMemoryImage` / `loadBytes` 在冷未命中时经 `Isolate.run` 异步解码，并按完整内容键
///   做 single-flight 合并，避免并发预览重复解码；
/// - 超过单图上限（默认 16 MiB）的大图不写入全局 LRU，但由各预览 [AiBase64ImageView]
///   在组件生命周期内持有稳定 [MemoryImage]，避免连续 rebuild 反复解码。
class AiBase64ImageCache {
  static const int defaultMaxEntries = 32;
  static const int defaultMaxTotalBytes = 16 * 1024 * 1024;

  AiBase64ImageCache({
    int maxEntries = defaultMaxEntries,
    int maxTotalBytes = defaultMaxTotalBytes,
  }) : assert(maxEntries > 0),
       assert(maxTotalBytes > 0),
       _maxEntries = maxEntries,
       _maxTotalBytes = maxTotalBytes;

  static final AiBase64ImageCache instance = AiBase64ImageCache();

  /// 必须通过 static 方法调用 Isolate.run，避免实例方法闭包隐式捕获
  /// `this`（含 `_inFlight` 中的不可跨 Isolate 发送的 Future）。
  static Future<Uint8List> _decodeBase64InIsolate(String base64Data) =>
      Isolate.run(() => base64Decode(base64Data));

  int _maxEntries;
  int _maxTotalBytes;

  int get maxEntries => _maxEntries;
  int get maxTotalBytes => _maxTotalBytes;

  final LinkedHashMap<_Base64CacheKey, _Base64ImageCacheEntry> _entries =
      LinkedHashMap<_Base64CacheKey, _Base64ImageCacheEntry>();
  final Map<_Base64CacheKey, Future<_Base64ImageCacheEntry?>> _inFlight = {};
  int _totalBytes = 0;

  /// 仅供单测统计主线程同步解码次数（预览 `build()` 路径必须保持为 0）。
  @visibleForTesting
  int debugSyncDecodeCount = 0;

  /// 仅供单测统计后台异步解码次数。
  @visibleForTesting
  int debugAsyncDecodeCount = 0;

  /// 仅供单测统计总解码次数（同步 + 异步）。
  @visibleForTesting
  int get debugDecodeCount => debugSyncDecodeCount + debugAsyncDecodeCount;

  /// 仅供单测拦截后台异步解码器（例如注入可控 `Completer` 验证并发、换图、卸载）。
  @visibleForTesting
  Future<Uint8List> Function(String base64Data)? debugAsyncDecoder;

  @visibleForTesting
  int get debugEntryCount => _entries.length;

  @visibleForTesting
  int get debugTotalBytes => _totalBytes;

  @visibleForTesting
  int get debugInFlightCount => _inFlight.length;

  @visibleForTesting
  void debugConfigure({int? maxEntries, int? maxTotalBytes}) {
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

  @visibleForTesting
  void debugReset() {
    _entries.clear();
    _inFlight.clear();
    _totalBytes = 0;
    debugSyncDecodeCount = 0;
    debugAsyncDecodeCount = 0;
    debugAsyncDecoder = null;
    _maxEntries = defaultMaxEntries;
    _maxTotalBytes = defaultMaxTotalBytes;
  }

  /// 预热已知 `(base64Data, bytes)`，避免选图刚编码完立即渲染预览时再次解码。
  void put(String base64Data, Uint8List bytes) {
    if (base64Data.isEmpty || bytes.isEmpty) return;
    if (bytes.lengthInBytes > _maxTotalBytes) return;
    final key = _Base64CacheKey.from(base64Data);
    final existing = _entries.remove(key);
    if (existing != null) {
      _totalBytes -= existing.bytes.lengthInBytes;
    }
    _insert(key, _Base64ImageCacheEntry(bytes));
  }

  /// 同步只读查询热缓存中的 `Uint8List`（未命中返回 `null`，绝不触发同步解码）。
  Uint8List? peekBytes(String base64Data) => _peekEntry(base64Data)?.bytes;

  /// 同步只读查询热缓存中的 `MemoryImage`（未命中返回 `null`，绝不触发同步解码）。
  MemoryImage? peekMemoryImage(String base64Data) =>
      _peekEntry(base64Data)?.memoryImage;

  /// 异步解码并返回稳定 `Uint8List` 实例（热缓存直接返回，冷缓存 single-flight 后台解码）。
  Future<Uint8List?> loadBytes(String base64Data) async =>
      (await _loadEntry(base64Data))?.bytes;

  /// 异步解码并返回稳定 `MemoryImage` 实例（热缓存直接返回，冷缓存 single-flight 后台解码）。
  Future<MemoryImage?> loadMemoryImage(String base64Data) async =>
      (await _loadEntry(base64Data))?.memoryImage;

  _Base64ImageCacheEntry? _peekEntry(String base64Data) {
    if (base64Data.isEmpty) return null;
    final key = _Base64CacheKey.from(base64Data);
    final cached = _entries.remove(key);
    if (cached != null) {
      _entries[key] = cached;
      return cached;
    }
    return null;
  }

  Future<_Base64ImageCacheEntry?> _loadEntry(String base64Data) {
    if (base64Data.isEmpty) {
      return SynchronousFuture<_Base64ImageCacheEntry?>(null);
    }
    final key = _Base64CacheKey.from(base64Data);
    final cached = _entries.remove(key);
    if (cached != null) {
      _entries[key] = cached;
      return SynchronousFuture<_Base64ImageCacheEntry?>(cached);
    }
    final pending = _inFlight[key];
    if (pending != null) {
      return pending;
    }
    late final Future<_Base64ImageCacheEntry?> task;
    task = () async {
      try {
        debugAsyncDecodeCount++;
        final decoder = debugAsyncDecoder;
        final bytes = decoder != null
            ? await decoder(base64Data)
            : await _decodeBase64InIsolate(base64Data);
        final entry = _Base64ImageCacheEntry(bytes);
        if (bytes.lengthInBytes <= _maxTotalBytes) {
          _insert(key, entry);
        }
        return entry;
      } on FormatException {
        return null;
      } finally {
        if (identical(_inFlight[key], task)) {
          _inFlight.remove(key);
        }
      }
    }();
    _inFlight[key] = task;
    return task;
  }

  void _insert(_Base64CacheKey key, _Base64ImageCacheEntry entry) {
    final existing = _entries.remove(key);
    if (existing != null) {
      _totalBytes -= existing.bytes.lengthInBytes;
    }
    final size = entry.bytes.lengthInBytes;
    _evictIfNeeded(incomingSize: size, forInsert: true);
    _entries[key] = entry;
    _totalBytes += size;
  }

  void _evictIfNeeded({required int incomingSize, required bool forInsert}) {
    final maxAllowed = forInsert ? _maxEntries - 1 : _maxEntries;
    while (_entries.isNotEmpty &&
        (_entries.length > maxAllowed ||
            _totalBytes + incomingSize > _maxTotalBytes)) {
      final oldestKey = _entries.keys.first;
      final removed = _entries.remove(oldestKey);
      if (removed != null) {
        _totalBytes -= removed.bytes.lengthInBytes;
      }
    }
  }
}

class _Base64CacheKey {
  _Base64CacheKey._(this.source, this.length, this.fingerprint);

  factory _Base64CacheKey.from(String source) {
    final length = source.length;
    final int fingerprint;
    if (length <= 96) {
      fingerprint = source.hashCode;
    } else {
      final mid = length >> 1;
      fingerprint = Object.hash(
        length,
        source.substring(0, 32),
        source.substring(mid - 16, mid + 16),
        source.substring(length - 32),
      );
    }
    return _Base64CacheKey._(source, length, fingerprint);
  }

  final String source;
  final int length;
  final int fingerprint;

  @override
  int get hashCode => Object.hash(length, fingerprint);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! _Base64CacheKey) return false;
    if (length != other.length || fingerprint != other.fingerprint) {
      return false;
    }
    return identical(source, other.source) || source == other.source;
  }
}

class _Base64ImageCacheEntry {
  _Base64ImageCacheEntry(this.bytes) : memoryImage = MemoryImage(bytes);

  final Uint8List bytes;
  final MemoryImage memoryImage;
}

/// 异步 Base64 图片预览组件（热缓存同步直出、冷缓存后台解码、组件级缓存超限单图）。
class AiBase64ImageView extends StatefulWidget {
  const AiBase64ImageView({
    super.key,
    required this.base64Data,
    required this.targetWidth,
    required this.targetHeight,
    required this.resizeMode,
    required this.fit,
    required this.errorPlaceholder,
    this.loadingPlaceholder,
    this.width,
    this.height,
    this.cache,
  });

  final String base64Data;
  final int targetWidth;
  final int targetHeight;
  final AiImageResizeMode resizeMode;
  final BoxFit fit;
  final Widget errorPlaceholder;
  final Widget? loadingPlaceholder;
  final double? width;
  final double? height;
  final AiBase64ImageCache? cache;

  @override
  State<AiBase64ImageView> createState() => _AiBase64ImageViewState();
}

class _AiBase64ImageViewState extends State<AiBase64ImageView> {
  MemoryImage? _resolvedImage;
  bool _failed = false;
  int _loadToken = 0;

  AiBase64ImageCache get _cache => widget.cache ?? AiBase64ImageCache.instance;

  @override
  void initState() {
    super.initState();
    _resolveOrLoad();
  }

  @override
  void didUpdateWidget(AiBase64ImageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.base64Data != widget.base64Data ||
        oldWidget.cache != widget.cache) {
      _resolveOrLoad();
    }
  }

  void _resolveOrLoad() {
    final requested = widget.base64Data;
    final token = ++_loadToken;
    if (requested.isEmpty) {
      _resolvedImage = null;
      _failed = true;
      return;
    }
    final hot = _cache.peekMemoryImage(requested);
    if (hot != null) {
      _resolvedImage = hot;
      _failed = false;
      return;
    }
    _resolvedImage = null;
    _failed = false;
    unawaited(
      _cache.loadMemoryImage(requested).then((memoryImage) {
        if (!mounted || token != _loadToken || widget.base64Data != requested) {
          return;
        }
        setState(() {
          _resolvedImage = memoryImage;
          _failed = memoryImage == null;
        });
      }),
    );
  }

  @override
  void dispose() {
    _loadToken++;
    _resolvedImage = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return widget.errorPlaceholder;
    }
    final memoryImage = _resolvedImage;
    if (memoryImage == null) {
      return widget.loadingPlaceholder ??
          SizedBox(width: widget.width, height: widget.height);
    }
    return Image(
      image: AiAdaptiveResizeImage(
        memoryImage,
        targetWidth: widget.targetWidth,
        targetHeight: widget.targetHeight,
        mode: widget.resizeMode,
      ),
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      errorBuilder: (_, _, _) => widget.errorPlaceholder,
    );
  }
}

/// AI 聊天消息气泡
class AiChatMessageItem extends StatelessWidget {
  /// 仅供单测观测各消息气泡的 `build` 次数。
  @visibleForTesting
  static void Function(String messageId)? debugOnBuild;

  final AiChatMessage message;
  final VoidCallback? onRetry;
  final VoidCallback? onShareAsImage;
  final VoidCallback? onCopyText;

  /// 把消息中的某张生成图片回复到话题（上传到 Discourse 后插入回复框）
  /// null = 不显示「回复」按钮
  final void Function(AiChatAttachment attachment)? onReplyImage;

  /// 多选模式相关
  final bool selectionMode;
  final bool isSelected;
  final VoidCallback? onSelectionToggle;

  const AiChatMessageItem({
    super.key,
    required this.message,
    this.onRetry,
    this.onShareAsImage,
    this.onCopyText,
    this.onReplyImage,
    this.selectionMode = false,
    this.isSelected = false,
    this.onSelectionToggle,
  });

  @override
  Widget build(BuildContext context) {
    debugOnBuild?.call(message.id);
    final isUser = message.role == ChatRole.user;

    if (selectionMode) {
      return _buildSelectableMessage(context, isUser);
    }

    return isUser
        ? _buildUserMessage(context)
        : _buildAssistantMessage(context);
  }

  /// 多选模式下的消息
  Widget _buildSelectableMessage(BuildContext context, bool isUser) {
    return InkWell(
      onTap: onSelectionToggle,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Checkbox(
                value: isSelected,
                onChanged: (_) => onSelectionToggle?.call(),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
              ),
            ),
            Expanded(
              child: Opacity(
                opacity: isSelected ? 1.0 : 0.6,
                child: isUser
                    ? _buildUserMessage(context, inSelectionMode: true)
                    : _buildAssistantMessage(context, inSelectionMode: true),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildUserMessage(
    BuildContext context, {
    bool inSelectionMode = false,
  }) {
    final theme = Theme.of(context);
    final attachments = message.attachments ?? const [];

    return Align(
      alignment: inSelectionMode ? Alignment.centerLeft : Alignment.centerRight,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: inSelectionMode
              ? double.infinity
              : MediaQuery.sizeOf(context).width * 0.78,
        ),
        margin: inSelectionMode
            ? const EdgeInsets.only(top: 4, bottom: 4)
            : const EdgeInsets.only(left: 48, right: 16, top: 4, bottom: 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: ShapeDecoration(
          color: theme.colorScheme.primaryContainer,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.only(
              topLeft: context.shapes.radius(16),
              topRight: context.shapes.radius(16),
              bottomLeft: context.shapes.radius(16),
              bottomRight: context.shapes.radius(4),
            ),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (attachments.isNotEmpty) ...[
              _AttachmentThumbnails(attachments: attachments),
              if (message.content.isNotEmpty) const SizedBox(height: 6),
            ],
            if (message.content.isNotEmpty)
              SelectableText(
                message.content,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onPrimaryContainer,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildAssistantMessage(
    BuildContext context, {
    bool inSelectionMode = false,
  }) {
    final theme = Theme.of(context);
    final isStreaming = message.status == MessageStatus.streaming;
    final isError = message.status == MessageStatus.error;
    final isCompleted = message.status == MessageStatus.completed;
    final hasContent = message.content.isNotEmpty;
    final attachments = message.attachments ?? const [];
    final hasAttachments = attachments.isNotEmpty;
    final showActions =
        isCompleted && (hasContent || hasAttachments) && !inSelectionMode;

    final screenSize = MediaQuery.sizeOf(context);
    final screenWidth = screenSize.width;
    final imageMaxLogicalWidth = inSelectionMode
        ? (screenWidth - 76).clamp(1.0, double.infinity)
        : (screenWidth * 0.85 - 28).clamp(1.0, double.infinity);
    final imageMaxLogicalHeight = (screenSize.height * 0.75).clamp(
      240.0,
      1200.0,
    );

    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: inSelectionMode ? double.infinity : screenWidth * 0.85,
        ),
        margin: inSelectionMode
            ? const EdgeInsets.only(top: 4, bottom: 4)
            : const EdgeInsets.only(left: 16, right: 48, top: 4, bottom: 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: ShapeDecoration(
          color: theme.colorScheme.surfaceContainerLow,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.only(
              topLeft: context.shapes.radius(16),
              topRight: context.shapes.radius(16),
              bottomLeft: context.shapes.radius(4),
              bottomRight: context.shapes.radius(16),
            ),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isError && message.content.isEmpty) ...[
              _buildErrorWidget(context),
            ] else ...[
              // Anthropic Extended Thinking / OpenAI reasoning 块
              if (message.thinkingContent != null &&
                  message.thinkingContent!.isNotEmpty) ...[
                _ThinkingBlock(
                  key: const ValueKey('thinking_block'),
                  text: message.thinkingContent!,
                  isStreaming: isStreaming && message.content.isEmpty,
                ),
                if (message.content.isNotEmpty || isStreaming)
                  const SizedBox(height: 8),
              ],
              if (message.content.isNotEmpty)
                MarkdownBody(
                  key: const ValueKey('markdown_body'),
                  data: '${message.content}${isStreaming ? ' ▊' : ''}',
                ),
              // 纯文本流式开始时的小光标占位（图像生成走下面的 placeholder）
              if (message.content.isEmpty &&
                  isStreaming &&
                  (message.thinkingContent == null ||
                      message.thinkingContent!.isEmpty) &&
                  !hasAttachments &&
                  !message.isImageGeneration)
                _buildStreamingIndicator(context),
              // 模型生成的图片（gpt-image / DALL-E 等）
              // 图像生成模式即使 attachments 还为空，也要显示占位
              if (hasAttachments ||
                  (isStreaming && message.isImageGeneration)) ...[
                if (hasContent) const SizedBox(height: 8),
                _GeneratedImagesGrid(
                  key: const ValueKey('generated_images_grid'),
                  attachments: attachments,
                  isStreaming: isStreaming,
                  loadingStage: message.loadingStage,
                  startedAt: message.createdAt,
                  maxImageLogicalWidth: imageMaxLogicalWidth,
                  maxImageLogicalHeight: imageMaxLogicalHeight,
                ),
              ],
              // 优化后的 image prompt（用户可展开验证 optimizer 真的工作了）
              if (message.optimizedPrompt != null &&
                  message.optimizedPrompt!.isNotEmpty) ...[
                const SizedBox(height: 8),
                _OptimizedPromptBlock(
                  key: const ValueKey('optimized_prompt_block'),
                  prompt: message.optimizedPrompt!,
                  optimizerName: message.optimizerModelName,
                ),
              ],
              if (isError && message.content.isNotEmpty) ...[
                const SizedBox(height: 8),
                _buildErrorWidget(context),
              ],
            ],
            // Token 用量行
            if (isCompleted &&
                (message.promptTokens != null ||
                    message.responseTokens != null)) ...[
              const SizedBox(height: 6),
              _buildTokenUsage(context),
            ],
            // 操作按钮行
            if (showActions) ...[
              const SizedBox(height: 8),
              _buildActionBar(context),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStreamingIndicator(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      '▊',
      style: TextStyle(color: theme.colorScheme.primary, fontSize: 16),
    );
  }

  Widget _buildErrorWidget(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Symbols.error_rounded,
              size: 16,
              color: theme.colorScheme.error,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                message.errorMessage ?? context.l10n.ai_generateFailed,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        if (onRetry != null) ...[
          const SizedBox(height: 6),
          SizedBox(
            height: 28,
            child: TextButton.icon(
              onPressed: onRetry,
              icon: Icon(
                Symbols.refresh_rounded,
                size: 14,
                color: context.emphasis.accent,
              ),
              label: Text(
                context.l10n.ai_retryLabel,
                style: TextStyle(
                  fontSize: 12,
                  color: context.emphasis.accent,
                ),
              ),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// Token 用量小字
  Widget _buildTokenUsage(BuildContext context) {
    final theme = Theme.of(context);
    var text = context.l10n.ai_tokenUsage(
      message.promptTokens ?? 0,
      message.responseTokens ?? 0,
    );
    final cached = message.cachedTokens;
    if (cached != null && cached > 0) {
      text += ' · cached $cached';
    }
    return Text(
      text,
      style: theme.textTheme.bodySmall?.copyWith(
        fontSize: 11,
        color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
      ),
    );
  }

  /// 操作按钮行
  ///
  /// 纯图像消息（无文本，仅 attachments）→ 复制图片 / 保存到相册
  /// 其他（含文本）→ 导出图片 / 复制文本
  Widget _buildActionBar(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    final hasContent = message.content.isNotEmpty;
    final attachments = message.attachments ?? const [];
    // 仅取已 finalize 的图片（partial 草图不允许操作）
    final finalAttachments = attachments
        .where((a) => !a.isPartial)
        .toList(growable: false);
    final isImageOnly = !hasContent && finalAttachments.isNotEmpty;

    if (isImageOnly) {
      return Wrap(
        spacing: 12,
        runSpacing: 6,
        children: [
          if (onReplyImage != null)
            _ActionButton(
              icon: Symbols.reply_rounded,
              label: context.l10n.ai_replyToTopicLabel,
              color: color,
              onTap: () => onReplyImage!(finalAttachments.first),
            ),
          _ActionButton(
            icon: Symbols.content_copy_rounded,
            label: context.l10n.ai_copyImageLabel,
            color: color,
            onTap: () => _copyImageAttachment(context, finalAttachments.first),
          ),
          _ActionButton(
            icon: Symbols.save_alt_rounded,
            label: ImageSaveUtils.actionLabel,
            color: color,
            onTap: () => _saveImageAttachment(context, finalAttachments.first),
          ),
        ],
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ActionButton(
          icon: Symbols.image_rounded,
          label: context.l10n.ai_exportImage,
          color: color,
          onTap: onShareAsImage,
        ),
        const SizedBox(width: 12),
        _ActionButton(
          icon: Symbols.content_copy_rounded,
          label: context.l10n.ai_copyLabel,
          color: color,
          onTap: onCopyText,
        ),
      ],
    );
  }

  Future<Uint8List?> _readAttachmentBytes(AiChatAttachment att) async {
    final localPath = att.localPath;
    if (localPath != null && localPath.isNotEmpty) {
      try {
        return await File(localPath).readAsBytes();
      } catch (_) {}
    }
    final base64Data = att.base64Data;
    if (base64Data != null && base64Data.isNotEmpty) {
      return AiBase64ImageCache.instance.loadBytes(base64Data);
    }
    return null;
  }

  /// 仅供单测校验点击查看/复制/保存动作读取到的仍为未下采样的原始附件字节。
  @visibleForTesting
  Future<Uint8List?> debugReadOriginalAttachmentBytes(AiChatAttachment att) =>
      _readAttachmentBytes(att);

  Future<void> _copyImageAttachment(
    BuildContext context,
    AiChatAttachment att,
  ) async {
    final bytes = await _readAttachmentBytes(att);
    if (bytes == null || bytes.isEmpty) {
      if (context.mounted) {
        ToastService.showError(context.l10n.ai_imageCopyFailed);
      }
      return;
    }
    try {
      final clipboard = SystemClipboard.instance;
      if (clipboard == null) {
        if (context.mounted) {
          ToastService.showError(context.l10n.ai_imageCopyFailed);
        }
        return;
      }
      final item = DataWriterItem();
      item.add(Formats.png(bytes));
      await clipboard.write([item]);
      if (context.mounted) {
        ToastService.showSuccess(context.l10n.ai_imageCopied);
      }
    } catch (e) {
      debugPrint('[AiChatMessageItem] copyImage error: $e');
      if (context.mounted) {
        ToastService.showError(context.l10n.ai_imageCopyFailed);
      }
    }
  }

  Future<void> _saveImageAttachment(
    BuildContext context,
    AiChatAttachment att,
  ) async {
    final bytes = await _readAttachmentBytes(att);
    if (bytes == null || bytes.isEmpty) {
      if (context.mounted) {
        ToastService.showError(context.l10n.ai_imageSaveFailed);
      }
      return;
    }
    // 落点（移动端相册 / 桌面另存为）与成功失败提示由 ImageSaveUtils 统一处理
    await ImageSaveUtils.saveBytes(
      bytes,
      fileName: 'fluxdo_ai_${DateTime.now().millisecondsSinceEpoch}.png',
    );
  }
}

/// 模型生成的图片网格（大图，可点击查看原图）
class _GeneratedImagesGrid extends StatelessWidget {
  final List<AiChatAttachment> attachments;
  final bool isStreaming;
  final String? loadingStage;
  final DateTime startedAt;
  final double maxImageLogicalWidth;
  final double maxImageLogicalHeight;

  const _GeneratedImagesGrid({
    super.key,
    required this.attachments,
    required this.isStreaming,
    required this.startedAt,
    required this.maxImageLogicalWidth,
    required this.maxImageLogicalHeight,
    this.loadingStage,
  });

  @override
  Widget build(BuildContext context) {
    // 流式中且还没有任何图片 → 整体显示占位
    if (attachments.isEmpty && isStreaming) {
      return _ImageGenerationPlaceholder(
        stage: loadingStage,
        startedAt: startedAt,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final att in attachments) ...[
          _TappableImage(
            attachment: att,
            maxLogicalWidth: maxImageLogicalWidth,
            maxLogicalHeight: maxImageLogicalHeight,
          ),
          if (att != attachments.last) const SizedBox(height: 8),
        ],
        // 已有部分图片但仍在生成（多张图场景）
        if (isStreaming && attachments.isNotEmpty) ...[
          const SizedBox(height: 8),
          _ImageGenerationPlaceholder(compact: true, startedAt: startedAt),
        ],
      ],
    );
  }
}

/// 点击全屏查看的图片（partial 帧带「草图」角标）
class _TappableImage extends StatelessWidget {
  static const ColorFilter _partialColorFilter = ColorFilter.matrix([
    0.6,
    0.3,
    0.1,
    0,
    0,
    0.3,
    0.6,
    0.1,
    0,
    0,
    0.3,
    0.3,
    0.4,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ]);

  final AiChatAttachment attachment;
  final double maxLogicalWidth;
  final double maxLogicalHeight;

  const _TappableImage({
    required this.attachment,
    required this.maxLogicalWidth,
    required this.maxLogicalHeight,
  });

  Future<Uint8List?> _readBytes() async {
    final localPath = attachment.localPath;
    if (localPath != null && localPath.isNotEmpty) {
      try {
        return await File(localPath).readAsBytes();
      } catch (_) {
        return null;
      }
    }
    final base64Data = attachment.base64Data;
    if (base64Data != null && base64Data.isNotEmpty) {
      return AiBase64ImageCache.instance.loadBytes(base64Data);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final image = _imageWidget(context, attachment);
    return ClipRSuperellipse(
      borderRadius: context.shapes.borderRadius(10),
      child: Material(
        color: Colors.transparent,
        child: Stack(
          children: [
            InkWell(
              onTap: attachment.isPartial
                  ? null // partial 草图不允许点开（很快会被替换）
                  : () async {
                      final bytes = await _readBytes();
                      if (bytes == null || !context.mounted) return;
                      ImageViewerPage.openBytes(context, bytes);
                    },
              child: attachment.isPartial
                  ? ColorFiltered(
                      // partial 帧降低饱和度提示「草图」
                      colorFilter: _partialColorFilter,
                      child: image,
                    )
                  : image,
            ),
            if (attachment.isPartial)
              Positioned(top: 8, left: 8, child: _PartialBadge()),
          ],
        ),
      ),
    );
  }

  Widget _imageWidget(BuildContext context, AiChatAttachment att) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final targetWidth = (maxLogicalWidth * dpr).round().clamp(1, 4096);
    final targetHeight = (maxLogicalHeight * dpr).round().clamp(1, 4096);
    final Widget content;
    final localPath = att.localPath;
    if (localPath != null && localPath.isNotEmpty) {
      content = Image(
        image: AiAdaptiveResizeImage(
          FileImage(File(localPath)),
          targetWidth: targetWidth,
          targetHeight: targetHeight,
          mode: AiImageResizeMode.contain,
        ),
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => _brokenPlaceholder(),
      );
    } else {
      final base64Data = att.base64Data;
      if (base64Data != null && base64Data.isNotEmpty) {
        content = AiBase64ImageView(
          base64Data: base64Data,
          targetWidth: targetWidth,
          targetHeight: targetHeight,
          resizeMode: AiImageResizeMode.contain,
          fit: BoxFit.contain,
          loadingPlaceholder: Container(
            height: 120,
            color: Colors.black12,
          ),
          errorPlaceholder: _brokenPlaceholder(),
        );
      } else {
        content = _brokenPlaceholder();
      }
    }
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: maxLogicalWidth,
        maxHeight: maxLogicalHeight,
      ),
      child: content,
    );
  }

  Widget _brokenPlaceholder() => Container(
    height: 120,
    color: Colors.black12,
    alignment: Alignment.center,
    child: const Icon(Symbols.broken_image_rounded),
  );
}

/// 折叠展示「优化后的 image prompt」
///
/// 当用户配置了 image prompt optimizer 模型，两步生成成功后会把 LLM 翻译过的
/// 精炼 prompt 持久化在 [AiChatMessage.optimizedPrompt]，UI 用这个块展示，
/// 让用户能验证「优化器真的工作了」+「实际发给 image 模型的是什么」+
/// 长按可复制学习 prompt 工程技巧。
class _OptimizedPromptBlock extends StatefulWidget {
  final String prompt;
  final String? optimizerName;

  const _OptimizedPromptBlock({
    super.key,
    required this.prompt,
    this.optimizerName,
  });

  @override
  State<_OptimizedPromptBlock> createState() => _OptimizedPromptBlockState();
}

class _OptimizedPromptBlockState extends State<_OptimizedPromptBlock> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;

    return Container(
      decoration: ShapeDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
          side: BorderSide(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
            width: 0.5,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            customBorder: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(8),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Symbols.auto_fix_high_rounded, size: 14, color: color),
                  const SizedBox(width: 6),
                  Text(
                    widget.optimizerName != null
                        ? '${context.l10n.ai_optimizedPromptLabel} · ${widget.optimizerName}'
                        : context.l10n.ai_optimizedPromptLabel,
                    style: theme.textTheme.labelSmall?.copyWith(color: color),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    _expanded
                        ? Symbols.expand_less_rounded
                        : Symbols.expand_more_rounded,
                    size: 16,
                    color: color,
                  ),
                  if (_expanded) ...[
                    const Spacer(),
                    InkWell(
                      onTap: () async {
                        await Clipboard.setData(
                          ClipboardData(text: widget.prompt),
                        );
                        if (!context.mounted) return;
                        ToastService.showSuccess(
                          context.l10n.ai_copiedToClipboard,
                        );
                      },
                      customBorder: RoundedSuperellipseBorder(
                        borderRadius: context.shapes.borderRadius(4),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: Icon(
                          Symbols.content_copy_rounded,
                          size: 14,
                          color: color,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
              child: SelectableText(
                widget.prompt,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: color,
                  fontSize: 12,
                  height: 1.4,
                  fontFamilyFallback: const ['monospace'],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 渐进帧的「草图」角标
class _PartialBadge extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: ShapeDecoration(
        color: Colors.black54,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(10),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            height: 8,
            width: 8,
            child: CircularProgressIndicator(
              strokeWidth: 1.5,
              valueColor: AlwaysStoppedAnimation(Colors.white),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            context.l10n.ai_imageDraft,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 10,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

/// 「正在生成图片」占位
///
/// gpt-image 系列单图通常 10-30s，给用户一个明确的进度感。
/// 两步生成时根据 [stage] 切换文案：
/// - `'optimizing_prompt'` → "正在分析话题..."
/// - `'generating_image'` 或 null → "正在生成图片..."
class _ImageGenerationPlaceholder extends StatefulWidget {
  /// compact = true 时小尺寸（用于多张图场景下补位），false = 主占位（首次生成）
  final bool compact;

  /// 加载阶段标识，决定显示文案
  final String? stage;

  /// 生成开始时间。用消息创建时间做基准，避免关闭弹框后重开计时归零。
  final DateTime startedAt;

  const _ImageGenerationPlaceholder({
    this.compact = false,
    this.stage,
    required this.startedAt,
  });

  @override
  State<_ImageGenerationPlaceholder> createState() =>
      _ImageGenerationPlaceholderState();
}

class _ImageGenerationPlaceholderState
    extends State<_ImageGenerationPlaceholder>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  Timer? _ticker;
  final ValueNotifier<int> _seconds = ValueNotifier(0);

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat();
    _syncElapsedSeconds();
    // ValueNotifier 让秒数更新只触发 Text 局部 rebuild,
    // 避免每秒整个 placeholder(含 shimmer)重建。
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      _syncElapsedSeconds();
    });
  }

  void _syncElapsedSeconds() {
    final elapsed = DateTime.now().difference(widget.startedAt).inSeconds;
    _seconds.value = elapsed < 0 ? 0 : elapsed;
  }

  @override
  void dispose() {
    _controller.dispose();
    _ticker?.cancel();
    _seconds.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 主占位 280×280（接近常见的 1024×1024 缩略尺寸），compact 80×80
    final size = widget.compact ? 80.0 : 280.0;

    return ClipRSuperellipse(
      borderRadius: context.shapes.borderRadius(10),
      child: SizedBox(
        height: size,
        width: size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            // shimmer 渐变扫光
            // RepaintBoundary 隔离 60fps ShaderMask 重建,避免连累整个消息列表。
            RepaintBoundary(
              child: AnimatedBuilder(
                animation: _controller,
                builder: (context, _) {
                  return ShaderMask(
                    shaderCallback: (rect) {
                      final t = _controller.value;
                      return LinearGradient(
                        begin: Alignment(-1 + 2 * t, 0),
                        end: Alignment(0 + 2 * t, 0),
                        colors: [
                          theme.colorScheme.surfaceContainerHigh,
                          theme.colorScheme.surfaceContainerHighest,
                          theme.colorScheme.surfaceContainerHigh,
                        ],
                      ).createShader(rect);
                    },
                    child: Container(color: Colors.white),
                  );
                },
              ),
            ),
            if (!widget.compact)
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    widget.stage == 'optimizing_prompt'
                        ? Symbols.psychology_alt_rounded
                        : Symbols.auto_awesome_rounded,
                    size: 32,
                    color: theme.colorScheme.onSurfaceVariant.withValues(
                      alpha: 0.7,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    widget.stage == 'optimizing_prompt'
                        ? context.l10n.ai_optimizingPrompt
                        : context.l10n.ai_imageGenerating,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  ValueListenableBuilder<int>(
                    valueListenable: _seconds,
                    builder: (context, seconds, _) {
                      return Text(
                        '${seconds}s',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.6,
                          ),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      );
                    },
                  ),
                ],
              )
            else
              const LoadingSpinner(size: 18),
          ],
        ),
      ),
    );
  }
}

/// 折叠展示的思考块（Anthropic Extended Thinking / OpenAI reasoning）
///
/// 流式期间默认展开，便于观察推理过程；进入完成态后自动折叠。
class _ThinkingBlock extends StatefulWidget {
  final String text;
  final bool isStreaming;

  const _ThinkingBlock({
    super.key,
    required this.text,
    required this.isStreaming,
  });

  @override
  State<_ThinkingBlock> createState() => _ThinkingBlockState();
}

class _ThinkingBlockState extends State<_ThinkingBlock> {
  bool? _userExpanded;

  bool get _expanded => _userExpanded ?? widget.isStreaming;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;

    return Container(
      decoration: ShapeDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
          side: BorderSide(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
            width: 0.5,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: () => setState(() => _userExpanded = !_expanded),
            customBorder: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(8),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Symbols.psychology_alt_rounded, size: 14, color: color),
                  const SizedBox(width: 6),
                  Text(
                    context.l10n.ai_thinkingLabel,
                    style: theme.textTheme.labelSmall?.copyWith(color: color),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    _expanded
                        ? Symbols.expand_less_rounded
                        : Symbols.expand_more_rounded,
                    size: 16,
                    color: color,
                  ),
                ],
              ),
            ),
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
              child: SelectableText(
                widget.text,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: color,
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 用户消息的附件缩略图（一行 horizontal scrollable）
class _AttachmentThumbnails extends StatelessWidget {
  final List<AiChatAttachment> attachments;

  const _AttachmentThumbnails({required this.attachments});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 80,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        shrinkWrap: true,
        itemCount: attachments.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (context, index) {
          final att = attachments[index];
          return ClipRSuperellipse(
            borderRadius: context.shapes.borderRadius(6),
            child: _attachmentImage(context, att, size: 80),
          );
        },
      ),
    );
  }

  Widget _attachmentImage(
    BuildContext context,
    AiChatAttachment att, {
    required double size,
  }) {
    final targetPx = (size * MediaQuery.devicePixelRatioOf(context))
        .round()
        .clamp(1, 4096);
    final remote = att.remoteUrl;
    if (remote != null && remote.isNotEmpty) {
      return Image(
        image: AiAdaptiveResizeImage(
          NetworkImage(remote),
          targetWidth: targetPx,
          targetHeight: targetPx,
          mode: AiImageResizeMode.cover,
        ),
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => _placeholder(size),
      );
    }
    final base64Data = att.base64Data;
    if (base64Data != null && base64Data.isNotEmpty) {
      return AiBase64ImageView(
        base64Data: base64Data,
        targetWidth: targetPx,
        targetHeight: targetPx,
        resizeMode: AiImageResizeMode.cover,
        width: size,
        height: size,
        fit: BoxFit.cover,
        loadingPlaceholder: _placeholder(size),
        errorPlaceholder: _placeholder(size),
      );
    }
    final localPath = att.localPath;
    if (localPath != null && localPath.isNotEmpty) {
      return Image(
        image: AiAdaptiveResizeImage(
          FileImage(File(localPath)),
          targetWidth: targetPx,
          targetHeight: targetPx,
          mode: AiImageResizeMode.cover,
        ),
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => _placeholder(size),
      );
    }
    return _placeholder(size);
  }

  Widget _placeholder(double size) => Container(
    width: size,
    height: size,
    color: Colors.black12,
    child: const Icon(Symbols.image_rounded, size: 24),
  );
}

/// 紧凑的操作按钮
class _ActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback? onTap;

  const _ActionButton({
    required this.icon,
    required this.label,
    required this.color,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      customBorder: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(4),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 3),
            Text(label, style: TextStyle(fontSize: 11, color: color)),
          ],
        ),
      ),
    );
  }
}
