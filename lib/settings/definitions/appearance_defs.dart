import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:flutter/services.dart';
import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../pages/content_display_style_settings_page.dart';
import '../../pages/topic_card_style_settings_page.dart';
import '../../providers/app_icon_provider.dart';
import '../../providers/font_provider.dart';
import '../../providers/preferences_provider.dart';
import '../../providers/theme_provider.dart';
import '../../services/app_background_service.dart';
import '../../services/discourse_cache_manager.dart'
    show BlobImageCache, BlobImageProvider;
import '../../services/data_management/cache_size_service.dart';
import '../../services/emoji_handler.dart';
import '../../services/fonts/font_catalog.dart';
import '../../services/fonts/font_download_service.dart';
import '../../services/fonts/font_sources.dart';
import '../../services/toast_service.dart';
import '../../theme/app_background.dart';
import '../../theme/app_colors.dart' show AppHue;
import '../../theme/app_palettes.dart';
import '../../theme/color_contrast.dart';
import '../../theme/custom_themes.dart';
import '../../theme/festival_calendar.dart';
import '../../theme/theme_registry.dart';
import '../../theme/shape_presets.dart';
import '../../theme/style_decorations.dart';
import '../../theme/theme_preview_cache.dart';
import '../../theme/theme_resolver.dart';
import '../../theme/theme_spec.dart';
import '../../theme/theme_style.dart';
import '../../utils/color_utils.dart';
import '../../utils/dialog_utils.dart';
import '../../widgets/common/app_background_layer.dart';
import '../../widgets/common/theme_scene_background.dart';
import '../../widgets/markdown_editor/image_upload_dialog.dart'
    show AdaptiveFileImage, AdaptiveImageDownsampleMode;
import '../../widgets/settings/settings_group_page.dart';
import '../../widgets/settings/settings_presentation.dart';
import '../../widgets/settings/settings_section_header.dart';
import '../../widgets/settings/settings_tiles.dart';
import '../../widgets/common/emoji_text.dart';
import '../../widgets/festival/festival_motif.dart';
import '../../utils/seed_color_scheme.dart';
import '../settings_model.dart';

part 'appearance_custom_theme_editor.dart';
part 'appearance_style_choice.dart';
part 'appearance_font_section.dart';
part 'appearance_theme_section.dart';
part 'appearance_layout.dart';
part 'appearance_press_surface.dart';
part 'appearance_choice_card.dart';

const _choicePadding = EdgeInsets.symmetric(horizontal: FluxSpacing.medium);

