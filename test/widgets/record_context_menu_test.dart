import 'dart:io';
import 'dart:ui' show GestureSettings;

import 'package:ai_model_manager/ai_model_manager.dart' show SwipeActionCell;
import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/download_item.dart';
import 'package:fluxdo/models/shortcut_binding.dart';
import 'package:fluxdo/pages/download_list_page.dart';
import 'package:fluxdo/pages/export_history_page.dart';
import 'package:fluxdo/providers/download_provider.dart';
import 'package:fluxdo/providers/export_history_provider.dart';
import 'package:fluxdo/providers/shortcut_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/public_file_channel.dart';
import 'package:fluxdo/storage/export_history_dao.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/utils/responsive.dart';
import 'package:fluxdo/utils/share_utils.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart'
    show TopicCardInteractiveSurface;
import 'package:fluxdo/widgets/topic/topic_card_appearance.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Downloads extends DownloadNotifier {
  _Downloads(super.prefs, List<DownloadItem> items) {
    state = items;
  }

  final calls = <String>[];

  void complete(String id) {
    state = [
      for (final item in state)
        if (item.id == id)
          item.copyWith(status: DownloadItemStatus.completed)
        else
          item,
    ];
  }

  @override
  void cancel(String id) => calls.add('cancel $id');

  @override
  Future<void> retry(DownloadItem item) async => calls.add('retry ${item.id}');

  @override
  void removeById(String id) {
    calls.add('delete $id');
    state = state.where((item) => item.id != id).toList();
  }
}

class _History extends Fake implements ExportHistoryDao {
  _History(this.entries);

  final List<ExportHistoryEntry> entries;
  final deleted = <String>[];

  @override
  Future<List<ExportHistoryEntry>> readAll(String accountId) async => entries;

  @override
  Future<void> deleteOne(String accountId, String id) async => deleted.add(id);
}

DownloadItem _download(
  String name,
  String path, [
  DownloadItemStatus status = DownloadItemStatus.completed,
]) => DownloadItem(
  id: name,
  fileName: name,
  url: 'https://example.invalid/$name',
  savePath: path,
  status: status,
  progress: .5,
  createdAt: DateTime.now().toUtc(),
);

ExportHistoryEntry _entry(
  String title,
  ExportHistoryTarget target,
  String ref,
) => ExportHistoryEntry(
  id: title,
  sourceTitle: title,
  sourceType: ExportHistorySource.topic,
  sourceTopicId: 1,
  targetType: target,
  targetRef: ref,
  format: target == ExportHistoryTarget.notion
      ? ExportHistoryFormat.notion
      : ExportHistoryFormat.markdown,
  status: ExportHistoryStatus.success,
  createdAt: DateTime.now().toUtc(),
);

File _tempFile() {
  final directory = Directory.systemTemp.createTempSync('fluxdo-records-');
  final file = File.fromUri(directory.uri.resolve('record.md'))..createSync();
  addTearDown(() {
    if (file.existsSync()) file.deleteSync();
    directory.deleteSync();
  });
  return file;
}

Future<void> _pump(
  WidgetTester tester, {
  TargetPlatform platform = TargetPlatform.android,
  _Downloads? downloads,
  _History? history,
}) async {
  final desktop = platform == TargetPlatform.windows;
  PlatformUtils.debugDesktopOverride = desktop;
  PublicFileChannel.debugPlatformOverride = platform;
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(desktop ? 1080 : 390, 844);
  tester.view.gestureSettings = const GestureSettings(physicalTouchSlop: 8);
  addTearDown(() {
    PlatformUtils.debugDesktopOverride = null;
    PublicFileChannel.debugPlatformOverride = null;
    tester.view.reset();
  });

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (downloads != null) downloadProvider.overrideWith((_) => downloads),
        if (history != null)
          exportHistoryProvider.overrideWith(
            (_) => ExportHistoryNotifier(
              dao: history,
              accountId: 'test',
              accountIdResolver: () async => 'test',
            ),
          ),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: downloads != null
              ? const DownloadListPage()
              : const ExportHistoryPage(),
        ),
      ),
    ),
  );
  // 下载中的进度条持续绘制，不能等待所有动画结束。
  await tester.pump();
}

