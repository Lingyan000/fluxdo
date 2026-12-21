import '../constants/composer_tool_defaults.dart';

import 'dart:io';

import '../modules/mini_apps/mini_app_engine.dart';

import 'package:collection/collection.dart';
import 'package:common_ui/common_ui.dart'
    show
        GlassEffectLevel,
        PageTransitionStyle,
        PredictiveBackCoordinator,
        PredictiveBackMode;
import 'package:flutter/services.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_riverpod/legacy.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/content_display_style.dart';
import '../models/ocr_engine_preference.dart';
import '../models/topic_card_style.dart';
import '../models/translation_engine.dart';
import '../navigation/nav_action_bus.dart';
import '../services/network/request_scheduler_config.dart';
import '../services/uploads/upload_settings.dart';
import '../services/cf_challenge_service.dart';
import '../services/cf_auto_tap/cf_native_click.dart';
import '../services/log/log_writer.dart';
import '../services/crash_context_reporter.dart';
import '../services/emoji_handler.dart';
import '../services/render_backend_service.dart';
import '../utils/blocked_user_filter.dart';
import '../widgets/topic/topic_card_layout.dart';
import 'theme_provider.dart';

/// 嵌套视图连接线样式
enum NestedLineStyle {
  auto, // 自适应（移动端紧凑时间线，宽屏舒展时间线）
  timeline, // 时间线（根楼层大头像与楼层标签，极细圆弧支线）
  lLine, // 经典 L 形连接线
  straight; // 极简竖线（内联头像，最大正文宽度）

  static NestedLineStyle fromString(String? value) {
    return NestedLineStyle.values.firstWhere(
      (e) => e.name == value,
      orElse: () => NestedLineStyle.auto,
    );
  }
}

enum BookmarksOpenMode {
  defaultRoute,
  tabbedWorkspace;

  static BookmarksOpenMode fromString(String? value) {
    return BookmarksOpenMode.values.firstWhere(
      (mode) => mode.name == value,
      orElse: () => BookmarksOpenMode.defaultRoute,
    );
  }
}

/// 话题页回复入口打开哪种编辑器
enum ReplyComposerMode {
  /// 默认快捷回复；开启富文本编辑器且内容需要格式（引用、已有带格式的
  /// 草稿）时直接打开完整编辑器
  auto,

  /// 总是快捷回复（需要时手动展开）
  quick,

  /// 总是完整编辑器
  full;

  static ReplyComposerMode fromString(String? value) {
    return ReplyComposerMode.values.firstWhere(
      (mode) => mode.name == value,
      orElse: () => ReplyComposerMode.auto,
    );
  }
}

/// 进度悬浮条手势可绑定的动作
enum ProgressGestureAction {
  none, // 仅用于滑动手势，表示该方向不触发任何动作
  openTimeline,
  scrollToTop,
  jumpToUnread,
  nextPost,
  previousPost,
  reply,
  share,
  shareImage,
  exportArticle,
  openInBrowser,
  bookmark,
  readLater,
  notification,
  filter,
  toggleNestedView,
  aiAssistant,
  readingSettings,
  search,
  refresh,
  goBack;

  static ProgressGestureAction fromString(String? value) {
    return ProgressGestureAction.values.firstWhere(
      (e) => e.name == value,
      orElse: () => ProgressGestureAction.openTimeline,
    );
  }
}

/// 长按菜单候选功能默认列表（6 项），覆盖常用操作
const List<ProgressGestureAction> _defaultProgressGestureMenu = [
  ProgressGestureAction.openTimeline,
  ProgressGestureAction.scrollToTop,
  ProgressGestureAction.reply,
  ProgressGestureAction.bookmark,
  ProgressGestureAction.share,
  ProgressGestureAction.aiAssistant,
];

const int kProgressGestureMenuMax = 8;

class AppPreferences {
  static const Object _unset = Object();

  final bool autoPanguSpacing;

  /// 阅读时自动优化中英文混排间距
  final bool displayPanguSpacing;
  final bool anonymousShare;
  final bool longPressPreview;

  /// 首页内嵌与全局悬浮球共用同一份稍后阅读清单。
  final bool readLaterInFeed;
  final bool openExternalLinksInAppBrowser;

  /// 内容字体缩放比例，范围 0.8 ~ 1.4，默认 1.0
  final double contentFontScale;

  /// 分享图片主题索引
  final int shareImageThemeIndex;

  /// 自动填充登录凭证
  final bool autoFillLogin;

  /// 在首页创作按钮上方显示独立刷新入口，默认关闭
  final bool homeRefreshButton;

  /// 移动端首页深拉打开应用广场；关闭时使用普通下拉刷新。
  final bool miniAppPullEnabled;

  /// 默认运行引擎；修改只影响随后打开的应用。
  final MiniAppEngine miniAppEngine;

  /// 自动识别剪贴板中的 Linux.do 话题链接
  final bool clipboardTopicLinkDetection;

  /// 话题关键词过滤列表（原样存储，仅 trim 去重去空，保留用户输入大小写以便回显）
  final List<String> topicFilterKeywords;

  /// 话题关键词过滤：是否启用完整词匹配（仅影响英文/数字等 word-char 关键词）
  final bool topicFilterWholeWord;

  /// 本地内容屏蔽用户名列表。只影响本客户端的展示，不会同步到 Discourse。
  final List<String> blockedUsernames;

  /// 是否在话题列表顶部显示「已隐藏 N 条话题」提示条。
  ///
  /// 只管提示条本身：关掉后关键词过滤与本地屏蔽名单照常生效，只是不再
  /// 留下一行痕迹——给「过滤了就别再提醒我」的用户用。管理入口仍在
  /// 设置 → 内容过滤，不会因此不可达。
  final bool showFilterHint;

  List<String>? _normalizedFilterKeywords;
  Set<String>? _normalizedBlockedUsernames;

  static List<String> _buildNormalizedFilterKeywords(List<String> keywords) {
    if (keywords.isEmpty) return const <String>[];
    return List<String>.unmodifiable(
      keywords
          .map((keyword) => keyword.trim().toLowerCase())
          .where((keyword) => keyword.isNotEmpty),
    );
  }

  static Set<String> _buildNormalizedBlockedUsernames(List<String> usernames) {
    if (usernames.isEmpty) return const <String>{};
    return BlockedUserFilter.normalizedUsernames(usernames);
  }

  /// 话题关键词过滤的归一化形式（lowercase），匹配时使用
  List<String> get normalizedFilterKeywords => _normalizedFilterKeywords ??=
      _buildNormalizedFilterKeywords(topicFilterKeywords);

  /// 本地内容屏蔽用户名的归一化集合，匹配时使用。
  Set<String> get normalizedBlockedUsernames => _normalizedBlockedUsernames ??=
      _buildNormalizedBlockedUsernames(blockedUsernames);

  /// 崩溃日志上报（仅 Android）
  final bool crashlytics;

  /// Skia/OpenGL ES 渲染兼容模式（仅 Android，下次冷启动生效）
  ///
  /// 开启后由 `MainActivity.provideFlutterEngine` 以
  /// `--enable-impeller=false` 创建引擎，绕开部分 Mali Vulkan 驱动在
  /// 纹理/表面销毁时的 SIGABRT 竞态（mali-event-hand 线程 destroyed mutex）。
  final bool renderGlesBackend;

  /// 竖屏锁定
  final bool portraitLock;

  /// 全屏侧滑返回(页面任意位置右滑,默认仅屏幕左缘)
  final bool fullscreenSwipeBack;

  /// 页面转场动画风格
  final PageTransitionStyle pageTransitionStyle;

  /// Android 预测式返回模式（原生卡片 / 跟随当前转场 / 关闭）
  final PredictiveBackMode predictiveBackMode;

  /// Android 首页单次返回直接退出；关闭时需在 2 秒内返回两次
  final bool exitOnSingleBack;

  /// 滚动时收起顶栏和底栏
  final bool hideBarOnScroll;

  /// 退出时清除图片缓存
  final bool clearCacheOnExit;

  /// 拦截到 CF 盾时自动弹出验证页面
  final bool autoCfChallenge;

  /// 验证页出现勾选框时替用户点（仅 Android，默认关闭）
  final bool autoTapCfCheckbox;

  /// 相关链接默认展开
  final bool expandRelatedLinks;

  /// AI 助手左滑入口（PageView 模式）
  final bool aiSwipeEntry;

  /// 话题底栏随滚动自动隐藏（下滑收起、上滑出现）；关闭则常驻
  final bool topicBarAutoHide;

  /// 富文本编辑器(实验性,自研 WYSIWYG composer)
  final bool useRichComposer;

