import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../models/draft.dart';
import '../../theme/theme_style.dart';
import 'composer_island.dart';
import 'composer_workbench.dart';

final _whitespaceRe = RegExp(r'\s+');
final _fenceLineRe = RegExp(r'^\s*(`{3,}|~{3,})');
final _hrLineRe = RegExp(r'^\s*([-*_])(?:\s*\1){2,}\s*$');
final _tableSeparatorRe = RegExp(
  r'^\s*\|?(?:\s*:?-{2,}:?\s*\|)+\s*:?-{2,}:?\s*\|?\s*$',
);
final _bbcodeSummaryRe = RegExp(
  r'^\s*\[details\s*=\s*"([^"]+)"\s*\]\s*$',
  caseSensitive: false,
);
final _bbcodeTagLineRe = RegExp(r'^\s*\[/?[a-z][a-z0-9_-]*(?:=[^\]]*)?\]\s*$');
final _linePrefixRe = RegExp(
  r'^\s*(?:#{1,6}\s+|>\s*|[-*+]\s+\[[ xX]\]\s+|[-*+]\s+|\d+\.\s+)+',
);
final _imageRe = RegExp(r'!\[([^\]]*)\]\([^)]*\)');
final _imageDimensionsRe = RegExp(r'\|[0-9]+x[0-9]+(?:,\s*[0-9]+%)?$');
final _linkRe = RegExp(r'\[([^\]]+)\]\([^)]*\)');
final _inlineCodeRe = RegExp(r'`([^`]+)`');
final _strongRe = RegExp(r'(\*\*|__)(.+?)\1');
final _strikeRe = RegExp(r'~~(.+?)~~');
final _emphasisRe = RegExp(r'(?<!\*)\*(?!\s)(.+?)(?<!\s)\*(?!\*)');
final _htmlTagRe = RegExp(r'<[^>]+>');

/// 提取草稿单行预览：优先显示标题，无标题时将正文清理常见 Markdown 语法后输出可读摘要。
String formatComposerDraftPreview(Draft draft) {
  final title = draft.data.title?.replaceAll(_whitespaceRe, ' ').trim() ?? '';
  if (title.isNotEmpty) return title;
  return _cleanMarkdownPreview(draft.data.reply ?? '');
}

String _cleanMarkdownPreview(String raw) {
  if (raw.trim().isEmpty) return '';

  final segments = <({String text, bool isTable})>[];
  for (final rawLine in raw.split('\n')) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty) continue;
    if (_fenceLineRe.hasMatch(trimmed)) continue;
    if (_hrLineRe.hasMatch(trimmed)) continue;
    if (_tableSeparatorRe.hasMatch(trimmed)) continue;

    final detailsMatch = _bbcodeSummaryRe.firstMatch(trimmed);
    if (detailsMatch != null) {
      final summary = _cleanInlineMarkdown(detailsMatch.group(1) ?? '');
      if (summary.isNotEmpty) {
        segments.add((text: summary, isTable: false));
      }
      continue;
    }
    if (_bbcodeTagLineRe.hasMatch(trimmed)) continue;

    if (trimmed.contains('|') && _looksLikeTableRow(trimmed)) {
      final cells = _extractTableCells(trimmed);
      if (cells.isNotEmpty) {
        segments.add((text: cells.join(' · '), isTable: true));
      }
      continue;
    }

    final withoutPrefix = trimmed.replaceFirst(_linePrefixRe, '');
    final cleaned = _cleanInlineMarkdown(withoutPrefix);
    if (cleaned.isNotEmpty) {
      segments.add((text: cleaned, isTable: false));
    }
  }

  if (segments.isEmpty) return '';

  final buffer = StringBuffer();
  for (var i = 0; i < segments.length; i++) {
    if (i > 0) {
      final joinWithDot = segments[i - 1].isTable && segments[i].isTable;
      buffer.write(joinWithDot ? ' · ' : ' ');
    }
    buffer.write(segments[i].text);
  }
  return buffer.toString().replaceAll(_whitespaceRe, ' ').trim();
}

bool _looksLikeTableRow(String trimmed) {
  if (trimmed.startsWith('|') || trimmed.endsWith('|')) return true;
  return '|'.allMatches(trimmed).length >= 2;
}

List<String> _extractTableCells(String line) {
  var body = line.trim();
  if (body.startsWith('|')) body = body.substring(1);
  if (body.endsWith('|')) body = body.substring(0, body.length - 1);
  final cells = <String>[];
  for (final cell in body.split('|')) {
    final cleaned = _cleanInlineMarkdown(cell);
    if (cleaned.isNotEmpty) cells.add(cleaned);
  }
  return cells;
}

