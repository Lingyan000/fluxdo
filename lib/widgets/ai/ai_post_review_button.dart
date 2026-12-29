import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:ai_model_manager/ai_model_manager.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:popover/popover.dart';

import '../../l10n/s.dart';
import '../../providers/ai_post_review_provider.dart';
import '../../providers/preferences_provider.dart';
import '../../services/ai_post_review_service.dart';
import '../../services/toast_service.dart';
import '../../utils/dialog_utils.dart';
import 'ai_model_select_sheet.dart';

class AiPostReviewInputSnapshot {
  const AiPostReviewInputSnapshot({
    required this.target,
    required this.title,
    required this.content,
    required this.categoryName,
    required this.categoryDescription,
    required this.tags,
  });

  final AiPostReviewTarget target;
  final String? title;
  final String content;
  final String? categoryName;
  final String? categoryDescription;
  final List<String> tags;

  bool get hasContent => content.trim().isNotEmpty;

  bool hasSameSignature(AiPostReviewInputSnapshot other) {
    return signature == other.signature;
  }

  String get signature {
    final normalizedTags =
        tags
            .map(_normalize)
            .where((tag) => tag.isNotEmpty)
            .toList(growable: false)
          ..sort();
    return [
      target.name,
      _normalize(title),
      _normalizeContent(content),
      _normalize(categoryName),
      _normalize(categoryDescription),
      normalizedTags.join(','),
    ].join('\u001f');
  }

  static String _normalize(String? value) {
    return (value ?? '').trim().replaceAll(RegExp(r'\s+'), ' ');
  }

  static String _normalizeContent(String value) {
    return value.replaceAll(RegExp(r'\r\n?'), '\n').trim();
  }
}

class _CachedAiPostReview {
  const _CachedAiPostReview({
    required this.result,
    required this.snapshot,
    required this.modelLabel,
    required this.modelKey,
  });

  final AiPostReviewResult result;
  final AiPostReviewInputSnapshot snapshot;
  final String modelLabel;
  final String modelKey;
}

enum _ChangedContentAction { reviewCurrent, viewLast }

class AiPostReviewButton extends ConsumerStatefulWidget {
  const AiPostReviewButton({
    super.key,
    required this.titleBuilder,
    required this.contentBuilder,
    required this.target,
    this.enabled = true,
    this.categoryNameBuilder,
    this.categoryDescriptionBuilder,
    this.tagsBuilder,
    this.builder,
  });

  final String? Function() titleBuilder;
  final String Function() contentBuilder;
  final AiPostReviewTarget target;
  final bool enabled;
  final String? Function()? categoryNameBuilder;
  final String? Function()? categoryDescriptionBuilder;
  final List<String> Function()? tagsBuilder;

  /// 自定义外形:非空时不渲染默认 TextButton,由宿主决定形态(如收进
  /// AppBar ⋯ 溢出菜单 —— 审核结果 popover 会锚定在 builder 产出的
  /// widget 上)。trigger == null 表示当前不可触发:功能关闭
  /// (且 isReviewing 为 false)/ 审核进行中 / enabled=false。
  final Widget Function(
    BuildContext anchorContext,
    bool isReviewing,
    VoidCallback? trigger,
  )?
  builder;

  @override
  ConsumerState<AiPostReviewButton> createState() => _AiPostReviewButtonState();
}

class _AiPostReviewButtonState extends ConsumerState<AiPostReviewButton> {
  bool _isReviewing = false;
  _CachedAiPostReview? _cachedReview;

