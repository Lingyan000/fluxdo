import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../l10n/s.dart';
import 'task_controller.dart';
import 'upload_task_labels.dart';

export 'upload_task_labels.dart';

/// 不持有控制器生命周期，宿主编辑器负责创建和销毁。
class UploadTaskPanel extends StatefulWidget {
  const UploadTaskPanel({
    super.key,
    required this.controller,
    this.labels,
    this.initiallyExpanded = true,
    this.hideWhenAllSucceeded = true,
    this.taskFilter,
  });

  final UploadTaskController controller;
  final UploadTaskLabels? labels;
  final bool initiallyExpanded;
  final bool hideWhenAllSucceeded;

  /// 宿主可排除已在正文或图片组中展示的任务。
  final bool Function(UploadTask)? taskFilter;

  @override
  State<UploadTaskPanel> createState() => _UploadTaskPanelState();
}

class _UploadTaskPanelState extends State<UploadTaskPanel> {
  late bool _expanded = widget.initiallyExpanded;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final tasks = widget.controller.tasks
          .where((task) => widget.taskFilter?.call(task) ?? true)
          .toList();
      if (tasks.isEmpty ||
          (widget.hideWhenAllSucceeded &&
              tasks.every((task) => task.phase == UploadTaskPhase.succeeded))) {
        return const SizedBox.shrink();
      }
      final labels = widget.labels ?? UploadTaskLabels.of(context);
      final done = tasks
          .where((t) => t.phase == UploadTaskPhase.succeeded)
          .length;
      final failed = tasks
          .where((t) => t.phase == UploadTaskPhase.failed)
          .length;
      return FluxSurface(
        color: FluxTheme.of(context).colorScheme.surfaceContainerLow,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(12),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FluxListRow(
              dense: true,
              leading: AppIcon(
                failed > 0 ? AppIcons.error : AppIcons.cloudUpload,
              ),
              title: Text('${labels.title} · $done/${tasks.length}'),
              subtitle: failed > 0 ? Text('${labels.failed} · $failed') : null,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (done > 0)
                    FluxIconButton(
                      label: context.l10n.common_clear,
                      onPressed: widget.controller.clearSucceeded,
                      icon: AppIcon(AppIcons.clean),
                    ),
                  AppIcon(
                    _expanded ? AppIcons.chevronUp : AppIcons.chevronDown,
                  ),
                ],
              ),
              onTap: () => setState(() => _expanded = !_expanded),
            ),
            if (_expanded)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  itemCount: tasks.length,
                  itemBuilder: (context, index) => UploadTaskCard(
                    controller: widget.controller,
                    task: tasks[index],
                    labels: labels,
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );
}

/// 可在富文本对象原位置复用的单任务卡片。
/// 宿主监听控制器并传入最新快照。
class UploadTaskCard extends StatelessWidget {
  const UploadTaskCard({
    super.key,
    required this.controller,
    required this.task,
    this.labels,
    this.flat = false,
  });

  final UploadTaskController controller;
  final UploadTask task;
  final UploadTaskLabels? labels;
  final bool flat;

  @override
  Widget build(BuildContext context) {
    final labels = this.labels ?? UploadTaskLabels.of(context);
    final active =
        task.phase == UploadTaskPhase.uploading ||
        task.phase == UploadTaskPhase.queued;
    final retryable =
        task.phase == UploadTaskPhase.failed ||
        task.phase == UploadTaskPhase.cancelled;
    final progress = task.progress;
    final total = progress?.totalBytes;
    final fraction =
        progress?.phase == UploadPhase.uploading && total != null && total > 0
        ? (progress!.sentBytes / total).clamp(0.0, 1.0)
        : null;
    final content = Padding(
      padding: const EdgeInsets.all(8),
      child: Row(
        children: [
          SizedBox(
            width: 44,
            height: 44,
            child: task.isImage
                ? ClipRSuperellipse(
                    borderRadius: context.shapes.borderRadius(6),
                    child: Image.file(
                      File(task.path),
                      fit: BoxFit.cover,
                      cacheWidth: 96,
                      cacheHeight: 96,
                      errorBuilder: (_, _, _) => AppIcon(AppIcons.photo),
                    ),
                  )
                : AppIcon(AppIcons.file),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(task.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(
                  labels.taskStatus(task),
                  style: FluxTheme.of(context).textTheme.bodySmall?.copyWith(
                    color: FluxTheme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                if (active) ...[
                  const SizedBox(height: 6),
                  FluxLinearProgress(
                    value: fraction,
                    minHeight: 2,
                    borderRadius: context.shapes.borderRadius(2),
                  ),
                ],
              ],
            ),
          ),
          if (retryable)
            FluxIconButton(
              label: context.l10n.common_retry,
              onPressed: () => controller.retry(task.id),
              icon: AppIcon(AppIcons.reload),
            ),
          FluxIconButton(
            label: active
                ? context.l10n.common_cancel
                : context.l10n.common_delete,
            onPressed: () => active
                ? controller.cancel(task.id)
                : controller.remove(task.id),
            icon: AppIcon(active || flat ? AppIcons.close : AppIcons.trash),
          ),
        ],
      ),
    );
    return flat
        ? content
        : FluxCard(
            key: ValueKey(task.id),
            margin: const EdgeInsets.only(bottom: 6),
            child: content,
          );
  }
}

/// 聊天只展示待发送附件，不使用编辑器的任务管理标题和清扫操作。
class ChatUploadStrip extends StatelessWidget {
  const ChatUploadStrip({super.key, required this.controller});
  final UploadTaskController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final tasks = controller.tasks;
      if (tasks.isEmpty) return const SizedBox.shrink();
      return SizedBox(
        height: 88,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          itemCount: tasks.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (context, index) =>
              _ChatUploadTile(task: tasks[index], controller: controller),
        ),
      );
    },
  );
}

