import 'package:app_icons/app_icons.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show PluginBlockKind;

import '../../l10n/s.dart';
import 'composer_target.dart';
import 'composer_tool_action.dart';

/// 历史群组时区只读。其他扩展块沿用工具注册的图标、名称和编辑能力。
extension ComposerPlugin on PluginBlockKind {
  ComposerElement? get element => ComposerElement.byId[name];
  AppIconSpec get icon => element?.icon ?? AppIcons.network;
  String label(AppLocalizations s) => element?.label(s) ?? s.editor_timezones;
}

/// 行内或块级元素的公共定义。旧固定键独立保存，更新搜索词无需迁移用户偏好。
enum ComposerElement {
  table('table', group: ComposerToolGroup.insert, richPin: 'insert:table'),
  customTable(
    'custom table tsv excel',
    group: ComposerToolGroup.insert,
    richPin: 'insert:custom table tsv excel',
  ),
  codeBlock(
    'code block fence',
    group: ComposerToolGroup.blocks,
    richPin: 'insert:code block fence',
  ),
  inlineMath(
    'inline math latex',
    group: ComposerToolGroup.insert,
    richPin: 'insert:inline math latex',
    inline: true,
    setting: 'discourse_math_enabled',
  ),
  math(
    'math formula',
    group: ComposerToolGroup.blocks,
    richPin: 'insert:math formula',
    setting: 'discourse_math_enabled',
  ),
  hr(
    'divider rule',
    group: ComposerToolGroup.blocks,
    richPin: 'insert:divider rule',
  ),
  details(
    'details collapse',
    group: ComposerToolGroup.blocks,
    richPin: 'insert:details collapse',
    setting: 'details_enabled',
  ),
  blockSpoiler(
    'spoiler',
    group: ComposerToolGroup.blocks,
    richPin: 'insert:spoiler',
    setting: 'spoiler_enabled',
  ),
  quoteCard('quote', group: ComposerToolGroup.blocks, richPin: 'insert:quote'),
  quoteReply(
    'quote reply',
    group: ComposerToolGroup.insert,
    richPin: 'insert:quote reply',
  ),
  footnote(
    'footnote',
    group: ComposerToolGroup.insert,
    richPin: 'insert:footnote',
    inline: true,
    setting: 'enable_markdown_footnotes',
  ),
  date(
    'date time',
    group: ComposerToolGroup.insert,
    richPin: 'insert:date time',
    inline: true,
    setting: 'discourse_local_dates_enabled',
  ),
  toc('toc', group: ComposerToolGroup.blocks, richPin: 'insert:toc'),
  wrap('wrap', group: ComposerToolGroup.blocks, richPin: 'insert:wrap'),
  mermaid(
    'mermaid',
    group: ComposerToolGroup.blocks,
    richPin: 'insert:mermaid',
    setting: 'discourse_mermaid_enabled',
  ),
  imageGrid(
    'image grid',
    group: ComposerToolGroup.media,
    richPin: 'insert:image grid',
  ),
  carousel(
    'image carousel',
    group: ComposerToolGroup.media,
    richPin: 'insert:image carousel',
  ),
  excerpt(
    'excerpt',
    group: ComposerToolGroup.blocks,
    richPin: 'insert:excerpt',
  ),
  event(
    'event',
    group: ComposerToolGroup.extensions,
    richPin: 'insert:event',
    setting: 'discourse_post_event_enabled',
  ),
  calendar(
    'calendar',
    group: ComposerToolGroup.extensions,
    richPin: 'insert:calendar',
    setting: 'calendar_enabled',
  ),
  graphviz(
    'graphviz',
    group: ComposerToolGroup.extensions,
    richPin: 'insert:graphviz',
    setting: 'discourse_graphviz_enabled',
  ),
  policy(
    'policy',
    group: ComposerToolGroup.extensions,
    richPin: 'insert:policy',
    setting: 'policy_enabled',
  );

  const ComposerElement(
    this.alias, {
    required this.group,
    this.richPin,
    this.inline = false,
    this.setting,
  });
  static final byId = values.asNameMap();

  final ComposerToolGroup group;
  final String? richPin;
  final String alias;

  /// 工具栏、选择菜单、斜杠命令和块操作共用。
  AppIconSpec get icon => switch (this) {
    table => AppIcons.table,
    customTable => AppIcons.tableRows,
    codeBlock => AppIcons.codeBlock,
    inlineMath => AppIcons.formula,
    math => AppIcons.formulaBlock,
    hr => AppIcons.horizontalRule,
    details => AppIcons.details,
    mermaid => AppIcons.flowchart,
    graphviz => AppIcons.graphviz,
    blockSpoiler => AppIcons.blockSpoiler,
    quoteCard => AppIcons.quoteCard,
    quoteReply => AppIcons.reply,
    footnote => AppIcons.footnote,
    date => AppIcons.dateTime,
    calendar => AppIcons.calendar,
    toc => AppIcons.tableOfContents,
    wrap => AppIcons.braces,
    excerpt => AppIcons.article,
    imageGrid => AppIcons.grid,
    carousel => AppIcons.carousel,
    event => AppIcons.calendarDone,
    policy => AppIcons.checklist,
  };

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
    shortcut: EditorShortcut.underline,
    group: ComposerToolGroup.format,
  ),
  highlight('mark', MarkKind.markStyle),
  keyboardKey('kbd', MarkKind.kbd),
  superscript('sup', MarkKind.superscript),
  subscript('sub', MarkKind.subscript),
  small('small', MarkKind.smallStyle),
  big('big', MarkKind.bigStyle);

  const ComposerStyle(
    this.tag,
    this.mark, {
    this.shortcut,
    this.group = ComposerToolGroup.typography,
  });
  final ComposerToolGroup group;
  final String tag;
  final MarkKind mark;
  AppIconSpec get icon => switch (this) {
    underline => AppIcons.underline,
    highlight => AppIcons.highlight,
    keyboardKey => AppIcons.keyboard,
    superscript => AppIcons.superscript,
    subscript => AppIcons.subscript,
    small => AppIcons.textSmall,
    big => AppIcons.textLarge,
  };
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