  @override
  Widget build(BuildContext context) {
    final enabled = ref.watch(
      preferencesProvider.select((prefs) => prefs.aiPostReviewEnabled),
    );
    if (!enabled) {
      // 自定义外形时仍交给宿主渲染(如菜单项置灰),默认外形直接消失
      final custom = widget.builder;
      if (custom != null) {
        return Builder(
          builder: (anchorContext) => custom(anchorContext, false, null),
        );
      }
      return const SizedBox.shrink();
    }

    return Builder(
      builder: (anchorContext) {
        final trigger = _isReviewing || !widget.enabled
            ? null
            : () => _runReview(anchorContext);
        final custom = widget.builder;
        if (custom != null) {
          return custom(anchorContext, _isReviewing, trigger);
        }
        return FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: trigger,
          child: _isReviewing
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: FluxCircularProgress(
                        size: 36,
                        strokeWidth: 2,
                        color: FluxTheme.of(context).colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(context.l10n.aiPostReview_reviewing),
                  ],
                )
              : Text(context.l10n.aiPostReview_button),
        );
      },
    );
  }

  Future<void> _runReview(
    BuildContext anchorContext, {
    bool forceReview = false,
  }) async {
    final snapshot = _buildSnapshot();
    final selected = ref.read(aiPostReviewSelectedModelProvider);
    final selectedModelKey = selected == null
        ? null
        : buildAiModelKey(selected.provider.id, selected.model.id);
    final cached = _cachedReview;
    if (!forceReview && cached != null) {
      final sameInput = cached.snapshot.hasSameSignature(snapshot);
      final sameModel =
          selectedModelKey != null && cached.modelKey == selectedModelKey;
      if (sameInput && sameModel) {
        unawaited(
          _showReviewResult(
            anchorContext,
            cached,
            isStaleForCurrentInput: false,
          ),
        );
        return;
      }

      final action = await _showChangedContentChoice();
      if (!mounted || !anchorContext.mounted || action == null) return;
      if (action == _ChangedContentAction.viewLast) {
        unawaited(
          _showReviewResult(
            anchorContext,
            cached,
            isStaleForCurrentInput: true,
          ),
        );
        return;
      }
    }

    if (!snapshot.hasContent) {
      ToastService.showInfo(context.l10n.aiPostReview_contentRequired);
      return;
    }

    if (selected == null) {
      ToastService.showInfo(context.l10n.aiPostReview_noAvailableModel);
      return;
    }

    setState(() => _isReviewing = true);
    try {
      final service = ref.read(aiPostReviewServiceProvider);
      final result = await service.review(
        AiPostReviewRequest(
          provider: selected.provider,
          model: selected.model,
          title: snapshot.title,
          content: snapshot.content.trim(),
          target: snapshot.target,
          categoryName: snapshot.categoryName,
          categoryDescription: snapshot.categoryDescription,
          tags: List.unmodifiable(snapshot.tags),
        ),
      );
      if (!mounted) return;
      final nextCache = _CachedAiPostReview(
        result: result,
        snapshot: snapshot,
        modelLabel: _modelLabel(selected),
        modelKey: buildAiModelKey(selected.provider.id, selected.model.id),
      );
      final isStaleForCurrentInput = !snapshot.hasSameSignature(
        _buildSnapshot(),
      );
      setState(() {
        _cachedReview = nextCache;
        _isReviewing = false;
      });
      if (!anchorContext.mounted) return;
      unawaited(
        _showReviewResult(
          anchorContext,
          nextCache,
          isStaleForCurrentInput: isStaleForCurrentInput,
        ),
      );
    } on AiPostReviewException catch (error) {
      if (!mounted) return;
      _showReviewError(error.message, details: error.details);
    } catch (error, stackTrace) {
      if (!mounted) return;
      _showReviewError(
        context.l10n.aiPostReview_failed,
        details: '$error\n$stackTrace',
      );
    } finally {
      if (mounted) setState(() => _isReviewing = false);
    }
  }

  AiPostReviewInputSnapshot _buildSnapshot() {
    return AiPostReviewInputSnapshot(
      target: widget.target,
      title: widget.titleBuilder(),
      content: widget.contentBuilder(),
      categoryName: widget.categoryNameBuilder?.call(),
      categoryDescription: widget.categoryDescriptionBuilder?.call(),
      tags: List.unmodifiable(widget.tagsBuilder?.call() ?? const []),
    );
  }

  String _modelLabel(({AiProvider provider, AiModel model}) selected) {
    final modelName = selected.model.name?.trim().isNotEmpty == true
        ? selected.model.name!.trim()
        : selected.model.id;
    return '${selected.provider.name} / $modelName';
  }

  Future<_ChangedContentAction?> _showChangedContentChoice() {
    return showAppDialog<_ChangedContentAction>(
      context: context,
      builder: (dialogContext) => FluxAlertDialog(
        title: Text(context.l10n.aiPostReview_contentChangedTitle),
        content: Text(context.l10n.aiPostReview_contentChangedDesc),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () =>
                Navigator.pop(dialogContext, _ChangedContentAction.viewLast),
            child: Text(context.l10n.aiPostReview_viewLastResult),
          ),
          FluxButton(
            onPressed: () => Navigator.pop(
              dialogContext,
              _ChangedContentAction.reviewCurrent,
            ),
            child: Text(context.l10n.aiPostReview_reviewCurrent),
          ),
        ],
      ),
    );
  }

  Future<void> _chooseReviewModel(BuildContext anchorContext) async {
    final allModels = ref.read(aiPostReviewAvailableModelsProvider);
    if (allModels.isEmpty) {
      ToastService.showInfo(context.l10n.aiPostReview_noAvailableModel);
      return;
    }

    final current =
        ref.read(aiPostReviewSelectedModelProvider) ?? allModels.first;
    final selected = await showAiModelSelectSheet(
      context: anchorContext,
      allModels: allModels,
      current: current,
      mode: PromptType.text,
    );
    if (!mounted || selected == null) return;

    if (!selected.model.output.contains(Modality.text)) {
      ToastService.showInfo(context.l10n.aiPostReview_chooseTextModel);
      return;
    }

    await ref
        .read(preferencesProvider.notifier)
        .setAiPostReviewModelKey(
          buildAiModelKey(selected.provider.id, selected.model.id),
        );
    if (mounted) {
      setState(() => _cachedReview = null);
    }
  }

  Future<void> _showReviewResult(
    BuildContext anchorContext,
    _CachedAiPostReview cached, {
    required bool isStaleForCurrentInput,
  }) {
    final theme = FluxTheme.of(anchorContext);
    return showPopover(
      context: anchorContext,
      bodyBuilder: (popoverContext) => _AiPostReviewPopover(
        cached: cached,
        isStaleForCurrentInput: isStaleForCurrentInput,
        onReviewAgain: () async {
          Navigator.of(popoverContext).pop();
          await Future<void>.delayed(Duration.zero);
          if (!mounted || !anchorContext.mounted) return;
          await _runReview(anchorContext, forceReview: true);
        },
        onChangeModel: () async {
          Navigator.of(popoverContext).pop();
          await Future<void>.delayed(Duration.zero);
          if (!mounted || !anchorContext.mounted) return;
          await _chooseReviewModel(anchorContext);
        },
      ),
      direction: PopoverDirection.bottom,
      style: PopoverStyle(
        arrowStyle: PopoverArrowStyle.triangle,
        arrowHeight: 8,
        arrowWidth: 12,
        backgroundColor: theme.colorScheme.surface,
        barrierColor: FluxSwatches.transparent,
        radius: 8,
        shadow: [
          BoxShadow(
            color: FluxSwatches.black.withValues(alpha: 0.15),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
    );
  }

  void _showReviewError(String message, {String? details}) {
    final messenger = FluxMessenger.maybeOf(context);
    final copyDetailsLabel = context.l10n.aiPostReview_copyDetails;
    final detailsCopiedMessage = context.l10n.aiPostReview_detailsCopied;
    if (messenger == null) {
      ToastService.showInfo(message);
      return;
    }
    messenger
      ..dismissCurrent()
      ..show(
        FluxMessage(
          content: Text(message),
          action: details == null || details.isEmpty
              ? null
              : FluxMessageAction(
                  label: copyDetailsLabel,
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: details));
                    ToastService.showInfo(detailsCopiedMessage);
                  },
                ),
        ),
      );
  }
}

