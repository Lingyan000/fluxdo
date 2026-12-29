import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/models/translation_engine.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<ProviderContainer> _createContainer({
  Map<String, Object> initialValues = const {},
}) async {
  SharedPreferences.setMockInitialValues(initialValues);
  final prefs = await SharedPreferences.getInstance();
  return ProviderContainer(
    overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
  );
}

void main() {
  test('稍后阅读入口默认使用悬浮球，切换后重新加载仍保留选择', () async {
    final container = await _createContainer();
    addTearDown(container.dispose);
    expect(container.read(preferencesProvider).readLaterInFeed, isFalse);
    for (final inFeed in [true, false]) {
      await container
          .read(preferencesProvider.notifier)
          .setReadLaterInFeed(inFeed);
      container.invalidate(preferencesProvider);
      expect(container.read(preferencesProvider).readLaterInFeed, inFeed);
    }
  });

  test('手机底栏默认悬浮并始终显示文字', () async {
    final container = await _createContainer();
    addTearDown(container.dispose);
    final state = container.read(preferencesProvider);
    expect(state.bottomNavFloating, isTrue);
    expect(state.bottomNavLabelMode, FluxNavigationLabelMode.always);
  });

  for (final mode in FluxNavigationLabelMode.values) {
    test('切换悬浮和贴底并重载后保留底栏文字模式 ${mode.name}', () async {
      final oldValue = mode != FluxNavigationLabelMode.never;
      final container = await _createContainer(
        initialValues: {'pref_bottom_nav_labelless': oldValue},
      );
      addTearDown(container.dispose);
      final prefs = container.read(sharedPreferencesProvider);
      expect(
        container.read(preferencesProvider).bottomNavLabelMode,
        oldValue
            ? FluxNavigationLabelMode.never
            : FluxNavigationLabelMode.always,
      );

      final notifier = container.read(preferencesProvider.notifier);
      await notifier.setBottomNavLabelMode(mode);
      expect(prefs.getString('pref_bottom_nav_label_mode'), mode.name);
      expect(prefs.getBool('pref_bottom_nav_labelless'), oldValue);
      expect(container.read(preferencesProvider).bottomNavFloating, isTrue);
      await notifier.setBottomNavFloating(false);
      expect(container.read(preferencesProvider).bottomNavLabelMode, mode);

      await prefs.reload();
      container.invalidate(preferencesProvider);
      expect(container.read(preferencesProvider).bottomNavFloating, isFalse);
      expect(container.read(preferencesProvider).bottomNavLabelMode, mode);
      await container
          .read(preferencesProvider.notifier)
          .setBottomNavFloating(true);
      expect(container.read(preferencesProvider).bottomNavLabelMode, mode);
    });
  }

  test('未知底栏文字模式回退到始终显示，不再读取旧版无字开关', () async {
    final container = await _createContainer(
      initialValues: {
        'pref_bottom_nav_label_mode': 'future-mode',
        'pref_bottom_nav_labelless': true,
        'pref_bottom_nav_floating': false,
      },
    );
    addTearDown(container.dispose);
    final state = container.read(preferencesProvider);
    expect(state.bottomNavLabelMode, FluxNavigationLabelMode.always);
    expect(state.bottomNavFloating, isFalse);
  });

  test('背景模糊默认开启，不继承旧底栏关闭值', () async {
    final container = await _createContainer(
      initialValues: {'pref_bottom_nav_floating_blur': false},
    );
    addTearDown(container.dispose);
    expect(container.read(preferencesProvider).backgroundBlurEnabled, isTrue);
  });

  test('背景模糊保留原有开关选择，切换后重新加载仍生效', () async {
    final container = await _createContainer(
      initialValues: {'pref_glass_enabled': false},
    );
    addTearDown(container.dispose);
    final prefs = container.read(sharedPreferencesProvider);
    expect(container.read(preferencesProvider).backgroundBlurEnabled, isFalse);
    for (final enabled in [true, false]) {
      await container
          .read(preferencesProvider.notifier)
          .setBackgroundBlurEnabled(enabled);
      expect(prefs.getBool('pref_glass_enabled'), enabled);
      await prefs.reload();
      container.invalidate(preferencesProvider);
      expect(
        container.read(preferencesProvider).backgroundBlurEnabled,
        enabled,
      );
    }
  });

  test('单次返回退出默认关闭并可以持久化', () async {
    final container = await _createContainer();
    addTearDown(container.dispose);

    expect(container.read(preferencesProvider).exitOnSingleBack, isFalse);

    await container
        .read(preferencesProvider.notifier)
        .setExitOnSingleBack(true);

    final prefs = container.read(sharedPreferencesProvider);
    final reloaded = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(reloaded.dispose);

    expect(reloaded.read(preferencesProvider).exitOnSingleBack, isTrue);
  });

  test('书签默认打开方式默认值为 defaultRoute', () async {
    final container = await _createContainer();
    addTearDown(container.dispose);

    final preferences = container.read(preferencesProvider);

    expect(preferences.bookmarksOpenMode, BookmarksOpenMode.defaultRoute);
  });

  test('切换到标签页模式后重建 provider 仍会恢复', () async {
    final container = await _createContainer();
    addTearDown(container.dispose);

    await container
        .read(preferencesProvider.notifier)
        .setBookmarksOpenMode(BookmarksOpenMode.tabbedWorkspace);

    final prefs = container.read(sharedPreferencesProvider);
    final reloaded = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(reloaded.dispose);

    expect(
      reloaded.read(preferencesProvider).bookmarksOpenMode,
      BookmarksOpenMode.tabbedWorkspace,
    );
  });

  test('非法持久化值会回退到 defaultRoute', () async {
    final container = await _createContainer(
      initialValues: {'pref_bookmarks_open_mode': 'unexpected'},
    );
    addTearDown(container.dispose);

    expect(
      container.read(preferencesProvider).bookmarksOpenMode,
      BookmarksOpenMode.defaultRoute,
    );
  });

  test('过滤提示开关默认开启，关闭后持久化并可恢复', () async {
    final container = await _createContainer();
    addTearDown(container.dispose);

    expect(container.read(preferencesProvider).showFilterHint, isTrue);

    await container.read(preferencesProvider.notifier).setShowFilterHint(false);

    expect(container.read(preferencesProvider).showFilterHint, isFalse);
    final prefs = container.read(sharedPreferencesProvider);
    expect(prefs.getBool('pref_show_filter_hint'), isFalse);

    final reloaded = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(reloaded.dispose);
    expect(reloaded.read(preferencesProvider).showFilterHint, isFalse);
  });

  test('翻译服务切换后可以持久化并恢复', () async {
    final container = await _createContainer();
    addTearDown(container.dispose);

    final notifier = container.read(preferencesProvider.notifier);
    await notifier.setTranslationEngine(TranslationEngine.bilibili);
    await notifier.setAiTranslationEnabled(true);
    await notifier.setAiTranslationTargetLanguage('ja');
    await notifier.setAiTranslationModelKey('provider:model');

    final prefs = container.read(sharedPreferencesProvider);
    final reloaded = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(reloaded.dispose);

    final state = reloaded.read(preferencesProvider);
    expect(state.translationEngine, TranslationEngine.bilibili);
    expect(state.aiTranslationEnabled, isTrue);
    expect(state.aiTranslationTargetLanguage, 'ja');
    expect(state.aiTranslationModelKey, 'provider:model');
  });

  test('旧版 AI 翻译用户继续使用 AI，关闭再开启不会重置服务', () async {
    final container = await _createContainer(
      initialValues: {
        'pref_ai_translation_enabled': true,
        'pref_ai_translation_model': 'provider:model',
      },
    );
    addTearDown(container.dispose);
    expect(
      container.read(preferencesProvider).translationEngine,
      TranslationEngine.ai,
    );
    await container
        .read(preferencesProvider.notifier)
        .setAiTranslationEnabled(false);
    final reloaded = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(
          container.read(sharedPreferencesProvider),
        ),
      ],
    );
    addTearDown(reloaded.dispose);
    expect(
      reloaded.read(preferencesProvider).translationEngine,
      TranslationEngine.ai,
    );
  });

  test('新用户开启翻译再启动仍使用 Google', () async {
    final container = await _createContainer();
    addTearDown(container.dispose);
    expect(
      container.read(preferencesProvider).translationEngine,
      TranslationEngine.google,
    );
    await container
        .read(preferencesProvider.notifier)
        .setAiTranslationEnabled(true);
    final reloaded = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(
          container.read(sharedPreferencesProvider),
        ),
      ],
    );
    addTearDown(reloaded.dispose);
    expect(
      reloaded.read(preferencesProvider).translationEngine,
      TranslationEngine.google,
    );
  });
}
