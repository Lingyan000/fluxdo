/// 仅用于大型静态图的渲染副本。逐帧 SVG 常把每帧存成独立的路径组，
/// resvg 仍会为完全透明的组解析曲线、计算边界和生成像素。
///
/// 只接受有固定画布、可选的纯动画样式、顶层路径组这一个结构。
/// 按标签从头验证到尾，遇到嵌套、引用、样式覆盖等情况原样返回。
/// 不根据类名、帧序或动画时长猜测首帧，也不改下载原文和可播放的 SVG。
abstract final class SvgStaticFrame {
  // 属性中的引号、尖括号和实体不做猜测。禁止 ID、链接和内联样式，
  // 从而保证单组的内容不可能被其他组引用，透明度也不受行内声明覆盖。
  static const _attribute =
      r'''\s+(?!(?:[\w.-]+:)?(?:id|href|style)\s*=)[\w:.-]+\s*=\s*(?:"[^<>&"']*"|'[^<>&"']*')''';
  static final _root = RegExp(
    r'^\s*(?:<\?xml\s+[^<>?]*\?>\s*)?<svg'
    '(?:$_attribute)+'
    r'\s*>\s*',
  );
  static final _viewBox = RegExp(r'''\sviewBox\s*=\s*["'][\d.,\s+eE-]+["']''');
  static final _style = RegExp(r'<style\s*>([^<&]*)</style>\s*');
  static final _animationRule = RegExp(
    r'(?:\.[\w-]+\s*\{\s*animation(?:-[\w-]+)?\s*:[\w.,%\s()-]+;?\s*\}'
    r'|@keyframes\s+[\w-]+\s*\{(?:[\w.%\s,]+\{[\w.,%:#;\s()+-]*\})+\s*\})\s*',
  );
  static final _group = RegExp(
    '<g(?:$_attribute)*'
    r'\s*>\s*',
  );
  static final _transparent = RegExp(r'''\sopacity\s*=\s*["']0(?:\.0+)?["']''');
  static final _path = RegExp(
    '<path(?:$_attribute)+'
    r'\s*/>\s*',
  );
  static final _close = RegExp(r'</g>\s*');
  static final _end = RegExp(r'</svg>\s*$');

  static String compact(String source) {
    if (!source.contains('opacity') || !source.contains('<g')) return source;
    final root = _root.firstMatch(source);
    if (root == null || !_viewBox.hasMatch(root[0]!)) return source;
    var cursor = root.end;
    final style = _style.matchAsPrefix(source, cursor);
    if (style != null) {
      final css = style[1]!.trim();
      var offset = 0;
      while (offset < css.length) {
        final rule = _animationRule.matchAsPrefix(css, offset);
        if (rule == null) return source;
        offset = rule.end;
      }
      cursor = style.end;
    }

    final result = StringBuffer();
    var start = 0;
    var visible = false;
    while (true) {
      final group = _group.matchAsPrefix(source, cursor);
      if (group == null) break;
      cursor = group.end;
      while (true) {
        final path = _path.matchAsPrefix(source, cursor);
        if (path == null) break;
        cursor = path.end;
      }
      final close = _close.matchAsPrefix(source, cursor);
      if (close == null) return source;
      if (_transparent.hasMatch(group[0]!)) {
        result.write(source.substring(start, group.start));
        start = close.end;
      } else {
        visible = true;
      }
      cursor = close.end;
    }
    if (!visible || start == 0 || _end.matchAsPrefix(source, cursor) == null) {
      return source;
    }
    result.write(source.substring(start));
    return result.toString();
  }
}