/// 完整外观设置目录，供搜索索引、主页面和详情页面复用。
List<SettingsGroup> buildAppearanceSearchGroups(BuildContext context) {
  final l10n = context.l10n;
  return [
    // ── 主题模式 ───────────────────────────────────────────────────
    SettingsGroup(
      title: l10n.appearance_themeMode,
      icon: AppIcons.themeMode,
      wrapInCard: false,
      items: [
        CustomModel(
          id: 'themePreview',
          title: l10n.appearance_theme,
          builder: (context, ref) => const _ThemeLivePreview(),
        ),
        CustomModel(
          id: 'themeMode',
          title: l10n.appearance_themeMode,
          builder: (context, ref) {
            final themeState = ref.watch(themeProvider);
            final currentMode = themeState.mode;
            final l10n = context.l10n;

            // 卡片预览实时反映主题与纯黑开关（透明不影响卡片预览）
            final preview = ThemeResolver.resolve(
              spec: themeState.themeSpec,
              accentId: themeState.accentFor(themeState.themeSpec),
              mode: currentMode,
              black: themeState.blackEnabled,
              seed: themeState.effectiveSeedColor,
              variant: themeState.schemeVariant,
            );
            final lightScheme = preview.light;
            final darkScheme = preview.dark;

            final modes = [
              (FluxThemeMode.system, l10n.appearance_modeAuto, null),
              (FluxThemeMode.light, l10n.appearance_modeLight, lightScheme),
              (FluxThemeMode.dark, l10n.appearance_modeDark, darkScheme),
            ];

            return _AppearancePreviewRow(
              children: [
                for (final mode in modes)
                  _ThemeModeCard(
                    mode: mode.$1,
                    label: mode.$2,
                    previewScheme: mode.$3,
                    lightScheme: lightScheme,
                    darkScheme: darkScheme,
                    isSelected: mode.$1 == currentMode,
                    onTap: () =>
                        ref.read(themeProvider.notifier).setThemeMode(mode.$1),
                  ),
              ],
            );
          },
        ),
      ],
    ),

    // 画廊和配色页各自展示分组，外层不重复显示「主题」。
    SettingsGroup(
      title: '',
      icon: AppIcons.palette,
      wrapInCard: false,
      items: [
        CustomModel(
          id: 'festivalBanner',
          title: l10n.appearance_festival,
          builder: (context, ref) => const _FestivalBanner(),
        ),
        CustomModel(
          id: 'themeGallery',
          title: l10n.appearance_theme,
          builder: (context, ref) => const _ThemeGallery(),
        ),
        CustomModel(
          id: 'themeOptions',
          title: l10n.appearance_themeAccent,
          builder: (context, ref) => const _ThemeOptionsSection(),
        ),
      ],
    ),

    // ── 节日主题 ───────────────────────────────────────────────────
    SettingsGroup(
      title: l10n.appearance_festival,
      icon: AppIcons.festival,
      items: [
        SwitchModel(
          id: 'festivalEnabled',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.appearance_festivalColors,
          subtitle: l10n.appearance_festivalDesc,
          icon: AppIcons.festival,
          getValue: (ref) => ref.watch(themeProvider).festivalEnabled,
          onChanged: (ref, v) =>
              ref.read(themeProvider.notifier).setFestivalEnabled(v),
        ),
        SwitchModel(
          id: 'festivalGreeting',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.appearance_festivalGreeting,
          subtitle: l10n.appearance_festivalGreetingDesc,
          icon: AppIcons.wave,
          enabledWhen: (ref) => ref.watch(themeProvider).festivalEnabled,
          getValue: (ref) => ref.watch(themeProvider).festivalGreetingEnabled,
          onChanged: (ref, v) =>
              ref.read(themeProvider.notifier).setFestivalGreetingEnabled(v),
        ),
        SwitchModel(
          id: 'festivalDecor',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.appearance_festivalDecor,
          subtitle: l10n.appearance_festivalDecorDesc,
          icon: AppIcons.assistant,
          enabledWhen: (ref) => ref.watch(themeProvider).festivalEnabled,
          getValue: (ref) => ref.watch(themeProvider).festivalDecorEnabled,
          onChanged: (ref, v) =>
              ref.read(themeProvider.notifier).setFestivalDecorEnabled(v),
        ),
        if (kDebugMode)
          ActionModel(
            id: 'festivalDebugPreview',
            title: l10n.appearance_festivalDebugPreview,
            icon: AppIcons.debug,
            getDynamicSubtitle: (ref) {
              final id = ref.watch(themeProvider).debugFestivalId;
              final festival = FestivalCalendar.all
                  .where((f) => f.id == id)
                  .firstOrNull;
              return festival == null
                  ? l10n.appearance_festivalDebugFollowDate
                  : localizedName(
                      festival.name,
                      Localizations.localeOf(context),
                      festival.id,
                    );
            },
            onTap: _showFestivalDebugPicker,
          ),
      ],
    ),

    // ── 圆角风格 ───────────────────────────────────────────────────
    SettingsGroup(
      title: l10n.appearance_shape,
      icon: AppIcons.corner,
      wrapInCard: false,
      items: [
        CustomModel(
          id: 'shapePreset',
          title: l10n.appearance_shape,
          builder: (context, ref) => const _ShapeSelector(),
        ),
      ],
    ),

    // 纯黑开关在外观主页，背景模糊及其说明在背景与效果页。
    SettingsGroup(
      title: l10n.appearance_surfaceStyle,
      icon: AppIcons.contrast,
      items: [
        SwitchModel(
          id: 'black',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.appearance_blackBackground,
          subtitle: l10n.appearance_blackDesc,
          icon: AppIcons.darkMode,
          // 固定配色主题的深色底往往就是主题特色，由主题声明是否支持
          enabledWhen: (ref) =>
              ref.watch(themeProvider).themeSpec.supportsPureBlack,
          getValue: (ref) => ref.watch(themeProvider).blackEnabled,
          onChanged: (ref, v) =>
              ref.read(themeProvider.notifier).setBlackEnabled(v),
        ),
      ],
    ),
    SettingsGroup(
      title: '',
      icon: AppIcons.blur,
      footnote: l10n.appearance_bgBlurDesc,
      items: [
        SwitchModel(
          id: 'backgroundBlurEnabled',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.appearance_bgBlur,
          subtitle: l10n.appearance_bgBlurDesc,
          icon: AppIcons.blur,
          getValue: (ref) => ref.watch(
            preferencesProvider.select((p) => p.backgroundBlurEnabled),
          ),
          onChanged: (ref, value) => ref
              .read(preferencesProvider.notifier)
              .setBackgroundBlurEnabled(value),
        ),
      ],
    ),

    // ── 自定义背景 ──────────────────────────────────────────────────
    SettingsGroup(
      title: '',
      icon: AppIcons.photo,
      footnote: l10n.appearance_transparentDesc,
      wrapInCard: false,
      items: [
        CustomModel(
          id: 'customBackground',
          title: l10n.appearance_customBackground,
          builder: (context, ref) => const BackgroundSection(),
        ),
      ],
    ),

    // ── 应用图标（仅 iOS/Android）────────────────────────────────
    SettingsGroup(
      title: l10n.appearance_appIcon,
      icon: AppIcons.appBadge,
      wrapInCard: false,
      items: [
        PlatformConditionalModel(
          condition: () => !kIsWeb && (Platform.isIOS || Platform.isAndroid),
          inner: CustomModel(
            id: 'appIcon',
            title: l10n.appearance_appIcon,
            builder: (context, ref) {
              final iconState = ref.watch(appIconProvider);
              final theme = FluxTheme.of(context);
              final isDark = theme.brightness == Brightness.dark;
              final l10n = context.l10n;

              final options = [
                (
                  AppIconStyle.classic,
                  l10n.appearance_iconClassic,
                  isDark
                      ? 'assets/images/icon_default_dark_preview.png'
                      : 'assets/images/icon_default_preview.png',
                ),
                (
                  AppIconStyle.modern,
                  l10n.appearance_iconModern,
                  isDark
                      ? 'assets/images/icon_modern_preview.png'
                      : 'assets/images/icon_modern_light_preview.png',
                ),
              ];

              return _AppearancePreviewRow(
                children: [
                  for (final option in options)
                    _AppIconCard(
                      label: option.$2,
                      assetPath: option.$3,
                      isSelected: iconState.currentStyle == option.$1,
                      isChanging: iconState.isChanging,
                      onTap: () async {
                        final success = await ref
                            .read(appIconProvider.notifier)
                            .setIconStyle(option.$1);
                        if (!success) {
                          ToastService.showError(
                            l10n.appearance_switchIconFailed,
                          );
                        }
                      },
                    ),
                ],
              );
            },
          ),
        ),
      ],
    ),

    // ── 字体 ──────────────────────────────────────────────────────
    SettingsGroup(
      title: '',
      icon: AppIcons.textSize,
      wrapInCard: false,
      items: [
        CustomModel(
          id: 'fontBody',
          title: l10n.appearance_fontBody,
          builder: (context, ref) => const _FontSlotSection(FontSlot.body),
        ),
        CustomModel(
          id: 'fontMono',
          title: l10n.appearance_fontMono,
          builder: (context, ref) => const _FontSlotSection(FontSlot.mono),
        ),
        CustomModel(
          id: 'fontSource',
          title: l10n.appearance_fontSource,
          builder: (context, ref) =>
              const FluxListGroup(children: [_FontSourceTile()]),
        ),
      ],
    ),

    // ── 表情风格 ──────────────────────────────────────────────────
    SettingsGroup(
      title: l10n.appearance_emojiStyle,
      icon: AppIcons.smile,
      footnote: l10n.appearance_emojiStyleDesc,
      wrapInCard: false,
      items: [
        CustomModel(
          id: 'emojiStyle',
          title: l10n.appearance_emojiStyle,
          subtitle: l10n.appearance_emojiStyleDesc,
          builder: (context, ref) => const _EmojiStyleSection(),
        ),
      ],
    ),

    // ── 屏幕帧率（仅 Android）──────────────────────────────────────
    SettingsGroup(
      title: l10n.appearance_displayMode,
      icon: AppIcons.display,
      items: [
        PlatformConditionalModel(
          condition: () => !kIsWeb && Platform.isAndroid,
          inner: ActionModel(
            id: 'displayMode',
            title: l10n.appearance_displayMode,
            icon: AppIcons.pulse,
            getDynamicSubtitle: (ref) {
              final rate = ref
                  .watch(preferencesProvider)
                  .displayModeRefreshRate;
              return rate == 0
                  ? context.l10n.appearance_displayModeAuto
                  : '${rate}Hz';
            },
            onTap: (context, ref) => _showDisplayModeSheet(context, ref),
          ),
        ),
      ],
    ),

    // ── 卡片样式(容器分组:话题卡/未来其他卡片样式入口)──────────
    SettingsGroup(
      title: l10n.appearance_cardStyleGroup,
      icon: AppIcons.cards,
      items: [
        ActionModel(
          id: 'topicCardStyle',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.topicCardStyle_title,
          subtitle: l10n.topicCardStyle_desc,
          icon: AppIcons.cards,
          onTap: (context, ref) => Navigator.push(
            context,
            InteractionPageRoute(
              builder: (_) => const TopicCardStyleSettingsPage(),
            ),
          ),
        ),
        ActionModel(
          id: 'contentDisplayStyle',
          descriptionMode: SettingsDescriptionMode.searchOnly,
          title: l10n.contentDisplayStyle_title,
          subtitle: l10n.contentDisplayStyle_desc,
          icon: AppIcons.article,
          onTap: (context, ref) => Navigator.push(
            context,
            InteractionPageRoute(
              builder: (_) => const ContentDisplayStyleSettingsPage(),
            ),
          ),
        ),
      ],
    ),

    // ── 转场与手势 ──────────────────────────────────────────────────
    SettingsGroup(
      title: l10n.appearance_motion,
      icon: AppIcons.swipe,
      trailing: !kIsWeb && (Platform.isIOS || Platform.isAndroid)
          ? SettingsHelpAction(
              title: l10n.preferences_fullscreenSwipeBack,
              description: l10n.preferences_fullscreenSwipeBackDesc,
            )
          : null,
      items: [
        ChoiceModel<PageTransitionStyle>(
          id: 'pageTransition',
          descriptionMode: SettingsDescriptionMode.helpOnly,
          title: l10n.appearance_pageTransition,
          subtitle: l10n.appearance_pageTransitionDesc,
          icon: AppIcons.motion,
          options: {
            for (final option in PageTransitionStyle.values)
              option: _pageTransitionLabel(l10n, option),
          },
          optionHelp: {
            for (final option in PageTransitionStyle.values)
              option: _pageTransitionDesc(l10n, option),
          },
          getValue: (ref) => ref.watch(
            preferencesProvider.select((p) => p.pageTransitionStyle),
          ),
          onChanged: (ref, value) => ref
              .read(preferencesProvider.notifier)
              .setPageTransitionStyle(value),
        ),
        PlatformConditionalModel(
          condition: () => !kIsWeb && Platform.isAndroid,
          inner: ChoiceModel<PredictiveBackMode>(
            id: 'predictiveBackMode',
            descriptionMode: SettingsDescriptionMode.helpOnly,
            title: l10n.appearance_predictiveBack,
            subtitle: l10n.appearance_predictiveBackDesc,
            icon: AppIcons.back,
            options: {
              for (final option in PredictiveBackMode.values)
                option: _predictiveBackModeLabel(l10n, option),
            },
            optionHelp: {
              for (final option in PredictiveBackMode.values)
                option: _predictiveBackModeDesc(l10n, option),
            },
            getValue: (ref) => ref.watch(
              preferencesProvider.select((p) => p.predictiveBackMode),
            ),
            onChanged: (ref, value) => ref
                .read(preferencesProvider.notifier)
                .setPredictiveBackMode(value),
          ),
        ),
        PlatformConditionalModel(
          condition: () => !kIsWeb && (Platform.isIOS || Platform.isAndroid),
          inner: SwitchModel(
            id: 'fullscreenSwipeBack',
            descriptionMode: SettingsDescriptionMode.searchOnly,
            title: l10n.preferences_fullscreenSwipeBack,
            subtitle: l10n.preferences_fullscreenSwipeBackDesc,
            icon: AppIcons.swipe,
            getValue: (ref) =>
                ref.watch(preferencesProvider).fullscreenSwipeBack,
            onChanged: (ref, v) => ref
                .read(preferencesProvider.notifier)
                .setFullscreenSwipeBack(v),
          ),
        ),
      ],
    ),
  ];
}

