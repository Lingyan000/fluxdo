import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/sticker.dart';
import 'package:fluxdo/providers/sticker_favorites_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/sticker_favorites_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/sticker_favorite_category_sheet.dart';
import 'package:fluxdo/widgets/markdown_editor/sticker_preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

StickerItem _item(int index) => StickerItem(
  id: '$index',
  name: '表情$index',
  url: 'https://favorites.invalid/$index.png',
  width: 80,
  height: 80,
  groupId: '',
);

Finder _icon(String label) => find.byWidgetPredicate(
  (widget) => widget is FluxIconButton && widget.label == label,
);

Future<ProviderContainer> _open(
  WidgetTester tester, {
  int count = 3,
  String source = 'work',
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await StickerFavoritesService(prefs).save([
    StickerFavoriteCategory(
      id: source,
      name: '工作',
      items: List.generate(count, _item),
    ),
  ]);
  final container = ProviderContainer(
    overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: const FluxScaffold(body: Text('管理')),
        ),
      ),
    ),
  );
  StickerFavoriteCategorySheet.show(tester.element(find.text('管理')), source);
  await tester.pumpAndSettle();
  return container;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('全选和取消全选作用于当前收藏分类，退出恢复添加图片与分类标题', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    await _open(tester);
    final l = S.current;
    expect(find.text('工作'), findsOneWidget);
    expect(find.text(l.sticker_addImages), findsOneWidget);
    expect(find.byType(FluxCheckboxIndicator), findsNothing);
    await _tap(tester, find.byType(StickerThumbnail).first);
    expect(find.text(l.sticker_selectedCount(1)), findsOneWidget);
    expect(find.text(l.sticker_addImages).hitTestable(), findsNothing);
    final toolbar = tester.widget<FluxFloatingToolbar>(
      find.byType(FluxFloatingToolbar),
    );
    expect(toolbar.visible && toolbar.blurred && toolbar.showLabels, isTrue);
    expect(toolbar.actions.map((a) => a.label), [
      l.sticker_moveAction,
      l.common_delete,
    ]);
    await _tap(tester, _icon(l.webview_selectAll));
    expect(find.text(l.sticker_selectedCount(3)), findsOneWidget);
    expect(
      tester
          .widgetList<FluxCheckboxIndicator>(find.byType(FluxCheckboxIndicator))
          .where((c) => c.value),
      hasLength(3),
    );
    await _tap(tester, _icon(l.webview_deselectAll));
    expect(find.text(l.sticker_addImages), findsOneWidget);
    expect(find.text(l.sticker_moveAction), findsNothing);
    await _tap(tester, find.byType(StickerThumbnail).last);
    await _tap(tester, find.byType(StickerThumbnail).last);
    expect(find.text('工作'), findsOneWidget);
    await _tap(tester, find.byType(StickerThumbnail).first);
    await _tap(
      tester,
      find
          .descendant(
            of: find.byType(FluxSheetHeader),
            matching: find.byType(FluxIconButton),
          )
          .first,
    );
    expect(find.text('工作'), findsOneWidget);
    expect(find.text(l.sticker_addImages), findsOneWidget);
  });

  testWidgets('长按排序后选择跟随图片，移动到尚未创建的默认分类保持顺序', (tester) async {
    final container = await _open(tester);
    final l = S.current;
    final thumbs = find.byType(StickerThumbnail);
    await _tap(tester, thumbs.first);
    final drag = await tester.startGesture(tester.getCenter(thumbs.first));
    await tester.pump(const Duration(milliseconds: 600));
    await drag.moveTo(tester.getCenter(thumbs.at(1)));
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();
    expect(
      container.read(stickerFavoritesProvider).single.items.map((i) => i.id),
      ['1', '0', '2'],
    );
    expect(find.text(l.sticker_selectedCount(1)), findsOneWidget);
    await _tap(tester, thumbs.first);
    await _tap(tester, find.text(l.sticker_moveAction));
    await _tap(tester, find.text(l.sticker_favorites));
    final categories = container.read(stickerFavoritesProvider);
    expect(categories.first.isDefault, isTrue);
    expect(categories.first.items.map((i) => i.id), ['1', '0']);
    expect(categories.last.items.single.id, '2');
    expect(find.text(l.sticker_addImages), findsOneWidget);
  });

  testWidgets('仅有默认分类时禁用移至，删除取消保留选择，确认后只删除所选项', (tester) async {
    final container = await _open(
      tester,
      source: StickerFavoriteCategory.defaultId,
    );
    final l = S.current;
    await _tap(tester, find.byType(StickerThumbnail).at(1));
    expect(
      tester.widget<FluxIconButton>(_icon(l.sticker_moveAction)).onPressed,
      isNull,
    );
    await _tap(tester, _icon(l.common_delete));
    expect(find.text(l.sticker_deleteSelectedConfirm(1)), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(l.sticker_selectedCount(1)), findsOneWidget);
    expect(container.read(stickerFavoritesProvider).single.items, hasLength(3));
    await _tap(tester, _icon(l.common_delete));
    await _tap(
      tester,
      find.descendant(
        of: find.byType(FluxAlertDialog),
        matching: find.text(l.common_delete),
      ),
    );
    expect(
      container.read(stickerFavoritesProvider).single.items.map((i) => i.id),
      ['0', '2'],
    );
    expect(find.text(l.sticker_addImages), findsOneWidget);
  });

  testWidgets('窄屏多选避开底部安全区，系统返回先退出多选并保留网格位置', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    tester.view.padding = const FakeViewPadding(bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.reset);
    await _open(tester, count: 48);
    final grid = find.byType(GridView);
    final scroll = tester.widget<GridView>(grid).controller!;
    scroll.jumpTo(150);
    await tester.pumpAndSettle();
    final offset = scroll.offset;
    expect(offset, greaterThan(0));
    await _tap(tester, find.byType(StickerThumbnail).hitTestable().first);
    expect(scroll.offset, offset);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(S.current.sticker_addImages), findsOneWidget);
    expect(scroll.offset, offset);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final before = scroll.offset;
    await tester.tap(find.byType(StickerThumbnail).last);
    await tester.pump();
    expect(scroll.offset, before);
    await tester.pumpAndSettle();
    expect(scroll.offset, before);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final toolbar = tester.getRect(find.byType(FluxFloatingToolbar));
    expect(toolbar.bottom, lessThanOrEqualTo(640 - 24));
    expect(
      tester.getBottomLeft(find.byType(StickerThumbnail).last).dy,
      lessThan(toolbar.top),
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(StickerFavoriteCategorySheet), findsNothing);
  });
}
