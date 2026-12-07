import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show LazyVideoNode, LinkRun, OneboxNode, QuoteCardNode;
import 'package:fluxdo_render/semantic_editor.dart';

import '../../../services/discourse/discourse_service.dart'
    show isValidOneboxHtml;
import '../../../services/discourse_cook_service.dart';

/// 编辑器链接预览展开形态。
enum ComposerOneboxKind {
  /// 块级卡片预览（独占顶层段落的裸链接）。
  full,

  /// 行内标题预览（行内或容器/列表中的非顶级域名链接）。
  inline,
}

/// 手动点击「加载预览」的执行结果。
enum OneboxLoadResult {
  loaded,
  limitReached,
  failed,
  cancelled,
}

typedef FetchOneboxHtmlFn = Future<String?> Function(
  String url, {
  bool refresh,
  int? categoryId,
  int? topicId,
});

typedef FetchInlineOneboxTitlesFn =
    Future<Map<String, ({String title, String? cssClass})>> Function(
      List<String> urls, {
      int? categoryId,
      int? topicId,
    });

final RegExp _oneboxSchemeRe = RegExp(r'^https?://', caseSensitive: false);
final RegExp _topLevelSplitRe = RegExp(
  r'https?://[^/]+[/?]',
  caseSensitive: false,
);
final RegExp _unsafeHrefControlRe = RegExp(r'[\x00-\x20]');

bool _isWhitespaceCodeUnit(int cu) =>
    cu == 0x20 ||
    cu == 0x09 ||
    cu == 0x0A ||
    cu == 0x0B ||
    cu == 0x0C ||
    cu == 0x0D ||
    cu == 0x00A0 ||
    cu == 0x1680 ||
    (cu >= 0x2000 && cu <= 0x200A) ||
    cu == 0x202F ||
    cu == 0x205F ||
    cu == 0x3000;

bool _isAllWhitespace(String s) {
  for (var i = 0; i < s.length; i++) {
    if (!_isWhitespaceCodeUnit(s.codeUnitAt(i))) return false;
  }
  return true;
}

bool _containsWhitespace(String s) {
  for (var i = 0; i < s.length; i++) {
    if (_isWhitespaceCodeUnit(s.codeUnitAt(i))) return true;
  }
  return false;
}

/// 校验 URL 是否满足可展开 Onebox 的安全 `http(s)://` 协议与合法主机名。
bool isOneboxableHref(String href) {
  final trimmed = href.trim();
  if (trimmed.isEmpty ||
      _unsafeHrefControlRe.hasMatch(trimmed) ||
      !_oneboxSchemeRe.hasMatch(trimmed)) {
    return false;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.host.isEmpty) return false;
  final host = uri.host.toLowerCase();
  return host.contains('.') || host == 'localhost';
}

/// 判断 URL 是否为纯顶级域名（无有效路径或查询串，如 `https://google.com` 或
/// `https://google.com/`）。
///
/// 对齐 Discourse `discourse-markdown-it/src/features/onebox.js:11-15`：
/// 顶级域名仅允许独占行展开为块级卡片，不允许行内展开为 `onebox_inline`。
bool isTopLevelOneboxUrl(String url) {
  final trimmed = url.trim();
  if (!isOneboxableHref(trimmed)) return true;
  final m = _topLevelSplitRe.firstMatch(trimmed);
  if (m == null) return true;
  return trimmed.substring(m.end).isEmpty;
}

bool _selectionInSameBlock(EditorState editor, String blockId) {
  final sel = editor.selection;
  if (sel == null) return false;
  return sel.base.blockId == blockId && sel.extent.blockId == blockId;
}

