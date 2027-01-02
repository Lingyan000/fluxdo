import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import '../helpers/flux_button_finder.dart';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/models/user_group.dart';
import 'package:fluxdo/pages/category_topics_page.dart';
import 'package:fluxdo/pages/group_page.dart';
import 'package:fluxdo/pages/groups/group_content.dart';
import 'package:fluxdo/pages/groups/group_identity.dart';
import 'package:fluxdo/pages/groups_page.dart';
import 'package:fluxdo/pages/profile_page.dart';
import 'package:fluxdo/pages/forum_preferences/forum_preferences_page.dart';
import 'package:fluxdo/pages/user_profile_page.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/pages/forum_preferences/status_dialog.dart';
import 'package:fluxdo/services/deep_link_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/utils/category_navigation.dart';
import 'package:fluxdo/utils/dialog_utils.dart';
import 'package:fluxdo/utils/fluxdo_render_callbacks.dart';
import 'package:fluxdo/utils/link_launcher.dart';
import 'package:fluxdo/widgets/common/paged_list_footer.dart';
import 'package:fluxdo/widgets/common/category_selection_sheet.dart';
import 'package:fluxdo/widgets/common/directory_row.dart';
import 'package:fluxdo/widgets/common/relative_time_text.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart';
import 'package:fluxdo/widgets/user/activity_card_layout.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/theme_resolver.dart';
import 'package:fluxdo/theme/theme_registry.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_icon_finder.dart';
import '../helpers/preview_fonts.dart';

const _captureDir = String.fromEnvironment('GROUP_CAPTURE_DIR');

class _Service implements DiscourseService {
  final directoryRequests =
      <
        ({
          String filter,
          String? type,
          GroupDirectoryOrder? order,
          bool ascending,
          int page,
          String? username,
        })
      >[];
  bool failDirectory = false;
  bool paginateDirectory = false;
  Completer<GroupDirectoryResult>? delayedDirectory;

  @override
  Future<GroupDirectoryResult> getGroups({
    String filter = '',
    String? type,
    GroupDirectoryOrder? order,
    bool ascending = true,
    int page = 0,
    String? username,
  }) async {
    directoryRequests.add((
      filter: filter,
      type: type,
      order: order,
      ascending: ascending,
      page: page,
      username: username,
    ));
    if (failDirectory) throw StateError('测试目录加载失败');
    if (filter == 'old') {
      return (delayedDirectory = Completer<GroupDirectoryResult>()).future;
    }
    return GroupDirectoryResult(
      groups: filter == 'empty'
          ? []
          : [
              for (
                var i = page * 15;
                i < (paginateDirectory ? (page == 0 ? 15 : 16) : 3);
                i++
              )
                UserGroupDetail(
                  group: TopicGroup(
                    id: i + 1,
                    name: 'group_$i',
                    userCount: 42 + i,
                  ),
                  displayName: filter.isEmpty ? '开发交流 $i' : '$filter $i',
                  canSeeMembers: true,
                  isMember: i == 0,
                  publicAdmission: i == 1,
                  allowMembershipRequests: i == 2,
                  bioExcerpt: '<p>交流应用开发、开源项目与日常使用经验。</p>',
                ),
            ],
      total: filter == 'empty'
          ? 0
          : paginateDirectory
          ? 16
          : 3,
      moreUrl: '/groups?page=${page + 1}',
      typeFilters: ['my', 'public'],
    );
  }

  bool canSeeMembers = true;
  bool failMembers = false;
  bool failRefresh = false;
  bool isMember = true;
  bool publicAdmission = false;
  bool publicExit = true;
  bool failGroup = false;
  bool failGroupAfterWrite = false;
  bool failWrite = false;
  bool failRequest = false;
  bool paginatePosts = false;
  bool failPosts = false;
  int joins = 0;
  int leaves = 0;
  int permissionRequests = 0;
  int groupRequests = 0;
  final reasons = <String>[];
  final sorts = <(GroupMemberOrder?, bool)>[];
  final postRequests = <(bool, DateTime?, int?)>[];
  final topicRequests = <(int, int?)>[];
  List<Topic> topics = [];
  Completer<GroupPostsPage>? delayedPosts;
  Completer<GroupMembersPage>? nextMembers;

  final memberRequests = <(String, int)>[];
  Completer<GroupMembersPage>? delayedSearch;

  @override
  Future<UserGroupDetail> getGroup(String name) async {
    groupRequests++;
    if (failGroup) throw StateError('测试用户组刷新失败');
    return UserGroupDetail(
      group: TopicGroup(id: 7, name: name, fullName: '开发者交流', userCount: 55),
      displayName: '开发者交流',
      canSeeMembers: canSeeMembers,
      isMember: isMember,
      publicAdmission: publicAdmission,
      publicExit: publicExit,
      allowMembershipRequests: true,
      requestTemplate: '我希望加入',
      messageable: true,
      bio: '<p>一起交流开发经验。<a href="/g/another">相关用户组</a></p>',
    );
  }

  @override
  Future<GroupMembersPage> getGroupMembers(
    String name, {
    String filter = '',
    int offset = 0,
    GroupMemberOrder? order,
    bool ascending = true,
  }) async {
    memberRequests.add((filter, offset));
    sorts.add((order, ascending));
    if (nextMembers != null) {
      final pending = nextMembers!;
      nextMembers = null;
      return pending.future;
    }
    if (filter == 'old') {
      return (delayedSearch = Completer<GroupMembersPage>()).future;
    }
    if (failMembers || (failRefresh && offset == 0)) {
      throw StateError('测试成员加载失败');
    }
    return GroupMembersPage(
      members: filter.isEmpty
          ? [
              for (var i = offset; i < (offset == 0 ? 50 : 55); i++)
                User(
                  id: i + 1,
                  username: 'member_$i',
                  name: '成员 $i',
                  trustLevel: 1,
                  lastSeenAt: DateTime.utc(2026, 11, 11, 12),
                  lastPostedAt: DateTime.utc(2026, 11, 11, 10),
                ),
            ]
          : [User(id: 100, username: filter, trustLevel: 1)],
      ownerIds: {1},
      joinedAt: {1: DateTime.utc(2025, 6, 1)},
      offset: offset,
      limit: 50,
    );
  }

  @override
  Future<List<Category>> getCategories() async => [await getCategory(42)];

