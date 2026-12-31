import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/pages/topic_reader_page/reader_document.dart';
import 'package:fluxdo/pages/topic_reader_page/reader_preferences.dart';
import 'package:fluxdo/pages/topic_reader_page/topic_reader_page.dart';
import 'package:fluxdo/pages/topic_reader_page/widgets/reader_toc_panel.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/fonts/font_catalog.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/widgets/common/app_bottom_sheet.dart';
import 'package:fluxdo/widgets/common/paper_texture.dart';
import 'package:fluxdo/widgets/post/small_action_item.dart' show PostTypes;
import 'package:fluxdo_render/fluxdo_render.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ReaderTestThemeNotifier extends ThemeNotifier {
  _ReaderTestThemeNotifier(super.prefs, Set<String> loadedFonts) {
    state = state.copyWith(loadedFonts: loadedFonts);
  }

  @override
  Future<void> syncFonts() async {}
}

Post _makePost({
  required int id,
  required int postNumber,
  required String cooked,
  DateTime? createdAt,
}) {
  final ts = createdAt ?? DateTime.utc(2026, 5, 1, 9, 0);
  return Post(
    id: id,
    username: 'op_user',
    name: '楼主作者',
    avatarTemplate: '/avatar/{size}.png',
    cooked: cooked,
    postNumber: postNumber,
    postType: PostTypes.regular,
    createdAt: ts,
    updatedAt: ts,
    likeCount: 0,
    replyCount: 0,
  );
}