/// 判断位于 [blockId] `[start, end)` 的链接在当前文档上下文中的预览形态。
///
/// 对齐 Discourse `onebox.js:26-40` 与 `247-256`：
/// - 必须位于顶层无容器普通段落、且在该软行独占（行首无任何前导字符——包括用于
///   抑制展开的前导空格；行尾无非空白字符或原子）才判定为 [ComposerOneboxKind.full]；
/// - 当 [holdTrailingWhitespaceInline] 为 true 且链接尾部仅有空白字符、同时光标仍
///   停留在该段落时，暂留 [ComposerOneboxKind.inline]，待光标离开该块再自动升级。
ComposerOneboxKind? oneboxKindAtLink(
  EditorState editor, {
  required String blockId,
  required int start,
  required int end,
  bool holdTrailingWhitespaceInline = false,
}) {
  final block = editor.textBlockById(blockId);
  if (block == null) return null;
  final text = block.content.text;
  if (start < 0 || end <= start || end > text.length) return null;

  final lineStart = start == 0 ? 0 : text.lastIndexOf('\n', start - 1) + 1;
  final nlAfter = text.indexOf('\n', end);
  final lineEnd = nlAfter < 0 ? text.length : nlAfter;

  final atLineStart = start == lineStart;
  final suffix = text.substring(end, lineEnd);
  final suffixHasAtom = block.content.atoms.keys.any(
    (k) => k >= end && k < lineEnd,
  );
  final hasTrailingWhitespaceOnly =
      suffix.isNotEmpty && !suffixHasAtom && _isAllWhitespace(suffix);
  final afterAlone = suffix.isEmpty || hasTrailingWhitespaceOnly;

  final isFullCandidate =
      block.isParagraph &&
      block.containers.isEmpty &&
      atLineStart &&
      afterAlone;

  if (!isFullCandidate) return ComposerOneboxKind.inline;
  if (holdTrailingWhitespaceInline &&
      hasTrailingWhitespaceOnly &&
      _selectionInSameBlock(editor, blockId)) {
    return ComposerOneboxKind.inline;
  }
  return ComposerOneboxKind.full;
}

bool _canShowLinkPreviewImpl(
  EditorState editor, {
  required String blockId,
  required int start,
  required int end,
  required String href,
  required bool isAutoOrAngleLink,
}) {
  if (!isAutoOrAngleLink) return false;
  if (!isOneboxableHref(href)) return false;
  final kind = oneboxKindAtLink(
    editor,
    blockId: blockId,
    start: start,
    end: end,
    holdTrailingWhitespaceInline: false,
  );
  if (kind == null) return false;
  if (kind == ComposerOneboxKind.inline && isTopLevelOneboxUrl(href)) {
    return false;
  }
  return true;
}

/// 链接悬浮工具栏是否应显示「加载预览」按钮。
///
/// 对齐 Discourse `link-toolbar.js:290-310`：
/// 1. 仅对自动链接（`linkify`）或尖括号自动链（`<url>`）显示，显式 `[文字](url)` 隐藏；
/// 2. 必须是合法 `http://` / `https://` URL；
/// 3. 顶级域名处于行内位置时隐藏（仅独行允许块级展开）。
bool canShowLinkPreview(
  EditorState editor, {
  required String blockId,
  required int start,
  required int end,
  required String href,
  required bool isAutoOrAngleLink,
}) => _canShowLinkPreviewImpl(
  editor,
  blockId: blockId,
  start: start,
  end: end,
  href: href,
  isAutoOrAngleLink: isAutoOrAngleLink,
);

/// 判断 `[start, end)` 链接是否处于当前选区之外（不同块，或同块内与选区至少间隔一个空白字符）。
///
/// 对齐 Discourse `onebox.js:746-769`。
@visibleForTesting
bool isLinkOutsideSelection(
  EditorState editor, {
  required String blockId,
  required int start,
  required int end,
}) {
  final norm = editor.normalizedSelection();
  if (norm == null) return true;
  final (from, to) = norm;
  final blockIdx = editor.indexOfBlock(blockId);
  if (blockIdx < 0) return false;
  final fromIdx = editor.indexOfBlock(from.blockId);
  final toIdx = editor.indexOfBlock(to.blockId);
  if (fromIdx < 0 || toIdx < 0) return true;

  // 光标/选区完全不在目标块内
  if (blockIdx < fromIdx || blockIdx > toIdx) return true;
  // 跨块选区穿过本块（起点在更前块或终点在更后块）
  if (fromIdx < blockIdx && toIdx > blockIdx) return false;

  final block = editor.textBlockById(blockId);
  if (block == null) return false;
  final selStart = fromIdx == blockIdx ? from.offset : 0;
  final selEnd = toIdx == blockIdx ? to.offset : block.content.length;

  // 重叠或紧贴链接端点：用户仍在编辑该链接
  if (selStart <= end && selEnd >= start) return false;

  final gapStart = selEnd < start ? selEnd : end;
  final gapEnd = selEnd < start ? start : selStart;
  if (gapStart < 0 || gapEnd > block.content.length || gapStart >= gapEnd) {
    return false;
  }
  return _containsWhitespace(block.content.text.substring(gapStart, gapEnd));
}

