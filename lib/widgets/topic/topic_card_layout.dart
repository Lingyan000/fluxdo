import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/category.dart';
import '../../models/search_result.dart';
import '../../models/topic.dart';
import '../../models/topic_card_style.dart';
import '../../services/emoji_handler.dart';
import '../../utils/color_utils.dart';
import '../../utils/number_utils.dart';
import '../../utils/time_utils.dart';
import '../../theme/app_colors.dart';
import '../../theme/style_decorations.dart';
import '../../theme/theme_style.dart';
import 'topic_card_appearance.dart';

/// 话题自绘卡的排版产物:一张卡全部文本的 [ui.Paragraph] 成品 + 几何。
///
/// ## 为什么存在(与 widget 卡的本质区别)
///
/// widget 版话题卡挂载 = 新建百级组件树 + ~10 个文本块各自创建段落并
/// 排版,单卡 7~13ms;快滚双卡同帧必超 8.3ms 预算 —— 边角优化砍尽后,
/// 剩余成本就是"每次挂载重建对象机器"这个结构本身。
///
/// 本类把一张卡的**所有**排版与几何在首次进屏时一次算死,挂载帧只剩
/// "把成品画上去"(单卡 1~2ms)。这是 RecyclerView"cell 复用 + bind"
/// 的 Flutter 等价物:复用的不是视图,是排版结果。
///
/// ## 三种形态
///
/// - 普通话题卡([obtain]):标题(含状态图标/emoji)+ 摘要 + 头像行,
///   书签色带可选 —— 首页/书签/历史/个人页共用
/// - 私信卡([obtain] `messageStyle: true`):Gmail 式,发件人置顶,
///   主题次行
/// - 搜索卡([obtainSearch]):标题/摘要带高亮段,右上 AI 标记与楼层
///   徽章
///
/// ## 缓存与失效
///
/// 全局 LRU(上限 [cacheCap]):键 = 调用方身份串;版本戳含数据实例
/// 恒等/宽度/主题/统计可用宽等 —— 任一变化即重排。已知行为差异:
/// 相对时间是排版期快照,不随分钟自刷(widget 版每卡挂 Timer 自刷,
/// 正是要消灭的常驻成本;列表刷新/数据换代即更新)。
class TopicCardLayout {
  TopicCardLayout._(this.key, IconThemeData iconTheme)
    : _iconVariations = appIconFontVariations(
        appIconThemeDefaults.merge(iconTheme),
      );

  final List<ui.FontVariation> _iconVariations;

  final String key;

  // ── 排版成品(挂载帧直接 canvas.drawParagraph)─────────────────
  ui.Paragraph? band; // 色带行(书签名/提醒),null = 无色带
  ui.Paragraph? title; // 标题(普通卡)/ 主题行(私信卡)
  ui.Paragraph? excerpt; // 摘要/blurb,null = 无
  ui.Paragraph? author; // 署名(普通)/ 发件人(私信)
  ui.Paragraph? time; // 相对时间(单行)
  ui.Paragraph? catTags; // 分类名+标签行,null = 无
  ui.Paragraph? stats; // 统计簇文本(图标另列)

  /// 标题内嵌 emoji:占位矩形(相对标题段落原点)+ 图片 URL
  final List<(Rect, String)> titleEmojis = [];

  /// 摘要/blurb 内嵌 emoji:占位矩形(相对摘要段落原点)+ 图片 URL
  final List<(Rect, String)> excerptEmojis = [];

  /// 段落内嵌图标(placeholder 行中线对齐,与 WidgetSpan(Icon) 同构;
  /// 直排字形会坐在基线上偏高):占位矩形 + 单字形小段落
  final List<(Rect, ui.Paragraph)> titleIcons = [];
  final List<(Rect, ui.Paragraph)> bandIcons = [];
  final List<(Rect, ui.Paragraph)> statsIcons = [];

  /// 通用装饰通道:圆角填充(徽章底/楼层 chip 底)与绝对定位小段落
  /// (徽章数字/AI 图标),渲染层顺序遍历直画
  final List<(RSuperellipse, Color)> extraFills = [];
  final List<(Offset, ui.Paragraph)> extraTexts = [];

  // ── 几何 ────────────────────────────────────────────────────
  /// 是否存在色带(独立于 [band] 段落实例,确保缓存复用已释放布局重挂载时
  /// build 期仍能正确判断是否需要外层圆角裁剪)。
  bool hasBand = false;
  double bandHeight = 0;
  double cardHeight = 0; // 含底部 8px 卡间距
  Rect avatarRect = Rect.zero;
  Offset titleOffset = Offset.zero;
  Offset excerptOffset = Offset.zero;
  Offset authorOffset = Offset.zero;
  Offset timeOffset = Offset.zero;
  Offset catTagsOffset = Offset.zero;
  Offset statsOffset = Offset.zero;
  Offset bandTextOffset = Offset.zero;

  Color? categoryDotColor;
  Rect categoryDotRect = Rect.zero;

  Color bandColor = Colors.transparent;
  Color cardColor = Colors.transparent;
  String? avatarUrl;

  /// 动画头像原件 URL(gif 全文件),仅动态头像开关开启且用户有动图时
  /// 非空。画布不消费它 —— 由 PaintedTopicCard 挂播放 overlay;
  /// [avatarUrl] 恒为静态模板小图,保证首帧秒出
  String? animatedAvatarUrl;

  /// 无障碍标签(自绘卡不产生语义子树,整卡一条)
  String semanticsLabel = '';

  Object? _stamp;

  /// 当前排版宽;-1 = 未排。宽度不进 stamp:调用方 build 期只能拿到
  /// 视口估算宽(桌面双栏/分屏下与列表格子的真实宽不同,估错 = 右对
  /// 齐元素画出卡外、标题错误折行),真实宽由渲染对象在布局期经
  /// [ensureWidth] 提供,排版自我纠正并按宽缓存,后续帧零成本。
  double layoutWidth = -1;
  void Function(double width)? _doLayout;
  String? _lastTimeStr;
  String Function()? _resolveTimeStr;

  /// 原地重排代数:每次 [refreshTime] 实际产生时间变化并重排后 +1。
  /// 渲染对象据此感知 "同一 layout 实例内容变了"(identical 判不出),触发重布局。
  int revision = 0;

  /// 在屏持有者计数(如挂载中的渲染对象)。
  ///
  /// 计数 > 0 时缓存淘汰 / 覆写 / [evictAll] / [dispose] 只打标延后,
  /// 等最后一个持有者 [release] 时再真正释放内部全部 [ui.Paragraph],
  /// 避免正在屏幕绘制的渲染对象出现 Use-After-Free。
  int _refCount = 0;
  bool _pendingDispose = false;
  bool _disposed = false;

  /// 是否已完成全部原生 [ui.Paragraph] 资源的释放。
  bool get isDisposed => _disposed;

