import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart';

import '../../l10n/s.dart';
import 'composer_elements.dart';

enum ComposerObjectCommand {
  viewImage,
  previewLivePhoto,
  imageSize,
  imageAlt,
  joinGrid,
  moveOutOfGrid,
  gridMovePrevious,
  gridMoveNext,
  gridLayout,
  splitGrid,
  openLink,
  copyLink,
  removePreview,
  editSource,
  editText,
  editContainer,
  unwrapContainer,
  moveBlockUp,
  moveBlockDown,
}

/// 类型只声明能力；选中、菜单生命周期和通用命令不在各类型里重复实现。
class ComposerObjectAdapter {
  const ComposerObjectAdapter(
    this.label, {
    this.primary,
    this.commands = const [],
  });
  final String label;
  final ComposerObjectCommand? primary;
  final List<ComposerObjectCommand> commands;

  factory ComposerObjectAdapter.forObject(ResolvedEditorObject object) =>
      switch (object.target) {
        EditorImageTarget() => const ComposerObjectAdapter(
          '图片',
          primary: ComposerObjectCommand.viewImage,
          commands: [
            ComposerObjectCommand.imageSize,
            ComposerObjectCommand.imageAlt,
            ComposerObjectCommand.joinGrid,
          ],
        ),
        EditorGridImageTarget() => ComposerObjectAdapter(
          ((object.block as IslandBlock).node as ImageGridNode).mode ==
                  ImageGridMode.carousel
              ? '轮播图片'
              : '网格图片',
          primary: ComposerObjectCommand.viewImage,
          commands: [
            ComposerObjectCommand.imageAlt,
            ComposerObjectCommand.moveOutOfGrid,
            ComposerObjectCommand.gridMovePrevious,
            ComposerObjectCommand.gridMoveNext,
          ],
        ),
        EditorContainerTarget() => ComposerObjectAdapter(
          composerContainerLabel(object.frame!),
          primary: object.frame is DetailsFrame || object.frame is CalloutFrame
              ? ComposerObjectCommand.editContainer
              : null,
          commands: const [
            ComposerObjectCommand.unwrapContainer,
            ComposerObjectCommand.moveBlockUp,
            ComposerObjectCommand.moveBlockDown,
          ],
        ),
        EditorBlockTarget() => _blockAdapter(
          object.block,
          copyable: object.canCopy,
        ),
      };

  static ComposerObjectAdapter _blockAdapter(
    EditorBlock block, {
    required bool copyable,
  }) {
    const moveCommands = [
      ComposerObjectCommand.moveBlockUp,
      ComposerObjectCommand.moveBlockDown,
    ];
    final label = composerBlockLabel(block);
    if (block is TextBlock) {
      return ComposerObjectAdapter(
        label,
        primary: ComposerObjectCommand.editText,
        commands: moveCommands,
      );
    }
    final node = (block as IslandBlock).node;
    if (node is VideoNode && node.livePhoto) {
      return ComposerObjectAdapter(
        label,
        primary: ComposerObjectCommand.previewLivePhoto,
        commands: [
          if (copyable) ComposerObjectCommand.editSource,
          ...moveCommands,
        ],
      );
    }
    if (node is ImageGridNode) {
      return ComposerObjectAdapter(
        label,
        commands: const [
          ComposerObjectCommand.gridLayout,
          ComposerObjectCommand.splitGrid,
          ComposerObjectCommand.moveBlockUp,
          ComposerObjectCommand.moveBlockDown,
        ],
      );
    }
    final editable =
        copyable &&
        node is! HorizontalRuleNode &&
        node is! BlankLineNode &&
        (node is! PluginBlockNode || node.kind.element != null);
    if (composerObjectLink(node) != null) {
      final isPreviewCard =
          node is OneboxNode || node is QuoteCardNode || node is LazyVideoNode;
      return ComposerObjectAdapter(
        label,
        primary: ComposerObjectCommand.openLink,
        commands: [
          if (isPreviewCard) ComposerObjectCommand.copyLink,
          if (isPreviewCard) ComposerObjectCommand.removePreview,
          if (editable) ComposerObjectCommand.editSource,
          ...moveCommands,
        ],
      );
    }
    return ComposerObjectAdapter(
      label,
      primary: editable ? ComposerObjectCommand.editSource : null,
      commands: moveCommands,
    );
  }
}

String composerContainerLabel(ContainerFrame frame) => switch (frame) {
  QuoteFrame() => '引用',
  QuoteCardFrame() => '引用卡片',
  TocFrame() => ComposerElement.toc.label(S.current),
  ExcerptFrame() => S.current.editor_excerpt,
  SpoilerFrame() => '剧透块',
  DetailsFrame() => '折叠详情',
  CalloutFrame() => '提示框',
};

/// 穷尽节点类型，新增节点时必须明确名称和能力，不能悄悄落入“内容块”。
String composerBlockLabel(EditorBlock block) => switch (block) {
  TextBlock(:final kind) => switch (kind) {
    TextBlockKind.paragraph => '段落',
    TextBlockKind.heading => '标题',
    TextBlockKind.listItem => '列表项',
  },
  IslandBlock(:final node) => switch (node) {
    ParagraphNode() => '段落',
    HeadingNode() => '标题',
    ListNode() => '列表',
    BlockquoteNode() => '引用',
    HorizontalRuleNode() => '分隔线',
    BlankLineNode() => '空行',
    PluginBlockNode(:final kind) => kind.label(S.current),
    CodeBlockNode(graphvizEngine: != null) => 'Graphviz',
    CodeBlockNode(:final isMermaid) => isMermaid ? 'Mermaid' : '代码块',
    QuoteCardNode() => '引用卡片',
    SpoilerBlockNode() => '剧透块',
    OneboxNode() => '链接卡片',
    CalloutNode() => '提示框',
    DetailsNode() => '折叠详情',
    ImageGridNode(:final mode) =>
      mode == ImageGridMode.carousel ? '图片轮播' : '图片网格',
    FootnotesSectionNode() => '脚注',
    LazyVideoNode() => '视频卡片',
    IframeNode() => '嵌入内容',
    VideoNode(:final livePhoto) => livePhoto ? S.current.livePhoto_label : '视频',
    AudioNode(:final voice) => voice ? '语音' : '音频',
    TableNode() => '表格',
    PolicyNode() => '确认内容',
    MathBlockNode() => '公式',
    SvgNode() => '矢量图',
    PollNode() => '投票',
    ChatTranscriptNode() => '聊天记录',
    DefinitionListNode() => '定义列表',
  },
};

String? composerObjectLink(BlockNode node) {
  final link = switch (node) {
    OneboxNode(:final url) => url,
    LazyVideoNode(:final url) => url,
    QuoteCardNode(:final oneboxUrl) => oneboxUrl,
    IframeNode(:final src) ||
    VideoNode(:final src) ||
    AudioNode(:final src) => src,
    _ => null,
  };
  if (link == null || link.isEmpty) return null;
  final uri = Uri.tryParse(link);
  return link.startsWith('/') || uri?.scheme == 'https' || uri?.scheme == 'http'
      ? link
      : null;
}
