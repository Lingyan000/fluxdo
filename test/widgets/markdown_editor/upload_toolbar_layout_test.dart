import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/widgets/markdown_editor/uploads/upload_task_panel.dart';
import 'package:fluxdo/widgets/markdown_editor/uploads/task_controller.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_toolbar.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_desktop_layout.dart';

import 'composer_interaction_test.dart' show pumpApp;
import '../../helpers/app_icon_finder.dart';

void main() {
  for (final width in [320.0, 1000.0]) {
    testWidgets('源码任务面板单层背景模糊且无清扫图标 width=$width', (tester) async {
      final controller = UploadTaskController();
      addTearDown(controller.dispose);
      final completer = Completer<UploadResult>();
      controller.add(
        UploadTaskRequest(
          path: '/unused/file.txt',
          name: '很长的文件名' * 20,
          execute: (_, _) => completer.future,
        ),
      );
      await pumpApp(
        tester,
        FluxScaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: width,
              child: SourceUploadPanel(controller: controller),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(FluxBlurSurface), findsOneWidget);
      expect(find.byType(FluxCard), findsNothing);
      expect(findAppIcon(AppIcons.clean), findsNothing);
      final surface = find.byKey(const ValueKey('source-upload-surface'));
      expect(tester.getSize(surface).width, lessThanOrEqualTo(520));
      expect(tester.takeException(), isNull);
      await tester.tap(findAppIcon(AppIcons.chevronUp));
      await tester.pump();
      expect(tester.getSize(surface).height, lessThan(70));
      completer.complete(
        UploadResult(shortUrl: 'upload://done', originalFilename: 'file.txt'),
      );
      await tester.pumpAndSettle();
      expect(surface, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final width in [600.0, 1200.0]) {
    testWidgets('桌面上传工具栏维持有限高度 width=$width', (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = TextEditingController();
      await pumpApp(
        tester,
        FluxScaffold(
          body: ComposerDesktopViewport(
            size: Size(width, 800),
            topInset: 0,
            child: SizedBox.expand(
              child: MarkdownToolbar(
                controller: controller,
                visibleToolIds: const ['image'],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final workbench = find.byKey(
        const ValueKey('composer-desktop-workbench'),
      );
      expect(tester.getSize(workbench).height, 800);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });
  }
}
