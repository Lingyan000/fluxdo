import 'dart:math' as math;

import '../theme/app_colors.dart';

import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:html/dom.dart' as html_dom;
import 'package:html/parser.dart' as html_parser;
import 'package:flux_ui/flux_ui.dart';

import '../models/user.dart';
import '../providers/core_providers.dart';
import '../widgets/common/empty_list_view.dart';
import '../widgets/common/error_view.dart';
import '../widgets/common/trust_level_skeleton.dart';
import '../services/network/discourse_dio.dart';
import '../services/network/webview/webview_adapter_settings_service.dart';
import '../services/log/log_writer.dart';
import '../widgets/browser/browser_document_loader.dart';
import '../l10n/s.dart';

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
          current: nums,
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
          totalSlots: 5, // Default assumption from visual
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
            targetFace?.querySelector('.tl3-veto-value')?.text.trim() ?? '0';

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
    final readingMinutes = summary == null ? null : summary.timeRead ~/ 60;

    switch (level) {
      case 0:
        return [
          TlFallbackRequirement(
            label: '浏览话题',
            currentValue: summary?.topicsEntered,
            requiredValue: 5,
          ),
          TlFallbackRequirement(
            label: '已读帖子',
            currentValue: summary?.postsReadCount,
            requiredValue: 30,
          ),
          TlFallbackRequirement(
            label: '阅读时间',
            currentValue: readingMinutes,
            requiredValue: 10,
            unit: '分钟',
          ),
        ];
      case 1:
        return [
          TlFallbackRequirement(
            label: '访问天数',
            currentValue: summary?.daysVisited,
            requiredValue: 15,
            unit: '天',
          ),
          TlFallbackRequirement(
            label: '送出赞',
            currentValue: summary?.likesGiven,
            requiredValue: 1,
          ),
          TlFallbackRequirement(
            label: '获赞',
            currentValue: summary?.likesReceived,
            requiredValue: 1,
          ),
          TlFallbackRequirement(
            label: '回复',
            currentValue: summary?.postCount,
            requiredValue: 3,
          ),
          TlFallbackRequirement(
            label: '浏览话题',
            currentValue: summary?.topicsEntered,
            requiredValue: 20,
          ),
          TlFallbackRequirement(
            label: '已读帖子',
            currentValue: summary?.postsReadCount,
            requiredValue: 100,
          ),
          TlFallbackRequirement(
            label: '阅读时间',
            currentValue: readingMinutes,
            requiredValue: 60,
            unit: '分钟',
          ),
        ];
      case 2:
      case 3:
      case 4:
        return [
          TlFallbackRequirement(
            label: '访问次数',
            currentValue: summary?.daysVisited,
            requiredValue: 50,
          ),
          TlFallbackRequirement(
            label: '回复',
            currentValue: summary?.postCount,
            requiredValue: 10,
          ),
          TlFallbackRequirement(
            label: '浏览话题',
            currentValue: summary?.topicsEntered,
            requiredValue: 500,
          ),
          TlFallbackRequirement(
            label: '已读帖子',
            currentValue: summary?.postsReadCount,
            requiredValue: 20000,
          ),
          TlFallbackRequirement(
            label: '点赞',
            currentValue: summary?.likesGiven,
            requiredValue: 30,
          ),
          TlFallbackRequirement(
            label: '获赞',
            currentValue: summary?.likesReceived,
            requiredValue: 20,
          ),
          const TlFallbackRequirement(
            label: '被举报帖子',
            currentValue: 0,
            requiredValue: 5,
            isReverse: true,
          ),
          const TlFallbackRequirement(
            label: '发起举报用户',
            currentValue: 0,
            requiredValue: 5,
            isReverse: true,
          ),
          const TlFallbackRequirement(
            label: '被禁言',
            currentValue: 0,
            requiredValue: 0,
            isReverse: true,
          ),
          const TlFallbackRequirement(
            label: '被封禁',
            currentValue: 0,
            requiredValue: 0,
            isReverse: true,
          ),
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

/// 已加载的信任要求，展示区根据窗格宽度独立排版。
class TrustLevelProgressView extends StatelessWidget {
  const TrustLevelProgressView({super.key, required this.data});

  final TrustLevelData data;

  @override
  Widget build(BuildContext context) {
    if (data.isEmptyState) return _buildTrustLevelEmptyState(context);
    return LayoutBuilder(
      builder: (context, constraints) => CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          _buildAppBar(context, constraints.maxWidth),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 24),
                  _buildCard(
                    context,
                    title: context.l10n.trustLevel_activity,
                    child: _buildRings(context),
                  ),
                  const SizedBox(height: 16),
                  _buildCard(
                    context,
                    title: context.l10n.trustLevel_interaction,
                    child: _buildBars(context),
                  ),
                  const SizedBox(height: 16),
                  _buildCard(
                    context,
                    title: context.l10n.trustLevel_compliance,
                    child: _buildCompliance(context),
                  ),
                  const SizedBox(height: 24),
                  _buildFooter(context),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAppBar(BuildContext context, double width) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final accent = switch (data.badgeType) {
      TlBadgeType.success => context.appColors.green,
      TlBadgeType.danger => context.appColors.red,
      TlBadgeType.warning => context.appColors.orange,
    };
    final subtitle = TextStyle(
      fontSize: 14,
      color: colors.secondary,
      fontWeight: FontWeight.w500,
    );
    final title = TextStyle(
      fontSize: 28,
      fontWeight: FontWeight.w600,
      color: colors.onSurface,
      height: 1.2,
    );
    final badge = (theme.textTheme.labelSmall ?? theme.text.detail).copyWith(
      color: accent,
      fontWeight: FontWeight.w600,
    );
    final safe = MediaQuery.paddingOf(context);
    final padding = EdgeInsets.fromLTRB(20 + safe.left, 0, 20 + safe.right, 20);
    const badgePadding = EdgeInsets.symmetric(horizontal: 10, vertical: 4);

    // 在滚动视口外按栏宽和实际字体换行测高，折叠过程中无需重新排版。
    double textHeight(String value, TextStyle style, [double inset = 0]) {
      final painter = TextPainter(
        text: TextSpan(
          text: value,
          style: DefaultTextStyle.of(context).style.merge(style),
        ),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        locale: Localizations.maybeLocaleOf(context),
      )..layout(maxWidth: math.max(1, width - padding.horizontal - inset));
      final height = painter.height;
      painter.dispose();
      return height;
    }

    const toolbarHeight = 64.0;
    final contentHeight =
        textHeight(data.title, title) +
        (data.subtitle.isEmpty ? 0 : textHeight(data.subtitle, subtitle) + 4) +
        (data.badgeText.isEmpty
            ? 0
            : textHeight(data.badgeText, badge, badgePadding.horizontal) +
                  badgePadding.vertical +
                  8);

    return FluxSliverBar.large(
      title: Text(context.l10n.trustLevel_appBarTitle),
      toolbarHeight: toolbarHeight,
      expandedHeight: math.max(
        200,
        toolbarHeight + 8 + contentHeight + padding.vertical,
      ),
      background: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              colors.surface,
              colors.surfaceContainerHighest.withValues(alpha: 0.5),
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Stack(
          children: [
            Positioned(
              right: -20,
              top: -20,
              child: AppIcon(
                AppIcons.verifiedUser,
                size: 200,
                color: context.emphasis.accent.withValues(alpha: 0.05),
              ),
            ),
          ],
        ),
      ),
      expandedContent: Padding(
        padding: padding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.end,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (data.subtitle.isNotEmpty) ...[
              Text(data.subtitle, style: subtitle),
              const SizedBox(height: 4),
            ],
            Semantics(header: true, child: Text(data.title, style: title)),
            if (data.badgeText.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                padding: badgePadding,
                decoration: ShapeDecoration(
                  color: accent.withValues(alpha: 0.1),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: context.shapes.borderRadius(20),
                    side: BorderSide(color: accent.withValues(alpha: 0.2)),
                  ),
                ),
                child: Text(data.badgeText, style: badge),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCard(
    BuildContext context, {
    required String title,
    required Widget child,
  }) {
    final theme = FluxTheme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: ShapeDecoration(
        color: colorScheme.surfaceContainerLow,
        shadows: [
          BoxShadow(
            color: colorScheme.shadow.withValues(alpha: 0.02),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(16),
          side: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.3),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 20),
            child: Text(
              title,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
                letterSpacing: 0.5,
                color: theme.colorScheme.onSurfaceVariant.withValues(
                  alpha: 0.8,
                ),
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }

  Widget _buildRings(BuildContext context) {
    final size = math.max(80.0, MediaQuery.textScalerOf(context).scale(16) * 5);
    return LayoutBuilder(
      builder: (context, constraints) {
        if (data.rings.isEmpty) return const SizedBox.shrink();
        final columns = (constraints.maxWidth / size).floor().clamp(
          1,
          data.rings.length,
        );
        final width = constraints.maxWidth / columns;
        return Wrap(
          alignment: WrapAlignment.center,
          runSpacing: 16,
          children: [
            for (final ring in data.rings)
              SizedBox(
                width: width,
                child: _buildRingItem(context, ring, math.min(width, size)),
              ),
          ],
        );
      },
    );
  }

  Widget _buildRingItem(BuildContext context, TlRingData ring, double size) {
    final theme = FluxTheme.of(context);
    final colorScheme = theme.colorScheme;
    final progress = ring.max > 0
        ? (ring.current / ring.max).clamp(0.0, 1.0)
        : 0.0;
    final color = ring.isMet
        ? context.appColors.green
        : context.appColors.orange;

    return Column(
      children: [
        Stack(
          alignment: Alignment.center,
          children: [
            FluxCircularProgress(
              value: progress,
              size: size,
              strokeWidth: size / 10,
              color: color,
              trackColor: colorScheme.secondaryContainer.withValues(alpha: 0.5),
            ),
            // 限制在圆环内侧，长数字整体缩放，避免分行或压到进度线。
            SizedBox(
              width: size * .66,
              height: size * .5,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${ring.current}',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: colorScheme.onSurface,
                      ),
                    ),
                    Text(
                      '/${ring.max}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.outline,
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          ring.label,
          style: theme.textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.w500,
            color: colorScheme.secondary,
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Widget _buildBars(BuildContext context) {
    return Column(
      children: data.bars.map((bar) => _buildBarItem(context, bar)).toList(),
    );
  }

  Widget _buildBarItem(BuildContext context, TlBarData bar) {
    final theme = FluxTheme.of(context);
    final colorScheme = theme.colorScheme;

    final labelColor = bar.isMet
        ? context.appColors.green
        : context.appColors.orange;

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 8,
            children: [
              Text(
                bar.label,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.secondary,
                  fontWeight: FontWeight.w500,
                ),
              ),
              Text(
                bar.current,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: labelColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRSuperellipse(
            borderRadius: context.shapes.borderRadius(4),
            child: Container(
              height: 8,
              width: double.infinity,
              color: colorScheme.secondaryContainer.withValues(alpha: 0.5),
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: bar.progress,
                child: Container(
                  decoration: ShapeDecoration(
                    gradient: LinearGradient(
                      colors: bar.isMet
                          ? [
                              context.appColors.green,
                              context.appColors.green.shade300,
                            ]
                          : [
                              context.appColors.orange,
                              context.appColors.orange.shade300,
                            ],
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                    ),
                    shadows: [
                      BoxShadow(
                        color: bar.isMet
                            ? context.appColors.green.withValues(alpha: 0.4)
                            : context.appColors.orange.withValues(alpha: 0.4),
                        blurRadius: 6,
                        spreadRadius: 0,
                        offset: const Offset(0, 0),
                      ),
                    ],
                    shape: RoundedSuperellipseBorder(
                      borderRadius: context.shapes.borderRadius(4),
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

  Widget _buildCompliance(BuildContext context) {
    return Column(
      children: [
        Row(
          children: data.quotas
              .map(
                (quota) => Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: _buildQuotaCard(context, quota),
                  ),
                ),
              )
              .toList(),
        ),
        const SizedBox(height: 12),
        Row(
          children: data.vetos
              .map(
                (veto) => Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: _buildVetoCard(context, veto),
                  ),
                ),
              )
              .toList(),
        ),
      ],
    );
  }

  Widget _buildQuotaCard(BuildContext context, TlQuotaData quota) {
    final theme = FluxTheme.of(context);
    final colorScheme = theme.colorScheme;

    // Met: default card style
    // Unmet: red border, red bg tint

    final borderColor = quota.isMet
        ? colorScheme.outlineVariant.withValues(alpha: 0.4)
        : context.appColors.red.withValues(alpha: 0.3);

    final bgColor = quota.isMet
        ? colorScheme.surface
        : (Color.alphaBlend(
            context.appColors.red.withValues(alpha: .08),
            theme.colorScheme.surface,
          ));

    final textColor = quota.isMet
        ? colorScheme.onSurfaceVariant
        : context.appColors.red;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: ShapeDecoration(
        color: bgColor,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(12),
          side: BorderSide(color: borderColor),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                quota.label,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.secondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                ),
              ),
              Text(
                quota.value,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: textColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: List.generate(5, (index) {
              // Used slots are danger style, unused are success style
              final isUsed = index < quota.usedSlots;
              final color = isUsed
                  ? context.appColors.red
                  : context.appColors.green;

              return Expanded(
                child: Container(
                  height: 6,
                  margin: const EdgeInsets.symmetric(horizontal: 2),
                  decoration: ShapeDecoration(
                    color: color.withValues(alpha: isUsed ? 0.9 : 0.2),
                    shadows: isUsed
                        ? [
                            BoxShadow(
                              color: color.withValues(alpha: 0.3),
                              blurRadius: 4,
                            ),
                          ]
                        : null,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: context.shapes.borderRadius(3),
                    ),
                  ),
                ),
              );
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildVetoCard(BuildContext context, TlVetoData veto) {
    final theme = FluxTheme.of(context);
    // If Met -> Green style
    // If Unmet -> Red style

    Color bgColor;
    Color borderColor;
    Color iconBg;
    Color iconColor;

    if (veto.isMet) {
      bgColor = Color.alphaBlend(
        context.appColors.green.withValues(alpha: .08),
        theme.colorScheme.surface,
      );
      borderColor = context.appColors.green.withValues(alpha: 0.2);
      iconBg = context.appColors.green.withValues(alpha: 0.15);
      iconColor = context.appColors.green;
    } else {
      bgColor = Color.alphaBlend(
        context.appColors.red.withValues(alpha: .08),
        theme.colorScheme.surface,
      );
      borderColor = context.appColors.red.withValues(alpha: 0.2);
      iconBg = context.appColors.red.withValues(alpha: 0.15);
      iconColor = context.appColors.red;
    }

    return Container(
      constraints: const BoxConstraints(minHeight: 100),
      padding: const EdgeInsets.all(16),
      decoration: ShapeDecoration(
        color: bgColor,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(12),
          side: BorderSide(color: borderColor),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: ShapeDecoration(
                  color: iconBg,
                  shape: context.shapes.circle(),
                ),
                child: AppIcon(
                  veto.isMet ? AppIcons.check : AppIcons.close,
                  size: 16,
                  color: iconColor,
                ),
              ),
              Text(
                veto.value,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: iconColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            veto.label,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurface,
            ),
          ),
          Text(
            veto.desc,
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: 10,
              color: theme.colorScheme.secondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(BuildContext context) {
    final theme = FluxTheme.of(context);
    final statusColor = data.isStatusMet
        ? context.appColors.green
        : context.appColors.red;

    return Column(
      children: [
        const FluxDivider(height: 32, thickness: 0.5),
        if (data.footerHint.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              data.footerHint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
              textAlign: TextAlign.center,
            ),
          ),
        if (data.statusText.isNotEmpty)
          Container(
            padding: const EdgeInsets.all(16),
            decoration: ShapeDecoration(
              color: statusColor.withValues(alpha: 0.08),
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(12),
                side: BorderSide(color: statusColor.withValues(alpha: 0.2)),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AppIcon(
                  data.isStatusMet
                      ? AppIcons.checkCircle
                      : AppIcons.cancelCircle,
                  color: statusColor,
                  size: 20,
                ),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    data.statusText,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: statusColor,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildTrustLevelEmptyState(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colorScheme = theme.colorScheme;

    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        FluxSliverBar.large(
          title: Text(context.l10n.trustLevel_appBarTitle),
        ),
        SliverFillRemaining(
          hasScrollBody: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 48, 24, 48),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Container(
                  padding: const EdgeInsets.all(24),
                  decoration: ShapeDecoration(
                    color: colorScheme.surfaceContainerLow,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: context.shapes.borderRadius(16),
                      side: BorderSide(
                        color: colorScheme.outlineVariant.withValues(
                          alpha: 0.3,
                        ),
                      ),
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 56,
                        height: 56,
                        decoration: ShapeDecoration(
                          color: colorScheme.primaryContainer.withValues(
                            alpha: 0.45,
                          ),
                          shape: context.shapes.circle(),
                        ),
                        child: AppIcon(
                          AppIcons.star,
                          color: context.emphasis.accent,
                          size: 28,
                        ),
                      ),
                      const SizedBox(height: 20),
                      Text(
                        data.title,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: colorScheme.onSurface,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      if (data.subtitle.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(
                          data.subtitle,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ],
                      if (data.footerHint.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          data.footerHint,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.outline,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ],
                      if (data.fallbackRequirements.isNotEmpty) ...[
                        const SizedBox(height: 24),
                        _buildFallbackRequirementList(context),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFallbackRequirementList(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colorScheme = theme.colorScheme;
    final currentLevel = data.currentLevel;
    final targetLevel = currentLevel == null ? null : currentLevel + 1;
    final title = targetLevel == null ? '可参考要求' : '升至信任级别 $targetLevel 的参考要求';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FluxDivider(color: colorScheme.outlineVariant.withValues(alpha: 0.6)),
        const SizedBox(height: 16),
        Text(
          title,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
            color: colorScheme.onSurface,
          ),
          textAlign: TextAlign.left,
        ),
        const SizedBox(height: 6),
        Text(
          '当前页面未开放 connect 详情，以下进度来自个人统计数据。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colorScheme.outline,
          ),
        ),
        const SizedBox(height: 14),
        Column(
          children: data.fallbackRequirements
              .map((item) => _buildFallbackRequirementItem(context, item))
              .toList(),
        ),
      ],
    );
  }

  Widget _buildFallbackRequirementItem(
    BuildContext context,
    TlFallbackRequirement item,
  ) {
    final theme = FluxTheme.of(context);
    final colorScheme = theme.colorScheme;
    final isMet = item.isMet;
    final progress = item.progress;
    final color = isMet ? context.appColors.green : context.appColors.orange;

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: ShapeDecoration(
          color: colorScheme.surface,
          shape: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(12),
            side: BorderSide(
              color: colorScheme.outlineVariant.withValues(alpha: 0.5),
            ),
          ),
        ),
        child: Column(
          children: [
            Row(
              children: [
                AppIcon(
                  isMet ? AppIcons.checkCircle : AppIcons.radioButtonOff,
                  color: color,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    item.label,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  item.valueText,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            FluxLinearProgress(
              value: progress,
              color: color,
              trackColor: colorScheme.secondaryContainer.withValues(alpha: 0.5),
            ),
          ],
        ),
      ),
    );
  }
}

// Models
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

class TlFallbackRequirement {
  final String label;
  final int? currentValue;
  final int requiredValue;
  final String unit;
  final bool isReverse;

  const TlFallbackRequirement({
    required this.label,
    required this.currentValue,
    required this.requiredValue,
    this.unit = '',
    this.isReverse = false,
  });

  bool get isMet {
    final current = currentValue;
    if (current == null) return false;
    return isReverse ? current <= requiredValue : current >= requiredValue;
  }

  double get progress {
    final current = currentValue;
    if (current == null) return 0;
    if (isReverse) {
      if (requiredValue == 0) return current <= 0 ? 1 : 0;
      return (1 - current / requiredValue).clamp(0.0, 1.0);
    }
    if (requiredValue <= 0) return isMet ? 1 : 0;
    return (current / requiredValue).clamp(0.0, 1.0);
  }

  String get valueText {
    final currentText = currentValue == null ? '-' : '$currentValue';
    final targetText = isReverse ? '≤ $requiredValue' : '$requiredValue';
    final suffix = unit.isEmpty ? '' : ' $unit';
    return '$currentText / $targetText$suffix';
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