class _AiPostReviewPopover extends StatelessWidget {
  const _AiPostReviewPopover({
    required this.cached,
    required this.isStaleForCurrentInput,
    required this.onReviewAgain,
    required this.onChangeModel,
  });

  final _CachedAiPostReview cached;
  final bool isStaleForCurrentInput;
  final Future<void> Function() onReviewAgain;
  final Future<void> Function() onChangeModel;

  @override
  Widget build(BuildContext context) {
    final result = cached.result;
    final tone = _toneFor(result.level);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360, maxHeight: 500),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _LevelHeader(
              tone: tone,
              levelText: _levelText(context, result.level),
            ),
            const SizedBox(height: 10),
            _ModelInfoRow(
              modelLabel: cached.modelLabel,
              onChangeModel: onChangeModel,
            ),
            if (isStaleForCurrentInput) ...[
              const SizedBox(height: 10),
              _NoticeBox(
                icon: AppIcons.history,
                text: context.l10n.aiPostReview_previousResultNotice,
              ),
            ],
            if (result.usedCachedGuidelines) ...[
              const SizedBox(height: 12),
              _NoticeBox(
                icon: AppIcons.about,
                text: context.l10n.aiPostReview_cachedGuidelines,
              ),
            ],
            const SizedBox(height: 14),
            _SuggestionList(items: result.suggestions, tone: tone),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerRight,
              child: FluxButton(
                variant: FluxButtonVariant.tonal,
                onPressed: onReviewAgain,
                icon: AppIcon(AppIcons.reload, size: 18),
                child: Text(context.l10n.aiPostReview_reviewAgain),
              ),
            ),
          ],
        ),
      ),
    );
  }

  _ReviewTone _toneFor(AiPostReviewLevel level) {
    return switch (level) {
      AiPostReviewLevel.low => _ReviewTone(
        color: const Color(0xFF2E7D32),
        icon: AppIcons.checkCircle,
      ),
      AiPostReviewLevel.medium => _ReviewTone(
        color: const Color(0xFFF57C00),
        icon: AppIcons.error,
      ),
      AiPostReviewLevel.high => _ReviewTone(
        color: const Color(0xFFC62828),
        icon: AppIcons.warning,
      ),
    };
  }

  String _levelText(BuildContext context, AiPostReviewLevel level) {
    return switch (level) {
      AiPostReviewLevel.low => context.l10n.aiPostReview_levelLow,
      AiPostReviewLevel.medium => context.l10n.aiPostReview_levelMedium,
      AiPostReviewLevel.high => context.l10n.aiPostReview_levelHigh,
    };
  }
}

