import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 直接创建查看器页面也会绕过统一路由、转场和资源释放。
final _standaloneViewer = RegExp(
  r'\b(ImageViewerPage|GestureImageView|GestureSurface|RawGestureImage|'
  r'ExtendedImageSlidePage|InteractiveViewer|PhotoView|PhotoViewGallery)'
  r'(?:\s*\.\s*(?:builder|customChild))?\s*\(',
);

void main() {
  test('识别自建大图和绕过路由的调用，允许统一入口', () {
    final entries = _standaloneViewer.allMatches('''
      const ImageViewerPage(imageUrl: url);
      ui.InteractiveViewer.builder(builder: build);
      PhotoView.customChild(child: canvas);
      GestureImageView(controller: controller);
      ImageViewerPage.open(context, url);
      ImageViewerPage.openCanvas(context, size: size);
      ImageViewerPage.openDecoded(context, image);
    ''');
    expect(entries.map((match) => match[1]), [
      'ImageViewerPage',
      'InteractiveViewer',
      'PhotoView',
      'GestureImageView',
    ]);
  });

  test('业务图片和图表放大统一走 ImageViewerPage 的打开方法', () {
    // 遮罩编辑器的缩放与绘制坐标、工具模式绑定，并非大图查看。存量只减不增。
    final baseline = {
      (
        'lib/widgets/markdown_editor/image_privacy_mask_page.dart',
        'InteractiveViewer',
      ): 1,
    };
    final comments = RegExp(r'//[^\n]*|/\*[\s\S]*?\*/');
    final violations = <String>[];
    for (final dir in [
      Directory('lib'),
      Directory('packages/fluxdo_render/lib'),
    ]) {
      for (final file in dir.listSync(recursive: true).whereType<File>()) {
        final path = file.path.replaceAll('\\', '/');
        if (!path.endsWith('.dart') ||
            path.endsWith('.g.dart') ||
            path == 'lib/pages/image_viewer_page.dart') {
          continue;
        }
        final source = file.readAsStringSync();
        if (!_standaloneViewer.hasMatch(source)) continue;
        final code = source.replaceAllMapped(
          comments,
          (match) => '\n' * '\n'.allMatches(match[0]!).length,
        );
        for (final match in _standaloneViewer.allMatches(code)) {
          final key = (path, match[1]!);
          if ((baseline[key] ?? 0) > 0) {
            baseline[key] = baseline[key]! - 1;
            continue;
          }
          final line =
              '\n'.allMatches(code.substring(0, match.start)).length + 1;
          violations.add('$path:$line ${match[1]}');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason:
          '查看图片请使用 ImageViewerPage.open、openBytes、openWithLoader、'
          'openDecoded 或 openCanvas，新来源在公共查看器中扩展。',
    );
    expect(baseline.values, everyElement(0), reason: '移除编辑画布时请同步下调基线');
  });
}
