import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/utils/dialog_utils.dart';

import '../../helpers/flux_button_finder.dart';

enum _Exit { confirm, cancel, barrier, back }

void main() {
  testWidgets('普通确认使用本地化按钮，明确确认时返回 true', (tester) async {
    await tester.pumpWidget(
      const AppWindow(home: FluxScaffold(body: SizedBox())),
    );
    final context = tester.element(find.byType(FluxScaffold));
    final labels = ControlLocalizations.of(context);
    final result = showAppConfirmation(context: context, title: '保存修改？');
    await tester.pumpAndSettle();

    expect(find.text('保存修改？'), findsOneWidget);
    expect(
      findFluxButton(FluxButtonVariant.plain, labels.cancelButtonLabel),
      findsOneWidget,
    );
    await tester.tap(
      findFluxButton(FluxButtonVariant.filled, labels.okButtonLabel),
    );
    await tester.pumpAndSettle();
    expect(find.byType(FluxAlertDialog), findsNothing);
    expect(await result, isTrue);
  });

  for (final exit in _Exit.values) {
    testWidgets('危险操作仅明确确认才执行，关闭时保留嵌套详情页 $exit', (tester) async {
      final inner = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        AppWindow(
          home: Navigator(
            key: inner,
            onGenerateRoute: (_) =>
                InteractionPageRoute<void>(builder: (_) => const Text('列表')),
          ),
        ),
      );
      inner.currentState!.push(
        InteractionPageRoute<void>(
          builder: (_) => const FluxScaffold(body: Text('详情')),
        ),
      );
      await tester.pumpAndSettle();
      final context = tester.element(find.text('详情'));
      final root = Navigator.of(context, rootNavigator: true);
      final result = showAppConfirmation(
        context: context,
        title: '删除草稿？',
        message: '草稿无法恢复',
        cancelText: '保留',
        confirmText: '删除',
        destructive: true,
      );
      await tester.pumpAndSettle();
      expect(root.canPop(), isTrue);
      expect(find.text('草稿无法恢复'), findsOneWidget);
      final cancel = findFluxButton(FluxButtonVariant.plain, '保留');
      final confirm = findFluxButton(FluxButtonVariant.plain, '删除');
      expect(cancel, findsOneWidget);
      expect(confirm, findsOneWidget);
      final label = tester.element(find.text('删除'));
      expect(
        DefaultTextStyle.of(label).style.color,
        FluxTheme.of(label).colors.danger,
      );

      // 打开后未选择任何按钮，回车不能直接触发删除。
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(FluxAlertDialog), findsOneWidget);
      switch (exit) {
        case _Exit.confirm:
          await tester.tap(confirm);
        case _Exit.cancel:
          await tester.tap(cancel);
        case _Exit.barrier:
          await tester.tapAt(const Offset(8, 8));
        case _Exit.back:
          await tester.binding.handlePopRoute();
      }
      await tester.pumpAndSettle();

      expect(find.byType(FluxAlertDialog), findsNothing);
      expect(root.canPop(), isFalse);
      expect(inner.currentState!.canPop(), isTrue);
      expect(find.text('详情'), findsOneWidget);
      expect(await result, exit == _Exit.confirm);
    });
  }

  testWidgets('危险操作即使传入低风险锚点也使用居中确认，可明确取消', (tester) async {
    late Future<bool> result;
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: Align(
            alignment: Alignment.bottomRight,
            child: FluxConfirmationAnchor(
              builder: (anchorContext) => FluxButton(
                onPressed: () {
                  result = showAppConfirmation(
                    context: anchorContext,
                    lowRiskAnchor: anchorContext,
                    title: '删除草稿？',
                    cancelText: '保留',
                    confirmText: '删除',
                    destructive: true,
                  );
                },
                child: const Text('删除草稿'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('删除草稿'));
    await tester.pumpAndSettle();
    expect(find.byWidgetPredicate((w) => w is FluxMenuItem), findsNothing);
    expect(find.byType(FluxAlertDialog), findsOneWidget);
    final label = tester.element(find.text('删除'));
    expect(
      DefaultTextStyle.of(label).style.color,
      FluxTheme.of(label).colors.danger,
    );
    await tester.tap(findFluxButton(FluxButtonVariant.plain, '保留'));
    await tester.pumpAndSettle();
    expect(find.byType(FluxAlertDialog), findsNothing);
    expect(find.text('删除草稿'), findsOneWidget);
    expect(await result, isFalse);
  });

  for (final exit in _Exit.values) {
    testWidgets('低风险确认菜单从底部按钮原位展开，点空白不穿透，仅明确选择才确认 $exit', (tester) async {
      var backgroundTaps = 0;
      late Future<bool> result;
      await tester.pumpWidget(
        AppWindow(
          home: Builder(
            builder: (pageContext) => FluxScaffold(
              body: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => backgroundTaps++,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Align(
                    alignment: Alignment.bottomRight,
                    child: FluxConfirmationAnchor(
                      builder: (anchorContext) => FluxButton(
                        onPressed: () {
                          result = showAppConfirmation(
                            context: pageContext,
                            lowRiskAnchor: anchorContext,
                            confirmIcon: const SizedBox.square(
                              key: ValueKey('cache-icon'),
                              dimension: 20,
                            ),
                            title: '清理图片缓存？',
                            message: '再次查看时会重新下载',
                            confirmText: '确认清理',
                          );
                        },
                        child: const Text('清理缓存'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final source = find.byType(FluxButton);
      final origin = tester.getRect(source);
      final labels = ControlLocalizations.of(tester.element(source));
      await tester.tap(source);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // 连点或操作快捷键在动画期间命中确认项也不能提前提交。
      final item = find.byWidgetPredicate(
        (widget) => widget is FluxMenuItem<bool> && widget.value == true,
      );
      tester.widget<FluxMenuItem<bool>>(item).activate(tester.element(item));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(find.byType(FluxAlertDialog), findsNothing);
      expect(find.text(labels.cancelButtonLabel), findsNothing);
      expect(find.byType(FluxDialogAction), findsNothing);
      final panel = find.ancestor(
        of: item,
        matching: find.byType(SingleChildScrollView),
      );
      final bounds = tester.getRect(panel);
      expect(bounds.contains(origin.center), isTrue);
      expect(tester.getRect(source), origin);
      expect(find.textContaining('再次查看时会重新下载'), findsOneWidget);
      final action = find.text('确认清理');
      final icon = find.byKey(const ValueKey('cache-icon'));
      expect(tester.getTopLeft(action).dx - tester.getTopRight(icon).dx, 12);
      expect(
        tester.getTopLeft(icon).dx - bounds.left,
        FluxMenuStyle.contentInset,
      );
      final paragraph = tester.renderObject<RenderParagraph>(action);
      expect(
        paragraph.text.style?.color,
        FluxTheme.of(tester.element(action)).colors.foreground,
      );

      const blank = Offset(12, 12);
      if (exit == _Exit.confirm) {
        await tester.tap(action);
      } else if (exit == _Exit.cancel) {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      } else if (exit == _Exit.barrier) {
        await tester.tapAt(blank);
      } else {
        await tester.binding.handlePopRoute();
      }
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      expect(find.text('清理缓存'), findsOneWidget);
      expect(backgroundTaps, 0);
      expect(await result, exit == _Exit.confirm);
      if (exit == _Exit.barrier) {
        await tester.tapAt(blank);
        expect(backgroundTaps, 1);
      }
    });
  }

  for (final width in [FluxMenuStyle.minWidth, double.infinity]) {
    testWidgets('宽按钮即使传入低风险锚点也使用居中确认，只有确认才提交 $width', (tester) async {
      final results = <bool>[];
      const key = ValueKey('clear-selected');
      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: Align(
                alignment: Alignment.bottomCenter,
                child: SizedBox(
                  width: width,
                  height: 44,
                  child: FluxConfirmationAnchor(
                    builder: (anchor) => FluxButton(
                      key: key,
                      onPressed: () async {
                        results.add(
                          await showAppConfirmation(
                            context: anchor,
                            lowRiskAnchor: anchor,
                            title: '清理所选缓存',
                            message: '再次查看时会重新下载',
                            cancelText: '保留',
                            confirmText: '清理',
                          ),
                        );
                      },
                      child: const Text('清理所选'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final source = find.byKey(key);
      final origin = tester.getRect(source);
      final dialog = find.byType(FluxAlertDialog);
      for (final exit in _Exit.values) {
        await tester.tap(source);
        await tester.pumpAndSettle();
        expect(dialog, findsOneWidget);
        expect(find.byWidgetPredicate((w) => w is FluxMenuItem), findsNothing);
        expect(find.text('再次查看时会重新下载'), findsOneWidget);
        final confirm = findFluxButton(FluxButtonVariant.filled, '清理');
        expect(tester.getRect(confirm).overlaps(origin), isFalse);
        switch (exit) {
          case _Exit.confirm:
            await tester.tap(confirm);
          case _Exit.cancel:
            await tester.tap(find.text('保留'));
          case _Exit.barrier:
            // 再次点击原按钮的位置只能取消，不能触发确认或重新打开。
            await tester.tapAt(origin.center);
          case _Exit.back:
            await tester.binding.handlePopRoute();
        }
        await tester.pumpAndSettle();
        expect(dialog, findsNothing);
        expect(tester.getRect(source), origin);
        expect(results.length, exit.index + 1);
        expect(results.last, exit == _Exit.confirm);
      }
    });
  }

  testWidgets('窄屏大字下从顶部按钮展开且遵守安全边距，减弱动效时直接可用', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(260, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    late Future<bool> result;
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: FluxConfirmationAnchor(
              builder: (anchorContext) => FluxButton(
                onPressed: () {
                  result = showAppConfirmation(
                    context: anchorContext,
                    lowRiskAnchor: anchorContext,
                    title: '清理本地图片缓存？再次查看时会重新下载。',
                    confirmText: '清理本地图片缓存',
                  );
                },
                child: const Text('清理'),
              ),
            ),
          ),
        ),
      ),
    );
    final button = find.byType(FluxButton);
    final origin = tester.getRect(button);
    await tester.tap(button);
    await tester.pump();
    final action = find.text('清理本地图片缓存');
    final panel = find.ancestor(
      of: action,
      matching: find.byType(SingleChildScrollView),
    );
    final bounds = tester.getRect(panel);
    expect(tester.getRect(button), origin);
    expect(bounds.contains(origin.center), isTrue);
    expect(bounds.top, greaterThanOrEqualTo(FluxMenuStyle.safeMargin));
    expect(bounds.bottom, lessThanOrEqualTo(640 - FluxMenuStyle.safeMargin));
    expect(bounds.left, greaterThanOrEqualTo(FluxMenuStyle.safeMargin));
    expect(bounds.right, lessThanOrEqualTo(260 - FluxMenuStyle.safeMargin));
    expect(
      ModalRoute.of(tester.element(action))!.animation!.isCompleted,
      isTrue,
    );
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(await result, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('入口按钮已卸载时回退到居中确认，仍可取消', (tester) async {
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: visible,
            builder: (_, show, _) => show
                ? FluxButton(onPressed: () {}, child: const Text('清理缓存'))
                : const SizedBox.shrink(),
          ),
        ),
      ),
    );
    final anchor = tester.element(find.byType(FluxButton));
    visible.value = false;
    await tester.pump();
    expect(anchor.mounted, isFalse);
    final context = tester.element(find.byType(FluxScaffold));
    final result = showAppConfirmation(
      context: context,
      lowRiskAnchor: anchor,
      title: '清理图片缓存？',
      cancelText: '保留',
      confirmText: '清理',
    );
    await tester.pumpAndSettle();
    expect(find.byWidgetPredicate((w) => w is FluxMenuItem), findsNothing);
    expect(find.byType(FluxAlertDialog), findsOneWidget);
    await tester.tap(find.text('保留'));
    await tester.pumpAndSettle();
    expect(await result, isFalse);
  });
}
