import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';

import '../l10n/s.dart';
import '../models/badge.dart';
import '../providers/core_providers.dart';
import '../providers/theme_provider.dart' show sharedPreferencesProvider;
import '../widgets/badge/my_badges_skeleton.dart';
import '../widgets/badge/my_badges_view.dart';
import '../widgets/common/error_view.dart';
import 'badge_page.dart';

/// 接口已按徽章合并授予记录。统计不同徽章的数量，重复获得次数留在单项上。
final _myBadges = FutureProvider.autoDispose
    .family<Map<BadgeType, List<UserBadge>>, String>((ref, username) async {
      final response = await ref
          .watch(discourseServiceProvider)
          .getUserBadges(username: username);
      final groups = <BadgeType, List<UserBadge>>{};
      for (final entry in response.userBadges) {
        final type = entry.badge?.badgeType;
        if (type != null) (groups[type] ??= []).add(entry);
      }
      return groups;
    }, retry: (_, _) => null);

class MyBadgesPage extends ConsumerStatefulWidget {
  const MyBadgesPage({super.key});

  @override
  ConsumerState<MyBadgesPage> createState() => _MyBadgesPageState();
}

class _MyBadgesPageState extends ConsumerState<MyBadgesPage> {
  static const _layoutKey = 'my_badges_list';
  late bool _list =
      ref.read(sharedPreferencesProvider).getBool(_layoutKey) ?? false;

  void _toggleView() {
    setState(() => _list = !_list);
    ref.read(sharedPreferencesProvider).setBool(_layoutKey, _list);
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(currentUserProvider);
    final username = account.value?.username;
    final badges = username == null ? null : ref.watch(_myBadges(username));
    final groups = badges?.value;
    final l10n = context.l10n;
    Widget content(int columns, double topInset) {
      if (username == null || badges == null) {
        return Padding(
          padding: EdgeInsets.only(top: topInset),
          child: ErrorView(
            error: account.error ?? Exception(l10n.error_unauthorizedExpired),
            stackTrace: account.stackTrace,
            onRetry: () => ref.invalidate(currentUserProvider),
          ),
        );
      }
      final provider = _myBadges(username);
      if (badges.hasError) {
        return Padding(
          padding: EdgeInsets.only(top: topInset),
          child: ErrorView(
            error: badges.error!,
            stackTrace: badges.stackTrace,
            onRetry: () => ref.invalidate(provider),
          ),
        );
      }
      return FluxRefreshIndicator(
        edgeOffset: topInset,
        onRefresh: () async {
          // 请求失败通过上面的 ErrorView 展示。
          await AsyncValue.guard(() => ref.refresh(provider.future));
        },
        child: MyBadgesView(
          username: username,
          groups: groups ?? const {},
          list: _list,
          columns: columns,
          topInset: topInset,
          onOpen: (badge) => Navigator.of(context).push(
            InteractionPageRoute<void>(
              builder: (_) => BadgePage(
                badgeId: badge.id,
                badgeSlug: badge.slug,
                username: username,
              ),
            ),
          ),
        ),
      );
    }

    return FluxScaffold(
      appBar: FluxPageBar(
        title: Text(l10n.myBadges_title),
        actions: [
          if (groups != null && groups.isNotEmpty)
            FluxIconButton(
              label: _list ? l10n.myBadges_showGrid : l10n.myBadges_showList,
              icon: AppIcon(
                _list ? AppIcons.grid : AppIcons.detailedList,
                size: 20,
              ),
              onPressed: _toggleView,
            ),
        ],
      ),
      scrollBody: (topInset) => SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: _list ? 752 : 822),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth - 32;
                // 每格至少容纳绶带、角标和六个汉字，按当前窗格宽度重新分列。
                final textSize = MediaQuery.textScalerOf(context).scale(14);
                final minWidth = math.max(100.0, textSize * 6 + 12);
                final columns = (width / minWidth).floor().clamp(1, 6);
                return FluxLoadingSwitcher(
                  identity: username ?? '',
                  loading:
                      groups == null &&
                      (badges?.isLoading ?? account.isLoading),
                  loadingBuilder: (_) => Padding(
                    padding: EdgeInsets.only(top: topInset),
                    child: MyBadgesSkeleton(list: _list, columns: columns),
                  ),
                  child: content(columns, topInset),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
