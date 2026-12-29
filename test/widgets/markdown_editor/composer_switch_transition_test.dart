import 'dart:async';
import 'dart:convert';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_switch_fade.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_view_mode_switcher.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_workbench.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_import_pipeline.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';
import 'package:fluxdo_render/semantic_editor.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestUser extends CurrentUserNotifier {
  @override
  Future<User?> build() async =>
      User(id: 1, username: 'tester', trustLevel: 1);
}

class _DelayedSemanticCodec extends SemanticComposerCodec {
  _DelayedSemanticCodec(this.completer);

  final Completer<ComposerImportResult<SemanticNode>> completer;

  @override
  Future<ComposerImportResult<SemanticNode>> import(
    String raw, {
    Duration timeout = const Duration(seconds: 10),
    bool guarded = true,
  }) => completer.future;

  @override
  String export(SemanticNode doc) => doc.textContent;
}

class _StatefulProbe extends StatefulWidget {
  const _StatefulProbe({
    super.key,
    required this.label,
    required this.onInit,
    required this.onDispose,
  });

  final String label;
  final VoidCallback onInit;
  final VoidCallback onDispose;

  @override
  State<_StatefulProbe> createState() => _StatefulProbeState();
}

class _StatefulProbeState extends State<_StatefulProbe> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: FluxSwatches.blueGrey.shade900,
    child: Center(child: Text(widget.label)),
  );
}

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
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

  testWidgets('快照定格交叉溶解：同帧仅存新编辑器、快照释放零 reparent 且无纹理泄漏', (tester) async {
    final controller = ComposerSwitchTransitionController();
    var mode = 'source';
    var richInitCount = 0;
    var richDisposeCount = 0;
    var sourceDisposeCount = 0;

    late StateSetter rebuild;
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: SizedBox.expand(
            child: StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return ComposerSwitchFade(
                  controller: controller,
                  child: mode == 'source'
                      ? _StatefulProbe(
                          key: const ValueKey('source'),
                          label: '源码正文',
                          onInit: () {},
                          onDispose: () => sourceDisposeCount++,
                        )
                      : _StatefulProbe(
                          key: const ValueKey('rich'),
                          label: '富文本正文',
                          onInit: () => richInitCount++,
                          onDispose: () => richDisposeCount++,
                        ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 切换前同步抓取旧画面快照，并同帧替换子组件
    controller.captureBeforeSwitch();
    rebuild(() => mode = 'rich');
    await tester.pump();

    expect(sourceDisposeCount, 1, reason: '旧编辑器必须同帧销毁，杜绝双模并存竞态');
    expect(richInitCount, 1);
    expect(find.text('富文本正文'), findsOneWidget);
    expect(find.byType(RawImage), findsOneWidget, reason: '切换瞬间顶层应覆有旧画面静态快照');

    // 前半拍（35ms）：旧快照与新画面双向柔焦均处于激活态，不触发新编辑器重建
    await tester.pump(const Duration(milliseconds: 35));
    expect(find.byType(RawImage), findsOneWidget);
    final midActiveFilters = tester
        .widgetList<ImageFiltered>(find.byType(ImageFiltered))
        .where((w) => w.enabled)
        .toList();
    expect(midActiveFilters.length, 2, reason: '前半拍旧快照散焦与新画面对焦应同时启用模糊滤镜');
    expect(richInitCount, 1);
    expect(richDisposeCount, 0);

    // 后半拍（+100ms = 135ms）：旧快照已利落离场跳过绘制，仅剩新画面继续弹簧对焦
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(RawImage), findsNothing);
    expect(
      tester
          .widgetList<ImageFiltered>(find.byType(ImageFiltered))
          .where((w) => w.enabled)
          .length,
      1,
      reason: '后半拍应只剩新画面收拢对焦，旧快照提前离场省去冗余模糊开销',
    );

    // 等待临界阻尼弹簧收尾，快照自动移除释放、模糊滤镜关闭（零离屏开销），底层编辑器零 reparent
    await tester.pumpAndSettle();
    expect(find.byType(RawImage), findsNothing);
    expect(
      tester
          .widgetList<ImageFiltered>(find.byType(ImageFiltered))
          .where((w) => w.enabled),
      isEmpty,
      reason: '静止态应关闭全部模糊滤镜避免离屏开销',
    );
    expect(richInitCount, 1);
    expect(richDisposeCount, 0);

    controller.dispose();
  });

  testWidgets('waitForReady 模式：等待富文本异步就绪前保持快照覆盖，超慢阈值显示细进度条，markReady 后揭幕', (
    tester,
  ) async {
    final controller = ComposerSwitchTransitionController();
    var mode = 'source';
    late StateSetter rebuild;

    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: SizedBox.expand(
            child: StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return ComposerSwitchFade(
                  controller: controller,
                  duration: const Duration(milliseconds: 180),
                  slowIndicatorDelay: const Duration(milliseconds: 200),
                  maxWaitDuration: const Duration(milliseconds: 2000),
                  child: mode == 'source'
                      ? const ColoredBox(
                          key: ValueKey('source'),
                          color: FluxSwatches.black,
                          child: Center(child: Text('旧源码')),
                        )
                      : const ColoredBox(
                          key: ValueKey('rich'),
                          color: FluxSwatches.indigo,
                          child: Center(child: Text('新富文本')),
                        ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final token = controller.captureBeforeSwitch(waitForReady: true);
    rebuild(() => mode = 'rich');
    await tester.pump();

    // 常规快速导入期（100ms < 200ms）：保持旧快照完全不透明，不显示进度条
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(RawImage), findsOneWidget);
    expect(find.byType(FluxLinearProgress), findsNothing);

    // 超过慢导入阈值后顶边出现极轻进度条
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byType(FluxLinearProgress), findsOneWidget);
    expect(find.byType(RawImage), findsOneWidget);

    // 过期 token 不应揭开当前快照
    controller.markReady(token - 1);
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(RawImage), findsOneWidget);

    // 正确 token 通知就绪后：进度条撤去并开始平滑失焦对焦，结束后彻底移除快照
    controller.markReady(token);
    await tester.pump();
    expect(find.byType(FluxLinearProgress), findsNothing);
    await tester.pumpAndSettle();
    expect(find.byType(RawImage), findsNothing);

    controller.dispose();
  });

  testWidgets('waitForReady 期间销毁组件应自动取消全部计时器无泄漏', (tester) async {
    final controller = ComposerSwitchTransitionController();
    var mode = 'source';
    late StateSetter rebuild;

    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: SizedBox.expand(
            child: StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return ComposerSwitchFade(
                  controller: controller,
                  child: mode == 'source'
                      ? const SizedBox.expand(key: ValueKey('source'))
                      : const SizedBox.expand(key: ValueKey('rich')),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    controller.captureBeforeSwitch(waitForReady: true);
    rebuild(() => mode = 'rich');
    await tester.pump();

    // 直接卸载整棵树，验证无 pending timer 异常
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    controller.dispose();
  });

  testWidgets('disableAnimations 开启时瞬切且立刻释放快照', (tester) async {
    final controller = ComposerSwitchTransitionController();
    var mode = 'source';
    late StateSetter rebuild;

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: AppWindow(
          home: FluxScaffold(
            body: SizedBox.expand(
              child: StatefulBuilder(
                builder: (context, setState) {
                  rebuild = setState;
                  return ComposerSwitchFade(
                    controller: controller,
                    child: mode == 'source'
                        ? const ColoredBox(
                            key: ValueKey('source'),
                            color: FluxSwatches.black,
                          )
                        : const ColoredBox(
                            key: ValueKey('rich'),
                            color: FluxSwatches.white,
                          ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    controller.captureBeforeSwitch();
    rebuild(() => mode = 'rich');
    await tester.pump();
    await tester.pump();

    expect(find.byType(RawImage), findsNothing);
    controller.dispose();
  });

  testWidgets('ComposerPreviewPane 交叉淡入淡出且不销毁底层编辑器 State', (tester) async {
    var previewing = false;
    var editorInitCount = 0;
    var editorDisposeCount = 0;
    late StateSetter rebuild;

    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return ComposerPreviewPane(
                previewing: previewing,
                duration: const Duration(milliseconds: 160),
                editor: _StatefulProbe(
                  key: const ValueKey('editor'),
                  label: '编辑中',
                  onInit: () => editorInitCount++,
                  onDispose: () => editorDisposeCount++,
                ),
                preview: const Center(child: Text('预览画面')),
              );
            },
          ),
        ),
      ),
    );

    expect(editorInitCount, 1);
    expect(find.text('预览画面'), findsNothing);

    // 切入预览：过渡期间预览出现、模糊激活、编辑器零销毁
    rebuild(() => previewing = true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('预览画面'), findsOneWidget);
    expect(
      tester
          .widgetList<ImageFiltered>(find.byType(ImageFiltered))
          .where((w) => w.enabled),
      isNotEmpty,
    );
    expect(editorInitCount, 1);
    expect(editorDisposeCount, 0);

    // 过渡结束：编辑器进 Offstage 但 State 保留，且全部模糊滤镜关闭
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<ImageFiltered>(find.byType(ImageFiltered))
          .where((w) => w.enabled),
      isEmpty,
    );
    expect(editorInitCount, 1);
    expect(editorDisposeCount, 0);

    // 退出预览：过渡完卸载预览子树，底层编辑器依旧同一实例
    rebuild(() => previewing = false);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('预览画面'), findsNothing);
    expect(editorInitCount, 1);
    expect(editorDisposeCount, 0);
  });

  testWidgets('ComposerModeButton 切换图标平滑过渡不抛异常', (tester) async {
    var rich = false;
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          home: FluxScaffold(
            body: StatefulBuilder(
              builder: (context, setState) => ComposerModeButton(
                rich: rich,
                onPressed: () => setState(() => rich = !rich),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(ComposerModeButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(milliseconds: 120));
    expect(rich, isTrue);
  });

  testWidgets('源码 → 富文本真实切换：异步导入完成后恢复滚动进度、精准回焦并揭开快照', (tester) async {
    // 源码 → 富文本真实切换：异步导入完成后恢复滚动进度、精准回焦并揭开快照
    // （使用双独立 FocusNode + 携带 header/bodyOverlay + 移动端键盘高度锁定验证局部模糊与防键盘下坠）
    final longText = List.generate(
      45,
      (i) => '第 ${i + 1} 段用于验证模式切换时滚动位置与异步导入就绪揭幕的测试正文。',
    ).join('\n\n');
    final textController = TextEditingController(text: longText);
    final sourceFocus = FocusNode(debugLabel: 'TestSourceFocus');
    final richFocus = FocusNode(debugLabel: 'TestRichFocus');
    final switchController = ComposerSwitchTransitionController();
    final sourceKey = GlobalKey<MarkdownEditorState>();
    final richKey = GlobalKey<RichComposerEditorState>();
    final importCompleter = Completer<ComposerImportResult<SemanticNode>>();
    final codec = _DelayedSemanticCodec(importCompleter);

    var richMode = false;
    double? capturedScrollFraction;
    int? pendingToken;
    var pendingFocus = false;
    var readyCallbacks = 0;
    late StateSetter rebuild;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          currentUserProvider.overrideWith(_TestUser.new),
        ],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            home: FluxScaffold(
              body: SizedBox(
                width: 900,
                height: 480,
                child: StatefulBuilder(
                  builder: (context, setState) {
                    rebuild = setState;
                    return ComposerSwitchFade(
                      controller: switchController,
                      duration: const Duration(milliseconds: 280),
                      child: richMode
                          ? RichComposerEditor(
                              key: richKey,
                              controller: textController,
                              focusNode: richFocus,
                              autofocus: false,
                              header: const SizedBox(
                                height: 56,
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text('固定标题栏'),
                                ),
                              ),
                              bodyOverlay: const Text('固定字数浮标'),
                              semanticCodec: codec,
                              initialScrollFraction: capturedScrollFraction,
                              onReady: () {
                                readyCallbacks++;
                                switchController.markReady(pendingToken);
                                if (pendingFocus) {
                                  pendingFocus = false;
                                  richFocus.requestFocus();
                                }
                              },
                            )
                          : MarkdownEditor(
                              key: sourceKey,
                              controller: textController,
                              focusNode: sourceFocus,
                              expands: true,
                              header: const SizedBox(
                                height: 56,
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text('固定标题栏'),
                                ),
                              ),
                              bodyOverlay: const Text('固定字数浮标'),
                              initialScrollFraction: capturedScrollFraction,
                            ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    // 聚焦源码并向下滚动到中后段
    sourceFocus.requestFocus();
    await tester.pump();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
    await tester.pump();
    final sourceFraction = sourceKey.currentState?.scrollFraction ?? 0.0;
    expect(sourceFraction, greaterThan(0.15));

    // 触发源码 → 富文本切换（不调 unfocus；异步导入尚未完成）
    capturedScrollFraction = sourceFraction;
    pendingFocus = sourceFocus.hasFocus;
    pendingToken = switchController.captureBeforeSwitch(waitForReady: true);
    rebuild(() => richMode = true);
    await tester.pump();

    // 导入等待期：保活外框保留标题与字数浮标（不闪出居中转圈），顶层正文静态快照覆盖
    expect(readyCallbacks, 0);
    expect(find.text('固定字数浮标'), findsOneWidget);
    expect(find.byType(RawImage), findsOneWidget);

    // 完成异步导入，产出 45 段富文本文档
    importCompleter.complete(
      ComposerImportResult.success(
        SemanticNode(
          'doc',
          content: List.generate(
            45,
            (i) => SemanticNode(
              'paragraph',
              content: [
                SemanticNode(
                  'text',
                  text: '第 ${i + 1} 段用于验证模式切换时滚动位置与异步导入就绪揭幕的测试正文。',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    // 首帧就绪：已回调 onReady、恢复滚动位置并把焦点精准还给富文本独立 FocusNode
    expect(readyCallbacks, 1);
    expect(richFocus.hasFocus, isTrue);
    expect(
      richKey.currentState?.scrollFraction ?? 0.0,
      greaterThan(0.15),
      reason: '切入富文本后应延续先前源码滚动进度',
    );

    // 过渡中段（50ms）：外层固定字数浮标所在祖先链上绝不应有启用中的模糊滤镜，
    // 只有局部正文区启用柔和模糊。
    await tester.pump(const Duration(milliseconds: 50));
    final overlayAncestors = find.ancestor(
      of: find.text('固定字数浮标'),
      matching: find.byWidgetPredicate((w) => w is ImageFiltered && w.enabled),
    );
    expect(overlayAncestors, findsNothing, reason: '字数浮标等固定 Chrome 不得被模糊');

    // 等待临界阻尼弹簧失焦对焦收尾，快照彻底清理释放、全部模糊关闭
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 25));
    }
    expect(find.byType(RawImage), findsNothing);
    expect(
      tester
          .widgetList<ImageFiltered>(find.byType(ImageFiltered))
          .where((w) => w.enabled),
      isEmpty,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    switchController.dispose();
    textController.dispose();
    sourceFocus.dispose();
    richFocus.dispose();
  });

  testWidgets('局部正文槽位：切换瞬间仅正文区与工具行启用模糊，顶部标题栏与外框始终 100% 锐利', (tester) async {
    final controller = ComposerSwitchTransitionController();
    final headerKey = GlobalKey();
    var mode = 'source';
    late StateSetter rebuild;

    Widget buildEditor(String label) => Column(
      children: [
        Expanded(
          child: ComposerBodyTransitionViewport(
            headerKey: headerKey,
            child: ListView(
              children: [
                SizedBox(
                  key: headerKey,
                  height: 48,
                  child: const Text('固定标题区域'),
                ),
                ComposerBodyTransitionContent(
                  child: SizedBox(height: 160, child: Text(label)),
                ),
              ],
            ),
          ),
        ),
        DecoratedBox(
          decoration: const BoxDecoration(color: FluxSwatches.white),
          child: Row(
            children: [
              const Text('固定工具岛外壳'),
              Expanded(
                child: ComposerToolbarToolsTransition(
                  child: Text('$label工具按钮'),
                ),
              ),
            ],
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: SizedBox(
            width: 390,
            height: 420,
            child: StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return ComposerSwitchFade(
                  controller: controller,
                  child: KeyedSubtree(
                    key: ValueKey(mode),
                    child: buildEditor(mode == 'source' ? '源码正文' : '富文本正文'),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    controller.captureBeforeSwitch();
    rebuild(() => mode = 'rich');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 45));

    // 标题栏与固定工具岛外壳的祖先链上无任何启用的模糊滤镜
    expect(
      find.ancestor(
        of: find.text('固定标题区域'),
        matching: find.byWidgetPredicate(
          (w) => w is ImageFiltered && w.enabled,
        ),
      ),
      findsNothing,
      reason: '标题栏必须在过渡全程保持锐利',
    );
    expect(
      find.ancestor(
        of: find.text('固定工具岛外壳'),
        matching: find.byWidgetPredicate(
          (w) => w is ImageFiltered && w.enabled,
        ),
      ),
      findsNothing,
      reason: '工具岛外壳必须在过渡全程保持锐利',
    );

    // 局部正文区与第二行工具按钮区启用了柔焦过渡
    expect(
      find.ancestor(
        of: find.text('富文本正文'),
        matching: find.byWidgetPredicate(
          (w) => w is ImageFiltered && w.enabled,
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.ancestor(
        of: find.text('富文本正文工具按钮'),
        matching: find.byWidgetPredicate(
          (w) => w is ImageFiltered && w.enabled,
        ),
      ),
      findsOneWidget,
    );

    // 动画结束后全部模糊关闭、快照释放
    await tester.pumpAndSettle();
    expect(find.byType(RawImage), findsNothing);
    expect(
      tester
          .widgetList<ImageFiltered>(find.byType(ImageFiltered))
          .where((w) => w.enabled),
      isEmpty,
    );
    controller.dispose();
  });

  testWidgets('keepKeyboardAlive 接棒保活阻断旧连接 close() 发出 clearClient/hide，且视口高度变化时快照 1:1 锚定不拉伸', (
    tester,
  ) async {
    final controller = ComposerSwitchTransitionController();
    final headerKey = GlobalKey();
    var mode = 'rich';
    var boxHeight = 420.0;
    late StateSetter rebuild;

    final recordedMethods = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.textInput,
      (call) async {
        recordedMethods.add(call.method);
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.textInput,
        null,
      );
    });

    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return SizedBox(
                width: 390,
                height: boxHeight,
                child: ComposerSwitchFade(
                  controller: controller,
                  child: KeyedSubtree(
                    key: ValueKey(mode),
                    child: ComposerBodyTransitionViewport(
                      headerKey: headerKey,
                      child: ListView(
                        children: [
                          SizedBox(
                            key: headerKey,
                            height: 48,
                            child: const Text('锚定标题'),
                          ),
                          ComposerBodyTransitionContent(
                            child: SizedBox(height: 200, child: Text(mode)),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();

    // 模拟旧编辑器已持有活跃输入连接
    final oldClient = _FakeImeClient();
    final oldConn = TextInput.attach(oldClient, const TextInputConfiguration());
    expect(oldConn.attached, isTrue);
    recordedMethods.clear();

    // 切换前启用 keepKeyboardAlive 接棒保活，随后模拟旧编辑器 dispose 调 oldConn.close()
    controller.captureBeforeSwitch(keepKeyboardAlive: true);
    expect(oldConn.attached, isFalse, reason: '保活客户端应立即顶替旧连接');
    oldConn.close();
    expect(
      recordedMethods,
      isNot(contains('TextInput.clearClient')),
      reason: '旧编辑器关闭连接时不得下发 clearClient 导致软键盘收起',
    );
    expect(recordedMethods, isNot(contains('TextInput.hide')));

    // 同时模拟切换瞬间视口高度突增（从 420 变为 700），校验快照 1:1 保持原逻辑尺寸 390×420 不拉伸
    rebuild(() {
      mode = 'source';
      boxHeight = 700.0;
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 25));

    final overflow = tester.widget<OverflowBox>(find.byType(OverflowBox));
    expect(overflow.minWidth, 390.0);
    expect(overflow.maxWidth, 390.0);
    expect(overflow.minHeight, 420.0);
    expect(overflow.maxHeight, 420.0);

    // 模拟新编辑器接管输入连接，并等动画收尾释放全部计时器与资源
    final newClient = _FakeImeClient();
    final newConn = TextInput.attach(newClient, const TextInputConfiguration());
    await tester.pumpAndSettle();
    newConn.close();
    controller.dispose();
  });

  testWidgets('标题输入框独立双 FocusNode 切模式：新标题真实接管 IME 连接，动画结束与保活超时后绝不下发 clearClient/hide', (
    tester,
  ) async {
    final controller = ComposerSwitchTransitionController();
    final titleController = TextEditingController();
    final richTitleFocus = FocusNode(debugLabel: 'TestRichTitleFocus');
    final sourceTitleFocus = FocusNode(debugLabel: 'TestSourceTitleFocus');
    var richMode = true;
    var pendingTitleFocus = false;
    late StateSetter rebuild;

    final recordedMethods = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.textInput,
      (call) async {
        recordedMethods.add(call.method);
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.textInput,
        null,
      );
    });

    Widget buildTitle(FocusNode focusNode) => FluxTextFormField(
      controller: titleController,
      focusNode: focusNode,
      autofocus: pendingTitleFocus,
    );

    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: SizedBox(
            width: 390,
            height: 420,
            child: StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return ComposerSwitchFade(
                  controller: controller,
                  child: richMode
                      ? KeyedSubtree(
                          key: const ValueKey('rich-editor'),
                          child: Column(
                            children: [
                              buildTitle(richTitleFocus),
                              const Expanded(child: Text('富文本正文')),
                            ],
                          ),
                        )
                      : KeyedSubtree(
                          key: const ValueKey('source-editor'),
                          child: Column(
                            children: [
                              buildTitle(sourceTitleFocus),
                              const Expanded(child: Text('源码正文')),
                            ],
                          ),
                        ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 模拟刚进入创建话题页时默认聚焦空标题框
    richTitleFocus.requestFocus();
    await tester.pump();
    await tester.pump();
    expect(richTitleFocus.hasFocus, isTrue);

    // 1. 富文本（标题聚焦）→ 源码：保活接棒 + 切换到独立 _sourceTitleFocusNode
    recordedMethods.clear();
    pendingTitleFocus = richTitleFocus.hasFocus;
    controller.captureBeforeSwitch(keepKeyboardAlive: true);
    rebuild(() => richMode = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      pendingTitleFocus = false;
      if (!sourceTitleFocus.hasFocus) {
        sourceTitleFocus.requestFocus();
      }
    });
    await tester.pump();
    await tester.pump();

    // 跑完 260ms 动画 + 额外超过 450ms 保活窗口，确保 _releaseImeKeepAlive 不会收起键盘
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));

    expect(sourceTitleFocus.hasFocus, isTrue);
    expect(richTitleFocus.hasFocus, isFalse);
    expect(
      recordedMethods.where((m) => m == 'TextInput.setClient').length,
      greaterThanOrEqualTo(2),
      reason: '应先由保活客户端接棒，再由新标题 EditableText 主动 setClient 顶替接管',
    );
    expect(recordedMethods, contains('TextInput.show'));
    expect(
      recordedMethods,
      isNot(contains('TextInput.clearClient')),
      reason: '标题切到源码后动画结束及超时窗口内绝不可下发 clearClient 收起软键盘',
    );
    expect(recordedMethods, isNot(contains('TextInput.hide')));

    // 2. 源码（标题聚焦）→ 富文本（模拟耗时 550ms 的慢导入，超过 450ms 短超时）
    recordedMethods.clear();
    pendingTitleFocus = sourceTitleFocus.hasFocus;
    final token = controller.captureBeforeSwitch(
      waitForReady: true,
      keepKeyboardAlive: true,
    );
    rebuild(() => richMode = true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 550));
    expect(
      recordedMethods,
      isNot(contains('TextInput.clearClient')),
      reason: 'waitForReady 异步导入期间保活超时不得提前释放关闭键盘',
    );
    controller.markReady(token);
    if (!richTitleFocus.hasFocus) {
      richTitleFocus.requestFocus();
    }
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));

    expect(richTitleFocus.hasFocus, isTrue);
    expect(recordedMethods, isNot(contains('TextInput.clearClient')));
    expect(recordedMethods, isNot(contains('TextInput.hide')));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    controller.dispose();
    titleController.dispose();
    richTitleFocus.dispose();
    sourceTitleFocus.dispose();
  });
}

class _FakeImeClient with TextInputClient {
  @override
  TextEditingValue? get currentTextEditingValue => null;
  @override
  AutofillScope? get currentAutofillScope => null;
  @override
  void updateEditingValue(TextEditingValue value) {}
  @override
  void performAction(TextInputAction action) {}
  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}
  @override
  void showAutocorrectionPromptRect(int start, int end) {}
  @override
  void connectionClosed() {}
  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}
  @override
  void insertTextPlaceholder(Size size) {}
  @override
  void removeTextPlaceholder() {}
  @override
  void showToolbar() {}
}
