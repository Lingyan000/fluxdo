/// 富文本编辑器自动补全与斜杠命令统一协调器。
///
/// 职责：
/// 1. 统一托管 `@mention`、`:emoji`、`/` 斜杠命令（含全角 `／` 与行首 `、`）
///    及 `#hashtag`（委托 [ComposerHashtagController]）的触发更新、锚点重定位、
///    硬件按键仲裁（`↑`/`↓`/`Enter`/`Tab`/`Esc`）与移动端软键盘回车确认；
/// 2. 提供浮层生命周期槽位 [ComposerOverlaySlot]、浮层面板容器 [ComposerFloatingPanel]
///    及纯函数布局算法 [computeComposerOverlayLayout]。
library;

import 'dart:async';
import 'dart:math' show max, min;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart'
    show UiEmphasisContext, UiShapesContext;
import 'package:flutter/services.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show MentionRun;
import 'package:fluxdo_render/semantic_editor.dart';
import 'package:material_ui/material_ui.dart';

import '../../../constants.dart';
import '../../../l10n/s.dart';
import '../../../models/mention_user.dart';
import '../../../services/discourse_cache_manager.dart';
import '../../../services/emoji_alias_service.dart';
import '../../../services/emoji_handler.dart';
import '../../common/smart_avatar.dart';
import '../../common/scroll_image_loader.dart';
import '../../mention/mention_autocomplete.dart';
import '../../mention/mention_candidate_list.dart';
import '../ai_content_block.dart';
import '../composer_block_picker.dart';
import 'composer_hashtag_autocomplete.dart';

/// 斜杠命令触发匹配结果。
class SlashTriggerMatch {
  const SlashTriggerMatch({
    required this.triggerStart,
    required this.lineStart,
    required this.prefix,
    required this.query,
    required this.triggerChar,
  });

  /// 触发符（`/`、`／` 或 `、`）在当前块文本中的起始偏移。
  final int triggerStart;

  /// 当前软行在块文本中的起始偏移。
  final int lineStart;

  /// 完整触发片段（含触发符与查询词，例如 `/code`、`／标题`、`、h1`）。
  final String prefix;

  /// 不含触发符的查询词。
  final String query;

  /// 触发字符本身（`/`、`／` 或 `、`）。
  final String triggerChar;
}

final RegExp _slashWhitespaceRe = RegExp(r'[\s\u3000]');

/// 匹配当前文本块光标前的斜杠命令触发片段。
///
/// 规则：
/// - 半角 `/` 与中文全角 `／`：可在行首或任意空白字符（空格、制表符、全角空格等）后触发；
/// - 中文顿号 `、`：仅在严格行首触发，避免句中列举（如「苹果、香蕉」）误触发；
/// - 处于 IME 组合输入（[hasComposing]）或行内代码（[inInlineCode]）内时绝不触发。
SlashTriggerMatch? matchSlashTrigger(
  String blockText,
  int caretOffset, {
  bool hasComposing = false,
  bool inInlineCode = false,
}) {
  if (hasComposing || inInlineCode) return null;
  final caret = caretOffset.clamp(0, blockText.length);
  final lineStart = caret == 0 ? 0 : blockText.lastIndexOf('\n', caret - 1) + 1;
  final lineBeforeCaret = blockText.substring(lineStart, caret);
  if (lineBeforeCaret.isEmpty) return null;

  // 严格行首中文顿号 `、`：仅当整段查询不含其他触发符、顿号或原子占位符时命中。
  if (lineBeforeCaret.startsWith('、')) {
    final query = lineBeforeCaret.substring(1);
    if (!query.contains('/') &&
        !query.contains('／') &&
        !query.contains('、') &&
        !query.contains('\uFFFC')) {
      return SlashTriggerMatch(
        triggerStart: lineStart,
        lineStart: lineStart,
        prefix: lineBeforeCaret,
        query: query,
        triggerChar: '、',
      );
    }
  }

  // 半角 `/` 或全角 `／`：从光标向前找最后一个触发符，要求其位于行首或紧跟空白之后。
  for (var i = lineBeforeCaret.length - 1; i >= 0; i--) {
    final ch = lineBeforeCaret[i];
    if (ch == '\uFFFC') return null;
    if (ch == '/' || ch == '／') {
      if (i > 0 && !_slashWhitespaceRe.hasMatch(lineBeforeCaret[i - 1])) {
        return null;
      }
      final query = lineBeforeCaret.substring(i + 1);
      // 行中触发且斜杠后紧跟空白（如「A / B」分隔写法）时直接忽略，防误触。
      if (i > 0 && query.isNotEmpty && _slashWhitespaceRe.hasMatch(query[0])) {
        return null;
      }
      return SlashTriggerMatch(
        triggerStart: lineStart + i,
        lineStart: lineStart,
        prefix: lineBeforeCaret.substring(i),
        query: query,
        triggerChar: ch,
      );
    }
  }
  return null;
}

/// 补全浮层（Mention / Emoji / Hashtag）的纯函数布局结果。
typedef ComposerOverlayLayout = ({
  double left,
  double? top,
  double? bottom,
  double width,
  double maxHeight,
});

