import 'dart:async';

import 'package:chat_bottom_container/constants.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/s.dart';
import '../../../models/emoji.dart';
import '../../../providers/theme_provider.dart';
import '../../../utils/emoji_shortcodes.dart';
import '../../../utils/dialog_utils.dart';
import '../../../utils/platform_utils.dart';
import '../../common/emoji_text_editing_controller.dart';
import '../../markdown_editor/composer_panel_height.dart';
import '../inline_emoji_panel.dart';

const int _maxVisibleLength = 16;
const int _counterThreshold = 12;

void _insertEmojiShortcode(EmojiTextEditingController controller, Emoji emoji) {
  final text = controller.text;
  final selection = normalizeEmojiShortcodeSelection(
    text,
    controller.selection,
    expandSelection: true,
    preferEnd: true,
  );
  final shortcode = ':${emoji.name}:';
  final start = selection.isValid ? selection.start : text.length;
  final end = selection.isValid ? selection.end : text.length;
  controller.value = TextEditingValue(
    text: text.replaceRange(start, end, shortcode),
    selection: TextSelection.collapsed(offset: start + shortcode.length),
  );
}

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
Future<BoostInputResult?> showBoostInputSheet(
  BuildContext context, {
  bool canReply = true,
}) {
  return showAppBottomSheet<BoostInputResult>(
    context: context,
    isScrollControlled: true,
    backgroundColor: FluxSwatches.transparent,
    builder: (ctx) => _BoostInputSheet(canReply: canReply),
  );
}

class _BoostInputSheet extends ConsumerStatefulWidget {
  const _BoostInputSheet({required this.canReply});

  final bool canReply;

  @override
  ConsumerState<_BoostInputSheet> createState() => _BoostInputSheetState();
}

