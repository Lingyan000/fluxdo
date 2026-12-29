import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import '../../helpers/flux_button_finder.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/modules/metaverse/plugin/ui/metaverse_widget_library.dart';
import 'package:fluxdo/modules/metaverse/plugin/ui/metaverse_plugin_page.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:rfw/formats.dart';
import 'package:rfw/rfw.dart';

import '../../helpers/preview_fonts.dart';

void main() {
  const screenshots = bool.fromEnvironment('PLUGIN_SNAPSHOTS');
  setUpAll(() async {
    if (!screenshots) return;
    await loadPreviewCjkFont();
    await (FontLoader('packages/material_symbols_icons/MaterialSymbolsRounded')
          ..addFont(
            rootBundle.load(
              'packages/material_symbols_icons/lib/fonts/MaterialSymbolsRounded.ttf',
            ),
          ))
        .load();
  });
  final capture = GlobalKey();
  late Runtime runtime;
  late DynamicContent data;
  setUp(() {
    data = DynamicContent();
    runtime = Runtime()
      ..update(
        metaverseWidgetLibraryName,
        createMetaverseWidgetLibrary(loadImage: (_) async => Uint8List(0)),
      );
  });
  tearDown(() => runtime.dispose());
  Future<void> show(
    WidgetTester tester,
    String source, {
    double scale = 1,
    bool dark = false,
    TextDirection direction = TextDirection.ltr,
    String imports = '',
    Color? background,
    bool modal = false,
  }) async {
    runtime.update(
      metaversePluginLibraryName,
      parseLibraryFile('import fluxdo; $imports widget Test = $source;'),
    );
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          debugShowCheckedModeBanner: false,
          theme: FluxThemeData.standard(
            fontFamily: screenshots ? 'MiSans' : null,
            colorScheme: buildSeedPalette(
              seedColor: FluxSwatches.indigo,
              brightness: dark ? Brightness.dark : Brightness.light,
            ),
            extensions: const [UiShapes.standard],
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: Directionality(
              textDirection: direction,
              child: PageBackgroundScope(
                backgroundBuilder: background == null
                    ? null
                    : (_) => ColoredBox(color: background),
                child: child!,
              ),
            ),
          ),
          home: RepaintBoundary(
            key: capture,
            child: RoutePageBackground(
              child: modal ? MetaversePluginPageFrame(
                title: '商品详情', modal: true, child: RemoteWidget(
                  runtime: runtime, widget: const FullyQualifiedWidgetName(metaversePluginLibraryName, 'Test'), data: data,
                ),
              ) : FluxScaffold(
                backgroundColor: background == null ? null : FluxSwatches.transparent,
                body: RemoteWidget(
                  runtime: runtime,
                  widget: const FullyQualifiedWidgetName(
                    metaversePluginLibraryName,
                    'Test',
                  ),
                  data: data,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> snapshot(WidgetTester tester, String name) async {
    if (!screenshots) return;
    await tester.runAsync(() async {
      final picture = await tester
          .renderObject<RenderRepaintBoundary>(find.byKey(capture))
          .toImage();
      final bytes = await picture.toByteData(format: ui.ImageByteFormat.png);
      picture.dispose();
      final file = File('build/plugin-inner-ui/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
    });
  }

  testWidgets('水平渐隐只作用于尚有内容的物理边缘，支持 RTL、反向、内容与宽度变化', (tester) async {
    data.updateAll({'width': 200.0, 'reverse': false});
    const source =
        'Align(alignment:{x:-1.0,y:-1.0}, child:SizedBox(width:100.0,height:40.0,child:HorizontalScroll(reverse:data.reverse,child:ColoredBox(color:0xFF000000,child:SizedBox(width:data.width,height:40.0)))))';
    Future<(int, int)> edges() async {
      return (await tester.runAsync(() async {
        final picture = await tester
            .renderObject<RenderRepaintBoundary>(find.byKey(capture))
            .toImage();
        final bytes = await picture.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        final width = picture.width;
        picture.dispose();
        return (
          bytes!.getUint8((20 * width + 1) * 4),
          bytes.getUint8((20 * width + 98) * 4),
        );
      }))!;
    }

    for (final direction in TextDirection.values) {
      for (final reverse in [false, true]) {
        data.updateAll({'width': 200.0, 'reverse': reverse});
        await tester.pumpWidget(const SizedBox());
        await show(tester, source, direction: direction);
        final flipped = (direction == TextDirection.rtl) != reverse;
        var colors = await edges();
        expect(flipped ? colors.$1 : colors.$2, greaterThan(0));
        expect(flipped ? colors.$2 : colors.$1, 0);
        final position = tester
            .state<ScrollableState>(find.byType(Scrollable))
            .position;
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle();
        colors = await edges();
        expect(flipped ? colors.$2 : colors.$1, greaterThan(0));
        data.update('width', 100.0);
        await tester.pumpAndSettle();
        colors = await edges();
        expect(colors, (0, 0));
      }
    }
    expect(tester.takeException(), isNull);
  });
  testWidgets('固定底栏透出页面背景，隐藏时不留分隔线和高度', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    data.update('visible', true);
    await show(
      tester,
      '''PageLayout(children:[Label(text:"正文")],footer:switch data.visible {
      true:Button(label:"确认"),default:SizedBoxShrink()})''',
      background: FluxSwatches.teal,
    );
    final pixels = await tester.runAsync(() async {
      final image = await tester
          .renderObject<RenderRepaintBoundary>(find.byKey(capture))
          .toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return bytes!;
    });
    final index = (710 * 320 + 1) * 4;
    expect(pixels!.getUint8(index + 1), 150);
    expect(pixels.getUint8(index + 2), 136);
    data.update('visible', false);
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(SingleChildScrollView)).bottom, 720);
    expect(tester.takeException(), isNull);
  });
  for (final dark in [false, true]) {
    testWidgets('真实弹框底栏背景延伸到手势区且键盘不重复留白 dark=$dark', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.padding = const FakeViewPadding(bottom: 34);
      tester.view.viewPadding = const FakeViewPadding(bottom: 34);
      addTearDown(tester.view.reset);
      const source = 'PageLayout(children:[Label(text:"商品说明")],footer:Button(label:"立即兑换"))';
      await show(tester, source, dark: dark, modal: true);
      expect(tester.getRect(find.text('立即兑换')).bottom, lessThan(844 - 34));
      final pixels = await tester.runAsync(() async {
        final image = await tester.renderObject<RenderRepaintBoundary>(find.byKey(capture)).toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();return bytes!;
      });
      // 操作栏左缘和导航手势区必须为同一个表面，而非外壳的页面底色。
      final above = (790 * 390 + 2) * 4, bottom = (838 * 390 + 2) * 4;
      expect(pixels!.buffer.asUint8List(above, 4), pixels.buffer.asUint8List(bottom, 4));
      await snapshot(tester, 'sheet-bottom-${dark ? 'dark' : 'light'}');
      await show(tester, 'Align(alignment:{x:0.0,y:1.0},child:Button(label:"原始页面"))', modal:true, dark:dark);
      expect(tester.getRect(findFluxButton(FluxButtonVariant.filled)).bottom, lessThanOrEqualTo(844 - 34));
      // 页面组件切回原始布局后，外壳重新提供安全间距。
      expect(tester.takeException(), isNull);
      tester.view.padding = FakeViewPadding.zero;
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('惰性页面千条内容只构建视口，追加和局部更新保留位置', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.reset);
    final rows = List.generate(1000, (i) => {'id': 'row$i', 'text': '条目 $i'});
    data.updateAll({'rows': rows, 'keys': rows.map((r) => r['id']!).toList()});
    await show(tester, 'PageLayout(lazy:true,itemKeys:data.keys,children:[...for row in data.rows:SizedBox(height:100.0,child:Label(text:row.text))])');
    expect(find.byType(Text).evaluate().length, lessThan(20));
    final position = tester.state<ScrollableState>(find.byType(Scrollable)).position;
    position.jumpTo(30000); await tester.pumpAndSettle();
    expect(find.byType(Text).evaluate().length, lessThan(20));
    final before = position.pixels;
    rows[300]['text']='已更新条目';rows.add({'id':'row1000','text':'追加内容'});
    data.updateAll({'rows': rows, 'keys': rows.map((r) => r['id']!).toList()});
    await tester.pumpAndSettle();
    expect(position.pixels, before);
    expect(find.text('已更新条目'), findsOneWidget);
    expect(find.byType(Text).evaluate().length, lessThan(20));
    expect(tester.takeException(), isNull);
  });
  testWidgets('内容行大字长元信息与任意详情插槽不溢出，强调语义由显式状态驱动', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final semantics = tester.ensureSemantics();
    data.update('highlight', true);
    await show(
      tester,
      '''ContentRow(title:"社区近况", summary:"这里是较长的摘要，标题与内容分开呈现。",
      meta:"很长的来源信息 · 更新记录", emphasized:data.highlight,
      leading:Avatar(label:"林"),detail:Label(text:"2026-11-28 18:30 · 刚刚更新",style:"labelSmall"))''',
      scale: 1.8,
      dark: true,
    );
    expect(
      find.bySemanticsLabel(RegExp(S.current.metaverse_contentEmphasized)),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await snapshot(tester, 'content-row-large-dark');
    data.update('highlight', false);
    await tester.pumpAndSettle();
    expect(
      find.bySemanticsLabel(RegExp(S.current.metaverse_contentEmphasized)),
      findsNothing,
    );
    semantics.dispose();
  });
  for (final dark in [false, true]) {
    testWidgets('随手记首发包草稿、错误重试与清空操作小屏可见 dark=$dark', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 720);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final bundle = jsonDecode(
        File('test/fixtures/metaverse/release/quick-notes-1.0.0.fluxplugin')
            .readAsStringSync(),
      );
      runtime.update(
        const LibraryName(['notes']),
        parseLibraryFile(bundle['files']['ui.rfwtxt']),
      );
      final locales = jsonDecode(
        File('test/fixtures/metaverse/quick-notes-locales.json')
            .readAsStringSync(),
      );
      data.updateAll({
        'note': '周末整理开发文档\n检查插件首发包',
        'count': '19 字',
        'status': '保存未完成',
        'failed': true,
        'hasNote': true,
        'confirming': false,
        'i18n': locales['zh'],
      });
      await show(
        tester,
        'Padding(padding:[16.0],child:SingleChildScrollView(child:Surface(child:Card())))',
        imports: 'import notes;',
        scale: 1.4,
        dark: dark,
      );
      expect(find.text('保存未完成'), findsOneWidget);
      expect(find.text('重试').hitTestable(), findsOneWidget);
      expect(find.text('清空').hitTestable(), findsOneWidget);
      expect(find.byType(FluxInputShell), findsOneWidget);
      expect(tester.takeException(), isNull);
      await snapshot(tester, 'notes-error-${dark ? 'dark' : 'light'}');
      data.updateAll({'status': '已自动保存', 'failed': false});
      await tester.pumpAndSettle();
      expect(find.text('重试'), findsNothing);
      await snapshot(tester, 'notes-${dark ? 'dark' : 'light'}');
    });
  }
}
