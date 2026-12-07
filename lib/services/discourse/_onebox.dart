part of 'discourse_service.dart';

final RegExp _oneboxBareAnchorRe = RegExp(
  r'^<a\b[^>]*>([\s\S]*)</a>$',
  caseSensitive: false,
);
final RegExp _oneboxRichElementRe = RegExp(
  r'<(?:aside|div|iframe|img|video|audio|figure|article|section|blockquote|header|table)\b',
  caseSensitive: false,
);
final RegExp _oneboxHtmlTagRe = RegExp(r'<[^>]+>');

const Duration _kOneboxMinRetryDelay = Duration(milliseconds: 200);
const Duration _kOneboxMaxRetryDelay = Duration(seconds: 10);

/// 校验 `/onebox` 200 响应是否为有效预览卡片 HTML。
///
/// 对齐 Discourse `onebox.js:814-820`：过滤服务端在无法展开时仍返回 200 的
/// 纯裸 `<a ...>...</a>` 降级响应（不含任何媒体/卡片标签），防止误渲染空壳卡片。
bool isValidOneboxHtml(String html, {String? url}) {
  final trimmed = html.trim();
  if (trimmed.isEmpty) return false;
  if (!trimmed.startsWith('<') || !trimmed.endsWith('>')) return false;

  final anchorMatch = _oneboxBareAnchorRe.firstMatch(trimmed);
  if (anchorMatch != null) {
    final inner = anchorMatch.group(1)!;
    // 中间无提前闭合的 `</a>`，说明整段只是一个单独的 `<a>...</a>` 标签
    if (!inner.toLowerCase().contains('</a>')) {
      if (_oneboxRichElementRe.hasMatch(inner)) {
        return true;
      }
      // 纯文本/纯 URL 的裸 `<a>` 降级响应一律过滤
      return false;
    }
  }

  if (url != null && url.trim().isNotEmpty) {
    final plain = trimmed.replaceAll(_oneboxHtmlTagRe, '').trim();
    if (!_oneboxRichElementRe.hasMatch(trimmed) && plain == url.trim()) {
      return false;
    }
  }
  return true;
}

/// 从 429 响应的 `Retry-After` 头或 JSON `wait_seconds` 解析退避时长，
/// 未提供时按 `2s * 2^attempt` 指数退避，并钳制到 `[200ms, 10s]` 防卡死。
@visibleForTesting
Duration parseOneboxRetryDelay(Response<dynamic>? response, int attempt) {
  final defaultMs = 2000 * (1 << (attempt < 0 ? 0 : attempt));
  double? seconds;

  final retryAfter = response?.headers.value('retry-after')?.trim();
  if (retryAfter != null && retryAfter.isNotEmpty) {
    seconds = double.tryParse(retryAfter);
  }

  if (seconds == null) {
    final data = response?.data;
    if (data is Map) {
      final rawWait = data['wait_seconds'];
      if (rawWait is num) {
        seconds = rawWait.toDouble();
      } else if (rawWait is String) {
        seconds = double.tryParse(rawWait.trim());
      }
    } else if (data is String && data.trimLeft().startsWith('{')) {
      try {
        final decoded = jsonDecode(data);
        if (decoded is Map) {
          final rawWait = decoded['wait_seconds'];
          if (rawWait is num) {
            seconds = rawWait.toDouble();
          } else if (rawWait is String) {
            seconds = double.tryParse(rawWait.trim());
          }
        }
      } catch (_) {
        // 非 JSON 文本忽略，回退默认指数退避
      }
    }
  }

  final rawMs = seconds != null && seconds.isFinite && seconds > 0
      ? (seconds * 1000).round()
      : defaultMs;
  final clampedMs = rawMs < _kOneboxMinRetryDelay.inMilliseconds
      ? _kOneboxMinRetryDelay.inMilliseconds
      : (rawMs > _kOneboxMaxRetryDelay.inMilliseconds
          ? _kOneboxMaxRetryDelay.inMilliseconds
          : rawMs);
  return Duration(milliseconds: clampedMs);
}

