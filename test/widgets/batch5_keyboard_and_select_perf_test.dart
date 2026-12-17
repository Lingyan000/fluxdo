import 'dart:async';

import 'package:flutter_acrylic/flutter_acrylic.dart' show WindowEffect;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/main.dart'
    show AndroidHyperOsInsetsClamp, MainApp, WindowEffectDeduplicator;
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/navigation/nav_action_bus.dart';
import 'package:fluxdo/pages/topic_detail_page/controllers/topic_detail_controller.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_bar_gestures.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_post_list.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/message_bus/message_bus_service_provider.dart';
import 'package:fluxdo/providers/message_bus/models.dart';
import 'package:fluxdo/providers/message_bus/session_channel_providers.dart';
import 'package:fluxdo/providers/message_bus/topic_channel_provider.dart';
import 'package:fluxdo/providers/message_bus/topic_tracking_providers.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/message_bus_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/services/screen_track.dart';
import 'package:fluxdo/utils/fluxdo_render_callbacks.dart';
import 'package:fluxdo/widgets/post/post_boost/boost_danmaku.dart';
import 'package:fluxdo/widgets/post/post_item/post_item.dart';
import 'package:fluxdo/widgets/post/post_item/render_parse_cache.dart';
import 'package:fluxdo/widgets/post/post_item/segmented_long_post.dart';
import 'package:fluxdo/widgets/post/post_item/widgets/post_header.dart';
import 'package:fluxdo/widgets/post/post_signature_block.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show HtmlChunk, HtmlChunkType;
import 'package:material_ui/material_ui.dart';
import 'package:scroll_to_index/scroll_to_index.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:visibility_detector/visibility_detector.dart';

class _NoMessageBusInit extends MessageBusInitNotifier {
  @override
  void build() {}
}

class _FakeMessageBus implements MessageBusService {
  final callbacks = <String, MessageBusCallback>{};

  @override
  void subscribe(
    String channel,
    MessageBusCallback callback, {
    int lastMessageId = -1,
  }) {
    callbacks[channel] = callback;
  }

  @override
  void unsubscribe(String channel, [MessageBusCallback? callback]) {
    if (callback == null || callbacks[channel] == callback) {
      callbacks.remove(channel);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestCurrentUserNotifier extends CurrentUserNotifier {
  _TestCurrentUserNotifier(this._initial);

  final User? _initial;

  @override
  FutureOr<User?> build() => _initial;

  void emit(User? user) {
    state = AsyncValue.data(user);
  }
}

class _NoopTopicChannel extends TopicChannelNotifier {
  _NoopTopicChannel() : super(42);

  @override
  TopicChannelState build() => const TopicChannelState();
}

Post _buildPost(
  int number, {
  int userId = 1,
  String? cooked,
  String? userSignature,
}) => Post.fromJson({
  'id': number,
  'post_number': number,
  'user_id': userId,
  'username': 'tester',
  'avatar_template': '',
  'created_at': '2026-11-01T00:00:00Z',
  'updated_at': '2026-11-01T00:00:00Z',
  'cooked': cooked ?? '<p>Content for floor $number.</p>',
  'user_signature': ?userSignature,
});

TopicDetail _buildTopic(List<Post> posts) =>
    TopicDetail.fromJson({
      'id': 42,
      'title': 'Batch 5 perf test',
      'posts_count': posts.length,
      'post_stream': {
        'posts': [],
        'stream': [for (final post in posts) post.id],
      },
    }).copyWith(
      postStream: PostStream(
        posts: posts,
        stream: [for (final post in posts) post.id],
      ),
    );

Future<int> _countRebuilds(
  Type widgetType,
  Future<void> Function() action,
) async {
  var count = 0;
  final previous = debugOnRebuildDirtyWidget;
  debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
    if (element.widget.runtimeType == widgetType) {
      count++;
    }
    previous?.call(element, builtOnce);
  };
  try {
    await action();
  } finally {
    debugOnRebuildDirtyWidget = previous;
  }
  return count;
}

class _SignatureRenderHost extends ConsumerWidget {
  const _SignatureRenderHost({required this.post});

  final Post post;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!PostSignatureBlock.shouldRender(ref, post)) {
      return const SizedBox.shrink();
    }
    return PostSignatureBlock(post: post);
  }
}

class _InsetsProbe extends StatelessWidget {
  const _InsetsProbe({required this.onMeasured});

  final void Function(double paddingTop, double viewPaddingTop) onMeasured;