/// 计算补全浮层锚定位置与尺寸：
/// - 窄窗（如 `< 276px`）按可用宽度动态收缩，避免 `clamp` 下界大于上界抛 [ArgumentError]；
/// - 优先贴光标下方，下方空间不足时上翻并严格扣减顶部安全区与底部键盘高度，不设硬性下限硬撑。
ComposerOverlayLayout computeComposerOverlayLayout({
  required Size screenSize,
  required EdgeInsets viewPadding,
  required EdgeInsets viewInsets,
  required Rect? caretRect,
  double preferredWidth = 260.0,
  double preferredMaxHeight = 220.0,
  double horizontalMargin = 8.0,
}) {
  final maxAllowedWidth = max(0.0, screenSize.width - horizontalMargin * 2);
  final width = min(preferredWidth, maxAllowedWidth);
  final safeTop = viewPadding.top + 8.0;
  final safeBottom = max(
    safeTop,
    screenSize.height - max(viewInsets.bottom, viewPadding.bottom) - 8.0,
  );
  final maxLeft = max(
    horizontalMargin,
    screenSize.width - width - horizontalMargin,
  );
  if (caretRect == null) {
    final availHeight = max(0.0, safeBottom - safeTop);
    return (
      left: min(horizontalMargin, maxLeft),
      top: null,
      bottom: max(8.0, screenSize.height - safeBottom + 8.0),
      width: width,
      maxHeight: min(preferredMaxHeight, availHeight),
    );
  }
  final left = caretRect.left.clamp(horizontalMargin, maxLeft);
  final below = max(0.0, safeBottom - caretRect.bottom);
  final above = max(0.0, caretRect.top - safeTop);
  if (below >= preferredMaxHeight + 16.0 || below >= above) {
    return (
      left: left,
      top: caretRect.bottom + 4.0,
      bottom: null,
      width: width,
      maxHeight: max(0.0, below - 12.0).clamp(0.0, preferredMaxHeight),
    );
  }
  return (
    left: left,
    top: null,
    bottom: max(8.0, screenSize.height - caretRect.top + 4.0),
    width: width,
    maxHeight: max(0.0, above - 12.0).clamp(0.0, preferredMaxHeight),
  );
}

/// 统一托管编辑器浮层（Mention / Emoji / LinkToolbar / 桌面原位编辑条）的生命周期与 TapRegion：
/// - 所有浮层统一包裹 [TextFieldTapRegion]，与正文编辑器共享默认点击域，避免鼠标按下即失焦；
/// - 替换或隐藏时严格调用 `remove()` 与 `dispose()`，杜绝 `OverlayEntry` 泄漏。
class ComposerOverlaySlot {
  OverlayEntry? _entry;

  bool get isShowing => _entry != null;

  void show(BuildContext context, WidgetBuilder builder) {
    dismiss();
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    final entry = OverlayEntry(
      builder: (overlayContext) {
        final built = builder(overlayContext);
        if (built is Positioned) {
          return Positioned(
            key: built.key,
            left: built.left,
            top: built.top,
            right: built.right,
            bottom: built.bottom,
            width: built.width,
            height: built.height,
            child: TextFieldTapRegion(child: built.child),
          );
        }
        return TextFieldTapRegion(child: built);
      },
    );
    _entry = entry;
    overlay.insert(entry);
  }

  void markNeedsBuild() {
    _entry?.markNeedsBuild();
  }

  void dismiss() {
    final entry = _entry;
    _entry = null;
    if (entry != null) {
      entry.remove();
      entry.dispose();
    }
  }
}

/// 编辑器辅助浮层容器：圆角与边框跟随主题 token，柔和投影与表面色对齐应用弹层规范。
class ComposerFloatingPanel extends StatelessWidget {
  const ComposerFloatingPanel({
    super.key,
    required this.maxHeight,
    required this.child,
  });

  final double maxHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: ShapeDecoration(
        color: scheme.surfaceContainerLow,
        shadows: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(12),
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      // Material 祖先确保 OverlayEntry 内 InkWell/TextField 拥有有效绘制表面。
      child: Material(
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: child,
        ),
      ),
    );
  }
}

/// 斜杠命令候选元数据：将行内/块级语义内聚在命令定义本身，避免外部维护硬编码 ID 白名单。
class SlashBlockCommand {
  const SlashBlockCommand({
    required this.keywords,
    required this.label,
    required this.icon,
    required this.run,
    this.syncAction,
    this.runWithRange,
    this.isInline = false,
  });

  final List<String> keywords;
  final String label;
  final IconData icon;
  final Future<void> Function() run;

  /// 同步块级变换动作（如正文/标题/列表/引用），与斜杠触发清理合并为单步原子历史。
  final void Function(EditorState editor)? syncAction;

  /// 异步块模板插入动作：接收斜杠待替换区间与拆段标志，待导入完成后单步原子落盘。
  final Future<void> Function({
    EditorSelection? replaceSelection,
    bool splitBeforeInsert,
  })?
  runWithRange;

  /// 是否属于行内插入命令（在行中触发时不拆出新段）。
  final bool isInline;

  String get id => keywords.first;
}

/// Emoji 短名查询数据源抽象，便于脱离全局单例进行单元测试。
abstract class ComposerEmojiAliasSource {
  bool get isLoaded;
  Future<void> ensureLoaded();
  bool isKnownEmoji(String name);
  List<EmojiAliasHit> search(String query, {required int limit});
  void invalidate();
}

class _DefaultEmojiAliasSource implements ComposerEmojiAliasSource {
  const _DefaultEmojiAliasSource();

  @override
  bool get isLoaded => EmojiAliasService().isLoaded;

  @override
  Future<void> ensureLoaded() => EmojiAliasService().ensureLoaded();

  @override
  bool isKnownEmoji(String name) => EmojiAliasService().isKnownEmoji(name);

  @override
  List<EmojiAliasHit> search(String query, {required int limit}) =>
      EmojiAliasService().search(query, limit: limit);

  @override
  void invalidate() => EmojiAliasService().invalidate();
}

/// 富文本编辑器自动补全协调器。
///
/// 集中管理：
/// - `/`（含 `／`、`、`）斜杠命令与块选择器；
/// - `@mention` 用户/群组补全（含空格昵称续写状态机）；
/// - `:emoji` 表情短名补全与完整 `:name:` 自动转原子；
/// - `#hashtag` 分类/标签补全（委托 [ComposerHashtagController]）。
class ComposerAutocompleteCoordinator {
  ComposerAutocompleteCoordinator({
    required this.editor,
    required this.session,
    required this.contentActions,
    required this.sessionEpoch,
    required this.isSessionLive,
    required this.isMounted,
    required this.resumeEditing,
    required this.mentionDataSource,
    required this.hashtagDataSource,
    required this.blockCommands,
    required this.onInsertEmoji,
    required this.onOpenEmojiPanelWithQuery,
    this.onBeforePresentNonSlashPicker,
    this.onAfterNonSlashPickerDismiss,
    this.onEndNonSlashPickerContextMenu,
    ComposerEmojiAliasSource? emojiAliasSource,
    Duration mentionDebounce = const Duration(milliseconds: 300),
    Duration hashtagDebounce = const Duration(milliseconds: 220),
  }) : _emojiSource = emojiAliasSource ?? const _DefaultEmojiAliasSource(),
       _mentionDebounceDuration = mentionDebounce {
    _hashtagController = ComposerHashtagController(
      dataSource: hashtagDataSource,
      overlayAnchor: overlayAnchor,
      session: session,
      debounce: hashtagDebounce,
    );
  }

