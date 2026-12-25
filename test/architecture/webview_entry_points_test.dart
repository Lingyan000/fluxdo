import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:flutter_test/flutter_test.dart';

const _surface = 'lib/widgets/browser/app_webview.dart';
const _background = 'lib/services/webview/background_webview.dart';
const _tabs = 'lib/services/browser_tabs.dart';

/// 仅检查 Dart 代码中的创建入口，忽略日志、脚本和注释里的示例。
List<String> _violations(String path, String source) {
  final parsed = parseString(content: source, throwIfDiagnostics: false);
  final violations = <String>[];
  for (var token = parsed.unit.beginToken; !token.isEof; token = token.next!) {
    final next = token.next;
    final constructor =
        next?.lexeme == '(' ||
        (next?.lexeme == '.' &&
            (next?.next?.lexeme == 'new' || next?.next?.next?.lexeme == '('));
    final owner = switch (token.lexeme) {
      'WebView' when constructor => _surface,
      'WebViewConfig' when constructor && path != _surface => _background,
      'WebViewPlatform' when path != _tabs => _background,
      'WebViewKeepAlive' when constructor => _tabs,
      'acquireWebView' when next?.lexeme == '(' && path != _tabs => _surface,
      _ => null,
    };
    if (owner == null || owner == path) continue;
    final line = parsed.lineInfo.getLocation(token.offset).lineNumber;
    violations.add('$path:$line 请通过 $owner 管理网页');
  }
  return violations;
}

void main() {
  test('识别带前缀的构造调用，忽略注释、文案和控制器类型', () {
    expect(
      _violations('page.dart', '''
void build() {
  // WebView();
  print('WebViewPlatform.instance.background()');
  WebView? field;
  plugin.WebView();
  WebViewPlatform.instance.background(config);
  plugin.WebViewConfig();
  WebViewKeepAlive();
}
'''),
      hasLength(4),
    );
  });

  test('网页创建、保活和释放只能经过公共入口', () {
    final violations = <String>[];
    final files = Directory('lib').listSync(recursive: true).whereType<File>();
    for (final file in files) {
      final path = file.path.replaceAll(r'\', '/');
      if (!path.endsWith('.dart') || path.endsWith('.g.dart')) continue;
      final source = file.readAsStringSync();
      if (!source.contains('WebView')) {
        continue;
      }
      violations.addAll(_violations(path, source));
    }
    expect(violations, isEmpty);
  });
}
