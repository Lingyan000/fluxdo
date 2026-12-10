class _PlaceholderSpec {
  _PlaceholderSpec(this.placeholder, this.startDelimiter, this.endDelimiter)
      : pattern = RegExp(
          '${RegExp.escape(startDelimiter)}$placeholder(\\d+)${RegExp.escape(endDelimiter)}',
        );

  final String placeholder;
  final String startDelimiter;
  final String endDelimiter;
  final RegExp pattern;
}

class _PlaceholderReplacer {
  _PlaceholderReplacer(this._spec);

  final _PlaceholderSpec _spec;
  final List<String> _items = <String>[];
  int _index = 0;

  String store(String item) {
    if (_items.length <= _index) {
      _items.add(item);
    } else {
      _items[_index] = item;
    }
    return '${_spec.startDelimiter}${_spec.placeholder}${_index++}${_spec.endDelimiter}';
  }

  String restore(String text) {
    if (!text.contains(_spec.startDelimiter)) {
      return text;
    }
    return text.replaceAllMapped(_spec.pattern, (match) {
      final index = int.tryParse(match.group(1) ?? '') ?? -1;
      if (index >= 0 && index < _items.length) {
        return _items[index];
      }
      return '';
    });
  }
}

class _BracketSpacingRule {
  _BracketSpacingRule(this.open, this.close, this.pattern);

  final String open;
  final String close;
  final RegExp pattern;
}

/// Pangu - 中英文混排优化
///
/// 参考 pangu.js 行为，修复中英文/数字/标点的间距问题。
/// 同时保护 Markdown/Emoji/HTML 相关结构，避免破坏内容。
class Pangu {
  Pangu();

  final String version = '8.0.0';

  static const String _cjk =
      '\u2e80-\u2eff\u2f00-\u2fdf\u3040-\u309f\u30a0-\u30fa\u30fc-\u30ff\u3100-\u312f\u3200-\u32ff\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff';
  static const String _an = 'A-Za-z0-9';
  static const String _a = 'A-Za-z';
  static const String _upperAn = 'A-Z0-9';

  static const String _operatorsBase = '\\+\\*=&';
  static const String _operatorsWithHyphen = '$_operatorsBase\\-';
  static const String _operatorsNoHyphen = _operatorsBase;
  static const String _gradeOperators = '\\+\\-\\*';

  static const String _quotes = '`"\u05f4';

  static const String _rightBracketsBasic = '\\)\\]\\}';
  static const String _leftBracketsExtended = '\\(\\[\\{<>\u201c';
  static const String _rightBracketsExtended = '\\)\\]\\}<>\u201d';

  static const String _ansCjkAfter =
      '$_a\u0370-\u03ff0-9@\\\$%\\^&\\*\\-\\+\\\\=\u00a1-\u00ff\u2150-\u218f\u2700—\u27bf';
  static const String _ansBeforeCjk =
      '$_a\u0370-\u03ff0-9\\\$%\\^&\\*\\-\\+\\\\=\u00a1-\u00ff\u2150-\u218f\u2700—\u27bf';

  static const String _filePathDirs =
      'home|root|usr|etc|var|opt|tmp|dev|mnt|proc|sys|bin|boot|lib|media|run|sbin|srv|node_modules|path|project|src|dist|test|tests|docs|templates|assets|public|static|config|scripts|tools|build|out|target|your|\\.claude|\\.git|\\.vscode';
  static const String _filePathChars = '[A-Za-z0-9_\\-\\.@\\+\\*]+';

  static final RegExp _unixAbsoluteFilePath = RegExp(
    '/(?:\\.?(?:$_filePathDirs)|\\.(?:[A-Za-z0-9_\\-]+))(?:/$_filePathChars)*',
  );
  static final RegExp _unixRelativeFilePath = RegExp(
    '(?:\\./)?(?:$_filePathDirs)(?:/$_filePathChars)+',
  );
  // 无歧义线性写法，消除嵌套量词回溯隐患，同时精确保持原有匹配边界：
  // 大写盘符起头、至少一个合法字符、段间单反斜杠分隔、最多允许一个尾反斜杠。
  static final RegExp _windowsFilePath = RegExp(
    r'[A-Z]:\\[A-Za-z0-9_\-\. ]+(?:\\[A-Za-z0-9_\-\. ]+)*\\?',
  );

  static final RegExp _anyCjk = RegExp('[$_cjk]');

