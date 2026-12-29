import '../../helpers/flux_button_finder.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/ech_settings_card.dart';
import 'package:fluxdo/services/network/doh/ech_dns_policy.dart';

Widget host(Widget child, {bool dark = false, double scale = 1}) =>
    TranslationProvider(
      child: AppWindow(
        theme: FluxThemeData.standard(brightness: dark ? Brightness.dark : Brightness.light),
        locale: const Locale('zh'),
        supportedLocales: AppLocaleUtils.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: FluxScaffold(body: child),
      ),
    );

void main() {
  testWidgets('关闭公共入口后隐藏域名管理，保留 ECH 配置服务器和自定义规则', (tester) async {
    var policy = const EchDnsPolicy(customDomains: ['example.com']);
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (context, setState) {
            return EchSettingsCard(
              policy: policy,
              serverSelector: const FluxListRow(title: Text('ECH 配置服务器')),
              onChanged: (value) => setState(() => policy = value),
            );
          },
        ),
      ),
    );
    expect(find.text('适用域名'), findsOneWidget);
    final l10n = tester.element(find.byType(EchSettingsCard)).l10n;
    final toggle = find.text(l10n.dohDetail_publicEch);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('适用域名'), findsNothing);
    expect(find.text('ECH 配置服务器'), findsOneWidget);
    expect(policy.customDomains, ['example.com']);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('适用域名'), findsOneWidget);
  });

  testWidgets('完整弹层流程支持添加、编辑和保存，取消不应用草稿', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var policy = const EchDnsPolicy();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: host(
          StatefulBuilder(
            builder: (context, setState) => EchSettingsCard(
              policy: policy,
              serverSelector: const FluxListRow(title: Text('ECH 配置服务器')),
              onChanged: (value) => setState(() => policy = value),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('适用域名'));
    await tester.pumpAndSettle();
    // 可拖动面板的底部操作栏固定，先把列表里的添加按钮滚入可点击区域。
    await tester.ensureVisible(find.text('添加'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FluxTextFormField), 'example.com');
    await tester.tap(findFluxButton(FluxButtonVariant.filled, '保存').last);
    await tester.pumpAndSettle();
    expect(policy.customDomains, isEmpty);
    await tester.ensureVisible(find.text('example.com'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('example.com'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FluxTextFormField), 'images.example.net');
    await tester.tap(findFluxButton(FluxButtonVariant.filled, '保存').last);
    await tester.pumpAndSettle();
    await tester.tap(findFluxButton(FluxButtonVariant.filled, '保存'));
    await tester.pumpAndSettle();
    expect(policy.customDomains, ['images.example.net']);
    expect(find.byType(EchDomainsEditor), findsNothing);

    await tester.tap(find.text('适用域名'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byTooltip('删除'),
      100,
      scrollable: find.descendant(
        of: find.byType(EchDomainsEditor),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删除'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(policy.customDomains, ['images.example.net']);
  });

  testWidgets(
    '桌面 ECH 域名在列表内校验、新增与改名，整组保存后才应用',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 850));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      List<String>? saved;
      await tester.pumpWidget(
        host(
          EchDomainsEditor(
            initialDomains: const [],
            onSave: (value) => saved = value,
          ),
        ),
      );
      final editor = find.byType(FluxInlineTextEditor);
      final input = find.byType(EditableText);
      await tester.tap(find.text('添加'));
      await tester.pumpAndSettle();
      expect(editor, findsOneWidget);
      expect(find.byType(EchDomainDialog), findsNothing);
      final add = find.descendant(of: editor, matching: find.text('添加'));
      await tester.enterText(input, 'cdn.linux.do');
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(find.text('该域名已被现有规则覆盖'), findsOneWidget);
      await tester.enterText(input, ' ExAmple.net. ');
      await tester.pumpAndSettle();
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(saved, isNull);
      await tester.tap(find.text('example.net'));
      await tester.pumpAndSettle();
      await tester.enterText(input, 'images.example.net');
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(saved, isNull);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(saved, ['images.example.net']);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets('删除暂存到保存时才应用，内置域名不可删除', (tester) async {
    List<String>? saved;
    await tester.pumpWidget(
      host(
        EchDomainsEditor(
          initialDomains: const ['example.com'],
          onSave: (domains) => saved = domains,
        ),
      ),
    );
    expect(find.text('linux.do'), findsOneWidget);
    expect(find.text('ldstatic.com'), findsOneWidget);
    final l10n = tester.element(find.byType(EchDomainsEditor)).l10n;
    final start = tester.getTopLeft(find.text('linux.do')).dx;
    for (final label in [
      l10n.dohDetail_builtinDomains,
      l10n.dohDetail_echDomainsHint,
      l10n.dohDetail_customDomains,
      'example.com',
    ]) {
      expect(tester.getTopLeft(find.text(label)).dx, start, reason: label);
    }
    expect(find.byTooltip('删除'), findsOneWidget);
    expect(
      tester.widget<FluxButton>(findFluxButton(FluxButtonVariant.filled)).onPressed,
      isNull,
    );
    await tester.tap(find.byTooltip('删除'));
    await tester.pumpAndSettle();
    expect(saved, isNull);
    expect(find.text('example.com'), findsNothing);
    await tester.tap(findFluxButton(FluxButtonVariant.filled, '保存'));
    expect(saved, isEmpty);
  });

  testWidgets('无效和被覆盖域名显示字段错误，可修改后正常保存', (tester) async {
    String? saved;
    await tester.pumpWidget(
      host(
        Builder(
          builder: (context) => FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () async {
              saved = await showInteractionDialog<String>(
                context: context,
                builder: (_) => const EchDomainDialog(
                  existingDomains: ['linux.do', 'example.com'],
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FluxTextFormField), 'https://example.com');
    await tester.tap(findFluxButton(FluxButtonVariant.filled, '保存'));
    await tester.pumpAndSettle();
    expect(find.textContaining('请输入有效域名'), findsOneWidget);
    await tester.enterText(find.byType(FluxTextFormField), 'cdn.linux.do');
    await tester.tap(findFluxButton(FluxButtonVariant.filled, '保存'));
    await tester.pumpAndSettle();
    expect(find.text('该域名已被现有规则覆盖'), findsOneWidget);
    await tester.enterText(find.byType(FluxTextFormField), ' CDN.Example.NET. ');
    await tester.tap(findFluxButton(FluxButtonVariant.filled, '保存'));
    await tester.pumpAndSettle();
    expect(saved, 'cdn.example.net');
  });

  for (final size in [
    const Size(375, 812),
    const Size(812, 375),
    const Size(1024, 768),
  ]) {
    for (final dark in [false, true]) {
      testWidgets('域名编辑布局 $size dark=$dark 大字体无溢出', (tester) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          host(
            EchDomainsEditor(
              initialDomains: const ['a-very-long-custom-domain.example.com'],
              onSave: (_) {},
            ),
            dark: dark,
            scale: 2,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final save = findFluxButton(FluxButtonVariant.filled, '保存');
        expect(tester.getRect(save).bottom, lessThanOrEqualTo(size.height));
        await tester.pumpWidget(
          host(
            ListView(
              children: [
                EchSettingsCard(
                  policy: const EchDnsPolicy(customDomains: ['example.com']),
                  serverSelector: const FluxListRow(title: Text('ECH 配置服务器')),
                  onChanged: (_) {},
                ),
              ],
            ),
            dark: dark,
            scale: 2,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  }
}
