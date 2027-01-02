import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/utils/emoji_shortcodes.dart';
import 'package:fluxdo/widgets/post/post_boost/boost_input.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../helpers/app_icon_finder.dart';

void main() {
  Future<_BoostInputTestHostState> pumpHost(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          emojiGroupsProvider.overrideWith(
            (ref) => Stream.value(const <String, List<Emoji>>{}),
          ),
        ],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: const _BoostInputTestHost(),
          ),
        ),
      ),
    );

    return tester.state<_BoostInputTestHostState>(
      find.byType(_BoostInputTestHost),
    );
  }

  Future<BoostInputResult?> openSheetAndSubmit(
    WidgetTester tester,
    String text,
  ) async {
    final hostState = await pumpHost(tester);
    final resultFuture = hostState.openSheet();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    await tester.enterText(find.byType(FluxTextField), text);
    await tester.pump();
    if (visibleLengthWithEmojiShortcodes(text) > 16) {
      await tester.tap(find.text(S.current.boost_convertToReply));
    } else {
      await tester.tap(findAppIconButton(AppIcons.boost));
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    return resultFuture;
  }

  testWidgets('窄屏输入到第十二个可见字符再计数，切换回复时编辑器和选区保留', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 680);
    addTearDown(tester.view.reset);
    final host = await pumpHost(tester);
    final result = host.openSheet();
    await tester.pumpAndSettle();
    final field = find.byType(FluxTextField);
    final editor = find.byType(EditableText);
    final original = tester.state<EditableTextState>(editor);
    final rocket = findAppIconButton(AppIcons.boost);
    expect(find.text(S.current.boost_inputHint), findsOneWidget);
    expect(find.text('0/16'), findsNothing);
    expect(tester.widget<FluxIconButton>(rocket).onPressed, isNull);
    expect(tester.getSize(rocket), const Size.square(44));
    expect(tester.getSize(find.byType(FluxInputShell)).height, 44);

    Future<void> type(String value) async {
      await tester.enterText(field, value);
      await tester.pump();
      expect(tester.state<EditableTextState>(editor), same(original));
      expect(original.widget.controller.selection.extentOffset, value.length);
    }

    await type('1234567890:smile:');
    expect(find.text('11/16'), findsNothing);
    expect(tester.widget<FluxIconButton>(rocket).onPressed, isNotNull);
    await type('12345678901:smile:');
    expect(find.text('12/16'), findsOneWidget);
    await type('1234567890123456');
    expect(find.text('16/16'), findsOneWidget);
    await type('12345678901234567');
    expect(rocket, findsNothing);
    expect(find.text('17/16'), findsNothing);
    expect(find.text(S.current.boost_convertToReply), findsOneWidget);
    await type('1234567890123456');
    await tester.tap(rocket);
    await tester.pumpAndSettle();
    expect(await result, isA<BoostInputBoostResult>());
  });

  testWidgets('楼层不能回复时超长文字留在原处，键盘提交也不会关闭', (tester) async {
    final host = await pumpHost(tester);
    final result = host.openSheet(canReply: false);
    await tester.pumpAndSettle();
    final field = find.byType(FluxTextField);
    const value = '12345678901234567';
    await tester.enterText(field, value);
    await tester.pump();
    expect(find.text('17/16'), findsOneWidget);
    expect(find.text(S.current.boost_convertToReply), findsNothing);
    final rocket = findAppIconButton(AppIcons.boost);
    expect(tester.widget<FluxIconButton>(rocket).onPressed, isNull);
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pumpAndSettle();
    expect(tester.widget<FluxTextField>(field).controller!.text, value);
    await tester.enterText(field, '可以了');
    await tester.pump();
    await tester.tap(rocket);
    await tester.pumpAndSettle();
    expect((await result)?.raw, '可以了');
  });

  testWidgets('16 个可见字符返回 Boost 结果', (tester) async {
    const text = '1234567890123456';
    expect(visibleLengthWithEmojiShortcodes(text), 16);

    final result = await openSheetAndSubmit(tester, text);

    expect(result, isA<BoostInputBoostResult>());
    expect(result?.raw, text);
  });

  testWidgets('17 个可见字符返回回复结果', (tester) async {
    const text = '12345678901234567';
    expect(visibleLengthWithEmojiShortcodes(text), 17);

    final result = await openSheetAndSubmit(tester, text);

    expect(result, isA<BoostInputReplyResult>());
    expect(result?.raw, text);
  });

  testWidgets('emoji shortcode 按可见长度决定提交类型', (tester) async {
    final result = await openSheetAndSubmit(tester, ':smile::heart::thumbsup:');

    expect(result, isA<BoostInputBoostResult>());
    expect(result?.raw, ':smile::heart::thumbsup:');
  });
}

class _BoostInputTestHost extends StatefulWidget {
  const _BoostInputTestHost();

  @override
  State<_BoostInputTestHost> createState() => _BoostInputTestHostState();
}

class _BoostInputTestHostState extends State<_BoostInputTestHost> {
  Future<BoostInputResult?> openSheet({bool canReply = true}) =>
      showBoostInputSheet(context, canReply: canReply);

  @override
  Widget build(BuildContext context) {
    return const FluxScaffold(body: SizedBox.expand());
  }
}
