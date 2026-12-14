import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/builders/iframe_builder.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/builders/reddit_embed.dart';
import 'package:qjs/qjs.dart';

void main() {
  test('按嵌入类型和来源识别 Reddit 卡片，不改变其他 iframe', () {
    bool matches(String src) => IframeAttributes(
      src: src,
      classes: const {'reddit-onebox'},
    ).isRedditEmbed;
    const url = 'https://embed.reddit.com/r/example/comments/abc/?embed=true';
    expect(matches(url), isTrue);
    expect(
      matches('https://sh.reddit.com/r/example/comments/abc/?embed=true'),
      isTrue,
    );
    expect(
      matches('https://embed.reddit.com.example.test/?embed=true'),
      isFalse,
    );
    expect(matches('https://www.reddit.com/r/example/'), isFalse);
    expect(IframeAttributes(src: url).isRedditEmbed, isFalse);
  });

  test('尺寸脚本在桥就绪后合并同帧变化并忽略无关消息', () {
    final runtime = JSRuntime.create();
    addTearDown(runtime.release);
    final script = RedditEmbed.resizeScript;
    runtime.evaluateJavascript('''
      const events = {}, frames = [], heights = [];
      let height = 420.3, resize;
      const card = {getBoundingClientRect: () => ({height})};
      const document = {
        readyState: 'complete',
        getElementById: () => null,
        querySelector: selector => selector.includes('embed-wrapper') ? card : null
      };
      const location = {origin: 'https://embed.reddit.com'};
      const window = {addEventListener: (event, listener) => events[event] = listener};
      window.top = window;
      class ResizeObserver {
        constructor(fn) { resize = fn; }
        observe(target) { if (target !== card) throw Error('wrong target'); }
      }
      function requestAnimationFrame(fn) { frames.push(fn); }
      function frame() { frames.splice(0).forEach(fn => fn()); }
      function send(data, source = window, origin = location.origin) {
        events.message({source, origin, data});
      }
      ${script.source}
      frame();
      window.flutter_inappwebview = {callHandler(name, value) {
        if (name !== '${RedditEmbed.handler}') throw Error(name);
        heights.push(value);
      }};
      events.flutterInAppWebViewPlatformReady();
      height = 500;
      resize();
      height = 515;
      resize();
      frame();
      resize();
      send('invalid');
      send({type: 'other', data: 100});
      send({type: 'resize.embed', data: 120}, {});
      send({type: 'resize.embed', data: 200}, window, 'https://example.test');
      frame();
      send(JSON.stringify({type: 'resize.embed', data: '380px'}));
      frame();
      send({type: 'resize.embed', data: 433});
      frame();
      if (heights.join() !== '421,515,380,433') throw Error(heights.join());
    ''').release();
  });
}
