import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart'
    show CachingAssetBundle, LogicalKeyboardKey, SystemChannels, rootBundle;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/about_page.dart';
import 'package:fluxdo/pages/update_release_notes_page.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/app_logger.dart';
import 'package:fluxdo/services/cf_challenge_logger.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/update_service.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/widgets/about/about_contributors.dart';
import 'package:fluxdo/widgets/about/about_header.dart';
import 'package:fluxdo/widgets/update_release_notes.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show ListNode;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/preview_fonts.dart';

const _out = String.fromEnvironment('FLUX_LIST_PREVIEW_DIR');

class _ReleaseNotes extends CachingAssetBundle {
  _ReleaseNotes(this.text);

  final String? text;

  @override
  Future<ByteData> load(String key) => rootBundle.load(key);

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    if (key != 'CHANGELOG.md') return rootBundle.loadString(key, cache: cache);
    return text ?? (throw StateError('发布日志不可用'));
  }
}

class _Updates extends UpdateService {
  final requests = <Completer<UpdateInfo>>[];

  @override
  Future<UpdateInfo> checkForUpdate({bool useCache = false}) {
    expect(useCache, isFalse);
    final request = Completer<UpdateInfo>();
    requests.add(request);
    return request.future;
  }
}

UpdateInfo _release({
  bool available = true,
  String notes = '- **修复** 显示异常',
  String version = '1.1.0-beta.1',
}) => UpdateInfo(
  currentVersion: '1.0.0',
  remoteVersion: available ? version : '1.0.0',
  releaseUrl: 'https://github.com/Lingyan000/fluxdo/releases',
  releaseNotes: notes,
  hasUpdate: available,
);

