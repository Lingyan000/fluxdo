import '../utils/avatar_url.dart';
import 'dart:convert';
import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show compute, visibleForTesting;
import 'package:material_ui/material_ui.dart';
import '../constants.dart';
import '../models/topic.dart';
import '../models/category.dart';
import 'auth_session.dart';
import 'network/adapters/webview_http_adapter.dart';
import 'network/discourse_dio.dart';
import 'network/flux_request_spec.dart';
import 'network/cookie/csrf_token_service.dart';
import 'cf_challenge_service.dart';
import 'cf_clearance_refresh_service.dart';
import 'preloaded_html_parser.dart';

/// 单飞共享加载槽的收敛结果，用于明确区分显式 reset 取消与 hydrateFromHtml 接管。
enum _SharedLoadOutcome {
  succeeded,
  supersededByHydrate,
  hydrateFailed,
  cancelledByReset,
}

/// 预加载数据服务
/// 从首页 HTML 中提取 Discourse 预加载数据，避免额外 API 请求。
/// 新版站点为 `<script type="application/json" id="data-preloaded">` 标签
/// （内容是原始 JSON），旧版为元素属性 `data-preloaded="..."`（HTML 实体转义），
/// 两种形态都支持。
class PreloadedDataService {
  static final PreloadedDataService _instance =
      PreloadedDataService._internal();
  factory PreloadedDataService() => _instance;

  final Dio _dio;
  final CsrfTokenService _cookieSync = CsrfTokenService();
  final CfChallengeService _cfChallenge = CfChallengeService();

  // 缓存的预加载数据
  Map<String, dynamic>? _currentUser;
  Map<String, dynamic>? _siteSettings;
  Map<String, dynamic>? _site; // 站点信息（包含 categories）
  Map<String, dynamic>? _topicTrackingStateMeta;
  TopicListResponse? _cachedTopicListResponse; // 缓存的已解析话题列表
  List<Map<String, dynamic>>? _customEmoji; // 自定义 emoji
  List<Map<String, dynamic>>? _topicTrackingStates; // 话题追踪状态
  List<String>? _enabledReactions;
  String? _sharedSessionKey; // MessageBus 跨域认证 key
  String? _longPollingBaseUrl; // MessageBus 独立域名
  String _baseUri = ''; // Discourse 子路径前缀（如 /forum）
  String? _cdnUrl; // CDN 域名（从 data-discourse-setup 提取）
  String? _s3CdnUrl; // S3 CDN 域名（如 https://cdn3.linux.do）
  String? _s3BaseUrl; // S3 基础 URL（如 //linuxdo-uploads.s3.linux.do）
  List<String>? _pluginCandidates; // 首页 HTML 中扫到的 plugin js url 列表
  bool _loaded = false;
  /// 单调递增加载代际：每次 reset / refresh / hydrate / debugSeed 递增，
  /// 彻底阻止旧代际 HTTP/compute 晚到覆盖新状态或误标 `_loaded = true`。
  int _loadGeneration = 0;

  /// 仅在显式 reset / refresh / debugSeed 时递增，用于跨账号保护消费型 getter
  /// （与同账号登录期 hydrateFromHtml 接管区分开）。
  int _resetVersion = 0;

  /// 单飞加载共享 Completer，替代 50ms 轮询等待（覆盖 HTTP 加载与 hydrateFromHtml）。
  Completer<_SharedLoadOutcome>? _loadingCompleter;
  int? _loadingGeneration;
  int? _loadingAuthGeneration;

  /// 对外 ensureLoaded() 共享等待 Future，支持在 hydrate 接管与失败回退间无缝跟随。
  Future<void>? _sharedEnsureFuture;
  int? _sharedEnsureAuthGeneration;

  @visibleForTesting
  int computeCallCountForTesting = 0;

  @visibleForTesting
  Future<void> Function()? debugBeforeComputeForTesting;

  @visibleForTesting
  void resetComputeCallCountForTesting() {
    computeCallCountForTesting = 0;
  }