enum _OneboxSlotType { fullCard, inlineCard, linkify }

class _OneboxSlot {
  const _OneboxSlot({
    required this.blockId,
    required this.blockIndex,
    required this.start,
    required this.end,
    required this.url,
    required this.type,
  });

  final String blockId;
  final int blockIndex;
  final int start;
  final int end;
  final String url;
  final _OneboxSlotType type;
}

class _PendingScan {
  const _PendingScan({
    required this.session,
    required this.editor,
    required this.sessionEpoch,
    required this.generation,
    required this.isSessionLive,
    required this.onAutoMutated,
  });

  final SemanticEditorSession session;
  final EditorState editor;
  final int sessionEpoch;
  final int generation;
  final bool Function() isSessionLive;
  final VoidCallback? onAutoMutated;
}

/// 富文本编辑器 Onebox 自动扫描、行内升级、配额退回与手动强拉控制器。
///
/// 100% 对齐 Discourse `onebox.js` 与 `link-toolbar.js`：
/// - 自动展开、行内变独行升级、超限退回均通过 `recordHistory: false` 且在变更前
///   回调 `onAutoMutated`，绝不污染用户撤销栈或把草稿标脏；
/// - 手动点击「加载预览」经 [forceLoadPreview] 校验上限、清失败缓存并传 `refresh: true`
///   强拉，成功走 `recordHistory: true` 可撤销且文末自动补空段；
/// - 全部异步回写均校验 `isSessionLive` 与会话代次并按最新文档重定位链接区间。
class ComposerOneboxController {
  ComposerOneboxController({
    this.maxOneboxesPerPost = 20,
    this.categoryId,
    this.topicId,
    FetchOneboxHtmlFn? fetchOneboxHtml,
    FetchInlineOneboxTitlesFn? fetchInlineOneboxTitles,
    this.debounceDuration = const Duration(milliseconds: 120),
  }) : _fetchOneboxHtml =
           fetchOneboxHtml ?? DiscourseCookService().fetchOneboxHtml,
       _fetchInlineOneboxTitles =
           fetchInlineOneboxTitles ??
           DiscourseCookService().fetchInlineOneboxTitles;

  int maxOneboxesPerPost;
  int? categoryId;
  int? topicId;
  final Duration debounceDuration;

  final FetchOneboxHtmlFn _fetchOneboxHtml;
  final FetchInlineOneboxTitlesFn _fetchInlineOneboxTitles;

  final Set<String> _failedFullUrls = <String>{};
  final Set<String> _failedInlineUrls = <String>{};
  final Set<String> _pendingFullUrls = <String>{};
  final Set<String> _pendingInlineUrls = <String>{};

  Timer? _scanTimer;
  int _sessionGeneration = 0;
  int? _lastSessionEpoch;
  bool _disposed = false;

  void _syncSessionEpoch(int sessionEpoch) {
    if (_lastSessionEpoch != null && _lastSessionEpoch != sessionEpoch) {
      resetForSession();
    }
    _lastSessionEpoch = sessionEpoch;
  }

  @visibleForTesting
  Set<String> get failedFullUrls => Set.unmodifiable(_failedFullUrls);

  @visibleForTesting
  Set<String> get failedInlineUrls => Set.unmodifiable(_failedInlineUrls);

  @visibleForTesting
  Set<String> get pendingFullUrls => Set.unmodifiable(_pendingFullUrls);

  @visibleForTesting
  Set<String> get pendingInlineUrls => Set.unmodifiable(_pendingInlineUrls);

  /// 便捷转发至顶层 [canShowLinkPreview]，供宿主直接通过控制器实例判定。
  bool canShowLinkPreview(
    EditorState editor, {
    required String blockId,
    required int start,
    required int end,
    required String href,
    required bool isAutoOrAngleLink,
  }) => _canShowLinkPreviewImpl(
    editor,
    blockId: blockId,
    start: start,
    end: end,
    href: href,
    isAutoOrAngleLink: isAutoOrAngleLink,
  );