/// Onebox 请求受控 429 退避重试执行器（最多重试 [maxRetries] 次）。
///
/// 仅在 HTTP 429 时等待退避后重试；200 直接返回，404 与其他异常直接返回 null。
@visibleForTesting
Future<Response<T>?> executeOneboxRequestWithRetry<T>(
  Future<Response<T>> Function() send, {
  int maxRetries = 2,
  Future<void> Function(Duration delay)? sleep,
}) async {
  final waiter = sleep ?? Future<void>.delayed;
  for (var attempt = 0; attempt <= maxRetries; attempt++) {
    Response<T>? response;
    try {
      response = await send();
    } on DioException catch (e) {
      final errResp = e.response;
      if (errResp?.statusCode == 429 && attempt < maxRetries) {
        await waiter(parseOneboxRetryDelay(errResp, attempt));
        continue;
      }
      rethrow;
    }
    if (response.statusCode == 200) {
      return response;
    }
    if (response.statusCode == 429 && attempt < maxRetries) {
      await waiter(parseOneboxRetryDelay(response, attempt));
      continue;
    }
    return null;
  }
  return null;
}

/// Onebox 预览相关（编辑器 1:1 预览的链接卡片异步解析）
mixin _OneboxMixin on _DiscourseServiceBase {
  /// 请求块级 onebox 预览 HTML（服务端渲染的 aside.onebox 片段）。
  ///
  /// 对齐 web composer 的 GET /onebox：
  /// - [refresh] 为 true 时透传 `refresh=true` 绕过服务端缓存；
  /// - 429 响应按 `Retry-After`/`wait_seconds` 指数退避重试（最多 2 次）；
  /// - 200 响应经 [isValidOneboxHtml] 过滤纯裸 `<a>` 降级文本。
  Future<String?> fetchOneboxPreview(
    String url, {
    int? categoryId,
    int? topicId,
    bool refresh = false,
  }) async {
    try {
      final response = await executeOneboxRequestWithRetry<String>(
        () => _dio.get<String>(
          '/onebox',
          queryParameters: {
            'url': url,
            if (refresh) 'refresh': 'true',
            'category_id': ?categoryId,
            'topic_id': ?topicId,
          },
          options: Options(
            responseType: ResponseType.plain,
            // 404=不可 onebox，429=限流由执行器退避重试，均不弹全局 toast
            validateStatus: (s) =>
                s != null && (s == 200 || s == 404 || s == 429),
            extra: {'showErrorToast': false},
          ),
        ),
      );
      final html = response?.data?.trim();
      if (response == null ||
          html == null ||
          !isValidOneboxHtml(html, url: url)) {
        return null;
      }
      return html;
    } catch (e) {
      debugPrint('[Onebox] 预览请求失败 $url: $e');
      return null;
    }
  }

  /// 请求行内 onebox（链接标题替换）。
  ///
  /// 对齐 web 的 GET /inline-onebox（≤10 条/批），支持 429 指数退避重试：
  /// 返回 `{url: (title, cssClass)}`，无标题的 url 不在结果里。
  Future<Map<String, ({String title, String? cssClass})>> fetchInlineOneboxes(
    List<String> urls, {
    int? categoryId,
    int? topicId,
  }) async {
    final result = <String, ({String title, String? cssClass})>{};
    if (urls.isEmpty) return result;

    final deduped = <String>[];
    final seen = <String>{};
    for (final u in urls) {
      if (seen.add(u)) deduped.add(u);
    }

    for (var i = 0; i < deduped.length; i += 10) {
      final batch = deduped.sublist(
        i,
        i + 10 > deduped.length ? deduped.length : i + 10,
      );
      try {
        final response = await executeOneboxRequestWithRetry<dynamic>(
          () => _dio.get<dynamic>(
            '/inline-onebox',
            queryParameters: {
              'urls[]': batch,
              'category_id': ?categoryId,
              'topic_id': ?topicId,
            },
            options: Options(
              validateStatus: (s) =>
                  s != null && (s == 200 || s == 404 || s == 429),
              extra: {'showErrorToast': false},
            ),
          ),
        );
        if (response == null) break;
        final data = response.data;
        if (data is Map) {
          final boxes = data['inline-oneboxes'];
          if (boxes is List) {
            for (final box in boxes) {
              if (box is! Map) continue;
              final url = box['url'] as String?;
              final title = box['title'] as String?;
              if (url == null || title == null || title.isEmpty) continue;
              result[url] = (
                title: title,
                cssClass: box['css_class'] as String?,
              );
            }
          }
        }
      } catch (e) {
        debugPrint('[Onebox] inline 请求失败: $e');
        break;
      }
    }
    return result;
  }
}