class _ModelInfoRow extends StatelessWidget {
  const _ModelInfoRow({required this.modelLabel, required this.onChangeModel});

  final String modelLabel;
  final Future<void> Function() onChangeModel;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Row(
      children: [
        AppIcon(
          AppIcons.robot,
          size: 16,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            '${context.l10n.aiPostReview_modelPrefix}$modelLabel',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: onChangeModel,
          style: FluxButtonStyle.fixed(
            density: FluxDensity.compact,
            target: FluxDensity.compact,
          ),
          child: Text(context.l10n.aiPostReview_changeModel),
        ),
      ],
    );
  }
}

class _ReviewTone {
  const _ReviewTone({required this.color, required this.icon});

  final Color color;
  final AppIconSpec icon;
}

class _LevelHeader extends StatelessWidget {
  const _LevelHeader({required this.tone, required this.levelText});

  final _ReviewTone tone;
  final String levelText;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: ShapeDecoration(
        color: tone.color.withValues(alpha: 0.10),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
          side: BorderSide(color: tone.color.withValues(alpha: 0.35)),
        ),
      ),
      child: Row(
        children: [
          AppIcon(tone.icon, size: 20, color: tone.color),
          const SizedBox(width: 8),
          Text(
            context.l10n.aiPostReview_levelLabel,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: ShapeDecoration(
              color: tone.color,
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(999),
              ),
            ),
            child: Text(
              levelText,
              style: theme.textTheme.labelMedium?.copyWith(
                color: FluxSwatches.white,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SuggestionList extends StatelessWidget {
  const _SuggestionList({required this.items, required this.tone});

  final List<String> items;
  final _ReviewTone tone;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var index = 0; index < items.length; index++) ...[
          if (index > 0)
            FluxDivider(
              height: 18,
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: tone.color,
                    shape: BoxShape.circle,
                  ),
                  child: Text(
                    '${index + 1}',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: FluxSwatches.white,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FluxSelectableText(
                    items[index],
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _NoticeBox extends StatelessWidget {
  const _NoticeBox({required this.icon, required this.text});

  final AppIconSpec icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: ShapeDecoration(
        color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.6),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppIcon(icon, size: 16, color: theme.colorScheme.onSecondaryContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSecondaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
