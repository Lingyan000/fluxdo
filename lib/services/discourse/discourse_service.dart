import 'package:flutter/foundation.dart' hide Category;
import '../drafts_signal.dart';
import 'package:material_ui/material_ui.dart' hide Badge;
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import '../../models/topic.dart';
import '../../models/topic_post_excerpt.dart';
import '../../models/composer_message.dart';
import '../../models/assignment.dart';
import '../../models/nested_topic.dart';
import '../../models/topic_vote.dart';
import '../../models/shared_issue.dart';
import '../../models/user.dart';
import '../../models/user_group.dart';
import '../../models/forum_preferences.dart';
import '../../models/user_action.dart';
import '../../models/following_feed.dart';
import '../../models/notification.dart';
import '../../models/category.dart';
import '../../models/search_result.dart';
import '../../models/emoji.dart';
import '../../models/badge.dart';
import '../../models/tag_search_result.dart';
import '../../models/tag_notification_level.dart';
import '../../models/mention_user.dart';
import '../../models/draft.dart';
import '../../models/invite_link.dart';
import '../../models/template.dart';
import '../../models/post_revision.dart';
import '../../models/pending_post.dart';
import '../../models/chat/chat_channel.dart';
import '../../models/chat/chat_message.dart';

import '../../constants.dart';
import '../../providers/message_bus_providers.dart';
import '../auth_session.dart';
import '../auth_issue_notice_service.dart';
import '../cf_clearance_refresh_service.dart';
import '../network/cookie/csrf_token_service.dart';
import '../network/cookie/app_cookie_manager.dart';
import '../network/cookie/cookie_jar_service.dart';
import '../network/cookie/boundary_sync_service.dart';
import '../network/cookie/session_cookie_sentinel.dart';
import '../network/cookie/session_snapshot.dart';
import '../cf_challenge_service.dart';
import '../cf_clearance_authority.dart';
import '../message_bus_service.dart';
import '../network/adapters/webview_http_adapter.dart';
import '../network/webview/webview_adapter_settings_service.dart';
import '../login_ready_coordinator.dart';
import '../network/discourse_dio.dart';
import '../network/flux_request_spec.dart';
import '../preloaded_data_service.dart';
import '../uploads/s3_multipart_upload.dart';
import '../uploads/upload_settings.dart';
import '../uploads/upload_trace.dart';
import '../uploads/upload_progress.dart';
import '../uploads/media_upload_limits.dart';
import '../webview_session_cookie_refresh_service.dart';
import '../app_logger.dart';
import '../log/log_writer.dart';
import '../network/exceptions/api_exception.dart';
import '../storage/resilient_secure_storage.dart';
import '../user_api_key_service.dart';
import '../user_presence_service.dart';
import '../../l10n/s.dart';
import '../../utils/url_helper.dart';
import 'session_check_verdict.dart';

part '_auth.dart';
part '_login.dart';
part '_topics.dart';
part '_posts.dart';
part '_users.dart';
part '_groups.dart';
part '_preferences.dart';
part '_search.dart';
part '_notifications.dart';
part '_uploads.dart';
part '_voting.dart';
part '_presence.dart';
part '_categories.dart';
part '_utils.dart';
part '_drafts.dart';
part '_templates.dart';
part '_nested.dart';
part '_policy.dart';
part '_revisions.dart';
part '_onebox.dart';
part '_reviewables.dart';
part '_assign.dart';
part '_chat.dart';

/// 基类，包含所有共享字段
abstract class _DiscourseServiceBase {
  Dio get _dio;
  ResilientSecureStorage get _storage;
  CsrfTokenService get _cookieSync;
  CookieJarService get _cookieJar;
  CfChallengeService get _cfChallenge;

  String? get _tToken;
  set _tToken(String? value);
  String? get _username;
  set _username(String? value);
  bool get _credentialsLoaded;
  set _credentialsLoaded(bool value);
  bool get _isLoggingOut;
  set _isLoggingOut(bool value);

  UserSummary? get _cachedUserSummary;
  set _cachedUserSummary(UserSummary? value);
  String? get _cachedUserSummaryUsername;
  set _cachedUserSummaryUsername(String? value);
  DateTime? get _userSummaryCacheTime;
  set _userSummaryCacheTime(DateTime? value);
  Map<String, Future<User>> get _activeUserRequests;
  Map<String, Future<UserSummary>> get _activeUserSummaryRequests;

  ValueNotifier<User?> get currentUserNotifier;
  StreamController<String> get _authErrorController;
  StreamController<void> get _authStateController;
  // ignore: unused_element
  StreamController<void> get _cfChallengeController;
  Map<String, ResolvedUploadUrl> get _urlCache;

  bool get isAuthenticated;

  // 共享工具方法
  Exception _handleDioError(DioException error);
  Never _throwApiError(DioException e);
  Future<void> _loadStoredCredentials();
  Future<void> finalizeNativeLoginSuccess(String identifier);
}

