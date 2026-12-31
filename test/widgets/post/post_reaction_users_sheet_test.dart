import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/widgets/post/post_item/widgets/post_reaction_users_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('回应列表没有分组时，标题下显示完整空态且不出现筛选栏', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final dio = DiscourseService().dio;
    final mock = InterceptorsWrapper(
      onRequest: (options, handler) => handler.resolve(
        Response(requestOptions: options, data: {'reaction_users': <Object>[]}),
      ),
    );
    dio.interceptors.insert(0, mock);
    addTearDown(() => dio.interceptors.remove(mock));
    await tester.pumpWidget(
      TranslationProvider(
        child: const AppWindow(
          home: Align(
            alignment: Alignment.bottomCenter,
            child: PostReactionUsersSheet(postId: 1),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final l = tester.element(find.byType(PostReactionUsersSheet)).l10n;
    final art = find.byType(AppStateIllustration);
    expect(find.text(l.post_noReactions), findsOneWidget);
    expect(find.text(l.common_all), findsNothing);
    expect(find.byType(FluxSpinner), findsNothing);
    expect(art, findsOneWidget);
    expect(
      tester.getTopLeft(art).dy,
      greaterThan(tester.getBottomLeft(find.text(l.post_reactions)).dy),
    );
    expect(tester.takeException(), isNull);
  });
}
