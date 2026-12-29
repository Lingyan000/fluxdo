import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_tools_anchor.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_tools_panel.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;

void main() {
  testWidgets('工具分组通过 headingLevel 暴露移动端标题语义', (tester) async {
    final semantics = tester.ensureSemantics();
    final anchor = ComposerToolsAnchor()
      ..actions = [
        ComposerToolAction(
          id: 'bold',
          label: '加粗',
          icon: const Icon(Symbols.format_bold),
          run: () {},
        ),
      ];
    addTearDown(anchor.dispose);
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          home: FluxScaffold(
            body: ComposerExpandedTools(anchor: anchor),
          ),
        ),
      ),
    );
    final heading = find.byKey(const ValueKey('composer-tools-group-format'));
    expect(heading, findsOneWidget);
    expect(tester.getSemantics(heading).getSemanticsData().headingLevel, 2);
    semantics.dispose();
  });

  test('背景采样仅在旧版 GLES 纹理约定下翻转', () {
    // 源码契约测试不能代替 GLES 真机像素验证。
    const guard =
        '#if defined(IMPELLER_TARGET_OPENGLES) && '
        '!defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)';
    const path = 'packages/flux_ui/shaders/bar_variable_blur.frag';
    final shader = File(path).readAsStringSync();
    expect(shader, contains(guard), reason: path);
    expect(shader, isNot(contains('#ifdef IMPELLER_TARGET_OPENGLES')));
  });
}