/// Linux.do API 服务
class DiscourseService extends _DiscourseServiceBase
    with
        _AuthMixin,
        _LoginMixin,
        _TopicsMixin,
        _PostsMixin,
        _UsersMixin,
        _GroupsMixin,
        _ForumPreferencesMixin,
        _SearchMixin,
        _NotificationsMixin,
        _UploadsMixin,
        _VotingMixin,
        _PresenceMixin,
        _CategoriesMixin,
        _UtilsMixin,
        _DraftsMixin,
        _TemplatesMixin,
        _NestedMixin,
        _PolicyMixin,
        _RevisionsMixin,
        _OneboxMixin,
        _ReviewablesMixin,
        _AssignMixin,
        _ChatMixin {
  static const String baseUrl = AppConstants.baseUrl;
  static const String _usernameKey = 'linux_do_username';
  static const _summaryCacheDuration = Duration(minutes: 5);

  @override
  final Dio _dio;
  @override
  final ResilientSecureStorage _storage;
  @override
  final CsrfTokenService _cookieSync = CsrfTokenService();
  @override
  final CookieJarService _cookieJar = CookieJarService();
  @override
  final CfChallengeService _cfChallenge = CfChallengeService();

  @override
  String? _tToken;
  @override
  String? _username;
  @override
  bool _credentialsLoaded = false;
  @override
  bool _isLoggingOut = false;

  @override
  UserSummary? _cachedUserSummary;
  @override
  String? _cachedUserSummaryUsername;
  @override
  DateTime? _userSummaryCacheTime;
  @override
  final Map<String, Future<User>> _activeUserRequests = {};
  @override
  final Map<String, Future<UserSummary>> _activeUserSummaryRequests = {};

  @override
  final ValueNotifier<User?> currentUserNotifier = ValueNotifier<User?>(null);

  @override
  final _authErrorController = StreamController<String>.broadcast();
  Stream<String> get authErrorStream => _authErrorController.stream;

  @override
  final _authStateController = StreamController<void>.broadcast();
  Stream<void> get authStateStream => _authStateController.stream;

  @override
  final _cfChallengeController = StreamController<void>.broadcast();
  Stream<void> get cfChallengeStream => _cfChallengeController.stream;

  /// upload:// 短链解析缓存 LRU 上限。
  @visibleForTesting
  static const int maxUrlCacheEntries = 512;

  @override
  final Map<String, ResolvedUploadUrl> _urlCache =
      _LruMap<String, ResolvedUploadUrl>(maxUrlCacheEntries);

  @visibleForTesting
  void debugPutUrlCache(String shortUrl, ResolvedUploadUrl resolved) {
    _urlCache[shortUrl] = resolved;
  }

  @visibleForTesting
  ResolvedUploadUrl? debugGetUrlCache(String shortUrl) => _urlCache[shortUrl];

  @visibleForTesting
  int get debugUrlCacheLength => _urlCache.length;

  @visibleForTesting
  void debugClearUrlCache() => _urlCache.clear();

  static final DiscourseService _instance = DiscourseService._internal();
  factory DiscourseService() => _instance;

  CsrfTokenService get cookieSync => _cookieSync;

  Dio get dio => _dio;

  @override
  bool get isAuthenticated => _tToken != null && _tToken!.isNotEmpty;

  DiscourseService._internal()
    : _dio = DiscourseDio.create(
        defaultHeaders: {
          'Accept': 'application/json, text/javascript, */*; q=0.01',
          'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
          'X-Requested-With': 'XMLHttpRequest',
        },
      ),
      _storage = ResilientSecureStorage() {
    // CSRF 刷新走这条主链(完整拦截器 + CF 兜底),不再自建独立 Dio。
    // 独立 Dio 只装 3 个拦截器,在后台/会话失效窗口撞 CF 会静默失败。
    _cookieSync.attachDio(_dio);
    _initInterceptors();
  }

  // ========== 共享工具方法 ==========

  /// 处理 Dio 错误
  @override
  Exception _handleDioError(DioException error) {
    if (error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.receiveTimeout ||
        error.type == DioExceptionType.sendTimeout) {
      return TimeoutException(error.message);
    }
    if (error.response != null) {
      final statusCode = error.response!.statusCode;
      final errorMessage = error.response!.data.toString();
      return Exception('HTTP $statusCode: $errorMessage');
    }
    return Exception(error.message ?? 'Unknown Dio error');
  }

  /// 从 DioException 中提取 Discourse API 错误消息并抛出
  @override
  Never _throwApiError(DioException e) {
    if (e.response?.data is Map) {
      final data = e.response!.data as Map;
      if (data['errors'] != null && data['errors'] is List) {
        throw Exception((data['errors'] as List).join('\n'));
      }
    }
    throw e;
  }

  /// 加载存储的凭证
  @override
  Future<void> _loadStoredCredentials() async {
    _tToken = await _cookieJar.getTToken();
    _username = await _storage.read(key: _usernameKey);
  }
}

class _LruMap<K, V> extends MapBase<K, V> {
  _LruMap(this.maxEntries);

  final int maxEntries;
  final LinkedHashMap<K, V> _entries = LinkedHashMap<K, V>();

  @override
  V? operator [](Object? key) {
    if (key is! K || !_entries.containsKey(key)) return null;
    final value = _entries.remove(key) as V;
    _entries[key] = value;
    return value;
  }

  @override
  void operator []=(K key, V value) {
    _entries.remove(key);
    _entries[key] = value;
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  @override
  V putIfAbsent(K key, V Function() ifAbsent) {
    if (_entries.containsKey(key)) {
      final value = _entries.remove(key) as V;
      _entries[key] = value;
      return value;
    }
    final value = ifAbsent();
    this[key] = value;
    return value;
  }

  @override
  void clear() => _entries.clear();

  @override
  bool containsKey(Object? key) => _entries.containsKey(key);

  @override
  Iterable<MapEntry<K, V>> get entries => _entries.entries;

  @override
  void forEach(void Function(K key, V value) action) =>
      _entries.forEach(action);

  @override
  bool get isEmpty => _entries.isEmpty;

  @override
  bool get isNotEmpty => _entries.isNotEmpty;

  @override
  Iterable<K> get keys => _entries.keys;

  @override
  int get length => _entries.length;

  @override
  V? remove(Object? key) => _entries.remove(key);

  @override
  Iterable<V> get values => _entries.values;
}
