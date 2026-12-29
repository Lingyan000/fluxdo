import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:pangutext/pangutext.dart';

import '../../models/category.dart';
import '../../services/discourse_cache_manager.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/font_awesome_helper.dart';
import '../../utils/url_helper.dart';
import '../../utils/platform_utils.dart';
import '../common/category_selection_sheet.dart';
import '../common/tag_selection_sheet.dart';
import '../common/topic_badges.dart';
import '../markdown_editor/composer_page_chrome.dart';
import '../../../../../l10n/s.dart';
import '../../utils/color_utils.dart';

/// 话题编辑器辅助函数和 Widgets
/// 用于 CreateTopicPage 和 EditTopicPage 的公共逻辑

// ============================================================================
// 文本处理辅助类
// ============================================================================

/// 智能列表续行处理器
class SmartListHandler {
  String _previousText = '';

  /// 处理文本变化，实现智能列表续行
  /// 返回 true 如果已处理（调用者应该 return）
  bool handleTextChange(TextEditingController controller) {
    final currentText = controller.text;
    final selection = controller.selection;

    // 只在文本增加时处理
    if (currentText.length <= _previousText.length) {
      _previousText = currentText;
      return false;
    }

    if (!selection.isValid || selection.start <= 0) {
      _previousText = currentText;
      return false;
    }

    // 检查是否刚输入换行符
    if (currentText[selection.start - 1] != '\n') {
      _previousText = currentText;
      return false;
    }

    // 找到上一行的开始位置
    int prevLineStart = selection.start - 2;
    if (prevLineStart < 0) {
      _previousText = currentText;
      return false;
    }

    // 向前查找上一行的开始
    while (prevLineStart > 0 && currentText[prevLineStart - 1] != '\n') {
      prevLineStart--;
    }

    // 提取上一行的内容
    final prevLine = currentText.substring(prevLineStart, selection.start - 1);

    // 检测无序列表
    final unorderedMatch = RegExp(r'^(\s*)([-*+])\s+(.*)$')
        .firstMatch(prevLine);
    if (unorderedMatch != null) {
      final indent = unorderedMatch.group(1)!;
      final marker = unorderedMatch.group(2)!;
      final content = unorderedMatch.group(3)!;

      if (content.isEmpty) {
        // 空列表项，移除列表标记
        final newText = currentText.replaceRange(
          prevLineStart,
          selection.start,
          '\n',
        );
        _previousText = newText;
        controller.value = TextEditingValue(
          text: newText,
          selection: TextSelection.collapsed(offset: prevLineStart + 1),
        );
      } else {
        // 非空列表项，添加新的列表标记
        final prefix = '$indent$marker ';
        final newText = currentText.replaceRange(
          selection.start,
          selection.start,
          prefix,
        );
        _previousText = newText;
        controller.value = TextEditingValue(
          text: newText,
          selection: TextSelection.collapsed(
            offset: selection.start + prefix.length,
          ),
        );
      }
      return true;
    }

    // 检测有序列表
    final orderedMatch = RegExp(r'^(\s*)(\d+)\.\s+(.*)$').firstMatch(prevLine);
    if (orderedMatch != null) {
      final indent = orderedMatch.group(1)!;
      final number = int.parse(orderedMatch.group(2)!);
      final content = orderedMatch.group(3)!;

      if (content.isEmpty) {
        // 空列表项，移除列表标记
        final newText = currentText.replaceRange(
          prevLineStart,
          selection.start,
          '\n',
        );
        _previousText = newText;
        controller.value = TextEditingValue(
          text: newText,
          selection: TextSelection.collapsed(offset: prevLineStart + 1),
        );
      } else {
        // 非空列表项，添加新的列表标记（数字递增）
        final prefix = '$indent${number + 1}. ';
        final newText = currentText.replaceRange(
          selection.start,
          selection.start,
          prefix,
        );
        _previousText = newText;
        controller.value = TextEditingValue(
          text: newText,
          selection: TextSelection.collapsed(
            offset: selection.start + prefix.length,
          ),
        );
      }
      return true;
    }

    _previousText = currentText;
    return false;
  }

  /// 更新前一次文本（用于其他处理后同步状态）
  void updatePreviousText(String text) {
    _previousText = text;
  }

  String get previousText => _previousText;
}

/// Pangu 空格处理器
class PanguSpacingHandler {
  final Pangu _pangu = Pangu();
  bool _isApplying = false;