  /// 回车插软换行(`<br>`)而非新建段落。
  ///
  /// 默认开:对齐 Discourse 网页版 composer —— 那边回车就是软换行,
  /// 单个换行 cook 成 `<p>a<br>b</p>`(紧凑);我们此前每次回车都新建块,
  /// 序列化时块间隔一个空行,cook 成两个 `<p>`,行距明显比别人大。
  /// 关掉则回车新建段落,Shift+回车软换行(两者互换)。
  final bool composerEnterSoftBreak;

  /// 即时渲染(ir):光标处显示 Markdown 格式符并可直接编辑;关闭为纯所见即所得
  final bool composerLiveRender;

  /// 发帖前 AI 审核
  final bool aiPostReviewEnabled;

  /// 发帖前 AI 审核使用的模型 key（providerId:modelId）
  final String? aiPostReviewModelKey;

  /// 翻译功能开关。关闭时帖子菜单不显示翻译入口。
  final bool aiTranslationEnabled;

  final TranslationEngine translationEngine;

  /// AI 翻译目标语言。null 表示跟随应用语言。
  final String? aiTranslationTargetLanguage;

  /// AI 翻译使用的模型 key（providerId:modelId）。
  final String? aiTranslationModelKey;

  /// hcaptcha 验证 POST endpoint 覆盖。null = 用内置 fallback 列表 (尝试
  /// `/captcha/hcaptcha/create.json` → `/hcaptcha/create.json`)。
  /// 站长改 mount path 时不发版即可改这里。
  final String? hcaptchaCreateEndpoint;

  /// 对话框背景高斯模糊
  final bool dialogBlur;

  /// 加解密工具箱：记住最近使用的加密密码（存系统安全存储）
  final bool cryptoRememberPassword;

  /// 加解密工具箱：最近使用的算法 id 列表（最近在前，最多 6 条）
  final List<String> cryptoRecentAlgorithms;

  /// 显示用户签名。默认关闭:签名在网页本就是 opt-in 功能
  /// (signatures_visible_by_default 默认 false,需用户主动开启),
  /// 且第三方签名图成本高、良莠不齐,默认关对齐网页更稳妥。
  final bool showSignatures;

  /// 小尾巴动画 SVG 自适应帧率
  final bool adaptiveSignatureFrameRate;

  /// 帖子与签名中的动画 SVG 原位自动播放（滚动时自动冻结让路）
  final bool autoPlayAnimatedSvg;

  /// Boost 弹幕化（默认关闭）
  final bool boostDanmaku;

  /// 帖子流末尾显示推荐话题（相关话题 / 建议话题），默认开启，对齐网页版
  final bool showSuggestedTopics;

  /// 默认使用树形视图
  final bool defaultNestedView;

  /// 嵌套视图连接线样式
  final NestedLineStyle nestedLineStyle;

  /// 书签页默认打开方式（桌面端与手机端均生效）
  final BookmarksOpenMode bookmarksOpenMode;

  /// 话题页回复入口打开哪种编辑器
  final ReplyComposerMode replyComposerMode;

  /// 最大并发请求数
  final bool forceDisableMultipartUpload;
  final int maxConcurrent;

  /// 滑动窗口内最大请求数
  final int maxPerWindow;

  /// 滑动窗口时长（秒）
  final int windowSeconds;

  /// 底栏：单击已选中 tab 执行的动作
  final NavTapAction bottomSingleTapAction;

  /// 底栏：双击已选中 tab 执行的动作
  final NavTapAction bottomDoubleTapAction;

  /// 底栏入口 id 列表（顺序即显示顺序）
  final List<String> bottomNavIds;

  /// 底栏：无字模式（仅手机底栏，只显示图标、隐藏文字标签）
  final bool bottomNavLabelless;

  /// 底栏：悬浮底栏（仅手机底栏，宽度随入口数量自适应的悬浮胶囊）
  final bool bottomNavFloating;

  /// 所有玻璃组件的总开关，不影响顶栏、弹窗背景或壁纸模糊。
  final bool glassEnabled;

  /// 玻璃效果能力档位。
  final GlassEffectLevel glassEffectLevel;

  /// Android 屏幕刷新率偏好（0 = auto/跟随系统，其它为目标刷新率，如 60 / 90 / 120）
  final int displayModeRefreshRate;

  /// 话题底栏手势总开关（拖动定位、上滑、长按菜单）
  final bool progressGesturesEnabled;

  /// 上滑动作
  final ProgressGestureAction progressGestureSwipeUp;

  /// 长按菜单总开关（关闭时长按不弹出菜单）
  final bool progressGestureLongPressEnabled;

  /// 长按菜单候选功能（按顺序展示在半圆菜单中）
  final List<ProgressGestureAction> progressGestureMenuActions;

  /// 源码工具栏固定工具及其顺序；空列表表示不固定。
  final List<String> editorToolbarTools;

  /// 富文本工具栏外显工具 id 列表。
  ///
  /// 与 [editorToolbarTools] 分开存：两种模式的工具集不同（富文本有行内
  /// 剧透、没有模板/TOC 这类纯 markdown 字面量工具），共用一份会互相污染。
  final List<String> richToolbarTools;

  /// 话题卡片自定义样式（元信息字段开关 / 头像布局 / 动态头像）
  final TopicCardStyle topicCardStyle;

  /// 帖子正文内容展示样式（表格风格、列宽模式等可扩展项）
  final ContentDisplayStyle contentDisplayStyle;

  /// 表情风格:[EmojiHandler.followSite] 或 [EmojiHandler.selectableSets] 之一
  final String emojiStyle;

  /// 看图页免点按钮直接划选文字（桌面端静默识别后左键拖选，移动端长按文字直达）
  final bool imageDirectTextSelect;

  /// 图片文字识别引擎偏好（macOS / iOS 默认系统 Vision 引擎，可切回 PP-OCR 离线模型）
  final OcrEnginePreference ocrEngine;

  AppPreferences({
    required this.autoPanguSpacing,
    required this.displayPanguSpacing,
    required this.anonymousShare,
    required this.longPressPreview,
    this.readLaterInFeed = false,
    required this.openExternalLinksInAppBrowser,
    required this.contentFontScale,
    required this.shareImageThemeIndex,
    required this.autoFillLogin,
    this.homeRefreshButton = false,
    this.miniAppPullEnabled = true,
    this.miniAppEngine = MiniAppEngine.lightweight,
    required this.clipboardTopicLinkDetection,
    required this.topicFilterKeywords,
    this.topicFilterWholeWord = false,
    this.blockedUsernames = const [],
    this.showFilterHint = true,
    required this.crashlytics,
    required this.renderGlesBackend,
    required this.portraitLock,
    required this.fullscreenSwipeBack,
    this.pageTransitionStyle = PageTransitionStyle.slideParallax,
    this.predictiveBackMode = PredictiveBackMode.nativeCard,
    required this.exitOnSingleBack,
    required this.hideBarOnScroll,
    required this.clearCacheOnExit,
    required this.autoCfChallenge,
    this.autoTapCfCheckbox = false,
    required this.expandRelatedLinks,
    required this.aiSwipeEntry,
    this.topicBarAutoHide = true,
    this.useRichComposer = false,
    this.composerEnterSoftBreak = true,
    this.composerLiveRender = false,
    this.aiPostReviewEnabled = false,
    this.aiPostReviewModelKey,
    this.aiTranslationEnabled = false,
    this.translationEngine = TranslationEngine.google,
    this.aiTranslationTargetLanguage,
    this.aiTranslationModelKey,
    this.hcaptchaCreateEndpoint,
    required this.dialogBlur,
    required this.cryptoRememberPassword,
    required this.cryptoRecentAlgorithms,
    this.showSignatures = false,
    this.adaptiveSignatureFrameRate = true,
    this.autoPlayAnimatedSvg = true,
    this.boostDanmaku = false,
    this.showSuggestedTopics = true,
    this.defaultNestedView = false,
    this.nestedLineStyle = NestedLineStyle.auto,
    this.bookmarksOpenMode = BookmarksOpenMode.defaultRoute,
    this.replyComposerMode = ReplyComposerMode.auto,
    this.forceDisableMultipartUpload = false,
    required this.maxConcurrent,
    required this.maxPerWindow,
    required this.windowSeconds,
    required this.bottomSingleTapAction,
    required this.bottomDoubleTapAction,
    required this.bottomNavIds,
    this.bottomNavLabelless = false,
    this.bottomNavFloating = false,
    this.glassEnabled = true,
    this.glassEffectLevel = GlassEffectLevel.auto,
    this.displayModeRefreshRate = 0,
    this.progressGesturesEnabled = true,
    this.progressGestureSwipeUp = ProgressGestureAction.jumpToUnread,
    this.progressGestureLongPressEnabled = true,
    this.progressGestureMenuActions = _defaultProgressGestureMenu,
    this.editorToolbarTools = kDefaultSourceVisibleTools,
    this.richToolbarTools = kDefaultRichVisibleTools,
    this.topicCardStyle = TopicCardStyle.defaults,
    this.contentDisplayStyle = ContentDisplayStyle.defaults,
    this.emojiStyle = EmojiHandler.defaultPreference,
    this.imageDirectTextSelect = true,
    this.ocrEngine = OcrEnginePreference.system,
  });

