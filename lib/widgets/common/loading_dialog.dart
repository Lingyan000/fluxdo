import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../utils/dialog_utils.dart';


/// 显示 Loading 对话框
///
/// 用法:
/// ```dart
/// LoadingDialog.show(context, message: '正在加载...');
/// // 操作完成后
/// LoadingDialog.hide(context);
/// ```
class LoadingDialog {
  /// 导航前必须远端解析数据时使用；弹窗被取消或其他路由覆盖时取消旧导航。
  /// 异常在加载弹窗关闭后交给调用方处理。
  static Future<T?> run<T>(
    BuildContext context,
    Future<T> Function() action,
  ) async {
    final result = await showAppDialog<_LoadingResult<T>>(
      context: context,
      barrierDismissible: false,
      barrierColor: FluxSwatches.black26,
      builder: (_) => _LoadingTask<T>(action: action),
    );
    if (result?.error case final error?) {
      Error.throwWithStackTrace(error, result!.stackTrace!);
    }
    return result?.value;
  }

  static LoadingDialogController show(BuildContext context, {String? message}) {
    final navigator = Navigator.of(context, rootNavigator: true);
    final controller = LoadingDialogController._(navigator);
    showAppDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: FluxSwatches.black26,
      builder: (context) => _LoadingDialogContent(message: message),
    ).whenComplete(controller._markClosed);
    return controller;
  }

  /// 关闭 loading 弹窗(不推荐)。
  ///
  /// 裸 pop 当前 context 所在的根 navigator,有两个陷阱:
  /// - 调用方通常写成 `if (mounted) hide(context)`,而 loading 期间若发生
  ///   provider 树重建/页面销毁,mounted 会变 false,这行被跳过 → 弹窗永久
  ///   留屏(登出卡「正在退出…」就是这个成因);
  /// - 期间若又压入了别的路由,pop 会关错对象。
  ///
  /// 请改用 [show] 返回的 [LoadingDialogController.hide]:它持有
  /// NavigatorState、带幂等标记与 mounted/canPop 检查,不依赖调用方 widget
  /// 的生命周期。
  @Deprecated('改用 show() 返回的 controller.hide()')
  static void hide(BuildContext context) {
    Navigator.of(context, rootNavigator: true).pop();
  }
}

class LoadingDialogController {
  LoadingDialogController._(this._navigator);

  final NavigatorState _navigator;
  bool _closed = false;

  void hide() {
    if (_closed) return;
    _closed = true;
    if (_navigator.mounted && _navigator.canPop()) {
      _navigator.pop();
    }
  }

  void _markClosed() {
    _closed = true;
  }
}

class _LoadingResult<T> {
  const _LoadingResult({this.value, this.error, this.stackTrace});

  final T? value;
  final Object? error;
  final StackTrace? stackTrace;
}

class _LoadingTask<T> extends StatefulWidget {
  const _LoadingTask({required this.action});

  final Future<T> Function() action;

  @override
  State<_LoadingTask<T>> createState() => _LoadingTaskState<T>();
}

class _LoadingTaskState<T> extends State<_LoadingTask<T>> {
  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    final _LoadingResult<T> result;
    try {
      result = _LoadingResult(value: await Future<T>.sync(widget.action));
    } catch (error, stackTrace) {
      _finish(_LoadingResult(error: error, stackTrace: stackTrace));
      return;
    }
    _finish(result);
  }

  void _finish(_LoadingResult<T> result) {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    final navigator = Navigator.of(context);
    if (route.isCurrent) {
      navigator.pop(result);
    } else {
      // 期间已打开别的页面，只移除自己的加载层，不再继续旧导航。
      navigator.removeRoute(route);
    }
  }

  @override
  Widget build(BuildContext context) => const _LoadingDialogContent();
}

class _LoadingDialogContent extends StatelessWidget {
  final String? message;

  const _LoadingDialogContent({this.message});

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);

    return Center(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
        decoration: ShapeDecoration(
          color: theme.colorScheme.surface,
          shadows: [
            BoxShadow(
              color: FluxSwatches.black.withValues(alpha: 0.1),
              blurRadius: 20,
              offset: const Offset(0, 4),
            ),
          ],
          shape: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(16),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const FluxSpinner(size: 36),
            if (message != null) ...[
              const SizedBox(height: 16),
              Text(
                message!,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