class _ChatUploadTile extends StatelessWidget {
  const _ChatUploadTile({
    required this.task,
    required this.controller,
    this.showSuccess = true,
  });

  final bool showSuccess;

  static final _retryShadow = ImageFilter.blur(
    sigmaX: const Shadow(blurRadius: 4).blurSigma,
    sigmaY: const Shadow(blurRadius: 4).blurSigma,
  );

  final UploadTask task;
  final UploadTaskController controller;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final labels = UploadTaskLabels.of(context);
    final active =
        task.phase == UploadTaskPhase.queued ||
        task.phase == UploadTaskPhase.uploading;
    final failed =
        task.phase == UploadTaskPhase.failed ||
        task.phase == UploadTaskPhase.cancelled;
    final done = task.phase == UploadTaskPhase.succeeded;
    final progress = task.progress;
    final total = progress?.totalBytes;
    final fraction =
        progress?.phase == UploadPhase.uploading && total != null && total > 0
        ? (progress!.sentBytes / total).clamp(0.0, 1.0)
        : null;
    final status = active && fraction != null
        ? '${(fraction * 100).floor()}%'
        : labels.taskStatus(task);
    return FluxTooltip(
      message: '${task.name}\n${labels.taskStatus(task)}',
      child: Semantics(
        label: '${task.name}，${labels.taskStatus(task)}',
        child: Container(
          key: ValueKey('chat-upload-${task.id}'),
          width: task.isImage ? 80 : 164,
          clipBehavior: Clip.antiAlias,
          decoration: ShapeDecoration(
            color: theme.colorScheme.surfaceContainerHigh,
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(14),
              side: BorderSide(
                color: failed
                    ? theme.colorScheme.error
                    : theme.colorScheme.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (task.isImage)
                Image(
                  // 限制解码尺寸，同时保留原图比例。裁切由实际缩略图边界决定。
                  image: ResizeImage(
                    FileImage(File(task.path)),
                    width: 192,
                    height: 192,
                    policy: ResizeImagePolicy.fit,
                  ),
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => AppIcon(
                    AppIcons.photo,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                )
              else
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 10, 32, 24),
                  child: Row(
                    children: [
                      AppIcon(
                        AppIcons.file,
                        size: 25,
                        color: context.emphasis.accent,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          task.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium,
                        ),
                      ),
                    ],
                  ),
                ),
              if (active || failed)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: ColoredBox(
                    color: FluxSwatches.black.withValues(alpha: 0.65),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 3,
                          ),
                          child: Text(
                            failed ? context.l10n.common_retry : status,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: FluxSwatches.white,
                            ),
                          ),
                        ),
                        if (active)
                          FluxLinearProgress(
                            value: fraction,
                            minHeight: 2,
                            trackColor: FluxSwatches.white24,
                          ),
                      ],
                    ),
                  ),
                ),
              if (failed)
                Positioned.fill(
                  child: FluxSurface(
                    color: FluxSwatches.transparent,
                    child: FluxPressable(
                      onTap: () => controller.retry(task.id),
                      child: Center(
                        child: Stack(
                          children: [
                            ImageFiltered(
                              imageFilter: _retryShadow,
                              child: AppIcon(
                                AppIcons.reload,
                                color: FluxSwatches.black,
                              ),
                            ),
                            AppIcon(AppIcons.reload, color: FluxSwatches.white),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              if (done && showSuccess)
                Positioned(
                  left: 5,
                  bottom: 5,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary,
                      shape: BoxShape.circle,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: AppIcon(
                        AppIcons.check,
                        size: 13,
                        color: theme.colorScheme.onPrimary,
                      ),
                    ),
                  ),
                ),
              Positioned(
                top: 0,
                right: 0,
                child: FluxIconButton(
                  label: active
                      ? context.l10n.common_cancel
                      : context.l10n.common_delete,
                  onPressed: () => controller.remove(task.id),
                  style: FluxButtonStyle.fixed(
                    minimumSize: const Size.square(32),
                    maximumSize: const Size.square(32),
                    padding: EdgeInsets.zero,
                    target: FluxDensity.compact,
                  ),
                  icon: Container(
                    padding: const EdgeInsets.all(3),
                    decoration: ShapeDecoration(
                      color: FluxSwatches.black.withValues(alpha: 0.6),
                      shape: context.shapes.circle(),
                    ),
                    child: AppIcon(
                      AppIcons.close,
                      size: 14,
                      color: FluxSwatches.white,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 源码编辑器专用浮层：单层背景模糊、紧凑状态和任务行，不影响富文本卡片。
class SourceUploadPanel extends StatefulWidget {
  const SourceUploadPanel({super.key, required this.controller});
  final UploadTaskController controller;

  @override
  State<SourceUploadPanel> createState() => _SourceUploadPanelState();
}

class _SourceUploadPanelState extends State<SourceUploadPanel> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final all = widget.controller.tasks;
      final tasks = all
          .where((task) => task.phase != UploadTaskPhase.succeeded)
          .toList();
      if (tasks.isEmpty) return const SizedBox.shrink();
      final labels = UploadTaskLabels.of(context);
      final colors = FluxTheme.of(context).colorScheme;
      final failed = tasks.any((task) => task.phase == UploadTaskPhase.failed);
      final active = tasks.any(
        (task) =>
            task.phase == UploadTaskPhase.queued ||
            task.phase == UploadTaskPhase.uploading,
      );
      final known = tasks
          .where(
            (task) =>
                task.progress?.totalBytes != null &&
                task.progress!.totalBytes! > 0,
          )
          .toList();
      final total = known.fold<int>(
        0,
        (sum, task) => sum + task.progress!.totalBytes!,
      );
      final sent = known.fold<int>(
        0,
        (sum, task) => sum + task.progress!.sentBytes,
      );
      final progress =
          known.length == tasks.length &&
              total > 0 &&
              tasks.every(
                (task) => task.progress?.phase == UploadPhase.uploading,
              )
          ? (sent / total).clamp(0.0, 1.0)
          : null;
      return Align(
        alignment: Alignment.topCenter,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: FluxBlurSurface(
            key: const ValueKey('source-upload-surface'),
            radius: 20,
            recipe: _expanded ? FluxBlurRecipe.sheet : FluxBlurRecipe.toolbar,
            child: FluxSurface(
              color: FluxSwatches.transparent,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FluxPressable(
                    onTap: () => setState(() => _expanded = !_expanded),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                      child: Row(
                        children: [
                          Container(
                            width: 30,
                            height: 30,
                            decoration: ShapeDecoration(
                              color:
                                  (failed
                                          ? colors.error
                                          : context.emphasis.accent)
                                      .withValues(alpha: .12),
                              shape: RoundedSuperellipseBorder(
                                borderRadius: context.shapes.borderRadius(10),
                              ),
                            ),
                            child: AppIcon(
                              failed ? AppIcons.error : AppIcons.cloudUpload,
                              size: 18,
                              color: failed
                                  ? colors.error
                                  : context.emphasis.accent,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              tasks.length == 1
                                  ? labels.taskStatus(tasks.single)
                                  : labels.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: FluxTheme.of(context).textTheme.labelLarge,
                            ),
                          ),
                          Text(
                            '${all.length - tasks.length}/${all.length}',
                            style: FluxTheme.of(context).textTheme.labelMedium
                                ?.copyWith(color: colors.onSurfaceVariant),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 32,
                            height: 32,
                            child: AppIcon(
                              _expanded
                                  ? AppIcons.chevronUp
                                  : AppIcons.chevronDown,
                              size: 20,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_expanded) ...[
                    FluxDivider(
                      height: 1,
                      indent: 14,
                      endIndent: 14,
                      color: colors.outlineVariant.withValues(alpha: .35),
                    ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 216),
                      child: ListView.separated(
                        shrinkWrap: true,
                        primary: false,
                        padding: const EdgeInsets.fromLTRB(6, 4, 6, 6),
                        itemCount: tasks.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 2),
                        itemBuilder: (context, index) => UploadTaskCard(
                          controller: widget.controller,
                          task: tasks[index],
                          flat: true,
                          labels: labels,
                        ),
                      ),
                    ),
                  ] else if (active)
                    FluxLinearProgress(
                      value: progress,
                      minHeight: 2,
                      trackColor: colors.primary.withValues(alpha: .08),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// 网格内部任务瓦片复用缩略图/进度/重试，不向正文插入临时图片地址。
class UploadGridTile extends StatelessWidget {
  const UploadGridTile({
    super.key,
    required this.controller,
    required this.task,
    this.showSuccess = true,
  });
  final bool showSuccess;
  final UploadTaskController controller;
  final UploadTask task;
  @override
  Widget build(BuildContext context) => _ChatUploadTile(
    task: task,
    controller: controller,
    showSuccess: showSuccess,
  );
}
