import 'dart:async';
import 'dart:convert';

import '../../helpers/flux_button_finder.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/models/search_result.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_object_controller.dart';
import 'package:fluxdo/widgets/markdown_editor/link_insert_dialog.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_toolbar.dart';
import 'package:fluxdo/widgets/markdown_editor/poll_builder_dialog.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_import_pipeline.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';
import 'package:fluxdo/widgets/markdown_editor/uploads/markdown_insertion_anchor.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart';
import 'package:fluxdo_render/semantic_editor.dart';

class _TestUser extends CurrentUserNotifier {
  @override
  Future<User?> build() async =>
      User(id: 1, username: 'tester', trustLevel: 1);
}

class _DocCodec extends SemanticComposerCodec {
  _DocCodec(this.initialDoc);
  final SemanticNode initialDoc;
  int importCalls = 0;

  @override
  Future<ComposerImportResult<SemanticNode>> import(
    String raw, {
    Duration timeout = const Duration(seconds: 10),
    bool guarded = true,
  }) async {
    importCalls++;
    if (importCalls == 1) {
      return ComposerImportResult.success(initialDoc);
    }
    return ComposerImportResult.success(
      SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: raw.isEmpty ? const [] : [SemanticNode('text', text: raw)],
          ),
        ],
      ),
    );
  }
}

