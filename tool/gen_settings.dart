import 'dart:convert';
import 'dart:io';

/// 将设置声明编译成已有模型。图标、翻译和偏好读写都是静态引用，
/// 不在运行时解析配置、查找字符串方法或动态创建 IconData。
void generateSettings({required bool checkOnly}) {
  final source = File('lib/settings/settings.json');
  final output = File('lib/settings/settings_catalog.g.dart');
  final code = buildSettingsCatalog(jsonDecode(source.readAsStringSync()));
  if (checkOnly) {
    if (!output.existsSync() || output.readAsStringSync() != code) {
      throw StateError('设置项生成结果已过期，请运行 mise r l10n');
    }
  } else {
    output.writeAsStringSync(code);
  }
}

typedef _Object = Map<String, dynamic>;

String _identifier(Object? value) {
  if (value is! String || !RegExp(r'^[a-zA-Z][a-zA-Z0-9_]*$').hasMatch(value)) {
    throw FormatException('设置项标识符缺失或无效：$value');
  }
  return value;
}

void _checkKeys(_Object obj, Set<String> allowed) {
  final unknown = obj.keys.toSet().difference(allowed);
  if (unknown.isNotEmpty) throw FormatException('未知设置字段：$unknown');
}

String _text(Object? key) => key == null ? 'null' : 'l.${_identifier(key)}';

/// 普通开关以 id 对应偏好字段及其 setXxx 方法，分组名即设置页取用的函数名。
String buildSettingsCatalog(Map<String, dynamic> source) {
  _checkKeys(source, {'switchGroups', 'help'});
  final code = StringBuffer('''
// GENERATED CODE - DO NOT MODIFY BY HAND
// 来源：lib/settings/settings.json
import 'package:app_icons/app_icons.dart';

import '../l10n/app_localizations.dart';
import '../providers/preferences_provider.dart';
import 'settings_model.dart';

''');
  final ids = <String>{};
  for (final group in (source['switchGroups'] as _Object).entries) {
    code.writeln(
      'List<SwitchModel> ${_identifier(group.key)}(AppLocalizations l) => [',
    );
    for (final row in (group.value as List).cast<_Object>()) {
      _checkKeys(row, {'id', 'title', 'icon', 'subtitle', 'compactSubtitle'});
      final id = _identifier(row['id']);
      if (!ids.add(id)) throw FormatException('重复的设置项 id：$id');
      final setter = 'set${id[0].toUpperCase()}${id.substring(1)}';
      code.writeln('''  SwitchModel(
    id: '$id',
    title: l.${_identifier(row['title'])},
    subtitle: ${_text(row['subtitle'])},
    compactSubtitle: ${_text(row['compactSubtitle'])},
    icon: AppIcons.${_identifier(row['icon'])},
    getValue: (ref) => ref.watch(preferencesProvider).$id,
    onChanged: (ref, value) => ref.read(preferencesProvider.notifier).$setter(value),
  ),''');
    }
    code.writeln('];\n');
  }

  code.writeln(
    'final helpById = <String, SettingsHelpData Function(AppLocalizations)>{',
  );
  for (final entry in (source['help'] as _Object).entries) {
    final help = entry.value as _Object;
    _checkKeys(help, {'summary', 'items'});
    final items = (help['items'] as List).cast<_Object>();
    if (items.isEmpty) throw FormatException('${entry.key} 缺少说明条目');
    code.writeln("  '${_identifier(entry.key)}': (l) => (");
    code.writeln("    summary: ${_text(help['summary'])},");
    code.writeln('    items: <SettingsHelpItem>[');
    for (final item in items) {
      _checkKeys(item, {'icon', 'title', 'body', 'note'});
      code.writeln('''      (
        icon: AppIcons.${_identifier(item['icon'])},
        title: l.${_identifier(item['title'])},
        body: l.${_identifier(item['body'])},
        note: ${_text(item['note'])},
      ),''');
    }
    code.writeln('    ],\n  ),');
  }
  code.writeln('};');
  return code.toString();
}
