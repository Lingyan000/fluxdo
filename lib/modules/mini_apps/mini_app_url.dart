/// Exact-origin app routes only; subdomains and internal runtime URLs do not
/// identify user-facing applications.
class MiniAppUrl {
  static final _id = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    caseSensitive: false,
  );
  static bool validId(String id) => _id.hasMatch(id);

  static Uri? parse(String value, String site) {
    final base = Uri.tryParse(site);
    final input = Uri.tryParse(value);
    if (base == null || input == null || value.contains('\\')) return null;
    final uri = base.resolveUri(input);
    if (uri.scheme != base.scheme ||
        uri.host != base.host ||
        uri.port != base.port ||
        uri.userInfo.isNotEmpty ||
        !{'https', 'http'}.contains(uri.scheme)) {
      return null;
    }
    final prefix = base.path.replaceFirst(RegExp(r'/$'), '');
    final path = uri.path;
    if (path == '$prefix/apps' || path == '$prefix/apps/') return uri;
    if (!path.startsWith('$prefix/apps/')) return null;
    final id = path.substring('$prefix/apps/'.length);
    return validId(id) ? uri : null;
  }

  static final _iframeSrc = RegExp(
    r'''<iframe\b[^>]*\bsrc\s*=\s*(?:"([^"]+)"|'([^']+)')''',
    caseSensitive: false,
  );

  static String? appId(Uri uri) {
    final last = uri.pathSegments.lastOrNull;
    return last != null && validId(last) ? last : null;
  }

  /// 从帖子 cooked HTML 中提取去重后的小程序嵌入 ID（保持出现顺序）。
  static List<String> extractEmbedIds(String html, String site) {
    if (html.isEmpty ||
        !html.contains('/apps/') ||
        (!html.contains('<iframe') && !html.contains('<IFRAME'))) {
      return const [];
    }
    final ids = <String>[];
    final seen = <String>{};
    for (final match in _iframeSrc.allMatches(html)) {
      final raw = (match.group(1) ?? match.group(2))?.replaceAll('&amp;', '&');
      if (raw == null || raw.isEmpty) continue;
      final uri = parse(raw, site);
      if (uri == null) continue;
      final id = appId(uri);
      if (id != null && seen.add(id)) {
        ids.add(id);
      }
    }
    return ids;
  }

  static Uri embed(String value, String appId, String site) {
    final uri = parse(value, site);
    if (uri == null || MiniAppUrl.appId(uri) != appId) {
      throw const FormatException('Invalid mini-app entry URL');
    }
    return uri.replace(
      queryParameters: {
        ...uri.queryParametersAll,
        'embed_mode': ['true'],
      },
    );
  }
}
