import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/sticker.dart';
import 'package:fluxdo/providers/sticker_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/sticker_market_service.dart';
import 'package:fluxdo/widgets/markdown_editor/picker_tab_indicator.dart';
import 'package:fluxdo/widgets/markdown_editor/sticker_picker.dart';
import 'package:fluxdo/widgets/markdown_editor/sticker_preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Market extends StickerMarketService {
  _Market(super.prefs);

  final _pending = <String, Completer<StickerGroupDetail>>{};

  @override
  List<StickerGroup> getSubscribedGroups() => [
    for (var i = 0; i < 8; i++)
      StickerGroup(
        id: 'g$i',
        name: 'Pack $i',
        icon: '$i',
        order: i,
        emojiCount: 0,
        isArchived: false,
      ),
  ];

  @override
  Future<StickerGroupDetail> getGroupDetail(String groupId) =>
      (_pending[groupId] ??= Completer<StickerGroupDetail>()).future;

  void load(int index, int count) {
    final group = getSubscribedGroups()[index];
    _pending[group.id]!.complete(
      StickerGroupDetail(
        id: group.id,
        name: group.name,
        icon: group.icon,
        emojis: [
          for (var i = 0; i < count; i++)
            StickerItem(
              id: '$index-$i',
              name: '$index-$i',
              url: 'https://sticker-picker.invalid/$index-$i.png',
              width: 100,
              height: 100,
              groupId: group.id,
            ),
        ],
      ),
    );
  }
}

Future<_Market> _pumpPicker(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final market = _Market(prefs);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        stickerMarketServiceProvider.overrideWithValue(market),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: FluxScaffold(
            body: Center(
              child: SizedBox(
                width: 460,
                height: 260,
                child: StickerPicker(onStickerSelected: (_) {}),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return market;
}

Future<void> _pumpFrames(WidgetTester tester) async {
  // 其余分组仍在显示加载指示器，不能等待动画全部结束。
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  testWidgets('快速切换只跟随最后点击的分类，前面分组加载后标题仍对齐', (tester) async {
    final market = await _pumpPicker(tester);
    final indicator = tester.widget<PickerTabIndicator>(
      find.byType(PickerTabIndicator),
    );
    final top = tester.getTopLeft(find.text('Pack 0')).dy;
    await tester.tap(find.text('1'));
    expect(indicator.activeIndex.value, 1);
    await _pumpFrames(tester);
    await tester.tap(find.text('4'));
    expect(indicator.activeIndex.value, 4);
    await _pumpFrames(tester);
    await tester.pump(const Duration(milliseconds: 350));
    await _pumpFrames(tester);
    expect(tester.getTopLeft(find.text('Pack 4')).dy, closeTo(top, 0.5));
    market.load(0, 36);
    await _pumpFrames(tester);
    expect(indicator.activeIndex.value, 4);
    expect(tester.getTopLeft(find.text('Pack 4')).dy, closeTo(top, 0.5));
  });

  testWidgets('切组动画中按住列表即停，异步详情不会拉回上次点击的位置', (tester) async {
    final market = await _pumpPicker(tester);
    final scrollView = find.byType(CustomScrollView);
    final controller = tester.widget<CustomScrollView>(scrollView).controller!;
    await tester.tap(find.text('3'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    final beforeDrag = controller.offset;
    final gesture = await tester.startGesture(tester.getCenter(scrollView));
    await _pumpFrames(tester);
    expect(controller.offset, closeTo(beforeDrag, 0.5));
    await gesture.moveBy(const Offset(0, -30));
    await gesture.moveBy(const Offset(0, -60));
    await _pumpFrames(tester);
    final dragged = controller.offset;
    expect(dragged, greaterThan(beforeDrag));
    market.load(1, 36);
    await _pumpFrames(tester);
    expect(controller.offset, closeTo(dragged, 0.5));
    await gesture.up();
  });

  testWidgets('长分组在面板首屏只构建附近的贴纸', (tester) async {
    final market = await _pumpPicker(tester);
    market.load(0, 180);
    await _pumpFrames(tester);
    final cells = find.byType(StickerGridCell, skipOffstage: false);
    expect(cells, findsWidgets);
    // 每行 5 张，连同上下缓冲区不会一次挂载十多行。
    expect(cells.evaluate().length, lessThan(50));
  });
}
