/// post-voting(问答)评论输入底部弹层 —— 移动端定制体验。
///
/// 行内小输入框在移动端体验差(键盘顶起后输入区被挤/上下文丢失),
/// 改为 Boost 输入同款底部弹层:自动聚焦、emoji 面板(shortcode 内联
/// 渲染 + 悬浮退格)、字数上限提示(站点 post_voting_comment_max_raw_length,
/// 缺省 600)。提交在弹层内完成,失败不关闭不丢稿;成功返回新评论。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';

import '../../../l10n/s.dart';
import '../../../models/emoji.dart';
import '../../../models/topic.dart';
import '../../../services/app_error_handler.dart';
import '../../../services/discourse/discourse_service.dart';
import '../../../services/preloaded_data_service.dart';
import '../../../utils/dialog_utils.dart';
import '../../../utils/emoji_shortcodes.dart';
import '../../../utils/platform_utils.dart';
import '../../common/emoji_text.dart';
import '../../markdown_editor/composer_panel_height.dart';
import '../../markdown_editor/emoji_picker.dart';

/// 弹出评论输入弹层。成功创建返回新评论;取消返回 null。
Future<PostVotingComment?> showPostVotingCommentSheet(
  BuildContext context, {
  required int postId,
  required String replyToUsername,
}) {
  final sheet = _CommentInputSheet(
    postId: postId,
    replyToUsername: replyToUsername,
  );
  return showAppBottomSheet<PostVotingComment>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => sheet,
  );
}

/// emoji shortcode 内联渲染(boost 输入同款):非合成区间时把
/// :smile: 之类画成表情图,保持源文本长度不变。
class _CommentTextEditingController extends TextEditingController {
  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final hasEmojiShortcode = emojiShortcodeRegex.hasMatch(text);
    final hasComposingRegion =
        withComposing &&
        value.composing.isValid &&
        !value.composing.isCollapsed;

    if (!hasEmojiShortcode || hasComposingRegion) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }

    return TextSpan(
      style: style,
      children: EmojiText.buildEmojiSpans(
        context,
        text,
        style,
        preserveSourceLength: true,
      ),
    );
  }
}

class _CommentInputSheet extends StatefulWidget {
  final int postId;
  final String replyToUsername;

  const _CommentInputSheet({
    required this.postId,
    required this.replyToUsername,
  });

  @override
  State<_CommentInputSheet> createState() => _CommentInputSheetState();
}

class _CommentInputSheetState extends State<_CommentInputSheet> {
  final _controller = _CommentTextEditingController();
  final _focusNode = FocusNode();
  bool _showEmojiPanel = false;
  bool _returningToKeyboard = false;
  double? _lastKeyboardHeight;
  Timer? _keyboardReturnTimer;
  bool _isSubmitting = false;
  bool _normalizingSelection = false;

