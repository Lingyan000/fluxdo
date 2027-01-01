import 'package:common_ui/common_ui.dart';

import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../pages/topic_detail_page/topic_detail_page.dart';
import '../pages/user_profile_page.dart';
import '../pages/group_page.dart';
import '../pages/groups_page.dart';
import '../pages/chat/channel/chat_channel_page.dart';
import '../pages/search_page.dart';
import '../pages/tag_topics_page.dart';
import '../utils/category_navigation.dart';
import '../utils/linux_do_host.dart';
import '../pages/webview_login_page.dart';
import '../pages/webview_page.dart';
import '../constants.dart';
import '../modules/mini_apps/mini_app_navigation.dart';
import '../modules/metaverse/metaverse_link_router.dart';
import '../modules/metaverse/plugin/metaverse_plugin_file_service.dart';
import '../navigation/nav_action_bus.dart';
import '../utils/discourse_url_parser.dart';
import '../providers/core_providers.dart';
import '../widgets/common/loading_dialog.dart';
import 'navigation/app_route_observer.dart';
import 'user_api_key_login_flow.dart';
import 'user_api_key_service.dart';

/// Deep Link 服务
/// 处理从外部链接打开应用的场景
class DeepLinkService {
  DeepLinkService._();
  static final DeepLinkService _instance = DeepLinkService._();
  static DeepLinkService get instance => _instance;

  final AppLinks _appLinks = AppLinks();
  StreamSubscription<Uri>? _linkSubscription;
  BuildContext? _navigatorContext;
  bool _initialized = false;

  /// 防重复：短时间内重复到达的同一链接只处理一次（如初始链接与流事件重复、
  /// 系统重复派发同一 intent）。
  static const Duration _duplicateWindow = Duration(seconds: 2);
  static const Duration _recentLinkTtl = Duration(seconds: 10);
  final Map<String, DateTime> _recentLinks = <String, DateTime>{};

  /// 当前由深链打开且仍在页面栈中的链接 key，避免同一链接在页面已打开时
  /// 再次压入重复页面。
  String? _activeLinkKey;

  /// 邮箱登录成功回调（用于 Onboarding 页面完成引导）
  VoidCallback? onEmailLoginSuccess;

  /// 初始化服务
  /// 在主页面初始化后调用
  void initialize(BuildContext context) {
    _navigatorContext = context;

    if (_initialized) return;
    _initialized = true;

    // 处理应用冷启动时的链接
    _handleInitialLink();

    // 监听后续链接
    _linkSubscription = _appLinks.uriLinkStream.listen(_handleLink);
  }

  /// 更新导航 context
  void updateContext(BuildContext context) {
    _navigatorContext = context;
  }

  /// 处理初始链接（冷启动）
  Future<void> _handleInitialLink() async {
    try {
      final uri = await _appLinks.getInitialLink();
      if (uri != null) {
        // 延迟处理，确保导航 context 已就绪
        await Future.delayed(const Duration(milliseconds: 500));
        _handleLink(uri);
      }
    } catch (e) {
      debugPrint('DeepLinkService: 获取初始链接失败: $e');
    }
  }

  /// 处理外部或应用内链接，入口内会先校验可处理的 scheme 和 host
  void handleUri(Uri uri) {
    _handleLink(uri);
  }

  @visibleForTesting
  bool canHandleUri(Uri uri) => _canHandleUri(uri);

