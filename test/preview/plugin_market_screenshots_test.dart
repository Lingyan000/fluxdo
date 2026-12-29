import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/modules/metaverse/core/metaverse_service.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_icons.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_manifest.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_service.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_store.dart';
import 'package:fluxdo/modules/metaverse/plugin/providers/metaverse_plugin_providers.dart';
import 'package:fluxdo/modules/metaverse/plugin/ui/metaverse_plugin_page.dart';
import 'package:fluxdo/modules/metaverse/plugin/ui/metaverse_widget_library.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/secret_store_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/storage/secret_store.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:rfw/formats.dart';
import 'package:rfw/rfw.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/preview_fonts.dart';

class _PreviewAccount extends CurrentUserNotifier {
  @override
  User? build() => null;
}

Object? _relativeDates(Object? value, DateTime now) => switch (value) {
  {'minutesAgo': final int minutes} =>
    now.subtract(Duration(minutes: minutes)).toIso8601String(),
  final Map value => {
    for (final entry in value.entries)
      entry.key as String: _relativeDates(entry.value, now),
  },
  final List value => [for (final item in value) _relativeDates(item, now)],
  _ => value,
};

/// 市场展示素材与回归截图分开维护。场景和示例图片由市场仓库提供，
/// 页面、卡片、图标及主题直接使用生产实现；不读取真实账号或发出网络请求。
void main() {
  const catalog = String.fromEnvironment('PLUGIN_PREVIEW_CATALOG');
  const output = String.fromEnvironment(
    'PLUGIN_PREVIEW_OUTPUT',
    defaultValue: 'build/plugin-market-previews',
  );
  if (catalog.isEmpty) {
    test('市场展示按需导出', () {}, skip: '传入 PLUGIN_PREVIEW_CATALOG 指定市场仓库');
    return;
  }
  final root = Directory(catalog).absolute;
  final specification = jsonDecode(
    File('${root.path}/tools/previews/scenes.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    expect(
      await loadPreviewCjkFont(),
      isTrue,
      reason: '设置 PREVIEW_CJK_FONT，避免将缺字方块导出到市场',
    );
    await (FontLoader('packages/material_symbols_icons/MaterialSymbolsRounded')
          ..addFont(
            rootBundle.load(
              'packages/material_symbols_icons/lib/fonts/MaterialSymbolsRounded.ttf',
            ),
          ))
        .load();
  });

  for (final raw in specification['scenes'] as List) {
    final scene = raw as Map<String, dynamic>;
    testWidgets('市场展示 ${scene['plugin']}/${scene['name']}', (tester) async {
      final previousShadows = debugDisableShadows;
      debugDisableShadows = false;
      addTearDown(() => debugDisableShadows = previousShadows);
      tester.view.physicalSize = const Size(540, 840);
      tester.view.devicePixelRatio = 1;
      tester.binding.platformDispatcher.localeTestValue = const Locale('zh');
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.binding.platformDispatcher.clearLocaleTestValue);
      final pluginRoot = '${root.path}/plugins/${scene['plugin']}';
      final manifest = MetaversePluginManifest.parse(
        jsonDecode(File('$pluginRoot/plugin.json').readAsStringSync()),
      );
      final icons = MetaversePluginIconSet.parse(
        (jsonDecode(File('$pluginRoot/icons.json').readAsStringSync())
            as Map)['icons'],
      );
      final source = File('$pluginRoot/ui.rfwtxt')
          .readAsStringSync()
          .replaceAll('\r\n', '\n');
      final values = <String, Object?>{
        'i18n': (jsonDecode(
          File('$pluginRoot/locales/catalogs.json').readAsStringSync(),
        ) as Map)['zh'],
        ..._relativeDates(scene['data'], DateTime.now().toUtc())
            as Map<String, Object?>,
      };
      final missingImages = <String>[];
      final runtime = Runtime()
        ..update(
          metaverseWidgetLibraryName,
          createMetaverseWidgetLibrary(
            icons: icons,
            loadImage: (uri) async {
              final image = (specification['images'] as Map)[uri.toString()];
              if (image is! String) {
                missingImages.add(uri.toString());
                throw StateError('展示图缺少本地图片映射');
              }
              // 文件读取在测试区外完成，解码仍走生产图片组件。
              return File('${root.path}/tools/previews/$image')
                  .readAsBytesSync();
            },
          ),
        )
        ..update(metaversePluginLibraryName, parseLibraryFile(source));
      addTearDown(runtime.dispose);
      final data = DynamicContent(values);
      Widget render(String name) => RemoteWidget(
        runtime: runtime,
        widget: FullyQualifiedWidgetName(metaversePluginLibraryName, name),
        data: data,
        onEvent: (_, _) {},
      );
      final isCard = scene['card'] == true;
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final directory = Directory.systemTemp.createTempSync('plugin-preview-');
      final container = ProviderContainer(
        overrides: [
          currentUserProvider.overrideWith(_PreviewAccount.new),
          sharedPreferencesProvider.overrideWithValue(prefs),
          secretStoreProvider.overrideWithValue(InMemorySecretStore()),
          metaversePluginDirectoryProvider.overrideWith((_) async => directory),
          metaverseTaskDriverProvider.overrideWithValue(null),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await directory.delete(recursive: true);
      });
      Widget content;
      if (isCard) {
        final installed = InstalledMetaversePlugin(
          manifest: manifest,
          source: 'fixture:market-preview',
          enabled: true,
          shellIcons: icons,
        );
        final store = container.read(metaversePluginStoreProvider);
        await tester.runAsync(() async {
          await store.writeCode(manifest.id, (
            ui: source,
            script:
                'fluxdo.on("card.load",ctx=>{'
                'for(const [key,value] of Object.entries(${jsonEncode(values)}))'
                '{ctx.setData(key,value);}});',
          ), icons: icons);
          await store.saveIndex([installed]);
        });
        content = MetaversePluginCard(
          service: MetaversePluginService(installed),
          host: MetaverseCardHost(
            isProcessing: false,
            onDisable: () {},
            onReauthorize: () {},
          ),
        );
      } else {
        content = MetaversePluginPageFrame(
          title: scene['pageTitle'] as String,
          modal: scene['modal'] == true,
          actions: scene['actions'] is String
              ? render(scene['actions'] as String)
              : null,
          child: render(scene['widget'] as String),
        );
      }
      final capture = GlobalKey();
      final brightness = scene['dark'] == true
          ? Brightness.dark
          : Brightness.light;
      const seed = Color(0xFF4A6785);
      final theme = buildAppTheme(
        buildSeedPalette(seedColor: seed, brightness: brightness),
        AppColors.material(brightness),
        UiShapes.standard,
        const ThemeState(mode: FluxThemeMode.system, seedColor: seed),
        fullscreenSwipeBack: false,
        pageBackground: false,
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TranslationProvider(
            child: AppWindow(
              navigatorKey: navigatorKey,
              debugShowCheckedModeBanner: false,
              theme: theme.copyWith(
                textTheme: theme.textTheme.apply(fontFamily: 'MiSans'),
              ),
              home: RepaintBoundary(
                key: capture,
                child: _Presentation(
                  scene: scene,
                  pluginName: manifest.localizedName('zh'),
                  content: content,
                ),
              ),
            ),
          ),
        ),
      );
      // 图片解码和卡片引擎初始化使用真实异步操作，不能只等动画 settle。
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 50));
        if (!isCard ||
            find.text(values['status'] as String).evaluate().isNotEmpty) {
          if (i >= 8) break;
        }
      }
      await tester.pumpAndSettle();
      if (scene['scroll'] case final num offset) {
        final scrollable = find
            .descendant(
              of: find.byType(MetaversePluginPageFrame),
              matching: find.byType(Scrollable),
            )
            .last;
        tester
            .state<ScrollableState>(scrollable)
            .position
            .jumpTo(offset.toDouble());
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
      expect(missingImages, isEmpty);
      for (final label in scene['visible'] as List) {
        final found = find.text(label as String);
        expect(found, findsWidgets);
        final area = tester.getRect(found.first);
        expect(area.top, greaterThanOrEqualTo(0), reason: label);
        expect(area.bottom, lessThan(790), reason: label);
      }
      await tester.runAsync(() async {
        final image = await tester
            .renderObject<RenderRepaintBoundary>(find.byKey(capture))
            .toImage(pixelRatio: 2);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        final file = File('$output/${scene['plugin']}/${scene['name']}.png');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(png!.buffer.asUint8List());
      });
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });
  }
}

