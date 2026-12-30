/// 富文本编辑器剪贴板粘贴与 Markdown 语义导入责任链。
///
/// 职责：
/// 1. 统一收口剪贴板粘贴责任链：
///    选中文字粘贴单 URL 自动套显式链接（[tryRichPasteUrlOverSelection]）
///    → 富 HTML/Word 粘贴清洗（[clipboardHtmlToMarkdown]）
///    → 空列表项多行纯文本拆项（[tryPasteMultilineIntoEmptyListItem]）
///    → Markdown 语义导入（[ComposerPastePipeline.insertSemanticMarkdown]）
///    → 纯位图截图上传回调
///    → 纯文本降级；
/// 2. 提供支持局部降级的 Markdown 片段插入（[ComposerPastePipeline.insertMarkdownSnippet]）
///    与纯字面粘贴（[ComposerPastePipeline.pastePlainTextFromClipboard]）。
library;

import 'dart:async';
import 'dart:math' show max, min;

import 'package:flutter/services.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show CodeBlockNode, TableNode;
import 'package:fluxdo_render/semantic_editor.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'package:uuid/uuid.dart';

import '../../../utils/clipboard_image_native.dart';
import '../../../utils/image_format.dart';
import '../../../utils/image_tool_bytes.dart';
import '../markdown_toolbar.dart' show MarkdownToolbarState;
import 'composer_media_upload_coordinator.dart' show PreparedPasteImage;
import 'html_to_markdown.dart';
import 'insertion_bookmark.dart';
import 'semantic_composer_codec.dart';

final _richPasteUrlLikeRe = RegExp(
  r'^(?:https?://|mailto:)\S+$',
  caseSensitive: false,
);
final _richListBlockPrefixRe = RegExp(
  r'^(?:#{1,6}\s|[-*+]\s|\d{1,9}[.)]\s|>\s|```|~~~|\[|\|)',
);

/// 直建显式超链接语义片段（保留文本内 `[` / `]` 等字符，序列化自动转义不破坏链接）。
SemanticNode buildExplicitLinkSemanticFragment(String text, String url) {
  final cleanedText = text.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
  final displayText = cleanedText.isEmpty ? url : cleanedText;
  return SemanticNode(
    'doc',
    content: [
      SemanticNode(
        'paragraph',
        content: [
          SemanticNode(
            'text',
            text: displayText,
            marks: [
              SemanticMark('link', {'href': url}),
            ],
          ),
        ],
      ),
    ],
  );
}

/// 富文本模式「选中文字粘贴单 URL 自动套显式链接」（paste-to-link）。
/// 复用内核 [EditorState.tryPasteUrlOverSelection]，并过滤多行或自身已是 URL 的选区。
bool tryRichPasteUrlOverSelection(
  EditorState editor,
  String plainText, {
  EditorSelection? selection,
}) {
  final sel = selection ?? editor.selection;
  if (sel == null || sel.isCollapsed || !sel.isSingleBlock) return false;
  final rawBlock = editor.textBlockById(sel.extent.blockId);
  if (rawBlock == null) return false;
  final block = editor.displayBlockFor(rawBlock);
  final start = min(sel.base.offset, sel.extent.offset)
      .clamp(0, block.content.length);
  final end = max(sel.base.offset, sel.extent.offset)
      .clamp(start, block.content.length);
  if (start == end) return false;
  final selected = block.content.text.substring(start, end);
  if (selected.trim().isEmpty ||
      selected.contains('\n') ||
      selected.contains('\r') ||
      _richPasteUrlLikeRe.hasMatch(selected.trim())) {
    return false;
  }
  final previous = editor.selection;
  if (previous != sel) {
    editor.updateSelection(sel);
  }
  if (editor.tryPasteUrlOverSelection(plainText)) {
    return true;
  }
  if (previous != sel) {
    editor.updateSelection(previous);
  }
  return false;
}