  /// 测试诊断:当前活跃持有者计数。
  @visibleForTesting
  int get debugRefCount => _refCount;

  /// 测试诊断:当前全局缓存条目数。
  @visibleForTesting
  static int get debugCacheLength => _cache.length;

  /// 测试用:覆写时间求值闭包以确定性验证 [refreshTime] 原地重排。
  @visibleForTesting
  void debugOverrideTimeResolverForTesting(String Function() resolver) {
    _resolveTimeStr = resolver;
  }

  static final Set<void Function(TopicCardLayout)>
  _beforeParagraphDisposeListeners = {};

  /// 注册段落即将释放前的同步回调(供字形预烤器在释放前清空待录制队列,
  /// 避免异步光栅线程访问已释放的 [ui.Paragraph])。
  static void addBeforeParagraphDisposeListener(
    void Function(TopicCardLayout layout) listener,
  ) {
    _beforeParagraphDisposeListeners.add(listener);
  }

  /// 移除通过 [addBeforeParagraphDisposeListener] 注册的回调。
  static void removeBeforeParagraphDisposeListener(
    void Function(TopicCardLayout layout) listener,
  ) {
    _beforeParagraphDisposeListeners.remove(listener);
  }

  static void _notifyBeforeParagraphDispose(TopicCardLayout layout) {
    if (_beforeParagraphDisposeListeners.isEmpty) return;
    for (final listener in _beforeParagraphDisposeListeners.toList()) {
      listener(layout);
    }
  }

  /// 声明开始持有本排版实例(须与 [release] 成对调用)。
  ///
  /// 若本实例离屏期间已被缓存逐出并释放了底层 [ui.Paragraph](例如列表页的
  /// Widget 缓存跨卸载复用同一实例),此处会按上次有效排版宽原地重建原生段落
  /// 并递增持有计数;同时保留待释放标记,下次归零卸载时仍会立即释放原生堆。
  void acquire() {
    if (_disposed) {
      _revive();
    }
    _refCount++;
  }

  void _revive() {
    final relayout = _doLayout;
    if (relayout == null) return;
    relayout(layoutWidth >= 40 ? layoutWidth : 360);
    _disposed = false;
    revision++;
  }

  /// 归还持有权;若本实例已离队/待释放且无其余持有者,立即释放全部原生段落。
  void release() {
    if (_refCount > 0) {
      _refCount--;
    }
    _disposeIfIdle();
  }

  /// 集中释放内部全部原生 [ui.Paragraph] 资源(安全幂等)。
  ///
  /// 若当前仍有活跃持有者(例如在屏渲染对象),会推迟到最后一个持有者
  /// [release] 后释放;若仍在全局缓存中,会同步移出缓存防止后续命中已释放实例。
  void dispose() {
    if (identical(_cache[key], this)) {
      _cache.remove(key);
    }
    _pendingDispose = true;
    _disposeIfIdle();
  }

  void _evictFromCache() {
    _pendingDispose = true;
    _disposeIfIdle();
  }

  void _disposeIfIdle() {
    if (_disposed || !_pendingDispose || _refCount > 0) return;
    _disposed = true;
    _disposeParagraphs();
  }

  bool get _hasAnyParagraph =>
      band != null ||
      title != null ||
      excerpt != null ||
      author != null ||
      time != null ||
      catTags != null ||
      stats != null ||
      titleIcons.isNotEmpty ||
      bandIcons.isNotEmpty ||
      statsIcons.isNotEmpty ||
      extraTexts.isNotEmpty;

  /// 释放当前持有的全部原生 [ui.Paragraph] 字段与列表元素。
  void _disposeParagraphs() {
    if (!_hasAnyParagraph) return;
    _notifyBeforeParagraphDispose(this);
    band?.dispose();
    band = null;
    title?.dispose();
    title = null;
    excerpt?.dispose();
    excerpt = null;
    author?.dispose();
    author = null;
    time?.dispose();
    time = null;
    catTags?.dispose();
    catTags = null;
    stats?.dispose();
    stats = null;
    for (final (_, p) in titleIcons) {
      p.dispose();
    }
    titleIcons.clear();
    for (final (_, p) in bandIcons) {
      p.dispose();
    }
    bandIcons.clear();
    for (final (_, p) in statsIcons) {
      p.dispose();
    }
    statsIcons.clear();
    for (final (_, p) in extraTexts) {
      p.dispose();
    }
    extraTexts.clear();
  }

  /// 布局期宽度纠正:与当前排版宽差 >0.5px 才重排(重排 ≈1.5~2.5ms,
  /// 只发生在首次拿到真实宽/窗口改宽的那一帧)。
  void ensureWidth(double width) {
    if (_disposed) return;
    final relayout = _doLayout;
    if (relayout == null) return;
    if ((width - layoutWidth).abs() <= 0.5) return;
    relayout(width);
  }

  /// 分钟心跳的在屏原地刷新:先求值最新相对时间串,若展示文案未变化
  /// (例如超过 1 小时的帖子仍显示 "3天前")则直接跳过,不做整卡重排。
  /// 返回 true 表示时间文案确实变化并已完成重排。
  bool refreshTime() {
    if (_disposed) return false;
    final relayout = _doLayout;
    if (relayout == null || layoutWidth <= 0) return false;
    final resolveTime = _resolveTimeStr;
    if (resolveTime != null && resolveTime() == _lastTimeStr) {
      return false;
    }
    relayout(layoutWidth);
    revision++;
    return true;
  }

  static final Map<String, TopicCardLayout> _cache = {};
  static const int cacheCap = 500;

  /// 全量排版累计次数(含宽度纠偏重排):预热层用前后差值区分
  /// 命中(O(1) 免费)与 miss(真付了排版成本),按 miss 计预算;
  /// 也可作性能诊断口径(挂载帧该值增长 = 预热漏了)。
  static int layoutBuildCount = 0;

  /// 存入缓存(替换旧实例)并按需 LRU。**内容变化必产出新实例**:
  /// PaintedTopicCard 的渲染对象用 identical 判断是否重绘,若复用同一
  /// 实例做原地重排,identical 恒 true → 已读等状态更新画不出来
  /// (需滑出销毁再滑回新建才生效)。让实例 identity == 内容 identity,
  /// 命中缓存=真没变(同实例,不重绘),stamp 变=新实例(重绘)。
  static void _put(String identity, TopicCardLayout layout) {
    final replaced = _cache.remove(identity);
    if (replaced != null && !identical(replaced, layout)) {
      replaced._evictFromCache();
    }
    if (_cache.length >= cacheCap) {
      // 简易 LRU:满了清一半(重排成本低,不值得维护链表)
      final keys = _cache.keys.take(_cache.length ~/ 2).toList();
      for (final k in keys) {
        _cache.remove(k)?._evictFromCache();
      }
    }
    _cache[identity] = layout;
  }

