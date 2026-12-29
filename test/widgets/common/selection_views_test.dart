import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart' show Category;
import 'package:fluxdo/models/tag_search_result.dart';
import 'package:fluxdo/utils/color_utils.dart';
import 'package:fluxdo/utils/search_query.dart';
import 'package:fluxdo/widgets/common/category_selection_sheet.dart';
import 'package:fluxdo/widgets/common/category_selection_view.dart';
import 'package:fluxdo/widgets/common/category_tile.dart';
import 'package:fluxdo/widgets/common/tag_selection_view.dart';
import 'package:fluxdo/widgets/search/search_operator_selection_view.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../../helpers/app_icon_finder.dart';

// 提供输入框需要的浮层和本地化，刻意不创建任何路由。
Future<AppLocalizations> _inline(
  WidgetTester tester,
  WidgetBuilder builder,
) async {
  await tester.pumpWidget(
    TranslationProvider(
      child: AppWindow(
        locale: const Locale('zh'),
        supportedLocales: AppLocaleUtils.supportedLocales,
        builder: (_, _) => Overlay(
          initialEntries: [
            OverlayEntry(
              builder: (context) =>
                  Center(child: SizedBox(width: 360, child: builder(context))),
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pump();
  expect(find.byType(Navigator, skipOffstage: false), findsNothing);
  return tester.element(find.byType(Overlay)).l10n;
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await tester.pumpAndSettle();
}

TagSearchResult _tags(List<String> names) => TagSearchResult(
  results: [
    for (final name in names) TagInfo(name: name, text: name, count: 1),
  ],
);

void main() {
  testWidgets('独立标签选择每次发出不可变的草稿快照', (tester) async {
    final initial = ['dart'];
    final changes = <List<String>>[];
    await _inline(
      tester,
      (_) => TagSelectionView(
        selectedTags: initial,
        searchTags: ({
          required query,
          required categoryId,
          required selectedTags,
          required limit,
          required filterForInput,
        }) async => _tags(['flutter', 'linux']),
        onChanged: changes.add,
      ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, find.text('flutter'));
    expect(changes.single, ['dart', 'flutter']);
    final saved = changes.single;
    expect(() => saved.add('android'), throwsUnsupportedError);
    await _tap(tester, find.text('linux'));
    expect(changes.last, ['dart', 'flutter', 'linux']);
    expect(changes.first, ['dart', 'flutter']);
    expect(saved, ['dart', 'flutter']);
    expect(initial, ['dart']);
    expect(find.byType(TagSelectionView), findsOneWidget);
  });

  testWidgets('空查询按标签名合并迟到的热门项，保留远端显示名与数量并排除已选项', (tester) async {
    final popular = ValueNotifier<List<String>>([]);
    addTearDown(popular.dispose);
    final changes = <List<String>>[];
    final l10n = await _inline(
      tester,
      (_) => ValueListenableBuilder<List<String>>(
        valueListenable: popular,
        builder: (_, tags, _) => TagSelectionView(
          showAvailableOnEmpty: true,
          availableTags: tags,
          selectedTags: const ['dart'],
          searchTags:
              ({
                required query,
                required categoryId,
                required selectedTags,
                required limit,
                required filterForInput,
              }) async => TagSearchResult(
                results: [
                  TagInfo(name: 'flutter', text: 'Flutter 开发', count: 42),
                  TagInfo(name: 'flutter', text: '重复项', count: 1),
                  TagInfo(name: 'dart', text: 'Dart 开发', count: 2),
                ],
              ),
          onChanged: changes.add,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(FluxListRow), findsOneWidget);
    popular.value = ['linux', 'dart', 'flutter', 'linux'];
    await tester.pumpAndSettle();
    expect(find.byType(FluxListRow), findsNWidgets(2));
    expect(find.widgetWithText(FluxInputChip, 'dart'), findsOneWidget);
    expect(find.text(l10n.tag_topicCount(42)), findsOneWidget);
    final remote = find.text('Flutter 开发');
    final local = find.text('linux');
    expect(tester.getTopLeft(remote).dy, lessThan(tester.getTopLeft(local).dy));
    await _tap(tester, remote);
    expect(changes.single, ['dart', 'flutter']);
    expect(find.byType(FluxListRow), findsOneWidget);
    expect(local, findsOneWidget);
  });

  testWidgets('输入关键词后只显示服务端匹配项，清空后恢复热门标签', (tester) async {
    await _inline(
      tester,
      (_) => TagSelectionView(
        showAvailableOnEmpty: true,
        availableTags: const ['linux'],
        selectedTags: const [],
        searchTags: ({
          required query,
          required categoryId,
          required selectedTags,
          required limit,
          required filterForInput,
        }) async => _tags([query.isEmpty ? 'dart' : 'flutter']),
        onChanged: (_) {},
      ),
    );
    await tester.pumpAndSettle();
    final input = find.byType(FluxTextField);
    expect(find.text('linux'), findsOneWidget);
    await tester.enterText(input, 'flu');
    await tester.pump(const Duration(milliseconds: 310));
    await tester.pumpAndSettle();
    expect(find.text('linux'), findsNothing);
    expect(find.text('dart'), findsNothing);
    expect(find.text('flutter'), findsOneWidget);
    await tester.enterText(input, '');
    await tester.pumpAndSettle();
    expect(find.text('linux'), findsOneWidget);
    expect(find.text('dart'), findsOneWidget);
    expect(find.text('flutter'), findsNothing);
  });

  testWidgets('发帖模式即便开启热门标签也只显示服务端允许的候选', (tester) async {
    final l10n = await _inline(
      tester,
      (_) => TagSelectionView(
        filterForInput: true,
        showAvailableOnEmpty: true,
        availableTags: const ['linux'],
        selectedTags: const [],
        searchTags:
            ({
              required query,
              required categoryId,
              required selectedTags,
              required limit,
              required filterForInput,
            }) async => TagSearchResult(
              results: [TagInfo(name: 'dart', text: 'dart', count: 1)],
              requiredTagGroup: RequiredTagGroup(name: '语言', minCount: 1),
            ),
        onChanged: (_) {},
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('linux'), findsNothing);
    expect(find.text('dart'), findsOneWidget);
    expect(find.text(l10n.tag_requiredGroupWarning('语言', 1)), findsOneWidget);
  });

  testWidgets('侧栏联动分类时忽略迟到的标签，父级可以重置已选值', (tester) async {
    final pending = Completer<TagSearchResult>();
    final category = ValueNotifier(1);
    addTearDown(category.dispose);
    final choices = <List<String>>[];
    final l10n = await _inline(
      tester,
      (_) => ValueListenableBuilder<int>(
        valueListenable: category,
        builder: (_, id, _) => TagSelectionView(
          categoryId: id,
          selectedTags: id == 1 ? const ['old'] : const [],
          searchTags: ({
            required query,
            required categoryId,
            required selectedTags,
            required limit,
            required filterForInput,
          }) => categoryId == 1 ? pending.future : Future.value(_tags(['new'])),
          onChanged: choices.add,
        ),
      ),
    );
    expect(find.text('old'), findsOneWidget);
    category.value = 2;
    await tester.pumpAndSettle();
    pending.complete(_tags(['expired']));
    await tester.pumpAndSettle();
    expect(find.text('old'), findsNothing);
    expect(find.text('expired'), findsNothing);
    expect(find.text(l10n.common_confirm), findsNothing);
    expect(choices, isEmpty);
    await _tap(tester, find.text('new'));
    expect(choices.single, ['new']);
  });

  testWidgets('选中子分类保留本站图标和分类色，受限项无图标时用锁', (tester) async {
    final parent = Category.fromJson({
      'id': 1,
      'name': '开发调优',
      'color': '249D96',
    });
    final selected = Category.fromJson({
      'id': 2,
      'parent_category_id': 1,
      'name': '移动开发',
      'color': '2388C9',
      'icon': 'code',
    });
    final locked = Category.fromJson({
      'id': 3,
      'parent_category_id': 1,
      'name': '内部讨论',
      'read_restricted': true,
    });
    final choices = <Category?>[];
    await _inline(
      tester,
      (_) => CategorySelectionView(
        categories: [selected, parent, locked],
        selectedIds: {selected.id},
        onPick: choices.add,
      ),
    );
    final tile = find.widgetWithText(CategoryTile, selected.name);
    final glyph = find.descendant(of: tile, matching: find.byType(FaIcon));
    expect(
      tester.widget<FaIcon>(glyph).color,
      ColorUtils.category(selected.color, FluxTheme.of(tester.element(tile))),
    );
    expect(
      find.descendant(of: tile, matching: findAppIcon(AppIcons.check)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.widgetWithText(CategoryTile, locked.name),
        matching: findAppIcon(AppIcons.topicClosed),
      ),
      findsOneWidget,
    );
    await _tap(tester, find.text(selected.name));
    await _tap(tester, find.text(locked.name));
    expect(choices, [selected, locked]);
  });

  testWidgets('分类按站点 FA 解析，子项缺图时沿用父图标和自身颜色，搜索结果一致', (tester) async {
    final parent = Category.fromJson({
      'id': 10,
      'name': '开发调优',
      'icon': 'fa-solid fa-book',
      'color': '249D96',
    });
    final inherited = Category.fromJson({
      'id': 11,
      'parent_category_id': 10,
      'name': '移动开发',
      'color': '2388C9',
    });
    final own = Category.fromJson({
      'id': 12,
      'parent_category_id': 10,
      'name': '软件工具',
      'icon': 'gift',
    });
    await _inline(
      tester,
      (_) => CategorySelectionView(
        categories: [inherited, parent, own],
        onPick: (_) {},
      ),
    );
    FaIcon iconOf(Category item) => tester.widget<FaIcon>(
      find.descendant(
        of: find.byKey(ValueKey(item.id)),
        matching: find.byType(FaIcon),
      ),
    );
    expect(iconOf(parent).icon, FontAwesomeIcons.book.data);
    expect(iconOf(own).icon, FontAwesomeIcons.gift.data);
    expect(iconOf(inherited).icon, FontAwesomeIcons.book.data);
    expect(
      iconOf(inherited).color,
      ColorUtils.category(
        inherited.color,
        FluxTheme.of(tester.element(find.text(inherited.name))),
      ),
    );
    await tester.enterText(find.byType(FluxTextField), inherited.name);
    await tester.pumpAndSettle();
    expect(iconOf(inherited).icon, FontAwesomeIcons.book.data);
  });

  final branches = [
    for (final (i, name) in ['开发调优', '国产替代', '非正式会谈', '资源荟萃'].indexed) ...[
      Category.fromJson({'id': i * 10 + 1, 'name': name}),
      for (var j = 1; j <= 3; j++)
        Category.fromJson({
          'id': i * 10 + 1 + j,
          'name': '$name${j == 2 ? '，' : ', '}Lv$j',
          'parent_category_id': i * 10 + 1,
        }),
    ],
  ];

  testWidgets('完整分类树保留原名及父子缩进，选中和清除只回传对应操作', (tester) async {
    final picks = <int?>[];
    int? selected = 23;
    final l10n = await _inline(
      tester,
      (_) => StatefulBuilder(
        builder: (_, update) {
          void choose(int? id) => update(() {
            selected = id;
            picks.add(id);
          });
          return CategorySelectionView(
            categories: branches,
            selectedIds: {?selected},
            onPick: (item) => choose(item.id),
            onPickAll: () => choose(null),
          );
        },
      ),
    );
    final current = find.widgetWithText(CategoryTile, '非正式会谈，Lv2');
    expect(tester.widget<CategoryTile>(current).selected, isTrue);
    final parent = tester.getRect(find.text('国产替代'));
    final child = find.text('国产替代，Lv2');
    expect(tester.getRect(child).top, greaterThan(parent.bottom));
    expect(tester.getRect(child).left, greaterThan(parent.left));
    expect(find.text('Lv2'), findsNothing);
    final sibling = find.text('国产替代, Lv3');
    final siblingRect = tester.getRect(sibling);
    final childRect = tester.getRect(child);
    await _tap(tester, find.text('开发调优'));
    await _tap(tester, child);
    expect(tester.getRect(child), childRect);
    expect(tester.getRect(sibling), siblingRect);
    expect(
      tester
          .widget<CategoryTile>(find.widgetWithText(CategoryTile, '国产替代，Lv2'))
          .selected,
      isTrue,
    );
    await _tap(tester, find.text(l10n.category_allCategories));
    expect(picks, [1, 13, null]);
  });

  testWidgets('大字窄屏保留完整名称和同名后缀，不影响点选', (tester) async {
    final items = [
      Category.fromJson({'id': 1, 'name': '开发'}),
      for (final (i, name) in ['开发, Lv1', 'Lv1', '开发板', '开发：文档'].indexed)
        Category.fromJson({'id': i + 2, 'name': name, 'parent_category_id': 1}),
    ];
    final picks = <int?>[];
    await _inline(
      tester,
      (context) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(1.8)),
        child: Align(
          child: SizedBox(
            width: 230,
            child: CategorySelectionView(
              categories: items,
              selectedIds: const {2},
              onPick: (item) => picks.add(item.id),
            ),
          ),
        ),
      ),
    );
    for (final item in items) {
      await _tap(tester, find.text(item.name));
    }
    expect(picks, [1, 2, 3, 4, 5]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('订阅等级可跨组多选，搜索和已选区域保留完整分类名', (tester) async {
    final ids = <int>{2, 13};
    await _inline(
      tester,
      (_) => StatefulBuilder(
        builder: (_, update) => CategorySelectionView(
          categories: branches,
          selectedIds: {...ids},
          multiple: true,
          onPick: (item) => update(() {
            if (!ids.remove(item.id)) ids.add(item.id);
          }),
        ),
      ),
    );
    expect(find.widgetWithText(FluxInputChip, '开发调优, Lv1'), findsOneWidget);
    await _tap(tester, find.widgetWithText(CategoryTile, '开发调优, Lv1'));
    await _tap(tester, find.text('国产替代, Lv3'));
    expect(ids, {13, 14});
    await tester.enterText(find.byType(FluxTextField), 'lv3');
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FluxListRow, '开发调优, Lv3'), findsOneWidget);
    expect(find.widgetWithText(FluxListRow, '国产替代, Lv3'), findsOneWidget);
  });

  testWidgets('独立分类按名称宽度换行，只有全部分类回传空值', (tester) async {
    final categories = [
      for (var i = 1; i <= 5; i++)
        Category.fromJson({'id': i, 'name': '技术开发$i'}),
    ];
    final choices = <Category?>[];
    final scale = ValueNotifier(1.0);
    addTearDown(scale.dispose);
    final l10n = await _inline(
      tester,
      (context) => ValueListenableBuilder<double>(
        valueListenable: scale,
        builder: (context, value, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(value)),
          child: child!,
        ),
        child: CategorySelectionView(
          categories: categories,
          selectedIds: const {1},
          onPick: choices.add,
          onPickAll: () => choices.add(null),
        ),
      ),
    );
    final all = find.text(l10n.category_allCategories);
    final second = find.text(categories[1].name);
    expect(tester.getCenter(second).dy, closeTo(tester.getCenter(all).dy, 1));
    scale.value = 1.8;
    await tester.pumpAndSettle();
    expect(tester.getCenter(second).dy, greaterThan(tester.getCenter(all).dy));
    await _tap(tester, find.text(categories.first.name));
    await _tap(tester, second);
    await _tap(tester, all);
    expect(choices, [categories.first, categories[1], null]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('子项在父项下方缩进且均能一次选中，隐藏父分类后子项仍可直接选择', (tester) async {
    final root = Category.fromJson({'id': 1, 'name': '开发'});
    final child = Category.fromJson({
      'id': 2,
      'name': '移动开发',
      'parent_category_id': 1,
    });
    final other = Category.fromJson({'id': 3, 'name': '文档'});
    final choices = <Category>[];
    final showRoot = ValueNotifier(true);
    addTearDown(showRoot.dispose);
    await _inline(
      tester,
      (_) => ValueListenableBuilder<bool>(
        valueListenable: showRoot,
        builder: (_, show, _) => CategorySelectionView(
          categories: [root, other, child],
          include: (category) => show || category != root,
          onPick: choices.add,
        ),
      ),
    );
    final parentBox = tester.getRect(
      find.widgetWithText(CategoryTile, root.name),
    );
    final childBox = tester.getRect(
      find.widgetWithText(CategoryTile, child.name),
    );
    expect(childBox.top, greaterThanOrEqualTo(parentBox.bottom));
    expect(childBox.left, greaterThan(parentBox.left));
    expect(tester.getCenter(find.text(other.name)).dy, lessThan(parentBox.top));
    await _tap(tester, find.text(child.name));
    expect(choices, [child]);
    await _tap(tester, find.text(root.name));
    expect(choices, [child, root]);
    showRoot.value = false;
    await tester.pumpAndSettle();
    expect(find.text(root.name), findsNothing);
    expect(find.widgetWithText(CategoryTile, child.name), findsOneWidget);
  });

  testWidgets('独立分类按名称、简介和别名查询，清除筛选只回传空值', (tester) async {
    final root = Category.fromJson({'id': 1, 'name': '开发'});
    final child = Category.fromJson({
      'id': 2,
      'name': '移动开发',
      'slug': 'MOBILE',
      'parent_category_id': 1,
    });
    final choices = <Category?>[];
    final l10n = await _inline(
      tester,
      (_) => CategorySelectionView(
        categories: [root, child],
        onPick: choices.add,
        onPickAll: () => choices.add(null),
      ),
    );
    await _tap(tester, find.text('开发'));
    await tester.enterText(find.byType(FluxTextField), 'mobile');
    await tester.pumpAndSettle();
    // 命中子分类时仍显示其所属分类，搜索结果只保留可选的那一行。
    expect(find.text('开发'), findsOneWidget);
    expect(find.byKey(ValueKey(root.id)), findsNothing);
    expect(find.widgetWithText(FluxListRow, child.name), findsOneWidget);
    await _tap(tester, find.text('移动开发'));
    await _tap(
      tester,
      find.byWidgetPredicate(
        (w) => w is FluxIconButton && w.label == l10n.common_clear,
      ),
    );
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );
    await _tap(tester, find.text(l10n.category_allCategories));
    expect(choices, [root, child, null]);
  });

  testWidgets('偏好分类保留未列出的订阅，修改后只在顶栏确认时回传', (tester) async {
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          navigatorKey: key,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: const SizedBox(),
        ),
      ),
    );
    final initial = [333];
    final categories = [
      for (var i = 1; i < 300; i++)
        Category.fromJson({'id': i, 'name': '开发$i'}),
    ];
    final result = key.currentState!.push<List<int>>(
      InteractionPageRoute(
        builder: (_) => CategorySubscriptionSheet(
          title: '订阅',
          categories: categories,
          selected: initial,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byType(CategoryTile).evaluate().length,
      inInclusiveRange(1, categories.length - 1),
    );
    await _tap(tester, find.text('开发1'));
    expect(initial, [333]);
    expect(find.widgetWithText(FluxInputChip, '开发1'), findsOneWidget);
    await _tap(
      tester,
      find.widgetWithText(FluxButton, key.currentContext!.l10n.common_confirm),
    );
    expect(await result, [333, 1]);
  });

  testWidgets('标签查询失败后只保留匹配的静态候选，达到限额后禁止新增', (tester) async {
    final choices = <List<String>>[];
    final l10n = await _inline(
      tester,
      (_) => TagSelectionView(
        availableTags: const ['Linux', 'Flutter'],
        maxTags: 1,
        selectedTags: const [],
        searchTags:
            ({
              required query,
              required categoryId,
              required selectedTags,
              required limit,
              required filterForInput,
            }) async {
              if (query.isNotEmpty) throw StateError('offline');
              return _tags(['Android', 'Linux']);
            },
        onChanged: choices.add,
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FluxTextField), 'fl');
    await tester.pump(const Duration(milliseconds: 310));
    await tester.pumpAndSettle();
    expect(find.text('Android'), findsNothing);
    expect(find.text('Linux'), findsNothing);
    await _tap(tester, find.text('Flutter'));
    await _tap(
      tester,
      find.byWidgetPredicate(
        (w) => w is FluxIconButton && w.label == l10n.common_clear,
      ),
    );
    expect(
      tester
          .widget<FluxListRow>(find.widgetWithText(FluxListRow, 'Android'))
          .enabled,
      isFalse,
    );
    expect(choices.single, ['Flutter']);
  });

  testWidgets('独立日期范围不会提交半选，修正输入后清除错误并保留页面', (tester) async {
    final results = <FluxDateRange>[];
    final first = DateTime(2024, 2);
    final last = DateTime(2024, 2, 29);
    late FluxDateLabels labels;
    await _inline(tester, (context) {
      labels = ControlLocalizations.datePicker(context);
      return FluxDatePickerView.range(
        labels: labels,
        initialRange: (start: first, end: last),
        firstDate: first,
        lastDate: last,
        onConfirm: results.add,
      );
    });
    await tester.pumpAndSettle();
    await _tap(tester, find.text('14'));
    final button = find.ancestor(
      of: find.text(labels.confirm),
      matching: find.byType(FluxButton),
    );
    expect(tester.widget<FluxButton>(button).onPressed, isNull);
    await _tap(tester, find.text('16'));
    await _tap(tester, find.text(labels.confirm));
    expect(results.single, (
      start: DateTime(2024, 2, 14),
      end: DateTime(2024, 2, 16),
    ));
    await _tap(
      tester,
      find.byWidgetPredicate(
        (w) => w is FluxIconButton && w.label == labels.edit,
      ),
    );
    final end = find.byType(EditableText).last;
    await tester.enterText(end, labels.shortDate(first));
    await _tap(tester, find.text(labels.confirm));
    expect(find.text(labels.invalidRange), findsOneWidget);
    expect(results, hasLength(1));
    await tester.enterText(end, labels.shortDate(last));
    await _tap(tester, find.text(labels.confirm));
    expect(results.last.end, last);
    expect(find.text(labels.invalidRange), findsNothing);
    expect(find.byType(FluxDatePickerView), findsOneWidget);
  });

  testWidgets('搜索技巧只回传操作符，宿主可以继续接收下一次选择', (tester) async {
    final picks = <SearchOperator>[];
    final l10n = await _inline(
      tester,
      (_) => SearchTipsList(onPick: picks.add),
    );
    await _tap(tester, find.text(l10n.search_byCategory));
    await _tap(tester, find.text(l10n.search_chooseOrder));
    expect(picks, [SearchOperator.category, SearchOperator.order]);
  });
}
