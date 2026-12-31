import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/mention_user.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_autocomplete_coordinator.dart';
import 'package:fluxdo/widgets/mention/mention_autocomplete.dart';
import 'package:fluxdo/widgets/mention/mention_candidate_list.dart';
import 'package:fluxdo_render/editor.dart';

const _delay = Duration(milliseconds: 30);

MentionSearchResult _result(String username) => MentionSearchResult(
  users: [MentionUser(username: username)],
  groups: const [],
);

Widget _host(Widget child) => TranslationProvider(
  child: AppWindow(
    navigatorKey: navigatorKey,
    locale: const Locale('zh'),
    supportedLocales: AppLocaleUtils.supportedLocales,
    home: FluxScaffold(body: Center(child: child)),
  ),
);

Future<TextEditingController> _pumpEditor(
  WidgetTester tester,
  MentionDataSource source,
) async {
  final controller = TextEditingController();
  final focus = FocusNode();
  addTearDown(controller.dispose);
  addTearDown(focus.dispose);
  await tester.pumpWidget(
    _host(
      SizedBox(
        width: 360,
        child: MentionAutocomplete(
          controller: controller,
          focusNode: focus,
          debounceMs: _delay.inMilliseconds,
          dataSource: source,
          child: FluxTextField(
            controller: controller,
            focusNode: focus,
            maxLines: 3,
          ),
        ),
      ),
    ),
  );
  return controller;
}

void main() {
  final field = find.byType(FluxTextField);

  testWidgets('换词立即废弃旧项，防抖和等待响应时都不能插入上次提及', (tester) async {
    final next = Completer<MentionSearchResult>();
    final controller = await _pumpEditor(
      tester,
      (term) async => term == 'a' ? _result('alice') : next.future,
    );
    await tester.enterText(field, '@a');
    await tester.pump(_delay);
    await tester.pumpAndSettle();
    final previous = tester.widget<FluxPressable>(
      find
          .ancestor(
            of: find.text('@alice'),
            matching: find.byType(FluxPressable),
          )
          .first,
    );

    // 指针按下后换词，旧行可能尚未来得及从上一帧中移除。
    controller.value = const TextEditingValue(
      text: '@alex',
      selection: TextSelection.collapsed(offset: 5),
    );
    previous.onTap!();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    expect(controller.text, '@alex');
    await tester.pump();
    expect(find.byType(MentionCandidateList), findsNothing);
    await tester.pump(_delay);
    previous.onTap!();
    expect(controller.text, '@alex');
    expect(find.text('@alice'), findsNothing);
    next.complete(_result('alexander'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    expect(controller.text, '@alexander ');
  });

  testWidgets('同词重入忽略上次成功和失败，移动光标撤销当前候选', (tester) async {
    final old = Completer<MentionSearchResult>();
    final other = Completer<MentionSearchResult>();
    final calls = <String>[];
    final controller = await _pumpEditor(tester, (term) async {
      calls.add(term);
      if (calls.length == 1) return old.future;
      if (calls.length == 2) return other.future;
      return _result('alex');
    });
    for (final text in ['@a', '@al', '@a']) {
      await tester.enterText(field, text);
      await tester.pump(_delay);
    }
    await tester.pumpAndSettle();
    expect(calls, ['a', 'al', 'a']);
    expect(find.text('@alex'), findsOneWidget);
    old.complete(_result('alice'));
    other.completeError(StateError('断网'));
    await tester.pumpAndSettle();
    expect(find.text('@alex'), findsOneWidget);
    expect(find.text('@alice'), findsNothing);
    controller.selection = const TextSelection.collapsed(offset: 1);
    await tester.pump();
    expect(find.byType(MentionCandidateList), findsNothing);
  });

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    testWidgets('提及失败按下重试时保留焦点，重试无结果后 Esc 关闭 $kind', (tester) async {
      final calls = <String>[];
      final controller = await _pumpEditor(tester, (term) async {
        calls.add(term);
        if (calls.length == 1) throw StateError('断网');
        return const MentionSearchResult(users: [], groups: []);
      });
      await tester.enterText(field, '@a');
      await tester.pump(_delay);
      await tester.pumpAndSettle();
      expect(find.text(S.current.mention_noUserFound), findsNothing);
      final retry = find.text(S.current.common_loadFailedTapRetry);
      final focus = tester.widget<FluxTextField>(field).focusNode!;
      final gesture = await tester.startGesture(
        tester.getCenter(retry),
        kind: kind,
      );
      await tester.pump();
      expect(focus.hasFocus, isTrue);
      expect(retry, findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isTrue);
      expect(calls, ['a', 'a']);
      expect(controller.text, '@a');
      expect(find.text(S.current.mention_noUserFound), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.text(S.current.mention_noUserFound), findsNothing);
    });
  }

  testWidgets('富文本换词后软键盘回车不误选，提及失败可以重试', (tester) async {
    final state = EditorState.fromTexts(const ['']);
    addTearDown(state.dispose);
    final calls = <String>[];
    final coordinator = ComposerAutocompleteCoordinator(
      editor: () => state,
      session: () => null,
      contentActions: FluxdoEditorContentActions(),
      sessionEpoch: () => 1,
      isSessionLive: (_, _) => true,
      isMounted: () => true,
      resumeEditing: () {},
      mentionDataSource: () => (term) async {
        calls.add(term);
        if (calls.length == 2) throw StateError('断网');
        return _result(calls.length == 1 ? 'alice' : 'alex');
      },
      hashtagDataSource: () =>
          (_) async => const [],
      blockCommands: () => const [],
      onInsertEmoji: (_) {},
      onOpenEmojiPanelWithQuery: (_) {},
      mentionDebounce: _delay,
    );
    addTearDown(coordinator.dispose);
    const key = ValueKey('editor');
    await tester.pumpWidget(_host(const SizedBox.expand(key: key)));
    final context = tester.element(find.byKey(key));
    coordinator.refreshAnchors(const Rect.fromLTWH(40, 120, 2, 20));
    state.updateSelection(
      EditorSelection.collapsed(
        EditorPosition(blockId: state.blocks.first.id, offset: 0),
      ),
    );
    state.insertText('@a');
    coordinator.updateOnDocChanged(context, state);
    await tester.pump(_delay);
    await tester.pump();
    expect(coordinator.mentionCandidates.single.mentionName, 'alice');
    state.insertText('lex');
    coordinator.updateOnDocChanged(context, state);
    expect(coordinator.mentionCandidates, isEmpty);
    expect(coordinator.handleImeNewline(state), isFalse);
    await tester.pump(_delay);
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.current.common_loadFailedTapRetry));
    await tester.pumpAndSettle();
    expect(calls, ['a', 'alex', 'alex']);
    expect(coordinator.mentionCandidates.single.mentionName, 'alex');
    expect(coordinator.handleImeNewline(state), isTrue);
    await tester.pump();
    expect(coordinator.isMentionShowing, isFalse);
  });
}