/// 空列表项粘贴多行纯文本时拆分为多条同级列表项，保留列表类型、嵌套深度与外层容器。
bool tryPasteMultilineIntoEmptyListItem(
  EditorState editor,
  String rawText, {
  EditorSelection? selection,
}) {
  final sel = selection ?? editor.selection;
  if (sel == null || !sel.isSingleBlock) return false;
  final block = editor.textBlockById(sel.extent.blockId);
  if (block == null || !block.isListItem || block.content.text.isNotEmpty) {
    return false;
  }
  final normalized = rawText.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (!normalized.contains('\n')) return false;
  final lines = [
    for (final line in normalized.split('\n'))
      if (line.trim().isNotEmpty) line.trimRight(),
  ];
  if (lines.length < 2) return false;
  if (lines.any((line) => _richListBlockPrefixRe.hasMatch(line.trimLeft()))) {
    return false;
  }
  editor.runAtomicEdit(() {
    if (editor.selection != sel) {
      editor.updateSelection(sel);
    }
    editor.insertText(lines.first);
    for (var i = 1; i < lines.length; i++) {
      editor.splitBlock();
      editor.insertText(lines[i]);
    }
  });
  return true;
}

/// 将 Markdown 按顶层空行拆段（避开围栏代码块与多行 HTML 注释内部），
/// 供片段导入在整段导入失败时逐块导入并局部降级。
List<String> splitTopLevelMarkdownChunks(String markdown) {
  final normalized = markdown.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final lines = normalized.split('\n');
  final chunks = <String>[];
  final buf = <String>[];
  String? fenceChar;
  var fenceLen = 0;
  var inHtmlComment = false;

  void flush() {
    if (buf.isEmpty) return;
    final text = buf.join('\n').trim();
    if (text.isNotEmpty) chunks.add(text);
    buf.clear();
  }

  for (final line in lines) {
    final trimmed = line.trimLeft();
    if (!inHtmlComment) {
      if (fenceChar == null) {
        final open = RegExp(r'^(`{3,}|~{3,})').firstMatch(trimmed);
        if (open != null) {
          fenceChar = open.group(1)![0];
          fenceLen = open.group(1)!.length;
        }
      } else if (RegExp('^$fenceChar{$fenceLen,}\\s*\$').hasMatch(trimmed)) {
        fenceChar = null;
        fenceLen = 0;
      }
    }
    if (fenceChar == null) {
      if (!inHtmlComment &&
          trimmed.contains('<!--') &&
          !trimmed.contains('-->')) {
        inHtmlComment = true;
      } else if (inHtmlComment && trimmed.contains('-->')) {
        inHtmlComment = false;
      }
    }

    if (fenceChar == null && !inHtmlComment && line.trim().isEmpty) {
      flush();
    } else {
      buf.add(line);
    }
  }
  flush();
  return chunks;
}

/// 将不支持语义导入的单个局部块转为纯文本段落节点（保留软换行）。
SemanticNode buildPlainTextParagraphNode(String raw) {
  final lines = raw.split('\n');
  final content = <SemanticNode>[];
  for (var i = 0; i < lines.length; i++) {
    if (i > 0) {
      content.add(SemanticNode('hard_break', attrs: const {'soft': true}));
    }
    if (lines[i].isNotEmpty) {
      content.add(SemanticNode('text', text: lines[i]));
    }
  }
  return SemanticNode('paragraph', content: content);
}

/// 剪贴板快照数据（供测试注入，绕过平台插件）。
class ComposerClipboardSnapshot {
  const ComposerClipboardSnapshot({
    this.plainText,
    this.htmlText,
    this.image,
  });

  final String? plainText;
  final String? htmlText;
  final (Uint8List bytes, String ext)? image;

  bool get hasPlainText => plainText != null;
  bool get hasHtmlText => htmlText != null;
}

/// 可注入的剪贴板快照读取器。
typedef ComposerClipboardSnapshotReader =
    Future<ComposerClipboardSnapshot?> Function();