  @override
  Future<GroupPostsPage> getGroupPosts(
    String name, {
    bool mentions = false,
    DateTime? before,
    int? categoryId,
  }) async {
    postRequests.add((mentions, before, categoryId));
    if (failPosts) throw StateError('测试活动分页失败');
    if (paginatePosts) {
      return GroupPostsPage(
        posts: [
          for (
            var i = before == null ? 0 : 20;
            i < (before == null ? 20 : 21);
            i++
          )
            GroupActivityPost(
              id: i + 1,
              topicId: 8,
              postNumber: i + 1,
              title: '帖子 $i',
              user: User(id: 1, username: 'alice', trustLevel: 1),
              createdAt: DateTime.utc(
                2026,
                11,
                11,
              ).subtract(Duration(minutes: i)),
            ),
        ],
      );
    }
    if (delayedPosts != null && !mentions) return delayedPosts!.future;
    return GroupPostsPage(
      posts: [
        GroupActivityPost(
          id: mentions ? 2 : 1,
          topicId: 8,
          postNumber: 4,
          title: mentions ? '提及用户组的讨论' : '用户组成员的帖子',
          user: User(id: 1, username: 'alice', trustLevel: 1),
          excerpt: '<p>讨论内容与开发经验</p>',
          createdAt: DateTime.utc(2026, 11, 11),
          categoryId: 42,
        ),
      ],
    );
  }

  @override
  Future<TopicListResponse> getGroupTopics(
    String name, {
    int page = 0,
    int? categoryId,
  }) async {
    topicRequests.add((page, categoryId));
    return TopicListResponse(topics: topics);
  }

  @override
  Future<List<GroupCategoryPermission>> getGroupPermissions(String name) async {
    permissionRequests++;
    return [GroupCategoryPermission(category: await getCategory(42), type: 1)];
  }

  @override
  Future<void> joinGroup(int id) async {
    joins++;
    if (failWrite) throw StateError('测试加入失败');
    isMember = true;
    if (failGroupAfterWrite) failGroup = true;
  }

  @override
  Future<void> leaveGroup(int id) async {
    leaves++;
    if (failWrite) throw StateError('测试离开失败');
    isMember = false;
    canSeeMembers = false;
    if (failGroupAfterWrite) failGroup = true;
  }

  @override
  Future<String?> requestGroupMembership(String name, String reason) async {
    reasons.add(reason);
    if (failRequest) throw StateError('测试申请失败');
    return null;
  }

