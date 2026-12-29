import 'dart:async';
import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import 'local_notification_service.dart';

/// Toast 类型
enum ToastType { success, error, info }

/// 下载仅由进度句柄使用，结束时在原位置切换为结果。
enum _ToastKind { success, error, info, download }

@immutable
class _ToastData {
  const _ToastData({
    required this.kind,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final _ToastKind kind;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  _ToastData withMessage(String message) => _ToastData(
    kind: kind,
    message: message,
    actionLabel: actionLabel,
    onAction: onAction,
  );
}

/// [ToastType] 与内部语义的映射
_ToastKind _kindOf(ToastType type) => switch (type) {
  ToastType.success => _ToastKind.success,
  ToastType.error => _ToastKind.error,
  ToastType.info => _ToastKind.info,
};

/// 每个位置只挂一条提示。换文案不打断外壳的入场，旧计时器随之失效。
class _ToastSession {
  _ToastSession(this.data);

  _ToastData data;
  final percent = ValueNotifier<int?>(null);
  AnimationController? visibility;
  Timer? _timer;
  bool isClosed = false;
  bool _timedOut = false;
  bool _released = false;

  void scheduleDismiss(Duration duration) {
    _timer?.cancel();
    _timer = Timer(duration, () {
      _timedOut = true;
      close();
    });
  }

  // 自动退场尚未结束时沿用可见表面。手动关闭或已执行的操作不能复活。
  bool resumeNotice() {
    if (!isClosed) return true;
    final controller = visibility;
    if (!_timedOut || controller == null || _released) return false;
    _timedOut = false;
    isClosed = false;
    controller.animateTo(
      1,
      duration: FluxMotion.controlDuration * (1 - controller.value),
      curve: FluxMotion.controlCurve,
    );
    return true;
  }

  void update(_ToastData next) {
    if (isClosed) return;
    final previous = data;
    data = next;
    if (previous.kind != next.kind ||
        previous.message != next.message ||
        previous.actionLabel != next.actionLabel ||
        (previous.onAction == null) != (next.onAction == null)) {
      ToastService._entry?.markNeedsBuild();
    }
  }

  void close() {
    if (isClosed) return;
    isClosed = true;
    _timer?.cancel();
    final controller = visibility;
    if (controller == null || controller.isDismissed) {
      release();
      return;
    }
    controller
        .animateBack(
          0,
          duration: const Duration(milliseconds: 160) * controller.value,
          curve: Curves.easeInCubic,
        )
        .then((_) => release());
  }

  void release({bool unmounted = false}) {
    if (_released) return;
    _released = true;
    isClosed = true;
    _timer?.cancel();
    visibility = null;
    percent.dispose();
    ToastService._remove(this, unmounted: unmounted);
  }
}

/// 下载进度 Toast 句柄
class DownloadToastHandle {
  DownloadToastHandle._(this._session);

  final _ToastSession? _session;
  bool _finished = false;
  bool _completed = false;

  bool get isActive => !_finished && _session != null && !_session.isClosed;

  /// 更新下载进度（0.0~1.0，-1 为不确定进度）
  void updateProgress(double value) {
    // 百分比不变时无需刷新，避免每个网络分块都重绘提示。
    if (!isActive) return;
    _session!.percent.value = !value.isFinite || value < 0
        ? null
        : (value.clamp(0.0, 1.0) * 100).floor();
  }

  /// 更新显示的文件名（HEAD 请求获取到更好的文件名时调用）
  void updateFileName(String name) {
    if (!isActive) return;
    final session = _session!;
    session.update(session.data.withMessage(name));
  }

  /// 在原位置变成结果提示：默认成功，失败传 [ToastType.error] 原位变色。
  /// 之后按普通 Toast 计时消失；若 Toast 已被划走或关闭，退化为新弹一条。
  /// [duration] 不传时用错误 5s、其余 3s 的默认值。
  void complete(
    String message, {
    ToastType type = ToastType.success,
    Duration? duration,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    if (_completed) return;
    _completed = true;
    final effective = duration ?? ToastService._defaultDuration(type);
    if (!isActive) {
      _finished = true;
      ToastService.show(
        message,
        type: type,
        duration: effective,
        actionLabel: actionLabel,
        onAction: onAction,
      );
      return;
    }
    final session = _session!;
    _finished = true;
    session.update(
      _ToastData(
        kind: _kindOf(type),
        message: message,
        actionLabel: actionLabel,
        onAction: onAction,
      ),
    );
    session.scheduleDismiss(effective);
  }

  /// 关闭 Toast
  void dismiss() {
    if (_finished) return;
    _finished = true;
    _session?.close();
  }
}

/// 同一组的撤销机会共用一只计时器。按移除的倒序恢复，保留相邻条目的位置。
class _UndoBatch {
  final result = Completer<bool>();
  final actions = <VoidCallback>[];
  late final _ToastSession? session;
  Timer? timer;
  int count = 0;

  // 整个窗口销毁后放弃待提交的删除，也不再调用已销毁页面的操作。
  void detach() {
    timer?.cancel();
    if (!result.isCompleted) result.complete(true);
  }

  void finish(bool undo) {
    if (result.isCompleted) return;
    timer?.cancel();
    result.complete(undo);
    session?.close();
    if (undo) {
      for (final action in actions.reversed) {
        action();
      }
    }
  }
}

/// 全局顶部提示。普通消息、待撤销的操作和下载进度互不覆盖。
/// 上一行的实际高度决定下一行的位置，绘制与命中区域始终一致。
class ToastService {
  static _ToastSession? _progress;
  static _ToastSession? _notice;
  static final _undo = <Object, _UndoBatch>{};
  static OverlayEntry? _entry;

  static Duration _defaultDuration(ToastType type) => type == ToastType.error
      ? const Duration(seconds: 5)
      : const Duration(seconds: 3);

  static void show(
    String message, {
    ToastType type = ToastType.info,
    Duration? duration,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final data = _ToastData(
      kind: _kindOf(type),
      message: message,
      actionLabel: actionLabel,
      onAction: onAction,
    );
    final current = _notice;
    if (current != null && current.resumeNotice()) {
      current.update(data);
    } else {
      current?.release();
      _notice = _present(data);
    }
    _notice?.scheduleDismiss(duration ?? _defaultDuration(type));
  }

  /// 有批量文案时合并连续操作，从最后一次开始计时。返回值表示用户是否撤销。
  /// 未提供批量文案时只保留同组最近一次操作，适用于仅支持恢复上一页的浏览器。
  static Future<bool> showUndo(
    String message, {
    required Object group,
    required String actionLabel,
    required Duration duration,
    String Function(int count)? batchMessage,
    VoidCallback? onUndo,
    ToastType type = ToastType.info,
  }) {
    final previous = _undo[group];
    final active = previous != null && previous.session?.isClosed == false;
    final batch = active && batchMessage != null ? previous : _UndoBatch();
    batch.count++;
    if (onUndo != null) batch.actions.add(onUndo);
    final data = _ToastData(
      kind: _kindOf(type),
      message: batch.count == 1 ? message : batchMessage!(batch.count),
      actionLabel: actionLabel,
      onAction: () => batch.finish(true),
    );
    if (batch == previous) {
      batch.session!.update(data);
    } else {
      if (active) previous.finish(false);
      previous?.session?.release();
      batch.session = _present(data);
      if (batch.session != null) _undo[group] = batch;
    }
    // 手动划走提示也不提前执行延迟删除。
    batch.timer?.cancel();
    batch.timer = Timer(duration, () => batch.finish(false));
    return batch.result.future;
  }

  /// 进度提示在完成或关闭前常驻。新任务替换原任务，不影响同时出现的普通提示。
  static DownloadToastHandle showDownload(String fileName) {
    _progress?.release();
    _progress = _present(
      _ToastData(kind: _ToastKind.download, message: fileName),
    );
    return DownloadToastHandle._(_progress);
  }

  static void showSuccess(String message) =>
      show(message, type: ToastType.success);

  static void showError(String message) => show(message, type: ToastType.error);

  static void showInfo(String message) => show(message);

  static _ToastSession? _present(_ToastData data) {
    final overlay = navigatorKey.currentState?.overlay;
    if (overlay == null) return null;
    if (_entry == null) {
      final entry = OverlayEntry(builder: _buildLayer);
      _entry = entry;
      overlay.insert(entry);
    } else {
      _entry!.markNeedsBuild();
    }
    return _ToastSession(data);
  }

  static void _remove(_ToastSession session, {required bool unmounted}) {
    if (identical(session, _progress)) {
      _progress = null;
    } else if (identical(session, _notice)) {
      _notice = null;
    } else {
      final oldCount = _undo.length;
      _undo.removeWhere((_, batch) {
        if (!identical(batch.session, session)) return false;
        if (unmounted) batch.detach();
        return true;
      });
      if (oldCount == _undo.length) return;
    }
    if (unmounted) {
      // 宿主整棵树正在销毁，不能在此时再次操作 Overlay。
      _entry = null;
    } else if (_notice == null && _progress == null && _undo.isEmpty) {
      final entry = _entry;
      _entry = null;
      entry?.remove();
      entry?.dispose();
    } else {
      _entry?.markNeedsBuild();
    }
  }

  static Widget _buildLayer(BuildContext context) {
    final progress = _progress;
    final notice = _notice;
    return Positioned(
      top: MediaQuery.paddingOf(context).top + 12,
      left: 16,
      right: 16,
      child: SafeArea(
        top: false,
        bottom: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (progress != null) _ToastView(progress, progressSlot: true),
                for (final batch in _undo.values)
                  _ToastView(batch.session!, undoSlot: true),
                if (notice != null) _ToastView(notice),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

const _changeDuration = Duration(milliseconds: 220);

class _ToastView extends StatefulWidget {
  _ToastView(this.session, {this.progressSlot = false, this.undoSlot = false})
    : data = session.data,
      super(key: ObjectKey(session));

  final _ToastSession session;
  final bool progressSlot;
  final bool undoSlot;
  final _ToastData data;

  @override
  State<_ToastView> createState() => _ToastViewState();
}

class _ToastViewState extends State<_ToastView> with TickerProviderStateMixin {
  late final _visibility = AnimationController(vsync: this);
  late final _drag = AnimationController.unbounded(vsync: this);
  late final _change = AnimationController(vsync: this, value: 1);
  late final _movement = Listenable.merge([_visibility, _drag]);

  @override
  void initState() {
    super.initState();
    widget.session.visibility = _visibility;
    _visibility.animateTo(
      1,
      duration: FluxMotion.controlDuration,
      curve: FluxMotion.controlCurve,
    );
  }

  @override
  void didUpdateWidget(_ToastView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.data;
    final next = widget.data;
    if (previous.kind == next.kind &&
        previous.message == next.message &&
        previous.actionLabel == next.actionLabel &&
        (previous.onAction == null) == (next.onAction == null)) {
      return;
    }
    _drag.value = 0;
    if (widget.progressSlot && !isReducedMotionEnabled(context)) {
      _change
        ..value = 0
        ..animateTo(1, duration: _changeDuration, curve: Curves.easeOutCubic);
    }
  }

  @override
  void dispose() {
    widget.session.release(unmounted: true);
    _visibility.dispose();
    _drag.dispose();
    _change.dispose();
    super.dispose();
  }

  void _activate() {
    final session = widget.session;
    final action = session.data.onAction;
    if (session.isClosed || action == null) return;
    // 操作可能立即再发一条同名提示，先结束本次会话。
    session.close();
    action();
  }

  void _restoreDrag() {
    if (widget.session.isClosed) return;
    _drag.animateTo(
      0,
      duration: isReducedMotionEnabled(context)
          ? Duration.zero
          : const Duration(milliseconds: 140),
      curve: Curves.easeOutCubic,
    );
  }

  void _onDragEnd(DragEndDetails details) {
    if (_drag.value < -40 || details.velocity.pixelsPerSecond.dy < -200) {
      widget.session.close();
    } else {
      _restoreDrag();
    }
  }

  @override
  Widget build(BuildContext context) {
    final reduced = isReducedMotionEnabled(context);
    final theme = FluxTheme.of(context);
    final data = widget.data;
    final actionable = data.actionLabel != null && data.onAction != null;
    final completing = widget.progressSlot && data.kind == _ToastKind.success;
    final settings = BlurSettingsScope.of(context);
    final blur = settings.allowsBlur(
      highContrast: MediaQuery.highContrastOf(context),
    );
    final solid = theme.brightness == Brightness.dark
        ? FluxSwatches.black
        : FluxSwatches.white;
    final shape = RoundedSuperellipseBorder(
      borderRadius: theme.shapes.borderRadius(24),
    );
    final pressable = FluxPressable(
      key: widget.progressSlot
          ? null
          : ValueKey((
              data.kind,
              data.message,
              actionable ? data.actionLabel : null,
            )),
      onTap: actionable ? _activate : null,
      excludeFromSemantics: !actionable,
      shape: shape,
      pressedColor: theme.colorScheme.onSurface.withValues(alpha: .1),
      hoverColor: theme.colorScheme.onSurface.withValues(alpha: .06),
      child: _ToastFace(
        data: data,
        percent: widget.session.percent,
        completing: completing,
        change: reduced ? kAlwaysCompleteAnimation : _change,
      ),
    );
    // 操作可用性会改变手势层级，交接放在按钮外。旧内容只绘制，不接受操作或重复播报。
    final button = reduced || widget.progressSlot
        ? pressable
        : AnimatedSwitcher(
            duration: const Duration(milliseconds: 150),
            switchInCurve: const Interval(.32, 1, curve: Curves.easeOutCubic),
            switchOutCurve: const Interval(.57, .82, curve: Curves.easeInOut),
            layoutBuilder: (current, previous) => Stack(
              alignment: AlignmentDirectional.centerStart,
              children: [
                for (final child in [...previous, ?current])
                  IgnorePointer(
                    key: child.key,
                    ignoring: child != current,
                    child: ExcludeSemantics(
                      excluding: child != current,
                      child: child,
                    ),
                  ),
              ],
            ),
            child: pressable,
          );
    // 仅移动整个表面，字形和图标始终按最终宽度排版。
    return AnimatedBuilder(
      animation: _movement,
      builder: (context, child) {
        final t = _visibility.value;
        final offset = reduced || widget.progressSlot ? 0.0 : -10 * (1 - t);
        final dragFade = (1 + _drag.value / 120).clamp(0.0, 1.0);
        final surface = IgnorePointer(
          ignoring: widget.session.isClosed || t < 0.2,
          child: Transform.translate(
            offset: Offset(0, offset + _drag.value),
            child: Opacity(
              opacity: t * dragFade,
              child: reduced
                  ? child
                  : Transform.scale(scale: 1 - .04 * (1 - t), child: child),
            ),
          ),
        );
        if (!widget.progressSlot && !widget.undoSlot) return surface;
        // 进度行和撤销行按自身实际高度推开普通提示。底边始终贴着下一行，
        // 切换为多行结果时也不需要测量或重复插值。
        return Align(
          alignment: Alignment.bottomCenter,
          heightFactor: reduced ? 1 : t,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: surface,
          ),
        );
      },
      child: Semantics(
        container: true,
        liveRegion: data.kind != _ToastKind.download,
        onDismiss: widget.session.close,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onVerticalDragUpdate: (details) {
            _drag.value = math.min(0, _drag.value + details.delta.dy);
          },
          onVerticalDragEnd: _onDragEnd,
          onVerticalDragCancel: _restoreDrag,
          child: FluxSurface(
            shape: shape,
            kind: FluxSurfaceKind.clear,
            elevation: settings.shadows ? FluxShadow.panelElevation : 0,
            clipBehavior: Clip.antiAlias,
            // 只在当前提示轮廓内采样。替换文案时共用一层模糊和高光。
            child: FluxBlurSurface.shaped(
              shape: shape,
              recipe: FluxBlurRecipe.toolbar,
              tintColor: blur ? null : solid,
              child: reduced
                  ? button
                  : AnimatedSize(
                      duration: widget.progressSlot
                          ? _changeDuration
                          : const Duration(milliseconds: 145),
                      curve: Curves.easeOutExpo,
                      alignment: AlignmentDirectional.centerStart,
                      clipBehavior: Clip.none,
                      child: button,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

// 先展开表面，给提示文字让出宽度。图标保持在起始侧，不随文案一起消失。
const _revealText = Interval(.68, .98, curve: Curves.easeOut);

class _ToastFace extends StatelessWidget {
  const _ToastFace({
    required this.data,
    required this.percent,
    required this.completing,
    required this.change,
  });

  final _ToastData data;
  final ValueListenable<int?> percent;
  final bool completing;
  final Animation<double> change;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final c = theme.colorScheme;
    final download = data.kind == _ToastKind.download;
    final action = data.onAction == null ? null : data.actionLabel;
    final titleStyle = theme.textTheme.bodyMedium?.copyWith(
      color: c.onSurface,
      fontSize: 15,
      fontWeight: FontWeight.w500,
      height: 1.3,
      letterSpacing: 0,
    );
    final message = Text(
      data.message,
      maxLines: download ? 1 : 2,
      overflow: TextOverflow.ellipsis,
      style: titleStyle,
    );
    final title = FadeTransition(
      opacity: change.drive(CurveTween(curve: _revealText)),
      child: message,
    );
    final marker = SizedBox.square(
      dimension: _markSize,
      child: Center(
        child: switch (data.kind) {
          _ToastKind.success => _SuccessMark(
            fromDownload: completing,
            percent: percent.value,
          ),
          _ToastKind.error => AppIcon(AppIcons.error, size: 24, color: c.error),
          _ToastKind.info => AppIcon(
            AppIcons.about,
            size: 23,
            color: c.onSurfaceVariant,
          ),
          _ToastKind.download => ValueListenableBuilder<int?>(
            valueListenable: percent,
            builder: (_, value, _) => _progress(theme, value),
          ),
        },
      ),
    );
    Widget row(Widget body, {Widget? trailing}) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        marker,
        const SizedBox(width: 9),
        Flexible(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: body,
          ),
        ),
        ?trailing,
      ],
    );
    double measure(String text, TextStyle? style) => TextPainter.computeWidth(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    ).ceilToDouble();

    final Widget content;
    if (download) {
      final style = theme.textTheme.labelMedium?.copyWith(
        color: c.onSurfaceVariant,
        fontSize: 13,
        fontWeight: FontWeight.w500,
        height: 1.25,
        letterSpacing: 0,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
      // 百分比的宽度只测一次，末帧更新为 100% 时不会把胶囊撑宽。
      final width = measure('100%', style);
      content = row(
        title,
        trailing: ValueListenableBuilder<int?>(
          valueListenable: percent,
          builder: (_, value, _) => value == null
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsetsDirectional.only(start: 10),
                  child: ExcludeSemantics(
                    child: SizedBox(
                      width: width,
                      child: Text(
                        '$value%',
                        style: style,
                        textAlign: TextAlign.end,
                        maxLines: 1,
                      ),
                    ),
                  ),
                ),
        ),
      );
    } else if (action != null) {
      final style = titleStyle?.copyWith(
        color: theme.colors.onAccent,
        fontSize: 14,
      );
      final label = Text(
        action,
        style: style,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
      // 按照实际字形、断行和字号判断。只有同行会截字时才给操作独立一行。
      final actionWidth = measure(action, style) + 32;
      final textStyle = DefaultTextStyle.of(context).style.merge(titleStyle);
      final scaler = MediaQuery.textScalerOf(context);
      final direction = Directionality.of(context);
      final locale = Localizations.maybeLocaleOf(context);
      final bold = MediaQuery.boldTextOf(context);
      bool fitsInline(double width) {
        final remaining = width - _markSize - 9 - 14 - actionWidth;
        if (remaining <= 0) return false;
        final painter = TextPainter(
          text: TextSpan(
            text: data.message,
            style: bold
                ? textStyle.copyWith(fontWeight: FontWeight.bold)
                : textStyle,
          ),
          textDirection: direction,
          textScaler: scaler,
          locale: locale,
          maxLines: message.maxLines,
          ellipsis: '…',
        );
        try {
          painter.layout(maxWidth: remaining);
          return !painter.didExceedMaxLines;
        } finally {
          painter.dispose();
        }
      }

      content = LayoutBuilder(
        builder: (context, constraints) {
          final inline = fitsInline(constraints.maxWidth);
          final button = AnimatedBuilder(
            animation: change,
            builder: (context, child) {
              final t = _revealText.transform(change.value);
              final end = theme.shapes.radius(20);
              final start = inline
                  ? Radius.lerp(end, theme.shapes.radius(9), t)!
                  : end;
              return Opacity(
                opacity: t,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: theme.colors.accent,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: BorderRadiusDirectional.horizontal(
                        start: start,
                        end: end,
                      ),
                    ),
                  ),
                  child: child,
                ),
              );
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 40),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                child: Center(widthFactor: 1, heightFactor: 1, child: label),
              ),
            ),
          );
          if (inline) {
            return row(
              title,
              trailing: Padding(
                padding: const EdgeInsetsDirectional.only(start: 14),
                child: button,
              ),
            );
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 12),
                child: row(title),
              ),
              button,
            ],
          );
        },
      );
    } else {
      content = row(title);
    }
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: action == null && !download ? 44 : 48,
      ),
      child: Padding(
        padding: EdgeInsetsDirectional.fromSTEB(
          11,
          4,
          action == null ? 19 : 4,
          4,
        ),
        child: content,
      ),
    );
  }
}

const _ringSize = 25.0;
const _markSize = 28.0;

Widget _progress(FluxThemeData theme, int? percent) => FluxCircularProgress(
  size: _ringSize,
  strokeWidth: 2.25,
  color: theme.colors.progress,
  trackColor: theme.colors.progress.withValues(alpha: .19),
  value: percent == null ? null : percent / 100,
);

final _markCurve = FluxMotion.fastSpatial.curveFor(
  const Duration(milliseconds: 340),
);

class _SuccessMark extends StatelessWidget {
  const _SuccessMark({required this.fromDownload, required this.percent});

