import 'dart:ui' show SemanticsAction;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/toast_service.dart';
import 'package:fluxdo/widgets/bookmark/bookmark_undo_delete.dart';
import 'package:fluxdo/l10n/s.dart';

// 计时用例留出足够余量。中间帧和交互用例单独按过渡时间推进。
const _enter = Duration(milliseconds: 700);
const _exit = Duration(milliseconds: 400);
const _arrive = Duration(milliseconds: 240);
const _depart = Duration(milliseconds: 160);
const _replace = Duration(milliseconds: 180);

Finder _frame(String message) =>
    find.ancestor(of: find.text(message), matching: find.byType(FluxSurface));

Future<void> _expectDismissed(WidgetTester tester, String message) async {
  await tester.pump();
  await tester.pump(_depart);
  final frame = _frame(message);
  // animateBack 在时间严格超过时长后才结束。终点帧须已透明且不能拦截点击。
  if (frame.evaluate().isNotEmpty) {
    final fade = find.ancestor(of: frame, matching: find.byType(Opacity));
    expect(tester.widget<Opacity>(fade.first).opacity, 0);
    expect(frame.hitTestable(), findsNothing);
  }
  await tester.pump(const Duration(microseconds: 1));
  expect(find.text(message), findsNothing);
}

Future<void> _pumpHost(
  WidgetTester tester, {
  bool blur = true,
  bool highContrast = false,
  Brightness brightness = Brightness.light,
  bool reduceMotion = false,
  double textScale = 1,
}) {
  return tester.pumpWidget(
    TranslationProvider(
      child: AppWindow(
        navigatorKey: navigatorKey,
        theme: FluxThemeData.standard(brightness: brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            reduceMotion: reduceMotion,
            highContrast: highContrast,
          ),
          child: BlurSettingsScope(
            settings: BlurSettings(enabled: blur),
            child: child!,
          ),
        ),
        home: const FluxScaffold(body: SizedBox.expand()),
      ),
    ),
  );
}