  bool get isApplying => _isApplying;

  /// 自动应用 Pangu 空格（在文本变化时调用）
  /// 返回 true 如果已处理
  bool autoApply(
    TextEditingController controller,
    void Function(String) updatePreviousText,
  ) {
    if (_isApplying) return false;

    final currentText = controller.text;
    final selection = controller.selection;

    if (currentText.isEmpty || !selection.isValid) return false;

    // 如果正在输入法组合中，不处理
    if (controller.value.composing.isValid &&
        !controller.value.composing.isCollapsed) {
      return false;
    }

    final spacedText = _pangu.spacingText(currentText);
    if (spacedText == currentText) return false;

    _isApplying = true;
    final cursor = selection.start.clamp(0, currentText.length);
    final prefix = currentText.substring(0, cursor);
    final newCursor = _pangu.spacingText(prefix).length;
    final clampedCursor = newCursor.clamp(0, spacedText.length);

    controller.value = TextEditingValue(
      text: spacedText,
      selection: TextSelection.collapsed(offset: clampedCursor),
    );
    updatePreviousText(spacedText);
    _isApplying = false;
    return true;
  }

  /// 手动应用 Pangu 空格
  void manualApply(
    TextEditingController controller,
    void Function(String) updatePreviousText,
  ) {
    if (_isApplying) return;

    final currentText = controller.text;
    final selection = controller.selection;

    if (currentText.isEmpty || !selection.isValid) return;
    if (controller.value.composing.isValid &&
        !controller.value.composing.isCollapsed) {
      return;
    }

    final spacedText = _pangu.spacingText(currentText);
    if (spacedText == currentText) return;

    _isApplying = true;
    final cursor = selection.start.clamp(0, currentText.length);
    final prefix = currentText.substring(0, cursor);
    final newCursor = _pangu.spacingText(prefix).length;
    final clampedCursor = newCursor.clamp(0, spacedText.length);

    controller.value = TextEditingValue(
      text: spacedText,
      selection: TextSelection.collapsed(offset: clampedCursor),
    );
    updatePreviousText(spacedText);
    _isApplying = false;
  }
}

// ============================================================================
// UI 辅助函数
// ============================================================================

