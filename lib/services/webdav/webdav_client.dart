import 'dart:convert';

import 'package:dio/dio.dart';

import 'webdav_config.dart';

/// WebDAV 请求异常。
class WebDavException implements Exception {
  const WebDavException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() =>
      statusCode != null ? 'WebDAV ($statusCode): $message' : message;
}

/// 轻量纯 Dio WebDAV 客户端（零额外第三方依赖，兼容坚果云 / Nextcloud / Alist 等）。
class WebDavClient {
  WebDavClient(this.config, {Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 30),
              sendTimeout: const Duration(seconds: 30),
              validateStatus: (_) => true,
            ),
          );

  final WebDavConfig config;
  final Dio _dio;

  String get _authHeader {
    final raw = '${config.username.trim()}:${config.password}';
    return 'Basic ${base64Encode(utf8.encode(raw))}';
  }

  /// 将基准地址与相对段拼成安全 URL（避免双斜杠并正确编码段名）。
  String buildUrl(List<String> extraSegments, {bool trailingSlash = false}) {
    final base = config.serverUrl.trim();
    final parsed = Uri.tryParse(base);
    if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
      throw const WebDavException('WebDAV 服务器地址格式无效，请以 http:// 或 https:// 开头');
    }
    final baseSegments = parsed.pathSegments
        .where((s) => s.isNotEmpty)
        .toList();
    final merged = [...baseSegments, ...extraSegments.where((s) => s.isNotEmpty)];
    var uri = parsed.replace(
      pathSegments: merged,
      query: null,
      fragment: null,
    );
    var url = uri.toString();
    if (trailingSlash && !url.endsWith('/')) {
      url = '$url/';
    }
    return url;
  }

  /// 测试连接并校验认证信息（同时确认目标目录可访问/创建）。
  Future<void> testConnection() async {
    final rootUrl = buildUrl(const [], trailingSlash: true);
    final res = await _request(
      'PROPFIND',
      rootUrl,
      headers: const {'Depth': '0'},
    );
    final code = res.statusCode ?? 0;
    if (code == 401 || code == 403) {
      throw WebDavException('认证失败，请检查用户名和应用密码', statusCode: code);
    }
    if (code >= 200 && code < 300) return;
    // 部分极简 WebDAV 对根路径 PROPFIND 返回 405，退回 OPTIONS 确认认证通过
    if (code == 405) {
      final opt = await _request('OPTIONS', rootUrl);
      final optCode = opt.statusCode ?? 0;
      if (optCode == 401 || optCode == 403) {
        throw WebDavException('认证失败，请检查用户名和应用密码', statusCode: optCode);
      }
      if (optCode >= 200 && optCode < 300) return;
    }
    throw WebDavException('连接 WebDAV 失败（HTTP $code）', statusCode: code);
  }

  /// 逐级创建远程目录（已存在时自动跳过）。
  Future<void> ensureDirectory(List<String> pathSegments) async {
    final prefix = <String>[];
    for (final seg in pathSegments) {
      if (seg.isEmpty) continue;
      prefix.add(seg);
      final dirUrl = buildUrl(prefix, trailingSlash: true);
      final res = await _request('MKCOL', dirUrl);
      final code = res.statusCode ?? 0;
      // 200/201/204: 新建成功；405/301/302/409: 常见服务端表示目录已存在
      if (code == 200 ||
          code == 201 ||
          code == 204 ||
          code == 405 ||
          code == 301 ||
          code == 302) {
        continue;
      }
      if (code == 401 || code == 403) {
        throw WebDavException('无权创建远程目录 /${prefix.join('/')}', statusCode: code);
      }
      if (code == 409) {
        // 核实是否已存在（避免中间目录不存在时的真 409）
        final probe = await _request(
          'PROPFIND',
          dirUrl,
          headers: const {'Depth': '0'},
        );
        final probeCode = probe.statusCode ?? 0;
        if (probeCode >= 200 && probeCode < 300) continue;
      }
      throw WebDavException(
        '创建目录 /${prefix.join('/')} 失败（HTTP $code）',
        statusCode: code,
      );
    }
  }

  /// 下载 UTF-8 文本文件；文件不存在（404）返回 null。
  Future<String?> getText(List<String> pathSegments) async {
    final url = buildUrl(pathSegments);
    final res = await _request(
      'GET',
      url,
      responseType: ResponseType.bytes,
    );
    final code = res.statusCode ?? 0;
    if (code == 404) return null;
    if (code == 401 || code == 403) {
      throw WebDavException('无权读取远程文件，请检查凭证', statusCode: code);
    }
    if (code < 200 || code >= 300) {
      throw WebDavException('读取远程文件失败（HTTP $code）', statusCode: code);
    }
    final data = res.data;
    if (data is List<int>) {
      return utf8.decode(data, allowMalformed: true);
    }
    if (data is String) return data;
    return null;
  }

  /// 上传 UTF-8 文本文件。
  Future<void> putText(
    List<String> pathSegments,
    String content, {
    String contentType = 'application/octet-stream',
  }) async {
    final url = buildUrl(pathSegments);
    final bytes = utf8.encode(content);
    final res = await _request(
      'PUT',
      url,
      data: bytes,
      headers: {'Content-Type': '$contentType; charset=utf-8'},
    );
    final code = res.statusCode ?? 0;
    if (code == 401 || code == 403) {
      throw WebDavException('无权写入远程文件，请检查凭证', statusCode: code);
    }
    if (code < 200 || code >= 300) {
      throw WebDavException('上传远程文件失败（HTTP $code）', statusCode: code);
    }
  }

  /// 删除远程文件；文件不存在（404）视为已删除。
  Future<void> deleteFile(List<String> pathSegments) async {
    final url = buildUrl(pathSegments);
    final res = await _request('DELETE', url);
    final code = res.statusCode ?? 0;
    if (code == 404 || (code >= 200 && code < 300)) return;
    if (code == 401 || code == 403) {
      throw WebDavException('无权删除远程文件，请检查凭证', statusCode: code);
    }
    throw WebDavException('删除远程文件失败（HTTP $code）', statusCode: code);
  }

  /// 列出远程目录下的直属文件名（排除目录本身）。
  Future<Set<String>> listFileNames(List<String> dirSegments) async {
    final url = buildUrl(dirSegments, trailingSlash: true);
    final res = await _request(
      'PROPFIND',
      url,
      headers: const {'Depth': '1'},
      responseType: ResponseType.plain,
    );
    final code = res.statusCode ?? 0;
    if (code == 404) return const {};
    if (code == 401 || code == 403) {
      throw WebDavException('无权列出远程目录，请检查凭证', statusCode: code);
    }
    if (code < 200 || code >= 300) {
      throw WebDavException('列出远程目录失败（HTTP $code）', statusCode: code);
    }
    final xml = res.data?.toString() ?? '';
    return parsePropfindFileNames(xml, expectedDirName: dirSegments.lastOrNull);
  }

  /// 从 WebDAV `PROPFIND` XML 响应中提取直属文件名集合。
  static Set<String> parsePropfindFileNames(
    String xml, {
    String? expectedDirName,
  }) {
    final names = <String>{};
    final reg = RegExp(
      r'<(?:[A-Za-z0-9_-]+:)?href[^>]*>([^<]+)</(?:[A-Za-z0-9_-]+:)?href>',
      caseSensitive: false,
    );
    for (final match in reg.allMatches(xml)) {
      final rawHref = match.group(1)?.trim();
      if (rawHref == null || rawHref.isEmpty) continue;
      // 跳过以 `/` 结尾的目录条目
      if (rawHref.endsWith('/')) continue;
      final parsed = Uri.tryParse(rawHref);
      final segments = parsed != null
          ? parsed.pathSegments
          : rawHref.split('/').where((s) => s.isNotEmpty).toList();
      if (segments.isEmpty) continue;
      final last = Uri.decodeComponent(segments.last);
      if (last.isEmpty) continue;
      if (expectedDirName != null && last == expectedDirName) continue;
      names.add(last);
    }
    return names;
  }

  Future<Response<dynamic>> _request(
    String method,
    String url, {
    Object? data,
    Map<String, String>? headers,
    ResponseType responseType = ResponseType.plain,
  }) async {
    try {
      return await _dio.request<dynamic>(
        url,
        data: data,
        options: Options(
          method: method,
          responseType: responseType,
          headers: {
            'Authorization': _authHeader,
            ...?headers,
          },
        ),
      );
    } on DioException catch (e) {
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.sendTimeout) {
        throw const WebDavException('连接 WebDAV 超时，请检查网络或服务器地址');
      }
      throw WebDavException(
        e.message ?? 'WebDAV 网络请求失败',
        statusCode: e.response?.statusCode,
      );
    }
  }
}
