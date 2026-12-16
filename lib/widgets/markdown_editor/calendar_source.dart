import 'package:fluxdo_render/editor.dart' show IslandBlock;
import 'package:fluxdo_render/fluxdo_render.dart'
    show PluginBlockKind, PluginBlockNode;
import 'package:fluxdo_render/semantic_editor.dart'
    show SemanticEditorProjection;
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../services/toast_service.dart';
import 'composer_element_dialog.dart';
import 'composer_elements.dart';
import 'rich_composer/semantic_composer_codec.dart';

/// 只替换分词器确认的独立日历，不重新序列化整篇帖子，也不改代码示例。
class CalendarSource {
  const CalendarSource._(this.raw, this.node, this.start);
  final String raw;
  final PluginBlockNode node;
  final int start;
  int get end => start + node.source!.length;

  static Future<CalendarSource?> find(
    String raw, {
    SemanticComposerCodec? codec,
  }) async {
    if (!raw.contains('[calendar')) return null;
    final doc = (await (codec ?? SemanticComposerCodec()).import(
      raw,
      guarded: false,
    )).document;
    if (doc == null) return null;
    final nodes = SemanticEditorProjection.project(doc).blocks
        .whereType<IslandBlock>()
        .map((block) => block.node)
        .whereType<PluginBlockNode>()
        .where((n) => n.kind == PluginBlockKind.calendar && n.source != null)
        .toList();
    if (nodes.length != 1) return null;
    final node = nodes.single;
    final source = node.source!;
    final index = raw.indexOf(source);
    if (index < 0 || raw.lastIndexOf(source) != index) return null;
    return CalendarSource._(raw, node, index);
  }

  String replace(String block) => raw.replaceRange(start, end, block);

  Future<String?> edit(
    BuildContext context, {
    DateTime? day,
    bool publish = false,
  }) => composeElement(
    context,
    ComposerElement.calendar,
    node.body,
    initial: node,
    addForDay: day,
    saveToPost: publish,
  );

  Future<void> editDraft(
    BuildContext context,
    TextEditingController controller, {
    DateTime? day,
  }) async {
    final next = await edit(context, day: day);
    if (!context.mounted || next == null || next == node.source) return;
    if (controller.text != raw) {
      ToastService.showError(context.l10n.editor_calendarConflict);
      return;
    }
    controller.value = TextEditingValue(
      text: replace(next),
      selection: TextSelection.collapsed(offset: start + next.length),
    );
  }
}
