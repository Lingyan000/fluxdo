import 'dart:async';
import 'dart:convert';

import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../constants.dart';
import '../models/invite_link.dart';
import '../models/user.dart';
import '../providers/discourse_providers.dart';
import '../providers/theme_provider.dart';
import '../services/network/exceptions/api_exception.dart';
import '../services/toast_service.dart';
import '../utils/responsive.dart';
import '../utils/time_utils.dart';
import '../l10n/s.dart';

enum _InviteExpiryPreset {
  days1(Duration(days: 1)),
  days7(Duration(days: 7)),
  days30(Duration(days: 30)),
  days90(Duration(days: 90)),
  never(null);

  const _InviteExpiryPreset(this.duration);
  final Duration? duration;

  String label(AppLocalizations l) => switch (duration?.inDays) {
    null => l.invite_never,
    1 => l.forumPrefs_day1,
    final days => l.time_days(days),
  };

  String summary(AppLocalizations l) => switch (this) {
    days1 => l.invite_summaryDay1,
    never => l.invite_summaryNever,
    _ => l.invite_summaryExpiry(label(l)),
  };
}

class InviteLinksPage extends ConsumerStatefulWidget {
  const InviteLinksPage({super.key, this.clock = DateTime.now});

  final DateTime Function() clock;

  @override
  ConsumerState<InviteLinksPage> createState() => _InviteLinksPageState();
}

class _InviteLinksPageState extends ConsumerState<InviteLinksPage> {
  static const int _maxRedemptionsAllowed = 1;
  static final String _defaultRateLimitWait = S.current.time_hours(21);
  static const Duration _inviteCooldownDuration = Duration(hours: 24);
  static const String _inviteCacheKeyPrefix = 'invite_link_cache:';

  final TextEditingController _descriptionController = TextEditingController();
  final TextEditingController _restrictionController = TextEditingController();

  _InviteExpiryPreset _expiryPreset = _InviteExpiryPreset.days1;
  bool _showAdvancedOptions = false;
  bool _isSubmitting = false;
  bool _isLoadingPending = false;
  bool _createdWithoutLink = false;
  InviteLinkResponse? _latestInvite;
  Timer? _expiryTimer;
  late final AppLifecycleListener _lifecycle;
  ProviderSubscription<AsyncValue<User?>>? _userSub;
  (int, String)? _account;
  int _revision = 0;

