import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:html/dom.dart' as html_dom;
import 'package:html/parser.dart' as html_parser;
import 'package:intl/intl.dart';

import '../l10n/s.dart';
import '../models/user.dart';
import '../providers/core_providers.dart';
import '../services/log/log_writer.dart';
import '../services/network/discourse_dio.dart';
import '../services/network/webview/webview_adapter_settings_service.dart';
import '../theme/app_colors.dart';
import '../widgets/browser/browser_document_loader.dart';
import '../widgets/common/empty_list_view.dart';
import '../widgets/common/error_view.dart';
import '../widgets/common/trust_level_skeleton.dart';

class TrustLevelRequirementsPage extends ConsumerStatefulWidget {
  const TrustLevelRequirementsPage({super.key});

  @override
  ConsumerState<TrustLevelRequirementsPage> createState() =>
      _TrustLevelRequirementsPageState();
}

class _TrustLevelRequirementsPageState
    extends ConsumerState<TrustLevelRequirementsPage> {
  bool _isLoading = true;
  Object? _error;
  StackTrace? _errorStack;
  TrustLevelData? _data;
  bool _useBrowser = false;
  int _requestId = 0;
  CancelToken? _cancelToken;
  static const _documentUrl = 'https://connect.linux.do/';

  @override
  void initState() {
    super.initState();
    _fetchData();
  }

  Future<void> _fetchData() async {
    final requestId = ++_requestId;
    _cancelToken?.cancel();
    setState(() {
      _isLoading = true;
      _error = null;
      _errorStack = null;
      _useBrowser = WebViewAdapterSettingsService.instance.effectiveEnabled;
    });
    LogWriter.instance.write({
      'type': 'network',
      'event': 'trust_level_transport_selected',
      'transport': _useBrowser ? 'browser_navigation' : 'dio',
      'persistentWebViewEnabled':
          WebViewAdapterSettingsService.instance.persistentEnabled,
      'sessionFallbackEnabled':
          WebViewAdapterSettingsService.instance.sessionFallbackEnabled,
    });
    if (_useBrowser) return;

    final dio = DiscourseDio.create();
    final cancelToken = _cancelToken = CancelToken();
    try {
      final response = await dio.get<String>(
        _documentUrl,
        cancelToken: cancelToken,
      );
      if (!mounted || requestId != _requestId) return;

      if (response.statusCode == 200) {
        await _parseHtml(response.data ?? '', requestId);
      } else {
        if (!mounted) return;
        setState(() {
          _error = Exception(
            S.current.trustLevel_requestFailed(response.statusCode ?? 0),
          );
          _isLoading = false;
        });
      }
    } catch (e, s) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _error = e;
        _errorStack = s;
        _isLoading = false;
      });
    } finally {
      dio.close(force: true);
    }
  }

  @override
  void dispose() {
    _requestId++;
    _cancelToken?.cancel();
    super.dispose();
  }

  Future<void> _parseHtml(String htmlContent, int requestId) async {
    try {
      final document = html_parser.parse(htmlContent);

      final cardDiv = document.querySelector('div.card');
      if (cardDiv == null) {
        throw Exception(S.current.trustLevel_parseNotFound);
      }

      final emptyState = await _parseEmptyState(cardDiv);
      if (emptyState != null) {
        if (!mounted || requestId != _requestId) return;
        setState(() {
          _data = emptyState;
          _isLoading = false;
        });
        return;
      }

      // 1. Title & Badge & Status Text
      final titleEl = cardDiv.querySelector('h2.card-title');
      final title = titleEl?.text.trim() ?? S.current.trustLevel_title;

      final badgeEl = cardDiv.querySelector('.badge');
      final badgeText = badgeEl?.text.trim() ?? '';
      // badge-success / badge-danger / badge-warning
      final Set<String> badgeClasses = badgeEl?.classes ?? <String>{};
      final badgeType = badgeClasses.contains('badge-success')
          ? TlBadgeType.success
          : badgeClasses.contains('badge-danger')
          ? TlBadgeType.danger
          : TlBadgeType.warning;

      // 2. Subtitle
      final subtitleEl = cardDiv.querySelector('.card-subtitle');
      final subtitle = subtitleEl?.text.trim() ?? '';

      // 3. Rings
      final ringEls = cardDiv.querySelectorAll('.tl3-ring');
      final rings = ringEls.map((el) {
        final label = el.querySelector('.tl3-ring-label')?.text.trim() ?? '';
        final circle = el.querySelector('.tl3-ring-circle');
        final isMet = circle?.classes.contains('met') ?? false;

        final style = circle?.attributes['style'] ?? '';
        final val = _parseCssVar(style, '--val');
        final max = _parseCssVar(style, '--max');

        return TlRingData(
          label: label,
          current: val.toInt(),
          max: max.toInt(),
          isMet: isMet,
        );
      }).toList();

      // 4. Bars
      final barEls = cardDiv.querySelectorAll('.tl3-bar-item');
      final bars = barEls.map((el) {
        final label = el.querySelector('.tl3-bar-label')?.text.trim() ?? '';
        final nums = el.querySelector('.tl3-bar-nums')?.text.trim() ?? '';
        final fill = el.querySelector('.tl3-bar-fill');
        final isMet = fill?.classes.contains('met') ?? false;

        final style = fill?.attributes['style'] ?? '';
        final val = _parseCssVar(style, '--val');
        final max = _parseCssVar(style, '--max');

        return TlBarData(
          label: label,
          current: nums.isEmpty && max > 0 ? val.toStringAsFixed(0) : nums,
          target: max.toStringAsFixed(0),
          progress: max > 0 ? (val / max).clamp(0.0, 1.0) : 0.0,
          isMet: isMet,
        );
      }).toList();

      // 5. Quotas
      final quotaEls = cardDiv.querySelectorAll('.tl3-quota-card');
      final quotas = quotaEls.map((el) {
        final label = el.querySelector('.tl3-quota-label')?.text.trim() ?? '';
        final nums = el.querySelector('.tl3-quota-nums')?.text.trim() ?? '';
        // "met" class on card normally, if it has "unmet", it is red
        final isMet = !el.classes.contains('unmet');

        // Count used slots
        final slots = el.querySelectorAll('.tl3-slot.used').length;

        return TlQuotaData(
          label: label,
          value: nums,
          isMet: isMet,
          usedSlots: slots,
          totalSlots: el.querySelectorAll('.tl3-slot').length,
        );
      }).toList();

      // 6. Vetos
      final vetoEls = cardDiv.querySelectorAll('.tl3-veto-item');
      final vetos = vetoEls.map((el) {
        final isMet = !el.classes.contains('unmet');

        // If unmet, we actually display the back face data which might be different or at least red.
        final front = el.querySelector('.tl3-veto-front');
        final back = el.querySelector('.tl3-veto-back');

        final targetFace = isMet ? front : back;

        final label =
            targetFace?.querySelector('.tl3-veto-label')?.text.trim() ?? '';
        final desc =
            targetFace?.querySelector('.tl3-veto-desc')?.text.trim() ?? '';
        final value =
            targetFace?.querySelector('.tl3-veto-value')?.text.trim() ?? '';

        return TlVetoData(label: label, desc: desc, value: value, isMet: isMet);
      }).toList();

      // 7. Footer
      final hintEl = cardDiv.querySelector('.text-hint');
      final footerHint = hintEl?.text.trim() ?? '';

      final statusEl = cardDiv.querySelector('.status-met, .status-unmet');
      final statusText = statusEl?.text.trim() ?? '';
      final isStatusMet = statusEl?.classes.contains('status-met') ?? false;

      if (!mounted || requestId != _requestId) return;
      setState(() {
        _data = TrustLevelData(
          title: title,
          badgeText: badgeText,
          badgeType: badgeType,
          subtitle: subtitle,
          rings: rings,
          bars: bars,
          quotas: quotas,
          vetos: vetos,
          footerHint: footerHint,
          statusText: statusText,
          isStatusMet: isStatusMet,
        );
        _isLoading = false;
      });
    } catch (e, s) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _error = e;
        _errorStack = s;
        _isLoading = false;
      });
    }
  }

  Future<TrustLevelData?> _parseEmptyState(html_dom.Element cardDiv) async {
    if (!cardDiv.classes.contains('empty-state')) {
      return null;
    }

    final title = cardDiv.querySelector('h2.card-title')?.text.trim();
    final paragraphs = cardDiv
        .querySelectorAll('p')
        .map((el) => el.text.trim())
        .where((text) => text.isNotEmpty)
        .toList();

    if ((title == null || title.isEmpty) && paragraphs.isEmpty) {
      return null;
    }

    final allText = [title, ...paragraphs].whereType<String>().join(' ');
    final currentLevel = _parseCurrentTrustLevel(allText);
    final summary = await _loadUserSummaryOrNull();
    if (!mounted) return null;

    return TrustLevelData(
      title: title?.isNotEmpty == true ? title! : S.current.trustLevel_title,
      badgeText: '',
      badgeType: TlBadgeType.warning,
      subtitle: paragraphs.isNotEmpty ? paragraphs.first : '',
      rings: const [],
      bars: const [],
      quotas: const [],
      vetos: const [],
      footerHint: paragraphs.length > 1 ? paragraphs.sublist(1).join('\n') : '',
      statusText: '',
      isStatusMet: false,
      isEmptyState: true,
      currentLevel: currentLevel,
      fallbackRequirements: _buildFallbackRequirements(currentLevel, summary),
    );
  }

  Future<UserSummary?> _loadUserSummaryOrNull() async {
    try {
      return await ref.read(userSummaryProvider.future);
    } catch (_) {
      return mounted ? ref.read(userSummaryProvider).value : null;
    }
  }

  int? _parseCurrentTrustLevel(String text) {
    final patterns = [
      RegExp(r'当前\s*(\d+)\s*级'),
      RegExp(r'当前信任等级[:：]?\s*(\d+)'),
      RegExp(r'(\d+)\s*级用户'),
    ];

    for (final pattern in patterns) {
      final match = pattern.firstMatch(text);
      if (match == null) continue;
      return int.tryParse(match.group(1) ?? '');
    }

    return null;
  }

  List<TlFallbackRequirement> _buildFallbackRequirements(
    int? level,
    UserSummary? summary,
  ) {
    final l10n = context.l10n;
    final minutes = summary == null ? null : summary.timeRead ~/ 60;

    TlFallbackRequirement activity(
      String label,
      int? value,
      int target, {
      String unit = '',
    }) => TlFallbackRequirement(
      label: label,
      currentValue: value,
      requiredValue: target,
      unit: unit,
    );
    TlFallbackRequirement interaction(String label, int? value, int target) =>
        TlFallbackRequirement(
          label: label,
          currentValue: value,
          requiredValue: target,
          section: TlSection.interaction,
        );
    // 个人统计不包含合规记录，不能把缺失的值视作零次。
    TlFallbackRequirement limit(String label, int target) =>
        TlFallbackRequirement(
          label: label,
          currentValue: null,
          requiredValue: target,
          section: TlSection.compliance,
        );

    switch (level) {
      case 0:
        return [
          activity(l10n.profileStats_topicsEntered, summary?.topicsEntered, 5),
          activity(l10n.profileStats_postsRead, summary?.postsReadCount, 30),
          activity(
            l10n.profileStats_timeRead,
            minutes,
            10,
            unit: l10n.common_minute,
          ),
        ];
      case 1:
        return [
          activity(l10n.profileStats_daysVisited, summary?.daysVisited, 15),
          interaction(l10n.profileStats_likesGiven, summary?.likesGiven, 1),
          interaction(
            l10n.profileStats_likesReceived,
            summary?.likesReceived,
            1,
          ),
          interaction(l10n.common_reply, summary?.postCount, 3),
          activity(l10n.profileStats_topicsEntered, summary?.topicsEntered, 20),
          activity(l10n.profileStats_postsRead, summary?.postsReadCount, 100),
          activity(
            l10n.profileStats_timeRead,
            minutes,
            60,
            unit: l10n.common_minute,
          ),
        ];
      case 2:
      case 3:
      case 4:
        return [
          activity(l10n.profileStats_daysVisited, summary?.daysVisited, 50),
          interaction(l10n.common_reply, summary?.postCount, 10),
          activity(
            l10n.profileStats_topicsEntered,
            summary?.topicsEntered,
            500,
          ),
          activity(l10n.profileStats_postsRead, summary?.postsReadCount, 20000),
          interaction(l10n.profileStats_likesGiven, summary?.likesGiven, 30),
          interaction(
            l10n.profileStats_likesReceived,
            summary?.likesReceived,
            20,
          ),
          limit(l10n.trustLevel_flaggedPosts, 5),
          limit(l10n.trustLevel_flaggingUsers, 5),
          limit(l10n.trustLevel_silenced, 0),
          limit(l10n.trustLevel_suspended, 0),
        ];
      default:
        return const [];
    }
  }

  double _parseCssVar(String style, String varName) {
    final regex = RegExp('$varName:\\s*([0-9.]+)');
    final match = regex.firstMatch(style);
    if (match != null) {
      return double.tryParse(match.group(1) ?? '0') ?? 0;
    }
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading && _useBrowser) {
      final requestId = _requestId;
      return FluxScaffold(
        appBar: FluxPageBar(title: Text(context.l10n.trustLevel_appBarTitle)),
        body: SafeArea(
          child: BrowserDocumentLoader(
            key: ValueKey(requestId),
            url: _documentUrl,
            onDocument: (html) => _parseHtml(html, requestId),
            onError: (error, stack) {
              if (!mounted || requestId != _requestId) return;
              setState(() {
                _error = error;
                _errorStack = stack;
                _isLoading = false;
              });
            },
          ),
        ),
      );
    }

    return FluxScaffold(
      body: _isLoading
          ? const TrustLevelSkeleton()
          : _error != null
          ? ErrorView(
              error: _error!,
              stackTrace: _errorStack,
              onRetry: _fetchData,
            )
          : FluxRefreshIndicator(
              onRefresh: _fetchData,
              child: _data == null
                  ? EmptyListView(
                      state: FluxEmptyState(
                        icon: AppEmptyIcon(AppIcons.verifiedUser),
                        title: context.l10n.common_noData,
                      ),
                    )
                  : TrustLevelProgressView(data: _data!),
            ),
    );
  }
}

