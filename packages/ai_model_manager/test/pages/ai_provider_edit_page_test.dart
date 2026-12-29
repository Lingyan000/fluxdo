import 'package:app_icons/app_icons.dart';
import 'dart:convert';

import 'package:ai_model_manager/ai_model_manager.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FetchedModels extends Fake implements AiProviderApiService {
  @override
  Future<List<AiModel>> fetchModels(
    AiProviderType type,
    String baseUrl,
    String apiKey,
  ) async => const [AiModel(id: 'model-a'), AiModel(id: 'model-b')];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('模型分组半选后可全选和清空，折叠与勾选互不触发', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          aiSharedPreferencesProvider.overrideWithValue(prefs),
          aiProviderApiServiceProvider.overrideWithValue(_FetchedModels()),
        ],
        child: AppWindow(
          home: const AiProviderEditPage(
            provider: AiProvider(
              id: 'provider-1',
              name: 'Test Provider',
              type: AiProviderType.openai,
              baseUrl: 'https://example.com',
              models: [AiModel(id: 'model-a')],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FluxTextField).at(2), 'test-key');
    await tester.pump();
    await tester.tap(
      find.byWidgetPredicate((w) => w is AppIcon && w.icon == AppIcons.layers),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(AiL10n.current.fetchModels));
    await tester.pumpAndSettle();

    final group = find.bySemanticsLabel(
      'Other ${AiL10n.current.fetchModelsSelectAll}',
    );
    expect(tester.getSemantics(group), isSemantics(isCheckStateMixed: true));
    await tester.tap(group);
    await tester.pumpAndSettle();
    expect(tester.getSemantics(group), isSemantics(isChecked: true));
    expect(find.text('2/2'), findsOneWidget);
    expect(find.byType(FluxCheckbox), findsNWidgets(3));

    await tester.tap(find.text('Other'));
    await tester.pumpAndSettle();
    expect(find.byType(FluxCheckbox), findsOneWidget);
    expect(find.text('2/2'), findsOneWidget);
    await tester.tap(group);
    await tester.pumpAndSettle();
    expect(find.text('0/2'), findsOneWidget);
    expect(
      tester.getSemantics(group),
      isSemantics(isChecked: false, isCheckStateMixed: false),
    );
    expect(find.byType(FluxCheckbox), findsOneWidget);
  });

  testWidgets('models tab reorder callback persists duplicate model ids',
      (tester) async {
    final provider = AiProvider(
      id: 'provider-1',
      name: 'Test Provider',
      type: AiProviderType.openai,
      baseUrl: 'https://example.com',
      models: const [
        AiModel(id: 'duplicate', name: 'Model A'),
        AiModel(id: 'duplicate', name: 'Model B'),
        AiModel(id: 'model-c', name: 'Model C'),
      ],
    );

    SharedPreferences.setMockInitialValues({
      'ai_providers': jsonEncode([provider.toJson()]),
      '__secure_fallback__ai_provider_key_provider-1': 'test-key',
    });
    final prefs = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          aiSharedPreferencesProvider.overrideWithValue(prefs),
        ],
        child: AppWindow(
          home: AiProviderEditPage(provider: provider),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(FluxTextField).at(2), 'test-key');
    await tester.pump();

    await tester.tap(
      find.byWidgetPredicate((w) => w is AppIcon && w.icon == AppIcons.layers),
    );
    await tester.pumpAndSettle();

    final modelAFinder = find.text('Model A');
    final modelCFinder = find.text('Model C');
    expect(modelAFinder, findsOneWidget);
    expect(modelCFinder, findsOneWidget);
    expect(find.byType(ReorderableDelayedDragStartListener), findsNWidgets(3));

    final reorderableList =
        tester.widget<ReorderableList>(find.byType(ReorderableList));
    reorderableList.onReorderItem!(2, 0);
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(modelCFinder).dy,
      lessThan(tester.getTopLeft(modelAFinder).dy),
    );

    await tester.tap(find.text('保存'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    final saved = jsonDecode(prefs.getString('ai_providers')!) as List<dynamic>;
    final savedModels =
        (saved.single as Map<String, dynamic>)['models'] as List<dynamic>;
    expect(
      savedModels
          .map((model) => (model as Map<String, dynamic>)['name'])
          .toList(),
      ['Model C', 'Model A', 'Model B'],
    );
  });
}