  final EditorState? Function() editor;
  final SemanticEditorSession? Function() session;
  final FluxdoEditorContentActions contentActions;
  final int Function() sessionEpoch;
  final bool Function(int epoch, EditorState editor) isSessionLive;
  final bool Function() isMounted;
  final VoidCallback resumeEditing;
  final MentionDataSource? Function() mentionDataSource;
  final HashtagDataSource Function() hashtagDataSource;
  final List<SlashBlockCommand> Function() blockCommands;
  final ValueChanged<String> onInsertEmoji;
  final ValueChanged<String> onOpenEmojiPanelWithQuery;

  /// 非斜杠方式（例如左侧加号按钮或块菜单）打开块选择器前开启对象上下文菜单会话，返回票据。
  final int? Function(EditorObjectTarget target)? onBeforePresentNonSlashPicker;

  /// 非斜杠方式关闭块选择器时同步清理对象选中状态。
  final void Function(EditorObjectTarget target, {required bool stillSelected})?
  onAfterNonSlashPickerDismiss;

  /// 非斜杠方式结束块选择器上下文菜单会话。
  final void Function(int ticket)? onEndNonSlashPickerContextMenu;

  final ComposerEmojiAliasSource _emojiSource;
  final Duration _mentionDebounceDuration;

  late final ComposerHashtagController _hashtagController;

  /// 光标全局矩形（浮层锚定共享来源）。
  Rect? _caretGlobalRect;

  // ---- 斜杠命令 / 块选择器状态 ----
  ComposerBlockPickerController? _blockPicker;
  bool _pickerFromSlash = false;
  String? _pickerBlockId;
  String _slashPrefix = '';
  int _slashTriggerStart = 0;
  (String, int, String)? _dismissedSlash;
  bool _executingBlockCommand = false;

  // ---- @mention 补全状态 ----
  final _mentionSlot = ComposerOverlaySlot();
  List<MentionItem> _mentionCandidates = const [];
  int _mentionSelected = 0;
  String _mentionQuery = '';
  String? _mentionActiveBlockId;
  int? _mentionActiveStart;
  int? _mentionPendingSpaceStart;
  Timer? _mentionDebounce;

  // ---- :emoji 补全状态 ----
  final _emojiSlot = ComposerOverlaySlot();
  List<EmojiAliasHit> _emojiCandidates = const [];
  int _emojiSelected = 0;
  String? _emojiQuery;
  static const int _emojiCandidateLimit = 5;

  /// 触发前缀：`:` 后跟 emoji 短名允许字符，前接行首或非单词字符避开 `http://`、`12:30`。
  static final _emojiTriggerRe = RegExp(r'(?:^|[^\w:])[:]([\w+-]*)$');

  /// 完整 `:name:`（含收尾冒号）直接转 emoji 原子。
  static final _emojiCompleteRe = RegExp(r'(?:^|[^\w:]):([\w+-]+):$');

  bool _disposed = false;

  /// 当前斜杠/块选择器是否打开。
  bool get isBlockPickerOpen => _blockPicker != null;

  /// 当前 `@mention` 浮层是否可见。
  bool get isMentionShowing => _mentionSlot.isShowing;

  /// 当前 `:emoji` 浮层是否可见。
  bool get isEmojiShowing => _emojiSlot.isShowing;

  /// 当前 `#hashtag` 浮层是否可见。
  bool get isHashtagShowing => _hashtagController.isShowing;

  /// 任意补全或块选择浮层是否活跃。
  bool get hasActiveOverlay =>
      isBlockPickerOpen ||
      isMentionShowing ||
      isEmojiShowing ||
      isHashtagShowing;

  /// 当前 `@mention` 候选列表（只读，供单测检查）。
  List<MentionItem> get mentionCandidates => _mentionCandidates;

  /// 当前 `@mention` 高亮索引。
  int get mentionSelectedIndex => _mentionSelected;

  /// 当前 `:emoji` 候选列表（只读，供单测检查）。
  List<EmojiAliasHit> get emojiCandidates => _emojiCandidates;

  /// 当前 `:emoji` 高亮索引（等于候选数表示末行「更多」）。
  int get emojiSelectedIndex => _emojiSelected;

  /// 当前 `#hashtag` 子控制器（只读，供单测检查）。
  ComposerHashtagController get hashtagController => _hashtagController;

  /// 当前光标全局锚点矩形。
  Rect? get caretGlobalRect => _caretGlobalRect;

  /// 计算浮层锚定位置：下方优先，空间不足上翻并严格避让安全区与软键盘。
  ComposerOverlayLayout overlayAnchor(
    BuildContext context, {
    required double menuWidth,
    required double maxHeight,
  }) => computeComposerOverlayLayout(
    screenSize: MediaQuery.sizeOf(context),
    viewPadding: MediaQuery.viewPaddingOf(context),
    viewInsets: MediaQuery.viewInsetsOf(context),
    caretRect: _caretGlobalRect,
    preferredWidth: menuWidth,
    preferredMaxHeight: maxHeight,
  );

  /// 光标全局矩形变化时统一刷新所有活跃补全浮层的锚定位置。
  void refreshAnchors(Rect? caretGlobalRect) {
    if (_disposed || caretGlobalRect == _caretGlobalRect) return;
    _caretGlobalRect = caretGlobalRect;
    _blockPicker?.refreshAnchor();
    _mentionSlot.markNeedsBuild();
    _emojiSlot.markNeedsBuild();
    _hashtagController.markNeedsBuild();
  }

