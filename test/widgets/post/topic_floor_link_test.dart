import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/utils/link_launcher.dart';
import 'package:fluxdo/widgets/post/post_links.dart';
import 'package:fluxdo/widgets/post/quote_navigation_scope.dart';

void main() {
  testWidgets('当前话题的楼层链接就地定位，其余话题链接交给原导航', (tester) async {
    final jumps = <int>[];
    final opened = <(int, int?)>[];
    await tester.pumpWidget(
      AppWindow(
        home: QuoteNavigationScope(
          topicId: 42,
          onJump: jumps.add,
          child: const SizedBox.shrink(),
        ),
      ),
    );
    final context = tester.element(
      find.descendant(
        of: find.byType(QuoteNavigationScope),
        matching: find.byType(SizedBox),
      ),
    );
    for (final url in [
      '/t/42/1',
      '/t/a-topic/42/17?u=reader',
      '/t/43/17',
      '/t/42',
    ]) {
      await launchContentLink(
        context,
        url,
        onInternalLinkTap: (id, _, number) => opened.add((id, number)),
      );
    }
    expect(jumps, [1, 17]);
    expect(opened, [(43, 17), (42, null)]);
  });

  testWidgets('点击帖子下方的同话题相关链接也在原页定位', (tester) async {
    final jumps = <int>[];
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          home: FluxScaffold(
            body: QuoteNavigationScope(
              topicId: 42,
              onJump: jumps.add,
              child: const PostLinks(
                defaultExpanded: true,
                linkCounts: [
                  LinkCount(
                    url: '/t/topic/42/19',
                    internal: true,
                    reflection: true,
                    title: '查看原楼层',
                    clicks: 0,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('查看原楼层', findRichText: true));
    expect(jumps, [19]);
  });
}