  /// 调度一次 Onebox 扫描（超限退回 + 行内变独行升级 + 自动异步展开）。
  void scheduleScan({
    required SemanticEditorSession session,
    required EditorState editor,
    required int sessionEpoch,
    required bool Function() isSessionLive,
    VoidCallback? onAutoMutated,
  }) {
    if (_disposed) return;
    _syncSessionEpoch(sessionEpoch);
    _scanTimer?.cancel();
    final scan = _PendingScan(
      session: session,
      editor: editor,
      sessionEpoch: sessionEpoch,
      generation: _sessionGeneration,
      isSessionLive: isSessionLive,
      onAutoMutated: onAutoMutated,
    );
    if (debounceDuration <= Duration.zero) {
      _runScan(scan);
      return;
    }
    _scanTimer = Timer(debounceDuration, () {
      _scanTimer = null;
      _runScan(scan);
    });
  }

  /// 手动点击链接工具栏「加载预览」：校验配额、清失败缓存并 `refresh: true` 强拉。
  Future<OneboxLoadResult> forceLoadPreview({
    required SemanticEditorSession session,
    required EditorState editor,
    required int sessionEpoch,
    required bool Function() isSessionLive,
    required String blockId,
    required int start,
    required int end,
    required String href,
  }) async {
    if (_disposed || !isSessionLive()) return OneboxLoadResult.cancelled;
    _syncSessionEpoch(sessionEpoch);
    final trimmedHref = href.trim();
    if (!isOneboxableHref(trimmedHref)) return OneboxLoadResult.failed;

    final kind = oneboxKindAtLink(
      editor,
      blockId: blockId,
      start: start,
      end: end,
      holdTrailingWhitespaceInline: false,
    );
    if (kind == null) return OneboxLoadResult.failed;
    if (kind == ComposerOneboxKind.inline && isTopLevelOneboxUrl(trimmedHref)) {
      return OneboxLoadResult.failed;
    }

    // 校验文档顺序槽位配额（对齐 link-toolbar.js:319-331）
    if (_isPastOneboxLimit(editor, blockId: blockId, start: start)) {
      return OneboxLoadResult.limitReached;
    }

    final generation = _sessionGeneration;
    if (kind == ComposerOneboxKind.full) {
      _failedFullUrls.remove(trimmedHref);
      _pendingFullUrls.add(trimmedHref);
      String? html;
      try {
        html = await _fetchOneboxHtml(
          trimmedHref,
          refresh: true,
          categoryId: categoryId,
          topicId: topicId,
        );
      } catch (_) {
        html = null;
      } finally {
        _pendingFullUrls.remove(trimmedHref);
      }

      if (_disposed || generation != _sessionGeneration || !isSessionLive()) {
        return OneboxLoadResult.cancelled;
      }
      if (html == null || !isValidOneboxHtml(html, url: trimmedHref)) {
        _failedFullUrls.add(trimmedHref);
        return OneboxLoadResult.failed;
      }

      final located = _locateLinkRange(
        editor,
        preferredBlockId: blockId,
        preferredStart: start,
        href: trimmedHref,
        includeAngleLinks: true,
      );
      if (located == null) return OneboxLoadResult.cancelled;
      if (_isPastOneboxLimit(
        editor,
        blockId: located.blockId,
        start: located.start,
      )) {
        return OneboxLoadResult.limitReached;
      }

      final (foldedStart, foldedEnd) = _toFoldedRange(
        editor,
        located.blockId,
        located.start,
        located.end,
      );
      final ok = session.promoteLinkToOnebox(
        blockId: located.blockId,
        start: foldedStart,
        end: foldedEnd,
        url: trimmedHref,
        html: html,
        appendTrailingParagraph: true,
        recordHistory: true,
      );
      return ok ? OneboxLoadResult.loaded : OneboxLoadResult.failed;
    } else {
      _failedInlineUrls.remove(trimmedHref);
      _pendingInlineUrls.add(trimmedHref);
      Map<String, ({String title, String? cssClass})> titles;
      try {
        titles = await _fetchInlineOneboxTitles(
          [trimmedHref],
          categoryId: categoryId,
          topicId: topicId,
        );
      } catch (_) {
        titles = const {};
      } finally {
        _pendingInlineUrls.remove(trimmedHref);
      }

      if (_disposed || generation != _sessionGeneration || !isSessionLive()) {
        return OneboxLoadResult.cancelled;
      }
      final info = titles[trimmedHref];
      if (info == null || info.title.isEmpty) {
        _failedInlineUrls.add(trimmedHref);
        return OneboxLoadResult.failed;
      }

      final located = _locateLinkRange(
        editor,
        preferredBlockId: blockId,
        preferredStart: start,
        href: trimmedHref,
        includeAngleLinks: true,
      );
      if (located == null) return OneboxLoadResult.cancelled;
      if (_isPastOneboxLimit(
        editor,
        blockId: located.blockId,
        start: located.start,
      )) {
        return OneboxLoadResult.limitReached;
      }

      final (foldedStart, foldedEnd) = _toFoldedRange(
        editor,
        located.blockId,
        located.start,
        located.end,
      );
      final ok = session.promoteLinkToInlineOnebox(
        blockId: located.blockId,
        start: foldedStart,
        end: foldedEnd,
        url: trimmedHref,
        title: info.title,
        cssClass: info.cssClass,
        recordHistory: true,
      );
      return ok ? OneboxLoadResult.loaded : OneboxLoadResult.failed;
    }
  }

