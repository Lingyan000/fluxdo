import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data' show Uint8List;
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/pages/topics_page.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/connectivity_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/message_bus/topic_tracking_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/topic_list/filter_provider.dart';
import 'package:fluxdo/providers/topic_list/sort_provider.dart';
import 'package:fluxdo/providers/topic_list/tab_state_provider.dart';
import 'package:fluxdo/providers/topic_list/topic_list_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/message_bus_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/widgets/post/post_boost/boost_danmaku.dart';
import 'package:fluxdo/widgets/topic/filter_dropdown.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_filter_menu.dart';
import 'package:fluxdo/widgets/user/user_card.dart';
import 'package:fluxdo/widgets/user/user_profile_cover.dart';
import 'package:fluxdo/widgets/user/user_profile_header.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:visibility_detector/visibility_detector.dart';

// 布局测试使用固定话题，避免订阅实时消息后启动网络轮询。
class _NoMessageBus extends MessageBusInitNotifier {
  @override
  void build() {}
}

class _FixedCurrentUserNotifier extends CurrentUserNotifier {
  _FixedCurrentUserNotifier(this._user);

  final User? _user;

  @override
  FutureOr<User?> build() => _user;
}

class _FakeDiscourseService extends Fake implements DiscourseService {
  Future<TopicListResponse> Function(int? categoryId, int page)? onFetchTopics;
  List<Category> categories = const [];
  Future<User> Function(String username, int? includePostCountFor)?
  onGetUserCard;
  Future<TopicDetail> Function(int id)? onGetTopicDetail;

  @override
  Future<List<Category>> getCategories() async => categories;

  @override
  Future<TopicDetail> getTopicDetail(
    int id, {
    int? postNumber,
    bool trackVisit = false,
    String? filter,
    String? usernameFilters,
    bool filterTopLevelReplies = false,
  }) {
    final handler = onGetTopicDetail;
    if (handler != null) return handler(id);
    return Future.value(
      TopicDetail(
        id: id,
        title: 'Topic $id',
        slug: 'topic-$id',
        postsCount: 1,
        postStream: PostStream(posts: const [], stream: const []),
        categoryId: 2,
        closed: false,
        archived: false,
      ),
    );
  }

  @override
  Future<User> getUserCard(
    String username, {
    int? includePostCountFor,
    bool isSilent = false,
  }) {
    final handler = onGetUserCard;
    if (handler != null) return handler(username, includePostCountFor);
    return Future.value(User(id: 1, username: username, trustLevel: 1));
  }

  @override
  Future<TopicListResponse> getLatestTopics({
    int page = 0,
    String? order,
    bool? ascending,
  }) {
    final handler = onFetchTopics;
    if (handler != null) return handler(null, page);
    return Future.value(TopicListResponse(topics: const []));
  }

  @override
  Future<TopicListResponse> getFilteredTopics({
    required String filter,
    int? categoryId,
    String? categorySlug,
    String? parentCategorySlug,
    List<String>? tags,
    String? period,
    int page = 0,
    String? order,
    bool? ascending,
    String? subset,
    List<int>? topicIds,
  }) {
    final handler = onFetchTopics;
    if (handler != null) return handler(categoryId, page);
    return Future.value(TopicListResponse(topics: const []));
  }
}

Topic _makeTopic(
  int id, {
  required int categoryId,
  required int highestPostNumber,
  required int? lastReadPostNumber,
  bool unseen = false,
  int unread = 0,
}) {
  return Topic(
    id: id,
    title: 'Topic $id',
    slug: 'topic-$id',
    categoryId: '$categoryId',
    postsCount: highestPostNumber,
    replyCount: highestPostNumber > 0 ? highestPostNumber - 1 : 0,
    views: 10,
    likeCount: 0,
    highestPostNumber: highestPostNumber,
    lastReadPostNumber: lastReadPostNumber,
    unread: unread,
    unseen: unseen,
  );
}

MessageBusMessage _dismissNewPostsMessage(List<int> topicIds) {
  return MessageBusMessage(
    channel: '/unread/1',
    messageId: 900000 + topicIds.length,
    data: <String, dynamic>{
      'message_type': 'dismiss_new_posts',
      'payload': <String, dynamic>{'topic_ids': topicIds},
    },
  );
}

/// 生成内存中带 1px 高对比度红/青交替水平细线的 PNG 字节，用于像素级验证
/// `BoxFit.cover` 下采样未把超宽图纵向压糊。
Future<Uint8List> _generateHorizontalStripePng(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final redPaint = Paint()..color = const Color(0xFFFF0000);
  final cyanPaint = Paint()..color = const Color(0xFF00FFFF);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    cyanPaint,
  );
  for (var y = 0; y < height; y += 2) {
    canvas.drawRect(Rect.fromLTWH(0, y.toDouble(), width.toDouble(), 1), redPaint);
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData!.buffer.asUint8List();
  } finally {
    image.dispose();
    picture.dispose();
  }
}

/// 等待指定 [ImageProvider] 解码出帧并返回解码后物理像素尺寸，供断言下采样结果。
Future<({int width, int height})> _resolveDecodedImageSize(
  ImageProvider provider,
) async {
  final completer = Completer<({int width, int height})>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (ImageInfo info, bool synchronousCall) {
      final size = (width: info.image.width, height: info.image.height);
      info.dispose();
      stream.removeListener(listener);
      if (!completer.isCompleted) completer.complete(size);
    },
    onError: (Object error, StackTrace? stackTrace) {
      stream.removeListener(listener);
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
    },
  );
  stream.addListener(listener);
  return completer.future;
}

/// 沿指定 [x] 列在 `[startY, endY)` 范围内采样 `R - G` 通道差值，返回峰谷反差与符号翻转次数。
/// 1px 红/青横线若未被压糊，即使叠加半透明中性蒙版，峰谷反差仍远大于 100 且存在明显正负翻转；
/// 若被单边 `cacheWidth` 压缩压糊成均灰，峰谷反差趋近于 0。
({int contrast, int signChanges}) _measureVerticalStripeContrast(
  Uint8List rgbaBytes,
  int imageWidth,
  int imageHeight, {
  required int x,
  required int startY,
  required int endY,
}) {
  final clampedX = x.clamp(0, imageWidth - 1);
  final clampedStart = startY.clamp(0, imageHeight - 1);
  final clampedEnd = endY.clamp(clampedStart + 1, imageHeight);
  var minDiff = 255;
  var maxDiff = -255;
  var signChanges = 0;
  int? lastSign;
  for (var y = clampedStart; y < clampedEnd; y++) {
    final offset = (y * imageWidth + clampedX) * 4;
    final r = rgbaBytes[offset];
    final g = rgbaBytes[offset + 1];
    final diff = r - g;
    if (diff < minDiff) minDiff = diff;
    if (diff > maxDiff) maxDiff = diff;
    final sign = diff > 20 ? 1 : (diff < -20 ? -1 : 0);
    if (sign != 0) {
      if (lastSign != null && sign != lastSign) {
        signChanges++;
      }
      lastSign = sign;
    }
  }
  return (contrast: maxDiff - minDiff, signChanges: signChanges);
}

MessageBusMessage _newTopicMessage(
  int topicId, {
  required int categoryId,
  List<dynamic> tags = const [],
}) {
  return MessageBusMessage(
    channel: '/new',
    messageId: topicId,
    data: <String, dynamic>{
      'message_type': 'new_topic',
      'topic_id': topicId,
      'payload': <String, dynamic>{
        'category_id': categoryId,
        'highest_post_number': 1,
        'created_in_new_period': true,
        'tags': tags,
      },
    },
  );
}

MessageBusMessage _unreadMessage(
  int topicId, {
  required int highestPostNumber,
  required int lastReadPostNumber,
  required int categoryId,
}) {
  return MessageBusMessage(
    channel: '/unread',
    messageId: topicId * 10 + highestPostNumber,
    data: <String, dynamic>{
      'message_type': 'unread',
      'topic_id': topicId,
      'payload': <String, dynamic>{
        'category_id': categoryId,
        'highest_post_number': highestPostNumber,
        'last_read_post_number': lastReadPostNumber,
        'notification_level': 2,
      },
    },
  );
}

