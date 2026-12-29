import 'package:flutter/widgets.dart';

import '../../../widgets/markdown_editor/uploads/task_controller.dart';
import '../../../widgets/markdown_editor/uploads/upload_task_panel.dart';
import 'topic_bottom_bar.dart';

/// 选图后在正文下方展开，删除时保留旧快照直到相邻图片填上空位。
class TopicReplyAttachments extends StatefulWidget {
  const TopicReplyAttachments({super.key, required this.controller});

  final UploadTaskController controller;

  @override
  State<TopicReplyAttachments> createState() => _TopicReplyAttachmentsState();
}

class _TopicReplyAttachmentsState extends State<TopicReplyAttachments> {
  final _list = GlobalKey<AnimatedListState>();
  late List<UploadTask> _tasks;
  late Duration _duration;

  @override
  void initState() {
    super.initState();
    _tasks = widget.controller.tasks;
    widget.controller.addListener(_sync);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _duration =
        MediaQuery.disableAnimationsOf(context) ||
            MediaQuery.reduceMotionOf(context)
        ? Duration.zero
        : TopicBottomBarMetrics.motionDuration;
  }

  @override
  void didUpdateWidget(TopicReplyAttachments oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_sync);
      widget.controller.addListener(_sync);
      _sync();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_sync);
    super.dispose();
  }

  void _sync() {
    final next = widget.controller.tasks;
    final list = _list.currentState;
    if (list != null && next.length != _tasks.length) {
      // 队列只在末尾追加，重试、进度变化和乱序完成不移动缩略图。
      if (next.length < _tasks.length) {
        final remaining = next.map((task) => task.id).toSet();
        for (var i = _tasks.length - 1; i >= 0; i--) {
          final task = _tasks[i];
          if (remaining.contains(task.id)) continue;
          list.removeItem(
            i,
            (_, animation) => IgnorePointer(child: _tile(task, animation)),
            duration: _duration,
          );
        }
      } else {
        list.insertAllItems(
          _tasks.length,
          next.length - _tasks.length,
          duration: _duration,
        );
      }
    }
    setState(() => _tasks = next);
  }

  Widget _tile(UploadTask task, Animation<double> animation) {
    final progress = animation.drive(
      CurveTween(curve: TopicBottomBarMetrics.motionCurve),
    );
    return SizeTransition(
      key: ValueKey(task.id),
      axis: Axis.horizontal,
      sizeFactor: progress,
      child: FadeTransition(
        opacity: progress,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(end: 8),
          child: SizedBox(
            width: 99,
            child: UploadGridTile(
              controller: widget.controller,
              task: task,
              showSuccess: false,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(end: _tasks.isEmpty ? 0 : 1),
      duration: _duration,
      curve: TopicBottomBarMetrics.motionCurve,
      builder: (context, factor, child) => factor == 0
          ? const SizedBox.shrink()
          : ClipRect(
              child: Align(
                heightFactor: factor,
                alignment: Alignment.topCenter,
                child: Opacity(opacity: factor, child: child),
              ),
            ),
      child: SizedBox(
        height: 74,
        child: AnimatedList(
          key: _list,
          primary: false,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.only(top: 8),
          initialItemCount: _tasks.length,
          itemBuilder: (context, index, animation) =>
              _tile(_tasks[index], animation),
        ),
      ),
    );
  }
}
