// ignore_for_file: implementation_imports

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/animated_svg_document_cache.dart';
import 'package:fluxdo/services/svg_render_hooks.dart';
import 'package:fluxdo/utils/svg_animation_parser.dart';
import 'package:fluxdo/utils/svg_animation_timeline.dart';
import 'package:fluxdo/utils/svg_utils.dart';
import 'package:full_svg_flutter/src/animation/animated_svg_painter.dart';
import 'package:full_svg_flutter/src/animation/css_animations.dart';
import 'package:full_svg_flutter/src/animation/svg_dom.dart';
import 'package:full_svg_flutter/src/animation/svg_parser.dart';

void _paintOnce(
  SvgDocument doc,
  ui.Size size, {
  double time = 0.0,
  bool hasAnimations = true,
  int? frameRevision,
}) {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  AnimatedSvgPainter(
    document: doc,
    hasAnimations: hasAnimations,
    animationTime: time,
    frameRevision: frameRevision,
    clipToViewBox: true,
    renderExtension: FluxdoSvgRenderExtension.instance,
  ).paint(canvas, size);
  final pic = recorder.endRecording();
  pic.dispose();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('持久化 ui.Path 缓存跨 painter 实例复用且不同 fill-rule 不串扰', () {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
  <path id="p1" d="M 10 10 L 90 10 L 90 90 L 10 90 Z" fill="red" fill-rule="nonzero"/>
  <path id="p2" d="M 10 10 L 90 10 L 90 90 L 10 90 Z" fill="blue" fill-rule="evenodd"/>
  <path id="p3" d='path("M 0 0 L 20 20")' stroke="black"/>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    FluxdoSvgRenderExtension.prepareDocument(doc, const []);

    _paintOnce(doc, const ui.Size(100, 100), time: 0.0);
    final p1 = doc.getElementById('p1')!;
    final p2 = doc.getElementById('p2')!;
    final p3 = doc.getElementById('p3')!;

    final path1 = FluxdoSvgRenderExtension.debugCachedNodePath(doc, p1);
    final path2 = FluxdoSvgRenderExtension.debugCachedNodePath(doc, p2);
    final path3 = FluxdoSvgRenderExtension.debugCachedNodePath(doc, p3);

    expect(path1, isNotNull);
    expect(path2, isNotNull);
    expect(path3, isNotNull, reason: 'CSS path("...") 包装应自动解包');
    expect(path1!.fillType, ui.PathFillType.nonZero);
    expect(path2!.fillType, ui.PathFillType.evenOdd);
    expect(identical(path1, path2), isFalse);

    // 下一帧使用全新 AnimatedSvgPainter 实例，必须复用同一份 ui.Path。
    _paintOnce(doc, const ui.Size(100, 100), time: 0.5);
    expect(
      identical(FluxdoSvgRenderExtension.debugCachedNodePath(doc, p1), path1),
      isTrue,
    );
  });

  test('静态 CSS 预求值正确处理优先级、!important 与伪类 revision 失效', () {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
  <style>
    rect { fill: #111111; stroke-width: 2; }
    .card { fill: #222222 !important; opacity: 0.8; }
    #hero { fill: #333333; }
    #hero:hover { fill: #ff0000; }
  </style>
  <rect id="hero" class="card" style="stroke: #00ff00; stroke-width: 4 !important; stroke-width: 1" width="50" height="50"/>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);

    FluxdoSvgRenderExtension.prepareDocument(doc, const []);
    final prep = FluxdoSvgRenderExtension.prepOf(doc)!;
    final hero = doc.getElementById('hero')!;

    expect(prep.cssRulePropsByNode[hero], isNotNull);
    expect(prep.cssRulePropsByNode[hero]!['fill'], '#222222');
    expect(prep.cssRulePropsByNode[hero]!['opacity'], '0.8');
    expect(prep.inlineStyleMapByNode[hero]!['stroke'], '#00ff00');
    expect(prep.inlineStyleMapByNode[hero]!['stroke-width'], '4');

    final sigBefore = FluxdoSvgRenderExtension.pseudoStateSignature(
      doc.pseudoClassState,
    );
    doc.pseudoClassState.setHovered('hero', true);
    final sigAfter = FluxdoSvgRenderExtension.pseudoStateSignature(
      doc.pseudoClassState,
    );
    expect(sigAfter, isNot(sigBefore));
  });

  test('任意深度递归静态子树缓存：深层静态子树、动父静子容器缓存，动态 def 与外部 image 跳过缓存', () {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200" width="200" height="200">
  <defs>
    <linearGradient id="dynGrad">
      <stop offset="0%" stop-color="red">
        <animate attributeName="stop-color" values="red;blue;red" dur="2s" repeatCount="indefinite"/>
      </stop>
      <stop offset="100%" stop-color="green"/>
    </linearGradient>
  </defs>
  <g id="outerAnim">
    <rect id="moving" x="0" y="0" width="20" height="20" fill="red">
      <animate attributeName="x" values="0;50;0" dur="2s" repeatCount="indefinite"/>
    </rect>
    <g id="deepStatic">
      <rect x="0" y="30" width="10" height="10" fill="black"/>
      <circle cx="20" cy="35" r="5" fill="gray"/>
    </g>
    <g id="usesDynDef">
      <rect x="0" y="60" width="30" height="10" fill="url(#dynGrad)"/>
      <circle cx="40" cy="65" r="5" fill="url(#dynGrad)"/>
    </g>
    <g id="hasExtImg">
      <image href="https://example.com/a.png" width="20" height="20"/>
      <rect x="0" y="80" width="10" height="10" fill="blue"/>
    </g>
  </g>
  <g id="movingContainer" transform="translate(0, 0)">
    <animateTransform attributeName="transform" type="translate" from="0 0" to="10 0" dur="2s" repeatCount="indefinite"/>
    <rect x="0" y="100" width="20" height="20" fill="purple"/>
    <circle cx="30" cy="110" r="8" fill="orange"/>
  </g>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    final anims = parseSvgAnimations(doc);
    FluxdoSvgRenderExtension.prepareDocument(doc, anims);
    final prep = FluxdoSvgRenderExtension.prepOf(doc)!;

    final outerAnim = doc.getElementById('outerAnim')!;
    final deepStatic = doc.getElementById('deepStatic')!;
    final usesDynDef = doc.getElementById('usesDynDef')!;
    final hasExtImg = doc.getElementById('hasExtImg')!;
    final movingContainer = doc.getElementById('movingContainer')!;

    expect(prep.staticSubtreeCacheableNodes.contains(outerAnim), isFalse);
    expect(prep.staticSubtreeCacheableNodes.contains(deepStatic), isTrue);
    expect(prep.staticSubtreeCacheableNodes.contains(usesDynDef), isFalse);
    expect(prep.staticSubtreeCacheableNodes.contains(hasExtImg), isFalse);
    expect(prep.staticSubtreeCacheableNodes.contains(movingContainer), isFalse);
    expect(
      prep.staticChildrenCacheableNodes.contains(movingContainer),
      isTrue,
    );

    _paintOnce(doc, const ui.Size(200, 200), time: 0.0);
    final pic1 = FluxdoSvgRenderExtension.debugCachedNodePicture(
      doc,
      deepStatic,
    );
    final childrenPic1 = FluxdoSvgRenderExtension.debugCachedChildrenPicture(
      doc,
      movingContainer,
    );
    expect(pic1, isNotNull);
    expect(childrenPic1, isNotNull);

    // 后续帧直接复用已录制好的 Picture。
    _paintOnce(doc, const ui.Size(200, 200), time: 0.5);
    expect(
      identical(
        FluxdoSvgRenderExtension.debugCachedNodePicture(doc, deepStatic),
        pic1,
      ),
      isTrue,
    );
    expect(
      identical(
        FluxdoSvgRenderExtension.debugCachedChildrenPicture(
          doc,
          movingContainer,
        ),
        childrenPic1,
      ),
      isTrue,
    );

    // 显式失效子节点缓存时，向上连锁清除父子树缓存 Picture。
    deepStatic.children.first.setAttribute('fill', 'yellow');
    FluxdoSvgRenderExtension.invalidateSubtreeCache(
      doc,
      deepStatic.children.first,
    );
    expect(
      FluxdoSvgRenderExtension.debugCachedNodePicture(doc, deepStatic),
      isNull,
    );
  });

  test('支持 transform-origin 的 2D 变换矩阵缓存命中并在变更时更新', () {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
  <rect id="rot" x="20" y="20" width="40" height="40" fill="teal"
        style="transform-box: fill-box; transform-origin: center; transform: rotate(45deg)"/>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    FluxdoSvgRenderExtension.prepareDocument(doc, const []);
    final prep = FluxdoSvgRenderExtension.prepOf(doc)!;

    final rot = doc.getElementById('rot')!;
    expect(prep.staticGeometryNodes.contains(rot), isTrue);

    _paintOnce(doc, const ui.Size(100, 100));
    expect(
      FluxdoSvgRenderExtension.debugCachedTransformOrigin(doc, rot),
      const ui.Offset(40, 40),
    );
    final mat1 = FluxdoSvgRenderExtension.debugCachedTransformMatrix(doc, rot);
    expect(mat1, isNotNull);

    // 下一帧复用完全相同的 Float64List 变换矩阵。
    _paintOnce(doc, const ui.Size(100, 100), time: 1.0);
    expect(
      identical(
        FluxdoSvgRenderExtension.debugCachedTransformMatrix(doc, rot),
        mat1,
      ),
      isTrue,
    );

    // 变更 transform 后重新计算并更新矩阵。
    rot.setAttribute(
      'style',
      'transform-box: fill-box; transform-origin: center; transform: rotate(90deg)',
    );
    _paintOnce(doc, const ui.Size(100, 100), time: 2.0);
    final mat2 = FluxdoSvgRenderExtension.debugCachedTransformMatrix(doc, rot);
    expect(mat2, isNotNull);
    expect(identical(mat2, mat1), isFalse);
  });

  test('SvgAnimationTimeline.seekAndDetectChange 跳过静止帧并在有限动画结束后自动 settle', () {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
  <rect id="box" x="0" y="0" width="20" height="20" fill="red">
    <animate attributeName="x" values="0;50;100" calcMode="discrete"
             begin="1s" dur="2s" fill="freeze"/>
  </rect>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    final anims = parseSvgAnimations(doc);
    final timeline = SvgAnimationTimeline(
      animations: anims,
      rootNode: doc.root,
    );

    expect(timeline.isAllFinite, isTrue);
    // 首帧求值总是返回 changed=true。
    expect(timeline.seekAndDetectChange(Duration.zero), isTrue);
    // 仍在 begin=1s 之前的静止区间：跳过重绘。
    expect(
      timeline.seekAndDetectChange(const Duration(milliseconds: 500)),
      isFalse,
    );
    // 离散跳变到中段值 50：触发重绘。
    expect(
      timeline.seekAndDetectChange(const Duration(milliseconds: 1800)),
      isTrue,
    );
    // 同一离散平台期：跳过重绘。
    expect(
      timeline.seekAndDetectChange(const Duration(milliseconds: 2100)),
      isFalse,
    );
    // 到达终态 100：触发一次终态绘制并进入 settled。
    expect(
      timeline.seekAndDetectChange(const Duration(milliseconds: 3100)),
      isTrue,
    );
    expect(timeline.isSettled, isTrue);
    // 终态之后全部跳过。
    expect(
      timeline.seekAndDetectChange(const Duration(seconds: 10)),
      isFalse,
    );

    // reset 后恢复可再次求值。
    timeline.reset();
    expect(timeline.isSettled, isFalse);
    expect(timeline.seekAndDetectChange(Duration.zero), isTrue);
  });

  test('静态 CSS 预求值对后代选择器与结构伪类按节点隔离，不跨无 id 同 tag 节点串色', () {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50" width="100" height="50">
  <style>
    .red rect { fill: #ff0000; }
    .blue rect { fill: #0000ff; }
    g.seq rect:first-child { stroke: #111111; }
    g.seq rect:last-child { stroke: #222222; }
  </style>
  <g class="red"><rect x="0" y="0" width="20" height="20"/></g>
  <g class="blue"><rect x="25" y="0" width="20" height="20"/></g>
  <g class="seq">
    <rect x="50" y="0" width="20" height="20"/>
    <rect x="75" y="0" width="20" height="20"/>
  </g>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    FluxdoSvgRenderExtension.prepareDocument(doc, const []);
    final prep = FluxdoSvgRenderExtension.prepOf(doc)!;
    final rects = doc.getElementsByTag('rect');
    expect(rects.length, 4);
    expect(prep.cssRulePropsByNode[rects[0]]?['fill'], '#ff0000');
    expect(prep.cssRulePropsByNode[rects[1]]?['fill'], '#0000ff');
    expect(prep.cssRulePropsByNode[rects[2]]?['stroke'], '#111111');
    expect(prep.cssRulePropsByNode[rects[3]]?['stroke'], '#222222');
  });

  test('带单/双引号 url("#dynGrad") 引用动态 defs 不被误判为静态子树，静态 Picture 随视口变化重录', () {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
  <defs>
    <linearGradient id="dynGrad">
      <stop offset="0%" stop-color="red">
        <animate attributeName="stop-color" values="red;blue" dur="2s" repeatCount="indefinite"/>
      </stop>
      <stop offset="100%" stop-color="green"/>
    </linearGradient>
  </defs>
  <g id="quotedRef">
    <rect width="50" height="50" fill="url('#dynGrad')"/>
    <circle cx="70" cy="25" r="20" fill="url('#dynGrad')"/>
  </g>
  <g id="staticGroup">
    <rect width="20" height="20" fill="#333333"/>
    <circle cx="30" cy="10" r="8" fill="#666666"/>
  </g>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    final anims = parseSvgAnimations(doc);
    FluxdoSvgRenderExtension.prepareDocument(doc, anims);
    final prep = FluxdoSvgRenderExtension.prepOf(doc)!;

    expect(
      prep.staticSubtreeCacheableNodes.contains(doc.getElementById('quotedRef')),
      isFalse,
    );
    final staticGroup = doc.getElementById('staticGroup')!;
    expect(prep.staticSubtreeCacheableNodes.contains(staticGroup), isTrue);

    _paintOnce(doc, const ui.Size(100, 100), time: 0.0);
    final pic1 = FluxdoSvgRenderExtension.debugCachedNodePicture(
      doc,
      staticGroup,
    );
    expect(pic1, isNotNull);

    // 视口尺寸变更后自动重新录制 Picture。
    _paintOnce(doc, const ui.Size(200, 200), time: 0.5);
    final pic2 = FluxdoSvgRenderExtension.debugCachedNodePicture(
      doc,
      staticGroup,
    );
    expect(pic2, isNotNull);
    expect(identical(pic2, pic1), isFalse);
  });

  test('持久化 _RenderCache 随 frameRevision 与 gradient stops 更新着色器，不卡死第 0 帧', () async {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 20" width="20" height="20">
  <defs>
    <linearGradient id="g">
      <stop offset="0%" stop-color="#ff0000">
        <animate attributeName="stop-color" values="#ff0000;#0000ff" dur="2s" repeatCount="indefinite"/>
      </stop>
      <stop offset="100%" stop-color="#ff0000">
        <animate attributeName="stop-color" values="#ff0000;#0000ff" dur="2s" repeatCount="indefinite"/>
      </stop>
    </linearGradient>
  </defs>
  <rect width="20" height="20" fill="url(#g)"/>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    final anims = parseSvgAnimations(doc);
    FluxdoSvgRenderExtension.prepareDocument(doc, anims);
    final timeline = SvgAnimationTimeline(
      animations: anims,
      rootNode: doc.root,
    );

    Future<List<int>> renderCenterPixel(Duration t, int rev) async {
      timeline.seek(t);
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      AnimatedSvgPainter(
        document: doc,
        hasAnimations: true,
        animationTime: t.inMicroseconds / 1000000.0,
        frameRevision: rev,
        clipToViewBox: true,
        renderExtension: FluxdoSvgRenderExtension.instance,
      ).paint(canvas, const ui.Size(20, 20));
      final pic = recorder.endRecording();
      final img = await pic.toImage(20, 20);
      pic.dispose();
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      img.dispose();
      final bytes = data!.buffer.asUint8List();
      final idx = (10 * 20 + 10) * 4;
      return bytes.sublist(idx, idx + 4);
    }

    final p0 = await renderCenterPixel(Duration.zero, 1);
    final p1 = await renderCenterPixel(const Duration(seconds: 1), 2);
    expect(p0[0], greaterThan(200)); // 红
    expect(p1[2], greaterThan(100)); // 向蓝过渡
    expect(p1, isNot(p0));
  });

  test('CSS filter: drop-shadow(...) 正常渲染容器内容与偏移阴影，不吞掉整组', () async {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
  <style>
    #scene { filter: drop-shadow(0 12px 6px rgba(0, 0, 0, .6)); }
  </style>
  <rect width="100" height="100" fill="#ffffff"/>
  <g id="scene">
    <rect x="20" y="20" width="40" height="40" fill="#ff0000"/>
  </g>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    final anims = parseSvgAnimations(doc);
    FluxdoSvgRenderExtension.prepareDocument(doc, anims);

    final recorder = ui.PictureRecorder();
    AnimatedSvgPainter(
      document: doc,
      hasAnimations: false,
      clipToViewBox: true,
      renderExtension: FluxdoSvgRenderExtension.instance,
    ).paint(ui.Canvas(recorder), const ui.Size(100, 100));
    final pic = recorder.endRecording();
    final img = await pic.toImage(100, 100);
    pic.dispose();
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    img.dispose();
    final bytes = data!.buffer.asUint8List();

    List<int> pixelAt(int x, int y) {
      final idx = (y * 100 + x) * 4;
      return bytes.sublist(idx, idx + 4);
    }

    // 红色主体位于 (20..60, 20..60)，中心 (40, 40) 必须清晰渲染为红色。
    final fg = pixelAt(40, 40);
    expect(fg[0], greaterThan(220));
    expect(fg[1], lessThan(30));
    expect(fg[2], lessThan(30));

    // 正下方偏移阴影区域 (40, 68) 在白底上应明显变暗。
    final shadow = pixelAt(40, 68);
    expect(shadow[0], lessThan(220));
    expect(shadow[1], lessThan(220));
    expect(shadow[2], lessThan(220));

    // 远离主体和阴影的背景 (90, 90) 保持白色。
    final bg = pixelAt(90, 90);
    expect(bg[0], greaterThan(245));
    expect(bg[1], greaterThan(245));
    expect(bg[2], greaterThan(245));
  });

  test('空 <filter>、未定义 url(#missing) 与未知 CSS 滤镜均安全透传不吞图', () async {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 90 30" width="90" height="30">
  <style>
    .empty { filter: url(#soft); }
    .missing { filter: url(#doesNotExist); }
    .unknown { filter: custom-unknown(10px); }
    .gray { filter: grayscale(100%); }
  </style>
  <defs>
    <filter id="soft" x="-25%" y="-25%" width="150%" height="150%">
    </filter>
  </defs>
  <rect width="90" height="30" fill="#ffffff"/>
  <g class="empty"><rect x="2" y="2" width="18" height="26" fill="#ff0000"/></g>
  <g class="missing"><rect x="24" y="2" width="18" height="26" fill="#00cc00"/></g>
  <g class="unknown"><rect x="46" y="2" width="18" height="26" fill="#0000ff"/></g>
  <g class="gray"><rect x="68" y="2" width="18" height="26" fill="#ff0000"/></g>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    final anims = parseSvgAnimations(doc);
    FluxdoSvgRenderExtension.prepareDocument(doc, anims);

    final recorder = ui.PictureRecorder();
    AnimatedSvgPainter(
      document: doc,
      hasAnimations: false,
      clipToViewBox: true,
      renderExtension: FluxdoSvgRenderExtension.instance,
    ).paint(ui.Canvas(recorder), const ui.Size(90, 30));
    final pic = recorder.endRecording();
    final img = await pic.toImage(90, 30);
    pic.dispose();
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    img.dispose();
    final bytes = data!.buffer.asUint8List();

    List<int> pixelAt(int x, int y) {
      final idx = (y * 90 + x) * 4;
      return bytes.sublist(idx, idx + 4);
    }

    // 空 <filter id="soft">：红块正常渲染
    final pEmpty = pixelAt(11, 15);
    expect(pEmpty[0], greaterThan(220));
    expect(pEmpty[1], lessThan(30));

    // 未定义 url(#doesNotExist)：绿块正常渲染
    final pMissing = pixelAt(33, 15);
    expect(pMissing[1], greaterThan(180));
    expect(pMissing[0], lessThan(30));

    // 未知 CSS 滤镜：蓝块正常渲染
    final pUnknown = pixelAt(55, 15);
    expect(pUnknown[2], greaterThan(220));
    expect(pUnknown[0], lessThan(30));

    // grayscale(100%)：纯红转为等通道灰
    final pGray = pixelAt(77, 15);
    expect((pGray[0] - pGray[1]).abs(), lessThanOrEqualTo(3));
    expect((pGray[1] - pGray[2]).abs(), lessThanOrEqualTo(3));
    expect(pGray[0], lessThan(120));
  });

  test('CSS 注释后的选择器正确解析 transform-box、transform-origin 与 animation-delay', () async {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
  <style>
    /* 缩放注释 */
    @keyframes pulse { 0%, 100% { transform: scale(1); } 50% { transform: scale(2); } }
    .box { /* 内联注释 */ transform-box: fill-box; transform-origin: 50% 50%; animation: pulse 2s linear infinite; }
    .delayed { animation-delay: 0.5s; }
  </style>
  <rect width="100" height="100" fill="#ffffff"/>
  <g id="target" class="box">
    <rect x="45" y="45" width="10" height="10" fill="#ff0000"/>
  </g>
  <g id="delayedTarget" class="box delayed">
    <rect x="10" y="10" width="4" height="4" fill="#00ff00"/>
  </g>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    final anims = parseSvgAnimations(doc);
    FluxdoSvgRenderExtension.prepareDocument(doc, anims);

    // 验证紧跟注释后的选择器不被污染，且延迟正确叠加。
    expect(
      doc.cssSelectorRules!.any((r) => r.selector.contains('/*')),
      isFalse,
    );
    final delayedAnim = anims.firstWhere(
      (a) => a.targetNode.id == 'delayedTarget',
    );
    expect(delayedAnim.begin, const Duration(milliseconds: 500));

    // t=1s 时 target 放大 2 倍，因 transform-box: fill-box; transform-origin: 50% 50%
    // 生效，中心仍牢牢固定在 (50, 50)（若失效绕原点放大则会飞到 (90..110, 90..110)）。
    final tl = SvgAnimationTimeline(animations: anims, rootNode: doc.root);
    tl.seek(const Duration(seconds: 1));
    final recorder = ui.PictureRecorder();
    AnimatedSvgPainter(
      document: doc,
      hasAnimations: true,
      animationTime: 1.0,
      clipToViewBox: true,
      renderExtension: FluxdoSvgRenderExtension.instance,
    ).paint(ui.Canvas(recorder), const ui.Size(100, 100));
    final pic = recorder.endRecording();
    final img = await pic.toImage(100, 100);
    pic.dispose();
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    img.dispose();
    final bytes = data!.buffer.asUint8List();

    List<int> pixelAt(int x, int y) {
      final idx = (y * 100 + x) * 4;
      return bytes.sublist(idx, idx + 4);
    }

    final center = pixelAt(50, 50);
    expect(center[0], greaterThan(220));
    expect(center[1], lessThan(30));

    // 原点缩放漂移位置 (95, 95) 应保持白底。
    final drifted = pixelAt(95, 95);
    expect(drifted[0], greaterThan(245));
    expect(drifted[1], greaterThan(245));
  });

  test('入口隐形剪枝跳过 opacity=0 与无子覆写的 visibility:hidden，同时保留子元素 visibility:visible', () async {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 90 30" width="90" height="30">
  <rect width="90" height="30" fill="#ffffff"/>
  <g id="zeroOp" opacity="0">
    <rect x="2" y="2" width="20" height="26" fill="#ff0000" visibility="visible"/>
  </g>
  <g id="pureHidden" visibility="hidden">
    <rect x="32" y="2" width="20" height="26" fill="#00ff00"/>
  </g>
  <g id="hiddenWithVisibleChild" visibility="hidden">
    <rect x="62" y="2" width="20" height="26" fill="#0000ff" visibility="visible"/>
  </g>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    final prep = FluxdoSvgRenderExtension.prepareDocument(doc, const []);

    expect(
      prep.prunableHiddenNodes.contains(doc.getElementById('pureHidden')),
      isTrue,
    );
    expect(
      prep.prunableHiddenNodes.contains(
        doc.getElementById('hiddenWithVisibleChild'),
      ),
      isFalse,
      reason: '子元素声明 visibility:visible 时不可整棵剪枝',
    );

    final recorder = ui.PictureRecorder();
    AnimatedSvgPainter(
      document: doc,
      hasAnimations: false,
      clipToViewBox: true,
      renderExtension: FluxdoSvgRenderExtension.instance,
    ).paint(ui.Canvas(recorder), const ui.Size(90, 30));
    final pic = recorder.endRecording();
    final img = await pic.toImage(90, 30);
    pic.dispose();
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    img.dispose();
    final bytes = data!.buffer.asUint8List();

    List<int> pixelAt(int x, int y) {
      final idx = (y * 90 + x) * 4;
      return bytes.sublist(idx, idx + 4);
    }

    // opacity=0 组：即使子元素 visibility:visible 也完全透明（白底）。
    expect(pixelAt(12, 15)[0], greaterThan(245));
    expect(pixelAt(12, 15)[1], greaterThan(245));
    // 纯 visibility:hidden 组：剪枝不绘制（白底）。
    expect(pixelAt(42, 15)[0], greaterThan(245));
    expect(pixelAt(42, 15)[2], greaterThan(245));
    // visibility:hidden 下子元素覆写 visible：蓝块必须正常绘制！
    final pBlue = pixelAt(72, 15);
    expect(pBlue[2], greaterThan(220));
    expect(pBlue[0], lessThan(30));
  });

  test('混合容器连续静态兄弟合批缓存，且含静态滤镜的静子容器启用异步按需 LRU 位图化', () async {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 60" width="120" height="60">
  <defs>
    <filter id="glow"><feGaussianBlur stdDeviation="2"/></filter>
  </defs>
  <g id="mixed">
    <rect x="0" y="0" width="20" height="20" fill="#111111"/>
    <circle cx="30" cy="10" r="8" fill="#222222"/>
    <rect id="mover" x="50" y="0" width="10" height="10" fill="#ff0000">
      <animate attributeName="x" values="50;70;50" dur="2s" repeatCount="indefinite"/>
    </rect>
  </g>
  <g id="card0" opacity="1">
    <animate attributeName="opacity" values="1;0.5;1" dur="2s" repeatCount="indefinite"/>
    <rect x="0" y="30" width="100" height="20" fill="#eeeeee"/>
    <path d="M 10 40 L 90 40" stroke="#9900ff" stroke-width="4" filter="url(#glow)"/>
  </g>
  <g id="card1" opacity="1">
    <animate attributeName="opacity" values="1;0.5;1" dur="2s" repeatCount="indefinite"/>
    <rect x="0" y="30" width="100" height="20" fill="#dddddd"/>
    <path d="M 10 40 L 90 40" stroke="#0099ff" stroke-width="4" filter="url(#glow)"/>
  </g>
  <g id="card2" opacity="1">
    <animate attributeName="opacity" values="1;0.5;1" dur="2s" repeatCount="indefinite"/>
    <rect x="0" y="30" width="100" height="20" fill="#cccccc"/>
    <path d="M 10 40 L 90 40" stroke="#00ff99" stroke-width="4" filter="url(#glow)"/>
  </g>
  <g id="card3" opacity="1">
    <animate attributeName="opacity" values="1;0.5;1" dur="2s" repeatCount="indefinite"/>
    <rect x="0" y="30" width="100" height="20" fill="#bbbbbb"/>
    <path d="M 10 40 L 90 40" stroke="#ff9900" stroke-width="4" filter="url(#glow)"/>
  </g>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    final anims = parseSvgAnimations(doc);
    final prep = FluxdoSvgRenderExtension.prepareDocument(doc, anims);

    final mixed = doc.getElementById('mixed')!;
    final card0 = doc.getElementById('card0')!;
    final card1 = doc.getElementById('card1')!;
    final card2 = doc.getElementById('card2')!;
    final card3 = doc.getElementById('card3')!;

    expect(prep.hasAnimatedDefinitions, isFalse);
    expect(prep.siblingRunsByContainer[mixed], isNotEmpty);
    expect(prep.staticChildrenCacheableNodes.contains(card0), isTrue);
    expect(prep.filterBackedStaticNodes.contains(card0), isTrue);

    // 首帧以 Picture 无阻塞画出并在后台异步烤制位图。
    _paintOnce(doc, const ui.Size(120, 60), time: 0.0, frameRevision: 1);

    final runPic = FluxdoSvgRenderExtension.debugCachedSiblingRunPicture(
      doc,
      mixed,
      0,
    );
    expect(runPic, isNotNull);

    // 等待后台异步 toImage 完成，验证 4 张卡片严格遵守 LRU 上限 3 张。
    final cards = [card0, card1, card2, card3];
    for (var i = 0; i < 40; i++) {
      final cachedCount = cards
          .where((c) => FluxdoSvgRenderExtension.debugCachedRasterImage(doc, c) != null)
          .length;
      if (cachedCount == 3) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final finalCachedCount = cards
        .where((c) => FluxdoSvgRenderExtension.debugCachedRasterImage(doc, c) != null)
        .length;
    expect(finalCachedCount, 3);

    // 下一帧兄弟合批 Picture 跨帧复用。
    _paintOnce(doc, const ui.Size(120, 60), time: 0.5, frameRevision: 2);
    expect(
      identical(
        FluxdoSvgRenderExtension.debugCachedSiblingRunPicture(doc, mixed, 0),
        runPic,
      ),
      isTrue,
    );
  });

  test('SvgAnimationTimeline 恒定平台段快路径与循环/交替/离散边界求值精确一致', () {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
  <style>
    @keyframes plateau {
      0% { opacity: 1; visibility: visible; }
      20% { opacity: 0; visibility: hidden; }
      80% { opacity: 0; visibility: hidden; }
      100% { opacity: 1; visibility: visible; }
    }
    .p { animation: plateau 10s linear infinite; }
  </style>
  <rect id="r" class="p" width="20" height="20" fill="red"/>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    final anims = parseSvgAnimations(doc);
    final tl = SvgAnimationTimeline(animations: anims, rootNode: doc.root);
    final rect = doc.getElementById('r')!;

    // t=0s：首帧必返回 changed=true，opacity=1
    expect(tl.seekAndDetectChange(Duration.zero), isTrue);
    expect((rect.getAttributeValue('opacity') as num).toDouble(), closeTo(1.0, 1e-3));

    // t=1s：处于 0%->20% 过渡段，opacity=0.5
    expect(tl.seekAndDetectChange(const Duration(seconds: 1)), isTrue);
    expect((rect.getAttributeValue('opacity') as num).toDouble(), closeTo(0.5, 1e-2));

    // t=3s：进入 20%->80% 恒定平台段，opacity=0
    expect(tl.seekAndDetectChange(const Duration(seconds: 3)), isTrue);
    expect((rect.getAttributeValue('opacity') as num).toDouble(), closeTo(0.0, 1e-3));

    // t=5s、t=7s：仍在同一恒定平台段内，直接 O(1) 跳过返回 false
    expect(tl.seekAndDetectChange(const Duration(seconds: 5)), isFalse);
    expect(tl.seekAndDetectChange(const Duration(seconds: 7)), isFalse);

    // t=9s：离开恒定段进入 80%->100% 过渡段，opacity 恢复到 ~0.5
    expect(tl.seekAndDetectChange(const Duration(seconds: 9)), isTrue);
    expect((rect.getAttributeValue('opacity') as num).toDouble(), closeTo(0.5, 1e-2));
  });

  test('SvgAnimationTimeline 按内容推导运动需求档位，并在同图动静阶段之间自动升降频', () {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 60" width="200" height="60">
  <style>
    @keyframes fly {
      0% { transform: translate(0px, 0px); }
      20% { transform: translate(80px, 0px); }
      80% { transform: translate(80px, 0px); }
      100% { transform: translate(0px, 0px); }
    }
    @keyframes breath {
      0%, 100% { opacity: 0.3; }
      50% { opacity: 0.9; }
    }
    .mover { animation: fly 10s linear infinite; }
    .sign { animation: breath 10s linear infinite; }
  </style>
  <rect id="m" class="mover" width="20" height="20" fill="#ff0000"/>
  <rect id="s" class="sign" x="0" y="30" width="20" height="20" fill="#0000ff"/>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    final anims = parseSvgAnimations(doc);
    final tl = SvgAnimationTimeline(animations: anims, rootNode: doc.root);

    // 整图含 2s 位移过渡段 -> 整体为 high（内联 60 / 大图 60）。
    expect(tl.overallMotionDemand, SvgMotionDemand.high);
    expect(tl.overallMotionDemand.inlineFps, 60);
    expect(tl.overallMotionDemand.viewerFps, 60);

    // 阶段 1（0~2s）：位移活跃，保持 high（60 FPS）。
    tl.seekAndDetectChange(Duration.zero);
    tl.seekAndDetectChange(const Duration(milliseconds: 500));
    expect(tl.currentMotionDemand, SvgMotionDemand.high);

    // 阶段 2（2~8s）：位移进入恒定平台段，仅剩 5s 慢呼吸 opacity（low=20 FPS）。
    // 先落在 3.0s 触发降档计时，3.2s 仍在 350ms 防抖保持窗口内，3.5s 后平滑回落到 low。
    tl.seekAndDetectChange(const Duration(milliseconds: 3000));
    tl.seekAndDetectChange(const Duration(milliseconds: 3200));
    expect(tl.currentMotionDemand, SvgMotionDemand.high);
    tl.seekAndDetectChange(const Duration(milliseconds: 3600));
    expect(tl.currentMotionDemand, SvgMotionDemand.low);
    expect(tl.currentMotionDemand.inlineFps, 20);

    // 阶段 3（8~10s）：再次进入位移过渡段，无延迟瞬间拉回 high（60 FPS）。
    tl.seekAndDetectChange(const Duration(milliseconds: 8500));
    expect(tl.currentMotionDemand, SvgMotionDemand.high);
  });

  test('带非可见性内联 style 的隐藏节点与隐形包装 <g> 快速剪枝生效，且多 pass drop-shadow 渲染精确', () async {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 60" width="100" height="60">
  <style>
    @keyframes hide { 0%, 100% { opacity: 0; } }
    .h { animation: hide 4s linear infinite; }
    .shadowBox { filter: drop-shadow(4px 4px 2px rgba(0, 0, 0, 0.5)); }
  </style>
  <rect width="100" height="60" fill="#ffffff"/>
  <g id="wrapper" transform="translate(10, 10)">
    <g id="hiddenInner" class="h">
      <rect width="30" height="30" fill="#ff0000"/>
    </g>
  </g>
  <text id="styledHidden" x="50" y="30" class="h" style="font-size: 16px;">HIDDEN</text>
  <g id="shadowGroup" class="shadowBox">
    <rect x="20" y="15" width="30" height="25" fill="#0066ff"/>
  </g>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    final anims = parseSvgAnimations(doc);
    FluxdoSvgRenderExtension.prepareDocument(doc, anims);
    final tl = SvgAnimationTimeline(animations: anims, rootNode: doc.root);
    tl.seekAndDetectChange(Duration.zero);

    final ext = FluxdoSvgRenderExtension.instance;
    expect(ext.isFastPrunableHidden(doc, doc.getElementById('wrapper')!), isTrue);
    expect(
      ext.isFastPrunableHidden(doc, doc.getElementById('styledHidden')!),
      isTrue,
    );
    expect(
      ext.isFastPrunableHidden(doc, doc.getElementById('shadowGroup')!),
      isFalse,
    );

    // 多 pass drop-shadow 单次录制复用：本体蓝色块与右下方阴影必须都正确绘制。
    final recorder = ui.PictureRecorder();
    AnimatedSvgPainter(
      document: doc,
      hasAnimations: true,
      animationTime: 0.0,
      clipToViewBox: true,
      renderExtension: ext,
    ).paint(ui.Canvas(recorder), const ui.Size(100, 60));
    final pic = recorder.endRecording();
    final img = await pic.toImage(100, 60);
    pic.dispose();
    final bytes = (await img.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    ))!.buffer.asUint8List();
    img.dispose();

    List<int> px(int x, int y) {
      final i = (y * 100 + x) * 4;
      return bytes.sublist(i, i + 4);
    }

    // 本体内部 (30, 25) 为蓝色
    expect(px(30, 25)[2], greaterThan(220));
    expect(px(30, 25)[0], lessThan(30));
    // 右下方阴影区 (52, 42) 明显暗于纯白底
    expect(px(52, 42)[0], lessThan(225));
  });

  test('全局引擎优化：DOM O(1) ID 索引、文档属性存在剪枝、<use> CSS 缓存与动画文字透明度解耦', () async {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 80" width="120" height="80">
  <style>
    .accent { fill: #e53935; }
    .fadeText { font: italic 700 22px sans-serif; fill: #000000; animation: fade 4s linear infinite; }
    @keyframes fade { 0% { opacity: 0.35; } 100% { opacity: 0.9; } }
  </style>
  <defs>
    <rect id="dot" width="16" height="16" class="accent"/>
  </defs>
  <rect width="120" height="80" fill="#ffffff"/>
  <use id="u1" href="#dot" x="8" y="8"/>
  <use id="u2" href="#dot" x="32" y="8"/>
  <text id="label" class="fadeText" x="10" y="60">HELLO</text>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    final anims = parseSvgAnimations(doc);
    FluxdoSvgRenderExtension.prepareDocument(doc, anims);
    final tl = SvgAnimationTimeline(animations: anims, rootNode: doc.root);
    final ext = FluxdoSvgRenderExtension.instance;

    // 1. O(1) ID 索引命中及动态新增子节点后自动失效重建。
    expect(doc.getElementById('dot'), isNotNull);
    expect(doc.getElementById('missing-id'), isNull);
    final added = SvgNode(tagName: 'g', id: 'dynamic-added');
    doc.root.addChild(added);
    expect(identical(doc.getElementById('dynamic-added'), added), isTrue);

    // 2. 文档级属性存在剪枝：未出现冷门属性直接 false，shorthand `font` 展开项返回 true。
    expect(ext.documentHasProperty(doc, 'unicode-bidi'), isFalse);
    expect(ext.documentHasProperty(doc, 'mask'), isFalse);
    expect(ext.documentHasProperty(doc, 'writing-mode'), isFalse);
    expect(ext.documentHasProperty(doc, 'font-size'), isTrue);
    expect(ext.documentHasProperty(doc, 'font-weight'), isTrue);
    expect(ext.documentHasProperty(doc, 'opacity'), isTrue);

    // 3. <use> 实例样式渲染与动画文字透明度变化（0.35 vs 0.9）均像素准确。
    Future<List<int>> renderRgba(Duration t, int rev) async {
      tl.seekAndDetectChange(t);
      final rec = ui.PictureRecorder();
      AnimatedSvgPainter(
        document: doc,
        hasAnimations: true,
        animationTime: t.inMicroseconds / 1000000.0,
        frameRevision: rev,
        clipToViewBox: true,
        renderExtension: ext,
      ).paint(ui.Canvas(rec), const ui.Size(120, 80));
      final pic = rec.endRecording();
      final img = await pic.toImage(120, 80);
      pic.dispose();
      final bytes = (await img.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!.buffer.asUint8List();
      img.dispose();
      return bytes;
    }

    final f0 = await renderRgba(Duration.zero, 1);
    final f1 = await renderRgba(const Duration(seconds: 3), 2);

    // 两个 <use> 均按 .accent 渲染为红色
    for (final cx in [16, 40]) {
      final idx = (16 * 120 + cx) * 4;
      expect(f0[idx], greaterThan(200));
      expect(f0[idx + 1], lessThan(80));
    }

    // 统计文字区域（y=36..68）平均灰度：t=3s（高透明度）显著比 t=0s（低透明度）更暗
    double meanLuma(List<int> rgba) {
      var sum = 0;
      var count = 0;
      for (var y = 36; y < 68; y++) {
        for (var x = 8; x < 100; x++) {
          final i = (y * 120 + x) * 4;
          sum += rgba[i] + rgba[i + 1] + rgba[i + 2];
          count += 3;
        }
      }
      return sum / count;
    }

    final luma0 = meanLuma(f0);
    final luma1 = meanLuma(f1);
    expect(luma0, lessThan(254.0), reason: 't=0s 透明文字应正常绘制可见');
    expect(luma1, lessThan(luma0 - 1.5), reason: 't=3s 更高 opacity 的文字应显著更深');
  });

  test('CssRuleIndex 规则桶索引保持原声明序、对重复 class 去重且与 parseSvgAnimations 级联一致', () {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 80" width="120" height="80">
  <style>
    @keyframes fadeA { from { opacity: 0.2; } to { opacity: 0.8; } }
    @keyframes fadeB { from { opacity: 0.9; } to { opacity: 0.1; } }
    rect { animation: fadeA 2s linear infinite; }
    .box { animation-duration: 4s; }
    .wrap .box { animation-delay: 1s; }
    #hero { animation-name: fadeB; }
    .other, #combo { animation: fadeA 3s linear infinite; }
    .dup { opacity: 0.5; }
  </style>
  <g class="wrap">
    <rect id="hero" class="box box dup dup" x="0" y="0" width="20" height="20" style="animation-delay: 0.5s"/>
    <circle id="combo" cx="40" cy="20" r="10"/>
  </g>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);

    final rules = doc.cssSelectorRules ?? const <CssSelectorRule>[];
    final index = CssRuleIndex(rules);
    final candidates = index.candidatesFor(
      tagName: 'rect',
      id: 'hero',
      classes: const ['box', 'box', 'dup', 'dup'],
    );
    // 候选按原声明序严格递增且不因重复 class 重复产出同一条规则。
    for (var i = 1; i < candidates.length; i++) {
      expect(candidates[i].order, greaterThan(candidates[i - 1].order));
    }

    final anims = parseSvgAnimations(doc);
    final heroAnims = anims.where((a) => a.targetNode.id == 'hero').toList();
    final comboAnims = anims.where((a) => a.targetNode.id == 'combo').toList();
    expect(heroAnims, hasLength(1));
    expect(heroAnims.first.dur, const Duration(seconds: 4));
    expect(heroAnims.first.begin, const Duration(milliseconds: 500));
    expect(heroAnims.first.values, ['0.9', '0.1']);
    expect(comboAnims, hasLength(1));
    expect(comboAnims.first.dur, const Duration(seconds: 3));
    expect(comboAnims.first.values, ['0.2', '0.8']);
  });

  test('静态自包含 <use> 模板命中 Picture 缓存且带不同 fill 覆盖的实例隔离不串色', () async {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 60" width="120" height="60">
  <defs>
    <g id="fixedStar">
      <rect x="0" y="0" width="16" height="16" fill="#22c55e"/>
      <circle cx="8" cy="8" r="4" fill="#ffffff"/>
    </g>
    <g id="tintedBadge">
      <rect x="0" y="0" width="16" height="16"/>
    </g>
  </defs>
  <use id="u1" href="#fixedStar" x="4" y="4"/>
  <use id="u2" href="#fixedStar" x="28" y="4"/>
  <use id="c1" href="#tintedBadge" x="56" y="4" fill="#ef4444"/>
  <use id="c2" href="#tintedBadge" x="84" y="4" fill="#3b82f6"/>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    FluxdoSvgRenderExtension.prepareDocument(doc, const []);
    final prep = FluxdoSvgRenderExtension.prepOf(doc)!;
    final fixedStar = doc.getElementById('fixedStar')!;
    final tintedBadge = doc.getElementById('tintedBadge')!;

    expect(
      prep.staticUseTemplateNodes.contains(fixedStar),
      isTrue,
      reason: '自包含静态模板应命中 <use> Picture 缓存',
    );
    expect(
      prep.staticUseTemplateNodes.contains(tintedBadge),
      isFalse,
      reason: '依赖父 <use> 可继承 fill 的模板必须拒绝合并缓存，防止串色',
    );

    Future<List<int>> render(bool withExt) async {
      final rec = ui.PictureRecorder();
      AnimatedSvgPainter(
        document: doc,
        hasAnimations: false,
        clipToViewBox: true,
        renderExtension: withExt ? FluxdoSvgRenderExtension.instance : null,
      ).paint(ui.Canvas(rec), const ui.Size(120, 60));
      final pic = rec.endRecording();
      final img = await pic.toImage(120, 60);
      pic.dispose();
      final bytes = (await img.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!.buffer.asUint8List();
      img.dispose();
      return bytes;
    }

    final optBytes = await render(true);
    final baseBytes = await render(false);

    expect(
      FluxdoSvgRenderExtension.debugCachedNodePicture(doc, fixedStar),
      isNotNull,
    );
    expect(
      FluxdoSvgRenderExtension.debugCachedNodePicture(doc, tintedBadge),
      isNull,
    );

    // c1 应为红色，c2 应为蓝色，绝不能串色。
    final c1Idx = (12 * 120 + 64) * 4;
    final c2Idx = (12 * 120 + 92) * 4;
    expect(optBytes[c1Idx], greaterThan(200));
    expect(optBytes[c1Idx + 2], lessThan(80));
    expect(optBytes[c2Idx + 2], greaterThan(200));
    expect(optBytes[c2Idx], lessThan(80));

    // 与无优化基线逐像素完全一致。
    for (var i = 0; i < optBytes.length; i++) {
      expect((optBytes[i] - baseBytes[i]).abs(), lessThanOrEqualTo(1));
    }
  });

  test('静态路径 getPathMetrics 缓存复用且 stroke-dashoffset 动画与基线像素零偏差', () async {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 40" width="120" height="40">
  <style>
    @keyframes dash { from { stroke-dashoffset: 0; } to { stroke-dashoffset: -40; } }
    #wave { fill: none; stroke: #38bdf8; stroke-width: 3; stroke-dasharray: 12 8; animation: dash 2s linear infinite; }
  </style>
  <path id="wave" d="M 8 20 Q 40 4 64 20 T 112 20"/>
</svg>''';
    final docOpt = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    final docBase = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(() {
      docOpt.dispose();
      docBase.dispose();
    });

    final animsOpt = parseSvgAnimations(docOpt);
    final animsBase = parseSvgAnimations(docBase);
    FluxdoSvgRenderExtension.prepareDocument(docOpt, animsOpt);
    final tlOpt = SvgAnimationTimeline(
      animations: animsOpt,
      rootNode: docOpt.root,
    );
    final tlBase = SvgAnimationTimeline(
      animations: animsBase,
      rootNode: docBase.root,
    );

    Future<List<int>> render(
      SvgDocument d,
      SvgAnimationTimeline tl,
      Duration t,
      bool withExt,
      int rev,
    ) async {
      tl.seekAndDetectChange(t);
      final rec = ui.PictureRecorder();
      AnimatedSvgPainter(
        document: d,
        hasAnimations: true,
        animationTime: t.inMicroseconds / 1000000.0,
        frameRevision: rev,
        clipToViewBox: true,
        renderExtension: withExt ? FluxdoSvgRenderExtension.instance : null,
      ).paint(ui.Canvas(rec), const ui.Size(120, 40));
      final pic = rec.endRecording();
      final img = await pic.toImage(120, 40);
      pic.dispose();
      final bytes = (await img.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!.buffer.asUint8List();
      img.dispose();
      return bytes;
    }

    final opt0 = await render(docOpt, tlOpt, Duration.zero, true, 1);
    final base0 = await render(docBase, tlBase, Duration.zero, false, 1);
    final waveNode = docOpt.getElementById('wave')!;
    final cachedPath = FluxdoSvgRenderExtension.debugCachedNodePath(
      docOpt,
      waveNode,
    );
    expect(cachedPath, isNotNull);
    final metrics1 = FluxdoSvgRenderExtension.instance.getPathMetrics(
      docOpt,
      cachedPath!,
    );
    final metrics2 = FluxdoSvgRenderExtension.instance.getPathMetrics(
      docOpt,
      cachedPath,
    );
    expect(metrics1, isNotNull);
    expect(identical(metrics1, metrics2), isTrue);

    final optMid = await render(
      docOpt,
      tlOpt,
      const Duration(milliseconds: 900),
      true,
      2,
    );
    final baseMid = await render(
      docBase,
      tlBase,
      const Duration(milliseconds: 900),
      false,
      2,
    );

    for (var i = 0; i < opt0.length; i++) {
      expect(opt0[i], base0[i]);
      expect(optMid[i], baseMid[i]);
    }
  });

  test('AnimatedSvgDocumentCache 跨次加载命中文档与时间轴缓存且 preview/play 独立 seek', () async {
    AnimatedSvgDocumentCache.clear();
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 80 40" width="80" height="40">
  <rect id="bar" x="0" y="10" width="10" height="20" fill="#22c55e">
    <animate attributeName="x" from="0" to="60" dur="2s" repeatCount="indefinite"/>
  </rect>
</svg>''';

    final before = await AnimatedSvgDocumentCache.parseCount();
    final (previewDoc, previewAnims) = await AnimatedSvgDocumentCache.load(
      svg,
      preview: true,
    );
    final afterFirst = await AnimatedSvgDocumentCache.parseCount();
    final (playDoc, playAnims) = await AnimatedSvgDocumentCache.load(
      svg,
      preview: false,
    );
    final afterSecond = await AnimatedSvgDocumentCache.parseCount();
    addTearDown(() {
      previewDoc.dispose();
      playDoc.dispose();
    });

    expect(afterFirst, before + 1);
    expect(afterSecond, afterFirst, reason: '相同源码二次加载应命中 worker 文档缓存');
    expect(previewAnims, hasLength(1));
    expect(playAnims, hasLength(1));
    expect(
      double.parse(previewDoc.getElementById('bar')!.getAttributeValue('x').toString()),
      greaterThan(0),
      reason: 'preview 应已 seek 到预览代表帧',
    );
    expect(
      double.parse(playDoc.getElementById('bar')!.getAttributeValue('x').toString()),
      closeTo(0, 0.01),
      reason: 'play 应独立从 t=0 开始且不与 preview 互相污染',
    );
  });

  test('无 viewBox 的 <symbol> 百分比与两层嵌套 <use> 均不误共享 Picture 且零串色', () async {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 160 80" width="160" height="80">
  <defs>
    <symbol id="pctSym">
      <rect x="0" y="0" width="50%" height="20" fill="#22c55e"/>
    </symbol>
    <g id="leaf">
      <rect x="0" y="0" width="16" height="16"/>
    </g>
    <g id="wrapper">
      <use href="#leaf" x="0" y="0"/>
      <use href="#leaf" x="20" y="0"/>
    </g>
  </defs>
  <use href="#pctSym" x="0" y="0" width="20" height="20"/>
  <use href="#pctSym" x="40" y="0" width="80" height="20"/>
  <use href="#wrapper" x="0" y="40" fill="#ef4444"/>
  <use href="#wrapper" x="60" y="40" fill="#3b82f6"/>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    FluxdoSvgRenderExtension.prepareDocument(doc, const []);
    final prep = FluxdoSvgRenderExtension.prepOf(doc)!;
    final pctSym = doc.getElementById('pctSym')!;
    final leaf = doc.getElementById('leaf')!;

    expect(
      prep.staticUseTemplateNodes.contains(pctSym.children.first),
      isFalse,
      reason: '无 viewBox 的 <symbol> 百分比子节点不能跨尺寸 <use> 实例共享 Picture',
    );
    expect(
      prep.staticUseTemplateNodes.contains(leaf),
      isFalse,
      reason: '两层嵌套 <use> 外层传不同 fill 时，内层 leaf 必须拒绝合并缓存以防串色',
    );

    Future<List<int>> render(bool withExt) async {
      final rec = ui.PictureRecorder();
      AnimatedSvgPainter(
        document: doc,
        hasAnimations: false,
        clipToViewBox: true,
        renderExtension: withExt ? FluxdoSvgRenderExtension.instance : null,
      ).paint(ui.Canvas(rec), const ui.Size(160, 80));
      final pic = rec.endRecording();
      final img = await pic.toImage(160, 80);
      pic.dispose();
      final bytes = (await img.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!.buffer.asUint8List();
      img.dispose();
      return bytes;
    }

    final opt = await render(true);
    final base = await render(false);

    // 左侧两层嵌套实例应为红，右侧应为蓝。
    final redIdx = (48 * 160 + 8) * 4;
    final blueIdx = (48 * 160 + 68) * 4;
    expect(opt[redIdx], greaterThan(200));
    expect(opt[redIdx + 2], lessThan(80));
    expect(opt[blueIdx + 2], greaterThan(200));
    expect(opt[blueIdx], lessThan(80));

    for (var i = 0; i < opt.length; i++) {
      expect((opt[i] - base[i]).abs(), lessThanOrEqualTo(1));
    }
  });

  test('带 syncbase 依赖动画的文档在 preview -> play -> preview 往返下与全新解析等价', () async {
    AnimatedSvgDocumentCache.clear();
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 40" width="100" height="40">
  <rect id="a" x="0" y="0" width="10" height="10" fill="red">
    <animate id="animA" attributeName="x" from="0" to="40" begin="0s" dur="2s" fill="freeze"/>
  </rect>
  <rect id="b" x="0" y="20" width="10" height="10" fill="blue">
    <animate attributeName="x" from="0" to="50" begin="animA.begin+0.5s" dur="1.5s" fill="freeze"/>
  </rect>
</svg>''';

    final (preview1, _) = await AnimatedSvgDocumentCache.load(
      svg,
      preview: true,
    );
    final (play1, _) = await AnimatedSvgDocumentCache.load(
      svg,
      preview: false,
    );
    final (preview2, _) = await AnimatedSvgDocumentCache.load(
      svg,
      preview: true,
    );
    addTearDown(() {
      preview1.dispose();
      play1.dispose();
      preview2.dispose();
    });

    // 与全新解析的 t=0 对照：play 起点 b 的 x 必须仍为 0，不能受此前 preview seek 污染。
    final freshPlay = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(freshPlay.dispose);
    final freshAnims = parseSvgAnimations(freshPlay);
    final freshTl = SvgAnimationTimeline(
      animations: freshAnims,
      rootNode: freshPlay.root,
    );
    freshTl.seek(Duration.zero);

    expect(
      play1.getElementById('a')!.getAttributeValue('x').toString(),
      freshPlay.getElementById('a')!.getAttributeValue('x').toString(),
    );
    expect(
      play1.getElementById('b')!.getAttributeValue('x').toString(),
      freshPlay.getElementById('b')!.getAttributeValue('x').toString(),
    );
    expect(
      preview2.getElementById('b')!.getAttributeValue('x').toString(),
      preview1.getElementById('b')!.getAttributeValue('x').toString(),
    );
  });

  test('resolvePolygonPath 切换 fill-rule 时释放旧 Path 弧长引用不累积', () {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
  <polygon id="poly" points="10,10 90,10 50,90" fill="red"/>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    FluxdoSvgRenderExtension.prepareDocument(doc, const []);
    final poly = doc.getElementById('poly')!;
    final ext = FluxdoSvgRenderExtension.instance;

    ui.Path makePath() => ui.Path()
      ..moveTo(10, 10)
      ..lineTo(90, 10)
      ..lineTo(50, 90)
      ..close();

    final first = ext.resolvePolygonPath(
      doc,
      poly,
      '10,10 90,10 50,90',
      closePath: true,
      evenOdd: false,
      buildPath: makePath,
    )!;
    expect(ext.getPathMetrics(doc, first.path), isNotNull);

    final second = ext.resolvePolygonPath(
      doc,
      poly,
      '10,10 90,10 50,90',
      closePath: true,
      evenOdd: true,
      buildPath: makePath,
    )!;
    expect(ext.getPathMetrics(doc, second.path), isNotNull);
    expect(
      ext.getPathMetrics(doc, first.path),
      isNull,
      reason: '旧 polygon Path 被替换后应从 staticPaths 与 pathMetrics 中移除',
    );
  });

  test('CssRuleIndex 对 CR/LF/Tab class 分词及组合器/逗号/!important 覆盖与全扫描一致', () {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 60" width="100" height="60">
  <style>
    @keyframes k1 { from { opacity: 0.1; } to { opacity: 0.9; } }
    @keyframes k1 { from { opacity: 0.5; } to { opacity: 0.5; } }
    @keyframes k2 { from { opacity: 0.8; } to { opacity: 0.2; } }
    rect { animation: k1 2s linear infinite; fill: #111111; }
    .second { animation-duration: 5s !important; fill: #222222; }
    .wrap > rect.second { animation-name: k2; }
    .unused, [data-flag="on"] { stroke: #333333; }
  </style>
  <g class="wrap">
    <rect id="crNode" class="first&#13;second&#9;third" data-flag="on" width="20" height="20"/>
  </g>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    final rules = doc.cssSelectorRules ?? const <CssSelectorRule>[];
    final node = doc.getElementById('crNode')!;

    // 含 CR (&#13;) 与 Tab (&#9;) 的 class 必须完整切分出 second。
    final tokens = CssRuleIndex.splitClasses(node.className).toList();
    expect(tokens, ['first', 'second', 'third']);

    final index = CssRuleIndex(rules);
    final candidates = index.candidatesFor(
      tagName: node.tagName,
      id: node.id,
      classes: tokens,
    );
    expect(
      candidates.any((e) => e.rule.selector.contains('.second')),
      isTrue,
      reason: '含 CR 分隔的 class 必须命中 .second 桶',
    );
    expect(
      candidates.any((e) => e.rule.selector.contains('[data-flag="on"]')),
      isTrue,
      reason: '含逗号的属性选择器应归入 universal 桶不漏匹配',
    );

    final anims = parseSvgAnimations(doc);
    expect(anims, hasLength(1));
    expect(anims.first.dur, const Duration(seconds: 5));
    expect(anims.first.values, ['0.8', '0.2']);

    // NBSP (\u00A0) 不是 CSS ASCII 空白：无论后方是否追加普通空格与其他 class，token 边界保持一致。
    expect(
      CssRuleIndex.splitClasses('a\u00A0b').toList(),
      ['a\u00A0b'],
    );
    expect(
      CssRuleIndex.splitClasses('a\u00A0b c').toList(),
      ['a\u00A0b', 'c'],
    );
  });

  test('多路径 <use>（同时经带 viewBox 的 symbol 与直接按 id 覆盖 fill 引用同一子节点）绝不误共享 Picture', () async {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 40" width="120" height="40">
  <defs>
    <symbol id="sym" viewBox="0 0 20 20">
      <rect id="sharedChild" x="0" y="0" width="20" height="20"/>
    </symbol>
  </defs>
  <use href="#sym" x="0" y="10" width="20" height="20"/>
  <use href="#sym" x="30" y="10" width="20" height="20"/>
  <use href="#sharedChild" x="60" y="10" fill="#ef4444"/>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    FluxdoSvgRenderExtension.prepareDocument(doc, const []);
    final prep = FluxdoSvgRenderExtension.prepOf(doc)!;
    final sharedChild = doc.getElementById('sharedChild')!;

    expect(
      prep.staticUseTemplateNodes.contains(sharedChild),
      isFalse,
      reason: '只要任一到达路径对 sharedChild 传入未显式声明的可继承 fill，就必须整体禁止共享 Picture',
    );

    Future<List<int>> render(bool withExt) async {
      final rec = ui.PictureRecorder();
      AnimatedSvgPainter(
        document: doc,
        hasAnimations: false,
        clipToViewBox: true,
        renderExtension: withExt ? FluxdoSvgRenderExtension.instance : null,
      ).paint(ui.Canvas(rec), const ui.Size(120, 40));
      final pic = rec.endRecording();
      final img = await pic.toImage(120, 40);
      pic.dispose();
      final bytes = (await img.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!.buffer.asUint8List();
      img.dispose();
      return bytes;
    }

    final opt = await render(true);
    final base = await render(false);

    // 前两个实例默认黑色，第三个直接引用应为红色。
    final firstIdx = (20 * 120 + 10) * 4;
    final thirdIdx = (20 * 120 + 70) * 4;
    expect(opt[firstIdx], lessThan(30));
    expect(opt[thirdIdx], greaterThan(200));
    expect(opt[thirdIdx + 2], lessThan(80));
    for (var i = 0; i < opt.length; i++) {
      expect((opt[i] - base[i]).abs(), lessThanOrEqualTo(1));
    }
  });

  test('普通 <g> 祖先容器与直接引用共同到达同一子 <rect> 时绝不误共享 Picture 串色', () async {
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 40" width="120" height="40">
  <defs>
    <g id="plainGroup">
      <rect id="innerRect" x="0" y="0" width="20" height="20"/>
    </g>
  </defs>
  <use href="#innerRect" x="0" y="10"/>
  <use href="#innerRect" x="30" y="10"/>
  <use href="#plainGroup" x="60" y="10" fill="#ef4444"/>
</svg>''';
    final doc = SvgParser.parse(SvgUtils.normalizeForAnimation(svg));
    addTearDown(doc.dispose);
    FluxdoSvgRenderExtension.prepareDocument(doc, const []);
    final prep = FluxdoSvgRenderExtension.prepOf(doc)!;
    final innerRect = doc.getElementById('innerRect')!;

    expect(
      prep.staticUseTemplateNodes.contains(innerRect),
      isFalse,
      reason: '经普通 <g> 递归到达并被外层 <use fill> 染色的后代节点必须禁止模板缓存',
    );

    Future<List<int>> render(bool withExt) async {
      final rec = ui.PictureRecorder();
      AnimatedSvgPainter(
        document: doc,
        hasAnimations: false,
        clipToViewBox: true,
        renderExtension: withExt ? FluxdoSvgRenderExtension.instance : null,
      ).paint(ui.Canvas(rec), const ui.Size(120, 40));
      final pic = rec.endRecording();
      final img = await pic.toImage(120, 40);
      pic.dispose();
      final bytes = (await img.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!.buffer.asUint8List();
      img.dispose();
      return bytes;
    }

    final opt = await render(true);
    final base = await render(false);

    // 前两个直接引用为黑色，第三个经 #plainGroup 引用为红色。
    final firstIdx = (20 * 120 + 10) * 4;
    final thirdIdx = (20 * 120 + 70) * 4;
    expect(opt[firstIdx], lessThan(30));
    expect(opt[thirdIdx], greaterThan(200));
    expect(opt[thirdIdx + 2], lessThan(80));
    for (var i = 0; i < opt.length; i++) {
      expect((opt[i] - base[i]).abs(), lessThanOrEqualTo(1));
    }
  });
}