void main() {
  Future<GlobalKey> pumpAbout(
    WidgetTester tester, {
    UpdateService? updateService,
    bool developer = false,
    bool highContrast = false,
    bool desktop = false,
    bool motion = false,
    String version = '1.0.0',
    SurfaceStyle surfaces = SurfaceStyle.filled,
    String? notes = '',
    Size size = const Size(390, 1200),
  }) async {
    SharedPreferences.setMockInitialValues({
      'developer_mode': developer,
      'check_beta_updates': true,
    });
    PackageInfo.setMockInitialValues(
      appName: 'FluxDO',
      packageName: 'fluxdo',
      version: version,
      buildNumber: '1',
      buildSignature: '',
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    const seed = FluxSwatches.blue;
    var theme = buildAppTheme(
      buildSeedPalette(seedColor: seed, brightness: Brightness.dark),
      AppColors.material(Brightness.dark),
      UiShapes.standard,
      const ThemeState(mode: FluxThemeMode.dark, seedColor: seed),
      fullscreenSwipeBack: false,
      pageBackground: false,
      style: ThemeStyle(surfaces: surfaces),
    );
    if (desktop) {
      theme = theme.copyWith(
        platform: TargetPlatform.windows,
        density: FluxDensity.compact,
      );
    }
    if (_out.isNotEmpty) {
      await tester.runAsync(() => loadPreviewCjkFont(family: 'Preview'));
      theme = theme.copyWith(
        textTheme: theme.textTheme.apply(fontFamily: 'Preview'),
      );
    }
    final key = GlobalKey();
    final bundle = _ReleaseNotes(notes);
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            debugShowCheckedModeBanner: false,
            theme: theme,
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: !motion,
                highContrast: highContrast,
              ),
              child: DefaultAssetBundle(bundle: bundle, child: child!),
            ),
            home: AboutPage(updateService: updateService),
          ),
        ),
      ),
    );
    if (motion) {
      await tester.pump();
    } else {
      await tester.pumpAndSettle();
    }
    return key;
  }

  Future<void> openContributors(WidgetTester tester) async {
    final l = tester.element(find.byType(AboutPage)).l10n;
    final entrance = find.descendant(
      of: find.byType(AboutHeader),
      matching: find.text(l.about_contributors),
    );
    expect(entrance, findsOneWidget);
    expect(find.byType(AboutContributors), findsNothing);
    await tester.tap(entrance);
    await tester.pumpAndSettle();
    expect(find.byType(AboutContributors), findsOneWidget);
  }

  testWidgets('桌面横幅与三组设置同屏，键盘可独立复制版本并检查更新', (tester) async {
    final service = _Updates();
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await pumpAbout(
      tester,
      desktop: true,
      size: const Size(740, 740),
      updateService: service,
    );
    final l = tester.element(find.byType(AboutPage)).l10n;
    final scroll = tester.widget<AboutHeader>(find.byType(AboutHeader)).scroll;
    final check = find.text(l.about_checkUpdate);
    expect(
      tester.widget<FluxPageBar>(find.byType(FluxPageBar)).centerTitle,
      isFalse,
    );
    expect(scroll.position.maxScrollExtent, 0);
    expect(find.byType(FluxListGroup), findsNWidgets(3));
    expect(find.text(l.about_diagnostics).hitTestable(), findsOneWidget);
    expect(
      tester.getCenter(check).dx,
      greaterThan(tester.getTopRight(find.text('FluxDO')).dx),
    );
    final copy = find.byWidgetPredicate(
      (w) => w is FluxIconButton && w.label == l.common_copy,
    );
    expect(copy.hitTestable(), findsOneWidget);
    Focus.of(tester.element(find.text('v1.0.0'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(copied, 'v1.0.0');
    expect(find.text(l.about_developerMode), findsNothing);
    await tester.tap(check);
    service.requests.single.complete(_release());
    await tester.pumpAndSettle();
    expect(find.text(l.update_now).hitTestable(), findsOneWidget);
    expect(find.text(l.update_changelog).hitTestable(), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets('桌面横幅的头像从左侧交替融入，不遮挡版本与字标', (tester) async {
    await pumpAbout(
      tester,
      desktop: true,
      motion: true,
      size: const Size(740, 740),
      notes: '- 更新 by @alpha\n- 更新 by @beta',
    );
    for (final name in ['alpha', 'beta']) {
      await tester.pump(const Duration(milliseconds: 800));
      final avatar = find.byType(ContributorAvatar);
      expect(tester.widget<ContributorAvatar>(avatar).name, name);
      final edge = tester.getTopRight(avatar).dx;
      expect(edge, lessThan(tester.getTopLeft(find.text('FluxDO')).dx));
      expect(edge, lessThan(tester.getTopLeft(find.text('v1.0.0')).dx));
      await tester.pump(const Duration(milliseconds: 1500));
      expect(tester.getTopRight(avatar).dx, greaterThan(edge));
      await tester.pump(const Duration(milliseconds: 900));
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('桌面窄窗大字下长版本和操作换行，名单按需构建且可滚动到底', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    const version = '0.2.34-beta.123456789+2026121518';
    await pumpAbout(
      tester,
      desktop: true,
      size: const Size(420, 470),
      version: version,
      notes: List.generate(80, (i) => '- 更新 by @user-${i + 10}').join('\n'),
    );
    final l = tester.element(find.byType(AboutPage)).l10n;
    final button = find.text(l.about_contributors);
    expect(
      tester.getTopLeft(button).dy,
      greaterThan(tester.getBottomLeft(find.text('v$version')).dy),
    );
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await openContributors(tester);
    final panel = find.byType(AboutContributors);
    final items = find.descendant(
      of: panel,
      matching: find.byType(FluxListItem),
    );
    expect(items.evaluate().length, lessThan(80));
    expect(tester.getRect(items.first).left, tester.getRect(panel).left);
    final link = find.descendant(of: panel, matching: find.text('GitHub'));
    expect(
      tester.getTopLeft(link).dx,
      tester.getTopLeft(find.text('user-10')).dx,
    );
    await tester.scrollUntilVisible(
      find.text('user-89'),
      400,
      scrollable: find.descendant(of: panel, matching: find.byType(Scrollable)),
    );
    await tester.pumpAndSettle();
    expect(find.text('user-89').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手动检查和当前版本反馈留在页头，重复点按只检查一次', (tester) async {
    final service = _Updates();
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpAbout(tester, updateService: service, size: const Size(320, 780));
    final l = tester.element(find.byType(AboutPage)).l10n;
    final check = find.text(l.about_checkUpdate);
    final contributors = find.text(l.about_contributors);
    final initialPosition = tester.getRect(contributors);
    final version = find.text('v1.0.0');
    final original = tester.getRect(version);
    await tester.tap(check);
    await tester.pumpAndSettle();
    expect(find.text(l.about_checkingUpdate), findsOneWidget);
    expect(find.byType(FluxCircularProgress), findsOneWidget);
    expect(find.text(l.about_contributors).hitTestable(), findsOneWidget);
    await tester.tap(find.text(l.about_checkingUpdate));
    expect(service.requests, hasLength(1));
    service.requests.single.complete(_release(available: false));
    await tester.pumpAndSettle();
    final latest = find.text(l.about_latestVersion);
    expect(latest.hitTestable(), findsOneWidget);
    expect(tester.getRect(contributors), initialPosition);
    expect(tester.getRect(version), original);
    expect(tester.getTopLeft(latest).dy, greaterThan(original.bottom));
    expect(find.text(l.update_now), findsNothing);
    expect(Navigator.of(tester.element(version)).canPop(), isFalse);
    await tester.tap(latest);
    expect(service.requests, hasLength(2));
    service.requests.last.complete(_release(available: false));
    await tester.pumpAndSettle();
  });

  testWidgets('失败可以重试，打开独立更新说明后返回仍可直接更新', (tester) async {
    final service = _Updates();
    await pumpAbout(tester, updateService: service, size: const Size(390, 844));
    final l = tester.element(find.byType(AboutPage)).l10n;
    final version = find.text('v1.0.0');
    final original = tester.getRect(version);
    await tester.tap(find.text(l.about_checkUpdate));
    service.requests.single.completeError(Exception('offline'));
    await tester.pumpAndSettle();
    expect(find.text(l.about_checkUpdateFailed), findsOneWidget);
    expect(find.textContaining('offline'), findsNothing);
    expect(tester.getRect(version), original);
    await tester.tap(find.text(l.about_checkUpdateFailed));
    await tester.pumpAndSettle();
    expect(find.textContaining('offline'), findsOneWidget);
    await tester.tap(find.text(l.common_retry));
    await tester.pumpAndSettle();
    expect(find.text(l.about_checkUpdateFailed), findsNothing);
    service.requests.last.complete(_release());
    await tester.pumpAndSettle();
    expect(find.text(l.about_checkUpdateFailed), findsNothing);
    expect(find.text(l.update_now).hitTestable(), findsOneWidget);
    expect(tester.getRect(version), original);
    expect(find.text('v1.1.0-beta.1'), findsOneWidget);
    expect(find.byType(UpdateReleaseNotes), findsNothing);
    expect(find.text(l.common_viewDetails), findsNothing);
    await tester.tap(find.text(l.update_changelog));
    await tester.pumpAndSettle();
    expect(find.byType(UpdateReleaseNotesPage), findsOneWidget);
    expect(find.byType(UpdateReleaseNotes), findsOneWidget);
    expect(find.text('v1.1.0-beta.1'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(UpdateReleaseNotesPage), findsNothing);
    expect(find.text(l.update_now).hitTestable(), findsOneWidget);
    expect(service.requests, hasLength(2));
    await tester.tap(find.text(l.about_checkBetaUpdates));
    await tester.pumpAndSettle();
    expect(find.text(l.update_now), findsNothing);
    expect(find.text(l.about_checkUpdate).hitTestable(), findsOneWidget);
  });

  testWidgets('长更新日志不挤走设置，阅读页滚动加载且序号连续', (tester) async {
    final service = _Updates();
    await pumpAbout(tester, updateService: service, size: const Size(390, 844));
    final l = tester.element(find.byType(AboutPage)).l10n;
    await tester.tap(find.text(l.about_checkUpdate));
    final notes = List.generate(
      120,
      (i) => '${i + 1}. 更新第${i + 1}项',
    ).join('\n');
    service.requests.single.complete(_release(notes: notes));
    await tester.pumpAndSettle();
    expect(find.text(l.about_checkBetaUpdates).hitTestable(), findsOneWidget);
    expect(find.byType(UpdateReleaseNotes), findsNothing);
    await tester.tap(find.text(l.update_changelog));
    await tester.pumpAndSettle();

    final parts = find.byType(UpdateReleaseNotes);
    final first = tester.widget<UpdateReleaseNotes>(parts.first);
    expect(parts.evaluate().length, lessThan(first.blocks.length));
    var number = 1;
    for (final list in first.blocks.cast<ListNode>()) {
      expect(list.start, number);
      number += list.items.length;
    }
    expect(number, 121);
    await tester.scrollUntilVisible(
      find.byWidgetPredicate(
        (w) => w is UpdateReleaseNotes && w.index == first.blocks.length - 1,
      ),
      500,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<UpdateReleaseNotes>(parts.last).index,
      first.blocks.length - 1,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换渠道后忽略逆序返回的旧结果，空日志也能打开发布页', (tester) async {
    final service = _Updates();
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpAbout(tester, updateService: service, size: const Size(320, 780));
    final l = tester.element(find.byType(AboutPage)).l10n;
    await tester.tap(find.text(l.about_checkUpdate));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.about_checkBetaUpdates));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.about_checkUpdate));
    expect(service.requests, hasLength(2));
    service.requests.last.complete(_release(notes: '  ', version: '1.1.0'));
    await tester.pumpAndSettle();
    service.requests.first.complete(_release());
    await tester.pumpAndSettle();
    expect(find.text('v1.1.0'), findsOneWidget);
    expect(find.text('v1.1.0-beta.1'), findsNothing);
    expect(find.text(l.update_changelog), findsNothing);
    expect(find.text(l.common_viewDetails), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('离开关于页后，检查响应不再操作路由', (tester) async {
    final service = _Updates();
    await pumpAbout(tester, updateService: service);
    final l = tester.element(find.byType(AboutPage)).l10n;
    await tester.tap(find.text(l.about_checkUpdate));
    await tester.pumpWidget(const SizedBox.shrink());
    service.requests.single.complete(_release());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('版本号保留七次连按开启开发者模式的入口', (tester) async {
    final verbose = AppLogger.verboseNotifier.value;
    final logging = CfChallengeLogger.isEnabled;
    addTearDown(() {
      AppLogger.setVerbose(verbose);
      CfChallengeLogger.setEnabled(logging);
    });
    await pumpAbout(tester);
    final l = tester.element(find.byType(AboutPage)).l10n;
    final version = find.text('v1.0.0');
    for (var i = 0; i < 6; i++) {
      await tester.tap(version);
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text(l.about_developerMode), findsNothing);
    await tester.tap(version);
    await tester.pumpAndSettle();
    expect(find.text(l.about_developerMode), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets('贡献者列表经过整个标题栏，回顶后释放渐变模糊', (tester) async {
    await pumpAbout(
      tester,
      size: const Size(390, 844),
      notes: List.generate(40, (i) => '- 更新 by @user-${i + 10}').join('\n'),
    );
    await openContributors(tester);
    final panel = find.byType(AboutContributors);
    final sheet = find.byType(FluxSheetScaffold);
    final header = find.descendant(
      of: sheet,
      matching: find.byType(FluxSheetHeader),
    );
    final scroll = find.descendant(
      of: panel,
      matching: find.byType(Scrollable),
    );
    final filter = find.descendant(
      of: sheet,
      matching: find.byType(BackdropFilter),
    );
    final first = find
        .descendant(of: panel, matching: find.byType(FluxListItem))
        .first;
    final bar = tester.getRect(header);
    expect(tester.getTopLeft(first).dy, closeTo(bar.bottom, .01));
    expect(filter, findsNothing);
    final position = tester.state<ScrollableState>(scroll).position;
    position.jumpTo(bar.height * .75);
    await tester.pumpAndSettle();
    expect(tester.getRect(header), bar);
    expect(tester.getTopLeft(first).dy, lessThan(bar.center.dy));
    expect(filter, findsOneWidget);
    expect(tester.getRect(filter).top, closeTo(bar.top, .01));
    expect(tester.getRect(filter).bottom, greaterThan(bar.bottom));
    position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(filter, findsNothing);
    expect(tester.getTopLeft(first).dy, closeTo(bar.bottom, .01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏大字下从页头打开贡献者名单，按署名去重排序', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpAbout(
      tester,
      size: const Size(320, 760),
      notes: '''
- 更新说明 by @zeta
- 感谢 @other 提交建议 by @alpha-123
- 再次更新 by @zeta
''',
    );
    await openContributors(tester);
    final first = find.text('alpha-123');
    final last = find.text('zeta');
    expect(first, findsOneWidget);
    expect(last, findsOneWidget);
    expect(find.text('other'), findsNothing);
    final firstRect = tester.getRect(first);
    final lastRect = tester.getRect(last);
    final panel = find.byType(AboutContributors);
    final items = find.descendant(
      of: panel,
      matching: find.byType(FluxListItem),
    );
    expect(items, findsNWidgets(3));
    expect(tester.getRect(items.first).left, tester.getRect(panel).left);
    expect(
      tester.widget<FluxListItem>(items.at(1)).dividerInsets.start,
      firstRect.left - tester.getRect(items.at(1)).left,
    );
    final link = find.descendant(of: panel, matching: find.text('GitHub'));
    expect(tester.getTopLeft(link).dx, firstRect.left);
    expect(firstRect.bottom, lessThanOrEqualTo(lastRect.top));
    expect(last.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('发布日志不可用时仍能从贡献者区域查看 GitHub 名单', (tester) async {
    await pumpAbout(tester, notes: null);
    await openContributors(tester);
    final link = find.descendant(
      of: find.byType(AboutContributors),
      matching: find.text('GitHub'),
    );
    await tester.ensureVisible(link);
    await tester.pumpAndSettle();
    expect(link.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击标志切换并保留轮廓，起手拖动只滚动页面', (tester) async {
    await pumpAbout(tester, size: const Size(390, 844));
    final l = tester.element(find.byType(AboutPage)).l10n;
    final mark = find.byWidgetPredicate(
      (w) => w is FluxPressable && w.semanticLabel == l.about_changeLogoShape,
    );
    final clip = find
        .descendant(of: mark, matching: find.byType(ClipPath))
        .last;
    double perimeter() => tester
        .widget<ClipPath>(clip)
        .clipper!
        .getClip(tester.getSize(clip))
        .computeMetrics()
        .single
        .length;
    final initial = perimeter();
    final rect = tester.getRect(mark);
    await tester.tap(mark);
    await tester.pumpAndSettle();
    final changed = perimeter();
    expect(changed, isNot(closeTo(initial, .01)));
    expect(tester.getRect(mark), rect);
    await tester.drag(mark, const Offset(0, -180));
    await tester.pumpAndSettle();
    final scroll = tester.widget<AboutHeader>(find.byType(AboutHeader)).scroll;
    expect(scroll.offset, greaterThan(0));
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(perimeter(), closeTo(changed, .01));
    await tester.tap(mark);
    await tester.pumpAndSettle();
    expect(perimeter(), isNot(closeTo(changed, .01)));
    expect(tester.takeException(), isNull);
  });

  testWidgets('关于页沿用主题的描边列表，高对比度时使用面板实色', (tester) async {
    await pumpAbout(
      tester,
      surfaces: SurfaceStyle.outlined,
      highContrast: true,
    );
    final groups = find.byType(FluxListGroup);
    expect(groups, findsNWidgets(2));
    for (final element in groups.evaluate()) {
      expect(FluxListGroupStyle.of(element).mode, FluxListMode.outlined);
      expect(
        (element.widget as FluxListGroup).color,
        FluxTheme.of(element).colors.panel,
      );
    }
    expect(
      find.descendant(of: groups, matching: find.byType(FluxListItem)),
      findsNothing,
    );
  });

  testWidgets('滚动收起页头时第一组贴齐顶栏，隐藏的按钮不参与点击', (tester) async {
    await pumpAbout(tester, size: const Size(390, 844));
    final l = tester.element(find.byType(AboutPage)).l10n;
    final scroll = tester.widget<AboutHeader>(find.byType(AboutHeader)).scroll;
    final group = find.byType(FluxListGroup).first;
    expect(find.text(l.about_checkUpdate).hitTestable(), findsOneWidget);
    FluxPageBar bar() => tester.widget<FluxPageBar>(find.byType(FluxPageBar));
    double titleOpacity() => (bar().title! as AnimatedOpacity).opacity;
    final extent = scroll.position.maxScrollExtent;
    scroll.jumpTo(extent * .44);
    await tester.pumpAndSettle();
    expect(titleOpacity(), 0);
    scroll.jumpTo(extent * .46);
    await tester.pumpAndSettle();
    expect(titleOpacity(), 1);
    expect(bar().backgroundColor, FluxSwatches.transparent);
    scroll.jumpTo(extent);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(group).dy,
      greaterThanOrEqualTo(
        tester.getBottomLeft(find.byType(FluxPageBar)).dy - .01,
      ),
    );
    expect(find.text(l.about_checkUpdate).hitTestable(), findsNothing);
    expect(find.text(l.about_checkBetaUpdates).hitTestable(), findsOneWidget);
    expect(bar().backgroundMode, isNotNull);
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(titleOpacity(), 0);
    expect(find.text(l.about_checkUpdate).hitTestable(), findsOneWidget);
  });

  testWidgets('页头收起后屏幕底部仍保留渐变背景', (tester) async {
    const size = Size(390, 844);
    final key = await pumpAbout(tester, size: size);
    final scroll = tester.widget<AboutHeader>(find.byType(AboutHeader)).scroll;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();

    // 只取列表外的底部留白，避免用文字或图标的颜色误判背景。
    final layer =
        tester.renderObject<RenderRepaintBoundary>(find.byKey(key)).debugLayer!
            as OffsetLayer;
    final colors = await tester.runAsync(() async {
      final image = await layer.toImage(
        Rect.fromLTWH(0, size.height - 48, size.width, 8),
        pixelRatio: .25,
      );
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        return Uint32List.sublistView(data!).toSet();
      } finally {
        image.dispose();
      }
    });
    expect(colors!.length, greaterThan(1));
  });

  testWidgets('低矮窗口可以滚动到页头按钮并查看名单', (tester) async {
    await pumpAbout(tester, size: const Size(680, 280));
    final l = tester.element(find.byType(AboutPage)).l10n;
    await Scrollable.ensureVisible(
      tester.element(find.text(l.about_contributors)),
      alignment: .5,
    );
    await tester.pumpAndSettle();
    expect(find.text(l.about_checkUpdate).hitTestable(), findsOneWidget);
    await openContributors(tester);
  });

  testWidgets('关于页的开关和普通操作共用按下轮廓，取消后按分组位置恢复', (tester) async {
    final key = await pumpAbout(tester, developer: true);
    final groups = find.byType(FluxListGroup);
    expect(groups, findsNWidgets(2));
    for (final group in tester.widgetList<FluxListGroup>(groups)) {
      expect(group.color!.a, closeTo(.08, .001));
      expect(group.gap, FluxListGroup.defaultGap);
      expect(group.innerRadius, FluxListItemShapes.defaultInnerRadius);
    }
    final l = tester.element(find.byType(AboutPage)).l10n;
    final update = find.text(l.about_checkUpdate);
    expect(update.hitTestable(), findsOneWidget);
    expect(
      find.ancestor(of: update, matching: find.byType(AboutHeader)),
      findsOneWidget,
    );
    expect(find.ancestor(of: update, matching: groups), findsNothing);
    final images = <ui.Image>[];
    addTearDown(() {
      for (final image in images) {
        image.dispose();
      }
    });
    for (final title in [
      l.about_checkBetaUpdates,
      l.update_githubProxy,
      l.about_openSourceLicense,
      l.about_developerMode,
      l.about_sourceCode,
      l.about_appLogs,
      l.about_diagnostics,
      l.about_feedback,
    ]) {
      final label = find.text(title);
      final group = find.ancestor(of: label, matching: groups);
      await Scrollable.ensureVisible(tester.element(group), alignment: 0.5);
      await tester.pumpAndSettle();
      final item = find.ancestor(
        of: label,
        matching: find.byType(FluxListItem),
      );
      final clip = find
          .descendant(of: item, matching: find.byType(ClipRSuperellipse))
          .first;
      ui.RSuperellipse shape() => tester
          .widget<ClipRSuperellipse>(clip)
          .clipper!
          .getClip(tester.getSize(clip));
      final before = shape();
      final position = tester.getRect(label);
      final finger = await tester.startGesture(position.center);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pumpAndSettle();
      expect(
        shape(),
        BorderRadius.circular(20).toRSuperellipse(before.outerRect),
        reason: title,
      );
      expect(tester.getRect(label), position);
      if (_out.isNotEmpty && images.length < 6) {
        final rect = tester.getRect(group).inflate(8);
        final layer =
            tester
                    .renderObject<RenderRepaintBoundary>(find.byKey(key))
                    .debugLayer!
                as OffsetLayer;
        images.add(
          (await tester.runAsync(() => layer.toImage(rect, pixelRatio: 2)))!,
        );
      }
      await finger.cancel();
      await tester.pumpAndSettle();
      expect(shape(), before, reason: title);
    }
    if (images.isNotEmpty) {
      await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        final width = images.first.width;
        final height = images.first.height;
        for (final (i, image) in images.indexed) {
          canvas.drawImage(
            image,
            Offset((i % 3) * width.toDouble(), i < 3 ? 0 : height.toDouble()),
            Paint(),
          );
        }
        final picture = recorder.endRecording();
        final sheet = await picture.toImage(
          width * 3,
          height + images.last.height,
        );
        final data = await sheet.toByteData(format: ui.ImageByteFormat.png);
        Directory(_out).createSync(recursive: true);
        await File('$_out/about-pressed.png')
            .writeAsBytes(data!.buffer.asUint8List());
        sheet.dispose();
        picture.dispose();
      });
    }
  });
}
