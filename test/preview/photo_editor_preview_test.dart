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
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:fluxdo/widgets/markdown_editor/app_image_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/canvas.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/label_dialog.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/layers.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/look.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/toolbar.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/preview_fonts.dart';

const _out = String.fromEnvironment('FLUX_LIST_PREVIEW_DIR');
const _font = 'EditorPreview';

/// 一张不需要网络、包含渐变与锐利边缘的测试底图。
Future<Uint8List> _sample() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final paint = Paint()
    ..shader = ui.Gradient.linear(
      Offset.zero,
      const Offset(0, 320),
      const [Color(0xff204955), Color(0xff82B8AB), Color(0xffF7DAAD)],
      const [0, .55, 1],
    );
  canvas.drawPaint(paint);
  canvas.drawCircle(
    const Offset(488, 187),
    67,
    Paint()..color = const Color(0xffffe4af),
  );
  for (final (height, color, dx) in const [
    (260, Color(0xff638f8c), .0),
    (330, Color(0xff356769), 108.0),
    (405, Color(0xff153c47), -60.0),
  ]) {
    canvas.save();
    canvas.translate(dx, height.toDouble());
    canvas.drawPath(
      Path()
        ..moveTo(-180, 120)
        ..lineTo(64, -22)
        ..lineTo(117, -10)
        ..lineTo(230, -103)
        ..lineTo(392, 14)
        ..lineTo(432, 4)
        ..lineTo(508, 38)
        ..lineTo(720, -66)
        ..lineTo(900, 32)
        ..lineTo(900, 480)
        ..lineTo(-180, 480)
        ..close(),
      Paint()..color = color,
    );
    canvas.restore();
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(720, 480);
  picture.dispose();
  final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
  image.dispose();
  return Uint8List.sublistView(data);
}

Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var n = 0; n < 150 && !done(); n++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(done(), isTrue);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late final Uint8List source;
  final boundary = GlobalKey();
  Uint8List? result;
  setUpAll(() async {
    source = await _sample();
    if (_out.isEmpty) return;
    Directory(_out).createSync(recursive: true);
    expect(await loadPreviewCjkFont(family: _font), isTrue);
    await (FontLoader('packages/material_symbols_icons/MaterialSymbolsRounded')
          ..addFont(
            rootBundle.load(
              'packages/material_symbols_icons/lib/fonts/MaterialSymbolsRounded.ttf',
            ),
          ))
        .load();
  });

  Future<void> snapshot(WidgetTester tester, String name) async {
    if (_out.isEmpty) return;
    final box = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(boundary),
    );
    await tester.runAsync(() async {
      final image = await box.toImage(pixelRatio: 1.5);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$_out/flux-editor-$name.png')
          .writeAsBytes(Uint8List.sublistView(bytes!));
      image.dispose();
    });
  }

  PhotoCanvas canvas(WidgetTester tester) =>
      tester.widget<PhotoCanvas>(find.byType(PhotoCanvas));
  Future<void> open(
    WidgetTester tester,
    Size size, {
    bool desktop = false,
    double scale = 1,
  }) async {
    result = null;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'pref_dialog_blur': false});
    final prefs = await SharedPreferences.getInstance();
    final brightness = desktop ? Brightness.dark : Brightness.light;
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
      platform: desktop ? TargetPlatform.windows : TargetPlatform.android,
      density: desktop ? FluxDensity.compact : FluxDensity.touch,
      textTheme: _out.isEmpty
          ? base.textTheme
          : base.textTheme.apply(fontFamily: _font),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: TranslationProvider(
          child: AppWindow(
            debugShowCheckedModeBanner: false,
            theme: theme,
            locale: const Locale('zh'),
            supportedLocales: const [Locale('zh')],
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: RepaintBoundary(key: boundary, child: child!),
            ),
            home: Builder(
              builder: (context) => Center(
                child: FluxButton(
                  onPressed: () async =>
                      result = await showAppImageEditor(context, bytes: source),
                  child: const Text('进入编辑'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('进入编辑'));
    await tester.pump();
    await _until(tester, () => find.byType(PhotoCanvas).evaluate().isNotEmpty);
  }

  Future<void> choose(WidgetTester tester, String name) async {
    final item = find.text(name).first;
    if (item.hitTestable().evaluate().isEmpty) await tester.ensureVisible(item);
    await tester.pumpAndSettle();
    await tester.tap(item);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Future<void> draw(WidgetTester tester) async {
    final center = tester.getCenter(find.byType(PhotoCanvas));
    final gesture = await tester.startGesture(center + const Offset(25, 31));
    await gesture.moveBy(const Offset(22, -21));
    await tester.pump();
    await gesture.moveBy(const Offset(18, -20));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
  }

  testWidgets('手机标注、校正裁框并完成导出，尺寸与编辑区一致', (tester) async {
    await open(tester, const Size(390, 780));
    final history = canvas(tester).history;
    expect(
      tester.widget<PhotoToolbar>(find.byType(PhotoToolbar)).side,
      isFalse,
    );
    await choose(tester, '标注');
    await choose(tester, '箭头');
    await draw(tester);
    expect(history.current.layers, hasLength(1));
    expect(
      (history.current.layers.single.graphic as InkGraphic).tool,
      MarkTool.arrow,
    );
    await snapshot(tester, 'mobile');
    await choose(tester, '裁剪/旋转');
    await choose(tester, '1:1');
    expect(history.current.frame.crop.size, const Size(480, 480));
    await snapshot(tester, 'crop');
    await tester.tap(find.text('完成'));
    await _until(tester, () => result != null);
    final edited = img.decodePng(result!)!;
    expect((edited.width, edited.height), (480, 480));
    expect(edited.any((p) => p.r > 210 && p.g < 110), isTrue);
    expect(find.byType(AppImageEditor), findsNothing);
  });

  testWidgets('桌面调色、取消滑动、快捷键撤销重做、未保存提示', (tester) async {
    await open(tester, const Size(1050, 670), desktop: true);
    final history = canvas(tester).history;
    expect(tester.widget<PhotoToolbar>(find.byType(PhotoToolbar)).side, isTrue);
    await choose(tester, '调整');
    await choose(tester, '对比度');
    final track = find.byType(FluxSlider);
    final center = tester.getCenter(track);
    final slide = await tester.startGesture(center);
    await slide.moveBy(const Offset(36, 0));
    await tester.pump();
    expect(history.current.look.tuning[PhotoTune.contrast], greaterThan(0));
    await slide.cancel();
    await tester.pumpAndSettle();
    expect(history.modified, isFalse);
    expect(history.previewing, isFalse);
    await tester.tapAt(center + const Offset(44, 0));
    await tester.pumpAndSettle();
    expect(history.canUndo, isTrue);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.pumpAndSettle();
    expect(history.modified, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(history.modified, isTrue);
    await choose(tester, '滤镜');
    await choose(tester, '暖调');
    expect(history.current.look.filter, PhotoFilter.warm);
    await snapshot(tester, 'desktop');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('关闭图片编辑器？'), findsOneWidget);
    await choose(tester, '取消');
    expect(find.byType(AppImageEditor), findsOneWidget);
    await tester.tap(find.byType(AppCloseButton));
    await tester.pumpAndSettle();
    await choose(tester, '舍弃');
    expect(result, isNull);
    expect(find.byType(AppImageEditor), findsNothing);
  });

  testWidgets('长图裁剪后再改文字，未拖动滑杆时沿用原字号和行宽', (tester) async {
    await open(tester, const Size(390, 780));
    final context = tester.element(find.byType(PhotoCanvas));
    final creating = editPhotoLabel(context, const Size(6000, 250));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), '全景图');
    await choose(tester, '确定');
    final initial = (await creating)!;
    expect(initial.fontSize, closeTo(17.5, 1e-6));
    final editing = editPhotoLabel(context, const Size(120, 800), initial);
    await tester.pumpAndSettle();
    final slider = tester.widget<FluxSlider>(
      find.descendant(
        of: find.byType(FluxAlertDialog),
        matching: find.byType(FluxSlider),
      ),
    );
    expect(slider.value, closeTo(.07, 1e-6));
    await tester.enterText(find.byType(EditableText), '全景图局部');
    await choose(tester, '确定');
    final result = (await editing)!;
    expect(result.text, '全景图局部');
    expect(result.fontSize, initial.fontSize);
    expect(result.maxWidth, initial.maxWidth);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('窄屏大字下文字、表情和删除操作可用，旋转后保留图层', (tester) async {
    await open(tester, const Size(320, 680), scale: 1.4);
    final history = canvas(tester).history;
    await choose(tester, '文字');
    await tester.enterText(find.byType(EditableText), 'Flux');
    await tester.pumpAndSettle();
    await choose(tester, '确定');
    expect((history.current.layers.single.graphic as PhotoLabel).text, 'Flux');
    await choose(tester, '表情');
    await tester.enterText(find.byType(EditableText), '😀');
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(GridView), matching: find.text('😀')),
    );
    await tester.pumpAndSettle();
    expect((history.current.layers.last.graphic as PhotoLabel).emoji, isTrue);
    tester.view.physicalSize = const Size(680, 320);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(history.current.layers, hasLength(2));
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pumpAndSettle();
    expect(history.current.layers, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
