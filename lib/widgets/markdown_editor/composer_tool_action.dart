import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';

enum ComposerToolGroup {
  format,
  insert,
  paragraph,
  typography,
  media,
  blocks,
  extensions,
  editing;

  String get label => switch (this) {
    format => S.current.composer_toolsFormat,
    paragraph => S.current.editor_paragraphs,
    typography => S.current.reader_typesetting,
    insert => S.current.composer_toolsInsert,
    media => S.current.editor_mediaGroup,
    blocks => S.current.editor_blocks,
    extensions => S.current.editor_extensions,
    editing => S.current.composer_toolsEditing,
  };
}

class ComposerToolAction {
  const ComposerToolAction({
    required this.label,
    required this.icon,
    required this.run,
    this.id = '',
    this.pinId,
    this.menuSymbol,
    this.quickLabel,
    this.children = const [],
    this.searchText = '',
    this.group = ComposerToolGroup.format,
    this.shortcut,
    this.enabled = true,
    this.active = false,
    this.isPinned,
    this.togglePinned,
  });

  /// 面板与快捷搜索对菜单使用同一套展平规则，固定工具时仍然使用父项。
  static List<ComposerToolAction> leaves(Iterable<ComposerToolAction> items) =>
      [
        for (final item in items)
          if (item.children.isEmpty) item else ...leaves(item.children),
      ];

  String get searchIndex => [
    quickLabel ?? label,
    if (quickLabel != null && quickLabel != label) label,
    searchText,
  ].join(' ').toLowerCase();

  String get keyId => pinId ?? (id.isEmpty ? label : id);
  final String? pinId;
  final IconData? menuSymbol;
  final String id;

  /// 快捷搜索面板展平展示时使用的完整名称（例如「标注 · Note」），
  /// 网格二级页仍展示简洁的 [label]，避免窄单元格截断撞脸。
  final String? quickLabel;
  final List<ComposerToolAction> children;
  final String label;
  final Widget icon;
  final VoidCallback run;
  final String searchText;
  final ComposerToolGroup group;
  final String? shortcut;
  final bool enabled;
  final bool active;
  final bool Function()? isPinned;
  final VoidCallback? togglePinned;
}

/// 富文本 H1/H2/H3 紧凑单色字标，避免三个标题按钮共用相同 H 图标难以区分。
class ComposerHeadingGlyph extends StatelessWidget {
  const ComposerHeadingGlyph(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final color = IconTheme.of(context).color;
    return Text(
      label,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w800,
        height: 1.0,
        letterSpacing: -0.5,
        color: color,
      ),
    );
  }
}