// File.exists 的结果由真实 I/O 线程返回，需要短暂让出测试的虚拟时钟。
Future<void> _settleFileCheck(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  await tester.pump();
}

Future<void> _open(
  WidgetTester tester,
  String title,
  List<String> actions,
) async {
  final source = find.ancestor(
    of: find.text(title),
    matching: find.byType(FluxContextMenuSource),
  );
  final origin = tester.element(source);
  await tester.longPress(find.text(title));
  await _settleFileCheck(
    tester,
    () => FluxContextMenu.activeSource.value != null,
  );
  await tester.pumpAndSettle();
  expect(FluxContextMenu.activeSource.value, same(origin));
  final card = tester.widget<FluxContextMenuCard>(
    find.byType(FluxContextMenuCard),
  );
  expect(card.title, title);
  expect(card.detail, isNotEmpty);
  expect(find.byType(FluxSheetScaffold), findsNothing);
  expect(
    tester
        .widgetList<FluxListRow>(find.byType(FluxListRow))
        .map((row) => (row.title as Text).data),
    actions,
  );
}

Future<void> _close(WidgetTester tester) async {
  await tester.tapAt(const Offset(5, 5));
  await tester.pumpAndSettle();
  expect(FluxContextMenu.activeSource.value, isNull);
}

void main() {
  setUpAll(() => LocaleSettings.setLocale(AppLocale.zh));
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Finder action(String label) =>
      find.byWidgetPredicate((w) => w is FluxIconButton && w.label == label);

  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.windows,
  ]) {
    testWidgets('已下载文件保留平台可用操作，删除只作用于选中项 $platform', (tester) async {
      final file = _tempFile();
      final downloads = _Downloads(await SharedPreferences.getInstance(), [
        _download('first.md', file.path),
        _download('second.md', file.path),
      ]);
      await _pump(tester, downloads: downloads, platform: platform);
      final l = S.current;
      await _open(tester, 'second.md', [
        l.exportHistory_openFile,
        if (platform != TargetPlatform.iOS) l.export_deliverSave,
        if (platform != TargetPlatform.windows) l.export_deliverSaveAs,
        if (!Platform.isLinux) l.common_share,
        l.common_multiSelect,
        l.myBrowser_delete,
      ]);
      await tester.tap(find.text(l.myBrowser_delete));
      await tester.pumpAndSettle();
      expect(downloads.calls, isEmpty);
      expect(
        find.text(l.myBrowser_deleteDownloadConfirm('second.md')),
        findsOneWidget,
      );
      await tester.tap(find.text(l.common_delete));
      await tester.pumpAndSettle();
      expect(downloads.calls, ['delete second.md']);
      expect(find.text('first.md'), findsOneWidget);
      expect(find.text('second.md'), findsNothing);
      expect(FluxContextMenu.activeSource.value, isNull);
    });
  }

  testWidgets('从文件菜单多选，取消保留选择，确认只删除当时勾选的已完成文件', (tester) async {
    final files = List.generate(4, (_) => _tempFile());
    final downloads = _Downloads(await SharedPreferences.getInstance(), [
      _download('first.md', files[0].path),
      _download('second.md', files[1].path),
      _download('third.md', files[2].path),
      _download('last.md', files[3].path, DownloadItemStatus.failed),
    ]);
    await _pump(tester, downloads: downloads);
    final l = S.current;
    await tester.longPress(find.text('second.md'));
    await _settleFileCheck(
      tester,
      () => FluxContextMenu.activeSource.value != null,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.common_multiSelect));
    await tester.pumpAndSettle();
    expect(find.text(l.common_selectedCount(1)), findsOneWidget);
    expect(find.byType(FluxCheckboxRow), findsNWidgets(3));
    expect(find.byType(FluxContextMenuSource), findsNothing);
    await tester.tap(find.text('last.md'));
    await tester.tap(find.text('third.md'));
    await tester.pumpAndSettle();
    expect(downloads.calls, isEmpty);
    expect(find.text(l.common_selectedCount(2)), findsOneWidget);
    expect(find.byType(FluxAlertDialog), findsNothing);
    await tester.tap(action(l.common_delete));
    await tester.pumpAndSettle();
    expect(find.text(l.myBrowser_deleteSelectedConfirm(2)), findsOneWidget);
    await tester.tap(find.text(l.common_cancel));
    await tester.pumpAndSettle();
    expect(find.text(l.common_selectedCount(2)), findsOneWidget);
    expect(files.every((file) => file.existsSync()), isTrue);
    await tester.tap(action(l.common_delete));
    await tester.pumpAndSettle();
    downloads.complete('last.md');
    await tester.pump();
    await tester.tap(
      find.descendant(
        of: find.byType(FluxAlertDialog),
        matching: find.text(l.common_delete),
      ),
    );
    await tester.pumpAndSettle();
    expect(files.map((file) => file.existsSync()), [true, false, false, true]);
    expect(find.byType(FluxCheckboxRow), findsNothing);
    expect(find.text(l.myBrowser_downloads), findsOneWidget);
    expect(find.text('last.md'), findsOneWidget);
  });

  testWidgets('全选排除未完成任务，新增完成不自动勾选，返回和取消全选恢复原列表', (tester) async {
    final downloads = _Downloads(await SharedPreferences.getInstance(), [
      _download('first', ''),
      _download('next', ''),
      _download('later', '', DownloadItemStatus.cancelled),
      _download('failed', '', DownloadItemStatus.failed),
    ]);
    await _pump(tester, downloads: downloads);
    final l = S.current;
    final top = tester.getTopLeft(find.text('next'));
    await tester.tap(action(l.common_multiSelect));
    await tester.pumpAndSettle();
    expect(
      tester.widget<FluxIconButton>(action(l.common_delete)).onPressed,
      isNull,
    );
    expect(tester.getTopLeft(find.text('next')), top);
    await tester.tap(action(l.webview_selectAll));
    await tester.pumpAndSettle();
    expect(find.text(l.common_selectedCount(2)), findsOneWidget);
    expect(action(l.webview_deselectAll), findsOneWidget);
    downloads.complete('later');
    await tester.pumpAndSettle();
    expect(find.text(l.common_selectedCount(2)), findsOneWidget);
    expect(action(l.webview_selectAll), findsOneWidget);
    await tester.tap(action(l.webview_selectAll));
    await tester.pumpAndSettle();
    expect(find.text(l.common_selectedCount(3)), findsOneWidget);
    await tester.tap(action(l.webview_deselectAll));
    await tester.pumpAndSettle();
    expect(find.byType(FluxCheckboxRow), findsNothing);
    await tester.tap(action(l.common_multiSelect));
    await tester.pumpAndSettle();
    await tester.tap(find.text('first'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(l.myBrowser_downloads), findsOneWidget);
    expect(find.byType(FluxCheckboxRow), findsNothing);
    expect(downloads.calls, isEmpty);
  });

  testWidgets('下载多选分享只发送所选文件，系统取消后可继续，成功后退出', (tester) async {
    final first = _tempFile();
    final last = _tempFile();
    final downloads = _Downloads(await SharedPreferences.getInstance(), [
      _download('first', first.path),
      _download('skip', _tempFile().path),
      _download('last', last.path),
    ]);
    const channel = MethodChannel('dev.fluttercommunity.plus/share');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    ShareUtils.debugPlatformOverride = TargetPlatform.iOS;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return calls.length == 1 ? '' : 'test.receiver';
    });
    addTearDown(() {
      ShareUtils.debugPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });
    await _pump(tester, downloads: downloads, platform: TargetPlatform.iOS);
    final l = S.current;
    await tester.tap(action(l.common_multiSelect));
    await tester.pumpAndSettle();
    await tester.tap(find.text('first'));
    await tester.pump();
    await tester.tap(find.text('last'));
    await tester.pumpAndSettle();
    for (var i = 1; i <= 2; i++) {
      await tester.tap(action(l.common_share));
      await _settleFileCheck(tester, () => calls.length == i);
      await tester.pumpAndSettle();
      expect(calls.last.arguments['paths'], [first.path, last.path]);
      expect(calls.last.arguments['originWidth'], greaterThan(0));
      expect(
        find.text(l.common_selectedCount(2)),
        i == 1 ? findsOneWidget : findsNothing,
      );
    }
    expect(calls, hasLength(2));
    expect(find.text(l.myBrowser_downloads), findsOneWidget);
  });

  testWidgets('窄屏末项避开悬浮栏，单选取消后仍停在原列表位置', (tester) async {
    final downloads = _Downloads(await SharedPreferences.getInstance(), [
      for (var i = 0; i < 24; i++) _download('file-$i', ''),
    ]);
    await _pump(tester, downloads: downloads);
    final l = S.current;
    tester.view.physicalSize = const Size(320, 620);
    await tester.pumpAndSettle();
    final controller = tester
        .widget<ListView>(find.byType(ListView))
        .controller!;
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final offset = controller.offset;
    await tester.tap(action(l.common_multiSelect));
    await tester.pumpAndSettle();
    expect(controller.offset, offset);
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final last = find.text('file-23');
    expect(
      tester.getBottomLeft(last).dy,
      lessThan(tester.getTopLeft(find.byType(FluxFloatingToolbar)).dy),
    );
    await tester.tap(last);
    await tester.pumpAndSettle();
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(action(l.common_multiSelect), findsOneWidget);
    expect(controller.offset, closeTo(offset, 1));
  });

  testWidgets('桌面多选用空格切换，关闭快捷键只消费一次，Linux 不提供文件分享', (tester) async {
    ShareUtils.debugPlatformOverride = TargetPlatform.linux;
    addTearDown(() => ShareUtils.debugPlatformOverride = null);
    final downloads = _Downloads(await SharedPreferences.getInstance(), [
      _download('one', ''),
      _download('two', ''),
    ]);
    await _pump(tester, downloads: downloads, platform: TargetPlatform.windows);
    final l = S.current;
    final context = tester.element(find.byType(DownloadListPage));
    final container = ProviderScope.containerOf(context, listen: false);
    VoidCallback? closeAction() => resolveShortcutScopeCallbacks(
      registry: container.read(shortcutScopeRegistryProvider),
      scope: ShortcutScope.context,
      route: ModalRoute.of(context),
    )[ShortcutAction.closeOverlay];
    await tester.tap(action(l.common_multiSelect));
    await tester.pumpAndSettle();
    expect(action(l.common_share), findsNothing);
    Focus.of(tester.element(find.byType(FluxCheckboxIndicator).last))
        .requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(find.text(l.common_selectedCount(1)), findsOneWidget);
    closeAction()!();
    await tester.pumpAndSettle();
    expect(closeAction(), isNull);
    expect(find.text(l.myBrowser_downloads), findsOneWidget);
  });

  testWidgets('清理下载时说明数量，取消后记录与文件都保留', (tester) async {
    final file = _tempFile();
    final downloads = _Downloads(await SharedPreferences.getInstance(), [
      _download('first.md', file.path),
      _download('failed.md', file.path, DownloadItemStatus.failed),
    ]);
    await _pump(tester, downloads: downloads);
    final l = S.current;
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is FluxIconButton && w.label == l.myBrowser_clearCompleted,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(l.myBrowser_clearCompletedConfirm(1)), findsOneWidget);
    await tester.tap(find.text(l.common_cancel));
    await tester.pumpAndSettle();
    expect(find.text('first.md'), findsOneWidget);
    expect(file.existsSync(), isTrue);
  });

  testWidgets('未完成下载长按不弹菜单或详情，独立按钮取消和重试，失效文件有提示', (tester) async {
    final missing = '${_tempFile().path}.missing';
    final downloads = _Downloads(await SharedPreferences.getInstance(), [
      _download('running', missing, DownloadItemStatus.downloading),
      _download('failed', missing, DownloadItemStatus.failed),
      _download('missing', missing),
    ]);
    await _pump(tester, downloads: downloads);
    for (final name in ['running', 'failed', 'missing']) {
      await tester.longPress(find.text(name));
      if (name == 'missing') {
        await _settleFileCheck(
          tester,
          () =>
              find.text(S.current.myBrowser_fileNotFound).evaluate().isNotEmpty,
        );
      } else {
        await tester.pump(const Duration(milliseconds: 400));
      }
      expect(FluxContextMenu.activeSource.value, isNull);
      expect(find.byType(FluxSheetScaffold), findsNothing);
      expect(find.byType(FluxAlertDialog), findsNothing);
    }
    expect(downloads.calls, isEmpty);
    expect(find.text(S.current.myBrowser_fileNotFound), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    await tester.tap(action(S.current.myBrowser_cancelDownload));
    await tester.tap(action(S.current.common_retry));
    await tester.pump(const Duration(milliseconds: 400));
    expect(downloads.calls, ['cancel running', 'retry failed']);
  });

  testWidgets('从已完成下载开始纵向拖动后停留，列表滚动且不弹菜单', (tester) async {
    final file = _tempFile();
    final downloads = _Downloads(await SharedPreferences.getInstance(), [
      for (var i = 0; i < 18; i++) _download('record$i', file.path),
    ]);
    await _pump(tester, downloads: downloads);
    final finger = await tester.startGesture(
      tester.getCenter(find.text('record4')),
    );
    await finger.moveBy(const Offset(3, -20));
    await tester.pump();
    await finger.moveBy(const Offset(0, -88));
    await tester.pump(const Duration(milliseconds: 600));
    await finger.up();
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
      greaterThan(0),
    );
    expect(FluxContextMenu.activeSource.value, isNull);
    expect(downloads.calls, isEmpty);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets('导出记录的按压、预览和侧滑均限于卡身，保留格式和失败状态 $platform', (tester) async {
      final history = _History([
        _entry('已分享', ExportHistoryTarget.shared, ''),
        _entry(
          '同步失败',
          ExportHistoryTarget.notion,
          '',
        ).copyWith(status: ExportHistoryStatus.failed, postCount: 3),
      ]);
      await _pump(tester, history: history, platform: platform);
      await tester.pumpAndSettle();
      final sources = find.byType(FluxContextMenuSource);
      final first = tester.getRect(sources.first);
      final next = tester.getRect(sources.last);
      final appearance = TopicCardAppearance.of(
        FluxTheme.of(tester.element(sources.first)),
      );
      final width =
          tester.view.physicalSize.width / tester.view.devicePixelRatio;
      expect(
        first.width,
        platform == TargetPlatform.windows
            ? Breakpoints.maxContentWidth
            : width - 2 * TopicCardAppearance.listInset,
      );
      expect(first.center.dx, width / 2);
      expect(next.top - first.bottom, closeTo(appearance.gap, .01));
      expect(
        tester.getRect(find.byType(TopicCardInteractiveSurface).first),
        first,
      );
      expect(tester.getRect(find.byType(SwipeActionCell).first), first);
      expect(find.text('MD'), findsOneWidget);
      expect(find.text('Notion'), findsOneWidget);
      expect(find.text(S.current.exportHistory_statusFailed), findsOneWidget);
      expect(find.text(S.current.exportHistory_postCount(3)), findsOneWidget);

      // 宽屏限宽后，手指继续向左拖也不能把操作区拉出卡片。
      Future<TestGesture> fullSwipe() async {
        final drag = await tester.startGesture(
          first.centerRight - const Offset(8, 0),
        );
        await drag.moveBy(const Offset(-36, 0));
        await tester.pump();
        await drag.moveBy(Offset(-first.width, 0));
        await tester.pump();
        return drag;
      }

      final drag = await fullSwipe();
      expect(
        first.left - tester.getTopLeft(sources.first).dx,
        closeTo(first.width * .8, .01),
      );
      await drag.cancel();
      await tester.pumpAndSettle();
      expect(tester.getRect(sources.first), first);
      expect(history.deleted, isEmpty);

      final nextDrag = await fullSwipe();
      await nextDrag.up();
      await tester.pumpAndSettle();
      expect(history.deleted, ['已分享']);
      expect(find.text('同步失败'), findsOneWidget);
    });
  }

  testWidgets('导出按目标提供操作，失效和仅分享记录只能删除', (tester) async {
    final file = _tempFile();
    final history = _History([
      _entry(
        'Notion 同步',
        ExportHistoryTarget.notion,
        'https://example.invalid/page',
      ),
      _entry('本地存档', ExportHistoryTarget.localFile, file.path),
      _entry('仅分享', ExportHistoryTarget.shared, ''),
      _entry('失效存档', ExportHistoryTarget.localFile, '${file.path}.missing'),
      _entry('无链接', ExportHistoryTarget.notion, ''),
    ]);
    await _pump(tester, history: history, platform: TargetPlatform.windows);
    final l = S.current;
    final remove = l.exportHistory_deleteRecord;
    await _open(tester, 'Notion 同步', [l.exportHistory_openInBrowser, remove]);
    await _close(tester);
    await _open(tester, '本地存档', [
      l.exportHistory_openFile,
      l.exportHistory_revealInFolder,
      if (!Platform.isLinux) l.exportHistory_shareAgain,
      remove,
    ]);
    await _close(tester);
    for (final title in ['仅分享', '无链接']) {
      await _open(tester, title, [remove]);
      await _close(tester);
    }
    expect(history.deleted, isEmpty);
    await _open(tester, '失效存档', [remove]);
    await tester.tap(find.text(remove));
    await tester.pumpAndSettle();
    expect(history.deleted, ['失效存档']);
    expect(find.text('失效存档'), findsNothing);
  });

  testWidgets('手机导出无桌面定位操作，轻点打开和长按分享保留原始 URI', (tester) async {
    const uri = 'content://downloads/42';
    const channel = MethodChannel('com.fluxdo/public_file');
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final history = _History([
      _entry('应用目录', ExportHistoryTarget.localFile, _tempFile().path),
      _entry('公共目录', ExportHistoryTarget.localFile, uri),
    ]);
    await _pump(tester, history: history);
    final l = S.current;
    await _open(tester, '应用目录', [
      l.exportHistory_openFile,
      if (!Platform.isLinux) l.exportHistory_shareAgain,
      l.exportHistory_deleteRecord,
    ]);
    await _close(tester);
    await tester.tap(find.text('公共目录'));
    await tester.pumpAndSettle();
    expect(calls.single.method, 'openUri');
    expect(calls.single.arguments, {'uri': uri, 'mimeType': 'text/plain'});
    await _open(tester, '公共目录', [
      l.exportHistory_openFile,
      l.exportHistory_shareAgain,
      l.exportHistory_deleteRecord,
    ]);
    await tester.tap(find.text(l.exportHistory_shareAgain));
    await tester.pumpAndSettle();
    expect(calls.map((call) => call.method), ['openUri', 'shareUri']);
    expect(calls.last.arguments['uri'], uri);
    expect(history.deleted, isEmpty);
  });

  testWidgets('桌面窗口收窄后右键改用指针菜单，操作仍指向来源记录', (tester) async {
    final history = _History([
      _entry('共享笔记', ExportHistoryTarget.shared, ''),
      _entry(
        '周报',
        ExportHistoryTarget.notion,
        'https://example.invalid/report',
      ),
    ]);
    await _pump(tester, history: history, platform: TargetPlatform.windows);
    tester.view.physicalSize = const Size(490, 720);
    await tester.pumpAndSettle();
    final mouse = await tester.startGesture(
      tester.getCenter(find.text('周报')),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await mouse.up();
    await tester.pumpAndSettle();
    expect(FluxContextMenu.activeSource.value, isNull);
    expect(find.byType(FluxContextMenuCard), findsNothing);
    expect(find.byType(FluxSheetScaffold), findsNothing);
    final label = find.text(S.current.exportHistory_openInBrowser);
    final row = find.ancestor(of: label, matching: find.byType(Row)).first;
    final icon = find.descendant(of: row, matching: find.byType(AppIcon));
    expect(
      tester.getRect(label).left - tester.getRect(icon).right,
      closeTo(12, .1),
    );
    await tester.tap(find.text(S.current.exportHistory_deleteRecord));
    await tester.pumpAndSettle();
    expect(history.deleted, ['周报']);
    expect(find.text('共享笔记'), findsOneWidget);
  });

  testWidgets('导出记录仍能左滑露出删除操作，滑动停留不会弹出预览', (tester) async {
    final history = _History([_entry('分享记录', ExportHistoryTarget.shared, '')]);
    await _pump(tester, history: history);
    final finger = await tester.startGesture(
      tester.getCenter(find.text('分享记录')),
    );
    await finger.moveBy(const Offset(-28, 2));
    await tester.pump();
    await finger.moveBy(const Offset(-47, 1));
    await tester.pump(const Duration(milliseconds: 600));
    await finger.up();
    await tester.pumpAndSettle();
    expect(FluxContextMenu.activeSource.value, isNull);
    expect(history.deleted, isEmpty);
    await tester.tap(find.text(S.current.exportHistory_deleteRecord));
    await tester.pumpAndSettle();
    expect(history.deleted, ['分享记录']);
  });
}
