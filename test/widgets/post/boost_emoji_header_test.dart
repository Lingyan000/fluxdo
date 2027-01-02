import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/markdown_editor/emoji_keycap.dart';
import 'package:fluxdo/widgets/markdown_editor/emoji_picker.dart';
import 'package:fluxdo/widgets/markdown_editor/picker_interaction.dart';
import 'package:fluxdo/widgets/post/inline_emoji_panel.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_icon_finder.dart';

void main() {
  testWidgets('Boost 分类栏退格不随分类滚动，支持长按连删，滑出网格不会误删', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final groups = StreamController<Map<String, List<Emoji>>>();
    addTearDown(groups.close);
    var deletes = 0;
    final selected = <Emoji>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          emojiGroupsProvider.overrideWith((ref) => groups.stream),
        ],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            home: Center(
              child: MediaQuery(
                data: const MediaQueryData(
                  viewPadding: EdgeInsets.only(bottom: 24),
                ),
                child: SizedBox(
                  width: 320,
                  child: InlineEmojiPanel(
                    height: 304,
                    deleteInHeader: true,
                    onEmojiSelected: selected.add,
                    onDelete: () => deletes++,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final key = findAppIconButton(AppIcons.backspace);
    final center = tester.getCenter(key);
    await tester.tap(key);
    expect(deletes, 1);
    groups.add({
      for (var i = 0; i < 12; i++)
        'group$i': [
          Emoji(name: 'emoji$i', url: '/emoji/$i.png', group: 'group$i'),
        ],
    });
    await tester.pumpAndSettle();
    expect(
      tester.getBottomLeft(find.byType(InlineEmojiPanel)).dy -
          tester.getBottomLeft(find.byType(EmojiPicker)).dy,
      24,
    );
    expect(tester.getCenter(key), center);
    expect(
      center.dy,
      tester.getCenter(findAppIconButton(AppIcons.magnifier)).dy,
    );
    final tabs = find.byType(PickerTabButton);
    await tester.drag(tabs.first, const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(tabs.last.hitTestable(), findsOneWidget);
    expect(tester.getCenter(key), center);

    final hold = await tester.startGesture(center);
    await tester.pump(const Duration(milliseconds: 550));
    await tester.pump(const Duration(milliseconds: 200));
    await hold.up();
    final released = deletes;
    expect(released, greaterThan(2));
    await tester.pumpAndSettle();

    final preview = await tester.startGesture(
      tester.getCenter(find.byTooltip(':emoji0:')),
    );
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byType(EmojiKeycap), findsOneWidget);
    await preview.moveTo(center);
    await preview.up();
    await tester.pumpAndSettle();
    expect(selected, isEmpty);
    expect(deletes, released);
    expect(find.byType(EmojiKeycap), findsNothing);
  });
}
