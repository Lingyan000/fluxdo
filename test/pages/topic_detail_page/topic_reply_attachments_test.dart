import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_reply_attachments.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/widgets/markdown_editor/uploads/task_controller.dart';
import 'package:fluxdo/widgets/markdown_editor/uploads/upload_task_panel.dart';

void main() {
  for (final direction in TextDirection.values) {
    testWidgets('多图乱序失败按选图顺序定位，重试和移除后恢复原高度 $direction', (tester) async {
      final uploads = UploadTaskController();
      addTearDown(uploads.dispose);
      final reduced = direction == TextDirection.rtl;
      await tester.pumpWidget(
        TranslationProvider(
          child: AppWindow(
            home: FluxScaffold(
              body: Center(
                child: SizedBox(
                  width: 260,
                  child: Directionality(
                    textDirection: direction,
                    child: MediaQuery(
                      data: MediaQueryData(
                        disableAnimations: reduced,
                        textScaler: TextScaler.linear(reduced ? 1.6 : 1),
                      ),
                      child: TopicReplyAttachments(controller: uploads),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final strip = find.byType(TopicReplyAttachments);
      final l10n = tester.element(strip).l10n;
      final first = Completer<UploadResult>();
      final last = Completer<UploadResult>();
      var attempts = 0;
      final ids = uploads.addBatch([
        for (var i = 0; i < 12; i++)
          UploadTaskRequest(
            name: '$i.png',
            path: '$i.png',
            isImage: true,
            execute: (_, _) async {
              if (i == 6 && attempts++ == 0) return first.future;
              if (i == 11) return last.future;
              return UploadResult(
                shortUrl: 'upload://$i.png',
                originalFilename: '$i.png',
              );
            },
          ),
      ]);
      await tester.pumpAndSettle();
      final originalHeight = tester.getSize(strip).height;
      expect(originalHeight, 74);
      last.completeError(Exception('last'));
      await tester.pumpAndSettle();
      expect(find.text(l10n.editorUploads_failedImageCount(1)), findsOneWidget);
      first.completeError(Exception('first'));
      await tester.pumpAndSettle();
      expect(find.text(l10n.editorUploads_imageCount(12)), findsOneWidget);
      Finder tile(int index) => find.byWidgetPredicate(
        (widget) => widget is UploadGridTile && widget.task.id == ids[index],
      );
      expect(tile(6).hitTestable(), findsNothing);
      await tester.tap(find.text(l10n.editorUploads_failedImageCount(2)));
      await tester.pump();
      if (!reduced) await tester.pumpAndSettle();
      expect(tile(6).hitTestable(), findsOneWidget);
      await tester.tap(tile(6));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(uploads.tasks[6].phase, UploadTaskPhase.succeeded);
      await tester.tap(find.text(l10n.editorUploads_failedImageCount(1)));
      await tester.pumpAndSettle();
      expect(tile(11).hitTestable(), findsOneWidget);
      await tester.tap(
        find.descendant(of: tile(11), matching: find.byType(FluxIconButton)),
      );
      await tester.pumpAndSettle();
      expect(uploads.tasks, hasLength(11));
      expect(uploads.hasPending, isFalse);
      expect(find.text(l10n.editorUploads_failedImageCount(1)), findsNothing);
      expect(tester.getSize(strip).height, originalHeight);
      expect(tester.takeException(), isNull);
    });
  }
}
