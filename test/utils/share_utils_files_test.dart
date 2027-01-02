import 'dart:io';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/log/log_writer.dart';
import 'package:fluxdo/utils/share_utils.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dev.fluttercommunity.plus/share');
  late Directory sandbox;
  late List<XFile> files;
  late List<MethodCall> calls;
  late String status;
  PlatformException? error;

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('file-share-test-');
    await LogWriter.initForTesting(Directory(p.join(sandbox.path, 'logs')));
    files = [
      XFile(p.join(sandbox.path, '图片.png'), mimeType: ''),
      XFile(p.join(sandbox.path, '数据'), mimeType: 'text/plain'),
    ];
    for (final file in files) {
      File(file.path).createSync();
    }
    calls = [];
    status = 'test.receiver';
    error = null;
    ShareUtils.debugPlatformOverride = TargetPlatform.iOS;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      if (error != null) throw error!;
      return status;
    });
  });

  tearDown(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    ShareUtils.debugPlatformOverride = null;
    await LogWriter.resetForTesting();
    sandbox.deleteSync(recursive: true);
  });

  Future<void> pumpHost(WidgetTester tester) => tester.pumpWidget(
    TranslationProvider(
      child: AppWindow(
        navigatorKey: navigatorKey,
        home: const FluxScaffold(body: SizedBox.shrink()),
      ),
    ),
  );

  test('整批一次提交，保留触发时的选中顺序、类型、主题和平板锚点', () async {
    final paths = files.map((file) => file.path).toList();
    final sharing = ShareUtils.shareFiles(
      files,
      subject: '下载',
      sharePositionOrigin: const Rect.fromLTWH(12, 40, 100, 56),
    );
    files.clear();
    expect((await sharing).shared, isTrue);
    expect(calls.single.method, 'share');
    expect(calls.single.arguments, {
      'paths': paths,
      'mimeTypes': ['image/png', 'text/plain'],
      'subject': '下载',
      'originX': 12.0,
      'originY': 40.0,
      'originWidth': 100.0,
      'originHeight': 56.0,
    });
  });

  test('空选择和不支持文件分享的平台均不调用系统分享', () async {
    expect((await ShareUtils.shareFiles([])).shared, isFalse);
    ShareUtils.debugPlatformOverride = TargetPlatform.linux;
    expect(ShareUtils.canShareFiles, isFalse);
    expect((await ShareUtils.shareFiles(files)).shared, isFalse);
    expect(calls, isEmpty);
  });

  test('取消和无法回报结果时保留多选，不记录失败', () async {
    status = '';
    expect((await ShareUtils.shareFiles(files)).shared, isFalse);
    ShareUtils.debugPlatformOverride = TargetPlatform.windows;
    status = 'dev.fluttercommunity.plus/share/unavailable';
    expect((await ShareUtils.shareFiles(files)).shared, isFalse);
    error = PlatformException(code: 'USER_CANCELLED');
    expect((await ShareUtils.shareFiles(files)).shared, isFalse);
    expect(calls.length, 3);
    await LogWriter.instance.flushNow();
    expect(await LogWriter.readAllContent(), isEmpty);
  });

  testWidgets('任一文件已丢失时提示并中止分享，避免只发出部分文件', (tester) async {
    await pumpHost(tester);
    File(files.last.path).deleteSync();
    final outcome = await tester.runAsync(() => ShareUtils.shareFiles(files));
    expect(outcome!.shared, isFalse);
    expect(calls, isEmpty);
    await tester.pumpAndSettle();
    expect(find.text(S.current.myBrowser_fileNotFound), findsOneWidget);
  });

  testWidgets('Android 同名文件不能互相覆盖', (tester) async {
    await pumpHost(tester);
    ShareUtils.debugPlatformOverride = TargetPlatform.android;
    final dir = Directory(p.join(sandbox.path, 'other'))..createSync();
    final copy = File(files.first.path).copySync(p.join(dir.path, '图片.png'));
    files.add(XFile(copy.path));
    final outcome = await tester.runAsync(() => ShareUtils.shareFiles(files));
    expect(outcome!.shared, isFalse);
    expect(calls, isEmpty);
    await tester.pumpAndSettle();
    expect(find.text(S.current.common_shareFailed), findsOneWidget);
  });

  testWidgets('原生分享失败会提示并记录错误，保留原文件', (tester) async {
    await pumpHost(tester);
    error = PlatformException(code: 'SHARE_FAILED');
    final outcome = await tester.runAsync(() => ShareUtils.shareFiles(files));
    expect(outcome!.shared, isFalse);
    expect(calls.length, 1);
    expect(files.every((file) => File(file.path).existsSync()), isTrue);
    await tester.pumpAndSettle();
    expect(find.text(S.current.common_shareFailed), findsOneWidget);
    final logs = await tester.runAsync(() async {
      await LogWriter.instance.flushNow();
      return LogWriter.readAllContent();
    });
    expect(logs, contains('SHARE_FAILED'));
  });
}
