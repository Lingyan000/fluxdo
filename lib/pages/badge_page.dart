import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';

import '../l10n/s.dart';
import '../models/badge.dart';
import '../providers/core_providers.dart';
import '../providers/selected_topic_provider.dart';
import '../services/emoji_handler.dart';
import '../theme/app_colors.dart';
import '../utils/fluxdo_render_callbacks.dart';
import '../widgets/badge/badge_medallion.dart';
import '../widgets/badge/badge_ui_utils.dart';
import '../widgets/common/emoji_text.dart';
import '../widgets/common/error_view.dart';
import '../widgets/common/relative_time_text.dart';
import '../widgets/common/smart_avatar.dart';
import '../widgets/layout/master_detail_layout.dart';
import '../widgets/layout/master_detail_pane_host.dart';
import 'topic_detail_page/topic_detail_page.dart';
import 'user_profile_page.dart';

typedef _BadgeQuery = ({int id, String? username});
typedef _Grant = ({UserBadge entry, BadgeUser user});
typedef _BadgeDetail = ({Badge badge, List<_Grant> grants, int total});

final _badgeDetail = FutureProvider.autoDispose
    .family<_BadgeDetail, _BadgeQuery>((ref, query) async {
      final service = ref.watch(discourseServiceProvider);
      final badge = await service.getBadge(badgeId: query.id);
      final response = await service.getBadgeUsers(
        badgeId: query.id,
        username: query.username,
      );
      final users = {for (final user in response.grantedBies) user.id: user};
      final names = {
        for (final user in response.grantedBies)
          user.username.toLowerCase(): user,
      };
      final grants = <_Grant>[];
      for (final entry in response.userBadges) {
        // 用户筛选结果可能只带用户名，缺失资料时避免把记录归给其他人。
        final username = entry.username ?? query.username;
        final user = users[entry.userId] ?? names[username?.toLowerCase()];
        if (user != null) grants.add((entry: entry, user: user));
      }
      return (badge: badge, grants: grants, total: response.totalCount);
    }, retry: (_, _) => null);

/// 徽章详情页面
class BadgePage extends ConsumerStatefulWidget {
  final int badgeId;
  final String? badgeSlug;
  final String? username; // 可选，筛选特定用户

  const BadgePage({
    super.key,
    required this.badgeId,
    this.badgeSlug,
    this.username,
  });

  @override
  ConsumerState<BadgePage> createState() => _BadgePageState();
}

