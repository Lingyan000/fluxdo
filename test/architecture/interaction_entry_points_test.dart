import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('应用路由与弹窗使用统一手势入口', () {
    // Guard the application boundary. Framework subclasses belong in common_ui;
    // application PopupRoutes explicitly integrate InterruptibleRoute instead.
    final rawEntry = RegExp(
      r'\b(MaterialPageRoute|CupertinoPageRoute|PageRouteBuilder|DialogRoute|'
      r'RawDialogRoute|ModalBottomSheetRoute|showDialog|showGeneralDialog|'
      r'showModalBottomSheet|DraggableScrollableSheet)\s*(?:<[^;{}()]*>)?\s*\(',
    );
    final comments = RegExp(r'//[^\n]*|/\*[\s\S]*?\*/');
    final violations = <String>[];
    final sources = [
      Directory('lib'),
      Directory('packages/ai_model_manager/lib'),
    ];
    for (final file
        in sources
            .expand((dir) => dir.listSync(recursive: true))
            .whereType<File>()) {
      if (!file.path.endsWith('.dart') || file.path.endsWith('.g.dart')) {
        continue;
      }
      final source = file.readAsStringSync().replaceAllMapped(
        comments,
        (match) => '\n' * '\n'.allMatches(match[0]!).length,
      );
      for (final match in rawEntry.allMatches(source)) {
        final line =
            '\n'.allMatches(source.substring(0, match.start)).length + 1;
        violations.add('${file.path}:$line ${match[1]}');
      }
    }
    expect(
      violations,
      isEmpty,
      reason:
          '使用 InteractionPageRoute / InteractionPageRouteBuilder / '
          'showInteractionDialog 或 showAppDialog / showAppBottomSheet。'
          '可变高度面板使用 FluxResizableSheet 或 AppBottomSheet.showDraggable，'
          '由同一层处理键盘、拖动和关闭。',
    );
  });
}