  /// 环境级失效(主题/字号变化时可由页面调用;逐卡 stamp 也会兜住)
  static void evictAll() {
    if (_cache.isEmpty) return;
    final evicted = _cache.values.toList();
    _cache.clear();
    for (final layout in evicted) {
      layout._evictFromCache();
    }
  }

  /// 话题卡排版依赖的主题值指纹。
  ///
  /// 不能用 `identityHashCode(theme)`:`Theme.of(context)` 的本地化缓存
  /// 容量有限,其他页面创建局部 `ThemeData` 后可能把根主题挤出,导致返回
  /// 内容相同但身份全新的对象,触发整屏话题卡无故重排。
  static Object themeSignature(ThemeData theme) => (
    theme.brightness,
    theme.colorScheme,
    theme.textTheme.bodyMedium,
    theme.extension<ThemeStyle>()?.detail == DetailStyle.editorial
        ? theme.textTheme.titleMedium
        : null,
    theme.textTheme.labelSmall,
    theme.cardTheme.color,
    theme.extension<ThemeStyle>()?.detail,
    theme.iconTheme,
    theme.appColors.green,
  );

  /// 话题卡(普通 / 私信):取/建排版。命中 O(1);miss 全量排版
  /// ≈1.5~2.5ms,只发生在数据首达或环境变化后首次进屏。
  static TopicCardLayout obtain({
    required String identity,
    required Topic topic,
    required double width, // 卡总宽(含 12px 内边距,不含页边距)
    required ThemeData theme,
    required Category? category,
    required String Function(String name) emojiUrlOf,
    double statsAvailableWidth = 460,
    bool messageStyle = false,
    String? excerptText,
    bool bandPinned = false,
    String? bandPinnedLabel,
    String? bandName,
    String? bandReminder,
    bool bandExpired = false,
    TopicCardStyle? style,
  }) {
    // 私信卡不受话题卡自定义样式影响:强制回默认。列表调用方不传
    // style 时直读全局快照(预览页显式传草稿值)
    final effStyle = messageStyle
        ? TopicCardStyle.defaults
        : (style ?? TopicCardStyleScope.current);
    final initialTimeStr = TimeUtils.formatRelativeTime(topic.lastPostedAt);
    final stamp = (
      identityHashCode(topic),
      themeSignature(theme),
      statsAvailableWidth,
      messageStyle,
      bandPinned,
      bandPinnedLabel,
      bandExpired,
      identityHashCode(category),
      initialTimeStr, // 按实际时间文案失效:文案不变的旧帖跨分钟继续命中
      effStyle, // 值语义 ==:改样式设置即重排
    );
    final cached = _cache[identity];
    if (cached != null && cached._stamp == stamp && !cached._disposed) {
      // 命中移至队尾(真 LRU),避免刚取用的热项滞留队头在同帧内被半清误淘汰
      _cache.remove(identity);
      _cache[identity] = cached;
      return cached;
    }
    final layout = TopicCardLayout._(identity, theme.iconTheme).._stamp = stamp;
    layout._resolveTimeStr = () =>
        TimeUtils.formatRelativeTime(topic.lastPostedAt);

    final isUnread = topic.unseen || topic.unread > 0;
    final isFullyRead =
        !topic.unseen && topic.unread == 0 && topic.lastReadPostNumber != null;
    final authorName = topic.posters.isNotEmpty
        ? (topic.posters.first.user?.displayName ?? '')
        : (topic.lastPosterUsername ?? '');

    final titleSegments = [(topic.title, false)];
    final titleIconSpecs = _titleIcons(
      theme,
      closed: topic.closed,
      hasAcceptedAnswer: topic.hasAcceptedAnswer,
      canHaveAnswer: topic.canHaveAnswer,
      isFullyRead: isFullyRead,
    );

    layout._doLayout = (w) => layout._layoutCore(
      width: w,
      theme: theme,
      messageStyle: messageStyle,
      titleSegments: titleSegments,
      titleIconSpecs: titleIconSpecs,
      parseEmoji: true,
      emojiUrlOf: emojiUrlOf,
      isUnread: isUnread,
      isFullyRead: isFullyRead,
      unreadCount: topic.unread,
      unseen: topic.unseen,
      authorName: authorName,
      authorBold: !isFullyRead,
      timeStr: layout._resolveTimeStr!(),
      timeHighlight: isUnread,
      excerptText: excerptText,
      category: category,
      tags: topic.tags,
      statsAvailableWidth: statsAvailableWidth,
      views: topic.views,
      likeCount: topic.likeCount,
      replies: (topic.postsCount - 1).clamp(0, 999999),
      heatColor: _replyHeatColor(topic),
      bandPinned: bandPinned,
      bandPinnedLabel: bandPinnedLabel,
      bandName: bandName,
      bandReminder: bandReminder,
      bandExpired: bandExpired,
      // 画布首帧恒用静态模板小图(几 KB 秒出);gif 原件(几百 KB~MB)
      // 只在开关开启时单独带出,供播放 overlay 消费 —— 把原件喂进
      // 静态首帧管线会整卡等一次大文件下载("动图用户头像加载慢")
      avatarUrlValue: topic.posters.isNotEmpty
          ? topic.posters.first.user?.getAvatarUrl(size: 128)
          : null,
      animatedAvatarUrlValue:
          effStyle.animatedAvatar && topic.posters.isNotEmpty
          ? topic.posters.first.user?.animatedAvatarUrl
          : null,
      titleRightChips: const [],
      style: effStyle,
    );
    layout._doLayout!(width);
    _put(identity, layout);
    return layout;
  }

