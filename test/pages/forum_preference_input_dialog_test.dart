import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/forum_preferences/preference_controls.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;

void main() {
  testWidgets('大字号下键盘弹出后可以滚动查看错误并保留输入重试', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 560);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: const FluxScaffold(body: SizedBox()),
        ),
      ),
    );
    final context = tester.element(find.byType(FluxScaffold));
    const error = '保存失败\n验证码已过期\n请重新申请验证码\n再试一次';
    final attempts = <String>[];
    final result = editPreferenceValue(
      context,
      title: '验证邮箱',
      help: '请填写发送至邮箱的验证码。',
      submit: (value) async {
        attempts.add(value);
        if (attempts.length == 1) throw Exception(error);
      },
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FluxTextField), '123456');
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pumpAndSettle();
    final save = find.text(context.l10n.common_save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(attempts, ['123456']);
    expect(find.text('123456'), findsOneWidget);
    expect(find.text(error), findsOneWidget);
    final saveRect = tester.getRect(save);
    expect(
      saveRect.bottom,
      lessThanOrEqualTo(
        tester.view.physicalSize.height - tester.view.viewInsets.bottom,
      ),
    );
    await tester.ensureVisible(find.text(error));
    await tester.pumpAndSettle();
    expect(tester.getRect(save), saveRect);
    expect(
      tester.getBottomLeft(find.text(error)).dy,
      lessThanOrEqualTo(saveRect.top),
    );
    expect(save.hitTestable(), findsOneWidget);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(attempts, ['123456', '123456']);
    expect(await result, isTrue);
  });
}