/// 已加载的信任要求。总数只统计站点实际返回的条目，参考进度不参与。
class TrustLevelProgressView extends StatelessWidget {
  const TrustLevelProgressView({super.key, required this.data});

  final TrustLevelData data;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = FluxTheme.of(context);
    final items = _Requirement.fromData(context, data);
    final pending = [
      for (final item in items)
        if (item.met == false && item.isCompliance) item,
      for (final item in items)
        if (item.met == false && !item.isCompliance) item,
    ];
    final met = items.where((item) => item.met == true).toList();
    final unknown = items.where((item) => item.met == null).toList();
    final groups = <TlSection, List<_Requirement>>{};
    for (final item in met) {
      (groups[item.section] ??= []).add(item);
    }
    final hasTotal = !data.isEmptyState && items.isNotEmpty;
    final headline = switch (pending) {
      _ when !hasTotal => data.badgeText,
      [] when data.badgeText.isNotEmpty => data.badgeText,
      [] when data.statusText.isNotEmpty && !data.isStatusMet =>
        l10n.trustLevel_notMet,
      [] => l10n.trustLevel_allMet,
      _ when pending.every((item) => item.isCompliance) =>
        l10n.trustLevel_complianceFailed,
      _ => l10n.trustLevel_remaining(pending.length),
    };
    final notes = {
      if (data.statusText.isNotEmpty && data.statusText != headline)
        data.statusText,
      if (data.footerHint.isNotEmpty) data.footerHint,
    };
    final safe = MediaQuery.paddingOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = (constraints.maxWidth - safe.horizontal).clamp(
          0.0,
          trustLevelContentWidth,
        );
        final inset = (constraints.maxWidth - safe.horizontal - width) / 2;
        final left = safe.left + inset + 16;
        final right = safe.right + inset + 16;
        return CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            _summary(
              context,
              padding: EdgeInsets.fromLTRB(left + 4, 8, right + 4, 16),
              width: width - 40,
              headline: headline,
              done: met.length,
              total: hasTotal ? items.length : 0,
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(left, 4, right, 32 + safe.bottom),
              sliver: SliverList.list(
                children: [
                  if (data.isEmptyState && items.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 4, 4, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 4,
                        children: [
                          Text(
                            data.currentLevel == null
                                ? l10n.trustLevel_reference
                                : l10n.trustLevel_referenceLevel(
                                    data.currentLevel! + 1,
                                  ),
                            style: theme.textTheme.titleSmall,
                          ),
                          Text(
                            l10n.trustLevel_referenceHint,
                            style: theme.text.detail,
                          ),
                        ],
                      ),
                    ),
                  if (pending.isNotEmpty)
                    FluxListGroup(
                      outerRadius: 16,
                      children: [for (final item in pending) _PendingRow(item)],
                    ),
                  if (met.isNotEmpty) ...[
                    _sectionTitle(context, l10n.trustLevel_met, met.length),
                    FluxListGroup(
                      outerRadius: 16,
                      children: [
                        for (final entry in groups.entries)
                          _completedGroup(
                            context,
                            entry.key,
                            entry.value,
                            initiallyExpanded: entry.key == groups.keys.first,
                          ),
                      ],
                    ),
                  ],
                  if (unknown.isNotEmpty) ...[
                    _sectionTitle(context, l10n.common_unknown, unknown.length),
                    FluxListGroup(
                      outerRadius: 16,
                      children: [
                        for (final item in unknown)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 4,
                            ),
                            child: _CompactRow(item),
                          ),
                      ],
                    ),
                  ],
                  if (notes.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 16, 4, 0),
                      child: Text(
                        notes.join('\n'),
                        style: theme.text.detail.copyWith(
                          color: theme.colors.secondary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _sectionTitle(BuildContext context, String label, int count) {
    final theme = FluxTheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
      child: Semantics(
        header: true,
        child: Text.rich(
          TextSpan(
            text: label,
            style: theme.textTheme.titleSmall,
            children: [
              TextSpan(
                text: ' · ${context.l10n.trustLevel_items(count)}',
                style: theme.text.detail.copyWith(
                  color: theme.colors.secondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _completedGroup(
    BuildContext context,
    TlSection section,
    List<_Requirement> entries, {
    required bool initiallyExpanded,
  }) {
    final l10n = context.l10n;
    final theme = FluxTheme.of(context);
    final (label, icon) = switch (section) {
      TlSection.activity => (l10n.trustLevel_activity, AppIcons.pulse),
      TlSection.interaction => (l10n.trustLevel_interaction, AppIcons.comment),
      TlSection.compliance => (
        l10n.trustLevel_compliance,
        AppIcons.verifiedUser,
      ),
    };
    return FluxExpansionRow(
      key: PageStorageKey(section),
      initiallyExpanded: initiallyExpanded,
      leading: AppIcon(icon, size: 18, color: theme.colors.secondary),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      title: FluxRowContent(
        title: Text(label, style: theme.textTheme.titleSmall),
        value: Text(
          l10n.trustLevel_items(entries.length),
          style: theme.text.detail.copyWith(color: theme.colors.secondary),
        ),
      ),
      children: [
        for (final (i, item) in entries.indexed) ...[
          if (i > 0) const FluxDivider(height: 1, thickness: .5),
          _CompactRow(item),
        ],
      ],
    );
  }

  Widget _summary(
    BuildContext context, {
    required EdgeInsets padding,
    required double width,
    required String headline,
    required int done,
    required int total,
  }) {
    final theme = FluxTheme.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final scale = scaler.scale(16) / 16;
    final diameter = total > 0
        ? math.min(width, 92 * scale.clamp(1.0, 1.5))
        : 0.0;
    final stack = total > 0 && width < diameter + 12 + 160 * scale;
    final columnWidth = total > 0 && !stack ? width - diameter - 12 : width;
    final mainStyle = theme.text.title.copyWith(
      fontSize: 28,
      height: 1.25,
      fontWeight: FontWeight.w600,
    );
    final titleStyle = headline.isEmpty
        ? mainStyle
        : theme.text.body.copyWith(
            fontSize: 15,
            color: theme.colors.secondary,
            fontWeight: FontWeight.w500,
          );
    final subtitleStyle = theme.text.detail.copyWith(
      fontSize: 13,
      color: theme.colors.secondary,
    );
    // 按窗格内实际可用文字宽度测高，滚动折叠时沿用展开布局。
    double measure(String text, TextStyle style, [double inset = 0]) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: DefaultTextStyle.of(context).style.merge(style),
        ),
        textDirection: Directionality.of(context),
        textScaler: scaler,
        locale: Localizations.maybeLocaleOf(context),
      )..layout(maxWidth: math.max(1, columnWidth - inset));
      final height = painter.height;
      painter.dispose();
      return height;
    }

    final textHeight =
        math.max(18.0, measure(data.title, titleStyle, 24)) +
        (headline.isEmpty ? 0 : 6 + measure(headline, mainStyle)) +
        (data.subtitle.isEmpty ? 0 : 4 + measure(data.subtitle, subtitleStyle));
    final height = stack
        ? textHeight + 12 + diameter
        : math.max(textHeight, diameter);
    final summary = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            AppIcon(
              AppIcons.verifiedUser,
              size: 18,
              color: theme.colors.secondary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Semantics(
                header: true,
                child: Text(data.title, style: titleStyle),
              ),
            ),
          ],
        ),
        if (headline.isNotEmpty) ...[
          const SizedBox(height: 6),
          if (data.badgeText.isNotEmpty && data.badgeText != headline)
            FluxTooltip(
              message: data.badgeText,
              child: Text(headline, style: mainStyle),
            )
          else
            Text(headline, style: mainStyle),
        ],
        if (data.subtitle.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(data.subtitle, style: subtitleStyle),
        ],
      ],
    );
    final ring = _RequirementRing(done: done, total: total, diameter: diameter);
    const toolbarHeight = 64.0;
    return FluxSliverBar.large(
      title: Text(context.l10n.trustLevel_appBarTitle),
      backgroundMode:
          FluxBarTheme.of(context).backgroundMode ?? FluxBarBackground.blur,
      toolbarHeight: toolbarHeight,
      expandedHeight: toolbarHeight + height.ceil() + padding.vertical,
      expandedContent: Padding(
        padding: padding,
        child: total == 0
            ? Align(alignment: Alignment.centerLeft, child: summary)
            : stack
            ? Column(spacing: 12, children: [summary, ring])
            : Row(
                spacing: 12,
                children: [
                  Expanded(child: summary),
                  ring,
                ],
              ),
      ),
    );
  }
}

/// 合并站点上的圆环、条形、合规上限与限制记录。只在数值明确时计算差额，
/// 是否达标始终以站点标记为准。缺少个人统计时 [met] 为 null。
class _Requirement {
  const _Requirement({
    required this.section,
    required this.label,
    required this.met,
    required this.current,
    this.target,
    this.difference,
    this.progress,
    this.description = '',
  });

  final TlSection section;
  final String label;
  final bool? met;
  final String current;
  final String? target;
  final String? difference;
  final double? progress;
  final String description;

  bool get isCompliance => section == TlSection.compliance;

  static final _ratio = RegExp(r'^([0-9]+)(?:[/／]([0-9]+))?$');
  static final _days = RegExp(r'天[数數]|日數|\bdays?\b', caseSensitive: false);

  static List<_Requirement> fromData(
    BuildContext context,
    TrustLevelData data,
  ) {
    final l10n = context.l10n;
    final decimal = NumberFormat.decimalPattern(
      Localizations.localeOf(context).toString(),
    );

    _Requirement numeric(
      TlSection section,
      String label,
      bool? met,
      int? current,
      int target, {
      String unit = '',
    }) {
      final isLimit = section == TlSection.compliance;
      String withUnit(int n) {
        final value = decimal.format(n);
        if (unit.isNotEmpty) return '$value $unit';
        if (_days.hasMatch(label)) return l10n.trustLevel_days(value);
        return met == false ? l10n.trustLevel_quantity(value) : value;
      }

      final known = current != null && target > 0 && !isLimit;
      return _Requirement(
        section: section,
        label: label,
        met: met,
        current: current == null ? '—' : decimal.format(current),
        target: isLimit
            ? l10n.trustLevel_limit(decimal.format(target))
            : target > 0
            ? withUnit(target)
            : null,
        difference: known && current < target && met == false
            ? l10n.trustLevel_difference(withUnit(target - current))
            : null,
        progress: known ? (current / target).clamp(0.0, 1.0) : null,
      );
    }

    if (data.isEmptyState) {
      return [
        for (final item in data.fallbackRequirements)
          numeric(
            item.section,
            item.label,
            item.isMet,
            item.currentValue,
            item.requiredValue,
            unit: item.unit,
          ),
      ];
    }

    _Requirement fromText(
      TlSection section,
      String label,
      bool met,
      String text,
      int? fallbackTarget, {
      double? progress,
    }) {
      final match = _ratio.firstMatch(text.replaceAll(RegExp(r'[,，\s]'), ''));
      final current = int.tryParse(match?[1] ?? '');
      final target = int.tryParse(match?[2] ?? '') ?? fallbackTarget;
      if (current != null && target != null && target > 0) {
        return numeric(section, label, met, current, target);
      }
      return _Requirement(
        section: section,
        label: label,
        met: met,
        current: text.isEmpty ? '—' : text,
        progress: progress,
      );
    }

    return [
      for (final ring in data.rings)
        numeric(
          TlSection.activity,
          ring.label,
          ring.isMet,
          ring.current,
          ring.max,
        ),
      for (final bar in data.bars)
        fromText(
          TlSection.interaction,
          bar.label,
          bar.isMet,
          bar.current,
          int.tryParse(bar.target),
          progress: bar.progress,
        ),
      for (final quota in data.quotas)
        fromText(
          TlSection.compliance,
          quota.label,
          quota.isMet,
          quota.value.isEmpty && quota.totalSlots > 0
              ? quota.usedSlots.toString()
              : quota.value,
          quota.totalSlots,
        ),
      for (final veto in data.vetos)
        _Requirement(
          section: TlSection.compliance,
          label: veto.label,
          met: veto.isMet,
          current: veto.value.isEmpty ? '—' : veto.value,
          description: veto.desc,
        ),
    ];
  }
}

const _digits = [FontFeature.tabularFigures()];

class _RequirementRing extends StatelessWidget {
  const _RequirementRing({
    required this.done,
    required this.total,
    required this.diameter,
  });
  final int done;
  final int total;
  final double diameter;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final met = context.l10n.trustLevel_met;
    return Semantics(
      label: met,
      value: '$done / $total',
      excludeSemantics: true,
      child: CustomPaint(
        painter: _SegmentPainter(
          done,
          total,
          done == total ? context.appColors.green : context.emphasis.accent,
          theme.colorScheme.outlineVariant.withValues(alpha: .48),
        ),
        child: SizedBox.square(
          dimension: diameter,
          child: Center(
            child: SizedBox(
              width: diameter * .7,
              height: diameter * .56,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text.rich(
                      TextSpan(
                        text: '$done',
                        style: theme.text.title.copyWith(
                          fontFeatures: _digits,
                          fontSize: 22,
                          height: 1.2,
                        ),
                        children: [
                          TextSpan(
                            text: ' / $total',
                            style: theme.text.detail.copyWith(
                              fontSize: 13,
                              color: theme.colors.secondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      met,
                      style: theme.text.detail.copyWith(
                        color: theme.colors.secondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 每一段代表一项要求，直接绘制静态分段，避免常驻波形动画。
class _SegmentPainter extends CustomPainter {
  const _SegmentPainter(this.done, this.total, this.active, this.track);

  final int done;
  final int total;
  final Color active;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.shortestSide * .06;
    final rect = (Offset.zero & size).deflate(stroke);
    final step = 2 * math.pi / total;
    final gap = total == 1 ? 0.0 : math.min(.08, step * .24);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    for (var i = 0; i < total; i++) {
      paint.color = i < done ? active : track;
      canvas.drawArc(
        rect,
        -math.pi / 2 + step * i + gap / 2,
        step - gap,
        false,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_SegmentPainter oldDelegate) =>
      done != oldDelegate.done ||
      total != oldDelegate.total ||
      active != oldDelegate.active ||
      track != oldDelegate.track;
}

class _PendingRow extends StatelessWidget {
  const _PendingRow(this.item);
  final _Requirement item;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final color = item.isCompliance
        ? context.appColors.red
        : context.emphasis.accent;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FluxRowContent(
            title: Text(item.label, style: theme.textTheme.titleSmall),
            value: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: ShapeDecoration(
                color: color.withValues(alpha: .1),
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(16),
                ),
              ),
              child: Text(
                item.difference ?? context.l10n.trustLevel_notMet,
                style: theme.text.detail.copyWith(
                  color: color,
                  fontWeight: FontWeight.w600,
                  fontFeatures: _digits,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          _Reading(item, prominent: true),
          if (item.description.isNotEmpty)
            Text(
              item.description,
              style: theme.text.detail.copyWith(color: theme.colors.secondary),
            ),
          if (item.progress case final progress?) ...[
            const SizedBox(height: 10),
            FluxLinearProgress(
              value: progress,
              minHeight: 5,
              color: color,
              trackColor: theme.colorScheme.outlineVariant.withValues(
                alpha: .48,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _CompactRow extends StatelessWidget {
  const _CompactRow(this.item);
  final _Requirement item;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: FluxRowContent(
        title: Text(item.label, style: theme.text.body),
        value: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: _Reading(item)),
            if (item.met == true) ...[
              const SizedBox(width: 10),
              AppIcon(
                AppIcons.check,
                size: 17,
                color: context.appColors.green,
                semanticLabel: context.l10n.trustLevel_met,
              ),
            ],
          ],
        ),
        subtitle: item.description.isEmpty
            ? null
            : Text(
                item.description,
                style: theme.text.detail.copyWith(
                  color: theme.colors.secondary,
                ),
              ),
      ),
    );
  }
}

class _Reading extends StatelessWidget {
  const _Reading(this.item, {this.prominent = false});
  final _Requirement item;
  final bool prominent;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final unit = item.isCompliance ? ' · ' : ' / ';
    return Text.rich(
      TextSpan(
        text: item.current,
        style: theme.text.body.copyWith(
          fontFeatures: _digits,
          fontWeight: FontWeight.w600,
          fontSize: prominent ? 23 : 14,
        ),
        children: [
          if (item.target case final target?)
            TextSpan(
              text: '$unit$target',
              style: theme.text.detail.copyWith(
                fontFeatures: _digits,
                color: theme.colors.secondary,
                fontSize: prominent ? 14 : 13,
              ),
            ),
        ],
      ),
    );
  }
}

enum TlBadgeType { success, warning, danger }

class TrustLevelData {
  final String title;
  final String badgeText;
  final TlBadgeType badgeType;
  final String subtitle;
  final List<TlRingData> rings;
  final List<TlBarData> bars;
  final List<TlQuotaData> quotas;
  final List<TlVetoData> vetos;
  final String footerHint;
  final String statusText;
  final bool isStatusMet;
  final bool isEmptyState;
  final int? currentLevel;
  final List<TlFallbackRequirement> fallbackRequirements;

  TrustLevelData({
    required this.title,
    required this.badgeText,
    required this.badgeType,
    required this.subtitle,
    required this.rings,
    required this.bars,
    required this.quotas,
    required this.vetos,
    required this.footerHint,
    required this.statusText,
    required this.isStatusMet,
    this.isEmptyState = false,
    this.currentLevel,
    this.fallbackRequirements = const [],
  });
}

enum TlSection { activity, interaction, compliance }

class TlFallbackRequirement {
  final String label;
  final int? currentValue;
  final int requiredValue;
  final String unit;
  final TlSection section;

  const TlFallbackRequirement({
    required this.label,
    required this.currentValue,
    required this.requiredValue,
    this.unit = '',
    this.section = TlSection.activity,
  });

  bool? get isMet {
    final current = currentValue;
    if (current == null) return null;
    return section == TlSection.compliance
        ? current <= requiredValue
        : current >= requiredValue;
  }
}

class TlRingData {
  final String label;
  final int current;
  final int max;
  final bool isMet;

  TlRingData({
    required this.label,
    required this.current,
    required this.max,
    required this.isMet,
  });
}

class TlBarData {
  final String label;
  final String current;
  final String target;
  final double progress;
  final bool isMet;

  TlBarData({
    required this.label,
    required this.current,
    required this.target,
    required this.progress,
    required this.isMet,
  });
}

class TlQuotaData {
  final String label;
  final String value;
  final bool isMet;
  final int usedSlots;
  final int totalSlots;

  TlQuotaData({
    required this.label,
    required this.value,
    required this.isMet,
    required this.usedSlots,
    required this.totalSlots,
  });
}

class TlVetoData {
  final String label;
  final String desc;
  final String value;
  final bool isMet;

  TlVetoData({
    required this.label,
    required this.desc,
    required this.value,
    required this.isMet,
  });
}