  AppPreferences copyWith({
    bool? autoPanguSpacing,
    bool? displayPanguSpacing,
    bool? anonymousShare,
    bool? longPressPreview,
    bool? readLaterInFeed,
    bool? openExternalLinksInAppBrowser,
    double? contentFontScale,
    int? shareImageThemeIndex,
    bool? autoFillLogin,
    bool? homeRefreshButton,
    bool? miniAppPullEnabled,
    MiniAppEngine? miniAppEngine,
    bool? clipboardTopicLinkDetection,
    List<String>? topicFilterKeywords,
    bool? topicFilterWholeWord,
    List<String>? blockedUsernames,
    bool? showFilterHint,
    bool? crashlytics,
    bool? renderGlesBackend,
    bool? portraitLock,
    bool? fullscreenSwipeBack,
    PageTransitionStyle? pageTransitionStyle,
    PredictiveBackMode? predictiveBackMode,
    bool? exitOnSingleBack,
    bool? hideBarOnScroll,
    bool? clearCacheOnExit,
    bool? autoCfChallenge,
    bool? autoTapCfCheckbox,
    bool? expandRelatedLinks,
    bool? aiSwipeEntry,
    bool? topicBarAutoHide,
    bool? useRichComposer,
    bool? composerEnterSoftBreak,
    bool? composerLiveRender,
    bool? aiPostReviewEnabled,
    Object? aiPostReviewModelKey = _unset,
    bool? aiTranslationEnabled,
    TranslationEngine? translationEngine,
    Object? aiTranslationTargetLanguage = _unset,
    Object? aiTranslationModelKey = _unset,
    Object? hcaptchaCreateEndpoint = _unset,
    bool? dialogBlur,
    bool? cryptoRememberPassword,
    List<String>? cryptoRecentAlgorithms,
    bool? showSignatures,
    bool? adaptiveSignatureFrameRate,
    bool? autoPlayAnimatedSvg,
    bool? boostDanmaku,
    bool? showSuggestedTopics,
    bool? defaultNestedView,
    NestedLineStyle? nestedLineStyle,
    BookmarksOpenMode? bookmarksOpenMode,
    ReplyComposerMode? replyComposerMode,
    bool? forceDisableMultipartUpload,
    int? maxConcurrent,
    int? maxPerWindow,
    int? windowSeconds,
    NavTapAction? bottomSingleTapAction,
    NavTapAction? bottomDoubleTapAction,
    List<String>? bottomNavIds,
    bool? bottomNavLabelless,
    bool? bottomNavFloating,
    bool? glassEnabled,
    GlassEffectLevel? glassEffectLevel,
    int? displayModeRefreshRate,
    bool? progressGesturesEnabled,
    ProgressGestureAction? progressGestureSwipeUp,
    bool? progressGestureLongPressEnabled,
    List<ProgressGestureAction>? progressGestureMenuActions,
    List<String>? editorToolbarTools,
    List<String>? richToolbarTools,
    TopicCardStyle? topicCardStyle,
    ContentDisplayStyle? contentDisplayStyle,
    String? emojiStyle,
    bool? imageDirectTextSelect,
    OcrEnginePreference? ocrEngine,
  }) {
    final next = AppPreferences(
      autoPanguSpacing: autoPanguSpacing ?? this.autoPanguSpacing,
      displayPanguSpacing: displayPanguSpacing ?? this.displayPanguSpacing,
      anonymousShare: anonymousShare ?? this.anonymousShare,
      longPressPreview: longPressPreview ?? this.longPressPreview,
      readLaterInFeed: readLaterInFeed ?? this.readLaterInFeed,
      openExternalLinksInAppBrowser:
          openExternalLinksInAppBrowser ?? this.openExternalLinksInAppBrowser,
      contentFontScale: contentFontScale ?? this.contentFontScale,
      shareImageThemeIndex: shareImageThemeIndex ?? this.shareImageThemeIndex,
      autoFillLogin: autoFillLogin ?? this.autoFillLogin,
      homeRefreshButton: homeRefreshButton ?? this.homeRefreshButton,
      miniAppPullEnabled: miniAppPullEnabled ?? this.miniAppPullEnabled,
      miniAppEngine: miniAppEngine ?? this.miniAppEngine,
      clipboardTopicLinkDetection:
          clipboardTopicLinkDetection ?? this.clipboardTopicLinkDetection,
      topicFilterKeywords: topicFilterKeywords ?? this.topicFilterKeywords,
      topicFilterWholeWord: topicFilterWholeWord ?? this.topicFilterWholeWord,
      blockedUsernames: blockedUsernames ?? this.blockedUsernames,
      showFilterHint: showFilterHint ?? this.showFilterHint,
      crashlytics: crashlytics ?? this.crashlytics,
      renderGlesBackend: renderGlesBackend ?? this.renderGlesBackend,
      portraitLock: portraitLock ?? this.portraitLock,
      fullscreenSwipeBack: fullscreenSwipeBack ?? this.fullscreenSwipeBack,
      pageTransitionStyle: pageTransitionStyle ?? this.pageTransitionStyle,
      predictiveBackMode: predictiveBackMode ?? this.predictiveBackMode,
      exitOnSingleBack: exitOnSingleBack ?? this.exitOnSingleBack,
      hideBarOnScroll: hideBarOnScroll ?? this.hideBarOnScroll,
      clearCacheOnExit: clearCacheOnExit ?? this.clearCacheOnExit,
      autoCfChallenge: autoCfChallenge ?? this.autoCfChallenge,
      autoTapCfCheckbox: autoTapCfCheckbox ?? this.autoTapCfCheckbox,
      expandRelatedLinks: expandRelatedLinks ?? this.expandRelatedLinks,
      aiSwipeEntry: aiSwipeEntry ?? this.aiSwipeEntry,
      topicBarAutoHide: topicBarAutoHide ?? this.topicBarAutoHide,
      useRichComposer: useRichComposer ?? this.useRichComposer,
      composerEnterSoftBreak:
          composerEnterSoftBreak ?? this.composerEnterSoftBreak,
      composerLiveRender: composerLiveRender ?? this.composerLiveRender,
      aiPostReviewEnabled: aiPostReviewEnabled ?? this.aiPostReviewEnabled,
      aiPostReviewModelKey: identical(aiPostReviewModelKey, _unset)
          ? this.aiPostReviewModelKey
          : aiPostReviewModelKey as String?,
      aiTranslationEnabled: aiTranslationEnabled ?? this.aiTranslationEnabled,
      translationEngine: translationEngine ?? this.translationEngine,
      aiTranslationTargetLanguage:
          identical(aiTranslationTargetLanguage, _unset)
          ? this.aiTranslationTargetLanguage
          : aiTranslationTargetLanguage as String?,
      aiTranslationModelKey: identical(aiTranslationModelKey, _unset)
          ? this.aiTranslationModelKey
          : aiTranslationModelKey as String?,
      hcaptchaCreateEndpoint: identical(hcaptchaCreateEndpoint, _unset)
          ? this.hcaptchaCreateEndpoint
          : hcaptchaCreateEndpoint as String?,
      dialogBlur: dialogBlur ?? this.dialogBlur,
      cryptoRememberPassword:
          cryptoRememberPassword ?? this.cryptoRememberPassword,
      cryptoRecentAlgorithms:
          cryptoRecentAlgorithms ?? this.cryptoRecentAlgorithms,
      showSignatures: showSignatures ?? this.showSignatures,
      adaptiveSignatureFrameRate:
          adaptiveSignatureFrameRate ?? this.adaptiveSignatureFrameRate,
      autoPlayAnimatedSvg: autoPlayAnimatedSvg ?? this.autoPlayAnimatedSvg,
      boostDanmaku: boostDanmaku ?? this.boostDanmaku,
      showSuggestedTopics: showSuggestedTopics ?? this.showSuggestedTopics,
      defaultNestedView: defaultNestedView ?? this.defaultNestedView,
      nestedLineStyle: nestedLineStyle ?? this.nestedLineStyle,
      bookmarksOpenMode: bookmarksOpenMode ?? this.bookmarksOpenMode,
      replyComposerMode: replyComposerMode ?? this.replyComposerMode,
      forceDisableMultipartUpload:
          forceDisableMultipartUpload ?? this.forceDisableMultipartUpload,
      maxConcurrent: maxConcurrent ?? this.maxConcurrent,
      maxPerWindow: maxPerWindow ?? this.maxPerWindow,
      windowSeconds: windowSeconds ?? this.windowSeconds,
      bottomSingleTapAction:
          bottomSingleTapAction ?? this.bottomSingleTapAction,
      bottomDoubleTapAction:
          bottomDoubleTapAction ?? this.bottomDoubleTapAction,
      bottomNavIds: bottomNavIds ?? this.bottomNavIds,
      bottomNavLabelless: bottomNavLabelless ?? this.bottomNavLabelless,
      bottomNavFloating: bottomNavFloating ?? this.bottomNavFloating,
      glassEnabled: glassEnabled ?? this.glassEnabled,
      glassEffectLevel: glassEffectLevel ?? this.glassEffectLevel,
      displayModeRefreshRate:
          displayModeRefreshRate ?? this.displayModeRefreshRate,
      progressGesturesEnabled:
          progressGesturesEnabled ?? this.progressGesturesEnabled,
      progressGestureSwipeUp:
          progressGestureSwipeUp ?? this.progressGestureSwipeUp,
      progressGestureLongPressEnabled:
          progressGestureLongPressEnabled ??
          this.progressGestureLongPressEnabled,
      progressGestureMenuActions:
          progressGestureMenuActions ?? this.progressGestureMenuActions,
      editorToolbarTools: editorToolbarTools ?? this.editorToolbarTools,
      richToolbarTools: richToolbarTools ?? this.richToolbarTools,
      topicCardStyle: topicCardStyle ?? this.topicCardStyle,
      contentDisplayStyle: contentDisplayStyle ?? this.contentDisplayStyle,
      emojiStyle: emojiStyle ?? this.emojiStyle,
      imageDirectTextSelect:
          imageDirectTextSelect ?? this.imageDirectTextSelect,
      ocrEngine: ocrEngine ?? this.ocrEngine,
    );

    // 原始过滤词/屏蔽名单未变（或归一化内容一致）时复用上一份不可变集合引用，
    // 防止修改无关偏好导致 `.select((p) => p.normalizedBlockedUsernames)` 等热路径误触发重建。
    if (topicFilterKeywords == null ||
        identical(topicFilterKeywords, this.topicFilterKeywords) ||
        const ListEquality<String>().equals(
          topicFilterKeywords,
          this.topicFilterKeywords,
        )) {
      next._normalizedFilterKeywords = normalizedFilterKeywords;
    } else {
      final nextNormalized = _buildNormalizedFilterKeywords(
        topicFilterKeywords,
      );
      final prevNormalized = normalizedFilterKeywords;
      next._normalizedFilterKeywords =
          const ListEquality<String>().equals(nextNormalized, prevNormalized)
          ? prevNormalized
          : nextNormalized;
    }

    if (blockedUsernames == null ||
        identical(blockedUsernames, this.blockedUsernames) ||
        const ListEquality<String>().equals(
          blockedUsernames,
          this.blockedUsernames,
        )) {
      next._normalizedBlockedUsernames = normalizedBlockedUsernames;
    } else {
      final nextNormalized = _buildNormalizedBlockedUsernames(
        blockedUsernames,
      );
      final prevNormalized = normalizedBlockedUsernames;
      next._normalizedBlockedUsernames =
          const SetEquality<String>().equals(nextNormalized, prevNormalized)
          ? prevNormalized
          : nextNormalized;
    }

    return next;
  }
}