  PreloadedDataService._internal()
    : _dio = DiscourseDio.create(
        defaultHeaders: {
          'Accept':
              'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8',
          'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        },
      );

  /// 是否已加载数据
  bool get isLoaded => _loaded;
  @visibleForTesting
  Dio get dioForTesting => _dio;

  Map<String, dynamic>? get currentUserSync => _currentUser;
  Map<String, dynamic>? get siteSettingsSync => _siteSettings;
  Map<String, dynamic>? get siteSync => _site;

  /// 允许使用话题精选链接的分类 ID 白名单。
  ///
  /// 由 SiteSerializer 下发在 site.json 顶层（仅当 `topic_featured_link_enabled`
  /// 为真时才包含该字段）；分类对象自身的 `topic_featured_link_allowed` 只在
  /// CategorySerializer 里，不会出现在 site.json 的分类列表中。
  ///
  /// 返回 null 表示站点未下发该字段（等价于「无分类限制」，对齐官方
  /// `categoryIds === undefined` 分支）。
  List<int>? get topicFeaturedLinkAllowedCategoryIdsSync {
    final raw = _site?['topic_featured_link_allowed_category_ids'];
    if (raw is! List) return null;
    return raw
        .map((e) => e is int ? e : int.tryParse(e.toString()))
        .whereType<int>()
        .toList(growable: false);
  }

  /// 未分类分类的 ID（官方 `uncategorized_category_id`）
  int? get uncategorizedCategoryIdSync {
    final raw = _site?['uncategorized_category_id'];
    return raw is int ? raw : int.tryParse(raw?.toString() ?? '');
  }

  /// 从首页 HTML 扫出的 plugin js url 列表（供 WebView session bootstrap 复用,
  /// 避免重复 fetch 首页）。未加载或没扫到时返回 null。
  List<String>? get pluginCandidatesSync => _pluginCandidates;

  /// 废弃插件候选列表(bootstrap 的 fingerprint 端点 404 时调用)。
  ///
  /// 站点会随构建轮换 fingerprint 插件的混淆端点;端点 404 说明本快照
  /// 已过期,继续提供只会让所有调用方拿同一份旧弹药反复 404。清空后
  /// bootstrap 脚本降级到自己的新鲜 discover,下次首页解析自然重建。
  void invalidatePluginCandidates() {
    if (_pluginCandidates == null) return;
    _pluginCandidates = null;
    debugPrint('[PreloadedData] pluginCandidates 已废弃(端点过期)');
  }

  List<Map<String, dynamic>>? get topicTrackingStatesSync =>
      _topicTrackingStates;

  /// 设置导航 context（用于弹出 CF 验证页面）
  void setNavigatorContext(BuildContext context) {
    _cfChallenge.setContext(context);
  }

  /// 确保预加载数据已准备好（直接返回 single-flight 共享 Future）
  Future<void> ensureLoaded({bool skipWebViewAdapter = false}) =>
      _ensureLoaded(skipWebViewAdapter: skipWebViewAdapter);

  /// 获取 currentUser 数据（包含通知计数等）
  Future<Map<String, dynamic>?> getCurrentUser() async {
    await _ensureLoaded();
    return _currentUser;
  }

  /// 获取站点设置
  Future<Map<String, dynamic>?> getSiteSettings() async {
    await _ensureLoaded();
    return _siteSettings;
  }

  /// 获取站点信息（包含 categories、top_tags 等）
  Future<Map<String, dynamic>?> getSite() async {
    await _ensureLoaded();
    return _site;
  }

  /// 获取系统用户头像模板
  /// 用于通知列表中没有 acting_user 时的默认头像
  Future<String?> getSystemUserAvatarTemplate() async {
    await _ensureLoaded();
    return _site?['system_user_avatar_template'] as String?;
  }

  /// 同步获取分类 ID 集合（预加载数据已加载后可用，用于 Tab 过滤）
  Set<int>? get categoryIdsSync {
    if (_site == null) return null;
    try {
      final categoriesJson = _site!['categories'] as List?;
      if (categoriesJson != null) {
        return categoriesJson
            .map(
              (c) =>
                  int.tryParse(
                    (c as Map<String, dynamic>)['id']?.toString() ?? '0',
                  ) ??
                  0,
            )
            .where((id) => id != 0)
            .toSet();
      }
    } catch (_) {}
    return null;
  }

  /// 获取分类列表（从预加载的 site 数据中提取）
  Future<List<Category>?> getCategories() async {
    await _ensureLoaded();
    if (_site == null) return null;

    try {
      final categoriesJson = _site!['categories'] as List?;
      if (categoriesJson != null) {
        return categoriesJson
            .map((c) => Category.fromJson(c as Map<String, dynamic>))
            .toList();
      }
    } catch (e) {
      debugPrint('[PreloadedData] 解析 categories 失败: $e');
    }
    return null;
  }

  /// 获取热门标签（从预加载的 site 数据中提取）
  Future<List<String>?> getTopTags() async {
    await _ensureLoaded();
    if (_site == null) return null;

    final topTags = _site!['top_tags'] as List?;
    if (topTags != null) {
      // 兼容新旧格式：如果是对象则取 name 字段，如果是字符串则直接用
      return topTags
          .map((t) {
            if (t is Map<String, dynamic>) {
              return t['name'] as String? ?? '';
            }
            return t.toString();
          })
          .where((name) => name.isNotEmpty)
          .toList();
    }
    return null;
  }

  /// 获取站点通知类型表（服务端类型名 → 类型 id，含已安装插件的类型）
  Future<Map<String, int>> getNotificationTypes() async {
    await _ensureLoaded();
    final raw = _site?['notification_types'];
    if (raw is! Map) return const {};
    return {
      for (final entry in raw.entries)
        if (entry.value is int) '${entry.key}': entry.value as int,
    };
  }

  /// 获取帖子操作类型（举报类型等）
  Future<List<Map<String, dynamic>>?> getPostActionTypes() async {
    await _ensureLoaded();
    if (_site == null) return null;

    final types = _site!['post_action_types'] as List?;
    if (types != null) {
      return types.cast<Map<String, dynamic>>();
    }
    return null;
  }

  /// 检查站点是否支持标签功能
  Future<bool?> canTagTopics() async {
    await _ensureLoaded();
    if (_site == null) return null;
    return _site!['can_tag_topics'] as bool?;
  }

  /// 同步获取已缓存的默认发帖分类 ID（不触发网络加载）
  int? get defaultComposerCategoryIdSync => _parseDefaultComposerCategoryId();

  /// 获取默认发帖分类 ID
  /// 从 siteSettings 的 default_composer_category 获取
  Future<int?> getDefaultComposerCategoryId() async {
    await _ensureLoaded();
    return _parseDefaultComposerCategoryId();
  }

  int? _parseDefaultComposerCategoryId() {
    if (_siteSettings == null) return null;
    final value = _siteSettings!['default_composer_category'];
    if (value == null) return null;
    if (value is int) {
      // 忽略无效值（-1 或 0 表示未设置）
      if (value <= 0) return null;
      return value;
    }
    if (value is String && value.isNotEmpty) {
      final parsed = int.tryParse(value);
      if (parsed != null && parsed > 0) return parsed;
    }
    return null;
  }

  /// 获取话题标题最小长度
  Future<int> getMinTopicTitleLength() async {
    await _ensureLoaded();
    final value = _siteSettings?['min_topic_title_length'];
    if (value is int) return value;
    if (value is String) return int.tryParse(value) ?? 15;
    return 15; // Discourse 默认值
  }

  /// 话题标题最大长度（官方 `max_topic_title_length`，默认 255）
  int get maxTopicTitleLengthSync {
    final value = _siteSettings?['max_topic_title_length'];
    if (value is int) return value;
    if (value is String) return int.tryParse(value) ?? 255;
    return 255; // Discourse 默认值
  }

  /// 获取私信标题最小长度
  Future<int> getMinPmTitleLength() async {
    await _ensureLoaded();
    final value = _siteSettings?['min_personal_message_title_length'];
    if (value is int) return value;
    if (value is String) return int.tryParse(value) ?? 2;
    return 2; // Discourse 默认值
  }

  /// 获取回复内容最小长度
  Future<int> getMinPostLength() async {
    await _ensureLoaded();
    final premiumValue = _currentUser?['premium_min_post_length'];
    if (premiumValue is int && premiumValue > 0) return premiumValue;
    if (premiumValue is String) {
      final parsed = int.tryParse(premiumValue);
      if (parsed != null && parsed > 0) return parsed;
    }

    final value = _siteSettings?['min_post_length'];
    if (value is int) return value;
    if (value is String) return int.tryParse(value) ?? 8;
    return 8; // Discourse 默认值
  }

  /// 获取首贴内容最小长度
  Future<int> getMinFirstPostLength() async {
    await _ensureLoaded();
    final value = _siteSettings?['min_first_post_length'];
    if (value is int) return value;
    if (value is String) return int.tryParse(value) ?? 20;
    return 20; // Discourse 默认值
  }

  /// 获取帖子最大长度
  ///
  /// warden 等插件抬高最小字数时需要用它封顶,避免管理员误配出
  /// 一个永远满足不了的下限。
  Future<int> getMaxPostLength() async {
    await _ensureLoaded();
    final value = _siteSettings?['max_post_length'];
    if (value is int) return value;
    if (value is String) return int.tryParse(value) ?? 32000;
    return 32000; // Discourse 默认值
  }

  /// 获取私信内容最小长度
  Future<int> getMinPmPostLength() async {
    await _ensureLoaded();
    final value = _siteSettings?['min_personal_message_post_length'];
    if (value is int) return value;
    if (value is String) return int.tryParse(value) ?? 10;
    return 10; // Discourse 默认值
  }

  /// 检查站点是否开启了 AI 语义搜索
  Future<bool> isAiSemanticSearchEnabled() async {
    await _ensureLoaded();
    return _siteSettings?['ai_embeddings_semantic_search_enabled'] == true;
  }

  // ---- discourse-signatures 插件开关（均为 client:true，preload 可读）----
  // 同步读取：签名渲染在 build 中门禁，preload 未就绪时按插件未启用处理。

  /// 服务端签名总开关（signatures_enabled）。未加载/无插件时为 false。
  bool get signaturesEnabled => _siteSettings?['signatures_enabled'] == true;

  /// advanced 模式：user_signature 为 cooked HTML；否则为图片 URL。
  bool get signaturesAdvancedMode =>
      _siteSettings?['signatures_advanced_mode'] == true;

  /// 图片签名（URL 模式）的最大显示高度，默认 150。
  double get signaturesMaxImageHeight =>
      (_siteSettings?['signatures_max_image_height'] as num?)?.toDouble() ??
      150;

  /// 仅在每层主楼（post_number == 1）显示签名。
  bool get signaturesFirstPostOnly =>
      _siteSettings?['signatures_first_post_only'] == true;

  /// 限定显示签名的分类 id 列表；空列表 = 不限分类。
  List<int> get signaturesShowInCategories {
    final raw = _siteSettings?['signatures_show_in_categories'] as String?;
    if (raw == null || raw.isEmpty) return const [];
    return raw.split('|').map(int.tryParse).whereType<int>().toList();
  }

  // ---- discourse-assign 插件开关（均为 client:true，preload 可读）----

  /// 指定功能总开关(assign_enabled)。站点未装插件时该键不存在,
  /// 视为未启用——入口显隐以「assignEnabled && can_assign」为准。
  bool get assignEnabled => _siteSettings?['assign_enabled'] == true;

  /// 指定状态字段开关(enable_assign_status)。关闭时官方 Web 端弹窗
  /// 不显示状态下拉。
  bool get assignStatusEnabled =>
      _siteSettings?['enable_assign_status'] == true;

  /// 指定状态可选值(assign_statuses,竖线分隔;首项为默认状态)。
  List<String> get assignStatuses {
    final raw = _siteSettings?['assign_statuses'] as String?;
    if (raw == null || raw.isEmpty) return const [];
    return raw.split('|').where((s) => s.isNotEmpty).toList();
  }

  /// 获取可用的回应表情列表
  Future<List<String>> getEnabledReactions() async {
    await _ensureLoaded();
    return _enabledReactions ?? ['heart', '+1', 'laughing', 'open_mouth'];
  }

  /// 同步获取可用回应表情列表（仅返回已 preload 结果，未 preload 时返回兜底）
  /// 用于"按下立即弹出"等零延迟场景
  List<String> get enabledReactionsSync =>
      _enabledReactions ?? const ['heart', '+1', 'laughing', 'open_mouth'];

  /// 获取 MessageBus 跨域认证 key（仅独立域名时有值）
  String? get sharedSessionKey => _sharedSessionKey;

  /// 获取 MessageBus 长轮询 base URL（独立域名，如 https://ping.linux.do）
  String? get longPollingBaseUrl => _longPollingBaseUrl;

  /// 获取 Discourse 子路径前缀（如 /forum，根部署时为空字符串）
  String get baseUri => _baseUri;

  /// 获取 CDN URL（如 https://cdn.linux.do）
  String? get cdnUrl => _cdnUrl;

  /// 获取 S3 CDN URL（如 https://cdn3.linux.do）
  String? get s3CdnUrl => _s3CdnUrl;

  /// 获取 S3 基础 URL（如 //linuxdo-uploads.s3.linux.do）
  String? get s3BaseUrl => _s3BaseUrl;

  /// 获取 MessageBus 频道的初始 message ID
  /// 返回格式: {'/latest': 6855147, '/new': 104155, ...}
  Future<Map<String, dynamic>?> getTopicTrackingStateMeta() async {
    await _ensureLoaded();
    return _topicTrackingStateMeta;
  }

  /// 获取话题追踪状态列表（未读、新话题等）
  /// 用于初始化侧边栏的未读计数
  Future<List<Map<String, dynamic>>?> getTopicTrackingStates() async {
    await _ensureLoaded();
    return _topicTrackingStates;
  }

  /// 获取自定义 emoji 列表（同步访问，需确保已调用 ensureLoaded）
  /// 返回格式: [{name: "emoji_name", url: "emoji_url"}, ...]
  List<Map<String, dynamic>>? get customEmoji => _customEmoji;

  /// 获取自定义 emoji 列表（异步版本，自动确保数据已加载）
  /// 返回格式: [{name: "emoji_name", url: "emoji_url"}, ...]
  Future<List<Map<String, dynamic>>?> getCustomEmoji() async {
    await _ensureLoaded();
    return _customEmoji;
  }

  /// 获取预加载的首页话题列表（仅首次加载时有效）
  /// 返回 TopicListResponse 或 null
  Future<TopicListResponse?> getInitialTopicList() async {
    final callResetVersion = _resetVersion;
    await _ensureLoaded();
    // 若等待期间发生显式 reset / refresh / 切号，绝不消费新账号的一次性话题列表。
    if (callResetVersion != _resetVersion) return null;
    return getInitialTopicListSync();
  }

  /// 检查是否有预加载的话题列表可用
  bool get hasInitialTopicList => _cachedTopicListResponse != null;

  /// 同步获取预加载的话题列表（如果已加载）
  /// 返回 TopicListResponse 或 null
  /// 注意：此方法会消费数据，只能调用一次
  TopicListResponse? getInitialTopicListSync() {
    if (_cachedTopicListResponse == null) return null;
    final response = _cachedTopicListResponse;
    _cachedTopicListResponse = null; // 消费后清除
    return response;
  }

  /// 显式重置/刷新推进代际并主动解除旧代际在途等待者，避免依赖永不返回的旧 HTTP/I/O。
  int _cancelInFlightForReset() {
    _resetVersion++;
    final generation = ++_loadGeneration;
    final previous = _loadingCompleter;
    _loadingCompleter = null;
    _loadingGeneration = null;
    _loadingAuthGeneration = null;
    _sharedEnsureFuture = null;
    _sharedEnsureAuthGeneration = null;
    if (previous != null && !previous.isCompleted) {
      previous.complete(_SharedLoadOutcome.cancelledByReset);
    }
    return generation;
  }

  /// 强制刷新预加载数据（先拉取并校验新快照，成功后原子替换；失败/损坏时零污染保留旧会话）
  Future<void> refresh() async {
    _cancelInFlightForReset();
    await _ensureLoaded(forceReload: true);
  }

  /// 直接从已有 HTML 快照恢复预加载数据。
  ///
  /// 适用于登录 WebView 已经拿到完整页面的场景，避免重复请求首页。
  /// 接管在途加载时先挂好新 hydrate 槽再以 `supersededByHydrate` 通知旧等待者，
  /// 使正在等待的 `ensureLoaded()` 无缝继续等待 hydrate 结果（并在失败时自动单飞回退 HTTP）。
  /// 在新快照通过完整结构与引导数据校验前，绝不清空或覆写现有有效会话及任何元数据。
  /// 返回是否成功解析到 data-preloaded。
  Future<bool> hydrateFromHtml(String html) async {
    final generation = ++_loadGeneration;
    final authGeneration = AuthSession().generation;
    final previous = _loadingCompleter;
    final completer = Completer<_SharedLoadOutcome>();
    _loadingCompleter = completer;
    _loadingGeneration = generation;
    _loadingAuthGeneration = authGeneration;
    if (previous != null && !previous.isCompleted) {
      previous.complete(_SharedLoadOutcome.supersededByHydrate);
    }

    var outcome = _SharedLoadOutcome.hydrateFailed;
    try {
      final parsed = await _parsePreloadedDataFromHtml(
        html,
        generation: generation,
        authGeneration: authGeneration,
        requireReusableBootstrap: true,
      );
      if (generation != _loadGeneration ||
          !AuthSession().isValid(authGeneration)) {
        return false;
      }
      if (!parsed) {
        debugPrint('[PreloadedData] HTML 快照不包含可用或完整的 data-preloaded');
        return false;
      }

      _loaded = true;
      outcome = _SharedLoadOutcome.succeeded;
      debugPrint('[PreloadedData] 已从 HTML 快照恢复数据');
      return true;
    } finally {
      if (identical(_loadingCompleter, completer)) {
        _loadingCompleter = null;
        _loadingGeneration = null;
        _loadingAuthGeneration = null;
      }
      if (!completer.isCompleted) {
        completer.complete(
          generation != _loadGeneration ||
                  !AuthSession().isValid(authGeneration)
              ? _SharedLoadOutcome.cancelledByReset
              : outcome,
        );
      }
    }
  }

  void _clearCachedData({bool clearSessionFields = false}) {
    _loaded = false;
    _currentUser = null;
    _siteSettings = null;
    AvatarUrl.configure(_siteSettings?['avatar_sizes']);
    _site = null;
    _cachedTopicListResponse = null;
    _customEmoji = null;
    _topicTrackingStates = null;
    _enabledReactions = null;
    _topicTrackingStateMeta = null;
    if (clearSessionFields) {
      _sharedSessionKey = null;
      _longPollingBaseUrl = null;
      _pluginCandidates = null;
    }
    // 以下为站点级基础设施数据，不随用户登录状态变化。
    // 下次 HTML 解析时会自然更新，refresh 窗口期内保留可避免
    // UrlHelper CDN 降级和 MessageBus 连接中断。
    // _cdnUrl, _s3CdnUrl, _s3BaseUrl, _baseUri
    // _longPollingBaseUrl, _sharedSessionKey
  }

  /// 重置缓存（登出时调用）
  /// 仅供测试：直接注入当前用户与站点设置
  ///
  /// 静音过滤等逻辑依赖这两份预加载数据，而本类是单例、真实加载路径要发
  /// 网络请求。给测试开一个最小口子，好过把那些判定写成不可测。
  /// [loaded] 为 true 时按已加载处理，页面测试里异步读取也不会去发首页请求。
  @visibleForTesting
  void debugSeed({
    Map<String, dynamic>? currentUser,
    Map<String, dynamic>? siteSettings,
    bool? loaded,
  }) {
    _cancelInFlightForReset();
    _currentUser = currentUser;
    _siteSettings = siteSettings;
    if (loaded != null) _loaded = loaded;
    AvatarUrl.configure(_siteSettings?['avatar_sizes']);
  }

  void reset() {
    _cancelInFlightForReset();
    _clearCachedData(clearSessionFields: true);
    _baseUri = '';
    _cdnUrl = null;
    _s3CdnUrl = null;
    _s3BaseUrl = null;
  }

  /// 确保数据已加载（single-flight 共享等待，支持 hydrate 接管与失败单飞回退）
  Future<void> _ensureLoaded({
    bool skipWebViewAdapter = false,
    bool forceReload = false,
  }) {
    if (!forceReload && _loaded) return Future<void>.value();
    final authGeneration = AuthSession().generation;
    final existing = _sharedEnsureFuture;
    if (existing != null && _sharedEnsureAuthGeneration == authGeneration) {
      return existing;
    }

    final done = Completer<void>();
    final future = done.future;
    _sharedEnsureFuture = future;
    _sharedEnsureAuthGeneration = authGeneration;
    () async {
      try {
        await _runEnsureLoop(
          skipWebViewAdapter: skipWebViewAdapter,
          forceReload: forceReload,
          authGeneration: authGeneration,
        );
        if (identical(_sharedEnsureFuture, future)) {
          _sharedEnsureFuture = null;
          _sharedEnsureAuthGeneration = null;
        }
        if (!done.isCompleted) done.complete();
      } catch (error, stackTrace) {
        if (identical(_sharedEnsureFuture, future)) {
          _sharedEnsureFuture = null;
          _sharedEnsureAuthGeneration = null;
        }
        if (!done.isCompleted) done.completeError(error, stackTrace);
      }
    }();
    return future;
  }

  Future<void> _runEnsureLoop({
    required bool skipWebViewAdapter,
    required int authGeneration,
    bool forceReload = false,
  }) async {
    final startResetVersion = _resetVersion;
    var pendingForceReload = forceReload;
    while (true) {
      if (startResetVersion != _resetVersion ||
          !AuthSession().isValid(authGeneration)) {
        return;
      }
      if (!pendingForceReload && _loaded) return;
      final inFlight = _loadingCompleter;
      final _SharedLoadOutcome outcome;
      if (inFlight != null &&
          !inFlight.isCompleted &&
          _loadingGeneration == _loadGeneration &&
          _loadingAuthGeneration == authGeneration) {
        outcome = await inFlight.future;
      } else {
        pendingForceReload = false;
        outcome = await _loadPreloadedData(
          skipWebViewAdapter: skipWebViewAdapter,
          authGeneration: authGeneration,
        );
      }
      switch (outcome) {
        case _SharedLoadOutcome.succeeded:
        case _SharedLoadOutcome.cancelledByReset:
          return;
        case _SharedLoadOutcome.supersededByHydrate:
          // hydrateFromHtml 接管：不提前返回，立即继续循环等待新 hydrate 槽位。
          continue;
        case _SharedLoadOutcome.hydrateFailed:
          // 让出一个微任务：若 hydrateFromHtml 的调用方在收到 false 后紧接着同步调用
          // refresh()/reset()，优先让显式刷新接管并避免多发一次重复回退请求；
          // 否则在当前代际自动发起一次单飞回退 HTTP。
          await Future<void>.value();
          if (!pendingForceReload && _loaded) return;
          if (startResetVersion != _resetVersion ||
              !AuthSession().isValid(authGeneration)) {
            return;
          }
          continue;
      }
    }
  }

  /// 加载预加载数据
  Future<_SharedLoadOutcome> _loadPreloadedData({
    bool skipWebViewAdapter = false,
    int? authGeneration,
  }) {
    final generation = _loadGeneration;
    final activeAuthGeneration = authGeneration ?? AuthSession().generation;
    final existing = _loadingCompleter;
    if (existing != null &&
        !existing.isCompleted &&
        _loadingGeneration == generation &&
        _loadingAuthGeneration == activeAuthGeneration) {
      return existing.future;
    }

    final completer = Completer<_SharedLoadOutcome>();
    _loadingCompleter = completer;
    _loadingGeneration = generation;
    _loadingAuthGeneration = activeAuthGeneration;

    () async {
      try {
        // 发起 HTTP 请求获取数据
        debugPrint('[PreloadedData] 发起 HTTP 请求');
        final response = await _dio.get(
          AppConstants.baseUrl,
          options: Options(
            extra: {
              if (AppConstants.skipCsrfForHomeRequest) 'skipCsrf': true,
              // 诊断标注:首页 HTML 是 CF 盾高发路径,日志里需可辨识
              'requestTag': 'preload-home',
              // 允许在兼容模式（永久或临时）及 CF 重试兜底时由 WebView 适配器接管。
              WebViewHttpAdapter.resourceKindExtraKey:
                  WebViewHttpAdapter.resourceKindHtml,
              if (skipWebViewAdapter) FluxRequestKeys.skipWebViewAdapter: true,
            },
          ),
        );

        if (generation != _loadGeneration ||
            !AuthSession().isValid(activeAuthGeneration)) {
          if (identical(_loadingCompleter, completer)) {
            _loadingCompleter = null;
            _loadingGeneration = null;
            _loadingAuthGeneration = null;
          }
          if (!completer.isCompleted) {
            completer.complete(_SharedLoadOutcome.cancelledByReset);
          }
          return;
        }

        final rawData = response.data;
        if (rawData is! String) {
          throw const FormatException('首页响应不是有效的 HTML 文本');
        }
        final preDecoded = response.requestOptions.extra.remove(
          WebViewHttpAdapter.decodedPreloadedExtraKey,
        );
        final parsed = await _parsePreloadedDataFromHtml(
          rawData,
          generation: generation,
          authGeneration: activeAuthGeneration,
          preDecoded: preDecoded is Map<String, dynamic> ? preDecoded : null,
        );

        if (generation != _loadGeneration ||
            !AuthSession().isValid(activeAuthGeneration)) {
          if (identical(_loadingCompleter, completer)) {
            _loadingCompleter = null;
            _loadingGeneration = null;
            _loadingAuthGeneration = null;
          }
          if (!completer.isCompleted) {
            completer.complete(_SharedLoadOutcome.cancelledByReset);
          }
          return;
        }

        if (!parsed) {
          // 保留未加载状态，让启动页展示失败并允许重新请求。
          throw const FormatException('首页 HTML 未解析出有效的 data-preloaded 数据');
        }
        debugPrint('[PreloadedData] 数据加载成功');
        _loaded = true;
        if (identical(_loadingCompleter, completer)) {
          _loadingCompleter = null;
          _loadingGeneration = null;
          _loadingAuthGeneration = null;
        }
        if (!completer.isCompleted) {
          completer.complete(_SharedLoadOutcome.succeeded);
        }
        // 预热完成后仅更新站点基础数据和 sitekey。cf_clearance 自动续期
        // 由 BrowserTrustCoordinator 统一判断启动，避免预加载服务绕过生命周期门禁。
      } catch (error, stackTrace) {
        // 失败或超时先清理在途状态再通知调用方，确保立即重试时可重新发起请求
        if (identical(_loadingCompleter, completer)) {
          _loadingCompleter = null;
          _loadingGeneration = null;
          _loadingAuthGeneration = null;
        }
        if (!completer.isCompleted) {
          if (generation != _loadGeneration ||
              !AuthSession().isValid(activeAuthGeneration)) {
            completer.complete(_SharedLoadOutcome.cancelledByReset);
          } else {
            completer.completeError(error, stackTrace);
          }
        }
      }
    }();

    return completer.future;
  }

  /// 在单次后台 Isolate `compute` 中完成 HTML 元数据提取、JSON 解码与
  /// `TopicListResponse` 构造，只跨 Isolate 传输一次结构化结果，避免双倍深拷贝。
  ///
  /// 损坏判定前移至所有状态发布与持久化之前：一旦存在 `data-preloaded` 损坏或
  /// 引导数据不完整，绝不更新 CSRF、`sharedSessionKey`、`cdnUrl`、
  /// `currentUser`、`siteSettings`、`site`、`isLoaded` 中的任何一项。
  Future<bool> _parsePreloadedDataFromHtml(
    String html, {
    required int generation,
    required int authGeneration,
    bool requireReusableBootstrap = false,
    Map<String, dynamic>? preDecoded,
  }) async {
    final beforeCompute = debugBeforeComputeForTesting;
    if (beforeCompute != null) {
      await beforeCompute();
      if (generation != _loadGeneration ||
          !AuthSession().isValid(authGeneration)) {
        return false;
      }
    }
    computeCallCountForTesting++;
    final parsed = await compute(_parsePreloadedHtmlInIsolate, <Object?>[
      html,
      AppConstants.baseUrl,
      preDecoded,
    ]);

    // 后台解析返回时如已发生 reset / 切号 / 新一轮刷新，彻底丢弃过期结果。
    if (generation != _loadGeneration ||
        !AuthSession().isValid(authGeneration)) {
      return false;
    }

    if (parsed.hasCorruptPreloadedData) {
      debugPrint('[PreloadedData] data-preloaded 结构或字段类型损坏，拒绝发布任何状态与元数据');
      return false;
    }

    if (!parsed.hasPreloadedData) {
      // 仅对根本不含 data-preloaded 的挑战页提取 Turnstile sitekey，
      // 绝不覆写已存在的 CSRF / sharedSessionKey / cdnUrl / 会话缓存。
      if (!requireReusableBootstrap &&
          parsed.turnstileSitekey != null &&
          parsed.turnstileSitekey!.isNotEmpty) {
        CfClearanceRefreshService().updateSitekey(parsed.turnstileSitekey!);
      }
      debugPrint('[PreloadedData] 未找到或无法解析 data-preloaded 数据');
      return false;
    }

    final isComplete = requireReusableBootstrap
        ? _hasReusableBootstrapDataForResult(parsed)
        : (parsed.siteSettings != null || parsed.site != null);
    if (!isComplete) {
      debugPrint(
        '[PreloadedData] HTML 快照缺少完整引导数据: '
        'hasSetup=${parsed.hasDiscourseSetup}, '
        'hasCurrentUser=${parsed.currentUser != null && parsed.currentUser!.isNotEmpty}, '
        'hasSiteSettings=${parsed.siteSettings != null}, '
        'hasSite=${parsed.site != null}',
      );
      return false;
    }

    // 所有字段与结构预校验均已通过，原子替换缓存与站点元数据。
    // 登录快照提交（requireReusableBootstrap）同步清空旧会话级字段，避免与并发 HTTP 混写。
    _clearCachedData(clearSessionFields: requireReusableBootstrap);

    if (parsed.csrfToken != null && parsed.csrfToken!.isNotEmpty) {
      _cookieSync.setCsrfToken(parsed.csrfToken);
    }
    if (parsed.sharedSessionKey != null &&
        parsed.sharedSessionKey!.isNotEmpty) {
      _sharedSessionKey = parsed.sharedSessionKey;
      debugPrint('[PreloadedData] sharedSessionKey 提取成功');
    }
    if (parsed.turnstileSitekey != null &&
        parsed.turnstileSitekey!.isNotEmpty) {
      CfClearanceRefreshService().updateSitekey(parsed.turnstileSitekey!);
    }
    _baseUri = parsed.baseUri;
    if (_baseUri.isNotEmpty) {
      debugPrint('[PreloadedData] baseUri: $_baseUri');
    }
    if (parsed.hasDiscourseSetup) {
      _cdnUrl = parsed.cdnUrl;
      _s3CdnUrl = parsed.s3CdnUrl;
      _s3BaseUrl = parsed.s3BaseUrl;
      if (_cdnUrl != null) {
        debugPrint('[PreloadedData] cdnUrl: $_cdnUrl');
      }
      if (_s3CdnUrl != null) {
        debugPrint(
          '[PreloadedData] s3CdnUrl: $_s3CdnUrl, s3BaseUrl: $_s3BaseUrl',
        );
      }
    }
    _pluginCandidates =
        parsed.pluginCandidates == null || parsed.pluginCandidates!.isEmpty
        ? null
        : List.unmodifiable(parsed.pluginCandidates!);
    if (_pluginCandidates != null) {
      debugPrint(
        '[PreloadedData] pluginCandidates: ${_pluginCandidates!.length} items',
      );
    }

    if (parsed.currentUser != null) {
      _currentUser = parsed.currentUser;
      debugPrint(
        '[PreloadedData] currentUser 解析成功: id=${_currentUser?['id']}, '
        'unread_notifications=${_currentUser?['unread_notifications']}, '
        'all_unread=${_currentUser?['all_unread_notifications_count']}',
      );
    }
    if (parsed.siteSettings != null) {
      _siteSettings = parsed.siteSettings;
      AvatarUrl.configure(_siteSettings?['avatar_sizes']);
      if (parsed.enabledReactions != null) {
        _enabledReactions = parsed.enabledReactions;
        debugPrint('[PreloadedData] reactions: $_enabledReactions');
      }
      if (parsed.longPollingBaseUrl != null) {
        _longPollingBaseUrl = parsed.longPollingBaseUrl;
        debugPrint('[PreloadedData] longPollingBaseUrl: $_longPollingBaseUrl');
      }
    }
    if (parsed.site != null) {
      _site = parsed.site;
      final rawCategories = _site?['categories'];
      final categoryCount = rawCategories is List ? rawCategories.length : 0;
      debugPrint('[PreloadedData] site 解析成功, categories=$categoryCount');
    }
    if (parsed.topicTrackingStateMeta != null) {
      _topicTrackingStateMeta = parsed.topicTrackingStateMeta;
      debugPrint(
        '[PreloadedData] topicTrackingStateMeta: $_topicTrackingStateMeta',
      );
    }
    if (parsed.topicTrackingStates != null) {
      _topicTrackingStates = parsed.topicTrackingStates;
      debugPrint(
        '[PreloadedData] topicTrackingStates: ${_topicTrackingStates?.length ?? 0} items',
      );
    }
    if (parsed.customEmoji != null) {
      _customEmoji = parsed.customEmoji;
      debugPrint(
        '[PreloadedData] customEmoji: ${_customEmoji?.length ?? 0} items',
      );
    }
    if (parsed.initialTopicList != null) {
      _cachedTopicListResponse = parsed.initialTopicList;
      debugPrint(
        '[PreloadedData] TopicListResponse 单次 compute 解析缓存成功, '
        'topics=${_cachedTopicListResponse!.topics.length}',
      );
    }
    return true;
  }

  bool _hasReusableBootstrapDataForResult(_ParsedPreloadedHtmlResult parsed) {
    return parsed.hasDiscourseSetup &&
        parsed.currentUser != null &&
        parsed.currentUser!.isNotEmpty &&
        parsed.siteSettings != null &&
        parsed.site != null;
  }
}

class _ParsedPreloadedHtmlResult {
  const _ParsedPreloadedHtmlResult({
    required this.hasPreloadedData,
    this.hasCorruptPreloadedData = false,
    this.csrfToken,
    this.sharedSessionKey,
    this.turnstileSitekey,
    this.baseUri = '',
    this.hasDiscourseSetup = false,
    this.cdnUrl,
    this.s3CdnUrl,
    this.s3BaseUrl,
    this.pluginCandidates,
    this.currentUser,
    this.siteSettings,
    this.site,
    this.topicTrackingStateMeta,
    this.topicTrackingStates,
    this.customEmoji,
    this.enabledReactions,
    this.longPollingBaseUrl,
    this.initialTopicList,
  });

