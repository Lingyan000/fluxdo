import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/utils/discourse_url_parser.dart';
import 'package:fluxdo/utils/fluxdo_render_callbacks.dart';
import 'package:fluxdo/utils/hashtag_handlers.dart';

const _cookedWithUnencodedAndEncodedTags = '''
<h4>本帖使用社区开源推广，符合推广要求。我申明并遵循社区要求的以下内容：</h4>
<ul>
<li><strong>我的帖子已经打上 <a class="hashtag-cooked" href="https://linux.do/tag/开源推广" data-type="tag" data-slug="开源推广" data-id="开源推广"><span class="hashtag-icon-placeholder"><svg class="fa d-icon d-icon-square-full svg-icon svg-node"><use href="#square-full"></use></svg></span><span>开源推广</span></a> 标签：</strong> 是 / 否</li>
<li><strong>我的帖子已经打上 <a class="hashtag-cooked" href="https://linux.do/tag/%E5%85%AC%E7%9B%8A%E6%8E%A8%E5%B9%BF" data-type="tag" data-slug="公益推广" data-id="公益推广"><span class="hashtag-icon-placeholder"><svg class="fa d-icon d-icon-square-full svg-icon svg-node"><use href="#square-full"></use></svg></span><span>公益推广</span></a> 标签：</strong> 是 / 否</li>
</ul>
''';

void main() {
  test('DiscourseUrlParser.parseTag 兼容未编码中文、百分号编码与畸形 %', () {
    expect(
      DiscourseUrlParser.parseTag('https://linux.do/tag/开源推广'),
      '开源推广',
    );
    expect(
      DiscourseUrlParser.parseTag(
        'https://linux.do/tag/%E5%BC%80%E6%BA%90%E6%8E%A8%E5%B9%BF',
      ),
      '开源推广',
    );
    expect(
      DiscourseUrlParser.parseTag('https://linux.do/tag/100%优惠'),
      '100%优惠',
    );
  });

  testWidgets('预览渲染中文标签药丸（含未编码与已编码 href）不抛异常且不出 ErrorWidget', (
    tester,
  ) async {
    installHashtagHandlers();

    await tester.pumpWidget(
      ProviderScope(
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            theme: FluxThemeData.standard(brightness: Brightness.dark, ),
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: FluxScaffold(
              body: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Builder(
                      builder: (context) => FluxdoRenderCallbacks.generic(
                        heroTagNamespace: 'markdown_preview',
                      ).render(
                        cookedHtml: _cookedWithUnencodedAndEncodedTags,
                        baseTextStyle: FluxTheme.of(
                          context,
                        ).textTheme.bodyMedium?.copyWith(height: 1.5),
                        selectionEnabled: false,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(ErrorWidget), findsNothing);
    expect(find.text('开源推广'), findsOneWidget);
    expect(find.text('公益推广'), findsOneWidget);
  });
}