void main() {
  testWidgets('连续删除书签可以一次撤销，其他消息和下载不会挤走撤销入口', (tester) async {
    await _pumpHost(tester);
    final commits = <int>[];
    Future<bool> remove(int id) => runUndoableDelete(
      message: S.current.bookmarks_deleted,
      commit: () async {
        commits.add(id);
        return true;
      },
    );
    final first = remove(1);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    final second = remove(2);
    final third = remove(3);
    final download = ToastService.showDownload('document.pdf');
    ToastService.showInfo('已复制');
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(commits, isEmpty);
    expect(find.text(S.current.bookmarks_deletedCount(3)), findsOneWidget);
    expect(find.text('已复制'), findsOneWidget);
    expect(download.isActive, isTrue);
    final undo = tester.getRect(_frame(S.current.bookmarks_deletedCount(3)));
    expect(undo.top, greaterThan(tester.getBottomLeft(_frame('document.pdf')).dy));
    expect(undo.bottom, lessThan(tester.getTopLeft(_frame('已复制')).dy));
    await tester.tap(find.text(S.current.common_undo));
    await tester.pump();
    expect(await Future.wait([first, second, third]), [false, false, false]);
    download.dismiss();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(commits, isEmpty);
  });

  testWidgets('连续删除从最后一次重新计时，到期只提交一次', (tester) async {
    await _pumpHost(tester);
    final commits = <int>[];
    Future<bool> remove(int id) => runUndoableDelete(
      message: S.current.bookmarks_deleted,
      commit: () async {
        commits.add(id);
        return true;
      },
    );
    final first = remove(1);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    final second = remove(2);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(commits, isEmpty);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(commits, [1, 2]);
    expect(await Future.wait([first, second]), [true, true]);
    expect(find.text(S.current.common_undo), findsNothing);
  });

  testWidgets('同组倒序恢复，其他操作仍可单独撤销', (tester) async {
    await _pumpHost(tester);
    final restored = <int>[];
    for (final id in [1, 2, 3]) {
      ToastService.showUndo(
        '移除 $id',
        group: id == 3 ? 'history' : 'later',
        duration: const Duration(seconds: 4),
        batchMessage: (n) => '移除 $n 条',
        actionLabel: id == 3 ? '恢复历史' : '恢复清单',
        onUndo: () => restored.add(id),
      );
    }
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复清单'));
    await tester.pumpAndSettle();
    expect(restored, [2, 1]);
    await tester.tap(find.text('恢复历史'));
    await tester.pumpAndSettle();
    expect(restored, [2, 1, 3]);
  });

  testWidgets('短提示扩展为可操作提示，首帧保留旧文案且只播报新内容', (tester) async {
    await _pumpHost(tester);
    ToastService.showSuccess('复制成功');
    await tester.pump();
    await tester.pump(_enter);
    final shell = tester.element(_frame('复制成功'));
    final filter = tester.element(find.byType(BackdropFilter));
    ToastService.show('已将这篇话题从稍后阅读移除', actionLabel: '撤销', onAction: () {});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(tester.element(_frame('撤销')), same(shell));
    expect(tester.element(find.byType(BackdropFilter)), same(filter));
    expect(find.text('复制成功'), findsOneWidget);
    expect(find.text('复制成功').hitTestable(), findsNothing);
    expect(
      find.ancestor(
        of: find.text('复制成功'),
        matching: find.byWidgetPredicate(
          (w) => w is ExcludeSemantics && w.excluding,
        ),
      ),
      findsWidgets,
    );
    // 约 64ms 时旧字接近淡出，此时新内容要接上，避免只剩空白外壳。
    await tester.pump(const Duration(milliseconds: 32));
    final fades = tester.widgetList<FadeTransition>(
      find.ancestor(of: find.text('撤销'), matching: find.byType(FadeTransition)),
    );
    expect(fades, isNotEmpty);
    expect(fades.every((fade) => fade.opacity.value > .3), isTrue);
    await tester.pump(_replace);
    expect(find.text('复制成功'), findsNothing);
    expect(find.text('撤销').hitTestable(), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
  });

  testWidgets('可操作提示根据实际两行能否放下文字决定是否换行', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pumpHost(tester);
    const long = '已将讨论从稍后阅读中移除，其他设备也会同步更新';
    ToastService.show(long, actionLabel: '撤销', onAction: () {});
    await tester.pump();
    await tester.pump(_enter);
    expect(
      tester.getTopLeft(find.text('撤销')).dy,
      greaterThan(tester.getBottomLeft(find.text(long)).dy),
    );
    final text = find.descendant(
      of: find.text(long),
      matching: find.byType(RichText),
    );
    expect(
      tester.renderObject<RenderParagraph>(text).didExceedMaxLines,
      isFalse,
    );
    ToastService.show('已移除', actionLabel: '撤销', onAction: () {});
    await tester.pumpAndSettle();
    expect(
      tester.getCenter(find.text('撤销')).dy,
      closeTo(tester.getCenter(find.text('已移除')).dy, 1),
    );
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
  });

  testWidgets('普通 Toast 展开后按时长自动收起', (tester) async {
    await _pumpHost(tester);

    ToastService.showSuccess('已复制到剪贴板');
    await tester.pump();
    await tester.pump(_enter);
    expect(find.text('已复制到剪贴板'), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    await tester.pump(_exit);
    expect(find.text('已复制到剪贴板'), findsNothing);
  });

  testWidgets('同文案重复触发时撤销最近一次操作', (tester) async {
    await _pumpHost(tester);
    final restored = <int>[];
    for (final page in [1, 2]) {
      ToastService.show(
        '已关闭页面',
        actionLabel: '撤销',
        onAction: () => restored.add(page),
      );
      await tester.pump();
      await tester.pump(_enter);
    }
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(restored, [2]);
  });

  testWidgets('新 Toast 直接替换旧 Toast', (tester) async {
    await _pumpHost(tester);

    ToastService.showInfo('第一条');
    await tester.pump();
    ToastService.showError('第二条');
    await tester.pump();
    await tester.pump(_enter);
    expect(find.text('第一条'), findsNothing);
    expect(find.text('第二条'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    await tester.pump(_exit);
    expect(find.text('第二条'), findsNothing);
  });

  testWidgets('下载完成在原位变成带操作的成功提示', (tester) async {
    await _pumpHost(tester);

    final handle = ToastService.showDownload('FluxDO.apk');
    await tester.pump();
    await tester.pump(_enter);
    handle.updateProgress(0.5);
    await tester.pump();
    expect(find.text('FluxDO.apk'), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);
    expect(
      tester
          .widget<FluxCircularProgress>(find.byType(FluxCircularProgress))
          .value,
      .5,
    );

    // 下载进行中：普通提示不再被丢弃，而是排在进度胶囊下方让位
    ToastService.showInfo('下载时也能看到');
    await tester.pump();
    await tester.pump(_enter);
    final progressTop = tester.getTopLeft(_frame('FluxDO.apk')).dy;
    final noticeTop = tester.getTopLeft(_frame('下载时也能看到')).dy;
    expect(noticeTop, greaterThan(progressTop + 40));

    // 让它按自己的时长消失，后面的断言只针对下载胶囊
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(_exit);
    expect(find.text('下载时也能看到'), findsNothing);

    final overlayChild = _frame('FluxDO.apk');
    final frameBefore = tester.element(overlayChild);
    final ring = find.byType(FluxCircularProgress);
    final initialCenter = tester.getCenter(ring);

    var viewed = false;
    handle.complete(
      '下载完成',
      duration: const Duration(seconds: 5),
      actionLabel: '查看',
      onAction: () => viewed = true,
    );
    await tester.pump();
    expect((tester.getCenter(ring) - initialCenter).distance, lessThan(1e-6));
    final badge = find.byType(FluxShapeView);
    expect(tester.widget<FluxShapeView>(badge).progress, 0);
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      (tester.getCenter(ring) - tester.getCenter(badge)).distance,
      lessThan(1e-6),
    );
    expect(tester.getCenter(ring).dy, closeTo(initialCenter.dy, 1e-6));
    expect(tester.widget<FluxShapeView>(badge).shape, FluxShape.softBurst);
    // 花形在转动，勾只缩放并始终保持正向。
    double tilt(Finder target) =>
        tester.renderObject<RenderBox>(target).getTransformTo(null).entry(1, 0);
    expect(tilt(badge), lessThan(0));
    expect(tilt(find.byType(AppIcon)), closeTo(0, 1e-6));
    await tester.pump(_enter);
    expect(ring, findsNothing);
    expect(tilt(badge), closeTo(0, 1e-6));
    expect(handle.isActive, isFalse);
    expect(find.text('FluxDO.apk'), findsNothing);
    expect(find.text('50%'), findsNothing);
    expect(find.text('下载完成'), findsOneWidget);
    // 同一个外壳元素：原位变身而不是重新弹出
    expect(tester.element(_frame('下载完成')), same(frameBefore));

    await tester.tap(find.text('查看'));
    await tester.pump();
    await tester.pump(_exit);
    expect(viewed, isTrue);
    expect(find.text('下载完成'), findsNothing);

    // 完成后普通 Toast 恢复可用
    ToastService.showInfo('可以显示了');
    await tester.pump();
    expect(find.text('可以显示了'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(_exit);
  });

  testWidgets('下载 Toast 被关闭后 complete 退化为新的成功提示', (tester) async {
    await _pumpHost(tester);

    final handle = ToastService.showDownload('a.zip');
    await tester.pump();
    handle.dismiss();
    await tester.pump(_exit);
    expect(find.text('a.zip'), findsNothing);

    handle.complete('同步成功');
    await tester.pump();
    await tester.pump(_enter);
    expect(find.text('同步成功'), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    await tester.pump(_exit);
  });

  for (final brightness in Brightness.values) {
    testWidgets('$brightness 下提示共用局部模糊和单层高光，关闭模糊恢复实色并保留图标语义', (tester) async {
      await _pumpHost(tester, brightness: brightness);
      ToastService.showSuccess('复制成功');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      final badge = find.byType(FluxShapeView);
      final c = FluxTheme.of(tester.element(badge)).colorScheme;
      final partial = tester.widget<FluxShapeView>(badge);
      expect(partial.shape, FluxShape.softBurst);
      expect(partial.color, c.primaryContainer);
      expect(partial.progress, allOf(greaterThan(0), lessThan(1)));
      await tester.pump(_enter);
      expect(tester.widget<FluxShapeView>(badge).progress, 1);
      final color = brightness == Brightness.dark
          ? FluxSwatches.black
          : FluxSwatches.white;
      final frame = _frame('复制成功');
      final filter = find.byType(BackdropFilter);
      expect(tester.getRect(filter), tester.getRect(frame));
      expect(
        find.ancestor(of: filter, matching: find.byType(ClipRSuperellipse)),
        findsWidgets,
      );
      expect(
        find.descendant(
          of: frame,
          matching: find.byWidgetPredicate(
            (w) =>
                w is DecoratedBox &&
                w.decoration is ShapeDecoration &&
                (w.decoration as ShapeDecoration).shape is FluxEdgeBorder,
          ),
        ),
        findsOneWidget,
      );
      final fill = find.descendant(
        of: filter,
        matching: find.byType(ColoredBox),
      );
      expect(tester.widget<ColoredBox>(fill).color.a, inExclusiveRange(0, 1));
      expect(find.byType(FluxSpinner), findsNothing);
      await _pumpHost(tester, blur: false, brightness: brightness);
      ToastService.showError('下载失败');
      await tester.pump();
      await tester.pump(_enter);
      expect(badge, findsNothing);
      final icon = tester.widget<AppIcon>(find.byType(AppIcon));
      expect(icon.icon, AppIcons.error);
      expect(icon.color, c.error);
      final solid = find.descendant(
        of: _frame('下载失败'),
        matching: find.byWidgetPredicate(
          (w) => w is ColoredBox && w.color == color,
        ),
      );
      expect(solid, findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      await _pumpHost(tester, brightness: brightness, highContrast: true);
      expect(solid, findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(_exit);
    });
  }

  testWidgets('进度胶囊退场时插入新提示，排在下方且不重叠', (tester) async {
    await _pumpHost(tester);

    final handle = ToastService.showDownload('a.apk');
    await tester.pump();
    await tester.pump(_enter);
    expect(find.byType(FluxSurface), findsOneWidget);

    handle.dismiss();
    ToastService.showError('下载失败');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // 退场中的进度胶囊还在，新提示排在它下面 —— 重叠在同一位置才是 bug
    final leavingTop = tester.getTopLeft(_frame('a.apk')).dy;
    final arrivingTop = tester.getTopLeft(_frame('下载失败')).dy;
    expect(arrivingTop, greaterThan(leavingTop + 40));

    // 退场结束：只剩新提示，并且升回顶部
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.widgetList(find.byType(FluxSurface)).length, 1);
    expect(find.text('a.apk'), findsNothing);
    final settledTop = tester.getTopLeft(_frame('下载失败')).dy;
    expect(settledTop, lessThan(arrivingTop));

    await tester.pump(const Duration(seconds: 5));
    await tester.pump(_exit);
    expect(find.text('下载失败'), findsNothing);
  });

  testWidgets('失败时进度 Toast 原位变成错误提示', (tester) async {
    await _pumpHost(tester);

    final handle = ToastService.showDownload('a.apk');
    await tester.pump();
    await tester.pump(_enter);
    final surface = tester.element(_frame('a.apk'));

    handle.complete('下载失败', type: ToastType.error);
    await tester.pump();
    await tester.pump(_enter);
    expect(handle.isActive, isFalse);
    expect(find.text('a.apk'), findsNothing);
    expect(find.text('下载失败'), findsOneWidget);
    // 同一个外壳元素：原位变色而不是重新弹出
    expect(tester.element(_frame('下载失败')), same(surface));

    // 错误提示默认 5s，3s 时还在
    await tester.pump(const Duration(seconds: 3) - _enter);
    expect(find.text('下载失败'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(_exit);
    expect(find.text('下载失败'), findsNothing);
  });

  testWidgets('退场未完成时整棵树被替换，不会打到已释放的控制器', (tester) async {
    await _pumpHost(tester);

    final handle = ToastService.showDownload('a.apk');
    await tester.pump();
    await tester.pump(_enter);
    handle.dismiss();
    await tester.pump(const Duration(milliseconds: 100)); // 倒放进行中

    // 模拟上层整体替换 widget 树（例如登出、切换 navigator）
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(FluxSurface), findsNothing);

    // 残留状态要能自愈：换回正常树后，新 Toast 仍可用
    await _pumpHost(tester);
    ToastService.showInfo('之后仍可用');
    await tester.pump();
    await tester.pump(_enter);
    expect(find.text('之后仍可用'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(_exit);
  });

  testWidgets('下载中普通提示下移让位，下载结束后升回原位', (tester) async {
    await _pumpHost(tester);

    final handle = ToastService.showDownload('a.apk');
    await tester.pump();
    await tester.pump(_enter);

    ToastService.showInfo('下载中的提示');
    await tester.pump();
    await tester.pump(_enter);
    expect(tester.widgetList(find.byType(FluxSurface)).length, 2);
    final stackedTop = tester.getTopLeft(_frame('下载中的提示')).dy;

    handle.dismiss();
    await tester.pump();
    await tester.pump(_exit); // 胶囊退场
    await tester.pump(const Duration(milliseconds: 400)); // 让位动画走完
    expect(tester.widgetList(find.byType(FluxSurface)).length, 1);
    final liftedTop = tester.getTopLeft(_frame('下载中的提示')).dy;
    expect(liftedTop, lessThan(stackedTop));

    await tester.pump(const Duration(seconds: 3));
    await tester.pump(_exit);
  });

  testWidgets('下载中连续两条提示只保留最后一条', (tester) async {
    await _pumpHost(tester);

    final handle = ToastService.showDownload('a.apk');
    await tester.pump();
    await tester.pump(_enter);

    ToastService.showInfo('第一条提示');
    await tester.pump();
    ToastService.showSuccess('第二条提示');
    await tester.pump();
    await tester.pump(_enter);
    expect(find.text('第一条提示'), findsNothing);
    expect(find.text('第二条提示'), findsOneWidget);
    expect(tester.widgetList(find.byType(FluxSurface)).length, 2);

    handle.dismiss();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(_exit);
  });

  testWidgets('重复触发同一提示只重置计时，不重播入场', (tester) async {
    await _pumpHost(tester);

    ToastService.showSuccess('已复制到剪贴板');
    await tester.pump();
    await tester.pump(_enter);
    final before = tester.element(_frame('已复制到剪贴板'));

    await tester.pump(const Duration(milliseconds: 1500));
    ToastService.showSuccess('已复制到剪贴板');
    await tester.pump();
    // 还是同一个外壳：没有从头展开
    expect(tester.element(_frame('已复制到剪贴板')), same(before));

    // 计时被重置：累计 3.1s（原本 3s 就该消失）时还在
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.text('已复制到剪贴板'), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    await tester.pump(_exit);
    expect(find.text('已复制到剪贴板'), findsNothing);
  });

  testWidgets('错误提示默认停留 5s', (tester) async {
    await _pumpHost(tester);

    ToastService.showError('下载失败');
    await tester.pump();
    await tester.pump(_enter);

    await tester.pump(const Duration(milliseconds: 3500));
    expect(find.text('下载失败'), findsOneWidget); // 3s 时不该消失

    await tester.pump(const Duration(seconds: 2));
    await tester.pump(_exit);
    expect(find.text('下载失败'), findsNothing);
  });

  testWidgets('先有普通提示再开始下载，提示下移让位且下载照常', (tester) async {
    await _pumpHost(tester);

    ToastService.showInfo('先来的提示');
    await tester.pump();
    await tester.pump(_enter);

    // 下载开始时，已有的提示挪到下方让位，而不是被收掉
    final handle = ToastService.showDownload('a.apk');
    await tester.pump();
    await tester.pump(_enter);
    expect(find.text('先来的提示'), findsOneWidget);
    expect(tester.widgetList(find.byType(FluxSurface)).length, 2);
    final noticeTop = tester.getTopLeft(_frame('先来的提示')).dy;
    final progressTop = tester.getTopLeft(_frame('a.apk')).dy;
    expect(noticeTop, greaterThan(progressTop + 40));

    // 进度照常更新
    handle.updateProgress(0.4);
    await tester.pump();
    expect(find.text('40%'), findsOneWidget);

    // 下载结束：提示升回顶部
    handle.dismiss();
    await tester.pump();
    await tester.pump(_exit);
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.widgetList(find.byType(FluxSurface)).length, 1);
    final liftedTop = tester.getTopLeft(_frame('先来的提示')).dy;
    expect(liftedTop, lessThan(noticeTop));

    await tester.pump(const Duration(seconds: 3));
    await tester.pump(_exit);
  });

  testWidgets('下载下方的提示整块可点，也能单独上滑关闭', (tester) async {
    await _pumpHost(tester);
    final handle = ToastService.showDownload('a.zip')..updateProgress(.5);
    await tester.pump();
    await tester.pump(_arrive);

    var restored = 0;
    ToastService.show('已移除收藏', actionLabel: '撤销', onAction: () => restored++);
    await tester.pump();
    await tester.pump(_arrive);
    final message = tester.getRect(find.text('已移除收藏'));
    final action = tester.getRect(find.text('撤销'));
    expect(action.left, greaterThan(message.right));
    expect(action.center.dy, closeTo(message.center.dy, 1));
    expect(message.top, greaterThan(tester.getBottomLeft(_frame('a.zip')).dy));
    await tester.tapAt(message.center);
    await _expectDismissed(tester, '已移除收藏');
    expect(restored, 1);

    ToastService.show('又一条提示', actionLabel: '撤销', onAction: () => restored++);
    await tester.pump();
    await tester.pump(_arrive);
    await tester.dragFrom(
      tester.getCenter(_frame('又一条提示')),
      const Offset(0, -90),
    );
    await _expectDismissed(tester, '又一条提示');
    expect(restored, 1);
    expect(handle.isActive, isTrue);
    expect(find.text('50%'), findsOneWidget);
    handle.dismiss();
    await tester.pumpAndSettle();
  });

  testWidgets('320 宽双倍字号，下载转为多行结果时上下提示始终分开', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.reset);
    await _pumpHost(tester, textScale: 2);
    final handle = ToastService.showDownload('a.zip')..updateProgress(.75);
    ToastService.showInfo('正在同步');
    await tester.pump();
    await tester.pump(_arrive);
    final singleLineHeight = tester.getSize(find.text('a.zip')).height;
    // 百分比刚从两位变成三位，上一轮尺寸动画还没结束就收到完成回调。
    handle.updateProgress(1);
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('100%'), findsOneWidget);
    const result = '下载完成，文件已经保存到本地目录';
    var opened = false;
    handle.complete(
      result,
      actionLabel: '查看下载文件',
      onAction: () => opened = true,
    );
    await tester.pump();
    final surfaces = find.byType(FluxSurface);
    for (var i = 1; i <= 12; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      expect(surfaces, findsNWidgets(2));
      final top = tester.getRect(surfaces.first);
      final bottom = tester.getRect(surfaces.last);
      expect(
        top.bottom,
        lessThanOrEqualTo(bottom.top),
        reason: '切换后 ${i * 20}ms',
      );
    }
    expect(
      tester.getSize(find.text(result)).height,
      greaterThan(singleLineHeight),
    );
    final action = tester.getRect(find.text('查看下载文件'));
    expect(action.left, greaterThanOrEqualTo(0));
    expect(action.right, lessThanOrEqualTo(320));
    await tester.tapAt(action.center);
    await tester.pumpAndSettle();
    expect(opened, isTrue);
    expect(find.text('正在同步'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(_exit);
  });

  testWidgets('进度跳到百分之百后紧接完成，胶囊宽度直接平滑收窄', (tester) async {
    await _pumpHost(tester);
    const file = '我的周末徒步路线.pdf';
    final handle = ToastService.showDownload(file)..updateProgress(.98);
    await tester.pump();
    await tester.pump(_arrive);
    final initial = tester.getSize(_frame(file)).width;
    handle.updateProgress(1);
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.getSize(_frame(file)).width, initial);
    handle.complete('已保存');
    handle.complete('重复完成');
    await tester.pump();
    expect(find.text('重复完成'), findsNothing);
    expect(tester.getSize(_frame('已保存')).width, initial);
    await tester.pump(const Duration(milliseconds: 50));
    final during = tester.getSize(_frame('已保存')).width;
    await tester.pump(_replace);
    expect(during, lessThan(initial));
    expect(during, greaterThan(tester.getSize(_frame('已保存')).width));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(_exit);
  });

  testWidgets('普通提示切换途中再次替换，沿用同一外壳并落到最后一条', (tester) async {
    await _pumpHost(tester);
    ToastService.showInfo('开始同步');
    await tester.pump();
    await tester.pump(_arrive);
    final shell = tester.element(_frame('开始同步'));
    ToastService.showSuccess('已同步');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.element(find.byType(FluxSurface)), same(shell));
    ToastService.showError('网络断开');
    await tester.pump();
    await tester.pump(_replace);
    expect(find.text('开始同步'), findsNothing);
    expect(find.text('已同步'), findsNothing);
    expect(tester.element(_frame('网络断开')), same(shell));
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(_exit);
  });

  testWidgets('下载期间次槽退场被新提示打断，不会同时挂载两条普通提示', (tester) async {
    await _pumpHost(tester);
    final handle = ToastService.showDownload('a.zip')..updateProgress(.5);
    ToastService.show('较早的提示', duration: const Duration(milliseconds: 500));
    await tester.pump();
    await tester.pump(_arrive);
    final slot = tester.getTopLeft(_frame('较早的提示')).dy;
    final notice = tester.element(_frame('较早的提示'));
    await tester.pump(const Duration(milliseconds: 500) - _arrive);
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('较早的提示'), findsOneWidget);
    ToastService.showSuccess('新的提示');
    await tester.pump();
    expect(tester.element(_frame('新的提示')), same(notice));
    expect(find.byType(FluxSurface), findsNWidgets(2));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(FluxSurface), findsNWidgets(2));
    await tester.pump(_replace);
    expect(find.text('较早的提示'), findsNothing);
    expect(tester.getTopLeft(_frame('新的提示')).dy, closeTo(slot, .5));
    expect(handle.isActive, isTrue);
    handle.dismiss();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(_exit);
  });

  testWidgets('连续点两次只撤销一次，回调里发出的同名提示保留新操作', (tester) async {
    await _pumpHost(tester);
    final calls = <int>[];
    ToastService.show(
      '已关闭页面',
      actionLabel: '撤销',
      onAction: () {
        calls.add(1);
        ToastService.show(
          '已关闭页面',
          actionLabel: '撤销',
          onAction: () => calls.add(2),
        );
      },
    );
    await tester.pump();
    await tester.pump(_arrive);
    final point = tester.getCenter(find.text('撤销'));
    // 第二次触摸在下一帧前到达，此时旧的手势接收者可能仍在树上。
    await tester.tapAt(point);
    await tester.tapAt(point);
    await tester.pump();
    await tester.pump(_arrive);
    expect(calls, [1]);
    expect(find.text('已关闭页面'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(calls, [1, 2]);
    expect(find.text('已关闭页面'), findsNothing);
  });

  testWidgets('减弱动效保留位置和尺寸，读屏可直接关闭提示', (tester) async {
    await _pumpHost(tester, reduceMotion: true);
    ToastService.showSuccess('已保存到相册');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final frame = _frame('已保存到相册');
    final first = tester.getRect(frame);
    expect(
      tester.widget<FluxShapeView>(find.byType(FluxShapeView)).progress,
      1,
    );
    await tester.pump(_arrive);
    expect(tester.getRect(frame), first);
    final announcement = find.semantics.byLabel(RegExp('已保存到相册'));
    expect(announcement.evaluate().single.flagsCollection.isLiveRegion, isTrue);
    tester.semantics.performAction(announcement, SemanticsAction.dismiss);
    await _expectDismissed(tester, '已保存到相册');
  });

  testWidgets('上滑中途系统取消触摸，提示回到原位并可再次操作', (tester) async {
    await _pumpHost(tester);
    var calls = 0;
    ToastService.show('已关闭页面', actionLabel: '撤销', onAction: () => calls++);
    await tester.pump();
    await tester.pump(_arrive);
    final frame = _frame('已关闭页面');
    final origin = tester.getCenter(frame);
    final gesture = await tester.startGesture(origin);
    await gesture.moveBy(const Offset(0, -21));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -12));
    await tester.pump();
    expect(tester.getCenter(frame).dy, lessThan(origin.dy));
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(tester.getCenter(frame).dy, closeTo(origin.dy, .5));
    expect(calls, 0);
    await tester.tapAt(origin);
    await tester.pumpAndSettle();
    expect(calls, 1);
  });
}
