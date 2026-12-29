import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/discourse_cache_manager.dart';
import 'package:fluxdo/services/emoji_handler.dart';

ImageProvider chatReactionImage(String name) =>
    emojiImageProvider(EmojiHandler().getEmojiUrl(name));

/// 使用实际表情地址作为缓存键，不访问网络或本地图片库。
Future<void> cacheChatReactions(
  WidgetTester tester,
  Iterable<String> quickReactions,
) async {
  for (final name in quickReactions) {
    final key = await chatReactionImage(name)
        .obtainKey(ImageConfiguration.empty);
    final image = (await tester.runAsync(
      () => createTestImage(width: 26, height: 26, cache: false),
    ))!;
    tester.binding.imageCache.putIfAbsent(
      key,
      () => OneFrameImageStreamCompleter(Future.value(ImageInfo(image: image))),
    );
    addTearDown(() => tester.binding.imageCache.evict(key));
  }
}
