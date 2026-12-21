import 'dart:convert';
import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/settings/definitions/appearance_defs.dart';
import 'package:fluxdo/settings/settings_renderer.dart';
import 'package:fluxdo/theme/app_background.dart';
import 'package:fluxdo/theme/festival_calendar.dart';
import 'package:fluxdo/theme/shape_presets.dart';
import 'package:fluxdo/theme/theme_registry.dart';
import 'package:fluxdo/theme/theme_spec.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/widgets/common/theme_decor.dart';
import 'package:fluxdo/widgets/festival_greeting.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<ThemeSpec> _themes() => [
  for (final f in Directory(
    'assets/themes',
  ).listSync().whereType<File>().where((f) => f.path.endsWith('.json')))
    ThemeSpec.fromJson(
      jsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
    ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    ThemeRegistry.setFixed(_themes());
    FestivalCalendar.setAll(
      FestivalCalendar.parse(
        File(FestivalCalendar.assetPath).readAsStringSync(),
      ),
    );
    // 2026 年春节（2 月 17 日）期间
    FestivalCalendar.clock = () => DateTime(2026, 2, 18, 10);
  });

  tearDown(() {
    ThemeRegistry.setFixed(const []);
    FestivalCalendar.setAll(const []);
    FestivalCalendar.clock = DateTime.now;
  });

  Future<ThemeNotifier> load(Map<String, Object> values) async {
    SharedPreferences.setMockInitialValues(values);
    return ThemeNotifier(await SharedPreferences.getInstance());
  }

  test('节日开关打开时节日期间换上节日配色，圆角仍跟随用户主题', () async {
    final notifier = await load({
      'festival_enabled': true,
      'theme_id': 'terminal',
    });
    final state = notifier.state;
    expect(state.festival?.festival.id, 'spring');
    expect(state.activeFestival, isNotNull);
    expect(state.effectiveColorSpec.id, 'festival-spring');
    expect(state.themeSpec.id, 'terminal');
    expect(state.effectiveShapePreset, ShapePreset.sharp);
  });

  test('未设置过开关时默认开启，用户关过则保持关闭', () async {
    final fresh = await load({'theme_id': 'paper'});
    expect(fresh.state.festivalEnabled, isTrue);
    expect(fresh.state.activeFestival?.festival.id, 'spring');

    final optedOut = await load({'festival_enabled': false});
    expect(optedOut.state.festivalEnabled, isFalse);
    expect(optedOut.state.activeFestival, isNull);
  });

  test('刻度加载让位于节日和自定义背景', () async {
    final notifier = await load({'theme_id': 'dial'});
    addTearDown(notifier.dispose);
    final dial = notifier.state;
    expect(dial.pageScene, ThemeScene.spring);
    expect(dial.useDialLoading, isFalse);
    expect(dial.copyWith(festivalDecorEnabled: false).useDialLoading, isFalse);
    final daily = dial.copyWith(festivalEnabled: false);
    expect(daily.useDialLoading, isTrue);
    final wallpaper = daily.copyWith(
      transparentEnabled: true,
      background: const AppBackground(imagePath: '/custom.jpg'),
    );
    expect(wallpaper.useDialLoading, isFalse);
    expect(wallpaper.hasPageBackground, isTrue);
    expect(wallpaper.pageScene, isNull);
    await notifier.skipCurrentFestival();
    expect(notifier.state.useDialLoading, isTrue);
  });

  test('开关关闭或不在节日窗口时用用户主题', () async {
    final off = await load({'theme_id': 'paper', 'festival_enabled': false});
    expect(off.state.activeFestival, isNull);
    expect(off.state.effectiveColorSpec.id, 'paper');

    FestivalCalendar.clock = () => DateTime(2026, 7, 1);
    final outside = await load({'festival_enabled': true});
    expect(outside.state.festival, isNull);
    expect(outside.state.effectiveColorSpec.id, ThemeRegistry.materialId);
  });

  test('本次关闭只跳过这一次节日', () async {
    final notifier = await load({'festival_enabled': true});
    await notifier.skipCurrentFestival();
    expect(notifier.state.activeFestival, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('festival_skipped'), ['spring-20260217']);

    // 下一年的春节不受影响
    FestivalCalendar.clock = () => DateTime(2027, 2, 7);
    notifier.refreshFestival();
    expect(notifier.state.activeFestival?.key, startsWith('spring-2027'));
  });

  test('节日期间手动换主题视为本次跳过', () async {
    final notifier = await load({'festival_enabled': true});
    await notifier.setThemeId('nord');
    expect(notifier.state.activeFestival, isNull);
    expect(notifier.state.effectiveColorSpec.id, 'nord');
  });

  test('跨日重新判定：窗口结束后恢复用户主题', () async {
    final notifier = await load({'festival_enabled': true});
    expect(notifier.state.activeFestival, isNotNull);
    FestivalCalendar.clock = () => DateTime(2026, 2, 24);
    notifier.refreshFestival();
    expect(notifier.state.activeFestival, isNull);
  });

  test('调试预览不看日期、开关和跳过，结束预览恢复按日期判定', () async {
    FestivalCalendar.clock = () => DateTime(2026, 7, 1);
    final notifier = await load({'festival_enabled': false});
    expect(notifier.state.activeFestival, isNull);

    notifier.setDebugFestival('midautumn');
    expect(notifier.state.activeFestival?.festival.id, 'midautumn');
    expect(notifier.state.effectiveColorSpec.id, 'festival-midautumn');

    // 预览里的「本次关闭」只结束预览，不记入真实节日的跳过
    await notifier.skipCurrentFestival();
    expect(notifier.state.debugFestivalId, isNull);
    expect(notifier.state.festivalSkipped, isEmpty);
    expect(notifier.state.activeFestival, isNull);
  });

  test('节日装饰：顶栏场景优先于纸张纹理，关闭装饰后只换配色', () async {
    final notifier = await load({
      'festival_enabled': true,
      'theme_id': 'paper',
    });
    expect(notifier.state.isFestivalDecorActive, isTrue);
    expect(notifier.state.pageScene, ThemeScene.spring);
    expect(notifier.state.isPaperTextureActive, isFalse);
    expect(notifier.state.hasPageBackground, isTrue);

    await notifier.setFestivalDecorEnabled(false);
    expect(notifier.state.activeFestival, isNotNull);
    expect(notifier.state.isFestivalDecorActive, isFalse);
    expect(notifier.state.isPaperTextureActive, isTrue);
  });

  test('银盐颗粒保留卡片底色，礼让节日装饰和用户背景图', () async {
    final notifier = await load({'theme_id': 'silver-halide'});
    addTearDown(notifier.dispose);
    expect(notifier.state.pageScene, ThemeScene.spring);
    expect(notifier.state.tiledTexture, isNull);
    await notifier.skipCurrentFestival();
    final daily = notifier.state;
    expect(daily.tiledTexture, TextureStyle.grain);
    expect(daily.hasPageBackground, isTrue);
    expect(daily.transparentContent, isFalse);
    final wallpaper = daily.copyWith(
      transparentEnabled: true,
      background: const AppBackground(imagePath: '/custom.jpg'),
    );
    expect(wallpaper.tiledTexture, isNull);
    expect(wallpaper.transparentContent, isTrue);
  });

  test('节日插画临时替换日常插画，关闭装饰不混色，跳过节日后恢复', () async {
    final notifier = await load({'theme_id': 'galaxy'});
    expect(notifier.state.pageScene, ThemeScene.spring);
    await notifier.setFestivalDecorEnabled(false);
    expect(notifier.state.effectiveColorSpec.id, 'festival-spring');
    expect(notifier.state.pageScene, isNull);
    expect(notifier.state.hasPageBackground, isFalse);

    await notifier.skipCurrentFestival();
    expect(notifier.state.pageScene, ThemeScene.galaxy);
    expect(notifier.state.hasPageBackground, isTrue);
  });

  test('用户背景图优先于日常和节日插画，无图时仍显示当前主题', () async {
    final notifier = await load({
      'theme_id': 'cumulus',
      'theme_transparent': true,
    });
    for (final festivalEnabled in [true, false]) {
      final state = notifier.state.copyWith(festivalEnabled: festivalEnabled);
      expect(state.pageScene?.name, festivalEnabled ? 'spring' : 'cumulus');
      final withImage = state.copyWith(
        background: const AppBackground(imagePath: 'my-wallpaper.png'),
      );
      expect(withImage.isTransparentActive, isTrue);
      expect(withImage.pageScene, isNull);
      expect(withImage.hasPageBackground, isTrue);
      expect(withImage.isFestivalDecorActive, festivalEnabled);
    }
  });

  group('界面', () {
    testWidgets('切换主题与节日装饰时保留通知图标，加载图案跟随当前场景', (tester) async {
      SharedPreferences.setMockInitialValues({
        'festival_enabled': false,
        'theme_id': 'galaxy',
      });
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);
      final notifier = container.read(themeProvider.notifier);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Consumer(
              builder: (context, ref, child) => ThemeDecor(
                scene: ref.watch(themeProvider).pageScene,
                child: child!,
              ),
              child: const Column(
                children: [
                  AppEmptyIcon(Symbols.notifications_rounded),
                  LoadingSpinner(size: 24),
                ],
              ),
            ),
          ),
        ),
      );
      void check(ThemeScene? scene) {
        expect(find.byIcon(Symbols.notifications_rounded), findsOneWidget);
        final icon = find.byType(ThemeEmptyIcon);
        final spinner = find.byType(ThemeLoadingIndicator);
        if (scene == null) {
          expect(icon, findsNothing);
          expect(spinner, findsNothing);
        } else {
          expect(tester.widget<ThemeEmptyIcon>(icon).scene, scene);
          expect(tester.widget<ThemeLoadingIndicator>(spinner).scene, scene);
        }
      }

      check(ThemeScene.galaxy);
      await notifier.setThemeId('cumulus');
      await tester.pump();
      check(ThemeScene.cumulus);
      notifier.setDebugFestival('midautumn');
      await tester.pump();
      check(ThemeScene.midautumn);
      await notifier.setFestivalDecorEnabled(false);
      await tester.pump();
      check(null);
      notifier.setDebugFestival(null);
      await tester.pump();
      check(ThemeScene.cumulus);
      await notifier.setThemeId('cloud');
      await tester.pump();
      check(null);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    Future<ProviderContainer> pump(
      WidgetTester tester,
      Map<String, Object> values,
    ) async {
      LocaleSettings.setLocale(AppLocale.zh);
      SharedPreferences.setMockInitialValues(values);
      final prefs = await SharedPreferences.getInstance();
      final c = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(c.dispose);
      tester.view.physicalSize = const Size(480, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: TranslationProvider(
            child: MaterialApp(
              locale: const Locale('zh'),
              supportedLocales: AppLocaleUtils.supportedLocales,
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => ListView(
                    children: [
                      for (final item
                          in buildAppearanceSearchGroups(context)
                              .expand((g) => g.items)
                              .where(
                                (i) => {
                                  'festivalBanner',
                                  'festivalEnabled',
                                  'festivalGreeting',
                                }.contains(i.id),
                              )
                              .where((i) => i.isVisible(ref)))
                        SettingsRenderer(model: item),
                      TextButton(
                        onPressed: () =>
                            FestivalGreeting.maybeShow(context, ref),
                        child: const Text('greet'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return c;
    }

    testWidgets('节日生效时显示横幅，本次关闭后横幅消失', (tester) async {
      final c = await pump(tester, {'festival_enabled': true});
      expect(find.textContaining('春节主题生效中'), findsOneWidget);
      await tester.tap(find.text('本次关闭'));
      await tester.pumpAndSettle();
      expect(find.textContaining('春节主题生效中'), findsNothing);
      expect(c.read(themeProvider).activeFestival, isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('开关关闭时无横幅，节日问候开关隐藏', (tester) async {
      await pump(tester, {'festival_enabled': false});
      expect(find.textContaining('主题生效中'), findsNothing);
      expect(find.text('节日主题'), findsOneWidget);
      expect(find.text('节日问候'), findsNothing);
    });

    testWidgets('问候只出现一次', (tester) async {
      final c = await pump(tester, {'festival_enabled': true});
      await tester.tap(find.text('greet'));
      await tester.pump();
      final prefs = c.read(sharedPreferencesProvider);
      expect(prefs.getStringList(FestivalGreeting.greetedKey), [
        'spring-20260217',
      ]);
      await tester.tap(find.text('greet'));
      await tester.pump();
      expect(prefs.getStringList(FestivalGreeting.greetedKey), [
        'spring-20260217',
      ]);
      // 等提示自动消失，避免残留计时器
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    });
  });
}
