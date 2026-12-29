import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/services/auth_session.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/utils/fluxdo_render_callbacks.dart';
import 'package:fluxdo/widgets/content/virtualized_code_view.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/builders/image_carousel_builder.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/builders/image_grid_builder.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/image_utils.dart';
import 'package:fluxdo/widgets/post/post_interaction_scope.dart';
import 'package:fluxdo/widgets/post/post_item/widgets/post_solution_banner.dart';
import 'package:fluxdo/widgets/post/post_links.dart';
import 'package:fluxdo_render/fluxdo_render.dart';
import '../../helpers/app_icon_finder.dart';

Post _post(String html, {int id = 1}) => Post.fromJson({
  'id': id,
  'post_number': id,
  'username': 'author',
  'cooked': html,
});

Widget _app(
  Post post, {
  int instance = 1,
  bool visible = true,
  Widget? section,
}) {
  return ProviderScope(
    child: TranslationProvider(
      child: AppWindow(
        navigatorKey: navigatorKey,
        theme: FluxThemeData.standard(extensions: [AppColors.material(Brightness.light)]),
        home: FluxScaffold(
          body: PostInteractionScope(
            key: ValueKey(instance),
            post: post,
            child: SingleChildScrollView(
              child: Builder(
                builder: (context) {
                  if (!visible) return const SizedBox.shrink();
                  final state = PostInteractionScope.forPost(context, post);
                  if (section != null) {
                    return RenderInteractionScope(state: state, child: section);
                  }
                  return FluxdoRenderCallbacks.forPost(post: post)
                      .render(cookedHtml: post.cooked, interactionState: state);
                },
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  setUp(() => LocaleSettings.setLocaleRawSync('zh'));

  testWidgets('同帖更新保留交互，替换帖子、编辑正文、切换账号或销毁实例后重置', (tester) async {
    const html =
        '<details><summary>展开</summary>'
        '<details><summary>第二层</summary></details></details>';
    final post = _post(html);
    final inner = find.text('第二层');
    Future<void> open() async {
      await tester.tap(find.text('展开'));
      await tester.pumpAndSettle();
      expect(inner, findsOneWidget);
    }

    await tester.pumpWidget(_app(post));
    await open();
    await tester.pumpWidget(_app(post.copyWith(likeCount: 7)));
    expect(inner, findsOneWidget);
    await tester.pumpWidget(_app(_post(html, id: 2)));
    expect(inner, findsNothing);
    await tester.pumpWidget(_app(post));
    expect(inner, findsNothing);
    await open();
    await tester.pumpWidget(_app(_post(html.replaceFirst('第二层', '新正文'))));
    expect(find.text('新正文'), findsNothing);
    await tester.pumpWidget(_app(post));
    expect(inner, findsNothing);
    await open();
    final updated = post.copyWith(version: post.version + 1);
    await tester.pumpWidget(_app(updated));
    expect(inner, findsNothing);
    await open();
    AuthSession().advance();
    await tester.pump();
    expect(inner, findsNothing);
    await open();
    await tester.pumpWidget(_app(updated, instance: 2));
    expect(inner, findsNothing);
  });

  testWidgets('代码卡片重挂后恢复展开、换行和手动收起', (tester) async {
    final post = _post('<pre><code>${'line\n' * 40}</code></pre>');
    await tester.pumpWidget(_app(post));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.codeBlock_expand));
    await tester.pumpAndSettle();
    await tester.tap(findAppIcon(AppIcons.wrapText));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(post, visible: false));
    await tester.pumpWidget(_app(post));
    expect(findAppIcon(AppIcons.fold), findsOneWidget);
    expect(
      tester
          .widget<VirtualizedCodeView>(find.byType(VirtualizedCodeView))
          .wrapWidth,
      isNotNull,
    );
    await tester.tap(findAppIcon(AppIcons.fold));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(post, visible: false));
    await tester.pumpWidget(_app(post));
    expect(find.text(t.codeBlock_expand), findsOneWidget);
  });

  testWidgets('投票多选草稿和结果视图独立恢复，不回写已提交记录', (tester) async {
    const html =
        '<div class="poll" data-poll-name="poll" data-poll-type="multiple">'
        '<ul><li data-poll-option-id="a">甲</li><li data-poll-option-id="b">乙</li></ul></div>';
    final post = Post.fromJson({
      'id': 12,
      'post_number': 1,
      'username': 'author',
      'cooked': html,
      'polls': [
        {
          'id': 11,
          'name': 'poll',
          'type': 'multiple',
          'voters': 1,
          'options': [
            {'id': 'a', 'html': '甲', 'votes': 1},
            {'id': 'b', 'html': '乙', 'votes': 0},
          ],
        },
      ],
    });
    final marks = find.byType(FluxCheckboxIndicator);
    final checked = find.byWidgetPredicate(
      (w) => w is FluxCheckboxIndicator && w.value,
    );
    await tester.pumpWidget(_app(post));
    expect(marks, findsNWidgets(2));
    await tester.tap(find.text('乙'));
    await tester.pump();
    expect(
      tester.getSemantics(find.text('乙')),
      isSemantics(isChecked: true, hasTapAction: true, isButton: false),
    );
    await tester.pumpWidget(_app(post, visible: false));
    await tester.pumpWidget(_app(post));
    expect(checked, findsOneWidget);
    expect(
      tester.getCenter(checked).dy,
      closeTo(tester.getCenter(find.text('乙')).dy, 1),
    );
    expect(post.pollsVotes, isNull);
    await tester.tap(find.text(t.poll_viewResults));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.poll_count));
    await tester.pumpWidget(_app(post, visible: false));
    await tester.pumpWidget(_app(post));
    expect(find.text(t.poll_percentage), findsOneWidget);
    expect(findAppIcon(AppIcons.checkCircle), findsNothing);
    expect(post.pollsVotes, isNull);

    // 同一份正文收到新的服务端投票记录后，旧草稿必须失效。
    await tester.pumpWidget(_app(post, visible: false));
    post.applyPollUpdate('poll', post.polls!.single, ['a']);
    await tester.pumpWidget(_app(post));
    expect(findAppIcon(AppIcons.checkCircle), findsOneWidget);
    await tester.tap(find.text(t.poll_vote));
    await tester.pumpAndSettle();
    expect(
      tester.getCenter(checked).dy,
      closeTo(tester.getCenter(find.text('甲')).dy, 1),
    );
    await tester.tap(checked);
    await tester.pump();
    expect(checked, findsNothing, reason: '点选标记和点选文字都只应切换一次');
  });

  testWidgets('同一楼层的相关链接记住展开和显示全部', (tester) async {
    final post = _post('<p>正文</p>').copyWith(
      linkCounts: [
        for (var i = 0; i < 6; i++)
          LinkCount(
            url: '/t/$i',
            title: '链接$i',
            internal: true,
            reflection: true,
            clicks: 0,
          ),
      ],
    );
    Widget build() =>
        _app(post, section: PostLinks(linkCounts: post.linkCounts));
    await tester.pumpWidget(build());
    await tester.tap(find.text(t.post_relatedLinks));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.post_moreLinks(1)));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(post, visible: false));
    await tester.pumpWidget(build());
    expect(find.text(t.post_moreLinks(1)), findsNothing);
    expect(
      findAppIcon(AppIcons.nestedReply),
      findsNWidgets(6),
    );
  });

  testWidgets('解决方案按楼层恢复，答案重排不会展开另一条', (tester) async {
    final post = _post('<p>首楼</p>');
    const a = AcceptedAnswer(
      postNumber: 4,
      username: 'first',
      cooked: '<p>A</p>',
    );
    const b = AcceptedAnswer(
      postNumber: 7,
      username: 'second',
      cooked: '<p>B</p>',
    );
    Widget build(List<AcceptedAnswer> answers) =>
        _app(post, section: PostSolutionBanner(acceptedAnswers: answers));
    await tester.pumpWidget(build([a, b]));
    await tester.tap(find.text('second'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(post, visible: false));
    await tester.pumpWidget(build([a, b]));
    expect(
      tester.widget<FluxdoRender>(find.byType(FluxdoRender)).cookedHtml,
      contains('B'),
    );
    await tester.pumpWidget(build([b, a]));
    expect(
      tester.widget<FluxdoRender>(find.byType(FluxdoRender)).cookedHtml,
      contains('B'),
    );
  });

  testWidgets('图片轮播重挂后画面和计数器一起回到所选页', (tester) async {
    final post = _post('<p>图集</p>');
    final urls = [for (var i = 0; i < 11; i++) 'https://example.com/$i.svg'];
    Widget build() => _app(
      post,
      section: Builder(
        builder: (context) => buildImageCarousel(
          context: context,
          theme: FluxTheme.of(context),
          nodeId: 'gallery',
          images: [
            for (final url in urls) GridImageData(src: url, fullSrc: url),
          ],
          galleryInfo: GalleryInfo.fromImages(urls),
          linkedImageBuilder: (_, index) => Center(child: Text('图片$index')),
        ),
      ),
    );
    await tester.pumpWidget(build());
    await tester.tap(findAppIcon(AppIcons.chevronRight));
    await tester.pumpAndSettle();
    expect(find.text('2 / 11'), findsOneWidget);
    await tester.pumpWidget(_app(post, visible: false));
    await tester.pumpWidget(build());
    expect(find.text('2 / 11'), findsOneWidget);
    expect(find.text('图片1').hitTestable(), findsOneWidget);
  });
}
