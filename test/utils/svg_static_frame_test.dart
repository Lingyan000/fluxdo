import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/prepared_svg.dart';
import 'package:fluxdo/services/svg_resvg_service.dart';
import 'package:fluxdo/utils/svg_static_frame.dart';

const _root = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 80 48">';
const _animation =
    '<style>.a{animation:fade 1s steps(1,end) infinite}\n'
    '@keyframes fade{0%{opacity:0}50%{opacity:1}100%{opacity:0}}</style>';
const _path = '<path fill="#ffa500" d="M0 0h80v48H0z"/>';
const _visible = '<g opacity="1">$_path</g>';
const _partial = "<g opacity='0.45'><path d='M0 0h40v48H0z'/></g>";
const _hidden = '<g class="a" opacity="0">$_path</g>';

Future<Uint8List> _pixels(String source) async {
  final result = await SvgResvgService.render(
    source,
    maxWidth: 96,
    maxHeight: 96,
  );
  expect(result, isNotNull);
  final image = result!.image;
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    return bytes!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(SvgResvgService.debugReset);

  test('静态渲染保留所有可见组的顺序和半透明叠加，大小图层不依赖帧号', () {
    final source =
        '$_root$_animation$_hidden$_visible'
        "<g opacity = '0.0'>$_path</g>$_partial$_hidden</svg>";
    expect(
      SvgStaticFrame.compact(source),
      '$_root$_animation$_visible$_partial</svg>',
    );
  });

  test('画布、样式或引用关系不明确时整份保留，包括最后一组才出现的依赖', () {
    for (final source in [
      '<svg>$_hidden$_visible</svg>',
      '$_root<style>.a {opacity:1}</style>$_hidden$_visible</svg>',
      '$_root$_hidden<g opacity="0" style="opacity:1">$_path</g>$_visible</svg>',
      '$_root$_hidden<g id="ref">$_path</g><use href="#ref"/></svg>',
      '$_root$_hidden<g>$_visible</g></svg>',
      '$_root$_hidden$_visible<defs/> </svg>',
      '$_root$_hidden$_visible<!-- extra --></svg>',
      '$_root$_hidden$_visible',
      '$_root$_hidden</svg>',
      '$_root<g data-opacity="0">$_path</g>$_visible</svg>',
    ]) {
      expect(SvgStaticFrame.compact(source), same(source), reason: source);
    }
  });

  test('仅压缩大型静态副本，渲染像素一致，正文与内联动画保留全部路径', () async {
    final source =
        '<?xml version="1.0"?>\n$_root$_animation'
        '<g class="a" opacity="0">${_path * 900}</g>$_visible$_partial</svg>';
    final bytes = utf8.encode(source);
    final frame = await PreparedSvg.fromBytes(bytes);
    expect(frame.useResvg, isTrue);
    expect(frame.animated, isFalse);
    expect(frame.source.length, lessThan(512));
    expect(await _pixels(frame.source), orderedEquals(await _pixels(source)));
    expect(utf8.decode(bytes), source);
    for (final usage in [SvgUsage.inline, SvgUsage.content]) {
      final animated = await PreparedSvg.fromBytes(
        bytes,
        usage: usage,
        dark: false,
      );
      expect(animated.animated, isTrue);
      expect(animated.source, source);
    }
    SvgResvgService.debugForceFallback = true;
    final vector = await PreparedSvg.fromBytes(bytes);
    expect(vector.useResvg, isFalse);
    expect(vector.source, contains(_path * 900));
  });
}
