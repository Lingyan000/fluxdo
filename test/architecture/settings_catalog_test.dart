import 'dart:convert';
import 'dart:io';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/settings/search/settings_search_index.dart';
import 'package:fluxdo/settings/settings_catalog.g.dart' as settings;
import 'package:fluxdo/settings/settings_model.dart';

import '../../tool/gen_settings.dart';

void main() {
  final source = jsonDecode(
    File('lib/settings/settings.json').readAsStringSync(),
  ) as Map<String, dynamic>;

  test('设置声明和生成的模型保持同步', () {
    generateSettings(checkOnly: true);
  });

  test('配置拒绝重复开关、空说明和自定义组件字段', () {
    final row = {'id': 'example', 'title': 'example_title', 'icon': 'tune'};
    for (final rows in [
      [row, row],
      [
        {...row, 'builder': 'ExampleWidget'},
      ],
    ]) {
      expect(
        () => buildSettingsCatalog({
          ...source,
          'switchGroups': {'examples': rows},
        }),
        throwsFormatException,
      );
    }
    expect(
      () => buildSettingsCatalog({
        ...source,
        'help': {
          'example': {'items': []},
        },
      }),
      throwsFormatException,
    );
  });

  testWidgets('声明的开关和说明都能在实际设置索引中找到唯一的设置项', (tester) async {
    await tester.pumpWidget(
      TranslationProvider(child: const AppWindow(home: SizedBox.shrink())),
    );
    final context = tester.element(find.byType(Navigator));
    final index = buildSearchIndex(context);
    SettingsModel indexed(String id) =>
        index.singleWhere((result) => result.model.id == id).model;

    for (final group in (source['switchGroups'] as Map).values) {
      for (final row in group) {
        expect(indexed(row['id']), isA<SwitchModel>());
      }
    }
    for (final entry in settings.helpById.entries) {
      expect(indexed(entry.key).title, isNotEmpty);
      expect(entry.value(context.l10n).items, isNotEmpty);
    }
  });
}