String _cleanInlineMarkdown(String text) {
  var out = text;
  out = out.replaceAllMapped(_imageRe, (match) {
    final alt = (match.group(1) ?? '')
        .replaceFirst(_imageDimensionsRe, '')
        .trim();
    return alt;
  });
  out = out.replaceAllMapped(_linkRe, (match) => match.group(1) ?? '');
  out = out.replaceAllMapped(_inlineCodeRe, (match) => match.group(1) ?? '');
  out = out.replaceAllMapped(_strongRe, (match) => match.group(2) ?? '');
  out = out.replaceAllMapped(_strikeRe, (match) => match.group(1) ?? '');
  out = out.replaceAllMapped(_emphasisRe, (match) => match.group(1) ?? '');
  out = out.replaceAll(_htmlTagRe, ' ');
  return out.replaceAll(_whitespaceRe, ' ').trim();
}

/// 编辑器未发送草稿恢复提示卡。
///
/// - 移动端：独立悬浮在底部工具岛上方，采用实色表面与 36dp 触控按钮。
/// - 桌面端：底部居中浮岛（与桌面工具栏同源的 [ComposerIsland] 材质），
///   保留完整双行信息层级（「未发送的草稿」+ 摘要）与明确的「丢弃」「恢复」按钮。
class ComposerDraftRestoreBanner extends StatelessWidget {
  const ComposerDraftRestoreBanner({
    super.key,
    required this.draft,
    required this.onRestore,
    required this.onDiscard,
    required this.desktop,
    this.bannerKey,
    this.restoreKey,
    this.discardKey,
  });

  final Draft draft;
  final VoidCallback onRestore;
  final VoidCallback onDiscard;
  final bool desktop;
  final Key? bannerKey;
  final Key? restoreKey;
  final Key? discardKey;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final preview = formatComposerDraftPreview(draft);
    final buttonShape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(9999),
    );
    final buttonHeight = desktop ? 34.0 : 36.0;
    final buttonFontSize = desktop ? 13.0 : 13.5;

    final content = ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: ComposerWorkbench.bannerRowHeight,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
        child: Row(
          children: [
            DecoratedBox(
              decoration: ShapeDecoration(
                color: colorScheme.secondaryContainer.withValues(
                  alpha: isDark ? 0.55 : 0.85,
                ),
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(10),
                ),
              ),
              child: SizedBox.square(
                dimension: 34,
                child: AppIcon(
                  AppIcons.history,
                  size: 18,
                  color: context.emphasis.accent,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: preview.isNotEmpty
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.l10n.createTopic_draftBannerTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            height: 1.2,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colorScheme.onSurface,
                            fontWeight: FontWeight.w600,
                            height: 1.25,
                          ),
                        ),
                      ],
                    )
                  : Text(
                      context.l10n.createTopic_draftBannerTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
            ),
            const SizedBox(width: 8),
            FluxButton(
              variant: FluxButtonVariant.plain,
              key: discardKey,
              style: FluxButtonStyle.fixed(
                foregroundColor: colorScheme.onSurfaceVariant,
                target: FluxDensity.compact,
                minimumSize: Size(0, buttonHeight),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 0,
                ),
                shape: buttonShape,
                textStyle: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w500,
                  fontSize: buttonFontSize,
                ),
              ),
              onPressed: onDiscard,
              child: Text(context.l10n.common_discard),
            ),
            const SizedBox(width: 4),
            FluxButton(
              variant: FluxButtonVariant.tonal,
              key: restoreKey,
              style: FluxButtonStyle.fixed(
                target: FluxDensity.compact,
                minimumSize: Size(0, buttonHeight),
                padding: EdgeInsets.symmetric(
                  horizontal: desktop ? 14 : 16,
                  vertical: 0,
                ),
                shape: buttonShape,
                textStyle: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                  fontSize: buttonFontSize,
                ),
              ),
              onPressed: onRestore,
              child: Text(context.l10n.common_restore),
            ),
          ],
        ),
      ),
    );

    if (desktop) {
      return TextFieldTapRegion(
        child: KeyedSubtree(
          key: bannerKey,
          child: ComposerIsland(
            padding: EdgeInsets.zero,
            radius: kComposerIslandRadius,
            surfaceKey: const ValueKey('composer-draft-island-surface'),
            child: content,
          ),
        ),
      );
    }

    final shadows = context.themeStyle.shadows;
    final cardShape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(kComposerIslandRadius),
      side: shadows
          ? BorderSide.none
          : BorderSide(
              color: colorScheme.outlineVariant.withValues(alpha: 0.45),
              width: 0.6,
            ),
    );

    return FluxSurface(
      key: bannerKey,
      color: colorScheme.surfaceContainerHigh,
      shape: cardShape,
      elevation: shadows ? 2 : 0,
      shadowColor: FluxSwatches.black.withValues(alpha: isDark ? 0.3 : 0.12),
      clipBehavior: Clip.antiAlias,
      child: content,
    );
  }
}
