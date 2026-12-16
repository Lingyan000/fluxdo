import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_editor_tools.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:material_ui/material_ui.dart';

/// 格式操作只需文档。意外调用上传、弹窗等宿主能力时让测试立即失败。
class _UnexpectedInsertions extends Fake implements RichInsertions {}

RichToolContext richToolTestHost(
  EditorState state, {
  VoidCallback? onLink,
  VoidCallback? onImage,
  VoidCallback? onSpoiler,
  ValueChanged<int?>? onHeading,
}) => RichToolContext(
  state: state,
  insertions: _UnexpectedInsertions(),
  onInsertLink: onLink ?? () {},
  onPickImage: onImage ?? () {},
  onToggleInlineSpoiler: onSpoiler ?? () {},
  onSetHeading: onHeading ?? state.setHeading,
);
