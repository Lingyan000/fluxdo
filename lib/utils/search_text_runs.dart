import '../models/search_result.dart';
import '../services/emoji_handler.dart';
import 'emoji_shortcodes.dart';

/// 原文、高亮标志和可选的表情名。保留短代码供卡片的语义标签使用。
typedef SearchTextRun = (String, bool, String?);

/// 先按完整文本识别表情，避免命中短代码中间的关键词时将表情拆开。
List<SearchTextRun> searchTextRuns(String text, {String? html, bool? inline}) {
  final restored = html == null ? null : emojiImagesToShortcodes(html);
  if ((restored == null || restored.isEmpty) && !text.contains(':')) {
    return [(text, false, null)];
  }
  final segments = restored != null && restored.isNotEmpty
      ? parseSearchHighlights(restored)
      : [(text, false)];
  final plain = segments.length == 1
      ? segments.first.$1
      : segments.map((segment) => segment.$1).join();
  final emojis = EmojiHandler.shortcodeMatches(
    plain,
    // 服务端已渲染的表情允许紧贴文字，普通标题遵循站点设置。
    inline: restored != html ? true : inline,
  ).iterator;
  final runs = <SearchTextRun>[];
  var hasEmoji = emojis.moveNext();
  var cursor = 0;
  var end = 0;
  for (final (part, marked) in segments) {
    end += part.length;
    while (hasEmoji && emojis.current.start < end) {
      final match = emojis.current;
      if (cursor < match.start) {
        runs.add((plain.substring(cursor, match.start), marked, null));
      }
      runs.add((match.group(0)!, false, match.group(1)!));
      cursor = match.end;
      hasEmoji = emojis.moveNext();
    }
    if (cursor < end) {
      runs.add((plain.substring(cursor, end), marked, null));
      cursor = end;
    }
  }
  return runs;
}
