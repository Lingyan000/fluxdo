import 'dart:io';
import 'dart:ui' show GestureSettings;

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
import 'package:fluxdo/pages/download_list_page.dart';
import 'package:fluxdo/pages/export_history_page.dart';
import 'package:fluxdo/providers/download_provider.dart';
import 'package:fluxdo/providers/export_history_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/public_file_channel.dart';
import 'package:fluxdo/storage/export_history_dao.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Downloads extends DownloadNotifier {
  _Downloads(super.prefs, List<DownloadItem> items) {
    state = items;
  }

  final calls = <String>[];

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
    Finder action(String label) =>
        find.byWidgetPredicate((w) => w is FluxIconButton && w.label == label);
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