  /// 搜索结果卡:标题/摘要带高亮段,右上 AI 标记与 #楼层 徽章。
  static TopicCardLayout obtainSearch({
    required String identity,
    required SearchPost post,
    required double width,
    required ThemeData theme,
    required Category? category,
    required String Function(String name) emojiUrlOf,
    double statsAvailableWidth = 460,
  }) {
    final style = TopicCardStyleScope.current;
    final initialTimeStr = TimeUtils.formatRelativeTime(post.createdAt);
    final stamp = (
      identityHashCode(post),
      style,
      themeSignature(theme),
      statsAvailableWidth,
      identityHashCode(category),
      initialTimeStr,
    );
    final cached = _cache[identity];
    if (cached != null && cached._stamp == stamp && !cached._disposed) {
      // 命中移至队尾(真 LRU),避免刚取用的热项滞留队头在同帧内被半清误淘汰
      _cache.remove(identity);
      _cache[identity] = cached;
      return cached;
    }
    final layout = TopicCardLayout._(identity, theme.iconTheme).._stamp = stamp;
    layout._resolveTimeStr = () => TimeUtils.formatRelativeTime(post.createdAt);

    final topic = post.topic;
    final titleIconSpecs = _titleIcons(
      theme,
      closed: topic?.closed == true,
      hasAcceptedAnswer: topic?.hasAcceptedAnswer == true,
      archived: topic?.archived == true,
    );

    // 标题分段:有 headline 用高亮解析,否则原题
    final titleSegments = topic == null
        ? [('', false)]
        : (post.topicTitleHeadline != null &&
                  post.topicTitleHeadline!.isNotEmpty
              ? parseSearchHighlights(post.topicTitleHeadline!)
              : [(topic.title, false)]);

    layout._doLayout = (w) => layout._layoutCore(
      width: w,
      theme: theme,
      messageStyle: false,
      titleSegments: titleSegments,
      titleIconSpecs: titleIconSpecs,
      parseEmoji: true,
      emojiUrlOf: emojiUrlOf,
      isUnread: false,
      isFullyRead: false,
      unreadCount: 0,
      unseen: false,
      authorName: post.username,
      authorBold: true,
      timeStr: layout._resolveTimeStr!(),
      timeHighlight: false,
      excerptText: null,
      excerptSegments: post.blurb.isNotEmpty
          ? parseSearchHighlights(post.blurb)
          : null,
      category: category,
      tags: topic?.tags ?? const [],
      statsAvailableWidth: statsAvailableWidth,
      views: topic?.views ?? 0,
      likeCount: post.likeCount,
      replies: topic != null ? (topic.postsCount - 1).clamp(0, 999999) : 0,
      heatColor: null,
      bandPinned: false,
      bandPinnedLabel: null,
      bandName: null,
      bandReminder: null,
      bandExpired: false,
      avatarUrlValue: post.avatarTemplate.isEmpty
          ? null
          : post.getAvatarUrl(size: 128),
      titleRightChips: [
        if (post.isAiGenerated) (_ChipKind.aiIcon, ''),
        if (post.postNumber > 1) (_ChipKind.badge, '#${post.postNumber}'),
      ],
      style: style,
    );
    layout._doLayout!(width);
    _put(identity, layout);
    return layout;
  }

  // ─────────────────────────────────────────────────────────────

  static List<(IconData, Color)> _titleIcons(
    ThemeData theme, {
    required bool closed,
    required bool hasAcceptedAnswer,
    bool canHaveAnswer = false,
    bool isFullyRead = false,
    bool archived = false,
  }) {
    final scheme = theme.colorScheme;
    return [
      if (closed)
        (
          Symbols.lock_rounded,
          isFullyRead
              ? scheme.onSurfaceVariant.withValues(alpha: 0.75)
              : scheme.onSurface,
        ),
      if (hasAcceptedAnswer)
        (
          Symbols.check_box_rounded,
          isFullyRead
              ? theme.appColors.green.withValues(alpha: 0.5)
              : theme.appColors.green,
        )
      else if (canHaveAnswer)
        (Symbols.check_box_outline_blank_rounded, scheme.outline),
      if (archived) (Symbols.archive_rounded, scheme.onSurfaceVariant),
    ];
  }

  static ui.ParagraphStyle _pStyle({
    required double fontSize,
    FontWeight? weight,
    double? height,
    int maxLines = 1,
  }) {
    return ui.ParagraphStyle(
      maxLines: maxLines,
      ellipsis: '…',
      fontSize: fontSize,
      fontWeight: weight,
      height: height,
    );
  }

  static ui.TextStyle _tStyle(
    TextStyle base, {
    Color? color,
    double? fontSize,
    FontWeight? weight,
    double? height,
    Color? background,
  }) {
    return ui.TextStyle(
      color: color ?? base.color,
      fontSize: fontSize ?? base.fontSize,
      fontWeight: weight ?? base.fontWeight,
      fontFamily: base.fontFamily,
      fontFamilyFallback: base.fontFamilyFallback,
      fontFeatures: base.fontFeatures,
      height: height,
      background: background == null ? null : (Paint()..color = background),
    );
  }

  /// 图标字体的真实注册名:widget 层 TextStyle(package:) 会把字体名
  /// 拼成 `packages/<pkg>/<family>`,dart:ui 的 TextStyle 没有 package
  /// 参数,必须手动拼 —— 裸 family 引擎查不到,画出来是豆腐块
  static String _iconFontFamily(IconData icon) {
    final pkg = icon.fontPackage;
    return pkg == null ? icon.fontFamily! : 'packages/$pkg/${icon.fontFamily}';
  }

  /// 单字形图标小段落(排版期构建一次,绘制期直接画)
  ui.Paragraph _iconParagraph(IconData icon, double size, Color color) {
    final b = ui.ParagraphBuilder(_pStyle(fontSize: size, maxLines: 1))
      ..pushStyle(
        ui.TextStyle(
          color: color,
          fontFamily: _iconFontFamily(icon),
          fontVariations: _iconVariations,
          fontSize: size,
          height: 1.0,
        ),
      )
      ..addText(String.fromCharCode(icon.codePoint));
    return b.build()..layout(ui.ParagraphConstraints(width: size + 2));
  }

  // ── 核心排版(三形态共用)──────────────────────────────────────

