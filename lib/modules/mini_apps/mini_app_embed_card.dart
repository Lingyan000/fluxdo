import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../constants.dart';
import '../../l10n/s.dart';
import '../../utils/avatar_url.dart';
import '../../utils/url_helper.dart';
import '../../widgets/common/skeleton.dart';
import '../../widgets/common/smart_avatar.dart';
import 'mini_app.dart';
import 'mini_app_card_surface.dart';
import 'mini_app_content_panel.dart';
import 'mini_app_detail_page.dart';
import 'mini_app_icon.dart';
import 'mini_app_providers.dart';
import 'mini_app_url.dart';

/// 贴内微应用紧凑卡片：所有加载/预览/完成/失败状态均保持严格一致的固定槽位高度，
/// 避免异步元数据返回后导致帖子列表高度跳动。点击卡片或按钮直接运行，信息按钮查看完整详情。
class MiniAppEmbedCard extends ConsumerWidget {
  const MiniAppEmbedCard({super.key, required this.url, this.title});
  final String url;
  final String? title;

  static const double _iconSize = 44;
  static const double _avatarSize = 18;
  static const double _headerLineFactor = 1.35;
  static const double _descLineFactor = 1.4;
  static const double _metaLineFactor = 1.35;

  static double _lineHeight(
    TextStyle? style,
    TextScaler scaler,
    double fallbackFontSize,
    double minHeightFactor,
  ) {
    final fontSize = style?.fontSize ?? fallbackFontSize;
    final factor = math.max(style?.height ?? minHeightFactor, minHeightFactor);
    return (scaler.scale(fontSize) * factor).ceilToDouble();
  }