TopicDetail _makeDetail(List<Post> posts, {int? postsCount}) {
  return TopicDetail(
    id: 888,
    title: '深入理解 Flutter 渲染架构',
    slug: 'flutter-render',
    postsCount: postsCount ?? posts.length,
    postStream: PostStream(
      posts: posts,
      stream: posts.map((p) => p.id).toList(),
    ),
    categoryId: 1,
    closed: false,
    archived: false,
    createdAt: DateTime.utc(2026, 5, 1, 9, 0),
    createdBy: TopicUser(
      id: 1,
      username: 'op_user',
      name: '楼主作者',
      avatarTemplate: '/avatar/{size}.png',
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    LocaleSettings.setLocale(AppLocale.zh);
  });

  Widget buildApp({
    required TopicDetail detail,
    Future<Post?> Function(int topicId)? firstPostLoader,
    Size size = const Size(420, 840),
    FluxThemeMode themeMode = FluxThemeMode.light,
    FluxThemeData? theme,
    Set<String>? loadedFonts,
  }) {
    return ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        if (loadedFonts != null)
          themeProvider.overrideWith(
            (ref) => _ReaderTestThemeNotifier(prefs, loadedFonts),
          ),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          themeMode: themeMode,
          theme: theme ?? FluxThemeData.standard(brightness: Brightness.light),
          darkTheme: FluxThemeData.standard(brightness: Brightness.dark),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: MediaQuery(
            data: MediaQueryData(size: size),
            child: TopicReaderPage(
              initialDetail: detail,
              firstPostLoader: firstPostLoader,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('阅读字体切换同步正文和标题字体并保留引用、表格设置', (tester) async {
    await tester.runAsync(FontCatalog.load);
    addTearDown(() => FontCatalog.setAll(const []));
    final miSans = FontCatalog.byId('misans')!;
    final serif = FontCatalog.byId('source-han-serif')!;
    const original = FluxdoRenderStyle(
      quoteBackground: false,
      quoteBarWidth: 2.0,
      tableStyle: FluxdoTableStyle.card,
      tableWidthMode: FluxdoTableWidthMode.fixed,
    );
    final theme = FluxThemeData.standard(fontFamily: miSans.family, extensions: [original]);
    final detail = _makeDetail([
      _makePost(id: 1, postNumber: 1, cooked: '<p>阅读模式正文</p>'),
    ]);
    await tester.pumpWidget(
      buildApp(
        detail: detail,
        theme: theme,
        loadedFonts: {miSans.id, serif.id},
      ),
    );
    await tester.pumpAndSettle();

    final render = find.byType(FluxdoRender);
    FluxdoRenderStyle readerStyle() =>
        FluxTheme.of(tester.element(render)).extension<FluxdoRenderStyle>() ?? FluxdoRenderStyle.standard;
    final articleTitle = find.byWidgetPredicate(
      (widget) =>
          widget is FluxSelectableText &&
          widget.textSpan?.toPlainText() == detail.title,
    );
    TextStyle titleStyle() =>
        tester.widget<FluxSelectableText>(articleTitle).textSpan!.style!;
    final initialBody = tester.widget<FluxdoRender>(render).baseTextStyle!;
    expect(initialBody.letterSpacing, 0.0);
    expect(initialBody.leadingDistribution, TextLeadingDistribution.even);
    expect(readerStyle(), original);
    expect(titleStyle().fontWeight, FontWeight.w600);
    expect(titleStyle().fontVariations, isNull);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(TopicReaderPage)),
    );
    final reader = container.read(readerPreferencesProvider.notifier);
    for (final font in [serif, miSans]) {
      reader.setFontChoice(font.id);
      await tester.pumpAndSettle();
      expect(readerStyle().headingFontFamily, font.family);
      expect(
        tester.widget<FluxdoRender>(render).baseTextStyle!.fontFamily,
        font.family,
      );
    }

    reader.setFontChoice(FontChoice.system);
    await tester.pumpAndSettle();
    final systemStyle = readerStyle();
    expect(titleStyle().fontVariations, isNull);
    expect(systemStyle.quoteBackground, original.quoteBackground);
    expect(systemStyle.quoteBarWidth, original.quoteBarWidth);
    expect(systemStyle.tableStyle, original.tableStyle);
    expect(systemStyle.tableWidthMode, original.tableWidthMode);
  });

  testWidgets('阅读栏按实际宽度分档，长帖分块传入两侧相邻块', (tester) async {
    final html = List.generate(
      36,
      (i) => '<h2>第 $i 节</h2><p>${'用于校验接缝的阅读内容' * 5}</p>',
    ).join();
    final detail = _makeDetail([_makePost(id: 3, postNumber: 1, cooked: html)]);
    await tester.pumpWidget(
      buildApp(detail: detail, size: const Size(800, 600)),
    );
    await tester.pumpAndSettle();

    final interior = find
        .byWidgetPredicate(
          (widget) =>
              widget is FluxdoRender &&
              widget.chunkIndex > 0 &&
              widget.chunkIndex + 1 < (widget.chunkCount ?? 1),
        )
        .first;
    final render = tester.widget<FluxdoRender>(interior);
    expect(render.previousBlock, isNotNull);
    expect(render.nextBlock, isNotNull);
    expect(render.baseTextStyle!.fontSize, 17.0);
    expect(
      FluxdoTypographyScope.maybeOf(tester.element(interior)),
      FluxdoTypographySpec.regular,
    );
  });

  testWidgets('窄屏：首贴沉浸阅读，轻触呼出自适应返回栏与悬浮胶囊，支持目录与排版调节', (tester) async {
    tester.view.physicalSize = const Size(420, 840);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final detail = _makeDetail([
      _makePost(
        id: 1,
        postNumber: 1,
        cooked:
            '<h2>第一章 布局原理</h2><p>这里是第一章的详细技术解析内容。</p>'
            '<h2>第二章 绘制管线</h2><p>这里是第二章的绘制管线说明。</p>',
      ),
    ], postsCount: 15);

    await tester.pumpWidget(buildApp(detail: detail));
    await tester.pumpAndSettle();

    expect(find.text('深入理解 Flutter 渲染架构'), findsWidgets);
    expect(find.textContaining('14 条回复'), findsOneWidget);

    // 轻触正文空白处，确保没有点中回到讨论按钮。
    final surface = find.byKey(const ValueKey('reader_content_tap_surface'));
    final footer = find.byKey(const ValueKey('reader_footer_back_to_discussion'));
    final point = tester.getRect(surface).centerLeft + const Offset(12, 0);
    expect(tester.getRect(footer).contains(point), isFalse);
    await tester.tapAt(point);
    await tester.pumpAndSettle();
    expect(find.byType(AppBackButton), findsOneWidget);
    expect(find.byKey(const ValueKey('reader_capsule_toc')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('reader_capsule_typesetting')),
      findsOneWidget,
    );

    // 打开目录弹窗并点选标题
    await tester.tap(find.byKey(const ValueKey('reader_capsule_toc')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第二章 绘制管线').last);
    await tester.pumpAndSettle();

    // 重新呼出浮层并打开排版设置
    await tester.tapAt(point);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reader_capsule_typesetting')));
    await tester.pumpAndSettle();

    // 排版面板使用离散字号、应用字体方案与纸张底色
    await tester.tap(find.byKey(const ValueKey('reader_paper_paper')));
    await tester.tap(find.byKey(const ValueKey('reader_font_system')));
    await tester.tap(find.byKey(const ValueKey('reader_font_size_19')));
    await tester.tap(find.byKey(const ValueKey('reader_spacing_relaxed')));
    await tester.tap(find.byKey(const ValueKey('reader_weight_semibold')));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(TopicReaderPage)),
    );
    final updatedPrefs = container.read(readerPreferencesProvider);
    expect(updatedPrefs.paperTheme, ReaderPaperTheme.paper);
    expect(updatedPrefs.fontChoice, FontChoice.system);
    expect(updatedPrefs.fontSize, 19.0);
    expect(updatedPrefs.lineSpacing, ReaderLineSpacing.relaxed);
    expect(updatedPrefs.fontWeight, ReaderFontWeight.semiBold);
    expect(find.byType(PaperBackground), findsWidgets);
  });

  testWidgets('窄屏长目录每次打开定位当前节，支持多行标题和手动翻回开头', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          home: const FluxScaffold(),
        ),
      ),
    );
    final headings = [
      for (var i = 1; i <= 60; i++)
        ReaderHeading(
          id: 'h$i',
          title: i.isEven ? '第 $i 节\n多行标题' : '第 $i 节',
          level: i.isEven ? 3 : 2,
          itemKey: 'i$i',
          anchorKey: 'a$i',
        ),
    ];
    final page = tester.element(find.byType(FluxScaffold));
    final panel = find.byType(ReaderTocPanel);
    Finder row(int i) => find.byKey(ValueKey('reader_toc_heading_h$i'));
    Future<void> open(String? activeId) async {
      AppBottomSheet.showDraggable<void>(
        context: page,
        title: '目录',
        initialSize: .65,
        bodyBuilder: (context, scroll) => ReaderTocPanel(
          headings: headings,
          palette: ReaderPalette.resolve(
            FluxTheme.of(context),
            ReaderPaperTheme.followTheme,
          ),
          activeHeadingId: activeId,
          scrollController: scroll,
          onSelectHeading: (_) => Navigator.of(context).pop(),
        ),
      );
      await tester.pumpAndSettle();
    }

    await open('h40');
    final bounds = tester.getRect(panel);
    expect(row(39).hitTestable(), findsOneWidget);
    expect(row(41).hitTestable(), findsOneWidget);
    final top = tester.getTopLeft(row(40)).dy;
    expect((top - bounds.top) / bounds.height, closeTo(.35, .06));
    final scroll = tester.widget<ReaderTocPanel>(panel).scrollController!;
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(row(1).hitTestable(), findsOneWidget);
    await tester.tap(row(1));
    await tester.pumpAndSettle();
    expect(panel, findsNothing);

    await open('h60');
    expect(row(60).hitTestable(), findsOneWidget);
    final gap = tester.getRect(panel).bottom - tester.getRect(row(60)).bottom;
    expect(gap, inInclusiveRange(0, 12));
    await tester.tap(row(60));
    await tester.pumpAndSettle();

    await open(null);
    expect(row(1).hitTestable(), findsOneWidget);
    await tester.tap(row(1));
    await tester.pumpAndSettle();
  });

  testWidgets('无标题首贴：窄屏胶囊隐藏目录，宽屏不展开空侧栏', (tester) async {
    tester.view.physicalSize = const Size(420, 840);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final plainDetail = _makeDetail([
      _makePost(id: 9, postNumber: 1, cooked: '<p>没有标题标签的纯段落。</p>'),
    ]);
    await tester.pumpWidget(buildApp(detail: plainDetail));
    await tester.pumpAndSettle();

    await tester.tapAt(const Offset(210, 420));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reader_capsule_toc')), findsNothing);
    expect(
      find.byKey(const ValueKey('reader_capsule_typesetting')),
      findsOneWidget,
    );
  });

  testWidgets('宽屏：有标题时左侧常驻目录默认展开且可收起，首贴未缓存时按需拉取 1 楼', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    // 模拟从深楼层（#50）进入，initialDetail 中尚未包含 1 楼
    final deepDetail = _makeDetail([
      _makePost(id: 50, postNumber: 50, cooked: '<p>第 50 楼回复</p>'),
    ], postsCount: 50);
    final firstPost = _makePost(
      id: 1,
      postNumber: 1,
      cooked: '<h2>章节一</h2><p>正文一</p><h2>章节二</h2><p>正文二</p>',
    );

    await tester.pumpWidget(
      buildApp(
        detail: deepDetail,
        firstPostLoader: (_) async => firstPost,
        size: const Size(1280, 800),
      ),
    );
    await tester.pumpAndSettle();

    final sidebar = find.byKey(const ValueKey('reader_wide_toc_sidebar'));
    expect(sidebar, findsOneWidget);
    expect(tester.getSize(sidebar).width, 280);
    expect(find.text('章节一'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('reader_toc_sidebar_close')));
    await tester.pumpAndSettle();
    expect(tester.getSize(sidebar).width, 0);
  });

  testWidgets('点击返回按钮正常退出阅读页', (tester) async {
    final detail = _makeDetail([
      _makePost(id: 1, postNumber: 1, cooked: '<h2>第一节</h2><p>正文内容</p>'),
    ]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: Builder(
              builder: (context) => FluxScaffold(
                body: Center(
                  child: FluxButton(
                    onPressed: () {
                      Navigator.of(context).push<void>(
                        InteractionPageRoute<void>(
                          builder: (_) => TopicReaderPage(initialDetail: detail),
                        ),
                      );
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(TopicReaderPage), findsOneWidget);

    await tester.tapAt(const Offset(210, 420));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reader_top_back')));
    await tester.pumpAndSettle();
    expect(find.byType(TopicReaderPage), findsNothing);
  });
}
