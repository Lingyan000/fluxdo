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
import 'package:fluxdo/models/sticker.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/sticker_favorites_service.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/widgets/markdown_editor/app_image_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/canvas.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/geometry.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/label_dialog.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/layers.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/look.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/toolbar.dart';
import 'package:fluxdo/widgets/markdown_editor/sticker_picker.dart';
import 'package:fluxdo/widgets/markdown_editor/sticker_preview.dart';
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
  Future<FluxThemeData> open(
    WidgetTester tester,
    Size size, {
    bool desktop = false,
    double scale = 1,
    Brightness? appearance,
    Color seed = FluxSwatches.teal,
    ThemeStyle style = ThemeStyle.material,
  }) async {
    result = null;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'pref_dialog_blur': false});
    final prefs = await SharedPreferences.getInstance();
    final brightness =
        appearance ?? (desktop ? Brightness.dark : Brightness.light);
    final base = buildAppTheme(
      buildSeedPalette(seedColor: seed, brightness: brightness),
      AppColors.material(brightness),
      UiShapes.standard,
      ThemeState(mode: FluxThemeMode.system, seedColor: seed),
      fullscreenSwipeBack: false,
      pageBackground: false,
      style: style,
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
            navigatorKey: navigatorKey,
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
    return theme;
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

  for (final brightness in Brightness.values) {
    testWidgets('图片编辑沿用宿主的 ${brightness.name} 配色和控件风格', (tester) async {
      final theme = await open(
        tester,
        const Size(390, 780),
        appearance: brightness,
        seed: FluxSwatches.indigo,
        style: brightness == Brightness.dark
            ? const ThemeStyle(
                controls: ControlStyle.ink,
                navIndicator: NavIndicatorStyle.bar,
              )
            : ThemeStyle.material,
      );
      final panel = FluxTheme.of(tester.element(find.byType(PhotoToolbar)));
      expect(panel.brightness, brightness);
      expect(panel.colors.accent, theme.colors.accent);
      expect(panel.colors.onAccent, theme.colors.onAccent);
      expect(panel.colors.selected, theme.colors.selected);
      expect(panel.colors.surface, theme.colors.surface);
      expect(
        panel.navigationBarTheme.indicatorColor,
        theme.navigationBarTheme.indicatorColor,
      );
      await choose(tester, '滤镜');
      await choose(tester, '暖调');
      final name = tester.widget<Text>(find.text('暖调'));
      expect(name.style?.color, FluxSwatches.white);
      expect(canvas(tester).history.modified, isTrue);
    });
  }

  testWidgets('窄屏大字下实色顶栏保留独立底色和高光，底栏选中标记跟随主题', (tester) async {
    final theme = await open(tester, const Size(320, 680), scale: 1.4);
    final groups = find.descendant(
      of: find.byType(FluxPageBar),
      matching: find.byType(FluxBarActionGroup),
    );
    expect(groups, findsNWidgets(5));
    expect(
      find.descendant(
        of: find.byType(FluxPageBar),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );
    final frames = [for (var i = 0; i < 5; i++) tester.getRect(groups.at(i))]
      ..sort((a, b) => a.left.compareTo(b.left));
    for (final (i, rect) in frames.indexed) {
      expect(rect.width, greaterThanOrEqualTo(theme.density.minTarget));
      if (i > 0) expect(rect.left, greaterThanOrEqualTo(frames[i - 1].right));
      expect(
        FluxBarSurface.blurActiveOf(tester.element(groups.at(i))),
        isFalse,
      );
      expect(
        FluxBarSurface.edgeProgressOf(tester.element(groups.at(i))),
        closeTo(1, .001),
      );
    }
    final bar = find.byType(FluxNavigationBar);
    final style = FluxTheme.of(tester.element(bar)).navigationBarTheme;
    expect(style, theme.navigationBarTheme);
    expect(
      tester.widget<FluxNavigationBar>(bar).selectedIndex,
      PhotoTool.crop.index,
    );
    await choose(tester, '滤镜');
    await choose(tester, '暖调');
    expect(
      tester.widget<FluxNavigationBar>(bar).selectedIndex,
      PhotoTool.filter.index,
    );
    expect(
      tester.getRect(groups.at(2)).right,
      lessThanOrEqualTo(tester.getRect(groups.at(3)).left),
    );
  });

  testWidgets('手机横滑工具栏只移动列表，点击才切换工具', (tester) async {
    await open(tester, const Size(390, 780));
    final bar = find.byType(FluxNavigationBar);
    int selected() => tester.widget<FluxNavigationBar>(bar).selectedIndex;
    expect(selected(), PhotoTool.crop.index);
    expect(find.text('滤镜').hitTestable(), findsNothing);
    final canvasRect = tester.getRect(find.byType(PhotoCanvas));
    await tester.drag(bar, const Offset(-180, 0));
    await tester.pumpAndSettle();
    expect(selected(), PhotoTool.crop.index);
    expect(find.text('滤镜').hitTestable(), findsOneWidget);
    await choose(tester, '滤镜');
    expect(selected(), PhotoTool.filter.index);
    expect(tester.getRect(find.byType(PhotoCanvas)), canvasRect);
    expect(canvas(tester).history.modified, isFalse);
  });

  testWidgets('校正时刻度跟手，画布不跳动，取消和撤销不残留预览', (tester) async {
    await open(tester, const Size(390, 780));
    final history = canvas(tester).history;
    final rect = tester.getRect(find.byType(PhotoCanvas));
    expect(find.text('垂直翻转'), findsNothing);
    await choose(tester, '水平');
    final ruler = find.byType(FluxSlider);
    final center = tester.getCenter(ruler);
    final touch = await tester.startGesture(center);
    await touch.moveBy(const Offset(90, 0));
    await tester.pumpAndSettle();
    expect(history.current.frame.correction.horizontal, lessThan(0));
    expect(history.previewing, isTrue);
    expect(tester.getRect(find.byType(PhotoCanvas)), rect);
    expect(tester.getCenter(ruler), center);
    expect(find.byType(AppCloseButton).hitTestable(), findsNothing);
    await touch.cancel();
    await tester.pumpAndSettle();
    expect(history.modified, isFalse);
    expect(history.canUndo, isFalse);
    expect(find.byType(AppCloseButton).hitTestable(), findsOneWidget);
    await choose(tester, '垂直');
    await tester.drag(ruler, const Offset(-80, 0));
    await tester.pumpAndSettle();
    expect(history.current.frame.correction.vertical, greaterThan(0));
    history.undo();
    await tester.pumpAndSettle();
    expect(history.modified, isFalse);
    await choose(tester, '扭曲');
    await tester.drag(ruler, const Offset(-80, 0));
    await tester.pumpAndSettle();
    expect(history.current.frame.correction.distortion, greaterThan(0));
    history.undo();
    await tester.pumpAndSettle();
    expect(history.modified, isFalse);
    await choose(tester, '自由变换');
    final view = PhotoViewport(
      bounds: history.current.frame.bounds,
      box: rect.size,
      inset: 12,
    );
    await tester.dragFrom(
      rect.topLeft + view.local(Offset.zero),
      const Offset(40, 30),
    );
    await tester.pumpAndSettle();
    expect(history.current.frame.correction.quad.a.dx, greaterThan(0));
    await choose(tester, '确定');
    history.undo();
    await tester.pumpAndSettle();
    expect(history.modified, isFalse);
  });

  testWidgets('标注文字先摆放再输入，空占位不入历史，样式和位置一起保存', (tester) async {
    await open(tester, const Size(390, 780));
    final history = canvas(tester).history;
    await choose(tester, '标注');
    await choose(tester, '文字');
    expect(history.modified, isFalse);
    expect(history.canUndo, isFalse);
    expect(find.byType(EditableText), findsNothing);
    final center = tester.getCenter(find.byType(PhotoCanvas));
    await tester.dragFrom(center, const Offset(50, 0));
    await tester.pumpAndSettle();
    expect(history.modified, isFalse);
    await tester.tapAt(center + const Offset(50, 0));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), '你好');
    await choose(tester, '样式');
    await choose(tester, '描边');
    await choose(tester, '加粗');
    await choose(tester, '阴影');
    await choose(tester, '左对齐');
    await choose(tester, '字体');
    await choose(tester, '等宽');
    await choose(tester, '确定');
    final layer = history.current.layers.single;
    final label = layer.graphic as PhotoLabel;
    expect(label.text, '你好');
    expect(label.fontFamily, 'monospace');
    expect(label.align, TextAlign.left);
    expect(label.bold && label.shadow && label.outline, isTrue);
    expect(
      layer.position.dx,
      greaterThan(history.current.frame.crop.center.dx),
    );
    await tester.tapAt(center - const Offset(110, 62));
    await tester.pumpAndSettle();
    expect(canvas(tester).selection, isNull);
    await tester.tapAt(center + const Offset(50, 0));
    await tester.pumpAndSettle();
    expect(canvas(tester).selection, 0);
    expect(history.current.layers, hasLength(1));
    history.undo();
    await tester.pumpAndSettle();
    expect(history.modified, isFalse);
  });

  testWidgets('桌面文字输入占整行，预览对齐不改变输入方向或选区', (tester) async {
    await open(tester, const Size(1100, 720), desktop: true);
    await choose(tester, '文字');
    final field = find.byType(FluxTextField);
    final input = find.byType(EditableText);
    expect(
      tester.getSize(field).width,
      tester.getSize(find.byType(PhotoLabelEditor)).width,
    );
    final editor = tester.widget<EditableText>(input);
    expect(editor.textAlign, TextAlign.start);
    expect(editor.minLines, greaterThanOrEqualTo(2));
    await tester.enterText(input, '周末去海边\n下午三点');
    await tester.pumpAndSettle();
    final value = editor.controller.value;
    await choose(tester, '右对齐');
    expect(tester.widget<EditableText>(input).textAlign, TextAlign.start);
    expect(editor.controller.value, value);
    final history = canvas(tester).history;
    expect(
      (history.current.layers.single.graphic as PhotoLabel).align,
      TextAlign.right,
    );
    await choose(tester, '取消');
    expect(history.modified, isFalse);
  });

  testWidgets('桌面贴纸可以连续点选、拖放到缩放后的指定位置，拖出图片不添加', (tester) async {
    await open(tester, const Size(1100, 720), desktop: true);
    await choose(tester, '标注');
    await choose(tester, '贴纸');
    final area = find.byType(PhotoCanvas);
    final history = canvas(tester).history;
    final cell = find.descendant(
      of: find.byType(GridView),
      matching: find.text('😀'),
    );
    expect(find.text('表情包'), findsOneWidget);
    expect(find.text('导入'), findsOneWidget);
    expect(find.byType(EditableText), findsNothing);
    for (var i = 0; i < 2; i++) {
      await tester.tap(cell, kind: ui.PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
    }
    final layers = history.current.layers;
    expect(layers, hasLength(2));
    expect(layers.first.position, isNot(layers.last.position));
    expect((layers.first.graphic as PhotoLabel).fill, LabelFill.none);
    final state = tester.state<PhotoCanvasState>(area);
    final center = tester.getCenter(area);
    Future<void> drop(Offset target) async {
      final from = tester.getCenter(cell);
      await tester.dragFrom(
        from,
        target - from,
        kind: ui.PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
    }

    await drop(tester.getTopLeft(area) + const Offset(10, 8));
    expect(history.current.layers, hasLength(2));
    state.zoomBy(1.5);
    await tester.pumpAndSettle();
    const shift = Offset(-130, -76);
    await drop(center + shift);
    expect(history.current.layers, hasLength(3));
    final frame = history.current.frame;
    final view = PhotoViewport(
      bounds: frame.crop,
      box: tester.getSize(area),
      zoom: 1.5,
    );
    final expected = frame.toSource(frame.crop.center + shift / view.scale);
    expect(
      (history.current.layers.last.position - expected).distance,
      lessThan(.01),
    );
    history.undo();
    await tester.pumpAndSettle();
    expect(history.current.layers, layers);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('桌面收藏贴纸拖入画布后可以原位换成表情，再撤销替换', (tester) async {
    await open(tester, const Size(1100, 720), desktop: true);
    final prefs = await SharedPreferences.getInstance();
    final bytes = img.encodePng(
      img.Image(width: 48, height: 48, numChannels: 4),
    );
    final item = StickerItem(
      id: 'local',
      name: '透明小图',
      url: Uri.dataFromBytes(bytes, mimeType: 'image/png').toString(),
      width: 48,
      height: 48,
      groupId: '',
    );
    await StickerFavoritesService(prefs).save([
      StickerFavoriteCategory(
        id: StickerFavoriteCategory.defaultId,
        name: '',
        items: [item],
      ),
    ]);
    final history = canvas(tester).history;
    await choose(tester, '标注');
    await choose(tester, '贴纸');
    await choose(tester, '表情包');
    final start = tester.getCenter(find.byType(StickerGridCell));
    final target =
        tester.getCenter(find.byType(PhotoCanvas)) + const Offset(78, -50);
    await tester.dragFrom(
      start,
      target - start,
      kind: ui.PointerDeviceKind.mouse,
    );
    await _until(tester, () => history.current.layers.isNotEmpty);
    await tester.tap(find.bySemanticsLabel('水平翻转').first);
    await tester.pumpAndSettle();
    final old = history.current.layers.single;
    expect(old.graphic, isA<PhotoSticker>());
    expect(old.flipped, isTrue);
    expect(old.position.dx, greaterThan(history.current.frame.crop.center.dx));
    await tester.tapAt(target);
    await tester.pumpAndSettle();
    await choose(tester, '表情');
    await tester.tap(
      find.descendant(of: find.byType(GridView), matching: find.text('😀')),
    );
    await tester.pumpAndSettle();
    final next = history.current.layers.single;
    expect(next.position, old.position);
    expect(next.flipped, isTrue);
    expect((next.graphic as PhotoLabel).emoji, isTrue);
    history.undo();
    await tester.pumpAndSettle();
    expect(history.current.layers.single, same(old));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('贴纸选择后面板保持打开，可在画布移动并翻转原图', (tester) async {
    await open(tester, const Size(390, 780));
    final history = canvas(tester).history;
    await choose(tester, '标注');
    await choose(tester, '贴纸');
    await choose(tester, '表情包');
    final picker = tester.widget<StickerPicker>(find.byType(StickerPicker));
    expect(picker.onStickerSelected, isNull);
    picker.onImageSelected!(
      StickerItem(
        id: 'local',
        name: '测试图',
        url: Uri.dataFromBytes(source, mimeType: 'image/png').toString(),
        width: 720,
        height: 480,
        groupId: '',
      ),
    );
    await _until(tester, () => history.current.layers.isNotEmpty);
    expect(history.current.layers.single.graphic, isA<PhotoSticker>());
    final center = history.current.layers.single.position;
    await tester.drag(find.byType(PhotoCanvas), const Offset(-42, 32));
    await tester.pumpAndSettle();
    expect(history.current.layers.single.position.dx, lessThan(center.dx));
    await tester.tap(find.bySemanticsLabel('水平翻转').first);
    await tester.pumpAndSettle();
    expect(history.current.layers.single.flipped, isTrue);
    expect(find.byType(StickerPicker), findsOneWidget);
    history.undo();
    await tester.pumpAndSettle();
    expect(history.current.layers.single.flipped, isFalse);
  });

  testWidgets('手写签名可清空和插入，画布上的复制、镜像和删除只改选中图层', (tester) async {
    await open(tester, const Size(390, 780));
    final history = canvas(tester).history;
    await choose(tester, '标注');
    await choose(tester, '签名');
    final pad = find.bySemanticsLabel('在这里手写签名');
    await tester.drag(pad, const Offset(72, -30));
    await tester.pumpAndSettle();
    await choose(tester, '清除');
    expect(find.text('在这里手写签名'), findsOneWidget);
    await tester.drag(pad, const Offset(86, 40));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate((w) => w is FluxIconButton && w.label == '确定'),
    );
    await tester.pumpAndSettle();
    expect(history.current.layers.single.graphic, isA<PhotoSignature>());
    await tester.tap(find.bySemanticsLabel('复制图层').first);
    await tester.pumpAndSettle();
    expect(history.current.layers, hasLength(2));
    await tester.tap(find.bySemanticsLabel('水平翻转').first);
    await tester.pumpAndSettle();
    expect(history.current.layers.last.flipped, isTrue);
    expect(history.current.layers.first.flipped, isFalse);
    await tester.tap(find.bySemanticsLabel('删除').first);
    await tester.pumpAndSettle();
    expect(history.current.layers, hasLength(1));
  });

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
    await choose(tester, '裁剪');
    await choose(tester, '画幅');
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

  testWidgets('桌面翻转与旋转同行，悬停不重复提示，文字输入与样式并用', (tester) async {
    await open(tester, const Size(1240, 820), desktop: true);
    final history = canvas(tester).history;
    Finder action(String label) =>
        find.byWidgetPredicate((w) => w is FluxIconButton && w.label == label);
    final mirror = action('水平翻转');
    final turn = action('逆时针旋转 90°');
    expect(action('垂直翻转'), findsNothing);
    expect(tester.getCenter(mirror).dy, tester.getCenter(turn).dy);
    expect(find.byType(PhotoOption), findsNWidgets(6));
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(mirror));
    await mouse.down(tester.getCenter(mirror));
    await mouse.up();
    await tester.pumpAndSettle();
    expect(history.current.frame, history.initial.frame.flip());
    await choose(tester, '重置');
    await mouse.moveTo(tester.getCenter(find.text('文字')));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('文字'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(PhotoToolbar),
        matching: find.byType(FluxTooltip),
      ),
      findsNothing,
    );
    await mouse.down(tester.getCenter(find.text('文字')));
    await mouse.up();
    await mouse.removePointer();
    await tester.pumpAndSettle();
    expect(find.text('键盘'), findsNothing);
    expect(find.text('字体大小'), findsOneWidget);
    await tester.enterText(find.byType(EditableText), 'Flux');
    await choose(tester, '加粗');
    await choose(tester, '文字');
    expect(find.byType(EditableText), findsOneWidget);
    tester.view.physicalSize = const Size(580, 780);
    await tester.pumpAndSettle();
    expect(
      tester.widget<PhotoToolbar>(find.byType(PhotoToolbar)).side,
      isFalse,
    );
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      'Flux',
    );
    expect(find.text('键盘'), findsNothing);
    expect(find.text('字体大小'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(EditableText), findsNothing);
    expect((history.current.layers.single.graphic as PhotoLabel).bold, isTrue);
    expect(result, isNull);
  });

  testWidgets('桌面标注直接选择箭头和粗细，滚动参数不带走主工具', (tester) async {
    await open(tester, const Size(1240, 820), desktop: true);
    await choose(tester, '标注');
    expect(find.text('更多'), findsNothing);
    expect(find.text('虚线'), findsOneWidget);
    expect(find.text('透明度'), findsOneWidget);
    expect(find.text('粗细'), findsOneWidget);
    await tester.tap(find.text('双端箭头'), kind: ui.PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(canvas(tester).pen!.tips, ArrowTips.both);
    await choose(tester, '起点箭头');
    expect(canvas(tester).pen!.tips, ArrowTips.start);
    final track = find.byType(FluxSlider).first;
    expect(tester.widget<FluxSlider>(track).relativeExtent, isNull);
    await tester.tapAt(
      tester.getCenter(track),
      kind: ui.PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(canvas(tester).pen!.width, closeTo(20.5, 1));
    tester.view.physicalSize = const Size(840, 490);
    await tester.pumpAndSettle();
    final toolbar = find.byType(PhotoToolbar);
    final top = tester.getTopLeft(toolbar);
    await tester.ensureVisible(find.text('透明度'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(toolbar), top);
    expect(find.text('裁剪').hitTestable(), findsOneWidget);
    await choose(tester, '裁剪');
    expect(find.text('重置').hitTestable(), findsOneWidget);
    tester.view.physicalSize = const Size(560, 760);
    await tester.pumpAndSettle();
    expect(
      tester.widget<FluxSlider>(find.byType(FluxSlider)).relativeExtent,
      isNull,
    );
    await choose(tester, '标注');
    expect(find.text('更多'), findsNothing);
    expect(canvas(tester).pen!.tips, ArrowTips.start);
  });

  testWidgets('桌面调色、取消滑动、快捷键撤销重做、未保存提示', (tester) async {
    await open(tester, const Size(1050, 670), desktop: true);
    final history = canvas(tester).history;
    expect(tester.widget<PhotoToolbar>(find.byType(PhotoToolbar)).side, isTrue);
    await choose(tester, '调节');
    await choose(tester, '对比度');
    final track = find.byType(FluxSlider);
    final center = tester.getCenter(track);
    final slide = await tester.startGesture(
      center,
      kind: ui.PointerDeviceKind.mouse,
    );
    await slide.moveBy(const Offset(36, 0));
    await tester.pump();
    expect(history.current.look.tuning[PhotoTune.contrast], greaterThan(0));
    expect(find.text('裁剪').hitTestable(), findsOneWidget);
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
    PhotoLabel? value;
    PhotoLabel? result;
    void edit(Size size, [PhotoLabel? initial]) {
      final overlay = Overlay.of(context);
      late final OverlayEntry panel;
      panel = OverlayEntry(
        builder: (_) => Align(
          alignment: Alignment.bottomCenter,
          child: PhotoLabelEditor(
            side: false,
            size: size,
            label: initial,
            onPreview: (v) => value = v,
            onCancel: () => panel.remove(),
            onConfirm: () {
              result = value;
              panel.remove();
            },
          ),
        ),
      );
      overlay.insert(panel);
    }

    edit(const Size(6000, 250));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), '全景图');
    await choose(tester, '确定');
    final initial = result!;
    expect(initial.fontSize, closeTo(17.5, 1e-6));
    edit(const Size(120, 800), initial);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate((w) => w is FluxIconButton && w.label == '字体大小'),
    );
    await tester.pumpAndSettle();
    final slider = tester.widget<FluxSlider>(
      find.descendant(
        of: find.byType(PhotoLabelEditor),
        matching: find.byType(FluxSlider),
      ),
    );
    expect(slider.value, closeTo(.07, 1e-6));
    await tester.enterText(find.byType(EditableText), '全景图局部');
    await choose(tester, '确定');
    expect(result!.text, '全景图局部');
    expect(result!.fontSize, initial.fontSize);
    expect(result!.maxWidth, initial.maxWidth);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('窄屏大字下文字、表情和删除操作可用，旋转后保留图层', (tester) async {
    await open(tester, const Size(320, 680), scale: 1.4);
    final history = canvas(tester).history;
    await choose(tester, '文字');
    await tester.enterText(find.byType(EditableText), 'Flux');
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).textAlign,
      TextAlign.start,
    );
    await choose(tester, '确定');
    expect((history.current.layers.single.graphic as PhotoLabel).text, 'Flux');
    await choose(tester, '标注');
    await choose(tester, '贴纸');
    await tester.tap(
      find.byWidgetPredicate((w) => w is FluxIconButton && w.label == '搜索表情'),
    );
    await tester.pumpAndSettle();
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

  testWidgets('未改动时禁用完成，切换工具保留缩放位置，按住对比后恢复', (tester) async {
    await open(tester, const Size(390, 780));
    final area = find.byType(PhotoCanvas);
    final state = tester.state<PhotoCanvasState>(area);
    final history = canvas(tester).history;
    expect(canvas(tester).cropping, isTrue);
    expect(
      tester
          .widget<FluxButton>(find.widgetWithText(FluxButton, '完成'))
          .onPressed,
      isNull,
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(AppImageEditor), findsOneWidget);
    expect(result, isNull);
    final size = tester.getSize(area);
    state.zoomBy(2.4, anchor: Offset(size.width * .75, size.height * .5));
    await tester.pumpAndSettle();
    final center = state.insertionPoint;
    expect(center.dx, greaterThan(360));
    await choose(tester, '标注');
    expect(state.insertionPoint.dx, closeTo(center.dx, .001));
    expect(tester.getSize(area), size);
    await choose(tester, '滤镜');
    await choose(tester, '风格');
    await choose(tester, '电影');
    final look = history.current.look;
    expect(look.filter, PhotoFilter.cinema);
    final touch = await tester.startGesture(
      tester.getCenter(find.bySemanticsLabel('按住查看原图')),
    );
    await tester.pump();
    expect(canvas(tester).compare, isTrue);
    await touch.cancel();
    await tester.pumpAndSettle();
    expect(canvas(tester).compare, isFalse);
    expect(history.current.look, look);
    expect(state.insertionPoint.dx, closeTo(center.dx, .001));
    history.undo();
    await tester.pumpAndSettle();
    expect(history.modified, isFalse);
    await tester.tap(find.byType(AppCloseButton));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(find.byType(AppImageEditor), findsNothing);
  });

  testWidgets('文字预览可取消，多次输入只需撤销一次', (tester) async {
    await open(tester, const Size(390, 780));
    final history = canvas(tester).history;
    await choose(tester, '文字');
    await tester.enterText(find.byType(EditableText), '预览');
    await tester.pumpAndSettle();
    expect(history.previewing, isTrue);
    expect(history.current.layers, hasLength(1));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(history.modified, isFalse);
    expect(history.canUndo, isFalse);
    await choose(tester, '文字');
    await tester.enterText(find.byType(EditableText), '重');
    await tester.enterText(find.byType(EditableText), '重新输入');
    await choose(tester, '浅色底');
    await choose(tester, '确定');
    expect(history.previewing, isFalse);
    expect(
      (history.current.layers.single.graphic as PhotoLabel).fill,
      LabelFill.light,
    );
    history.undo();
    expect(history.modified, isFalse);
    await tester.pumpAndSettle();
  });

  testWidgets('横屏保留当前调节项和数值，单次滑动可独立撤销', (tester) async {
    await open(tester, const Size(320, 680), scale: 1.4);
    final history = canvas(tester).history;
    await choose(tester, '调节');
    await choose(tester, '颜色');
    await choose(tester, '饱和度');
    final slider = find.byType(FluxSlider);
    await tester.drag(slider, const Offset(45, 0));
    await tester.pumpAndSettle();
    final value = history.current.look.tuning[PhotoTune.saturation]!;
    expect(value, lessThan(0));
    tester.view.physicalSize = const Size(680, 320);
    await tester.pumpAndSettle();
    expect(find.text('饱和度').hitTestable(), findsOneWidget);
    expect(tester.widget<FluxSlider>(slider).value, value);
    await tester.drag(slider, const Offset(45, 0));
    await tester.pumpAndSettle();
    expect(history.current.look.tuning[PhotoTune.saturation], lessThan(value));
    history.undo();
    await tester.pumpAndSettle();
    expect(tester.widget<FluxSlider>(slider).value, value);
    history.undo();
    await tester.pumpAndSettle();
    expect(history.modified, isFalse);
  });

  testWidgets('旋转同步画幅，标注扩展工具和还原全部可撤销', (tester) async {
    await open(tester, const Size(390, 790));
    final history = canvas(tester).history;
    await choose(tester, '画幅');
    await choose(tester, '4:3');
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is FluxIconButton && w.label == '逆时针旋转 90°',
      ),
    );
    await tester.pumpAndSettle();
    expect(canvas(tester).cropRatio, closeTo(3 / 4, .0001));
    await choose(tester, '标注');
    await choose(tester, '更多');
    expect(find.text('像素化'), findsNothing);
    await choose(tester, '虚线');
    await draw(tester);
    expect(
      (history.current.layers.single.graphic as InkGraphic).tool,
      MarkTool.dashed,
    );
    final last = history.current;
    await tester.tap(find.byType(FluxMenuButton<VoidCallback>));
    await tester.pumpAndSettle();
    await choose(tester, '还原全部');
    expect(history.modified, isFalse);
    history.undo();
    await tester.pumpAndSettle();
    expect(history.current, last);
  });
}
