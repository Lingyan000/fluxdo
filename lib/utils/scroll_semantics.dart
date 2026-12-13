import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter/widgets.dart';

/// 标记允许去除重复语义更新的列表，不增加独立的语义边界。
Widget scopeScrollSemantics(Widget child) {
  final tag = SemanticsNode.actionBlockingUpdateScope;
  return tag == null ? child : Semantics(tagForChildren: tag, child: child);
}
