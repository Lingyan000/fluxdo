import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/browser_tabs.dart';

void main() {
  testWidgets('清空最近关闭同时移除待释放和已释放页面，保留正在浏览的页面', (tester) async {
    final tabs = BrowserTabsController();
    addTearDown(tabs.dispose);
    final active = BrowserTabSession(url: 'https://active.example.org');
    tabs.registerBrowserPage(active);
    final old = tabs.openInBackground(Uri.parse('https://old.example.org'))!;
    final recent = tabs.openInBackground(
      Uri.parse('https://recent.example.org'),
    )!;
    tabs.closeBrowserPage(old, remember: true);
    await tester.pump(BrowserTabsController.undoDuration);
    tabs.closeBrowserPage(recent, remember: true);
    tabs.clearClosedBrowserPages();
    expect(tabs.closedBrowserPages, isEmpty);
    expect(tabs.canReopenBrowserPage, isFalse);
    expect(tabs.reopenLastBrowserPage(), isNull);
    expect(tabs.reopenBrowserPage(old), isNull);
    expect(tabs.reopenBrowserPage(recent), isNull);
    expect(tabs.browserPages, [active]);
    expect(tabs.lastBrowserPage, same(active));
    expect(recent.isClosed, isTrue);
    expect(active.isClosed, isFalse);
  });

  testWidgets('固定页在前，最近关闭支持按项重开和恢复原位置', (tester) async {
    final tabs = BrowserTabsController();
    addTearDown(tabs.dispose);
    final a = BrowserTabSession(url: 'https://a.example.org');
    tabs.registerBrowserPage(a);
    final b = tabs.openInBackground(Uri.parse('https://b.example.org'))!;
    final c = tabs.openInBackground(
      Uri.parse('https://c.example.org'),
      after: b,
    )!;
    tabs.togglePinned(b);
    tabs.moveBrowserPage(a, b);
    expect(tabs.browserPages, [b, a, c]);
    tabs.closeBrowserPage(b, remember: true);
    tabs.closeBrowserPage(c, remember: true);
    expect(tabs.closedBrowserPages, [c, b]);
    expect(tabs.reopenBrowserPage(b), same(b));
    expect(tabs.browserPages, [b, a]);
    expect(tabs.closedBrowserPages, [c]);
    await tester.pump(BrowserTabsController.undoDuration);
    final restored = tabs.reopenBrowserPage(c)!;
    expect(restored.url, c.url);
    expect(restored, isNot(same(c)));
    expect(tabs.reopenBrowserPage(c), isNull);
    expect(tabs.browserPages, [b, a, restored]);
    expect(tabs.closedBrowserPages, isEmpty);
  });

  testWidgets('桌面后台标签保留当前实例，移位后可在撤销超时后按原位置重开', (tester) async {
    final tabs = BrowserTabsController();
    addTearDown(tabs.dispose);
    final first = BrowserTabSession(url: 'https://example.com');
    tabs.registerBrowserPage(first);
    final second = tabs.openInBackground(
      Uri.parse('https://example.org'),
      title: '资料',
    )!;
    final third = tabs.openInBackground(
      Uri.parse('https://example.net'),
      after: second,
    )!;
    expect(tabs.lastBrowserPage, same(first));
    expect(tabs.openInBackground(Uri.parse('about:blank')), isNull);
    tabs.moveBrowserPage(third, first);
    expect(tabs.browserPages, [third, first, second]);
    tabs.closeBrowserPage(first, remember: true);
    await tester.pump(BrowserTabsController.undoDuration);
    final restored = tabs.reopenLastBrowserPage()!;
    expect(restored.url, first.url);
    expect(restored.keepAlive, isNot(same(first.keepAlive)));
    expect(tabs.browserPages, [third, restored, second]);
    expect(tabs.canReopenBrowserPage, isFalse);
  });

  testWidgets('最近关闭的网页按关闭先后逆序恢复，超过撤销期限后不再恢复', (tester) async {
    final tabs = BrowserTabsController();
    addTearDown(tabs.dispose);
    final first = BrowserTabSession(url: 'first');
    final second = BrowserTabSession(url: 'second');
    tabs.registerBrowserPage(first);
    tabs.registerBrowserPage(second);
    tabs.closeBrowserPage(second);
    tabs.closeBrowserPage(first);

    expect(tabs.reopenLastBrowserPage(), same(first));
    expect(tabs.reopenLastBrowserPage(), same(second));
    expect(tabs.reopenLastBrowserPage(), isNull);

    tabs.closeBrowserPage(first);
    await tester.pump(BrowserTabsController.undoDuration);
    expect(tabs.reopenLastBrowserPage(), isNull);
  });

  testWidgets('切换、连续关闭和乱序撤销保留页面次序及各自的实例', (tester) async {
    final tabs = BrowserTabsController();
    var released = 0;
    final pages = List.generate(
      3,
      (i) => BrowserTabSession(
        url: 'https://example.com/$i',
        release: (_) async {
          released++;
        },
      )..hasWebView = true,
    );
    final tokens = pages.map((page) => page.keepAlive).toList();
    for (final page in pages) {
      tabs.registerBrowserPage(page);
      tabs.minimize(page);
    }
    final mini = BrowserTabSession(url: 'mini');
    tabs.minimize(mini);
    final active = (await tabs.take(pages.first))!;
    tabs.registerBrowserPage(active);
    expect(tabs.browserPages, pages);
    expect(tabs.lastBrowserPage, same(active));
    tabs.minimize(active);
    tabs.closeBrowserPage(pages.first);
    tabs.closeBrowserPage(pages[1]);
    expect(tabs.browserPages, [pages.last]);
    expect(tabs.undoCloseBrowserPage(pages.first), isTrue);
    expect(tabs.undoCloseBrowserPage(pages[1]), isTrue);
    expect(tabs.browserPages, pages);
    expect(tabs.browserPages.map((page) => page.keepAlive), tokens);
    await tester.pump(BrowserTabsController.undoDuration);
    expect(released, 0);
    expect(tabs.tabs, contains(mini));
    tabs.dispose();
    await tester.pump();
    expect(released, 3);
  });

  testWidgets('关闭取消正在等待卸载的恢复，撤销超时只释放一次', (tester) async {
    final tabs = BrowserTabsController();
    var released = 0;
    final page =
        BrowserTabSession(
            url: 'page',
            release: (_) async {
              released++;
            },
          )
          ..hasWebView = true
          ..attach();
    tabs.registerBrowserPage(page);
    tabs.minimize(page);
    final stale = tabs.take(page);
    tabs.closeBrowserPage(page);
    expect(tabs.undoCloseBrowserPage(page), isTrue);
    final fresh = tabs.take(page);
    page.detach();
    expect(await stale, isNull);
    expect(await fresh, same(page));
    page.attach();
    tabs.closeBrowserPage(page);
    await tester.pump(BrowserTabsController.undoDuration);
    expect(tabs.undoCloseBrowserPage(page), isFalse);
    expect(released, 0);
    page.detach();
    await page.close();
    expect(released, 1);
    tabs.dispose();
  });
  test('恢复等待旧宿主卸载，连续点击只取出一次且保留同一实例', () async {
    final tabs = BrowserTabsController();
    final tab = BrowserTabSession(url: 'https://example.com');
    final token = tab.keepAlive;
    tab.attach();
    tabs.minimize(tab);
    tabs.minimize(tab);
    expect(tabs.tabs, [tab]);
    var restored = false;
    final first = tabs.take(tab).then((value) {
      restored = true;
      return value;
    });
    expect(await tabs.take(tab), isNull);
    expect(restored, isFalse);
    tab.detach();
    expect(await first, same(tab));
    expect(tab.keepAlive, same(token));
    expect(tabs.tabs, isEmpty);
    tab.attach();
    tab.detach();
    await tab.close();
    tabs.dispose();
  });

  test('退场时关闭不提前销毁原生实例，不恢复已关闭页面且只释放一次', () async {
    var releases = 0;
    final tabs = BrowserTabsController();
    final tab = BrowserTabSession(url: '', release: (_) async => releases++)
      ..hasWebView = true;
    tab.attach();
    tabs.minimize(tab);
    final pending = tabs.take(tab);
    tabs.close(tab);
    await Future<void>.delayed(Duration.zero);
    expect(releases, 0);
    tab.detach();
    expect(await pending, isNull);
    await tab.close();
    await tab.close();
    expect(releases, 1);
    expect(() => tab.attach(), throwsStateError);
    tabs.dispose();
  });

  test('全部关闭释放所有已创建实例，空白未创建页无需平台调用', () async {
    var releases = 0;
    final tabs = BrowserTabsController();
    final a = BrowserTabSession(url: 'a', release: (_) async => releases++)
      ..hasWebView = true;
    final b = BrowserTabSession(url: 'b', release: (_) async => releases++)
      ..hasWebView = true;
    final blank = BrowserTabSession(url: '', release: (_) async => releases++);
    for (final tab in [a, b, blank]) {
      tabs.minimize(tab);
    }
    tabs.closeAll();
    await Future.wait([a.close(), b.close(), blank.close()]);
    expect(tabs.tabs, isEmpty);
    expect(releases, 2);
    tabs.dispose();
  });
}