  static final RegExp _cjkPunctuation =
      RegExp('([$_cjk])([!;,\\?:]+)(?=[$_cjk$_an])');
  static final RegExp _anPunctuationCjk =
      RegExp('([$_an])([!;,\\?]+)([$_cjk])');
  static final RegExp _cjkTilde =
      RegExp('([$_cjk])(~+)(?!=)(?=[$_cjk$_an])');
  static final RegExp _cjkTildeEquals = RegExp('([$_cjk])(~=)');
  static final RegExp _cjkPeriod =
      RegExp('([$_cjk])(\\.)(?![$_an\\./])(?=[$_cjk$_an])');
  static final RegExp _anPeriodCjk =
      RegExp('([$_an])(\\.)([$_cjk])');
  static final RegExp _anColonCjk = RegExp('([$_an])(:)([$_cjk])');
  // 前导 (?<!\.) 防止在超长连续点号上逐位重入导致 O(n^2) 回溯；
  // 上一次匹配必以 CJK 结尾而非 '.'，因此与原式逐码元等价。
  static final RegExp _dotsCjk =
      RegExp('((?<!\\.)[\\.]{2,}|\u2026)([$_cjk])');
  static final RegExp _fixCjkColonAns =
      RegExp('([$_cjk])\\:([$_upperAn\\(\\)])');

  static final RegExp _cjkQuote = RegExp('([$_cjk])([$_quotes])');
  static final RegExp _quoteCjk = RegExp('([$_quotes])([$_cjk])');
  static final RegExp _fixQuoteAnyQuote =
      RegExp('([$_quotes]+)[ ]*(.+?)[ ]*([$_quotes]+)');
  static final RegExp _quoteAn = RegExp('([\u201d])([$_an])');
  static final RegExp _cjkQuoteAn = RegExp('([$_cjk])(")([$_an])');

  static final RegExp _cjkSingleQuoteButPossessive =
      RegExp("([$_cjk])('[^s])");
  static final RegExp _singleQuoteCjk = RegExp("(')([$_cjk])");
  static final RegExp _fixPossessiveSingleQuote =
      RegExp("([$_an$_cjk])( )('s)");

  static final RegExp _hashAnsCjkHash =
      RegExp('([$_cjk])(#)([$_cjk]+)(#)([$_cjk])');
  static final RegExp _cjkHash = RegExp('([$_cjk])(#([^ ]))');
  static final RegExp _hashCjk = RegExp('(([^ ])#)([$_cjk])');

  static final RegExp _cjkOperatorAns =
      RegExp('([$_cjk])([$_operatorsWithHyphen])([$_an])');
  static final RegExp _ansOperatorCjk =
      RegExp('([$_an])([$_operatorsWithHyphen])([$_cjk])');
  static final RegExp _ansOperatorAns =
      RegExp('([$_an])([$_operatorsNoHyphen])([$_an])');

  static final RegExp _cjkSlashCjk = RegExp('([$_cjk])([/])([$_cjk])');
  static final RegExp _cjkSlashAns = RegExp('([$_cjk])([/])([$_an])');
  static final RegExp _ansSlashCjk = RegExp('([$_an])([/])([$_cjk])');
  static final RegExp _ansSlashAns = RegExp('([$_an])([/])([$_an])');

  static final RegExp _singleLetterGradeCjk =
      RegExp('\\b([$_a])([$_gradeOperators])([$_cjk])');

  static final RegExp _cjkLessThan = RegExp('([$_cjk])(<)([$_an])');
  static final RegExp _lessThanCjk = RegExp('([$_an])(<)([$_cjk])');
  static final RegExp _cjkGreaterThan = RegExp('([$_cjk])(>)([$_an])');
  static final RegExp _greaterThanCjk = RegExp('([$_an])(>)([$_cjk])');
  static final RegExp _ansLessThanAns = RegExp('([$_an])(<)([$_an])');
  static final RegExp _ansGreaterThanAns = RegExp('([$_an])(>)([$_an])');

  static final RegExp _cjkLeftBracket =
      RegExp('([$_cjk])([$_leftBracketsExtended])');
  static final RegExp _rightBracketCjk =
      RegExp('([$_rightBracketsExtended])([$_cjk])');
  static final RegExp _ansCjkLeftBracketAnyRightBracket = RegExp(
    '([$_an$_cjk])[ ]*([\u201c])([$_an$_cjk\\-_ ]+)([\u201d])',
  );
  static final RegExp _leftBracketAnyRightBracketAnsCjk = RegExp(
    '([\u201c])([$_an$_cjk\\-_ ]+)([\u201d])[ ]*([$_an$_cjk])',
  );

  static final RegExp _rightBracketAn =
      RegExp('([$_rightBracketsBasic])([$_an])');

  static final RegExp _cjkUnixAbsoluteFilePath = RegExp(
    '([$_cjk])(${_unixAbsoluteFilePath.pattern})',
  );
  static final RegExp _cjkUnixRelativeFilePath = RegExp(
    '([$_cjk])(${_unixRelativeFilePath.pattern})',
  );
  static final RegExp _cjkWindowsPath = RegExp(
    '([$_cjk])(${_windowsFilePath.pattern})',
  );

