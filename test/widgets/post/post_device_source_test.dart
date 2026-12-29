import '../../helpers/flux_button_finder.dart';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/widgets/post/post_item/widgets/post_action_bar.dart';
import 'package:fluxdo/widgets/post/post_item/widgets/post_footer_section/post_footer_section.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/widgets/post/post_item/widgets/post_device_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late SharedPreferences preferences;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    LocaleSettings.setLocale(AppLocale.zh);
  });

  Widget app({
    Widget? child,
    String? device = 'iPhone 17 Pro Max',
    double width = 320,
    double scale = 1,
    Brightness brightness = Brightness.light,
  }) => ProviderScope(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      currentUserProvider.overrideWith(_GuestUser.new),
    ],
    child: TranslationProvider(
      child: AppWindow(
        theme: FluxThemeData.standard(
          colorScheme: buildSeedPalette(
            seedColor: FluxSwatches.blue,
            brightness: brightness,
          ),
        ),
        locale: const Locale('zh'),
        supportedLocales: AppLocaleUtils.supportedLocales,
        home: FluxScaffold(
          body: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Center(
              child: SizedBox(
                width: width,
                child: child ?? PostDeviceSource(deviceName: device),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  testWidgets('缺少或空白型号不占空间', (tester) async {
    for (final device in <String?>[null, '', '   ']) {
      await tester.pumpWidget(app(device: device));
      expect(findFluxButton(FluxButtonVariant.plain), findsNothing);
      expect(tester.getSize(find.byType(PostDeviceSource)).height, 0);
    }
  });

  testWidgets('长型号在窄屏和大字号下单行省略，保留完整可访问文本', (tester) async {
    final device = List.filled(12, 'iPhone 17 Pro Max').join(' ');
    final semantics = tester.ensureSemantics();
    for (final brightness in Brightness.values) {
      for (final scale in [1.0, 2.5]) {
        await tester.pumpWidget(
          app(device: device, width: 120, scale: scale, brightness: brightness),
        );
        final text = tester.widget<Text>(find.text('来自 $device'));
        expect(text.maxLines, 1);
        expect(text.overflow, TextOverflow.ellipsis);
        expect(
          tester.getSize(findFluxButton(FluxButtonVariant.plain)).width,
          lessThanOrEqualTo(120),
        );
        expect(
          tester.getSize(findFluxButton(FluxButtonVariant.plain)).height,
          greaterThanOrEqualTo(32),
        );
        final buttonRect = tester.getRect(
          findFluxButton(FluxButtonVariant.plain),
        );
        final textRect = tester.getRect(find.text('来自 $device'));
        final sourceRect = tester.getRect(find.byType(PostDeviceSource));
        expect(textRect.left, closeTo(sourceRect.left, 0.01));
        if (scale == 1) {
          expect(buttonRect.height, lessThan(44));
        }
        expect(find.bySemanticsLabel('来自 $device'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    }
    semantics.dispose();
  });

  testWidgets('按住仅淡化文字，取消后恢复且不改变对齐位置', (tester) async {
    for (final brightness in Brightness.values) {
      await tester.pumpWidget(app(brightness: brightness));
      final button = findFluxButton(FluxButtonVariant.plain);
      final label = find.text('来自 iPhone 17 Pro Max');
      final before = tester.getRect(label);
      final opacity = find.descendant(
        of: find.byType(PostDeviceSource),
        matching: find.byType(AnimatedOpacity),
      );
      expect(tester.widget<AnimatedOpacity>(opacity).opacity, 1);
      final gesture = await tester.startGesture(tester.getCenter(button));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.widget<AnimatedOpacity>(opacity).opacity, 0.55);
      expect(tester.getRect(label), before);
      final style = tester.widget<FluxButton>(button).style!;
      expect(
        style.overlayColor!.resolve({WidgetState.pressed}),
        FluxSwatches.transparent,
      );
      expect(
        style.backgroundColor!.resolve({WidgetState.pressed}),
        FluxSwatches.transparent,
      );
      // 检查实际绘制的反馈层，按住时只允许文字透明度发生变化。
      final layers = tester.widgetList<DecoratedBox>(
        find.descendant(of: button, matching: find.byType(DecoratedBox)),
      );
      final fills = layers
          .map((box) => box.decoration)
          .whereType<ShapeDecoration>();
      expect(fills, isNotEmpty);
      expect(
        fills.map((decoration) => decoration.color?.a ?? 0),
        everyElement(0),
      );
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(tester.widget<AnimatedOpacity>(opacity).opacity, 1);
      expect(tester.getRect(label), before);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('点击可查看并选择完整型号，关闭后回到帖子', (tester) async {
    final device = List.filled(12, 'iPhone 17 Pro Max').join(' ');
    await tester.pumpWidget(app(device: device, width: 120));
    await tester.tap(findFluxButton(FluxButtonVariant.plain));
    await tester.pumpAndSettle();
    expect(find.text('帖子来源'), findsOneWidget);
    expect(
      tester.widget<FluxSelectableText>(find.byType(FluxSelectableText)).data,
      '来自 $device',
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(FluxAlertDialog), findsNothing);
  });

  testWidgets('共用帖子底部在操作栏前显示来源，缺少来源时隐藏', (tester) async {
    for (final device in <String?>['iPhone 17 Pro Max', null]) {
      final post = Post.fromJson({
        'id': 1,
        'username': 'tester',
        'ios_device_name': device,
      });
      await tester.pumpWidget(
        app(
          child: PostFooterSection(
            post: post,
            topicId: 1,
            topicHasAcceptedAnswer: false,
            padding: EdgeInsets.zero,
            onReply: null,
            onEdit: null,
            onShareAsImage: null,
            onRefreshPost: null,
            onJumpToPost: null,
            onSolutionChanged: null,
          ),
        ),
      );
      if (device != null) {
        expect(find.byType(PostDeviceSource), findsOneWidget);
        expect(
          tester.getBottomLeft(find.byType(PostDeviceSource)).dy,
          lessThanOrEqualTo(tester.getTopLeft(find.byType(PostActionBar)).dy),
        );
      } else {
        expect(find.byType(PostDeviceSource), findsNothing);
      }
      expect(tester.takeException(), isNull);
    }
  });
}

class _GuestUser extends CurrentUserNotifier {
  @override
  User? build() => null;
}