  /// 会话重建/切换时重置所有挂起定时器与失败/进行中集合。
  void resetForSession() {
    _scanTimer?.cancel();
    _scanTimer = null;
    _sessionGeneration++;
    _failedFullUrls.clear();
    _failedInlineUrls.clear();
    _pendingFullUrls.clear();
    _pendingInlineUrls.clear();
  }

  /// 释放控制器资源。
  void dispose() {
    _disposed = true;
    resetForSession();
  }

  bool _isScanActive(_PendingScan scan) =>
      !_disposed &&
      scan.generation == _sessionGeneration &&
      scan.isSessionLive();

  void _runScan(_PendingScan scan) {
    if (!_isScanActive(scan)) return;

    // 1. 配额检查：按文档顺序（cookedOrder）将超出上限的已展开卡片自动退回裸链。
    _enforceOneboxLimit(scan);
    if (!_isScanActive(scan)) return;

    // 2. 行内预览变为独行且光标离开该块时，退回 linkify 以触发升级为块级卡片。
    _demoteStandaloneInlineOneboxesForUpgrade(scan);
    if (!_isScanActive(scan)) return;

    // 3. 收集未超限、处于选区外的 linkify 裸链并发起异步拉取。
    final slots = _collectOneboxSlots(scan.editor);
    final limit = maxOneboxesPerPost < 0 ? 0 : maxOneboxesPerPost;
    final eligibleCount = slots.length < limit ? slots.length : limit;

    final fullUrlsToFetch = <String>[];
    final inlineUrlsToFetch = <String>[];
    final fullSeen = <String>{};
    final inlineSeen = <String>{};

    for (var i = 0; i < eligibleCount; i++) {
      final slot = slots[i];
      if (slot.type != _OneboxSlotType.linkify) continue;
      if (!isLinkOutsideSelection(
        scan.editor,
        blockId: slot.blockId,
        start: slot.start,
        end: slot.end,
      )) {
        continue;
      }
      final kind = oneboxKindAtLink(
        scan.editor,
        blockId: slot.blockId,
        start: slot.start,
        end: slot.end,
        holdTrailingWhitespaceInline: true,
      );
      if (kind == null) continue;
      if (kind == ComposerOneboxKind.inline && isTopLevelOneboxUrl(slot.url)) {
        continue;
      }
      if (kind == ComposerOneboxKind.full) {
        if (!_failedFullUrls.contains(slot.url) &&
            !_pendingFullUrls.contains(slot.url) &&
            fullSeen.add(slot.url)) {
          fullUrlsToFetch.add(slot.url);
        }
      } else {
        if (!_failedInlineUrls.contains(slot.url) &&
            !_pendingInlineUrls.contains(slot.url) &&
            inlineSeen.add(slot.url)) {
          inlineUrlsToFetch.add(slot.url);
        }
      }
    }

    if (fullUrlsToFetch.isNotEmpty) {
      unawaited(_fetchAndApplyFullUrls(scan, fullUrlsToFetch));
    }
    if (inlineUrlsToFetch.isNotEmpty) {
      unawaited(_fetchAndApplyInlineUrls(scan, inlineUrlsToFetch));
    }
  }