  static final RegExp _unixAbsoluteFilePathSlashCjk = RegExp(
    '(${_unixAbsoluteFilePath.pattern}/)([$_cjk])',
  );
  static final RegExp _unixRelativeFilePathSlashCjk = RegExp(
    '(${_unixRelativeFilePath.pattern}/)([$_cjk])',
  );
  static final RegExp _allUnixFilePath = RegExp(
    '(${_unixAbsoluteFilePath.pattern}|${_unixRelativeFilePath.pattern})',
  );

  static final RegExp _cjkAns = RegExp('([$_cjk])([$_ansCjkAfter])');
  static final RegExp _ansCjk = RegExp('([$_ansBeforeCjk])([$_cjk])');

  static final RegExp _sA = RegExp('(%)([$_a])');

  static final RegExp _replacementGroupRef = RegExp(r'\$(\d+)');

  static final _PlaceholderSpec _fenceCodeSpec =
      _PlaceholderSpec('FENCE_CODE_', '\uE006', '\uE007');
  static final _PlaceholderSpec _htmlBlockSpec =
      _PlaceholderSpec('HTML_BLOCK_', '\uE012', '\uE013');
  static final _PlaceholderSpec _backtickSpec =
      _PlaceholderSpec('BACKTICK_CONTENT_', '\uE004', '\uE005');
  static final _PlaceholderSpec _markdownLinkSpec =
      _PlaceholderSpec('MD_LINK_', '\uE008', '\uE009');
  static final _PlaceholderSpec _autoLinkSpec =
      _PlaceholderSpec('AUTO_LINK_', '\uE00A', '\uE00B');
  static final _PlaceholderSpec _emojiSpec =
      _PlaceholderSpec('EMOJI_', '\uE00C', '\uE00D');
  static final _PlaceholderSpec _entitySpec =
      _PlaceholderSpec('HTML_ENTITY_', '\uE00E', '\uE00F');
  static final _PlaceholderSpec _mdFormattingSpec =
      _PlaceholderSpec('MD_FMT_', '\uE014', '\uE015');
  static final _PlaceholderSpec _bbcodeTagSpec =
      _PlaceholderSpec('BBCODE_TAG_', '\uE016', '\uE017');
  static final _PlaceholderSpec _htmlTagSpec =
      _PlaceholderSpec('HTML_TAG_PLACEHOLDER_', '\uE000', '\uE001');
  static final _PlaceholderSpec _singleQuoteCjkSpec =
      _PlaceholderSpec('SINGLE_QUOTE_CJK_PLACEHOLDER_', '\uE030', '\uE031');
  static final _PlaceholderSpec _compoundWordSpec =
      _PlaceholderSpec('COMPOUND_WORD_PLACEHOLDER_', '\uE010', '\uE011');
  static final _PlaceholderSpec _filePathSpec =
      _PlaceholderSpec('FILE_PATH_PLACEHOLDER_', '\uE020', '\uE021');

  static final RegExp _fenceBacktickCode = RegExp(r'```[\s\S]*?```');
  static final RegExp _fenceTildeCode = RegExp(r'~~~[\s\S]*?~~~');
  static final RegExp _htmlPreBlock = RegExp(
    r'<pre\b[^>]*>[\s\S]*?<\/pre>',
    caseSensitive: false,
  );
  static final RegExp _htmlCodeBlock = RegExp(
    r'<code\b[^>]*>[\s\S]*?<\/code>',
    caseSensitive: false,
  );
  static final RegExp _htmlScriptBlock = RegExp(
    r'<script\b[^>]*>[\s\S]*?<\/script>',
    caseSensitive: false,
  );
  static final RegExp _htmlStyleBlock = RegExp(
    r'<style\b[^>]*>[\s\S]*?<\/style>',
    caseSensitive: false,
  );
  static final RegExp _inlineBacktickCode = RegExp('`([^`]+)`');
  static final RegExp _autoLink = RegExp('<https?://[^>]+>');
  static final RegExp _emoji = RegExp(r':[A-Za-z0-9_+\-]+:');
  static final RegExp _htmlEntity = RegExp('&[A-Za-z0-9#]+;');
  static final RegExp _mdBoldItalic = RegExp(r'\*{3}(?!\s)(.+?)(?<!\s)\*{3}');
  static final RegExp _mdBold = RegExp(r'\*{2}(?!\s)(.+?)(?<!\s)\*{2}');
  static final RegExp _mdItalic =
      RegExp(r'(?<![*\w])\*(?!\s)(.+?)(?<!\s)\*(?![*\w])');
  static final RegExp _mdStrikethrough = RegExp(r'~~(?!\s)(.+?)(?<!\s)~~');
  static final RegExp _bbcodeTag =
      RegExp(r'\[/?[a-zA-Z][a-zA-Z0-9]*(?:=[^\]]*)?]');
  static final RegExp _htmlTag =
      RegExp(r'</?[a-zA-Z][a-zA-Z0-9]*(?:\s+[^>]*)?>');
  static final RegExp _singleQuotePureCjk = RegExp("(')([$_cjk]+)(')");
  static final RegExp _nonSlashCjkTrailingHash =
      RegExp('([^/])([$_cjk])(#[A-Za-z0-9]+)\$');
  // 将 [A-Za-z0-9]*[a-z][A-Za-z0-9]* 改写为等价的无歧义形式 [A-Z0-9]*[a-z][A-Za-z0-9]*，
  // 消除长纯字母串在含 '-' 文本中的 O(n^2) 拆分回溯。
  static final RegExp _compoundWord = RegExp(
    r'\b(?:[A-Z0-9]*[a-z][A-Za-z0-9]*-[A-Za-z0-9]+|[A-Za-z0-9]+-[A-Z0-9]*[a-z][A-Za-z0-9]*|[A-Za-z]+-[0-9]+|[A-Za-z]+[0-9]+-[A-Za-z0-9]+)(?:-[A-Za-z0-9]+)*\b',
  );