  /// 文档或选区变化时统一调度斜杠、Mention、Emoji 与 Hashtag 检测。
  ///
  /// 斜杠命令面板活跃时自动抑制其他行内补全浮层，避免叠层冲突。
  void updateOnDocChanged(BuildContext context, EditorState? currentEditor) {
    if (_disposed) return;
    _updateSlashQuery(context, currentEditor);
    if (_blockPicker != null) {
      dismissMention();
      dismissEmoji();
      _hashtagController.dismiss();
    } else {
      _updateMentionQuery(context, currentEditor);
      _updateEmojiQuery(context, currentEditor);
      _hashtagController.update(context, currentEditor);
    }
  }

  /// 优先仲裁块选择器按键事件（在对象 Esc 与 `Cmd/Ctrl+K` 之前）。
  bool handlePickerKeyEvent(KeyEvent event, EditorState? currentEditor) {
    if (_disposed || currentEditor?.hasComposing == true) return false;
    return _blockPicker?.handleKey(event) == true;
  }

  /// 仲裁行内补全浮层按键事件（`@mention` → `:emoji` → `#hashtag`）。
  bool handlePopupKeyEvent(KeyEvent event, EditorState? currentEditor) {
    if (_disposed || currentEditor?.hasComposing == true) return false;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;

    if (_mentionSlot.isShowing && _mentionCandidates.isNotEmpty) {
      final count = _mentionCandidates.length;
      switch (event.logicalKey) {
        case LogicalKeyboardKey.arrowDown:
          _mentionSelected = (_mentionSelected + 1) % count;
          _mentionSlot.markNeedsBuild();
          return true;
        case LogicalKeyboardKey.arrowUp:
          _mentionSelected = (_mentionSelected - 1 + count) % count;
          _mentionSlot.markNeedsBuild();
          return true;
        case LogicalKeyboardKey.enter:
        case LogicalKeyboardKey.numpadEnter:
        case LogicalKeyboardKey.tab:
          _insertMention(
            _mentionCandidates[_mentionSelected.clamp(0, count - 1)],
          );
          return true;
        case LogicalKeyboardKey.escape:
          dismissMention();
          return true;
      }
    }

    if (_emojiSlot.isShowing && _emojiCandidates.isNotEmpty) {
      final count = _emojiCandidates.length + 1;
      switch (event.logicalKey) {
        case LogicalKeyboardKey.arrowDown:
          _emojiSelected = (_emojiSelected + 1) % count;
          _emojiSlot.markNeedsBuild();
          return true;
        case LogicalKeyboardKey.arrowUp:
          _emojiSelected = (_emojiSelected - 1 + count) % count;
          _emojiSlot.markNeedsBuild();
          return true;
        case LogicalKeyboardKey.enter:
        case LogicalKeyboardKey.numpadEnter:
        case LogicalKeyboardKey.tab:
          if (_emojiSelected >= _emojiCandidates.length) {
            _openEmojiPanelFromPopup();
          } else {
            _commitEmoji(_emojiCandidates[_emojiSelected].name);
          }
          return true;
        case LogicalKeyboardKey.escape:
          dismissEmoji();
          return true;
      }
    }

    if (_hashtagController.handleKeyEvent(event, currentEditor)) {
      return true;
    }
    return false;
  }

  /// 统一硬件按键仲裁入口：依次检查块选择器与行内补全浮层。
  bool handleKeyEvent(KeyEvent event, EditorState? currentEditor) {
    if (handlePickerKeyEvent(event, currentEditor)) return true;
    return handlePopupKeyEvent(event, currentEditor);
  }

  /// 移动端软键盘 IME 回车仲裁：确认当前高亮候选项。
  bool handleImeNewline(EditorState? currentEditor) {
    if (_disposed || currentEditor == null || currentEditor.hasComposing) {
      return false;
    }
    if (_blockPicker != null) {
      return _blockPicker!.handleLogicalKey(LogicalKeyboardKey.enter);
    }
    if (_mentionSlot.isShowing && _mentionCandidates.isNotEmpty) {
      final count = _mentionCandidates.length;
      _insertMention(_mentionCandidates[_mentionSelected.clamp(0, count - 1)]);
      return true;
    }
    if (_emojiSlot.isShowing && _emojiCandidates.isNotEmpty) {
      if (_emojiSelected >= _emojiCandidates.length) {
        _openEmojiPanelFromPopup();
      } else {
        _commitEmoji(_emojiCandidates[_emojiSelected].name);
      }
      return true;
    }
    if (_hashtagController.handleImeNewline(currentEditor)) {
      return true;
    }
    return false;
  }

  /// 外部按钮（左侧加号 / 块操作菜单「切换块类型」）主动打开块选择器。
  Future<void> showBlockPicker(
    BuildContext context,
    EditorObjectTarget target,
    Rect anchor,
  ) {
    removeBlockPicker();
    return _presentBlockPicker(context, target, anchor: anchor);
  }

  /// 仅收起瞬态行内补全浮层（编辑器失焦时使用，保留手动打开的块选择器）。
  void dismissTransientPopups() {
    dismissMention();
    dismissEmoji();
    _hashtagController.dismiss();
  }

  /// 收起全部补全浮层与块选择器（会话重置、页面不可见或切换源码时使用）。
  void dismissAll() {
    dismissMention();
    dismissEmoji();
    _hashtagController.dismiss();
    removeBlockPicker();
  }