  void _enforceOneboxLimit(_PendingScan scan) {
    final limit = maxOneboxesPerPost < 0 ? 0 : maxOneboxesPerPost;
    final slots = _collectOneboxSlots(scan.editor);
    if (slots.length <= limit) return;

    final overflow = slots
        .sublist(limit)
        .where(
          (s) =>
              s.type == _OneboxSlotType.fullCard ||
              s.type == _OneboxSlotType.inlineCard,
        )
        .toList();
    if (overflow.isEmpty) return;

    // 倒序处理，避免前部退回改变后部块/偏移坐标。
    for (var i = overflow.length - 1; i >= 0; i--) {
      if (!_isScanActive(scan)) return;
      final slot = overflow[i];
      if (slot.url.isEmpty) continue;
      scan.onAutoMutated?.call();
      if (slot.type == _OneboxSlotType.fullCard) {
        scan.session.demoteOneboxToLink(
          slot.blockId,
          url: slot.url,
          autolink: false,
          recordHistory: false,
        );
      } else {
        final foldedAtom = scan.editor
            .toFoldedPosition(
              EditorPosition(blockId: slot.blockId, offset: slot.start),
            )
            .offset;
        scan.session.demoteInlineOneboxToLink(
          blockId: slot.blockId,
          atomOffset: foldedAtom,
          url: slot.url,
          autolink: false,
          recordHistory: false,
        );
      }
    }
  }

  void _demoteStandaloneInlineOneboxesForUpgrade(_PendingScan scan) {
    final limit = maxOneboxesPerPost < 0 ? 0 : maxOneboxesPerPost;
    final slots = _collectOneboxSlots(scan.editor);
    final eligibleCount = slots.length < limit ? slots.length : limit;

    final toUpgrade = <_OneboxSlot>[];
    for (var i = 0; i < eligibleCount; i++) {
      final slot = slots[i];
      if (slot.type != _OneboxSlotType.inlineCard) continue;
      if (_failedFullUrls.contains(slot.url) ||
          _pendingFullUrls.contains(slot.url)) {
        continue;
      }
      if (_selectionInSameBlock(scan.editor, slot.blockId)) continue;
      final kind = oneboxKindAtLink(
        scan.editor,
        blockId: slot.blockId,
        start: slot.start,
        end: slot.end,
        holdTrailingWhitespaceInline: false,
      );
      if (kind == ComposerOneboxKind.full) {
        toUpgrade.add(slot);
      }
    }

    for (var i = toUpgrade.length - 1; i >= 0; i--) {
      if (!_isScanActive(scan)) return;
      final slot = toUpgrade[i];
      final foldedAtom = scan.editor
          .toFoldedPosition(
            EditorPosition(blockId: slot.blockId, offset: slot.start),
          )
          .offset;
      scan.onAutoMutated?.call();
      scan.session.demoteInlineOneboxToLink(
        blockId: slot.blockId,
        atomOffset: foldedAtom,
        url: slot.url,
        autolink: false,
        recordHistory: false,
      );
    }
  }

  Future<void> _fetchAndApplyFullUrls(
    _PendingScan scan,
    List<String> urls,
  ) async {
    for (final url in urls) {
      _pendingFullUrls.add(url);
    }
    try {
      for (final url in urls) {
        if (!_isScanActive(scan)) return;
        String? html;
        try {
          html = await _fetchOneboxHtml(
            url,
            refresh: false,
            categoryId: categoryId,
            topicId: topicId,
          );
        } catch (_) {
          html = null;
        } finally {
          _pendingFullUrls.remove(url);
        }
        if (!_isScanActive(scan)) return;
        if (html == null || !isValidOneboxHtml(html, url: url)) {
          _failedFullUrls.add(url);
          continue;
        }
        _applyLoadedFullOnebox(scan, url, html);
      }
    } finally {
      for (final url in urls) {
        _pendingFullUrls.remove(url);
      }
    }
  }