  static final List<_BracketSpacingRule> _bracketSpacingRules =
      <_BracketSpacingRule>[
    _BracketSpacingRule('<', '>', RegExp('<([^<>]*)>')),
    _BracketSpacingRule('(', ')', RegExp(r'\(([^()]*)\)')),
    _BracketSpacingRule('[', ']', RegExp(r'\[([^\[\]]*)\]')),
    _BracketSpacingRule('{', '}', RegExp(r'\{([^{}]*)\}')),
  ];

  static bool _isAsciiLetter(int codeUnit) {
    return (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
        (codeUnit >= 0x61 && codeUnit <= 0x7A);
  }

  static bool _isAsciiUpper(int codeUnit) {
    return codeUnit >= 0x41 && codeUnit <= 0x5A;
  }

  static bool _isAsciiDigit(int codeUnit) {
    return codeUnit >= 0x30 && codeUnit <= 0x39;
  }

  static bool _isAsciiAlnum(int codeUnit) {
    return _isAsciiDigit(codeUnit) || _isAsciiLetter(codeUnit);
  }

  static bool _isBasicLeftBracket(int codeUnit) {
    return codeUnit == 0x28 || codeUnit == 0x5B || codeUnit == 0x7B;
  }

  static bool _isMiddleDot(int codeUnit) {
    return codeUnit == 0x00B7 || codeUnit == 0x2022 || codeUnit == 0x2027;
  }

  static bool _isRegExpWhitespace(int codeUnit) {
    return codeUnit == 0x20 ||
        (codeUnit >= 0x09 && codeUnit <= 0x0D) ||
        codeUnit == 0x00A0 ||
        codeUnit == 0x1680 ||
        (codeUnit >= 0x2000 && codeUnit <= 0x200A) ||
        codeUnit == 0x2028 ||
        codeUnit == 0x2029 ||
        codeUnit == 0x202F ||
        codeUnit == 0x205F ||
        codeUnit == 0x3000 ||
        codeUnit == 0xFEFF;
  }

  static int _countSlashes(String text) {
    var count = 0;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 0x2F) {
        count++;
        if (count > 1) {
          return count;
        }
      }
    }
    return count;
  }

  static String _trimAsciiSpaces(String input) {
    var start = 0;
    var end = input.length;
    while (start < end && input.codeUnitAt(start) == 0x20) {
      start++;
    }
    while (end > start && input.codeUnitAt(end - 1) == 0x20) {
      end--;
    }
    if (start == 0 && end == input.length) {
      return input;
    }
    return input.substring(start, end);
  }

  String _replaceWithGroups(String input, RegExp pattern, String replacement) {
    return input.replaceAllMapped(pattern, (match) {
      return replacement.replaceAllMapped(_replacementGroupRef, (groupMatch) {
        final index = int.tryParse(groupMatch.group(1) ?? '') ?? 0;
        return match.group(index) ?? '';
      });
    });
  }

  String spacingText(String text) {
    if (text.length <= 1 || !_anyCjk.hasMatch(text)) {
      return text;
    }

    var newText = text;

    // 保护 Markdown 围栏代码块
    final fenceCodeManager = _PlaceholderReplacer(_fenceCodeSpec);
    if (newText.contains('```')) {
      newText = newText.replaceAllMapped(_fenceBacktickCode, (match) {
        return fenceCodeManager.store(match.group(0) ?? '');
      });
    }
    if (newText.contains('~~~')) {
      newText = newText.replaceAllMapped(_fenceTildeCode, (match) {
        return fenceCodeManager.store(match.group(0) ?? '');
      });
    }

    // 保护 HTML 代码块/样式/脚本
    final htmlBlockManager = _PlaceholderReplacer(_htmlBlockSpec);
    if (newText.contains('<')) {
      newText = newText.replaceAllMapped(
        _htmlPreBlock,
        (match) => htmlBlockManager.store(match.group(0) ?? ''),
      );
      newText = newText.replaceAllMapped(
        _htmlCodeBlock,
        (match) => htmlBlockManager.store(match.group(0) ?? ''),
      );
      newText = newText.replaceAllMapped(
        _htmlScriptBlock,
        (match) => htmlBlockManager.store(match.group(0) ?? ''),
      );
      newText = newText.replaceAllMapped(
        _htmlStyleBlock,
        (match) => htmlBlockManager.store(match.group(0) ?? ''),
      );
    }

    // 保护行内代码
    final backtickManager = _PlaceholderReplacer(_backtickSpec);
    if (newText.contains('`')) {
      newText = newText.replaceAllMapped(_inlineBacktickCode, (match) {
        final content = match.group(1) ?? '';
        return '`${backtickManager.store(content)}`';
      });
    }

    // 保护 Markdown 链接/图片
    final markdownLinkManager = _PlaceholderReplacer(_markdownLinkSpec);
    newText = _replaceMarkdownLinks(newText, markdownLinkManager);

    // 保护自动链接（<http://...>）
    final autoLinkManager = _PlaceholderReplacer(_autoLinkSpec);
    if (newText.contains('<')) {
      newText = newText.replaceAllMapped(_autoLink, (match) {
        return autoLinkManager.store(match.group(0) ?? '');
      });
    }

    // 保护 Emoji（:smile:）
    final emojiManager = _PlaceholderReplacer(_emojiSpec);
    if (newText.contains(':')) {
      newText = newText.replaceAllMapped(_emoji, (match) {
        return emojiManager.store(match.group(0) ?? '');
      });
    }

    // 保护 HTML 实体
    final entityManager = _PlaceholderReplacer(_entitySpec);
    if (newText.contains('&')) {
      newText = newText.replaceAllMapped(_htmlEntity, (match) {
        return entityManager.store(match.group(0) ?? '');
      });
    }

    // 保护 Markdown 粗体/斜体/删除线标记
    final mdFormattingManager = _PlaceholderReplacer(_mdFormattingSpec);
    if (newText.contains('*')) {
      // ***bold italic*** (三星号，最先匹配)
      newText = newText.replaceAllMapped(
        _mdBoldItalic,
        (match) => mdFormattingManager.store(match.group(0) ?? ''),
      );
      // **bold** (双星号)
      newText = newText.replaceAllMapped(
        _mdBold,
        (match) => mdFormattingManager.store(match.group(0) ?? ''),
      );
      // *italic* (单星号，排除 word 字符相邻的乘号场景)
      newText = newText.replaceAllMapped(
        _mdItalic,
        (match) => mdFormattingManager.store(match.group(0) ?? ''),
      );
    }
    if (newText.contains('~~')) {
      // ~~strikethrough~~ (删除线)
      newText = newText.replaceAllMapped(
        _mdStrikethrough,
        (match) => mdFormattingManager.store(match.group(0) ?? ''),
      );
    }

    // 保护 BBCode 标签 ([b], [/b], [color=red], [url="..."] 等)
    final bbcodeTagManager = _PlaceholderReplacer(_bbcodeTagSpec);
    var hasBbcodeTags = false;
    if (newText.contains('[') && newText.contains(']')) {
      if (_bbcodeTag.hasMatch(newText)) {
        hasBbcodeTags = true;
        newText = newText.replaceAllMapped(_bbcodeTag, (match) {
          return bbcodeTagManager.store(match.group(0) ?? '');
        });
      }
    }

    final htmlTagManager = _PlaceholderReplacer(_htmlTagSpec);
    var hasHtmlTags = false;

    if (newText.contains('<')) {
      hasHtmlTags = true;
      newText = newText.replaceAllMapped(_htmlTag, (match) {
        return htmlTagManager.store(match.group(0) ?? '');
      });
    }

    if (newText.contains('..') || newText.contains('\u2026')) {
      newText = _replaceWithGroups(newText, _dotsCjk, r'$1 $2');
    }

    newText = _replaceWithGroups(newText, _cjkPunctuation, r'$1$2 ');
    newText = _replaceWithGroups(newText, _anPunctuationCjk, r'$1$2 $3');
    if (newText.contains('~')) {
      newText = _replaceWithGroups(newText, _cjkTilde, r'$1$2 ');
      newText = _replaceWithGroups(newText, _cjkTildeEquals, r'$1 $2 ');
    }
    if (newText.contains('.')) {
      newText = _replaceWithGroups(newText, _cjkPeriod, r'$1$2 ');
      newText = _replaceWithGroups(newText, _anPeriodCjk, r'$1$2 $3');
    }
    if (newText.contains(':')) {
      newText = _replaceWithGroups(newText, _anColonCjk, r'$1$2 $3');
      newText = newText.replaceAllMapped(_fixCjkColonAns, (match) {
        return '${match.group(1)}\uFF1A${match.group(2)}';
      });
    }

    if (newText.contains('"') ||
        newText.contains('`') ||
        newText.contains('\u05f4')) {
      newText = _replaceWithGroups(newText, _cjkQuote, r'$1 $2');
      newText = _replaceWithGroups(newText, _quoteCjk, r'$1 $2');
      newText = _replaceWithGroups(newText, _fixQuoteAnyQuote, r'$1$2$3');
    }

    if (newText.contains('\u201d')) {
      newText = _replaceWithGroups(newText, _quoteAn, r'$1 $2');
    }
    if (newText.contains('"')) {
      newText = _replaceWithGroups(newText, _cjkQuoteAn, r'$1$2 $3');
    }

    final singleQuoteCjkManager = _PlaceholderReplacer(_singleQuoteCjkSpec);
    if (newText.contains("'")) {
      newText = _replaceWithGroups(newText, _fixPossessiveSingleQuote, r"$1's");

      newText = newText.replaceAllMapped(_singleQuotePureCjk, (match) {
        return singleQuoteCjkManager.store(match.group(0) ?? '');
      });

      newText =
          _replaceWithGroups(newText, _cjkSingleQuoteButPossessive, r'$1 $2');
      newText = _replaceWithGroups(newText, _singleQuoteCjk, r'$1 $2');
    }

    newText = singleQuoteCjkManager.restore(newText);

    final textLength = newText.length;
    final slashCount = _countSlashes(newText);

    if (newText.contains('#')) {
      if (slashCount <= 1) {
        if (textLength >= 5) {
          newText =
              _replaceWithGroups(newText, _hashAnsCjkHash, r'$1 $2$3$4 $5');
        }
        newText = _replaceWithGroups(newText, _cjkHash, r'$1 $2');
        newText = _replaceWithGroups(newText, _hashCjk, r'$1 $3');
      } else {
        if (textLength >= 5) {
          newText =
              _replaceWithGroups(newText, _hashAnsCjkHash, r'$1 $2$3$4 $5');
        }
        newText = _replaceWithGroups(
          newText,
          _nonSlashCjkTrailingHash,
          r'$1$2 $3',
        );
      }
    }

    final compoundWordManager = _PlaceholderReplacer(_compoundWordSpec);
    if (newText.contains('-')) {
      newText = newText.replaceAllMapped(_compoundWord, (match) {
        return compoundWordManager.store(match.group(0) ?? '');
      });
    }

    newText = _replaceWithGroups(newText, _singleLetterGradeCjk, r'$1$2 $3');

    newText = _replaceWithGroups(newText, _cjkOperatorAns, r'$1 $2 $3');
    newText = _replaceWithGroups(newText, _ansOperatorCjk, r'$1 $2 $3');
    newText = _replaceWithGroups(newText, _ansOperatorAns, r'$1 $2 $3');

    newText = _replaceAnsHyphenAnsNotCompound(newText);

    if (newText.contains('<')) {
      newText = _replaceWithGroups(newText, _cjkLessThan, r'$1 $2 $3');
      newText = _replaceWithGroups(newText, _lessThanCjk, r'$1 $2 $3');
      newText = _replaceWithGroups(newText, _ansLessThanAns, r'$1 $2 $3');
    }
    if (newText.contains('>')) {
      newText = _replaceWithGroups(newText, _cjkGreaterThan, r'$1 $2 $3');
      newText = _replaceWithGroups(newText, _greaterThanCjk, r'$1 $2 $3');
      newText = _replaceWithGroups(newText, _ansGreaterThanAns, r'$1 $2 $3');
    }

    if (slashCount > 0) {
      newText = _replaceWithGroups(newText, _cjkUnixAbsoluteFilePath, r'$1 $2');
      newText = _replaceWithGroups(newText, _cjkUnixRelativeFilePath, r'$1 $2');
    }
    if (newText.contains(r':\')) {
      newText = _replaceWithGroups(newText, _cjkWindowsPath, r'$1 $2');
    }

    if (slashCount > 0) {
      newText =
          _replaceWithGroups(newText, _unixAbsoluteFilePathSlashCjk, r'$1 $2');
      newText =
          _replaceWithGroups(newText, _unixRelativeFilePathSlashCjk, r'$1 $2');
    }

    if (slashCount == 1) {
      final filePathManager = _PlaceholderReplacer(_filePathSpec);
      newText = newText.replaceAllMapped(_allUnixFilePath, (match) {
        return filePathManager.store(match.group(0) ?? '');
      });

      newText = _replaceWithGroups(newText, _cjkSlashCjk, r'$1 $2 $3');
      newText = _replaceWithGroups(newText, _cjkSlashAns, r'$1 $2 $3');
      newText = _replaceWithGroups(newText, _ansSlashCjk, r'$1 $2 $3');
      newText = _replaceWithGroups(newText, _ansSlashAns, r'$1 $2 $3');

      newText = filePathManager.restore(newText);
    }

    newText = compoundWordManager.restore(newText);

    newText = _replaceWithGroups(newText, _cjkLeftBracket, r'$1 $2');
    newText = _replaceWithGroups(newText, _rightBracketCjk, r'$1 $2');
    if (newText.contains('\u201c')) {
      newText = _replaceWithGroups(
        newText,
        _ansCjkLeftBracketAnyRightBracket,
        r'$1 $2$3$4',
      );
      newText = _replaceWithGroups(
        newText,
        _leftBracketAnyRightBracketAnsCjk,
        r'$1$2$3 $4',
      );
    }

    newText = _replaceAnLeftBracket(newText);
    newText = _replaceWithGroups(newText, _rightBracketAn, r'$1 $2');

    newText = _replaceWithGroups(newText, _cjkAns, r'$1 $2');
    newText = _replaceWithGroups(newText, _ansCjk, r'$1 $2');

    if (newText.contains('%')) {
      newText = _replaceWithGroups(newText, _sA, r'$1 $2');
    }
    newText = _replaceMiddleDot(newText);

    newText = _fixBracketSpacing(newText);

    if (hasHtmlTags) {
      newText = htmlTagManager.restore(newText);
    }

    if (hasBbcodeTags) {
      newText = bbcodeTagManager.restore(newText);
    }

    newText = mdFormattingManager.restore(newText);
    newText = entityManager.restore(newText);
    newText = emojiManager.restore(newText);
    newText = autoLinkManager.restore(newText);
    newText = markdownLinkManager.restore(newText);
    newText = backtickManager.restore(newText);
    newText = htmlBlockManager.restore(newText);
    newText = fenceCodeManager.restore(newText);

    return newText;
  }

  bool hasProperSpacing(String text) {
    return spacingText(text) == text;
  }

  // 与原正则 !?\[[^\]]*\]\([^\)\s]+(?:\s+[^\)]*)?\) 100% 逐码元等价的单趟 O(n) 扫描，
  // 消除多个未闭合 '[' 或 '[a]( ' 反复重扫同一后缀导致的 O(n^2) 退化。
  String _replaceMarkdownLinks(String text, _PlaceholderReplacer manager) {
    final length = text.length;
    var searchFrom = text.indexOf('[');
    if (searchFrom == -1) {
      return text;
    }

    StringBuffer? buffer;
    var lastCopyIndex = 0;

    while (searchFrom < length) {
      final openBracket = text.indexOf('[', searchFrom);
      if (openBracket == -1) {
        break;
      }

      final closeBracket = text.indexOf(']', openBracket + 1);
      if (closeBracket == -1) {
        // 从 openBracket + 1 到末尾已无 ']'，后续任何 '[' 均不可能闭合。
        break;
      }

      final openParen = closeBracket + 1;
      if (openParen + 2 < length && text.codeUnitAt(openParen) == 0x28) {
        final firstUrlChar = text.codeUnitAt(openParen + 1);
        if (firstUrlChar != 0x29 && !_isRegExpWhitespace(firstUrlChar)) {
          final closeParen = text.indexOf(')', openParen + 2);
          if (closeParen == -1) {
            // 从 openParen + 2 到末尾已无 ')'，后续任何 '[...](...)' 均不可能闭合。
            break;
          }

          final matchStart = openBracket > lastCopyIndex &&
                  text.codeUnitAt(openBracket - 1) == 0x21
              ? openBracket - 1
              : openBracket;
          final matchEnd = closeParen + 1;

          buffer ??= StringBuffer();
          buffer
            ..write(text.substring(lastCopyIndex, matchStart))
            ..write(manager.store(text.substring(matchStart, matchEnd)));
          lastCopyIndex = matchEnd;
          searchFrom = matchEnd;
          continue;
        }
      }

      searchFrom = closeBracket + 1;
    }

    if (buffer == null) {
      return text;
    }
    buffer.write(text.substring(lastCopyIndex));
    return buffer.toString();
  }

  // 与原正则 _ansHyphenAnsNotCompound 100% 逐码元等价的 O(n) 扫描实现，
  // 消除 ([A-Za-z]+[0-9]+)(-(?![a-z]))([0-9]) 在长连续字母串上的 O(n^2) 回溯退化。
  String _replaceAnsHyphenAnsNotCompound(String text) {
    final length = text.length;
    var h = text.indexOf('-');
    if (h == -1 || length < 3) {
      return text;
    }

    StringBuffer? buffer;
    var lastCopyIndex = 0;
    var minStart = 0;

    while (h != -1) {
      if (h > minStart && h + 1 < length) {
        final prev = text.codeUnitAt(h - 1);
        final next = text.codeUnitAt(h + 1);
        var matched = false;

        if (_isAsciiLetter(prev)) {
          // 分支 1: ([A-Za-z])(-(?![a-z]))([A-Za-z0-9])，等价于 next 属于 [A-Z0-9]
          matched = _isAsciiUpper(next) || _isAsciiDigit(next);
        } else if (_isAsciiDigit(prev)) {
          if (_isAsciiUpper(next)) {
            // 分支 3: ([0-9])(-(?![a-z0-9]))([A-Za-z])，等价于 next 属于 [A-Z]
            matched = true;
          } else if (_isAsciiDigit(next)) {
            // 分支 2: ([A-Za-z]+[0-9]+)(-(?![a-z]))([0-9])
            // 向左跳过连续数字，检查 minStart 边界内紧邻前一位是否为 ASCII 字母。
            var i = h - 1;
            while (i > minStart && _isAsciiDigit(text.codeUnitAt(i - 1))) {
              i--;
            }
            if (i > minStart && _isAsciiLetter(text.codeUnitAt(i - 1))) {
              matched = true;
            }
          }
        }

        if (matched) {
          buffer ??= StringBuffer();
          buffer
            ..write(text.substring(lastCopyIndex, h))
            ..write(' - ');
          lastCopyIndex = h + 1;
          minStart = h + 2;
          h = text.indexOf('-', minStart);
          continue;
        }
      }

      h = text.indexOf('-', h + 1);
    }

    if (buffer == null) {
      return text;
    }
    buffer.write(text.substring(lastCopyIndex));
    return buffer.toString();
  }

  // 单趟 O(n) 扫描处理 ASCII 字母数字紧接左括号：
  // 若该连续字母数字段紧前为字面 '.'（如 foo.bar(1)），保持紧贴，否则插入单个 ASCII 空格。
  String _replaceAnLeftBracket(String text) {
    final length = text.length;
    if (length < 2) {
      return text;
    }

    StringBuffer? buffer;
    var lastCopyIndex = 0;
    var anRunStart = -1;

    for (var i = 0; i < length; i++) {
      final codeUnit = text.codeUnitAt(i);
      if (_isAsciiAlnum(codeUnit)) {
        if (anRunStart == -1) {
          anRunStart = i;
        }
        continue;
      }

      if (anRunStart != -1 && _isBasicLeftBracket(codeUnit)) {
        final precededByDot =
            anRunStart > 0 && text.codeUnitAt(anRunStart - 1) == 0x2E;
        if (!precededByDot) {
          buffer ??= StringBuffer();
          buffer
            ..write(text.substring(lastCopyIndex, i))
            ..write(' ');
          lastCopyIndex = i;
        }
      }

      anRunStart = -1;
    }

    if (buffer == null) {
      return text;
    }
    buffer.write(text.substring(lastCopyIndex));
    return buffer.toString();
  }

  // 与原正则 ([ ]*)([\u00b7\u2022\u2027])([ ]*) -> '\u30FB' 逐码元等价的 O(n) 扫描，
  // 消除前导 [ ]* 在超长空格串上的 O(n^2) 回溯退化。
  String _replaceMiddleDot(String text) {
    final length = text.length;
    StringBuffer? buffer;
    var lastCopyIndex = 0;

    var i = 0;
    while (i < length) {
      if (_isMiddleDot(text.codeUnitAt(i))) {
        var left = i;
        while (left > lastCopyIndex && text.codeUnitAt(left - 1) == 0x20) {
          left--;
        }
        var right = i + 1;
        while (right < length && text.codeUnitAt(right) == 0x20) {
          right++;
        }
        buffer ??= StringBuffer();
        buffer
          ..write(text.substring(lastCopyIndex, left))
          ..write('\u30FB');
        lastCopyIndex = right;
        i = right;
        continue;
      }
      i++;
    }

    if (buffer == null) {
      return text;
    }
    buffer.write(text.substring(lastCopyIndex));
    return buffer.toString();
  }

  String _fixBracketSpacing(String text) {
    var result = text;
    for (final rule in _bracketSpacingRules) {
      if (!result.contains(rule.open)) {
        continue;
      }
      final open = rule.open;
      final close = rule.close;
      result = result.replaceAllMapped(rule.pattern, (match) {
        final inner = match.group(1) ?? '';
        if (inner.isEmpty) {
          return '$open$close';
        }
        final trimmed = _trimAsciiSpaces(inner);
        return '$open$trimmed$close';
      });
    }

    return result;
  }
}

final Pangu pangu = Pangu();

final RegExp anyCjk = Pangu._anyCjk;
