import '../../models/topic.dart';

/// 话题页负责选择编辑器和交接草稿，楼层只传递回复目标与打开方式。
typedef TopicPostReply = void Function(
  Post? target, {
  String? initialContent,
  bool forceFullEditor,
});

typedef PostReplyCallback = void Function({
  String? initialContent,
  bool forceFullEditor,
});

extension TopicPostReplyTarget on TopicPostReply {
  PostReplyCallback forPost(Post? target) =>
      ({initialContent, forceFullEditor = false}) => this(
        target,
        initialContent: initialContent,
        forceFullEditor: forceFullEditor,
      );
}

extension BoostReply on PostReplyCallback {
  /// 回复 Boost 和超长 Boost 转回复都直接打开完整编辑器。
  void replyToBoost(String content) =>
      this(initialContent: content, forceFullEditor: true);
}
