import 'dart:convert';

import '../../helpers/flux_button_finder.dart';
import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/draft.dart';
import 'package:fluxdo/pages/create_topic_page.dart';
import 'package:fluxdo/providers/discourse_providers.dart';
import 'package:fluxdo/providers/draft_store_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_desktop_layout.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_draft_restore_banner.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_editor.dart';
import 'package:fluxdo/widgets/post/reply_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/memory_draft_store.dart';

Future<void> _hydratePreloaded() async {
  await PreloadedDataService().hydrateFromHtml(
    '<meta id="data-discourse-setup"><script id="data-preloaded" type="application/json">${jsonEncode({
      'currentUser': {'id': 1, 'username': 'tester', 'can_tag_topics': false},
      'siteSettings': {
        'min_topic_title_length': 6,
        'min_first_post_length': 10,
        'min_post_length': 20,
        'max_post_length': 10000,
        'tagging_enabled': false,
      },
      'site': {'categories': [], 'top_tags': []},
    })}</script>',
  );
}

Draft _draft({String? title, String? reply}) => Draft(
  draftKey: 'test_draft',
  data: DraftData(title: title, reply: reply),
);

Future<ProviderContainer> _pumpDesktopCreateTopic(
  WidgetTester tester, {
  required Size size,
  required String draftKey,
  required DraftData draftData,
}) async {
  PlatformUtils.debugDesktopOverride = true;
  addTearDown(() => PlatformUtils.debugDesktopOverride = null);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  SharedPreferences.setMockInitialValues({'pref_use_rich_composer': false});
  FlutterSecureStorage.setMockInitialValues({'linux_do_username': 'tester'});
  final prefs = await SharedPreferences.getInstance();
  final store = MemoryDraftStore();
  await store.write(
    accountId: 'tester',
    draftKey: draftKey,
    data: draftData,
    sequence: 1,
  );

  final service = DiscourseService();
  final interceptor = InterceptorsWrapper(
    onRequest: (request, handler) {
      handler.resolve(
        Response(
          requestOptions: request,
          data: {'success': 'OK', 'draft': null, 'draft_sequence': 0},
        ),
      );
    },
  );
  service.dio.interceptors.insert(0, interceptor);
  addTearDown(() => service.dio.interceptors.remove(interceptor));
  await tester.runAsync(_hydratePreloaded);

  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      localDraftStoreProvider.overrideWithValue(store),
      categoriesProvider.overrideWith((_) async => const []),
      tagsProvider.overrideWith((_) async => const []),
      canTagTopicsProvider.overrideWith((_) async => false),
    ],
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    container.dispose();
  });

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: CreateTopicPage(draftKey: draftKey),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  group('formatComposerDraftPreview', () {
    test('有标题时优先返回压缩空白后的标题', () {
      expect(
        formatComposerDraftPreview(
          _draft(title: '  桌面端草稿  标题  ', reply: '| 列 1 | 列 2 |'),
        ),
        '桌面端草稿 标题',
      );
    });

    test('无标题时清理 Markdown 表格语法为可读摘要', () {
      const table = '| 列 1 | 列 2 |\n| --- | :---: |\n| 内容 | 详情 |';
      expect(
        formatComposerDraftPreview(_draft(reply: table)),
        '列 1 · 列 2 · 内容 · 详情',
      );
    });

    test('清理常见 Markdown 块级与行内语法', () {
      const md = '''
# 标题草稿
> **重点** 与 *斜体* 以及 ~~删除线~~
- [x] 查看 [文档](https://linux.do) 和 `code`
![截图|690x388](upload://abc.png)
[details="展开摘要"]
更多说明
[/details]
```dart
print('ok');
```
''';
      expect(
        formatComposerDraftPreview(_draft(reply: md)),
        '标题草稿 重点 与 斜体 以及 删除线 查看 文档 和 code 截图 展开摘要 更多说明 print(\'ok\');',
      );
    });

    test('普通多行纯文本按空格连接，纯分隔线/围栏返回空串', () {
      expect(
        formatComposerDraftPreview(_draft(reply: '第一行内容\n第二行内容')),
        '第一行内容 第二行内容',
      );
      expect(
        formatComposerDraftPreview(_draft(reply: '---\n```\n```')),
        '',
      );
    });
  });

  group('桌面端底部居中草稿恢复浮岛', () {
    testWidgets('宽屏下居中悬浮、显示完整双行层级与丢弃/恢复按钮，且不压右下角字数提示', (tester) async {
      await _pumpDesktopCreateTopic(
        tester,
        size: const Size(1280, 800),
        draftKey: 'desktop_wide_draft',
        draftData: DraftData(
          reply: '| 列 1 | 列 2 |\n| --- | --- |\n| 内容 | 详情 |',
        ),
      );

      final banner = find.byKey(const ValueKey('create-topic-draft-banner'));
      final draftSurface = find.byKey(
        const ValueKey('composer-draft-island-surface'),
      );
      final discardBtn = find.byKey(
        const ValueKey('create-topic-draft-discard'),
      );
      final restoreBtn = find.byKey(
        const ValueKey('create-topic-draft-restore'),
      );

      expect(banner, findsOneWidget);
      expect(draftSurface, findsOneWidget);
      expect(find.text(S.current.createTopic_draftBannerTitle), findsOneWidget);
      expect(find.text('列 1 · 列 2 · 内容 · 详情'), findsOneWidget);
      expect(discardBtn, findsOneWidget);
      expect(restoreBtn, findsOneWidget);
      expect(findFluxButton(FluxButtonVariant.plain, S.current.common_discard), findsOneWidget);
      expect(findFluxButton(FluxButtonVariant.tonal, S.current.common_restore), findsOneWidget);

      final bannerRect = tester.getRect(banner);
      expect(
        (bannerRect.center.dx - 640.0).abs(),
        lessThanOrEqualTo(1.5),
      );
      expect(
        bannerRect.width,
        lessThanOrEqualTo(ComposerDesktopViewport.bannerMaxWidth + 1.0),
      );
      expect(
        bannerRect.left,
        greaterThanOrEqualTo(ComposerDesktopViewport.documentSideInset - 1.0),
      );
      expect(
        bannerRect.right,
        lessThanOrEqualTo(
          1280.0 - ComposerDesktopViewport.documentSideInset + 1.0,
        ),
      );

      final bodyCount = find.textContaining('0 / 10');
      expect(bodyCount, findsOneWidget);
      final bodyCountRect = tester.getRect(bodyCount);
      expect(bodyCountRect.bottom, lessThanOrEqualTo(bannerRect.top));

      await tester.tap(restoreBtn);
      await tester.pumpAndSettle();

      expect(banner, findsNothing);
      expect(find.textContaining('列 1'), findsOneWidget);
    });

    testWidgets('窄窗下位于底部横排工具栏正上方居中，点击丢弃后收起', (tester) async {
      await _pumpDesktopCreateTopic(
        tester,
        size: const Size(820, 700),
        draftKey: 'desktop_narrow_draft',
        draftData: DraftData(reply: '窄窗未发送草稿正文'),
      );

      final banner = find.byKey(const ValueKey('create-topic-draft-banner'));
      final formatRow = find.byKey(const ValueKey('composer-format-row'));
      final bodyCount = find.textContaining('0 / 10');

      expect(banner, findsOneWidget);
      expect(formatRow, findsOneWidget);
      expect(bodyCount, findsOneWidget);

      final bannerRect = tester.getRect(banner);
      final toolbarRect = tester.getRect(formatRow);
      final bodyCountRect = tester.getRect(bodyCount);

      expect(
        (bannerRect.center.dx - 410.0).abs(),
        lessThanOrEqualTo(1.5),
      );
      expect(bannerRect.bottom, lessThan(toolbarRect.top));
      expect(bodyCountRect.bottom, lessThanOrEqualTo(bannerRect.top));

      await tester.tap(
        find.byKey(const ValueKey('create-topic-draft-discard')),
      );
      await tester.pumpAndSettle();
      expect(banner, findsNothing);
    });

    testWidgets('停靠态 ReplySheet 下居中浮在底部横栏正上方且不压字数提示', (tester) async {
      PlatformUtils.debugDesktopOverride = true;
      addTearDown(() => PlatformUtils.debugDesktopOverride = null);
      tester.view.physicalSize = const Size(960, 420);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SharedPreferences.setMockInitialValues({'pref_use_rich_composer': false});
      FlutterSecureStorage.setMockInitialValues({
        'linux_do_username': 'tester',
      });
      final prefs = await SharedPreferences.getInstance();
      final store = MemoryDraftStore();
      await store.write(
        accountId: 'tester',
        draftKey: 'topic_99',
        data: DraftData(
          reply: '| 字段 | 说明 |\n| --- | --- |\n| 状态 | 正常 |',
          action: 'reply',
        ),
        sequence: 1,
      );

      final service = DiscourseService();
      final interceptor = InterceptorsWrapper(
        onRequest: (request, handler) {
          handler.resolve(
            Response(
              requestOptions: request,
              data: {'success': 'OK', 'draft': null, 'draft_sequence': 0},
            ),
          );
        },
      );
      service.dio.interceptors.insert(0, interceptor);
      addTearDown(() => service.dio.interceptors.remove(interceptor));
      await tester.runAsync(_hydratePreloaded);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          localDraftStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        container.dispose();
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TranslationProvider(
            child: AppWindow(
              navigatorKey: navigatorKey,
              locale: const Locale('zh'),
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: FluxScaffold(
                body: ReplySheet(
                  topicId: 99,
                  onDockedClose: (_) {},
                ),
              ),
            ),
          ),
        ),
      );

      // 抢先写入一点内容触发待决定草稿恢复浮岛，模拟后台草稿未覆盖输入
      final field = find.descendant(
        of: find.byType(MarkdownEditor),
        matching: find.byType(FluxTextField),
      );
      expect(field, findsOneWidget);
      tester.widget<FluxTextField>(field).controller!.text = '先写两字';
      await tester.pumpAndSettle();

      final banner = find.byKey(const ValueKey('reply-draft-banner'));
      final formatRow = find.byKey(const ValueKey('composer-format-row'));
      final bodyCount = find.textContaining('4 / 20');

      expect(banner, findsOneWidget);
      expect(formatRow, findsOneWidget);
      expect(bodyCount, findsOneWidget);
      expect(find.text('字段 · 说明 · 状态 · 正常'), findsOneWidget);
      expect(
        findFluxButton(FluxButtonVariant.plain, S.current.common_discard),
        findsOneWidget,
      );
      expect(
        findFluxButton(FluxButtonVariant.tonal, S.current.common_restore),
        findsOneWidget,
      );

      final bannerRect = tester.getRect(banner);
      final toolbarRect = tester.getRect(formatRow);
      final bodyCountRect = tester.getRect(bodyCount);

      expect((bannerRect.center.dx - 480.0).abs(), lessThanOrEqualTo(1.5));
      expect(bannerRect.bottom, lessThan(toolbarRect.top));
      expect(bodyCountRect.bottom, lessThanOrEqualTo(bannerRect.top));

      await tester.tap(find.byKey(const ValueKey('reply-draft-restore')));
      await tester.pumpAndSettle();
      expect(banner, findsNothing);
      expect(
        tester.widget<FluxTextField>(field).controller!.text,
        contains('字段'),
      );
    });
  });
}
