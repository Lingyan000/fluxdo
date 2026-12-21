/// 富文本编辑器媒体上传协调器与多图自动成组（`[grid]`）。
///
/// 职责：
/// 1. 统一收口图片、Live Photo、音视频、语音消息、通用附件与剪贴板位图的
///    上传占位插入、进度追踪、取消/重试映射与完成替换；
/// 2. 提供 `autoGridImages` 多图自动成组：单次批量选择并连续上传 `>= 2` 张静态图片，
///    全部落地且仍保持相邻纯单图段落时，自动合成为 Discourse `[grid]` 网格块；
///    单张图片、被删至 1 张或中途插入文字拆开时保持原状，绝不误合并。
library;

import 'dart:async';
import 'dart:io' show File, FileSystemException, Platform;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show Uint8List, listEquals;
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show BlockNode, ImageGridNode, ImageGridMode, ImageRun;
import 'package:fluxdo_render/semantic_editor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../l10n/s.dart';
import '../../../services/app_error_handler.dart';
import '../../../services/discourse/discourse_service.dart';
import '../../../services/live_photo/live_photo_picker.dart';
import '../../../services/toast_service.dart';
import '../../content/discourse_html_content/image_utils.dart';
import '../image_upload_dialog.dart';
import '../live_photo_upload.dart';
import '../media_upload_helper.dart';
import '../uploads/task_controller.dart';
import '../uploads/upload_task_panel.dart';
import '../voice_recorder_sheet.dart';
import 'insertion_bookmark.dart';
import 'semantic_composer_codec.dart';

/// 确认后先保留文件，待整段富文本占位落地再启动上传。未落地时由粘贴方释放。
typedef PreparedPasteImage = ({
  String id,
  void Function() enqueue,
  Future<void> Function() release,
});

/// 直建普通附件的合法语义文档片段（不经过 Markdown 拼接与 cook，支持含方括号的文件名）。
SemanticNode buildAttachmentSemanticFragment(
  UploadResult result, {
  String? fallbackName,
}) {
  final rawName = result.originalFilename.isNotEmpty
      ? result.originalFilename
      : (fallbackName ?? result.shortUrl);
  final cleanedName = rawName.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
  final displayName = cleanedName.isEmpty ? 'attachment' : cleanedName;
  final resolvedUrl = result.url;
  final useResolvedHref =
      resolvedUrl != null &&
      resolvedUrl.isNotEmpty &&
      isSafeSemanticUrl(resolvedUrl);
  final href = useResolvedHref ? resolvedUrl : result.shortUrl;
  final attrs = <String, dynamic>{
    'href': href,
    'attachment': true,
    'filename': displayName,
    if (useResolvedHref &&
        href != result.shortUrl &&
        isSafeSemanticUrl(result.shortUrl))
      'data-orig-href': result.shortUrl,
  };
  final size = result.humanFilesize
      ?.replaceAll(RegExp(r'[\r\n]+'), ' ')
      .trim();
  return SemanticNode(
    'doc',
    content: [
      SemanticNode(
        'paragraph',
        content: [
          SemanticNode(
            'text',
            text: displayName,
            marks: [SemanticMark('link', attrs)],
          ),
          if (size != null && size.isNotEmpty)
            SemanticNode('text', text: ' ($size)'),
        ],
      ),
    ],
  );
}

class _ResolvedBatchImage {
  const _ResolvedBatchImage({required this.blockId, required this.shortUrl});

  final String blockId;
  final String shortUrl;
}

class _ImageUploadBatch {
  _ImageUploadBatch({
    required this.token,
    required this.sessionEpoch,
    required this.mode,
  });
  final ImageGridMode mode;

  final Object token;
  final int sessionEpoch;
  bool closed = false;
  final List<String> taskIds = [];
  final Map<String, _ResolvedBatchImage> resolved = {};
}

Future<void> _deleteOwnedTempFiles(Iterable<String> paths) async {
  for (final path in paths) {
    if (path.isEmpty) continue;
    final file = File(path);
    final maxAttempts = Platform.isWindows ? 5 : 1;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        if (!await file.exists()) break;
        await file.delete();
        break;
      } on FileSystemException {
        if (attempt + 1 >= maxAttempts) break;
        await Future<void>.delayed(const Duration(milliseconds: 25));
      } catch (_) {
        break;
      }
    }
  }
}

/// 富文本编辑器媒体上传与多图自动成组协调器。
class ComposerMediaUploadCoordinator {
  ComposerMediaUploadCoordinator({
    required this.context,
    required this.editor,
    required this.session,
    required this.semanticCodec,
    required this.isDocumentReplaced,
    required this.sessionEpoch,
    required this.isSessionLive,
    required this.isMounted,
    required this.onStateChanged,
  }) {
    uploads = UploadTaskController(onCompleted: _completeUpload);
    uploads.addListener(_onUploadsChanged);
  }

  final BuildContext Function() context;
  final EditorState? Function() editor;
  final SemanticEditorSession? Function() session;
  final SemanticComposerCodec Function() semanticCodec;
  final bool Function() isDocumentReplaced;
  final int Function() sessionEpoch;
  final bool Function(int epoch, EditorState editor) isSessionLive;
  final bool Function() isMounted;
  final VoidCallback onStateChanged;