  /// 释放全部计时器与浮层资源。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _mentionDebounce?.cancel();
    _mentionDebounce = null;
    dismissAll();
    _hashtagController.dispose();
    _emojiSource.invalidate();
  }

  TextBlock? _displayTextBlock(EditorState currentEditor, String blockId) {
    final raw = currentEditor.textBlockById(blockId);
    return raw == null ? null : currentEditor.displayBlockFor(raw);
  }

  // -----------------------------------------------------------------
  // 斜杠命令与块选择器
  // -----------------------------------------------------------------

  List<ComposerBlockChoice> _blockChoices({required bool transformOnly}) {
    final order = [
      'paragraph',
      'h1',
      'h2',
      'image',
      'table',
      'ul',
      'ol',
      'quote',
      'h3',
      'h4',
      'h5',
      'h6',
      'code',
      'hr',
      'details',
      for (final block in AiContentBlock.values) 'ai-${block.name}',
      'callout',
      'spoiler',
      'math',
      'date',
      'link',
      'video',
      'audio',
      'voice',
      'poll',
      'template',
    ];
    final choices = [
      for (final item in blockCommands())
        if (!transformOnly ||
            ComposerBlockPicker.formatIds.contains(item.id) ||
            item.id == 'quote')
          ComposerBlockChoice(
            id: item.id,
            label: item.label,
            icon: item.icon,
            keywords: item.keywords,
            glyph: item.id == 'paragraph'
                ? 'T'
                : RegExp(r'^h[1-6]$').hasMatch(item.id)
                ? item.id.toUpperCase()
                : null,
            group: order.indexOf(item.id) < 8 ? '常用' : '更多',
            description: switch (item.id) {
              'image' => '上传并插入图片',
              'table' => '用行和列整理内容',
              'code' => '带语法高亮的代码',
              'details' => '可以展开和收起的内容',
              'callout' => '突出提示或重点',
              _ => null,
            },
          ),
    ];
    choices.sort((a, b) => order.indexOf(a.id).compareTo(order.indexOf(b.id)));
    return choices;
  }

  void _updateSlashQuery(BuildContext context, EditorState? currentEditor) {
    if (currentEditor == null || _executingBlockCommand) return;
    if (_blockPicker != null &&
        (!_pickerFromSlash || _blockPicker!.searchFocus.hasFocus)) {
      return;
    }
    if (currentEditor.hasComposing) return;
    final selection = currentEditor.selection;
    final block = selection == null || !selection.isCollapsed
        ? null
        : _displayTextBlock(currentEditor, selection.extent.blockId);
    final caret = block == null
        ? 0
        : selection!.extent.offset.clamp(0, block.content.length);
    final inInlineCode =
        block != null &&
        (currentEditor.effectiveMarksAtCaret().contains(MarkKind.inlineCode) ||
            block.content.marksAt(caret).contains(MarkKind.inlineCode));
    final match = block == null
        ? null
        : matchSlashTrigger(
            block.content.text,
            caret,
            hasComposing: currentEditor.hasComposing,
            inInlineCode: inInlineCode,
          );
    if (block == null || match == null) {
      dismissSlash(restoreFocus: false, suppressReopen: false);
      _dismissedSlash = null;
      return;
    }
    if (_dismissedSlash == (block.id, match.triggerStart, match.prefix)) return;
    _dismissedSlash = null;
    // 新触发可能在前一次收起动画结束前到达，立刻回收旧会话避免吞掉本次触发。
    if (_blockPicker?.isClosing == true) removeBlockPicker();
    if (_blockPicker != null &&
        _pickerBlockId == block.id &&
        _slashTriggerStart == match.triggerStart) {
      _slashPrefix = match.prefix;
      _blockPicker!.updateQuery(match.query);
      _blockPicker!.refreshAnchor();
      return;
    }
    removeBlockPicker();
    unawaited(
      _presentBlockPicker(
        context,
        EditorBlockTarget(block.id),
        anchor:
            _caretGlobalRect ??
            contentActions.objectBounds(EditorBlockTarget(block.id)) ??
            Rect.zero,
        fromSlash: true,
        prefix: match.prefix,
        triggerStart: match.triggerStart,
      ),
    );
  }

  void dismissSlash({bool restoreFocus = true, bool suppressReopen = true}) {
    if (_pickerFromSlash) {
      _blockPicker?.dismiss(
        restoreFocus: restoreFocus,
        suppressReopen: suppressReopen,
      );
    }
  }

  void removeBlockPicker() {
    final picker = _blockPicker;
    _blockPicker = null;
    _pickerFromSlash = false;
    picker?.dismiss(restoreFocus: false, immediate: true);
  }

  Future<void> _presentBlockPicker(
    BuildContext context,
    EditorObjectTarget target, {
    required Rect anchor,
    bool fromSlash = false,
    String prefix = '',
    int triggerStart = 0,
  }) async {
    final epoch = sessionEpoch();
    final currentEditor = editor();
    final block = currentEditor == null
        ? null
        : _displayTextBlock(currentEditor, target.blockId);
    if (currentEditor == null || block == null) return;
    final previous = currentEditor.selection;
    final offset = previous?.extent.blockId == block.id
        ? previous!.extent.offset
        : 0;
    final selected = block.isHeading
        ? 'h${block.headingLevel}'
        : block.isListItem
        ? (block.ordered ? 'ol' : 'ul')
        : block.quoteDepth > 0
        ? 'quote'
        : 'paragraph';
    final picker = ComposerBlockPickerController(
      choices: _blockChoices(
        transformOnly: !fromSlash && block.content.length > 0,
      ),
      selectedId: selected,
      query: fromSlash && prefix.isNotEmpty ? prefix.substring(1) : '',
      autofocusSearch: !fromSlash,
    );
    _blockPicker = picker;
    _pickerFromSlash = fromSlash;
    _pickerBlockId = block.id;
    _slashPrefix = prefix;
    _slashTriggerStart = triggerStart;
    var committedPrefix = prefix;
    picker.onClosing = () {
      if (fromSlash) {
        committedPrefix = _slashPrefix;
        _dismissedSlash = picker.suppressReopen
            ? (block.id, triggerStart, committedPrefix)
            : null;
      }
    };
    int? contextMenuTicket;
    if (!fromSlash) {
      contextMenuTicket = onBeforePresentNonSlashPicker?.call(target);
    }
    try {
      final chosen = await picker.show(
        context: context,
        anchor: () {
          if (!fromSlash) return anchor;
          final bounds = contentActions.objectBounds(target);
          final caret = _caretGlobalRect ?? anchor;
          return Rect.fromLTWH(
            triggerStart > 0 ? caret.left : (bounds?.left ?? caret.left),
            caret.top,
            2,
            caret.height,
          );
        },
        viewport: contentActions.visibleViewportRect,
      );
      if (!isSessionLive(epoch, currentEditor) ||
          !identical(picker, _blockPicker)) {
        return;
      }
      _blockPicker = null;
      _pickerFromSlash = false;
      final current = _displayTextBlock(currentEditor, block.id);
      if (current == null) return;
      _executingBlockCommand = true;
      try {
        final commands = blockCommands();
        final matchedCommand = chosen == null
            ? null
            : commands.where((item) => item.id == chosen.id).firstOrNull;
        var commandHandled = false;
        if (fromSlash) {
          if (chosen != null) {
            // 仅移除本次触发点处的 `/query`（或 `／query` / `、query`），绝不吞掉同行前文。
            if (triggerStart > current.content.length ||
                !current.content.text.startsWith(
                  committedPrefix,
                  triggerStart,
                )) {
              return;
            }
            final preceding = current.content.text.substring(0, triggerStart);
            final hasPrecedingContent = preceding.trim().isNotEmpty;
            final splitForBlockCommand =
                hasPrecedingContent && !(matchedCommand?.isInline ?? false);
            var deleteStart = triggerStart;
            if (splitForBlockCommand) {
              if (preceding.endsWith('\n')) {
                deleteStart = triggerStart - 1;
              } else {
                // 行中触发块级命令时一并剥离触发符前的水平分隔空白，避免前段残留尾随空格。
                while (deleteStart > 0) {
                  final ch = preceding[deleteStart - 1];
                  if (ch == ' ' || ch == '\t' || ch == '\u3000') {
                    deleteStart--;
                  } else {
                    break;
                  }
                }
              }
            }
            final replaceRange = EditorSelection(
              base: EditorPosition(blockId: block.id, offset: deleteStart),
              extent: EditorPosition(
                blockId: block.id,
                offset: triggerStart + committedPrefix.length,
              ),
            );
            if (matchedCommand?.syncAction != null) {
              currentEditor.runAtomicEdit(() {
                currentEditor.updateSelection(replaceRange);
                currentEditor.deleteSelection();
                if (splitForBlockCommand) {
                  currentEditor.splitBlock();
                }
                matchedCommand!.syncAction!(currentEditor);
              });
              commandHandled = true;
            } else if (matchedCommand?.runWithRange != null) {
              await matchedCommand!.runWithRange!(
                replaceSelection: replaceRange,
                splitBeforeInsert: splitForBlockCommand,
              );
              commandHandled = true;
            } else {
              currentEditor.runAtomicEdit(() {
                currentEditor.updateSelection(replaceRange);
                currentEditor.deleteSelection();
                // 行中空白后或软换行后触发块级转换/插入命令时，在触发点拆出新段再应用命令，保留前文完整。
                if (splitForBlockCommand) {
                  currentEditor.splitBlock();
                }
              });
            }
          }
        } else {
          final stillSelected =
              contentActions.objectSelection?.target == target;
          onAfterNonSlashPickerDismiss?.call(
            target,
            stillSelected: stillSelected,
          );
          if (chosen != null || stillSelected) {
            currentEditor.updateSelection(
              EditorSelection.collapsed(
                EditorPosition(
                  blockId: block.id,
                  offset: offset.clamp(0, current.content.length),
                ),
              ),
            );
          }
        }
        if (!commandHandled &&
            matchedCommand != null &&
            (fromSlash || chosen!.id != selected)) {
          await matchedCommand.run();
        }
      } finally {
        _executingBlockCommand = false;
      }
      if (isMounted() &&
          picker.restoreFocus &&
          !currentEditor.hasPendingIslandEdit &&
          !contentActions.hasActivePendingInlineEdit) {
        resumeEditing();
      }
    } finally {
      if (identical(picker, _blockPicker)) {
        _blockPicker = null;
        _pickerFromSlash = false;
      }
      if (contextMenuTicket != null) {
        onEndNonSlashPickerContextMenu?.call(contextMenuTicket);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) => picker.dispose());
    }
  }

  // -----------------------------------------------------------------
  // @mention 补全
  // -----------------------------------------------------------------

  void _updateMentionQuery(BuildContext context, EditorState? currentEditor) {
    final dataSource = mentionDataSource();
    if (dataSource == null || currentEditor == null) return;
    final sel = currentEditor.selection;
    if (sel == null || !sel.isCollapsed) {
      dismissMention();
      return;
    }
    final block = _displayTextBlock(currentEditor, sel.extent.blockId);
    if (block == null) {
      dismissMention();
      return;
    }
    final caret = sel.extent.offset.clamp(0, block.content.length);
    final before = block.content.text.substring(0, caret);
    final sameBlock = _mentionActiveBlockId == block.id;
    final allowSpace =
        sameBlock &&
        (_mentionActiveStart != null || _mentionPendingSpaceStart != null);
    final match = matchMentionTrigger(before, allowSingleSpace: allowSpace);
    if (match == null) {
      dismissMention();
      return;
    }
    final sameSession =
        sameBlock &&
        (match.start == _mentionActiveStart ||
            match.start == _mentionPendingSpaceStart);
    if (match.trailingSpace) {
      if (sameSession) {
        // 敲下单个空格时先收起弹窗，保留 @ 起点以待继续输入含空格昵称。
        _mentionActiveStart = null;
        _mentionPendingSpaceStart = match.start;
        _mentionQuery = '';
        _mentionSelected = 0;
        _mentionCandidates = const [];
        _mentionDebounce?.cancel();
        _mentionSlot.dismiss();
      } else {
        dismissMention();
      }
      return;
    }
    if (match.query.contains(' ') && !sameSession) {
      dismissMention();
      return;
    }

    final query = match.query;
    _mentionActiveBlockId = block.id;
    _mentionActiveStart = match.start;
    _mentionPendingSpaceStart = null;
    if (query == _mentionQuery && _mentionSlot.isShowing) return;
    _mentionQuery = query;
    _mentionDebounce?.cancel();
    _mentionDebounce = Timer(_mentionDebounceDuration, () async {
      if (_disposed || !isMounted() || !context.mounted) return;
      try {
        final result = await dataSource(query);
        if (_disposed ||
            !isMounted() ||
            !context.mounted ||
            _mentionQuery != query ||
            _mentionActiveBlockId != block.id ||
            _mentionActiveStart != match.start) {
          return;
        }
        _mentionCandidates = result.items;
        _mentionSelected = 0;
        if (_mentionCandidates.isEmpty) {
          // 保留活跃会话起点，避免用户继续补全空格昵称或退格时断链。
          _mentionSlot.dismiss();
        } else {
          _showMentionOverlay(context);
        }
      } catch (_) {
        _mentionSlot.dismiss();
      }
    });
  }

  void _showMentionOverlay(BuildContext context) {
    _mentionSlot.show(context, (overlayContext) {
      final layout = overlayAnchor(
        overlayContext,
        menuWidth: 260,
        maxHeight: 220,
      );
      return Positioned(
        left: layout.left,
        top: layout.top,
        bottom: layout.bottom,
        width: layout.width,
        child: ComposerFloatingPanel(
          maxHeight: layout.maxHeight,
          child: MentionCandidateList(
            selectedIndex: _mentionSelected,
            padding: const EdgeInsets.all(4),
            children: [
              for (final (index, item) in _mentionCandidates.indexed)
                _MentionRow(
                  item: item,
                  selected: index == _mentionSelected,
                  onTap: () => _insertMention(item),
                ),
            ],
          ),
        ),
      );
    });
  }

  void _insertMention(MentionItem item) {
    final currentEditor = editor();
    if (currentEditor == null) return;
    final sel = currentEditor.selection;
    if (sel == null) return;
    final block = _displayTextBlock(currentEditor, sel.extent.blockId);
    if (block == null) return;
    final caret = sel.extent.offset.clamp(0, block.content.length);
    final before = block.content.text.substring(0, caret);
    final match = matchMentionTrigger(before, allowSingleSpace: true);
    if (match == null) return;
    // 删掉 @query 前缀，插入 mention 原子 + 空格（合并为一次原子撤销，撤销后保持原折叠光标）。
    currentEditor.sealHistory();
    currentEditor.runAtomicEdit(() {
      currentEditor.imeReplace(
        block.id,
        match.start,
        caret,
        '',
        caretOffset: match.start,
      );
      currentEditor.insertAtom(
        MentionRun(
          username: item.mentionName,
          href: item.isGroup
              ? '/g/${item.mentionName}'
              : '/u/${item.mentionName}',
        ),
      );
      currentEditor.insertText(' ');
    });
    dismissMention();
  }

  void dismissMention() {
    _mentionQuery = '';
    _mentionSelected = 0;
    _mentionCandidates = const [];
    _mentionActiveBlockId = null;
    _mentionActiveStart = null;
    _mentionPendingSpaceStart = null;
    _mentionDebounce?.cancel();
    _mentionSlot.dismiss();
  }

  // -----------------------------------------------------------------
  // :emoji 补全
  // -----------------------------------------------------------------

  bool _tryCompleteEmojiShortcode(EditorState currentEditor) {
    if (currentEditor.hasComposing) return false;
    final sel = currentEditor.selection;
    if (sel == null || !sel.isCollapsed) return false;
    final block = _displayTextBlock(currentEditor, sel.extent.blockId);
    if (block == null) return false;
    final caret = sel.extent.offset.clamp(0, block.content.length);
    final before = block.content.text.substring(0, caret);
    final match = _emojiCompleteRe.firstMatch(before);
    if (match == null) return false;
    final name = match.group(1)!;
    // 合法性必须校验，避免 `12:30:` / `a:b:` 误转裂图。
    if (!_emojiSource.isKnownEmoji(name)) return false;

    final start = caret - (name.length + 2);
    if (start < 0) return false;
    currentEditor.sealHistory();
    currentEditor.runAtomicEdit(() {
      currentEditor.imeReplace(
        block.id,
        start,
        caret,
        '',
        caretOffset: start,
      );
      onInsertEmoji(name);
    });
    return true;
  }

  void _updateEmojiQuery(BuildContext context, EditorState? currentEditor) {
    if (currentEditor == null) return;
    if (_tryCompleteEmojiShortcode(currentEditor)) {
      dismissEmoji();
      return;
    }
    final sel = currentEditor.selection;
    if (sel == null || !sel.isCollapsed) {
      dismissEmoji();
      return;
    }
    final block = _displayTextBlock(currentEditor, sel.extent.blockId);
    if (block == null) {
      dismissEmoji();
      return;
    }
    final caret = sel.extent.offset.clamp(0, block.content.length);
    final before = block.content.text.substring(0, caret);
    final match = _emojiTriggerRe.firstMatch(before);
    if (match == null) {
      dismissEmoji();
      return;
    }
    final query = match.group(1)!;
    if (query == _emojiQuery) return;
    final isNewSession = _emojiQuery == null;
    _emojiQuery = query;

    if (isNewSession && !_emojiSource.isLoaded) {
      _emojiSource.ensureLoaded().then((_) {
        if (_disposed || !isMounted() || !context.mounted || _emojiQuery == null) {
          return;
        }
        _refreshEmojiCandidates(context);
      });
      return;
    }
    _refreshEmojiCandidates(context);
  }

  void _refreshEmojiCandidates(BuildContext context) {
    final query = _emojiQuery;
    if (query == null) return;
    _emojiCandidates = _emojiSource.search(query, limit: _emojiCandidateLimit);
    _emojiSelected = 0;
    if (_emojiCandidates.isEmpty) {
      _emojiSlot.dismiss();
    } else {
      _showEmojiOverlay(context);
    }
  }

  void _showEmojiOverlay(BuildContext context) {
    if (_emojiSlot.isShowing) {
      _emojiSlot.markNeedsBuild();
      return;
    }
    _emojiSlot.show(context, (overlayContext) {
      final anchor = overlayAnchor(
        overlayContext,
        menuWidth: 260,
        maxHeight: 240,
      );
      return Positioned(
        left: anchor.left,
        top: anchor.top,
        bottom: anchor.bottom,
        width: anchor.width,
        child: ComposerFloatingPanel(
          maxHeight: anchor.maxHeight,
          child: ListView.builder(
            shrinkWrap: true,
            padding: const EdgeInsets.all(4),
            // +1 为末行「更多」入口。
            itemCount: _emojiCandidates.length + 1,
            itemBuilder: (context, i) {
              if (i == _emojiCandidates.length) {
                return _EmojiMoreRow(
                  selected: i == _emojiSelected,
                  onTap: _openEmojiPanelFromPopup,
                );
              }
              final hit = _emojiCandidates[i];
              return _EmojiCandidateRow(
                hit: hit,
                selected: i == _emojiSelected,
                onTap: () => _commitEmoji(hit.name),
              );
            },
          ),
        ),
      );
    });
  }

  void _commitEmoji(String name) {
    final currentEditor = editor();
    if (currentEditor == null) return;
    final sel = currentEditor.selection;
    if (sel == null) return;
    final block = _displayTextBlock(currentEditor, sel.extent.blockId);
    if (block == null) return;
    final caret = sel.extent.offset.clamp(0, block.content.length);
    final before = block.content.text.substring(0, caret);
    final match = _emojiTriggerRe.firstMatch(before);
    if (match == null) return;
    final colonAt = before.lastIndexOf(':');
    if (colonAt < 0) return;
    currentEditor.sealHistory();
    currentEditor.runAtomicEdit(() {
      currentEditor.imeReplace(
        block.id,
        colonAt,
        caret,
        '',
        caretOffset: colonAt,
      );
      onInsertEmoji(name);
    });
    dismissEmoji();
  }

  void _openEmojiPanelFromPopup() {
    final query = _emojiQuery ?? '';
    _deleteEmojiTriggerText();
    dismissEmoji();
    onOpenEmojiPanelWithQuery(query);
  }

  void _deleteEmojiTriggerText() {
    final currentEditor = editor();
    if (currentEditor == null) return;
    final sel = currentEditor.selection;
    if (sel == null || !sel.isCollapsed) return;
    final block = _displayTextBlock(currentEditor, sel.extent.blockId);
    if (block == null) return;
    final caret = sel.extent.offset.clamp(0, block.content.length);
    final before = block.content.text.substring(0, caret);
    if (_emojiTriggerRe.firstMatch(before) == null) return;
    final colonAt = before.lastIndexOf(':');
    if (colonAt < 0) return;
    currentEditor.updateSelection(
      EditorSelection(
        base: EditorPosition(blockId: block.id, offset: colonAt),
        extent: EditorPosition(blockId: block.id, offset: caret),
      ),
    );
    currentEditor.deleteSelection();
  }

  void dismissEmoji() {
    if (_emojiQuery == null && !_emojiSlot.isShowing) return;
    _emojiQuery = null;
    _emojiSelected = 0;
    _emojiCandidates = const [];
    _emojiSource.invalidate();
    _emojiSlot.dismiss();
  }
}

