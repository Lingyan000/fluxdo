import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/table_slice_keep_alive.dart';
import 'package:fluxdo/widgets/common/positioned_stream_list.dart';
import 'package:fluxdo/widgets/post/post_item/segmented_long_post.dart';
import 'package:fluxdo_render/fluxdo_render.dart';
import 'package:positioned_sliver_list/positioned_sliver_list.dart';

String _table(int rows, int columns, {bool images = false}) {
  final html = StringBuffer('<table>');
  for (var r = 0; r < rows; r++) {
    if (r == 0) html.write('<thead>');
    if (r == 1) html.write('</thead><tbody>');
    final tag = r == 0 ? 'th' : 'td';
    html.write('<tr>');
    for (var c = 0; c < columns; c++) {
      html.write(
        '<$tag><strong>第$r行</strong><em>第$c列</em>'
        '<a href="https://example.com/$r/$c">链接</a>',
      );
      if (images && c == 0) {
        html.write(
          '<img src="https://example.com/$r.png" width="120" height="80">',
        );
      }
      html.write('</$tag>');
    }
    html.write('</tr>');
  }
  return '$html</tbody></table>';
}

NewEngineLongPostData? _post(int id, String html) =>
    NewEngineLongPostData.tryBuild(
      Post.fromJson({
        'id': id,
        'post_number': 1,
        'username': 'tester',
        'cooked': html,
      }),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('连续滚动优先保留来路，反向不清空，跳转重新居中', () {
    final window = TableSliceWindow();
    addTearDown(window.dispose);
    var changes = 0;
    window.addListener(() => changes++);
    void move(int first, {bool scrolling = true}) {
      window.update([
        for (var i = 0; i < 3; i++)
          ItemPosition(
            index: first + i,
            itemLeadingEdge: i / 3,
            itemTrailingEdge: (i + 1) / 3,
          ),
      ], scrolling: scrolling);
      expect([
        for (var i = 0; i < 100; i++)
          if (window.contains(i)) i,
      ], hasLength(15));
    }

    move(20, scrolling: false);
    for (var i = 21; i <= 30; i++) {
      move(i);
    }
    expect(window.contains(20), isTrue);
    expect(window.contains(19), isFalse);
    final before = changes;
    move(30);
    move(29);
    move(28);
    expect(changes, before);
    for (var i = 27; i >= 20; i--) {
      move(i);
    }
    expect(window.contains(32), isTrue);
    move(70, scrolling: false);
    expect(window.contains(32), isFalse);
    expect(window.contains(64), isTrue);
    expect(window.contains(78), isTrue);
    window.update(const [], scrolling: false);
    expect(window.contains(70), isFalse);
  });

  test('表格复用原表并保留前后正文和各行图片的全帖序号', () {
    final data = _post(
      8120,
      '<p>开头</p><div class="md-table">'
      '${_table(15, 9, images: true)}</div><p>结尾</p>',
    )!;
    expect(data.chunks.first.html, contains('开头'));
    expect(data.chunks.last.html, contains('结尾'));
    expect(data.parseData.fullyParsed, isFalse);
    TableNode? table;
    var nextRow = 0;
    for (var i = 1; i < data.chunks.length - 1; i++) {
      final slice = data.parsedChunkAt(i).single as TableSliceNode;
      table ??= slice.wholeTable;
      expect(slice.wholeTable, same(table));
      expect(data.imageOffsetAt(i), nextRow);
      expect(slice.rows.first, same(table.rows[nextRow]));
      expect(
        collectImageRuns([slice]).map((run) => run.indexInPost),
        List.generate(slice.rows.length, (j) => nextRow + j),
      );
      nextRow += slice.rows.length;
    }
    expect(nextRow, 15);
    expect(data.imageOffsetAt(data.chunks.length - 1), 15);
  });

  test('宽表按行分组，小表、嵌套表和自带纵向滚动的长表保持完整', () {
    final wide = _post(8121, _table(6, 10))!;
    expect(wide.chunks.length, 2);
    expect(wide.chunks.first.joinsNext, isTrue);
    expect(wide.chunks.last.joinsPrevious, isTrue);
    expect(_post(8122, _table(5, 6)), isNull);
    expect(_post(8123, _table(32, 9)), isNull);
    expect(
      _post(8124, _table(10, 5).replaceFirst('<td>', '<td>${_table(5, 3)}')),
      isNull,
    );
  });

  testWidgets('21×9 全富文本表格按需构建，近距离回滑复用，远离后释放', (tester) async {
    final data = _post(8125, _table(21, 9))!;
    final scroll = ScrollController();
    final list = ListController();
    final window = TableSliceWindow();
    void syncWindow() {
      window.update(
        list.itemPositions.value,
        scrolling:
            scroll.hasClients && scroll.position.isScrollingNotifier.value,
      );
    }

    list.itemPositions.addListener(syncWindow);
    addTearDown(scroll.dispose);
    addTearDown(list.dispose);
    addTearDown(() {
      list.itemPositions.removeListener(syncWindow);
      window.dispose();
    });
    final keys = [
      'before',
      for (final chunk in data.chunks) 'row-${chunk.index}',
      'after',
    ];
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: SizedBox(
            width: 400,
            height: 600,
            child: PositionedStreamList(
              scrollController: scroll,
              listController: list,
              itemKeys: keys,
              positionKey: 1,
              initialIndex: 0,
              cacheExtent: 100,
              itemBuilder: (_, index) {
                if (index == 0 || index == keys.length - 1) {
                  return const SizedBox(height: 1100);
                }
                final i = index - 1;
                final chunk = data.chunks[i];
                return TableSliceKeepAlive(
                  window: window,
                  index: index,
                  child: FluxdoRender(
                    key: ValueKey(i),
                    cookedHtml: chunk.html,
                    parsedNodes: data.parsedChunkAt(i),
                    selectionScopeId: 'post',
                    chunkIndex: i,
                    chunkCount: data.chunks.length,
                    trimTopMargin: chunk.joinsPrevious,
                    trimBottomMargin: chunk.joinsNext,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final mounted = find.byType(InlineSpanText, skipOffstage: false);
    expect(mounted, findsNothing);
    scroll.jumpTo(430);
    await tester.pumpAndSettle();
    expect(mounted, findsNWidgets(3 * 9));
    scroll.jumpTo(510);
    await tester.pumpAndSettle();
    expect(find.byType(InlineSpanText), findsNWidgets(3 * 9));
    expect(data.parseData.fullyParsed, isFalse);
    final first = tester.state(find.byKey(const ValueKey(0)));
    Future<void> jump(int index) async {
      final done = list.jumpToIndex(index);
      await tester.pumpAndSettle();
      await done;
    }

    await jump(1);
    await jump(3);
    await jump(6);
    expect(first.mounted, isTrue);
    await jump(1);
    expect(tester.state(find.byKey(const ValueKey(0))), same(first));
    await jump(keys.length - 1);
    expect(first.mounted, isFalse);
  });
}
