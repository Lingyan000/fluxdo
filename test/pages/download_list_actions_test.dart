import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/download_item.dart';
import 'package:fluxdo/pages/download_list_page.dart';
import 'package:fluxdo/providers/download_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart'
    show sharedPreferencesProvider;
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:shared_preferences/shared_preferences.dart';

class _Tasks extends DownloadNotifier {
  _Tasks(super.prefs) {
    state = [
      for (final status in DownloadItemStatus.values)
        DownloadItem(
          id: status.name,
          url: 'https://example.invalid/file?token=private',
          fileName: '${status.name}.zip',
          savePath: '',
          fileSize: 89128960,
          createdAt: DateTime.now(),
          progress: 0.86,
          status: status,
        ),
    ];
  }
  final actions = <String>[];
  void _update(String id, DownloadItemStatus status) {
    state = [
      for (final item in state)
        item.id == id ? item.copyWith(status: status) : item,
    ];
  }

  @override
  void cancel(String id) {
    actions.add('cancel:$id');
    _update(id, DownloadItemStatus.cancelled);
  }

  @override
  Future<void> retry(DownloadItem item) async {
    actions.add('retry:${item.id}');
    _update(item.id, DownloadItemStatus.downloading);
  }
}

void main() {
  testWidgets('点文件名只查看信息，右侧按钮独立操作，取消和失败分开显示', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final tasks = _Tasks(prefs);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(340, 760);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          downloadProvider.overrideWith((_) => tasks),
        ],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: const DownloadListPage(),
          ),
        ),
      ),
    );
    // 下载进度条持续活动，只等待弹框和列表完成过渡。
    Future<void> settleTransition() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    }

    await settleTransition();
    final l10n = S.current;
    Finder action(String label) =>
        find.byWidgetPredicate((w) => w is FluxIconButton && w.label == label);
    expect(action(l10n.exportHistory_openFile), findsOneWidget);
    for (final status in DownloadItemStatus.values) {
      await tester.tap(find.text('${status.name}.zip'));
      await settleTransition();
      expect(find.text(l10n.myBrowser_fileDetails), findsOneWidget);
      expect(find.textContaining('private'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text(l10n.common_close));
      await settleTransition();
    }
    expect(tasks.actions, isEmpty);
    await tester.tap(action(l10n.myBrowser_cancelDownload));
    await settleTransition();
    expect(tasks.actions, ['cancel:downloading']);
    expect(find.text(l10n.myBrowser_downloadCancelled), findsNWidgets(2));
    expect(find.text(l10n.myBrowser_downloadFailed), findsOneWidget);
    await tester.tap(action(l10n.myBrowser_downloadAgain).first);
    await settleTransition();
    await tester.tap(action(l10n.common_retry));
    await settleTransition();
    expect(tasks.actions, [
      'cancel:downloading',
      'retry:downloading',
      'retry:failed',
    ]);
    expect(find.byType(FluxAlertDialog), findsNothing);
  });
}