class PreferencesNotifier extends StateNotifier<AppPreferences> {
  static const String _autoPanguSpacingKey = 'pref_auto_pangu_spacing';
  static const String _displayPanguSpacingKey = 'pref_display_pangu_spacing';
  static const String _anonymousShareKey = 'pref_anonymous_share';
  static const String _longPressPreviewKey = 'pref_long_press_preview';
  static const String _readLaterInFeedKey = 'pref_read_later_in_feed';
  static const String _openExternalLinksInAppBrowserKey =
      'pref_open_external_links_in_app_browser';
  static const String _contentFontScaleKey = 'pref_content_font_scale';
  static const String _shareImageThemeIndexKey = 'pref_share_image_theme_index';
  static const String _autoFillLoginKey = 'pref_auto_fill_login';
  static const String _homeRefreshButtonKey = 'pref_home_refresh_button';
  static const String _miniAppPullEnabledKey = 'pref_mini_app_pull_enabled';
  static const String _miniAppEngineKey = 'pref_mini_app_engine';
  static const String _clipboardTopicLinkDetectionKey =
      'pref_clipboard_topic_link_detection';
  static const String _topicFilterKeywordsKey = 'pref_topic_filter_keywords';
  static const String _topicFilterWholeWordKey = 'pref_topic_filter_whole_word';
  static const String _blockedUsernamesKey = 'pref_blocked_usernames';
  static const String _showFilterHintKey = 'pref_show_filter_hint';
  static const String _crashlyticsKey = 'pref_crashlytics';

  /// 渲染兼容模式的键**不带 `pref_` 前缀**：Android 原生侧在引擎创建前
  /// 直接读 `FlutterSharedPreferences` 文件里的 `flutter.renderer_gles`，
  /// 这是跨 Dart/native 的持久化契约。改这里必须同步
  /// MainActivity.RENDER_GLES_PREF_KEY。
  static const String _renderGlesBackendKey = 'renderer_gles';
  static const String _portraitLockKey = 'pref_portrait_lock';
  static const String _fullscreenSwipeBackKey = 'pref_fullscreen_swipe_back';
  static const String _pageTransitionStyleKey = 'pref_page_transition_style';
  static const String _predictiveBackModeKey = 'pref_predictive_back_mode';
  static const String _exitOnSingleBackKey = 'pref_exit_on_single_back';
  static const String _hideBarOnScrollKey = 'pref_hide_bar_on_scroll';
  static const String _clearCacheOnExitKey = 'pref_clear_cache_on_exit';
  static const String _autoCfChallengeKey = 'pref_auto_cf_challenge';
  static const String _autoTapCfCheckboxKey = 'pref_auto_tap_cf_checkbox';
  static const String _expandRelatedLinksKey = 'pref_expand_related_links';
  static const String _aiSwipeEntryKey = 'pref_ai_swipe_entry';
  static const String _topicBarAutoHideKey = 'pref_topic_bar_auto_hide';
  static const String _useRichComposerKey = 'pref_use_rich_composer';
  static const String _composerEnterSoftBreakKey =
      'pref_composer_enter_soft_break';
  static const String _composerLiveRenderKey = 'pref_composer_live_render';
  static const String _aiPostReviewEnabledKey = 'pref_ai_post_review_enabled';
  static const String _aiPostReviewModelPrefKey = 'pref_ai_post_review_model';
  static const String _aiTranslationEnabledKey = 'pref_ai_translation_enabled';
  static const String _translationEngineKey = 'pref_translation_engine';
  static const String _aiTranslationTargetLanguageKey =
      'pref_ai_translation_target_language';
  static const String _aiTranslationModelPrefKey = 'pref_ai_translation_model';
  static const String _hcaptchaCreateEndpointKey =
      'pref_hcaptcha_create_endpoint';
  static const String _dialogBlurKey = 'pref_dialog_blur';
  static const String _cryptoRememberPasswordKey =
      'pref_crypto_remember_password';
  static const String _cryptoRecentAlgorithmsKey =
      'pref_crypto_recent_algorithms';
  static const String _showSignaturesKey = 'pref_show_signatures';
  static const String _adaptiveSignatureFrameRateKey =
      'pref_adaptive_signature_frame_rate';
  static const String _autoPlayAnimatedSvgKey = 'pref_auto_play_animated_svg';
  static const String _boostDanmakuKey = 'pref_boost_danmaku';
  static const String _showSuggestedTopicsKey = 'pref_show_suggested_topics';
  static const String _defaultNestedViewKey = 'pref_default_nested_view';
  static const String _nestedLineStyleKey = 'pref_nested_line_style';
  static const String _bookmarksOpenModeKey = 'pref_bookmarks_open_mode';
  static const String _replyComposerModeKey = 'pref_reply_composer_mode';
  static const String _maxConcurrentKey = 'pref_max_concurrent';
  static const String _maxPerWindowKey = 'pref_max_per_window';
  static const String _windowSecondsKey = 'pref_window_seconds';
  static const String _bottomSingleTapActionKey =
      'pref_bottom_single_tap_action';
  static const String _bottomDoubleTapActionKey =
      'pref_bottom_double_tap_action';
  static const String _bottomNavIdsKey = 'pref_bottom_nav_ids';
  static const String _bottomNavLabellessKey = 'pref_bottom_nav_labelless';
  static const String _bottomNavFloatingKey = 'pref_bottom_nav_floating';
  static const String _glassEnabledKey = 'pref_glass_enabled';
  static const String _glassEffectLevelKey = 'pref_glass_effect_level';
  static const String _displayModeRefreshRateKey =
      'pref_display_mode_refresh_rate';
  static const String _progressGesturesEnabledKey =
      'pref_progress_gestures_enabled';
  static const String _progressGestureSwipeUpKey =
      'pref_progress_gesture_swipe_up';
  static const String _progressGestureLongPressEnabledKey =
      'pref_progress_gesture_long_press_enabled';
  static const String _progressGestureMenuActionsKey =
      'pref_progress_gesture_menu_actions';
  static const String _editorToolbarToolsKey = 'pref_editor_toolbar_tools';
  static const String _richToolbarToolsKey = 'pref_rich_toolbar_tools';
  static const String _topicCardStyleKey = 'pref_topic_card_style';
  static const String _contentDisplayStyleKey = 'pref_content_display_style';
  static const String _emojiStyleKey = 'pref_emoji_style';
  static const String _imageDirectTextSelectKey =
      'pref_image_direct_text_select';
  static const String _ocrEngineKey = 'pref_ocr_engine';