/// 展示说明放在页面外，页面内部保留实际布局、字号和主题。
class _Presentation extends StatelessWidget {
  const _Presentation({
    required this.scene,
    required this.pluginName,
    required this.content,
  });
  final Map<String, dynamic> scene;
  final String pluginName;
  final Widget content;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final card = scene['card'] == true;
    return ColoredBox(
      color: card ? colors.surface : colors.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(32, 28, 32, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  pluginName,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colors.primary,
                  ),
                ),
                const Spacer(),
                Text(
                  'FluxDO',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              scene['headline'] as String,
              style: theme.textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              scene['caption'] as String,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 24),
            Expanded(
              child: card
                  ? Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        SizedBox(
                          width: double.infinity,
                          child: FittedBox(
                            fit: BoxFit.fitWidth,
                            child: SizedBox(width: 390, child: content),
                          ),
                        ),
                        const SizedBox(height: 32),
                        Text(
                          scene['footnote'] as String,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    )
                  : Center(
                      child: SizedBox(
                        width: 352,
                        height: double.infinity,
                        child: DecoratedBox(
                          decoration: ShapeDecoration(
                            color: colors.surface,
                            shape: RoundedRectangleBorder(
                              borderRadius: context.shapes.borderRadius(24),
                              side: BorderSide(
                                color: colors.outlineVariant.withValues(
                                  alpha: .5,
                                ),
                              ),
                            ),
                            shadows: [
                              BoxShadow(
                                color: colors.shadow.withValues(alpha: .07),
                                blurRadius: 20,
                                offset: const Offset(0, 8),
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: context.shapes.borderRadius(24),
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                const width = 390.0;
                                final height =
                                    constraints.maxHeight *
                                    width /
                                    constraints.maxWidth;
                                return FittedBox(
                                  fit: BoxFit.fill,
                                  child: SizedBox(
                                    width: width,
                                    height: height,
                                    child: MediaQuery(
                                      data: MediaQuery.of(context).copyWith(
                                        size: Size(width, height),
                                        padding: EdgeInsets.zero,
                                        viewPadding: EdgeInsets.zero,
                                        textScaler: TextScaler.noScaling,
                                      ),
                                      child: content,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 18),
            Text(
              '原生界面 · 模拟内容',
              textAlign: TextAlign.center,
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