  void _layoutCore({
    required double width,
    required ThemeData theme,
    required bool messageStyle,
    required List<(String, bool)> titleSegments,
    required List<(IconData, Color)> titleIconSpecs,
    required bool parseEmoji,
    required String Function(String name) emojiUrlOf,
    required bool isUnread,
    required bool isFullyRead,
    required int unreadCount,
    required bool unseen,
    required String authorName,
    required bool authorBold,
    required String timeStr,
    required bool timeHighlight,
    required String? excerptText,
    List<(String, bool)>? excerptSegments,
    required Category? category,
    required List<Tag> tags,
    required double statsAvailableWidth,
    required int views,
    required int likeCount,
    required int replies,
    required Color? heatColor,
    required bool bandPinned,
    required String? bandPinnedLabel,
    required String? bandName,
    required String? bandReminder,
    required bool bandExpired,
    required String? avatarUrlValue,
    String? animatedAvatarUrlValue,
    required List<(_ChipKind, String)> titleRightChips,
    required TopicCardStyle style,
  }) {
    layoutBuildCount++;
    _lastTimeStr = timeStr;
    final scheme = theme.colorScheme;
    final detail = theme.extension<ThemeStyle>()?.detail ?? DetailStyle.plain;
    final dial = detail == DetailStyle.dial;
    final editorial = !messageStyle && detail == DetailStyle.editorial;
    final baseText = theme.textTheme.bodyMedium ?? const TextStyle();
    final labelSmall = theme.textTheme.labelSmall ?? const TextStyle();
    const hPad = 12.0;
    final innerWidth = width - hPad * 2;
    layoutWidth = width;

    // 头像布局:inline = 头像在元信息行内(32);column = 头像独占
    // 左列(40,与私信卡一致),标题/摘要/元信息统一从 contentX 起排
    final avatarCol =
        !messageStyle && style.avatarLayout == TopicCardAvatarLayout.column;
    const colAvatarD = 40.0;
    final contentX = avatarCol ? hPad + colAvatarD + 10 : hPad;
    final contentW = avatarCol ? innerWidth - colAvatarD - 10 : innerWidth;

    cardColor = theme.cardTheme.color ?? scheme.surface;
    // 原地重排(ensureWidth / refreshTime)前集中释放上一轮全部原生段落,
    // 防止旧 ui.Paragraph 滞留 Skia 堆。
    _disposeParagraphs();
    extraFills.clear();
    titleEmojis.clear();
    excerptEmojis.clear();

    final metaColor = scheme.onSurfaceVariant.withValues(
      alpha: isFullyRead ? 0.6 : 0.8,
    );

    // ── 色带 ────────────────────────────────────────────────
    band = null;
    bandHeight = 0;
    hasBand = bandPinned || bandName != null || bandReminder != null;
    if (hasBand) {
      final (strip, fg) = bookmarkBandColors(theme, expired: bandExpired);
      bandColor = strip;
      final b = ui.ParagraphBuilder(
        _pStyle(fontSize: 12, height: 1.3, maxLines: 1),
      )..pushStyle(_tStyle(baseText, color: fg, fontSize: 12, height: 1.3));
      final pendingIcons = <ui.Paragraph>[];
      void bandIcon(IconData icon) {
        b.addPlaceholder(13, 13, ui.PlaceholderAlignment.middle);
        pendingIcons.add(_iconParagraph(icon, 13, fg));
      }
      void appendSeparator() {
        b.pushStyle(ui.TextStyle(color: fg.withValues(alpha: 0.4)));
        b.addText('  ·  ');
        b.pop();
      }

      var hasSegment = false;
      if (bandPinned) {
        bandIcon(Symbols.keep_rounded);
        if (bandPinnedLabel != null && bandPinnedLabel.isNotEmpty) {
          b.addText(' $bandPinnedLabel');
        }
        hasSegment = true;
      }
      if (bandName != null) {
        if (hasSegment) appendSeparator();
        bandIcon(Symbols.bookmark_rounded);
        b.addText(' $bandName');
        hasSegment = true;
      }
      if (bandReminder != null) {
        if (hasSegment) appendSeparator();
        bandIcon(Symbols.alarm_rounded);
        b.addText(bandReminder);
      }
      band = b.build()..layout(ui.ParagraphConstraints(width: innerWidth));
      final iconBoxes = band!.getBoxesForPlaceholders();
      for (var i = 0; i < pendingIcons.length; i++) {
        if (i < iconBoxes.length) {
          bandIcons.add((iconBoxes[i].toRect(), pendingIcons[i]));
        } else {
          pendingIcons[i].dispose();
        }
      }
      bandHeight = band!.height + 10; // vertical 5×2
      bandTextOffset = Offset(hPad, 5);
    }

    // ── 未读槽位(徽章/蓝点)先测量,标题/发件人行给它留宽 ────────
    ui.Paragraph? unreadBadgeP;
    var unreadW = 0.0;
    if (unreadCount > 0) {
      final b =
          ui.ParagraphBuilder(
              _pStyle(fontSize: labelSmall.fontSize ?? 11, maxLines: 1),
            )
            ..pushStyle(
              _tStyle(
                labelSmall,
                color: dial ? scheme.primary : scheme.onPrimary,
                weight: dial ? FontWeight.w600 : FontWeight.w500,
              ),
            )
            ..addText('$unreadCount');
      unreadBadgeP = b.build()
        ..layout(const ui.ParagraphConstraints(width: 100));
      unreadW = unreadBadgeP.longestLine + 12 + 6; // 徽章体 + 间距 6
    } else if (unseen) {
      unreadW = 8 + 6;
    }

    // ── 统计簇(catTags 行右侧;先排才知道 catTags 可用宽)────────
    // 私信卡无统计簇:必须显式置空 —— statsOffset 只在普通卡分支
    // 赋值,私信分支不碰它;若 stats 非 null 会以默认 Offset.zero
    // 画在卡片左上角(自绘化时漏守卫的潜伏 bug)
    if (messageStyle) {
      stats = null;
    } else {
      _layoutStats(
        theme,
        statsAvailableWidth,
        isFullyRead,
        views: views,
        likeCount: likeCount,
        replies: replies,
        heatColor: heatColor,
        style: style,
      );
    }

    // ── 标题右侧 chips(搜索卡:AI 图标 / #楼层)────────────────
    var titleRightW = 0.0;
    final chipItems = <(_ChipKind, ui.Paragraph?)>[];
    for (final (kind, text) in titleRightChips) {
      if (kind == _ChipKind.aiIcon) {
        chipItems.add((kind, null));
        titleRightW += 14 + 6;
      } else {
        final b = ui.ParagraphBuilder(_pStyle(fontSize: 10, maxLines: 1))
          ..pushStyle(
            _tStyle(
              labelSmall,
              color: scheme.onSurfaceVariant,
              fontSize: 10,
              weight: FontWeight.w500,
            ),
          )
          ..addText(text);
        final p = b.build()..layout(const ui.ParagraphConstraints(width: 120));
        chipItems.add((kind, p));
        titleRightW += p.longestLine + 12 + 4;
      }
    }

    // ── 标题 / 私信主题行 ─────────────────────────────────────
    final titleColor = isFullyRead
        ? scheme.onSurfaceVariant.withValues(alpha: 0.75)
        : scheme.onSurface;
    // 私信主题行:小一档、w400/500、0.9 透明
    final subjectColor = isFullyRead
        ? scheme.onSurfaceVariant.withValues(alpha: 0.75)
        : scheme.onSurface.withValues(alpha: 0.9);
    final titleFontSize = messageStyle
        ? (baseText.fontSize ?? 14)
        : style.titleFontSize;
    final titleStyle = messageStyle
        ? baseText.copyWith(
            color: subjectColor,
            fontSize: titleFontSize,
            fontWeight: isFullyRead ? FontWeight.w400 : FontWeight.w500,
            height: 1.3,
          )
        : topicHeadline(
            theme,
            editorial: editorial,
            read: isFullyRead,
            fontSize: titleFontSize,
            color: titleColor,
          );

    final tb = ui.ParagraphBuilder(
      _pStyle(
        fontSize: titleFontSize,
        weight: titleStyle.fontWeight,
        height: titleStyle.height,
        maxLines: 2,
      ),
    )..pushStyle(_tStyle(titleStyle, height: titleStyle.height));
    final pendingTitleIcons = <ui.Paragraph>[];
    for (final (icon, color) in titleIconSpecs) {
      // 15px 图标 + 4px 右距(placeholder 宽 19 复刻 Padding(right:4))
      tb.addPlaceholder(19, 15, ui.PlaceholderAlignment.middle);
      pendingTitleIcons.add(_iconParagraph(icon, 15, color));
    }
    final emojiNames = <String>[];
    for (final (text, highlighted) in titleSegments) {
      if (highlighted) {
        tb.pushStyle(
          _tStyle(
            titleStyle,
            color: scheme.onPrimaryContainer,
            fontSize: titleFontSize,
            weight: FontWeight.w500,
            height: titleStyle.height,
            background: scheme.primaryContainer,
          ),
        );
        tb.addText(text);
        tb.pop();
      } else if (parseEmoji && text.contains(':')) {
        emojiNames.addAll(_addTextWithEmoji(tb, text, titleFontSize));
      } else {
        tb.addText(text);
      }
    }
    // 普通卡标题右侧要让出未读槽位宽;私信卡主题行满宽
    final titleAvailW = messageStyle
        ? innerWidth -
              50 // 头像 40 + 间距 10
        : contentW - (unreadW > 0 ? unreadW : 0) - titleRightW;
    title = tb.build()
      ..layout(ui.ParagraphConstraints(width: titleAvailW.clamp(40, width)));
    final phBoxes = title!.getBoxesForPlaceholders();
    for (var i = 0; i < phBoxes.length; i++) {
      final rect = phBoxes[i].toRect();
      if (i < pendingTitleIcons.length) {
        titleIcons.add((rect, pendingTitleIcons[i]));
      } else {
        final emojiIdx = i - pendingTitleIcons.length;
        if (emojiIdx < emojiNames.length) {
          titleEmojis.add((rect, emojiUrlOf(emojiNames[emojiIdx])));
        }
      }
    }
    for (var i = phBoxes.length; i < pendingTitleIcons.length; i++) {
      pendingTitleIcons[i].dispose();
    }

    // ── 摘要 / blurb ─────────────────────────────────────────
    excerpt = null;
    final excerptEmojiNames = <String>[];
    final exSegments =
        excerptSegments ??
        (excerptText != null && excerptText.isNotEmpty
            ? [(excerptText, false)]
            : null);
    if (exSegments != null) {
      final ex =
          ui.ParagraphBuilder(_pStyle(fontSize: 12, height: 1.4, maxLines: 2))
            ..pushStyle(
              _tStyle(
                baseText,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                fontSize: 12,
                height: 1.4,
              ),
            );
      for (final (text, highlighted) in exSegments) {
        if (highlighted) {
          ex.pushStyle(
            _tStyle(
              baseText,
              color: scheme.onPrimaryContainer,
              fontSize: 12,
              weight: FontWeight.w500,
              height: 1.4,
              background: scheme.primaryContainer,
            ),
          );
          ex.addText(text);
          ex.pop();
        } else if (parseEmoji && text.contains(':')) {
          // 摘要/blurb 由 cooked 还原,短代码是 cooked 已判定的表情
          excerptEmojiNames.addAll(
            _addTextWithEmoji(ex, text, 12, inline: true),
          );
        } else {
          ex.addText(text);
        }
      }
      final exW = messageStyle ? innerWidth - 50 : contentW;
      excerpt = ex.build()..layout(ui.ParagraphConstraints(width: exW));
      final exBoxes = excerpt!.getBoxesForPlaceholders();
      for (var i = 0; i < exBoxes.length && i < excerptEmojiNames.length; i++) {
        excerptEmojis.add((
          exBoxes[i].toRect(),
          emojiUrlOf(excerptEmojiNames[i]),
        ));
      }
    }

    // ── 署名(普通)/ 发件人(私信)与时间 ─────────────────────
    final authorFontSize = messageStyle ? 15.0 : (labelSmall.fontSize ?? 11);
    final authorWeight = messageStyle
        ? (isFullyRead ? FontWeight.w400 : FontWeight.w600)
        : (authorBold ? FontWeight.w600 : null);
    final authorColor = messageStyle
        ? (isFullyRead
              ? scheme.onSurfaceVariant.withValues(alpha: 0.75)
              : scheme.onSurface)
        : (isFullyRead ? metaColor : scheme.onSurface.withValues(alpha: 0.85));
    final tmb =
        ui.ParagraphBuilder(
            _pStyle(fontSize: labelSmall.fontSize ?? 11, maxLines: 1),
          )
          ..pushStyle(
            _tStyle(
              labelSmall,
              color: timeHighlight ? scheme.primary : metaColor,
            ),
          )
          ..addText(timeStr);
    // 时间是卡片骨架字段,恒定显示
    time = tmb.build()..layout(const ui.ParagraphConstraints(width: 200));

    final ab =
        ui.ParagraphBuilder(
            _pStyle(
              fontSize: authorFontSize,
              weight: authorWeight,
              maxLines: 1,
            ),
          )
          ..pushStyle(
            _tStyle(
              messageStyle ? baseText : labelSmall,
              color: authorColor,
              fontSize: authorFontSize,
              weight: authorWeight,
            ),
          )
          ..addText(authorName);

    // ── 分类 + 标签行(私信卡无此行;字段开关各自过滤)──────────
    catTags = null;
    categoryDotColor = null;
    final effCategory = category; // 分类是骨架字段,恒定显示
    final effTags = style.showTags ? tags : const <Tag>[];
    if (!messageStyle && (effCategory != null || effTags.isNotEmpty)) {
      final dimF = isFullyRead ? 0.55 : 1.0;
      final lineColor = metaColor.withValues(alpha: metaColor.a * dimF);
      final b = ui.ParagraphBuilder(
        _pStyle(fontSize: labelSmall.fontSize ?? 11, maxLines: 1),
      )..pushStyle(_tStyle(labelSmall, color: lineColor));
      var first = true;
      if (effCategory != null) {
        b.pushStyle(ui.TextStyle(fontWeight: FontWeight.w500));
        b.addText(effCategory.name);
        b.pop();
        first = false;
        var dot = ColorUtils.readableOn(
          ColorUtils.category(effCategory.color, theme),
          theme.brightness,
        );
        categoryDotColor = dot.withValues(alpha: dot.a * dimF);
      }
      for (final tag in effTags) {
        if (!first) b.addText('   ');
        first = false;
        b.pushStyle(
          ui.TextStyle(color: metaColor.withValues(alpha: 0.6 * dimF)),
        );
        b.addText('#');
        b.pop();
        b.addText(tag.name);
      }
      catTags = b.build();
    }

    // ── 纵向装配 ─────────────────────────────────────────────
    final vPad = topicVerticalPadding(editorial);
    var y = bandHeight + vPad;

    if (messageStyle) {
      // Gmail 式:头像 40 跨两行,右侧 发件人行 + 主题行
      const avatarD = 40.0;
      final rightX = hPad + avatarD + 10;
      final rightW = innerWidth - avatarD - 10;
      // 发件人行:发件人 … 时间 + 未读
      author = ab.build()
        ..layout(
          ui.ParagraphConstraints(
            width: (rightW - time!.longestLine - 8 - unreadW).clamp(20, rightW),
          ),
        );
      final row1H = author!.height;
      authorOffset = Offset(rightX, y);
      var rx = width - hPad;
      if (unreadW > 0) {
        rx = _placeUnread(
          unreadBadgeP,
          unseen,
          scheme,
          rx,
          y +
              (row1H - (unreadBadgeP != null ? unreadBadgeP.height + 4 : 8)) /
                  2,
          detail: detail,
        );
        rx -= 6;
      }
      timeOffset = Offset(
        rx - time!.longestLine,
        y + (row1H - time!.height) / 2,
      );
      y += row1H + 2;
      titleOffset = Offset(rightX, y);
      y += title!.height;
      if (excerpt != null) {
        y += 2;
        excerptOffset = Offset(rightX, y);
        y += excerpt!.height;
      }
      final contentH = y - (bandHeight + vPad);
      final rowH = contentH > avatarD ? contentH : avatarD;
      avatarRect = Rect.fromLTWH(
        hPad,
        bandHeight + vPad + (rowH - avatarD) / 2,
        avatarD,
        avatarD,
      );
      cardHeight = bandHeight + vPad + rowH + vPad + 8;
      // 私信卡分支不绘制 titleRightChips,若有预构建段落须及时释放
      for (final (_, p) in chipItems) {
        p?.dispose();
      }
    } else {
      // 普通卡:标题(+右侧未读/chips)→ 摘要 → 元信息行
      titleOffset = Offset(contentX, y);
      // 未读槽位钉标题行右上
      final rx = width - hPad;
      if (unreadW > 0) {
        _placeUnread(
          unreadBadgeP,
          unseen,
          scheme,
          rx,
          unreadCount > 0 ? y : y + 5,
          detail: detail,
        );
      }
      // 搜索卡右上 chips(AI 图标 / #楼层)
      var chipX = width - hPad;
      for (var i = chipItems.length - 1; i >= 0; i--) {
        final (kind, p) = chipItems[i];
        if (kind == _ChipKind.aiIcon) {
          chipX -= 14;
          extraTexts.add((
            Offset(chipX, y + 2),
            _iconParagraph(Symbols.auto_awesome_rounded, 14, scheme.tertiary),
          ));
          chipX -= 6;
        } else if (p != null) {
          final w = p.longestLine + 12;
          final h = p.height + 4;
          chipX -= w;
          extraFills.add((
            RSuperellipse.fromRectAndRadius(
              Rect.fromLTWH(chipX, y + 1, w, h),
              UiShapes.current.radius(10),
            ),
            scheme.surfaceContainerHighest,
          ));
          extraTexts.add((Offset(chipX + 6, y + 3), p));
          chipX -= 4;
        }
      }
      y += title!.height;
      if (excerpt != null) {
        y += 4;
        excerptOffset = Offset(contentX, y);
        y += excerpt!.height;
      }
      // 元信息行:inline = 头像 32 在行内;column = 头像已独占左列,
      // 元信息不再让头像占位。
      // 动态布局:author 与 catTags 同为左侧信息块,双双在场才分两行
      // (署名+时间 / 分类标签+统计);任一缺席(字段开关或数据缺失)
      // 则剩余字段合并单行 [左块 … 统计 时间],行随内容收缩
      const avatarD = 32.0;
      final rightX = avatarCol ? contentX : hPad + avatarD + 8;
      final metaWidth = avatarCol ? contentW : innerWidth - avatarD - 8;
      author = (style.showAuthor && authorName.isNotEmpty) ? ab.build() : null;
      final twoRows = author != null && catTags != null;
      final timeW = time == null ? 0.0 : time!.longestLine + 8;
      final statsW = stats == null ? 0.0 : stats!.longestLine + 8;
      final dotSpace = categoryDotColor != null ? 12.0 : 0.0;
      final double firstH;
      final double secondH;
      if (twoRows) {
        author!.layout(
          ui.ParagraphConstraints(
            width: (metaWidth - timeW).clamp(20, metaWidth),
          ),
        );
        catTags!.layout(
          ui.ParagraphConstraints(
            width: (metaWidth - dotSpace - statsW).clamp(20, metaWidth),
          ),
        );
        firstH = author!.height;
        secondH = catTags!.height;
      } else {
        // 单行:右侧簇 [统计 10 时间],整簇与左块间留 8
        var rightReserve =
            (stats?.longestLine ?? 0.0) + (time?.longestLine ?? 0.0);
        if (stats != null && time != null) rightReserve += 10;
        if (rightReserve > 0) rightReserve += 8;
        final leftPara = author ?? catTags;
        leftPara?.layout(
          ui.ParagraphConstraints(
            width: (metaWidth - dotSpace - rightReserve).clamp(20, metaWidth),
          ),
        );
        firstH = leftPara?.height ?? time?.height ?? stats?.height ?? 0.0;
        secondH = 0.0;
      }
      final rightBlockH =
          firstH + (firstH > 0 && secondH > 0 ? 2 : 0.0) + secondH;
      final hasMetaRow = avatarCol ? rightBlockH > 0 : true;
      if (hasMetaRow) y += 8;
      final double rowTop;
      if (avatarCol) {
        // 头像独占左列:顶对齐标题首行(复刻私信卡观感)
        avatarRect = Rect.fromLTWH(
          hPad,
          bandHeight + vPad,
          colAvatarD,
          colAvatarD,
        );
        rowTop = y;
        y += rightBlockH;
      } else {
        final rowH = rightBlockH > avatarD ? rightBlockH : avatarD;
        avatarRect = Rect.fromLTWH(
          hPad,
          y + (rowH - avatarD) / 2,
          avatarD,
          avatarD,
        );
        rowTop = y + (rowH - rightBlockH) / 2;
        y += rowH;
      }
      if (author != null) authorOffset = Offset(rightX, rowTop);
      if (time != null) {
        timeOffset = Offset(
          width - hPad - time!.longestLine,
          rowTop + (firstH - time!.height) / 2,
        );
      }
      if (twoRows) {
        final secondLineY = rowTop + firstH + 2;
        if (categoryDotColor != null) {
          categoryDotRect = Rect.fromLTWH(
            rightX,
            secondLineY + (catTags!.height - 8) / 2,
            8,
            8,
          );
          catTagsOffset = Offset(rightX + 12, secondLineY);
        } else {
          catTagsOffset = Offset(rightX, secondLineY);
        }
        if (stats != null) {
          statsOffset = Offset(
            width - hPad - stats!.longestLine,
            secondLineY + (catTags!.height - stats!.height) / 2,
          );
        }
      } else {
        // 单行:catTags(若为左块)与统计/时间同行
        if (catTags != null) {
          if (categoryDotColor != null) {
            categoryDotRect = Rect.fromLTWH(
              rightX,
              rowTop + (catTags!.height - 8) / 2,
              8,
              8,
            );
            catTagsOffset = Offset(rightX + 12, rowTop);
          } else {
            catTagsOffset = Offset(rightX, rowTop);
          }
        }
        if (stats != null) {
          statsOffset = Offset(
            width -
                hPad -
                (time != null ? time!.longestLine + 10 : 0.0) -
                stats!.longestLine,
            rowTop + (firstH - stats!.height) / 2,
          );
        }
      }
      // column 下卡底以头像底兜底(极端:标题单行 + 字段全关)
      final contentBottom = avatarCol && avatarRect.bottom > y
          ? avatarRect.bottom
          : y;
      cardHeight = contentBottom + vPad + 8;
    }

    avatarUrl = avatarUrlValue;
    animatedAvatarUrl = animatedAvatarUrlValue;
    semanticsLabel = [
      for (final (t, _) in titleSegments) t,
      if (author != null && authorName.isNotEmpty) authorName,
      if (time != null) timeStr,
    ].join(', ');
  }