  /// 链接去重 key：统一 scheme/host 大小写、去掉默认端口与末尾斜杠。
  static String _linkKey(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    final normalizedScheme = isLinuxDoHttpScheme(scheme) ? 'https' : scheme;
    var host = uri.host.toLowerCase();
    if (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    final port = uri.hasPort ? uri.port : null;
    final keepPort = port != null && port != 80 && port != 443;
    var path = uri.path;
    if (path.isEmpty) {
      path = '/';
    } else if (path.length > 1 && path.endsWith('/')) {
      path = path.replaceFirst(RegExp(r'/+$'), '');
    }
    final query = uri.hasQuery ? '?${uri.query}' : '';
    final fragment = uri.hasFragment ? '#${uri.fragment}' : '';
    return '$normalizedScheme://$host${keepPort ? ':$port' : ''}'
        '$path$query$fragment';
  }

  void _pruneRecentLinks(DateTime now) {
    _recentLinks.removeWhere(
      (_, handledAt) => now.difference(handledAt) >= _recentLinkTtl,
    );
  }

  bool _isDuplicateLink(String key, DateTime now) {
    if (_activeLinkKey == key) return true;
    _pruneRecentLinks(now);
    final handledAt = _recentLinks[key];
    return handledAt != null && now.difference(handledAt) < _duplicateWindow;
  }

  void _rememberLink(String key, DateTime now) {
    _recentLinks[key] = now;
    _pruneRecentLinks(now);
  }

  /// 处理链接
  Future<void> _handleLink(Uri uri) async {
    final now = DateTime.now();
    if (MetaversePluginFileService.instance.handleUri(uri)) {
      _rememberLink(_linkKey(uri), now);
      return;
    }
    if (_navigatorContext == null) {
      debugPrint('DeepLinkService: 导航 context 未就绪');
      return;
    }

    final context = _navigatorContext!;
    if (!context.mounted) {
      debugPrint('DeepLinkService: 导航 context 已失效');
      return;
    }
    final url = uri.toString();

    if (!_canHandleUri(uri)) {
      debugPrint('DeepLinkService: 未知链接类型 $url');
      return;
    }

    final linkKey = _linkKey(uri);
    if (_isDuplicateLink(linkKey, now)) {
      debugPrint('DeepLinkService: 忽略重复链接 $url');
      return;
    }
    _rememberLink(linkKey, now);

    debugPrint('DeepLinkService: 收到链接 $url');

    // 浏览器授权登录回调:discourse://auth_redirect?payload=...
    // (discourse:// 是站点 auth_redirect 默认白名单 scheme,App 已注册)
    if (UserApiKeyService().isAuthRedirect(uri)) {
      UserApiKeyLoginFlow.instance.handleCallback(uri);
      return;
    }

    // 自定义 scheme (fluxdo://...)
    if (uri.scheme.toLowerCase() == 'fluxdo') {
      _handleCustomScheme(context, uri, linkKey);
      return;
    }

    if (await openMiniAppLink(context, url)) return;
    if (!context.mounted) return;

    // 已开启的服务声明式链接（如 cdk.linux.do/receive/:id）；第三方插件
    // 不能覆盖论坛内链，未命中或服务未开启时继续走下面的内置路由。
    if (await openMetaverseLink(context, url)) return;
    if (!context.mounted) return;

    // 邮箱链接登录：/session/email-login/{token}
    if (isLinuxDoHost(uri.host) &&
        uri.path.startsWith('/session/email-login/')) {
      await _handleEmailLogin(context, url, linkKey);
      return;
    }

    final directoryInfo = DiscourseUrlParser.parseGroupDirectory(url);
    if (directoryInfo != null) {
      _pushPage(
        context,
        linkKey,
        (_) => GroupsPage(
          initialFilter: directoryInfo.filter,
          initialType: directoryInfo.type,
          initialOrder: directoryInfo.order,
          initialAscending: directoryInfo.ascending,
          username: directoryInfo.username,
        ),
      );
      return;
    }

    final groupInfo = DiscourseUrlParser.parseGroup(url);
    if (groupInfo != null) {
      _pushPage(
        context,
        linkKey,
        (_) => GroupPage(
          name: groupInfo.name,
          initialSection: groupInfo.section,
          initialActivityFilter: groupInfo.activityFilter,
          initialCategoryId: groupInfo.categoryId,
        ),
      );
      return;
    }

    final categoryInfo = DiscourseUrlParser.parseCategory(url);
    if (categoryInfo != null) {
      await openCategoryPage(context, categoryInfo.categoryId);
      return;
    }

    // 聊天链接必须在话题分支之前：thread 形态 /chat/c/-/:cid/t/:tid/:mid
    // 里的 "/t/数字" 会被话题正则误命中。
    final chatInfo = DiscourseUrlParser.parseChat(uri.path);
    if (chatInfo != null) {
      _pushPage(
        context,
        linkKey,
        (_) => ChatChannelPage(
          channelId: chatInfo.channelId,
          threadId: chatInfo.threadId,
          initialMessageId: chatInfo.messageId,
        ),
      );
      return;
    }

    // 尝试匹配用户链接 /u/username
    final userInfo = DiscourseUrlParser.parseUser(uri.path);
    if (userInfo != null) {
      _pushPage(
        context,
        linkKey,
        (_) => UserProfilePage(username: userInfo.username),
      );
      return;
    }

    // 尝试匹配话题链接（带 ID）：/t/123、/t/123/5、/t/topic-slug/123 等
    final topicInfo = DiscourseUrlParser.parseTopic(uri.path);
    if (topicInfo != null) {
      _pushPage(
        context,
        linkKey,
        (_) => TopicDetailPage(
          topicId: topicInfo.topicId,
          scrollToPostNumber: topicInfo.postNumber,
        ),
      );
      return;
    }

    // 尝试匹配话题链接（只有 slug）：/t/topic-slug
    final topicSlug = DiscourseUrlParser.parseTopicSlug(uri.path);
    if (topicSlug != null) {
      await _handleTopicBySlug(context, topicSlug, linkKey);
      return;
    }

    final tag = DiscourseUrlParser.parseTag(uri.path);
    if (tag != null && tag.isNotEmpty) {
      _pushPage(context, linkKey, (_) => TagTopicsPage(tagName: tag));
      return;
    }

    if (DiscourseUrlParser.isHomepage(url)) {
      _openHome(context);
      return;
    }

    if (uri.path == '/search') {
      final query =
          uri.queryParameters['q'] ?? uri.queryParameters['search_query'];
      _pushPage(context, linkKey, (_) => SearchPage(initialQuery: query));
      return;
    }

    // 其他 linux.do 链接（含各子域名服务）：使用内置浏览器
    if (isLinuxDoUri(uri)) {
      await _openInWebView(context, url, linkKey);
      return;
    }

    debugPrint('DeepLinkService: 未知链接类型 $url');
  }

  /// 压入深链目标页面，并记录当前活跃链接用于重复打开保护。
  void _pushPage(
    BuildContext context,
    String linkKey,
    WidgetBuilder builder, {
    RouteSettings? settings,
  }) {
    _activeLinkKey = linkKey;
    unawaited(
      Navigator.of(context)
          .push(InteractionPageRoute(builder: builder, settings: settings))
          .whenComplete(() {
            if (_activeLinkKey == linkKey) {
              _activeLinkKey = null;
            }
          }),
    );
  }

  Future<void> _openInWebView(
    BuildContext context,
    String url,
    String linkKey,
  ) async {
    _activeLinkKey = linkKey;
    try {
      await WebViewPage.open<void>(context, url);
    } finally {
      if (_activeLinkKey == linkKey) {
        _activeLinkKey = null;
      }
    }
  }

  void _openHome(BuildContext context) {
    Navigator.of(context).popUntil((route) => route.isFirst);
    final container = ProviderScope.containerOf(context, listen: false);
    final previous = container.read(navDestinationRequestProvider);
    container
        .read(navDestinationRequestProvider.notifier)
        .state = NavDestinationRequest(
      targetId: NavEntryIds.home,
      nonce: (previous?.nonce ?? 0) + 1,
    );
  }

  /// 处理自定义 scheme
  /// 支持格式：
  /// - fluxdo://topic/123
  /// - fluxdo://topic/123/5 (指定楼层)
  /// - fluxdo://user/username
  void _handleCustomScheme(BuildContext context, Uri uri, String linkKey) {
    final pathSegments = [
      if (uri.host.isNotEmpty) uri.host,
      ...uri.pathSegments,
    ];

    if (pathSegments.isEmpty) return;

    switch (pathSegments[0].toLowerCase()) {
      case 'topic':
        if (pathSegments.length >= 2) {
          final topicId = int.tryParse(pathSegments[1]);
          final postNumber = pathSegments.length >= 3
              ? int.tryParse(pathSegments[2])
              : null;

          if (topicId != null) {
            _pushPage(
              context,
              linkKey,
              (_) => TopicDetailPage(
                topicId: topicId,
                scrollToPostNumber: postNumber,
              ),
            );
          }
        }
        break;

      case 'user':
      case 'u':
        if (pathSegments.length >= 2) {
          final username = pathSegments[1];
          _pushPage(
            context,
            linkKey,
            (_) => UserProfilePage(username: username),
          );
        }
        break;

      default:
        // 未知路径，打开网页版
        final webUrl = '${AppConstants.baseUrl}/${pathSegments.join('/')}';
        unawaited(_openInWebView(context, webUrl, linkKey));
    }
  }

  /// 处理邮箱链接登录
  Future<void> _handleEmailLogin(
    BuildContext context,
    String url,
    String linkKey,
  ) async {
    debugPrint('DeepLinkService: 处理邮箱链接登录: $url');
    _activeLinkKey = linkKey;
    bool? result;
    try {
      result = await Navigator.of(context).push<bool>(
        InteractionPageRoute(
          settings: const RouteSettings(arguments: ExternalStateRoute()),
          builder: (_) => WebViewLoginPage(initialUrl: url),
        ),
      );
    } finally {
      if (_activeLinkKey == linkKey) {
        _activeLinkKey = null;
      }
    }
    if (result == true) {
      onEmailLoginSuccess?.call();
    }
  }

  /// 通过 slug 获取话题并打开
  Future<void> _handleTopicBySlug(
    BuildContext context,
    String slug,
    String linkKey,
  ) async {
    try {
      debugPrint('DeepLinkService: 通过 slug 获取话题: $slug');
      final service = ProviderScope.containerOf(
        context,
        listen: false,
      ).read(discourseServiceProvider);
      final detail = await LoadingDialog.run(
        context,
        () => service.getTopicDetailBySlug(slug),
      );
      if (detail == null) return;

      if (context.mounted) {
        _pushPage(
          context,
          linkKey,
          (_) =>
              TopicDetailPage(topicId: detail.id, initialTitle: detail.title),
        );
      }
    } catch (e) {
      debugPrint('DeepLinkService: 通过 slug 获取话题失败: $e');
      // 失败时使用 WebView 打开
      if (context.mounted) {
        await _openInWebView(
          context,
          '${AppConstants.baseUrl}/t/$slug',
          linkKey,
        );
      }
    }
  }

  /// 释放资源
  void dispose() {
    _linkSubscription?.cancel();
    _linkSubscription = null;
    _navigatorContext = null;
    _initialized = false;
    _activeLinkKey = null;
    _recentLinks.clear();
  }

  static bool _canHandleUri(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'fluxdo') return true;
    // 浏览器授权登录回调(仅 auth_redirect,不接管其他 discourse:// 链接)
    if (scheme == 'discourse' && uri.host.toLowerCase() == 'auth_redirect') {
      return true;
    }
    if (!isLinuxDoHttpScheme(scheme)) return false;
    return isLinuxDoHost(uri.host);
  }
}