  static StrutStyle _strut(
    TextStyle? style,
    double fallbackFontSize,
    double minHeightFactor,
  ) {
    final fontSize = style?.fontSize ?? fallbackFontSize;
    final factor = math.max(style?.height ?? minHeightFactor, minHeightFactor);
    return StrutStyle(
      fontSize: fontSize,
      height: factor,
      forceStrutHeight: true,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final uri = MiniAppUrl.parse(url, AppConstants.baseUrl);
    final id = uri == null ? null : MiniAppUrl.appId(uri);
    if (uri == null || id == null) return const SizedBox.shrink();

    final data = ref.watch(miniAppDetailsProvider(id));
    final details = data.value;
    final preview = details == null ? lookupMiniAppPreview(ref, id) : null;
    final knownApp = details?.app ?? preview;
    final hasMetadata = knownApp != null;
    final isErrorWithoutDetails = details == null && data.hasError;
    final showSkeleton = !hasMetadata && !data.hasError;

    final l = context.l10n;
    final fallbackTitle = title?.trim().isNotEmpty == true
        ? title!.trim()
        : l.miniApp_contentLabel;
    final app = knownApp ?? MiniApp(id: id, name: fallbackTitle);

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final scaler = MediaQuery.textScalerOf(context);
    final reducedMotion = isReducedMotionEnabled(context);

    final titleStyle = theme.textTheme.titleSmall?.copyWith(
      fontWeight: FontWeight.w600,
    );
    final subtitleStyle = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    final descStyle = theme.textTheme.bodyMedium?.copyWith(
      color: colors.onSurfaceVariant,
    );
    final metaStyle = theme.textTheme.labelSmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    final buttonStyle = theme.textTheme.labelLarge;

    final titleLineH = _lineHeight(titleStyle, scaler, 14, _headerLineFactor);
    final subtitleLineH = _lineHeight(
      subtitleStyle,
      scaler,
      12,
      _headerLineFactor,
    );
    final headerHeight = math.max(_iconSize, titleLineH + 2 + subtitleLineH);

    final descLineH = _lineHeight(descStyle, scaler, 14, _descLineFactor);
    final descHeight = descLineH * 2;

    final metaLineH = _lineHeight(metaStyle, scaler, 11, _metaLineFactor);
    final buttonLineH = _lineHeight(buttonStyle, scaler, 14, _headerLineFactor);
    final footerHeight = math.max(36.0, math.max(buttonLineH + 16, metaLineH));

    final subtitle = hasMetadata
        ? [
            l.miniApp_contentLabel,
            if (app.version.isNotEmpty) l.miniApp_version(app.version),
          ].join(' · ')
        : (data.hasError ? l.miniApp_contentLabel : l.miniApp_metadataLoading);

    final normalizedDesc = app.description.trim().replaceAll(
      RegExp(r'\s+'),
      ' ',
    );
    final descText = isErrorWithoutDetails && !hasMetadata
        ? l.miniApp_metadataFailed
        : normalizedDesc.isEmpty
        ? l.miniApp_contentHint
        : normalizedDesc;

    return MiniAppContentPanel(
      key: ValueKey(uri.toString()),
      details: details,
      launchUri: uri,
      builder: (context, open, resumable) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: SegmentedCardItem(
          index: 0,
          count: 1,
          outerRadius: 24,
          child: MiniAppCardSurface(
            app: app,
            child: InkWell(
              key: ValueKey('mini-app-content-open-$id'),
              onTap: open,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: headerHeight,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          MiniAppIcon(app, size: _iconSize),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  app.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: titleStyle,
                                  strutStyle: _strut(
                                    titleStyle,
                                    14,
                                    _headerLineFactor,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: subtitleStyle,
                                  strutStyle: _strut(
                                    subtitleStyle,
                                    12,
                                    _headerLineFactor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            tooltip: l.miniApp_info,
                            constraints: const BoxConstraints.tightFor(
                              width: 36,
                              height: 36,
                            ),
                            padding: EdgeInsets.zero,
                            style: IconButton.styleFrom(
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: details == null
                                ? null
                                : () => MiniAppDetailPage.showSummary(
                                    context,
                                    details,
                                  ),
                            icon: const Icon(Symbols.info_rounded, size: 20),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      height: descHeight,
                      width: double.infinity,
                      child: showSkeleton
                          ? _DescriptionSkeleton(
                              lineHeight: descLineH,
                              repeat: !reducedMotion,
                            )
                          : Align(
                              alignment: AlignmentDirectional.topStart,
                              child: Text(
                                descText,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: descStyle,
                                strutStyle: _strut(
                                  descStyle,
                                  14,
                                  _descLineFactor,
                                ),
                              ),
                            ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      height: footerHeight,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: showSkeleton
                                ? _MetaSkeleton(
                                    barHeight: (metaLineH * 0.72).clamp(
                                      10.0,
                                      14.0,
                                    ),
                                    repeat: !reducedMotion,
                                  )
                                : hasMetadata
                                ? _CompactMeta(
                                    app: app,
                                    avatarSize: _avatarSize,
                                    style: metaStyle,
                                    strutStyle: _strut(
                                      metaStyle,
                                      11,
                                      _metaLineFactor,
                                    ),
                                  )
                                : const SizedBox.shrink(),
                          ),
                          const SizedBox(width: 12),
                          FilledButton.tonalIcon(
                            style: FilledButton.styleFrom(
                              minimumSize: Size(0, footerHeight),
                              fixedSize: Size.fromHeight(footerHeight),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                              ),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              visualDensity: VisualDensity.standard,
                            ),
                            onPressed: isErrorWithoutDetails
                                ? () =>
                                      ref.invalidate(miniAppDetailsProvider(id))
                                : open,
                            icon: Icon(
                              isErrorWithoutDetails
                                  ? Symbols.refresh_rounded
                                  : Symbols.play_arrow_rounded,
                              size: 18,
                            ),
                            label: Text(
                              isErrorWithoutDetails
                                  ? l.miniApp_retry
                                  : resumable
                                  ? l.miniApp_resumePanel
                                  : l.miniApp_open,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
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

class _DescriptionSkeleton extends StatelessWidget {
  const _DescriptionSkeleton({required this.lineHeight, required this.repeat});
  final double lineHeight;
  final bool repeat;

  @override
  Widget build(BuildContext context) {
    final barHeight = (lineHeight * 0.58).clamp(10.0, 16.0);
    final gap = math.max(4.0, lineHeight - barHeight);
    return Skeleton(
      repeat: repeat,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SkeletonBox(
            width: double.infinity,
            height: barHeight,
            borderRadius: 4,
          ),
          SizedBox(height: gap),
          FractionallySizedBox(
            widthFactor: 0.68,
            child: SkeletonBox(height: barHeight, borderRadius: 4),
          ),
        ],
      ),
    );
  }
}

class _MetaSkeleton extends StatelessWidget {
  const _MetaSkeleton({required this.barHeight, required this.repeat});
  final double barHeight;
  final bool repeat;

  @override
  Widget build(BuildContext context) {
    return Skeleton(
      repeat: repeat,
      child: Row(
        children: [
          const SkeletonCircle(size: MiniAppEmbedCard._avatarSize),
          const SizedBox(width: 6),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: FractionallySizedBox(
                widthFactor: 0.72,
                child: SkeletonBox(height: barHeight, borderRadius: 4),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CompactMeta extends StatelessWidget {
  const _CompactMeta({
    required this.app,
    required this.avatarSize,
    required this.style,
    required this.strutStyle,
  });

  final MiniApp app;
  final double avatarSize;
  final TextStyle? style;
  final StrutStyle strutStyle;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final authorName = app.author.isEmpty ? app.authorUsername : app.author;
    final spans = <InlineSpan>[];

    void addSeparator() {
      if (spans.isNotEmpty) {
        spans.add(const TextSpan(text: ' · '));
      }
    }

    if (authorName.isNotEmpty) {
      spans.add(TextSpan(text: authorName));
    }
    if (app.ratingCount > 0) {
      addSeparator();
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Padding(
            padding: const EdgeInsets.only(right: 2),
            child: Icon(
              Symbols.star_rounded,
              size: 13,
              fill: 1,
              color: context.emphasis.selected,
            ),
          ),
        ),
      );
      spans.add(TextSpan(text: app.rating.toStringAsFixed(1)));
    }
    addSeparator();
    spans.add(TextSpan(text: l.miniApp_usage(app.usageCount)));

    return Row(
      children: [
        if (authorName.isNotEmpty) ...[
          SmartAvatar(
            imageUrl: UrlHelper.resolveUrlWithCdn(
              AvatarUrl.resolve(
                app.authorAvatarTemplate,
                size: (avatarSize * MediaQuery.devicePixelRatioOf(context))
                    .ceil(),
              ),
            ),
            radius: avatarSize / 2,
            fallbackText: authorName,
          ),
          const SizedBox(width: 6),
        ],
        Expanded(
          child: Text.rich(
            TextSpan(children: spans),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
            strutStyle: strutStyle,
          ),
        ),
      ],
    );
  }
}
