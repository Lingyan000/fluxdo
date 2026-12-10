part of 'discourse_service.dart';

class ResolvedUploadUrl {
  final String url;
  final String? shortPath;

  const ResolvedUploadUrl({required this.url, this.shortPath});

  /// 负缓存哨兵:lookup-urls 请求**成功**但服务端未返回此短链(上传已
  /// 删除/失效)。对齐官方 upload-short-url.js 的 MISSING 语义 —— 会话内
  /// 不再重试。否则失效短链每次 build 都 cache miss 重发请求,编辑预览
  /// 持续刷新时演变成请求风暴 → 429 速率限制连坐拖垮同帖正常图片的解析。
  static const missing = ResolvedUploadUrl(url: '');

  bool get isMissing => url.isEmpty;

  String mediaUrl() {
    if (url.contains('secure-media-uploads') ||
        url.contains('secure-uploads')) {
      return UrlHelper.resolveUrl(url);
    }

    return UrlHelper.resolveUrlWithCdn(url);
  }

  String linkUrl({required bool secureUploads}) {
    if (secureUploads &&
        (url.contains('secure-media-uploads') ||
            url.contains('secure-uploads'))) {
      return url;
    }

    return shortPath ?? url;
  }
}

/// 上传结果
class UploadResult {
  /// 上传记录主键。发帖走 Markdown 短链引用不需要它;Chat 插件发消息
  /// 走 `upload_ids` 数组关联附件,只能靠这个 id,不认短链。
  final int? id;
  final String shortUrl;
  final String? url;
  final String originalFilename;
  final int? width;
  final int? height;
  final int? thumbnailWidth;
  final int? thumbnailHeight;
  final int? filesize;
  final String? humanFilesize;
  final String? extension;

  UploadResult({
    this.id,
    required this.shortUrl,
    this.url,
    required this.originalFilename,
    this.width,
    this.height,
    this.thumbnailWidth,
    this.thumbnailHeight,
    this.filesize,
    this.humanFilesize,
    this.extension,
  });

  static final _imageExts = RegExp(
    r'\.(png|webp|jpe?g|gif|svg|ico|heic|heif|avif)$',
    caseSensitive: false,
  );
  static final _videoExts = RegExp(
    r'\.(mov|mp4|webm|m4v|3gp|ogv|avi|mpeg)$',
    caseSensitive: false,
  );
  static final _audioExts = RegExp(
    r'\.(mp3|og[ga]|opus|wav|m4[abpr]|aac|flac)$',
    caseSensitive: false,
  );

  bool get isImage => _imageExts.hasMatch(originalFilename);
  bool get isVideo => _videoExts.hasMatch(originalFilename);
  bool get isAudio => _audioExts.hasMatch(originalFilename);

  /// 生成 Discourse 格式的 Markdown 图片语法
  /// 格式: ![alt|widthxheight](url)
  String toMarkdown({String? alt}) {
    final displayAlt = alt ?? originalFilename;
    // 优先使用缩略图尺寸，否则使用原图尺寸
    final w = thumbnailWidth ?? width;
    final h = thumbnailHeight ?? height;

    if (w != null && h != null) {
      return '![$displayAlt|${w}x$h]($shortUrl)';
    }
    return '![$displayAlt]($shortUrl)';
  }

  /// 根据文件类型自动生成正确的 Markdown
  String toAutoMarkdown({String? alt}) {
    if (isImage) return toMarkdown(alt: alt);
    final name = alt ?? originalFilename;
    if (isVideo) return '![$name|video]($shortUrl)';
    if (isAudio) return '![$name|audio]($shortUrl)';
    // 附件格式: [filename|attachment](short_url) (human_filesize)
    final sizeStr = filesize != null ? formatFileSize(filesize!) : '';
    return '[$originalFilename|attachment]($shortUrl)${sizeStr.isNotEmpty ? ' ($sizeStr)' : ''}';
  }