// ── 语言选择器辅助函数 ───────────────────────────────────────────

String _pageTransitionLabel(AppLocalizations l10n, PageTransitionStyle style) =>
    switch (style) {
      PageTransitionStyle.slideParallax =>
        l10n.appearance_pageTransitionSlideParallax,
      PageTransitionStyle.depthCard => l10n.appearance_pageTransitionDepthCard,
      PageTransitionStyle.coverSlide =>
        l10n.appearance_pageTransitionCoverSlide,
      PageTransitionStyle.zoomFade => l10n.appearance_pageTransitionZoomFade,
      PageTransitionStyle.none => l10n.appearance_pageTransitionNone,
    };

String _pageTransitionDesc(
  AppLocalizations l10n,
  PageTransitionStyle style,
) => switch (style) {
  PageTransitionStyle.slideParallax =>
    l10n.appearance_pageTransitionSlideParallaxDesc,
  PageTransitionStyle.depthCard => l10n.appearance_pageTransitionDepthCardDesc,
  PageTransitionStyle.coverSlide =>
    l10n.appearance_pageTransitionCoverSlideDesc,
  PageTransitionStyle.zoomFade => l10n.appearance_pageTransitionZoomFadeDesc,
  PageTransitionStyle.none => l10n.appearance_pageTransitionNoneDesc,
};

String _predictiveBackModeLabel(
  AppLocalizations l10n,
  PredictiveBackMode mode,
) => switch (mode) {
  PredictiveBackMode.nativeCard => l10n.appearance_predictiveBackNativeCard,
  PredictiveBackMode.followTransition =>
    l10n.appearance_predictiveBackFollowTransition,
  PredictiveBackMode.off => l10n.appearance_predictiveBackOff,
};

String _predictiveBackModeDesc(
  AppLocalizations l10n,
  PredictiveBackMode mode,
) => switch (mode) {
  PredictiveBackMode.nativeCard => l10n.appearance_predictiveBackNativeCardDesc,
  PredictiveBackMode.followTransition =>
    l10n.appearance_predictiveBackFollowTransitionDesc,
  PredictiveBackMode.off => l10n.appearance_predictiveBackOffDesc,
};

// ── 表情风格 ─────────────────────────────────────────────────────

/// 表情风格单选:每项右侧用该风格画几个示例表情,选之前就能看到画风。
class _EmojiStyleSection extends ConsumerWidget {
  const _EmojiStyleSection();

  /// 预览用的示例表情(官方回应默认组里的几个,各表情集都有图)
  static const _samples = ['heart', '+1', 'laughing'];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final current = ref.watch(preferencesProvider.select((p) => p.emojiStyle));
    final options = <(String, String, String)>[
      // (偏好值, 名称, 预览用的表情集)
      (
        EmojiHandler.followSite,
        l10n.appearance_emojiStyleFollowSite,
        EmojiHandler.siteSet,
      ),
      for (final set in EmojiHandler.selectableSets)
        (set, _emojiSetLabel(l10n, set), set),
    ];