  bool _isCurrent(int revision) => mounted && revision == _revision;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refreshExpiry);
    _userSub = ref.listenManual<AsyncValue<User?>>(currentUserProvider, (
      _,
      next,
    ) {
      if (!next.hasValue) return;
      final user = next.value;
      final account = user == null ? null : (user.id, user.username);
      if (account == _account) return;
      final revision = ++_revision;
      setState(() {
        _account = account;
        _latestInvite = user == null ? null : _readCachedInvite(user.username);
        _isSubmitting = false;
        _createdWithoutLink = false;
        _isLoadingPending = user != null;
        _descriptionController.clear();
        _restrictionController.clear();
        _expiryPreset = _InviteExpiryPreset.days1;
      });
      _scheduleExpiry();
      if (user != null) {
        Future.microtask(() => _loadPendingInvites(user.username, revision));
      }
    }, fireImmediately: true);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _expiryTimer?.cancel();
    _descriptionController.dispose();
    _restrictionController.dispose();
    _userSub?.close();
    super.dispose();
  }

  DateTime? get _expiresAt {
    final duration = _expiryPreset.duration;
    if (duration == null) return null;
    return widget.clock().add(duration);
  }

  // 到期时才重绘。应用从后台恢复后按当前时间重新核对。
  void _scheduleExpiry() {
    _expiryTimer?.cancel();
    final details = _latestInvite?.invite;
    final expiry = details?.expiresAt;
    final now = widget.clock();
    if (expiry == null || details?.unavailableAt(now) != null) return;
    _expiryTimer = Timer(
      expiry.difference(now) + const Duration(milliseconds: 1),
      _refreshExpiry,
    );
  }

  void _refreshExpiry() {
    if (_latestInvite?.invite?.expiresAt == null) return;
    setState(_scheduleExpiry);
  }

  String? get _effectiveInviteLink {
    final link = _latestInvite?.inviteLink.trim() ?? '';
    if (link.isNotEmpty) return link;
    final key = _latestInvite?.invite?.inviteKey?.trim();
    if (key != null && key.isNotEmpty) {
      return _buildInviteLink(key);
    }
    return null;
  }

  bool get _hasInviteLink => (_effectiveInviteLink?.isNotEmpty ?? false);

  InviteLinkUnavailable? get _unavailable =>
      _latestInvite?.invite?.unavailableAt(widget.clock());

  // 点击时再核对，避免长按或切回前台时用到上一帧的链接。
  String? get _shareableLink =>
      _isSubmitting || _unavailable != null ? null : _effectiveInviteLink;

  String _buildInviteLink(String key) {
    return '${AppConstants.baseUrl}/invites/$key';
  }

  InviteLinkResponse _resolveInviteLink(InviteLinkResponse invite) {
    final link = invite.inviteLink.trim();
    if (link.isNotEmpty) return invite;
    final key = invite.invite?.inviteKey?.trim();
    if (key != null && key.isNotEmpty) {
      return InviteLinkResponse(
        inviteLink: _buildInviteLink(key),
        invite: invite.invite,
      );
    }
    return invite;
  }

  InviteLinkResponse? _pickLatestInvite(List<InviteLinkResponse> invites) {
    if (invites.isEmpty) return null;
    return invites.reduce((a, b) {
      final aTime =
          a.invite?.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bTime =
          b.invite?.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bTime.isAfter(aTime) ? b : a;
    });
  }

  // 创建接口有时只返回邀请信息。不能把历史中另一条可用链接误当作本次结果。
  InviteLinkResponse? _findCreatedInvite(
    List<InviteLinkResponse> invites,
    InviteLinkResponse created,
  ) {
    final id = created.invite?.id;
    final time = created.invite?.createdAt;
    if (id == null && time == null) return null;
    final matches = invites.where((item) {
      if (id != null) return item.invite?.id == id;
      return item.invite?.createdAt?.isAtSameMomentAs(time!) == true;
    });
    return matches.length == 1 ? matches.single : null;
  }

  String _inviteCacheKey(String username) {
    return '$_inviteCacheKeyPrefix$username';
  }

  InviteLinkResponse? _readCachedInvite(String username) {
    final prefs = ref.read(sharedPreferencesProvider);
    final cached = prefs.getString(_inviteCacheKey(username));
    if (cached == null || cached.isEmpty) return null;
    try {
      final decoded = jsonDecode(cached);
      if (decoded is Map<String, dynamic>) {
        return _resolveInviteLink(InviteLinkResponse.fromJson(decoded));
      }
      if (decoded is Map) {
        return _resolveInviteLink(
          InviteLinkResponse.fromJson(Map<String, dynamic>.from(decoded)),
        );
      }
    } catch (_) {}
    return null;
  }

  Future<void> _setResult(
    String username,
    InviteLinkResponse? invite, {
    bool created = false,
  }) async {
    setState(() {
      _latestInvite = invite;
      _createdWithoutLink = created && !_hasInviteLink;
    });
    _scheduleExpiry();
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      final key = _inviteCacheKey(username);
      if (invite == null || !_hasInviteLink) {
        await prefs.remove(key);
      } else {
        await prefs.setString(key, jsonEncode(invite.toJson()));
      }
    } catch (_) {
      // 本机缓存不可用时，仍以服务端已经确认的邀请为准。
    }
  }

  Future<void> _loadPendingInvites(
    String username,
    int revision, {
    InviteLinkResponse? created,
  }) async {
    if (!_isCurrent(revision)) return;
    try {
      final invites = await ref
          .read(discourseServiceProvider)
          .getPendingInvites(username);
      if (!_isCurrent(revision)) return;
      final latest = created == null
          ? _pickLatestInvite(invites)
          : _findCreatedInvite(invites, created);
      final resolved = latest != null ? _resolveInviteLink(latest) : null;
      if (created == null || resolved?.inviteLink.trim().isNotEmpty == true) {
        await _setResult(username, resolved);
      }
    } catch (_) {
      // 忽略失败，避免干扰手动创建流程
    } finally {
      if (_isCurrent(revision)) {
        setState(() => _isLoadingPending = false);
      }
    }
  }

  Future<void> _createInviteLink() async {
    if (_isSubmitting) return;
    final user = ref.read(currentUserProvider).value;
    if (user == null) {
      ToastService.showError(S.current.common_pleaseLogin);
      return;
    }
    if (user.trustLevel < 3) {
      ToastService.showError(S.current.invite_trustLevelTooLow);
      return;
    }

    final email = _restrictionController.text.trim();
    // 创建开始即作废先前的历史查询，包括其缓存写入和加载状态。
    final revision = ++_revision;
    setState(() {
      _isSubmitting = true;
      _isLoadingPending = false;
    });

    try {
      final result = await ref
          .read(discourseServiceProvider)
          .createInviteLink(
            maxRedemptionsAllowed: _maxRedemptionsAllowed,
            expiresAt: _expiresAt,
            description: _descriptionController.text.trim(),
            email: email.isEmpty ? null : email,
          );
      if (!_isCurrent(revision)) return;
      final resolved = _resolveInviteLink(result);
      await _setResult(user.username, resolved, created: true);
      if (!_isCurrent(revision)) return;
      if (!_hasInviteLink) {
        await _loadPendingInvites(user.username, revision, created: result);
        if (!_isCurrent(revision)) return;
      }
      ToastService.showSuccess(
        _hasInviteLink
            ? S.current.invite_linkGenerated
            : S.current.invite_created,
      );
    } catch (error) {
      if (!_isCurrent(revision)) return;
      final message = _normalizeErrorMessage(error);
      ToastService.showError(message);
      if (_latestInvite == null) {
        await _loadPendingInvites(user.username, revision);
      }
    } finally {
      if (_isCurrent(revision)) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  Future<void> _copyInviteLink() async {
    final inviteLink = _shareableLink;
    if (inviteLink == null || inviteLink.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: inviteLink));
    ToastService.showSuccess(S.current.invite_linkCopied);
  }

  void _shareInviteLink() {
    final inviteLink = _shareableLink;
    if (inviteLink == null || inviteLink.isEmpty) return;
    SharePlus.instance.share(
      ShareParams(text: inviteLink, subject: S.current.invite_shareSubject),
    );
  }

  String _normalizeErrorMessage(Object error) {
    if (error is RateLimitException) {
      final waitSeconds = error.retryAfterSeconds;
      final waitFromMessage = _extractWaitText(error.toString());
      final estimatedWait = _estimateInviteCooldownWait();
      final waitText = waitSeconds != null && waitSeconds > 0
          ? _formatWaitDuration(waitSeconds)
          : (waitFromMessage ?? estimatedWait ?? _defaultRateLimitWait);
      return S.current.invite_rateLimited(waitText);
    }

    final message = _extractErrorMessage(error);
    final rateLimitMessage = _buildRateLimitMessage(error, message);
    if (rateLimitMessage != null) {
      return rateLimitMessage;
    }
    if (message.contains('You are not permitted') ||
        message.contains('not permitted')) {
      return S.current.invite_permissionDenied;
    }
    return message.isEmpty ? S.current.invite_createFailed : message;
  }

  String _extractErrorMessage(Object error) {
    if (error is DioException) {
      final data = error.response?.data;
      if (data is Map &&
          data['errors'] is List &&
          (data['errors'] as List).isNotEmpty) {
        return _cleanErrorMessage((data['errors'] as List).join('\n'));
      }
      if (data is Map && data['message'] is String) {
        return _cleanErrorMessage(data['message'] as String);
      }
      if (data is String && data.trim().isNotEmpty) {
        return _cleanErrorMessage(data.trim());
      }
      return _cleanErrorMessage((error.message ?? error.toString()).trim());
    }
    return _cleanErrorMessage(
      error.toString().replaceFirst(RegExp(r'^Exception:\s*'), '').trim(),
    );
  }

  String _cleanErrorMessage(String message) {
    var result = message.trim();
    result = result.replaceFirst(RegExp(r'^DioException[^:]*:\s*'), '');
    result = result.replaceFirst(RegExp(r'^\s*null\s*Error\s*'), '');
    result = result.replaceFirst(RegExp(r'^\s*Error\s*'), '');
    return result.trim();
  }

  String? _buildRateLimitMessage(Object error, String message) {
    final normalized = message.toLowerCase();
    final dioError = error is DioException ? error : null;
    final isRateLimited =
        normalized.contains('too many times') ||
        normalized.contains('too many requests') ||
        normalized.contains('rate limit') ||
        normalized.contains('rate limited') ||
        normalized.contains('request too many') ||
        normalized.contains('请求过多') ||
        normalized.contains('请求过于频繁') ||
        normalized.contains('请求频繁') ||
        normalized.contains('次数过多') ||
        normalized.contains('请稍候') ||
        dioError?.response?.statusCode == 429;

    if (!isRateLimited) return null;

    if (message.contains('您执行此操作的次数过多')) {
      if (message.startsWith('出错了：')) {
        return message;
      }
      final cleaned = message.replaceFirst(RegExp(r'^[:：]+'), '');
      return '出错了：$cleaned';
    }

    final waitText =
        _extractWaitText(message) ??
        _extractWaitTextFromData(dioError?.response?.data) ??
        _extractWaitTextFromHeaders(dioError?.response?.headers) ??
        _estimateInviteCooldownWait() ??
        _defaultRateLimitWait;
    if (waitText == S.current.time_hours(21)) {
      return S.current.invite_rateLimited(S.current.time_hours(21));
    }
    return S.current.invite_rateLimited(waitText);
  }

  String? _estimateInviteCooldownWait() {
    final createdAt = _latestInvite?.invite?.createdAt;
    if (createdAt == null) return null;
    final elapsed = widget.clock().difference(createdAt);
    final remaining = _inviteCooldownDuration - elapsed;
    if (remaining.inSeconds <= 0) return null;
    return _formatWaitDuration(remaining.inSeconds);
  }

  String? _extractWaitTextFromHeaders(Headers? headers) {
    if (headers == null) return null;
    final retryAfter =
        headers.value('retry-after') ?? headers.value('Retry-After');
    final retrySeconds = int.tryParse(retryAfter ?? '');
    if (retrySeconds != null && retrySeconds > 0) {
      return _formatWaitDuration(retrySeconds);
    }

    final resetValue =
        headers.value('x-ratelimit-reset') ??
        headers.value('ratelimit-reset') ??
        headers.value('x-rate-limit-reset') ??
        headers.value('X-RateLimit-Reset');
    final resetSeconds = int.tryParse(resetValue ?? '');
    if (resetSeconds != null && resetSeconds > 0) {
      final nowSeconds = widget.clock().millisecondsSinceEpoch ~/ 1000;
      final delta = resetSeconds > 1000000000
          ? (resetSeconds - nowSeconds)
          : resetSeconds;
      if (delta > 0) {
        return _formatWaitDuration(delta);
      }
    }
    return null;
  }

  String? _extractWaitTextFromData(dynamic data) {
    if (data is Map) {
      final errors = data['errors'];
      if (errors is List) {
        for (final item in errors) {
          final text = _extractWaitText(item.toString());
          if (text != null) return text;
        }
      }
      final extras = data['extras'];
      if (extras is Map) {
        final waitSecondsRaw = extras['wait_seconds'] ?? extras['time_left'];
        final waitSeconds = int.tryParse(waitSecondsRaw?.toString() ?? '');
        if (waitSeconds != null && waitSeconds > 0) {
          return _formatWaitDuration(waitSeconds);
        }
      }
    }
    if (data is String) {
      return _extractWaitText(data);
    }
    return null;
  }

  String? _extractWaitText(String message) {
    final chineseMatch = RegExp(r'请等待\s*([0-9]+\s*(?:小时|分钟|天|秒))\s*后再试')
        .firstMatch(message);
    if (chineseMatch != null) {
      return chineseMatch.group(1);
    }

    final englishMatch = RegExp(
      r'Please wait\s+(\d+)\s+(second|seconds|minute|minutes|hour|hours|day|days)\s+before trying again',
      caseSensitive: false,
    ).firstMatch(message);
    if (englishMatch != null) {
      final value = int.tryParse(englishMatch.group(1) ?? '');
      final unit = englishMatch.group(2)?.toLowerCase();
      if (value == null || unit == null) return null;
      if (unit.startsWith('day')) return S.current.time_days(value);
      if (unit.startsWith('hour')) return S.current.time_hours(value);
      if (unit.startsWith('minute')) return S.current.time_minutes(value);
      return S.current.time_seconds(value);
    }

    return null;
  }

  String _formatWaitDuration(int seconds) {
    if (seconds >= 86400) {
      return S.current.time_days((seconds / 86400).ceil());
    }
    if (seconds >= 3600) {
      return S.current.time_hours((seconds / 3600).ceil());
    }
    if (seconds >= 60) {
      return S.current.time_minutes((seconds / 60).ceil());
    }
    return S.current.time_seconds(seconds);
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);

    return FluxScaffold(
      appBar: FluxPageBar(title: Text(context.l10n.invite_title)),
      scrollBody: (topInset) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: Breakpoints.maxContentWidth,
          ),
          child: ListView(
            padding: EdgeInsets.fromLTRB(16, 16 + topInset, 16, 16),
            children: [
              _buildCreateForm(theme),
              if (_hasInviteLink) ...[
                const SizedBox(height: 16),
                _buildResultCard(theme),
              ] else if (!_isLoadingPending) ...[
                const SizedBox(height: 16),
                _buildEmptyStateCard(theme),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCreateForm(FluxThemeData theme) {
    final l = context.l10n;
    final accent = context.emphasis.accent;
    final note = _descriptionController.text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l.invite_createLink,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 12),
        FluxListGroup(
          children: [
            FluxExpansionRow(
              initiallyExpanded: _showAdvancedOptions,
              onExpansionChanged: (expanded) =>
                  setState(() => _showAdvancedOptions = expanded),
              leading: Container(
                width: 36,
                height: 36,
                alignment: Alignment.center,
                decoration: ShapeDecoration(
                  color: accent.withValues(alpha: 0.15),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: context.shapes.borderRadius(13),
                  ),
                ),
                child: AppIcon(AppIcons.link, size: 20, color: accent),
              ),
              title: Semantics(
                hint: _showAdvancedOptions
                    ? l.invite_collapseOptions
                    : l.invite_expandOptions,
                child: ValueListenableBuilder(
                  valueListenable: _restrictionController,
                  builder: (context, value, _) {
                    final restriction = value.text.trim();
                    return Text(
                      restriction.isEmpty
                          ? l.invite_summaryAny
                          : l.invite_summaryRestricted(restriction),
                    );
                  },
                ),
              ),
              subtitle: Text(_expiryPreset.summary(l)),
              contentPadding: const EdgeInsets.symmetric(horizontal: 14),
              childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FluxTextField(
                  controller: _restrictionController,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.next,
                  autocorrect: false,
                  decoration: FluxInputDecoration(
                    labelText: l.invite_restriction,
                    hintText: l.invite_restrictionHint,
                    floatingLabelBehavior: FluxLabelBehavior.inside,
                  ),
                ),
                const SizedBox(height: 12),
                FluxTextField(
                  controller: _descriptionController,
                  maxLength: 100,
                  decoration: FluxInputDecoration(
                    labelText: l.invite_description,
                    floatingLabelBehavior: FluxLabelBehavior.inside,
                  ),
                ),
                const SizedBox(height: 12),
                _buildExpirySelector(l),
              ],
            ),
          ],
        ),
        if (!_showAdvancedOptions && note.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Text(
              l.invite_summaryNote(note),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        const SizedBox(height: 16),
        FluxButton(
          onPressed: _isSubmitting ? null : _createInviteLink,
          icon: _isSubmitting ? const FluxSpinner(size: 18) : null,
          child: Text(_isSubmitting ? l.invite_creating : l.invite_createLink),
        ),
      ],
    );
  }

  Widget _buildExpirySelector(AppLocalizations l) {
    void select(_InviteExpiryPreset preset) =>
        setState(() => _expiryPreset = preset);

    return Semantics(
      label: l.invite_expiryTime,
      container: true,
      explicitChildNodes: true,
      child: FluxSegmentedControl<_InviteExpiryPreset>(
        items: [
          for (final preset in _InviteExpiryPreset.values)
            FluxSegment(value: preset, label: preset.label(l)),
        ],
        maxSegments: _InviteExpiryPreset.values.length,
        selected: _expiryPreset,
        onSelected: select,
        fallbackBuilder: (context) => Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final preset in _InviteExpiryPreset.values)
              FluxChoiceChip(
                label: Text(preset.label(l)),
                selected: _expiryPreset == preset,
                onSelected: (_) => select(preset),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildResultCard(FluxThemeData theme) {
    final invite = _latestInvite!;
    final inviteLink = _effectiveInviteLink ?? invite.inviteLink;
    final details = invite.invite;
    final unavailable = _unavailable;
    final canShare = !_isSubmitting && unavailable == null;
    final linkStyle = theme.textTheme.bodyMedium?.copyWith(height: 1.5);
    final metadata = [
      if (unavailable == InviteLinkUnavailable.expired)
        _MetaChip(icon: AppIcons.clock, label: context.l10n.invite_linkExpired)
      else if (unavailable == InviteLinkUnavailable.exhausted)
        _MetaChip(
          icon: AppIcons.repeat,
          label: context.l10n.invite_linkExhausted,
        )
      else ...[
        if (details?.remainingUses case final count?)
          _MetaChip(
            icon: AppIcons.repeat,
            label: context.l10n.invite_usableCount(count),
          ),
        if (details?.expiresAt case final expiry?)
          _MetaChip(
            icon: AppIcons.clock,
            label: context.l10n.invite_expiryDate(
              TimeUtils.formatDetailTime(expiry),
            ),
          )
        else if (details?.noExpiry == true)
          _MetaChip(
            icon: AppIcons.infinity,
            label: context.l10n.invite_noExpiry,
          ),
      ],
    ];
    return FluxCard(
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(16),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.invite_latestResult,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: ShapeDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.45,
                ),
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(12),
                ),
              ),
              child: unavailable == null
                  ? FluxSelectableText(inviteLink, style: linkStyle)
                  : Text(inviteLink, style: linkStyle),
            ),
            if (metadata.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: metadata),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: FluxButton(
                    variant: FluxButtonVariant.outlined,
                    onPressed: canShare ? _copyInviteLink : null,
                    icon: AppIcon(AppIcons.copy),
                    child: Text(context.l10n.common_copyLink),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FluxButton(
                    onPressed: canShare ? _shareInviteLink : null,
                    icon: AppIcon(AppIcons.share),
                    child: Text(context.l10n.common_share),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyStateCard(FluxThemeData theme) {
    return FluxCard(
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(16),
      ),
      child: _createdWithoutLink
          ? Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                context.l10n.invite_createdWithoutLink,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            )
          : AppEmptyState.compact(
              icon: AppIcons.link,
              title: context.l10n.invite_noLinks,
            ),
    );
  }
}

class _MetaChip extends StatelessWidget {
  final AppIconSpec icon;
  final String label;

  const _MetaChip({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: ShapeDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: 0.45,
        ),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(999),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppIcon(icon, size: 16, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}