  /// 未读徽章/蓝点入通用装饰通道;返回其左缘 x(供同行右侧排布)
  double _placeUnread(
    ui.Paragraph? badge,
    bool unseen,
    ColorScheme scheme,
    double rightX,
    double top, {
    required DetailStyle detail,
  }) {
    final dial = detail == DetailStyle.dial;
    void stamp(Rect rect, double corner) {
      final radius = UiShapes.current.radius(corner);
      final offset = OverprintBorder.shift(rect);
      extraFills.add((
        RSuperellipse.fromRectAndRadius(rect, radius),
        scheme.onSurface,
      ));
      final face = Rect.fromLTRB(
        rect.left,
        rect.top,
        rect.right - offset,
        rect.bottom - offset,
      );
      extraFills.add((
        RSuperellipse.fromRectAndRadius(face, radius),
        scheme.primary,
      ));
    }

    if (badge != null) {
      final w = badge.longestLine + 12;
      final h = badge.height + 4;
      final r = Rect.fromLTWH(rightX - w, top, w, h);
      if (detail == DetailStyle.overprint) {
        stamp(r, 4);
      } else {
        extraFills.add((
          dial
              ? RSuperellipse.fromRectAndRadius(
                  Rect.fromLTWH(r.left, r.top, 2, h),
                  Radius.zero,
                )
              : RSuperellipse.fromRectAndRadius(r, UiShapes.current.radius(10)),
          scheme.primary,
        ));
      }
      extraTexts.add((
        Offset(r.left + 6, r.top + (h - badge.height) / 2),
        badge,
      ));
      return r.left;
    }
    if (unseen) {
      final r = Rect.fromLTWH(rightX - 8, top, 8, 8);
      if (detail == DetailStyle.overprint) {
        stamp(r, 2);
        return r.left;
      }
      if (dial) {
        for (final mark in dialMarks(r)) {
          extraFills.add((
            RSuperellipse.fromRectAndRadius(mark, Radius.zero),
            scheme.primary,
          ));
        }
        return r.left;
      }
      extraFills.add((
        RSuperellipse.fromRectAndRadius(r, UiShapes.current.radius(4)),
        scheme.primary,
      ));
      return r.left;
    }
    return rightX;
  }

