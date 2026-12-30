import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/utils/avatar_url.dart';

import '../../l10n/s.dart';
import '../../models/chat/chat_channel.dart';
import '../../models/mention_user.dart';
import '../../providers/discourse_providers.dart';
import '../../utils/chat_action_feedback.dart';
import '../../utils/url_helper.dart';
import '../../widgets/common/app_bottom_sheet.dart';
import '../../widgets/common/error_view.dart';
import '../../widgets/common/smart_avatar.dart';

/// 直接创建和从私聊建群共用选人页。请求成功后才关闭，失败保留搜索和选择。
Future<ChatChannel?> showNewChatSheet(
  BuildContext context, {
  String? existingPeer,
}) {
  final service = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(discourseServiceProvider);
  final l = context.l10n;
  int total(int count) => count + (existingPeer == null ? 0 : 1);
  return _showUserPicker<ChatChannel>(
    context,
    title: existingPeer == null ? l.chat_newChat : l.chat_upgradeToGroup,
    confirmLabel: (count) =>
        total(count) > 1 ? l.chat_createGroup(total(count)) : l.chat_startChat,
    feedback: (
      busy: l.chat_creating,
      retry: l.chat_retryCreate,
      failure: (count) =>
          total(count) > 1 ? l.chat_createGroupFailed : l.chat_startFailed,
    ),
    excludedUsername: existingPeer,
    onConfirm: (selected) => service.createDirectMessageChannel(
      targetUsernames: [
        ?existingPeer,
        for (final user in selected) user.username,
      ],
      upsert: true,
    ),
  );
}

Future<bool?> showAddChatMembersSheet(BuildContext context, int channelId) {
  final service = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(discourseServiceProvider);
  final l = context.l10n;
  return _showUserPicker<bool>(
    context,
    title: l.chat_addMembers,
    confirmLabel: l.chat_addMembersConfirm,
    feedback: (
      busy: l.common_loading,
      retry: l.common_retry,
      failure: (_) => l.chat_addMembersFailed,
    ),
    onConfirm: (selected) async {
      await service.addChatChannelMembers(channelId, [
        for (final user in selected) user.username,
      ]);
      return true;
    },
  );
}

/// 其他页面仅选人，不创建会话。
Future<List<MentionUser>?> showUserPickerSheet(
  BuildContext context, {
  required String title,
  required String Function(int count) confirmLabel,
}) => _showUserPicker<List<MentionUser>>(
  context,
  title: title,
  confirmLabel: confirmLabel,
  onConfirm: (selected) => selected,
);

typedef _PickerFeedback = ({
  String busy,
  String retry,
  String Function(int) failure,
});

Future<T?> _showUserPicker<T extends Object>(
  BuildContext context, {
  required String title,
  required String Function(int) confirmLabel,
  required FutureOr<T> Function(List<MentionUser>) onConfirm,
  _PickerFeedback? feedback,
  String? excludedUsername,
}) {
  return AppBottomSheet.showDraggable<T>(
    context: context,
    title: title,
    initialSize: 0.75,
    bodyBuilder: (sheetContext, scrollController) => _UserPickerBody<T>(
      scrollController: scrollController,
      confirmLabel: confirmLabel,
      onConfirm: onConfirm,
      feedback: feedback,
      excludedUsername: excludedUsername,
    ),
  );
}

class _UserPickerBody<T extends Object> extends ConsumerStatefulWidget {
  final ScrollController scrollController;
  final String Function(int count) confirmLabel;
  final FutureOr<T> Function(List<MentionUser>) onConfirm;
  final _PickerFeedback? feedback;
  final String? excludedUsername;

  const _UserPickerBody({
    required this.scrollController,
    required this.confirmLabel,
    required this.onConfirm,
    this.feedback,
    this.excludedUsername,
  });

  @override
  ConsumerState<_UserPickerBody<T>> createState() => _UserPickerBodyState<T>();
}