  final bool fromDownload;
  final int? percent;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final c = theme.colorScheme;
    final reduced = isReducedMotionEnabled(context);
    return ExcludeSemantics(
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: reduced ? 1 : 0, end: 1),
        duration: reduced ? Duration.zero : const Duration(milliseconds: 390),
        child: AppIcon(AppIcons.check, size: 17, color: c.onPrimaryContainer),
        builder: (context, t, check) {
          final ms = t * 390;
          final blob = FluxMotion.controlCurve.transform(
            (ms / 252).clamp(0.0, 1.0),
          );
          final grow = _markCurve.transform((ms / 340).clamp(0.0, 1.0));
          final tick = _markCurve.transform(((ms - 50) / 340).clamp(0.0, 1.0));
          final start = fromDownload ? _ringSize / _markSize : .55;
          return Stack(
            alignment: Alignment.center,
            children: [
              if (fromDownload && blob < 1)
                Opacity(opacity: 1 - blob, child: _progress(theme, percent)),
              Transform.scale(
                scale: start + (1 - start) * grow,
                child: Opacity(
                  opacity: math.min(1, blob * 1.8),
                  // 与确定进度终点共用中心对称轮廓，只转动半个瓣间距。
                  child: Transform.rotate(
                    angle: -math.pi / 10 * (1 - blob),
                    child: FluxShapeView(
                      shape: FluxShape.softBurst,
                      size: _markSize,
                      progress: blob,
                      color: c.primaryContainer,
                    ),
                  ),
                ),
              ),
              Transform.scale(
                scale: tick,
                child: Opacity(opacity: math.min(1, tick * 1.25), child: check),
              ),
            ],
          );
        },
      ),
    );
  }
}
