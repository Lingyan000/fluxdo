import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/table_viewer_page.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show
        InlineSpanText,
        NodeFactory,
        ParagraphNode,
        TableCellData,
        TableNode,
        TextRun;

import '../helpers/app_icon_finder.dart';

void main() {
  Finder findCellText(String text) => find.byWidgetPredicate(
    (w) =>
        w is InlineSpanText &&
        w.inlines.any((n) => n is TextRun && n.text == text),
    description: 'InlineSpanText("$text")',
  );

  TableNode buildSampleTable() {
    TableCellData cell(String id, String text, {bool header = false}) =>
        TableCellData(
          isHeader: header,
          children: [ParagraphNode(id: id, inlines: [TextRun(text)])],
        );

    return TableNode(
      id: 'sample_table',
      columnCount: 4,
      hasHeader: true,
      rows: [
        [
          cell('h0', '名称', header: true),
          cell('h1', '分数', header: true),
          cell('h2', '长说明列一用于触发横向滚动测试冻结首列效果', header: true),
          cell('h3', '长说明列二用于触发横向滚动测试冻结首列效果', header: true),
        ],
        [
          cell('r0c0', '项目B这是一段很长的首列条件描述用来验证窄屏不会霸占全屏'),
          cell('r0c1', '+10'),
          cell('r0c2', '这是项目B的详细描述内容文本'),
          cell('r0c3', '附加说明信息 B'),
        ],
        [
          cell('r1c0', '项目A'),
          cell('r1c1', '+50'),
          cell('r1c2', '这是项目A的详细描述内容文本'),
          cell('r1c3', '附加说明信息 A'),
        ],
        [
          cell('r2c0', '项目C'),
          cell('r2c1', '+2'),
          cell('r2c2', '这是项目C的详细描述内容文本'),
          cell('r2c3', '附加说明信息 C'),
        ],
      ],
    );
  }

  testWidgets('TableViewerPage 竖屏列宽合理、使用公共下拉菜单并支持排序/冻结横滑/搜索', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final table = buildSampleTable();
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          home: TableViewerPage(
            node: table,
            cellFactory: NodeFactory(compact: true),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 使用公共下拉菜单组件
    expect(
      find.byWidgetPredicate((w) => w is FluxMenuButton),
      findsOneWidget,
    );

    // 竖屏下首列宽度受视口约束，第 2 列「分数」直接可见于首屏内
    final col2Left = tester.getTopLeft(findCellText('分数')).dx;
    expect(col2Left, lessThan(220));

    // 1. 点击「分数」列头升序排序：项目C(+2) 应排在 项目A(+50) 上方
    await tester.tap(findCellText('分数'));
    await tester.pumpAndSettle();
    final yC = tester.getTopLeft(findCellText('项目C')).dy;
    final yA = tester.getTopLeft(findCellText('项目A')).dy;
    expect(yC, lessThan(yA));

    // 2. 点击数值列单元格选中：底部操作卡显示坐标、复制行按钮与数值列自动汇总，再次点击取消
    await tester.tap(findCellText('+50'));
    await tester.pumpAndSettle();
    expect(findAppIcon(AppIcons.tableRows), findsOneWidget);
    expect(find.text('+50'), findsOneWidget);
    // 合计 62（10+50+2）应出现在数值汇总行中
    expect(find.textContaining('62'), findsOneWidget);

    await tester.tap(findCellText('+50'));
    await tester.pumpAndSettle();
    expect(findAppIcon(AppIcons.tableRows), findsNothing);

    // 3. 一键切换至卡片视图，再切回网格视图
    await tester.tap(findAppIcon(AppIcons.cards));
    await tester.pumpAndSettle();
    expect(find.text('#1'), findsOneWidget);
    await tester.tap(findAppIcon(AppIcons.table));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 4. 4 列表默认冻结首列，横向滚动后首列与其余列无异常
    final hScroll = find.byType(SingleChildScrollView).last;
    await tester.drag(hScroll, const Offset(-180, 0), touchSlopX: 30);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 5. 打开表内搜索并过滤「项目A」，再输入不匹配词触发公共 FluxEmptyState
    await tester.tap(findAppIcon(AppIcons.magnifier));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FluxTextField), '项目A');
    await tester.pumpAndSettle();
    expect(findCellText('项目A'), findsOneWidget);
    expect(findCellText('项目C'), findsNothing);

    await tester.enterText(find.byType(FluxTextField), '不存在的关键词');
    await tester.pumpAndSettle();
    expect(find.byType(FluxEmptyState), findsOneWidget);
    expect(find.byType(AppStateIllustration), findsOneWidget);
    final l10n = tester.element(find.byType(FluxEmptyState)).l10n;
    await tester.tap(find.text(l10n.tableViewer_clearSearch));
    await tester.pumpAndSettle();
    expect(find.byType(FluxEmptyState), findsNothing);
    expect(findCellText('项目C'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('选中与取消选中单元格时表头高度、数据行位置零抖动，且底部复用单一外壳', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final table = buildSampleTable();
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          home: TableViewerPage(
            node: table,
            cellFactory: NodeFactory(compact: true),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 先横向滚动，让冻结首列处于吸附状态（复现真机录屏场景）
    final hScrollFinder = find.byType(SingleChildScrollView).last;
    // 第一步越过横滑起手门槛，接下来的位移才由横向视口消费。
    await tester.drag(hScrollFinder, const Offset(-100, 0), touchSlopX: 30);
    await tester.pumpAndSettle();

    final hScrollWidget = tester.widget<SingleChildScrollView>(hScrollFinder);
    final initialHOffset = hScrollWidget.controller!.offset;
    expect(initialHOffset, greaterThan(0));

    final headerRectBefore = tester.getRect(findCellText('名称'));
    final rowARectBefore = tester.getRect(findCellText('项目A'));
    final rowCRectBefore = tester.getRect(findCellText('项目C'));
    final col2Before = tester.getRect(findCellText('这是项目A的详细描述内容文本'));
    expect(find.byType(FluxBlurSurface), findsOneWidget);

    // 1. 点击冻结首列单元格「项目A」选中，在动画中间帧与结束后都检验零位移 + 单一外壳
    await tester.tap(findCellText('项目A'));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(FluxBlurSurface), findsOneWidget);
    expect(findAppIcon(AppIcons.tableRows), findsOneWidget);
    expect(tester.getRect(findCellText('名称')), equals(headerRectBefore));
    expect(tester.getRect(findCellText('项目A')), equals(rowARectBefore));
    expect(tester.getRect(findCellText('项目C')), equals(rowCRectBefore));
    expect(
      tester.getRect(findCellText('这是项目A的详细描述内容文本')),
      equals(col2Before),
    );
    expect(hScrollWidget.controller!.offset, equals(initialHOffset));

    await tester.pumpAndSettle();
    expect(find.byType(FluxBlurSurface), findsOneWidget);
    expect(findAppIcon(AppIcons.tableRows), findsOneWidget);
    expect(find.text('项目A'), findsOneWidget);
    expect(tester.getRect(findCellText('名称')), equals(headerRectBefore));
    expect(tester.getRect(findCellText('项目A')), equals(rowARectBefore));
    expect(tester.getRect(findCellText('项目C')), equals(rowCRectBefore));
    expect(
      tester.getRect(findCellText('这是项目A的详细描述内容文本')),
      equals(col2Before),
    );

    // 2. 切换选中另一列单元格，继续验证零位移
    await tester.tap(findCellText('这是项目A的详细描述内容文本'));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(FluxBlurSurface), findsOneWidget);
    expect(find.text('这是项目A的详细描述内容文本'), findsOneWidget);
    expect(tester.getRect(findCellText('名称')), equals(headerRectBefore));
    expect(tester.getRect(findCellText('项目A')), equals(rowARectBefore));
    await tester.pumpAndSettle();

    // 3. 点击底部详情卡关闭按钮取消选中，验证动画过程和结束后零回弹跳动
    await tester.tap(findAppIcon(AppIcons.close));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(FluxBlurSurface), findsOneWidget);
    expect(tester.getRect(findCellText('名称')), equals(headerRectBefore));
    expect(tester.getRect(findCellText('项目A')), equals(rowARectBefore));
    expect(tester.getRect(findCellText('项目C')), equals(rowCRectBefore));
    expect(
      tester.getRect(findCellText('这是项目A的详细描述内容文本')),
      equals(col2Before),
    );

    await tester.pumpAndSettle();
    expect(find.byType(FluxBlurSurface), findsOneWidget);
    expect(findAppIcon(AppIcons.tableRows), findsNothing);
    expect(tester.getRect(findCellText('名称')), equals(headerRectBefore));
    expect(tester.getRect(findCellText('项目A')), equals(rowARectBefore));
    expect(hScrollWidget.controller!.offset, equals(initialHOffset));
    expect(tester.takeException(), isNull);
  });
}