class _BadgePageState extends ConsumerState<BadgePage> {
  @override
  Widget build(BuildContext context) {
    final query = (id: widget.badgeId, username: widget.username);
    final provider = _badgeDetail(query);
    final state = ref.watch(provider);
    final data = state.value;
    return MasterDetailPaneHost(
      stackProvider: selectedBadgePaneProvider,
      showSelectionHint:
          !state.hasError &&
          data?.grants.any((grant) => grant.entry.topicId != null) == true,
      master: FluxScaffold(
        appBar: FluxPageBar(title: Text(context.l10n.badge_defaultName)),
        scrollBody: (topInset) => SafeArea(
          top: false,
          child: FluxLoadingSwitcher(
            identity: query,
            loading: state.isLoading && data == null,
            loadingBuilder: (_) => Padding(
              padding: EdgeInsets.only(top: topInset),
              child: const Center(child: FluxSpinner()),
            ),
            child: state.hasError
                ? Padding(
                    padding: EdgeInsets.only(top: topInset),
                    child: ErrorView(
                      error: state.error!,
                      stackTrace: state.stackTrace,
                      onRetry: () => ref.invalidate(provider),
                    ),
                  )
                : data == null
                ? const SizedBox.shrink()
                : Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 710),
                      child: FluxRefreshIndicator(
                        edgeOffset: topInset,
                        onRefresh: () async {
                          await AsyncValue.guard(
                            () => ref.refresh(provider.future),
                          );
                        },
                        child: _buildContent(context, data, topInset),
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildContent(
    BuildContext context,
    _BadgeDetail data,
    double topInset,
  ) {
    final theme = FluxTheme.of(context);
    final l10n = context.l10n;
    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverPadding(padding: EdgeInsets.only(top: topInset)),
        SliverToBoxAdapter(child: _BadgeHeader(badge: data.badge)),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 5, 20, 7),
            child: Wrap(
              spacing: 9,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    l10n.badge_grantees,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      fontSize: 17,
                    ),
                  ),
                ),
                Text(
                  l10n.badge_granteeCount(data.total),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colors.secondary,
                    fontSize: 13.5,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (data.grants.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: FluxEmptyState(
              icon: AppEmptyIcon(AppIcons.people),
              title: l10n.badge_noGrantees,
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.only(bottom: 32),
            sliver: SliverList.separated(
              itemCount: data.grants.length,
              itemBuilder: (context, index) {
                final grant = data.grants[index];
                return _UserBadgeItem(userBadge: grant.entry, user: grant.user);
              },
              separatorBuilder: (context, index) => Padding(
                padding: const EdgeInsetsDirectional.only(start: 73, end: 20),
                child: FluxDivider(
                  height: 1,
                  color: theme.colorScheme.outlineVariant.withValues(
                    alpha: .46,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _BadgeHeader extends StatelessWidget {
  const _BadgeHeader({required this.badge});
  final Badge badge;

  Widget _description(String html, String suffix, TextStyle? style) =>
      FluxdoRenderCallbacks.generic(
        heroTagNamespace: 'badge_${badge.id}_$suffix',
      ).render(
        cookedHtml: EmojiHandler().replaceEmojis(html),
        baseTextStyle: style,
        shrinkWrapWidth: true,
        trimTopMargin: true,
        trimBottomMargin: true,
        selectionEnabled: false,
      );

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final metal = badgeMetal(context, badge.badgeType);
    final dark = theme.brightness == Brightness.dark;
    final meta = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colors.secondary,
      fontSize: 13.5,
    );
    final longDescription = badge.longDescription?.trim();
    final content = Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 22),
      child: Column(
        children: [
          CustomPaint(
            painter: BadgeLaurel(
              Color.lerp(theme.colors.surface, metal.mid, dark ? .52 : .65)!,
            ),
            child: SizedBox(
              width: 166,
              height: 96,
              child: Center(child: BadgeMedallion(badge: badge, size: 84)),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            badge.name,
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 7),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  BadgeTypeDot(metal),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      BadgeUIUtils.getBadgeTypeName(badge.badgeType),
                      style: meta?.copyWith(
                        color: dark ? metal.base : metal.shade,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
              Text(
                context.l10n.badge_grantedCount(badge.grantCount),
                style: meta,
              ),
            ],
          ),
          if (badge.description.isNotEmpty) ...[
            const SizedBox(height: 16),
            _description(
              badge.description,
              'desc',
              theme.textTheme.bodyLarge?.copyWith(fontSize: 15),
            ),
          ],
          if (longDescription != null && longDescription.isNotEmpty) ...[
            const SizedBox(height: 4),
            _description(longDescription, 'longdesc', meta),
          ],
        ],
      ),
    );
    return CustomPaint(
      painter: _BadgeGlow(metal.base.withValues(alpha: dark ? .11 : .28)),
      child: content,
    );
  }
}

/// 光晕跟随奖章，不随说明文字的行数下移，在窄栏边缘前淡出。
class _BadgeGlow extends CustomPainter {
  const _BadgeGlow(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final radiusX = math.min(size.width / 2, 160.0);
    final radiusY = math.min(size.height / 2, 80.0);
    const bounds = Rect.fromLTRB(-1, -1, 1, 1);
    final gradient = RadialGradient(
      stops: const [0, .5, .8, .96],
      colors: [
        color,
        color.withValues(alpha: color.a * .6),
        color.withValues(alpha: color.a * .1),
        color.withValues(alpha: 0),
      ],
    );
    canvas.save();
    canvas.translate(size.width / 2, radiusY);
    canvas.scale(radiusX, radiusY);
    canvas.drawRect(bounds, Paint()..shader = gradient.createShader(bounds));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BadgeGlow oldDelegate) => oldDelegate.color != color;
}

class _UserBadgeItem extends StatelessWidget {
  const _UserBadgeItem({required this.userBadge, required this.user});

  final UserBadge userBadge;
  final BadgeUser user;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final hasTopic = userBadge.topicId != null;
    final title = userBadge.topicTitle;
    void profile() => _navigateToUser(context);
    final username = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            user.username,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (user.admin == true || user.moderator == true) ...[
          const SizedBox(width: 4),
          AppIcon(
            AppIcons.shield,
            size: 14,
            color: user.admin == true
                ? context.appColors.red.shade700
                : context.appColors.blue.shade700,
          ),
        ],
      ],
    );
    final avatar = SmartAvatar(
      imageUrl: user.getAvatarUrl(),
      radius: 20,
      backgroundColor: theme.colorScheme.surfaceContainerHighest,
      fallbackText: user.username,
    );
    return FluxPressable(
      onTap: hasTopic ? () => _navigateToTopic(context) : profile,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
        child: Row(
          children: [
            if (hasTopic)
              FluxPressable(
                onTap: profile,
                semanticLabel: user.username,
                borderRadius: context.shapes.borderRadius(20),
                child: avatar,
              )
            else
              avatar,
            const SizedBox(width: 13),
            Expanded(
              child: FluxRowContent(
                title: hasTopic
                    ? FluxPressable(onTap: profile, child: username)
                    : username,
                value: RelativeTimeText(
                  dateTime: userBadge.grantedAt,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colors.secondary,
                  ),
                ),
                subtitle: title == null || title.isEmpty
                    ? null
                    : Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: Row(
                          children: [
                            AppIcon(
                              AppIcons.article,
                              size: 15,
                              color: context.emphasis.accent,
                            ),
                            const SizedBox(width: 5),
                            Expanded(
                              child: EmojiText(
                                title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  height: 1.45,
                                  color: hasTopic
                                      ? theme.colors.link
                                      : theme.colors.secondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _navigateToUser(BuildContext context) {
    // 宽屏进本页右栏,窄屏全屏 push(平行视界宿主标准分流)。
    if (MasterDetailLayout.canShowBothPanesFor(context)) {
      ProviderScope.containerOf(
        context,
        listen: false,
      ).read(selectedBadgePaneProvider.notifier).selectProfile(user.username);
      return;
    }
    Navigator.push(
      context,
      InteractionPageRoute(
        builder: (_) => UserProfilePage(username: user.username),
      ),
    );
  }

  void _navigateToTopic(BuildContext context) {
    if (userBadge.topicId != null) {
      if (MasterDetailLayout.canShowBothPanesFor(context)) {
        ProviderScope.containerOf(context, listen: false)
            .read(selectedBadgePaneProvider.notifier)
            .select(
              topicId: userBadge.topicId!,
              scrollToPostNumber: userBadge.postNumber,
            );
        return;
      }
      Navigator.push(
        context,
        InteractionPageRoute(
          builder: (_) => TopicDetailPage(
            topicId: userBadge.topicId!,
            scrollToPostNumber: userBadge.postNumber,
          ),
        ),
      );
    }
  }
}