  static const _crashlyticsChannel = MethodChannel(
    'com.github.lingyan000.fluxdo/crashlytics',
  );

  PreferencesNotifier(this._prefs)
    : super(
        AppPreferences(
          autoPanguSpacing: _prefs.getBool(_autoPanguSpacingKey) ?? false,
          displayPanguSpacing: _prefs.getBool(_displayPanguSpacingKey) ?? false,
          anonymousShare: _prefs.getBool(_anonymousShareKey) ?? false,
          longPressPreview: _prefs.getBool(_longPressPreviewKey) ?? true,
          readLaterInFeed: _prefs.getBool(_readLaterInFeedKey) ?? false,
          openExternalLinksInAppBrowser:
              _prefs.getBool(_openExternalLinksInAppBrowserKey) ?? false,
          contentFontScale: _prefs.getDouble(_contentFontScaleKey) ?? 1.0,
          shareImageThemeIndex: _prefs.getInt(_shareImageThemeIndexKey) ?? 0,
          autoFillLogin: _prefs.getBool(_autoFillLoginKey) ?? true,
          homeRefreshButton: _prefs.getBool(_homeRefreshButtonKey) ?? false,
          miniAppPullEnabled: _prefs.getBool(_miniAppPullEnabledKey) ?? true,
          miniAppEngine: MiniAppEngine.parse(
            _prefs.getString(_miniAppEngineKey),
          ),
          clipboardTopicLinkDetection:
              _prefs.getBool(_clipboardTopicLinkDetectionKey) ?? false,
          topicFilterKeywords:
              _prefs.getStringList(_topicFilterKeywordsKey) ?? const [],
          topicFilterWholeWord:
              _prefs.getBool(_topicFilterWholeWordKey) ?? false,
          blockedUsernames:
              _prefs.getStringList(_blockedUsernamesKey) ?? const [],
          showFilterHint: _prefs.getBool(_showFilterHintKey) ?? true,
          crashlytics: _prefs.getBool(_crashlyticsKey) ?? true,
          renderGlesBackend: _prefs.getBool(_renderGlesBackendKey) ?? false,
          portraitLock: _prefs.getBool(_portraitLockKey) ?? false,
          fullscreenSwipeBack: _prefs.getBool(_fullscreenSwipeBackKey) ?? false,
          pageTransitionStyle: PageTransitionStyle.fromStorage(
            _prefs.getString(_pageTransitionStyleKey),
          ),
          predictiveBackMode: PredictiveBackMode.fromStorage(
            _prefs.getString(_predictiveBackModeKey),
          ),
          exitOnSingleBack: _prefs.getBool(_exitOnSingleBackKey) ?? false,
          hideBarOnScroll: _prefs.getBool(_hideBarOnScrollKey) ?? true,
          clearCacheOnExit: _prefs.getBool(_clearCacheOnExitKey) ?? false,
          autoCfChallenge: _prefs.getBool(_autoCfChallengeKey) ?? true,
          autoTapCfCheckbox: _prefs.getBool(_autoTapCfCheckboxKey) ?? false,
          expandRelatedLinks: _prefs.getBool(_expandRelatedLinksKey) ?? false,
          aiSwipeEntry: _prefs.getBool(_aiSwipeEntryKey) ?? false,
          topicBarAutoHide: _prefs.getBool(_topicBarAutoHideKey) ?? true,
          useRichComposer: _prefs.getBool(_useRichComposerKey) ?? false,
          composerEnterSoftBreak:
              _prefs.getBool(_composerEnterSoftBreakKey) ?? true,
          composerLiveRender: _prefs.getBool(_composerLiveRenderKey) ?? false,
          aiPostReviewEnabled: _prefs.getBool(_aiPostReviewEnabledKey) ?? false,
          aiPostReviewModelKey: _prefs.getString(_aiPostReviewModelPrefKey),
          aiTranslationEnabled:
              _prefs.getBool(_aiTranslationEnabledKey) ?? false,
          translationEngine:
              TranslationEngine.tryParse(
                _prefs.getString(_translationEngineKey),
              ) ??
              ((_prefs.getBool(_aiTranslationEnabledKey) ?? false) ||
                      _prefs.getString(_aiTranslationModelPrefKey) != null
                  ? TranslationEngine.ai
                  : TranslationEngine.google),
          aiTranslationTargetLanguage: _prefs.getString(
            _aiTranslationTargetLanguageKey,
          ),
          aiTranslationModelKey: _prefs.getString(_aiTranslationModelPrefKey),
          hcaptchaCreateEndpoint: _prefs.getString(_hcaptchaCreateEndpointKey),
          dialogBlur: _prefs.getBool(_dialogBlurKey) ?? true,
          cryptoRememberPassword:
              _prefs.getBool(_cryptoRememberPasswordKey) ?? false,
          cryptoRecentAlgorithms:
              _prefs.getStringList(_cryptoRecentAlgorithmsKey) ?? const [],
          showSignatures: _prefs.getBool(_showSignaturesKey) ?? false,
          adaptiveSignatureFrameRate:
              _prefs.getBool(_adaptiveSignatureFrameRateKey) ?? true,
          autoPlayAnimatedSvg:
              _prefs.getBool(_autoPlayAnimatedSvgKey) ?? true,
          boostDanmaku: _prefs.getBool(_boostDanmakuKey) ?? false,
          showSuggestedTopics: _prefs.getBool(_showSuggestedTopicsKey) ?? true,
          defaultNestedView: _prefs.getBool(_defaultNestedViewKey) ?? false,
          nestedLineStyle: NestedLineStyle.fromString(
            _prefs.getString(_nestedLineStyleKey),
          ),
          bookmarksOpenMode: BookmarksOpenMode.fromString(
            _prefs.getString(_bookmarksOpenModeKey),
          ),
          replyComposerMode: ReplyComposerMode.fromString(
            _prefs.getString(_replyComposerModeKey),
          ),
          forceDisableMultipartUpload: UploadSettings.forceDisabled(_prefs),
          maxConcurrent: _prefs.getInt(_maxConcurrentKey) ?? 3,
          maxPerWindow: _prefs.getInt(_maxPerWindowKey) ?? 6,
          windowSeconds: _prefs.getInt(_windowSecondsKey) ?? 3,
          bottomSingleTapAction: NavTapActionX.fromStorageKey(
            _prefs.getString(_bottomSingleTapActionKey),
            fallback: NavTapAction.scrollToTop,
          ),
          bottomDoubleTapAction: NavTapActionX.fromStorageKey(
            _prefs.getString(_bottomDoubleTapActionKey),
            fallback: NavTapAction.refresh,
          ),
          bottomNavIds: NavEntryIds.migrateLegacyIds(
            _prefs.getStringList(_bottomNavIdsKey) ??
                const [NavEntryIds.home, NavEntryIds.profile],
          ),
          bottomNavLabelless: _prefs.getBool(_bottomNavLabellessKey) ?? false,
          bottomNavFloating: _prefs.getBool(_bottomNavFloatingKey) ?? false,
          // 新全局策略默认自动开启；不继承废弃的底栏局部开关。
          glassEnabled: _prefs.getBool(_glassEnabledKey) ?? true,
          glassEffectLevel: GlassEffectLevel.fromStorage(
            _prefs.getString(_glassEffectLevelKey),
          ),
          displayModeRefreshRate:
              _prefs.getInt(_displayModeRefreshRateKey) ?? 0,
          progressGesturesEnabled:
              _prefs.getBool(_progressGesturesEnabledKey) ?? true,
          progressGestureSwipeUp: _readGestureAction(
            _prefs.getString(_progressGestureSwipeUpKey),
            ProgressGestureAction.jumpToUnread,
          ),
          progressGestureLongPressEnabled:
              _prefs.getBool(_progressGestureLongPressEnabledKey) ?? true,
          progressGestureMenuActions: _readGestureMenuActions(
            _prefs.getStringList(_progressGestureMenuActionsKey),
          ),
          editorToolbarTools:
              _prefs.getStringList(_editorToolbarToolsKey) ??
              kDefaultSourceVisibleTools,
          richToolbarTools:
              _prefs.getStringList(_richToolbarToolsKey) ??
              kDefaultRichVisibleTools,
          topicCardStyle: TopicCardStyle.fromJsonString(
            _prefs.getString(_topicCardStyleKey),
          ),
          contentDisplayStyle: ContentDisplayStyle.fromJsonString(
            _prefs.getString(_contentDisplayStyleKey),
          ),
          emojiStyle:
              _prefs.getString(_emojiStyleKey) ??
              EmojiHandler.defaultPreference,
          imageDirectTextSelect:
              _prefs.getBool(_imageDirectTextSelectKey) ?? true,
          ocrEngine: OcrEnginePreference.parse(_prefs.getString(_ocrEngineKey)),
        ),
      ) {
    // 首次迁移即固定服务，避免新用户开启翻译后被识别成旧版 AI 用户。
    if (!_prefs.containsKey(_translationEngineKey)) {
      _prefs.setString(_translationEngineKey, state.translationEngine.name);
    }
    isPortraitLocked = state.portraitLock;
    PredictiveBackCoordinator.instance.enabled =
        state.predictiveBackMode.isEnabled;
    TopicCardStyleScope.current = state.topicCardStyle;
    EmojiHandler.setPreference(state.emojiStyle);
    CfChallengeService().autoVerifyEnabled = state.autoCfChallenge;
    CfAutoTap.enabled = state.autoTapCfCheckbox;
    // CF 服务在「切兼容」询问里给用户第二条出路(关掉自动过盾),但它拿不到
    // Riverpod 容器,也不该自己写 SharedPreferences —— 这里把持久化通道注入。
    CfChallengeService().disableAutoVerifyRequest = () =>
        setAutoCfChallenge(false);
    _syncSchedulerConfig();
  }