    return RadioGroup<String>(
      groupValue: current,
      onChanged: (value) {
        if (value == null) return;
        ref.read(preferencesProvider.notifier).setEmojiStyle(value);
      },
      child: FluxListGroup(
        children: [
          for (final (value, label, set) in options)
            FluxRadioRow<String>.choice(
              contentPadding: _choicePadding,
              value: value,
              title: Row(
                children: [
                  Expanded(child: Text(label)),
                  for (final name in _samples)
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Image(
                        image: BlobImageProvider(
                          EmojiHandler.urlForSet(name, set),
                          bucket: BlobImageCache.emojiBucket,
                        ),
                        width: 22,
                        height: 22,
                        errorBuilder: (_, _, _) =>
                            const SizedBox(width: 22, height: 22),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

String _emojiSetLabel(AppLocalizations l10n, String set) => switch (set) {
  'noto' => 'Noto Emoji',
  'twemoji' => 'Twemoji',
  'fluentui' => 'Fluent Emoji',
  'openmoji' => 'OpenMoji',
  'unicode' => l10n.appearance_emojiStyleStandard,
  _ => set,
};

// ── 屏幕帧率选择器（仅 Android）────────────────────────────────

Future<void> _showDisplayModeSheet(BuildContext context, WidgetRef ref) async {
  await showAppBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => const _DisplayModeSheetBody(),
  );
}

class _DisplayModeSheetBody extends ConsumerStatefulWidget {
  const _DisplayModeSheetBody();

  @override
  ConsumerState<_DisplayModeSheetBody> createState() =>
      _DisplayModeSheetBodyState();
}

class _DisplayModeSheetBodyState extends ConsumerState<_DisplayModeSheetBody> {
  late Future<_DisplayModeData> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<_DisplayModeData> _load() async {
    final modes = await FlutterDisplayMode.supported;
    final active = await FlutterDisplayMode.active;
    return _DisplayModeData(modes: modes, active: active);
  }

  Future<void> _apply(
    int rate,
    List<DisplayMode> modes,
    DisplayMode active,
  ) async {
    await ref
        .read(preferencesProvider.notifier)
        .setDisplayModeRefreshRate(rate);
    try {
      if (rate == 0) {
        await FlutterDisplayMode.setPreferredMode(DisplayMode.auto);
      } else {
        final matches = modes
            .where((m) => m.refreshRate.round() == rate)
            .toList();
        if (matches.isNotEmpty) {
          final picked = matches.firstWhere(
            (m) => m.width == active.width && m.height == active.height,
            orElse: () => matches.first,
          );
          await FlutterDisplayMode.setPreferredMode(picked);
        }
      }
    } catch (e) {
      debugPrint('[DisplayMode] 切换刷新率失败: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = FluxTheme.of(context);

    return SafeArea(
      child: FutureBuilder<_DisplayModeData>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const SizedBox(
              height: 200,
              child: Center(child: FluxSpinner()),
            );
          }
          if (snapshot.hasError || snapshot.data == null) {
            return Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                snapshot.error?.toString() ?? 'unknown error',
                style: theme.textTheme.bodyMedium,
              ),
            );
          }

          final data = snapshot.data!;
          final currentRate = ref
              .watch(preferencesProvider)
              .displayModeRefreshRate;

          // “自动”单独展示，固定帧率只保留正数并按降序排列。
          final uniqueRates = <int>{};
          for (final m in data.modes) {
            final rate = m.refreshRate.round();
            if (rate > 0) uniqueRates.add(rate);
          }
          final sortedRates = uniqueRates.toList()
            ..sort((a, b) => b.compareTo(a));

          final activeRate = data.active.refreshRate.round();

          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                child: Text(
                  l10n.appearance_displayMode,
                  style: theme.textTheme.titleMedium,
                ),
              ),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.5,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: RadioGroup<int>(
                    groupValue: currentRate,
                    onChanged: (value) async {
                      if (value == null) return;
                      await _apply(value, data.modes, data.active);
                    },
                    child: FluxListGroup(
                      children: [
                        FluxRadioRow<int>.choice(
                          contentPadding: _choicePadding,
                          value: 0,
                          title: Text(l10n.appearance_displayModeAuto),
                        ),
                        for (final rate in sortedRates)
                          FluxRadioRow<int>.choice(
                            contentPadding: _choicePadding,
                            value: rate,
                            title: Text(
                              rate == activeRate
                                  ? '${rate}Hz  ·  [${l10n.appearance_languageSystem}]'
                                  : '${rate}Hz',
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                child: SettingsSectionNote(
                  l10n.appearance_displayModeRestartHint,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _DisplayModeData {
  final List<DisplayMode> modes;
  final DisplayMode active;

  _DisplayModeData({required this.modes, required this.active});
}

// ── 应用图标选择卡片 ─────────────────────────────────────────────

/// 图标设计稿背景：细网格 + 中心十字线 + keyline 参考形状（圆 / 圆角方），
/// 模拟 icon 设计工具的规格线稿。
class _IconKeylinePainter extends CustomPainter {
  final Color backgroundColor;
  final Color gridColor;
  final Color accentColor;

  _IconKeylinePainter({
    required this.backgroundColor,
    required this.gridColor,
    required this.accentColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();

    // 底色
    paint.color = backgroundColor;
    canvas.drawRect(Offset.zero & size, paint);

    final center = Offset(size.width / 2, size.height / 2);

    // ── 细网格 ──
    paint
      ..color = gridColor.withValues(alpha: 0.08)
      ..strokeWidth = 0.5
      ..style = PaintingStyle.stroke;
    const step = 8.0;
    // 以中心为基准向两侧铺开，保证十字线落在网格上
    for (double x = center.dx % step; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (double y = center.dy % step; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }

    // ── 中心十字线 ──
    paint.color = accentColor.withValues(alpha: 0.25);
    canvas.drawLine(
      Offset(center.dx, 0),
      Offset(center.dx, size.height),
      paint,
    );
    canvas.drawLine(Offset(0, center.dy), Offset(size.width, center.dy), paint);

    // ── keyline 参考形状（略大于图标，露出图标四周）──
    paint
      ..color = accentColor.withValues(alpha: 0.35)
      ..strokeWidth = 1;
    // 外接圆
    canvas.drawCircle(center, 27, paint);
    // 圆角方形
    canvas.drawRSuperellipse(
      RSuperellipse.fromRectAndRadius(
        Rect.fromCenter(center: center, width: 54, height: 54),
        UiShapes.current.radius(12),
      ),
      paint,
    );

    // ── 四角对角短线（斜向 keyline 的示意）──
    paint.color = accentColor.withValues(alpha: 0.2);
    const d = 19.0; // 45° 方向上的偏移
    const len = 6.0;
    for (final (sx, sy) in [(-1, -1), (1, -1), (-1, 1), (1, 1)]) {
      final from = center + Offset(sx * d, sy * d);
      final to = center + Offset(sx * (d + len), sy * (d + len));
      canvas.drawLine(from, to, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _IconKeylinePainter oldDelegate) {
    return oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.gridColor != gridColor ||
        oldDelegate.accentColor != accentColor;
  }
}

/// 复用统一选择卡，保留网格线稿和完整的启动器图标预览。
class _AppIconCard extends StatelessWidget {
  final String label;
  final String assetPath;
  final bool isSelected;
  final bool isChanging;
  final FutureOr<void> Function() onTap;

  const _AppIconCard({
    required this.label,
    required this.assetPath,
    required this.isSelected,
    required this.isChanging,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = FluxTheme.of(context).colorScheme;

    return _AppearanceChoiceCard(
      label: label,
      selected: isSelected,
      onTap: isChanging ? null : onTap,
      preview: ClipRSuperellipse(
        borderRadius: context.shapes.borderRadius(10),
        child: SizedBox(
          height: 80,
          child: Stack(
            fit: StackFit.expand,
            children: [
              CustomPaint(
                painter: _IconKeylinePainter(
                  backgroundColor: cs.surfaceContainerHighest.withValues(
                    alpha: 0.35,
                  ),
                  gridColor: cs.outline,
                  accentColor: isSelected ? cs.primary : cs.outline,
                ),
              ),
              Center(
                // 启动器图标外沿不跟随应用圆角；选中前后保持同样的尺寸。
                child: ClipOval(
                  child: Image.asset(
                    assetPath,
                    width: 52,
                    height: 52,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
              if (isChanging && isSelected)
                Container(
                  color: FluxSwatches.black26,
                  child: const Center(
                    child: FluxSpinner(size: 24, color: FluxSwatches.white),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
// 主题模式卡片（浅色/深色/跟随系统）
// ══════════════════════════════════════════════════════════════════

class _ThemeModeCard extends StatelessWidget {
  final FluxThemeMode mode;
  final String label;

  /// 该模式对应的配色方案，system 模式为 null（需同时展示 light + dark）
  final FluxPalette? previewScheme;
  final FluxPalette lightScheme;
  final FluxPalette darkScheme;
  final bool isSelected;
  final VoidCallback onTap;

  const _ThemeModeCard({
    required this.mode,
    required this.label,
    required this.previewScheme,
    required this.lightScheme,
    required this.darkScheme,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => _AppearanceChoiceCard(
    label: label,
    preview: _buildPreview(),
    selected: isSelected,
    onTap: onTap,
  );

  /// 绘制迷你屏幕预览
  Widget _buildPreview() {
    if (mode == FluxThemeMode.system) {
      // 跟随系统：同一个屏幕，左半亮色右半暗色
      return ClipRSuperellipse(
        borderRadius: UiShapes.current.borderRadius(10),
        child: SizedBox(
          height: 56,
          child: CustomPaint(
            painter: _SplitThemePreviewPainter(
              lightScheme: lightScheme,
              darkScheme: darkScheme,
            ),
            size: Size.infinite,
          ),
        ),
      );
    }

    return ClipRSuperellipse(
      borderRadius: UiShapes.current.borderRadius(10),
      child: SizedBox(height: 56, child: _buildMiniScreen(previewScheme!)),
    );
  }

  /// 单个迷你屏幕：模拟 app bar + 内容行
  Widget _buildMiniScreen(FluxPalette scheme) {
    return Container(
      color: scheme.surface,
      padding: const EdgeInsets.all(4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 模拟 app bar
          Container(
            height: 10,
            decoration: ShapeDecoration(
              color: scheme.surfaceContainerHighest,
              shape: RoundedSuperellipseBorder(
                borderRadius: UiShapes.current.borderRadius(3),
              ),
            ),
            child: Row(
              children: [
                const SizedBox(width: 3),
                Container(
                  width: 16,
                  height: 5,
                  decoration: ShapeDecoration(
                    color: scheme.onSurface.withValues(alpha: 0.6),
                    shape: RoundedSuperellipseBorder(
                      borderRadius: UiShapes.current.borderRadius(2),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 3),
          // 模拟内容行
          _buildContentLine(scheme, 0.7),
          const SizedBox(height: 2),
          _buildContentLine(scheme, 0.5),
          const Spacer(),
          // 模拟按钮
          Align(
            alignment: Alignment.centerRight,
            child: Container(
              width: 14,
              height: 6,
              decoration: ShapeDecoration(
                color: scheme.primary,
                shape: RoundedSuperellipseBorder(
                  borderRadius: UiShapes.current.borderRadius(3),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static Widget _buildContentLine(FluxPalette scheme, double widthFactor) {
    return FractionallySizedBox(
      widthFactor: widthFactor,
      child: Container(
        height: 4,
        decoration: ShapeDecoration(
          color: scheme.onSurface.withValues(alpha: 0.15),
          shape: RoundedSuperellipseBorder(
            borderRadius: UiShapes.current.borderRadius(2),
          ),
        ),
      ),
    );
  }
}

/// 跟随系统预览：同一个屏幕背景，左半亮色右半暗色，
/// UI 元素在分界线处自然切换颜色。
class _SplitThemePreviewPainter extends CustomPainter {
  final FluxPalette lightScheme;
  final FluxPalette darkScheme;

  _SplitThemePreviewPainter({
    required this.lightScheme,
    required this.darkScheme,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final midX = size.width / 2;
    final paint = Paint();

    // ── 背景：左亮右暗 ──
    paint.color = lightScheme.surface;
    canvas.drawRect(Rect.fromLTRB(0, 0, midX, size.height), paint);
    paint.color = darkScheme.surface;
    canvas.drawRect(Rect.fromLTRB(midX, 0, size.width, size.height), paint);

    final pad = 4.0;

    // ── app bar 背景条 ──
    _drawSplitRRect(
      canvas,
      size,
      rect: Rect.fromLTWH(pad, pad, size.width - pad * 2, 10),
      radius: 3,
      lightColor: lightScheme.surfaceContainerHighest,
      darkColor: darkScheme.surfaceContainerHighest,
    );

    // ── app bar 标题 ──
    _drawSplitRRect(
      canvas,
      size,
      rect: Rect.fromLTWH(pad + 3, pad + 2.5, 16, 5),
      radius: 2,
      lightColor: lightScheme.onSurface.withValues(alpha: 0.6),
      darkColor: darkScheme.onSurface.withValues(alpha: 0.6),
    );

    // ── 内容行 1 ──
    final y1 = pad + 13.0;
    _drawSplitRRect(
      canvas,
      size,
      rect: Rect.fromLTWH(pad, y1, (size.width - pad * 2) * 0.7, 4),
      radius: 2,
      lightColor: lightScheme.onSurface.withValues(alpha: 0.15),
      darkColor: darkScheme.onSurface.withValues(alpha: 0.15),
    );

    // ── 内容行 2 ──
    final y2 = y1 + 6;
    _drawSplitRRect(
      canvas,
      size,
      rect: Rect.fromLTWH(pad, y2, (size.width - pad * 2) * 0.5, 4),
      radius: 2,
      lightColor: lightScheme.onSurface.withValues(alpha: 0.15),
      darkColor: darkScheme.onSurface.withValues(alpha: 0.15),
    );

    // ── 按钮 ──
    final btnW = 14.0;
    final btnH = 6.0;
    final btnY = size.height - pad - btnH;
    _drawSplitRRect(
      canvas,
      size,
      rect: Rect.fromLTWH(size.width - pad - btnW, btnY, btnW, btnH),
      radius: 3,
      lightColor: lightScheme.primary,
      darkColor: darkScheme.primary,
    );

    // ── 中线分隔（半透明细线，暗示分界）──
    paint
      ..color = lightScheme.outline.withValues(alpha: 0.1)
      ..strokeWidth = 0.5;
    canvas.drawLine(Offset(midX, 0), Offset(midX, size.height), paint);
  }

  /// 绘制一个跨越亮暗分界的圆角矩形，
  /// 左半用 lightColor，右半用 darkColor。
  void _drawSplitRRect(
    Canvas canvas,
    Size size, {
    required Rect rect,
    required double radius,
    required Color lightColor,
    required Color darkColor,
  }) {
    final midX = size.width / 2;
    final rrect = RSuperellipse.fromRectAndRadius(
      rect,
      Radius.circular(radius),
    );
    final paint = Paint();

    // 左半（亮色）
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(0, 0, midX, size.height));
    paint.color = lightColor;
    canvas.drawRSuperellipse(rrect, paint);
    canvas.restore();

    // 右半（暗色）
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(midX, 0, size.width, size.height));
    paint.color = darkColor;
    canvas.drawRSuperellipse(rrect, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SplitThemePreviewPainter oldDelegate) {
    return oldDelegate.lightScheme != lightScheme ||
        oldDelegate.darkScheme != darkScheme;
  }
}

// ══════════════════════════════════════════════════════════════════
// 自定义背景：透明开关 + 背景图/遮罩/模糊控制
// ══════════════════════════════════════════════════════════════════

/// 透明模式是独立功能：开启时若没有背景图先拉起选图，
/// 用户取消则保持关闭；开启后展开背景控制项。
@visibleForTesting
class BackgroundSection extends ConsumerStatefulWidget {
  const BackgroundSection({
    super.key,
    this.fileExistsChecker,
    this.importFromGallery,
  });

  /// 测试用：覆盖异步文件存在性检查（默认 `File(path).exists()`）。
  @visibleForTesting
  final Future<bool> Function(String path)? fileExistsChecker;

  /// 测试用：覆盖相册导入回调（默认 `AppBackgroundService.importFromGallery`）。
  @visibleForTesting
  final Future<String?> Function()? importFromGallery;

  @override
  ConsumerState<BackgroundSection> createState() => _BackgroundSectionState();
}

class _BackgroundSectionState extends ConsumerState<BackgroundSection> {
  bool _changing = false;

  Future<void> _onTransparentChanged(bool value) async {
    if (_changing) return;
    setState(() => _changing = true);
    try {
      final notifier = ref.read(themeProvider.notifier);
      if (!value) {
        await notifier.setTransparentEnabled(false);
        return;
      }
      final background = ref.read(themeProvider).background;
      if (background.hasImage) {
        final exists = await (widget.fileExistsChecker != null
            ? widget.fileExistsChecker!(background.imagePath!)
            : File(background.imagePath!).exists());
        if (!mounted) return;
        if (exists) {
          await notifier.setTransparentEnabled(true);
          return;
        }
      }
      final path = await (widget.importFromGallery != null
          ? widget.importFromGallery!()
          : AppBackgroundService.importFromGallery());
      if (path == null || !mounted) return;
      await notifier.setBackgroundImage(path);
      if (!mounted) return;
      await notifier.setTransparentEnabled(true);
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = FluxTheme.of(context).colorScheme;
    final l10n = context.l10n;
    final transparent = ref.watch(themeProvider).transparentEnabled;

    // 用 Material 而不是 Container：InkWell 的 hover/水波画在最近的
    // Material 祖先上，Container 会让它漏到外层，在圆角外溢出
    return FluxSurface(
      color: cs.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(16),
      ),
      child: Column(
        children: [
          SettingsSwitchTile(
            title: l10n.appearance_styleTransparent,
            value: transparent,
            onChanged: _changing
                ? null
                : (v) {
                    HapticFeedback.selectionClick();
                    _onTransparentChanged(v);
                  },
          ),
          if (transparent)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: _BackgroundControls(),
            ),
        ],
      ),
    );
  }
}

/// 透明模式的背景控制：换图、遮罩透明度（明暗分开记忆）、壁纸模糊。
class _BackgroundControls extends ConsumerWidget {
  const _BackgroundControls();

  Future<void> _changeImage(BuildContext context, WidgetRef ref) async {
    final path = await AppBackgroundService.importFromGallery();
    if (path == null || !context.mounted) return;
    final old = ref.read(themeProvider).background.imagePath;
    await ref.read(themeProvider.notifier).setBackgroundImage(path);
    // 旧文件异步清理，失败也无碍
    unawaited(AppBackgroundService.delete(old));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = FluxTheme.of(context);
    final l10n = context.l10n;
    final background = ref.watch(themeProvider).background;
    final brightness = theme.brightness;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ── 背景图：缩略图 + 更换按钮；文件丢失时给重选入口 ──
        BackgroundImagePreviewRow(
          imagePath: background.imagePath,
          onChangeImage: () => _changeImage(context, ref),
        ),
        const SizedBox(height: 8),
        // ── 遮罩透明度（按当前亮度调节，明暗分开记忆）──
        _SliderRow(
          icon: AppIcons.droplet,
          label:
              '${l10n.appearance_bgScrim} · ${brightness == Brightness.dark ? l10n.appearance_modeDark : l10n.appearance_modeLight}',
          value: background.scrimFor(brightness),
          max: 1,
          onChanged: (v) => ref
              .read(themeProvider.notifier)
              .setBackgroundScrim(v, brightness),
        ),
        // ── 壁纸模糊 ──
        _SliderRow(
          icon: AppIcons.blur,
          label: l10n.appearance_wallpaperBlur,
          value: background.blurSigma,
          max: AppBackground.maxBlurSigma,
          onChanged: (v) =>
              ref.read(themeProvider.notifier).setBackgroundBlur(v),
        ),
      ],
    );
  }
}

/// 背景图预览行：异步检查本地文件是否存在（带请求代次防快速切换竞态），
/// 避免在 build() 期间执行同步磁盘 I/O，并对缩略图按展示尺寸下采样解码。
@visibleForTesting
class BackgroundImagePreviewRow extends StatefulWidget {
  const BackgroundImagePreviewRow({
    super.key,
    required this.imagePath,
    required this.onChangeImage,
    this.fileExistsChecker,
  });

  final String? imagePath;
  final VoidCallback onChangeImage;

  /// 测试用：覆盖异步文件存在性检查（默认 `File(path).exists()`），
  /// 用于验证无同步 I/O 与快速切换路径时的请求代次隔离。
  @visibleForTesting
  final Future<bool> Function(String path)? fileExistsChecker;

  @override
  State<BackgroundImagePreviewRow> createState() =>
      _BackgroundImagePreviewRowState();
}

class _BackgroundImagePreviewRowState extends State<BackgroundImagePreviewRow> {
  static const double _previewLogicalSize = 56;

  int _checkEpoch = 0;
  String? _checkedPath;
  bool? _imageExists;
  String? _confirmedExistingPath;

  @override
  void initState() {
    super.initState();
    _scheduleExistsCheck(widget.imagePath);
  }

  @override
  void didUpdateWidget(BackgroundImagePreviewRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imagePath != widget.imagePath ||
        oldWidget.fileExistsChecker != widget.fileExistsChecker) {
      _scheduleExistsCheck(widget.imagePath);
    }
  }

  void _scheduleExistsCheck(String? path) {
    final epoch = ++_checkEpoch;
    _checkedPath = path;
    if (path == null || path.isEmpty) {
      _imageExists = false;
      _confirmedExistingPath = null;
      return;
    }
    // 切换新路径核验期间保留上一张已确认存在的缩略图，避免切图瞬间闪烁空白占位。
    _imageExists = null;
    final checker = widget.fileExistsChecker;
    final future = checker != null ? checker(path) : File(path).exists();
    unawaited(
      future.then(
        (exists) {
          if (!mounted || epoch != _checkEpoch || _checkedPath != path) {
            return;
          }
          final nextConfirmed = exists ? path : null;
          if (_imageExists == exists &&
              _confirmedExistingPath == nextConfirmed) {
            return;
          }
          setState(() {
            _imageExists = exists;
            _confirmedExistingPath = nextConfirmed;
          });
        },
        onError: (_) {
          if (!mounted || epoch != _checkEpoch || _checkedPath != path) {
            return;
          }
          if (_imageExists == false && _confirmedExistingPath == null) return;
          setState(() {
            _imageExists = false;
            _confirmedExistingPath = null;
          });
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final cs = theme.colorScheme;
    final l10n = context.l10n;
    final isMissing = _imageExists == false;
    final displayPath = isMissing ? null : _confirmedExistingPath;
    final imageFile = (displayPath != null && displayPath.isNotEmpty)
        ? File(displayPath)
        : null;
    final targetExtent =
        (_previewLogicalSize * MediaQuery.devicePixelRatioOf(context))
            .round()
            .clamp(56, 512);

    return Row(
      children: [
        ClipRSuperellipse(
          borderRadius: context.shapes.borderRadius(10),
          child: SizedBox(
            width: _previewLogicalSize,
            height: _previewLogicalSize,
            child: imageFile != null
                ? Image(
                    image: AdaptiveFileImage(
                      imageFile,
                      targetWidth: targetExtent,
                      targetHeight: targetExtent,
                      mode: AdaptiveImageDownsampleMode.cover,
                    ),
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) => ColoredBox(
                      color: cs.surfaceContainerHighest,
                      child: AppIcon(
                        AppIcons.imageBroken,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  )
                : ColoredBox(
                    color: cs.surfaceContainerHighest,
                    child: isMissing
                        ? AppIcon(
                            AppIcons.imageBroken,
                            color: cs.onSurfaceVariant,
                          )
                        : null,
                  ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            isMissing ? l10n.appearance_bgMissing : l10n.appearance_bgImage,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: isMissing ? cs.error : cs.onSurface,
            ),
          ),
        ),
        FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: widget.onChangeImage,
          child: Text(l10n.appearance_bgChange),
        ),
      ],
    );
  }
}

class _SliderRow extends StatelessWidget {
  final AppIconSpec icon;
  final String label;
  final double value;
  final double max;
  final ValueChanged<double> onChanged;

  const _SliderRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.max,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final cs = FluxTheme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            AppIcon(icon, size: 20, color: cs.onSurfaceVariant),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: FluxTheme.of(context).textTheme.bodyMedium,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              max == 1 ? '${(value * 100).round()}%' : value.toStringAsFixed(0),
              style: FluxTheme.of(context).textTheme.labelMedium,
            ),
          ],
        ),
        FluxSlider(
          value: value.clamp(0.0, max),
          max: max,
          formatValue: (value) =>
              max == 1 ? '${(value * 100).round()}%' : value.toStringAsFixed(0),
          onChanged: onChanged,
        ),
      ],
    );
  }
}

// ══════════════════════════════════════════════════════════════════
// 主题色选择器
// ══════════════════════════════════════════════════════════════════

class _ThemeColorSection extends ConsumerStatefulWidget {
  const _ThemeColorSection({super.key});

  @override
  ConsumerState<_ThemeColorSection> createState() => _ThemeColorSectionState();
}

class _ThemeColorSectionState extends ConsumerState<_ThemeColorSection> {
  final ScrollController _variantScrollCtrl = ScrollController();
  bool _didInitialScroll = false;

  @override
  void dispose() {
    _variantScrollCtrl.dispose();
    super.dispose();
  }

  double get _variantWidth =>
      math.max(96.0, MediaQuery.textScalerOf(context).scale(12) * 8);

  void _scrollToSelectedVariant(SeedVariant variant) {
    if (!_variantScrollCtrl.hasClients) return;
    final index = SeedVariant.values.indexOf(variant);
    final itemW = _variantWidth;
    const gap = 10.0;
    final targetOffset = index * (itemW + gap);
    final viewport = _variantScrollCtrl.position.viewportDimension;
    final maxScroll = _variantScrollCtrl.position.maxScrollExtent;
    // 尽量让选中项居中显示
    final centered = (targetOffset - (viewport - itemW) / 2).clamp(
      0.0,
      maxScroll,
    );
    _variantScrollCtrl.animateTo(
      centered,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final themeState = ref.watch(themeProvider);
    final theme = FluxTheme.of(context);
    final cs = theme.colorScheme;
    final source = themeState.accentSource;
    final isDynamic = source == AccentSource.dynamic;
    final isCustom = source == AccentSource.custom;
    final currentColor = themeState.seedColor;
    final variant = themeState.schemeVariant;
    final customColors = themeState.customColors;
    final dynamicPrimary = themeState.dynamicPrimary;
    // 色点显示种子色在当前配色风格下实际得到的强调色
    Color primaryOf(Color seed) => SeedColorScheme.from(
      seedColor: seed,
      variant: variant,
      brightness: theme.brightness,
    ).primary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ── 配色风格横向滚动（对任意来源的种子色生效）──
        ...[
          SettingsSectionHeader(title: context.l10n.appearance_schemeVariant),
          const SizedBox(height: 8),
          SizedBox(
            height: 60 + MediaQuery.textScalerOf(context).scale(16),
            child: ShaderMask(
              shaderCallback: (Rect rect) {
                return const LinearGradient(
                  colors: [
                    FluxSwatches.black,
                    FluxSwatches.black,
                    FluxSwatches.transparent,
                  ],
                  stops: [0.0, 0.88, 1.0],
                ).createShader(rect);
              },
              blendMode: BlendMode.dstIn,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // 首次构建后自动滚动到选中项
                  if (!_didInitialScroll) {
                    _didInitialScroll = true;
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      _scrollToSelectedVariant(variant);
                    });
                  }
                  return ListView.separated(
                    controller: _variantScrollCtrl,
                    scrollDirection: Axis.horizontal,
                    itemCount: SeedVariant.values.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 10),
                    // 右侧额外留白让渐隐效果下最后一项完整可见
                    padding: const EdgeInsets.only(right: 48),
                    itemBuilder: (context, index) {
                      final v = SeedVariant.values[index];
                      return _VariantChip(
                        width: _variantWidth,
                        variant: v,
                        seedColor: themeState.effectiveSeedColor,
                        isSelected: v == variant,
                        label: _variantLabel(context, v),
                        onTap: () {
                          ref.read(themeProvider.notifier).setSchemeVariant(v);
                          _scrollToSelectedVariant(v);
                        },
                      );
                    },
                  );
                },
              ),
            ),
          ),
          SizedBox(height: SettingsPresentation.groupGapOf(context)),
        ],

        // ── 强调色 ──
        SettingsSectionHeader(title: context.l10n.appearance_themeAccent),
        const SizedBox(height: 8),
        _AccentPanel(
          children: [
            _AccentDot(
              color: primaryOf(dynamicPrimary ?? cs.primary),
              tooltip: context.l10n.appearance_modeAuto,
              systemBadge: true,
              selected: isDynamic,
              onTap: () =>
                  ref.read(themeProvider.notifier).selectDynamicColor(),
            ),
            for (final palette in AppPalettes.builtins)
              _AccentDot(
                color: primaryOf(palette.seedColor),
                tooltip: _paletteLabel(context, palette.id),
                selected:
                    source == AccentSource.palette &&
                    themeState.paletteId == palette.id,
                onTap: () =>
                    ref.read(themeProvider.notifier).selectPalette(palette.id),
              ),
            for (final color in customColors)
              _AccentDot(
                color: primaryOf(color),
                tooltip: context.l10n.appearance_themeCustomAccent,
                selected:
                    isCustom && color.toARGB32() == currentColor.toARGB32(),
                onTap: () =>
                    ref.read(themeProvider.notifier).selectCustomColor(color),
                onEdit: () => _editCustomColor(context, ref, color),
                onDelete: () =>
                    ref.read(themeProvider.notifier).removeCustomColor(color),
              ),
            _AccentAddButton(
              tooltip: context.l10n.appearance_themeCustomAccent,
              onTap: () => _addCustomColor(context, ref),
            ),
          ],
        ),
      ],
    );
  }

  String _variantLabel(BuildContext context, SeedVariant v) {
    final l10n = context.l10n;
    return switch (v) {
      SeedVariant.tonalSpot => l10n.schemeVariant_tonalSpot,
      SeedVariant.fidelity => l10n.schemeVariant_fidelity,
      SeedVariant.monochrome => l10n.schemeVariant_monochrome,
      SeedVariant.neutral => l10n.schemeVariant_neutral,
      SeedVariant.vibrant => l10n.schemeVariant_vibrant,
      SeedVariant.expressive => l10n.schemeVariant_expressive,
      SeedVariant.content => l10n.schemeVariant_content,
      SeedVariant.rainbow => l10n.schemeVariant_rainbow,
      SeedVariant.fruitSalad => l10n.schemeVariant_fruitSalad,
    };
  }
}

// ── 自定义取色弹框（返回所选颜色，用途由调用方决定）──

Future<Color?> _showSeedColorPicker(
  BuildContext context,
  WidgetRef ref, {
  Color? initial,
}) {
  var hsv = initial == null
      ? HSVColor.fromAHSV(1, 0, .8, .9)
      : HSVColor.fromColor(initial);
  final variant = ref.read(themeProvider).schemeVariant;
  return showAppBottomSheet<Color>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => StatefulBuilder(
      builder: (context, setSheetState) {
        final color = hsv.toColor();
        // 滑动时只生成当前预览，不挤出色卡网格常用的配色缓存。
        final scheme = buildSeedPalette(
          seedColor: color,
          variant: variant,
          brightness: FluxTheme.of(context).brightness,
        );
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FluxColorPicker(
                  value: hsv,
                  hueLabel: context.l10n.imageEditor_hue,
                  brightnessLabel: context.l10n.imageEditor_brightness,
                  saturationLabel: context.l10n.imageEditor_saturation,
                  onChanged: (next) => setSheetState(() => hsv = next),
                  preview: Container(
                    width: 60,
                    height: 60,
                    clipBehavior: Clip.antiAlias,
                    decoration: ShapeDecoration(
                      color: scheme.surfaceContainerLow,
                      shape: RoundedSuperellipseBorder(
                        borderRadius: context.shapes.borderRadius(16),
                        side: BorderSide(color: scheme.primary, width: 2),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          flex: 7,
                          child: ColoredBox(color: scheme.primary),
                        ),
                        Expanded(
                          flex: 3,
                          child: Center(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _miniDot(scheme.primary),
                                const SizedBox(width: 5),
                                _miniDot(scheme.secondary),
                                const SizedBox(width: 5),
                                _miniDot(scheme.tertiary),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                SizedBox(
                  width: double.infinity,
                  child: FluxButton(
                    onPressed: () => Navigator.pop(sheetContext, color),
                    child: Text(context.l10n.common_confirm),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

Widget _miniDot(Color color) {
  return Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

/// 调色板名字（色卡 tooltip 用）。
String _paletteLabel(BuildContext context, String paletteId) {
  final l10n = context.l10n;
  return switch (paletteId) {
    'default' => l10n.appearance_colorDefault,
    'ocean' => l10n.appearance_colorOcean,
    'sakura' => l10n.appearance_colorSakura,
    'spring' => l10n.appearance_colorSpring,
    'autumn' => l10n.appearance_colorAutumn,
    'purple' => l10n.appearance_colorPurple,
    'green' => l10n.appearance_colorGreen,
    'orange' => l10n.appearance_colorOrange,
    'pink' => l10n.appearance_colorPink,
    'teal' => l10n.appearance_colorTeal,
    'red' => l10n.appearance_colorRed,
    'indigo' => l10n.appearance_colorIndigo,
    'amber' => l10n.appearance_colorAmber,
    'cyan' => l10n.appearance_colorCyan,
    _ => paletteId,
  };
}

// ══════════════════════════════════════════════════════════════════
// 配色风格横向滚动卡片
// ══════════════════════════════════════════════════════════════════

class _VariantChip extends StatelessWidget {
  final double width;
  final SeedVariant variant;
  final Color seedColor;
  final bool isSelected;
  final String label;
  final VoidCallback onTap;

  const _VariantChip({
    required this.width,
    required this.variant,
    required this.seedColor,
    required this.isSelected,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = SeedColorScheme.from(
      seedColor: seedColor,
      variant: variant,
      brightness: FluxTheme.of(context).brightness,
    );
    return SizedBox(
      width: width,
      child: _AppearanceChoiceCard(
        label: label,
        selected: isSelected,
        compact: true,
        onTap: onTap,
        preview: Column(
          children: [
            ClipRSuperellipse(
              borderRadius: context.shapes.borderRadius(9),
              child: ColoredBox(
                color: scheme.primary,
                child: const SizedBox(width: double.infinity, height: 29),
              ),
            ),
            const SizedBox(height: 5),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: 3,
              children: [
                _dot(scheme.primary, 5),
                _dot(scheme.secondary, 5),
                _dot(scheme.tertiary, 5),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static Widget _dot(Color color, double d) {
    return Container(
      width: d,
      height: d,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}
