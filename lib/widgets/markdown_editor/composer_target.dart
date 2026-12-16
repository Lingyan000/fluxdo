import 'package:material_ui/material_ui.dart';

import '../../models/template.dart';
import '../../models/topic.dart';
import '../../services/discourse/discourse_service.dart';
import '../../services/preloaded_data_service.dart';
import '../../utils/html_to_markdown.dart';
import '../../utils/quote_builder.dart';

/// 两种编辑模式共用同一份发帖上下文，切换时不缓存标题或引用内容。
class ComposerTarget {
  const ComposerTarget({
    this.titleController,
    this.topicTitle,
    this.topicId,
    this.replyTo,
    this.canQuote = false,
    this.canHostEvent = false,
    this.isPmWithNonHumanUser = false,
    this.topic,
  });
  final TextEditingController? titleController;
  final String? topicTitle;
  final int? topicId;
  final Post? replyTo;
  final bool canQuote;
  final bool canHostEvent;
  final bool isPmWithNonHumanUser;
  final TopicDetail? topic;

  bool canCreatePoll(Map<String, dynamic>? user) =>
      isPmWithNonHumanUser ||
      topic?.pmWithNonHumanUser == true ||
      user?['staff'] == true ||
      user?['can_create_poll'] != false;

  static ComposerTarget of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ComposerTargetScope>()?.target ??
      const ComposerTarget();

  Future<String?> quote() async {
    final id = topicId;
    if (!canQuote || id == null) return null;
    final api = DiscourseService();
    final post = replyTo ?? await api.getPostByNumber(id, 1);
    String? raw;
    try {
      raw = await api.getPostRaw(post.id);
    } catch (_) {
      // 无源码权限或加载失败时，仍可引用用户当前能看到的正文。
    }
    final body =
        (raw?.trim().isNotEmpty == true
                ? raw!
                : HtmlToMarkdown.convert(post.cooked))
            .trim();
    if (body.isEmpty) return null;
    return QuoteBuilder.build(
      markdown: body,
      displayName: post.name,
      username: post.username,
      postNumber: post.postNumber,
      topicId: id,
    );
  }

  Future<({String title, String content})> resolve(Template template) async {
    final user = PreloadedDataService().currentUserSync;
    final id = topicId;
    final input = '${template.title}\n${template.content}';
    TopicDetail? detail = topic;
    String? last;
    if (id != null &&
        RegExp(r'%\{(?:original_poster|last_poster|reply_to_or_last_poster)')
            .hasMatch(input)) {
      try {
        detail ??= await DiscourseService().getTopicDetail(id);
        if (input.contains('last_poster_username')) {
          final number = detail.highestPostNumber;
          last =
              (detail.postStream.posts
                          .where((p) => p.postNumber == number)
                          .firstOrNull ??
                      await DiscourseService().getPostByNumber(id, number))
                  .username;
        }
      } catch (_) {
        // 已删除的楼层和离线话题使用模板指定的回退值。
      }
    }
    final title = titleController?.text ?? topicTitle ?? detail?.title;
    final url = id == null ? null : '${DiscourseService.baseUrl}/t/topic/$id';
    final values = <String, String?>{
      'my_username': user?['username'],
      'my_name': user?['name'] ?? user?['username'],
      'topic_title': title,
      'topic_url': url,
      'context_title': title,
      'context_url': url,
      'original_poster_username': detail?.createdBy?.username,
      'original_poster_name': detail?.createdBy?.name,
      'reply_to_username': replyTo?.username,
      'reply_to_name': replyTo?.name,
      'last_poster_username': last,
      'reply_to_or_last_poster_username': replyTo?.username ?? last,
      'chat_channel_name': null,
      'chat_channel_url': null,
      'chat_thread_name': null,
      'chat_thread_url': null,
    };
    return (
      title: expandTemplate(template.title, values),
      content: expandTemplate(template.content, values),
    );
  }

  void applyTemplateTitle(String title) {
    final controller = titleController;
    if (controller != null &&
        controller.text.trim().isEmpty &&
        title.trim().isNotEmpty) {
      controller.text = title;
    }
  }
}

String expandTemplate(String input, Map<String, String?> values) =>
    input.replaceAllMapped(RegExp(r'%\{(\w+)(?:,fallback:([^}]*))?\}'), (m) {
      if (!values.containsKey(m[1])) return m[0]!;
      final value = values[m[1]];
      return value == null || value.isEmpty ? m[2] ?? '' : value;
    });

class ComposerTargetScope extends InheritedWidget {
  const ComposerTargetScope({
    super.key,
    required this.target,
    required this.direction,
    this.toggleDirection,
    required super.child,
  });
  final ComposerTarget target;
  final TextDirection direction;
  final VoidCallback? toggleDirection;

  static VoidCallback? directionAction(BuildContext context) => context
      .getInheritedWidgetOfExactType<ComposerTargetScope>()
      ?.toggleDirection;

  @override
  bool updateShouldNotify(ComposerTargetScope oldWidget) =>
      oldWidget.direction != direction ||
      (oldWidget.toggleDirection == null) != (toggleDirection == null);
}
