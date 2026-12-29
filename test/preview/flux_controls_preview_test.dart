import 'dart:io';
import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/app_localizations.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/theme/seed_palette.dart';

import '../../tool/flux_ui_gallery/gallery.dart';
import '../../tool/flux_ui_gallery/performance.dart';
import '../helpers/preview_fonts.dart';

const _out = String.fromEnvironment('FLUX_LIST_PREVIEW_DIR');
const _font = 'ControlsPreview';

(String, TargetPlatform, FluxInput, FluxThemeData) _environment(int index) {
  final (label, platform, input, brightness) = [
    ('手机 · 触控', TargetPlatform.android, FluxInput.touchOnly, Brightness.light),
    ('平板 · 混合输入', TargetPlatform.iOS, FluxInput.mixed, Brightness.light),
    ('桌面 · 键鼠', TargetPlatform.windows, FluxInput.desktop, Brightness.dark),
  ][index];
  const seed = FluxSwatches.teal;
  final base = buildAppTheme(
    buildSeedPalette(seedColor: seed, brightness: brightness),
    AppColors.material(brightness),
    UiShapes.standard,
    const ThemeState(mode: FluxThemeMode.system, seedColor: seed),
    fullscreenSwipeBack: false,
    pageBackground: false,
  );
  final theme = base.copyWith(
    platform: platform,
    density: input.defaultDensity == FluxDensity.compact
        ? FluxDensity.compact
        : FluxDensity.touch,
    textTheme: base.textTheme.apply(fontFamily: _font),
  );
  return (label, platform, input, theme);
}