/// 构建颜色点
Widget buildColorDot(Color color, {double size = 8}) {
  return Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

// ============================================================================
// 分类选择器 Widget
// ============================================================================

/// 分类选择触发器
class CategoryTrigger extends StatelessWidget {
  final Category? category;
  final List<Category> categories;
  final ValueChanged<Category> onSelected;

  const CategoryTrigger({
    super.key,
    required this.category,
    required this.categories,
    required this.onSelected,
  });

  Future<void> _showPicker(BuildContext context) async {
    final result = await showAppBottomSheet<Category>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      enableDrag: false,
      backgroundColor: FluxSwatches.transparent,
      builder: (context) => CategorySelectionSheet(
        categories: categories,
        selectedCategory: category,
      ),
    );

    if (result != null) {
      onSelected(result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);

    if (category == null) {
      return FluxSurface(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
        ),
        child: FluxPressable(
          onTap: () => _showPicker(context),
          shape: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(8),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(
                  AppIcons.layers,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                // Flexible+ellipsis:进 AppBar title 等受限宽度场合时
                // 长文案截断不溢出;常规场合 Row(min) 行为不变
                Flexible(
                  child: Text(
                    S.current.topic_selectCategory,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                AppIcon(
                  AppIcons.unfold,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      );
    }

    final color = ColorUtils.category(category!.color, theme);
    FaIconData? faIcon = FontAwesomeHelper.getIcon(category!.icon);
    String? logoUrl = category!.uploadedLogo;

    return FluxSurface(
      color: color.withValues(alpha: 0.1),
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(8),
      ),
      child: FluxPressable(
        onTap: () => _showPicker(context),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
        ),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: ShapeDecoration(
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(8),
              side: BorderSide(color: color.withValues(alpha: 0.3), width: 1),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (faIcon != null)
                FaIcon(faIcon, size: 14, color: color)
              else if (logoUrl != null && logoUrl.isNotEmpty)
                Image(
                  image: discourseImageProvider(
                    UrlHelper.resolveUrlWithCdn(logoUrl),
                  ),
                  width: 16,
                  height: 16,
                  fit: BoxFit.contain,
                  errorBuilder: (context, e, s) => buildColorDot(color),
                )
              else
                buildColorDot(color),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  category!.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              AppIcon(AppIcons.unfold, size: 18, color: color),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// 标签区域 Widget
// ============================================================================

/// 标签选择区域
class TagsArea extends StatelessWidget {
  final Category? selectedCategory;
  final List<String> selectedTags;
  final List<String> allTags;
  final ValueChanged<List<String>> onTagsChanged;

  const TagsArea({
    super.key,
    required this.selectedCategory,
    required this.selectedTags,
    required this.allTags,
    required this.onTagsChanged,
  });

  Future<void> _showPicker(
    BuildContext context,
    List<String> availableTags,
  ) async {
    final minTags = selectedCategory?.minimumRequiredTags ?? 0;
    final result = await showAppBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      enableDrag: false,
      backgroundColor: FluxSwatches.transparent,
      builder: (context) => TagSelectionSheet(
        categoryId: selectedCategory?.id,
        availableTags: availableTags,
        selectedTags: selectedTags,
        maxTags: 5,
        minTags: minTags,
        filterForInput: true,
      ),
    );

    if (result != null) {
      onTagsChanged(result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final minTags = selectedCategory?.minimumRequiredTags ?? 0;
    final currentCount = selectedTags.length;

    // 根据选中的分类过滤可用标签(与 ComposerMetaBar 共用)
    final availableTags = filterAvailableTagsForCategory(
      selectedCategory,
      allTags,
    );

    // 检查标签组要求
    final missingRequirements = <String>[];
    bool isGroupsSatisfied = true;

    if (selectedCategory != null &&
        selectedCategory!.requiredTagGroups.isNotEmpty) {
      if (selectedTags.isEmpty) {
        for (final req in selectedCategory!.requiredTagGroups) {
          isGroupsSatisfied = false;
          missingRequirements.add(
            S.current.topic_tagGroupRequirement(req.name, req.minCount),
          );
        }
      }
    }

    final isSatisfied = currentCount >= minTags && isGroupsSatisfied;

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        ...selectedTags.map(
          (tag) => Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: ShapeDecoration(
              color: theme.colorScheme.surfaceContainerHighest.withValues(
                alpha: 0.3,
              ),
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(6),
                side: BorderSide(
                  color: theme.colorScheme.outline.withValues(alpha: 0.1),
                ),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(
                  AppIcons.tag,
                  size: 14,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text(
                  tag,
                  style: theme.textTheme.bodyMedium?.copyWith(fontSize: 13),
                ),
                const SizedBox(width: 4),
                GestureDetector(
                  onTap: () {
                    final newTags = List<String>.from(selectedTags)
                      ..remove(tag);
                    onTagsChanged(newTags);
                  },
                  child: AppIcon(
                    AppIcons.close,
                    size: 14,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),

        // 添加/编辑标签按钮
        FluxSurface(
          color: FluxSwatches.transparent,
          child: FluxPressable(
            onTap: () => _showPicker(context, availableTags),
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(6),
            ),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: ShapeDecoration(
                color: isSatisfied
                    ? null
                    : theme.colorScheme.errorContainer.withValues(alpha: 0.1),
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(6),
                  side: BorderSide(
                    color: isSatisfied
                        ? theme.colorScheme.outline.withValues(alpha: 0.2)
                        : theme.colorScheme.error.withValues(alpha: 0.5),
                    style: BorderStyle.solid,
                  ),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppIcon(
                    selectedTags.isEmpty ? AppIcons.add : AppIcons.compose,
                    size: 16,
                    color: isSatisfied
                        ? theme.colorScheme.primary
                        : theme.colorScheme.error,
                  ),
                  if (selectedTags.isEmpty || !isSatisfied) ...[
                    const SizedBox(width: 4),
                    Text(
                      _getButtonText(
                        minTags,
                        currentCount,
                        missingRequirements,
                      ),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: isSatisfied
                            ? theme.colorScheme.primary
                            : theme.colorScheme.error,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  String _getButtonText(
    int minTags,
    int currentCount,
    List<String> missingReqs,
  ) {
    if (missingReqs.isNotEmpty) {
      return missingReqs.first;
    }
    if (currentCount < minTags) {
      final remaining = minTags - currentCount;
      return selectedTags.isEmpty
          ? S.current.topic_minTagsRequired(minTags)
          : S.current.topic_remainingTags(remaining);
    }
    return S.current.topic_addTags;
  }
}

// ============================================================================
// composer 底部属性条
// ============================================================================

/// composer 底部属性条(编辑区与工具栏之间):分类 pill + 标签 pill +
/// 字数。元数据常驻可见可改,写作滚动流只留标题+正文。
/// MD3 assist-chip 语汇:细描边小 pill,高 28,全圆角。
class ComposerMetaBar extends StatelessWidget {
  final Category? category;
  final List<Category> categories;
  final ValueChanged<Category> onCategorySelected;

  /// canTagTopics:false 时不显示标签 pill
  final bool showTags;
  final List<String> selectedTags;
  final List<String> allTags;
  final ValueChanged<List<String>> onTagsChanged;

  /// 元数据可编辑权限(编辑页 _canEditMetadata):false 时禁用态展示
  final bool enabled;

  /// 提交未通过后，在对应的选择入口持续显示尚未满足的条件。
  final bool showValidation;

  /// post-voting(问答)开关:站点未装插件时不传(不显示)。
  /// [postVotingLocked] = 分类强制问答(only_post_voting_in_this_category),
  /// 锁定为开、不可点。
  final bool showPostVotingToggle;
  final bool postVotingEnabled;
  final bool postVotingLocked;
  final ValueChanged<bool>? onPostVotingChanged;

  /// 放在编辑页透明顶栏里（仅桌面端）：各选择器合成一块与顶栏一致的
  /// 实色胶囊，内容滚到顶栏下面时随顶栏一起浮起
  final bool floating;

  static const double _floatingHeight = 36;

  const ComposerMetaBar({
    super.key,
    required this.category,
    required this.categories,
    required this.onCategorySelected,
    this.showTags = true,
    required this.selectedTags,
    required this.allTags,
    required this.onTagsChanged,
    this.enabled = true,
    this.showValidation = false,
    this.showPostVotingToggle = false,
    this.postVotingEnabled = false,
    this.postVotingLocked = false,
    this.onPostVotingChanged,
    this.floating = false,
  });

  Future<void> _pickCategory(BuildContext context) async {
    final result = await showAppBottomSheet<Category>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      enableDrag: false,
      backgroundColor: FluxSwatches.transparent,
      builder: (_) => CategorySelectionSheet(
        categories: categories,
        selectedCategory: category,
      ),
    );
    if (context.mounted && result != null) onCategorySelected(result);
  }

  Future<void> _pickTags(BuildContext context) async {
    final result = await showAppBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      enableDrag: false,
      backgroundColor: FluxSwatches.transparent,
      builder: (_) => TagSelectionSheet(
        categoryId: category?.id,
        availableTags: filterAvailableTagsForCategory(category, allTags),
        selectedTags: selectedTags,
        maxTags: 5,
        minTags: category?.minimumRequiredTags ?? 0,
        filterForInput: true,
      ),
    );
    if (context.mounted && result != null) onTagsChanged(result);
  }

  Widget _pill(
    FluxThemeData theme, {
    required List<Widget> children,
    required VoidCallback onTap,
    Color? borderColor,
    String? tooltip,
    bool liveRegion = false,
    Key? key,
  }) {
    final desktop = PlatformUtils.isDesktop;
    if (desktop && floating) {
      // 顶栏里的分类 / 标签共用一块胶囊（见 build），这里只是其中一段；
      // 状态（未选分类、标签不足）由文字与图标颜色表达，不再单独描边
      final segment = FluxPressable(
        key: key,
        onTap: enabled ? onTap : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: _floatingHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(mainAxisSize: MainAxisSize.min, children: children),
          ),
        ),
      );
      final button = tooltip == null
          ? segment
          : FluxTooltip(message: tooltip, child: segment);
      return liveRegion ? Semantics(liveRegion: true, child: button) : button;
    }
    if (!desktop) {
      final pillRadius = (theme.extension<UiShapes>() ?? UiShapes.standard)
          .borderRadius(11);
      final pill = GestureDetector(
        key: key,
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? onTap : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: FluxSurface(
              color: theme.colorScheme.surfaceContainerHighest.withValues(
                alpha: .46,
              ),
              clipBehavior: Clip.antiAlias,
              shape: RoundedSuperellipseBorder(
                borderRadius: pillRadius,
                side: borderColor == null
                    ? BorderSide.none
                    : BorderSide(color: borderColor, width: .8),
              ),
              child: FluxPressable(
                onTap: enabled ? onTap : null,
                shape: RoundedSuperellipseBorder(
                  borderRadius: pillRadius,
                ),
                child: SizedBox(
                  height: 30,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 9),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: children,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      if (tooltip == null) return pill;
      return FluxTooltip(
        message: tooltip,
        excludeFromSemantics: true,
        child: Semantics(
          button: true,
          liveRegion: liveRegion,
          enabled: enabled,
          label: tooltip,
          onTap: enabled ? onTap : null,
          child: ExcludeSemantics(child: pill),
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.symmetric(vertical: desktop ? 4 : 0),
      child: FluxSurface(
        color: desktop
            ? theme.colorScheme.surfaceContainerHighest.withValues(alpha: .22)
            : FluxSwatches.transparent,
        shape: RoundedSuperellipseBorder(
          borderRadius: (theme.extension<UiShapes>() ?? UiShapes.standard)
              .borderRadius(desktop ? 8 : 10),
          side: desktop
              ? BorderSide(
                  width: .6,
                  color:
                      borderColor ??
                      theme.colorScheme.outlineVariant.withValues(alpha: .55),
                )
              : BorderSide.none,
        ),
        child: FluxPressable(
          onTap: onTap,
          shape: RoundedSuperellipseBorder(
            borderRadius: (theme.extension<UiShapes>() ?? UiShapes.standard)
                .borderRadius(desktop ? 8 : 10),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: desktop ? 36 : 48),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: desktop ? 10 : 4),
              child: Row(mainAxisSize: MainAxisSize.min, children: children),
            ),
          ),
        ),
      ),
    );
  }

  int get _missingTags =>
      (category?.minimumRequiredTags ?? 0) - selectedTags.length;

  String? get _categoryError {
    if (!showValidation) return null;
    if (category == null) return S.current.createTopic_selectCategory;
    if (!showTags && _missingTags > 0) {
      return S.current.createTopic_tagsUnavailable;
    }
    return null;
  }

  String? get _tagError => showValidation && _missingTags > 0
      ? S.current.topic_remainingTags(_missingTags)
      : null;

  // 标签组的预提示与 TagsArea 一致，不改变提交时的最低数量判定。
  bool get _tagsSatisfied =>
      _missingTags <= 0 &&
      (selectedTags.isNotEmpty ||
          (category?.requiredTagGroups.isEmpty ?? true));

  // 量宽与绘制走同一份文案，避免已选部分标签时仍按首个标签计算宽度。
  String _tagLabel({bool compact = false}) {
    final error = _tagError;
    if (error != null) {
      return compact
          ? '${selectedTags.length}/${category!.minimumRequiredTags}'
          : error;
    }
    if (selectedTags.isEmpty) {
      if (!_tagsSatisfied) {
        return S.current.topic_minTagsRequired(math.max(1, _missingTags));
      }
      return compact ? S.current.tag_tabTags : S.current.topic_addTags;
    }
    if (!PlatformUtils.isDesktop) {
      return compact ? '${selectedTags.length}' : selectedTags.first;
    }
    final shown = selectedTags.take(2).map((t) => '#$t').join(' ');
    final more = selectedTags.length - 2;
    return more > 0 ? '$shown +$more' : shown;
  }

  Widget _categoryPill(BuildContext context, FluxThemeData theme) {
    final error = _categoryError;
    if (category == null || error != null) {
      final label = error ?? S.current.topic_selectCategory;
      final color = error == null
          ? context.emphasis.accent
          : theme.colorScheme.error;
      return _pill(
        theme,
        key: const ValueKey('composer-category-chip'),
        tooltip: category == null ? label : '${category!.name} · $label',
        liveRegion: error != null,
        onTap: () => _pickCategory(context),
        borderColor: (error == null ? theme.colorScheme.primary : color)
            .withValues(alpha: 0.5),
        children: [
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          AppIcon(AppIcons.unfold, size: 16, color: color),
        ],
      );
    }
    final color = ColorUtils.category(category!.color, theme);
    return _pill(
      theme,
      key: const ValueKey('composer-category-chip'),
      tooltip: category!.name,
      onTap: () => _pickCategory(context),
      children: [
        buildColorDot(color, size: 7),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            category!.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        const SizedBox(width: 2),
        AppIcon(
          AppIcons.unfold,
          size: 16,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ],
    );
  }

  Widget _tagsPill(
    BuildContext context,
    FluxThemeData theme, {
    bool compact = false,
  }) {
    final desktop = PlatformUtils.isDesktop;
    final satisfied = _tagsSatisfied;
    final error = _tagError;

    final label = _tagLabel(compact: compact);
    final color = satisfied
        ? theme.colorScheme.onSurfaceVariant
        : theme.colorScheme.error;

    final tooltip = selectedTags.isEmpty
        ? _tagLabel()
        : '${S.current.tag_tabTags}: ${selectedTags.map((tag) => '#$tag').join(' ')}';
    return _pill(
      theme,
      key: const ValueKey('composer-tags-chip'),
      tooltip: error != null && selectedTags.isNotEmpty
          ? '$error · $tooltip'
          : tooltip,
      liveRegion: error != null,
      onTap: () => _pickTags(context),
      borderColor: satisfied
          ? null
          : theme.colorScheme.error.withValues(alpha: 0.5),
      children: [
        if (desktop) ...[
          AppIcon(AppIcons.tag, size: 14, color: color),
          const SizedBox(width: 6),
        ] else ...[
          AppIcon(
            selectedTags.isEmpty || error != null ? AppIcons.add : AppIcons.tag,
            size: 14,
            color: color,
          ),
          const SizedBox(width: 4),
        ],
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium?.copyWith(color: color),
          ),
        ),
        if (!desktop &&
            !compact &&
            error == null &&
            selectedTags.length > 1) ...[
          const SizedBox(width: 4),
          Text(
            '+${selectedTags.length - 1}',
            style: theme.textTheme.labelMedium?.copyWith(color: color),
          ),
        ],
        if (desktop) ...[
          const SizedBox(width: 6),
          AppIcon(AppIcons.unfold, size: 16, color: color),
        ],
      ],
    );
  }

  Widget _mobileBar(BuildContext context, FluxThemeData theme) => LayoutBuilder(
    builder: (context, bounds) {
      double textWidth(String text, {FontWeight? fontWeight}) {
        final style = fontWeight == null
            ? theme.textTheme.labelMedium
            : theme.textTheme.labelMedium?.copyWith(fontWeight: fontWeight);
        final painter = TextPainter(
          text: TextSpan(text: text, style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        final width = painter.width.ceilToDouble();
        painter.dispose();
        return width;
      }

      // 与 _pill 真实水平内边距（9*2）、描边与图标宽度对齐，避免误判宽度导致提前截断。
      final categoryWidth =
          textWidth(
            category?.name ?? _categoryError ?? S.current.topic_selectCategory,
            fontWeight: category == null ? FontWeight.w600 : FontWeight.w500,
          ) +
          (category == null ? 40.0 : 53.0);
      if (!showTags) {
        return Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: bounds.maxWidth),
            child: _categoryPill(context, theme),
          ),
        );
      }
      const gap = 6.0;
      final error = _tagError;
      final tagWidth =
          textWidth(_tagLabel()) +
          42.0 +
          (error == null && selectedTags.length > 1
              ? textWidth('+${selectedTags.length - 1}') + 4.0
              : 0.0);
      final available = math.max(0.0, bounds.maxWidth - gap);
      final bothFit = categoryWidth + tagWidth <= available;
      if (bothFit) {
        return Row(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: math.max(0.0, available - tagWidth),
              ),
              child: _categoryPill(context, theme),
            ),
            const SizedBox(width: gap),
            Flexible(child: _tagsPill(context, theme)),
          ],
        );
      }
      // 出错时优先显示可操作的提示，为另一侧保留最小点击区域。
      final double tagBudget;
      if (error != null) {
        tagBudget = math.min(tagWidth, math.max(48.0, available - 54));
      } else if (_categoryError != null || categoryWidth <= available * 0.52) {
        tagBudget = math.max(0.0, available - categoryWidth);
      } else if (tagWidth <= available * 0.48) {
        tagBudget = tagWidth;
      } else {
        tagBudget = available * 0.48;
      }
      final compact = error != null
          ? tagBudget < tagWidth
          : tagBudget < 100 * MediaQuery.textScalerOf(context).scale(12) / 12;
      final compactTagWidth = math.max(
        48.0,
        textWidth(_tagLabel(compact: true)) + 42.0,
      );
      final tagMax = compact
          ? math.min(
              available,
              math.max(48.0, math.min(tagBudget, compactTagWidth)),
            )
          : tagBudget;
      final categoryMax = math.max(0.0, available - tagMax);
      return Row(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: categoryMax),
            child: _categoryPill(context, theme),
          ),
          const SizedBox(width: gap),
          Flexible(child: _tagsPill(context, theme, compact: compact)),
        ],
      );
    },
  );

  /// 问答模式 pill:选中态 primary 描边+文字(同分类未选引导色语汇);
  /// 分类强制问答时锁定不可点。
  Widget _postVotingPill(FluxThemeData theme) {
    final active = postVotingEnabled;
    final color = active
        ? theme.colorScheme.primary
        : theme.colorScheme.onSurfaceVariant;
    final pill = _pill(
      theme,
      onTap: postVotingLocked
          ? () {}
          : () => onPostVotingChanged?.call(!active),
      borderColor: active
          ? theme.colorScheme.primary.withValues(alpha: 0.5)
          : null,
      children: [
        AppIcon(AppIcons.votes, size: 14, color: color),
        const SizedBox(width: 4),
        Text(
          S.current.createTopic_postVoting,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelMedium?.copyWith(
            color: color,
            fontWeight: active ? FontWeight.w600 : null,
          ),
        ),
        if (postVotingLocked) ...[
          const SizedBox(width: 2),
          AppIcon(AppIcons.topicClosed, size: 12, color: color),
        ],
      ],
    );
    if (postVotingLocked) return IgnorePointer(child: pill);
    return pill;
  }

  @override
  Widget build(BuildContext context) {
    final desktop = PlatformUtils.isDesktop;
    final base = FluxTheme.of(context);
    final theme = desktop
        ? base.copyWith(
            textTheme: base.textTheme.copyWith(
              labelMedium: base.textTheme.labelMedium?.copyWith(fontSize: 13),
            ),
          )
        : base;
    Widget item(Widget child) =>
        desktop ? Flexible(child: child) : Expanded(child: child);
    final bar = !desktop && !showPostVotingToggle
        ? _mobileBar(context, theme)
        : Row(
            mainAxisSize: desktop ? MainAxisSize.min : MainAxisSize.max,
            children: [
              item(_categoryPill(context, theme)),
              if (showTags) ...[
                if (desktop) const SizedBox(width: 8),
                item(_tagsPill(context, theme)),
              ],
              if (showPostVotingToggle) Flexible(child: _postVotingPill(theme)),
            ],
          );
    if (desktop && floating) {
      final divider = SizedBox(
        height: 16,
        child: FluxDivider.vertical(
          width: 1,
          thickness: 1,
          color: theme.colorScheme.outlineVariant,
        ),
      );
      final segments = [
        Flexible(child: _categoryPill(context, theme)),
        if (showTags) Flexible(child: _tagsPill(context, theme)),
        if (showPostVotingToggle) Flexible(child: _postVotingPill(theme)),
      ];
      final capsule = Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: ComposerBarCapsule(
          height: _floatingHeight,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < segments.length; i++) ...[
                if (i > 0) divider,
                segments[i],
              ],
            ],
          ),
        ),
      );
      if (!enabled) {
        return IgnorePointer(child: Opacity(opacity: 0.6, child: capsule));
      }
      return capsule;
    }
    if (!enabled) {
      return IgnorePointer(child: Opacity(opacity: 0.6, child: bar));
    }
    return bar;
  }
}

/// 按分类的标签白名单/全局标签开关过滤可用标签(TagsArea 与
/// ComposerMetaBar 共用)
List<String> filterAvailableTagsForCategory(
  Category? category,
  List<String> allTags,
) {
  if (category == null) return allTags;
  if (category.allowedTags.isEmpty && category.allowedTagGroups.isEmpty) {
    return allTags;
  }
  return allTags.where((tag) {
    if (category.allowedTags.contains(tag)) return true;
    if (category.allowGlobalTags) return true;
    return false;
  }).toList();
}

// ============================================================================
// 预览模式下的标签展示
// ============================================================================

/// 预览模式下的标签列表
class PreviewTagsList extends StatelessWidget {
  final List<String> tags;

  const PreviewTagsList({super.key, required this.tags});

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: tags
          .map(
            (t) => TagBadge(
              name: t,
              size: const BadgeSize(
                padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                radius: 6,
                iconSize: 12,
                fontSize: 13,
              ),
              backgroundColor: theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: 0.3),
              textStyle: theme.textTheme.bodyMedium?.copyWith(
                fontSize: 13,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          )
          .toList(),
    );
  }
}