class _UserPickerBodyState<T extends Object>
    extends ConsumerState<_UserPickerBody<T>> {
  final TextEditingController _searchController = TextEditingController();
  final _searchKey = GlobalKey();
  Timer? _debounce;
  int _searchVersion = 0;
  AsyncValue<List<MentionUser>>? _results;
  final List<MentionUser> _selected = [];
  bool _submitting = false;
  String? _failure;

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String term, {bool retry = false}) {
    _debounce?.cancel();
    // 输入变化立即使旧请求失效，包括清空后重新输入同一个用户名。
    final version = ++_searchVersion;
    final query = term.trim();
    if (retry && query.isNotEmpty) {
      unawaited(_search(query, version));
      return;
    }
    if (_results != null) setState(() => _results = null);
    if (query.isEmpty) return;
    _debounce = Timer(
      const Duration(milliseconds: 300),
      () => _search(query, version),
    );
  }

  Future<void> _search(String query, int version) async {
    setState(() => _results = const AsyncLoading());
    final results = await AsyncValue.guard(() async {
      final response = await ref
          .read(discourseServiceProvider)
          .searchUsers(
            term: query,
            includeGroups: false,
            throwOnError: true,
            limit: 10,
          );
      return response.users
          .where((u) => u.username != widget.excludedUsername)
          .toList();
    });
    if (!mounted || version != _searchVersion) return;
    setState(() => _results = results);
  }

  void _retry() => _onSearchChanged(_searchController.text, retry: true);

  void _toggle(MentionUser user) {
    if (_submitting) return;
    setState(() {
      _failure = null;
      final index = _selected.indexWhere((u) => u.username == user.username);
      if (index >= 0) {
        _selected.removeAt(index);
      } else {
        _selected.add(user);
      }
    });
  }

  Future<void> _confirm() async {
    if (_selected.isEmpty || _submitting) return;
    final selected = List<MentionUser>.unmodifiable(_selected);
    final route = ModalRoute.of<T>(context);
    if (route == null || !route.isCurrent) return;
    final feedback = widget.feedback;
    setState(() {
      _submitting = true;
      _failure = null;
    });
    late final T result;
    try {
      result = await widget.onConfirm(selected);
    } catch (error) {
      if (!mounted || !route.isActive) return;
      setState(() {
        _submitting = false;
        _failure = chatActionErrorMessage(
          error,
          feedback?.failure(selected.length) ??
              context.l10n.error_requestFailed,
          timeoutMessage: context.l10n.chat_selectionTimeout,
        );
      });
      return;
    }
    if (!mounted || !route.isActive) return;
    if (route.isCurrent) {
      Navigator.of(context).pop(result);
    } else {
      // 已切换到其他页面，仅收起原选人层，不触发调用方继续跳转。
      Navigator.of(context).removeRoute(route);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final feedback = widget.feedback;
    final confirm = FluxButton(
      onPressed: _selected.isEmpty || _submitting ? null : _confirm,
      child: Text(
        feedback != null && _submitting
            ? feedback.busy
            : feedback != null && _failure != null
            ? feedback.retry
            : widget.confirmLabel(_selected.length),
      ),
    );
    final header = Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: FluxTextField(
                  key: _searchKey,
                  controller: _searchController,
                  readOnly: _submitting,
                  autofocus: true,
                  onChanged: _onSearchChanged,
                  decoration: FluxInputDecoration(
                    hintText: context.l10n.chat_searchUserHint,
                    hintStyle: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.5,
                      ),
                    ),
                    prefixIcon: AppIcon(AppIcons.magnifier, size: 20),
                    isDense: true,
                    filled: true,
                    fillColor: theme.colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.4),
                    border: FluxOutlineBorder(
                      borderRadius: context.shapes.borderRadius(20),
                      borderSide: BorderSide.none,
                    ),
                    enabledBorder: FluxOutlineBorder(
                      borderRadius: context.shapes.borderRadius(20),
                      borderSide: BorderSide.none,
                    ),
                    focusedBorder: FluxOutlineBorder(
                      borderRadius: context.shapes.borderRadius(20),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                  ),
                ),
              ),
              if (feedback == null) ...[const SizedBox(width: 10), confirm],
            ],
          ),
        ),
        // 已选用户 chips
        if (_selected.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                for (final user in _selected)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FluxInputChip(
                      avatar: SmartAvatar(
                        imageUrl: _avatarUrl(user),
                        radius: 10,
                        fallbackText: user.username,
                      ),
                      label: Text(user.username),
                      onDeleted: _submitting ? null : () => _toggle(user),
                    ),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 4),
      ],
    );
    final footer = feedback == null || _selected.isEmpty
        ? null
        : Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      _failure ?? '',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                confirm,
              ],
            ),
          );
    return LayoutBuilder(
      builder: (context, bounds) {
        // 键盘压低面板时，让搜索和已选成员随结果滚动。保留输入焦点，
        // 仅在连一行结果都放不下时才将提交操作一同放入滚动区。
        final line = MediaQuery.textScalerOf(context).scale(16);
        final target = FluxSpacing.touchTarget + (line - 16).clamp(0, 32);
        final scrollHeader = bounds.maxHeight < target * 5;
        final scrollFooter = bounds.maxHeight < target * 2.5;
        return Column(
          children: [
            if (!scrollHeader) header,
            Expanded(
              child: LayoutBuilder(
                builder: (context, viewport) => CustomScrollView(
                  controller: widget.scrollController,
                  slivers: [
                    if (scrollHeader) SliverToBoxAdapter(child: header),
                    if (scrollFooter && footer != null)
                      SliverToBoxAdapter(child: footer),
                    _buildResults(context, viewport),
                  ],
                ),
              ),
            ),
            if (!scrollFooter && footer != null) footer,
          ],
        );
      },
    );
  }

  Widget _buildResults(BuildContext context, BoxConstraints bounds) {
    final l10n = context.l10n;
    final results = _results;
    final users = results?.value;
    if (users != null && users.isNotEmpty) {
      return SliverPadding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
        sliver: SliverList.builder(
          itemCount: users.length,
          itemBuilder: (context, index) {
            final user = users[index];
            return _UserResultTile(
              user: user,
              selected: _selected.any((u) => u.username == user.username),
              onTap: _submitting ? null : () => _toggle(user),
            );
          },
        ),
      );
    }

    // 键盘和已选用户会压缩列表，优先保证提示与重试操作可见。
    final compact = bounds.maxHeight < FluxSpacing.touchTarget * 5;
    return SliverFillRemaining(
      hasScrollBody: false,
      child: Center(
        child: switch (results) {
          null => const SizedBox.shrink(),
          AsyncLoading() => const FluxSpinner(),
          AsyncData() => FluxEmptyState(
            icon: compact
                ? const SizedBox.shrink()
                : AppEmptyIcon(AppIcons.searchEmpty),
            title: l10n.mention_noUserFound,
            message: l10n.chat_userSearchNoMatchHint,
          ),
          AsyncError(:final error) when compact => Padding(
            padding: const EdgeInsets.symmetric(horizontal: FluxSpacing.medium),
            child: InlineErrorView(
              error: error,
              message: l10n.chat_userSearchFailed,
              onRetry: _retry,
              compact: true,
            ),
          ),
          AsyncError() => FluxEmptyState(
            icon: AppIcon(AppIcons.cloudOff),
            title: l10n.chat_userSearchFailed,
            message: l10n.common_checkNetworkRetry,
            action: FluxButton(
              onPressed: _retry,
              child: Text(l10n.common_retry),
            ),
          ),
        },
      ),
    );
  }

  static String? _avatarUrl(MentionUser user) {
    final template = user.avatarTemplate;
    if (template == null || template.isEmpty) return null;
    return UrlHelper.resolveUrlWithCdn(AvatarUrl.resolve(template, size: 96));
  }
}

/// 搜索结果行:头像 + 用户名/昵称 + 选中勾
class _UserResultTile extends StatelessWidget {
  final MentionUser user;
  final bool selected;
  final VoidCallback? onTap;

  const _UserResultTile({
    required this.user,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final avatarUrl = _UserPickerBodyState._avatarUrl(user);
    return FluxPressable(
      onTap: onTap,
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          children: [
            SmartAvatar(
              imageUrl: avatarUrl,
              radius: 19,
              fallbackText: user.username,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(user.username, style: theme.textTheme.bodyLarge),
                  if (user.name?.isNotEmpty == true)
                    Text(
                      user.name!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 150),
              child: selected
                  ? AppIcon(
                      AppIcons.checkCircle,
                      key: const ValueKey('on'),
                      fill: 1,
                      color: context.emphasis.selected,
                    )
                  : AppIcon(
                      AppIcons.radioButtonOff,
                      key: const ValueKey('off'),
                      color: theme.colorScheme.outlineVariant,
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