  final bool hasPreloadedData;
  final bool hasCorruptPreloadedData;
  final String? csrfToken;
  final String? sharedSessionKey;
  final String? turnstileSitekey;
  final String baseUri;
  final bool hasDiscourseSetup;
  final String? cdnUrl;
  final String? s3CdnUrl;
  final String? s3BaseUrl;
  final List<String>? pluginCandidates;
  final Map<String, dynamic>? currentUser;
  final Map<String, dynamic>? siteSettings;
  final Map<String, dynamic>? site;
  final Map<String, dynamic>? topicTrackingStateMeta;
  final List<Map<String, dynamic>>? topicTrackingStates;
  final List<Map<String, dynamic>>? customEmoji;
  final List<String>? enabledReactions;
  final String? longPollingBaseUrl;
  final TopicListResponse? initialTopicList;
}

String _decodeHtmlEntities(String raw) => raw
    .replaceAll('&quot;', '"')
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&#39;', "'");

Map<String, dynamic>? _asStringMap(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return value.cast<String, dynamic>();
  return null;
}

Map<String, dynamic>? _parseStrictJsonMap(
  Map<String, dynamic> preloaded,
  String key,
) {
  if (!preloaded.containsKey(key)) return null;
  final raw = preloaded[key];
  if (raw == null) return null;
  final Object? decoded = raw is String ? jsonDecode(raw) : raw;
  if (decoded == null) return null;
  if (decoded is Map<String, dynamic>) return decoded;
  if (decoded is Map) return decoded.cast<String, dynamic>();
  throw FormatException('data-preloaded.$key 不是合法 Map');
}

List<Map<String, dynamic>>? _parseStrictJsonListOfMaps(
  Map<String, dynamic> preloaded,
  String key,
) {
  if (!preloaded.containsKey(key)) return null;
  final raw = preloaded[key];
  if (raw == null) return null;
  final Object? decoded = raw is String ? jsonDecode(raw) : raw;
  if (decoded == null) return null;
  if (decoded is! List) {
    throw FormatException('data-preloaded.$key 不是合法 List');
  }
  final result = <Map<String, dynamic>>[];
  for (final item in decoded) {
    if (item is Map<String, dynamic>) {
      result.add(item);
    } else if (item is Map) {
      result.add(item.cast<String, dynamic>());
    } else {
      throw FormatException('data-preloaded.$key 包含非 Map 元素');
    }
  }
  return result;
}

String? _parseStrictOptionalString(Map<String, dynamic> map, String key) {
  if (!map.containsKey(key)) return null;
  final value = map[key];
  if (value == null) return null;
  if (value is String) return value;
  throw FormatException('preloaded.$key 不是合法 String');
}

void _validateOptionalTypedFields(
  Map<String, dynamic>? site,
  Map<String, dynamic>? siteSettings,
) {
  if (site != null) {
    if (site.containsKey('categories') && site['categories'] != null) {
      final categories = site['categories'];
      if (categories is! List) {
        throw const FormatException('site.categories 不是合法 List<Map>');
      }
      for (final item in categories) {
        if (item is! Map) {
          throw const FormatException('site.categories 包含非 Map 元素');
        }
        Category.fromJson(Map<String, dynamic>.from(item));
      }
    }
    if (site.containsKey('top_tags') && site['top_tags'] != null) {
      final topTags = site['top_tags'];
      if (topTags is! List) {
        throw const FormatException('site.top_tags 不是合法 List');
      }
      for (final item in topTags) {
        if (item is String) continue;
        if (item is Map) {
          final name = item['name'];
          if (name != null && name is! String) {
            throw const FormatException('site.top_tags[].name 不是合法 String');
          }
          continue;
        }
        throw const FormatException('site.top_tags 包含非法元素类型');
      }
    }
    if (site.containsKey('notification_types') &&
        site['notification_types'] != null &&
        site['notification_types'] is! Map) {
      throw const FormatException('site.notification_types 不是合法 Map');
    }
    if (site.containsKey('post_action_types') &&
        site['post_action_types'] != null) {
      final types = site['post_action_types'];
      if (types is! List || types.any((e) => e is! Map)) {
        throw const FormatException('site.post_action_types 不是合法 List<Map>');
      }
    }
    _parseStrictOptionalString(site, 'system_user_avatar_template');
    if (site.containsKey('can_tag_topics') &&
        site['can_tag_topics'] != null &&
        site['can_tag_topics'] is! bool) {
      throw const FormatException('site.can_tag_topics 不是合法 bool');
    }
  }
  if (siteSettings != null) {
    if (siteSettings.containsKey('signatures_max_image_height') &&
        siteSettings['signatures_max_image_height'] != null &&
        siteSettings['signatures_max_image_height'] is! num) {
      throw const FormatException(
        'siteSettings.signatures_max_image_height 不是合法 num',
      );
    }
    _parseStrictOptionalString(siteSettings, 'signatures_show_in_categories');
    _parseStrictOptionalString(siteSettings, 'assign_statuses');
  }
}

_ParsedPreloadedHtmlResult _parsePreloadedHtmlInIsolate(List<Object?> input) {
  final html = input[0] as String;
  final baseUrl = input[1] as String;
  final preDecoded = input.length > 2 && input[2] is Map<String, dynamic>
      ? input[2] as Map<String, dynamic>
      : null;

  // 1. 提取 CSRF token
  String? csrfToken;
  final csrfMatch = RegExp(
    "<meta[^>]+name=[\"']csrf-token[\"'][^>]+content=[\"']([^\"']+)[\"']",
    caseSensitive: false,
  ).firstMatch(html);
  final rawCsrf = csrfMatch?.group(1);
  if (rawCsrf != null && rawCsrf.isNotEmpty) {
    csrfToken = _decodeHtmlEntities(rawCsrf);
  }

  // 2. 提取 shared_session_key
  String? sharedSessionKey;
  final sessionMatch = RegExp(
    "<meta[^>]+name=[\"']shared_session_key[\"'][^>]+content=[\"']([^\"']+)[\"']",
    caseSensitive: false,
  ).firstMatch(html);
  final rawSession = sessionMatch?.group(1);
  if (rawSession != null && rawSession.isNotEmpty) {
    sharedSessionKey = _decodeHtmlEntities(rawSession);
  }

  // 3. 提取 Turnstile sitekey
  String? turnstileSitekey;
  final sitekeyMatch = RegExp(
    r'data-sitekey="([0-9a-zA-Zx_-]+)"',
  ).firstMatch(html);
  final rawSitekey = sitekeyMatch?.group(1);
  if (rawSitekey != null && rawSitekey.isNotEmpty) {
    turnstileSitekey = rawSitekey;
  }

  // 4. 提取 discourse-base-uri
  var baseUri = '';
  final baseUriMatch = RegExp(
    "<meta[^>]+name=[\"']discourse-base-uri[\"'][^>]+content=[\"']([^\"']*)[\"']",
    caseSensitive: false,
  ).firstMatch(html);
  final rawBaseUri = baseUriMatch?.group(1) ?? '';
  if (rawBaseUri.isNotEmpty && rawBaseUri != '/') {
    final normalized = rawBaseUri.startsWith('/') ? rawBaseUri : '/$rawBaseUri';
    baseUri = normalized.endsWith('/')
        ? normalized.substring(0, normalized.length - 1)
        : normalized;
  }

  // 5. 提取 data-discourse-setup CDN 配置
  var hasDiscourseSetup = false;
  String? cdnUrl;
  String? s3CdnUrl;
  String? s3BaseUrl;
  final setupMatch = RegExp(
    r'''id=["']data-discourse-setup["'][^>]*>''',
    caseSensitive: false,
  ).firstMatch(html);
  if (setupMatch != null) {
    hasDiscourseSetup = true;
    final tag = setupMatch.group(0)!;
    String? extractAttr(String attrName) {
      final m = RegExp('''data-$attrName=["']([^"']+)["']''').firstMatch(tag);
      if (m == null) return null;
      final v = m.group(1);
      if (v == null || v.isEmpty) return null;
      return v.endsWith('/') ? v.substring(0, v.length - 1) : v;
    }

    cdnUrl = extractAttr('cdn');
    s3CdnUrl = extractAttr('s3-cdn');
    s3BaseUrl = extractAttr('s3-base-url');
  }

  // 6. 提取插件 JS 候选列表
  final pluginCandidates = extractPluginCandidatesFromHtml(html, baseUrl);

  _ParsedPreloadedHtmlResult buildMissingPreloadedResult() =>
      _ParsedPreloadedHtmlResult(
        hasPreloadedData: false,
        hasCorruptPreloadedData: false,
        turnstileSitekey: turnstileSitekey,
      );

  _ParsedPreloadedHtmlResult buildCorruptPreloadedResult() =>
      const _ParsedPreloadedHtmlResult(
        hasPreloadedData: false,
        hasCorruptPreloadedData: true,
      );

  // 7. 复用 WebViewHttpAdapter 透传的预解码结果，或统一经 PreloadedHtmlParser
  // O(N) 线性扫描提取并解码 data-preloaded（跳过注释与非活动容器，兼容新旧两版）。
  Map<String, dynamic>? preloaded = preDecoded;
  if (preloaded == null) {
    final payload = PreloadedHtmlParser.extractPayload(html);
    if (payload == null) {
      return buildMissingPreloadedResult();
    }
    try {
      final unescaped = payload.htmlEntityEncoded
          ? _decodeHtmlEntities(payload.raw)
          : payload.raw;
      preloaded = _asStringMap(jsonDecode(unescaped));
    } catch (_) {
      preloaded = null;
    }
    if (preloaded == null) {
      return buildCorruptPreloadedResult();
    }
  }

  try {
    final rawCurrentUser = _parseStrictJsonMap(preloaded, 'currentUser');
    final currentUser =
        rawCurrentUser != null && rawCurrentUser.isEmpty ? null : rawCurrentUser;
    final siteSettings = _parseStrictJsonMap(preloaded, 'siteSettings');
    final site = _parseStrictJsonMap(preloaded, 'site');
    final topicTrackingStateMeta = _parseStrictJsonMap(
      preloaded,
      'topicTrackingStateMeta',
    );
    final topicTrackingStates = _parseStrictJsonListOfMaps(
      preloaded,
      'topicTrackingStates',
    );
    final customEmoji = _parseStrictJsonListOfMaps(preloaded, 'customEmoji');

    // 在跨 Isolate 发布结果之前校验 site / siteSettings 全部结构字段，
    // 消除主 isolate 中任何未经校验强转导致的异常与部分字段残留。
    _validateOptionalTypedFields(site, siteSettings);

    List<String>? enabledReactions;
    String? longPollingBaseUrl;
    if (siteSettings != null) {
      final reactionsStr = _parseStrictOptionalString(
        siteSettings,
        'discourse_reactions_enabled_reactions',
      );
      if (reactionsStr != null && reactionsStr.isNotEmpty) {
        enabledReactions = reactionsStr.split('|');
      }
      final pollingUrl = _parseStrictOptionalString(
        siteSettings,
        'long_polling_base_url',
      );
      if (pollingUrl != null && pollingUrl.isNotEmpty && pollingUrl != '/') {
        longPollingBaseUrl = pollingUrl.endsWith('/')
            ? pollingUrl.substring(0, pollingUrl.length - 1)
            : pollingUrl;
      }
    }

    // 8. 在同一次后台 Isolate 内直接解析 topic_list 并构造 TopicListResponse，
    // 彻底消除二次 compute 与中间 Map 跨 Isolate 深拷贝。
    TopicListResponse? initialTopicList;
    for (final key in const ['topicList', 'topic_list', 'latest']) {
      if (!preloaded.containsKey(key)) continue;
      try {
        final topicMap = _parseStrictJsonMap(preloaded, key);
        if (topicMap != null) {
          initialTopicList = TopicListResponse.fromJson(topicMap);
          break;
        }
      } catch (_) {
        // 单个 topic_list 解析异常不影响其他预加载字段恢复
      }
    }

    return _ParsedPreloadedHtmlResult(
      hasPreloadedData: true,
      csrfToken: csrfToken,
      sharedSessionKey: sharedSessionKey,
      turnstileSitekey: turnstileSitekey,
      baseUri: baseUri,
      hasDiscourseSetup: hasDiscourseSetup,
      cdnUrl: cdnUrl,
      s3CdnUrl: s3CdnUrl,
      s3BaseUrl: s3BaseUrl,
      pluginCandidates: pluginCandidates,
      currentUser: currentUser,
      siteSettings: siteSettings,
      site: site,
      topicTrackingStateMeta: topicTrackingStateMeta,
      topicTrackingStates: topicTrackingStates,
      customEmoji: customEmoji,
      enabledReactions: enabledReactions,
      longPollingBaseUrl: longPollingBaseUrl,
      initialTopicList: initialTopicList,
    );
  } catch (_) {
    // 关键预加载字段类型损坏时统一降级为 hasCorruptPreloadedData: true，
    // 绝不更新 CSRF / sharedSessionKey / cdnUrl 或任何现有有效会话状态。
    return buildCorruptPreloadedResult();
  }
}
/// 从首页 HTML 中扫描插件 JS URL，并按结构特征分层排序：
/// 1. `data-official="false"` 的非 `_chunk.` 插件主包（站点自定义插件优先）
/// 2. 其他 `<script>` 中的非 `_chunk.` 插件主包
/// 3. `_chunk.` 分包及非 `<script>` 标签中出现的 `/plugins/*.js`（全量兜底）
@visibleForTesting
List<String> extractPluginCandidatesFromHtml(String html, String baseUrl) {
  final nonOfficialMain = <String>[];
  final otherMain = <String>[];
  final fallback = <String>[];
  final seen = <String>{};

  void addCandidate(List<String> bucket, String? raw) {
    if (raw == null || raw.isEmpty) return;
    final normalized = _normalizePluginCandidateUrl(raw, baseUrl);
    if (normalized == null) return;
    if (seen.add(normalized)) {
      bucket.add(normalized);
    }
  }

  final scriptTagPattern = RegExp(r'<script\b[^>]*>', caseSensitive: false);
  final srcAttrPattern = RegExp(
    r'''\bsrc\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s>]+))''',
    caseSensitive: false,
  );
  final nonOfficialPattern = RegExp(
    r'''\bdata-official\s*=\s*(?:"false"|'false'|false\b)''',
    caseSensitive: false,
  );

  for (final tagMatch in scriptTagPattern.allMatches(html)) {
    final tag = tagMatch.group(0)!;
    if (!tag.contains('/plugins/')) continue;
    final srcMatch = srcAttrPattern.firstMatch(tag);
    if (srcMatch == null) continue;
    final rawSrc = srcMatch.group(1) ?? srcMatch.group(2) ?? srcMatch.group(3);
    if (rawSrc == null) continue;
    final trimmed = _trimPluginJsUrl(rawSrc);
    if (trimmed == null) continue;
    final isChunk = _isPluginChunkUrl(trimmed);
    if (!isChunk && nonOfficialPattern.hasMatch(tag)) {
      addCandidate(nonOfficialMain, trimmed);
    } else if (!isChunk) {
      addCandidate(otherMain, trimmed);
    } else {
      addCandidate(fallback, trimmed);
    }
  }

  // 全文兜底扫描（兼容 modulepreload 等非 <script src> 引用）。
  var index = 0;
  while (true) {
    final pluginIndex = html.indexOf('/plugins/', index);
    if (pluginIndex < 0) break;

    final raw = _extractPluginCandidateAround(html, pluginIndex);
    index = pluginIndex + '/plugins/'.length;
    if (raw == null) continue;
    addCandidate(_isPluginChunkUrl(raw) ? fallback : otherMain, raw);
  }

  return [...nonOfficialMain, ...otherMain, ...fallback];
}

bool _isPluginChunkUrl(String url) =>
    url.contains('_chunk.') || url.contains('_chunk-');

String? _trimPluginJsUrl(String raw) {
  if (!raw.contains('/assets/') || !raw.contains('/plugins/')) return null;
  if (!raw.startsWith('http://') &&
      !raw.startsWith('https://') &&
      !raw.startsWith('/assets/')) {
    return null;
  }
  final jsIndex = raw.indexOf('.js', raw.indexOf('/plugins/'));
  if (jsIndex < 0) return null;
  final afterJs = jsIndex + '.js'.length;
  if (afterJs >= raw.length || raw.codeUnitAt(afterJs) != 0x3f) {
    raw = raw.substring(0, afterJs);
  }
  return raw.isEmpty ? null : raw;
}

String? _extractPluginCandidateAround(String html, int pluginIndex) {
  var start = pluginIndex;
  while (start > 0 && !_isPluginCandidateBoundary(html.codeUnitAt(start - 1))) {
    start--;
  }

  var end = pluginIndex + '/plugins/'.length;
  while (end < html.length && !_isPluginCandidateBoundary(html.codeUnitAt(end))) {
    end++;
  }

  return _trimPluginJsUrl(html.substring(start, end));
}

bool _isPluginCandidateBoundary(int codeUnit) {
  return codeUnit == 0x22 || // "
      codeUnit == 0x27 || // '
      codeUnit == 0x3c || // <
      codeUnit == 0x3e || // >
      codeUnit == 0x20 ||
      codeUnit == 0x09 ||
      codeUnit == 0x0a ||
      codeUnit == 0x0d;
}

String? _normalizePluginCandidateUrl(String raw, String baseUrl) {
  final cleaned = raw.replaceAll('&amp;', '&');
  try {
    final base = Uri.parse(baseUrl);
    return base.resolve(cleaned).toString();
  } catch (_) {
    return null;
  }
}