  final SharedPreferences _prefs;

  Future<void> setAutoPanguSpacing(bool enabled) async {
    state = state.copyWith(autoPanguSpacing: enabled);
    await _prefs.setBool(_autoPanguSpacingKey, enabled);
  }

  Future<void> setDisplayPanguSpacing(bool enabled) async {
    state = state.copyWith(displayPanguSpacing: enabled);
    await _prefs.setBool(_displayPanguSpacingKey, enabled);
  }

  Future<void> setAnonymousShare(bool enabled) async {
    state = state.copyWith(anonymousShare: enabled);
    await _prefs.setBool(_anonymousShareKey, enabled);
  }

  Future<void> setLongPressPreview(bool enabled) async {
    state = state.copyWith(longPressPreview: enabled);
    await _prefs.setBool(_longPressPreviewKey, enabled);
  }

  Future<void> setReadLaterInFeed(bool enabled) async {
    if (state.readLaterInFeed == enabled) return;
    state = state.copyWith(readLaterInFeed: enabled);
    await _prefs.setBool(_readLaterInFeedKey, enabled);
  }

  Future<void> setOpenExternalLinksInAppBrowser(bool enabled) async {
    state = state.copyWith(openExternalLinksInAppBrowser: enabled);
    await _prefs.setBool(_openExternalLinksInAppBrowserKey, enabled);
  }

  Future<void> setContentFontScale(double scale) async {
    // 限制范围在 0.8 ~ 1.4
    final clampedScale = scale.clamp(0.8, 1.4);
    state = state.copyWith(contentFontScale: clampedScale);
    await _prefs.setDouble(_contentFontScaleKey, clampedScale);
  }

  Future<void> setShareImageThemeIndex(int index) async {
    state = state.copyWith(shareImageThemeIndex: index);
    await _prefs.setInt(_shareImageThemeIndexKey, index);
  }

  Future<void> setAutoFillLogin(bool enabled) async {
    state = state.copyWith(autoFillLogin: enabled);
    await _prefs.setBool(_autoFillLoginKey, enabled);
  }

  Future<void> setHomeRefreshButton(bool enabled) async {
    state = state.copyWith(homeRefreshButton: enabled);
    await _prefs.setBool(_homeRefreshButtonKey, enabled);
  }

  Future<void> setMiniAppPullEnabled(bool enabled) async {
    state = state.copyWith(miniAppPullEnabled: enabled);
    await _prefs.setBool(_miniAppPullEnabledKey, enabled);
  }

  Future<void> setMiniAppEngine(MiniAppEngine engine) async {
    state = state.copyWith(miniAppEngine: engine);
    await _prefs.setString(_miniAppEngineKey, engine.name);
  }

  Future<void> setClipboardTopicLinkDetection(bool enabled) async {
    state = state.copyWith(clipboardTopicLinkDetection: enabled);
    await _prefs.setBool(_clipboardTopicLinkDetectionKey, enabled);
  }

  Future<void> setTopicFilterKeywords(List<String> keywords) async {
    final deduped = keywords
        .map((keyword) => keyword.trim())
        .where((keyword) => keyword.isNotEmpty)
        .toSet()
        .toList();
    final current = state.topicFilterKeywords;
    if (deduped.length == current.length &&
        const ListEquality<String>().equals(deduped, current)) {
      return;
    }
    state = state.copyWith(topicFilterKeywords: deduped);
    await _prefs.setStringList(_topicFilterKeywordsKey, deduped);
  }

  Future<void> setTopicFilterWholeWord(bool enabled) async {
    if (state.topicFilterWholeWord == enabled) return;
    state = state.copyWith(topicFilterWholeWord: enabled);
    await _prefs.setBool(_topicFilterWholeWordKey, enabled);
  }

  Future<void> setBlockedUsernames(List<String> usernames) async {
    final sanitized = BlockedUserFilter.sanitizeUsernames(usernames);
    final current = state.blockedUsernames;
    if (sanitized.length == current.length &&
        const ListEquality<String>().equals(sanitized, current)) {
      return;
    }
    state = state.copyWith(blockedUsernames: sanitized);
    await _prefs.setStringList(_blockedUsernamesKey, sanitized);
  }

  Future<void> setShowFilterHint(bool enabled) async {
    if (state.showFilterHint == enabled) return;
    state = state.copyWith(showFilterHint: enabled);
    await _prefs.setBool(_showFilterHintKey, enabled);
  }

  Future<void> setCrashlytics(bool enabled) async {
    state = state.copyWith(crashlytics: enabled);
    await _prefs.setBool(_crashlyticsKey, enabled);
    if (Platform.isAndroid) {
      await _crashlyticsChannel.invokeMethod('setCrashlyticsEnabled', {
        'enabled': enabled,
      });
    }
    // 关闭采集时导航上下文同步停掉
    CrashContextReporter.setEnabled(Platform.isAndroid && enabled);
  }

  /// 切换渲染兼容模式。
  ///
  /// 先落盘再更新 state：native 侧下次冷启动读的是磁盘上的值，写失败时
  /// UI 必须保持原状，否则用户会看到「已开启」但重启后仍是 Vulkan。
  Future<void> setRenderGlesBackend(bool enabled) async {
    if (!Platform.isAndroid) return;
    await _prefs.setBool(_renderGlesBackendKey, enabled);
    // 同步启动快照，让下次冷启动不必解析整个偏好文件。
    // 失败不影响正确性：原生侧读不到快照会回退到主文件。
    await RenderBackendService.syncFlag(enabled);
    state = state.copyWith(renderGlesBackend: enabled);
  }

