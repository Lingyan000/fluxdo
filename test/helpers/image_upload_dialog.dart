import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/live_photo/live_photo_picker.dart';
import 'package:fluxdo/widgets/markdown_editor/image_upload_dialog.dart';

/// 选图时会先读取文件头。每个测试独立准备一张可预览的图片和一次清理任务。
Future<File> createPickedImage(WidgetTester tester, String name) async {
  LivePhotoPicker.debugResetForTest();
  addTearDown(LivePhotoPicker.debugResetForTest);
  final directory = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('composer-upload-'),
  ))!;
  addTearDown(() async {
    // Windows 上预览解码可能还持有文件句柄，先让未完成的读取回调退出。
    for (var i = 0; ; i++) {
      try {
        await directory.delete(recursive: true);
        return;
      } on PathAccessException catch (error) {
        if (!Platform.isWindows || error.osError?.errorCode != 32 || i >= 8) {
          rethrow;
        }
        await tester.idle();
        // 文件读取结束后，图片流会给新监听者保留 250 毫秒的重新订阅时间。
        await tester.pump(const Duration(milliseconds: 250));
      }
    }
  });
  final image = File.fromUri(directory.uri.resolve(name));
  await tester.runAsync(
    () => image.writeAsBytes(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
      ),
    ),
  );
  return image;
}

/// 选图后要在真实事件循环里读取文件。预览挂载后再操作弹层，避免依赖磁盘速度。
Future<void> pumpUntilImageUploadDialog(WidgetTester tester) async {
  final dialog = find.byType(MultiImageUploadDialog);
  const step = Duration(milliseconds: 20);
  for (var i = 0; i < 100 && dialog.evaluate().isEmpty; i++) {
    await tester.runAsync(() => Future<void>.delayed(step));
    await tester.pump(step);
  }
  expect(dialog, findsOneWidget);
}