  late final UploadTaskController uploads;
  final Map<String, String> _uploadBlocks = {};
  final Map<String, String?> _uploadGrids = {};
  final Set<String> _placeholderNodes = {};
  final Map<String, PreparedMediaUpload> _uploadMedia = {};
  final Set<String> addingImageGrids = {};
  int _uploadingCount = 0;

  final Map<Object, _ImageUploadBatch> _imageBatches = {};
  final Map<String, Object> _taskToBatch = {};
  bool _disposed = false;

  /// 当前是否正处于选图/转码/预处理阶段。
  bool get isUploading => _uploadingCount > 0;

  /// 当前是否存在未完成或未落地的上传任务（用于发布/切源码门禁）。
  bool get hasPendingUploads =>
      uploads.hasPending ||
      _uploadBlocks.keys.any(
        (id) => uploads.tasks.any(
          (task) => task.id == id && task.phase == UploadTaskPhase.succeeded,
        ),
      ) ||
      _uploadingCount > 0;

  /// 开启一次批量图片上传会话，返回批次元数据令牌供 [queueUpload] 关联。
  Object beginImageUploadBatch({ImageGridMode mode = ImageGridMode.grid}) {
    final token = Object();
    _imageBatches[token] = _ImageUploadBatch(
      mode: mode,
      token: token,
      sessionEpoch: sessionEpoch(),
    );
    return token;
  }

  /// 结束批量入队阶段；若批内任务已全部落地则立即评估多图自动成组。
  void endImageUploadBatch(Object batchToken) {
    final batch = _imageBatches[batchToken];
    if (batch == null) return;
    batch.closed = true;
    if (batch.taskIds.length < 2) {
      _disposeBatch(batch);
      return;
    }
    _tryAutoGridBatch(batch);
  }

  /// 将文件/图片/音视频入队上传，并在语义文档对应位置插入临时占位节点。
  ///
  /// 返回插入占位后的真实落点选区，供多图循环推进 [InsertionBookmark]。
  EditorSelection? queueUpload(
    String path,
    String name, {
    bool image = false,
    String? gridId,
    PreparedMediaUpload? media,
    EditorSelection? insertionSelection,
    Object? imageBatchToken,
    UploadExecutor? execute,
    UploadDisposed? onDispose,
    VoidCallback? onEnqueued,
  }) {
    final currentEditor = editor();
    final activeSession = session();
    if (_disposed ||
        currentEditor == null ||
        activeSession == null ||
        isDocumentReplaced()) {
      return null;
    }
    if (gridId != null) {
      final index = currentEditor.indexOfBlock(gridId);
      if (index < 0 ||
          currentEditor.blocks[index] is! IslandBlock ||
          (currentEditor.blocks[index] as IslandBlock).node is! ImageGridNode) {
        return null;
      }
    }
    final request = UploadTaskRequest(
      path: path,
      name: name,
      isImage: image,
      onDispose: onDispose,
      execute:
          execute ??
          media?.execute ??
          ((token, progress) => image
              ? DiscourseService().uploadImage(
                  path,
                  cancelToken: token,
                  onProgress: progress,
                )
              : DiscourseService().uploadFile(
                  path,
                  cancelToken: token,
                  onProgress: progress,
                )),
    );
    final id = uploads.allocateId();
    if (gridId != null) {
      _uploadGrids[id] = gridId;
      uploads.enqueue(id, request);
      onEnqueued?.call();
      onStateChanged();
      return null;
    }
    final afterInsert = _insertPlaceholder(
      activeSession,
      currentEditor,
      id,
      insertionSelection,
    );
    if (afterInsert == null) return null;
    _enqueuePlaceholder(
      activeSession,
      id,
      request,
      media: media,
      imageBatchToken: imageBatchToken,
      onEnqueued: onEnqueued,
    );
    return afterInsert;
  }

  EditorSelection? _insertPlaceholder(
    SemanticEditorSession activeSession,
    EditorState currentEditor,
    String id,
    EditorSelection? insertionSelection,
  ) {
    final selection =
        insertionSelection ??
        currentEditor.selection ??
        EditorSelection.collapsed(
          EditorPosition(
            blockId: currentEditor.blocks.last.id,
            offset: currentEditor.blocks.last.selectionLength,
          ),
        );
    final current =
        insertionSelection != null && currentEditor.selection != selection
        ? InsertionBookmark(currentEditor)
        : null;
    EditorSelection? afterInsert;
    try {
      activeSession.insertTransientAtSelection(
        id,
        SemanticNode('pending_upload'),
        selection: selection,
      );
      // 在恢复用户新光标前捕获占位后的真实插入落点，供多图循环推进书签。
      afterInsert = currentEditor.selection;
      if (current != null && current.valid) {
        currentEditor.updateSelection(current.selection);
      }
    } on EditorDocumentRejection {
      ToastService.showError(context().l10n.editorUploads_selectionConflict);
      return null;
    } on SemanticEditorUnsupported {
      ToastService.showError(context().l10n.editorUploads_selectionConflict);
      return null;
    } finally {
      current?.dispose();
    }
    return afterInsert;
  }

