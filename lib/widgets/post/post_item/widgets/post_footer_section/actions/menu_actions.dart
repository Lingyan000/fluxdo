part of '../post_footer_section.dart';

enum _PostMenuGroup { quick, post, share, manage, danger, debug }

extension _PostFooterMenuActions on _PostFooterSectionState {
  Future<void> _sharePost() async {
    // 与话题详情页的「分享回复」同口径:走 buildShareUrl 并遵守匿名分享偏好,
    // 否则同一个动作在两个入口生成的链接不一样(带不带 ?u=)
    final username = ref.read(currentUserProvider).value?.username ?? '';
    final url = ShareUtils.buildShareUrl(
      path: '/t/topic/${widget.topicId}/${widget.post.postNumber}',
      username: username,
      anonymousShare: ref.read(preferencesProvider).anonymousShare,
    );
    await SharePlus.instance.share(ShareParams(text: url));
  }

  void _showFlagDialog(BuildContext context) {
    showAppBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: FluxSwatches.transparent,
      enableDrag: false, // 举报表单(card):禁止下滑误关
      builder: (context) => PostFlagSheet(
        postId: widget.post.id,
        postUsername: widget.post.username,
        service: _service,
        onSuccess: () => ToastService.showSuccess(S.current.post_flagSubmitted),
      ),
    );
  }

  void _showDeleteConfirmDialog(BuildContext context, FluxThemeData theme) {
    showAppDialog(
      context: context,
      builder: (ctx) => FluxAlertDialog(
        title: Text(context.l10n.post_deleteReplyTitle),
        content: Text(context.l10n.post_deleteReplyConfirm),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.l10n.common_cancel),
          ),
          FluxButton(
            onPressed: () {
              Navigator.pop(ctx);
              _deletePost();
            },
            style: FluxButtonStyle.fixed(
              backgroundColor: theme.colorScheme.error,
            ),
            child: Text(context.l10n.common_delete),
          ),
        ],
      ),
    );
  }

  Future<void> _tipPost() async {
    final post = widget.post;
    try {
      final credentials = await ref.read(ldcRewardCredentialsProvider.future);
      if (!mounted || widget.post.id != post.id) return;
      if (credentials == null) {
        ToastService.showError(S.current.toast_rewardNotConfigured);
        return;
      }
    } catch (error) {
      debugPrint('[LdcReward] 读取凭证失败: $error');
      if (mounted) {
        ToastService.showError(
          S.current.common_operationFailed(error.toString()),
        );
      }
      return;
    }
    showLdcRewardSheet(
      context,
      RewardTargetInfo(
        userId: post.userId!,
        username: post.username,
        name: post.name,
        avatarUrl: post.getAvatarUrl(),
        topicId: widget.topicId,
        postId: post.id,
      ),
    );
  }

  Future<void> _showMoreMenu(BuildContext anchor) async {
    // 点击时再读取权限与偏好，避免每层帖子常驻监听。
    final viewer = ref.read(currentUserProvider).value;
    final post = widget.post;
    final labels = context.l10n;
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final accent = context.emphasis.accent;

    AdaptiveMenuItem<VoidCallback> debugCopy(String label, String content) =>
        AdaptiveMenuItem(
          mobileGroup: _PostMenuGroup.debug,
          label: label,
          subtitle: labels.post_debugLength(content.length),
          icon: AppIcons.debug,
          foregroundColor: colors.tertiary,
          value: () async {
            await Clipboard.setData(ClipboardData(text: content));
            ToastService.showSuccess(labels.post_debugCopied(content.length));
          },
        );

    final action = await showAdaptiveMenu<VoidCallback>(
      context: context,
      anchorContext: anchor,
      mobileMaxHeightFactor: .7,
      mobileQuickGroup: _PostMenuGroup.quick,
      items: [
        if (widget.onShowPostDetail case final detail?)
          AdaptiveMenuItem(
            mobileGroup: _PostMenuGroup.post,
            icon: widget.postDetailLabel != null
                ? AppIcons.openInNew
                : AppIcons.article,
            label: widget.postDetailLabel ?? labels.post_detail,
            value: detail,
          ),
        if (widget.onReply case final reply?)
          AdaptiveMenuItem(
            mobileGroup: _PostMenuGroup.quick,
            icon: AppIcons.reply,
            label: labels.common_reply,
            value: reply,
          ),
        if (post.canEdit && widget.onEdit != null)
          AdaptiveMenuItem(
            mobileGroup: _PostMenuGroup.post,
            icon: AppIcons.compose,
            label: labels.common_edit,
            foregroundColor: accent,
            value: widget.onEdit!,
          ),
        if (ref.read(preferencesProvider).aiTranslationEnabled)
          AdaptiveMenuItem(
            mobileGroup: _PostMenuGroup.quick,
            icon: AppIcons.translate,
            label: labels.ai_translationMenuLabel,
            value: () =>
                showAiTranslationSheet(context, cookedHtml: post.cooked),
          ),
        AdaptiveMenuItem(
          mobileGroup: _PostMenuGroup.share,
          icon: AppIcons.share,
          label: labels.common_shareLink,
          value: _sharePost,
        ),
        if (widget.onShareAsImage case final share?)
          AdaptiveMenuItem(
            mobileGroup: _PostMenuGroup.share,
            icon: AppIcons.photo,
            label: labels.post_generateShareImage,
            value: share,
          ),
        if (viewer != null &&
            viewer.username != post.username &&
            post.userId != null)
          AdaptiveMenuItem(
            mobileGroup: _PostMenuGroup.manage,
            icon: AppIcons.tip,
            label: labels.post_tipLdc,
            value: _tipPost,
          ),
        if (viewer != null && (post.canAcceptAnswer || post.canUnacceptAnswer))
          AdaptiveMenuItem(
            mobileGroup: _PostMenuGroup.manage,
            icon: _isAcceptedAnswer ? AppIcons.solved : AppIcons.unanswered,
            label: _isAcceptedAnswer
                ? labels.post_unacceptSolution
                : labels.post_acceptSolution,
            foregroundColor: _isAcceptedAnswer ? context.appColors.green : null,
            enabled: !_isTogglingAnswer,
            value: _toggleSolution,
          ),
        if (viewer != null)
          AdaptiveMenuItem(
            mobileGroup: _PostMenuGroup.quick,
            icon: AppIcons.bookmark,
            iconFill: _isBookmarked ? 1 : 0,
            iconColor: _isBookmarked ? colors.primary : null,
            label: _isBookmarked
                ? labels.bookmark_editBookmark
                : labels.common_addBookmark,
            value: _isBookmarked ? _editBookmark : _addBookmark,
          ),
        if (widget.canAssignPost && widget.onAssignPost != null)
          AdaptiveMenuItem(
            mobileGroup: _PostMenuGroup.manage,
            icon: AppIcons.assignUser,
            label: labels.post_assignPost,
            value: widget.onAssignPost!,
          ),
        if (viewer != null)
          AdaptiveMenuItem(
            mobileGroup: _PostMenuGroup.danger,
            icon: AppIcons.report,
            label: labels.common_report,
            destructive: true,
            value: () => _showFlagDialog(context),
          ),
        if (viewer != null && post.canRecover)
          AdaptiveMenuItem(
            mobileGroup: _PostMenuGroup.manage,
            icon: AppIcons.history,
            label: labels.common_restore,
            foregroundColor: accent,
            enabled: !_isDeleting,
            value: _recoverPost,
          ),
        if (viewer != null && post.canDelete && !post.isDeleted)
          AdaptiveMenuItem(
            mobileGroup: _PostMenuGroup.danger,
            icon: AppIcons.trash,
            label: labels.common_delete,
            destructive: true,
            enabled: !_isDeleting,
            value: () => _showDeleteConfirmDialog(context, theme),
          ),
        if (kDebugMode) ...[
          AdaptiveMenuDivider<VoidCallback>(),
          debugCopy(labels.post_copyCookedHtml, post.cooked),
          if (post.effectiveSignature case final signature?)
            debugCopy(labels.post_copySignature, signature),
        ],
      ],
    );
    // 楼层可能在菜单打开期间被列表回收或复用。
    if (mounted && widget.post.id == post.id) action?.call();
  }
}
