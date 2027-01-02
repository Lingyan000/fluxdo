import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/providers/topic_list/filter_provider.dart';
import 'package:fluxdo/widgets/topic/topic_list_update_banner.dart';

void main() {
  testWidgets('桌面更新按钮保留筛选提示与完整计数，加载时不改变宽度或重复提交', (tester) async {
    var taps = 0;
    Future<void> pump(
      int count, {
      TopicListFilter filter = TopicListFilter.latest,
      bool newNewView = false,
      bool loading = false,
      double maxWidth = double.infinity,
    }) => tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          theme: FluxThemeData.standard(density: FluxDensity.compact),
          home: MediaQuery(
            data: const MediaQueryData(
              textScaler: TextScaler.linear(2),
              disableAnimations: true,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: TopicListUpdateButton(
                  count: count,
                  filter: filter,
                  newNewView: newNewView,
                  loading: loading,
                  onTap: () => taps++,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final button = find.byType(TopicListUpdateButton);
    void checkLabel(String label, {bool enabled = true}) {
      expect(
        tester.widget<FluxTooltip>(find.byType(FluxTooltip)).message,
        label,
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel(label)),
        isSemantics(isButton: true, isEnabled: enabled, hasTapAction: enabled),
      );
    }

    await pump(28);
    final l10n = tester.element(button).l10n;
    final size = tester.getSize(button);
    expect(
      tester.widget<FluxButton>(find.byType(FluxButton)).variant,
      FluxButtonVariant.plain,
    );
    expect(find.text(l10n.topics_updateCount('28')), findsOneWidget);
    checkLabel(l10n.topics_viewNewTopics(28));
    await tester.tap(button);
    expect(taps, 1);

    await pump(28, loading: true);
    expect(tester.getSize(button), size);
    expect(find.byType(FluxCircularProgress), findsOneWidget);
    checkLabel(l10n.topics_viewNewTopics(28), enabled: false);
    await tester.tap(button);
    expect(taps, 1);

    await pump(0, loading: true);
    checkLabel(l10n.common_loading, enabled: false);
    await pump(123, filter: TopicListFilter.unread);
    expect(find.text(l10n.topics_updateCount('99+')), findsOneWidget);
    await pump(
      123,
      filter: TopicListFilter.unread,
      maxWidth: FluxSpacing.touchTarget,
    );
    expect(tester.getSize(button).width, FluxSpacing.touchTarget);
    expect(find.text('99+'), findsOneWidget);
    checkLabel(l10n.topics_viewUnreadTopics(123));
    await pump(1, filter: TopicListFilter.newTopics);
    checkLabel(l10n.topics_viewNewOnlyTopics(1));
    await pump(1, filter: TopicListFilter.newTopics, newNewView: true);
    checkLabel(l10n.topics_viewNewTopics(1));
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(375, 812), const Size(812, 375)]) {
    for (final brightness in Brightness.values) {
      testWidgets('更新横幅 $size $brightness 保持原有加载态，禁止重复点击', (tester) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        var taps = 0;
        Future<void> pump(bool loading) => tester.pumpWidget(
          TranslationProvider(
            child: AppWindow(
              theme: FluxThemeData.standard(
                colorScheme: buildSeedPalette(
                  seedColor: FluxSwatches.blue,
                  brightness: brightness,
                ),
              ),
              home: MediaQuery(
                data: MediaQueryData(size: size, disableAnimations: true),
                child: FluxScaffold(
                  body: Padding(
                    padding: const EdgeInsets.all(12),
                    child: ListView(
                      children: [
                        TopicListUpdateBanner(
                          count: 123,
                          filter: TopicListFilter.newTopics,
                          newNewView: true,
                          loading: loading,
                          onTap: () => taps++,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await pump(false);
        expect(tester.takeException(), isNull);
        final rect = tester.getRect(find.byType(TopicListUpdateBanner));
        expect(rect.width, lessThanOrEqualTo(size.width));
        await tester.tap(find.byType(TopicListUpdateBanner));
        expect(taps, 1);
        await pump(true);
        expect(find.byType(FluxCircularProgress), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(TopicListUpdateBanner),
            matching: find.byType(Text),
          ),
          findsNothing,
        );
        await tester.tap(find.byType(TopicListUpdateBanner));
        expect(taps, 1);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