Widget _panel(int index, FocusNode focus) {
  final (label, platform, input, theme) = _environment(index);
  return FluxTheme(
    data: theme,
    child: FluxAdaptiveScope(
      platform: platform,
      input: input,
      child: Builder(
        builder: (context) {
          final data = FluxTheme.of(context);
          final colors = data.colors;
          return ColoredBox(
            color: colors.page,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(22, 22, 22, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          label,
                          style: data.text.title.copyWith(
                            color: colors.foreground,
                          ),
                        ),
                      ),
                      Text(
                        '热区 ${data.density.minTarget.toInt()} dp',
                        style: data.text.detail.copyWith(
                          color: colors.secondary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  FluxButtonGroup<int>.connected(
                    items: const [
                      FluxButtonGroupItem(value: 0, label: Text('最新')),
                      FluxButtonGroupItem(value: 1, label: Text('热门')),
                      FluxButtonGroupItem(value: 2, label: Text('未读')),
                    ],
                    selected: 0,
                    onSelected: (_) {},
                  ),
                  const SizedBox(height: 18),
                  FluxListGroup(
                    children: [
                      FluxListRow(
                        leading: AppIcon(AppIcons.palette),
                        title: const Text('主题配色'),
                        trailing: AppIcon(AppIcons.chevronRight, size: 18),
                        onTap: () {},
                      ),
                      FluxListRow(
                        leading: AppIcon(AppIcons.textSize),
                        title: const Text('字体大小'),
                        trailing: AppIcon(AppIcons.chevronRight, size: 18),
                        focusNode: focus,
                        onTap: () {},
                      ),
                      FluxSwitchRow(
                        leading: AppIcon(AppIcons.darkMode),
                        title: const Text('跟随系统'),
                        value: true,
                        onChanged: (_) {},
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  FluxSlider(
                    value: .6,
                    onChanged: (_) {},
                    divisions: 5,
                    semanticLabel: '字体大小',
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      FluxButton(onPressed: () {}, child: const Text('保存')),
                      const SizedBox(width: 10),
                      FluxButton(
                        variant: FluxButtonVariant.tonal,
                        onPressed: () {},
                        child: const Text('重置'),
                      ),
                      const Spacer(),
                      FluxIconButton(
                        label: '书签',
                        icon: AppIcon(AppIcons.bookmark),
                        selected: index == 2,
                        onPressed: () {},
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
}

/// 导出同宽内容栏，分别注入触控、混合输入和键鼠。截图来自实际控件。
void main() {
  testWidgets('列表与操作控件在三种输入环境下的状态预览', (tester) async {
    if (_out.isEmpty) return;
    expect(
      await tester.runAsync(() => loadPreviewCjkFont(family: _font)),
      isTrue,
    );
    Directory(_out).createSync(recursive: true);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1014, 467);
    addTearDown(tester.view.reset);
    final strategy = FocusManager.instance.highlightStrategy;
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() => FocusManager.instance.highlightStrategy = strategy);
    final boundary = GlobalKey();
    final nodes = List.generate(3, (_) => FocusNode());
    for (final node in nodes) {
      addTearDown(node.dispose);
    }
    await tester.pumpWidget(
      AppWindow(
        debugShowCheckedModeBanner: false,
        home: RepaintBoundary(
          key: boundary,
          child: Row(
            children: [
              for (final (i, focus) in nodes.indexed)
                Expanded(child: _panel(i, focus)),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.text('字体大小').at(1)));
    final press = await tester.startGesture(
      tester.getCenter(find.text('字体大小').first),
    );
    nodes.last.requestFocus();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expect(nodes.last.hasFocus, isTrue);
    final render = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(boundary),
    );
    await tester.runAsync(() async {
      final image = await render.toImage(pixelRatio: 1.5);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$_out/flux-controls.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
    await press.cancel();
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('检查下拉选项的大字换行、键盘高亮与已选状态', (tester) async {
    if (_out.isEmpty) return;
    expect(
      await tester.runAsync(() => loadPreviewCjkFont(family: _font)),
      isTrue,
    );
    Directory(_out).createSync(recursive: true);
    const width = 338.0;
    const height = 474.0;
    const ratio = 1.5;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(width, height);
    addTearDown(tester.view.reset);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final frames = <ui.Image>[];
    for (var i = 0; i < 3; i++) {
      final (label, platform, input, theme) = _environment(i);
      final anchor = GlobalKey();
      final colors = theme.colors;
      final scale = i == 1 ? 1.35 : 1.0;
      await tester.pumpWidget(
        RepaintBoundary(
          key: anchor,
          child: AppWindow(
            theme: theme,
            themeMode: FluxThemeMode.light,
            debugShowCheckedModeBanner: false,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: FluxAdaptiveScope(
                platform: platform,
                input: input,
                child: FluxTheme(data: theme, child: child!),
              ),
            ),
            home: ColoredBox(
              color: colors.page,
              child: Padding(
                padding: const EdgeInsets.all(22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            label,
                            style: theme.text.title.copyWith(
                              color: colors.foreground,
                            ),
                          ),
                        ),
                        FluxSpinner(size: 20, semanticLabel: '正在加载'),
                      ],
                    ),
                    const SizedBox(height: 24),
                    Text(
                      '默认排序',
                      style: theme.text.label.copyWith(color: colors.secondary),
                    ),
                    const SizedBox(height: 8),
                    FluxDropdown<int>(
                      value: 1,
                      isExpanded: true,
                      items: const [
                        FluxDropdownItem(
                          value: 0,
                          label: '最新发布',
                          subtitle: '按话题创建时间排序',
                        ),
                        FluxDropdownItem(
                          value: 1,
                          label: '最近活动',
                          subtitle: '有新回复的话题排在前面',
                        ),
                        FluxDropdownItem(
                          value: 2,
                          label: '热门话题',
                          subtitle: '按近期讨论热度排序',
                        ),
                        FluxDropdownItem(
                          value: 3,
                          label: '我的收藏',
                          enabled: false,
                        ),
                      ],
                      onChanged: (_) {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 240));
      await tester.tap(find.text('最近活动'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 420));
      if (i == 2) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump(const Duration(milliseconds: 120));
      }
      expect(find.text('热门话题'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final render = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(anchor),
      );
      final frame = await tester.runAsync(
        () => render.toImage(pixelRatio: ratio),
      );
      frames.add(frame!);
      canvas.drawImage(frame, Offset(width * ratio * i, 0), Paint());
      await tester.pumpWidget(const SizedBox.shrink());
    }
    final picture = recorder.endRecording();
    await tester.runAsync(() async {
      final image = await picture.toImage(
        (width * 3 * ratio).round(),
        (height * ratio).round(),
      );
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$_out/flux-dropdown.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
    picture.dispose();
    for (final frame in frames) {
      frame.dispose();
    }
  });

  testWidgets('导出实际组件目录和手机视口内的键盘菜单', (tester) async {
    if (_out.isEmpty) return;
    final locale = LocaleSettings.currentLocale;
    LocaleSettings.setLocaleSync(AppLocale.zh);
    addTearDown(() => LocaleSettings.setLocaleSync(locale));
    final family = FluxTypeScale.systemFamily(TargetPlatform.windows)!;
    await tester.runAsync(() async {
      expect(await loadPreviewCjkFont(family: family), isTrue);
      await (FontLoader(
            'packages/material_symbols_icons/MaterialSymbolsRounded',
          )..addFont(
            rootBundle.load(
              'packages/material_symbols_icons/lib/fonts/MaterialSymbolsRounded.ttf',
            ),
          ))
          .load();
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 960);
    addTearDown(tester.view.reset);
    Directory(_out).createSync(recursive: true);
    final root = GlobalKey();
    Future<void> export(String filename) async {
      final render = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(root),
      );
      await tester.runAsync(() async {
        final image = await render.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$_out/$filename.png')
            .writeAsBytes(Uint8List.sublistView(bytes!));
        image.dispose();
      });
    }

    await tester.pumpWidget(
      RepaintBoundary(
        key: root,
        child: TranslationProvider(child: const FluxGallery()),
      ),
    );
    await tester.pumpAndSettle();
    await export('flux-gallery');
    await tester.tap(find.text(t.gallery_fields).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.gallery_phone));
    await tester.pumpAndSettle();
    Finder preview(Finder matcher) => find.descendant(
      of: find.byType(GalleryPreviewScope),
      matching: matcher,
    );
    await tester.enterText(preview(find.byType(EditableText)), 'Flux UI');
    await tester.pumpAndSettle();
    await tester.tap(preview(find.byType(FluxCheckboxRow)));
    await tester.pumpAndSettle();
    await tester.tap(preview(find.byType(FluxDropdown<int>)));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(preview(find.text(t.search_sortLatestTopic)), findsOneWidget);
    await export('flux-gallery-phone');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
