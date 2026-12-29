/// 加解密弹窗共享样式：填充式输入框、消息卡片。
///
/// 解密/加密弹窗共用，避免两个文件重复同一份 decoration。
library;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 弹窗表单输入框装饰：跟随全局 [FluxInputTheme]（填充 / 描边 / 下划线），
/// 仅收紧为紧凑密度。
FluxInputDecoration cryptoSheetInputDecoration(
  FluxThemeData theme, {
  String? labelText,
  Widget? suffixIcon,
  Widget? prefixIcon,
}) {
  return FluxInputDecoration(
    labelText: labelText,
    suffixIcon: suffixIcon,
    prefixIcon: prefixIcon,
    isDense: true,
  );
}

/// 弹窗消息卡片（错误提示 / 哈希不可逆提示等）
class CryptoSheetMessageCard extends StatelessWidget {
  const CryptoSheetMessageCard({
    super.key,
    required this.icon,
    required this.color,
    required this.text,
  });

  final AppIconSpec icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: ShapeDecoration(
        color: color.withValues(alpha: 0.08),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(12),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppIcon(icon, color: color, size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: theme.textTheme.bodySmall)),
        ],
      ),
    );
  }
}

/// 结果卡片统一容器（明文/密文展示 + 操作按钮）
class CryptoSheetResultCard extends StatelessWidget {
  const CryptoSheetResultCard({
    super.key,
    required this.title,
    required this.content,
    required this.actions,
    this.monospace = false,
    this.maxContentHeight = 220,
  });

  final String title;
  final String content;
  final List<Widget> actions;

  /// 是否用等宽字体展示（密文）
  final bool monospace;
  final double maxContentHeight;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: ShapeDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(12),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxContentHeight),
            child: SingleChildScrollView(
              child: FluxSelectableText(
                content,
                style: monospace
                    ? theme.textTheme.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                      )
                    : theme.textTheme.bodyMedium,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: actions),
        ],
      ),
    );
  }
}
