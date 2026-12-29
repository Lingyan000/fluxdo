import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('选择内容只汇报操作，展示和导航留给宿主', () {
    final views =
        [
              Directory('lib'),
              Directory('packages/flux_ui/lib'),
              Directory('packages/common_ui/lib'),
            ]
            .expand(
              (root) => root.listSync(recursive: true, followLinks: false),
            )
            .whereType<File>()
            .where(
              (file) =>
                  file.path.endsWith('_selection_view.dart') ||
                  file.path.endsWith('_picker_view.dart'),
            );

    final host = RegExp(
      r'^(?:embedded|Navigator\w*|\w*SheetNavigator|PopScope|ModalRoute|'
      r'\w*PageRoute|\w*Dialog|\w*Sheet|\w*SheetScaffold|\w*SheetHeader|'
      r'SafeArea|viewInsets|viewInsetsOf|navigatorKey|ToastService)$',
    );
    final violations = <String>[];
    expect(views, isNotEmpty);
    for (final file in views) {
      // 按 Dart 词法单元检查，避免把注释、文案或多行调用误判成代码。
      final parsed = parseString(content: file.readAsStringSync());
      for (
        var token = parsed.unit.beginToken;
        !token.isEof;
        token = token.next!
      ) {
        // S.current 也通过全局导航器取上下文。
        final globalLabels =
            token.lexeme == 'S' &&
            token.next?.lexeme == '.' &&
            token.next?.next?.lexeme == 'current';
        if (!globalLabels && !host.hasMatch(token.lexeme)) continue;
        final line = parsed.lineInfo.getLocation(token.offset).lineNumber;
        violations.add('${file.path}:$line ${token.lexeme}');
      }
    }
    expect(violations, isEmpty, reason: '选择内容通过回调传值。路由、弹层外壳、安全区和键盘避让由宿主处理。');
  });
}
