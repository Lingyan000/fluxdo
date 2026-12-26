/// 只读取 Xcode 工程使用的 OpenStep 文本字典、列表和字符串。
/// 注释中的目标名和对象编号不参与查找，脚本字符串里的括号也不改变层级。
Map<String, dynamic> readXcodeProject(String source) {
  final tokens =
      RegExp(
            r'//[^\r\n]*|/\*[\s\S]*?\*/|"(?:\\[\s\S]|[^"\\])*"|[{}()=;,]|[^\s"{}()=;,]+',
          )
          .allMatches(source)
          .map((match) => match[0]!)
          .where((token) => !token.startsWith('//') && !token.startsWith('/*'))
          .iterator;
  String? token;
  void advance() => token = tokens.moveNext() ? tokens.current : null;
  void expect(String value) {
    if (token != value) throw FormatException('Xcode 工程中预期 $value，实际为 $token');
    advance();
  }

  String string() {
    final value = token;
    if (value == null || '{}()=;,'.contains(value)) {
      throw FormatException('Xcode 工程缺少键或值，实际为 $value');
    }
    advance();
    return value.startsWith('"') ? value.substring(1, value.length - 1) : value;
  }

  Object read() {
    if (token == '{') {
      advance();
      final map = <String, dynamic>{};
      while (token != '}') {
        final key = string();
        if (map.containsKey(key)) throw FormatException('Xcode 工程重复键 $key');
        expect('=');
        map[key] = read();
        expect(';');
      }
      advance();
      return map;
    }
    if (token == '(') {
      advance();
      final list = <Object>[];
      while (token != ')') {
        list.add(read());
        if (token != ')') expect(',');
      }
      advance();
      return list;
    }
    return string();
  }

  advance();
  final project = read();
  if (project is! Map<String, dynamic> || token != null) {
    throw const FormatException('无法读取 Xcode 工程根对象');
  }
  return project;
}
