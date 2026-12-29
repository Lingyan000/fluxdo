/// ComposerMetaBar 底部属性条:pills 渲染形态与禁用态。
library;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import '../../support/flux_ui_finders.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/widgets/topic/topic_editor_helpers.dart';
import 'package:fluxdo/utils/platform_utils.dart';

Widget _wrap(Widget child) {
  return TranslationProvider(
    child: AppWindow(
      locale: const Locale('zh'),
      navigatorKey: navigatorKey,
      supportedLocales: AppLocaleUtils.supportedLocales,
      home: FluxScaffold(body: Center(child: child)),
    ),
  );
}

Category _cat({int minTags = 0}) => Category.fromJson({
  'id': 1,
  'name': '沙盒',
  'color': '22c55e',
  'minimum_required_tags': minTags,
});

void main() {
  for (final desktop in [false, true]) {
    testWidgets('提交后提示剩余数量，改为无需标签的分类后恢复选中值 desktop=$desktop', (tester) async {
      PlatformUtils.debugDesktopOverride = desktop;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      Widget bar({int min = 3, double width = 320, bool showTags = true}) =>
          _wrap(
            SizedBox(
              width: width,
              child: ComposerMetaBar(
                category: _cat(minTags: min),
                categories: const [],
                onCategorySelected: (_) {},
                selectedTags: const ['flutter'],
                allTags: const ['flutter'],
                onTagsChanged: (_) {},
                floating: desktop,
                showTags: showTags,
                showValidation: true,
              ),
            ),
          );
      await tester.pumpWidget(bar());
      final error = S.current.topic_remainingTags(2);
      expect(find.text(error), findsOneWidget);
      expect(
        findFluxTooltip('$error · ${S.current.tag_tabTags}: #flutter'),
        findsOneWidget,
      );
      if (!desktop) {
        await tester.pumpWidget(bar(width: 152));
        expect(find.text('1/3'), findsOneWidget);
        expect(
          find.bySemanticsLabel(RegExp(RegExp.escape(error))),
          findsOneWidget,
        );
      }
      await tester.pumpWidget(bar(showTags: false));
      expect(find.text(S.current.createTopic_tagsUnavailable), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-tags-chip')), findsNothing);
      await tester.pumpWidget(bar(min: 1));
      expect(find.text(error), findsNothing);
      expect(find.text(desktop ? '#flutter' : 'flutter'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final width in [152.0, 280.0]) {
    testWidgets('手机胶囊适配剩余宽度，标签完整值可查看 width=$width', (tester) async {
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      await tester.pumpWidget(
        _wrap(
          SizedBox(
            width: width,
            child: ComposerMetaBar(
              category: _cat(),
              categories: [_cat()],
              onCategorySelected: (_) {},
              selectedTags: const ['flutter', 'design', '体验'],
              allTags: const [],
              onTagsChanged: (_) {},
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final category = find.byKey(const ValueKey('composer-category-chip'));
      final tags = find.byKey(const ValueKey('composer-tags-chip'));
      expect(tester.getSize(category).height, greaterThanOrEqualTo(48));
      expect(tester.getSize(tags).height, greaterThanOrEqualTo(48));
      expect(tester.getSize(tags).width, greaterThanOrEqualTo(48));
      expect(tester.getRect(tags).left - tester.getRect(category).right, 6);
      expect(
        findFluxTooltip('${S.current.tag_tabTags}: #flutter #design #体验'),
        findsOneWidget,
      );
      expect(find.text(width < 200 ? '3' : 'flutter'), findsOneWidget);
      if (width > 200) expect(find.text('+2'), findsOneWidget);
    });
  }

  testWidgets('未选分类:引导文案;已选:名字+色点', (tester) async {
    var bar = ComposerMetaBar(
      category: null,
      categories: const [],
      onCategorySelected: (_) {},
      selectedTags: const [],
      allTags: const [],
      onTagsChanged: (_) {},
    );
    await tester.pumpWidget(_wrap(bar));
    expect(find.text(S.current.topic_selectCategory), findsOneWidget);

    bar = ComposerMetaBar(
      category: _cat(),
      categories: const [],
      onCategorySelected: (_) {},
      selectedTags: const [],
      allTags: const [],
      onTagsChanged: (_) {},
    );
    await tester.pumpWidget(_wrap(bar));
    expect(find.text('沙盒'), findsOneWidget);
  });

  testWidgets('标签 pill:空显示添加入口,多标签收纳 +N', (tester) async {
    await tester.pumpWidget(
      _wrap(
        ComposerMetaBar(
          category: _cat(),
          categories: const [],
          onCategorySelected: (_) {},
          selectedTags: const [],
          allTags: const ['a'],
          onTagsChanged: (_) {},
        ),
      ),
    );
    expect(find.text(S.current.topic_addTags), findsOneWidget);

    await tester.pumpWidget(
      _wrap(
        ComposerMetaBar(
          category: _cat(),
          categories: const [],
          onCategorySelected: (_) {},
          selectedTags: const ['aa', 'bb', 'cc'],
          allTags: const ['aa', 'bb', 'cc'],
          onTagsChanged: (_) {},
        ),
      ),
    );
    expect(find.text('#aa #bb +1'), findsOneWidget);
  });

  testWidgets('必选标签未满足:pill 呈 error 色文案', (tester) async {
    await tester.pumpWidget(
      _wrap(
        ComposerMetaBar(
          category: _cat(minTags: 2),
          categories: const [],
          onCategorySelected: (_) {},
          selectedTags: const [],
          allTags: const ['a', 'b'],
          onTagsChanged: (_) {},
        ),
      ),
    );
    expect(find.text(S.current.topic_minTagsRequired(2)), findsOneWidget);
  });

  testWidgets('禁用态:pills 不可点(IgnorePointer)', (tester) async {
    var tapped = false;
    await tester.pumpWidget(
      _wrap(
        ComposerMetaBar(
          category: _cat(),
          categories: const [],
          onCategorySelected: (_) => tapped = true,
          selectedTags: const [],
          allTags: const [],
          onTagsChanged: (_) {},
          enabled: false,
        ),
      ),
    );
    await tester.tap(find.text('沙盒'), warnIfMissed: false);
    await tester.pump();
    expect(tapped, isFalse);
  });
}
