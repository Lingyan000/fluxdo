import 'package:app_icons/app_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show PluginBlockKind;
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../../l10n/s.dart';
import 'composer_target.dart';
import 'composer_tool_action.dart';

/// 历史群组时区只读。其他扩展块沿用工具注册的图标、名称和编辑能力。
extension ComposerPlugin on PluginBlockKind {
  ComposerElement? get element => ComposerElement.byId[name];
  IconData get icon => element?.icon ?? Icons.public_rounded;
  String label(AppLocalizations s) => element?.label(s) ?? s.editor_timezones;
}

/// 行内或块级元素的公共定义。旧固定键独立保存，更新搜索词无需迁移用户偏好。
enum ComposerElement {
  table(
    'table',
    Icons.table_chart_outlined,
    group: ComposerToolGroup.insert,
    richPin: 'insert:table',
  ),
  customTable(
    'custom table tsv excel',
    Icons.table_rows_outlined,
    group: ComposerToolGroup.insert,
    richPin: 'insert:custom table tsv excel',
  ),
  codeBlock(
    'code block fence',
    Icons.code_rounded,
    group: ComposerToolGroup.blocks,
    richPin: 'insert:code block fence',
  ),
  inlineMath(
    'inline math latex',
    Icons.functions_rounded,
    group: ComposerToolGroup.insert,
    richPin: 'insert:inline math latex',
    inline: true,
    setting: 'discourse_math_enabled',
  ),
  math(
    'math formula',
    Icons.calculate_outlined,
    group: ComposerToolGroup.blocks,
    richPin: 'insert:math formula',
    setting: 'discourse_math_enabled',
  ),
  hr(
    'divider rule',
    Icons.horizontal_rule_rounded,
    group: ComposerToolGroup.blocks,
    richPin: 'insert:divider rule',
  ),
  details(
    'details collapse',
    Icons.expand_circle_down_outlined,
    group: ComposerToolGroup.blocks,
    richPin: 'insert:details collapse',
    setting: 'details_enabled',
  ),
  blockSpoiler(
    'spoiler',
    Icons.blur_on_rounded,
    group: ComposerToolGroup.blocks,
    richPin: 'insert:spoiler',
    setting: 'spoiler_enabled',
  ),
  quoteCard(
    'quote',
    Icons.format_quote_rounded,
    group: ComposerToolGroup.blocks,
    richPin: 'insert:quote',
  ),
  quoteReply(
    'quote reply',
    Icons.reply_rounded,
    group: ComposerToolGroup.insert,
    richPin: 'insert:quote reply',
  ),
  footnote(
    'footnote',
    Icons.superscript_rounded,
    group: ComposerToolGroup.insert,
    richPin: 'insert:footnote',
    inline: true,
    setting: 'enable_markdown_footnotes',
  ),
  date(
    'date time',
    Icons.event_rounded,
    group: ComposerToolGroup.insert,
    richPin: 'insert:date time',
    inline: true,
    setting: 'discourse_local_dates_enabled',
  ),
  toc(
    'toc',
    Icons.toc_rounded,
    group: ComposerToolGroup.blocks,
    richPin: 'insert:toc',
  ),
  wrap(
    'wrap',
    Icons.data_object_rounded,
    group: ComposerToolGroup.blocks,
    richPin: 'insert:wrap',
  ),
  mermaid(
    'mermaid',
    Icons.account_tree_outlined,
    group: ComposerToolGroup.blocks,
    richPin: 'insert:mermaid',
    setting: 'discourse_mermaid_enabled',
  ),
  imageGrid(
    'image grid',
    Icons.grid_view_rounded,
    group: ComposerToolGroup.media,
    richPin: 'insert:image grid',
  ),
  carousel(
    'image carousel',
    Icons.view_carousel_outlined,
    group: ComposerToolGroup.media,
    richPin: 'insert:image carousel',
  ),
  excerpt(
    'excerpt',
    Icons.short_text_rounded,
    group: ComposerToolGroup.blocks,
    richPin: 'insert:excerpt',
  ),
  event(
    'event',
    Icons.event_available_rounded,
    group: ComposerToolGroup.extensions,
    richPin: 'insert:event',
    setting: 'discourse_post_event_enabled',
  ),
  calendar(
    'calendar',
    Icons.calendar_month_outlined,
    group: ComposerToolGroup.extensions,
    richPin: 'insert:calendar',
    setting: 'calendar_enabled',
  ),
  graphviz(
    'graphviz',
    Icons.hub_outlined,
    group: ComposerToolGroup.extensions,
    richPin: 'insert:graphviz',
    setting: 'discourse_graphviz_enabled',
  ),
  policy(
    'policy',
    Icons.fact_check_outlined,
    group: ComposerToolGroup.extensions,
    richPin: 'insert:policy',
    setting: 'policy_enabled',
  );

