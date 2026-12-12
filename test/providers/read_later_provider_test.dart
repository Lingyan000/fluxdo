import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/read_later_item.dart';
import 'package:fluxdo/providers/read_later_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late ProviderContainer container;
  late ReadLaterNotifier notifier;

  ReadLaterItem topic(int id, {int post = 3}) => ReadLaterItem(
    topicId: id,
    title: '话题 $id',
    scrollToPostNumber: post,
    excerpt: '第 $post 楼的摘录',
    addedAt: DateTime(2026, 1, id),
  );

  List<ReadLaterItem> items() => container.read(readLaterProvider);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    notifier = container.read(readLaterProvider.notifier);
  });

  test('撤销恢复原顺序、保存时间、楼层和摘录，重载后仍保留期间新增的话题', () {
    for (var id = 1; id <= 3; id++) {
      notifier.add(topic(id));
    }
    final removed = notifier.remove(2)!;
    expect(notifier.remove(2), isNull);
    expect(items().map((e) => e.topicId), [3, 1]);
    notifier.add(topic(4));
    expect(notifier.restore(removed), isTrue);

    container.invalidate(readLaterProvider);
    expect(items().map((e) => e.topicId), [4, 3, 2, 1]);
    expect(items()[2].toJson(), topic(2).toJson());
  });

  test('移除最后一条也能撤销，重复撤销不会覆盖重新加入时的进度', () {
    notifier.add(topic(1));
    final removed = notifier.remove(1)!;
    expect(items(), isEmpty);
    expect(notifier.restore(removed), isTrue);
    expect(items().single.topicId, 1);

    final again = notifier.remove(1)!;
    notifier.add(topic(1, post: 12));
    expect(notifier.restore(again), isTrue);
    expect(items().single.scrollToPostNumber, 12);
  });

  test('空位已被占用时撤销不会挤掉其他话题', () {
    notifier.add(topic(1));
    final removed = notifier.remove(1)!;
    for (var i = 0; i < maxReadLaterItems; i++) {
      notifier.add(topic(i + 2));
    }
    expect(notifier.restore(removed), isFalse);
    expect(notifier.contains(1), isFalse);
    expect(items(), hasLength(maxReadLaterItems));
  });
}
