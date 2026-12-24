import 'package:app_icons/app_icons.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/s.dart';
import 'log/log_writer.dart';

/// Android WebView 渲染进程退出兜底工具。
///
/// Android 8+ 上同一应用的 WebView 共用渲染进程；当渲染进程崩溃或被系统内存回收时，
/// 只要存在未启用 `useOnRenderProcessGone` 且未处理 `onRenderProcessGone` 的实例，
/// 系统就会直接终止整个应用进程。
///
/// 统一通过本工具开启设置、记录日志并收敛回调包装，避免各 WebView 创建点遗漏或重复书写。
abstract final class WebViewRenderGone {
  /// 为自定义 [InAppWebViewSettings] 开启 `useOnRenderProcessGone`。
  static InAppWebViewSettings enable(InAppWebViewSettings settings) {
    settings.useOnRenderProcessGone = true;
    return settings;
  }

  /// 记录渲染进程退出日志。
  static void report(String source, RenderProcessGoneDetail detail) {
    debugPrint('[WebView] 渲染进程退出 source=$source didCrash=${detail.didCrash}');
    LogWriter.instance.write({
      'timestamp': DateTime.now().toIso8601String(),
      'level': 'warning',
      'type': 'webview',
      'event': 'webview_render_process_gone',
      'message': detail.didCrash ? 'WebView 渲染进程崩溃' : 'WebView 渲染进程被系统回收',
      'source': source,
      'didCrash': detail.didCrash,
      'rendererPriorityAtExit': detail.rendererPriorityAtExit?.toNativeValue(),
    });
  }

  /// 生成统一的 `onRenderProcessGone` 回调：先记录日志，再执行业务侧收尾。
  static void Function(
    InAppWebViewController controller,
    RenderProcessGoneDetail detail,
  )
  onGone(String source, VoidCallback handle) {
    return (_, detail) {
      report(source, detail);
      handle();
    };
  }
}

/// 可见 WebView 的渲染进程退出兜底状态。
///
/// 渲染进程退出后该原生实例不可复用，必须从组件树卸载并展示 [WebViewRenderGoneView]；
/// 用户点击重新加载时递增 [webViewGeneration]，用新 key 重建实例。
mixin WebViewRenderGoneState<T extends StatefulWidget> on State<T> {
  bool webViewRenderGone = false;
  int webViewGeneration = 0;

  /// 子类在此清理旧 controller 等状态（已在 `setState` 内调用）。
  void onWebViewDiscarded() {}

  /// 标记渲染进程已退出并卸载失效 WebView。
  void markWebViewRenderGone() {
    if (!mounted || webViewRenderGone) return;
    setState(() {
      webViewRenderGone = true;
      onWebViewDiscarded();
    });
  }

  /// 重新创建 WebView 实例。
  void reloadAfterRenderGone() {
    if (!mounted) return;
    setState(() {
      webViewRenderGone = false;
      webViewGeneration++;
    });
  }
}

/// WebView 渲染进程退出后的占位提示视图（[onReload] 为空时不显示重载按钮）。
class WebViewRenderGoneView extends StatelessWidget {
  const WebViewRenderGoneView({super.key, this.onReload, this.compact = false});

  final VoidCallback? onReload;

  /// 帖子内嵌 iframe 等紧凑区域使用单行提示与按钮。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final reload = onReload == null
        ? null
        : FilledButton.tonalIcon(
            onPressed: onReload,
            icon: const Icon(Symbols.refresh_rounded, size: 18),
            label: Text(l10n.webview_renderGoneReload),
          );
    if (compact) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                l10n.webview_renderGoneTitle,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
              if (reload != null) ...[const SizedBox(height: 8), reload],
            ],
          ),
        ),
      );
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Symbols.sentiment_dissatisfied_rounded,
              size: 48,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(
              l10n.webview_renderGoneTitle,
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              l10n.webview_renderGoneMessage,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
            if (reload != null) ...[const SizedBox(height: 20), reload],
          ],
        ),
      ),
    );
  }
}