MessageBusMessage _readMessage(
  int topicId, {
  required int lastReadPostNumber,
  required int highestPostNumber,
  required int categoryId,
}) {
  return MessageBusMessage(
    channel: '/unread/1',
    messageId: topicId * 100 + lastReadPostNumber,
    data: <String, dynamic>{
      'message_type': 'read',
      'topic_id': topicId,
      'payload': <String, dynamic>{
        'category_id': categoryId,
        'last_read_post_number': lastReadPostNumber,
        'highest_post_number': highestPostNumber,
        'notification_level': 2,
      },
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('P-P1-21: TopicTrackingStateNotifier LRU、静音 Set 缓存与增量分发', () {
    setUp(() {
      TopicTrackingStateNotifier.debugResetMuteCaches();
      TopicTrackingStateNotifier.debugSyncStatesOverride = null;
      TopicTrackingStateNotifier.debugAsyncStatesLoader = null;
      PreloadedDataService().debugSeed(
        currentUser: null,
        siteSettings: null,
        loaded: true,
      );
    });

    tearDown(() {
      TopicTrackingStateNotifier.debugResetMuteCaches();
      TopicTrackingStateNotifier.debugSyncStatesOverride = null;
      TopicTrackingStateNotifier.debugAsyncStatesLoader = null;
      PreloadedDataService().debugSeed(
        currentUser: null,
        siteSettings: null,
        loaded: true,
      );
    });

    test('冷条目超过 LRU 上限时按访问顺序淘汰最旧冷条目，快照彼此独立不可变', () {
      final container = ProviderContainer(retry: (_, _) => null);
      addTearDown(container.dispose);

      final notifier = container.read(topicTrackingStateProvider.notifier);
      const limit = TopicTrackingStateNotifier.maxTrackedTopics;

      // 写入 2000 条已读完的冷条目（lastRead == highest，不贡献 NEW/UNREAD 计数）
      for (var id = 1; id <= limit; id++) {
        notifier.processChannelPayload(
          _readMessage(
            id,
            lastReadPostNumber: 5,
            highestPostNumber: 5,
            categoryId: id.isEven ? 2 : 3,
          ),
        );
      }
      final snapshotBeforeEvict = container.read(topicTrackingStateProvider);
      expect(snapshotBeforeEvict.length, limit);
      expect(notifier.countNew(), 0);
      expect(notifier.countUnread(), 0);

      // 访问最旧冷条目 1，刷新其冷池 LRU 顺序，使其免于被淘汰
      final touched = notifier.getTrackedState(1);
      expect(touched, isNotNull);
      expect(touched!.topicId, 1);

      // 继续写入两条新冷条目，应淘汰最旧未访问冷条目 2、3
      notifier.processChannelPayload(
        _readMessage(
          limit + 1,
          lastReadPostNumber: 5,
          highestPostNumber: 5,
          categoryId: 2,
        ),
      );
      notifier.processChannelPayload(
        _readMessage(
          limit + 2,
          lastReadPostNumber: 5,
          highestPostNumber: 5,
          categoryId: 3,
        ),
      );

      final snapshotAfterEvict = container.read(topicTrackingStateProvider);
      expect(snapshotAfterEvict.length, limit);
      expect(snapshotAfterEvict.containsKey(1), isTrue);
      expect(snapshotAfterEvict.containsKey(2), isFalse);
      expect(snapshotAfterEvict.containsKey(3), isFalse);
      expect(snapshotAfterEvict.containsKey(limit + 1), isTrue);
      expect(snapshotAfterEvict.containsKey(limit + 2), isTrue);

      // Suggestion 1：先前发布的 state 快照必须彼此独立且不可变，不受后续写入/淘汰影响
      expect(snapshotBeforeEvict.length, limit);
      expect(snapshotBeforeEvict.containsKey(2), isTrue);
      expect(snapshotBeforeEvict.containsKey(3), isTrue);
      expect(snapshotBeforeEvict.containsKey(limit + 1), isFalse);
      expect(
        () => snapshotBeforeEvict[999999] = const TrackedTopicState(
          topicId: 999999,
          highestPostNumber: 1,
        ),
        throwsUnsupportedError,
      );

      final delta = container.read(topicTrackingDeltaProvider);
      expect(delta, isNotNull);
      expect(delta!.fullSync, isFalse);
      expect(delta.changedTopicIds, {limit + 2});
    });

    test('跨分类注入超过 2000 条活跃 NEW/UNREAD 话题绝不淘汰或错扣原分类计数，转冷后自动收缩', () {
      final container = ProviderContainer(retry: (_, _) => null);
      addTearDown(container.dispose);

      final notifier = container.read(topicTrackingStateProvider.notifier);
      const limit = TopicTrackingStateNotifier.maxTrackedTopics;

      // 1. 先向分类 2 写入 3 条活跃未读话题（1..3）和 2 条活跃新话题（4..5）
      for (var id = 1; id <= 3; id++) {
        notifier.processChannelPayload(
          _unreadMessage(
            id,
            highestPostNumber: 10,
            lastReadPostNumber: 4,
            categoryId: 2,
          ),
        );
      }
      for (var id = 4; id <= 5; id++) {
        notifier.processChannelPayload(_newTopicMessage(id, categoryId: 2));
      }
      expect(notifier.countUnread(categoryId: 2), 3);
      expect(notifier.countNew(categoryId: 2), 2);

      // 2. 向分类 3 涌入 2005 条活跃新话题，远超 2000 门槛
      for (var id = 1001; id <= 1000 + limit + 5; id++) {
        notifier.processChannelPayload(_newTopicMessage(id, categoryId: 3));
      }

      // 原分类 2 的所有活跃条目与计数必须丝毫不降
      expect(notifier.countUnread(categoryId: 2), 3);
      expect(notifier.countNew(categoryId: 2), 2);
      expect(notifier.countNew(categoryId: 3), limit + 5);
      expect(notifier.countNew(), limit + 7);
      expect(notifier.countUnread(), 3);
      final stateAfterFlood = container.read(topicTrackingStateProvider);
      for (var id = 1; id <= 5; id++) {
        expect(stateAfterFlood.containsKey(id), isTrue);
      }

      // 3. 对最早进入的分类 2 话题 #1 发按 ID 已读，对 #2 发 dismiss_new_posts：
      // 均应精准扣减分类 2 与总未读计数，且变冷后因总表 >2000 立即收缩冷池。
      notifier.processChannelPayload(
        _readMessage(
          1,
          lastReadPostNumber: 10,
          highestPostNumber: 10,
          categoryId: 2,
        ),
      );
      expect(notifier.countUnread(categoryId: 2), 2);
      expect(notifier.countUnread(), 2);
      expect(notifier.debugColdEntryCount, 0);

      notifier.processChannelPayload(_dismissNewPostsMessage([2]));
      expect(notifier.countUnread(categoryId: 2), 1);
      expect(notifier.countUnread(), 1);
      expect(notifier.debugColdEntryCount, 0);

      // 4. 忽略分类 3 全部新话题使其转冷，状态表应立即收缩回 <= maxTrackedTopics
      notifier.dismissNewTopics(categoryId: 3);
      expect(notifier.countNew(categoryId: 3), 0);
      expect(notifier.countNew(categoryId: 2), 2);
      expect(notifier.countUnread(categoryId: 2), 1);
      expect(
        container.read(topicTrackingStateProvider).length,
        lessThanOrEqualTo(limit),
      );
    });

    test('同 ProviderContainer 切号 A → 延迟 B：当帧清零、仅含 B 与等待期事件、晚到 A 零污染', () async {
      final accountACompleter = Completer<List<Map<String, dynamic>>?>();
      final accountBCompleter = Completer<List<Map<String, dynamic>>?>();

      // 账号 A：先走异步预加载（挂起），并同时收到实时未读消息
      TopicTrackingStateNotifier.debugSyncStatesOverride = () => null;
      TopicTrackingStateNotifier.debugAsyncStatesLoader = () =>
          accountACompleter.future;

      final container = ProviderContainer(retry: (_, _) => null);
      addTearDown(container.dispose);

      // 保持 provider 存活以复现生产切号时同容器 invalidate 复用 Notifier 的场景
      final sub = container.listen(topicTrackingStateProvider, (_, _) {});
      addTearDown(sub.close);

      final notifierA = container.read(topicTrackingStateProvider.notifier);
      notifierA.processChannelPayload(
        _unreadMessage(
          101,
          highestPostNumber: 6,
          lastReadPostNumber: 2,
          categoryId: 2,
        ),
      );
      expect(container.read(topicTrackingStateProvider).containsKey(101), isTrue);
      expect(
        container.read(topicTrackingCountsProvider(2)),
        (newCount: 0, unreadCount: 1),
      );

      // 切号至账号 B：预加载延迟返回，invalidate 重建 topicTrackingStateProvider
      TopicTrackingStateNotifier.debugAsyncStatesLoader = () =>
          accountBCompleter.future;
      container.invalidate(topicTrackingStateProvider);

      // (a) 切号当帧：零账号 A 的条目与计数残留
      final stateOnSwitch = container.read(topicTrackingStateProvider);
      expect(stateOnSwitch, isEmpty);
      expect(container.read(topicTrackingStateProvider.notifier).countNew(), 0);
      expect(
        container.read(topicTrackingStateProvider.notifier).countUnread(),
        0,
      );
      expect(
        container.read(topicTrackingCountsProvider(2)),
        (newCount: 0, unreadCount: 0),
      );

      // (b) 账号 B 等待预加载期间收到 B 自己的实时事件（topic 202）
      container
          .read(topicTrackingStateProvider.notifier)
          .processChannelPayload(_newTopicMessage(202, categoryId: 5));
      expect(container.read(topicTrackingStateProvider).keys.toSet(), {202});

      // (c) 账号 A 滞后的旧异步预加载晚到：必须按代际直接丢弃，零污染账号 B
      accountACompleter.complete([
        <String, dynamic>{
          'topic_id': 999,
          'last_read_post_number': 1,
          'highest_post_number': 5,
          'category_id': 2,
          'notification_level': 2,
        },
      ]);
      await Future<void>.delayed(Duration.zero);

      final stateAfterStaleA = container.read(topicTrackingStateProvider);
      expect(stateAfterStaleA.containsKey(999), isFalse);
      expect(stateAfterStaleA.containsKey(101), isFalse);
      expect(stateAfterStaleA.keys.toSet(), {202});
      expect(
        container.read(topicTrackingCountsProvider(2)),
        (newCount: 0, unreadCount: 0),
      );

      // (d) 账号 B 异步预加载落地：只包含账号 B 预加载项（201）与 B 等待期实时事件（202）
      accountBCompleter.complete([
        <String, dynamic>{
          'topic_id': 201,
          'last_read_post_number': 3,
          'highest_post_number': 7,
          'category_id': 5,
          'notification_level': 2,
        },
      ]);
      await Future<void>.delayed(Duration.zero);

      final stateAfterB = container.read(topicTrackingStateProvider);
      expect(stateAfterB.keys.toSet(), {201, 202});
      expect(stateAfterB.containsKey(101), isFalse);
      expect(stateAfterB.containsKey(999), isFalse);
      expect(
        container.read(topicTrackingCountsProvider(5)),
        (newCount: 1, unreadCount: 1),
      );
    });

    test('loadMore() 并发保护：成功拼页保留第 1/2 页在途已读事件，失败分支第 1 页更新不回滚', () async {
      SharedPreferences.setMockInitialValues({
        'pinned_category_ids': ['2'],
      });
      final prefs = await SharedPreferences.getInstance();

      Completer<TopicListResponse>? page1Completer;

      final service = _FakeDiscourseService()
        ..onFetchTopics = (categoryId, page) {
          if (page == 0) {
            return Future.value(
              TopicListResponse(
                topics: [
                  _makeTopic(
                    101,
                    categoryId: 2,
                    highestPostNumber: 10,
                    lastReadPostNumber: 5,
                    unread: 5,
                  ),
                ],
                moreTopicsUrl: '/c/dev/2/l/latest.json?page=1',
              ),
            );
          }
          page1Completer = Completer<TopicListResponse>();
          return page1Completer!.future;
        };

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          categoryMapProvider.overrideWith(
            (ref) => AsyncData({
              2: Category(
                id: 2,
                name: '开发',
                color: '0088CC',
                textColor: 'FFFFFF',
                slug: 'dev',
              ),
              9: Category(
                id: 9,
                name: '其他',
                color: '25AAE2',
                textColor: 'FFFFFF',
                slug: 'other',
              ),
            }),
          ),
        ],
      );
      addTearDown(container.dispose);

      // 保持 provider 存活
      final sub = container.listen(topicListProvider(2), (_, _) {});
      addTearDown(sub.close);

      await container.read(topicListProvider(2).future);
      await Future<void>.delayed(Duration.zero);

      final listNotifier = container.read(topicListProvider(2).notifier);
      final tracking = container.read(topicTrackingStateProvider.notifier);

      // ── 场景 1：成功分支 ──
      final loadMoreSuccessFuture = listNotifier.loadMore();
      expect(listNotifier.isLoadingMore, isTrue);

      // 在途第 1 页话题 101 读完、即将返回的第 2 页话题 201 也在途读完
      tracking.processChannelPayload(
        _readMessage(
          101,
          lastReadPostNumber: 10,
          highestPostNumber: 10,
          categoryId: 2,
        ),
      );
      // 写入在途更新后，loadMore 加载态必须保留不被冲掉
      expect(listNotifier.isLoadingMore, isTrue);
      expect(
        container.read(topicListProvider(2)).value!.first.lastReadPostNumber,
        10,
      );

      tracking.processChannelPayload(
        _readMessage(
          201,
          lastReadPostNumber: 8,
          highestPostNumber: 8,
          categoryId: 2,
        ),
      );

      // 服务端返回带旧游标（lastRead=4, unread=4）的第 2 页
      page1Completer!.complete(
        TopicListResponse(
          topics: [
            _makeTopic(
              201,
              categoryId: 2,
              highestPostNumber: 8,
              lastReadPostNumber: 4,
              unread: 4,
            ),
          ],
          moreTopicsUrl: '/c/dev/2/l/latest.json?page=2',
        ),
      );
      await loadMoreSuccessFuture;

      final afterSuccess = container.read(topicListProvider(2)).value!;
      expect(afterSuccess.map((t) => t.id).toList(), [101, 201]);
      final topic101AfterSuccess = afterSuccess.firstWhere((t) => t.id == 101);
      final topic201AfterSuccess = afterSuccess.firstWhere((t) => t.id == 201);
      expect(topic101AfterSuccess.lastReadPostNumber, 10);
      expect(topic101AfterSuccess.unread, 0);
      expect(topic201AfterSuccess.lastReadPostNumber, 8);
      expect(topic201AfterSuccess.unread, 0);

      // ── 场景 2：失败分支 ──
      // 先让话题 101 出现新回复（unread=2），再挂起下一页加载
      tracking.processChannelPayload(
        _unreadMessage(
          101,
          highestPostNumber: 12,
          lastReadPostNumber: 10,
          categoryId: 2,
        ),
      );
      expect(
        container
            .read(topicListProvider(2))
            .value!
            .firstWhere((t) => t.id == 101)
            .unread,
        2,
      );

      final loadMoreFailFuture = listNotifier.loadMore();
      expect(listNotifier.isLoadingMore, isTrue);

      // 加载期间话题 101 读完到 12
      tracking.processChannelPayload(
        _readMessage(
          101,
          lastReadPostNumber: 12,
          highestPostNumber: 12,
          categoryId: 2,
        ),
      );
      expect(listNotifier.isLoadingMore, isTrue);

      // 分页请求失败：第 1 页在途更新（12/unread=0）必须完整保留绝不回滚
      page1Completer!.completeError(Exception('network timeout'));
      await loadMoreFailFuture;

      expect(listNotifier.isLoadMoreFailed, isTrue);
      final afterFail = container.read(topicListProvider(2)).value!;
      final topic101AfterFail = afterFail.firstWhere((t) => t.id == 101);
      expect(topic101AfterFail.lastReadPostNumber, 12);
      expect(topic101AfterFail.unread, 0);
    });

    test('同容器切号列表首屏回灌代际隔离且 topicTrackingDeltaProvider 同步清零', () async {
      SharedPreferences.setMockInitialValues({
        'pinned_category_ids': ['2'],
      });
      final prefs = await SharedPreferences.getInstance();

      final accountAListCompleter = Completer<TopicListResponse>();
      var fetchCall = 0;
      final service = _FakeDiscourseService()
        ..onFetchTopics = (categoryId, page) {
          fetchCall++;
          if (fetchCall == 1) {
            return accountAListCompleter.future;
          }
          return Future.value(
            TopicListResponse(
              topics: [
                _makeTopic(
                  201,
                  categoryId: 2,
                  highestPostNumber: 3,
                  lastReadPostNumber: null,
                  unseen: true,
                ),
              ],
              tags: const [Tag(id: 22, name: 'tag-b')],
            ),
          );
        };

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          categoryMapProvider.overrideWith(
            (ref) => AsyncData({
              2: Category(
                id: 2,
                name: '开发',
                color: '0088CC',
                textColor: 'FFFFFF',
                slug: 'dev',
              ),
            }),
          ),
        ],
      );
      addTearDown(container.dispose);

      final trackingSub = container.listen(topicTrackingStateProvider, (_, _) {});
      final listSub = container.listen(topicListProvider(2), (_, _) {});
      addTearDown(trackingSub.close);
      addTearDown(listSub.close);

      // 账号 A：制造一次增量 delta（含 changedStates），同时挂起 A 的真实列表首屏请求
      container
          .read(topicTrackingStateProvider.notifier)
          .processChannelPayload(
            _unreadMessage(
              101,
              highestPostNumber: 6,
              lastReadPostNumber: 2,
              categoryId: 2,
            ),
          );
      final deltaA = container.read(topicTrackingDeltaProvider);
      expect(deltaA, isNotNull);
      expect(deltaA!.changedStates.containsKey(101), isTrue);

      // 提前吞掉旧 future 可能因 invalidate 触发的取消异常，专心验证延迟响应本身零污染 B
      final accountAFuture = container.read(topicListProvider(2).future);
      unawaited(accountAFuture.then<void>((_) {}, onError: (_, _) {}));
      expect(fetchCall, 1);

      // 切号至账号 B：invalidate 追踪表与列表
      container.invalidate(topicTrackingStateProvider);
      container.invalidate(topicListProvider(2));

      // 切号当帧：topicTrackingDeltaProvider 必须同步清零为 null，绝不残留 A 的 changedStates
      expect(container.read(topicTrackingDeltaProvider), isNull);
      expect(container.read(topicTrackingStateProvider), isEmpty);

      // 等待账号 B 首屏及其延迟回灌完成
      final accountBTopics = await container.read(topicListProvider(2).future);
      await Future<void>.delayed(Duration.zero);
      expect(accountBTopics.map((t) => t.id).toList(), [201]);
      expect(container.read(topicTrackingStateProvider).keys.toSet(), {201});

      // 放行账号 A 滞后的旧首屏响应并推进两轮事件循环（覆盖续体与延迟回灌），确认 B 零污染
      accountAListCompleter.complete(
        TopicListResponse(
          topics: [
            _makeTopic(
              901,
              categoryId: 2,
              highestPostNumber: 10,
              lastReadPostNumber: 5,
              unread: 5,
            ),
          ],
          tags: const [Tag(id: 99, name: 'stale-tag-a')],
        ),
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      final trackingB = container.read(topicTrackingStateProvider);
      expect(trackingB.containsKey(901), isFalse);
      expect(trackingB.containsKey(101), isFalse);
      expect(trackingB.keys.toSet(), {201});
      expect(
        container.read(topicListProvider(2)).value!.map((t) => t.id).toList(),
        [201],
      );
      expect(
        container
            .read(topicListProvider(2).notifier)
            .knownTags
            .map((t) => t.name)
            .toSet(),
        {'tag-b'},
      );
    });

    test('挂起 A 首屏期间仅 invalidate(topicTrackingStateProvider) 不重建列表：A 晚到不写标签、不发布旧话题、不回灌', () async {
      SharedPreferences.setMockInitialValues({
        'pinned_category_ids': ['2'],
      });
      final prefs = await SharedPreferences.getInstance();

      final staleFirstPageCompleter = Completer<TopicListResponse>();
      final service = _FakeDiscourseService()
        ..onFetchTopics = (_, _) => staleFirstPageCompleter.future;

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          categoryMapProvider.overrideWith(
            (ref) => AsyncData({
              2: Category(
                id: 2,
                name: '开发',
                color: '0088CC',
                textColor: 'FFFFFF',
                slug: 'dev',
              ),
            }),
          ),
        ],
      );
      addTearDown(container.dispose);

      final trackingSub = container.listen(topicTrackingStateProvider, (_, _) {});
      final listSub = container.listen(topicListProvider(2), (_, _) {});
      addTearDown(trackingSub.close);
      addTearDown(listSub.close);

      // 挂起账号 A 的真实首屏请求
      final pendingListFuture = container.read(topicListProvider(2).future);

      // 仅 invalidate(topicTrackingStateProvider) 推进追踪代际，不重建 TopicListNotifier
      container.invalidate(topicTrackingStateProvider);
      expect(container.read(topicTrackingStateProvider), isEmpty);
      expect(container.read(topicTrackingDeltaProvider), isNull);

      // 放行账号 A 的滞后首屏响应（携带 A 的未读话题与标签）
      staleFirstPageCompleter.complete(
        TopicListResponse(
          topics: [
            _makeTopic(
              955,
              categoryId: 2,
              highestPostNumber: 10,
              lastReadPostNumber: 4,
              unread: 6,
            ),
          ],
          tags: const [Tag(id: 95, name: 'stale-tag-only-tracking-switch')],
        ),
      );
      final published = await pendingListFuture;
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      // 既不得将 A 的旧话题发布到列表，也不得把 A 的标签写入 _knownTags 或回灌新 tracking
      expect(published, isEmpty);
      expect(container.read(topicListProvider(2)).value, isEmpty);
      expect(container.read(topicListProvider(2).notifier).knownTags, isEmpty);
      expect(container.read(topicTrackingStateProvider), isEmpty);
    });

    test('超 2000 活跃池下第 2 页待加入话题在途 read 转冷淘汰后：成功与失败重试均保留最新已读游标', () async {
      SharedPreferences.setMockInitialValues({
        'pinned_category_ids': ['2'],
      });
      final prefs = await SharedPreferences.getInstance();

      Completer<TopicListResponse>? pendingPageCompleter;
      final service = _FakeDiscourseService()
        ..onFetchTopics = (categoryId, page) {
          if (page == 0) {
            return Future.value(
              TopicListResponse(
                topics: [
                  _makeTopic(
                    101,
                    categoryId: 2,
                    highestPostNumber: 5,
                    lastReadPostNumber: 5,
                  ),
                ],
                moreTopicsUrl: '/c/dev/2/l/latest.json?page=1',
              ),
            );
          }
          pendingPageCompleter = Completer<TopicListResponse>();
          return pendingPageCompleter!.future;
        };

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          categoryMapProvider.overrideWith(
            (ref) => AsyncData({
              2: Category(
                id: 2,
                name: '开发',
                color: '0088CC',
                textColor: 'FFFFFF',
                slug: 'dev',
              ),
              3: Category(
                id: 3,
                name: '闲聊',
                color: '25AAE2',
                textColor: 'FFFFFF',
                slug: 'chat',
              ),
            }),
          ),
        ],
      );
      addTearDown(container.dispose);

      final listSub = container.listen(topicListProvider(2), (_, _) {});
      addTearDown(listSub.close);

      await container.read(topicListProvider(2).future);
      await Future<void>.delayed(Duration.zero);

      final tracking = container.read(topicTrackingStateProvider.notifier);
      final listNotifier = container.read(topicListProvider(2).notifier);

      // 构造 >2000 活跃池：分类 3 灌入 2005 条活跃新话题 + 分类 2 两条待拼页活跃未读话题（201、301）
      const limit = TopicTrackingStateNotifier.maxTrackedTopics;
      for (var id = 5001; id <= 5000 + limit + 5; id++) {
        tracking.processChannelPayload(_newTopicMessage(id, categoryId: 3));
      }
      tracking.processChannelPayload(
        _unreadMessage(
          201,
          highestPostNumber: 8,
          lastReadPostNumber: 4,
          categoryId: 2,
        ),
      );
      tracking.processChannelPayload(
        _unreadMessage(
          301,
          highestPostNumber: 9,
          lastReadPostNumber: 2,
          categoryId: 2,
        ),
      );

      // (a) 挂起第 2 页期间向待加入话题 201 先发 read(8) 转冷并确认已从主表淘汰，
      // 再重放一条较旧的 read(6) 消息，验证 _pendingLoadMoreStates 单调合并绝不倒退成 6。
      final page1Future = listNotifier.loadMore();
      expect(listNotifier.isLoadingMore, isTrue);

      tracking.processChannelPayload(
        _readMessage(
          201,
          lastReadPostNumber: 8,
          highestPostNumber: 8,
          categoryId: 2,
        ),
      );
      expect(
        container.read(topicTrackingStateProvider).containsKey(201),
        isFalse,
      );

      // 补发较旧的已读消息（lastRead=6, highest=6），同样转冷被淘汰，不得覆盖已记录的高水位 8
      tracking.processChannelPayload(
        _readMessage(
          201,
          lastReadPostNumber: 6,
          highestPostNumber: 6,
          categoryId: 2,
        ),
      );
      expect(
        container.read(topicTrackingStateProvider).containsKey(201),
        isFalse,
      );

      // 第 2 页成功返回旧快照（lastRead=4, highest=8, unread=4），落地后必须保持最高水位 8 / unread=0
      pendingPageCompleter!.complete(
        TopicListResponse(
          topics: [
            _makeTopic(
              201,
              categoryId: 2,
              highestPostNumber: 8,
              lastReadPostNumber: 4,
              unread: 4,
            ),
          ],
          moreTopicsUrl: '/c/dev/2/l/latest.json?page=2',
        ),
      );
      await page1Future;

      final topic201 = container
          .read(topicListProvider(2))
          .value!
          .firstWhere((t) => t.id == 201);
      expect(topic201.lastReadPostNumber, 8);
      expect(topic201.unread, 0);

      // (b) 挂起第 3 页期间向待加入话题 301 发 read 转冷并被主表淘汰 -> 首次请求失败 -> 重试成功
      final page2FailFuture = listNotifier.loadMore();
      expect(listNotifier.isLoadingMore, isTrue);

      tracking.processChannelPayload(
        _readMessage(
          301,
          lastReadPostNumber: 9,
          highestPostNumber: 9,
          categoryId: 2,
        ),
      );
      expect(
        container.read(topicTrackingStateProvider).containsKey(301),
        isFalse,
      );

      pendingPageCompleter!.completeError(Exception('transient error'));
      await page2FailFuture;
      expect(listNotifier.isLoadMoreFailed, isTrue);

      // 紧随重试成功返回旧快照（lastRead=2, unread=7），仍须保留最新已读游标 9 / unread=0
      final retryFuture = listNotifier.retryLoadMore();
      expect(listNotifier.isLoadingMore, isTrue);
      pendingPageCompleter!.complete(
        TopicListResponse(
          topics: [
            _makeTopic(
              301,
              categoryId: 2,
              highestPostNumber: 9,
              lastReadPostNumber: 2,
              unread: 7,
            ),
          ],
          moreTopicsUrl: null,
        ),
      );
      await retryFuture;

      final topic301 = container
          .read(topicListProvider(2))
          .value!
          .firstWhere((t) => t.id == 301);
      expect(topic301.lastReadPostNumber, 9);
      expect(topic301.unread, 0);
    });

    test('分类元数据滞后回退跨分类列表后，元数据就绪时屏幕已有其他分类行仍实时收 delta', () async {
      SharedPreferences.setMockInitialValues({
        'pinned_category_ids': ['2'],
      });
      final prefs = await SharedPreferences.getInstance();

      final categoriesController = ValueNotifier<AsyncValue<Map<int, Category>>>(
        const AsyncLoading(),
      );
      addTearDown(categoriesController.dispose);

      final service = _FakeDiscourseService()
        ..onFetchTopics = (categoryId, page) async {
          // 模拟分类元数据为空（categorySlug == null）时回退返回含其他分类 7 话题的列表
          return TopicListResponse(
            topics: [
              _makeTopic(
                701,
                categoryId: 7,
                highestPostNumber: 5,
                lastReadPostNumber: 5,
              ),
            ],
          );
        };

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          categoryMapProvider.overrideWith((ref) {
            void listener() => ref.invalidateSelf();
            categoriesController.addListener(listener);
            ref.onDispose(() => categoriesController.removeListener(listener));
            return categoriesController.value;
          }),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(topicListProvider(2), (_, _) {});
      addTearDown(sub.close);

      await container.read(topicListProvider(2).future);
      await Future<void>.delayed(Duration.zero);

      // 稍后注入完整分类元数据（分类 2、7、9 彼此无父子关系）
      categoriesController.value = AsyncData({
        2: Category(
          id: 2,
          name: '开发',
          color: '0088CC',
          textColor: 'FFFFFF',
          slug: 'dev',
        ),
        7: Category(
          id: 7,
          name: '精选',
          color: '0E76BD',
          textColor: 'FFFFFF',
          slug: 'featured',
        ),
        9: Category(
          id: 9,
          name: '公告',
          color: '652D90',
          textColor: 'FFFFFF',
          slug: 'news',
        ),
      });
      expect(container.read(categoryMapProvider).value?.containsKey(7), isTrue);

      final listNotifier = container.read(topicListProvider(2).notifier);
      final tracking = container.read(topicTrackingStateProvider.notifier);

      // 屏幕上不含分类 9 的行：推送分类 9 消息仍直接预过滤早退（零索引重建）
      tracking.processChannelPayload(_newTopicMessage(9901, categoryId: 9));
      expect(listNotifier.debugIndexRebuildCount, 0);

      // 屏幕上存在分类 7 的话题 701：即使 tab 是分类 2，也不得漏掉 701 的增量更新
      tracking.processChannelPayload(
        _unreadMessage(
          701,
          highestPostNumber: 9,
          lastReadPostNumber: 5,
          categoryId: 7,
        ),
      );
      final updated701 = container
          .read(topicListProvider(2))
          .value!
          .firstWhere((t) => t.id == 701);
      expect(updated701.highestPostNumber, 9);
      expect(updated701.unread, 4);
    });

    test('refreshTopic() 将话题迁移到未加载的新分类后，向该新分类发送 delta 屏幕该行仍及时更新', () async {
      SharedPreferences.setMockInitialValues({
        'pinned_category_ids': ['2'],
      });
      final prefs = await SharedPreferences.getInstance();

      final service = _FakeDiscourseService();
      service.onFetchTopics = (_, _) async => TopicListResponse(
        topics: [
          _makeTopic(
            101,
            categoryId: 2,
            highestPostNumber: 5,
            lastReadPostNumber: 5,
          ),
        ],
      );
      service.onGetTopicDetail = (id) async => TopicDetail(
        id: id,
        title: 'Moved Topic $id',
        slug: 'topic-$id',
        postsCount: 5,
        postStream: PostStream(posts: const [], stream: const []),
        categoryId: 8,
        closed: false,
        archived: false,
      );

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          categoryMapProvider.overrideWith(
            (ref) => AsyncData({
              2: Category(
                id: 2,
                name: '开发',
                color: '0088CC',
                textColor: 'FFFFFF',
                slug: 'dev',
              ),
              8: Category(
                id: 8,
                name: '归档',
                color: '808281',
                textColor: 'FFFFFF',
                slug: 'archive',
              ),
              9: Category(
                id: 9,
                name: '公告',
                color: '652D90',
                textColor: 'FFFFFF',
                slug: 'news',
              ),
            }),
          ),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(topicListProvider(2), (_, _) {});
      addTearDown(sub.close);

      await container.read(topicListProvider(2).future);
      await Future<void>.delayed(Duration.zero);

      final listNotifier = container.read(topicListProvider(2).notifier);
      final tracking = container.read(topicTrackingStateProvider.notifier);

      // 经 refreshTopic() 将话题 101 移动到此前未加载的分类 8
      await listNotifier.refreshTopic(101);
      final moved = container
          .read(topicListProvider(2))
          .value!
          .firstWhere((t) => t.id == 101);
      expect(moved.categoryId, '8');

      // 无关分类 9 仍直接预过滤早退（零索引重建）
      tracking.processChannelPayload(_newTopicMessage(9910, categoryId: 9));
      expect(listNotifier.debugIndexRebuildCount, 0);

      // 仅携带新分类 8 的 delta 必须命中已更新的 _loadedCategoryIds 并实时刷新屏幕该行
      tracking.processChannelPayload(
        _unreadMessage(
          101,
          highestPostNumber: 9,
          lastReadPostNumber: 5,
          categoryId: 8,
        ),
      );
      final updated101 = container
          .read(topicListProvider(2))
          .value!
          .firstWhere((t) => t.id == 101);
      expect(updated101.highestPostNumber, 9);
      expect(updated101.unread, 4);
    });

    test('静音分类与静音标签 Set 缓存命中不重复构造，静音集合变化时准确失效重算', () {
      PreloadedDataService().debugSeed(
        currentUser: <String, dynamic>{
          'muted_category_ids': <int>[10],
          'indirectly_muted_category_ids': <int>[11],
          'muted_tags': <Map<String, dynamic>>[
            {'id': 77, 'name': 'spoiler'},
          ],
        },
        siteSettings: <String, dynamic>{
          'remove_muted_tags_from_latest': 'always',
        },
        loaded: true,
      );

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          categoryMapProvider.overrideWith((ref) => const AsyncData({})),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(topicTrackingStateProvider.notifier);

      // 连续推送多条普通/静音消息，静音集合未变时只应构建 1 次 Set
      for (var i = 1; i <= 10; i++) {
        notifier.processChannelPayload(
          _newTopicMessage(100 + i, categoryId: i.isEven ? 10 : 2, tags: [
            {'id': i == 3 ? 77 : 99},
          ]),
        );
      }
      notifier.processChannelPayload(
        _newTopicMessage(201, categoryId: 11, tags: [{'id': 99}]),
      );

      final stateAfterFirstBatch = container.read(topicTrackingStateProvider);
      // 分类 10、11 以及带标签 77 的话题被过滤
      expect(stateAfterFirstBatch.containsKey(102), isFalse);
      expect(stateAfterFirstBatch.containsKey(103), isFalse);
      expect(stateAfterFirstBatch.containsKey(201), isFalse);
      // 普通非静音话题正常入表
      expect(stateAfterFirstBatch.containsKey(101), isTrue);

      expect(notifier.debugMutedCategorySetBuildCount, 1);
      expect(TopicTrackingStateNotifier.debugMutedTagSetBuildCount, 1);

      final cachedCatSet1 = notifier.debugCachedMutedCategoryIds;
      final cachedCatSet2 = notifier.debugCachedMutedCategoryIds;
      expect(identical(cachedCatSet1, cachedCatSet2), isTrue);

      final cachedTagSet1 = TopicTrackingStateNotifier.debugCachedMutedTagIds;
      final cachedTagSet2 = TopicTrackingStateNotifier.debugCachedMutedTagIds;
      expect(identical(cachedTagSet1, cachedTagSet2), isTrue);

      // 静音配置变更后立即失效重算并生效
      final mutableCategories = <int>[10, 12];
      final mutableTags = <Map<String, dynamic>>[
        <String, dynamic>{'id': 88, 'name': 'offtopic'},
      ];
      PreloadedDataService().debugSeed(
        currentUser: <String, dynamic>{
          'muted_category_ids': mutableCategories,
          'indirectly_muted_category_ids': <int>[],
          'muted_tags': mutableTags,
        },
        siteSettings: <String, dynamic>{
          'remove_muted_tags_from_latest': 'always',
        },
        loaded: true,
      );

      notifier.processChannelPayload(
        _newTopicMessage(301, categoryId: 12, tags: [{'id': 77}]),
      );
      notifier.processChannelPayload(
        _newTopicMessage(302, categoryId: 2, tags: [{'id': 88}]),
      );
      notifier.processChannelPayload(
        _newTopicMessage(303, categoryId: 2, tags: [{'id': 77}]),
      );

      final stateAfterSecondBatch = container.read(topicTrackingStateProvider);
      expect(stateAfterSecondBatch.containsKey(301), isFalse);
      expect(stateAfterSecondBatch.containsKey(302), isFalse);
      expect(stateAfterSecondBatch.containsKey(303), isTrue);
      expect(notifier.debugMutedCategorySetBuildCount, 2);
      expect(TopicTrackingStateNotifier.debugMutedTagSetBuildCount, 2);

      // Suggestion 2：同引用同长度列表原地修改元素时，缓存也必须立即失效重算
      mutableCategories[1] = 15;
      mutableTags[0]['id'] = 95;

      notifier.processChannelPayload(
        _newTopicMessage(304, categoryId: 15, tags: [{'id': 77}]),
      );
      notifier.processChannelPayload(
        _newTopicMessage(305, categoryId: 12, tags: [{'id': 95}]),
      );
      notifier.processChannelPayload(
        _newTopicMessage(306, categoryId: 12, tags: [{'id': 88}]),
      );

      final stateAfterInPlaceMutate = container.read(topicTrackingStateProvider);
      expect(stateAfterInPlaceMutate.containsKey(304), isFalse);
      expect(stateAfterInPlaceMutate.containsKey(305), isFalse);
      expect(stateAfterInPlaceMutate.containsKey(306), isTrue);
      expect(notifier.debugMutedCategorySetBuildCount, 3);
      expect(TopicTrackingStateNotifier.debugMutedTagSetBuildCount, 3);
    });

    test('无关话题推送零线性扫描不唤醒无关 TopicListNotifier，相关话题精准实时更新', () async {
      SharedPreferences.setMockInitialValues({
        'pinned_category_ids': ['2', '3'],
      });
      final prefs = await SharedPreferences.getInstance();
      final service = _FakeDiscourseService()
        ..onFetchTopics = (categoryId, page) async {
          if (categoryId == 2) {
            return TopicListResponse(
              topics: [
                _makeTopic(
                  101,
                  categoryId: 2,
                  highestPostNumber: 5,
                  lastReadPostNumber: 5,
                ),
                _makeTopic(
                  102,
                  categoryId: 2,
                  highestPostNumber: 1,
                  lastReadPostNumber: null,
                  unseen: true,
                ),
              ],
            );
          }
          return TopicListResponse(
            topics: [
              _makeTopic(
                201,
                categoryId: 3,
                highestPostNumber: 3,
                lastReadPostNumber: 3,
              ),
            ],
          );
        };

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          discourseServiceProvider.overrideWithValue(service),
          categoryMapProvider.overrideWith(
            (ref) => AsyncData({
              2: Category(
                id: 2,
                name: '开发',
                color: '0088CC',
                textColor: 'FFFFFF',
                slug: 'dev',
              ),
              3: Category(
                id: 3,
                name: '闲聊',
                color: '25AAE2',
                textColor: 'FFFFFF',
                slug: 'chat',
              ),
              9: Category(
                id: 9,
                name: '公告',
                color: '652D90',
                textColor: 'FFFFFF',
                slug: 'news',
              ),
            }),
          ),
        ],
      );
      addTearDown(container.dispose);

      // 挂载两个常驻分类列表，等待首屏加载与首屏延迟同步完成
      await container.read(topicListProvider(2).future);
      await container.read(topicListProvider(3).future);
      await Future<void>.delayed(Duration.zero);

      final cat2Notifier = container.read(topicListProvider(2).notifier);
      final cat3Notifier = container.read(topicListProvider(3).notifier);
      final baseCat2FullScans = cat2Notifier.debugFullScanCount;
      final baseCat2IncSyncs = cat2Notifier.debugIncrementalSyncCount;
      final baseCat2IndexRebuilds = cat2Notifier.debugIndexRebuildCount;
      final baseCat3FullScans = cat3Notifier.debugFullScanCount;
      final baseCat3IncSyncs = cat3Notifier.debugIncrementalSyncCount;
      final baseCat3IndexRebuilds = cat3Notifier.debugIndexRebuildCount;

      var cat2Emissions = 0;
      var cat3Emissions = 0;
      final sub2 = container.listen(topicListProvider(2), (_, _) {
        cat2Emissions++;
      });
      final sub3 = container.listen(topicListProvider(3), (_, _) {
        cat3Emissions++;
      });
      addTearDown(sub2.close);
      addTearDown(sub3.close);

      final tracking = container.read(topicTrackingStateProvider.notifier);

      // 1. 推送 10 条完全无关分类（分类 9）的全站话题消息：
      // 两个常驻分类列表均由分类预过滤直接早退——零线性扫描、零索引重建、零增量更新、零唤醒
      for (var id = 9001; id <= 9010; id++) {
        tracking.processChannelPayload(_newTopicMessage(id, categoryId: 9));
      }
      expect(cat2Notifier.debugFullScanCount, baseCat2FullScans);
      expect(cat2Notifier.debugIncrementalSyncCount, baseCat2IncSyncs);
      expect(cat2Notifier.debugIndexRebuildCount, baseCat2IndexRebuilds);
      expect(cat3Notifier.debugFullScanCount, baseCat3FullScans);
      expect(cat3Notifier.debugIncrementalSyncCount, baseCat3IncSyncs);
      expect(cat3Notifier.debugIndexRebuildCount, baseCat3IndexRebuilds);
      expect(cat2Emissions, 0);
      expect(cat3Emissions, 0);

      // 2. 同一事件循环内连续同步发送：与分类 2 列表话题 101 相关的未读回复消息 +
      // 紧随其后的无关分类 9 新话题消息。两路同步推送绝不互相覆盖丢 delta，
      // 仅唤醒分类 2 做 O(1) 增量更新（分类 2 首屏已建过索引，直接复用不再重建）。
      tracking.processChannelPayload(
        _unreadMessage(
          101,
          categoryId: 2,
          highestPostNumber: 8,
          lastReadPostNumber: 5,
        ),
      );
      tracking.processChannelPayload(_newTopicMessage(9099, categoryId: 9));
      expect(cat2Notifier.debugFullScanCount, baseCat2FullScans);
      expect(cat2Notifier.debugIncrementalSyncCount, baseCat2IncSyncs + 1);
      expect(cat2Notifier.debugIndexRebuildCount, baseCat2IndexRebuilds);
      expect(cat2Emissions, 1);

      final updatedTopic101 = container
          .read(topicListProvider(2))
          .value!
          .firstWhere((t) => t.id == 101);
      expect(updatedTopic101.highestPostNumber, 8);
      expect(updatedTopic101.lastReadPostNumber, 5);
      expect(updatedTopic101.unread, 3);

      // 分类 3 依旧纹丝不动（首屏无未读回灌，连首次索引都未建）
      expect(cat3Notifier.debugFullScanCount, baseCat3FullScans);
      expect(cat3Notifier.debugIncrementalSyncCount, baseCat3IncSyncs);
      expect(cat3Notifier.debugIndexRebuildCount, 0);
      expect(cat3Emissions, 0);

      // 3. 跨端读完话题 101 后，未读角标实时归零
      tracking.processChannelPayload(
        _readMessage(
          101,
          categoryId: 2,
          lastReadPostNumber: 8,
          highestPostNumber: 8,
        ),
      );
      final readTopic101 = container
          .read(topicListProvider(2))
          .value!
          .firstWhere((t) => t.id == 101);
      expect(readTopic101.unread, 0);
      expect(readTopic101.lastReadPostNumber, 8);
      expect(cat3Emissions, 0);

      // 4. Suggestion 1b：刚刷新换页后的新列表遇到无关分类推送零索引重建，
      // 仅在首次遇到本分类消息时建一次索引，随后同列表增量更新直接复用该索引。
      await cat3Notifier.refresh();
      await Future<void>.delayed(Duration.zero);
      final rebuildsAfterRefresh = cat3Notifier.debugIndexRebuildCount;
      expect(rebuildsAfterRefresh, 0);

      for (var id = 9101; id <= 9105; id++) {
        tracking.processChannelPayload(_newTopicMessage(id, categoryId: 9));
      }
      expect(cat3Notifier.debugIndexRebuildCount, 0);

      tracking.processChannelPayload(
        _unreadMessage(
          201,
          categoryId: 3,
          highestPostNumber: 6,
          lastReadPostNumber: 3,
        ),
      );
      expect(cat3Notifier.debugIndexRebuildCount, 1);
      expect(
        container
            .read(topicListProvider(3))
            .value!
            .firstWhere((t) => t.id == 201)
            .unread,
        3,
      );

      // 同一列表后续本分类消息继续 O(1) 复用索引，不再重建
      tracking.processChannelPayload(
        _readMessage(
          201,
          categoryId: 3,
          lastReadPostNumber: 6,
          highestPostNumber: 6,
        ),
      );
      expect(cat3Notifier.debugIndexRebuildCount, 1);
      expect(
        container
            .read(topicListProvider(3))
            .value!
            .firstWhere((t) => t.id == 201)
            .unread,
        0,
      );
    });

    testWidgets(
      'FilterDropdown 与 TopicFilterMenuButton 精准 .select 仅在展示计数变化时重绘',
      (tester) async {
        await LocaleSettings.setLocale(AppLocale.zh);
        final container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            categoryMapProvider.overrideWith((ref) => const AsyncData({})),
          ],
        );
        addTearDown(container.dispose);

        var dropdownBuilds = 0;
        var menuBuilds = 0;
        FilterDropdown.debugOnBuild = () => dropdownBuilds++;
        TopicFilterMenuButton.debugOnBuild = () => menuBuilds++;
        addTearDown(() {
          FilterDropdown.debugOnBuild = null;
          TopicFilterMenuButton.debugOnBuild = null;
        });

        container.read(currentTabCategoryIdProvider.notifier).state = 2;

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: TranslationProvider(
              child: AppWindow(
                navigatorKey: navigatorKey,
                home: FluxScaffold(
                  body: Column(
                    children: [
                      FilterDropdown(
                        currentFilter: TopicListFilter.unread,
                        isLoggedIn: true,
                        onFilterChanged: (_) {},
                      ),
                      TopicFilterMenuButton(
                        currentFilter: TopicListFilter.latest,
                        isLoggedIn: true,
                        onFilterChanged: (_) {},
                        currentSubset: NewSubset.all,
                        onSubsetChanged: (_) {},
                        currentOrder: TopicSortOrder.defaultOrder,
                        ascending: false,
                        onOrderChanged: (_) {},
                        onToggleAscending: () {},
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final initialDropdownBuilds = dropdownBuilds;
        final initialMenuBuilds = menuBuilds;
        final tracking = container.read(topicTrackingStateProvider.notifier);

        // 推送无关分类（分类 5）未读消息与当前分类（分类 2）的纯新话题消息：
        // FilterDropdown(unread@cat2) 与 TopicFilterMenuButton(latest) 均不应重建
        tracking.processChannelPayload(
          _unreadMessage(
            501,
            categoryId: 5,
            highestPostNumber: 4,
            lastReadPostNumber: 2,
          ),
        );
        tracking.processChannelPayload(_newTopicMessage(502, categoryId: 2));
        await tester.pump();

        expect(dropdownBuilds, initialDropdownBuilds);
        expect(menuBuilds, initialMenuBuilds);

        // 推送分类 2 的未读消息：FilterDropdown(unread@cat2) 精准重建并显示 (1)，
        // 而处于 latest 模式的 TopicFilterMenuButton 按钮本身无需重建
        tracking.processChannelPayload(
          _unreadMessage(
            503,
            categoryId: 2,
            highestPostNumber: 6,
            lastReadPostNumber: 3,
          ),
        );
        await tester.pump();

        expect(dropdownBuilds, initialDropdownBuilds + 1);
        expect(menuBuilds, initialMenuBuilds);
        expect(find.textContaining('(1)'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });

  group('P-P1-20: BoostDanmaku 合成期位移动画与零 Ticker/Timer 泄漏', () {
    testWidgets(
      '弹幕飞行期间父 Widget 与 _DanmakuItem 零重建、点击跟随合成坐标且退出零残留 Ticker',
      (tester) async {
        final previousInterval =
            VisibilityDetectorController.instance.updateInterval;
        VisibilityDetectorController.instance.updateInterval = Duration.zero;
        addTearDown(() {
          VisibilityDetectorController.instance.updateInterval =
              previousInterval;
          BoostDanmaku.debugOnParentBuild = null;
          BoostDanmaku.debugOnItemBuild = null;
        });

        var parentBuilds = 0;
        var itemBuilds = 0;
        BoostDanmaku.debugOnParentBuild = () => parentBuilds++;
        BoostDanmaku.debugOnItemBuild = () => itemBuilds++;

        Boost? tappedBoost;
        Rect? tappedRect;
        final tickerEnabled = ValueNotifier<bool>(true);
        addTearDown(tickerEnabled.dispose);

        final boosts = <Boost>[
          const Boost(
            id: 1,
            cooked: '<p>合成弹幕测试</p>',
            user: BoostUser(id: 10, username: 'alice', avatarTemplate: ''),
          ),
        ];

        await tester.pumpWidget(
          AppWindow(
            home: FluxScaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: tickerEnabled,
                builder: (context, enabled, _) => TickerMode(
                  enabled: enabled,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: 400,
                      height: 120,
                      child: BoostDanmaku(
                        visibilityKey: 'batch5-danmaku-test',
                        boosts: boosts,
                        pixelsPerSecond: 100,
                        launchIntervalSeconds: 5.0,
                        launchIntervalJitterSeconds: 0.0,
                        onBoostTap: (boost, rect) {
                          tappedBoost = boost;
                          tappedRect = rect;
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        // 等待可见性回调触发并让首条弹幕入轨挂载
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
          if (find.text('合成弹幕测试').evaluate().isNotEmpty) break;
        }
        expect(find.text('合成弹幕测试'), findsOneWidget);
        // 让首帧 post-frame 宽度上报完成
        await tester.pump();

        expect(BoostDanmaku.debugActiveTickerCount, 1);

        final parentBuildsAfterLaunch = parentBuilds;
        final itemBuildsAfterLaunch = itemBuilds;
        final xBefore = tester.getTopLeft(find.text('合成弹幕测试')).dx;

        // 连续飞行 30 帧（1.5 秒，左移约 150px 稳落视口中央）：
        // 全程仅合成层 Transform 推进，零父 Widget 重建、零 _DanmakuItem 内容子树重建
        for (var frame = 0; frame < 30; frame++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        final xAfter = tester.getTopLeft(find.text('合成弹幕测试')).dx;
        expect(xAfter, lessThan(xBefore - 100));
        expect(parentBuilds, parentBuildsAfterLaunch);
        expect(itemBuilds, itemBuildsAfterLaunch);

        // 点击飞行中的弹幕，验证合成偏移下的 hitTest 与锚点坐标同步跟随
        await tester.tap(find.text('合成弹幕测试'));
        await tester.pump();
        expect(tappedBoost?.id, 1);
        expect(tappedRect, isNotNull);
        expect((tappedRect!.left - xAfter).abs(), lessThan(40));

        // 禁用 TickerMode 必须立即停表
        tickerEnabled.value = false;
        await tester.pump();
        expect(BoostDanmaku.debugActiveTickerCount, 0);

        // 恢复后重新运行，退出卸载时必须零残留 Ticker/Timer
        tickerEnabled.value = true;
        await tester.pump();
        expect(BoostDanmaku.debugActiveTickerCount, 1);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(BoostDanmaku.debugActiveTickerCount, 0);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('P-P1-19: UserProfileHeader TextPainter 缓存命中、失效复用与零泄漏', () {
    setUp(() {
      ProfileTextMeasureCache.debugReset();
    });

    tearDown(() {
      ProfileTextMeasureCache.debugReset();
    });

    testWidgets(
      '同参数下拉/重建全命中缓存不重创 TextPainter，参数变更失效后可复用且零泄漏',
      (tester) async {
        await LocaleSettings.setLocale(AppLocale.zh);

        final userNotifier = ValueNotifier<User>(
          User(
            id: 1,
            username: 'alice',
            name: 'Alice Chen',
            trustLevel: 2,
          ),
        );
        final pullExtentNotifier = ValueNotifier<double>(0);
        final widthNotifier = ValueNotifier<double>(400);
        final textScalerNotifier = ValueNotifier<TextScaler>(
          TextScaler.noScaling,
        );
        final directionNotifier = ValueNotifier<TextDirection>(
          TextDirection.ltr,
        );
        addTearDown(() {
          userNotifier.dispose();
          pullExtentNotifier.dispose();
          widthNotifier.dispose();
          textScalerNotifier.dispose();
          directionNotifier.dispose();
        });

        await tester.pumpWidget(
          TranslationProvider(
            child: AppWindow(
              home: FluxScaffold(
                body: ListenableBuilder(
                  listenable: Listenable.merge([
                    userNotifier,
                    pullExtentNotifier,
                    widthNotifier,
                    textScalerNotifier,
                    directionNotifier,
                  ]),
                  builder: (context, _) {
                    final media = MediaQuery.of(context);
                    return Directionality(
                      textDirection: directionNotifier.value,
                      child: MediaQuery(
                        data: media.copyWith(
                          textScaler: textScalerNotifier.value,
                        ),
                        child: Builder(
                          builder: (innerContext) => Align(
                            alignment: Alignment.topLeft,
                            child: SizedBox(
                              width: widthNotifier.value,
                              height: 400,
                              child: CustomScrollView(
                                slivers: [
                                  SliverPersistentHeader(
                                    pinned: true,
                                    delegate: UserProfileHeaderDelegate(
                                      context: innerContext,
                                      width: widthNotifier.value,
                                      topInset: 0,
                                      pullExtent: pullExtentNotifier.value,
                                      header: UserProfileHeader(
                                        user: userNotifier.value,
                                        avatar: const SizedBox.square(
                                          dimension: 80,
                                        ),
                                        trailing: const SizedBox.square(
                                          dimension: 40,
                                        ),
                                        onBackground: () {},
                                      ),
                                      toolbarBuilder: (_, _) =>
                                          const SizedBox.shrink(),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // 原有动态模糊节点必须完整保留
        expect(find.byType(ImageFiltered), findsOneWidget);
        expect(ProfileTextMeasureCache.debugCacheMisses, 1);
        expect(ProfileTextMeasureCache.debugCacheHits, 0);
        expect(ProfileTextMeasureCache.debugUndisposedPainterCount, 0);

        // 连续模拟下拉拉伸重建 5 次：相同测量参数必须 100% 命中缓存
        for (var pull = 10.0; pull <= 50.0; pull += 10.0) {
          pullExtentNotifier.value = pull;
          await tester.pump();
        }
        expect(ProfileTextMeasureCache.debugCacheMisses, 1);
        expect(ProfileTextMeasureCache.debugCacheHits, 5);
        expect(ProfileTextMeasureCache.debugUndisposedPainterCount, 0);

        // 变更文本 -> 触发 miss 并立即 dispose
        userNotifier.value = User(
          id: 1,
          username: 'alice',
          name: 'Bob Wang',
          trustLevel: 2,
        );
        await tester.pump();
        expect(ProfileTextMeasureCache.debugCacheMisses, 2);
        expect(ProfileTextMeasureCache.debugUndisposedPainterCount, 0);

        // 变更 maxWidth -> 触发 miss
        widthNotifier.value = 320;
        await tester.pump();
        expect(ProfileTextMeasureCache.debugCacheMisses, 3);
        expect(ProfileTextMeasureCache.debugUndisposedPainterCount, 0);

        // 变更 textScaler -> 触发 miss
        textScalerNotifier.value = const TextScaler.linear(1.25);
        await tester.pump();
        expect(ProfileTextMeasureCache.debugCacheMisses, 4);
        expect(ProfileTextMeasureCache.debugUndisposedPainterCount, 0);

        // 变更 textDirection -> 触发 miss
        directionNotifier.value = TextDirection.rtl;
        await tester.pump();
        expect(ProfileTextMeasureCache.debugCacheMisses, 5);
        expect(ProfileTextMeasureCache.debugUndisposedPainterCount, 0);

        // 切回初始参数 -> 命中已有缓存，不再 miss
        final hitsBeforeRestore = ProfileTextMeasureCache.debugCacheHits;
        userNotifier.value = User(
          id: 1,
          username: 'alice',
          name: 'Alice Chen',
          trustLevel: 2,
        );
        widthNotifier.value = 400;
        textScalerNotifier.value = TextScaler.noScaling;
        directionNotifier.value = TextDirection.ltr;
        await tester.pump();
        expect(ProfileTextMeasureCache.debugCacheMisses, 5);
        expect(ProfileTextMeasureCache.debugCacheHits, hitsBeforeRestore + 1);
        expect(ProfileTextMeasureCache.debugUndisposedPainterCount, 0);

        // 超过缓存上限后严格按 LRU 截断，且零未释放 TextPainter
        for (var i = 0; i < ProfileTextMeasureCache.maxEntries + 16; i++) {
          ProfileTextMeasureCache.measure(
            text: 'User $i',
            style: const TextStyle(fontSize: 20),
            maxWidth: 300,
            textScaler: TextScaler.noScaling,
            textDirection: TextDirection.ltr,
          );
        }
        expect(
          ProfileTextMeasureCache.debugCacheLength,
          ProfileTextMeasureCache.maxEntries,
        );
        expect(ProfileTextMeasureCache.debugUndisposedPainterCount, 0);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });

  group('P-P1-10: TopicsPage 折叠头全程保活与完全折叠点击穿透', () {
    testWidgets(
      '真实首页跨越展开 → 半折叠 → 完全折叠 → 再展开：横向标签滚动区保留同一 ScrollableState 与偏移，完全折叠占高为 0 且不命中',
      (tester) async {
        await LocaleSettings.setLocale(AppLocale.zh);
        PreloadedDataService().debugSeed(
          currentUser: null,
          siteSettings: null,
          loaded: true,
        );
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues({
          'pinned_category_ids': ['2', '3'],
        });
        final prefs = await SharedPreferences.getInstance();

        final categories = <Category>[
          Category(
            id: 2,
            name: '开发',
            color: '0088CC',
            textColor: 'FFFFFF',
            slug: 'dev',
          ),
          Category(
            id: 3,
            name: '闲聊',
            color: '25AAE2',
            textColor: 'FFFFFF',
            slug: 'chat',
          ),
        ];
        final topics = <Topic>[
          for (var i = 1; i <= 40; i++)
            _makeTopic(
              i,
              categoryId: i.isEven ? 2 : 3,
              highestPostNumber: 5,
              lastReadPostNumber: 5,
            ),
        ];
        final service = _FakeDiscourseService()
          ..categories = categories
          ..onFetchTopics = (_, _) async => TopicListResponse(topics: topics);

        final container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            discourseServiceProvider.overrideWithValue(service),
            isConnectedProvider.overrideWith((ref) => Stream.value(true)),
            currentUserProvider.overrideWith(
              () => _FixedCurrentUserNotifier(null),
            ),
            categoryMapProvider.overrideWith(
              (ref) => AsyncData({for (final c in categories) c.id: c}),
            ),
            visibleCategoryIdsProvider.overrideWithValue({2, 3}),
            messageBusInitProvider.overrideWith(_NoMessageBus.new),
          ],
        );
        addTearDown(container.dispose);

        final initialTags = <String>[
          for (var i = 1; i <= 10; i++) 'long-tag-item-$i',
        ];

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: TranslationProvider(
              child: AppWindow(
                navigatorKey: navigatorKey,
                home: const FluxScaffold(body: TopicsPage()),
              ),
            ),
          ),
        );
        // 等待首帧 externalSelection 同步完成后再写入选中标签，避免被首帧空 externalTag 覆盖
        await tester.pumpAndSettle();
        container.read(tabTagsProvider(null).notifier).state = initialTags;
        await tester.pumpAndSettle();

        expect(container.read(topicListProvider(null)).value?.length, 40);
        expect(find.byType(PaintedTopicCard), findsWidgets);

        final bandFinder = find.byKey(const ValueKey('home-collapsible-band'));
        expect(bandFinder, findsOneWidget);
        final tagScrollViewFinder = find.descendant(
          of: find.byKey(const ValueKey('home-tags-row')),
          matching: find.byType(SingleChildScrollView),
        );
        final tagScrollableFinder = find.descendant(
          of: tagScrollViewFinder,
          matching: find.byType(Scrollable),
        );
        expect(tagScrollableFinder, findsOneWidget);

        // 1. 展开态：折叠段高度应为 分类(40) + 标签(36) = 76
        final bandBox = tester.renderObject<RenderBox>(bandFinder);
        expect(bandBox.size.height, closeTo(76.0, 0.5));

        final tagScrollableBefore = tester.state<ScrollableState>(
          tagScrollableFinder,
        );
        expect(tagScrollableBefore.position.maxScrollExtent, greaterThan(80.0));
        tagScrollableBefore.position.jumpTo(80.0);
        await tester.pump();
        final savedOffset = tagScrollableBefore.position.pixels;
        expect(savedOffset, closeTo(80.0, 0.5));

        // 记录展开态时标签行中心与首个标签芯片位置，用于完全折叠后验证命中穿透与隔离
        final hiddenTapPoint = tester.getCenter(tagScrollViewFinder);
        final firstTagCenter = tester.getCenter(
          find.descendant(
            of: tagScrollViewFinder,
            matching: find.text('long-tag-item-1'),
          ),
        );

        // 2. 半折叠态：向上拖动列表使折叠段处于 (5, 71) 区间
        final gesture = await tester.startGesture(const Offset(200, 480));
        var reachedHalfCollapsed = false;
        for (var step = 0; step < 30; step++) {
          await gesture.moveBy(const Offset(0, -10));
          await tester.pump(const Duration(milliseconds: 16));
          final h = bandBox.size.height;
          if (h > 5.0 && h < 71.0) {
            reachedHalfCollapsed = true;
            break;
          }
        }
        expect(reachedHalfCollapsed, isTrue);
        expect(
          identical(
            tester.state<ScrollableState>(tagScrollableFinder),
            tagScrollableBefore,
          ),
          isTrue,
        );
        expect(tagScrollableBefore.position.pixels, closeTo(savedOffset, 0.5));

        // 3. 完全折叠态：继续向上拖过整个折叠行程并松手稳定
        for (var step = 0; step < 12; step++) {
          await gesture.moveBy(const Offset(0, -24));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        await tester.pumpAndSettle();

        expect(bandBox.size.height, 0.0);
        expect(
          identical(
            tester.state<ScrollableState>(tagScrollableFinder),
            tagScrollableBefore,
          ),
          isTrue,
        );
        expect(tagScrollableBefore.position.pixels, closeTo(savedOffset, 0.5));

        // 完全折叠时对原折叠区域（标签行中心、原标签芯片坐标、折叠段顶缘）做命中测试：
        // 路径中绝不包含折叠段自身或其任意子树后代（含横向滚动容器、标签芯片、删除按钮），
        // 点击完全穿透到下方列表且不误触发标签操作（不直接 tap 卡片避免跳离首页）。
        bool isWithinSubtree(Object target, RenderObject ancestor) {
          if (target is! RenderObject) return false;
          RenderObject? current = target;
          while (current != null) {
            if (identical(current, ancestor)) return true;
            current = current.parent;
          }
          return false;
        }

        final bandOrigin = tester.getTopLeft(bandFinder);
        for (final probePoint in [
          hiddenTapPoint,
          firstTagCenter,
          bandOrigin,
        ]) {
          final hitResult = tester.hitTestOnBinding(probePoint);
          expect(
            hitResult.path.any((entry) => isWithinSubtree(entry.target, bandBox)),
            isFalse,
          );
        }
        expect(container.read(tabTagsProvider(null)).length, initialTags.length);

        // 4. 再次展开态：向下拖回列表顶部并稳定，同一 ScrollableState 与偏移全程保留
        final expandGesture = await tester.startGesture(const Offset(200, 320));
        for (var step = 0; step < 18; step++) {
          await expandGesture.moveBy(const Offset(0, 30));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await expandGesture.up();
        await tester.pumpAndSettle();

        expect(bandBox.size.height, closeTo(76.0, 0.5));
        expect(
          identical(
            tester.state<ScrollableState>(tagScrollableFinder),
            tagScrollableBefore,
          ),
          isTrue,
        );
        expect(tagScrollableBefore.position.pixels, closeTo(savedOffset, 0.5));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 500));
      },
    );
  });

  group('P-P1-19: CoverResizeImage 两维 BoxFit.cover 安全下采样与真实像素清晰度', () {
    setUp(() {
      CoverResizeImage.debugOnComputeTargetSize = null;
      CoverResizeImage.debugProviderResolver = null;
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    });

    tearDown(() {
      CoverResizeImage.debugOnComputeTargetSize = null;
      CoverResizeImage.debugProviderResolver = null;
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    });

    test('computeTargetSize 对超宽图不压糊、对普通大图按两维 cover 等比下采样', () {
      // 超宽 2000x200 放入 400x200 与 400x360：高边已 <= 目标，必须保留原图
      final cover200 = CoverResizeImage(
        MemoryImage(Uint8List(0)),
        minWidth: 400,
        minHeight: 200,
      );
      final ultraWideSize = cover200.computeTargetSize(2000, 200);
      expect(ultraWideSize.width, isNull);
      expect(ultraWideSize.height, isNull);

      final cover360 = CoverResizeImage(
        MemoryImage(Uint8List(0)),
        minWidth: 400,
        minHeight: 360,
      );
      final ultraWideTallSize = cover360.computeTargetSize(2000, 200);
      expect(ultraWideTallSize.width, isNull);
      expect(ultraWideTallSize.height, isNull);

      // 普通大图 2000x1500 放入 400x200：scale = max(0.2, 0.133) = 0.2 -> 400x300
      final regularSize = cover200.computeTargetSize(2000, 1500);
      expect(regularSize.width, 400);
      expect(regularSize.height, 300);

      // 超宽 2000x200 放入 400x100：scale = max(0.2, 0.5) = 0.5 -> 1000x100（绝不压到 400x40）
      final cover100 = CoverResizeImage(
        MemoryImage(Uint8List(0)),
        minWidth: 400,
        minHeight: 100,
      );
      final halfWideSize = cover100.computeTargetSize(2000, 200);
      expect(halfWideSize.width, 1000);
      expect(halfWideSize.height, 100);
    });

    testWidgets(
      'UserProfileCover 渲染 2000x200 超宽图（展开与下拉拉伸）中心 1px 细线清晰，2000x1500 普通大图真实按 cover 下采样',
      (tester) async {
        await LocaleSettings.setLocale(AppLocale.zh);
        PreloadedDataService().debugSeed(
          currentUser: null,
          siteSettings: null,
          loaded: true,
        );
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final ultraWideBytes = (await tester.runAsync(
          () => _generateHorizontalStripePng(2000, 200),
        ))!;
        final largeRegularBytes = (await tester.runAsync(
          () => _generateHorizontalStripePng(2000, 1500),
        ))!;

        const ultraWideUrl = 'https://example.test/cover_ultrawide_2000x200.png';
        const largeRegularUrl = 'https://example.test/cover_large_2000x1500.png';

        final ultraWideMemory = MemoryImage(ultraWideBytes);
        final largeRegularMemory = MemoryImage(largeRegularBytes);
        CoverResizeImage.debugProviderResolver = (url) {
          if (url == ultraWideUrl) return ultraWideMemory;
          if (url == largeRegularUrl) return largeRegularMemory;
          return null;
        };

        final decodeRecords =
            <({int srcW, int srcH, int? targetW, int? targetH})>[];
        CoverResizeImage.debugOnComputeTargetSize =
            (srcW, srcH, targetW, targetH) {
              decodeRecords.add((
                srcW: srcW,
                srcH: srcH,
                targetW: targetW,
                targetH: targetH,
              ));
            };

        final heightNotifier = ValueNotifier<double>(133.0);
        final urlNotifier = ValueNotifier<String>(ultraWideUrl);
        addTearDown(() {
          heightNotifier.dispose();
          urlNotifier.dispose();
        });
        final boundaryKey = GlobalKey();

        await tester.pumpWidget(
          TranslationProvider(
            child: AppWindow(
              navigatorKey: navigatorKey,
              home: FluxScaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: ListenableBuilder(
                    listenable: Listenable.merge([heightNotifier, urlNotifier]),
                    builder: (context, _) => RepaintBoundary(
                      key: boundaryKey,
                      child: SizedBox(
                        width: 400,
                        height: heightNotifier.value,
                        child: UserProfileCover(
                          imageUrl: urlNotifier.value,
                          onTap: () {},
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        // 等待 Image 节点实际使用的 CoverResizeImage 解码完成并核验解码像素尺寸
        final coverImage1 = tester.widget<Image>(find.byType(Image));
        final decodedUltraWide = (await tester.runAsync(
          () => _resolveDecodedImageSize(coverImage1.image),
        ))!;
        await tester.pump();
        expect(decodedUltraWide.width, 2000);
        expect(decodedUltraWide.height, 200);
        expect(decodeRecords.last.targetW, isNull);
        expect(decodeRecords.last.targetH, isNull);

        // 1. 默认展开态（400x133）像素校验：1px 红/青细线清晰可辨
        final expandedCapture = (await tester.runAsync(() async {
          final boundary =
              boundaryKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final img = await boundary.toImage(pixelRatio: 1.0);
          try {
            final bytes = (await img.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!.buffer.asUint8List();
            return (width: img.width, height: img.height, bytes: bytes);
          } finally {
            img.dispose();
          }
        }))!;
        final expandedStats = _measureVerticalStripeContrast(
          expandedCapture.bytes,
          expandedCapture.width,
          expandedCapture.height,
          x: expandedCapture.width ~/ 2,
          startY: 20,
          endY: expandedCapture.height - 20,
        );
        expect(expandedStats.contrast, greaterThan(180));
        expect(expandedStats.signChanges, greaterThanOrEqualTo(10));

        // 2. 下拉拉伸态（400x320）：不触发重复重解码，且像素中心区域依然清晰保留高反差条纹
        final decodeCountBeforeStretch = decodeRecords.length;
        heightNotifier.value = 320.0;
        await tester.pump();
        expect(decodeRecords.length, decodeCountBeforeStretch);

        final stretchedCapture = (await tester.runAsync(() async {
          final boundary =
              boundaryKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final img = await boundary.toImage(pixelRatio: 1.0);
          try {
            final bytes = (await img.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!.buffer.asUint8List();
            return (width: img.width, height: img.height, bytes: bytes);
          } finally {
            img.dispose();
          }
        }))!;
        final stretchedStats = _measureVerticalStripeContrast(
          stretchedCapture.bytes,
          stretchedCapture.width,
          stretchedCapture.height,
          x: stretchedCapture.width ~/ 2,
          startY: 40,
          endY: stretchedCapture.height - 40,
        );
        expect(stretchedStats.contrast, greaterThan(180));
        expect(stretchedStats.signChanges, greaterThanOrEqualTo(10));

        // 3. 切换为 2000x1500 普通大图：确实按两维 cover 下采样，而非全尺寸 2000x1500 解码
        heightNotifier.value = 133.0;
        urlNotifier.value = largeRegularUrl;
        await tester.pump();

        final coverImage2 = tester.widget<Image>(find.byType(Image));
        final decodedLarge = (await tester.runAsync(
          () => _resolveDecodedImageSize(coverImage2.image),
        ))!;
        await tester.pump();

        expect(decodedLarge.width, lessThan(2000));
        expect(decodedLarge.height, lessThan(1500));
        expect(decodedLarge.width, greaterThanOrEqualTo(400));
        expect(decodedLarge.height, greaterThanOrEqualTo(373));
        expect(decodeRecords.last.targetW, decodedLarge.width);
        expect(decodeRecords.last.targetH, decodedLarge.height);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      '高 UserCard 背景渲染 2000x200 超宽图不按单边 cacheWidth 压糊，中心细线经渐变蒙版后仍清晰可辨',
      (tester) async {
        await LocaleSettings.setLocale(AppLocale.zh);
        PreloadedDataService().debugSeed(
          currentUser: null,
          siteSettings: null,
          loaded: true,
        );
        tester.view.physicalSize = const Size(380, 700);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();

        final ultraWideBytes = (await tester.runAsync(
          () => _generateHorizontalStripePng(2000, 200),
        ))!;
        const cardBgUrl = 'https://example.test/user_card_ultrawide.png';
        final ultraWideMemory = MemoryImage(ultraWideBytes);
        CoverResizeImage.debugProviderResolver = (url) =>
            url == cardBgUrl ? ultraWideMemory : null;

        final loggedInViewer = User(
          id: 1,
          username: 'viewer',
          name: 'Viewer',
          trustLevel: 2,
        );
        final tallCardUser = User(
          id: 42,
          username: 'tall_user',
          name: 'Tall Profile User',
          trustLevel: 3,
          cardBackgroundUploadUrl: cardBgUrl,
          location: 'Shanghai, China',
          websiteName: 'example.test',
          timeRead: 86400,
          totalFollowing: 120,
          totalFollowers: 340,
          gamificationScore: 9876,
          canChatUser: true,
          canSendPrivateMessageToUser: true,
          canFollow: true,
          suspendReason:
              'Line 1: tall user card content to expand background height.\n'
              'Line 2: verifying two-dimensional cover decoding sharpness.\n'
              'Line 3: ensuring ultra-wide background image stays crisp.\n'
              'Line 4: additional text to keep card taller than its width.',
          suspendedTill: DateTime.utc(2099, 1, 1),
        );

        final service = _FakeDiscourseService()
          ..onGetUserCard = (_, _) async => tallCardUser;

        final container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            discourseServiceProvider.overrideWithValue(service),
            currentUserProvider.overrideWith(
              () => _FixedCurrentUserNotifier(loggedInViewer),
            ),
          ],
        );
        addTearDown(container.dispose);

        final rootBoundaryKey = GlobalKey();
        late BuildContext hostContext;

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: TranslationProvider(
              child: RepaintBoundary(
                key: rootBoundaryKey,
                child: AppWindow(
                  navigatorKey: navigatorKey,
                  home: FluxScaffold(
                    body: Builder(
                      builder: (context) {
                        hostContext = context;
                        return const SizedBox.expand();
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        showUserCard(
          context: hostContext,
          anchorRect: const Rect.fromLTWH(16, 40, 40, 40),
          username: 'tall_user',
        );
        await tester.pumpAndSettle();

        final bgFinder = find.byKey(const ValueKey('user-card-bg'));
        expect(bgFinder, findsOneWidget);

        // 确认是高卡片，并等待背景 CoverResizeImage 完整解码
        final cardRect = tester.getRect(bgFinder);
        expect(cardRect.height, greaterThan(340));

        final decoratedBox = tester.widget<DecoratedBox>(bgFinder);
        final decoration = decoratedBox.decoration as BoxDecoration;
        final bgProvider = decoration.image!.image;
        expect(bgProvider, isA<CoverResizeImage>());
        final decodedSize = (await tester.runAsync(
          () => _resolveDecodedImageSize(bgProvider),
        ))!;
        await tester.pump();

        // 2000x200 超宽图在高卡片下必须保留完整原图 2000x200，绝不压成 ~356x36
        expect(decodedSize.width, 2000);
        expect(decodedSize.height, 200);

        // 抓取高用户卡屏幕渲染像素，采样卡片顶部右侧无遮挡渐变蒙版区
        final capture = (await tester.runAsync(() async {
          final boundary =
              rootBoundaryKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final img = await boundary.toImage(pixelRatio: 1.0);
          try {
            final bytes = (await img.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!.buffer.asUint8List();
            return (width: img.width, height: img.height, bytes: bytes);
          } finally {
            img.dispose();
          }
        }))!;

        final sampleX = (cardRect.right - 20).round();
        final sampleStartY = (cardRect.top + 8).round();
        final sampleEndY = math.min(
          (cardRect.top + 56).round(),
          cardRect.bottom.round() - 8,
        );
        final cardStats = _measureVerticalStripeContrast(
          capture.bytes,
          capture.width,
          capture.height,
          x: sampleX,
          startY: sampleStartY,
          endY: sampleEndY,
        );
        // 顶部 45%~55% 渐变蒙版叠加后，清晰 1px 红/青横线仍有极强峰谷反差与交替翻转
        expect(cardStats.contrast, greaterThan(100));
        expect(cardStats.signChanges, greaterThanOrEqualTo(4));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 300));
      },
    );

    testWidgets('CoverResizeImage 遇到损坏输入字节正常抛错并确定性释放 ImmutableBuffer', (
      tester,
    ) async {
      ui.ImmutableBuffer? capturedBuffer;
      final inner = _BufferCapturingMemoryImage(
        Uint8List.fromList([0x00, 0x01, 0x02, 0x03, 0x04, 0x05]),
        onBufferCreated: (buffer) => capturedBuffer = buffer,
      );
      final provider = CoverResizeImage(inner, minWidth: 400, minHeight: 200);

      Object? decodeError;
      await tester.runAsync(() async {
        final completer = Completer<void>();
        final stream = provider.resolve(ImageConfiguration.empty);
        late final ImageStreamListener listener;
        listener = ImageStreamListener(
          (ImageInfo info, bool _) {
            info.dispose();
            stream.removeListener(listener);
            if (!completer.isCompleted) completer.complete();
          },
          onError: (Object error, StackTrace? _) {
            decodeError = error;
            stream.removeListener(listener);
            if (!completer.isCompleted) completer.complete();
          },
        );
        stream.addListener(listener);
        await completer.future;
      });

      expect(decodeError, isNotNull);
      expect(capturedBuffer, isNotNull);
      expect(capturedBuffer!.debugDisposed, isTrue);
    });
  });
}

class _BufferCapturingMemoryImage
    extends ImageProvider<_BufferCapturingMemoryImage> {
  const _BufferCapturingMemoryImage(
    this.bytes, {
    required this.onBufferCreated,
  });

  final Uint8List bytes;
  final void Function(ui.ImmutableBuffer buffer) onBufferCreated;

  @override
  Future<_BufferCapturingMemoryImage> obtainKey(
    ImageConfiguration configuration,
  ) => Future.value(this);

  @override
  ImageStreamCompleter loadImage(
    _BufferCapturingMemoryImage key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(decode),
      scale: 1.0,
    );
  }

  Future<ui.Codec> _loadAsync(ImageDecoderCallback decode) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    onBufferCreated(buffer);
    return decode(buffer);
  }
}