Future<void> _pumpApp(
  WidgetTester tester,
  Widget child, {
  bool desktop = false,
  Size size = const Size(900, 760),
  Map<int, Category>? categoryMap,
  ValueNotifier<bool>? tickerEnabled,
  bool settle = true,
}) async {
  PlatformUtils.debugDesktopOverride = desktop;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(() => PlatformUtils.debugDesktopOverride = null);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetViewInsets);

  const keyboardChannel = MethodChannel('com.fluxdo/interactive_keyboard');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    keyboardChannel,
    (call) async => call.method == 'begin' ? {'supported': false} : null,
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      keyboardChannel,
      null,
    ),
  );

  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.runAsync(() async {
    if (!PreloadedDataService().isLoaded) {
      await PreloadedDataService().hydrateFromHtml(
        '<meta id="data-discourse-setup">'
        '<script id="data-preloaded" type="application/json">'
        '${jsonEncode({
          'currentUser': {'id': 1, 'username': 'tester'},
          'siteSettings': {'min_post_length': 1, 'max_post_length': 10000},
          'site': {'categories': [], 'top_tags': []},
        })}'
        '</script>',
      );
    }
  });

  Widget body = FluxScaffold(resizeToAvoidBottomInset: false, body: child);
  if (tickerEnabled != null) {
    body = ValueListenableBuilder<bool>(
      valueListenable: tickerEnabled,
      builder: (_, enabled, inner) => TickerMode(enabled: enabled, child: inner!),
      child: body,
    );
  }

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith(_TestUser.new),
        emojiGroupsProvider.overrideWith(
          (ref) => Stream.value(<String, List<Emoji>>{}),
        ),
        if (categoryMap != null)
          categoryMapProvider.overrideWithValue(AsyncValue.data(categoryMap)),
      ],
      child: TranslationProvider(
        child: AppWindow(
          locale: const Locale('zh'),
          navigatorKey: navigatorKey,
          supportedLocales: AppLocaleUtils.supportedLocales,
          theme: FluxThemeData.standard(
            platform: desktop ? TargetPlatform.windows : TargetPlatform.android,
          ),
          home: body,
        ),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('I10 浮层定位纯函数与链接协议校验', () {
    test('窄窗 200px 补全浮层动态缩宽不抛 ArgumentError，键盘挤占时不硬撑 120px', () {
      final narrow = computeComposerOverlayLayout(
        screenSize: const Size(200, 600),
        viewPadding: const EdgeInsets.only(top: 24),
        viewInsets: EdgeInsets.zero,
        caretRect: const Rect.fromLTWH(160, 100, 2, 20),
        preferredWidth: 260,
        preferredMaxHeight: 240,
      );
      expect(narrow.width, 184.0);
      expect(narrow.left, 8.0);
      expect(narrow.top, 124.0);
      expect(narrow.maxHeight, lessThanOrEqualTo(240.0));

      // 软键盘顶起后上下均仅剩约 60px，不应被 120px 下限硬撑出屏幕
      final tight = computeComposerOverlayLayout(
        screenSize: const Size(390, 600),
        viewPadding: const EdgeInsets.only(top: 40),
        viewInsets: const EdgeInsets.only(bottom: 430),
        caretRect: const Rect.fromLTWH(20, 90, 2, 20),
        preferredWidth: 260,
        preferredMaxHeight: 240,
      );
      expect(tight.maxHeight, lessThan(60.0));
      expect(tight.maxHeight, greaterThanOrEqualTo(0.0));
    });

    test('链接工具栏定位扣减软键盘 viewInsets.bottom 且窄窗安全', () {
      final withKeyboard = computeLinkToolbarLayout(
        screenSize: const Size(390, 800),
        viewPadding: const EdgeInsets.only(top: 44),
        viewInsets: const EdgeInsets.only(bottom: 350),
        rangeGlobal: const Rect.fromLTWH(20, 520, 120, 22),
      );
      // 800 - 350 - 40 - 8 = 402
      expect(withKeyboard.top, lessThanOrEqualTo(402.0));
      expect(withKeyboard.left, 12.0);
      expect(withKeyboard.right, 12.0);

      final narrow = computeLinkToolbarLayout(
        screenSize: const Size(200, 600),
        viewPadding: EdgeInsets.zero,
        viewInsets: EdgeInsets.zero,
        rangeGlobal: const Rect.fromLTWH(180, 10, 15, 20),
      );
      expect(narrow.top, greaterThanOrEqualTo(8.0));
      expect(narrow.alignX, inInclusiveRange(-1.0, 1.0));
    });

    test('isVisitableLinkUrl 严格校验协议白名单', () {
      expect(isVisitableLinkUrl('https://linux.do/t/1'), isTrue);
      expect(isVisitableLinkUrl('http://example.com'), isTrue);
      expect(isVisitableLinkUrl('mailto:hi@example.com'), isTrue);
      expect(isVisitableLinkUrl('/t/topic/123'), isTrue);

      expect(isVisitableLinkUrl(''), isFalse);
      expect(isVisitableLinkUrl('//evil.com'), isFalse);
      expect(isVisitableLinkUrl('javascript:alert(1)'), isFalse);
      expect(isVisitableLinkUrl('vbscript:msgbox(1)'), isFalse);
      expect(isVisitableLinkUrl('data:text/html,hi'), isFalse);
      expect(isVisitableLinkUrl('upload://abc.pdf'), isFalse);
      expect(isVisitableLinkUrl('https://'), isFalse);
    });
  });

  group('I10 LinkInsertDialog 编码、危险协议拦截、选区藏框与 Esc 联想', () {
    SearchTopic topic(String query) => SearchTopic(
      id: 100,
      title: '$query的拍摄技巧',
      slug: 'photo',
      tags: const [],
      postsCount: 10,
      views: 100,
      closed: false,
      archived: false,
    );

    Future<void> openLookup(
      WidgetTester tester,
      Future<List<SearchTopic>> Function(String) lookup, {
      ValueChanged<Map<String, String>?>? onResult,
    }) async {
      await _pumpApp(
        tester,
        Builder(
          builder: (context) => FluxButton(
            onPressed: () async {
              final result = await showLinkInsertDialog(
                context,
                searchTopics: lookup,
              );
              onResult?.call(result);
            },
            child: const Text('open'),
          ),
        ),
        categoryMap: const {},
        size: const Size(360, 500),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('两字联想紧跟网址框，选择后解除错误、填入标题，保留后续手改文字', (
      tester,
    ) async {
      Map<String, String>? result;
      final queries = <String>[];
      await openLookup(tester, (q) async {
        queries.add(q);
        return [topic(q)];
      }, onResult: (value) => result = value);
      final fields = find.byType(FluxTextField);
      final insert = find.text(S.current.composer_toolsInsert);
      await tester.enterText(fields.first, '日落');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
      expect(queries, ['日落']);
      final row = find.text('日落的拍摄技巧', findRichText: true);
      expect(
        tester.getTopLeft(row).dy,
        greaterThan(tester.getBottomLeft(fields.first).dy),
      );
      expect(
        tester.getBottomLeft(row).dy,
        lessThan(tester.getTopLeft(fields.last).dy),
      );
      await tester.tap(insert);
      await tester.pumpAndSettle();
      expect(find.text(S.current.link_chooseTopic), findsOneWidget);
      final address = tester.widget<FluxTextField>(fields.first);
      final caption = tester.widget<FluxTextField>(fields.last);
      expect(address.focusNode!.hasFocus, isTrue);
      expect(result, isNull);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.text(S.current.link_chooseTopic), findsNothing);
      expect(address.controller!.text, endsWith('/t/photo/100'));
      expect(caption.controller!.text, '日落的拍摄技巧');
      await tester.enterText(fields.first, '晚霞');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
      expect(caption.controller!.text, isEmpty);
      await tester.enterText(fields.last, '看看这里');
      await tester.tap(find.text('晚霞的拍摄技巧', findRichText: true));
      await tester.pumpAndSettle();
      await tester.tap(insert);
      await tester.pumpAndSettle();
      expect(result?['url'], endsWith('/t/photo/100'));
      expect(result?['text'], '看看这里');
      expect(queries, ['日落', '晚霞']);
    });

    testWidgets('不搜索输入法预编辑、网址或短词，清空后旧响应不会重开列表', (
      tester,
    ) async {
      final response = Completer<List<SearchTopic>>();
      final queries = <String>[];
      await openLookup(tester, (q) {
        queries.add(q);
        return response.future;
      });
      final url = find.byType(FluxTextField).first;
      await tester.showKeyboard(url);
      tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: 'riluo',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5),
      ));
      await tester.pump(const Duration(milliseconds: 450));
      for (final text in ['日', 'example.com/files', 'mailto:a@example.com']) {
        await tester.enterText(url, text);
        await tester.pump(const Duration(milliseconds: 450));
      }
      expect(queries, isEmpty);
      await tester.enterText(url, '日落');
      await tester.pump(const Duration(milliseconds: 450));
      expect(queries, ['日落']);
      await tester.tap(
        find.descendant(of: url, matching: find.byType(FluxIconButton)),
      );
      await tester.pump();
      response.complete([topic('日落')]);
      await tester.pumpAndSettle();
      expect(find.text('日落的拍摄技巧', findRichText: true), findsNothing);
      expect(tester.widget<FluxTextField>(url).controller!.text, isEmpty);
      expect(tester.widget<FluxTextField>(url).focusNode!.hasFocus, isTrue);
    });

    for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
      testWidgets('站内话题失败可立即重试，保留光标和手填的链接文字 $kind', (tester) async {
        final queries = <String>[];
        final response = Completer<List<SearchTopic>>();
        await openLookup(tester, (q) async {
          queries.add(q);
          if (queries.length == 1) throw Exception('offline');
          return response.future;
        });
        final fields = find.byType(FluxTextField);
        await tester.enterText(fields.last, '这篇教程');
        await tester.enterText(fields.first, '日落');
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pumpAndSettle();

        final field = tester.widget<FluxTextField>(fields.first);
        final caption = tester.widget<FluxTextField>(fields.last).controller!;
        const selection = TextSelection.collapsed(offset: 1);
        field.controller!.selection = selection;
        final retry = find.text(S.current.common_loadFailedTapRetry);
        final gesture = await tester.startGesture(
          tester.getCenter(retry),
          kind: kind,
        );
        await tester.pump();
        expect(field.focusNode!.hasFocus, isTrue);
        await gesture.up();
        await tester.pump();
        expect(queries, ['日落', '日落']);
        expect(retry, findsNothing);
        expect(field.controller!.selection, selection);
        expect(caption.text, '这篇教程');
        response.complete([topic('日落')]);
        await tester.pumpAndSettle();
        expect(field.focusNode!.hasFocus, isTrue);
        expect(field.controller!.selection, selection);
        await tester.tap(find.text('日落的拍摄技巧', findRichText: true));
        await tester.pumpAndSettle();
        expect(field.controller!.text, endsWith('/t/photo/100'));
        expect(caption.text, '这篇教程');
      });
    }

    testWidgets('重试途中改词，旧结果不能盖住新词的空结果', (tester) async {
      final pending = Completer<List<SearchTopic>>();
      final queries = <String>[];
      await openLookup(tester, (q) async {
        queries.add(q);
        if (queries.length == 1) throw Exception('offline');
        if (q == '日落') return pending.future;
        return [];
      });
      final url = find.byType(FluxTextField).first;
      await tester.enterText(url, '日落');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
      final retry = find.text(S.current.common_loadFailedTapRetry);
      await tester.tap(retry);
      await tester.pump();
      await tester.enterText(url, '晚霞');
      await tester.pump(const Duration(milliseconds: 450));
      pending.complete([topic('日落')]);
      await tester.pumpAndSettle();
      expect(queries, ['日落', '日落', '晚霞']);
      expect(find.text('日落的拍摄技巧', findRichText: true), findsNothing);
      expect(find.text(S.current.search_noResults), findsOneWidget);
      expect(retry, findsNothing);
    });

    testWidgets('联想失败和没有结果时仍可手动插入网址', (tester) async {
      Map<String, String>? result;
      await openLookup(tester, (q) async {
        if (q == 'Flutter 3.0') throw Exception('offline');
        return [];
      }, onResult: (value) => result = value);
      final url = find.byType(FluxTextField).first;
      await tester.enterText(url, 'Flutter 3.0');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
      expect(find.text(S.current.common_loadFailedTapRetry), findsOneWidget);
      await tester.enterText(url, '日落');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
      expect(find.text(S.current.search_noResults), findsOneWidget);
      expect(find.text(S.current.common_loadFailedTapRetry), findsNothing);
      await tester.enterText(url, 'linux.do/t/test/11');
      await tester.pumpAndSettle();
      expect(find.text(S.current.search_noResults), findsNothing);
      await tester.tap(find.text(S.current.composer_toolsInsert));
      await tester.pumpAndSettle();
      expect(result?['url'], 'https://linux.do/t/test/11');
      expect(result?['text'], isEmpty);
    });

    test('normalizeUrl 补协议、编码散落 % 与空格/中文且不双重编码 %20', () {
      expect(
        LinkInsertDialog.normalizeUrl('example.com/100% off'),
        'https://example.com/100%25%20off',
      );
      expect(
        LinkInsertDialog.normalizeUrl('https://example.com/a%20b'),
        'https://example.com/a%20b',
      );
      expect(
        LinkInsertDialog.normalizeUrl('example.com/中文 路径?q=1#锚点'),
        'https://example.com/%E4%B8%AD%E6%96%87%20%E8%B7%AF%E5%BE%84?q=1#%E9%94%9A%E7%82%B9',
      );
      expect(
        isSafeSemanticUrl(
          LinkInsertDialog.normalizeUrl('example.com/hello world'),
          requireValidUri: true,
        ),
        isTrue,
      );
      expect(LinkInsertDialog.normalizeUrl('/t/foo/1'), '/t/foo/1');
      expect(LinkInsertDialog.normalizeUrl('#heading 1'), '#heading%201');
    });

    test('isValidUrl 拦截危险协议、空主机与控制字符', () {
      expect(LinkInsertDialog.isValidUrl('javascript:alert(1)'), isFalse);
      expect(LinkInsertDialog.isValidUrl('vbscript:foo'), isFalse);
      expect(LinkInsertDialog.isValidUrl('data:text/html,<x>'), isFalse);
      expect(LinkInsertDialog.isValidUrl('https://'), isFalse);
      expect(LinkInsertDialog.isValidUrl('https://a.com/\nfoo'), isFalse);
      expect(LinkInsertDialog.isValidUrl('mailto:not-an-email'), isFalse);

      expect(LinkInsertDialog.isValidUrl('linux.do'), isTrue);
      expect(LinkInsertDialog.isValidUrl('https://linux.do/a b'), isTrue);
      expect(LinkInsertDialog.isValidUrl('mailto:a@b.com'), isTrue);
    });

    testWidgets('表单校验拒绝 javascript: 并显示 editor_invalidLinkUrl；hideTextInput 隐藏文本框', (
      tester,
    ) async {
      Map<String, String>? result;
      await _pumpApp(
        tester,
        Builder(
          builder: (context) => FluxButton(
            onPressed: () async {
              result = await showLinkInsertDialog(context, hideTextInput: true);
            },
            child: const Text('open'),
          ),
        ),
        desktop: true,
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // hideTextInput: true 时仅渲染 1 个输入框（URL）
      expect(find.byType(FluxTextFormField), findsOneWidget);

      await tester.enterText(find.byType(FluxTextFormField), 'javascript:alert(1)');
      await tester.tap(find.descendant(of:find.byType(LinkInsertDialog),matching:find.text(S.current.common_confirm)));
      await tester.pumpAndSettle();
      expect(find.text(S.current.editor_invalidLinkUrl), findsOneWidget);
      expect(result, isNull);

      await tester.enterText(find.byType(FluxTextFormField), 'example.com/a b');
      await tester.tap(find.descendant(of:find.byType(LinkInsertDialog),matching:find.text(S.current.common_confirm)));
      await tester.pumpAndSettle();
      expect(result?['url'], 'https://example.com/a%20b');
    });

    testWidgets('联想项展示分类与标签上下文；按一次 Esc 仅收下拉不关弹窗，再按 Esc 才关弹窗', (
      tester,
    ) async {
      final category = Category(
        id: 42,
        name: '开发调优',
        color: '315FE7',
        textColor: 'FFFFFF',
        slug: 'dev',
      );
      await _pumpApp(
        tester,
        Builder(
          builder: (context) => FluxButton(
            onPressed: () {
              showLinkInsertDialog(
                context,
                searchTopics: (_) async => [
                  SearchTopic(
                    id: 100,
                    title: '富文本编辑器架构设计',
                    slug: 'rich-editor',
                    categoryId: 42,
                    tags: const [Tag(name: 'flutter'), Tag(name: 'editor')],
                    postsCount: 10,
                    views: 100,
                    closed: false,
                    archived: false,
                  ),
                ],
              );
            },
            child: const Text('open'),
          ),
        ),
        desktop: true,
        categoryMap: {42: category},
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(FluxTextFormField).first, '富文本架构');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();

      expect(find.text('富文本编辑器架构设计'), findsOneWidget);
      expect(find.text('开发调优'), findsOneWidget);
      expect(find.text('#flutter #editor'), findsOneWidget);

      // 第一次按 Esc：仅收起联想列表，弹窗仍存在
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('富文本编辑器架构设计'), findsNothing);
      expect(find.byType(FluxAlertDialog), findsOneWidget);

      // 第二次按 Esc：关闭弹窗
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(FluxAlertDialog), findsNothing);
    });
  });

  group('I10 桌面端链接工具栏、编辑保富格式、语义直建与生命周期', () {
    testWidgets('显式链接工具栏 4 按钮+缩略 URL+分隔线，鼠标按下点击复制与移除链接不失焦', (
      tester,
    ) async {
      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: [
              SemanticNode('text', text: '查看 '),
              SemanticNode(
                'text',
                text: '官方文档',
                marks: [
                  SemanticMark('strong'),
                  SemanticMark('link', {'href': 'https://example.com/docs'}),
                ],
              ),
              SemanticNode('text', text: ' 了解更多'),
            ],
          ),
        ],
      );
      final controller = TextEditingController(text: 'init');
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpApp(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focusNode,
          semanticCodec: _DocCodec(doc),
        ),
        desktop: true,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final blockId = editor.blocks.first.id;
      focusNode.requestFocus();
      await tester.pump();
      // 光标落入「官方文档」（偏移 4）
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: blockId, offset: 4)),
      );
      await tester.pump();
      await tester.pump();

      // 显式链接：显示编辑/复制/移除链接/访问+缩略URL+分隔线，隐藏「加载预览」
      expect(find.byTooltip('编辑链接'), findsOneWidget);
      expect(find.byTooltip('复制链接'), findsOneWidget);
      expect(find.byTooltip('移除链接'), findsOneWidget);
      expect(find.byTooltip('加载预览'), findsNothing);
      expect(find.byTooltip('访问链接'), findsOneWidget);
      expect(find.text('example.com/docs'), findsOneWidget);
      expect(find.byKey(const ValueKey('link-toolbar-divider')), findsOneWidget);

      // 桌面鼠标按下点击「复制链接」：不被失焦吞掉，剪贴板收到 URL 且编辑器仍持焦
      final copyCenter = tester.getCenter(find.byTooltip('复制链接'));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.down(copyCenter);
      await tester.pump();
      await mouse.up();
      await tester.pump();
      expect(copiedText, 'https://example.com/docs');
      expect(focusNode.hasFocus, isTrue);

      // 鼠标点击「编辑链接」，只改 URL 不改文字 → 原位保留 **加粗** 富格式
      await tester.tap(find.byTooltip('编辑链接'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(FluxTextFormField).first,
        'https://example.com/v2',
      );
      await tester.tap(findFluxButton(FluxButtonVariant.filled));
      await tester.pumpAndSettle();

      final blockAfterEdit = editor.textBlockById(blockId)!;
      expect(
        blockAfterEdit.content.marks.any(
          (m) => m.kind == MarkKind.strong && m.start == 3 && m.end == 7,
        ),
        isTrue,
      );
      expect(
        blockAfterEdit.content.marks.any(
          (m) => m.kind == MarkKind.link && m.attr == 'https://example.com/v2',
        ),
        isTrue,
      );

      // 光标重新进链接，点击「移除链接」：保留加粗文字、移除链接
      focusNode.requestFocus();
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: blockId, offset: 4)),
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byTooltip('移除链接'));
      await tester.pumpAndSettle();
      final blockAfterUnlink = editor.textBlockById(blockId)!;
      expect(blockAfterUnlink.content.text, '查看 官方文档 了解更多');
      expect(
        blockAfterUnlink.content.marks.any((m) => m.kind == MarkKind.link),
        isFalse,
      );
      expect(
        blockAfterUnlink.content.marks.any((m) => m.kind == MarkKind.strong),
        isTrue,
      );
    });

    testWidgets('自动链隐藏移除链接和缩略 URL、显示加载预览；TickerMode 关闭与失焦统一销毁浮层', (
      tester,
    ) async {
      final tickerEnabled = ValueNotifier<bool>(true);
      addTearDown(tickerEnabled.dispose);

      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: [
              SemanticNode(
                'text',
                text: 'https://linux.do/t/demo/1',
                marks: [
                  SemanticMark('link', {
                    'href': 'https://linux.do/t/demo/1',
                    'markup': 'linkify',
                  }),
                ],
              ),
            ],
          ),
        ],
      );
      final controller = TextEditingController(text: 'init');
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpApp(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focusNode,
          semanticCodec: _DocCodec(doc),
        ),
        desktop: true,
        tickerEnabled: tickerEnabled,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final blockId = editor.blocks.first.id;
      focusNode.requestFocus();
      await tester.pump();
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: blockId, offset: 5)),
      );
      await tester.pump();
      await tester.pump();

      // 自动链独占段：隐藏移除链接、隐藏缩略 URL、显示加载预览与访问图标
      expect(find.byTooltip('编辑链接'), findsOneWidget);
      expect(find.byTooltip('复制链接'), findsOneWidget);
      expect(find.byTooltip('移除链接'), findsNothing);
      expect(find.byTooltip('加载预览'), findsOneWidget);
      expect(find.byTooltip('访问链接'), findsOneWidget);
      expect(find.text('linux.do/t/demo/1'), findsNothing);
      expect(find.byKey(const ValueKey('link-toolbar-divider')), findsOneWidget);

      // 此时 LocalEscapeGuard 处于激活态
      final guards = tester
          .widgetList<LocalEscapeGuard>(find.byType(LocalEscapeGuard))
          .toList();
      expect(guards.any((g) => g.canHandle()), isTrue);

      // 桌面端 Tab 切焦至链接工具栏，Esc 关闭浮条并回焦正文
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(find.byTooltip('编辑链接'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byTooltip('编辑链接'), findsNothing);
      expect(focusNode.hasFocus, isTrue);

      // 再次唤出后切换 TickerMode=false（如切预览/最小化）→ 销毁浮层
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: blockId, offset: 6)),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byTooltip('编辑链接'), findsOneWidget);

      tickerEnabled.value = false;
      await tester.pump();
      await tester.pump();
      expect(find.byTooltip('编辑链接'), findsNothing);
    });

    testWidgets('_insertLink 折叠态直建语义链接支持 `[求助] 标题` 不经 Markdown 拼接', (
      tester,
    ) async {
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode('paragraph', content: [SemanticNode('text', text: '前缀 ')]),
        ],
      );
      final controller = TextEditingController(text: 'init');
      final focusNode = FocusNode();
      final key = GlobalKey<RichComposerEditorState>();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpApp(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          focusNode: focusNode,
          semanticCodec: _DocCodec(doc),
        ),
        desktop: true,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      focusNode.requestFocus();
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: editor.blocks.first.id, offset: 3),
        ),
      );
      await tester.pump();

      // 触发 Ctrl+K 打开链接弹窗
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(find.byType(LinkInsertDialog), findsOneWidget);
      await tester.enterText(
        find.byType(FluxTextFormField).at(0),
        'https://linux.do/t/1',
      );
      await tester.enterText(
        find.byType(FluxTextFormField).at(1),
        '[求助] 标题',
      );
      await tester.tap(findFluxButton(FluxButtonVariant.filled));
      await tester.pumpAndSettle();

      expect(key.currentState!.flushToController(), isTrue);
      expect(controller.text, contains(r'[\[求助\] 标题](https://linux.do/t/1)'));
    });
  });

  group('I6 附件 [2026]财务报告.pdf 语义直建', () {
    test('buildAttachmentSemanticFragment 清洗换行并构合法 attachment link mark', () {
      final frag = buildAttachmentSemanticFragment(
        UploadResult(
          shortUrl: 'upload://report2026.pdf',
          originalFilename: '[2026]\n财务报告.pdf',
          url: 'https://example.com/uploads/report2026.pdf',
          humanFilesize: '2.4 MB',
        ),
      );
      final serialized = const SemanticDocumentCodec().serialize(frag);
      expect(
        serialized,
        r'[\[2026\] 财务报告.pdf|attachment](upload://report2026.pdf) (2.4 MB)',
      );
    });

    testWidgets('端到端上传含方括号普通附件不走 cook、不锁死发布且导出保真', (tester) async {
      final doc = SemanticNode(
        'doc',
        content: [SemanticNode('paragraph')],
      );
      final codec = _DocCodec(doc);
      final controller = TextEditingController(text: 'init');
      final key = GlobalKey<RichComposerEditorState>();
      addTearDown(controller.dispose);

      await _pumpApp(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          semanticCodec: codec,
        ),
        desktop: true,
      );

      final callsBeforeUpload = codec.importCalls;
      final completer = Completer<UploadResult>();
      key.currentState!.debugQueueUpload(
        '/tmp/report.pdf',
        '[2026]财务报告.pdf',
        image: false,
        execute: (_, _) => completer.future,
      );
      await tester.pump();
      expect(key.currentState!.hasPendingUploads, isTrue);

      completer.complete(
        UploadResult(
          shortUrl: 'upload://fin2026.pdf',
          originalFilename: '[2026]财务报告.pdf',
          url: 'https://example.com/fin2026.pdf',
          humanFilesize: '1.8 MB',
        ),
      );
      await tester.pumpAndSettle();

      // 普通附件直建语义节点，不再触发 codec.import
      expect(codec.importCalls, callsBeforeUpload);
      expect(key.currentState!.hasPendingUploads, isFalse);
      expect(key.currentState!.flushToController(), isTrue);
      expect(
        controller.text,
        r'[\[2026\]财务报告.pdf|attachment](upload://fin2026.pdf) (1.8 MB)',
      );
    });
  });

  group('paste-to-link 与空列表项多行纯文本拆分', () {
    test('富文本 tryRichPasteUrlOverSelection 给选区套显式链接并拒危险协议与 URL 选区', () {
      final session = SemanticEditorSession(
        SemanticNode(
          'doc',
          content: [
            SemanticNode(
              'paragraph',
              content: [SemanticNode('text', text: '点击这里查看')],
            ),
          ],
        ),
      );
      addTearDown(session.dispose);
      final editor = session.editor;
      final id = editor.blocks.first.id;
      editor.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: id, offset: 0),
          extent: EditorPosition(blockId: id, offset: 4),
        ),
      );

      // 危险协议不套链
      expect(
        tryRichPasteUrlOverSelection(editor, 'javascript:alert(1)'),
        isFalse,
      );
      // 合法 URL 套显式链接
      expect(
        tryRichPasteUrlOverSelection(editor, 'https://linux.do/docs'),
        isTrue,
      );
      expect(
        const SemanticDocumentCodec().serialize(session.exportTree()),
        '[点击这里](https://linux.do/docs)查看',
      );
    });

    test('源码模式 tryWrapSelectionWithUrl 精准过滤非 URL/BBCode 选区', () {
      const normalSel = TextEditingValue(
        text: '阅读 文档 详情',
        selection: TextSelection(baseOffset: 3, extentOffset: 5),
      );
      expect(
        tryWrapSelectionWithUrl(normalSel, 'https://linux.do'),
        '[文档](https://linux.do)',
      );
      expect(
        tryWrapSelectionWithUrl(normalSel, 'javascript:alert(1)'),
        isNull,
      );

      // 选中 BBCode 或 URL 本身时不包裹
      const bbcodeSel = TextEditingValue(
        text: '[quote]内容[/quote]',
        selection: TextSelection(baseOffset: 0, extentOffset: 17),
      );
      expect(tryWrapSelectionWithUrl(bbcodeSel, 'https://linux.do'), isNull);

      const urlSel = TextEditingValue(
        text: 'https://a.com',
        selection: TextSelection(baseOffset: 0, extentOffset: 13),
      );
      expect(tryWrapSelectionWithUrl(urlSel, 'https://b.com'), isNull);
    });

    test('空列表项粘贴多行纯文本拆为多条同级列表项且可单步撤销', () {
      final session = SemanticEditorSession(
        SemanticNode(
          'doc',
          content: [
            SemanticNode(
              'ordered_list',
              attrs: const {'order': 1, 'tight': true},
              content: [
                SemanticNode(
                  'list_item',
                  content: [SemanticNode('paragraph')],
                ),
              ],
            ),
          ],
        ),
      );
      addTearDown(session.dispose);
      final editor = session.editor;
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: editor.blocks.first.id, offset: 0),
        ),
      );

      expect(
        tryPasteMultilineIntoEmptyListItem(editor, '苹果\n香蕉\n橙子'),
        isTrue,
      );
      expect(editor.blocks.length, 3);
      expect(
        editor.blocks.every((b) => b is TextBlock && b.isListItem && b.ordered),
        isTrue,
      );
      expect(
        const SemanticDocumentCodec().serialize(session.exportTree()),
        '1. 苹果\n2. 香蕉\n3. 橙子',
      );

      editor.undo();
      expect(editor.blocks.length, 1);
      expect((editor.blocks.first as TextBlock).content.text, isEmpty);
    });
  });

  group('E13 对象精确复制/剪切、移除预览与网格上传保留容器', () {
    testWidgets('ComposerObjectController 复制/剪切走 exportObjectMarkdown；移除预览转 <url>', (
      tester,
    ) async {
      String? clipboardText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboardText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'blockquote',
            content: [
              SemanticNode(
                'paragraph',
                content: [SemanticNode('text', text: '引用内段落')],
              ),
              SemanticNode(
                'image_grid',
                content: [
                  SemanticNode(
                    'paragraph',
                    content: [
                      SemanticNode('image', attrs: {
                        'src': 'https://example.com/1.png',
                        'alt': 'a',
                      }),
                      SemanticNode('image', attrs: {
                        'src': 'https://example.com/2.png',
                        'alt': 'b',
                      }),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      final session = SemanticEditorSession(doc);
      addTearDown(session.dispose);

      late BuildContext savedContext;
      await _pumpApp(
        tester,
        Builder(
          builder: (context) {
            savedContext = context;
            return const SizedBox.shrink();
          },
        ),
      );

      final objectController = ComposerObjectController(
        context: () => savedContext,
        editor: () => session.editor,
        contentActions: FluxdoEditorContentActions(),
        resumeEditing: () {},
        focusEditor: () {},
        viewImage: (_, _) {},
        editIsland: (_) {},
        editContainer: (_) {},
        openLink: (_) {},
        requestMenu: (_) {},
        exportObjectMarkdown: session.exportObjectMarkdown,
      );
      addTearDown(objectController.dispose);

      // 复制网格内单图（此前经扁平片段导出会拒编）
      final gridBlock = session.editor.blocks.whereType<IslandBlock>().single;
      final gridImageTarget = EditorGridImageTarget(
        gridBlock.id,
        0,
        'https://example.com/1.png',
      );
      final sel = objectController.presentation(gridImageTarget)!;
      sel.actions.firstWhere((a) => a.label == '复制').run!();
      expect(clipboardText, contains('https://example.com/1.png'));

      // 非语义态 LazyVideoNode 也暴露「移除预览」并输出尖括号 <url> 且保留外层容器
      final plainEditor = EditorState(
        blocks: [
          IslandBlock(
            id: 'vid_1',
            containers: const [QuoteFrame(groupId: 'q1')],
            node: const LazyVideoNode(
              id: 'vid_1',
              provider: LazyVideoProvider.youtube,
              videoId: 'demo123',
              url: 'https://youtu.be/demo123',
              title: 'Demo',
            ),
          ),
        ],
      );
      addTearDown(plainEditor.dispose);
      final plainObjController = ComposerObjectController(
        context: () => savedContext,
        editor: () => plainEditor,
        contentActions: FluxdoEditorContentActions(),
        resumeEditing: () {},
        focusEditor: () {},
        viewImage: (_, _) {},
        editIsland: (_) {},
        editContainer: (_) {},
        openLink: (_) {},
        requestMenu: (_) {},
      );
      addTearDown(plainObjController.dispose);

      final vidSel = plainObjController.presentation(
        const EditorBlockTarget('vid_1'),
      )!;
      final removeAction = vidSel.actions.firstWhere(
        (a) => a.label == '移除预览',
      );
      removeAction.run!();

      final replaced = plainEditor.blocks.first as TextBlock;
      expect(replaced.containers.length, 1);
      expect(replaced.containers.single, isA<QuoteFrame>());
      expect(plainEditor.exportMarkdown().trim(), '> <https://youtu.be/demo123>');
    });

    testWidgets('容器内图片网格追加异步上传图片后保留 containers 不劈裂容器', (tester) async {
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'blockquote',
            content: [
              SemanticNode(
                'image_grid',
                content: [
                  SemanticNode(
                    'paragraph',
                    content: [
                      SemanticNode('image', attrs: {
                        'src': 'https://example.com/a.png',
                        'alt': 'a',
                      }),
                      SemanticNode('image', attrs: {
                        'src': 'https://example.com/b.png',
                        'alt': 'b',
                      }),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      final controller = TextEditingController(text: 'init');
      final key = GlobalKey<RichComposerEditorState>();
      addTearDown(controller.dispose);

      await _pumpApp(
        tester,
        RichComposerEditor(
          key: key,
          controller: controller,
          semanticCodec: _DocCodec(doc),
        ),
        desktop: true,
        settle: false,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final gridBefore = editor.blocks.whereType<IslandBlock>().single;
      expect(gridBefore.containers, isNotEmpty);

      final completer = Completer<UploadResult>();
      key.currentState!.debugQueueUpload(
        '/tmp/c.png',
        'c.png',
        image: true,
        gridId: gridBefore.id,
        execute: (_, _) => completer.future,
      );
      completer.complete(
        UploadResult(
          shortUrl: 'upload://c.png',
          originalFilename: 'c.png',
          url: 'https://example.com/c.png',
          width: 400,
          height: 300,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final gridAfter = editor.blocks.whereType<IslandBlock>().single;
      expect((gridAfter.node as ImageGridNode).images.length, 3);
      expect(gridAfter.containers, gridBefore.containers);
    });
  });

  group('I11 源码弹窗异步上传保真、applyLinePrefix、列表续行与过期投票', () {
    test('MarkdownInsertionAnchors.captureRange 精准平移并在选区内部被修改时置 rangeDirty', () {
      final controller = TextEditingController(text: 'hello world');
      addTearDown(controller.dispose);
      final anchors = MarkdownInsertionAnchors(controller);
      addTearDown(anchors.dispose);

      // 1. 选区前插入上传块 → 双端右移，rangeDirty=false
      controller.selection = const TextSelection(baseOffset: 6, extentOffset: 11);
      final uploadAnchor = anchors.capture();
      uploadAnchor.offset = 0;
      final range = anchors.captureRange();
      anchors.insertBlock(uploadAnchor, '![pic](upload://1.png)');
      expect(range.rangeDirty, isFalse);
      expect(
        controller.text.substring(range.start, range.end),
        'world',
      );
      expect(anchors.replaceRange(range, '[world](https://linux.do)'), isTrue);
      expect(controller.text, contains('![pic](upload://1.png)'));
      expect(controller.text, contains('[world](https://linux.do)'));

      // 2. 选区内部被外部修改 → rangeDirty=true，replaceRange 保守插入不覆写新内容
      controller.value = const TextEditingValue(
        text: 'abcdef',
        selection: TextSelection(baseOffset: 1, extentOffset: 5),
      );
      final dirtyRange = anchors.captureRange();
      controller.text = 'abXYZef';
      expect(dirtyRange.rangeDirty, isTrue);
      anchors.replaceRange(dirtyRange, '[link](https://a.com)');
      expect(controller.text, contains('XYZ'));
      expect(controller.text, contains('[link](https://a.com)'));
    });

    testWidgets('源码 insertLink 弹窗期间异步上传完成，确认后不覆盖新插入的图片', (tester) async {
      final controller = TextEditingController(text: '开头 选中词 结尾');
      final toolbarKey = GlobalKey<MarkdownToolbarState>();
      addTearDown(controller.dispose);

      await _pumpApp(
        tester,
        MarkdownToolbar(key: toolbarKey, controller: controller),
        desktop: true,
      );

      // 选中「选中词」(3..6)，先在开头放一个异步上传锚点
      controller.selection = const TextSelection.collapsed(offset: 0);
      final uploadAnchor = toolbarKey.currentState!.debugUploadAnchors.capture();
      controller.selection = const TextSelection(baseOffset: 3, extentOffset: 6);

      // 打开 insertLink 弹窗（不 await 阻塞）
      final linkFuture = toolbarKey.currentState!.insertLink(
        toolbarKey.currentContext!,
      );
      await tester.pumpAndSettle();

      // 弹窗打开期间异步上传完成并在开头插入图片
      toolbarKey.currentState!.debugUploadAnchors.insertBlock(
        uploadAnchor,
        '![img](upload://async.png)',
      );
      await tester.pump();

      // 提交链接对话框
      await tester.enterText(
        find.byType(FluxTextFormField).first,
        'https://linux.do',
      );
      await tester.tap(findFluxButton(FluxButtonVariant.filled));
      await tester.pumpAndSettle();
      await linkFuture;

      expect(controller.text, contains('![img](upload://async.png)'));
      expect(controller.text, contains('[选中词](https://linux.do)'));
    });

    testWidgets('applyLinePrefix 首行前缀内光标不抛 RangeError；多行正反向选区取消保持方向', (
      tester,
    ) async {
      final controller = TextEditingController(text: '# 标题');
      final toolbarKey = GlobalKey<MarkdownToolbarState>();
      addTearDown(controller.dispose);

      await _pumpApp(
        tester,
        MarkdownToolbar(key: toolbarKey, controller: controller),
      );

      // 光标落在前缀内（offset 0 和 offset 1）取消不越界
      controller.selection = const TextSelection.collapsed(offset: 1);
      toolbarKey.currentState!.applyLinePrefix('# ');
      expect(controller.text, '标题');
      expect(controller.selection, const TextSelection.collapsed(offset: 0));

      // 多行反向选区添加并取消，保持 baseOffset > extentOffset
      controller.value = const TextEditingValue(
        text: '- alpha\n- beta',
        selection: TextSelection(baseOffset: 14, extentOffset: 1),
      );
      toolbarKey.currentState!.applyLinePrefix('- ');
      expect(controller.text, 'alpha\nbeta');
      expect(controller.selection.baseOffset, 10);
      expect(controller.selection.extentOffset, 0);
    });

    testWidgets('源码列表续行：20 位超长数字敲回车不崩溃；粘贴带尾换行列表不续行；单键回车正常续行', (
      tester,
    ) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await _pumpApp(
        tester,
        MarkdownEditor(controller: controller),
        desktop: true,
      );

      // 1. 20 位超长数字列表敲单回车：不抛 FormatException 也不续行
      controller.value = const TextEditingValue(
        text: '12345678901234567890. item',
        selection: TextSelection.collapsed(offset: 26),
      );
      await tester.pump();
      controller.value = const TextEditingValue(
        text: '12345678901234567890. item\n',
        selection: TextSelection.collapsed(offset: 27),
      );
      await tester.pump();
      expect(controller.text, '12345678901234567890. item\n');

      // 2. 粘贴多行带尾换行列表（一次增加多字符）：不自动追加 "- "
      controller.value = const TextEditingValue(
        text: '',
        selection: TextSelection.collapsed(offset: 0),
      );
      await tester.pump();
      controller.value = const TextEditingValue(
        text: '- first\n- second\n',
        selection: TextSelection.collapsed(offset: 17),
      );
      await tester.pump();
      expect(controller.text, '- first\n- second\n');

      // 3. 正常有序列表单键回车 → 正确续行 "2. "
      controller.value = const TextEditingValue(
        text: '1. first',
        selection: TextSelection.collapsed(offset: 8),
      );
      await tester.pump();
      controller.value = const TextEditingValue(
        text: '1. first\n',
        selection: TextSelection.collapsed(offset: 9),
      );
      await tester.pump();
      expect(controller.text, '1. first\n2. ');
    });

    testWidgets('PollBuilderDialog 编辑过期关闭时间点击选日期不抛断言崩溃', (tester) async {
      await _pumpApp(
        tester,
        Builder(
          builder: (context) => FluxButton(
            onPressed: () {
              showPollBuilderDialog(
                context,
                initial: PollSpec(
                  type: kPollTypeRegular,
                  results: 'always',
                  public: true,
                  chartType: 'bar',
                  title: '旧投票',
                  options: const ['甲', '乙'],
                  close: DateTime(2020, 1, 1, 10, 30),
                ),
              );
            },
            child: const Text('open-poll'),
          ),
        ),
      );

      await tester.tap(find.text('open-poll'));
      await tester.pumpAndSettle();

      // 编辑态已展开高级区，点击过期关闭时间按钮弹出 FluxDatePicker 不崩溃
      expect(find.text('2020-01-01 10:30'), findsOneWidget);
      await tester.ensureVisible(find.text('2020-01-01 10:30'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2020-01-01 10:30'));
      await tester.pumpAndSettle();
      expect(find.byType(FluxDatePicker), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('E8 宿主接线：composing 守卫、Ctrl+M 切模式与 Ctrl+Shift+V 纯字面粘贴', () {
    testWidgets('composing 期间 Ctrl+K 不弹链接框；Ctrl+M 切模式；Ctrl+Shift+V 纯字面插入', (
      tester,
    ) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.getData') {
            return <String, dynamic>{'text': '**纯字面**'};
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      var switchedToSource = false;
      final doc = SemanticNode(
        'doc',
        content: [
          SemanticNode('paragraph', content: [SemanticNode('text', text: 'ab')]),
        ],
      );
      final controller = TextEditingController(text: 'init');
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpApp(
        tester,
        RichComposerEditor(
          controller: controller,
          focusNode: focusNode,
          semanticCodec: _DocCodec(doc),
          onSwitchToSource: () => switchedToSource = true,
        ),
        desktop: true,
      );

      final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor)).state;
      final blockId = editor.blocks.first.id;
      focusNode.requestFocus();
      editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: blockId, offset: 2)),
      );
      await tester.pump();

      // 1. composing 状态下 Ctrl+K 不触发弹窗（P1-24）
      editor.updateComposing(const TextRange(start: 0, end: 2));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.byType(LinkInsertDialog), findsNothing);
      editor.updateComposing(TextRange.empty);

      // 2. Ctrl+Shift+V 触发 onPastePlainText：纯字面插入 `**纯字面**` 不解析为粗体
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      final block = editor.textBlockById(blockId)!;
      expect(block.content.text, 'ab**纯字面**');
      expect(
        block.content.marks.any((m) => m.kind == MarkKind.strong),
        isFalse,
      );

      // 3. Ctrl+M 触发 onToggleEditorMode 切源码
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyM);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyM);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(switchedToSource, isTrue);
    });
  });
}
