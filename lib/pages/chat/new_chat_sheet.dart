import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/utils/avatar_url.dart';

import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../models/chat/chat_channel.dart';
import '../../models/mention_user.dart';
import '../../providers/discourse_providers.dart';
import '../../services/toast_service.dart';
import '../../utils/url_helper.dart';
import '../../widgets/common/app_bottom_sheet.dart';
import '../../widgets/common/error_view.dart';
import '../../widgets/common/smart_avatar.dart';

/// 新建会话:搜人多选;单选=1:1 私聊(自动复用旧会话),多选=群聊
Future<ChatChannel?> showNewChatSheet(BuildContext context) async {
  final selected = await showUserPickerSheet(
    context,
    title: S.current.chat_newChat,
    confirmLabel: (count) => count > 1
        ? S.current.chat_createGroup(count)
        : S.current.chat_startChat,
  );
  if (selected == null || selected.isEmpty || !context.mounted) return null;
  try {
    final service = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(discourseServiceProvider);
    return await service.createDirectMessageChannel(
      targetUsernames: selected.map((u) => u.username).toList(),
      // 1:1 upsert 复用旧会话;群聊也 upsert,避免误触重复建群
      upsert: true,
    );
  } catch (e) {
    ToastService.showError(e.toString());
    return null;
  }
}

/// 通用搜人多选弹层(新建会话/群聊拉人共用),返回选中的用户
Future<List<MentionUser>?> showUserPickerSheet(
  BuildContext context, {
  required String title,
  required String Function(int count) confirmLabel,
}) {
  return AppBottomSheet.showDraggable<List<MentionUser>>(
    context: context,
    title: title,
    initialSize: 0.75,
    bodyBuilder: (sheetContext, scrollController) => _UserPickerBody(
      scrollController: scrollController,
      confirmLabel: confirmLabel,
    ),
  );
}

class _UserPickerBody extends ConsumerStatefulWidget {
  final ScrollController scrollController;
  final String Function(int count) confirmLabel;

  const _UserPickerBody({
    required this.scrollController,
    required this.confirmLabel,
  });

  @override
  ConsumerState<_UserPickerBody> createState() => _UserPickerBodyState();
}

class _UserPickerBodyState extends ConsumerState<_UserPickerBody> {
  final TextEditingController _searchController = TextEditingController();
  Timer? _debounce;
  int _searchVersion = 0;
  AsyncValue<List<MentionUser>>? _results;
  final List<MentionUser> _selected = [];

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
      return response.users;
    });
    if (!mounted || version != _searchVersion) return;
    setState(() => _results = results);
  }

  void _retry() => _onSearchChanged(_searchController.text, retry: true);

  void _toggle(MentionUser user) {
    setState(() {
      final index = _selected.indexWhere((u) => u.username == user.username);
      if (index >= 0) {
        _selected.removeAt(index);
      } else {
        _selected.add(user);
      }
    });
  }

  void _confirm() {
    if (_selected.isEmpty) return;
    Navigator.pop(context, List<MentionUser>.unmodifiable(_selected));
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Column(
      children: [
        // 搜索框 + 创建按钮
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: FluxTextField(
                  controller: _searchController,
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
              const SizedBox(width: 10),
              FluxButton(
                onPressed: _selected.isEmpty ? null : _confirm,
                child: Text(widget.confirmLabel(_selected.length)),
              ),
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
                      onDeleted: () => _toggle(user),
                    ),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 4),
        Expanded(child: LayoutBuilder(builder: _buildResults)),
      ],
    );
  }

  Widget _buildResults(BuildContext context, BoxConstraints bounds) {
    final l10n = context.l10n;
    final results = _results;
    final users = results?.value;
    if (users != null && users.isNotEmpty) {
      return ListView.builder(
        controller: widget.scrollController,
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
        itemCount: users.length,
        itemBuilder: (context, index) {
          final user = users[index];
          return _UserResultTile(
            user: user,
            selected: _selected.any((u) => u.username == user.username),
            onTap: () => _toggle(user),
          );
        },
      );
    }

    // 键盘和已选用户会压缩列表，优先保证提示与重试操作可见。
    final compact = bounds.maxHeight < FluxSpacing.touchTarget * 5;
    return FluxSheetPlaceholder(
      controller: widget.scrollController,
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
          action: FluxButton(onPressed: _retry, child: Text(l10n.common_retry)),
        ),
      },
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
  final VoidCallback onTap;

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
