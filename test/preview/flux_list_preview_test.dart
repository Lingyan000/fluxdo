import 'dart:io';
import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/theme/seed_palette.dart';

import '../helpers/preview_fonts.dart';

const _out = String.fromEnvironment('FLUX_LIST_PREVIEW_DIR');
const _frames = bool.fromEnvironment('FLUX_LIST_FRAMES');
const _width = 218.0;
const _font = 'ListPreview';

FluxThemeData _theme(Brightness brightness) {
  const seed = FluxSwatches.teal;
  final theme = buildAppTheme(
    buildSeedPalette(seedColor: seed, brightness: brightness),
    AppColors.material(brightness),
    UiShapes.standard,
    const ThemeState(mode: FluxThemeMode.system, seedColor: seed),
    fullscreenSwipeBack: false,
    pageBackground: false,
  );
  return theme.copyWith(textTheme: theme.textTheme.apply(fontFamily: _font));
}

Widget _sample(FocusNode focus) => FluxListGroup(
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
);

/// 传 FLUX_LIST_PREVIEW_DIR 导出真实输入状态。可选 FLUX_LIST_FRAMES 导出 25 fps 序列。
void main() {
  testWidgets('分段列表明暗主题与键鼠、触摸状态预览', (tester) async {
    if (_out.isEmpty) return;
    final loaded = await tester.runAsync(
      () => loadPreviewCjkFont(family: _font),
    );
    expect(loaded, isTrue, reason: '请将 PREVIEW_CJK_FONT 指向可用的中文字体');
    Directory(_out).createSync(recursive: true);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 260);
    addTearDown(tester.view.reset);
    final strategy = FocusManager.instance.highlightStrategy;
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() => FocusManager.instance.highlightStrategy = strategy);
    final boundary = GlobalKey();
    final snapshots = <Brightness, List<ui.Image>>{};
    addTearDown(() {
      for (final image in snapshots.values.expand((row) => row)) {
        image.dispose();
      }
    });

    Future<ui.Image> capture() async {
      final render = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(boundary),
      );
      return (await tester.runAsync(() => render.toImage(pixelRatio: 2)))!;
    }

    Future<void> save(String name) async {
      final image = await capture();
      await tester.runAsync(() async {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$_out/$name.png').writeAsBytes(png!.buffer.asUint8List());
        image.dispose();
      });
    }

    for (final brightness in [Brightness.light, Brightness.dark]) {
      final focus = FocusNode();
      addTearDown(focus.dispose);
      final theme = _theme(brightness);
      final images = snapshots[brightness] = [];
      await tester.pumpWidget(
        AppWindow(
          key: ValueKey(brightness),
          debugShowCheckedModeBanner: false,
          theme: theme,
          home: FluxScaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  RepaintBoundary(
                    key: boundary,
                    child: ColoredBox(
                      color: theme.colors.page,
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: SizedBox(width: _width, child: _sample(focus)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final center = tester.getCenter(find.text('字体大小'));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      var sequence = 0;
      Future<void> hold(int count) async {
        if (!_frames) {
          await tester.pumpAndSettle();
          return;
        }
        await tester.pump();
        for (var i = 0; i < count; i++) {
          await tester.pump(const Duration(milliseconds: 40));
          await save(
            '${brightness.name}-${(sequence++).toString().padLeft(3, '0')}',
          );
        }
      }

      await hold(12);
      images.add(await capture());
      await mouse.moveTo(center);
      await hold(20);
      images.add(await capture());
      await mouse.down(center);
      await hold(20);
      images.add(await capture());
      await mouse.up();
      await hold(12);
      await mouse.moveTo(Offset.zero);
      await hold(12);
      focus.requestFocus();
      await hold(23);
      images.add(await capture());
      focus.unfocus();
      await hold(15);
      await mouse.removePointer();
      await tester.pumpAndSettle();
    }

    // 并列展示同一位置的截图，不为预览重画控件轮廓。
    const labels = ['静止', '鼠标悬停', '按住', '键盘聚焦'];
    final width = snapshots.values.first.first.width / 2;
    final height = snapshots.values.first.first.height / 2;
    tester.view.physicalSize = Size(width * labels.length, height * 2 + 48);
    final theme = _theme(Brightness.light);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: ColoredBox(
            color: theme.colors.page,
            child: Column(
              children: [
                SizedBox(
                  height: 48,
                  child: Row(
                    children: [
                      for (final label in labels)
                        SizedBox(
                          width: width,
                          child: Center(
                            child: Text(
                              label,
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                for (final row in snapshots.values)
                  Row(
                    children: [
                      for (final image in row)
                        RawImage(image: image, width: width, height: height),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await save('flux-list');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
