import 'dart:async';
import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/s.dart';
import '../../../models/emoji.dart';
import '../../../utils/emoji_shortcodes.dart';
import '../../../utils/dialog_utils.dart';
import '../../../utils/platform_utils.dart';
import '../../common/emoji_text_editing_controller.dart';
import '../../markdown_editor/composer_panel_height.dart';
import '../../markdown_editor/emoji_picker.dart';

/// Boost 输入框的提交结果。
sealed class BoostInputResult {
  const BoostInputResult(this.raw);

  final String raw;
}

/// 可见长度在 Boost 限制内，继续创建 Boost。
class BoostInputBoostResult extends BoostInputResult {
  const BoostInputBoostResult(super.raw);
}

/// 可见长度超过 Boost 限制，应转为回复。
class BoostInputReplyResult extends BoostInputResult {
  const BoostInputReplyResult(super.raw);
}

/// 以底部浮层方式显示 Boost 输入框
/// 返回类型化提交结果，用户取消则返回 null
Future<BoostInputResult?> showBoostInputSheet(BuildContext context) {
  return showAppBottomSheet<BoostInputResult>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => const _BoostInputSheet(),
  );
}

class _BoostInputSheet extends ConsumerStatefulWidget {
  const _BoostInputSheet();

  @override
  ConsumerState<_BoostInputSheet> createState() => _BoostInputSheetState();
}

class _BoostInputSheetState extends ConsumerState<_BoostInputSheet> {
  final _controller = EmojiTextEditingController();
  final _focusNode = FocusNode();
  // 默认展开表情面板，避免浮层过小
  bool _showEmojiPanel = true;
  bool _returningToKeyboard = false;
  double? _lastKeyboardHeight;
  Timer? _keyboardReturnTimer;
  bool _normalizingSelection = false;

  static const int _maxVisibleLength = 16;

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

  int get _visibleLength {
    return visibleLengthWithEmojiShortcodes(_controller.text);
  }

  bool get _canSubmit => _controller.text.trim().isNotEmpty;

  bool get _isReplyIntent => _visibleLength > _maxVisibleLength;

  void _handleSubmit() {
    if (!_canSubmit) return;
    final raw = _controller.text.trim();
    Navigator.pop(
      context,
      _isReplyIntent ? BoostInputReplyResult(raw) : BoostInputBoostResult(raw),
    );
  }

  void _normalizeSelectionIfNeeded() {
    if (_normalizingSelection) {
      return;
    }

    final selection = _controller.selection;
    final normalizedSelection = normalizeEmojiShortcodeSelection(
      _controller.text,
      selection,
      preferEnd: true,
    );
    if (normalizedSelection == selection) {
      return;
    }

    _normalizingSelection = true;
    _controller.value = _controller.value.copyWith(
      selection: normalizedSelection,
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

    final newText = text.replaceRange(start, end, shortcode);
    _controller.text = newText;
    _controller.selection = TextSelection.collapsed(
      offset: start + shortcode.length,
    );
    setState(() {});
  }

  /// 退格删除:光标前是完整 :shortcode: 时整体删除,否则删一个字符
  /// (与 EmojiShortcodeDeleteFormatter 的整体删除语义一致 —— 表情
  /// 面板打开时键盘收起,这是唯一的删除途径)。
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final safeBottom = MediaQuery.viewPaddingOf(context).bottom;
    final panelHeight = _emojiPanelHeight(safeBottom);
    final visibleLength = _visibleLength;
    final isReplyIntent = visibleLength > _maxVisibleLength;

    return _BoostKeyboardPadding(
      showEmojiPanel: _showEmojiPanel,
      heldHeight: _returningToKeyboard ? panelHeight : null,
      onHandoffComplete: _returningToKeyboard ? _finishKeyboardReturn : null,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 拖拽指示条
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
          const SizedBox(height: 12),

          // 输入区域
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                // 表情按钮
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
                // 输入框
                Expanded(
                  child: InputFieldShell(
                    radius: 20,
                    color: theme.colorScheme.surfaceContainerHighest.withValues(
                      alpha: 0.4,
                    ),
                    child: TextField(
                      controller: _controller,
                      focusNode: _focusNode,
                      readOnly: _showEmojiPanel && PlatformUtils.isMobile,
                      showCursor: true,
                      inputFormatters: const [EmojiShortcodeDeleteFormatter()],
                      style: theme.textTheme.bodyMedium,
                      textInputAction: TextInputAction.send,
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 10,
                          horizontal: 16,
                        ),
                        hintText: context.l10n.boost_placeholder,
                        hintStyle: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.5,
                          ),
                        ),
                        counterText: '',
                        suffixText: '$visibleLength/$_maxVisibleLength',
                        suffixStyle: theme.textTheme.labelSmall?.copyWith(
                          color: isReplyIntent
                              ? theme.colorScheme.error
                              : theme.colorScheme.onSurfaceVariant.withValues(
                                  alpha: 0.5,
                                ),
                        ),
                      ),
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) => _handleSubmit(),
                      onTap: () {
                        // 移动端：点击输入框时收起表情面板（让虚拟键盘无缝接管）
                        // 桌面端：保持表情面板，因为没有虚拟键盘来填充空间
                        if (_showEmojiPanel && PlatformUtils.isMobile) {
                          _switchToKeyboard();
                        }
                      },
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // 发送按钮
                IconButton(
                  onPressed: _canSubmit ? _handleSubmit : null,
                  tooltip: isReplyIntent
                      ? context.l10n.common_reply
                      : context.l10n.boost_send,
                  icon: Icon(
                    isReplyIntent
                        ? Symbols.reply_rounded
                        : Symbols.send_rounded,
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

          // Emoji 面板(bottomPadding 给底部安全区 + 悬浮退格键留空)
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
                  // 悬浮退格键,仅移动端(面板打开时软键盘收起,没有
                  // 它就无法删除;桌面端焦点常驻输入框,物理退格直接
                  // 可用)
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
                              // 字形视觉重心偏右,向左 1px 光学补偿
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

/// 键盘高度只驱动浮层外侧的留白，输入框与表情网格无需逐帧重建；
/// 表情切回键盘期间按 [heldHeight] 托住高度，直到系统软键盘到达或超时释放。
class _BoostKeyboardPadding extends StatelessWidget {
  const _BoostKeyboardPadding({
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
