import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/providers/draft_store_provider.dart';

import '../helpers/memory_draft_store.dart';

import 'dart:convert';

import 'package:chat_bottom_container/listener_manager.dart';

import 'package:app_icons/app_icons.dart';
import 'package:dio/dio.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/pages/create_topic_page.dart';
import 'package:fluxdo/providers/discourse_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/discourse_cook_service.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_block_hover.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_page_chrome.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_header_actions.dart';
import 'package:fluxdo/services/draft_controller.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_chrome.dart';
import 'package:fluxdo/widgets/common/top_fade_scrim.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_view_mode_switcher.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_workbench.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_editor.dart';
import 'package:fluxdo/widgets/topic/topic_editor_helpers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fluxdo_render/editor.dart' show FluxdoEditor;

import '../helpers/app_icon_finder.dart';

void main() {
  for (final variant in [
    (true, 1100.0, false),
    (true, 700.0, false),
    (false, 390.0, false),
    (false, 320.0, false),
    (false, 390.0, true),
    (false, 320.0, true),
    (true, 1100.0, true),
  ]) {
    final (desktop, width, empty) = variant;
    testWidgets(
      '完整创建页 ${desktop ? "PC" : "手机"} $width${empty ? ' 空正文' : ''}：直接操作、类型切换和属性分区',
      (tester) async {
        PlatformUtils.debugDesktopOverride = desktop;
        addTearDown(() => PlatformUtils.debugDesktopOverride = null);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 760);
        final statusBarHeight = desktop ? 0.0 : 47.0;
        tester.view.padding = FakeViewPadding(top: statusBarHeight);
        tester.view.viewPadding = FakeViewPadding(top: statusBarHeight);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetViewInsets);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
        SharedPreferences.setMockInitialValues({
          'pref_use_rich_composer': true,
          'pref_ai_post_review_enabled': true,
        });
        final prefs = await SharedPreferences.getInstance();
        final categories = [
          Category.fromJson({
            'id': 1,
            'name': '开发',
            'color': '4b73e6',
            'permission': 1,
            'create_as_post_voting_default': false,
          }),
        ];
        final service = DiscourseService();
        final mock = InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(
              Response(
                requestOptions: options,
                data: {'draft': null, 'draft_sequence': 0, 'success': 'OK'},
              ),
            );
          },
        );
        service.dio.interceptors.insert(0, mock);
        addTearDown(() => service.dio.interceptors.remove(mock));
        await tester.runAsync(() async {
          await PreloadedDataService().hydrateFromHtml(
            '<meta id="data-discourse-setup"><script id="data-preloaded" type="application/json">${jsonEncode({
              'currentUser': {'id': 1, 'username': 'tester', 'can_tag_topics': true},
              'siteSettings': {'min_topic_title_length': 6, 'min_first_post_length': 20, 'max_post_length': 10000, 'tagging_enabled': true},
              'site': {'categories': [], 'top_tags': []},
            })}</script>',
          );
          await DiscourseCookService().ensureInitialized();
        });
        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            localDraftStoreProvider.overrideWithValue(MemoryDraftStore()),
            categoriesProvider.overrideWith((_) async => categories),
            tagsProvider.overrideWith((_) async => ['flutter', '体验']),
            canTagTopicsProvider.overrideWith((_) async => true),
          ],
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          container.dispose();
        });
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: TranslationProvider(
              child: AppWindow(
                navigatorKey: navigatorKey,
                builder: (context, child) => RepaintBoundary(
                  key: const ValueKey('app-menu-capture'),
                  child: child!,
                ),
                locale: const Locale('zh'),
                supportedLocales: AppLocaleUtils.supportedLocales,
                theme: FluxThemeData.standard(
                  extensions: const [
                    FluxInputStyle(
                      contentPadding: EdgeInsets.symmetric(horizontal: 12),
                    ),
                  ],
                  platform: desktop
                      ? TargetPlatform.macOS
                      : TargetPlatform.android,
                  colorScheme: buildSeedPalette(
                    seedColor: const Color(0xff4b73e6),
                    brightness: desktop ? Brightness.dark : Brightness.light,
                  ),
                ),
                // 从首页进入创建页，让 AppBar 自行生成返回按钮。
                initialRoute: '/create',
                routes: {
                  '/': (_) => const SizedBox.shrink(),
                  '/create': (_) => RepaintBoundary(
                    key: const ValueKey('create-page-capture'),
                    child: CreateTopicPage(
                      initialCategoryId: 1,
                      initialTags: ['flutter', '体验'],
                      initialTitle: empty ? '123123' : '分享最近的开发体验',
                      initialContent: empty ? '' : '最近重新整理了写作环境。\n\n常用工具应该留在手边，需要的时候能直接找到。\n\n大家平时更习惯怎样的编辑器？',
                    ),
                  ),
                },
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
        for (
          var i = 0;
          i < 40 &&
              find
                  .byKey(const ValueKey('composer-island-surface'))
                  .evaluate()
                  .isEmpty;
          i++
        ) {
          await tester.runAsync(
            () async => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }

        expect(tester.takeException(), isNull);
        final richEditor = tester.widget<FluxdoEditor>(
          find.byType(FluxdoEditor),
        );
        expect(
          richEditor.focusNode!.hasFocus,
          desktop,
          reason: '手机创建页不能自动聚焦文末并唤起键盘',
        );
        if (!desktop) {
          expect(richEditor.state.selection, isNull);
          final tail = empty
              ? find.byKey(const ValueKey('rich-composer-placeholder'))
              : find.descendant(
                  of: find.byType(FluxdoEditor),
                  matching: find.byWidgetPredicate(
                    (w) =>
                        w is RichText &&
                        w.text.toPlainText().contains('大家平时更习惯'),
                  ),
                );
          // 空白正文在未聚焦时就应能按提示所在的首行开始输入。
          await tester.tapAt(tester.getCenter(tail));
          await tester.pump();
          expect(richEditor.focusNode!.hasFocus, isTrue);
          for (final height in [60.0, 120.0, 200.0, 300.0]) {
            tester.view.viewInsets = FakeViewPadding(bottom: height);
            ChatBottomContainerListenerManager().flutterApi.keyboardHeight(
              height,
            );
            await tester.pump(const Duration(milliseconds: 16));
          }
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pump();
          final tailRect = tester.getRect(tail);
          final toolbarTop = tester
              .getRect(find.byKey(const ValueKey('composer-workbench')))
              .top;
          expect(
            tailRect.top,
            greaterThanOrEqualTo(statusBarHeight + FluxPageBar.standardHeight),
          );
          expect(tailRect.bottom, lessThanOrEqualTo(toolbarTop));
          tester.view.viewInsets = const FakeViewPadding();
          ChatBottomContainerListenerManager().flutterApi.keyboardHeight(0);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        }
        final appbar = find.byType(FluxPageBar);
        final publish = find.byKey(const ValueKey('composer-header-submit'));
        final bar = tester.widget<FluxPageBar>(appbar);
        final trigger = find.byKey(const ValueKey('composer-kind-trigger'));
        final groups = find.descendant(
          of: appbar,
          matching: find.byType(FluxBarActionGroup),
        );
        expect(bar.automaticallyImplyLeading, isTrue);
        expect(bar.leading, isNull);
        expect(bar.backgroundColor?.a, isNot(0));
        expect(groups, findsNWidgets(2));
        expect(
          find.descendant(
            of: groups.first,
            matching: find.byType(AppBackButton),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: groups.last, matching: publish),
          findsOneWidget,
        );
        final leading = tester.getRect(groups.first);
        final trailing = tester.getRect(groups.last);
        final target = FluxTheme.of(tester.element(appbar)).density.minTarget;
        expect(leading.left, FluxBarActionGroup.inset);
        expect(width - trailing.right, FluxBarActionGroup.inset);
        expect(leading.size, Size.square(target));
        expect(trailing.height, target);
        final title = tester.getRect(trigger);
        const gap = FluxSpacing.small;
        expect(title.left, closeTo(leading.right + gap, .01));
        expect(title.right, lessThanOrEqualTo(trailing.left - gap));
        final metadata = find.descendant(
          of: appbar,
          matching: find.byType(ComposerMetaBar),
        );
        expect(metadata, desktop ? findsOneWidget : findsNothing);
        final inline =
            desktop && width >= ComposerBlockHover.expandedControlWidth;
        if (inline) {
          final properties = tester.getRect(metadata);
          expect(properties.left, greaterThan(title.right));
          expect(properties.center.dy, closeTo(title.center.dy, .01));
        }
        if (desktop && !inline) {
          expect(bar.bottom?.preferredSize.height, 56);
          expect(
            tester.getRect(metadata).top,
            greaterThanOrEqualTo(title.bottom),
          );
        } else {
          expect(bar.bottom, isNull);
        }
        if (!desktop) {
          expect(find.byType(ComposerBarCapsule), findsNothing);
          expect(tester.getSize(publish), const Size(48, 48));
        }
        final publishTooltip = find.ancestor(
          of: publish,
          matching: find.byType(FluxTooltip),
        );
        expect(publishTooltip, findsOneWidget);
        expect(
          tester.widget<FluxTooltip>(publishTooltip).message,
          S.current.common_publish,
        );
        final chrome = ComposerChromeScope.maybeOf(tester.element(appbar))!;
        final blur = find.descendant(
          of: appbar,
          matching: find.byType(BackdropFilter),
        );
        expect(bar.scrolledUnder, same(chrome.scrolledUnder));
        expect(blur, findsNothing);
        expect(find.byType(TopFadeScrim), findsNothing);
        chrome.hide();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        if (statusBarHeight > 0) {
          expect(
            tester.widget<TopFadeScrim>(find.byType(TopFadeScrim)).height,
            statusBarHeight + 24,
            reason: '收起后的渐变仍应覆盖完整状态栏和消散尾巴',
          );
        } else {
          expect(find.byType(TopFadeScrim), findsNothing);
        }
        chrome.reveal();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(TopFadeScrim), findsNothing);
        final more = find.byKey(const ValueKey('composer-header-more'));
        if (width < 480) {
          expect(tester.getSize(more), const Size(44, 44));
          expect(
            tester.getRect(publish).left,
            tester.getRect(more).right,
            reason: '操作组内的更多与发布触区应相邻且不重叠',
          );
          expect(findAppIcon(AppIcons.trash), findsNothing);
          await tester.tap(more);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
          for (final action in [
            if (width < 390) 'preview',
            'review',
            'discard',
          ]) {
            expect(
              find.byKey(ValueKey('composer-header-$action')),
              findsOneWidget,
            );
          }
          await tester.tapAt(const Offset(2, 300));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
        } else {
          expect(more, findsOneWidget);
          for (final action in ['preview', 'review']) {
            expect(
              find.byKey(ValueKey('composer-header-$action-inline')),
              findsOneWidget,
            );
          }
        }
        expect(find.byType(ComposerTopicKindPicker), findsOneWidget);
        expect(find.byType(ComposerDesktopMetadata), findsNothing);
        expect(
          find.byKey(const ValueKey('composer-island-surface')),
          findsNWidgets(desktop && width >= 1040 ? 2 : 1),
        );
        final initialScroll = tester
            .widget<CustomScrollView>(
              find
                  .descendant(
                    of: find.byType(RichComposerEditor),
                    matching: find.byType(CustomScrollView),
                  )
                  .first,
            )
            .controller!;
        expect(
          initialScroll.position.maxScrollExtent,
          closeTo(0, .01),
          reason: '空白和短正文不应被最小高度或底部留白撑出滚动',
        );
        final scrollBeforeStatus = initialScroll.offset;
        final canvasBeforeStatus = tester.getRect(
          find.byType(CustomScrollView).first,
        );
        final status =
            tester
                    .widget<ComposerHeaderActions>(
                      find.byType(ComposerHeaderActions),
                    )
                    .draftStatus!
                as ValueNotifier<DraftSaveStatus>;
        for (final value in [
          DraftSaveStatus.pending,
          DraftSaveStatus.saving,
          DraftSaveStatus.saved,
          DraftSaveStatus.error,
        ]) {
          status.value = value;
          await tester.pump(const Duration(milliseconds: 200));
          expect(
            initialScroll.offset,
            scrollBeforeStatus,
            reason: '保存状态不能顶起正文',
          );
          expect(
            tester.getRect(find.byType(CustomScrollView).first),
            canvasBeforeStatus,
          );
        }
        final titleEditable = tester
            .state<EditableTextState>(
              find.descendant(
                of: find.byType(FluxTextFormField),
                matching: find.byType(EditableText),
              ),
            )
            .renderEditable;
        final richParagraph = tester.renderObject<RenderParagraph>(
          empty
              ? find.byKey(const ValueKey('rich-composer-placeholder'))
              : find
                    .descendant(
                      of: find.byType(FluxdoEditor),
                      matching: find.byWidgetPredicate(
                        (w) =>
                            w is RichText &&
                            w.text.toPlainText().contains('最近重新整理'),
                      ),
                    )
                    .first,
        );
        expect(
          titleEditable.localToGlobal(Offset.zero).dx,
          closeTo(richParagraph.localToGlobal(Offset.zero).dx, .1),
        );
        expect(
          titleEditable.localToGlobal(Offset(titleEditable.size.width, 0)).dx,
          closeTo(
            richParagraph
                .localToGlobal(Offset(richParagraph.constraints.maxWidth, 0))
                .dx,
            .1,
          ),
        );

        expect(
          find.descendant(
            of: find.byType(ComposerModeButton),
            matching: find.byType(Text),
          ),
          findsNothing,
        );
        final triggerButton = find
            .ancestor(of: trigger, matching: find.byType(FluxPressable))
            .first;
        final titleLabel = find.byKey(const ValueKey('composer-title-label'));
        expect(
          tester.widget<Text>(titleLabel).semanticsLabel,
          S.current.composer_kindTopic,
        );
        expect(find.text(S.current.composer_kindQuestion), findsNothing);
        final kindLabel = tester.renderObject<RenderParagraph>(
          find
              .descendant(of: titleLabel, matching: find.byType(RichText))
              .first,
        );
        expect(kindLabel.text.style?.fontSize, FluxBarTheme.titleSize);
        expect(
          kindLabel.didExceedMaxLines,
          isFalse,
          reason: '320 宽的手机也应完整显示创建类型与切换图标',
        );
        expect(
          kindLabel.getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: 1),
          ),
          isNotEmpty,
          reason: '极窄屏也应优先显示标题文字',
        );
        final triggerRect = tester.getRect(trigger);

        await tester.tap(triggerButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        for (final value in [false, true]) {
          expect(
            tester
                .getRect(find.byKey(ValueKey('composer-kind-option-$value')))
                .top,
            greaterThanOrEqualTo(triggerRect.bottom + 6),
          );
        }
        await tester.tap(
          find.byKey(const ValueKey('composer-kind-option-true')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester
              .widget<ComposerTopicKindPicker>(
                find.byType(ComposerTopicKindPicker),
              )
              .question,
          isTrue,
        );
        // 桌面收到触摸后返回键热区会变大，标题仍应紧跟返回键。
        expect(
          tester.getRect(trigger).left,
          closeTo(tester.getRect(groups.first).right + gap, .01),
        );
        // 第二项选中时再次打开，也不能把菜单居中盖到当前入口上。
        await tester.tap(triggerButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester
              .getRect(find.byKey(const ValueKey('composer-kind-option-false')))
              .top,
          greaterThanOrEqualTo(tester.getRect(trigger).bottom + 6),
        );

        await tester.tapAt(Offset(width - 4, 260));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        await tester.pump(const Duration(milliseconds: 400));

        expect(
          find.byKey(const ValueKey('composer-kind-option-true')),
          findsNothing,
        );

        await tester.tap(find.byType(ComposerModeButton));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(MarkdownEditor), findsOneWidget);
        final sourceScroll = tester
            .widget<CustomScrollView>(find.byType(CustomScrollView).first)
            .controller!;
        expect(
          sourceScroll.position.maxScrollExtent,
          closeTo(0, .01),
          reason: '源码模式也不应为底部避让额外增加一段滚动',
        );
        final sourceTitle = tester
            .state<EditableTextState>(
              find.descendant(
                of: find.byType(FluxTextFormField),
                matching: find.byType(EditableText),
              ),
            )
            .renderEditable;
        final sourceField = find.byWidgetPredicate(
          (w) =>
              w is FluxTextField &&
              w.decoration?.hintText == S.current.createTopic_contentHint,
        );
        final sourceBody = tester
            .state<EditableTextState>(
              find.descendant(
                of: sourceField,
                matching: find.byType(EditableText),
              ),
            )
            .renderEditable;
        expect(
          sourceTitle.localToGlobal(Offset.zero).dx,
          closeTo(sourceBody.localToGlobal(Offset.zero).dx, .1),
        );
        expect(
          sourceTitle.localToGlobal(Offset(sourceTitle.size.width, 0)).dx,
          closeTo(
            sourceBody.localToGlobal(Offset(sourceBody.size.width, 0)).dx,
            .1,
          ),
        );
        if (!desktop) {
          await tester.showKeyboard(sourceField);
          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          ChatBottomContainerListenerManager().flutterApi.keyboardHeight(300);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          final bodyController = tester
              .widget<FluxTextField>(sourceField)
              .controller!;
          final longText = List.filled(40, '继续输入，草稿状态不能改变当前阅读位置。').join('\n');
          bodyController.value = TextEditingValue(
            text: longText,
            selection: TextSelection.collapsed(offset: longText.length),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          await tester.pump();
          final offsetAfterInput = sourceScroll.offset;
          final actionsBeforeScroll = tester.getRect(groups.last);
          const threshold = ComposerChromeScope.scrolledUnderExtent;
          sourceScroll.jumpTo(threshold);
          await tester.pump();
          expect(blur, findsNothing, reason: '正文尚未滚入顶栏时保持实色');
          sourceScroll.jumpTo(threshold + 1);
          await tester.pump();
          expect(blur, findsOneWidget);
          expect(tester.getRect(groups.last), actionsBeforeScroll);
          sourceScroll.jumpTo(offsetAfterInput);
          await tester.pump();
          for (final reading in [false, true]) {
            if (reading) {
              sourceScroll.jumpTo(
                (sourceScroll.offset - 100).clamp(
                  0,
                  sourceScroll.position.maxScrollExtent,
                ),
              );
              await tester.pump();
            }
            final offsetBefore = sourceScroll.offset;
            final caretBefore = sourceBody.localToGlobal(
              sourceBody
                  .getLocalRectForCaret(bodyController.selection.extent)
                  .bottomLeft,
            );
            for (final value in [
              DraftSaveStatus.pending,
              DraftSaveStatus.saved,
              DraftSaveStatus.error,
            ]) {
              status.value = value;
              await tester.pump(const Duration(milliseconds: 200));
              expect(
                sourceScroll.offset,
                offsetBefore,
                reason: '输入和滚动过程中保存状态都不能顶起正文',
              );
              expect(
                sourceBody.localToGlobal(
                  sourceBody
                      .getLocalRectForCaret(bodyController.selection.extent)
                      .bottomLeft,
                ),
                caretBefore,
              );
              expect(find.text(S.current.composer_draftSaved), findsNothing);
              expect(find.text(S.current.composer_draftError), findsNothing);
            }
          }
          // 后续工具面板用例从光标可见的位置开始，避免离屏选区柄盖住入口。
          sourceScroll.jumpTo(sourceScroll.position.maxScrollExtent);
          await tester.pump();
          await tester.tap(find.byTooltip(S.current.composer_expandToolbar));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 450));
          final island = tester.getRect(
            find.byKey(const ValueKey('composer-workbench')),
          );
          expect(
            island.top,
            greaterThanOrEqualTo(statusBarHeight + FluxPageBar.standardHeight),
          );
          expect(island.bottom, lessThanOrEqualTo(460));
          final toolsScroll = tester
              .widget<CustomScrollView>(
                find.descendant(
                  of: find.byKey(const ValueKey('composer-tools-panel')),
                  matching: find.byType(CustomScrollView),
                ),
              )
              .controller!;
          expect(toolsScroll.position.maxScrollExtent, greaterThan(0));
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      },
    );
  }
}
