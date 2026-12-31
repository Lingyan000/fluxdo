import 'package:flutter/widgets.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../theme/app_colors.dart';

class PagedListFooter extends StatelessWidget {
  const PagedListFooter({
    super.key,
    required this.hasMore,
    required this.isLoadingMore,
    required this.isLoadMoreFailed,
    required this.onRetry,
    this.onLoadMore,
    this.padding = const EdgeInsets.all(16),
  });

  final bool hasMore;
  final bool isLoadingMore;
  final bool isLoadMoreFailed;
  final VoidCallback onRetry;

  /// 自动补页暂停时，允许用户主动继续。
  final VoidCallback? onLoadMore;

  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    Widget child;
    if (isLoadMoreFailed) {
      child = FluxButton(
        variant: FluxButtonVariant.plain,
        onPressed: onRetry,
        icon: AppIcon(AppIcons.reload, size: 16),
        child: Text(context.l10n.common_loadFailedTapRetry),
      );
    } else if (isLoadingMore) {
      child = const FluxSpinner.standard();
    } else if (!hasMore) {
      child = Text(
        context.l10n.common_noMore,
        style: TextStyle(color: context.appColors.grey),
      );
    } else if (onLoadMore != null) {
      child = FluxButton(
        variant: FluxButtonVariant.plain,
        onPressed: onLoadMore,
        child: Text(context.l10n.common_nextPage),
      );
    } else {
      child = const SizedBox(height: 16);
    }

    return Padding(
      padding: padding,
      child: Center(child: child),
    );
  }
}
