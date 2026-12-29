import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../constants.dart';
import '../../l10n/s.dart';
import '../../models/mention_user.dart';
import '../../utils/time_utils.dart';
import '../common/app_bottom_sheet.dart';
import '../common/smart_avatar.dart';
import '../user/user_card.dart';

/// 旧帖群组时区。正文仅展示人数最多的几行，分钟刷新不遍历成员。
class GroupTimezones extends StatefulWidget {
  const GroupTimezones({
    super.key,
    required this.group,
    required this.zones,
    this.expanded = false,
    this.topInset = 0,
  });

  final String group;
  final bool expanded;
  final double topInset;
  final Map<String, List<MentionUser>> zones;

  @override
  State<GroupTimezones> createState() => _GroupTimezonesState();
}

class _GroupTimezonesState extends State<GroupTimezones> {
  static const _limit = 4;
  late final _now = ValueNotifier(DateTime.now());
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _tick();
  }

  void _tick() {
    final now = DateTime.now();
    _now.value = now;
    _timer = Timer(Duration(seconds: 60 - now.second), _tick);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _now.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final group = widget.group;
    final members = widget.zones;
    final zones = members.entries.toList()
      ..sort((a, b) {
        final bySize = b.value.length.compareTo(a.value.length);
        return bySize != 0 ? bySize : a.key.compareTo(b.key);
      });
    Widget row(MapEntry<String, List<MentionUser>> zone) =>
        _ZoneRow(zone: zone.key, members: zone.value, now: _now);
    if (widget.expanded) {
      return ListView.builder(
        shrinkWrap: true,
        padding: EdgeInsets.only(top: widget.topInset),
        itemCount: zones.length,
        itemBuilder: (_, index) => row(zones[index]),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 4),
        for (final zone in zones.take(_limit)) row(zone),
        if (zones.length > _limit)
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => AppBottomSheet.show<void>(
              context: context,
              title: '${context.l10n.editor_timezones} · @$group',
              maxHeightFactor: .72,
              scrollBuilder: (_, topInset) => GroupTimezones(
                group: group,
                zones: members,
                expanded: true,
                topInset: topInset,
              ),
            ),
            child: Text('${context.l10n.common_viewAll} (${zones.length})'),
          ),
      ],
    );
  }
}

class _ZoneRow extends StatelessWidget {
  const _ZoneRow({
    required this.zone,
    required this.members,
    required this.now,
  });
  final String zone;
  final List<MentionUser> members;
  final ValueNotifier<DateTime> now;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final secondary = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final label = members.length == 1
        ? '@${members.single.username}'
        : context.l10n.group_memberCount(members.length);
    final clock = ValueListenableBuilder(
      valueListenable: now,
      builder: (_, time, _) {
        final local = TimeUtils.convertToZone(time, zone);
        return Text(
          local == null ? '—' : TimeUtils.formatClockTime(local),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleMedium?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        );
      },
    );
    return FluxPressable(
      borderRadius: context.shapes.borderRadius(8),
      onTap: () {
        if (members.length == 1) {
          _showMember(context, members.single);
          return;
        }
        AppBottomSheet.show<void>(
          context: context,
          title: '$zone · $label',
          maxHeightFactor: .72,
          contentPadding: EdgeInsets.zero,
          builder: (_) => _Members(members: members),
        );
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact =
              constraints.maxWidth <
              MediaQuery.textScalerOf(context).scale(320);
          final location = Text(
            zone,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: compact
                ? theme.textTheme.bodySmall?.copyWith(color: secondary?.color)
                : secondary,
          );
          return Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                if (compact)
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [clock, location],
                    ),
                  )
                else ...[
                  clock,
                  const SizedBox(width: 10),
                  Expanded(child: location),
                ],
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth * .42,
                  ),
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
                const SizedBox(width: 2),
                AppIcon(
                  AppIcons.chevronRight,
                  size: 18,
                  color: secondary?.color,
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

void _showMember(BuildContext context, MentionUser user) {
  final box = context.findRenderObject() as RenderBox?;
  if (box == null || !box.hasSize) return;
  showUserCard(
    context: context,
    anchorRect: box.localToGlobal(Offset.zero) & box.size,
    username: user.username,
    nameFallback: user.name,
    avatarFallbackUrl: user.getAvatarUrl(AppConstants.baseUrl, size: 144),
  );
}

class _Members extends StatefulWidget {
  const _Members({required this.members});
  final List<MentionUser> members;

  @override
  State<_Members> createState() => _MembersState();
}

class _MembersState extends State<_Members> {
  final _search = TextEditingController();
  late List<MentionUser> _matches = widget.members;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _filter(String text) {
    final query = text.trim().replaceFirst(RegExp(r'^@'), '').toLowerCase();
    setState(() {
      _matches = query.isEmpty
          ? widget.members
          : widget.members
                .where(
                  (member) =>
                      member.username.toLowerCase().contains(query) ||
                      (member.name?.toLowerCase().contains(query) ?? false),
                )
                .toList();
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final searchable = widget.members.length > 8;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (searchable)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: FluxInputShell(
              child: FluxTextField(
                controller: _search,
                onChanged: _filter,
                textInputAction: TextInputAction.search,
                decoration: FluxInputDecoration(
                  hintText: s.group_searchMembers,
                  prefixIcon: AppIcon(AppIcons.magnifier),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : FluxIconButton(
                          label: s.common_clear,
                          onPressed: () {
                            _search.clear();
                            _filter('');
                          },
                          icon: AppIcon(AppIcons.close),
                        ),
                ),
              ),
            ),
          ),
        Flexible(
          child: _matches.isEmpty
              ? FluxEmptyState(
                  icon: AppIcon(AppIcons.searchEmpty),
                  title: s.search_noResults,
                )
              : ListView.builder(
                  key: ValueKey(_search.text),
                  shrinkWrap: !searchable,
                  itemCount: _matches.length,
                  itemBuilder: (context, index) {
                    final user = _matches[index];
                    final name = user.name?.trim();
                    return FluxListRow(
                      leading: SmartAvatar(
                        imageUrl: user.getAvatarUrl(
                          AppConstants.baseUrl,
                          size: 96,
                        ),
                        radius: 16,
                        fallbackText: user.username,
                      ),
                      title: Text(
                        '@${user.username}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle:
                          name != null &&
                              name.isNotEmpty &&
                              name != user.username
                          ? Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            )
                          : null,
                      onTap: () => _showMember(context, user),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