  void _enqueuePlaceholder(
    SemanticEditorSession activeSession,
    String id,
    UploadTaskRequest request, {
    PreparedMediaUpload? media,
    Object? imageBatchToken,
    VoidCallback? onEnqueued,
  }) {
    final blockId = activeSession.transientBlockIds(id).single;
    if (media != null) _uploadMedia[id] = media;
    _placeholderNodes.add(blockId);
    _uploadBlocks[id] = blockId;
    _uploadGrids[id] = null;
    if (request.isImage && media == null && imageBatchToken != null) {
      final batch = _imageBatches[imageBatchToken];
      if (batch != null && !batch.closed) {
        batch.taskIds.add(id);
        _taskToBatch[id] = imageBatchToken;
      }
    }
    uploads.enqueue(id, request);
    onEnqueued?.call();
    onStateChanged();
  }

  /// 文档变化时清理指向已删除图片网格的上传任务。
  void pruneDeletedGridUploads(EditorState currentEditor) {
    for (final entry in _uploadGrids.entries.toList()) {
      if (entry.value == null) continue;
      final index = currentEditor.indexOfBlock(entry.value!);
      if (index < 0 ||
          currentEditor.blocks[index] is! IslandBlock ||
          (currentEditor.blocks[index] as IslandBlock).node is! ImageGridNode) {
        _uploadGrids.remove(entry.key);
        uploads.remove(entry.key);
      }
    }
  }