/// `@mention` 候选行：头像/群组首字母 + `@用户名`/显示名 + 群组徽标。
class _MentionRow extends StatelessWidget {
  const _MentionRow({
    required this.item,
    required this.onTap,
    this.selected = false,
  });

  final MentionItem item;
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mentionName = item.mentionName;
    final displayName = item.displayName;
    final showName = displayName.isNotEmpty && displayName != mentionName;
    final avatarUrl = item.isUser
        ? item.user?.getAvatarUrl(AppConstants.baseUrl, size: 48)
        : null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.12)
            : Colors.transparent,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
        ),
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(8),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                if (avatarUrl != null && avatarUrl.isNotEmpty)
                  SmartAvatar(
                    imageUrl: avatarUrl,
                    radius: 12,
                    fallbackText: mentionName,
                  )
                else
                  CircleAvatar(
                    radius: 12,
                    backgroundColor: item.isGroup
                        ? scheme.secondaryContainer
                        : scheme.primaryContainer,
                    child: Text(
                      mentionName.isEmpty
                          ? '?'
                          : mentionName[0].toUpperCase(),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: item.isGroup
                            ? scheme.onSecondaryContainer
                            : scheme.onPrimaryContainer,
                      ),
                    ),
                  ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '@$mentionName',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (showName)
                        Text(
                          displayName,
                          style: TextStyle(
                            fontSize: 11,
                            color: scheme.onSurfaceVariant,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                if (item.isGroup) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: ShapeDecoration(
                      color: scheme.secondaryContainer,
                      shape: RoundedSuperellipseBorder(
                        borderRadius: context.shapes.borderRadius(4),
                      ),
                    ),
                    child: Text(
                      S.current.mention_group,
                      style: TextStyle(
                        fontSize: 10,
                        color: scheme.onSecondaryContainer,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// `:emoji` 候选行：图片 + `:name:` + 命中别名。
class _EmojiCandidateRow extends StatelessWidget {
  const _EmojiCandidateRow({
    required this.hit,
    required this.onTap,
    this.selected = false,
  });

  final EmojiAliasHit hit;
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.12)
            : Colors.transparent,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
        ),
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(8),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                Image(
                  image: emojiImageProvider(
                    EmojiHandler().getEmojiUrl(hit.name),
                  ),
                  frameBuilder: ScrollImageLoader.frame,
                  width: 20,
                  height: 20,
                  errorBuilder: (_, _, _) => const SizedBox(width: 20),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    ':${hit.name}:',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (hit.matchedAlias != null) ...[
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      hit.matchedAlias!,
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// `:emoji` 浮层末行「更多」入口：携带当前搜索词跳转表情面板。
class _EmojiMoreRow extends StatelessWidget {
  const _EmojiMoreRow({required this.onTap, this.selected = false});

  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.12)
            : Colors.transparent,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
        ),
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(8),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                Icon(
                  Symbols.more_horiz_rounded,
                  size: 20,
                  color: context.emphasis.accent,
                ),
                const SizedBox(width: 8),
                Text(
                  S.current.emoji_more,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: context.emphasis.accent,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