  const ComposerElement(
    this.alias,
    this.icon, {
    required this.group,
    this.richPin,
    this.inline = false,
    this.setting,
  });
  static final byId = values.asNameMap();

  final ComposerToolGroup group;
  final String? richPin;
  final String alias;
  final IconData icon;
  final bool inline;
  final String? setting;

  bool get wrapsImages => this == imageGrid || this == carousel;

  String label(AppLocalizations s) => switch (this) {
    table => s.tableViewer_title,
    customTable => s.editor_customTable,
    codeBlock => s.toolPanel_codeBlock,
    inlineMath => s.editor_inlineMath,
    math => s.editor_math,
    hr => s.editor_shortcutHorizontalRule,
    details => s.editor_aiDetailsTitle,
    blockSpoiler => s.editor_blockSpoiler,
    quoteCard => s.editor_quoteCard,
    quoteReply => s.editor_quoteReply,
    footnote => s.editor_footnote,
    date => s.editor_dateTime,
    toc => s.toolPanel_toc,
    wrap => s.editor_wrap,
    mermaid => 'Mermaid',
    imageGrid => s.toolPanel_imageGrid,
    carousel => s.editor_carousel,
    excerpt => s.editor_excerpt,
    event => s.editor_event,
    calendar => s.editor_calendar,
    graphviz => 'Graphviz',
    policy => s.editor_policy,
  };

  bool available(
    ComposerTarget target,
    Map<String, dynamic> settings,
    Map<String, dynamic> user,
  ) {
    final calendarEnabled =
        settings['discourse_events_enabled'] ?? settings['calendar_enabled'];
    if (setting != null &&
        setting != 'calendar_enabled' &&
        settings[setting] == false) {
      return false;
    }
    return switch (this) {
      quoteReply => target.canQuote,
      event =>
        target.canHostEvent &&
            calendarEnabled == true &&
            settings[setting] == true &&
            user['can_create_discourse_post_event'] == true,
      policy => settings[setting] == true && user['can_create_policy'] == true,
      calendar => target.canHostEvent && calendarEnabled == true,
      graphviz => settings[setting] == true,
      _ => true,
    };
  }
}

enum ComposerStyle {
  underline(
    'u',
    MarkKind.underline,
    FontAwesomeIcons.underline,
    Symbols.format_underlined_rounded,
    shortcut: EditorShortcut.underline,
    group: ComposerToolGroup.format,
  ),
  highlight(
    'mark',
    MarkKind.markStyle,
    FontAwesomeIcons.highlighter,
    Symbols.format_ink_highlighter_rounded,
  ),
  keyboardKey(
    'kbd',
    MarkKind.kbd,
    FontAwesomeIcons.keyboard,
    Symbols.keyboard_rounded,
  ),
  superscript(
    'sup',
    MarkKind.superscript,
    FontAwesomeIcons.superscript,
    Symbols.superscript_rounded,
  ),
  subscript(
    'sub',
    MarkKind.subscript,
    FontAwesomeIcons.subscript,
    Symbols.subscript_rounded,
  ),
  small(
    'small',
    MarkKind.smallStyle,
    FontAwesomeIcons.textHeight,
    Symbols.text_decrease_rounded,
  ),
  big(
    'big',
    MarkKind.bigStyle,
    FontAwesomeIcons.textHeight,
    Symbols.text_increase_rounded,
  );

  const ComposerStyle(
    this.tag,
    this.mark,
    this.icon,
    this.menuSymbol, {
    this.shortcut,
    this.group = ComposerToolGroup.typography,
  });
  final ComposerToolGroup group;
  final String tag;
  final MarkKind mark;
  final FaIconData icon;
  final IconData menuSymbol;
  final EditorKeyBinding? shortcut;
  String label(AppLocalizations s) => switch (this) {
    underline => s.editor_shortcutUnderline,
    highlight => s.editor_highlight,
    keyboardKey => s.editor_keyboardKey,
    superscript => s.editor_superscript,
    subscript => s.editor_subscript,
    small => s.editor_small,
    big => s.editor_big,
  };
}
