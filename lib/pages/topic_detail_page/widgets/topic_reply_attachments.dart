import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../l10n/s.dart';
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
  static const _tileWidth = 99.0;
  static const _gap = 8.0;
  final _list = GlobalKey<AnimatedListState>();
  final _scroll = ScrollController(keepScrollOffset: false);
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
    _scroll.dispose();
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

  void _locateFailure() {
    if (!_scroll.hasClients) return;
    // 远端缩略图可能尚未构建。按选图顺序计算逻辑滚动距离，左右布局共用。
    final index = _tasks.indexWhere((t) => t.phase == UploadTaskPhase.failed);
    if (index < 0) return;
    final position = _scroll.position;
    final start = index * (_tileWidth + _gap);
    final offset = (start + (_tileWidth - position.viewportDimension) / 2)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    if (_duration == Duration.zero) {
      _scroll.jumpTo(offset);
    } else {
      _scroll.animateTo(
        offset,
        duration: _duration,
        curve: TopicBottomBarMetrics.motionCurve,
      );
    }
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
          padding: const EdgeInsetsDirectional.only(end: _gap),
          child: SizedBox(
            width: _tileWidth,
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
    final failed = _tasks
        .where((t) => t.phase == UploadTaskPhase.failed)
        .length;
    final summary = failed == 0
        ? const SizedBox.shrink()
        : _FailureSummary(
            total: _tasks.length,
            failed: failed,
            onLocate: _locateFailure,
          );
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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_duration == Duration.zero)
            summary
          else
            AnimatedSize(
              alignment: Alignment.bottomCenter,
              duration: _duration,
              curve: TopicBottomBarMetrics.motionCurve,
              child: summary,
            ),
          SizedBox(
            height: 74,
            child: AnimatedList(
              key: _list,
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(top: _gap),
              initialItemCount: _tasks.length,
              itemBuilder: (context, index, animation) =>
                  _tile(_tasks[index], animation),
            ),
          ),
        ],
      ),
    );
  }
}

class _FailureSummary extends StatelessWidget {
  const _FailureSummary({
    required this.total,
    required this.failed,
    required this.onLocate,
  });

  final int total;
  final int failed;
  final VoidCallback onLocate;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final l10n = context.l10n;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
          child: Text(
            l10n.editorUploads_imageCount(total),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Flexible(
          flex: 2,
          child: Semantics(
            liveRegion: true,
            hint: l10n.editorUploads_locateFailedImage,
            child: FluxButton(
              onPressed: onLocate,
              variant: FluxButtonVariant.plain,
              style: FluxButtonStyle.fixed(
                foregroundColor: theme.colorScheme.error,
                textStyle: theme.textTheme.labelLarge,
                padding: const EdgeInsets.symmetric(horizontal: 4),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(l10n.editorUploads_failedImageCount(failed)),
                  ),
                  AppIcon(
                    Directionality.of(context) == TextDirection.rtl
                        ? AppIcons.chevronLeft
                        : AppIcons.chevronRight,
                    size: 16,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
