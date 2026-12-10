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
  Map<String, dynamic>? _topicListData; // 首页话题列表原始数据
  TopicListResponse? _cachedTopicListResponse; // 缓存的已解析话题列表
  Completer<TopicListResponse?>? _topicListResponseCompleter;
  List<Map<String, dynamic>>? _customEmoji; // 自定义 emoji
  List<Map<String, dynamic>>? _topicTrackingStates; // 话题追踪状态
  String? _topicTrackingStatesRawJson;
  Completer<List<Map<String, dynamic>>?>? _topicTrackingStatesCompleter;
  List<String>? _enabledReactions;
  String? _sharedSessionKey; // MessageBus 跨域认证 key
  String? _longPollingBaseUrl; // MessageBus 独立域名
  String _baseUri = ''; // Discourse 子路径前缀（如 /forum）
  String? _cdnUrl; // CDN 域名（从 data-discourse-setup 提取）
  String? _s3CdnUrl; // S3 CDN 域名（如 https://cdn3.linux.do）
  String? _s3BaseUrl; // S3 基础 URL（如 //linuxdo-uploads.s3.linux.do）
  List<String>? _pluginCandidates; // 首页 HTML 中扫到的 plugin js url 列表
  bool _hasDiscourseSetup = false; // 是否提取到 data-discourse-setup 标签
  bool _loaded = false;
  int _resetEpoch = 0;
  int? _activeLoadEpoch;
  int? _activeLoadGeneration;
  Future<void>? _activeLoadFuture;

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

  /// 确保预加载数据已准备好
  Future<void> ensureLoaded({bool skipWebViewAdapter = false}) async {
    await _ensureLoaded(skipWebViewAdapter: skipWebViewAdapter);
  }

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
    if (_topicTrackingStates != null) return _topicTrackingStates;
    if (_topicTrackingStatesRawJson == null &&
        _topicTrackingStatesCompleter == null) {
      return null;
    }
    await _decodeTopicTrackingStatesAsync();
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
    await _ensureLoaded();
    if (_cachedTopicListResponse != null) {
      final response = _cachedTopicListResponse;
      _cachedTopicListResponse = null;
      _topicListData = null;
      _topicListResponseCompleter = null;
      return response;
    }
    if (_topicListData == null && _topicListResponseCompleter == null) {
      return null;
    }

    try {
      if (_cachedTopicListResponse == null &&
          _topicListResponseCompleter != null) {
        await _topicListResponseCompleter!.future;
      }
      if (_cachedTopicListResponse == null) return null;
      final response = _cachedTopicListResponse;
      _cachedTopicListResponse = null;
      _topicListData = null;
      _topicListResponseCompleter = null;
      return response;
    } catch (e) {
      debugPrint('[PreloadedData] 解析 topic_list 失败: $e');
      _topicListData = null;
      _topicListResponseCompleter = null;
      return null;
    }
  }

  /// 检查是否有预加载的话题列表可用
  bool get hasInitialTopicList =>
      _cachedTopicListResponse != null ||
      _topicListData != null ||
      _topicListResponseCompleter != null;

  /// 同步获取预加载的话题列表（如果已加载）
  /// 返回 TopicListResponse 或 null
  /// 注意：此方法会消费数据，只能调用一次
  TopicListResponse? getInitialTopicListSync() {
    if (_cachedTopicListResponse == null) return null;
    final response = _cachedTopicListResponse;
    _cachedTopicListResponse = null; // 消费后清除
    _topicListData = null;
    _topicListResponseCompleter = null;
    return response;
  }

  /// 强制刷新预加载数据
  Future<void> refresh() async {
    _resetEpoch++;
    _clearCachedData();
    await _loadPreloadedData();
  }

  /// 直接从已有 HTML 快照恢复预加载数据。
  ///
  /// 适用于登录 WebView 已经拿到完整页面的场景，避免重复请求首页。
  /// 返回是否成功解析到 data-preloaded。
  Future<bool> hydrateFromHtml(String html) async {
    final startEpoch = ++_resetEpoch;
    final generation = AuthSession().generation;
    _clearCachedData();
    final preloaded = await PreloadedHtmlParser.parseHtmlInIsolate(html);
    if (_resetEpoch != startEpoch || !AuthSession().isValid(generation)) {
      return false;
    }
    if (preloaded == null) {
      debugPrint('[PreloadedData] HTML 快照不包含可用的 data-preloaded');
      return false;
    }
    if (!_isPreloadedComplete(
      html,
      preloaded,
      requireReusableBootstrap: true,
    )) {
      debugPrint('[PreloadedData] HTML 快照缺少完整引导数据，跳过恢复');
      return false;
    }
    // 提交前推进代次并清空缓存（含可能被并发 HTTP 先写入的会话级字段）：
    // 既避免与在途 ensureLoaded() 混合写入，也防止旧 HTTP 响应的
    // sharedSessionKey / longPollingBaseUrl 残留在登录快照用户缓存中。
    final commitEpoch = ++_resetEpoch;
    _clearCachedData(clearSessionFields: true);
    if (!_applyParsedPreloadedHtml(
      html,
      preloaded,
      epoch: commitEpoch,
      generation: generation,
      requireReusableBootstrap: true,
    )) {
      debugPrint(
        '[PreloadedData] HTML 快照缺少完整引导数据或解析失败: '
        'hasSetup=$_hasDiscourseSetup, '
        'hasCurrentUser=${_currentUser != null && _currentUser!.isNotEmpty}, '
        'hasSiteSettings=${_siteSettings != null}, '
        'hasSite=${_site != null}',
      );
      return false;
    }

    _loaded = true;
    debugPrint('[PreloadedData] 已从 HTML 快照恢复数据');
    return true;
  }

  void _clearCachedData({bool clearSessionFields = false}) {
    _loaded = false;
    _currentUser = null;
    _siteSettings = null;
    AvatarUrl.configure(_siteSettings?['avatar_sizes']);
    _site = null;
    _topicListData = null;
    _cachedTopicListResponse = null;
    _topicListResponseCompleter = null;
    _customEmoji = null;
    _topicTrackingStates = null;
    _topicTrackingStatesRawJson = null;
    _topicTrackingStatesCompleter = null;
    _enabledReactions = null;
    _topicTrackingStateMeta = null;
    _hasDiscourseSetup = false;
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
    _currentUser = currentUser;
    _siteSettings = siteSettings;
    if (loaded != null) _loaded = loaded;
    AvatarUrl.configure(_siteSettings?['avatar_sizes']);
  }

  void reset() {
    _resetEpoch++;
    _clearCachedData();
    _baseUri = '';
    _cdnUrl = null;
    _s3CdnUrl = null;
    _s3BaseUrl = null;
    _sharedSessionKey = null;
    _longPollingBaseUrl = null;
    _pluginCandidates = null;
  }

  /// 确保数据已加载
  Future<void> _ensureLoaded({bool skipWebViewAdapter = false}) async {
    if (_loaded) return;
    final inFlight = _activeLoadFuture;
    if (inFlight != null &&
        _activeLoadEpoch == _resetEpoch &&
        _activeLoadGeneration == AuthSession().generation) {
      try {
        await inFlight;
      } catch (_) {
        // 同代在途请求失败后，由当前调用方重新发起尝试。
      }
      if (_loaded) return;
    }
    await _loadPreloadedData(skipWebViewAdapter: skipWebViewAdapter);
  }

  /// 加载预加载数据
  Future<void> _loadPreloadedData({bool skipWebViewAdapter = false}) async {
    final generation = AuthSession().generation;
    final resetEpoch = _resetEpoch;
    final existing = _activeLoadFuture;
    if (existing != null &&
        _activeLoadEpoch == resetEpoch &&
        _activeLoadGeneration == generation) {
      return existing;
    }
    late final Future<void> loadFuture;
    loadFuture = _runLoadPreloadedData(
      generation: generation,
      resetEpoch: resetEpoch,
      skipWebViewAdapter: skipWebViewAdapter,
    ).whenComplete(() {
      if (identical(_activeLoadFuture, loadFuture)) {
        _activeLoadFuture = null;
        _activeLoadEpoch = null;
        _activeLoadGeneration = null;
      }
    });
    _activeLoadFuture = loadFuture;
    _activeLoadEpoch = resetEpoch;
    _activeLoadGeneration = generation;
    return loadFuture;
  }

  Future<void> _runLoadPreloadedData({
    required int generation,
    required int resetEpoch,
    required bool skipWebViewAdapter,
  }) async {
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

    if (!AuthSession().isValid(generation) || _resetEpoch != resetEpoch) {
      // 已被新会话、reset()、refresh() 或 hydrateFromHtml() 接管：过期任务直接退出，不清空新缓存。
      return;
    }

    final rawData = response.data;
    if (rawData is! String) {
      throw const FormatException('首页响应不是有效的 HTML 文本');
    }
    final preDecoded = response.requestOptions.extra.remove(
      WebViewHttpAdapter.decodedPreloadedExtraKey,
    );
    final preloaded = preDecoded is Map<String, dynamic>
        ? preDecoded
        : await PreloadedHtmlParser.parseHtmlInIsolate(rawData);
    if (!AuthSession().isValid(generation) || _resetEpoch != resetEpoch) {
      return;
    }
    if (preloaded == null ||
        !_applyParsedPreloadedHtml(
          rawData,
          preloaded,
          epoch: resetEpoch,
          generation: generation,
          requireReusableBootstrap: false,
        )) {
      // 保留未加载状态，让启动页展示失败并允许重新请求。
      throw const FormatException('首页 HTML 未解析出有效的 data-preloaded 数据');
    }
    debugPrint('[PreloadedData] 数据加载成功');
    _loaded = true;
    // 预热完成后仅更新站点基础数据和 sitekey。cf_clearance 自动续期
    // 由 BrowserTrustCoordinator 统一判断启动，避免预加载服务绕过生命周期门禁。
  }

  static final RegExp _discourseSetupTagPattern = RegExp(
    r'''id=["']data-discourse-setup["'][^>]*>''',
    caseSensitive: false,
  );

  /// 匿名与登录态都应至少包含站点配置或站点元信息，避免空 `{}` 被永久标成已加载。
  bool _hasMinimumBootstrapData() {
    return _siteSettings != null || _site != null;
  }

  /// 纯只读校验预加载映射与 HTML 是否满足引导完整性要求，
  /// 在写入 CSRF token、`sharedSessionKey` 等任何会话/单例状态前调用。
  bool _isPreloadedComplete(
    String html,
    Map<String, dynamic> preloaded, {
    required bool requireReusableBootstrap,
  }) {
    final currentUser = preloaded['currentUser'];
    final siteSettings = preloaded['siteSettings'];
    final site = preloaded['site'];
    if (currentUser != null && currentUser is! Map<String, dynamic>) {
      return false;
    }
    if (siteSettings != null && siteSettings is! Map<String, dynamic>) {
      return false;
    }
    if (site != null && site is! Map<String, dynamic>) {
      return false;
    }
    if (preloaded['topicTrackingStateMeta'] != null &&
        preloaded['topicTrackingStateMeta'] is! Map<String, dynamic>) {
      return false;
    }
    if (preloaded['customEmoji'] != null &&
        preloaded['customEmoji'] is! List) {
      return false;
    }
    final hasCurrentUser = currentUser is Map && currentUser.isNotEmpty;
    final hasSiteSettings = siteSettings is Map<String, dynamic>;
    final hasSite = site is Map<String, dynamic>;
    if (requireReusableBootstrap) {
      final hasSetup = _discourseSetupTagPattern.hasMatch(html);
      return hasSetup && hasCurrentUser && hasSiteSettings && hasSite;
    }
    return hasSiteSettings || hasSite;
  }

  /// 将已解码的首页预加载数据与 HTML 元信息原子写入当前缓存。
  ///
  /// 先做纯只读完整性校验，只有满足引导要求且核心字段解析成功后，才提交
  /// CSRF / `sharedSessionKey` / CDN 等会话数据并启动后台 isolate 解析，
  /// 避免被拒绝的快照污染会话或回写脏状态。
  bool _applyParsedPreloadedHtml(
    String html,
    Map<String, dynamic> preloaded, {
    required int epoch,
    required int generation,
    required bool requireReusableBootstrap,
  }) {
    if (!_isPreloadedComplete(
      html,
      preloaded,
      requireReusableBootstrap: requireReusableBootstrap,
    )) {
      return false;
    }
    if (!_applyPreloadedMapSync(preloaded)) {
      _resetEpoch++;
      _clearCachedData();
      return false;
    }
    _extractCdnUrlFromHtml(html);
    final isComplete = requireReusableBootstrap
        ? _hasReusableBootstrapData()
        : _hasMinimumBootstrapData();
    if (!isComplete) {
      _resetEpoch++;
      _clearCachedData();
      return false;
    }
    _extractCsrfTokenFromHtml(html);
    _extractSharedSessionKeyFromHtml(html);
    _extractTurnstileSitekeyFromHtml(html);
    _extractBaseUriFromHtml(html);
    _extractPluginCandidatesInBackground(
      html,
      epoch: epoch,
      generation: generation,
    );
    _parseTopicListFromPreloaded(
      preloaded,
      epoch: epoch,
      generation: generation,
    );
    return true;
  }

  void _extractCsrfTokenFromHtml(String html) {
    final match = RegExp(
      "<meta[^>]+name=[\"']csrf-token[\"'][^>]+content=[\"']([^\"']+)[\"']",
      caseSensitive: false,
    ).firstMatch(html);
    if (match == null) return;
    final raw = match.group(1);
    if (raw == null || raw.isEmpty) return;
    final decoded = raw
        .replaceAll('&quot;', '"')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&#39;', "'");
    _cookieSync.setCsrfToken(decoded);
  }

  /// 从 HTML 中提取 shared_session_key（MessageBus 跨域认证）
  void _extractSharedSessionKeyFromHtml(String html) {
    final match = RegExp(
      "<meta[^>]+name=[\"']shared_session_key[\"'][^>]+content=[\"']([^\"']+)[\"']",
      caseSensitive: false,
    ).firstMatch(html);
    if (match == null) return;
    final raw = match.group(1);
    if (raw == null || raw.isEmpty) return;
    _sharedSessionKey = raw
        .replaceAll('&quot;', '"')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&#39;', "'");
    debugPrint('[PreloadedData] sharedSessionKey 提取成功');
  }

  /// 从 HTML 中提取 Turnstile sitekey（cf_clearance 自动续期用）
  void _extractTurnstileSitekeyFromHtml(String html) {
    final match = RegExp(r'data-sitekey="([0-9a-zA-Zx_-]+)"').firstMatch(html);
    if (match == null) return;
    final sitekey = match.group(1);
    if (sitekey != null && sitekey.isNotEmpty) {
      CfClearanceRefreshService().updateSitekey(sitekey);
    }
  }

  /// 从 HTML 中提取 CDN 配置（data-discourse-setup meta 标签）
  void _extractCdnUrlFromHtml(String html) {
    // 找到 data-discourse-setup 标签的完整内容
    final tagMatch = RegExp(
      r'''id=["']data-discourse-setup["'][^>]*>''',
      caseSensitive: false,
    ).firstMatch(html);
    if (tagMatch == null) return;
    _hasDiscourseSetup = true;
    final tag = tagMatch.group(0)!;

    String? extractAttr(String attrName) {
      final m = RegExp('''data-$attrName=["']([^"']+)["']''').firstMatch(tag);
      if (m == null) return null;
      final v = m.group(1);
      if (v == null || v.isEmpty) return null;
      return v.endsWith('/') ? v.substring(0, v.length - 1) : v;
    }

    _cdnUrl = extractAttr('cdn');
    _s3CdnUrl = extractAttr('s3-cdn');
    _s3BaseUrl = extractAttr('s3-base-url');

    if (_cdnUrl != null) {
      debugPrint('[PreloadedData] cdnUrl: $_cdnUrl');
    }
    if (_s3CdnUrl != null) {
      debugPrint(
        '[PreloadedData] s3CdnUrl: $_s3CdnUrl, s3BaseUrl: $_s3BaseUrl',
      );
    }
  }

  /// 从首页 HTML 扫出 plugin js url 列表。
  ///
  /// 这是 WebView session bootstrap 的优化数据，不是启动页展示的必要数据。
  /// 全 HTML 正则扫描可能较重，因此放到后台 isolate 异步填充，避免阻塞
  /// PreheatLogo 动画和预加载关键路径。未及时产出时 bootstrap 会降级为
  /// 自己 fetch 首页扫描，功能不受影响。
  void _extractPluginCandidatesInBackground(
    String html, {
    required int epoch,
    required int generation,
  }) {
    final baseUrl = AppConstants.baseUrl;
    unawaited(() async {
      try {
        // 让当前解析流程先归还事件循环，避免在同一帧继续抢 UI isolate。
        await Future<void>.delayed(Duration.zero);
        final ordered = await compute<List<String>, List<String>>(
          _extractPluginCandidatesInIsolate,
          [html, baseUrl],
        );
        if (!AuthSession().isValid(generation) || _resetEpoch != epoch) {
          return;
        }
        _pluginCandidates = ordered.isEmpty ? null : List.unmodifiable(ordered);
        if (ordered.isNotEmpty) {
          debugPrint(
            '[PreloadedData] pluginCandidates: ${ordered.length} items',
          );
        }
      } catch (e) {
        debugPrint('[PreloadedData] pluginCandidates 提取失败: $e');
      }
    }());
  }

  bool _hasReusableBootstrapData() {
    return _hasDiscourseSetup &&
        _currentUser != null &&
        _currentUser!.isNotEmpty &&
        _siteSettings != null &&
        _site != null;
  }

  /// 从 HTML 中提取 discourse-base-uri（子路径部署前缀）
  void _extractBaseUriFromHtml(String html) {
    final match = RegExp(
      "<meta[^>]+name=[\"']discourse-base-uri[\"'][^>]+content=[\"']([^\"']*)[\"']",
      caseSensitive: false,
    ).firstMatch(html);

    final raw = match?.group(1) ?? '';
    if (raw.isEmpty || raw == '/') {
      _baseUri = '';
      return;
    }

    final normalized = raw.startsWith('/') ? raw : '/$raw';
    _baseUri = normalized.endsWith('/')
        ? normalized.substring(0, normalized.length - 1)
        : normalized;
    debugPrint('[PreloadedData] baseUri: $_baseUri');
  }

  /// 将外层与首屏核心 key 已解码的预加载映射同步写入单例缓存（不启动后台任务）。
  bool _applyPreloadedMapSync(Map<String, dynamic> preloaded) {
    try {

      // 解析 currentUser（已在 Isolate 中完成 jsonDecode）
      final rawCurrentUser = preloaded['currentUser'];
      if (rawCurrentUser is Map<String, dynamic>) {
        _currentUser = rawCurrentUser.isEmpty ? null : rawCurrentUser;
        debugPrint(
          '[PreloadedData] currentUser 解析成功: id=${_currentUser?['id']}, '
          'unread_notifications=${_currentUser?['unread_notifications']}, '
          'all_unread=${_currentUser?['all_unread_notifications_count']}',
        );
      }

      // 解析 siteSettings
      final rawSiteSettings = preloaded['siteSettings'];
      if (rawSiteSettings is Map<String, dynamic>) {
        _siteSettings = rawSiteSettings;
        AvatarUrl.configure(_siteSettings?['avatar_sizes']);

        // 提取 reactions 配置
        final reactionsStr =
            _siteSettings?['discourse_reactions_enabled_reactions'] as String?;
        if (reactionsStr != null && reactionsStr.isNotEmpty) {
          _enabledReactions = reactionsStr.split('|');
          debugPrint('[PreloadedData] reactions: $_enabledReactions');
        }

        // 提取 MessageBus 长轮询独立域名
        final pollingUrl = _siteSettings?['long_polling_base_url'] as String?;
        if (pollingUrl != null && pollingUrl.isNotEmpty && pollingUrl != '/') {
          _longPollingBaseUrl = pollingUrl.endsWith('/')
              ? pollingUrl.substring(0, pollingUrl.length - 1)
              : pollingUrl;
          debugPrint(
            '[PreloadedData] longPollingBaseUrl: $_longPollingBaseUrl',
          );
        }
      }

      // 解析 site（包含 categories、top_tags 等）
      if (preloaded.containsKey('site')) {
        _site = preloaded['site'] as Map<String, dynamic>;
        debugPrint(
          '[PreloadedData] site 解析成功, categories=${(_site?['categories'] as List?)?.length ?? 0}',
        );
      }

      // 解析 topicTrackingStateMeta（MessageBus 频道初始 ID）
      if (preloaded.containsKey('topicTrackingStateMeta')) {
        _topicTrackingStateMeta =
            preloaded['topicTrackingStateMeta'] as Map<String, dynamic>;
        debugPrint(
          '[PreloadedData] topicTrackingStateMeta: $_topicTrackingStateMeta',
        );
      }

      // 解析 topicTrackingStates（话题追踪状态）
      if (preloaded.containsKey('topicTrackingStates')) {
        final value = preloaded['topicTrackingStates'];
        if (value is List) {
          _topicTrackingStates = value.cast<Map<String, dynamic>>();
          _topicTrackingStatesRawJson = null;
          debugPrint(
            '[PreloadedData] topicTrackingStates: ${_topicTrackingStates?.length ?? 0} items',
          );
        } else if (value is String && value.isNotEmpty) {
          _topicTrackingStatesRawJson = value;
          _topicTrackingStates = null;
          debugPrint('[PreloadedData] topicTrackingStates 延迟解析');
        }
      }

      // 解析 customEmoji（自定义 emoji）
      if (preloaded.containsKey('customEmoji')) {
        _customEmoji = (preloaded['customEmoji'] as List)
            .cast<Map<String, dynamic>>();
        debugPrint(
          '[PreloadedData] customEmoji: ${_customEmoji?.length ?? 0} items',
        );
      }

      return true;
    } catch (e) {
      debugPrint('[PreloadedData] JSON 解析失败: $e');
      return false;
    }
  }

  /// 从预加载数据中解析话题列表
  void _parseTopicListFromPreloaded(
    Map<String, dynamic> preloaded, {
    required int epoch,
    required int generation,
  }) {
    // 尝试多个可能的 key
    final possibleKeys = ['topicList', 'topic_list', 'latest'];

    for (final key in possibleKeys) {
      if (preloaded.containsKey(key)) {
        try {
          final value = preloaded[key];
          if (value is String) {
            _decodeTopicListAsync(value, epoch: epoch, generation: generation);
            return;
          } else if (value is Map) {
            _topicListData = value as Map<String, dynamic>;
          }

          if (_topicListData != null) {
            final topicsCount =
                (_topicListData?['topic_list']?['topics'] as List?)?.length ??
                (_topicListData?['topics'] as List?)?.length ??
                0;
            debugPrint(
              '[PreloadedData] topic_list 解析成功 (key=$key), topics=$topicsCount',
            );
            _parseTopicListResponseAsync(
              _topicListData!,
              epoch: epoch,
              generation: generation,
            );
            return;
          }
        } catch (e) {
          debugPrint('[PreloadedData] 解析 $key 失败: $e');
        }
      }
    }
  }

  void _decodeTopicListAsync(
    String rawJson, {
    required int epoch,
    required int generation,
  }) {
    final completer = _topicListResponseCompleter ??=
        Completer<TopicListResponse?>();
    compute(_decodeTopicListInIsolate, rawJson)
        .then((decoded) {
          if (_resetEpoch != epoch || !AuthSession().isValid(generation)) {
            if (!completer.isCompleted) completer.complete(null);
            return;
          }
          if (decoded == null) {
            if (!completer.isCompleted) completer.complete(null);
            return;
          }
          _topicListData = decoded;
          final topicsCount =
              (_topicListData?['topic_list']?['topics'] as List?)?.length ??
              (_topicListData?['topics'] as List?)?.length ??
              0;
          debugPrint(
            '[PreloadedData] topic_list 解析成功 (async), topics=$topicsCount',
          );
          _parseTopicListResponseAsync(
            decoded,
            epoch: epoch,
            generation: generation,
          );
        })
        .catchError((e) {
          debugPrint('[PreloadedData] 异步解析 topic_list 失败: $e');
          if (!completer.isCompleted) completer.complete(null);
        });
  }

  void _parseTopicListResponseAsync(
    Map<String, dynamic> data, {
    required int epoch,
    required int generation,
  }) {
    final completer = _topicListResponseCompleter ??=
        Completer<TopicListResponse?>();
    compute(_parseTopicListInIsolate, data)
        .then((result) {
          if (_resetEpoch != epoch || !AuthSession().isValid(generation)) {
            if (!completer.isCompleted) completer.complete(null);
            return;
          }
          _cachedTopicListResponse = result;
          debugPrint('[PreloadedData] TopicListResponse 异步缓存成功');
          if (!completer.isCompleted) completer.complete(result);
        })
        .catchError((e) {
          debugPrint('[PreloadedData] 异步解析 TopicListResponse 失败: $e');
          if (!completer.isCompleted) completer.complete(null);
        });
  }

  Future<void> _decodeTopicTrackingStatesAsync() async {
    if (_topicTrackingStates != null) return;
    final pending = _topicTrackingStatesCompleter;
    if (pending != null) {
      await pending.future;
      return;
    }

    final rawJson = _topicTrackingStatesRawJson;
    if (rawJson == null || rawJson.isEmpty) return;

    final epoch = _resetEpoch;
    final generation = AuthSession().generation;
    final completer = Completer<List<Map<String, dynamic>>?>();
    _topicTrackingStatesCompleter = completer;
    try {
      final decoded = await compute(_decodeTopicTrackingStatesInIsolate, rawJson);
      if (_resetEpoch != epoch || !AuthSession().isValid(generation)) {
        completer.complete(null);
        return;
      }
      _topicTrackingStates = decoded;
      _topicTrackingStatesRawJson = null;
      debugPrint(
        '[PreloadedData] topicTrackingStates 异步解析成功: ${decoded?.length ?? 0} items',
      );
      completer.complete(decoded);
    } catch (e) {
      debugPrint('[PreloadedData] 异步解析 topicTrackingStates 失败: $e');
      completer.complete(null);
    } finally {
      if (identical(_topicTrackingStatesCompleter, completer)) {
        _topicTrackingStatesCompleter = null;
      }
    }
  }
}

Map<String, dynamic>? _decodeTopicListInIsolate(String rawJson) {
  final decoded = jsonDecode(rawJson);
  if (decoded is Map<String, dynamic>) {
    return decoded;
  }
  if (decoded is Map) {
    return decoded.cast<String, dynamic>();
  }
  return null;
}

List<Map<String, dynamic>>? _decodeTopicTrackingStatesInIsolate(
  String rawJson,
) {
  final decoded = jsonDecode(rawJson);
  if (decoded is! List) return null;
  return decoded.cast<Map<String, dynamic>>();
}

List<String> _extractPluginCandidatesInIsolate(List<String> input) =>
    extractPluginCandidatesFromHtml(input[0], input[1]);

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

TopicListResponse _parseTopicListInIsolate(Map<String, dynamic> json) =>
    TopicListResponse.fromJson(json);