  _OneboxSlot? _findLastEligibleFullLink(EditorState editor, String url) {
    final limit = maxOneboxesPerPost < 0 ? 0 : maxOneboxesPerPost;
    final slots = _collectOneboxSlots(editor);
    final eligibleCount = slots.length < limit ? slots.length : limit;

    for (var i = eligibleCount - 1; i >= 0; i--) {
      final slot = slots[i];
      if (slot.type != _OneboxSlotType.linkify || slot.url != url) continue;
      if (!isLinkOutsideSelection(
        editor,
        blockId: slot.blockId,
        start: slot.start,
        end: slot.end,
      )) {
        continue;
      }
      final kind = oneboxKindAtLink(
        editor,
        blockId: slot.blockId,
        start: slot.start,
        end: slot.end,
        holdTrailingWhitespaceInline: true,
      );
      if (kind == ComposerOneboxKind.full) {
        return slot;
      }
    }
    return null;
  }

  void _applyLoadedFullOnebox(_PendingScan scan, String url, String html) {
    // 每次替换后从最新文档重查最后一个同 URL 独行链接，避免软行拆块改变块 id 后持旧坐标。
    for (var step = 0; step < 50; step++) {
      if (!_isScanActive(scan)) return;
      final target = _findLastEligibleFullLink(scan.editor, url);
      if (target == null) return;
      final (foldedStart, foldedEnd) = _toFoldedRange(
        scan.editor,
        target.blockId,
        target.start,
        target.end,
      );
      scan.onAutoMutated?.call();
      final ok = scan.session.promoteLinkToOnebox(
        blockId: target.blockId,
        start: foldedStart,
        end: foldedEnd,
        url: url,
        html: html,
        appendTrailingParagraph: true,
        recordHistory: false,
      );
      if (!ok) return;
    }
  }

  Future<void> _fetchAndApplyInlineUrls(
    _PendingScan scan,
    List<String> urls,
  ) async {
    for (final url in urls) {
      _pendingInlineUrls.add(url);
    }
    Map<String, ({String title, String? cssClass})> titles;
    try {
      titles = await _fetchInlineOneboxTitles(
        urls,
        categoryId: categoryId,
        topicId: topicId,
      );
    } catch (_) {
      titles = const {};
    } finally {
      for (final url in urls) {
        _pendingInlineUrls.remove(url);
      }
    }
    if (!_isScanActive(scan)) return;

    for (final url in urls) {
      final info = titles[url];
      if (info == null || info.title.isEmpty) {
        _failedInlineUrls.add(url);
      }
    }

    final limit = maxOneboxesPerPost < 0 ? 0 : maxOneboxesPerPost;
    final slots = _collectOneboxSlots(scan.editor);
    final eligibleCount = slots.length < limit ? slots.length : limit;

    final targets = <_OneboxSlot>[];
    for (var i = 0; i < eligibleCount; i++) {
      final slot = slots[i];
      if (slot.type != _OneboxSlotType.linkify) continue;
      final info = titles[slot.url];
      if (info == null || info.title.isEmpty) continue;
      if (isTopLevelOneboxUrl(slot.url)) continue;
      if (!isLinkOutsideSelection(
        scan.editor,
        blockId: slot.blockId,
        start: slot.start,
        end: slot.end,
      )) {
        continue;
      }
      final kind = oneboxKindAtLink(
        scan.editor,
        blockId: slot.blockId,
        start: slot.start,
        end: slot.end,
        holdTrailingWhitespaceInline: true,
      );
      if (kind == ComposerOneboxKind.inline) {
        targets.add(slot);
      }
    }

    for (var i = targets.length - 1; i >= 0; i--) {
      if (!_isScanActive(scan)) return;
      final t = targets[i];
      final info = titles[t.url]!;
      final (foldedStart, foldedEnd) = _toFoldedRange(
        scan.editor,
        t.blockId,
        t.start,
        t.end,
      );
      scan.onAutoMutated?.call();
      scan.session.promoteLinkToInlineOnebox(
        blockId: t.blockId,
        start: foldedStart,
        end: foldedEnd,
        url: t.url,
        title: info.title,
        cssClass: info.cssClass,
        recordHistory: false,
      );
    }
  }