  /// 供 [NodeFactory] 使用的上传占位节点构建器。
  Widget? buildUploadPlaceholder(BuildContext context, BlockNode node) {
    if (!_placeholderNodes.contains(node.id)) return null;
    final taskId = _uploadBlocks.entries
        .where((entry) => entry.value == node.id)
        .firstOrNull
        ?.key;
    if (taskId == null) return const SizedBox.shrink();
    final tasks = uploads.tasks.where((task) => task.id == taskId);
    if (tasks.isEmpty) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: uploads,
      builder: (context, _) {
        final current = uploads.tasks.where((item) => item.id == taskId);
        if (current.isEmpty) return const SizedBox.shrink();
        return UploadTaskCard(controller: uploads, task: current.single);
      },
    );
  }

  /// 供 [FluxdoEditor.transientBlockBuilder] 使用的临时上传块构建器。
  Widget? buildTransientUploadBlock(BuildContext context, EditorBlock block) {
    if (!_placeholderNodes.contains(block.id)) return null;
    final taskId = _uploadBlocks.entries
        .where((entry) => entry.value == block.id)
        .firstOrNull
        ?.key;
    final task = uploads.tasks
        .where((task) => task.id == taskId)
        .firstOrNull;
    return task == null
        ? const SizedBox.shrink()
        : UploadTaskCard(controller: uploads, task: task);
  }

  /// 供 [FluxdoEditor.gridPendingUploadsBuilder] 使用的网格内上传占位瓦片。
  List<Widget> buildGridPendingUploads(BuildContext context, String gridId) => [
    for (final task in uploads.tasks)
      if (_uploadGrids[task.id] == gridId)
        UploadGridTile(controller: uploads, task: task),
  ];

  /// 判断任务是否缺少正文卡片而需要顶部 [UploadTaskPanel] 兜底展示。
  bool needsUploadPanel(UploadTask task) {
    if (task.phase == UploadTaskPhase.succeeded) return false;
    final currentEditor = editor();
    if (currentEditor == null) return true;
    final blockId = _uploadBlocks[task.id];
    if (blockId != null &&
        _placeholderNodes.contains(blockId) &&
        currentEditor.indexOfBlock(blockId) >= 0) {
      return false;
    }
    final gridId = _uploadGrids[task.id];
    final gridIndex = gridId == null ? -1 : currentEditor.indexOfBlock(gridId);
    if (gridIndex >= 0) {
      final block = currentEditor.blocks[gridIndex];
      if (block is IslandBlock && block.node is ImageGridNode) return false;
    }
    return true;
  }

  /// 移除指定上传任务并同步清理当前与撤销/重做历史中的临时占位节点。
  void removeUpload(String id) {
    final block = _uploadBlocks.remove(id);
    _uploadGrids.remove(id);
    uploads.remove(id);
    _uploadMedia.remove(id);
    final batchToken = _taskToBatch.remove(id);
    if (batchToken != null) {
      final batch = _imageBatches[batchToken];
      batch?.resolved.remove(id);
    }
    final activeSession = session();
    if (activeSession == null || block == null) return;
    activeSession.resolveTransient(id);
    _placeholderNodes.remove(block);
  }

  /// 文档切换/替换前清空全部上传队列与多图批次追踪状态。
  void clearForDocumentReplacement() {
    for (final task in uploads.tasks.toList()) {
      uploads.remove(task.id);
    }
    _uploadBlocks.clear();
    _uploadGrids.clear();
    _uploadMedia.clear();
    _placeholderNodes.clear();
    _imageBatches.clear();
    _taskToBatch.clear();
  }

  /// 释放上传控制器与内部状态。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    uploads.removeListener(_onUploadsChanged);
    uploads.dispose();
    _imageBatches.clear();
    _taskToBatch.clear();
  }

  /// 将本批仍保持严格相邻、同容器且未混入额外文字的 `>= 2` 张纯单图段落
  /// 自动合成为 Discourse `[grid]` 网格块。
  ///
  /// - 仅合并长度 `>= 2` 的相邻单图子序列；
  /// - 若单图被删至 1 张、中间插入其他块或段内被追加文字，则不强行合并；
  /// - 若用户光标当前位于待合并区间之外，合并后自动保留用户光标位置；
  /// - 返回本次新建的图片网格数量。
  int autoGridImages(
    List<String> blockIds, {
    Map<String, String>? expectedSrcByBlockId,
    ImageGridMode mode = ImageGridMode.grid,
  }) {
    final currentEditor = editor();
    if (currentEditor == null || blockIds.length < 2) return 0;

    final candidates = <({int index, TextBlock block, ImageRun image})>[];
    final seenIndices = <int>{};
    for (final id in blockIds) {
      final index = currentEditor.indexOfBlock(id);
      if (index < 0 || !seenIndices.add(index)) continue;
      final block = currentEditor.blocks[index];
      if (block is! TextBlock || !block.isParagraph) continue;
      if (block.content.text != kAtomChar) continue;
      final atom = block.content.atoms[0];
      if (atom is! ImageRun) continue;
      final expectedSrc = expectedSrcByBlockId?[id];
      if (expectedSrc != null && atom.src != expectedSrc) continue;
      candidates.add((index: index, block: block, image: atom));
    }
    if (candidates.length < 2) return 0;
    candidates.sort((a, b) => a.index.compareTo(b.index));

    // 按块索引严格连续 + 相同外层容器切分为连续单图区间。
    final runs = <List<({int index, TextBlock block, ImageRun image})>>[];
    var currentRun = <({int index, TextBlock block, ImageRun image})>[
      candidates.first,
    ];
    for (var i = 1; i < candidates.length; i++) {
      final prev = currentRun.last;
      final curr = candidates[i];
      if (curr.index == prev.index + 1 &&
          listEquals(curr.block.containers, prev.block.containers)) {
        currentRun.add(curr);
      } else {
        if (currentRun.length >= 2) runs.add(currentRun);
        currentRun = [curr];
      }
    }
    if (currentRun.length >= 2) runs.add(currentRun);
    if (runs.isEmpty) return 0;

    var createdGrids = 0;
    // 倒序合并，避免靠前区间缩块影响靠后区间索引。
    for (final run in runs.reversed) {
      if (_mergeContiguousImagesToGrid(currentEditor, run, mode)) {
        createdGrids++;
      }
    }
    return createdGrids;
  }

  bool _mergeContiguousImagesToGrid(
    EditorState currentEditor,
    List<({int index, TextBlock block, ImageRun image})> run,
    ImageGridMode mode,
  ) {
    if (run.length < 2) return false;
    final runIds = {for (final entry in run) entry.block.id};
    final currentSel = currentEditor.selection;
    final caretOutsideRun =
        currentSel != null &&
        !runIds.contains(currentSel.base.blockId) &&
        !runIds.contains(currentSel.extent.blockId);
    final preservedCaret = caretOutsideRun
        ? InsertionBookmark(currentEditor)
        : null;

    try {
      final firstIndex = currentEditor.indexOfBlock(run.first.block.id);
      if (firstIndex < 0) return false;
      final prevBlock = firstIndex > 0
          ? currentEditor.blocks[firstIndex - 1]
          : null;
      final prevIsSameContainerGrid =
          prevBlock is IslandBlock &&
          prevBlock.node is ImageGridNode &&
          listEquals(prevBlock.containers, run.first.block.containers);

      if (!prevIsSameContainerGrid && mode == ImageGridMode.grid) {
        // 常规路径：通过引擎原生 addImageAtomToGrid 在单事务内首张建网格、后续依次并入，
        // 同时完整兼容纯 EditorState 与 SemanticEditorSession（含容器内部）。
        var allMerged = true;
        currentEditor.runAtomicEdit(() {
          for (final entry in run) {
            if (!addImageAtomToGrid(currentEditor, entry.block.id, 0)) {
              allMerged = false;
              break;
            }
          }
        });
        if (!allMerged) return false;
      } else {
        // 防误吸路径：前邻恰好是无关的已有网格时，直接原地新建独立网格，不并入前邻。
        final activeSession = session();
        if (activeSession != null) {
          final gridDoc = SemanticNode(
            'doc',
            content: [
              SemanticNode(
                'image_grid',
                attrs: {'data-mode': mode.name},
                content: [
                  for (final entry in run)
                    SemanticNode(
                      'paragraph',
                      content: [_imageRunToSemanticNode(entry.image)],
                    ),
                ],
              ),
            ],
          );
          final rangeSelection = EditorSelection(
            base: EditorPosition(blockId: run.first.block.id, offset: 0),
            extent: EditorPosition(blockId: run.last.block.id, offset: 1),
          );
          activeSession.insertFragmentAtSelection(
            gridDoc,
            selection: rangeSelection,
          );
        } else {
          final lastIndex = currentEditor.indexOfBlock(run.last.block.id);
          if (lastIndex < firstIndex) return false;
          final islandId = currentEditor.nextBlockId();
          currentEditor.replaceBlockRange(
            firstIndex,
            lastIndex,
            [
              IslandBlock(
                id: islandId,
                node: ImageGridNode(
                  id: 'b_grid_$islandId',
                  mode: mode,
                  images: [for (final entry in run) entry.image],
                ),
                containers: run.first.block.containers,
              ),
            ],
            selection: EditorSelection(
              base: EditorPosition(blockId: islandId, offset: 0),
              extent: EditorPosition(blockId: islandId, offset: 1),
            ),
          );
        }
      }

      if (preservedCaret != null && preservedCaret.valid) {
        currentEditor.updateSelection(preservedCaret.selection);
      }
      return true;
    } on EditorDocumentRejection {
      return false;
    } on SemanticEditorUnsupported {
      return false;
    } finally {
      preservedCaret?.dispose();
    }
  }

  static SemanticNode _imageRunToSemanticNode(ImageRun image) => SemanticNode(
    'image',
    attrs: {
      'src': image.origSrc ?? image.src,
      'alt': image.alt,
      if (image.origWidth != null || image.width != null)
        'width': (image.origWidth ?? image.width)!.round(),
      if (image.origHeight != null || image.height != null)
        'height': (image.origHeight ?? image.height)!.round(),
      if (image.scale != null) 'scale': image.scale!.round(),
    },
  );

  void _onUploadsChanged() {
    scheduleMicrotask(() {
      if (_disposed || !isMounted() || isDocumentReplaced()) return;
      final ids = uploads.tasks.map((task) => task.id).toSet();
      for (final id in {..._uploadBlocks.keys, ..._uploadGrids.keys}.toList()) {
        if (!ids.contains(id)) removeUpload(id);
      }
      for (final batch in _imageBatches.values.toList()) {
        _tryAutoGridBatch(batch);
      }
      onStateChanged();
    });
  }

  static bool _isPureSingleImageBlock(
    EditorState currentEditor,
    String blockId, {
    String? expectedSrc,
  }) {
    final index = currentEditor.indexOfBlock(blockId);
    if (index < 0) return false;
    final block = currentEditor.blocks[index];
    if (block is! TextBlock || !block.isParagraph) return false;
    if (block.content.text != kAtomChar) return false;
    final atom = block.content.atoms[0];
    if (atom is! ImageRun) return false;
    return expectedSrc == null || atom.src == expectedSrc;
  }

  void _tryAutoGridBatch(_ImageUploadBatch batch, {String? justResolvedTaskId}) {
    if (_disposed || !batch.closed) return;
    final currentEditor = editor();
    if (currentEditor == null || !isSessionLive(batch.sessionEpoch, currentEditor)) {
      _disposeBatch(batch);
      return;
    }
    var hasActive = false;
    var hasFailed = false;
    for (final taskId in batch.taskIds) {
      if (taskId == justResolvedTaskId || batch.resolved.containsKey(taskId)) {
        continue;
      }
      final task = uploads.tasks.where((t) => t.id == taskId).firstOrNull;
      if (task == null) continue;
      if (task.phase == UploadTaskPhase.queued ||
          task.phase == UploadTaskPhase.uploading) {
        hasActive = true;
        break;
      }
      if (task.phase == UploadTaskPhase.failed) {
        hasFailed = true;
      }
    }
    if (hasActive) return;

    if (batch.resolved.length >= 2) {
      final blockIds = <String>[];
      final expectedSrc = <String, String>{};
      for (final taskId in batch.taskIds) {
        final item = batch.resolved[taskId];
        if (item != null) {
          blockIds.add(item.blockId);
          expectedSrc[item.blockId] = item.shortUrl;
        }
      }
      autoGridImages(
        blockIds,
        expectedSrcByBlockId: expectedSrc,
        mode: batch.mode,
      );
      if (hasFailed) {
        // 尚有失败任务等待重试/移除时，仅清理已被合并或不再独立的条目，
        // 保留仍独立存在的已成功单图，待失败项重试成功后再合成为 [grid]。
        batch.resolved.removeWhere(
          (_, item) => !_isPureSingleImageBlock(
            currentEditor,
            item.blockId,
            expectedSrc: item.shortUrl,
          ),
        );
      } else {
        batch.resolved.clear();
      }
    }
    if (!hasFailed) {
      _disposeBatch(batch);
    }
  }

  void _disposeBatch(_ImageUploadBatch batch) {
    _imageBatches.remove(batch.token);
    for (final taskId in batch.taskIds) {
      if (_taskToBatch[taskId] == batch.token) {
        _taskToBatch.remove(taskId);
      }
    }
  }

  Future<void> _completeUpload(UploadTask task, UploadResult result) async {
    final epoch = sessionEpoch();
    final currentEditor = editor();
    final targetGrid = _uploadGrids[task.id];
    if (currentEditor != null && targetGrid != null) {
      if (!isSessionLive(epoch, currentEditor) ||
          !uploads.isDeliveryActive(task.id, task.generation)) {
        return;
      }
      final index = currentEditor.indexOfBlock(targetGrid);
      if (index < 0) {
        _uploadGrids.remove(task.id);
        return;
      }
      final block = currentEditor.blocks[index];
      if (block is! IslandBlock || block.node is! ImageGridNode) {
        _uploadGrids.remove(task.id);
        return;
      }
      final node = block.node as ImageGridNode;
      final selection = currentEditor.selection;
      currentEditor.replaceBlockRange(index, index, [
        block.copyWith(
          node: ImageGridNode(
            id: node.id,
            columns: node.columns,
            mode: node.mode,
            images: [
              ...node.images,
              ImageRun(
                src: result.shortUrl,
                alt: task.name,
                width: result.width?.toDouble(),
                height: result.height?.toDouble(),
              ),
            ],
          ),
        ),
      ], selection: selection);
      _uploadGrids.remove(task.id);
      if (result.url != null) {
        DiscourseImageUtils.seedUploadUrl(result.shortUrl, result.url!);
      }
      return;
    }

    final blockId = _uploadBlocks[task.id];
    final activeSession = session();
    if (currentEditor == null ||
        activeSession == null ||
        blockId == null ||
        !isSessionLive(epoch, currentEditor) ||
        !uploads.isDeliveryActive(task.id, task.generation)) {
      return;
    }
    final media = _uploadMedia[task.id];
    final fragment = media != null
        ? (await semanticCodec().import(media.markdown(result))).document
        : task.isImage
        ? SemanticNode(
            'doc',
            content: [
              SemanticNode(
                'paragraph',
                content: [
                  SemanticNode(
                    'image',
                    attrs: {
                      'src': result.shortUrl,
                      'alt': task.name,
                      if (result.width != null) 'width': result.width,
                      if (result.height != null) 'height': result.height,
                    },
                  ),
                ],
              ),
            ],
          )
        : buildAttachmentSemanticFragment(result, fallbackName: task.name);
    if (!isSessionLive(epoch, currentEditor) ||
        !uploads.isDeliveryActive(task.id, task.generation) ||
        !identical(activeSession, session()) ||
        _uploadBlocks[task.id] != blockId) {
      return;
    }
    if (fragment == null) {
      // 失败保留发布门禁，不能静默丢失已经上传的附件。
      throw StateError('附件正文转换失败');
    }

    final beforeIds = currentEditor.blocks.map((b) => b.id).toSet();
    // 即使占位已撤销也清理 redo，但不会在当前文档重新插入。
    activeSession.resolveTransientFragment(task.id, fragment);
    _uploadBlocks.remove(task.id);
    _uploadGrids.remove(task.id);
    _uploadMedia.remove(task.id);
    _placeholderNodes.remove(blockId);
    if (result.url != null) {
      DiscourseImageUtils.seedUploadUrl(result.shortUrl, result.url!);
    }

    final batchToken = _taskToBatch[task.id];
    if (batchToken != null && task.isImage && media == null) {
      final batch = _imageBatches[batchToken];
      if (batch != null) {
        String? resolvedBlockId;
        for (final b in currentEditor.blocks) {
          if (!beforeIds.contains(b.id) &&
              b is TextBlock &&
              b.isParagraph &&
              b.content.text == kAtomChar &&
              b.content.atoms[0] is ImageRun &&
              (b.content.atoms[0] as ImageRun).src == result.shortUrl) {
            resolvedBlockId = b.id;
            break;
          }
        }
        if (resolvedBlockId != null) {
          batch.resolved[task.id] = _ResolvedBatchImage(
            blockId: resolvedBlockId,
            shortUrl: result.shortUrl,
          );
        }
        _tryAutoGridBatch(batch, justResolvedTaskId: task.id);
      }
    }
  }

  /// 选择并上传图片（支持单图、多图批量自动成 `[grid]` 及向已有网格追加）。
  Future<void> pickAndUploadImages({
    String? gridId,
    ImageGridMode mode = ImageGridMode.grid,
  }) async {
    final epoch = sessionEpoch();
    final currentEditor = editor();
    if (currentEditor == null ||
        (gridId != null && addingImageGrids.contains(gridId))) {
      return;
    }
    InsertionBookmark? bookmark;
    if (gridId == null) {
      if (currentEditor.selection == null) {
        final last = currentEditor.blocks.last;
        currentEditor.updateSelection(
          EditorSelection.collapsed(
            EditorPosition(blockId: last.id, offset: last.selectionLength),
          ),
        );
      }
      bookmark = InsertionBookmark(currentEditor);
    }
    _uploadingCount++;
    if (gridId != null) addingImageGrids.add(gridId);
    onStateChanged();

    Object? batchToken;
    var leases = <PickedPhotoLease>[];
    try {
      final images = await LivePhotoPicker.pickImages();
      leases = [for (final image in images) PickedPhotoLease(image)];
      if (leases.isEmpty ||
          !isMounted() ||
          !isSessionLive(epoch, currentEditor)) {
        return;
      }
      if (gridId == null && leases.length >= 2) {
        batchToken = beginImageUploadBatch(mode: mode);
      }
      for (final lease in leases) {
        final img = lease.photo;
        if (!isMounted() || !isSessionLive(epoch, currentEditor)) return;
        final confirmed = await showImageUploadDialog(
          context(),
          imagePath: img.path,
          imageName: img.name,
          motionPath: img.motionPath,
          allowMotion: gridId == null,
        );
        if (confirmed == null) continue;
        PreparedLivePhotoUpload? live;
        var enqueued = false;
        try {
          if (!isMounted() || !isSessionLive(epoch, currentEditor)) return;
          if (gridId != null) {
            final gridIndex = currentEditor.indexOfBlock(gridId);
            if (gridIndex < 0 ||
                currentEditor.blocks[gridIndex] is! IslandBlock ||
                (currentEditor.blocks[gridIndex] as IslandBlock).node
                    is! ImageGridNode) {
              ToastService.showError('图片组已被移除，无法添加图片');
              return;
            }
          } else if (!bookmark!.valid) {
            return;
          }
          live = confirmed.motionPath == null
              ? null
              : await prepareLivePhotoUpload(context(), confirmed);
          if (!isSessionLive(epoch, currentEditor)) return;
          if (gridId != null) {
            final gridIndex = currentEditor.indexOfBlock(gridId);
            if (gridIndex < 0 ||
                currentEditor.blocks[gridIndex] is! IslandBlock ||
                (currentEditor.blocks[gridIndex] as IslandBlock).node
                    is! ImageGridNode) {
              ToastService.showError('图片组已被移除，无法添加图片');
              return;
            }
          } else if (!bookmark!.valid) {
            return;
          }
          if (confirmed.motionPath != null && live == null) continue;
          final preparedLive = live;
          final needsDispose =
              lease.photo.hasOwnedTemp ||
              preparedLive != null ||
              confirmed.ownedTempPaths.isNotEmpty;
          final UploadDisposed? onDispose = needsDispose
              ? () async {
                  await lease.release();
                  if (preparedLive != null) {
                    await preparedLive.releaseOwnedFiles();
                  } else {
                    await confirmed.releaseOwnedFiles();
                  }
                }
              : null;
          final afterInsert = queueUpload(
            confirmed.path,
            confirmed.originalName,
            image: true,
            gridId: gridId,
            media: preparedLive,
            insertionSelection: bookmark?.selection,
            imageBatchToken: preparedLive == null ? batchToken : null,
            onDispose: onDispose,
            onEnqueued: () {
              enqueued = true;
              lease.markClaimed();
            },
          );
          if (bookmark != null && afterInsert != null) {
            bookmark.moveTo(afterInsert);
          }
        } finally {
          if (!enqueued) {
            if (live != null) {
              unawaited(live.releaseOwnedFiles());
            } else {
              unawaited(confirmed.releaseOwnedFiles());
            }
          }
        }
      }
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
    } finally {
      if (leases.isNotEmpty) {
        unawaited(LivePhotoPicker.releaseUnclaimed(leases));
      }
      if (batchToken != null) {
        endImageUploadBatch(batchToken);
      }
      bookmark?.dispose();
      _uploadingCount--;
      if (gridId != null) addingImageGrids.remove(gridId);
      if (isMounted()) onStateChanged();
    }
  }

  /// 选择并上传音频或视频文件。
  Future<void> pickAndInsertMedia({required bool isAudio}) async {
    final epoch = sessionEpoch();
    final currentEditor = editor();
    if (currentEditor == null) return;
    final bookmark = InsertionBookmark(currentEditor);
    try {
      final file = await FilePicker.pickFile(
        type: isAudio ? FileType.audio : FileType.video,
      );
      final path = file?.path;
      if (file == null ||
          path == null ||
          !isMounted() ||
          !isSessionLive(epoch, currentEditor)) {
        return;
      }
      _uploadingCount++;
      onStateChanged();
      try {
        PreparedMediaUpload? prepared;
        var enqueued = false;
        try {
          prepared = await prepareMediaUpload(
            context(),
            path: path,
            name: file.name,
            isAudio: isAudio,
          );
          if (prepared == null || !isSessionLive(epoch, currentEditor)) return;
          if (!bookmark.valid) return;
          final preparedUpload = prepared;
          queueUpload(
            preparedUpload.path,
            preparedUpload.name,
            media: preparedUpload,
            insertionSelection: bookmark.selection,
            onDispose: preparedUpload.ownedTempPaths.isNotEmpty
                ? preparedUpload.releaseOwnedFiles
                : null,
            onEnqueued: () => enqueued = true,
          );
        } finally {
          if (!enqueued && prepared != null) {
            unawaited(prepared.releaseOwnedFiles());
          }
        }
      } finally {
        _uploadingCount--;
        if (isMounted()) onStateChanged();
      }
    } finally {
      bookmark.dispose();
    }
  }

  /// 选择并上传通用附件文件。
  Future<void> pickAndInsertFile() async {
    final epoch = sessionEpoch();
    final currentEditor = editor();
    if (currentEditor == null) return;
    final bookmark = InsertionBookmark(currentEditor);
    try {
      final allowed = attachmentAllowedExtensions();
      final file = await FilePicker.pickFile(
        type: allowed == null ? FileType.any : FileType.custom,
        allowedExtensions: allowed,
      );
      final path = file?.path;
      if (file == null ||
          path == null ||
          !isSessionLive(epoch, currentEditor)) {
        return;
      }
      if (!bookmark.valid) return;
      queueUpload(path, file.name, insertionSelection: bookmark.selection);
    } finally {
      bookmark.dispose();
    }
  }

  /// 录制并上传语音消息。
  Future<void> recordAndInsertVoice() async {
    final epoch = sessionEpoch();
    final currentEditor = editor();
    if (currentEditor == null) return;
    final bookmark = InsertionBookmark(currentEditor);
    String? voicePath;
    PreparedMediaUpload? prepared;
    var enqueued = false;
    try {
      final path = await showVoiceRecorderSheet(context());
      voicePath = path;
      if (path == null ||
          !isMounted() ||
          !isSessionLive(epoch, currentEditor)) {
        return;
      }
      _uploadingCount++;
      onStateChanged();
      try {
        prepared = await prepareMediaUpload(
          context(),
          path: path,
          name: p.basename(path),
          isAudio: true,
          voice: true,
        );
        if (prepared == null || !isSessionLive(epoch, currentEditor)) return;
        if (!bookmark.valid) return;
        final preparedUpload = prepared;
        final ownedVoicePath = path;
        queueUpload(
          preparedUpload.path,
          preparedUpload.name,
          media: preparedUpload,
          insertionSelection: bookmark.selection,
          onDispose: () async {
            await preparedUpload.releaseOwnedFiles();
            await _deleteOwnedTempFiles(<String>[ownedVoicePath]);
          },
          onEnqueued: () => enqueued = true,
        );
      } finally {
        _uploadingCount--;
        if (isMounted()) onStateChanged();
      }
    } finally {
      if (!enqueued) {
        if (prepared != null) {
          unawaited(prepared.releaseOwnedFiles());
        }
        if (voicePath != null) {
          unawaited(_deleteOwnedTempFiles(<String>[voicePath]));
        }
      }
      bookmark.dispose();
    }
  }

  /// 普通截图在确认后立即入队。富文本里的图片由整段粘贴统一插入占位。
  Future<void> uploadPastedImage(
    Uint8List bytes,
    String ext, {
    @visibleForTesting
    Future<void> Function(File file, Uint8List bytes)? debugWriteBytes,
  }) async {
    final epoch = sessionEpoch();
    final currentEditor = editor();
    if (currentEditor == null) return;
    final bookmark = InsertionBookmark(currentEditor);
    PreparedPasteImage? prepared;
    var enqueued = false;
    try {
      prepared = await preparePastedImage(
        bytes,
        ext,
        debugWriteBytes: debugWriteBytes,
      );
      if (prepared == null ||
          !isSessionLive(epoch, currentEditor) ||
          !bookmark.valid) {
        return;
      }
      final activeSession = session();
      if (activeSession == null) return;
      final inserted = _insertPlaceholder(
        activeSession,
        currentEditor,
        prepared.id,
        bookmark.selection,
      );
      if (inserted == null) return;
      prepared.enqueue();
      enqueued = true;
    } finally {
      bookmark.dispose();
      if (!enqueued) await prepared?.release();
    }
  }

  Future<PreparedPasteImage?> preparePastedImage(
    Uint8List bytes,
    String ext, {
    @visibleForTesting
    Future<void> Function(File file, Uint8List bytes)? debugWriteBytes,
  }) async {
    final epoch = sessionEpoch();
    final currentEditor = editor();
    final activeSession = session();
    if (currentEditor == null || activeSession == null) return null;
    String? createdTempPath;
    ImageUploadResult? confirmed;
    var handedOff = false;
    try {
      final tempDir = await getTemporaryDirectory();
      final fileName = 'paste_${DateTime.now().microsecondsSinceEpoch}.$ext';
      final tempFile = File(p.join(tempDir.path, fileName));
      createdTempPath = tempFile.path;
      if (debugWriteBytes != null) {
        await debugWriteBytes(tempFile, bytes);
      } else {
        await tempFile.writeAsBytes(bytes);
      }
      if (!isMounted() || !isSessionLive(epoch, currentEditor)) return null;
      confirmed = await showImageUploadDialog(
        context(),
        imagePath: tempFile.path,
        imageName: fileName,
      );
      if (confirmed == null || !isSessionLive(epoch, currentEditor)) {
        return null;
      }
      final confirmedResult = confirmed;
      final ownedTempPath = createdTempPath;
      Future<void> release() async {
        await confirmedResult.releaseOwnedFiles();
        await _deleteOwnedTempFiles(<String>[ownedTempPath]);
      }

      final id = uploads.allocateId();
      final request = UploadTaskRequest(
        path: confirmed.path,
        name: confirmed.originalName,
        isImage: true,
        execute: (token, progress) => DiscourseService().uploadImage(
          confirmedResult.path,
          cancelToken: token,
          onProgress: progress,
        ),
        onDispose: release,
      );
      handedOff = true;
      return (
        id: id,
        enqueue: () => _enqueuePlaceholder(activeSession, id, request),
        release: release,
      );
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
      return null;
    } finally {
      if (!handedOff) {
        if (confirmed != null) {
          unawaited(confirmed.releaseOwnedFiles());
        }
        if (createdTempPath != null) {
          unawaited(_deleteOwnedTempFiles(<String>[createdTempPath]));
        }
      }
    }
  }

  /// 在当前光标处或指定图片网格中直接插入已上传图片。
  bool insertUploadedImage({
    required String shortUrl,
    String? targetGridId,
    String alt = '',
    int? width,
    int? height,
  }) {
    final currentEditor = editor();
    if (currentEditor == null) return false;
    if (targetGridId != null) {
      return appendImagesToGrid(currentEditor, targetGridId, [
        ImageRun(
          src: shortUrl,
          alt: alt,
          width: width?.toDouble(),
          height: height?.toDouble(),
        ),
      ]);
    }
    final sel = currentEditor.selection;
    if (sel == null ||
        currentEditor.textBlockById(sel.extent.blockId) == null) {
      final lastText = currentEditor.blocks.lastWhere(
        (b) => b is TextBlock,
        orElse: () => currentEditor.blocks.last,
      );
      if (lastText is! TextBlock) return false;
      currentEditor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(
            blockId: lastText.id,
            offset: lastText.selectionLength,
          ),
        ),
      );
    }
    currentEditor.insertAtom(
      ImageRun(
        src: shortUrl,
        alt: alt,
        width: width?.toDouble(),
        height: height?.toDouble(),
      ),
    );
    // 图后分块（不走软换行），与往返 cook 后的独立图片段结构保持一致。
    currentEditor.splitBlock();
    return true;
  }
}
