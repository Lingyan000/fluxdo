import 'topic_post_excerpt.dart';

/// 服务端选出的编辑器提示。插件可提供自己的模板，正文始终按服务端 HTML 展示。
class ComposerMessage {
  ComposerMessage._({
    required this.id,
    required this.body,
    required this.preview,
    required this.urgent,
    required this.waitForTyping,
    required this.templateName,
    required this.replyUsername,
  });

  final String id;
  final String body;
  final String preview;
  final bool urgent;
  final bool waitForTyping;
  final String? templateName;
  final String? replyUsername;

  /// 即使摘要未截断，也允许展开带链接的正文。
  late final bool hasLinks = RegExp(
    r'<a\s',
    caseSensitive: false,
  ).hasMatch(body);

  /// Discourse 每次只选择一条提示。忽略空正文，保留未知插件的可读内容。
  static ComposerMessage? fromResponse(Object? data) {
    if (data is! Map || data['composer_messages'] is! List) return null;
    for (final item in data['composer_messages'] as List) {
      if (item is! Map) continue;
      final body = item['body'];
      if (body is! String || body.trim().isEmpty) continue;
      final preview = TopicPostExcerpt.plainTextFromHtml(body);
      if (preview.isEmpty) continue;
      final classes = item['extraClass'];
      return ComposerMessage._(
        id: item['id']?.toString() ?? '',
        body: body,
        preview: preview,
        urgent:
            classes is String &&
            classes.split(RegExp(r'\s+')).contains('urgent'),
        waitForTyping: item['wait_for_typing'] == true,
        templateName: item['templateName']?.toString(),
        replyUsername: item['reply_username']?.toString().trim(),
      );
    }
    return null;
  }
}
