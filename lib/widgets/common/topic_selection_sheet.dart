import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';

/// 独立多选面板保存本次草稿。关闭、下滑和系统返回时都不提交。
class TopicSelectionSheet<T> extends StatefulWidget {
  const TopicSelectionSheet({
    super.key,
    required this.title,
    required this.initial,
    required this.builder,
  });

  final String title;
  final List<T> initial;
  final Widget Function(ScrollController, List<T>, ValueChanged<List<T>>)
  builder;

  @override
  State<TopicSelectionSheet<T>> createState() => _TopicSelectionSheetState<T>();
}

class _TopicSelectionSheetState<T> extends State<TopicSelectionSheet<T>> {
  late List<T> _draft = List.unmodifiable(widget.initial);

  @override
  Widget build(BuildContext context) => FluxResizableSheet.scrollable(
    initialSize: .7,
    title: Text(widget.title),
    actions: [
      FluxButton(
        variant: FluxButtonVariant.tonal,
        onPressed: () => Navigator.pop(context, _draft),
        child: Text(context.l10n.common_confirm),
      ),
    ],
    builder: (_, scroll) => widget.builder(
      scroll,
      _draft,
      (items) => setState(() => _draft = List.unmodifiable(items)),
    ),
  );
}
