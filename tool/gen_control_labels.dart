import 'dart:convert';
import 'dart:io';

/// 从共用词条导出窗口控件需要的纯文本。独立宿主可同步取值，不引入应用包、
/// 数千条业务翻译或另一套资源加载流程。
void generateControlLabels({required bool checkOnly}) {
  final directory = Directory('lib/l10n/modules/common');
  final files =
      directory
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.arb'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  final locales = <String, Map<String, dynamic>>{};
  for (final file in files) {
    final messages =
        jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    locales[messages['@@locale'] as String] = messages;
  }
  final base = locales['zh']!;
  final keys = base.keys.where((key) {
    final metadata = base['@$key'];
    return key.startsWith('common_') &&
        metadata is Map &&
        metadata['context'] == 'control';
  }).toList()..sort();
  String field(String key) => key.substring('common_'.length);
  final result = StringBuffer()
    ..writeln('// 由 tool/gen_control_labels.dart 生成，修改 common 模块的 ARB 词条。')
    ..writeln("part of 'control_localizations.dart';")
    ..writeln()
    ..writeln('typedef _ControlText = ({');
  for (final key in keys) {
    result.writeln('  String ${field(key)},');
  }
  result
    ..writeln('});')
    ..writeln()
    ..writeln('const _controlText = <String, _ControlText>{');
  for (final entry in locales.entries) {
    result.writeln('  ${jsonEncode(entry.key)}: (');
    for (final key in keys) {
      final value = entry.value[key] ?? base[key];
      if (value is! String || value.contains('{')) {
        throw StateError('控件标签仅接受纯文本：${entry.key} $key');
      }
      final quoted = jsonEncode(value).replaceAll(r'$', r'\$');
      result.writeln('    ${field(key)}: $quoted,');
    }
    result.writeln('  ),');
  }
  result.writeln('};');
  final output = File('packages/common_ui/lib/src/control_labels.g.dart');
  final text = result.toString();
  if (output.existsSync() &&
      output.readAsStringSync().replaceAll('\r\n', '\n') == text) {
    return;
  }
  if (checkOnly) throw StateError('通用控件翻译需要更新，请执行 mise r l10n');
  output.writeAsStringSync(text);
}