  @override
  Future<Category> getCategory(int id) async => Category(
    id: id,
    name: '开发调优',
    color: '0088cc',
    textColor: 'ffffff',
    slug: 'develop',
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CurrentUser extends CurrentUserNotifier {
  _CurrentUser({required this.signedIn});
  final bool signedIn;
  final refreshes = <bool>[];
  final preservedStatuses = <bool>[];
  @override
  Future<void> refreshSilently({
    bool force = false,
    bool preserveStatus = false,
  }) async {
    refreshes.add(force);
    preservedStatuses.add(preserveStatus);
  }

  @override
  Future<User?> build() async =>
      signedIn ? User(id: 99, username: 'viewer', trustLevel: 1) : null;
  void setStatus(UserStatus? status) => state = AsyncData(
    state.value!.copyWith(status: status, clearStatus: status == null),
  );
  void signIn() =>
      state = AsyncData(User(id: 99, username: 'viewer', trustLevel: 1));
}

class _Summary extends UserSummaryNotifier {
  int refreshes = 0;
  @override
  Future<UserSummary?> build() async => null;
  @override
  Future<void> refresh() async => refreshes++;
}

class _Observer extends NavigatorObserver {
  Route<dynamic>? latest;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      latest = route;
}

Future<(BuildContext, _Observer)> _pump(
  WidgetTester tester,
  _Service service, {
  Widget? home,
  double width = 390,
  double textScale = 1,
  bool signedIn = true,
  String themeId = 'material',
  bool? dark,
}) async {
  tester.view.physicalSize = Size(width, 850);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final themeState = ThemeState(
    mode: FluxThemeMode.system,
    seedColor: FluxSwatches.blue,
    themeId: themeId,
  );
  final isDark = dark ?? width == 390;
  final resolved = ThemeResolver.resolve(
    spec: themeState.themeSpec,
    mode: FluxThemeMode.system,
    black: false,
    seed: themeState.seedColor,
    variant: themeState.schemeVariant,
  );
  final theme = buildAppTheme(
    isDark ? resolved.dark : resolved.light,
    isDark ? resolved.darkColors : resolved.lightColors,
    themeState.effectiveShapes,
    themeState,
    fullscreenSwipeBack: false,
    pageBackground: false,
    style: themeState.effectiveStyle,
  );
  final previewPrimaryFont = Platform.environment['GROUP_PREVIEW_PRIMARY_FONT'];
  if (_captureDir.isNotEmpty) {
    await tester.runAsync(() async {
      await loadPreviewCjkFont(family: 'GroupPreviewCjk');
      if (previewPrimaryFont != null) {
        final loader = FontLoader(theme.textTheme.bodyLarge!.fontFamily!);
        loader.addFont(
          Future.value(
            ByteData.sublistView(File(previewPrimaryFont).readAsBytesSync()),
          ),
        );
        await loader.load();
      }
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
    });
  }
  final observer = _Observer();
  late BuildContext context;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith(
          () => _CurrentUser(signedIn: signedIn),
        ),
        discourseServiceProvider.overrideWithValue(service),
        userSummaryProvider.overrideWith(_Summary.new),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          navigatorObservers: [observer],
          theme: _captureDir.isEmpty
              ? theme
              : theme.copyWith(
                  textTheme: theme.textTheme.apply(
                    fontFamily: previewPrimaryFont == null
                        ? 'GroupPreviewCjk'
                        : null,
                    fontFamilyFallback: const ['GroupPreviewCjk'],
                  ),
                ),
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: RepaintBoundary(
              key: const ValueKey('group-capture'),
              child: child!,
            ),
          ),
          home: Builder(
            builder: (value) {
              context = value;
              return home ?? const FluxScaffold();
            },
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (context, observer);
}

Future<void> _capture(WidgetTester tester, String name) async {
  if (_captureDir.isEmpty) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('group-capture')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    Directory(_captureDir).createSync(recursive: true);
    File('$_captureDir/$name.png')
        .writeAsBytesSync(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

void _expectSearchAlignment(WidgetTester tester, Finder field) {
  final shell = find.ancestor(of: field, matching: find.byType(FluxInputShell));
  final center = tester.getCenter(shell).dy;
  final searchIcon = find.descendant(
    of: field,
    matching: findAppIcon(AppIcons.magnifier),
  );
  final input = find.descendant(of: field, matching: find.byType(EditableText));
  final hint = tester.widget<FluxTextField>(field).decoration!.hintText!;
  expect(tester.getCenter(searchIcon).dy, closeTo(center, 0.5));
  final clearIcon = find.descendant(
    of: field,
    matching: findAppIcon(AppIcons.close),
  );
  if (clearIcon.evaluate().isNotEmpty) {
    expect(tester.getCenter(clearIcon).dy, closeTo(center, 0.5));
  }
  expect(tester.getCenter(input).dy, closeTo(center, 0.5));
  final placeholder = find.descendant(of: field, matching: find.text(hint));
  if (tester.widget<EditableText>(input).controller.text.isEmpty) {
    expect(tester.getCenter(placeholder).dy, closeTo(center, 0.5));
  } else {
    expect(placeholder, findsNothing);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(ThemeRegistry.loadBuiltins);
  for (final platform in [
    TargetPlatform.macOS,
    TargetPlatform.windows,
    TargetPlatform.linux,
  ]) {
    testWidgets('用户组搜索适配 ${platform.name} 的桌面密度', (tester) async {
      await _pump(
        tester,
        _Service(),
        home: const GroupsPage(),
        width: 1000,
        dark: true,
      );
      _expectSearchAlignment(tester, find.byType(FluxTextField));
      await tester.enterText(find.byType(FluxTextField), 'Flutter 用户组');
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      _expectSearchAlignment(tester, find.byType(FluxTextField));
      await tester.tap(find.byTooltip('清除'));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      _expectSearchAlignment(tester, find.byType(FluxTextField));
      await _capture(tester, 'directory-${platform.name}');

      await tester.tap(find.text('开发交流 0'));
      await tester.pumpAndSettle();
      _expectSearchAlignment(tester, find.byType(FluxTextField));
      await tester.enterText(find.byType(FluxTextField), 'alice');
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      _expectSearchAlignment(tester, find.byType(FluxTextField));
      await _capture(tester, 'group-${platform.name}');

      await tester.tap(find.text('活动'));
      await tester.pumpAndSettle();
      await tester.tap(findFluxButton(FluxButtonVariant.plain, '全部分类'));
      await tester.pumpAndSettle();
      _expectSearchAlignment(tester, find.byType(FluxTextField).last);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant({platform}));
  }

  for (final (id, dark, width) in [
    ('paper', false, 1000.0),
    ('minimal', true, 390.0),
    ('nord', false, 390.0),
  ]) {
    testWidgets('用户组目录与详情适配 $id 主题', (tester) async {
      final service = _Service();
      await _pump(
        tester,
        service,
        home: const GroupsPage(),
        themeId: id,
        dark: dark,
        width: width,
      );
      _expectSearchAlignment(tester, find.byType(FluxTextField));
      await _capture(tester, 'directory-$id');
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('开发交流 0'));
      await tester.pumpAndSettle();
      _expectSearchAlignment(tester, find.byType(FluxTextField));
      await _capture(tester, 'group-$id');
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('活动'));
      await tester.pumpAndSettle();
      await _capture(tester, 'activity-$id');
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('权限'));
      await tester.pumpAndSettle();
      await _capture(tester, 'permissions-$id');
      expect(tester.takeException(), isNull);
    });
  }

  for (final width in [320.0, 390.0, 1000.0]) {
    testWidgets('用户组目录 $width 布局与原生详情入口', (tester) async {
      final service = _Service();
      final (context, observer) = await _pump(
        tester,
        service,
        home: const GroupsPage(),
        width: width,
        textScale: width == 320 ? 2 : 1,
      );
      expect(find.text('共 3 个用户组'), findsOneWidget);
      expect(find.text('开发交流 0'), findsOneWidget);
      expect(find.text('已加入'), findsOneWidget);
      if (width == 1000) {
        expect(
          tester.getTopLeft(find.text('开发交流 0')).dy,
          tester.getTopLeft(find.text('开发交流 1')).dy,
        );
      } else {
        expect(
          tester.getTopLeft(find.text('开发交流 0')).dy,
          lessThan(tester.getTopLeft(find.text('开发交流 1')).dy),
        );
      }
      _expectSearchAlignment(tester, find.byType(FluxTextField));
      await _capture(tester, 'directory-$width');
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('开发交流 0'));
      final page = (observer.latest! as InteractionPageRoute).builder(
        context,
      ) as GroupPage;
      expect(page.name, 'group_0');
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      expect(service.directoryRequests.length, 2);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (width, scale, themeId) in [
    (390.0, 1.0, 'material'),
    (390.0, 1.0, 'terminal'),
    (1000.0, 1.0, 'material'),
    (320.0, 2.0, 'terminal'),
  ]) {
    testWidgets('我的身份标签对齐 $width/$scale/$themeId', (tester) async {
      final preloaded = PreloadedDataService();
      preloaded.debugSeed(siteSettings: {'enable_user_status': true});
      addTearDown(() => preloaded.debugSeed());
      final (context, _) = await _pump(
        tester,
        _Service(),
        home: const ProfilePage(),
        width: width,
        textScale: scale,
        themeId: themeId,
      );
      final currentUser = ProviderScope.containerOf(
        context,
      ).read(currentUserProvider.notifier) as _CurrentUser;
      for (final description in ['带娃中', '正在休息，稍后回复消息', '']) {
        currentUser.setStatus(
          UserStatus(description: description, emoji: 'baby'),
        );
        await tester.pumpAndSettle();
        final level = find.byKey(const ValueKey('my-profile-level'));
        final status = find.byKey(const ValueKey('my-profile-status'));
        final name = find.text('viewer');
        final username = find.text('@viewer');
        expect(
          tester.getCenter(level).dy,
          closeTo(tester.getCenter(name).dy, 0.5),
        );
        expect(tester.getTopLeft(username).dx, tester.getTopLeft(name).dx);
        expect(tester.getTopLeft(status).dx, tester.getTopLeft(name).dx);
        expect(
          tester.getTopLeft(status).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(username).dy),
        );
        expect(
          tester.getBottomRight(status).dx,
          lessThanOrEqualTo(
            tester.getTopLeft(find.byTooltip(context.l10n.login_qrShowCode)).dx,
          ),
        );
        expect(find.byTooltip('L1 基本用户'), findsOneWidget);
        if (description == '带娃中') {
          await _capture(tester, 'identity-$width-$scale-$themeId');
        }
        expect(tester.takeException(), isNull);
      }
      currentUser.setStatus(null);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('my-profile-status')));
      await tester.pumpAndSettle();
      expect(find.byType(StatusDialog), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('我的头像标题随滚动渐显，保持起始对齐并可点击回顶', (tester) async {
    await _pump(tester, _Service(), home: const ProfilePage());
    final scroll = tester
        .widget<ListView>(find.byType(ListView).first)
        .controller!;
    final bar = find.byType(FluxPageBar);
    final title = find.descendant(of: bar, matching: find.text('viewer'));
    double opacity() => tester
        .widget<Opacity>(
          find.ancestor(of: title, matching: find.byType(Opacity)).first,
        )
        .opacity;
    expect(title, findsNothing);
    scroll.jumpTo(80);
    await tester.pump();
    expect(opacity(), inExclusiveRange(0.0, 1.0));
    final left = tester.getTopLeft(title).dx;
    expect(left, lessThan(tester.getCenter(bar).dx / 2));
    scroll.jumpTo(120);
    await tester.pump();
    expect(opacity(), 1);
    expect(tester.getTopLeft(title).dx, left);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(scroll.offset, 0);
    expect(title, findsNothing);
  });

  testWidgets('我的工具中可以分别进入下载和浏览器起始页', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    final (context, _) = await _pump(
      tester,
      _Service(),
      home: const ProfilePage(),
    );
    final downloads = find.text('下载管理');
    final browser = find.text('网页浏览');
    await tester.scrollUntilVisible(
      downloads,
      420,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(downloads);
    await tester.pumpAndSettle();
    expect(find.text(context.l10n.myBrowser_downloadEmpty), findsOneWidget);
    await navigatorKey.currentState!.maybePop();
    await tester.pumpAndSettle();
    await tester.ensureVisible(browser);
    await tester.tap(browser);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('browser-start-search')), findsOneWidget);
    expect(find.byKey(const ValueKey('browser-tabs-button')), findsOneWidget);
    expect(downloads, findsNothing);
    await tester.tap(find.byTooltip(context.l10n.webview_minimize));
    await tester.pumpAndSettle();
    // 网页浏览入口只显示最小化数量，检查状态确实落在可重新打开的那一行。
    final entry = find.ancestor(of: browser, matching: find.byType(DirectoryRow));
    expect(entry, findsOneWidget);
    expect(
      find.descendant(
        of: entry,
        matching: find.text(context.l10n.webview_minimizedCount(1)),
      ),
      findsOneWidget,
    );
    await tester.ensureVisible(find.text(context.l10n.miniApp_title));
    await tester.pumpAndSettle();
    await _capture(tester, 'browser-profile-entry');
    await tester.ensureVisible(browser);
    await tester.tap(browser);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('browser-start-search')), findsOneWidget);
    await navigatorKey.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(downloads, findsOneWidget);
  });

  testWidgets('桌面我的工具打开浏览器即聚焦地址，回到社区后可继续上次的标签', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    final (context, _) = await _pump(
      tester,
      _Service(),
      home: const ProfilePage(),
      width: 1000,
    );
    final browser = find.text('网页浏览');
    await tester.scrollUntilVisible(
      browser,
      380,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(browser);
    await tester.pumpAndSettle();
    final address = find.byKey(const ValueKey('browser-address-input'));
    expect(tester.widget<FluxTextField>(address).focusNode!.hasFocus, isTrue);
    final back = find.text(context.l10n.webview_returnToCommunity);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(browser, findsOneWidget);
    await tester.tap(browser);
    await tester.pumpAndSettle();
    expect(back, findsOneWidget);
    expect(address, findsOneWidget);
    await tester.tap(back);
    await tester.pumpAndSettle();
  });

  for (final width in [390.0, 1000.0]) {
    testWidgets('我的 $width 原生编辑资料并刷新、进入用户组目录', (tester) async {
      final (context, observer) = await _pump(
        tester,
        _Service(),
        home: const ProfilePage(),
        width: width,
      );
      final container = ProviderScope.containerOf(context);
      final currentUser =
          container.read(currentUserProvider.notifier) as _CurrentUser;
      final summary = container.read(userSummaryProvider.notifier) as _Summary;
      await tester.tap(find.byTooltip('编辑资料'));
      final edit = (observer.latest! as InteractionPageRoute).builder(
        context,
      ) as ForumPreferencesPage;
      expect(edit.username, 'viewer');
      expect(edit.initialSection, ForumPreferenceSection.account);
      Navigator.of(context).pop('viewer');
      await tester.pumpAndSettle();
      expect(currentUser.refreshes, [true]);
      expect(currentUser.preservedStatuses, [true]);
      expect(summary.refreshes, 1);
      await tester.tap(find.byTooltip('编辑资料'));
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      expect(currentUser.refreshes, [true]);
      // 宽屏选项在右栏，窄屏复用同一社区入口。
      await tester.ensureVisible(find.text('用户组'));
      await tester.tap(find.text('用户组'));
      expect(
        (observer.latest! as InteractionPageRoute).builder(context),
        isA<GroupsPage>(),
      );
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('目录搜索忽略过期响应，筛选与排序刷新保持一致', (tester) async {
    final service = _Service();
    await _pump(tester, service, home: const GroupsPage(username: 'alice'));
    await tester.enterText(find.byType(FluxTextField), 'old');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.enterText(find.byType(FluxTextField), 'new');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    service.delayedDirectory!.complete(
      const GroupDirectoryResult(groups: [], total: 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('new 0'), findsOneWidget);
    await tester.tap(find.byTooltip('筛选用户组'));
    await tester.pumpAndSettle();
    expect(find.text('我管理的'), findsNothing);
    await tester.tap(find.widgetWithText(FluxCheckedMenuItem<String>, '我加入的'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('用户组排序'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(
        FluxCheckedMenuItem<({GroupDirectoryOrder? order})>,
        '成员数量',
      ),
    );
    await tester.pumpAndSettle();
    expect(service.directoryRequests.last.order, GroupDirectoryOrder.members);
    expect(service.directoryRequests.last.ascending, false);
    await tester.tap(find.byTooltip('降序'));
    await tester.pumpAndSettle();
    await tester
        .widget<FluxRefreshIndicator>(find.byType(FluxRefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(service.directoryRequests.last, (
      filter: 'new',
      type: 'my',
      order: GroupDirectoryOrder.members,
      ascending: true,
      page: 0,
      username: 'alice',
    ));
    expect(tester.takeException(), isNull);
  });

  testWidgets('目录按服务端分页，失败重试与刷新保留已有内容', (tester) async {
    final service = _Service()..paginateDirectory = true;
    await _pump(tester, service, home: const GroupsPage());
    final scrollable = find.descendant(
      of: find.byType(CustomScrollView),
      matching: find.byType(Scrollable),
    );
    service.failDirectory = true;
    await tester.scrollUntilVisible(
      find.byType(PagedListFooter),
      400,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    expect(service.directoryRequests.last.page, 1);
    expect(
      tester
          .widget<PagedListFooter>(find.byType(PagedListFooter))
          .isLoadMoreFailed,
      true,
    );
    service.failDirectory = false;
    tester.widget<PagedListFooter>(find.byType(PagedListFooter)).onRetry();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byType(PagedListFooter),
      400,
      scrollable: scrollable,
    );
    expect(
      tester.widget<PagedListFooter>(find.byType(PagedListFooter)).hasMore,
      false,
    );
    expect(service.directoryRequests.map((request) => request.page), [0, 1, 1]);
    service.failDirectory = true;
    await tester
        .widget<FluxRefreshIndicator>(find.byType(FluxRefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    service.failDirectory = false;
    tester.widget<PagedListFooter>(find.byType(PagedListFooter)).onRetry();
    await tester.pumpAndSettle();
    expect(service.directoryRequests.last.page, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('目录空态、错误重试与详情页目录入口', (tester) async {
    final service = _Service()..failDirectory = true;
    final (context, observer) = await _pump(
      tester,
      service,
      home: const GroupsPage(),
    );
    expect(find.text('重试'), findsOneWidget);
    service.failDirectory = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FluxTextField), 'empty');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('没有找到用户组'), findsOneWidget);
    await launchContentLink(context, '/g/team');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('全部用户组'));
    expect(
      (observer.latest! as InteractionPageRoute).builder(context),
      isA<GroupsPage>(),
    );
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('正文目录链接与深链保留搜索和筛选参数', (tester) async {
    final service = _Service();
    final (context, observer) = await _pump(tester, service);
    const url =
        '/groups?filter=dev&type=my&order=user_count&asc=false&username=alice';
    await launchContentLink(context, url);
    final page = (observer.latest! as InteractionPageRoute).builder(
      context,
    ) as GroupsPage;
    expect(page.initialFilter, 'dev');
    expect(page.initialType, 'my');
    expect(page.initialOrder, GroupDirectoryOrder.members);
    expect(page.initialAscending, false);
    expect(page.username, 'alice');
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    DeepLinkService.instance.updateContext(context);
    DeepLinkService.instance.handleUri(Uri.parse('https://linux.do$url'));
    await tester.pumpAndSettle();
    expect(find.byType(GroupsPage), findsOneWidget);
    expect(service.directoryRequests.last.username, 'alice');
    expect(service.directoryRequests.last.filter, 'dev');
    DeepLinkService.instance.dispose();
  });

  for (final width in [390.0, 759.0, 760.0, 1000.0, 1440.0]) {
    testWidgets('详情 $width 各区域共用边界，表头与成员列对齐', (tester) async {
      final service = _Service()
        ..topics = TopicListResponse.fromJson({
          'users': [
            {
              'id': 1,
              'username': 'alice',
              'avatar_template': '/user_avatar/linux.do/alice/{size}/1.png',
            },
          ],
          'topic_list': {
            'topics': [
              {
                'id': 1101,
                'title': '分享一个开源工具，交流跨平台应用的开发经验',
                'slug': 'development',
                'category_id': 42,
                'posts_count': 19,
                'reply_count': 18,
                'views': 320,
                'like_count': 27,
                'created_at': '2026-11-11T08:00:00Z',
                'last_posted_at': '2026-11-11T09:00:00Z',
                'tags': ['开源'],
                'posters': [
                  {'user_id': 1, 'extras': 'latest'},
                ],
              },
            ],
          },
        }).topics;
      await _pump(
        tester,
        service,
        width: width,
        dark: width == 1440 ? true : null,
        home: const GroupPage(name: 'team'),
      );
      final frameWidth = width > 1080 ? 1080.0 : width;
      final frameLeft = (width - frameWidth) / 2;
      final contentLeft = frameLeft + 24;
      final contentRight = frameLeft + frameWidth - 24;
      void expectContentEdges(Finder finder) {
        final rect = tester.getRect(finder);
        expect(rect.left, closeTo(contentLeft, 0.01));
        expect(rect.right, closeTo(contentRight, 0.01));
      }

      expect(tester.getRect(find.byType(FluxPageBar)).left, frameLeft);
      expect(tester.getSize(find.byType(FluxPageBar)).width, frameWidth);
      expectContentEdges(find.byType(CustomScrollView));
      expectContentEdges(find.byType(FluxTabBar));
      expectContentEdges(find.byType(GroupMemberTile).first);
      expect(tester.getRect(find.byType(GroupAvatar)).left, contentLeft);
      expect(tester.getRect(find.byType(FluxInputShell)).left, contentLeft);
      expect(
        tester
            .getRect(find.byType(FluxMenuButton<({GroupMemberOrder? order})>))
            .right,
        contentRight,
      );
      expect(find.byTooltip('切换用户组'), findsNothing);

      final table = find.byType(GroupMemberColumns);
      final member = find.byType(GroupMemberTile).first;
      final item = find.descendant(
        of: member,
        matching: find.byType(FluxListItem),
      );
      final start = tester.widget<FluxListItem>(item).dividerInsets.start;
      if (width >= 760) {
        expect(
          start,
          tester.getTopLeft(find.text('@member_0')).dx - contentLeft,
        );
        final headers = find.descendant(
          of: table.first,
          matching: findFluxButton(FluxButtonVariant.plain),
        );
        expect(headers, findsNWidgets(4));
        final dates = find.descendant(
          of: find.byType(GroupMemberTile).first,
          matching: find.byType(RelativeTimeText),
        );
        expect(dates, findsNWidgets(3));
        for (var index = 1; index < 4; index++) {
          final heading = headers.at(index);
          final headingText = find.descendant(
            of: heading,
            matching: find.byType(Text),
          );
          expect(
            tester.getRect(headingText).left,
            closeTo(tester.getRect(dates.at(index - 1)).left, 0.01),
          );
          expect(
            tester.getRect(heading).left -
                tester.getRect(headers.at(index - 1)).right,
            greaterThanOrEqualTo(15.99),
          );
          expect(
            tester.getRect(headingText).left - tester.getRect(heading).left,
            greaterThanOrEqualTo(7.99),
          );
        }
        await tester.tap(headers.at(1));
        await tester.pumpAndSettle();
        expect(service.sorts.last, (GroupMemberOrder.joined, false));
        expect(
          tester
              .getRect(
                find.ancestor(
                  of: find.byTooltip('降序'),
                  matching: find.byType(FluxIconButton),
                ),
              )
              .right,
          contentRight,
        );
        final mouse = await tester.createGesture(
          kind: ui.PointerDeviceKind.mouse,
        );
        await mouse.addPointer(location: tester.getCenter(headers.at(1)));
        await tester.pumpAndSettle();
        await _capture(tester, 'aligned-members-hover-$width');
        await mouse.removePointer();
        await tester.pumpAndSettle();
      } else {
        expect(table, findsNothing);
        expect(start, FluxListGroup.defaultDividerInsets.start);
      }
      await _capture(tester, 'aligned-members-$width');

      await tester.tap(find.text('活动'));
      await tester.pumpAndSettle();
      final postBounds = tester.getRect(find.byType(GroupPostTile));
      expectContentEdges(find.byType(ActivityCardHeader));
      expect(
        tester.getRect(find.byType(FluxButtonGroup<GroupActivityFilter>)).left,
        contentLeft,
      );
      await _capture(tester, 'aligned-activity-$width');

      await tester.tap(find.text('提及'));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byType(GroupPostTile)).left, postBounds.left);
      expectContentEdges(find.byType(ActivityCardHeader));

      await tester.tap(find.text('话题'));
      await tester.pumpAndSettle();
      final topicCard = find.byType(PaintedTopicCard);
      expect(find.byType(CompactTopicCard), findsNothing);
      final card = tester.widget<PaintedTopicCard>(topicCard);
      final bounds = tester.getRect(topicCard);
      expect(bounds.left, postBounds.left);
      expect(bounds.right, postBounds.right);
      expect(card.layout.appearance.continuous, isFalse);
      expect(card.layout.appearance.gap, 6);
      expect(bounds.left, frameLeft + 12);
      expect(bounds.left + card.layout.titleOffset.dx, contentLeft);
      expect(
        bounds.right - card.layout.appearance.horizontalPadding,
        contentRight,
      );
      expect(card.layout.layoutWidth, bounds.width);
      expect(card.layout.semanticsLabel, contains(service.topics.single.title));
      expect(card.layout.semanticsLabel, contains('alice'));
      expect(card.layout.avatarRect.isEmpty, isFalse);
      expect(card.layout.author, isNotNull);
      expect(card.layout.time, isNotNull);
      expect(card.layout.catTags, isNotNull);
      expect(card.layout.statsIcons.length, width >= 759 ? 3 : 2);
      expect(card.onTap, isNotNull);
      expect(card.onLongPress, isNotNull);
      await _capture(tester, 'aligned-topics-$width');

      await tester.tap(find.text('权限'));
      await tester.pumpAndSettle();
      expectContentEdges(find.byType(GroupPermissionTile));
      await _capture(tester, 'aligned-permissions-$width');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('手机群组话题卡片保留赞和回复，标题与资料和筛选对齐', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    final service = _Service()
      ..topics = [
        Topic(
          id: 1102,
          title: '群组话题',
          slug: 'group-topic',
          categoryId: '42',
          postsCount: 4,
          replyCount: 3,
          views: 100,
          likeCount: 8,
        ),
      ];
    await _pump(
      tester,
      service,
      width: 380,
      home: const GroupPage(
        name: 'team',
        initialSection: GroupSection.activity,
        initialActivityFilter: GroupActivityFilter.topics,
      ),
    );
    expect(tester.getTopLeft(find.byType(GroupAvatar)).dx, 24);
    final filter = find.byType(FluxButtonGroup<GroupActivityFilter>);
    expect(tester.getTopLeft(filter).dx, 24);
    final row = find.byType(PaintedTopicCard);
    final layout = tester.widget<PaintedTopicCard>(row).layout;
    expect(tester.getTopLeft(row).dx + layout.titleOffset.dx, 24);
    expect(layout.layoutWidth, 380 - 2 * 12);
    expect(layout.statsIcons, hasLength(2));
  });

  testWidgets('详情顶栏保留状态栏安全区和返回操作', (tester) async {
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    final (context, _) = await _pump(tester, _Service());
    unawaited(
      Navigator.of(context).push(
        InteractionPageRoute(builder: (_) => const GroupPage(name: 'team')),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byType(FluxPageBar)).height,
      FluxPageBar.standardHeight + 24,
    );
    expect(
      tester.getRect(find.byType(AppBackButton)).top,
      greaterThanOrEqualTo(24),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.byType(AppBackButton));
    await tester.pumpAndSettle();
    expect(find.byType(GroupPage), findsNothing);
  });

  for (final width in [320.0, 390.0, 1000.0]) {
    testWidgets('用户组 $width 搜索、成员权限和原生资料跳转', (tester) async {
      final service = _Service();
      final (context, observer) = await _pump(
        tester,
        service,
        home: const GroupPage(name: 'team'),
        width: width,
        textScale: width == 320 ? 2 : 1,
      );
      expect(find.text('开发者交流'), findsOneWidget);
      expect(find.byTooltip('组管理员'), findsOneWidget);
      expect(tester.takeException(), isNull);
      _expectSearchAlignment(tester, find.byType(FluxTextField));
      await _capture(tester, 'group-$width');

      await tester.enterText(find.byType(FluxTextField), 'old');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.enterText(find.byType(FluxTextField), 'alice');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      service.delayedSearch!.complete(
        const GroupMembersPage(members: [], ownerIds: {}, offset: 0, limit: 50),
      );
      await tester.pumpAndSettle();
      expect(find.text('@alice'), findsOneWidget);
      _expectSearchAlignment(tester, find.byType(FluxTextField));
      expect(service.memberRequests, [('', 0), ('old', 0), ('alice', 0)]);
      await tester.ensureVisible(find.text('@alice'));
      await tester.tap(find.text('@alice'));
      final route = observer.latest! as InteractionPageRoute;
      expect((route.builder(context) as UserProfilePage).username, 'alice');
      Navigator.of(context).pop();
      await tester.pumpAndSettle();

      service.canSeeMembers = false;
      await tester
          .widget<FluxRefreshIndicator>(find.byType(FluxRefreshIndicator))
          .onRefresh();
      await tester.pumpAndSettle();
      expect(find.text('此用户组的成员列表不可见'), findsOneWidget);
      expect(service.memberRequests.length, 3);
      expect(tester.takeException(), isNull);
    });
  }

  for (final width in [320.0, 390.0, 1000.0]) {
    testWidgets('活动与权限 $width 布局', (tester) async {
      await _pump(
        tester,
        _Service(),
        width: width,
        textScale: width == 320 ? 2 : 1,
        home: const GroupPage(
          name: 'team',
          initialSection: GroupSection.activity,
        ),
      );
      await _capture(tester, 'activity-$width');
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('权限'));
      await tester.tap(find.text('权限'));
      await tester.pumpAndSettle();
      await _capture(tester, 'permissions-$width');
      expect(find.text('查看、回复和创建话题'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('活动分页失败重试保留游标，刷新从第一页开始', (tester) async {
    final service = _Service()..paginatePosts = true;
    await _pump(
      tester,
      service,
      home: const GroupPage(
        name: 'team',
        initialSection: GroupSection.activity,
      ),
    );
    service.failPosts = true;
    final scroll = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    scroll.jumpTo(scroll.maxScrollExtent);
    await tester.pumpAndSettle();
    final expectedCursor = DateTime.utc(
      2026,
      11,
      11,
    ).subtract(const Duration(minutes: 19));
    expect(service.postRequests.last.$2, expectedCursor);
    expect(
      tester
          .widget<PagedListFooter>(find.byType(PagedListFooter))
          .isLoadMoreFailed,
      true,
    );
    service.failPosts = false;
    tester.widget<PagedListFooter>(find.byType(PagedListFooter)).onRetry();
    await tester.pumpAndSettle();
    expect(service.postRequests.last.$2, expectedCursor);
    await tester.scrollUntilVisible(
      find.byType(PagedListFooter),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      tester.widget<PagedListFooter>(find.byType(PagedListFooter)).hasMore,
      false,
    );
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    await tester
        .widget<FluxRefreshIndicator>(find.byType(FluxRefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(service.postRequests.last.$2, isNull);
    expect(service.memberRequests, isEmpty);
  });

  testWidgets('成员不可见仍可离开和查看分类权限', (tester) async {
    final service = _Service()..canSeeMembers = false;
    final (context, observer) = await _pump(
      tester,
      service,
      home: const GroupPage(name: 'team'),
    );
    expect(find.text('离开用户组'), findsOneWidget);
    expect(find.text('此用户组的成员列表不可见'), findsOneWidget);
    expect(service.memberRequests, isEmpty);
    await _capture(tester, 'members-hidden');
    await tester.tap(find.text('活动'));
    await tester.pumpAndSettle();
    expect(find.text('您无权查看这个用户组的活动'), findsOneWidget);
    expect(service.postRequests, isEmpty);
    await tester.tap(find.text('权限'));
    await tester.pumpAndSettle();
    expect(find.text('查看、回复和创建话题'), findsOneWidget);
    expect(service.permissionRequests, 1);
    await tester
        .widget<FluxRefreshIndicator>(find.byType(FluxRefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(service.permissionRequests, 2);
    await tester.tap(find.text('开发调优'));
    // 首次获取分类需要先构建加载弹层，完成后才会推入分类页。
    await tester.pump();
    expect(
      ((observer.latest! as InteractionPageRoute).builder(
        context,
      ) as CategoryTopicsPage).category.id,
      42,
    );
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('活动筛选、当前标签刷新和分类筛选', (tester) async {
    final service = _Service();
    await _pump(
      tester,
      service,
      home: const GroupPage(
        name: 'team',
        initialSection: GroupSection.activity,
      ),
    );
    expect(service.memberRequests, isEmpty);
    expect(find.text('用户组成员的帖子'), findsOneWidget);
    await tester.tap(find.text('提及'));
    await tester.pumpAndSettle();
    expect(find.text('提及用户组的讨论'), findsOneWidget);
    await tester
        .widget<FluxRefreshIndicator>(find.byType(FluxRefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(service.postRequests.map((item) => item.$1), [false, true, true]);
    expect(service.memberRequests, isEmpty);
    final filterIcon = findAppIcon(AppIcons.filter);
    expect(tester.widget<AppIcon>(filterIcon).fill, 0);
    await tester.tap(findFluxButton(FluxButtonVariant.plain, '全部分类'));
    await tester.pumpAndSettle();
    final picker = find.byType(CategorySelectionSheet);
    expect(picker, findsOneWidget);
    _expectSearchAlignment(tester, find.byType(FluxTextField).last);
    await _capture(tester, 'category-filter');
    // 浏览筛选包含服务端返回的可读分类，无需具备发帖权限。
    expect((await service.getCategory(42)).canCreateTopic, false);
    await tester.enterText(find.byType(FluxTextField).last, '开发');
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: picker, matching: find.text('开发调优')));
    await tester.pumpAndSettle();
    expect(service.postRequests.last.$3, 42);
    expect(tester.widget<AppIcon>(filterIcon).fill, 1);
    await tester.tap(find.text('话题'));
    await tester.pumpAndSettle();
    expect(service.topicRequests, [(0, 42)]);
    expect(find.text('暂无活动'), findsOneWidget);

    await tester.tap(findFluxButton(FluxButtonVariant.plain, '开发调优'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<CategorySelectionSheet>(picker).selectedCategory?.id,
      42,
    );
    await tester.tap(
      find.descendant(of: picker, matching: findAppIcon(AppIcons.close)),
    );
    await tester.pumpAndSettle();
    expect(service.topicRequests, [(0, 42)]);

    await tester.tap(findFluxButton(FluxButtonVariant.plain, '开发调优'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: picker, matching: find.text('全部分类')));
    await tester.pumpAndSettle();
    expect(service.topicRequests, [(0, 42), (0, null)]);
    expect(findFluxButton(FluxButtonVariant.plain, '全部分类'), findsOneWidget);
    expect(tester.widget<AppIcon>(filterIcon).fill, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('公共发帖分类选择保留权限过滤与 Category 返回值', (tester) async {
    final service = _Service();
    final readOnly = await service.getCategory(42);
    final child = Category(
      id: 43,
      name: '可发帖子分类',
      color: '0088cc',
      textColor: 'ffffff',
      slug: 'child',
      parentCategoryId: readOnly.id,
      permission: 1,
    );
    final (context, _) = await _pump(tester, service);
    final selected = showAppBottomSheet<Category>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: FluxSwatches.transparent,
      builder: (_) => CategorySelectionSheet(categories: [readOnly, child]),
    );
    await tester.pumpAndSettle();
    expect(find.text('开发调优'), findsNothing);
    expect(find.text('全部分类'), findsNothing);
    expect(find.text('可发帖子分类'), findsOneWidget);
    await tester.tap(find.text('可发帖子分类'));
    await tester.pumpAndSettle();
    expect(await selected, same(child));
    expect(tester.takeException(), isNull);
  });

  testWidgets('迟到的帖子响应不会覆盖已选择的提及', (tester) async {
    final pending = Completer<GroupPostsPage>();
    final service = _Service()..delayedPosts = pending;
    await _pump(tester, service, home: const GroupPage(name: 'team'));
    await tester.tap(find.text('活动'));
    await tester.pump();
    await tester.tap(find.text('提及'));
    await tester.pumpAndSettle();
    pending.complete(const GroupPostsPage(posts: []));
    await tester.pumpAndSettle();
    expect(find.text('提及用户组的讨论'), findsOneWidget);
  });

  testWidgets('刷新期间切换标签仍会加载所选内容', (tester) async {
    final service = _Service();
    await _pump(tester, service, home: const GroupPage(name: 'team'));
    final pending = Completer<GroupMembersPage>();
    service.nextMembers = pending;
    final refreshing = tester
        .widget<FluxRefreshIndicator>(find.byType(FluxRefreshIndicator))
        .onRefresh();
    await tester.pump();
    await tester.tap(find.text('权限'));
    await tester.pump();
    pending.complete(
      const GroupMembersPage(members: [], ownerIds: {}, offset: 0, limit: 50),
    );
    await refreshing;
    await tester.pumpAndSettle();
    expect(service.permissionRequests, 1);
    expect(find.text('查看、回复和创建话题'), findsOneWidget);
  });

  testWidgets('离开确认可取消，成功后即使刷新失败也更新成员状态', (tester) async {
    final service = _Service()..failGroupAfterWrite = true;
    await _pump(tester, service, home: const GroupPage(name: 'team'));
    await tester.tap(find.text('离开用户组'));
    await tester.pumpAndSettle();
    expect(find.byType(FluxAlertDialog), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(service.leaves, 0);
    await tester.tap(find.text('离开用户组'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(FluxAlertDialog),
        matching: findFluxButton(FluxButtonVariant.filled, '离开用户组'),
      ),
    );
    await tester.pumpAndSettle();
    expect(service.leaves, 1);
    expect(find.text('离开用户组'), findsNothing);
    expect(find.text('申请加入'), findsOneWidget);
    expect(find.text('@member_0'), findsNothing);
  });

  testWidgets('登录前点击加入，登录后已是成员时不反向离开', (tester) async {
    final service = _Service()
      ..isMember = false
      ..publicAdmission = true;
    final (context, _) = await _pump(
      tester,
      service,
      signedIn: false,
      home: const GroupPage(name: 'team'),
    );
    await tester.tap(find.text('加入用户组'));
    service.isMember = true;
    (ProviderScope.containerOf(
      context,
    ).read(currentUserProvider.notifier) as _CurrentUser).signIn();
    Navigator.of(context).pop(true);
    await tester.pumpAndSettle();
    expect(service.joins, 0);
    expect(service.leaves, 0);
    expect(find.text('已加入'), findsOneWidget);
    expect(find.text('离开用户组'), findsOneWidget);
  });

  testWidgets('加入失败保留操作，成功后提供退出', (tester) async {
    final service = _Service()
      ..isMember = false
      ..publicAdmission = true
      ..failWrite = true;
    await _pump(tester, service, home: const GroupPage(name: 'team'));
    await tester.tap(find.text('加入用户组'));
    await tester.pumpAndSettle();
    expect(find.text('加入用户组'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    service.failWrite = false;
    await tester.tap(find.text('加入用户组'));
    await tester.pumpAndSettle();
    expect(service.joins, 2);
    expect(find.text('离开用户组'), findsOneWidget);
  });

  testWidgets('申请模板、失败保留输入与成功禁用重复提交', (tester) async {
    final service = _Service()
      ..isMember = false
      ..failRequest = true;
    await _pump(tester, service, home: const GroupPage(name: 'team'));
    await tester.tap(find.text('申请加入'));
    await tester.pumpAndSettle();
    final input = find.descendant(
      of: find.byType(FluxAlertDialog),
      matching: find.byType(FluxTextField),
    );
    expect(tester.widget<FluxTextField>(input).controller!.text, '我希望加入');
    await tester.enterText(input, '希望交流 Flutter 开发经验');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<FluxTextField>(input).controller!.text,
      '希望交流 Flutter 开发经验',
    );
    service.failRequest = false;
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(service.reasons, ['希望交流 Flutter 开发经验', '希望交流 Flutter 开发经验']);
    expect(find.byType(FluxAlertDialog), findsNothing);
    expect(
      tester
          .widget<FluxButton>(findFluxButton(FluxButtonVariant.filled, '申请已发送'))
          .onPressed,
      isNull,
    );
  });

  testWidgets('成员排序与升降序切换', (tester) async {
    final service = _Service();
    await _pump(tester, service, home: const GroupPage(name: 'team'));
    await tester.ensureVisible(find.byTooltip('成员排序'));
    await tester.tap(find.byTooltip('成员排序'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(
        FluxCheckedMenuItem<({GroupMemberOrder? order})>,
        '加入时间',
      ),
    );
    await tester.pumpAndSettle();
    expect(service.sorts.last, (GroupMemberOrder.joined, false));
    await tester.tap(find.byTooltip('降序'));
    await tester.pumpAndSettle();
    expect(service.sorts.last, (GroupMemberOrder.joined, true));
    expect(find.byTooltip('切换用户组'), findsNothing);
  });

  testWidgets('分页失败可重试，末页刷新失败会重试第一页', (tester) async {
    final service = _Service();
    await _pump(tester, service, home: const GroupPage(name: 'team'));
    final scrollable = find.byType(Scrollable).first;
    final scrollState = tester.state<ScrollableState>(scrollable);
    service.failMembers = true;
    scrollState.position.jumpTo(scrollState.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(service.memberRequests.last, ('', 50));
    expect(
      tester
          .widget<PagedListFooter>(find.byType(PagedListFooter))
          .isLoadMoreFailed,
      true,
    );
    service.failMembers = false;
    tester.widget<PagedListFooter>(find.byType(PagedListFooter)).onRetry();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byType(PagedListFooter),
      300,
      scrollable: scrollable,
    );
    expect(
      tester.widget<PagedListFooter>(find.byType(PagedListFooter)).hasMore,
      false,
    );
    service.failRefresh = true;
    await tester
        .widget<FluxRefreshIndicator>(find.byType(FluxRefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    service.failRefresh = false;
    final requestsBeforeRetry = service.memberRequests.length;
    tester.widget<PagedListFooter>(find.byType(PagedListFooter)).onRetry();
    await tester.pumpAndSettle();
    expect(service.memberRequests[requestsBeforeRetry], ('', 0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('正文用户组链接与提及、外部深链都进入原生页面', (tester) async {
    final service = _Service();
    final (context, observer) = await _pump(tester, service);
    for (final url in [
      '/g/team',
      'https://linux.do/groups/team/members',
      '//linux.do/g/team',
      '/g/team/activity/mentions?category_id=42',
      '/groups/team/permissions',
    ]) {
      await launchContentLink(context, url);
      final page = (observer.latest! as InteractionPageRoute).builder(
        context,
      ) as GroupPage;
      if (url.contains('/activity/')) {
        expect(page.initialSection, GroupSection.activity);
        expect(page.initialActivityFilter, GroupActivityFilter.mentions);
        expect(page.initialCategoryId, 42);
      }
      if (url.endsWith('/permissions')) {
        expect(page.initialSection, GroupSection.permissions);
      }
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
    }
    FluxdoRenderCallbacks.generic(heroTagNamespace: 'test')
        .mentionTapHandler(context, 'team', '/g/team');
    await tester.pumpAndSettle();
    expect(find.byType(GroupPage), findsOneWidget);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    DeepLinkService.instance.updateContext(context);
    DeepLinkService.instance.handleUri(
      Uri.parse('https://linux.do/g/team/activity/topics?category_id=42'),
    );
    await tester.pumpAndSettle();
    expect(find.byType(GroupPage), findsOneWidget);
    final deepPage = tester.widget<GroupPage>(find.byType(GroupPage));
    expect(deepPage.initialSection, GroupSection.activity);
    expect(deepPage.initialActivityFilter, GroupActivityFilter.topics);
    expect(service.topicRequests.last.$2, 42);
    DeepLinkService.instance.dispose();
    expect(isInternalUrlString('//example.com/g/team'), false);
  });

  testWidgets('概览与独立正文的分类链接均可打开现有分类页', (tester) async {
    final (context, observer) = await _pump(tester, _Service());
    final opening = openCategoryPage(context, 42, useWorkspace: false);
    await tester.pump();
    await opening;
    expect(
      ((observer.latest! as InteractionPageRoute).builder(
        context,
      ) as CategoryTopicsPage).category.id,
      42,
    );
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    await launchContentLink(context, '/c/parent/develop/42');
    expect(
      ((observer.latest! as InteractionPageRoute).builder(
        context,
      ) as CategoryTopicsPage).category.slug,
      'develop',
    );
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
  });
}