  @override
  Widget build(BuildContext context) {
    final viewPaddingTop = MediaQuery.viewPaddingOf(context).top;
    final paddingTop =
        context.getInheritedWidgetOfExactType<MediaQuery>()?.data.padding.top ??
        0.0;
    onMeasured(paddingTop, viewPaddingTop);
    return const SizedBox.shrink();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('P-P1-11: UserStatus 值相等与精准 select', () {
    test('UserStatus 值相等、hashCode 一致性及 family key 复用', () {
      final endsAt = DateTime.utc(2026, 12, 10, 12, 0, 0);
      final a = UserStatus(
        description: '专注编码',
        emoji: 'laptop',
        endsAt: endsAt,
        messageBusLastId: 42,
      );
      final b = UserStatus(
        description: '专注编码',
        emoji: 'laptop',
        endsAt: DateTime.utc(2026, 12, 10, 12, 0, 0),
        messageBusLastId: 42,
      );
      final diffDesc = UserStatus(
        description: '休假中',
        emoji: 'laptop',
        endsAt: endsAt,
        messageBusLastId: 42,
      );
      final diffEmoji = UserStatus(
        description: '专注编码',
        emoji: 'coffee',
        endsAt: endsAt,
        messageBusLastId: 42,
      );
      final diffEndsAt = UserStatus(
        description: '专注编码',
        emoji: 'laptop',
        endsAt: DateTime.utc(2026, 12, 10, 13, 0, 0),
        messageBusLastId: 42,
      );
      final diffLastId = UserStatus(
        description: '专注编码',
        emoji: 'laptop',
        endsAt: endsAt,
        messageBusLastId: 43,
      );

      expect(identical(a, b), isFalse);
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect((userId: 1, initial: a), equals((userId: 1, initial: b)));
      expect(
        (userId: 1, initial: a).hashCode,
        equals((userId: 1, initial: b).hashCode),
      );

      expect(a, isNot(equals(diffDesc)));
      expect(a, isNot(equals(diffEmoji)));
      expect(a, isNot(equals(diffEndsAt)));
      expect(a, isNot(equals(diffLastId)));
    });

    test('userStatusForProvider 在 currentUser 变更非状态字段时不通知下游', () async {
      final initialUser = User(
        id: 1,
        username: 'me',
        trustLevel: 2,
        unreadNotifications: 0,
        allUnreadNotificationsCount: 0,
        gamificationScore: 100,
        status: UserStatus(description: '搬砖中', emoji: 'coffee'),
      );
      final userNotifier = _TestCurrentUserNotifier(initialUser);
      final container = ProviderContainer(
        overrides: [
          currentUserProvider.overrideWith(() => userNotifier),
          messageBusInitProvider.overrideWith(_NoMessageBusInit.new),
          messageBusServiceProvider.overrideWithValue(_FakeMessageBus()),
        ],
      );
      addTearDown(container.dispose);

      final otherInitial = UserStatus(description: '他人状态', emoji: 'star');
      final ownProvider = userStatusForProvider((userId: 1, initial: null));
      final otherProvider = userStatusForProvider((
        userId: 2,
        initial: otherInitial,
      ));

      var ownNotifyCount = 0;
      var otherNotifyCount = 0;
      final ownSub = container.listen(
        ownProvider,
        (_, _) => ownNotifyCount++,
        fireImmediately: false,
      );
      final otherSub = container.listen(
        otherProvider,
        (_, _) => otherNotifyCount++,
        fireImmediately: false,
      );
      addTearDown(ownSub.close);
      addTearDown(otherSub.close);

      expect(
        ownSub.read(),
        equals(UserStatus(description: '搬砖中', emoji: 'coffee')),
      );
      expect(otherSub.read(), equals(otherInitial));

      // 变更未读数与积分，并构造新的值相等 UserStatus 实例：经 pump 后下游仍不得重建。
      userNotifier.emit(
        User(
          id: 1,
          username: 'me',
          trustLevel: 2,
          unreadNotifications: 7,
          allUnreadNotificationsCount: 12,
          gamificationScore: 250,
          status: UserStatus(description: '搬砖中', emoji: 'coffee'),
        ),
      );
      await container.pump();
      expect(ownNotifyCount, 0);
      expect(otherNotifyCount, 0);

      // 真实变更当前用户状态：仅当前用户的 provider 通知，他人帖子不受影响。
      userNotifier.emit(
        initialUser.copyWith(
          status: UserStatus(description: '休息中', emoji: 'tea'),
        ),
      );
      await container.pump();
      expect(ownNotifyCount, 1);
      expect(ownSub.read()?.description, '休息中');
      expect(otherNotifyCount, 0);

      // 显式清空当前用户状态：准确输出 null。
      userNotifier.emit(initialUser.copyWith(clearStatus: true));
      await container.pump();
      expect(ownNotifyCount, 2);
      expect(ownSub.read(), isNull);
      expect(otherNotifyCount, 0);
    });

    testWidgets('PostAvatar 在 currentUser 变更非头像与非 flair 字段时不重建', (
      tester,
    ) async {
      final initialUser = User(
        id: 1,
        username: 'me',
        trustLevel: 2,
        avatarTemplate: '',
        unreadNotifications: 0,
        flairName: 'badge-a',
      );
      final userNotifier = _TestCurrentUserNotifier(initialUser);
      final theme = ThemeData();
      final post = _buildPost(1, userId: 1);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [currentUserProvider.overrideWith(() => userNotifier)],
          child: MaterialApp(
            navigatorKey: navigatorKey,
            home: Scaffold(
              body: PostAvatar(post: post, theme: theme),
            ),
          ),
        ),
      );
      await tester.pump();

      final rebuildsOnUnrelated = await _countRebuilds(PostAvatar, () async {
        userNotifier.emit(
          User(
            id: 1,
            username: 'me',
            trustLevel: 2,
            avatarTemplate: '',
            unreadNotifications: 9,
            gamificationScore: 999,
            flairName: 'badge-a',
            status: UserStatus(description: '忙', emoji: 'fire'),
          ),
        );
        await tester.pump();
      });
      expect(rebuildsOnUnrelated, 0);

      final rebuildsOnFlairChange = await _countRebuilds(PostAvatar, () async {
        userNotifier.emit(
          User(
            id: 1,
            username: 'me',
            trustLevel: 2,
            avatarTemplate: '',
            unreadNotifications: 9,
            flairName: 'badge-b',
          ),
        );
        await tester.pump();
      });
      expect(rebuildsOnFlairChange, 1);
    });
  });

  group('P-P1-6: WindowEffectDeduplicator 与 AndroidHyperOsInsetsClamp', () {
    test('WindowEffectDeduplicator 相同参数连续调用仅触发 1 次，变化时正常触发', () async {
      final effectCalls = <({WindowEffect effect, Color color, bool dark})>[];
      final macBrightnessCalls = <bool>[];
      final dedup = WindowEffectDeduplicator(
        applyEffect: ({
          required WindowEffect effect,
          required Color color,
          required bool dark,
        }) async {
          effectCalls.add((effect: effect, color: color, dark: dark));
        },
        applyMacOSBrightness: ({required bool dark}) async {
          macBrightnessCalls.add(dark);
        },
      );

      for (var i = 0; i < 5; i++) {
        await dedup.setEffect(effect: WindowEffect.mica, dark: true);
      }
      expect(effectCalls, hasLength(1));

      // dark 变化触发新调用，随后重复参数继续去重。
      await dedup.setEffect(effect: WindowEffect.mica, dark: false);
      await dedup.setEffect(effect: WindowEffect.mica, dark: false);
      expect(effectCalls, hasLength(2));

      // effect 变化触发新调用。
      await dedup.setEffect(effect: WindowEffect.disabled, dark: false);
      expect(effectCalls, hasLength(3));

      // color 变化触发新调用。
      await dedup.setEffect(
        effect: WindowEffect.disabled,
        color: const Color(0xCC000000),
        dark: false,
      );
      expect(effectCalls, hasLength(4));

      // macOS 明暗覆写同样按参数去重。
      await dedup.overrideMacOSBrightness(dark: true);
      await dedup.overrideMacOSBrightness(dark: true);
      await dedup.overrideMacOSBrightness(dark: false);
      await dedup.overrideMacOSBrightness(dark: false);
      expect(macBrightnessCalls, [true, false]);

      // reset 后允许重新下发相同参数。
      dedup.reset();
      await dedup.setEffect(
        effect: WindowEffect.disabled,
        color: const Color(0xCC000000),
        dark: false,
      );
      expect(effectCalls, hasLength(5));
    });

    test('WindowEffectDeduplicator 同参失败后允许重试，并发乱序旧请求不覆盖新状态', () async {
      // 1) 首次同参失败后清在途状态，后续同参可成功重试并恢复去重。
      var effectAttempts = 0;
      var failNextEffect = true;
      var macAttempts = 0;
      var failNextMac = true;
      final retryDedup = WindowEffectDeduplicator(
        applyEffect: ({
          required WindowEffect effect,
          required Color color,
          required bool dark,
        }) async {
          effectAttempts++;
          if (failNextEffect) {
            failNextEffect = false;
            throw StateError('native setEffect failed');
          }
        },
        applyMacOSBrightness: ({required bool dark}) async {
          macAttempts++;
          if (failNextMac) {
            failNextMac = false;
            throw StateError('native brightness failed');
          }
        },
      );

      await expectLater(
        retryDedup.setEffect(effect: WindowEffect.mica, dark: true),
        throwsStateError,
      );
      expect(effectAttempts, 1);

      // 重试同参必须再次触发，且成功后继续去重。
      await retryDedup.setEffect(effect: WindowEffect.mica, dark: true);
      expect(effectAttempts, 2);
      expect(
        retryDedup.setEffect(effect: WindowEffect.mica, dark: true),
        isNull,
      );
      expect(effectAttempts, 2);

      await expectLater(
        retryDedup.overrideMacOSBrightness(dark: true),
        throwsStateError,
      );
      expect(macAttempts, 1);
      await retryDedup.overrideMacOSBrightness(dark: true);
      expect(macAttempts, 2);
      expect(retryDedup.overrideMacOSBrightness(dark: true), isNull);
      expect(macAttempts, 2);

      // 2) 并发切换参数，旧请求晚于新请求完成/失败均不污染新状态。
      final completers = <Completer<void>>[];
      final calls = <({WindowEffect effect, Color color, bool dark})>[];
      final raceDedup = WindowEffectDeduplicator(
        applyEffect: ({
          required WindowEffect effect,
          required Color color,
          required bool dark,
        }) {
          calls.add((effect: effect, color: color, dark: dark));
          final c = Completer<void>();
          completers.add(c);
          return c.future;
        },
      );

      final first = raceDedup.setEffect(effect: WindowEffect.mica, dark: true);
      expect(first, isNotNull);
      // 正在途的相同参数去重短路。
      expect(
        raceDedup.setEffect(effect: WindowEffect.mica, dark: true),
        isNull,
      );
      expect(calls, hasLength(1));

      final second = raceDedup.setEffect(
        effect: WindowEffect.disabled,
        dark: false,
      );
      expect(second, isNotNull);
      expect(calls, hasLength(2));

      // 新请求先完成，旧请求晚到完成：旧请求不得覆盖新状态。
      completers[1].complete();
      await second;
      completers[0].complete();
      await first;

      expect(
        raceDedup.setEffect(effect: WindowEffect.disabled, dark: false),
        isNull,
      );
      expect(calls, hasLength(2));

      // 切回旧参数必须真正下发；再并发发第 4 次，让第 3 次晚到失败也不破坏第 4 次。
      final third = raceDedup.setEffect(effect: WindowEffect.mica, dark: true);
      expect(third, isNotNull);
      final fourth = raceDedup.setEffect(
        effect: WindowEffect.sidebar,
        dark: false,
      );
      expect(fourth, isNotNull);
      completers[3].complete();
      await fourth;
      completers[2].completeError(StateError('stale fail'));
      await expectLater(third, throwsStateError);

      expect(
        raceDedup.setEffect(effect: WindowEffect.sidebar, dark: false),
        isNull,
      );
      expect(calls, hasLength(4));
    });

    test(
      'WindowEffectDeduplicator A成功→发B→B在途发A→B成功→最后A失败→重试A 不会被旧快照吞掉（含 macOS 明暗对称）',
      () async {
        // 1) setEffect 时序验证
        final effectCompleters = <Completer<void>>[];
        final effectCalls =
            <({WindowEffect effect, Color color, bool dark})>[];
        final macCompleters = <Completer<void>>[];
        final macCalls = <bool>[];
        final dedup = WindowEffectDeduplicator(
          applyEffect: ({
            required WindowEffect effect,
            required Color color,
            required bool dark,
          }) {
            effectCalls.add((effect: effect, color: color, dark: dark));
            final c = Completer<void>();
            effectCompleters.add(c);
            return c.future;
          },
          applyMacOSBrightness: ({required bool dark}) {
            macCalls.add(dark);
            final c = Completer<void>();
            macCompleters.add(c);
            return c.future;
          },
        );

        // A 成功
        final reqA1 = dedup.setEffect(effect: WindowEffect.mica, dark: true);
        expect(reqA1, isNotNull);
        effectCompleters[0].complete();
        await reqA1;
        expect(effectCalls, hasLength(1));

        // 发 B，B 尚在途时回切发 A
        final reqB = dedup.setEffect(effect: WindowEffect.disabled, dark: false);
        expect(reqB, isNotNull);
        final reqA2 = dedup.setEffect(effect: WindowEffect.mica, dark: true);
        expect(reqA2, isNotNull);
        expect(effectCalls, hasLength(3));

        // B 成功（原生窗口已切到 B），随后最后发出的 A 失败
        effectCompleters[1].complete();
        await reqB;
        effectCompleters[2].completeError(StateError('reapply A failed'));
        await expectLater(reqA2, throwsStateError);

        // 此时重试 A 绝不能被旧快照吞掉，必须重新触发并在成功后恢复去重
        final retryA = dedup.setEffect(effect: WindowEffect.mica, dark: true);
        expect(retryA, isNotNull);
        expect(effectCalls, hasLength(4));
        effectCompleters[3].complete();
        await retryA;
        expect(dedup.setEffect(effect: WindowEffect.mica, dark: true), isNull);
        expect(effectCalls, hasLength(4));

        // 2) overrideMacOSBrightness 完全对称验证：true 成功 → 发 false → false 在途发 true → false 成功 → true 失败 → 重试 true
        final macTrue1 = dedup.overrideMacOSBrightness(dark: true);
        expect(macTrue1, isNotNull);
        macCompleters[0].complete();
        await macTrue1;
        expect(macCalls, [true]);

        final macFalse = dedup.overrideMacOSBrightness(dark: false);
        expect(macFalse, isNotNull);
        final macTrue2 = dedup.overrideMacOSBrightness(dark: true);
        expect(macTrue2, isNotNull);
        expect(macCalls, [true, false, true]);

        macCompleters[1].complete();
        await macFalse;
        macCompleters[2].completeError(StateError('reapply dark failed'));
        await expectLater(macTrue2, throwsStateError);

        final retryMacTrue = dedup.overrideMacOSBrightness(dark: true);
        expect(retryMacTrue, isNotNull);
        expect(macCalls, [true, false, true, true]);
        macCompleters[3].complete();
        await retryMacTrue;
        expect(dedup.overrideMacOSBrightness(dark: true), isNull);
        expect(macCalls, [true, false, true, true]);
      },
    );

    testWidgets('两个独立 MainApp 实例各自首次设置窗口效果互不串扰且复用 navigatorObservers', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      LocaleSettings.setLocale(AppLocale.zh);

      final calls1 = <({WindowEffect effect, Color color, bool dark})>[];
      final calls2 = <({WindowEffect effect, Color color, bool dark})>[];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
          child: MainApp(
            key: const ValueKey('main-app-window-1'),
            windowHome: const SizedBox.shrink(),
            debugEnableDesktopWindowEffect: true,
            debugWindowEffectApplier: ({
              required WindowEffect effect,
              required Color color,
              required bool dark,
            }) async {
              calls1.add((effect: effect, color: color, dark: dark));
            },
          ),
        ),
      );
      await tester.pump();
      expect(calls1, hasLength(1));

      final observersBefore = tester
          .widget<MaterialApp>(find.byType(MaterialApp))
          .navigatorObservers;
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MainApp)),
      );
      await container
          .read(preferencesProvider.notifier)
          .setFullscreenSwipeBack(true);
      await tester.pump();
      final observersAfter = tester
          .widget<MaterialApp>(find.byType(MaterialApp))
          .navigatorObservers;
      expect(identical(observersAfter, observersBefore), isTrue);
      expect(calls1, hasLength(1));

      // 先卸载第 1 个 MainApp 释放全局 navigatorKey，再挂载第 2 个独立 MainApp 实例：
      // 拥有独立去重器状态，首次设置不被前实例缓存吞掉。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
          child: MainApp(
            key: const ValueKey('main-app-window-2'),
            windowHome: const SizedBox.shrink(),
            debugEnableDesktopWindowEffect: true,
            debugWindowEffectApplier: ({
              required WindowEffect effect,
              required Color color,
              required bool dark,
            }) async {
              calls2.add((effect: effect, color: color, dark: dark));
            },
          ),
        ),
      );
      await tester.pump();
      expect(calls2, hasLength(1));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('AndroidHyperOsInsetsClamp 单独 padding.top 越阈即钳位且键盘动画下游零重建', (
      tester,
    ) async {
      final mediaNotifier = ValueNotifier(
        const MediaQueryData(
          size: Size(400, 800),
          padding: EdgeInsets.only(top: 32, bottom: 34),
          viewPadding: EdgeInsets.only(top: 32, bottom: 34),
          viewInsets: EdgeInsets.zero,
        ),
      );
      addTearDown(mediaNotifier.dispose);

      double? measuredPaddingTop;
      double? measuredViewPaddingTop;

      await tester.pumpWidget(
        ValueListenableBuilder<MediaQueryData>(
          valueListenable: mediaNotifier,
          builder: (context, data, child) =>
              MediaQuery(data: data, child: child!),
          child: AndroidHyperOsInsetsClamp(
            child: _InsetsProbe(
              onMeasured: (padTop, viewPadTop) {
                measuredPaddingTop = padTop;
                measuredViewPaddingTop = viewPadTop;
              },
            ),
          ),
        ),
      );

      expect(measuredPaddingTop, 32);
      expect(measuredViewPaddingTop, 32);

      // 1) 仅变化 viewInsets.bottom：钳位节点与下游内容子树均零重建。
      final viewInsetsOnlyRebuilds = await _countRebuilds(
        AndroidHyperOsInsetsClamp,
        () async {
          for (final inset in [80.0, 160.0, 280.0, 0.0]) {
            mediaNotifier.value = mediaNotifier.value.copyWith(
              viewInsets: EdgeInsets.only(bottom: inset),
            );
            await tester.pump();
          }
        },
      );
      expect(viewInsetsOnlyRebuilds, 0);

      // 2) 模拟真实软键盘弹出/收起（viewInsets.bottom 与 padding.bottom 同步变化）：
      //    钳位节点直接透传 child，不产生新 MediaQuery，下游内容子树零重建。
      final probeRebuildsOnKeyboard = await _countRebuilds(
        _InsetsProbe,
        () async {
          for (final inset in [20.0, 80.0, 280.0, 16.0, 0.0]) {
            final bottomPad = (34.0 - inset).clamp(0.0, 34.0);
            mediaNotifier.value = mediaNotifier.value.copyWith(
              viewInsets: EdgeInsets.only(bottom: inset),
              padding: EdgeInsets.only(top: 32, bottom: bottomPad),
            );
            await tester.pump();
          }
        },
      );
      expect(probeRebuildsOnKeyboard, 0);

      // 3) 固定高度与 viewPadding，仅让 MediaQuery.padding.top 跨过 30% 阈值：
      //    立即触发钳位，padding.top 钳回 20.0 而 viewPadding.top 保持 32。
      mediaNotifier.value = mediaNotifier.value.copyWith(
        padding: const EdgeInsets.only(top: 420, bottom: 34),
      );
      await tester.pump();
      expect(measuredPaddingTop, 20.0);
      expect(measuredViewPaddingTop, 32);

      // 仅恢复 padding.top 回正常值：立即解除钳位。
      mediaNotifier.value = mediaNotifier.value.copyWith(
        padding: const EdgeInsets.only(top: 32, bottom: 34),
      );
      await tester.pump();
      expect(measuredPaddingTop, 32);
      expect(measuredViewPaddingTop, 32);

      // 4) 模拟 HyperOS 小窗异常 top padding + viewPadding（超过窗口高度 30%）：均钳回 20.0。
      mediaNotifier.value = const MediaQueryData(
        size: Size(400, 600),
        padding: EdgeInsets.only(top: 420),
        viewPadding: EdgeInsets.only(top: 420),
        viewInsets: EdgeInsets.zero,
      );
      await tester.pump();
      expect(measuredPaddingTop, 20.0);
      expect(measuredViewPaddingTop, 20.0);

      // 恢复正常尺寸与状态栏高度：自动解除钳位。
      mediaNotifier.value = const MediaQueryData(
        size: Size(400, 800),
        padding: EdgeInsets.only(top: 32),
        viewPadding: EdgeInsets.only(top: 32),
        viewInsets: EdgeInsets.zero,
      );
      await tester.pump();
      expect(measuredPaddingTop, 32);
      expect(measuredViewPaddingTop, 32);
    });
  });

  group('P-P1-5: 软键盘 viewInsets 与偏好精准订阅隔离', () {
    testWidgets('PostSignatureBlock 在 viewInsets 与无关偏好变化时不重建', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      LocaleSettings.setLocale(AppLocale.zh);
      PreloadedDataService().debugSeed(
        siteSettings: const {
          'signatures_enabled': true,
          'signatures_advanced_mode': true,
        },
        loaded: true,
      );
      addTearDown(() => PreloadedDataService().debugSeed(loaded: false));

      final mediaNotifier = ValueNotifier(
        const MediaQueryData(
          size: Size(400, 800),
          padding: EdgeInsets.only(top: 32, bottom: 34),
          viewPadding: EdgeInsets.only(top: 32, bottom: 34),
          viewInsets: EdgeInsets.zero,
        ),
      );
      addTearDown(mediaNotifier.dispose);

      final post = _buildPost(
        1,
        userSignature: '<p>Hello signature</p>',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
          child: TranslationProvider(
            child: MaterialApp(
              navigatorKey: navigatorKey,
              locale: const Locale('zh'),
              supportedLocales: AppLocaleUtils.supportedLocales,
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: Scaffold(
                resizeToAvoidBottomInset: false,
                body: ValueListenableBuilder<MediaQueryData>(
                  valueListenable: mediaNotifier,
                  builder: (context, data, child) =>
                      MediaQuery(data: data, child: child!),
                  child: _SignatureRenderHost(post: post),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(_SignatureRenderHost)),
      );
      await container.read(preferencesProvider.notifier).setShowSignatures(true);
      await tester.pump();
      expect(find.byType(PostSignatureBlock), findsOneWidget);

      // 1) 软键盘 viewInsets 变化：PostSignatureBlock 与宿主均 0 重建。
      final viewInsetsRebuilds = await _countRebuilds(
        PostSignatureBlock,
        () async {
          for (final inset in [120.0, 260.0, 0.0]) {
            mediaNotifier.value = mediaNotifier.value.copyWith(
              viewInsets: EdgeInsets.only(bottom: inset),
            );
            await tester.pump();
          }
        },
      );
      expect(viewInsetsRebuilds, 0);

      // 2) 修改不相关偏好字段：PostSignatureBlock 与调用 shouldRender 的宿主均 0 重建。
      final prefsNotifier = container.read(preferencesProvider.notifier);
      final initialPangu = container.read(preferencesProvider).autoPanguSpacing;
      final initialHideBar = container.read(preferencesProvider).hideBarOnScroll;
      var signatureRebuilds = 0;
      var hostRebuilds = 0;
      final previousHook = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
        if (element.widget.runtimeType == PostSignatureBlock) {
          signatureRebuilds++;
        } else if (element.widget.runtimeType == _SignatureRenderHost) {
          hostRebuilds++;
        }
        previousHook?.call(element, builtOnce);
      };
      try {
        await prefsNotifier.setAutoPanguSpacing(!initialPangu);
        await prefsNotifier.setHideBarOnScroll(!initialHideBar);
        await prefsNotifier.setContentFontScale(1.2);
        await tester.pump();
      } finally {
        debugOnRebuildDirtyWidget = previousHook;
      }
      expect(signatureRebuilds, 0);
      expect(hostRebuilds, 0);

      // 3) 修改相关字段 adaptiveSignatureFrameRate：仅 PostSignatureBlock 重建。
      final frameRateRebuilds = await _countRebuilds(
        PostSignatureBlock,
        () async {
          await prefsNotifier.setAdaptiveSignatureFrameRate(false);
          await tester.pump();
        },
      );
      expect(frameRateRebuilds, 1);

      // 4) 关闭 showSignatures：宿主重建并隐藏签名块。
      await prefsNotifier.setShowSignatures(false);
      await tester.pump();
      expect(find.byType(PostSignatureBlock), findsNothing);
    });

    testWidgets('TopicPostList 在软键盘 viewInsets 变化时不触发整表重建', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      LocaleSettings.setLocale(AppLocale.zh);

      final posts = [_buildPost(1), _buildPost(2)];
      final detail = _buildTopic(posts);
      final loading = ValueNotifier(false);
      final failed = ValueNotifier(false);
      final controller = TopicDetailController(
        scrollController: AutoScrollController(),
        screenTrack: ScreenTrack(DiscourseService()),
        trackEnabled: false,
      );
      final mediaNotifier = ValueNotifier(
        const MediaQueryData(
          size: Size(400, 800),
          padding: EdgeInsets.only(top: 32, bottom: 34),
          viewPadding: EdgeInsets.only(top: 32, bottom: 34),
          viewInsets: EdgeInsets.zero,
        ),
      );
      addTearDown(() {
        controller.dispose();
        loading.dispose();
        failed.dispose();
        mediaNotifier.dispose();
      });

      final headerKey = GlobalKey();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            currentUserProvider.overrideWith(
              () => _TestCurrentUserNotifier(null),
            ),
            categoryMapProvider.overrideWith(
              (ref) => const AsyncValue.data(<int, Category>{}),
            ),
            topicChannelProvider(42).overrideWith(_NoopTopicChannel.new),
            messageBusInitProvider.overrideWith(_NoMessageBusInit.new),
            messageBusServiceProvider.overrideWithValue(_FakeMessageBus()),
          ],
          child: TranslationProvider(
            child: MaterialApp(
              navigatorKey: navigatorKey,
              locale: const Locale('zh'),
              supportedLocales: AppLocaleUtils.supportedLocales,
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: Scaffold(
                resizeToAvoidBottomInset: false,
                body: ValueListenableBuilder<MediaQueryData>(
                  valueListenable: mediaNotifier,
                  builder: (context, data, child) =>
                      MediaQuery(data: data, child: child!),
                  child: TopicPostList(
                    detail: detail,
                    scrollController: controller.scrollController,
                    listController: controller.postListController,
                    positionRevision: controller.positionRevision,
                    headerKey: headerKey,
                    selectedPostNumber: null,
                    highlightPostNumber: null,
                    isLoggedIn: false,
                    hasMoreBefore: false,
                    hasMoreAfter: false,
                    loadingPreviousListenable: loading,
                    loadingMoreListenable: loading,
                    loadMoreFailedListenable: failed,
                    loadPreviousFailedListenable: failed,
                    initialPostIndex: 0,
                    dividerPostIndex: null,
                    onFirstVisiblePostChanged: (_) {},
                    onJumpToPost: (_) {},
                    onReply: (_, {initialContent, forceFullEditor = false}) {},
                    onEdit: (_) {},
                    onRefreshPost: (_) {},
                    onVoteChanged: (_, _) {},
                    onScrollNotification: (_) => false,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      // 等待首帧 postFrameCallback 执行 _updateFirstVisiblePost。
      await tester.pumpAndSettle();

      final listRebuilds = await _countRebuilds(TopicPostList, () async {
        for (final inset in [80.0, 180.0, 320.0, 0.0]) {
          final bottomPad = (34.0 - inset).clamp(0.0, 34.0);
          mediaNotifier.value = mediaNotifier.value.copyWith(
            viewInsets: EdgeInsets.only(bottom: inset),
            padding: EdgeInsets.only(top: 32, bottom: bottomPad),
          );
          await tester.pump();
        }
      });
      expect(listRebuilds, 0);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 20));
    });

    testWidgets('TopicBarGestures 在 viewInsets 与无关偏好变化时不重建', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      LocaleSettings.setLocale(AppLocale.zh);

      final streamIndex = ValueNotifier(1);
      final scrubIndex = ValueNotifier<int?>(null);
      final mediaNotifier = ValueNotifier(
        const MediaQueryData(
          size: Size(400, 800),
          padding: EdgeInsets.only(top: 32, bottom: 34),
          viewPadding: EdgeInsets.only(top: 32, bottom: 34),
          viewInsets: EdgeInsets.zero,
        ),
      );
      addTearDown(() {
        streamIndex.dispose();
        scrubIndex.dispose();
        mediaNotifier.dispose();
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
          child: TranslationProvider(
            child: MaterialApp(
              navigatorKey: navigatorKey,
              locale: const Locale('zh'),
              supportedLocales: AppLocaleUtils.supportedLocales,
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: Scaffold(
                resizeToAvoidBottomInset: false,
                body: ValueListenableBuilder<MediaQueryData>(
                  valueListenable: mediaNotifier,
                  builder: (context, data, child) =>
                      MediaQuery(data: data, child: child!),
                  child: TopicBarGestures(
                    streamIndexListenable: streamIndex,
                    totalCount: 20,
                    scrubIndexNotifier: scrubIndex,
                    onAction: (_) {},
                    onScrubCommit: (_) {},
                    child: const SizedBox(height: 56),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final viewInsetsRebuilds = await _countRebuilds(
        TopicBarGestures,
        () async {
          for (final inset in [100.0, 260.0, 0.0]) {
            final bottomPad = (34.0 - inset).clamp(0.0, 34.0);
            mediaNotifier.value = mediaNotifier.value.copyWith(
              viewInsets: EdgeInsets.only(bottom: inset),
              padding: EdgeInsets.only(top: 32, bottom: bottomPad),
            );
            await tester.pump();
          }
        },
      );
      expect(viewInsetsRebuilds, 0);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(TopicBarGestures)),
      );
      final prefsNotifier = container.read(preferencesProvider.notifier);
      final initialPangu = container.read(preferencesProvider).autoPanguSpacing;

      final unrelatedPrefRebuilds = await _countRebuilds(
        TopicBarGestures,
        () async {
          await prefsNotifier.setAutoPanguSpacing(!initialPangu);
          await prefsNotifier.setProgressGestureSwipeUp(
            ProgressGestureAction.refresh,
          );
          await prefsNotifier.setContentFontScale(1.25);
          await tester.pump();
        },
      );
      expect(unrelatedPrefRebuilds, 0);

      final toggleRebuilds = await _countRebuilds(TopicBarGestures, () async {
        await prefsNotifier.setProgressGesturesEnabled(false);
        await tester.pump();
      });
      expect(toggleRebuilds, 1);
    });

    test('AppPreferences.copyWith 修改无关偏好时稳定复用归一化集合引用', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      final notifier = container.read(preferencesProvider.notifier);
      await notifier.setBlockedUsernames(['Alice']);
      await notifier.setTopicFilterKeywords(['Spam']);

      final before = container.read(preferencesProvider);
      final prevBlocked = before.normalizedBlockedUsernames;
      final prevKeywords = before.normalizedFilterKeywords;

      await notifier.setAutoPanguSpacing(!before.autoPanguSpacing);
      await notifier.setHideBarOnScroll(!before.hideBarOnScroll);
      await notifier.setDialogBlur(!before.dialogBlur);

      final afterUnrelated = container.read(preferencesProvider);
      expect(
        identical(afterUnrelated.normalizedBlockedUsernames, prevBlocked),
        isTrue,
      );
      expect(
        identical(afterUnrelated.normalizedFilterKeywords, prevKeywords),
        isTrue,
      );

      // 归一化语义等价的新列表同样复用旧引用。
      final equivalent = afterUnrelated.copyWith(
        blockedUsernames: const [' alice '],
        topicFilterKeywords: const [' spam '],
      );
      expect(
        identical(equivalent.normalizedBlockedUsernames, prevBlocked),
        isTrue,
      );
      expect(
        identical(equivalent.normalizedFilterKeywords, prevKeywords),
        isTrue,
      );

      // 真实变更名单：产生新集合并包含新用户。
      await notifier.setBlockedUsernames(['Alice', 'Bob']);
      final afterBlockedChange = container.read(preferencesProvider);
      expect(
        identical(afterBlockedChange.normalizedBlockedUsernames, prevBlocked),
        isFalse,
      );
      expect(
        afterBlockedChange.normalizedBlockedUsernames,
        containsAll(['alice', 'bob']),
      );
    });

    testWidgets(
      '真实 PostItem 与长帖段在无关偏好变动时零重建，修改 blockedUsernames 时及时重建生效',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        LocaleSettings.setLocale(AppLocale.zh);
        final previousVisibilityInterval =
            VisibilityDetectorController.instance.updateInterval;
        VisibilityDetectorController.instance.updateInterval = Duration.zero;
        addTearDown(() {
          VisibilityDetectorController.instance.updateInterval =
              previousVisibilityInterval;
        });

        final post = _buildPost(10, cooked: '<p>Real post body.</p>').copyWith(
          boosts: const [
            Boost(
              id: 901,
              cooked: '<p>awesome!</p>',
              user: BoostUser(
                id: 99,
                username: 'booster',
                avatarTemplate: '',
              ),
            ),
          ],
        );
        final parsed = RenderParseCache.shortPost(post);
        final callbacks = FluxdoRenderCallbacks.forPost(
          post: post,
          topicId: 42,
          preprocessedCooked: parsed.preprocessed,
          parsedNodes: parsed.nodes,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              currentUserProvider.overrideWith(
                () => _TestCurrentUserNotifier(null),
              ),
              categoryMapProvider.overrideWith(
                (ref) => const AsyncValue.data(<int, Category>{}),
              ),
              messageBusInitProvider.overrideWith(_NoMessageBusInit.new),
              messageBusServiceProvider.overrideWithValue(_FakeMessageBus()),
            ],
            child: TranslationProvider(
              child: MaterialApp(
                navigatorKey: navigatorKey,
                locale: const Locale('zh'),
                supportedLocales: AppLocaleUtils.supportedLocales,
                localizationsDelegates: GlobalMaterialLocalizations.delegates,
                home: Scaffold(
                  body: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        PostItem(post: post, topicId: 42),
                        LongPostHeaderSegment(
                          post: post,
                          topicId: 42,
                          selected: false,
                          highlight: false,
                          isTopicOwner: false,
                          dateSeparatorLabel: null,
                          showDivider: false,
                          onJumpToPost: null,
                        ),
                        NewEngineChunkSegment(
                          post: post,
                          topicId: 42,
                          selected: false,
                          highlight: false,
                          chunk: const HtmlChunk(
                            html: '<p>Real post body.</p>',
                            type: HtmlChunkType.paragraph,
                            index: 0,
                          ),
                          chunkIndex: 0,
                          chunkCount: 2,
                          imageIndexOffset: 0,
                          parsedNodes: parsed.nodes,
                          footnotesHtml: null,
                          callbacks: callbacks,
                          onQuoteSelection: null,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final container = ProviderScope.containerOf(
          tester.element(find.byType(PostItem)),
        );
        final prefsNotifier = container.read(preferencesProvider.notifier);
        await prefsNotifier.setBoostDanmaku(true);
        await tester.pump();

        expect(find.byType(BoostDanmaku), findsNWidgets(2));
        expect(find.byType(DanmakuIcon), findsNWidgets(2));

        // 修改多项无关偏好：PostItem 与两个长帖段组件均严格 0 重建。
        var postItemRebuilds = 0;
        var longHeaderRebuilds = 0;
        var longChunkRebuilds = 0;
        final previousHook = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
          final type = element.widget.runtimeType;
          if (type == PostItem) {
            postItemRebuilds++;
          } else if (type == LongPostHeaderSegment) {
            longHeaderRebuilds++;
          } else if (type == NewEngineChunkSegment) {
            longChunkRebuilds++;
          }
          previousHook?.call(element, builtOnce);
        };
        try {
          final current = container.read(preferencesProvider);
          await prefsNotifier.setAutoPanguSpacing(!current.autoPanguSpacing);
          await prefsNotifier.setHideBarOnScroll(!current.hideBarOnScroll);
          await prefsNotifier.setDialogBlur(!current.dialogBlur);
          await prefsNotifier.setShowFilterHint(!current.showFilterHint);
          await prefsNotifier.setExpandRelatedLinks(
            !current.expandRelatedLinks,
          );
          await tester.pump();
        } finally {
          debugOnRebuildDirtyWidget = previousHook;
        }
        expect(postItemRebuilds, 0);
        expect(longHeaderRebuilds, 0);
        expect(longChunkRebuilds, 0);

        // 修改 blockedUsernames 屏蔽 boost 作者：三者立即重建并按新屏蔽状态隐藏弹幕与开关。
        postItemRebuilds = 0;
        longHeaderRebuilds = 0;
        longChunkRebuilds = 0;
        final previousBlockHook = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
          final type = element.widget.runtimeType;
          if (type == PostItem) {
            postItemRebuilds++;
          } else if (type == LongPostHeaderSegment) {
            longHeaderRebuilds++;
          } else if (type == NewEngineChunkSegment) {
            longChunkRebuilds++;
          }
          previousBlockHook?.call(element, builtOnce);
        };
        try {
          await prefsNotifier.setBlockedUsernames(['booster']);
          await tester.pump();
        } finally {
          debugOnRebuildDirtyWidget = previousBlockHook;
        }
        expect(postItemRebuilds, 1);
        expect(longHeaderRebuilds, 1);
        expect(longChunkRebuilds, 1);
        expect(find.byType(BoostDanmaku), findsNothing);
        expect(find.byType(DanmakuIcon), findsNothing);

        // 解除屏蔽：弹幕与开关立即恢复。
        await prefsNotifier.setBlockedUsernames([]);
        await tester.pump();
        expect(find.byType(BoostDanmaku), findsNWidgets(2));
        expect(find.byType(DanmakuIcon), findsNWidgets(2));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });

  group('P-P1-4: navActionForProvider 按 targetId 隔离动作分发', () {
    test('单次导航动作只通知目标 Tab，不唤醒其他 Tab', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      var homeEvents = 0;
      var profileEvents = 0;
      final homeSub = container.listen(
        navActionForProvider(NavEntryIds.home),
        (_, _) => homeEvents++,
        fireImmediately: false,
      );
      final profileSub = container.listen(
        navActionForProvider(NavEntryIds.profile),
        (_, _) => profileEvents++,
        fireImmediately: false,
      );
      addTearDown(homeSub.close);
      addTearDown(profileSub.close);

      container.read(navActionBusProvider.notifier).state =
          const NavActionEvent(
            targetId: NavEntryIds.home,
            action: NavAction.scrollToTop,
            nonce: 1,
          );
      expect(homeEvents, 1);
      expect(homeSub.read()?.nonce, 1);
      expect(profileEvents, 0);
      expect(profileSub.read(), isNull);

      container.read(navActionBusProvider.notifier).state =
          const NavActionEvent(
            targetId: NavEntryIds.profile,
            action: NavAction.refresh,
            nonce: 2,
          );
      expect(homeEvents, 1);
      expect(profileEvents, 1);
      expect(profileSub.read()?.nonce, 2);

      container.read(navActionBusProvider.notifier).state =
          const NavActionEvent(
            targetId: NavEntryIds.home,
            action: NavAction.refresh,
            nonce: 3,
          );
      expect(homeEvents, 2);
      expect(homeSub.read()?.nonce, 3);
      expect(profileEvents, 1);
    });
  });
}
