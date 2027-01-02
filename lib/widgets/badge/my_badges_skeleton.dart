import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../common/skeleton.dart';
import 'badge_ui_utils.dart';

/// 骨架沿用当前视图和可用列数，顶栏由页面保持可用。
class MyBadgesSkeleton extends StatelessWidget {
  const MyBadgesSkeleton({
    super.key,
    required this.list,
    required this.columns,
  });

  final bool list;
  final int columns;

  @override
  Widget build(BuildContext context) => Skeleton(
    child: ListView(
      padding: BadgeUIUtils.myBadgesPadding,
      physics: const NeverScrollableScrollPhysics(),
      children: [
        const SkeletonBox(height: 85, borderRadius: 20),
        for (var group = 0; group < 2; group++) ...[
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 25, 4, 18),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: SkeletonBox(width: 70, height: 16),
            ),
          ),
          if (list)
            const FluxListGroup(
              children: [
                _RowPlaceholder(),
                _RowPlaceholder(),
                _RowPlaceholder(),
              ],
            )
          else
            for (var row = 0; row <= group; row++)
              Padding(
                padding: EdgeInsets.only(top: row == 0 ? 4 : 24),
                child: Row(
                  children: [
                    for (var i = 0; i < columns; i++)
                      const Expanded(
                        child: Column(
                          children: [
                            SkeletonCircle(size: 61),
                            SizedBox(height: 16),
                            SkeletonBox(width: 70, height: 14),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
        ],
      ],
    ),
  );
}

class _RowPlaceholder extends StatelessWidget {
  const _RowPlaceholder();

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.all(14),
    child: Row(
      children: [
        SkeletonCircle(size: 43),
        SizedBox(width: 13),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SkeletonBox(width: 80, height: 15),
              SizedBox(height: 8),
              SkeletonBox(height: 13),
            ],
          ),
        ),
      ],
    ),
  );
}