  /// 客户端本地化文件大小格式化（对齐 Discourse i18n）
  static String formatFileSize(int bytes) {
    if (bytes < 1024) {
      return S.current.common_sizeBytes(bytes.toString());
    }
    if (bytes < 1024 * 1024) {
      final kb = bytes / 1024;
      final str = kb == kb.roundToDouble()
          ? kb.toInt().toString()
          : kb.toStringAsFixed(1);
      return S.current.common_sizeKB(str);
    }
    if (bytes < 1024 * 1024 * 1024) {
      final mb = bytes / (1024 * 1024);
      final str = mb == mb.roundToDouble()
          ? mb.toInt().toString()
          : mb.toStringAsFixed(1);
      return S.current.common_sizeMB(str);
    }
    final gb = bytes / (1024 * 1024 * 1024);
    final str = gb == gb.roundToDouble()
        ? gb.toInt().toString()
        : gb.toStringAsFixed(1);
    return S.current.common_sizeGB(str);
  }
}

/// 上传相关
mixin _UploadsMixin on _DiscourseServiceBase {
  /// 获取图片请求头
  Future<Map<String, String>> getHeaders() async {
    final headers = <String, String>{'User-Agent': AppConstants.userAgent};

    final cookies = await _cookieJar.getCookieHeader();
    if (cookies != null && cookies.isNotEmpty) {
      headers['Cookie'] = cookies;
    }

    return headers;
  }

  /// 下载图片
  Future<Uint8List?> downloadImage(String url) async {
    try {
      final isAppHost = CookieJarService.matchesAppHost(Uri.parse(url).host);
      final extra = <String, dynamic>{'skipCsrf': true, 'skipAuthCheck': true};
      if (isAppHost) {
        extra[WebViewHttpAdapter.resourceKindExtraKey] =
            WebViewHttpAdapter.resourceKindImage;
        extra[WebViewHttpAdapter.cookieModeExtraKey] =
            WebViewHttpAdapter.cookieModeReadOnly;
      }

      final response = await _dio.get(
        url,
        options: Options(responseType: ResponseType.bytes, extra: extra),
      );

      if (response.data is! List<int>) {
        debugPrint(
          '[DiscourseService] Invalid response data type for image: $url',
        );
        return null;
      }

      final bytes = Uint8List.fromList(response.data);

      if (bytes.isEmpty) {
        debugPrint('[DiscourseService] Empty image data: $url');
        return null;
      }

      final contentType = response.headers.value('content-type')?.toLowerCase();
      if (contentType != null && !contentType.startsWith('image/')) {
        debugPrint(
          '[DiscourseService] Invalid content-type for image: $contentType, url: $url',
        );
        return null;
      }

      if (!_isValidImageData(bytes)) {
        debugPrint(
          '[DiscourseService] Invalid image data (magic bytes check failed): $url',
        );
        return null;
      }

      return bytes;
    } catch (e) {
      debugPrint('[DiscourseService] Download image failed: $e, url: $url');
      return null;
    }
  }

  /// 验证图片数据是否有效
  bool _isValidImageData(Uint8List bytes) {
    if (bytes.length < 4) return false;

    // PNG
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return true;
    }

    // JPEG
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
      return true;
    }

    // GIF
    if (bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38) {
      return true;
    }

    // WebP
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }

    // BMP
    if (bytes[0] == 0x42 && bytes[1] == 0x4D) {
      return true;
    }

    // ICO
    if (bytes[0] == 0x00 &&
        bytes[1] == 0x00 &&
        bytes[2] == 0x01 &&
        bytes[3] == 0x00) {
      return true;
    }

    return false;
  }

  /// 上传文件（内置速率限制重试，支持图片和附件）。
  /// [filenameOverride]/[contentTypeOverride]:媒体改名上传用(见
  /// [uploadMediaAsXz]),不影响常规路径。
  ///
  /// **为什么这里手写重试而不交给恢复层**:dio 的 [FormData] 是一次性的,
  /// `finalize()` 之后二次使用会抛
  /// `StateError('The FormData has already been finalized')`。恢复层重放的是
  /// 同一个 RequestOptions,请求体已被消费,重放必然炸——那会把一个本可恢复
  /// 的 429 变成硬失败,还丢掉错误类型。
  ///
  /// 所以重试必须由调用方做:**循环体内每轮重建 FormData**。恢复层那侧有
  /// 对应护栏(RecoveryCoordinator._canReplayBody 直接不认领 FormData/Stream
  /// 请求体),契约见 test/services/network/recovery/non_replayable_body_test.dart。
  Future<UploadResult> uploadFile(
    String filePath, {
    String uploadType = 'composer',
    String? filenameOverride,
    DioMediaType? contentTypeOverride,
    CancelToken? cancelToken,
    UploadProgressCallback? onProgress,
  }) async {
    checkUploadCancelled(cancelToken);
    onProgress?.call(const UploadProgress(phase: UploadPhase.preparing));
    final uploadTrace = UploadTrace();
    final direct = await waitForUpload(
      UploadSettings.shouldUseMultipart(
        trace: uploadTrace,
        loadSiteSettings: PreloadedDataService().getSiteSettings,
      ),
      cancelToken,
    );
    const maxRetries = 3;

    for (int attempt = 0; attempt <= maxRetries; attempt++) {
      try {
        checkUploadCancelled(cancelToken);
        final fileName = filenameOverride ?? filePath.split('/').last;

        dynamic data;
        if (direct) {
          data = await S3MultipartUpload(_dio, trace: uploadTrace).upload(
            File(filePath),
            fileName,
            uploadType: uploadType,
            cancelToken: cancelToken,
            onProgress: onProgress,
          );
        } else {
          final formData = FormData.fromMap({
            'upload_type': uploadType,
            'synchronous': true,
            'file': await MultipartFile.fromFile(
              filePath,
              filename: fileName,
              contentType: contentTypeOverride,
            ),
          });

          checkUploadCancelled(cancelToken);
          // WebView 的流读取只是桥接编码，不是真实网络发送，不能显示百分比。
          onProgress?.call(const UploadProgress(phase: UploadPhase.uploading));
          final response = await _dio.post(
            '/uploads.json',
            cancelToken: cancelToken,
            queryParameters: {'client_id': MessageBusService().clientId},
            data: formData,
            options: Options(
              extra: {
                FluxRequestKeys.noRecovery: true,
                'showErrorToast': attempt >= maxRetries,
                '_networkLogFields': {'uploadTraceId': uploadTrace.id},
                WebViewHttpAdapter.resourceKindExtraKey:
                    WebViewHttpAdapter.resourceKindUpload,
              },
            ), // 仅最后一次尝试才弹 toast
          );

          data = response.data;
          onProgress?.call(const UploadProgress(phase: UploadPhase.processing));
        }
        checkUploadCancelled(cancelToken);
        if (data is Map) {
          final shortUrl = data['short_url'] as String?;
          if (shortUrl != null) {
            return UploadResult(
              id: data['id'] as int?,
              shortUrl: shortUrl,
              url: data['url'] as String?,
              originalFilename:
                  data['original_filename'] as String? ?? fileName,
              width: data['width'] as int?,
              height: data['height'] as int?,
              thumbnailWidth: data['thumbnail_width'] as int?,
              thumbnailHeight: data['thumbnail_height'] as int?,
              filesize: data['filesize'] as int?,
              humanFilesize: data['human_filesize'] as String?,
              extension: data['extension'] as String?,
            );
          }
          // 兜底：使用完整 URL
          final url = data['url'] as String?;
          if (url != null) {
            return UploadResult(
              id: data['id'] as int?,
              shortUrl: url,
              url: url,
              originalFilename:
                  data['original_filename'] as String? ?? fileName,
              width: data['width'] as int?,
              height: data['height'] as int?,
              thumbnailWidth: data['thumbnail_width'] as int?,
              thumbnailHeight: data['thumbnail_height'] as int?,
              filesize: data['filesize'] as int?,
              humanFilesize: data['human_filesize'] as String?,
              extension: data['extension'] as String?,
            );
          }
        }

        throw Exception(S.current.error_uploadNoUrl);
      } on DioException catch (e) {
        checkUploadCancelled(cancelToken);
        if (CancelToken.isCancel(e)) rethrow;
        debugPrint('[DiscourseService] Upload image failed: $e');

        // ErrorInterceptor 把 429 转成 DioException.error = RateLimitException
        // (response 保留),这里按类型判定重试
        final innerError = e.error;
        if (!direct &&
            innerError is RateLimitException &&
            attempt < maxRetries) {
          final waitSeconds = innerError.retryAfterSeconds ?? 10;
          debugPrint(
            '[DiscourseService] 速率限制，等待 ${waitSeconds}s 后重试 '
            '(${attempt + 1}/$maxRetries)',
          );
          await waitForUpload(
            Future<void>.delayed(Duration(seconds: waitSeconds)),
            cancelToken,
          );
          continue;
        }

        if (e.response?.statusCode == 413) {
          throw Exception(S.current.error_imageTooBig);
        }
        if (e.response?.statusCode == 422) {
          final data = e.response?.data;
          if (data is Map && data['errors'] != null) {
            throw Exception((data['errors'] as List).join('\n'));
          }
          throw Exception(S.current.error_imageFormatUnsupported);
        }
        rethrow;
      } catch (e) {
        debugPrint('[DiscourseService] Upload image failed: $e');
        rethrow;
      }
    }

    // 不可达，但编译器需要
    throw Exception(S.current.error_uploadNoUrl);
  }

  /// 上传图片（uploadFile 的别名，保持向后兼容）
  Future<UploadResult> uploadImage(
    String filePath, {
    CancelToken? cancelToken,
    UploadProgressCallback? onProgress,
  }) => uploadFile(filePath, cancelToken: cancelToken, onProgress: onProgress);

  /// 受限站点的媒体附件路径，保留原字节并使用 `.xz` 名称上传。
  /// App 播放经过 MediaCompatService；网页兼容性仍取决于服务端响应头。
  /// 上传前按站点附件上限检查体积，压缩由调用方完成。
  Future<UploadResult> uploadMediaAsXz(
    String filePath, {
    CancelToken? cancelToken,
    UploadProgressCallback? onProgress,
  }) async {
    checkUploadCancelled(cancelToken);
    onProgress?.call(const UploadProgress(phase: UploadPhase.preparing));
    final size = await File(filePath).length();
    final maxBytes = await waitForUpload(MediaUploadLimits.load(), cancelToken);
    checkUploadCancelled(cancelToken);
    if (maxBytes != null && size >= maxBytes) {
      throw Exception(
        '媒体文件须小于 ${UploadResult.formatFileSize(maxBytes)},当前 ${UploadResult.formatFileSize(size)};'
        '请先压缩后再上传',
      );
    }
    final base = filePath.split('/').last;
    final dot = base.lastIndexOf('.');
    final stem = dot > 0 ? base.substring(0, dot) : base;
    final xzName = '$stem.xz';
    return uploadFile(
      filePath,
      filenameOverride: xzName,
      contentTypeOverride: DioMediaType('application', 'x-xz'),
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
  }

  Future<
    ({
      List<Map<String, dynamic>> rawUploads,
      Map<String, ResolvedUploadUrl>? resolved,
    })
  >
  _lookupUrlsCore(List<String> shortUrls) async {
    final batchResolved = <String, ResolvedUploadUrl>{};
    final missingUrls = <String>[];
    final seenMissing = <String>{};

    for (final url in shortUrls) {
      final cached = _urlCache[url];
      if (cached != null) {
        batchResolved[url] = cached;
      } else if (seenMissing.add(url)) {
        missingUrls.add(url);
      }
    }

    if (missingUrls.isEmpty) {
      return (rawUploads: <Map<String, dynamic>>[], resolved: batchResolved);
    }

    try {
      final response = await _dio.post(
        '/uploads/lookup-urls',
        data: {'short_urls': missingUrls},
      );

      final List<dynamic> uploads = response.data;
      final result = <Map<String, dynamic>>[];

      for (final item in uploads) {
        if (item is Map<String, dynamic>) {
          result.add(item);
          final shortUrl = item['short_url'] as String?;
          final url = item['url'] as String?;
          if (shortUrl != null && url != null) {
            final entry = ResolvedUploadUrl(
              url: url,
              shortPath: item['short_path'] as String?,
            );
            batchResolved[shortUrl] = entry;
            _urlCache[shortUrl] = entry;
          }
        }
      }
      // 请求成功但未返回的短链 = 上传不存在(已删除/失效),写负缓存
      // 会话内不再重试(对齐官方 MISSING);网络失败(catch 分支)不写,
      // 临时性失败下次仍可重试。
      // 必须以本次响应的局部结果表 batchResolved 为准，绝不回查有 LRU 上限的
      // _urlCache，避免单批超过缓存上限时刚写入的成功短链被淘汰后误标为 missing。
      for (final url in missingUrls) {
        if (!batchResolved.containsKey(url)) {
          batchResolved[url] = ResolvedUploadUrl.missing;
          _urlCache[url] = ResolvedUploadUrl.missing;
        }
      }
      return (rawUploads: result, resolved: batchResolved);
    } catch (e) {
      // 解析失败不影响正文渲染:返回空表让调用方走原始 URL 兜底。
      debugPrint('[DiscourseService] lookupUrls failed: $e');
      return (
        rawUploads: <Map<String, dynamic>>[],
        resolved: batchResolved.isEmpty ? null : batchResolved,
      );
    }
  }

  /// 批量解析 short_url。
  ///
  /// 限流重试交给恢复层(RateLimitPolicy 按 Retry-After 等待后重放):这个
  /// 请求的体是普通 Map,可以安全重放 —— 与 [uploadFile] 的 FormData 不同,
  /// 那边必须自己循环重建请求体。
  ///
  /// 曾经这里也有一份手写的 maxRetries=3 循环,与恢复层职责重叠:同一个 429
  /// 先被恢复层退避重试、失败后再进本循环等 5 秒重试,最坏叠成十几次尝试。
  Future<List<Map<String, dynamic>>> lookupUrls(List<String> shortUrls) async {
    final res = await _lookupUrlsCore(shortUrls);
    return res.rawUploads;
  }

  /// 微批量合并窗口内待解析的 short_url 及其结果 Completer
  Map<String, Completer<ResolvedUploadUrl?>>? _pendingLookupBatch;

  /// 进行中的解析请求（同一 short_url 共享同一个 Future，避免重复请求）
  final Map<String, Future<ResolvedUploadUrl?>> _inflightLookups = {};

  /// 将单条解析请求合并进微批量窗口：
  /// 同一帧/短时间内多张图片各自触发的解析会合并为一次 lookup-urls 请求，
  /// 避免上传多张图后瞬时并发多个 POST 触发速率限制，同时直接向等待者交付
  /// 本次批量的局部解析结果，避免大批量场景受全局 LRU 淘汰影响。
  Future<ResolvedUploadUrl?> _lookupBatched(String shortUrl) {
    final inflight = _inflightLookups[shortUrl];
    if (inflight != null) return inflight;

    if (_pendingLookupBatch == null) {
      final batch = <String, Completer<ResolvedUploadUrl?>>{};
      _pendingLookupBatch = batch;

      Future.delayed(const Duration(milliseconds: 50), () async {
        // 关闭收集窗口，后续请求进入下一批
        _pendingLookupBatch = null;
        Map<String, ResolvedUploadUrl>? resolved;
        try {
          final res = await _lookupUrlsCore(batch.keys.toList());
          resolved = res.resolved;
        } finally {
          for (final entry in batch.entries) {
            _inflightLookups.remove(entry.key);
            if (!entry.value.isCompleted) {
              entry.value.complete(resolved?[entry.key]);
            }
          }
        }
      });
    }

    final completer = Completer<ResolvedUploadUrl?>();
    _pendingLookupBatch![shortUrl] = completer;
    final future = completer.future;
    _inflightLookups[shortUrl] = future;
    return future;
  }

  /// 解析单个 short_url。返回 null = 网络失败(可重试);
  /// [ResolvedUploadUrl.missing] = 服务端确认不存在(调用方按裂图处理)。
  Future<ResolvedUploadUrl?> resolveShortUpload(String shortUrl) async {
    if (!shortUrl.startsWith('upload://')) {
      return ResolvedUploadUrl(url: shortUrl, shortPath: shortUrl);
    }

    final cached = _urlCache[shortUrl];
    if (cached != null) {
      return cached;
    }

    return _lookupBatched(shortUrl);
  }

  Future<String?> resolveShortUrl(String shortUrl) async {
    if (!shortUrl.startsWith('upload://')) return shortUrl;

    final resolved = await resolveShortUpload(shortUrl);
    if (resolved == null || resolved.isMissing) return null;
    return resolved.mediaUrl();
  }

  Future<String?> resolveShortUrlForLink(String shortUrl) async {
    if (!shortUrl.startsWith('upload://')) return shortUrl;

    final resolved = await resolveShortUpload(shortUrl);
    if (resolved == null || resolved.isMissing) return null;

    final secureUploads =
        PreloadedDataService().siteSettingsSync?['secure_uploads'] == true;
    return resolved.linkUrl(secureUploads: secureUploads);
  }
}
