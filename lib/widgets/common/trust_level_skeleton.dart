import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import 'skeleton.dart';

/// 与信任要求页共用摘要和分组的内容宽度。
const trustLevelContentWidth = 680.0;

class TrustLevelSkeleton extends StatelessWidget {
  const TrustLevelSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    return Skeleton(
      child: CustomScrollView(
        slivers: [
          FluxSliverBar.large(
            title: Text(context.l10n.trustLevel_appBarTitle),
            backgroundMode:
                FluxBarTheme.of(context).backgroundMode ??
                FluxBarBackground.blur,
            expandedHeight: 180,
            expandedContent: Padding(
              padding: EdgeInsets.only(left: safe.left, right: safe.right),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: trustLevelContentWidth,
                  ),
                  child: const Padding(
                    padding: EdgeInsets.fromLTRB(20, 8, 20, 16),
                    child: Row(
                      spacing: 12,
                      children: [
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 9,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SkeletonBox(width: 132, height: 16),
                              SkeletonBox(width: 110, height: 28),
                              SkeletonBox(width: 165, height: 14),
                            ],
                          ),
                        ),
                        SkeletonCircle(size: 92),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          SliverSafeArea(
            top: false,
            sliver: SliverToBoxAdapter(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: trustLevelContentWidth,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        FluxListGroup(
                          outerRadius: 16,
                          children: [
                            for (var i = 0; i < 2; i++)
                              const Padding(
                                padding: EdgeInsets.all(16),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  spacing: 12,
                                  children: [
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        SkeletonBox(width: 70, height: 16),
                                        SkeletonBox(
                                          width: 60,
                                          height: 24,
                                          borderRadius: 16,
                                        ),
                                      ],
                                    ),
                                    SkeletonBox(width: 92, height: 20),
                                    SkeletonBox(
                                      width: double.infinity,
                                      height: 5,
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                        const Padding(
                          padding: EdgeInsets.fromLTRB(4, 20, 4, 8),
                          child: SkeletonBox(width: 110, height: 18),
                        ),
                        FluxListGroup(
                          outerRadius: 16,
                          children: [
                            for (var i = 0; i < 3; i++)
                              const Padding(
                                padding: EdgeInsets.all(16),
                                child: Row(
                                  spacing: 12,
                                  children: [
                                    SkeletonCircle(size: 18),
                                    SkeletonBox(width: 68, height: 16),
                                    Spacer(),
                                    SkeletonBox(width: 40, height: 14),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
