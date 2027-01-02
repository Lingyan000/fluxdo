import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import '../helpers/flux_button_finder.dart';
import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import '../support/flux_ui_finders.dart';
import 'package:extended_nested_scroll_view/extended_nested_scroll_view.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:fluxdo/services/discourse_cache_manager.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:fluxdo/theme/theme_registry.dart';
import 'package:fluxdo/theme/theme_resolver.dart';
import 'package:fluxdo/widgets/user/user_profile_header.dart';
import 'package:fluxdo/utils/app_scroll_behavior.dart';
import 'package:fluxdo/utils/responsive.dart';
import 'package:fluxdo/widgets/topic/topic_card_appearance.dart';
import 'package:fluxdo/widgets/user/activity_post_card.dart';
import 'package:fluxdo/widgets/user/user_profile_skeleton.dart';
import 'package:fluxdo/widgets/post/post_item/widgets/reaction_emoji.dart';
import 'package:fluxdo/pages/topic_detail_page/topic_detail_page.dart';
import 'package:fluxdo/widgets/common/hero_image.dart';
import 'package:fluxdo/widgets/user/user_profile_cover.dart';

import '../helpers/app_icon_finder.dart';
import '../helpers/preview_fonts.dart';

import 'package:visibility_detector/visibility_detector.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/providers/message_bus/session_channel_providers.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/pages/category_topics_page.dart';
import 'package:fluxdo/pages/group_page.dart';
import 'package:fluxdo/models/user_action.dart';
import 'package:fluxdo/pages/user_profile_page.dart';
import 'package:fluxdo/pages/image_viewer_page.dart';
import 'package:fluxdo/utils/hero_visibility_controller.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ProfileService implements DiscourseService {
  _ProfileService(this.user, {this.failSummary = false});
  final User user;
  final bool failSummary;
  int summaryCalls = 0;
  @override
  Future<List<Category>> getCategories() async => [await getCategory(42)];
  @override
  Future<Category> getCategory(int id) async => Category(
    id: id,
    name: '开发调优',
    color: '0088CC',
    textColor: 'FFFFFF',
    slug: 'develop',
  );
  @override
  Future<User> getUser(String username, {bool isSilent = false}) async => user;
  @override
  Future<UserSummary> getUserSummary(
    String username, {
    bool forceRefresh = false,
  }) async {
    summaryCalls++;
    if (failSummary) throw StateError('测试统计失败');
    return UserSummary.fromJson({
      'user_summary': {
        'days_visited': 123,
        'topic_count': 12,
        'post_count': 21,
        'likes_received': 100,
        'likes_given': 86,
        'posts_read_count': 12400,
        'topics_entered': 823,
        'time_read': 185400,
        'recent_time_read': 14400,
        'replies': [
          {'topic_id': 101, 'post_number': 3, 'like_count': 24},
        ],
        'links': [
          {'url': 'https://flutter.dev', 'title': 'Flutter', 'clicks': 42},
        ],
        'top_categories': [
          {
            'id': 1,
            'name': '开发调优',
            'color': '0088CC',
            'topic_count': 12,
            'post_count': 21,
          },
        ],
      },
      'topics': [
        {'id': 101, 'title': 'Flutter 桌面端的多窗口体验', 'like_count': 42},
        {'id': 102, 'title': '分享最近整理的开发工具与使用心得', 'like_count': 26},
      ],
    });
  }

  final requestedFilters = <String?>[];
  Completer<void>? pendingActions;
  int followCalls = 0;
  Completer<void>? pendingFollow;
  @override
  Future<void> followUser(String username) async {
    followCalls++;
    await pendingFollow?.future;
  }

  @override
  Future<UserActionResponse> getUserActions(
    String username, {
    String? filter,
    int offset = 0,
    bool isSilent = false,
  }) async {
    requestedFilters.add(filter);
    await pendingActions?.future;
    final received = filter == '${UserActionType.wasLiked}';
    return UserActionResponse(
      actions: [
        for (var index = 0; index < 8; index++)
          UserAction(
            actionType: int.tryParse(filter ?? '') ?? 5,
            topicId: 100 + index,
            postNumber: index + 1,
            username: received ? 'liker' : user.username,
            author: TopicUser(
              id: received ? user.id : 2,
              username: received ? user.username : 'author',
              name: received ? user.name : '原帖作者',
              avatarTemplate: '',
            ),
            categoryId: 42,
            tags: const [Tag(name: '应用')],
            title: index.isEven ? 'Flutter 桌面端的多窗口体验' : '分享最近整理的开发工具与使用心得',
            excerpt: index.isEven
                ? '<p>把常用操作放在顺手的位置，页面切换时也能保持阅读进度。最近做了些调整，欢迎一起交流。</p>'
                : '<p>从日常使用出发，整理了一些改善工作体验的小技巧。</p>',
            actingAt: DateTime.now().toUtc().subtract(
              Duration(minutes: 12 + index * 30),
            ),
          ),
      ],
    );
  }

  Map<String, dynamic> get _activityPost => {
    'id': 901,
    'post_id': 901,
    'topic_id': 101,
    'topic_title': '活动原帖',
    'post_number': 24,
    'url': '/t/activity/101/24',
    'category_id': 42,
    'tags': ['应用'],
    'user_id': 2,
    'username': 'author',
    'name': '原帖作者',
    'excerpt': '<p>正文 &amp; 表情都需要保留。</p>',
  };

  @override
  Future<UserReactionsResponse> getUserReactions(
    String username, {
    int? beforeReactionUserId,
    bool isSilent = false,
  }) async => UserReactionsResponse.fromJson([
    {
      'id': 1,
      'post_id': 901,
      'post': _activityPost,
      'reaction': {'reaction_value': 'heart'},
    },
  ]);

  @override
  Future<UserBoostsResponse> getUserBoostsGiven(
    String username, {
    int? beforeBoostId,
    bool isSilent = false,
  }) async => UserBoostsResponse.fromJson({
    'boosts': [
      {'id': 1, 'post': _activityPost, 'cooked': '<p>感谢这些细节上的改进，期待继续完善。</p>'},
    ],
  });

  int solvedCalls = 0;
  Completer<void>? pendingSolved;

  @override
  Future<SolvedPostsResponse> getUserSolvedPosts(
    String username, {
    int offset = 0,
  }) async {
    solvedCalls++;
    await pendingSolved?.future;
    return SolvedPostsResponse.fromJson({
      'user_solved_posts': [_activityPost],
    });
  }

  int votesCalls = 0;
  Completer<void>? pendingVotes;

  @override
  Future<TopicListResponse> getVotedTopics(
    String username, {
    int page = 0,
  }) async {
    votesCalls++;
    await pendingVotes?.future;
    return TopicListResponse(
      topics: [
        for (var index = 0; index < 8; index++)
          Topic(
            id: 200 + index,
            title: '一起完善社区的阅读体验 $index',
            slug: 'reading',
            postsCount: 25,
            replyCount: 24,
            views: 1200,
            likeCount: 42,
            categoryId: '42',
            lastReadPostNumber: 3,
            posters: [
              TopicPoster(
                userId: 2,
                description: 'Original Poster',
                extras: 'latest',
                user: TopicUser(
                  id: 2,
                  username: 'author',
                  name: '原帖作者',
                  avatarTemplate: '',
                ),
              ),
            ],
          ),
      ],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SignedInUser extends CurrentUserNotifier {
  _SignedInUser(this.user);
  final User user;
  @override
  Future<User?> build() async => user;
}

class _ProfileRouteObserver extends NavigatorObserver {
  Route<dynamic>? latest;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      latest = route;
}

class _UserStatuses extends UserStatusNotifier {
  @override
  Map<int, UserStatus?> build() => {};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(ThemeRegistry.loadBuiltins);
  setUp(
    () => VisibilityDetectorController.instance.updateInterval = Duration.zero,
  );
  tearDown(
    () => VisibilityDetectorController.instance.updateInterval = const Duration(
      milliseconds: 500,
    ),
  );
  const captureDir = String.fromEnvironment('PROFILE_CAPTURE_DIR');
  for (final variant in const [
    _ProfileCase(width: 320),
    _ProfileCase(width: 320, textScale: 2),
    _ProfileCase(width: 1100, failSummary: true, cover: true),
    _ProfileCase(width: 1100, dark: true, visitor: true),
    _ProfileCase(width: 1440),
    _ProfileCase(width: 1440, platform: TargetPlatform.macOS),
    _ProfileCase(width: 390, hidden: true),
    _ProfileCase(width: 390),
    _ProfileCase(width: 390, platform: TargetPlatform.iOS),
    _ProfileCase(width: 390, dark: true),
    _ProfileCase(width: 390, visitor: true),
    _ProfileCase(width: 390, visitor: true, admin: true),
    _ProfileCase(width: 390, visitor: true, moderator: true),
    _ProfileCase(width: 390, cover: true),
    _ProfileCase(width: 390, cover: true, dark: true),
    _ProfileCase(width: 390, cover: true, dark: true, topInset: 48),
    _ProfileCase(width: 320, cover: true, textScale: 2, visitor: true),
    _ProfileCase(width: 390, seedColor: FluxSwatches.green, visitor: true),
    _ProfileCase(width: 390, themeId: 'minimal', visitor: true),
    _ProfileCase(width: 1100, themeId: 'minimal', dark: true, visitor: true),
    _ProfileCase(width: 390, themeId: 'paper', visitor: true),
    _ProfileCase(width: 1100, themeId: 'nord', dark: true, visitor: true),
  ]) {
    final width = variant.width;
    final textScale = variant.textScale;
    final hidden = variant.hidden;
    final failSummary = variant.failSummary;
    testWidgets('资料页 ${variant.name}', (tester) async {
      tester.view.physicalSize = Size(width, 850);
      if (width < 760) {
        tester.view.padding = FakeViewPadding(top: variant.topInset);
        addTearDown(tester.view.resetPadding);
      }
      if (captureDir.isNotEmpty) {
        await tester.runAsync(_loadCaptureFonts);
      }
      if (variant.cover) {
        await tester.runAsync(() async {
          final codec = await ui.instantiateImageCodec(
            File('assets/images/icon_modern_preview.png').readAsBytesSync(),
          );
          final frame = await codec.getNextFrame();
          PaintingBinding.instance.imageCache.putIfAbsent(
            const BlobImageProvider(
              'https://example.com/profile-cover.png',
              bucket: BlobImageCache.contentBucket,
            ),
            () => OneFrameImageStreamCompleter(
              Future.value(ImageInfo(image: frame.image)),
            ),
          );
          final viewerKey = await const ResizeImage(
            BlobImageProvider(
              'https://example.com/profile-cover.png',
              bucket: BlobImageCache.originalBucket,
            ),
            width: 2550,
            height: 2550,
            policy: ResizeImagePolicy.fit,
          ).obtainKey(ImageConfiguration.empty);
          PaintingBinding.instance.imageCache.putIfAbsent(
            viewerKey,
            () => OneFrameImageStreamCompleter(
              Future.value(ImageInfo(image: frame.image.clone())),
            ),
          );
          codec.dispose();
          final avatarCodec = await ui.instantiateImageCodec(
            File('assets/images/icon_default_preview.png').readAsBytesSync(),
          );
          final avatarFrame = await avatarCodec.getNextFrame();
          for (final size in [80, 160]) {
            final avatarKey = await ResizeImage(
              const BlobImageProvider(
                'https://example.com/avatar.png',
                bucket: BlobImageCache.avatarBucket,
              ),
              width: size,
              height: size,
              policy: ResizeImagePolicy.fit,
            ).obtainKey(ImageConfiguration.empty);
            PaintingBinding.instance.imageCache.putIfAbsent(
              avatarKey,
              () => OneFrameImageStreamCompleter(
                Future.value(ImageInfo(image: avatarFrame.image.clone())),
              ),
            );
          }
          avatarFrame.image.dispose();
          avatarCodec.dispose();
        });
        addTearDown(() => PaintingBinding.instance.imageCache.clear());
      }
      final themeState = ThemeState(
        mode: FluxThemeMode.system,
        themeId: variant.themeId,
        seedColor: variant.seedColor,
      );
      final resolved = ThemeResolver.resolve(
        spec: themeState.themeSpec,
        mode: FluxThemeMode.system,
        black: false,
        seed: themeState.seedColor,
        variant: themeState.schemeVariant,
      );
      final appTheme = buildAppTheme(
        variant.dark ? resolved.dark : resolved.light,
        variant.dark ? resolved.darkColors : resolved.lightColors,
        themeState.effectiveShapes,
        themeState,
        fullscreenSwipeBack: false,
        pageBackground: variant.dark,
        style: themeState.effectiveStyle,
      );
      final platformTheme = appTheme.copyWith(platform: variant.platform);
      final theme = captureDir.isEmpty
          ? platformTheme
          : platformTheme.copyWith(
              textTheme: platformTheme.textTheme.apply(fontFamily: 'MiSans'),
            );
      tester.view.devicePixelRatio = 1;
      PlatformUtils.debugDesktopOverride = width > 800;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final user = User(
        id: 1,
        username: 'tester',
        name: textScale > 1 ? '测试用户的长名称' : 'pyteng',
        trustLevel: 2,
        profileHidden: hidden,
        canEdit: true,
        avatarTemplate: variant.cover ? 'https://example.com/avatar.png' : null,
        profileBackgroundUploadUrl: variant.cover
            ? 'https://example.com/profile-cover.png'
            : null,
        title: '不二之选',
        status: hidden ? null : UserStatus(description: '带娃中'),
        bio: hidden ? null : '<p>记录开发、阅读与生活里的新发现。<br>喜欢交流，也在认真打磨手边的工具。</p>',
        location: hidden ? null : '上海',
        createdAt: hidden ? null : DateTime.utc(2024, 6, 1),
        totalFollowing: 12,
        totalFollowers: 177,
        lastSeenAt: DateTime.now().toUtc(),
        canFollow: variant.visitor,
        canSendPrivateMessageToUser: variant.visitor,
        canChatUser: variant.visitor,
        groups: const [TopicGroup(id: 7, name: 'team', fullName: '开发者交流')],
      );
      final service = _ProfileService(user, failSummary: failSummary);
      final observer = _ProfileRouteObserver();
      final checkNavigation =
          width == 390 &&
          !variant.dark &&
          !variant.cover &&
          !hidden &&
          !failSummary &&
          !variant.visitor;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            userStatusProvider.overrideWith(_UserStatuses.new),
            sharedPreferencesProvider.overrideWithValue(preferences),
            discourseServiceProvider.overrideWithValue(service),
            currentUserProvider.overrideWith(
              () => _SignedInUser(
                variant.visitor
                    ? User(
                        id: 2,
                        username: 'visitor',
                        trustLevel: 2,
                        admin: variant.admin,
                        moderator: variant.moderator,
                      )
                    : user,
              ),
            ),
          ],
          child: TranslationProvider(
            child: AppWindow(
              scrollBehavior: appScrollBehavior,
              navigatorKey: navigatorKey,
              navigatorObservers: [observer],
              debugShowCheckedModeBanner: false,
              theme: theme,
              locale: const Locale('zh'),
              supportedLocales: AppLocaleUtils.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(textScale)),
                child: RepaintBoundary(
                  key: const ValueKey('profile-capture'),
                  child: PageBackgroundScope(
                    backgroundBuilder: variant.dark
                        ? (_) => ColoredBox(color: theme.colorScheme.surface)
                        : null,
                    child: RoutePageBackground(child: child!),
                  ),
                ),
              ),
              home: UserProfilePage(
                username: 'tester',
                embeddedMode: true,
                onEmbeddedBack: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final avatar = find.byKey(const ValueKey('profile-avatar'));
      final displayName = find.byKey(const ValueKey('profile-display-name'));
      expect(tester.widget<Text>(displayName).data, user.name);
      if (checkNavigation || width == 1440) {
        final copied = <String>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        expect(find.byType(FluxSelectableText), findsNothing);
        for (final name in [
          displayName,
          find.text('@${user.username}').hitTestable(),
        ]) {
          await tester.longPress(name);
          await tester.pump();
          expect(copied.last, user.username);
          await tester.pump(const Duration(seconds: 3));
          await tester.pumpAndSettle();
        }
        expect(copied, [user.username, user.username]);
      }
      expect(findAppIcon(AppIcons.expand), findsNothing);
      expect(find.byType(FluxDropdownFormField<String>), findsNothing);
      if (!hidden) {
        expect(service.requestedFilters, isEmpty);
      }
      final canSeeReceivedLikes = !variant.visitor || variant.admin;
      await _capture(tester, captureDir, '${variant.name}-expanded');
      if (variant.visitor && textScale == 1) {
        _expectFollowColors(tester, theme);
      }
      _expectToolbarColor(tester, theme);
      if (variant.visitor) {
        final contact = findFluxButton(FluxButtonVariant.outlined, '联系');
        if (width >= 900) {
          expect(contact, findsNothing);
          expect(findFluxButton(FluxButtonVariant.outlined, '私信'), findsOneWidget);
          expect(findFluxButton(FluxButtonVariant.outlined, '聊天'), findsOneWidget);
        } else {
          await tester.ensureVisible(contact);
          await tester.pumpAndSettle();
          final follow = findFluxButton(FluxButtonVariant.filled, '关注').hitTestable();
          final contactSurface = findFluxButtonFace(contact);
          final followSurface = findFluxButtonFace(follow);
          expect(
            tester.getSize(contactSurface.first).height,
            tester.getSize(followSurface.first).height,
          );
          await tester.tap(contact);
          await tester.pumpAndSettle();
          expect(
            find.ancestor(
              of: findAppIcon(AppIcons.mail),
              matching: find.byType(FluxMenuItem<String>),
            ),
            findsOneWidget,
          );
          expect(
            find.ancestor(
              of: findAppIcon(AppIcons.comment),
              matching: find.byType(FluxMenuItem<String>),
            ),
            findsOneWidget,
          );
          await _capture(tester, captureDir, '${variant.name}-contact');
          await tester.tapAt(const Offset(12, 760));
          await tester.pumpAndSettle();
          tester
              .widget<ExtendedNestedScrollView>(
                find.byType(ExtendedNestedScrollView),
              )
              .controller!
              .jumpTo(0);
          await tester.pumpAndSettle();
        }
      }
      if (variant.cover) {
        final cover = tester.widget<HeroImage>(
          find.byWidgetPredicate(
            (widget) =>
                widget is HeroImage && widget.heroTag == 'user_cover_tester',
          ),
        );
        expect(cover.effectiveCover, true);
        expect(cover.flightImage, isNotNull);
        if (width == 390 && !variant.dark) {
          final sourceRect = tester.getRect(find.byType(UserProfileCover));
          await tester.tapAt(const Offset(195, 105));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          expect(find.byType(ImageViewerPage), findsOneWidget);
          expect(find.byType(CoverContainFlightImage), findsWidgets);
          expect(
            HeroVisibilityController.instance.hiddenHeroTag,
            'user_cover_tester',
          );
          final viewer = tester.widget<ImageViewerPage>(
            find.byType(ImageViewerPage),
          );
          expect(viewer.heroSourceFit, BoxFit.cover);
          expect(viewer.thumbnailUrl, user.backgroundUrl);
          await tester.pumpAndSettle();
          navigatorKey.currentState!.pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          expect(find.byType(CoverContainFlightImage), findsWidgets);
          await tester.pumpAndSettle();
          expect(find.byType(ImageViewerPage), findsNothing);
          expect(HeroVisibilityController.instance.hiddenHeroTag, isNull);
          expect(tester.getRect(find.byType(UserProfileCover)), sourceRect);
          expect(tester.takeException(), isNull);
        }
      }
      if (width == 390 && !hidden) {
        await tester.tap(find.byKey(const ValueKey('profile-more-menu')));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(FluxMenuItem<String>, '关于'), findsNothing);
        expect(
          find.ancestor(
            of: findAppIcon(AppIcons.settings),
            matching: find.byType(FluxMenuItem<String>),
          ),
          variant.visitor ? findsNothing : findsOneWidget,
        );
        expect(
          find.widgetWithText(FluxMenuItem<String>, '分享用户'),
          findsNothing,
        );
        if (variant.visitor) {
          expect(find.byType(FluxMenuDivider), findsNothing);
          expect(
            find.ancestor(
              of: findAppIcon(AppIcons.mail),
              matching: find.byType(FluxMenuItem<String>),
            ),
            findsNothing,
          );
        }
        await tester.tapAt(const Offset(12, 760));
        await tester.pumpAndSettle();
      }

      final morePosition = tester.getCenter(
        find.byKey(const ValueKey('profile-more-menu')),
      );
      final avatarElement = tester.element(avatar);
      final expandedPosition = tester.getTopLeft(avatar);
      _expectProfileToolbarGeometry(tester);
      final nested = tester.widget<ExtendedNestedScrollView>(
        find.byType(ExtendedNestedScrollView),
      );
      final delegate = tester
          .widgetList<SliverPersistentHeader>(
            find.byType(SliverPersistentHeader),
          )
          .map((sliver) => sliver.delegate)
          .whereType<UserProfileHeaderDelegate>()
          .single;
      final travel = delegate.maxExtent - delegate.minExtent;
      final expandedCoverHeight = tester
          .getSize(find.byKey(const ValueKey('profile-header-cover')))
          .height;
      for (final offset in [8.0, 16.0, 32.0, 48.0, 60.0]) {
        nested.controller!.jumpTo(offset);
        await tester.pumpAndSettle();
        final cover = tester.getRect(
          find.byKey(const ValueKey('profile-header-cover')),
        );
        final contentClip = tester.getRect(
          find.byKey(const ValueKey('profile-header-content-clip')),
        );
        expect(cover.height, lessThan(expandedCoverHeight));
        expect(expandedCoverHeight - cover.height, lessThan(offset));
        expect(contentClip.top, closeTo(cover.bottom, 0.01));
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('profile-header-content-clip')),
            matching: avatar,
          ),
          findsNothing,
        );
        _expectAvatarPaintBounds(tester, avatar);
        _expectProfileToolbarGeometry(tester);
        if (variant.topInset == 48) {
          await _capture(tester, captureDir, '${variant.name}-scroll-$offset');
        }
      }
      nested.controller!.jumpTo(0);
      await tester.pumpAndSettle();
      if (width == 390 &&
          !variant.cover &&
          !hidden &&
          !variant.visitor &&
          !variant.dark) {
        final calls = service.summaryCalls;
        final canceled = await tester.startGesture(const Offset(180, 330));
        await canceled.moveBy(const Offset(0, 20));
        await tester.pump();
        await canceled.moveBy(const Offset(0, 30));
        await tester.pump();
        await canceled.up();
        await tester.pumpAndSettle();
        expect(service.summaryCalls, calls);
        expect(tester.getTopLeft(avatar), expandedPosition);

        for (final distance in [80.0, 320.0]) {
          final reversed = await tester.startGesture(const Offset(180, 330));
          await reversed.moveBy(const Offset(0, 20));
          await tester.pump();
          await reversed.moveBy(Offset(0, distance));
          await tester.pump();
          await reversed.moveBy(Offset(0, -distance - 160));
          await tester.pump();
          await reversed.up();
          await tester.pumpAndSettle();
          expect(service.summaryCalls, calls);
          expect(nested.controller!.offset, greaterThan(0));
          expect(
            tester
                .widgetList<SliverPersistentHeader>(
                  find.byType(SliverPersistentHeader),
                )
                .map((sliver) => sliver.delegate)
                .whereType<UserProfileHeaderDelegate>()
                .single
                .pullExtent,
            0,
          );
          nested.controller!.jumpTo(0);
          await tester.pumpAndSettle();
        }
        final drag = await tester.startGesture(const Offset(180, 330));
        await drag.moveBy(const Offset(0, 20));
        await tester.pump();
        // 同一手势先收起资料头，再回到顶部，下拉距离应从真正到顶后计算。
        await drag.moveBy(const Offset(0, -180));
        await tester.pump();
        expect(nested.controller!.offset, greaterThan(0));
        await drag.moveBy(const Offset(0, 180));
        await tester.pump();
        expect(nested.controller!.offset, 0);
        await drag.moveBy(const Offset(0, 320));
        await tester.pump(const Duration(milliseconds: 80));
        final pulled = tester
            .widgetList<SliverPersistentHeader>(
              find.byType(SliverPersistentHeader),
            )
            .map((s) => s.delegate)
            .whereType<UserProfileHeaderDelegate>()
            .single;
        expect(pulled.maxExtent, greaterThan(delegate.maxExtent + 10));
        final pulledMore = tester.getCenter(
          find.byKey(const ValueKey('profile-more-menu')),
        );
        expect(
          pulledMore.dy - morePosition.dy,
          closeTo(pulled.pullExtent, 0.01),
        );
        expect(
          tester.getTopLeft(avatar).dy - expandedPosition.dy,
          closeTo(pulled.pullExtent, 0.01),
        );
        await drag.moveBy(const Offset(0, 100));
        await tester.pump();
        expect(
          tester.getCenter(find.byKey(const ValueKey('profile-more-menu'))).dy,
          greaterThan(pulledMore.dy),
        );
        await _capture(tester, captureDir, '${variant.name}-pull');
        await drag.up();
        await tester.pumpAndSettle();
        expect(service.summaryCalls, calls + 1);
        expect(tester.getTopLeft(avatar), expandedPosition);
      }
      nested.controller!.jumpTo(32);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Opacity>(
              find.byKey(const ValueKey('profile-avatar-opacity')),
            )
            .opacity,
        closeTo(0.25, 0.001),
      );
      await _capture(tester, captureDir, '${variant.name}-avatar-collapse');
      nested.controller!.jumpTo(travel / 2);
      await tester.pumpAndSettle();
      expect(tester.element(avatar), same(avatarElement));
      expect(
        tester
            .widget<Opacity>(
              find.byKey(const ValueKey('profile-avatar-opacity')),
            )
            .opacity,
        lessThan(1),
      );
      expect(
        tester.getTopLeft(avatar).dy,
        closeTo(expandedPosition.dy - travel / 2, 0.01),
      );
      await _capture(tester, captureDir, '${variant.name}-middle');
      if (width == 390 && !hidden && !variant.cover && !variant.visitor) {
        await tester.tap(find.byKey(const ValueKey('profile-more-menu')));
        await tester.pumpAndSettle();
        expect(
          find.ancestor(
            of: findAppIcon(AppIcons.share),
            matching: find.byType(FluxMenuItem<String>),
          ),
          findsOneWidget,
        );
        await tester.tapAt(const Offset(12, 760));
        await tester.pumpAndSettle();
      }
      nested.controller!.jumpTo(nested.controller!.position.maxScrollExtent);
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump(const Duration(milliseconds: 45));
        expect(
          tester.getCenter(find.byKey(const ValueKey('profile-more-menu'))).dy,
          morePosition.dy,
        );
      }
      await tester.pumpAndSettle();
      expect(tester.element(avatar), same(avatarElement));
      final collapsedMorePosition = tester.getCenter(
        find.byKey(const ValueKey('profile-more-menu')),
      );
      expect(collapsedMorePosition.dy, morePosition.dy);
      expect(collapsedMorePosition.dx, lessThanOrEqualTo(morePosition.dx));
      _expectProfileToolbarGeometry(tester);
      if (variant.topInset == 48 ||
          (checkNavigation && variant.platform == null) ||
          (variant.visitor && width == 390)) {
        final moreElement = tester.element(
          find.byKey(const ValueKey('profile-more-menu')),
        );
        final endOffset = nested.controller!.position.maxScrollExtent;
        final startOffset = (endOffset - 64).clamp(0.0, endOffset);
        final more = find.byKey(const ValueKey('profile-more-menu'));
        nested.controller!.jumpTo(startOffset);
        await tester.pumpAndSettle();
        final expandedX = tester.getCenter(more).dx;
        nested.controller!.jumpTo(endOffset);
        await tester.pump();
        await tester.pump();
        expect(tester.getCenter(more).dx, expandedX);
        var previousFastX = expandedX;
        for (var frame = 1; frame <= 5; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          final currentX = tester.getCenter(more).dx;
          expect(currentX, lessThan(previousFastX));
          expect(tester.element(more), same(moreElement));
          _expectProfileToolbarGeometry(tester);
          previousFastX = currentX;
          if (variant.topInset == 48 || variant.visitor) {
            await _capture(tester, captureDir, '${variant.name}-fast-$frame');
          }
        }
        final intermediateX = tester.getCenter(more).dx;
        expect(intermediateX, lessThan(expandedX));
        expect(intermediateX, greaterThan(collapsedMorePosition.dx));
        _expectProfileToolbarGeometry(tester);
        // 过渡途中反向滚动，保留当前画面并向原位置回退。
        nested.controller!.jumpTo(startOffset);
        await tester.pump();
        await tester.pump();
        expect(tester.getCenter(more).dx, intermediateX);
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.getCenter(more).dx, greaterThan(intermediateX));
        await tester.pumpAndSettle();
        expect(tester.getCenter(more).dx, expandedX);
        for (final direction in [1, -1]) {
          nested.controller!.jumpTo(direction == 1 ? startOffset : endOffset);
          await tester.pumpAndSettle();
          var previousX = direction == 1
              ? morePosition.dx
              : collapsedMorePosition.dx;
          for (var frame = 0; frame <= 32; frame++) {
            final progress = direction == 1 ? frame / 32 : 1 - frame / 32;
            nested.controller!.jumpTo(
              startOffset + (endOffset - startOffset) * progress,
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 16));
            _expectProfileToolbarGeometry(tester);
            final position = tester.getCenter(more);
            expect(
              (position.dx - previousX) * direction,
              lessThanOrEqualTo(0.01),
            );
            expect(tester.element(more), same(moreElement));
            expect(
              tester
                  .widgetList<Opacity>(
                    find.ancestor(of: more, matching: find.byType(Opacity)),
                  )
                  .every((opacity) => opacity.opacity == 1),
              isTrue,
            );
            previousX = position.dx;
            if (variant.topInset == 48 && direction == 1 && frame % 4 == 0) {
              await _capture(
                tester,
                captureDir,
                '${variant.name}-toolbar-$frame',
              );
            }
          }
        }
        nested.controller!.jumpTo(endOffset);
        await tester.pumpAndSettle();
      }
      final toolbarName = find.byKey(const ValueKey('profile-toolbar-name'));
      expect(tester.getTopLeft(toolbarName).dy, lessThan(delegate.minExtent));
      final nameLabel = tester.widget<RichText>(
        find.descendant(of: toolbarName, matching: find.byType(RichText)),
      );
      expect(nameLabel.text.style?.fontSize, FluxBarTheme.titleSize);
      expect(nameLabel.text.style?.fontWeight, FontWeight.w600);
      if (!variant.visitor) expect(find.byTooltip('编辑资料'), findsOneWidget);
      await _capture(tester, captureDir, '${variant.name}-collapsed');
      if (variant.visitor && textScale == 1) {
        _expectFollowColors(tester, theme);
      }
      _expectToolbarColor(tester, theme);
      if (!hidden && !failSummary) {
        final stat = find
            .ancestor(of: find.text('获赞'), matching: find.byType(FluxPressable))
            .first;
        expect(tester.widget<FluxPressable>(stat).onTap != null, canSeeReceivedLikes);
        expect(
          find.descendant(of: stat, matching: find.text('100')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: stat,
            matching: findAppIcon(AppIcons.chevronRight),
          ),
          canSeeReceivedLikes ? findsOneWidget : findsNothing,
        );
        final summaryScrollable = find.descendant(
          of: find.byKey(const PageStorageKey('user_tester_summary')),
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          find.text('开发调优'),
          200,
          scrollable: summaryScrollable,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await _capture(tester, captureDir, '${variant.name}-summary-content');
        if (checkNavigation) {
          final context = tester.element(find.text('开发调优'));
          await tester.tap(find.text('开发调优'));
          // 未缓存的分类在加载弹窗构建后才开始解析。
          await tester.pump();
          await tester.idle();
          final route = observer.latest! as InteractionPageRoute;
          expect((route.builder(context) as CategoryTopicsPage).category.id, 1);
          Navigator.of(context).pop();
          await tester.pumpAndSettle();
        }
        tester.state<ScrollableState>(summaryScrollable).position.jumpTo(0);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const ValueKey('profile-more-menu')));
      await tester.pumpAndSettle();
      expect(
        find.ancestor(
          of: findAppIcon(AppIcons.share),
          matching: find.byType(FluxMenuItem<String>),
        ),
        findsOneWidget,
      );
      final menuSearch = find.descendant(
        of: find.byType(FluxMenuItem<String>),
        matching: findAppIcon(AppIcons.magnifier),
      );
      expect(menuSearch, findsOneWidget);
      expect(tester.getSize(menuSearch), const Size.square(20));
      if (variant.visitor) {
        expect(
          find.ancestor(
            of: findAppIcon(AppIcons.mail),
            matching: find.byType(FluxMenuItem<String>),
          ),
          findsOneWidget,
        );
        expect(
          find.ancestor(
            of: findAppIcon(AppIcons.comment),
            matching: find.byType(FluxMenuItem<String>),
          ),
          findsOneWidget,
        );
      }
      await _capture(tester, captureDir, '${variant.name}-more');
      await tester.tapAt(const Offset(12, 760));
      await tester.pumpAndSettle();

      if (variant.visitor) {
        service.pendingFollow = Completer<void>();
        await tester.tap(findFluxButton(FluxButtonVariant.filled, '关注').hitTestable());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        final pendingButton = findFluxButton(FluxButtonVariant.filled).hitTestable();
        final spinner = find.descendant(
          of: pendingButton,
          matching: find.byType(FluxSpinner),
        );
        expect(spinner, findsOneWidget);
        service.pendingFollow!.complete();
        await tester.pumpAndSettle();
        expect(service.followCalls, 1);
        expect(
          findFluxButton(FluxButtonVariant.outlined, '已关注').hitTestable(),
          findsOneWidget,
        );
        final followedLabel = find.descendant(
          of: findFluxButton(FluxButtonVariant.outlined, '已关注').hitTestable(),
          matching: find.text('已关注'),
        );
        expect(
          tester.renderObject<RenderParagraph>(followedLabel).didExceedMaxLines,
          false,
        );
      }
      expect(tester.takeException(), isNull);
      if (hidden) {
        expect(service.summaryCalls, 0);
        expect(find.byType(FluxTabBar), findsNothing);
      } else {
        expect(tester.widget<FluxTabBar>(find.byType(FluxTabBar)).tabs.length, 4);
        for (final label in ['概览', '动态', '徽章', '关于']) {
          expect(
            find.descendant(of: find.byType(FluxTabBar), matching: find.text(label)),
            findsOneWidget,
          );
        }
        expect(tester.widget<FluxTabBar>(find.byType(FluxTabBar)).controller!.index, 0);
        service.pendingActions = Completer<void>();
        final tabViewRect = tester.getRect(find.byType(DirectionalTabBarView));
        final swipe = await tester.startGesture(
          Offset(
            tabViewRect.right - tabViewRect.width * 0.1,
            tabViewRect.center.dy,
          ),
        );
        for (var frame = 0; frame < 8; frame++) {
          await swipe.moveBy(Offset(-tabViewRect.width * 0.1, 0));
          await tester.pump(const Duration(milliseconds: 16));
          if (variant.topInset == 48 && frame.isOdd) {
            await _capture(tester, captureDir, '${variant.name}-tab-$frame');
          }
        }
        await swipe.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          find.descendant(of: find.byType(FluxTabBar), matching: find.text('动态')),
          findsOneWidget,
        );
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(tester.widget<FluxTabBar>(find.byType(FluxTabBar)).controller!.index, 1);
        expect(find.byType(UserActionListSkeleton), findsOneWidget);
        expect(
          find.descendant(of: find.byType(FluxTabBar), matching: find.text('动态')),
          findsOneWidget,
        );
        service.pendingActions!.complete();
        service.pendingActions = null;
        await tester.pumpAndSettle();
        expect(service.requestedFilters, contains('4,5'));
        expect(service.requestedFilters, isNot(contains(null)));
        final menu = find.byType(FluxMenuPanel);
        Finder option(String label) =>
            find.descendant(of: menu, matching: find.text(label));
        expect(menu, findsNothing);
        final trigger = find.byTooltip('动态');
        TestGesture? slide;
        if (checkNavigation) {
          // 资料页的分段外还有纵向滚动视口。按下后直接划入菜单，不等待长按。
          slide = await tester.startGesture(tester.getCenter(trigger));
          await slide.moveBy(const Offset(0, 26));
        } else {
          await tester.tap(trigger);
        }
        await tester.pumpAndSettle();
        await _capture(tester, captureDir, '${variant.name}-menu');
        expect(menu, findsOneWidget);
        expect(
          option('获赞'),
          canSeeReceivedLikes ? findsOneWidget : findsNothing,
        );
        Future<void> selectActivity(String label) async {
          final item = option(label);
          await tester.ensureVisible(item);
          await tester.pumpAndSettle();
          await tester.tap(item);
        }

        if (slide != null) {
          await slide.moveTo(tester.getCenter(option('话题')));
          await tester.pump();
          expect(service.requestedFilters, isNot(contains('4')));
          await slide.up();
        } else {
          await selectActivity('话题');
        }
        await tester.pumpAndSettle();
        expect(service.requestedFilters, contains('4'));
        expect(tester.widget<FluxTabBar>(find.byType(FluxTabBar)).controller!.index, 1);
        var selectedLabel = '话题';
        if (variant.visitor && canSeeReceivedLikes) {
          await tester.tap(find.byTooltip(selectedLabel));
          await tester.pumpAndSettle();
          await selectActivity('获赞');
          await tester.pumpAndSettle();
          selectedLabel = '获赞';
          expect(find.text('赞了 ${user.name} 的话题'), findsOneWidget);
          expect(find.text('赞了你的话题'), findsNothing);
        }
        if (checkNavigation) {
          for (final label in [
            '赞',
            if (canSeeReceivedLikes) '获赞',
            '回应',
            'Boost',
            '已解决',
          ]) {
            await tester.tap(find.byTooltip(selectedLabel));
            await tester.pumpAndSettle();
            if (label == '已解决') service.pendingSolved = Completer<void>();
            await selectActivity(label);
            if (label == '已解决') {
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 500));
              expect(
                tester
                    .widget<UserActionListSkeleton>(
                      find.byType(UserActionListSkeleton),
                    )
                    .type,
                UserActivitySkeletonType.reply,
              );
              await _capture(
                tester,
                captureDir,
                '${variant.name}-solved-skeleton',
              );
              service.pendingSolved!.complete();
              service.pendingSolved = null;
            }
            await tester.pumpAndSettle();
            selectedLabel = label;
            final cardFinder = find.byType(ActivityPostCard).first;
            final card = tester.widget<ActivityPostCard>(cardFinder);
            expect(
              card.author?.username,
              label == '获赞' ? user.username : 'author',
            );
            expect(card.categoryId, 42);
            expect(card.tags.single.name, '应用');
            final like = label == '赞' || label == '获赞';
            expect(card.postNumber, like ? 1 : 24);
            expect(card.quoteExcerpt, isFalse);
            expect(card.bodyFirst, !like);
            if (label == '赞' || label == 'Boost' || label == '回应') {
              expect(card.actionBy?.username, user.username);
              expect(card.actionActor, isNull);
            }
            if (label == '赞') {
              expect(card.actionLabel, '赞了这个话题');
              expect(find.text('赞了这条回复'), findsWidgets);
            }
            if (label == '获赞') {
              expect(card.actionActor?.username, 'liker');
              expect(card.actorVerb, '赞了你的话题');
              expect(find.text('赞了你的回复'), findsWidgets);
              expect(card.actionBy, isNull);
              expect(card.boostNote, isNull);
            }
            if (label == 'Boost') {
              expect(find.byType(ActivityBoostNote), findsOneWidget);
              expect(card.reactionId, isNull);
            }
            if (label == '回应') {
              expect(card.boostNote, isNull);
              expect(card.reactionId, 'heart');
              expect(card.actionIcon, AppIcons.smile);
              expect(find.byType(ActivityBoostNote), findsNothing);
              expect(find.byType(ReactionEmoji), findsOneWidget);
            }
            await _capture(
              tester,
              captureDir,
              '${variant.name}-activity-$label',
            );
            final title = find.descendant(
              of: cardFinder,
              matching: find.text(card.title),
            );
            await tester.ensureVisible(title);
            final context = tester.element(title);
            await tester.tap(title);
            await tester.idle();
            final route = observer.latest! as InteractionPageRoute;
            final detail = route.builder(context) as TopicDetailPage;
            expect(detail.topicId, like ? 100 : 101);
            expect(detail.scrollToPostNumber, like ? 1 : 24);
            Navigator.of(context).pop();
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          }
        }
        await tester.tap(find.byTooltip(selectedLabel));
        await tester.pumpAndSettle();
        service.pendingVotes = Completer<void>();
        await selectActivity('投票');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          tester
              .widget<UserActionListSkeleton>(
                find.byType(UserActionListSkeleton),
              )
              .type,
          UserActivitySkeletonType.topic,
        );
        final skeletonRect = tester.getRect(
          find.descendant(
            of: find.byType(FeedCardFrame).first,
            matching: find.byType(DecoratedBox),
          ).first,
        );
        await _capture(tester, captureDir, '${variant.name}-votes-skeleton');
        service.pendingVotes!.complete();
        service.pendingVotes = null;
        await tester.pumpAndSettle();
        final voteCard = find.byType(ActivityTopicCard).first;
        final voteList = find.ancestor(
          of: voteCard,
          matching: find.byType(ListView),
        );
        final listRect = tester.getRect(voteList);
        final cardRect = tester.getRect(voteCard);
        final voteContent = tester.widget<ActivityPostCard>(
          find.descendant(
            of: voteCard,
            matching: find.byType(ActivityPostCard),
          ),
        );
        final inset = TopicCardAppearance.listInset +
            (listRect.width - Breakpoints.maxContentWidth).clamp(0.0, double.infinity) / 2;
        expect(cardRect.left, listRect.left + inset);
        expect(cardRect.right, listRect.right - inset);
        expect(cardRect.left, skeletonRect.left);
        expect(cardRect.right, skeletonRect.right);
        final voteSegment = tester.widget<FeedCardFrame>(
          find.descendant(
            of: voteCard,
            matching: find.byType(FeedCardFrame),
          ),
        );
        expect(voteSegment.first, isTrue);
        expect(voteSegment.inset, isFalse);
        expect(voteContent.actionBy?.username, user.username);
        expect(voteContent.author?.username, 'author');
        expect(voteContent.categoryId, 42);
        expect(voteContent.actionLabel, '已投票');
        for (final label in ['24 条回复', '1200 浏览', '42 点赞']) {
          expect(
            find.descendant(of: voteCard, matching: find.byTooltip(label)),
            findsOneWidget,
          );
        }
        final author = find.descendant(
          of: voteCard,
          matching: find.text('原帖作者'),
        );
        final action = find.descendant(of: voteCard, matching: find.text('已投票'));
        final title = find.descendant(
          of: voteCard,
          matching: find.text(voteContent.title),
        );
        expect(
          tester.getRect(action).top,
          greaterThan(tester.getRect(author).bottom),
        );
        expect(
          tester.getRect(title).top,
          greaterThan(tester.getRect(action).bottom),
        );
        await _capture(tester, captureDir, '${variant.name}-votes');
        if (checkNavigation) {
          final initialCalls = service.votesCalls;
          service.pendingVotes = Completer<void>();
          nested.controller!.jumpTo(
            nested.controller!.position.maxScrollExtent,
          );
          await tester.pumpAndSettle();
          final listPosition = Scrollable.of(tester.element(voteCard)).position;
          listPosition.jumpTo(100);
          await tester.pumpAndSettle();
          final initialListOffset = listPosition.pixels;
          expect(initialListOffset, greaterThan(0));
          final collapsedOffset = nested.controller!.offset;
          final drag = await tester.startGesture(const Offset(180, 350));
          await drag.moveBy(const Offset(0, 20));
          await tester.pump();
          await drag.moveBy(Offset(0, initialListOffset / 2));
          await tester.pump();
          expect(listPosition.pixels, lessThan(initialListOffset));
          expect(nested.controller!.offset, collapsedOffset);
          await drag.moveBy(Offset(0, initialListOffset));
          await tester.pump();
          expect(nested.controller!.offset, lessThan(collapsedOffset));
          expect(service.votesCalls, initialCalls);
          await drag.moveBy(Offset(0, nested.controller!.offset + 40));
          await tester.pump(const Duration(milliseconds: 80));
          final pullProgress = find.byKey(
            const ValueKey('refresh-pull-progress'),
          );
          expect(
            tester.widget<FluxSpinner>(pullProgress).progress,
            inExclusiveRange(0, 1),
          );
          expect(service.votesCalls, initialCalls);
          await _capture(tester, captureDir, '${variant.name}-refresh-pulling');
          await drag.moveBy(const Offset(0, 65));
          await tester.pump(const Duration(milliseconds: 80));
          expect(tester.widget<FluxSpinner>(pullProgress).progress, 1);
          expect(service.votesCalls, initialCalls);
          await tester.pump(const Duration(milliseconds: 200));
          await _capture(tester, captureDir, '${variant.name}-refresh-armed');
          expect(nested.controller!.offset, 0);
          expect(
            tester
                .widgetList<SliverPersistentHeader>(
                  find.byType(SliverPersistentHeader),
                )
                .map((sliver) => sliver.delegate)
                .whereType<UserProfileHeaderDelegate>()
                .single
                .pullExtent,
            greaterThan(0),
          );
          await drag.up();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
          expect(service.votesCalls, initialCalls + 1);
          expect(pullProgress, findsNothing);
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('profile-refresh-indicator')),
              matching: find.byType(Text),
            ),
            findsNothing,
          );
          await _capture(tester, captureDir, '${variant.name}-refresh-loading');

          // 请求等待期间仍能收起资料头和滚动，且只刷新当前投票列表一次。
          await tester.dragFrom(const Offset(180, 650), const Offset(0, -200));
          await tester.pump(const Duration(milliseconds: 200));
          expect(nested.controller!.offset, greaterThan(0));
          expect(find.byType(ActivityTopicCard), findsWidgets);
          await tester.dragFrom(const Offset(180, 650), const Offset(0, -700));
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 240));
          expect(
            find.byKey(const ValueKey('profile-more-menu')).hitTestable(),
            findsOneWidget,
          );
          expect(
            tester.getCenter(find.byKey(const ValueKey('profile-more-menu'))),
            collapsedMorePosition,
          );
          final toolbarName = find.byKey(
            const ValueKey('profile-toolbar-name'),
          );
          final toolbarOpacity = tester.widget<Opacity>(
            find
                .ancestor(of: toolbarName, matching: find.byType(Opacity))
                .first,
          );
          expect(toolbarOpacity.opacity, 1);
          expect(
            tester
                .getSize(
                  find.byKey(const ValueKey('profile-refresh-indicator')),
                )
                .height,
            0,
          );
          await _capture(
            tester,
            captureDir,
            '${variant.name}-refresh-scrolled',
          );
          service.pendingVotes!.complete();
          await tester.pumpAndSettle();
          expect(service.votesCalls, initialCalls + 1);
          service.pendingVotes = null;
          expect(tester.takeException(), isNull);

          // 切回已有内容的筛选项会重新请求，请求中的快速切换复用同一次加载。
          final votesCalls = service.votesCalls;
          final solvedCalls = service.solvedCalls;
          service.pendingSolved = Completer<void>();
          service.pendingVotes = Completer<void>();
          var selected = '投票';
          for (final label in ['已解决', '投票', '已解决', '投票']) {
            await tester.tap(find.byTooltip(selected));
            await tester.pumpAndSettle();
            await selectActivity(label);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 500));
            expect(find.byType(UserActionListSkeleton), findsNothing);
            expect(find.byType(ActivityPostCard), findsWidgets);
            selected = label;
          }
          expect(service.votesCalls, votesCalls + 1);
          expect(service.solvedCalls, solvedCalls + 1);
          // 切换筛选项的请求尚未结束时刷新，指示器必须等待同一请求。
          nested.controller!.jumpTo(0);
          await tester.pump();
          var refreshCompleted = false;
          final refresh = tester
              .state<FluxRefreshIndicatorState>(find.byType(FluxRefreshIndicator))
              .show()
              .then((_) => refreshCompleted = true);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
          await tester.pump(const Duration(milliseconds: 500));
          expect(refreshCompleted, isFalse);
          expect(service.votesCalls, votesCalls + 1);
          expect(
            tester
                .getSize(
                  find.byKey(const ValueKey('profile-refresh-indicator')),
                )
                .height,
            greaterThan(0),
          );
          service.pendingSolved!.complete();
          service.pendingVotes!.complete();
          service.pendingSolved = null;
          service.pendingVotes = null;
          await tester.pumpAndSettle();
          await refresh;
          expect(refreshCompleted, isTrue);

          // 从外层页签回到活动也重新加载，动画完成回调不能重复请求。
          await tester.tap(find.byTooltip('关于'));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('投票'));
          await tester.pumpAndSettle();
          expect(service.votesCalls, votesCalls + 2);
          expect(tester.takeException(), isNull);
        }
        if (variant.platform == TargetPlatform.macOS) {
          Scrollable.of(tester.element(voteCard)).position.jumpTo(0);
          await tester.pumpAndSettle();
          nested.controller!.jumpTo(0);
          await tester.pumpAndSettle();
          expect(nested.controller!.offset, 0);
          final initialCalls = service.votesCalls;
          service.pendingVotes = Completer<void>();
          final drag = await tester.startGesture(
            tester.getRect(voteCard).topLeft + const Offset(40, 40),
            kind: ui.PointerDeviceKind.trackpad,
          );
          await drag.moveBy(const Offset(0, 20));
          await tester.pump();
          await drag.moveBy(const Offset(0, 40));
          await tester.pump();
          final pullProgress = find.byKey(
            const ValueKey('refresh-pull-progress'),
          );
          expect(
            tester.widget<FluxSpinner>(pullProgress).progress,
            inExclusiveRange(0, 1),
          );
          await drag.moveBy(const Offset(0, 65));
          await tester.pump();
          expect(tester.widget<FluxSpinner>(pullProgress).progress, 1);
          await drag.up();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
          expect(service.votesCalls, initialCalls + 1);
          expect(pullProgress, findsNothing);
          service.pendingVotes!.complete();
          service.pendingVotes = null;
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }
        if (width == 1440) {
          final controller = tester
              .widget<FluxTabBar>(find.byType(FluxTabBar))
              .controller;
          final requests = service.requestedFilters.length;
          tester.view.physicalSize = const Size(520, 850);
          await tester.pumpAndSettle();
          expect(
            tester.widget<FluxTabBar>(find.byType(FluxTabBar)).controller,
            same(controller),
          );
          expect(controller!.index, 1);
          expect(service.requestedFilters.length, requests);
          expect(tester.takeException(), isNull);
          tester.view.physicalSize = Size(width, 850);
          await tester.pumpAndSettle();
          expect(
            tester.widget<FluxTabBar>(find.byType(FluxTabBar)).controller,
            same(controller),
          );
        }
        expect(find.byTooltip('关于'), findsOneWidget);
        await tester.ensureVisible(find.byTooltip('关于'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('关于'));
        await tester.pumpAndSettle();
        expect(tester.widget<FluxTabBar>(find.byType(FluxTabBar)).controller!.index, 3);
        expect(
          find.byKey(const PageStorageKey('user_tester_about')),
          findsOneWidget,
        );
        if (checkNavigation) {
          final group = find.widgetWithText(FluxActionChip, '开发者交流');
          await tester.scrollUntilVisible(
            group,
            150,
            scrollable: find
                .descendant(
                  of: find.byKey(const PageStorageKey('user_tester_about')),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          await tester.ensureVisible(group);
          final context = tester.element(group);
          await tester.tap(group);
          await tester.idle();
          expect(
            ((observer.latest! as InteractionPageRoute).builder(
              context,
            ) as GroupPage).name,
            'team',
          );
          Navigator.of(context).pop();
          await tester.pumpAndSettle();
        }
        expect(tester.takeException(), isNull);
        if (failSummary) {
          await tester.tap(find.byTooltip('概览'));
          await tester.pumpAndSettle();
          expect(find.text('加载失败'), findsOneWidget);
        }
      }
      nested.controller!.jumpTo(0);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(avatar), expandedPosition);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  }

  testWidgets('默认封面即时响应明暗和强调色变化', (tester) async {
    final pixels = <Color>[];
    for (final (brightness, accent) in [
      (Brightness.light, FluxSwatches.blue),
      (Brightness.dark, FluxSwatches.blue),
      (Brightness.dark, FluxSwatches.red),
    ]) {
      await tester.pumpWidget(
        AppWindow(
          theme: FluxThemeData.standard(
            colorScheme: buildSeedPalette(
              seedColor: accent,
              brightness: brightness,
            ),
            extensions: [FluxEmphasis(accent: accent, selected: accent)],
          ),
          home: Center(
            child: RepaintBoundary(
              key: const ValueKey('cover-theme'),
              child: SizedBox(
                width: 390,
                height: 180,
                child: UserProfileCover(onTap: () {}),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('cover-theme')),
      );
      final color = await tester.runAsync(() async {
        final image = await boundary.toImage();
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        final pixel = Color.fromARGB(
          bytes!.getUint8(3),
          bytes.getUint8(0),
          bytes.getUint8(1),
          bytes.getUint8(2),
        );
        image.dispose();
        return pixel;
      });
      pixels.add(color!);
    }
    expect(pixels.toSet().length, 3);
    expect(
      pixels[0].computeLuminance(),
      greaterThan(pixels[1].computeLuminance()),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _ProfileCase {
  const _ProfileCase({
    required this.width,
    this.textScale = 1,
    this.hidden = false,
    this.failSummary = false,
    this.cover = false,
    this.dark = false,
    this.visitor = false,
    this.admin = false,
    this.moderator = false,
    this.themeId = 'material',
    this.seedColor = FluxSwatches.blue,
    this.platform,
    this.topInset = 24,
  });
  final double width;
  final double textScale;
  final bool hidden;
  final bool failSummary;
  final bool cover;
  final bool dark;
  final bool visitor;
  final bool admin;
  final bool moderator;
  final String themeId;
  final Color seedColor;
  final TargetPlatform? platform;
  final double topInset;
  String get name =>
      '$width-$textScale-${dark ? "dark" : "light"}${cover ? "-cover" : ""}${hidden ? "-hidden" : ""}${visitor ? "-visitor" : ""}${admin ? "-admin" : ""}${moderator ? "-moderator" : ""}-$themeId-${seedColor.toARGB32()}${platform == null ? "" : "-${platform!.name}"}${topInset == 24 ? "" : "-inset$topInset"}';
}

void _expectAvatarPaintBounds(WidgetTester tester, Finder avatar) {
  final transform = tester.renderObject<RenderTransform>(
    find.descendant(of: avatar, matching: find.byType(Transform)).first,
  );
  final child = transform.child!;
  final bounds = MatrixUtils.transformRect(
    child.getTransformTo(null),
    child.paintBounds,
  );
  RenderObject? ancestor = transform.parent;
  while (ancestor != null) {
    if (ancestor is RenderClipRect && ancestor.clipBehavior != Clip.none) {
      final clip = MatrixUtils.transformRect(
        ancestor.getTransformTo(null),
        Offset.zero & ancestor.size,
      ).inflate(0.01);
      expect(clip.contains(bounds.topLeft), isTrue);
      expect(clip.contains(bounds.bottomRight), isTrue);
    }
    ancestor = ancestor.parent;
  }
}

void _expectProfileToolbarGeometry(WidgetTester tester) {
  final buttons = find.descendant(
    of: find.byType(FluxPageBar),
    matching: find.byType(FluxIconButton),
  );
  final paintedBounds = <Rect>[];
  for (final element in buttons.evaluate()) {
    final button = find.byWidget(element.widget);
    final surface = findFluxButtonFace(button)
        .first;
    expect(tester.getSize(surface), const Size.square(40));
    final face = tester.widget<DecoratedBox>(surface).decoration as ShapeDecoration;
    expect(face.shape, element.shapes.circle());
    final visible = tester
        .widgetList<Opacity>(
          find.ancestor(of: button, matching: find.byType(Opacity)),
        )
        .every((opacity) => opacity.opacity == 1);
    if (visible) paintedBounds.add(tester.getRect(surface));
  }
  paintedBounds.sort((first, second) => first.left.compareTo(second.left));
  for (var index = 1; index < paintedBounds.length; index++) {
    expect(
      paintedBounds[index].left - paintedBounds[index - 1].right,
      greaterThanOrEqualTo(7.99),
    );
  }
}

void _expectFollowColors(WidgetTester tester, FluxThemeData theme) {
  final follow = findFluxButton(FluxButtonVariant.filled, '关注').hitTestable();
  final surface = tester.widget<DecoratedBox>(findFluxButtonFace(follow).first).decoration as ShapeDecoration;
  expect(surface.color, theme.colorScheme.onSurface);
  final label = find.descendant(of: follow, matching: find.text('关注'));
  expect(
    DefaultTextStyle.of(tester.element(label)).style.color,
    theme.colorScheme.surface,
  );
}

void _expectToolbarColor(WidgetTester tester, FluxThemeData theme) {
  final icon = find.descendant(
    of: find.byKey(const ValueKey('profile-more-menu')),
    matching: findAppIcon(AppIcons.moreVert),
  );
  final glyph = tester.widget<AppIcon>(icon);
  expect(
    glyph.color ?? IconTheme.of(tester.element(icon)).color,
    theme.appBarTheme.actionsIconTheme?.color,
  );
}

Future<void> _loadCaptureFonts() async {
  await loadPreviewCjkFont();
  final manifest =
      jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
  for (final entry in manifest) {
    final family = entry['family'] as String;
    if (!family.contains('Material')) continue;
    final loader = FontLoader(family);
    for (final font in entry['fonts'] as List) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }
}

Future<void> _capture(WidgetTester tester, String dir, String name) async {
  if (dir.isEmpty) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('profile-capture')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    Directory(dir).createSync(recursive: true);
    File('$dir/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    image.dispose();
  });
}
