import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';

import '../models/chat/chat_channel.dart';
import '../pages/chat/channel/chat_channel_page.dart';

/// 私聊刚创建时，列表可能仍在同步，先用返回的频道信息显示标题和头像。
Future<void> openDirectMessage(
  BuildContext context,
  ChatChannel channel,
) async {
  final page = ChatChannelPage(channelId: channel.id, initialChannel: channel);
  await Navigator.push(
    context,
    InteractionPageRoute<void>(builder: (_) => page),
  );
}
