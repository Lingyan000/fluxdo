import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/app_localizations.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/flux_ui_gallery/gallery.dart';

Finder _mark(String name) => find.byKey(ValueKey('mark-$name'));
Finder _menu(String label) =>
    find.byWidgetPredicate((w) => w is FluxMenuButton && w.tooltip == label);
Text _text(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('excerpt-text')));

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('从组件目录打开摘录，菜单不盖住工具栏，保存、恢复、预览和返回保留样式', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1320, 900);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(TranslationProvider(child: const FluxGallery()));
    await tester.pumpAndSettle();
    await _tap(tester, find.text(t.gallery_excerpt).first);
    await _tap(tester, find.text(t.gallery_phone));
    expect(find.byType(GalleryExcerpt), findsOneWidget);
    await _tap(tester, _mark('italic'));
    expect(_text(tester).style!.fontStyle, FontStyle.italic);
    expect(_text(tester).style!.fontWeight, FontWeight.w700);
    final bar = tester.getRect(find.byType(FluxFloatingToolbar));
    await _tap(tester, _menu(t.gallery_moreTools));
    expect(
      tester.getBottomLeft(find.text(t.toolbar_clearFormatting)).dy,
      lessThan(bar.top),
    );
    await _tap(tester, find.text(t.table_align_center));
    expect(_text(tester).textAlign, TextAlign.center);
    await _tap(tester, find.text(t.common_save));
    expect(find.text(t.gallery_saved), findsOneWidget);
    await _tap(tester, _mark('bold'));
    expect(_text(tester).style!.fontWeight, FontWeight.w400);
    await _tap(tester, _menu(t.gallery_saveOptions));
    await _tap(tester, find.text(t.gallery_revertSaved));
    expect(_text(tester).style!.fontWeight, FontWeight.w700);
    expect(_text(tester).style!.fontStyle, FontStyle.italic);
    await _tap(tester, _menu(t.gallery_saveOptions));
    await _tap(tester, find.text(t.gallery_saveAndPreview));
    expect(find.byType(FluxFloatingToolbar), findsNothing);
    await _tap(tester, find.text(t.gallery_resumeDesign));
    expect(find.byType(FluxFloatingToolbar), findsOneWidget);
    expect(_text(tester).textAlign, TextAlign.center);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('相同宽度下触控优先留热区，键鼠展开工具，平台切换不丢历史', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 760);
    addTearDown(tester.view.reset);
    Future<void> mount(
      FluxInput input,
      TargetPlatform platform, {
      double scale = 1,
      bool enabled = true,
    }) async {
      final theme = FluxThemeData.standard(platform: platform)
          .copyWith(density: input.defaultDensity);
      await tester.pumpWidget(
        TranslationProvider(
          child: AppWindow(
            theme: theme,
            debugShowCheckedModeBanner: false,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: FluxAdaptiveScope(
                platform: platform,
                input: input,
                child: child!,
              ),
            ),
            home: GalleryExcerpt(enabled: enabled),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> press(LogicalKeyboardKey key, {bool meta = false}) async {
      final modifier = meta
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(modifier);
      await tester.pumpAndSettle();
    }

    await mount(FluxInput.mixed, TargetPlatform.windows);
    expect(_menu(t.gallery_moreTools), findsOneWidget);
    await press(LogicalKeyboardKey.keyU);
    expect(_text(tester).style!.decoration, TextDecoration.underline);
    await mount(FluxInput.desktop, TargetPlatform.windows);
    expect(_menu(t.gallery_moreTools), findsNothing);
    expect(_text(tester).style!.decoration, TextDecoration.underline);
    await press(LogicalKeyboardKey.keyZ);
    expect(_text(tester).style!.decoration, TextDecoration.none);
    await press(LogicalKeyboardKey.keyY);
    expect(_text(tester).style!.decoration, TextDecoration.underline);
    await mount(FluxInput.desktop, TargetPlatform.macOS);
    await press(LogicalKeyboardKey.keyI, meta: true);
    expect(_text(tester).style!.fontStyle, FontStyle.italic);
    tester.view.physicalSize = const Size(320, 640);
    await mount(
      FluxInput.touchOnly,
      TargetPlatform.iOS,
      scale: 2,
      enabled: false,
    );
    expect(_menu(t.gallery_moreTools), findsOneWidget);
    await _tap(tester, _mark('underline'));
    expect(_text(tester).style!.decoration, TextDecoration.underline);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
