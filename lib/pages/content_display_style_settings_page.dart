import 'package:app_icons/app_icons.dart';

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show
        FluxdoRenderStyle,
        FluxdoTableStyle,
        FluxdoTableWidthMode,
        NodeFactory,
        ParagraphNode,
        TableCellData,
        TableNode,
        TextRun;

import '../widgets/settings/settings_tiles.dart';
import '../widgets/settings/settings_presentation.dart';
import '../widgets/settings/settings_section_header.dart';
import '../l10n/s.dart';
import '../models/content_display_style.dart';
import '../providers/preferences_provider.dart';
import '../utils/responsive.dart';

/// 帖子正文内容展示样式设置页。
///
/// 顶部以真实渲染引擎展示离线示例内容，下方按内容元素分组配置
/// （目前接入表格外观与列宽策略，后续可直接扩展其他正文元素）。
class ContentDisplayStyleSettingsPage extends ConsumerStatefulWidget {
  const ContentDisplayStyleSettingsPage({super.key});

  @override
  ConsumerState<ContentDisplayStyleSettingsPage> createState() =>
      _ContentDisplayStyleSettingsPageState();
}

class _ContentDisplayStyleSettingsPageState
    extends ConsumerState<ContentDisplayStyleSettingsPage> {
  final NodeFactory _previewFactory = NodeFactory();
  Locale? _previewLocale;
  TableNode? _previewTable;

  void _ensurePreviewData(BuildContext context) {
    final locale = Localizations.localeOf(context);
    if (_previewTable != null && _previewLocale == locale) return;
    _previewLocale = locale;
    final l10n = context.l10n;
    _previewTable = TableNode(
      id: 'content_display_preview_table',
      columnCount: 3,
      hasHeader: true,
      rows: [
        [
          TableCellData(
            isHeader: true,
            children: [
              ParagraphNode(
                id: 'p_h0',
                inlines: [TextRun(l10n.contentDisplayStyle_previewColItem)],
              ),
            ],
          ),
          TableCellData(
            isHeader: true,
            children: [
              ParagraphNode(
                id: 'p_h1',
                inlines: [TextRun(l10n.contentDisplayStyle_previewColStatus)],
              ),
            ],
          ),
          TableCellData(
            isHeader: true,
            children: [
              ParagraphNode(
                id: 'p_h2',
                inlines: [TextRun(l10n.contentDisplayStyle_previewColNote)],
              ),
            ],
          ),
        ],
        [
          TableCellData(
            children: [
              ParagraphNode(
                id: 'p_r0c0',
                inlines: [TextRun(l10n.contentDisplayStyle_previewRow1Item)],
              ),
            ],
          ),
          TableCellData(
            children: [
              ParagraphNode(id: 'p_r0c1', inlines: const [TextRun('✓')]),
            ],
          ),
          TableCellData(
            children: [
              ParagraphNode(
                id: 'p_r0c2',
                inlines: [TextRun(l10n.contentDisplayStyle_previewRow1Note)],
              ),
            ],
          ),
        ],
        [
          TableCellData(
            children: [
              ParagraphNode(
                id: 'p_r1c0',
                inlines: [TextRun(l10n.contentDisplayStyle_previewRow2Item)],
              ),
            ],
          ),
          TableCellData(
            children: [
              ParagraphNode(id: 'p_r1c1', inlines: const [TextRun('✓')]),
            ],
          ),
          TableCellData(
            children: [
              ParagraphNode(
                id: 'p_r1c2',
                inlines: [TextRun(l10n.contentDisplayStyle_previewRow2Note)],
              ),
            ],
          ),
        ],
      ],
    );
  }

  void _update(ContentDisplayStyle style) {
    ref.read(preferencesProvider.notifier).setContentDisplayStyle(style);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = FluxTheme.of(context);
    final style = ref.watch(
      preferencesProvider.select((p) => p.contentDisplayStyle),
    );
    _ensurePreviewData(context);

    final inset = SettingsPresentation.pageInsetOf(context);
    final gap = SettingsPresentation.groupGapOf(context);
    Widget buildList(double topInset) => ListView(
      padding: EdgeInsets.fromLTRB(inset, topInset + 12, inset, 12),
      children: [
        Semantics(
          label: l10n.contentDisplayStyle_preview,
          child: _buildPreviewCard(context, theme, style),
        ),
        SizedBox(height: gap),
        SettingsSectionHeader(title: l10n.contentDisplayStyle_tableGroup),
        const SizedBox(height: 8),
        RadioGroup<FluxdoTableStyle>(
          groupValue: style.tableStyle,
          onChanged: (v) {
            if (v != null) _update(style.copyWith(tableStyle: v));
          },
          child: FluxListGroup(
            children: [
              SettingsRadioTile<FluxdoTableStyle>(
                title: l10n.contentDisplayStyle_tableStyleCard,
                description: l10n.contentDisplayStyle_tableStyleCardDesc,
                value: FluxdoTableStyle.card,
              ),
              SettingsRadioTile<FluxdoTableStyle>(
                title: l10n.contentDisplayStyle_tableStyleMinimal,
                description: l10n.contentDisplayStyle_tableStyleMinimalDesc,
                value: FluxdoTableStyle.minimal,
              ),
            ],
          ),
        ),
        SizedBox(height: gap),
        SettingsSectionHeader(title: l10n.contentDisplayStyle_tableWidthGroup),
        const SizedBox(height: 8),
        RadioGroup<FluxdoTableWidthMode>(
          groupValue: style.tableWidthMode,
          onChanged: (v) {
            if (v != null) _update(style.copyWith(tableWidthMode: v));
          },
          child: FluxListGroup(
            children: [
              SettingsRadioTile<FluxdoTableWidthMode>(
                title: l10n.contentDisplayStyle_tableWidthFixed,
                description: l10n.contentDisplayStyle_tableWidthFixedDesc,
                value: FluxdoTableWidthMode.fixed,
              ),
              SettingsRadioTile<FluxdoTableWidthMode>(
                title: l10n.contentDisplayStyle_tableWidthAuto,
                description: l10n.contentDisplayStyle_tableWidthAutoDesc,
                value: FluxdoTableWidthMode.auto,
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),

        Center(
          child: FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: style.isDefault
                ? null
                : () => _update(ContentDisplayStyle.defaults),
            icon: AppIcon(AppIcons.reset),
            child: Text(l10n.contentDisplayStyle_resetDefault),
          ),
        ),
        const SizedBox(height: 24),
      ],
    );

    return SettingsScaffold(
      title: l10n.contentDisplayStyle_title,
      scrollBody: (topInset) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: Breakpoints.maxContentWidth,
          ),
          child: buildList(topInset),
        ),
      ),
    );
  }

  Widget _buildPreviewCard(
    BuildContext context,
    FluxThemeData theme,
    ContentDisplayStyle style,
  ) {
    final existingRenderStyle =
        theme.extension<FluxdoRenderStyle>() ?? FluxdoRenderStyle.standard;
    final previewRenderStyle = existingRenderStyle.copyWith(
      tableStyle: style.tableStyle,
      tableWidthMode: style.tableWidthMode,
    );
    final previewTheme = theme.copyWith(
      extensions: [
        for (final ext in theme.extensions.values)
          if (ext is! FluxdoRenderStyle) ext,
        previewRenderStyle,
      ],
    );

    return FluxListGroup(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: AnimatedSize(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: BlurReplaceSwitcher(
              preset: BlurTransitionPreset.content,
              alignment: Alignment.topCenter,
              layoutBuilder: BlurReplaceSwitcher.topLayoutBuilder,
              child: FluxTheme(
                key: ValueKey<ContentDisplayStyle>(style),
                data: previewTheme,
                child: Builder(
                  builder: (ctx) => _previewFactory.build(ctx, _previewTable!),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