  /// 按文档顺序（cookedOrder）收集所有占据 Onebox 配额槽位的节点与链接。
  List<_OneboxSlot> _collectOneboxSlots(EditorState editor) {
    final slots = <_OneboxSlot>[];
    for (var bi = 0; bi < editor.blocks.length; bi++) {
      final block = editor.blocks[bi];
      if (block is IslandBlock) {
        final node = block.node;
        final String? cardUrl = switch (node) {
          OneboxNode() => node.url ?? '',
          LazyVideoNode() => node.url,
          QuoteCardNode(:final oneboxUrl)
              when oneboxUrl != null && oneboxUrl.isNotEmpty =>
            oneboxUrl,
          _ => null,
        };
        if (cardUrl != null) {
          slots.add(
            _OneboxSlot(
              blockId: block.id,
              blockIndex: bi,
              start: 0,
              end: 1,
              url: cardUrl,
              type: _OneboxSlotType.fullCard,
            ),
          );
        }
        continue;
      }
      block as TextBlock;
      final inBlock = <_OneboxSlot>[];
      for (final entry in block.content.atoms.entries) {
        final atom = entry.value;
        if (atom is LinkRun && atom.isOneboxLink) {
          inBlock.add(
            _OneboxSlot(
              blockId: block.id,
              blockIndex: bi,
              start: entry.key,
              end: entry.key + 1,
              url: atom.href,
              type: _OneboxSlotType.inlineCard,
            ),
          );
        }
      }
      for (final m in block.content.marks) {
        if (m.kind != MarkKind.link || m.isAutoLink != true) continue;
        final href = m.attr;
        if (href == null || !isOneboxableHref(href)) continue;
        final kind = oneboxKindAtLink(
          editor,
          blockId: block.id,
          start: m.start,
          end: m.end,
          holdTrailingWhitespaceInline: false,
        );
        if (kind == null) continue;
        if (kind == ComposerOneboxKind.full || !isTopLevelOneboxUrl(href)) {
          inBlock.add(
            _OneboxSlot(
              blockId: block.id,
              blockIndex: bi,
              start: m.start,
              end: m.end,
              url: href,
              type: _OneboxSlotType.linkify,
            ),
          );
        }
      }
      inBlock.sort((a, b) => a.start.compareTo(b.start));
      slots.addAll(inBlock);
    }
    return slots;
  }

  /// 检查 `[blockId] @ [start]` 是否超出每帖 Onebox 配额上限（对齐 `isPastOneboxLimit`）。
  bool _isPastOneboxLimit(
    EditorState editor, {
    required String blockId,
    required int start,
  }) {
    if (maxOneboxesPerPost <= 0) return true;
    final targetBlockIdx = editor.indexOfBlock(blockId);
    if (targetBlockIdx < 0) return false;
    final slots = _collectOneboxSlots(editor);
    var beforeCount = 0;
    for (final s in slots) {
      if (s.blockIndex < targetBlockIdx ||
          (s.blockIndex == targetBlockIdx && s.start < start)) {
        beforeCount++;
      }
    }
    return beforeCount >= maxOneboxesPerPost;
  }

  ({String blockId, int start, int end})? _locateLinkRange(
    EditorState editor, {
    required String preferredBlockId,
    required int preferredStart,
    required String href,
    required bool includeAngleLinks,
  }) {
    ({String blockId, int start, int end})? searchInBlock(TextBlock block) {
      // 优先精确匹配原起点，其次同块内最近匹配
      ({String blockId, int start, int end})? best;
      int? bestDist;
      void consider(int s, int e) {
        final dist = (s - preferredStart).abs();
        if (best == null || dist < bestDist!) {
          best = (blockId: block.id, start: s, end: e);
          bestDist = dist;
        }
      }

      for (final m in block.content.marks) {
        if (m.kind == MarkKind.link && m.attr == href) {
          consider(m.start, m.end);
        }
      }
      if (includeAngleLinks) {
        for (final entry in block.content.atoms.entries) {
          final atom = entry.value;
          if (atom is LinkRun && atom.editorAngleLink && atom.href == href) {
            consider(entry.key, entry.key + 1);
          }
        }
      }
      return best;
    }

    final preferred = editor.textBlockById(preferredBlockId);
    if (preferred != null) {
      final hit = searchInBlock(preferred);
      if (hit != null) return hit;
    }
    return null;
  }

  (int, int) _toFoldedRange(
    EditorState editor,
    String blockId,
    int start,
    int end,
  ) {
    final s = editor
        .toFoldedPosition(EditorPosition(blockId: blockId, offset: start))
        .offset;
    final e = editor
        .toFoldedPosition(EditorPosition(blockId: blockId, offset: end))
        .offset;
    return (s, e);
  }
}