/// 富文本编辑器粘贴与语义导入责任链协调器。
class ComposerPastePipeline {
  ComposerPastePipeline({
    required this.semanticCodec,
    required this.session,
    required this.editor,
    required this.isDocumentReplaced,
    required this.sessionEpoch,
    required this.isSessionLive,
    required this.onPastedImage,
    this.preparePastedImages,
    this.clipboardReader,
    this.plainTextReader,
  });

  final SemanticComposerCodec Function() semanticCodec;
  final SemanticEditorSession? Function() session;
  final EditorState? Function() editor;
  final bool Function() isDocumentReplaced;
  final int Function() sessionEpoch;
  final bool Function(int epoch, EditorState editor) isSessionLive;
  final Future<void> Function(Uint8List bytes, String ext) onPastedImage;
  final Future<Map<int, PreparedPasteImage>> Function(
    Stream<(Uint8List, String)> images,
  )? preparePastedImages;

  /// 可选自定义剪贴板快照读取器；未传入时默认走系统剪贴板与 Windows 原生位图兜底。
  final ComposerClipboardSnapshotReader? clipboardReader;

  /// 可选自定义纯文本剪贴板读取器（供 `Cmd/Ctrl+Shift+V` 纯字面粘贴单测注入）。
  final Future<String?> Function()? plainTextReader;

  /// 粘贴或导入 Markdown 文本：
  /// 1. 非折叠单块选区粘贴单 URL → 自动套显式链接；
  /// 2. 空列表项粘贴多行纯文本 → 拆分为多条同级列表项；
  /// 3. 语义编码导入并按书签无损插回（用户已移动光标时保留新位置）；
  /// 4. 导入失败返回 `false`，交由内核降级为纯文本粘贴。
  Future<bool> insertSemanticMarkdown(
    String markdown,
    EditorSelection? selection,
  ) async {
    final epoch = sessionEpoch();
    final currentEditor = editor();
    if (currentEditor == null || isDocumentReplaced()) return false;

    if (tryRichPasteUrlOverSelection(
      currentEditor,
      markdown,
      selection: selection,
    )) {
      return true;
    }
    if (tryPasteMultilineIntoEmptyListItem(
      currentEditor,
      markdown,
      selection: selection,
    )) {
      return true;
    }

    final bookmark = InsertionBookmark(currentEditor, selection: selection);
    try {
      final fragment = (await semanticCodec().import(markdown)).document;
      if (!isSessionLive(epoch, currentEditor) || !bookmark.valid) {
        return true;
      }
      if (fragment == null) return false;
      final activeSession = session();
      if (activeSession == null) return false;

      _insertAtBookmark(currentEditor, bookmark.selection, () {
        activeSession.insertFragmentAtSelection(
          fragment,
          selection: bookmark.selection,
        );
      });
      return true;
    } finally {
      bookmark.dispose();
    }
  }

  /// 异步读取或确认期间用户可能移动了光标。语义插入会重建目标段，
  /// 原书签因块 ID 变化而失效时，用保留下来的前后正文定位新光标。
  static void _insertAtBookmark(
    EditorState editor,
    EditorSelection? target,
    void Function() insert,
  ) {
    final moved = editor.selection;
    if (moved == null || moved == target || target == null) {
      insert();
      return;
    }
    final current = InsertionBookmark(editor);
    final index = editor.indexOfBlock(target.base.blockId);
    final original = editor.textBlockById(target.base.blockId);
    try {
      insert();
      if (current.valid) {
        editor.updateSelection(current.selection);
        return;
      }
      if (!moved.isCollapsed ||
          !target.isSingleBlock ||
          original == null ||
          moved.extent.blockId != original.id) {
        return;
      }
      final offset = moved.extent.offset;
      final start = min(target.base.offset, target.extent.offset);
      final end = max(target.base.offset, target.extent.offset);
      final text = original.content.text;
      if (offset <= start && index >= 0 && index < editor.blocks.length) {
        final head = editor.blocks[index];
        if (head is TextBlock &&
            start <= text.length &&
            head.content.text.startsWith(text.substring(0, start))) {
          editor.updateSelection(
            EditorSelection.collapsed(
              EditorPosition(blockId: head.id, offset: offset),
            ),
          );
        }
      } else if (offset >= end &&
          offset <= text.length &&
          editor.selection != null) {
        final tail = editor.textBlockById(editor.selection!.extent.blockId);
        if (tail != null && tail.content.text.endsWith(text.substring(end))) {
          editor.updateSelection(
            EditorSelection.collapsed(
              EditorPosition(
                blockId: tail.id,
                offset: tail.content.length - (text.length - offset),
              ),
            ),
          );
        }
      }
    } finally {
      current.dispose();
    }
  }