  /// 文本写入 builder:`:name:` 段转 emoji 占位;返回按序 emoji 名
  List<String> _addTextWithEmoji(
    ui.ParagraphBuilder b,
    String text,
    double fontSize, {
    bool? inline,
  }) {
    final names = <String>[];
    var last = 0;
    for (final m in EmojiHandler.shortcodeMatches(text, inline: inline)) {
      if (m.start > last) b.addText(text.substring(last, m.start));
      names.add(m.group(1)!);
      b.addPlaceholder(
        fontSize + 4,
        fontSize + 4,
        ui.PlaceholderAlignment.middle,
      );
      last = m.end;
    }
    if (last < text.length) b.addText(text.substring(last));
    return names;
  }

  void _layoutStats(
    ThemeData theme,
    double availableWidth,
    bool isFullyRead, {
    required int views,
    required int likeCount,
    required int replies,
    required Color? heatColor,
    required TopicCardStyle style,
  }) {
    stats = null;
    final scheme = theme.colorScheme;
    final labelSmall = theme.textTheme.labelSmall ?? const TextStyle();
    // 字段开关与响应式宽度条件取 AND
    final showLikes = style.showLikes && availableWidth >= 300 && likeCount > 0;
    final showViews = style.showViews && availableWidth >= 460 && views > 0;
    final showReplies = style.showReplies && replies > 0;
    if (!showLikes && !showViews && !showReplies) return;

    var base = scheme.onSurfaceVariant.withValues(alpha: 0.75);
    if (isFullyRead) base = base.withValues(alpha: base.a * 0.55);
    var heat = heatColor ?? base;
    if (heatColor != null && isFullyRead) {
      heat = heatColor.withValues(alpha: heatColor.a * 0.55);
    }

    final b = ui.ParagraphBuilder(
      _pStyle(fontSize: labelSmall.fontSize ?? 11, maxLines: 1),
    )..pushStyle(_tStyle(labelSmall, color: base));
    final pendingIcons = <ui.Paragraph>[];
    var first = true;
    void item(IconData icon, int count, Color color, {bool bold = false}) {
      if (!first) b.addText('  '); // ≈10px 组间距
      first = false;
      // 图标经 placeholder 行中线对齐;13 宽 + 3 右距复刻
      // widget 版 Icon(13)+letterSpacing:3
      b.addPlaceholder(16, 13, ui.PlaceholderAlignment.middle);
      pendingIcons.add(_iconParagraph(icon, 13, color));
      b.pushStyle(
        ui.TextStyle(color: color, fontWeight: bold ? FontWeight.w600 : null),
      );
      b.addText(NumberUtils.formatCount(count));
      b.pop();
    }

    if (showViews) item(Symbols.visibility_rounded, views, base);
    if (showLikes) item(Symbols.favorite_border_rounded, likeCount, base);
    if (showReplies) {
      item(Symbols.chat_bubble_rounded, replies, heat, bold: heatColor != null);
    }
    stats = b.build()..layout(const ui.ParagraphConstraints(width: 400));
    final iconBoxes = stats!.getBoxesForPlaceholders();
    for (var i = 0; i < pendingIcons.length; i++) {
      if (i < iconBoxes.length) {
        statsIcons.add((iconBoxes[i].toRect(), pendingIcons[i]));
      } else {
        pendingIcons[i].dispose();
      }
    }
  }

  static Color? _replyHeatColor(Topic topic) {
    if (topic.postsCount < 10) return null;
    final ratio = topic.likeCount / topic.postsCount;
    if (ratio > 2.0) return const Color(0xFFFE7A15);
    if (ratio > 1.0) return const Color(0xFFCF7721);
    if (ratio > 0.5) return const Color(0xFF9B764F);
    return null;
  }
}

enum _ChipKind { aiIcon, badge }