class _BoostInputSheetState extends ConsumerState<_BoostInputSheet>
    with WidgetsBindingObserver {
  final _controller = EmojiTextEditingController();
  final _focusNode = FocusNode();
  // 默认展开表情面板，避免浮层过小
  bool _showEmojiPanel = true;
  bool _returningToKeyboard = false;
  Orientation? _orientation;
  double _lastKeyboardHeight = 0;
  Timer? _keyboardSettleTimer;
  Timer? _keyboardReturnTimer;
  bool _normalizingSelection = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_normalizeSelectionIfNeeded);
    if (PlatformUtils.isMobile) WidgetsBinding.instance.addObserver(this);
  }

  String get _heightKey => _orientation == Orientation.portrait
      ? ChatBottomContainerPrefKey.keyboardHeightPortrait
      : ChatBottomContainerPrefKey.keyboardHeightLandscape;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!PlatformUtils.isMobile) return;
    final orientation = MediaQuery.orientationOf(context);
    if (_orientation == orientation) return;
    _orientation = orientation;
    _keyboardSettleTimer?.cancel();
    _keyboardReturnTimer?.cancel();
    _returningToKeyboard = false;
    _lastKeyboardHeight =
        ref.read(sharedPreferencesProvider).getDouble(_heightKey) ?? 0;
  }

  // 只记录本输入框的停靠键盘终态。收键盘的逐帧变化不应触发表情网格重建。
  @override
  void didChangeMetrics() {
    _keyboardSettleTimer?.cancel();
    if (_showEmojiPanel || !_focusNode.hasFocus) return;
    final view = View.of(context);
    final height = view.viewInsets.bottom / view.devicePixelRatio;
    if (!isComposerDockedKeyboardHeight(height)) return;
    _keyboardSettleTimer = Timer(const Duration(milliseconds: 180), () {
      if (_showEmojiPanel || !_focusNode.hasFocus) return;
      if (_returningToKeyboard) _finishKeyboardReturn();
      _lastKeyboardHeight = height;
      final prefs = ref.read(sharedPreferencesProvider);
      if (prefs.getDouble(_heightKey) != height) {
        unawaited(prefs.setDouble(_heightKey, height));
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _keyboardSettleTimer?.cancel();
    _keyboardReturnTimer?.cancel();
    _controller.removeListener(_normalizeSelectionIfNeeded);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  int get _visibleLength {
    return visibleLengthWithEmojiShortcodes(_controller.text);
  }

  bool _canSubmit(int length) =>
      _controller.text.trim().isNotEmpty &&
      (length <= _maxVisibleLength || widget.canReply);

  void _handleSubmit() {
    final length = _visibleLength;
    if (!_canSubmit(length)) return;
    final raw = _controller.text.trim();
    Navigator.pop(
      context,
      length > _maxVisibleLength
          ? BoostInputReplyResult(raw)
          : BoostInputBoostResult(raw),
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
    setState(() => _insertEmojiShortcode(_controller, emoji));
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
    keyboardHeight: _lastKeyboardHeight,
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
        (_lastKeyboardHeight == 0 ||
            isComposerDockedKeyboardHeight(_lastKeyboardHeight));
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
    _keyboardSettleTimer?.cancel();
    setState(() {
      _showEmojiPanel = true;
      if (PlatformUtils.isMobile) {
        final view = View.of(context);
        final inset = view.viewInsets.bottom / view.devicePixelRatio;
        // 交接中途反向切换时，沿用面板原高度，避免锁到半开的键盘。
        if (!_returningToKeyboard &&
            isComposerDockedKeyboardHeight(inset) &&
            inset > _lastKeyboardHeight) {
          _lastKeyboardHeight = inset;
        }
        _focusNode.requestFocus();
      } else {
        _focusNode.unfocus();
      }
      _returningToKeyboard = false;
    });
  }

  // 填充样式已有底色，轻描边即可。用户选择的描边和下划线样式保持原状。
  FluxInputStyle _fieldTheme(BuildContext context) {
    final style = FluxInputTheme.of(context);
    final border = style.focusedBorder;
    if (style.filled != true ||
        border == null ||
        MediaQuery.highContrastOf(context)) {
      return style;
    }
    final side = border.borderSide;
    return style.copyWith(
      focusedBorder: border.copyWith(
        borderSide: side.copyWith(
          width: 1,
          color: side.color.withValues(alpha: .55),
        ),
      ),
    );
  }

  Widget _buildField(
    BuildContext context,
    int length,
    bool convert,
    Color fill,
  ) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final l = context.l10n;
    final showCounter = length >= _counterThreshold && !convert;
    return FluxInputTheme(
      data: _fieldTheme(context),
      child: FluxInputShell(
        radius: 22,
        color: fill,
        child: Row(
          children: [
            FluxIconButton(
              onPressed: _toggleEmojiPanel,
              label: _showEmojiPanel
                  ? l.topicDetail_quickReplyKeyboard
                  : l.topicDetail_quickReplyEmoji,
              icon: AppIcon(
                _showEmojiPanel ? AppIcons.keyboard : AppIcons.smile,
              ),
              iconSize: 22,
              color: colors.onSurfaceVariant,
              density: FluxDensity.compact,
              constraints: const BoxConstraints.tightFor(width: 44, height: 44),
            ),
            Expanded(
              child: FluxTextField(
                controller: _controller,
                focusNode: _focusNode,
                readOnly: _showEmojiPanel && PlatformUtils.isMobile,
                showCursor: true,
                inputFormatters: const [EmojiShortcodeDeleteFormatter()],
                style: theme.textTheme.bodyMedium,
                textInputAction: TextInputAction.send,
                decoration: FluxInputDecoration(
                  isDense: true,
                  contentPadding: const EdgeInsetsDirectional.fromSTEB(
                    2,
                    10,
                    14,
                    10,
                  ),
                  hintText: l.boost_inputHint,
                  hintStyle: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant.withValues(alpha: .7),
                  ),
                  suffixText: showCounter ? '$length/$_maxVisibleLength' : null,
                  suffixStyle: theme.textTheme.labelSmall?.copyWith(
                    color: length > _maxVisibleLength
                        ? colors.error
                        : length == _maxVisibleLength
                        ? colors.primary
                        : colors.onSurfaceVariant,
                  ),
                ),
                onChanged: (_) => setState(() {}),
                onEditingComplete: () {},
                onSubmitted: (_) => _handleSubmit(),
                onTap: () {
                  if (PlatformUtils.isMobile) _switchToKeyboard();
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final panelHeight = _emojiPanelHeight(
      MediaQuery.viewPaddingOf(context).bottom,
    );
    final length = _visibleLength;
    final convert = length > _maxVisibleLength && widget.canReply;
    final submit = _canSubmit(length) ? _handleSubmit : null;
    final fill = theme.colorScheme.surfaceContainerHighest.withValues(
      alpha: .4,
    );
    final l = context.l10n;
    return FluxInputSheet(
      panel: _showEmojiPanel
          ? InlineEmojiPanel(
              height: panelHeight,
              deleteInHeader: true,
              onEmojiSelected: _insertEmoji,
              onDelete: _controller.text.isEmpty ? null : _deleteBackward,
            )
          : null,
      heldHeight: _returningToKeyboard ? panelHeight : null,
      onHandoffComplete: _returningToKeyboard ? _finishKeyboardReturn : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        child: Row(
          children: [
            Expanded(child: _buildField(context, length, convert, fill)),
            const SizedBox(width: FluxSpacing.small),
            if (convert)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * .42,
                ),
                child: FluxButton(
                  onPressed: submit,
                  style: FluxButtonStyle.fixed(
                    density: FluxDensity.compact,
                    minimumSize: const Size(44, 44),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                  ),
                  child: Text(l.boost_convertToReply),
                ),
              )
            else
              FluxIconButton(
                onPressed: submit,
                label: l.boost_send,
                icon: AppIcon(AppIcons.boost),
                iconSize: 22,
                variant: FluxButtonVariant.filled,
                style: FluxButtonStyle.fixed(
                  density: FluxDensity.compact,
                  fixedSize: const Size.square(44),
                  shape: theme.shapes.circle() as OutlinedBorder,
                  disabledBackgroundColor: fill,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