  /// 纯字面文本粘贴（`Cmd/Ctrl+Shift+V`）：原样插入剪贴板纯文本，不触发 Markdown 或富文本解析。
  Future<void> pastePlainTextFromClipboard() async {
    final epoch = sessionEpoch();
    final currentEditor = editor();
    if (currentEditor == null || isDocumentReplaced()) return;
    final text = plainTextReader != null
        ? await plainTextReader!()
        : (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (!isSessionLive(epoch, currentEditor) || text == null || text.isEmpty) {
      return;
    }
    currentEditor.insertText(text);
  }

  /// 剪贴板富格式粘贴责任链：
  /// - 选区非空且剪贴板含纯文本单 URL → 优先套显式链接（即使同带 HTML）；
  /// - `text/html`（网页/Word 复制）→ 清洗后导入，内嵌图片按原位置单独确认上传；
  ///   HTML 转换落空直接返回 `false` 回落文本，绝不误传渲染快照位图；
  /// - 纯位图（无 HTML 且无纯文本）→ 回调 [onPastedImage] 走上传流程；
  /// - 其余情况返回 `false` 交由内核降级纯文本。
  Future<bool> importRichPaste(EditorSelection? selection) async {
    final epoch = sessionEpoch();
    final currentEditor = editor();
    if (currentEditor == null || isDocumentReplaced()) return false;

    // 在读取剪贴板前就跟踪原选区，确认图片期间也继续跟踪。
    final bookmark = InsertionBookmark(currentEditor, selection: selection);
    try {
      return await _readRichPaste(currentEditor, epoch, bookmark);
    } finally {
      bookmark.dispose();
    }
  }

  Future<bool> _readRichPaste(
    EditorState currentEditor,
    int epoch,
    InsertionBookmark bookmark,
  ) async {
    final customReader = clipboardReader;
    if (customReader != null) {
      final snapshot = await customReader();
      if (!isSessionLive(epoch, currentEditor)) return true;
      if (snapshot == null) return false;
      if (!bookmark.valid) return true;
      return _importFromSnapshot(snapshot, currentEditor, bookmark);
    }

    final clipboard = SystemClipboard.instance;
    if (clipboard == null) return false;
    final reader = await clipboard.read();
    if (!isSessionLive(epoch, currentEditor) || !bookmark.valid) return true;

    final targetSel = bookmark.selection;
    if (targetSel != null &&
        !targetSel.isCollapsed &&
        targetSel.isSingleBlock &&
        reader.canProvide(Formats.plainText)) {
      final plain = await reader.readValue(Formats.plainText);
      if (!isSessionLive(epoch, currentEditor) || !bookmark.valid) return true;
      if (plain != null &&
          tryRichPasteUrlOverSelection(
            currentEditor,
            plain,
            selection: bookmark.selection,
          )) {
        return true;
      }
    }

    if (reader.canProvide(Formats.htmlText)) {
      final html = await reader.readValue(Formats.htmlText);
      if (!isSessionLive(epoch, currentEditor)) return true;
      return _importHtml(html, currentEditor, bookmark);
    }

    if (!reader.canProvide(Formats.plainText)) {
      final img = await MarkdownToolbarState.readImageFromReader(reader);
      if (!isSessionLive(epoch, currentEditor)) return true;
      if (img != null) {
        unawaited(onPastedImage(img.$1, img.$2));
        return true;
      }
      // Windows 剪贴板历史（Win+V）OLE 对象未暴露标准格式时的原生 CF_DIB 兜底。
      final native = readClipboardImageNative();
      if (native != null) {
        unawaited(onPastedImage(native, 'png'));
        return true;
      }
    }
    return false;
  }

  Future<bool> _importFromSnapshot(
    ComposerClipboardSnapshot snapshot,
    EditorState currentEditor,
    InsertionBookmark bookmark,
  ) async {
    final targetSel = bookmark.selection;
    if (targetSel != null &&
        !targetSel.isCollapsed &&
        targetSel.isSingleBlock &&
        snapshot.plainText != null) {
      if (tryRichPasteUrlOverSelection(
        currentEditor,
        snapshot.plainText!,
        selection: targetSel,
      )) {
        return true;
      }
    }
    if (snapshot.hasHtmlText) {
      return _importHtml(snapshot.htmlText, currentEditor, bookmark);
    }
    if (!snapshot.hasPlainText && snapshot.image != null) {
      unawaited(onPastedImage(snapshot.image!.$1, snapshot.image!.$2));
      return true;
    }
    return false;
  }

  Future<bool> _importHtml(
    String? html,
    EditorState currentEditor,
    InsertionBookmark bookmark,
  ) async {
    if (!bookmark.valid) return true;
    final source = html == null ? null : parseClipboardHtml(html);
    if (source == null) return false;
    // 仅在转换结果中暂存分隔符。原始数据和分隔符都不进入语义文档或撤销历史。
    late final marker = const Uuid().v4();
    final images = <({String src, String alt, String ext})>[];
    final markdown = source.toMarkdown(
      markImage: (src, alt) {
        final ext = ImageDataUri.extension(src);
        if (ext == null || preparePastedImages == null) return alt;
        images.add((src: src, alt: alt, ext: ext));
        return marker;
      },
    );
    if (markdown == null) return false;
    if (images.isEmpty) {
      return insertSemanticMarkdown(markdown, bookmark.selection);
    }
    if (marker.allMatches(markdown).length != images.length) {
      final fallback = source.toMarkdown();
      return fallback != null &&
          await insertSemanticMarkdown(fallback, bookmark.selection);
    }

    final epoch = sessionEpoch();
    final activeSession = session();
    if (activeSession == null) return false;
    bool live() =>
        bookmark.valid &&
        isSessionLive(epoch, currentEditor) &&
        !isDocumentReplaced();
    final pending = <PreparedPasteImage>[];
    var enqueued = 0;
    try {
      final replacements = List.filled(images.length, '');
      final positions = <int>[];
      Stream<(Uint8List, String)> decodeImages() async* {
        for (final (index, image) in images.indexed) {
          if (!live()) return;
          final (Uint8List, String) decoded;
          try {
            decoded = await ImageToolBytes.prepareInlineImage(
              image.src,
              image.ext,
            );
          } catch (_) {
            replacements[index] = image.alt;
            continue;
          }
          if (!live()) return;
          positions.add(index);
          yield decoded;
        }
      }

      // 弹框只展示解码成功的图片。按原文位置还原，移除某一张不会移动其他图。
      final confirmed = await preparePastedImages!(decodeImages());
      for (final (index, position) in positions.indexed) {
        final prepared = confirmed[index];
        if (prepared == null) continue;
        pending.add(prepared);
        replacements[position] = marker;
      }
      if (!live()) return true;
      // 取消或损坏时让原转换器跳过空的加粗、标题和列表项，避免留下裸标记。
      var next = 0;
      final raw = pending.length == images.length
          ? markdown
          : source.toMarkdown(
              markImage: (src, alt) => ImageDataUri.extension(src) == null
                  ? alt
                  : replacements[next++],
            );
      if (raw == null) return true;
      if (pending.isEmpty) {
        return await insertSemanticMarkdown(raw, bookmark.selection);
      }
      final document = (await semanticCodec().import(raw)).document;
      if (!live()) return true;
      final placeholders = {
        for (final image in pending) image.id: SemanticNode('pending_upload'),
      };
      final fragment = document == null
          ? null
          : _replaceImageMarkers(
              document,
              marker,
              placeholders.values.toList(),
            );
      if (fragment == null) {
        // 未知结构不能安全放置上传块时，只保留清洗后的正文和图片说明。
        final fallback = source.toMarkdown();
        if (fallback != null) {
          await insertMarkdownSnippet(fallback, insertionBookmark: bookmark);
        }
        return true;
      }
      final target =
          bookmark.selection ??
          EditorSelection.collapsed(
            EditorPosition(
              blockId: currentEditor.blocks.last.id,
              offset: currentEditor.blocks.last.selectionLength,
            ),
          );
      _insertAtBookmark(currentEditor, target, () {
        activeSession.insertFragmentWithTransients(
          fragment,
          placeholders,
          selection: target,
        );
      });
      for (final image in pending) {
        image.enqueue();
        enqueued++;
      }
      return true;
    } finally {
      for (final image in pending.skip(enqueued)) {
        await image.release();
      }
    }
  }

  /// 上传任务用独立块表示。仅切开含标记的文本块，保留其祖先和两侧文字的 marks。
  static SemanticNode? _replaceImageMarkers(
    SemanticNode document,
    String marker,
    List<SemanticNode> placeholders,
  ) {
    var index = 0;
    Iterable<SemanticNode> visit(SemanticNode node) sync* {
      if (node.content.isEmpty) {
        yield node;
        return;
      }
      if (node.type != 'paragraph' && node.type != 'heading') {
        yield node.copy(content: node.content.expand(visit).toList());
        return;
      }
      final line = <SemanticNode>[];
      for (final child in node.content) {
        final text = child.text;
        if (text == null || !text.contains(marker)) {
          line.add(child);
          continue;
        }
        final pieces = text.split(marker);
        for (var i = 0; i < pieces.length; i++) {
          if (i > 0) {
            if (line.isNotEmpty) yield node.copy(content: line);
            line.clear();
            if (index < placeholders.length) yield placeholders[index];
            index++;
          }
          if (pieces[i].isNotEmpty) line.add(child.copy(text: pieces[i]));
        }
      }
      if (line.isNotEmpty) yield node.copy(content: line);
    }

    final result = visit(document).single;
    return index == placeholders.length ? result : null;
  }

  /// 插入 Markdown 片段（支持菜单插入、块补全、模板与表情包等场景）：
  /// - 整段导入失败时按顶层空行拆段逐块导入，仅对个别不支持的块降级纯文本；
  /// - 保留异步期间用户主动移动的新光标位置，未移动时自动激活新插入的表格/代码块编辑态。
  Future<({bool inserted, bool userMoved})> insertMarkdownSnippet(
    String markdown, {
    InsertionBookmark? insertionBookmark,
    EditorSelection? replaceSelection,
    bool splitBeforeInsert = false,
  }) async {
    final epoch = sessionEpoch();
    final currentEditor = editor();
    if (currentEditor == null || markdown.isEmpty) {
      return (inserted: false, userMoved: false);
    }
    if (replaceSelection == null && currentEditor.selection == null) {
      final last = currentEditor.blocks.last;
      currentEditor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: last.id, offset: last.selectionLength),
        ),
      );
    }
    final initialSelection = replaceSelection ?? currentEditor.selection;
    final bookmark =
        insertionBookmark ??
        InsertionBookmark(currentEditor, selection: initialSelection);
    // 弹窗在编辑器首次获焦前打开时，沿用上面补出的文末光标。
    bookmark.selection ??= initialSelection;
    try {
      final imported = await semanticCodec().import(markdown);
      var fragment = imported.document;
      if (fragment == null) {
        final chunks = splitTopLevelMarkdownChunks(markdown);
        if (chunks.length > 1) {
          final merged = <SemanticNode>[];
          var anyImported = false;
          for (final chunk in chunks) {
            final res = await semanticCodec().import(chunk);
            if (!isSessionLive(epoch, currentEditor) || !bookmark.valid) {
              return (inserted: false, userMoved: false);
            }
            if (res.document != null && res.document!.content.isNotEmpty) {
              anyImported = true;
              merged.addAll(res.document!.content);
            } else {
              merged.add(buildPlainTextParagraphNode(chunk));
            }
          }
          if (anyImported && merged.isNotEmpty) {
            fragment = SemanticNode('doc', content: merged);
          }
        }
      }
      if (!isSessionLive(epoch, currentEditor) || !bookmark.valid) {
        return (inserted: false, userMoved: false);
      }
      final currentSelection = currentEditor.selection;
      final moved =
          replaceSelection == null && currentSelection != bookmark.selection;
      final currentBookmark = moved ? InsertionBookmark(currentEditor) : null;
      try {
        final target = bookmark.selection;
        bookmark.dispose();
        final previousIds = currentEditor.blocks
            .map((block) => block.id)
            .toSet();
        final activeSession = session();
        currentEditor.runAtomicEdit(() {
          currentEditor.updateSelection(target);
          if (splitBeforeInsert) {
            if (target != null && !target.isCollapsed) {
              currentEditor.deleteSelection();
            }
            currentEditor.splitBlock();
          }
          if (fragment != null && activeSession != null) {
            activeSession.insertFragmentAtSelection(fragment);
          } else {
            currentEditor.pastePlainText(markdown);
          }
        });
        if (currentBookmark != null && currentBookmark.valid) {
          currentEditor.updateSelection(currentBookmark.selection);
        } else if (!moved) {
          final insertedList = currentEditor.blocks
              .where((block) => !previousIds.contains(block.id))
              .toList();
          final editableIsland = insertedList.whereType<IslandBlock>().where((
            block,
          ) {
            final node = block.node;
            // 图表已在插入窗口确认，落入正文后直接展示预览。
            if (node is CodeBlockNode) return !node.isDiagram;
            return node is TableNode || isPreviewSourceIslandNode(node);
          }).firstOrNull;
          if (editableIsland != null) {
            currentEditor.requestIslandEdit(editableIsland.id);
          } else if (fragment != null &&
              fragment.content.length == 1 &&
              insertedList.length >= 2) {
            // 单容器块模板（折叠详情/剧透/引用/Callout 等）插入后，若光标落在
            // 末尾自动追加的外层逃生空段（容器层深浅于前一块子容器正文），则将光标
            // 移入新子容器内末段正文以便直接续写（兼容顶层与嵌套引用内插子容器）。
            final lastInserted = insertedList.last;
            final currentSel = currentEditor.selection;
            final lastDepth = lastInserted.containers.length;
            final containerText = insertedList
                .sublist(0, insertedList.length - 1)
                .whereType<TextBlock>()
                .where((block) => block.containers.length > lastDepth)
                .lastOrNull;
            final landedOnTrailingEscape =
                lastInserted is TextBlock &&
                lastInserted.content.length == 0 &&
                containerText != null &&
                currentSel != null &&
                currentSel.isCollapsed &&
                currentSel.extent.blockId == lastInserted.id;
            if (landedOnTrailingEscape) {
              final display = currentEditor.displayBlockFor(containerText);
              currentEditor.updateSelection(
                EditorSelection.collapsed(
                  EditorPosition(
                    blockId: containerText.id,
                    offset: display.content.length,
                  ),
                ),
              );
            }
          }
        }
        return (inserted: true, userMoved: moved);
      } finally {
        currentBookmark?.dispose();
      }
    } finally {
      bookmark.dispose();
    }
  }
}