  /// 评论字数上限:站点 post_voting_comment_max_raw_length,缺省 600
  late final int _maxLength =
      (PreloadedDataService()
                  .siteSettingsSync?['post_voting_comment_max_raw_length']
              as num?)
          ?.toInt() ??
      600;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_normalizeSelectionIfNeeded);
  }

  @override
  void dispose() {
    _keyboardReturnTimer?.cancel();
    _controller.removeListener(_normalizeSelectionIfNeeded);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  bool get _overLimit => _controller.text.length > _maxLength;

  bool get _canSubmit =>
      !_isSubmitting && _controller.text.trim().isNotEmpty && !_overLimit;

  void _normalizeSelectionIfNeeded() {
    if (_normalizingSelection) return;
    final selection = _controller.selection;
    final normalized = normalizeEmojiShortcodeSelection(
      _controller.text,
      selection,
      preferEnd: true,
    );
    if (normalized == selection) return;
    _normalizingSelection = true;
    _controller.value = _controller.value.copyWith(
      selection: normalized,
      composing: TextRange.empty,
    );
    _normalizingSelection = false;
  }

  void _insertEmoji(Emoji emoji) {
    final text = _controller.text;
    final selection = normalizeEmojiShortcodeSelection(
      text,
      _controller.selection,
      expandSelection: true,
      preferEnd: true,
    );
    final shortcode = ':${emoji.name}:';
    final start = selection.start >= 0 ? selection.start : text.length;
    final end = selection.end >= 0 ? selection.end : text.length;
    _controller.text = text.replaceRange(start, end, shortcode);
    _controller.selection = TextSelection.collapsed(
      offset: start + shortcode.length,
    );
    setState(() {});
  }

  void _deleteBackward() {
    if (deleteBackwardWithEmojiShortcodes(_controller)) {
      setState(() {});
    }
  }

  double _emojiPanelHeight(double safeBottom) => resolveComposerPanelHeight(
    keyboardHeight: _lastKeyboardHeight ?? 0,
    fallbackHeight: 280 + safeBottom,
    safeBottom: safeBottom,
  );

  void _finishKeyboardReturn() {
    _keyboardReturnTimer?.cancel();
    _keyboardReturnTimer = null;
    if (mounted && _returningToKeyboard) {
      setState(() => _returningToKeyboard = false);
    }
  }

  void _switchToKeyboard() {
    if (!_showEmojiPanel) return;
    _keyboardReturnTimer?.cancel();
    final view = View.of(context);
    final safeBottom = view.viewPadding.bottom / view.devicePixelRatio;
    final currentInset = view.viewInsets.bottom / view.devicePixelRatio;
    final panelHeight = _emojiPanelHeight(safeBottom);
    final shouldHold =
        PlatformUtils.isMobile &&
        currentInset < panelHeight - 1 &&
        (_lastKeyboardHeight == null ||
            _lastKeyboardHeight == 0 ||
            isComposerDockedKeyboardHeight(_lastKeyboardHeight!));
    setState(() {
      _showEmojiPanel = false;
      _returningToKeyboard = shouldHold;
    });
    _focusNode.requestFocus();
    if (shouldHold) {
      _keyboardReturnTimer = Timer(
        const Duration(milliseconds: 900),
        _finishKeyboardReturn,
      );
    }
  }

  void _toggleEmojiPanel() {
    if (_showEmojiPanel) {
      _switchToKeyboard();
      return;
    }
    _keyboardReturnTimer?.cancel();
    _keyboardReturnTimer = null;
    setState(() {
      _showEmojiPanel = true;
      _returningToKeyboard = false;
      if (PlatformUtils.isMobile) {
        final view = View.of(context);
        final inset = view.viewInsets.bottom / view.devicePixelRatio;
        if (inset > 0) _lastKeyboardHeight = inset;
        _focusNode.requestFocus();
      } else {
        _focusNode.unfocus();
      }
    });
  }

  /// 弹层内提交:成功 pop 返回评论;失败保持弹层与文字(不丢稿)。
  Future<void> _handleSubmit() async {
    if (!_canSubmit) return;
    setState(() => _isSubmitting = true);
    try {
      final comment = await DiscourseService().createPostVotingComment(
        postId: widget.postId,
        raw: _controller.text.trim(),
      );
      if (!mounted) return;
      Navigator.pop(context, comment);
    } on DioException catch (_) {
      // 业务错误(字数/每帖上限)已由 ErrorInterceptor 提示,留在弹层
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final safeBottom = MediaQuery.viewPaddingOf(context).bottom;
    final panelHeight = _emojiPanelHeight(safeBottom);
    final length = _controller.text.length;

    return _CommentKeyboardPadding(
      showEmojiPanel: _showEmojiPanel,
      heldHeight: _returningToKeyboard ? panelHeight : null,
      onHandoffComplete: _returningToKeyboard ? _finishKeyboardReturn : null,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 8),
          Container(
            width: 36,
            height: 4,
            decoration: ShapeDecoration(
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.3),
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(2),
              ),
            ),
          ),
          const SizedBox(height: 10),
          // 上下文提示:评论给谁的帖子(键盘顶起后仍知道在评论什么)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                Icon(
                  Symbols.mode_comment_rounded,
                  size: 14,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    S.current.postVoting_commentSheetTitle(
                      widget.replyToUsername,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Text(
                  '$length/$_maxLength',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: _overLimit
                        ? theme.colorScheme.error
                        : theme.colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.5,
                          ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          // 输入区
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                IconButton(
                  onPressed: _toggleEmojiPanel,
                  icon: Icon(
                    _showEmojiPanel
                        ? Symbols.keyboard_rounded
                        : Symbols.emoji_emotions_rounded,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  visualDensity: VisualDensity.compact,
                ),
                Expanded(
                  child: InputFieldShell(
                    radius: 20,
                    color: theme.colorScheme.surfaceContainerHighest.withValues(
                      alpha: 0.4,
                    ),
                    child: TextField(
                      controller: _controller,
                      focusNode: _focusNode,
                      autofocus: true,
                      readOnly: _showEmojiPanel && PlatformUtils.isMobile,
                      showCursor: true,
                      inputFormatters: const [EmojiShortcodeDeleteFormatter()],
                      style: theme.textTheme.bodyMedium,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: PlatformUtils.isMobile
                          ? TextInputAction.newline
                          : TextInputAction.send,
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 10,
                          horizontal: 16,
                        ),
                        hintText: S.current.postVoting_commentHint,
                        hintStyle: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.5,
                          ),
                        ),
                        counterText: '',
                      ),
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) => _handleSubmit(),
                      onTap: () {
                        // 移动端点输入框收起表情面板，让虚拟键盘无缝接管
                        if (_showEmojiPanel && PlatformUtils.isMobile) {
                          _switchToKeyboard();
                        }
                      },
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  onPressed: _canSubmit ? _handleSubmit : null,
                  tooltip: S.current.postVoting_commentSubmit,
                  icon: _isSubmitting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          Symbols.send_rounded,
                          color: _canSubmit
                              ? theme.colorScheme.primary
                              : theme.colorScheme.onSurfaceVariant.withValues(
                                  alpha: 0.3,
                                ),
                        ),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          // Emoji 面板(boost 输入同款:悬浮退格仅移动端)
          if (_showEmojiPanel)
            SizedBox(
              height: panelHeight,
              child: Stack(
                children: [
                  EmojiPicker(
                    onEmojiSelected: _insertEmoji,
                    bottomPadding:
                        safeBottom + (PlatformUtils.isMobile ? 48 : 0),
                  ),
                  if (PlatformUtils.isMobile)
                    Positioned(
                      right: 12,
                      bottom: safeBottom + 8,
                      child: Material(
                        color: theme.colorScheme.surfaceContainerHighest,
                        shape: RoundedSuperellipseBorder(
                          borderRadius: context.shapes.borderRadius(9999),
                        ),
                        elevation: 1,
                        child: InkWell(
                          customBorder: RoundedSuperellipseBorder(
                            borderRadius: context.shapes.borderRadius(9999),
                          ),
                          onTap: _controller.text.isEmpty
                              ? null
                              : _deleteBackward,
                          child: SizedBox(
                            width: 40,
                            height: 40,
                            child: Center(
                              child: Transform.translate(
                                offset: const Offset(-1, 0),
                                child: Icon(
                                  Symbols.backspace_rounded,
                                  size: 20,
                                  color: _controller.text.isEmpty
                                      ? theme.colorScheme.onSurfaceVariant
                                            .withValues(alpha: 0.3)
                                      : theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 键盘高度只驱动弹层外侧留白，收键盘时不触发内部表情网格重建；
/// 表情切回键盘期间按 [heldHeight] 托住弹层高度，直到系统软键盘到达或超时释放。
class _CommentKeyboardPadding extends StatelessWidget {
  const _CommentKeyboardPadding({
    required this.showEmojiPanel,
    required this.child,
    this.heldHeight,
    this.onHandoffComplete,
  });

  final bool showEmojiPanel;
  final double? heldHeight;
  final VoidCallback? onHandoffComplete;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (showEmojiPanel) {
      // 保持 Padding 树结构恒定，避免切回键盘时 reparent 销毁 EditableTextState 丢失输入连接。
      return Padding(padding: EdgeInsets.zero, child: child);
    }
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final actualBottom = inset + MediaQuery.paddingOf(context).bottom;
    if (heldHeight != null &&
        inset >= heldHeight! - 1 &&
        onHandoffComplete != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => onHandoffComplete?.call(),
      );
    }
    return Padding(
      padding: EdgeInsets.only(
        bottom: heldHeight != null
            ? math.max(heldHeight!, actualBottom)
            : actualBottom,
      ),
      child: child,
    );
  }
}
