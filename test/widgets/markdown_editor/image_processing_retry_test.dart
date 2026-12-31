import 'dart:async';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/utils/dialog_utils.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/image_upload_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_icon_finder.dart';
import '../../helpers/image_upload_dialog.dart';

Future<void> _open(
  WidgetTester tester, {
  required List<String> paths,
  required Future<String> Function(String, int) compress,
  required ValueChanged<List<ImageUploadResult>?> onResult,
  bool desktop = false,
  bool editor = true,
}) async {
  SharedPreferences.setMockInitialValues({});
  PlatformUtils.debugDesktopOverride = desktop;
  addTearDown(() => PlatformUtils.debugDesktopOverride = null);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = desktop
      ? const Size(900, 640)
      : const Size(390, 700);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    TranslationProvider(
      child: AppWindow(navigatorKey: navigatorKey, home: const FluxScaffold()),
    ),
  );
  final context = tester.element(find.byType(FluxScaffold));
  final panel = MultiImageUploadDialog(
    imagePaths: paths,
    imageNames: List.filled(paths.length, 'same.png'),
    editorLayout: editor,
    onPhotosAdded: editor ? (_) {} : null,
    debugCompress: compress,
  );
  final result = desktop || !editor
      ? showAppDialog<List<ImageUploadResult>>(
          context: context,
          builder: (_) => panel,
        )
      : showAppBottomSheet<List<ImageUploadResult>>(
          context: context,
          isScrollControlled: true,
          enableDrag: false,
          builder: (_) => panel,
        );
  unawaited(result.then(onResult));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('手机多图定位屏外失败项，重试复用已处理的图片', (tester) async {
    final image = await createPickedImage(tester, 'same.png');
    final attempts = <int>[];
    List<ImageUploadResult>? results;
    await _open(
      tester,
      paths: List.filled(30, image.path),
      compress: (source, quality) async {
        attempts.add(quality);
        if (attempts.length == 29) throw StateError('压缩失败');
        return source;
      },
      onResult: (value) => results = value,
    );
    final s = S.current;
    final grid = find.byType(CustomScrollView);
    await tester.tap(find.text(s.imageUpload_uploadCount(30)));
    await tester.pumpAndSettle();
    expect(results, isNull);
    expect(find.text(s.imageUpload_itemFailed(29)), findsOneWidget);
    final marker = findAppIcon(AppIcons.error);
    expect(marker, findsOneWidget);
    expect(tester.getRect(grid).contains(tester.getCenter(marker)), isTrue);
    expect(find.text(s.imageUpload_removeFailed).hitTestable(), findsOneWidget);
    await tester.tap(find.text(s.imageUpload_retry));
    await tester.pumpAndSettle();
    expect(attempts, hasLength(31));
    expect(
      results!.map((item) => item.sourceIndex),
      List.generate(30, (i) => i),
    );
    expect(image.existsSync(), isTrue);
  });

  testWidgets('桌面失败标记跟随同名图片换位，移除后保留其余顺序且不自动上传', (tester) async {
    final image = await createPickedImage(tester, 'same.png');
    var attempts = 0;
    List<ImageUploadResult>? results;
    await _open(
      tester,
      paths: List.filled(4, image.path),
      compress: (source, quality) async {
        if (++attempts == 2) throw StateError('压缩失败');
        return source;
      },
      desktop: true,
      onResult: (value) => results = value,
    );
    final s = S.current;
    await tester.tap(find.text(s.imageUpload_uploadCount(4)));
    await tester.pumpAndSettle();
    expect(find.text(s.imageUpload_itemFailed(2)), findsOneWidget);
    final images = find.descendant(
      of: find.byType(SliverGrid),
      matching: find.byType(Image),
    );
    final start = tester.getCenter(images.at(1));
    final end = tester.getCenter(images.last);
    final gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(Offset.lerp(start, end, .5)!);
    await tester.pump();
    await gesture.moveTo(end);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text(s.imageUpload_itemFailed(4)), findsOneWidget);
    expect(
      tester
          .getRect(images.last)
          .contains(tester.getCenter(findAppIcon(AppIcons.error))),
      isTrue,
    );
    await tester.tap(find.text(s.imageUpload_removeFailed));
    await tester.pumpAndSettle();
    expect(results, isNull);
    expect(findAppIcon(AppIcons.error), findsNothing);
    await tester.tap(find.text(s.imageUpload_uploadCount(3)));
    await tester.pumpAndSettle();
    expect(results!.map((item) => item.sourceIndex), [0, 2, 3]);
    expect(attempts, 4);
  });

  testWidgets('大字号窄屏连续处理失败，剩一张时只允许重试', (tester) async {
    final image = await createPickedImage(tester, 'same.png');
    var attempts = 0;
    List<ImageUploadResult>? results;
    await _open(
      tester,
      paths: List.filled(2, image.path),
      compress: (source, quality) async {
        if (++attempts <= 2) throw StateError('压缩失败');
        return source;
      },
      onResult: (value) => results = value,
    );
    final s = S.current;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.physicalSize = const Size(320, 568);
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.imageUpload_uploadCount(2)));
    await tester.pumpAndSettle();
    expect(find.text(s.imageUpload_retry).hitTestable(), findsOneWidget);
    await tester.tap(find.text(s.imageUpload_removeFailed));
    await tester.pumpAndSettle();
    expect(findAppIcon(AppIcons.error), findsNothing);
    await tester.tap(find.text(s.imageUpload_uploadCount(1)));
    await tester.pumpAndSettle();
    expect(find.text(s.imageUpload_itemFailed(1)), findsOneWidget);
    expect(find.text(s.imageUpload_removeFailed), findsNothing);
    await tester.tap(find.text(s.imageUpload_retry));
    await tester.pumpAndSettle();
    expect(results!.single.sourceIndex, 1);
  });

  testWidgets('普通弹框修改质量后重新压缩，取消时释放临时产物并保留原图', (tester) async {
    final image = await createPickedImage(tester, 'same.png');
    final tempFiles = <File>[];
    final qualities = <int>[];
    final result = Completer<List<ImageUploadResult>?>();
    await _open(
      tester,
      paths: List.filled(2, image.path),
      editor: false,
      compress: (source, quality) async {
        qualities.add(quality);
        if (qualities.length.isEven) throw StateError('压缩失败');
        final path = File('${image.path}.${qualities.length}.tmp')
          ..createSync();
        tempFiles.add(path);
        return path.path;
      },
      onResult: result.complete,
    );
    final s = S.current;
    await tester.tap(find.text(s.imageUpload_uploadCount(2)));
    await tester.pumpAndSettle();
    expect(find.text(s.imageUpload_itemFailed(2)), findsOneWidget);
    expect(tempFiles.single.existsSync(), isTrue);
    final slider = tester.widget<FluxSlider>(find.byType(FluxSlider));
    slider.onChanged!(60);
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.imageUpload_retry));
    await tester.pumpAndSettle();
    expect(qualities, [85, 85, 60, 60]);
    expect(tempFiles.last.existsSync(), isTrue);
    await tester.tap(find.text(s.common_cancel));
    await tester.pumpAndSettle();
    expect(result.isCompleted, isTrue);
    expect(await result.future, isNull);
    for (var i = 0; i < 50 && tempFiles.any((file) => file.existsSync()); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(tempFiles.any((file) => file.existsSync()), isFalse);
    expect(image.existsSync(), isTrue);
  });
}