  Future<void> setPortraitLock(bool enabled) async {
    state = state.copyWith(portraitLock: enabled);
    await _prefs.setBool(_portraitLockKey, enabled);
    isPortraitLocked = enabled;
    if (enabled) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
    } else {
      await SystemChrome.setPreferredOrientations([]);
    }
  }

  Future<void> setFullscreenSwipeBack(bool enabled) async {
    state = state.copyWith(fullscreenSwipeBack: enabled);
    await _prefs.setBool(_fullscreenSwipeBackKey, enabled);
  }

  Future<void> setPageTransitionStyle(PageTransitionStyle style) async {
    if (state.pageTransitionStyle == style) return;
    state = state.copyWith(pageTransitionStyle: style);
    await _prefs.setString(_pageTransitionStyleKey, style.name);
  }

  Future<void> setPredictiveBackMode(PredictiveBackMode mode) async {
    if (state.predictiveBackMode == mode) return;
    state = state.copyWith(predictiveBackMode: mode);
    PredictiveBackCoordinator.instance.enabled = mode.isEnabled;
    await _prefs.setString(_predictiveBackModeKey, mode.name);
  }

  Future<void> setExitOnSingleBack(bool enabled) async {
    state = state.copyWith(exitOnSingleBack: enabled);
    await _prefs.setBool(_exitOnSingleBackKey, enabled);
  }

  Future<void> setHideBarOnScroll(bool enabled) async {
    state = state.copyWith(hideBarOnScroll: enabled);
    await _prefs.setBool(_hideBarOnScrollKey, enabled);
  }

  Future<void> setClearCacheOnExit(bool enabled) async {
    state = state.copyWith(clearCacheOnExit: enabled);
    await _prefs.setBool(_clearCacheOnExitKey, enabled);
  }

  Future<void> setAutoCfChallenge(bool enabled) async {
    if (state.autoCfChallenge == enabled) return;
    if (!await _prefs.setBool(_autoCfChallengeKey, enabled)) {
      throw StateError('保存自动过盾设置失败');
    }
    final previous = state.autoCfChallenge;
    state = state.copyWith(autoCfChallenge: enabled);
    CfChallengeService().autoVerifyEnabled = enabled;
    LogWriter.instance.write({
      'type': 'settings',
      'event': 'network_setting_changed',
      'setting': _autoCfChallengeKey,
      'previousValue': previous,
      'value': enabled,
      'persistent': true,
    });
  }

  Future<void> setAutoTapCfCheckbox(bool enabled) async {
    if (state.autoTapCfCheckbox == enabled) return;
    if (!await _prefs.setBool(_autoTapCfCheckboxKey, enabled)) {
      throw StateError('保存自动点击验证勾选框设置失败');
    }
    final previous = state.autoTapCfCheckbox;
    state = state.copyWith(autoTapCfCheckbox: enabled);
    CfAutoTap.enabled = enabled;
    LogWriter.instance.write({
      'type': 'settings',
      'event': 'network_setting_changed',
      'setting': _autoTapCfCheckboxKey,
      'previousValue': previous,
      'value': enabled,
      'persistent': true,
    });
  }

  Future<void> setExpandRelatedLinks(bool enabled) async {
    state = state.copyWith(expandRelatedLinks: enabled);
    await _prefs.setBool(_expandRelatedLinksKey, enabled);
  }

  Future<void> setAiSwipeEntry(bool enabled) async {
    state = state.copyWith(aiSwipeEntry: enabled);
    await _prefs.setBool(_aiSwipeEntryKey, enabled);
  }

  Future<void> setTopicBarAutoHide(bool enabled) async {
    if (state.topicBarAutoHide == enabled) return;
    state = state.copyWith(topicBarAutoHide: enabled);
    await _prefs.setBool(_topicBarAutoHideKey, enabled);
  }

  Future<void> setUseRichComposer(bool enabled) async {
    state = state.copyWith(useRichComposer: enabled);
    await _prefs.setBool(_useRichComposerKey, enabled);
  }

  Future<void> setComposerEnterSoftBreak(bool enabled) async {
    state = state.copyWith(composerEnterSoftBreak: enabled);
    await _prefs.setBool(_composerEnterSoftBreakKey, enabled);
  }

  Future<void> setComposerLiveRender(bool enabled) async {
    state = state.copyWith(composerLiveRender: enabled);
    await _prefs.setBool(_composerLiveRenderKey, enabled);
  }

  Future<void> setAiPostReviewEnabled(bool enabled) async {
    state = state.copyWith(aiPostReviewEnabled: enabled);
    await _prefs.setBool(_aiPostReviewEnabledKey, enabled);
  }

  Future<void> setAiPostReviewModelKey(String? key) async {
    state = state.copyWith(aiPostReviewModelKey: key);
    if (key == null || key.isEmpty) {
      await _prefs.remove(_aiPostReviewModelPrefKey);
    } else {
      await _prefs.setString(_aiPostReviewModelPrefKey, key);
    }
  }

  Future<void> setAiTranslationEnabled(bool enabled) async {
    if (state.aiTranslationEnabled == enabled) return;
    state = state.copyWith(aiTranslationEnabled: enabled);
    await _prefs.setBool(_aiTranslationEnabledKey, enabled);
  }

  Future<void> setTranslationEngine(TranslationEngine engine) async {
    state = state.copyWith(translationEngine: engine);
    await _prefs.setString(_translationEngineKey, engine.name);
  }

  Future<void> setAiTranslationTargetLanguage(String? language) async {
    if (state.aiTranslationTargetLanguage == language) return;
    state = state.copyWith(aiTranslationTargetLanguage: language);
    if (language == null || language.isEmpty) {
      await _prefs.remove(_aiTranslationTargetLanguageKey);
    } else {
      await _prefs.setString(_aiTranslationTargetLanguageKey, language);
    }
  }

  Future<void> setAiTranslationModelKey(String? key) async {
    if (state.aiTranslationModelKey == key) return;
    state = state.copyWith(aiTranslationModelKey: key);
    if (key == null || key.isEmpty) {
      await _prefs.remove(_aiTranslationModelPrefKey);
    } else {
      await _prefs.setString(_aiTranslationModelPrefKey, key);
    }
  }

  Future<void> setDialogBlur(bool enabled) async {
    state = state.copyWith(dialogBlur: enabled);
    await _prefs.setBool(_dialogBlurKey, enabled);
  }

  Future<void> setCryptoRememberPassword(bool enabled) async {
    state = state.copyWith(cryptoRememberPassword: enabled);
    await _prefs.setBool(_cryptoRememberPasswordKey, enabled);
  }

  /// 记录一次算法使用：去重置顶、超出 6 条裁掉最旧。
  Future<void> recordCryptoAlgorithmUsage(String algorithmId) async {
    final current = state.cryptoRecentAlgorithms;
    if (current.isNotEmpty && current.first == algorithmId) return;
    final next = <String>[
      algorithmId,
      ...current.where((id) => id != algorithmId),
    ].take(6).toList();
    state = state.copyWith(cryptoRecentAlgorithms: next);
    await _prefs.setStringList(_cryptoRecentAlgorithmsKey, next);
  }

  Future<void> setTopicCardStyle(TopicCardStyle style) async {
    if (state.topicCardStyle == style) return;
    state = state.copyWith(topicCardStyle: style);
    // 排版层直读全局快照(免逐调用点透传);stamp 含 style 保证重排,
    // evictAll 兜底清掉 LRU 里的旧排版
    TopicCardStyleScope.current = style;
    TopicCardLayout.evictAll();
    await _prefs.setString(_topicCardStyleKey, style.toJsonString());
  }

  Future<void> setContentDisplayStyle(ContentDisplayStyle style) async {
    if (state.contentDisplayStyle == style) return;
    state = state.copyWith(contentDisplayStyle: style);
    await _prefs.setString(_contentDisplayStyleKey, style.toJsonString());
  }

  /// 切换表情风格。emoji 地址在取图时按 [EmojiHandler.displaySet] 拼接/
  /// 改写,新建的组件立即用新风格;话题卡排版里缓存着标题 emoji 地址,
  /// 清掉重排。已在屏的正文随重建刷新。
  Future<void> setEmojiStyle(String style) async {
    if (state.emojiStyle == style) return;
    EmojiHandler.setPreference(style);
    state = state.copyWith(emojiStyle: EmojiHandler.preference);
    TopicCardLayout.evictAll();
    await _prefs.setString(_emojiStyleKey, EmojiHandler.preference);
  }

  Future<void> setShowSignatures(bool enabled) async {
    state = state.copyWith(showSignatures: enabled);
    await _prefs.setBool(_showSignaturesKey, enabled);
  }

  Future<void> setAdaptiveSignatureFrameRate(bool enabled) async {
    state = state.copyWith(adaptiveSignatureFrameRate: enabled);
    await _prefs.setBool(_adaptiveSignatureFrameRateKey, enabled);
  }

  Future<void> setAutoPlayAnimatedSvg(bool enabled) async {
    state = state.copyWith(autoPlayAnimatedSvg: enabled);
    await _prefs.setBool(_autoPlayAnimatedSvgKey, enabled);
  }

  Future<void> setBoostDanmaku(bool enabled) async {
    if (state.boostDanmaku == enabled) return;
    state = state.copyWith(boostDanmaku: enabled);
    await _prefs.setBool(_boostDanmakuKey, enabled);
  }

  Future<void> setShowSuggestedTopics(bool enabled) async {
    if (state.showSuggestedTopics == enabled) return;
    state = state.copyWith(showSuggestedTopics: enabled);
    await _prefs.setBool(_showSuggestedTopicsKey, enabled);
  }

  Future<void> setDefaultNestedView(bool enabled) async {
    state = state.copyWith(defaultNestedView: enabled);
    await _prefs.setBool(_defaultNestedViewKey, enabled);
  }

  Future<void> setNestedLineStyle(NestedLineStyle style) async {
    state = state.copyWith(nestedLineStyle: style);
    await _prefs.setString(_nestedLineStyleKey, style.name);
  }

  Future<void> setBookmarksOpenMode(BookmarksOpenMode mode) async {
    state = state.copyWith(bookmarksOpenMode: mode);
    await _prefs.setString(_bookmarksOpenModeKey, mode.name);
  }

  Future<void> setReplyComposerMode(ReplyComposerMode mode) async {
    if (state.replyComposerMode == mode) return;
    state = state.copyWith(replyComposerMode: mode);
    await _prefs.setString(_replyComposerModeKey, mode.name);
  }

  Future<void> setForceDisableMultipartUpload(bool value) async {
    await _prefs.setBool(UploadSettings.forceDisableMultipartKey, value);
    state = state.copyWith(forceDisableMultipartUpload: value);
  }

  Future<void> setMaxConcurrent(int value) async {
    final clamped = value.clamp(1, 10);
    state = state.copyWith(maxConcurrent: clamped);
    await _prefs.setInt(_maxConcurrentKey, clamped);
    RequestSchedulerConfig.maxConcurrent = clamped;
  }

  Future<void> setMaxPerWindow(int value) async {
    final clamped = value.clamp(2, 30);
    state = state.copyWith(maxPerWindow: clamped);
    await _prefs.setInt(_maxPerWindowKey, clamped);
    RequestSchedulerConfig.maxPerWindow = clamped;
  }

  Future<void> setWindowSeconds(int value) async {
    final clamped = value.clamp(1, 10);
    state = state.copyWith(windowSeconds: clamped);
    await _prefs.setInt(_windowSecondsKey, clamped);
    RequestSchedulerConfig.windowSeconds = clamped;
  }

  Future<void> setBottomSingleTapAction(NavTapAction action) async {
    state = state.copyWith(bottomSingleTapAction: action);
    await _prefs.setString(_bottomSingleTapActionKey, action.toStorageKey());
  }

  Future<void> setBottomDoubleTapAction(NavTapAction action) async {
    state = state.copyWith(bottomDoubleTapAction: action);
    await _prefs.setString(_bottomDoubleTapActionKey, action.toStorageKey());
  }

  /// 写入底栏 id 列表（顺序即显示顺序）。调用方负责校验。
  Future<void> setBottomNavIds(List<String> ids) async {
    state = state.copyWith(bottomNavIds: ids);
    await _prefs.setStringList(_bottomNavIdsKey, ids);
  }

  /// 底栏无字模式（仅手机底栏）
  Future<void> setBottomNavLabelless(bool enabled) async {
    state = state.copyWith(bottomNavLabelless: enabled);
    await _prefs.setBool(_bottomNavLabellessKey, enabled);
  }

  /// 底栏悬浮样式（仅手机底栏）
  Future<void> setBottomNavFloating(bool enabled) async {
    state = state.copyWith(bottomNavFloating: enabled);
    await _prefs.setBool(_bottomNavFloatingKey, enabled);
  }

  /// 所有玻璃组件共用；保留档位，关闭后再开启不会重置选择。
  Future<void> setGlassEnabled(bool enabled) async {
    state = state.copyWith(glassEnabled: enabled);
    await _prefs.setBool(_glassEnabledKey, enabled);
  }

  Future<void> setGlassEffectLevel(GlassEffectLevel level) async {
    state = state.copyWith(glassEffectLevel: level);
    await _prefs.setString(_glassEffectLevelKey, level.name);
  }

  /// 设置 Android 屏幕刷新率偏好（0 = auto，其它为目标刷新率整数）。
  /// 实际生效由调用方在写入后调用 FlutterDisplayMode.setPreferredMode 完成。
  Future<void> setDisplayModeRefreshRate(int rate) async {
    if (state.displayModeRefreshRate == rate) return;
    state = state.copyWith(displayModeRefreshRate: rate);
    await _prefs.setInt(_displayModeRefreshRateKey, rate);
  }

  Future<void> setProgressGesturesEnabled(bool enabled) async {
    if (state.progressGesturesEnabled == enabled) return;
    state = state.copyWith(progressGesturesEnabled: enabled);
    await _prefs.setBool(_progressGesturesEnabledKey, enabled);
  }

  Future<void> setProgressGestureSwipeUp(ProgressGestureAction action) async {
    if (state.progressGestureSwipeUp == action) return;
    state = state.copyWith(progressGestureSwipeUp: action);
    await _prefs.setString(_progressGestureSwipeUpKey, action.name);
  }

  Future<void> setProgressGestureLongPressEnabled(bool enabled) async {
    if (state.progressGestureLongPressEnabled == enabled) return;
    state = state.copyWith(progressGestureLongPressEnabled: enabled);
    await _prefs.setBool(_progressGestureLongPressEnabledKey, enabled);
  }

  Future<void> setProgressGestureMenuActions(
    List<ProgressGestureAction> actions,
  ) async {
    final deduped = <ProgressGestureAction>[];
    for (final a in actions) {
      if (!deduped.contains(a)) deduped.add(a);
      if (deduped.length >= kProgressGestureMenuMax) break;
    }
    if (const ListEquality<ProgressGestureAction>().equals(
      state.progressGestureMenuActions,
      deduped,
    )) {
      return;
    }
    state = state.copyWith(progressGestureMenuActions: deduped);
    await _prefs.setStringList(
      _progressGestureMenuActionsKey,
      deduped.map((e) => e.name).toList(),
    );
  }

  Future<void> resetProgressGestureMenuActions() async {
    await setProgressGestureMenuActions(_defaultProgressGestureMenu);
  }

  /// 按用户顺序保存富文本工具栏固定工具。
  Future<void> setRichToolbarTools(List<String> ids) async {
    final deduped = ids.toSet().toList();
    if (const ListEquality<String>().equals(state.richToolbarTools, deduped)) {
      return;
    }
    state = state.copyWith(richToolbarTools: deduped);
    await _prefs.setStringList(_richToolbarToolsKey, deduped);
  }

  /// 按用户顺序保存源码工具栏固定工具。
  Future<void> setEditorToolbarTools(List<String> ids) async {
    final deduped = ids.toSet().toList();
    if (const ListEquality<String>().equals(
      state.editorToolbarTools,
      deduped,
    )) {
      return;
    }
    state = state.copyWith(editorToolbarTools: deduped);
    await _prefs.setStringList(_editorToolbarToolsKey, deduped);
  }

  /// 看图页免点按钮直接划选文字开关
  Future<void> setImageDirectTextSelect(bool enabled) async {
    if (state.imageDirectTextSelect == enabled) return;
    state = state.copyWith(imageDirectTextSelect: enabled);
    await _prefs.setBool(_imageDirectTextSelectKey, enabled);
  }

  /// 图片文字识别引擎偏好（macOS / iOS 可在系统 Vision 与离线 PP-OCR 之间切换）
  Future<void> setOcrEngine(OcrEnginePreference engine) async {
    if (state.ocrEngine == engine) return;
    state = state.copyWith(ocrEngine: engine);
    await _prefs.setString(_ocrEngineKey, engine.name);
  }

  void _syncSchedulerConfig() {
    RequestSchedulerConfig.maxConcurrent = state.maxConcurrent;
    RequestSchedulerConfig.maxPerWindow = state.maxPerWindow;
    RequestSchedulerConfig.windowSeconds = state.windowSeconds;
  }

  /// 当前竖屏锁定状态（供视频播放器等无法访问 ref 的组件使用）
  static bool isPortraitLocked = false;

  /// 恢复方向锁定设置
  /// 视频退出全屏后调用，重新应用竖屏锁定
  static Future<void> restoreOrientationLock() async {
    if (isPortraitLocked) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
    }
  }
}

final preferencesProvider =
    StateNotifierProvider<PreferencesNotifier, AppPreferences>((ref) {
      final prefs = ref.watch(sharedPreferencesProvider);
      return PreferencesNotifier(prefs);
    });

ProgressGestureAction _readGestureAction(
  String? raw,
  ProgressGestureAction fallback,
) {
  if (raw == null) return fallback;
  for (final a in ProgressGestureAction.values) {
    if (a.name == raw) return a;
  }
  return fallback;
}

List<ProgressGestureAction> _readGestureMenuActions(List<String>? raw) {
  if (raw == null) return _defaultProgressGestureMenu;
  final out = <ProgressGestureAction>[];
  for (final name in raw) {
    for (final a in ProgressGestureAction.values) {
      if (a.name == name && !out.contains(a)) {
        out.add(a);
        break;
      }
    }
    if (out.length >= kProgressGestureMenuMax) break;
  }
  return out;
}
