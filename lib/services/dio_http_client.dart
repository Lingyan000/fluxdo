import 'log/log_policy.dart';
import 'request_cancellation.dart';
import 'svg_image_cookies.dart';
import 'download_request_queue.dart';
export 'download_request_queue.dart' show DownloadPriority;

import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart' as dio;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;

import '../constants.dart';
import '../utils/svg_utils.dart';
import 'app_logger.dart';
import 'auth_session.dart';
import 'image_http_cache_policy.dart';
import 'network/core/net_core_http_adapter.dart';
import 'network/interceptors/redirect_interceptor.dart';
import 'network/discourse_dio.dart';
import 'network/deadline_dio.dart';
import 'network/adapters/webview_http_adapter.dart';

/// [DioHttpClient.fetchBytes] 的非 200 响应。
///
/// 继承 [http.ClientException] 保持既有 catch 语义不变;需要按状态码
/// 分流的调用方(如 emoji 表情集缺图 404 回退)据 [statusCode] 判定,
/// 不必解析消息文本。
class HttpStatusException extends http.ClientException {
  HttpStatusException(this.statusCode, Uri url)
    : super('HTTP $statusCode for $url', url);

  final int? statusCode;
}

/// 包装 Dio 的 http.BaseClient 实现,给 flutter_cache_manager / image 下载用。
///
/// 普通图片按 request URL host 分流，SVG 额外读取目标站点的浏览器会话。
/// - **主域** (`linux.do` 及其子域):用 `_mainDomainDio`,带 cookie。
///   原因:`/uploads/secure-uploads/*` 私密图、user_avatar 在某些配置下需要
///   session cookie 才能访问。关掉 cookie 会让这些图 403。
///   但仍关掉 CfChallenge / Retry(图片自动 CF 验证 / 重试意义不大)。
///
/// - **第三方 CDN** (`s.pwsh.us.kg` / `cdn.ldstatic.com` / 其它):用 `_cdnDio`,
///   **完全不带 cookie**。CDN 根本不读 cookie header,带过去也无效;反而每张
///   图都触发 cookie jar 磁盘读写,30 张同屏 = 60 次磁盘 IO + cookie jar 锁
///   争用,这是"PNG 等半天"的根因。
/// - **SVG**：通过独立的懒加载客户端携带符合 URL 和跨站规则的 Cookie，
///   不扩展普通图片的 Cookie 查询范围。
class DioHttpClient extends http.BaseClient {
  static DioHttpClient? _instance;
  static int _nextResponseSeq = 0;

  final dio.Dio _mainDomainDio;
  final dio.Dio _cdnDio;
  dio.Dio? _svgDioInstance;

  dio.Dio get _svgDio => _svgDioInstance ??= DiscourseDio.create(
    defaultHeaders: _imageHeaders,
    maxConcurrent: null,
    enableCookies: false,
    enableCfChallenge: false,
    enableRetry: false,
    enableNetworkLog: false,
  )..interceptors.insert(0, SvgImageCookieInterceptor());

  factory DioHttpClient() {
    _instance ??= DioHttpClient._internal();
    return _instance!;
  }

  @visibleForTesting
  DioHttpClient.withClients(this._mainDomainDio, this._cdnDio) {
    _svgDioInstance = _cdnDio;
    if (!_cdnDio.interceptors.any((i) => i is SvgImageCookieInterceptor)) {
      _cdnDio.interceptors.insert(0, SvgImageCookieInterceptor());
    }
  }

  DioHttpClient._internal()
    : _mainDomainDio = DiscourseDio.create(
        defaultHeaders: _imageHeaders,
        maxConcurrent: null,
        enableCookies: true, // 主域需要 cookie 走 secure-uploads
        enableCfChallenge: false,
        enableRetry: false,
        enableNetworkLog: false, // 几百张图都 log 占主线程
      ),
      _cdnDio = DiscourseDio.create(
        defaultHeaders: _imageHeaders,
        maxConcurrent: null,
        enableCookies: false, // CDN 完全不需要 cookie
        enableCfChallenge: false,
        enableRetry: false,
        enableNetworkLog: false,
      );

  static const Map<String, String> _imageHeaders = {
    'Accept': '*/*',
    'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
  };

  /// 头像与 emoji 共享 12 槽小图池；静态头像最多 6 个、可能的动图
  /// 头像最多 2 个，组间公平轮转，避免大动图阻塞静态头像。
  /// 没有头像时 emoji 仍可使用原有 12 槽，不因固定分配而降低吞吐。
  /// 正文/原图等 6 槽、贴纸原文件 3 槽、贴纸缩略图 12 槽各自独立，总上限 33。
  /// 槽位覆盖响应体消费及写盘背压，不随域名数量扩容；任务数约束
  /// 不等同于字节预算或进程总内存上限，动图头像也受头像组上限约束。
  static final DownloadRequestQueue _smallSemaphore = DownloadRequestQueue(
    12,
    groupLimits: {'small': 12, 'avatar': 6, 'avatarAnimation': 2},
  );
  static final DownloadRequestQueue _contentSemaphore = DownloadRequestQueue(
    6,
    reservedHighSlots: 1,
  );
  static final DownloadRequestQueue _stickerSemaphore = DownloadRequestQueue(
    3,
    reservedHighSlots: 1,
  );

  /// 贴纸缩略图源（缩放代理 / Range 首帧）：响应只有几 KB，耗时主要在
  /// 服务端处理（冷请求约 0.9s/张），吞吐受并发数限制。实测 60 张冷请求
  /// 6 槽 13.6s、12 槽约 6s；预留 2 槽给前台(预览页、面板可见格子)。
  static final DownloadRequestQueue _stickerThumbSemaphore =
      DownloadRequestQueue(12, reservedHighSlots: 2);

  /// [send](http.BaseClient 接口,现无常驻调用方)沿用内容通道。
  static DownloadRequestQueue get _downloadSemaphore => _contentSemaphore;

  static DownloadRequestQueue _semaphoreOf(DownloadChannel channel) =>
      switch (channel) {
        DownloadChannel.small => _smallSemaphore,
        DownloadChannel.avatar => _smallSemaphore,
        DownloadChannel.avatarAnimation => _smallSemaphore,
        DownloadChannel.content => _contentSemaphore,
        DownloadChannel.sticker => _stickerSemaphore,
        DownloadChannel.stickerThumb => _stickerThumbSemaphore,
      };

  /// 把仍在 [channel] 等待队列中的 [url] 提到高优先级(滚入视野)。
  /// 在途/未排队/已完成均为无操作 —— 幂等,调用方无需判断状态。
  static void bumpPending(DownloadChannel channel, String url) =>
      _semaphoreOf(channel).bump(url);

  /// 把仍在 [channel] 等待队列中的 [url] 沉到低优先级队尾(滚出视野)。
  static void sinkPending(DownloadChannel channel, String url) =>
      _semaphoreOf(channel).sink(url);

  static void Function() retainForeground(
    DownloadChannel channel,
    String url,
  ) => _semaphoreOf(channel).retainForeground(url);

  /// 提取 [AppConstants.baseUrl] 的 host(例如 `linux.do`),用于判断主域。
  /// 注意是 host 比对而不是 URL prefix 比对 —— 子域(`auth.linux.do` 等)
  /// 也算主域,会走带 cookie 的 dio。
  static final String _mainHost = Uri.parse(AppConstants.baseUrl).host;

  /// 判断目标 URI 是否属于主域或其子域（默认会走携带 CookieJar 的主域客户端）。
  static bool isMainDomainUri(Uri url) {
    final host = url.host;
    if (host.isEmpty) return false;
    // 主域精确匹配 或 是主域的子域(*.linux.do)
    return host == _mainHost || host.endsWith('.$_mainHost');
  }

  bool _isMainDomain(Uri url) => isMainDomainUri(url);

  dio.Dio _selectDio(Uri url) => _isMainDomain(url) ? _mainDomainDio : _cdnDio;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    await _downloadSemaphore.acquire(
      request.url.toString(),
      DownloadPriority.normal,
    );
    try {
      // 转换 headers
      final headers = <String, dynamic>{};
      request.headers.forEach((key, value) {
        headers[key] = value;
      });

      // 获取请求体
      Uint8List? bodyBytes;
      if (request is http.Request && request.bodyBytes.isNotEmpty) {
        bodyBytes = request.bodyBytes;
      } else if (request is http.MultipartRequest) {
        // MultipartRequest 需要特殊处理
        final stream = request.finalize();
        final bytes = await stream.toBytes();
        bodyBytes = Uint8List.fromList(bytes);
      }

      // 按 host 选 dio:主域用 _mainDomainDio(带 cookie),CDN 用 _cdnDio(lean)
      final isMainDomain = _isMainDomain(request.url);
      final extra = <String, dynamic>{};
      if (isMainDomain) {
        extra[WebViewHttpAdapter.resourceKindExtraKey] =
            WebViewHttpAdapter.resourceKindImage;
        extra[WebViewHttpAdapter.cookieModeExtraKey] =
            WebViewHttpAdapter.cookieModeReadOnly;
      }
      final response = await _selectDio(request.url).request<dio.ResponseBody>(
        request.url.toString(),
        options: dio.Options(
          method: request.method,
          headers: headers,
          responseType: dio.ResponseType.stream,
          extra: extra,
          // 接受所有状态码，让调用方处理
          validateStatus: (status) => true,
        ),
        data: bodyBytes != null ? Stream.fromIterable([bodyBytes]) : null,
      );

      // 转换响应 headers
      final responseHeaders = <String, String>{};
      response.headers.forEach((name, values) {
        responseHeaders[name] = values.join(', ');
      });

      // 在并发槽内读完整个 body(见 _downloadSemaphore 注释)
      final builder = BytesBuilder(copy: false);
      final responseBody = response.data;
      if (responseBody != null) {
        await for (final chunk in responseBody.stream) {
          builder.add(chunk);
        }
      }
      final bodyData = builder.takeBytes();

      return http.StreamedResponse(
        Stream.value(bodyData),
        response.statusCode ?? 200,
        headers: responseHeaders,
        // 用实际字节数而不是 content-length header:gzip 解压后两者可能不一致
        contentLength: bodyData.length,
        request: request,
        reasonPhrase: response.statusMessage,
      );
    } on dio.DioException catch (e) {
      // 将 DioException 转换为 http 包可以理解的异常
      if (e.type == dio.DioExceptionType.connectionTimeout ||
          e.type == dio.DioExceptionType.receiveTimeout) {
        throw http.ClientException(
          'Request timeout: ${e.message}',
          request.url,
        );
      }
      throw http.ClientException('Dio error: ${e.message}', request.url);
    } finally {
      _downloadSemaphore.release();
    }
  }

  @override
  void close() {
    // 不关闭共享的 Dio 实例
  }

  /// 直接拉取 URL 的完整字节(BlobImageCache 专用):按 [channel] 选
  /// 并发通道、同一套双 dio 分流,流式读 body 逐 chunk 上报进度。
  ///
  /// 非 200 抛 [http.ClientException];[onProgress] 的 total 在响应无
  /// content-length(或 gzip)时为 null。
  ///
  /// [headers] 带 `Range` 时 206 也算成功;[onHead] 在读 body 前拿到状态码
  /// 与响应头(Range 调用方据此读 `content-range`,判断服务端是否忽略了 Range)。
  /// [acceptNotModified] 仅供持有旧响应的调用方校验缓存，304 返回空字节。
  Future<Uint8List> fetchBytes(
    Uri url, {
    DownloadChannel channel = DownloadChannel.content,
    DownloadPriority priority = DownloadPriority.normal,
    void Function(int received, int? total)? onProgress,
    Future<void> Function(Uint8List bytes)? onBytesReady,
    dio.CancelToken? cancellation,
    Duration callTimeout = const Duration(minutes: 2),
    Map<String, String>? headers,
    void Function(int statusCode, dio.Headers headers)? onHead,
    bool acceptNotModified = false,
    SvgImageCookieSnapshot? svgCookies,
  }) async {
    try {
      return await DeadlineDio.withDeadline(
        dio.RequestOptions(path: url.toString(), cancelToken: cancellation),
        callTimeout,
        (request) => _fetchBytes(
          url,
          channel: channel,
          priority: priority,
          onProgress: onProgress,
          onBytesReady: onBytesReady,
          cancellation: request.cancelToken,
          requestExtra: request.extra,
          headers: headers,
          onHead: onHead,
          acceptNotModified: acceptNotModified,
          svgCookies: svgCookies,
        ),
      );
    } on dio.DioException catch (error) {
      throw http.ClientException('Dio error: ${error.message}', url);
    }
  }

  Future<Uint8List> _fetchBytes(
    Uri url, {
    required DownloadChannel channel,
    required DownloadPriority priority,
    required void Function(int received, int? total)? onProgress,
    required Future<void> Function(Uint8List bytes)? onBytesReady,
    required dio.CancelToken? cancellation,
    required Map<String, dynamic> requestExtra,
    Map<String, String>? headers,
    void Function(int statusCode, dio.Headers headers)? onHead,
    required bool acceptNotModified,
    SvgImageCookieSnapshot? svgCookies,
  }) async {
    final isRange =
        headers?.keys.any((key) => key.toLowerCase() == 'range') ?? false;
    final elapsed = Stopwatch()..start();
    final semaphore = _semaphoreOf(channel);
    final group = switch (channel) {
      DownloadChannel.small ||
      DownloadChannel.avatar ||
      DownloadChannel.avatarAnimation => channel.name,
      _ => null,
    };
    final cancelToken = cancellation ?? dio.CancelToken();
    cancelToken.throwIfCancellationRequested();
    // 在进入下载槽排队前同步捕获生成条件校验头时的身份、Cookie、撤销代次与进程会话标识，
    // 防止排队等待或网络在途期间发生跨桶撤销后，仍携带旧 ETag 拿到 304 复活或导出已撤销旧图。
    final urlString = url.toString();
    final enqueueGeneration = AuthSession().generation;
    final enqueueCookieRevision = SvgImageCookies.revision;
    final enqueueUrlRevocation = SvgImageCookies.urlRevocationOf(urlString);
    final enqueueSessionId = SvgImageCookies.processSessionId;
    await semaphore.acquire(
      urlString,
      priority,
      cancelled: cancelToken.whenCancel.then((_) {}),
      group: group,
    );
    final queueMs = elapsed.elapsedMilliseconds;
    final foregroundAtStart =
        priority == DownloadPriority.high || semaphore.isForeground(urlString);
    var completed = false;
    int? headMs;
    int? bodyMs;
    int? status;
    String? protocol;
    Map<String, dynamic>? connection;
    var receivedBytes = 0;
    final diagnosticExtra = <String, dynamic>{
      ...requestExtra,
      'traceId': LogPolicy.newTraceId(),
    };
    try {
      cancelToken.throwIfCancellationRequested();
      var requestGeneration = AuthSession().generation;
      var requestCookieRevision = SvgImageCookies.revision;
      var requestUrlRevocation = SvgImageCookies.urlRevocationOf(urlString);
      var requestSessionId = SvgImageCookies.processSessionId;
      final validationStale =
          requestGeneration != enqueueGeneration ||
          requestCookieRevision != enqueueCookieRevision ||
          requestUrlRevocation != enqueueUrlRevocation ||
          requestSessionId != enqueueSessionId;

      Map<String, dynamic>? stripConditionalHeaders(Map<String, dynamic>? src) {
        if (src == null) return null;
        return <String, dynamic>{
          for (final entry in src.entries)
            if (entry.key.toLowerCase() != 'if-none-match' &&
                entry.key.toLowerCase() != 'if-modified-since')
              entry.key: entry.value,
        };
      }

      var hasConditionalHeader = false;
      if (headers != null) {
        for (final key in headers.keys) {
          final lower = key.toLowerCase();
          if (lower == 'if-none-match' || lower == 'if-modified-since') {
            hasConditionalHeader = true;
            break;
          }
        }
      }
      Map<String, dynamic>? effectiveHeaders =
          (validationStale && hasConditionalHeader)
          ? stripConditionalHeaders(headers)
          : headers;
      var effectiveAcceptNotModified =
          acceptNotModified && !validationStale && hasConditionalHeader;
      final isMainDomain = _isMainDomain(url);

      Map<String, dynamic> buildRequestExtra() {
        final extra = <String, dynamic>{
          ...requestExtra,
          'traceId': diagnosticExtra['traceId'],
          SvgImageCookies.originUrlExtraKey: urlString,
        };
        if (svgCookies != null) {
          extra[SvgImageCookies.requestExtraKey] = true;
          extra[SvgImageCookies.snapshotExtraKey] = svgCookies;
        }
        if (svgCookies == null && isMainDomain) {
          extra[WebViewHttpAdapter.resourceKindExtraKey] =
              WebViewHttpAdapter.resourceKindImage;
          extra[WebViewHttpAdapter.cookieModeExtraKey] =
              WebViewHttpAdapter.cookieModeReadOnly;
        }
        return extra;
      }

      Future<dio.Response<dio.ResponseBody>> sendOnce(
        Map<String, dynamic>? reqHeaders,
      ) => (svgCookies == null ? _selectDio(url) : _svgDio)
          .get<dio.ResponseBody>(
            urlString,
            cancelToken: cancelToken,
            options: dio.Options(
              responseType: dio.ResponseType.stream,
              extra: buildRequestExtra(),
              headers: reqHeaders,
              validateStatus: (status) => true,
            ),
          );

      bool is304ExternallyInvalidated({
        required int? headRevocation,
        required int? headPrevRevocation,
      }) {
        final currentRev = SvgImageCookies.urlRevocationOf(urlString);
        // 精准区分「在途/等待写盘回调期间被他桶外部撤销」与「仅本次 304 自身触发撤销」：
        // 若本响应自己触发了 headRevocation，则 headPrevRevocation 须等于 requestUrlRevocation
        // 且此后无额外推进；否则说明存在外部撤销。
        final externallyRevoked = headRevocation == null
            ? currentRev != requestUrlRevocation
            : (headPrevRevocation != requestUrlRevocation ||
                  currentRev != headRevocation);
        return externallyRevoked ||
            SvgImageCookies.processSessionId != requestSessionId ||
            AuthSession().generation != requestGeneration ||
            SvgImageCookies.revision != requestCookieRevision;
      }

      var retriedUnconditionalAfter304 = false;
      while (true) {
        completed = false;
        final response = await sendOnce(effectiveHeaders);
        final sawSetCookie =
            response.headers['set-cookie'] != null ||
            response.requestOptions.extra[RedirectInterceptor
                    .sawSetCookieKey] ==
                true;
        int? headRevocation =
            response.requestOptions.extra[SvgImageCookies
                    .headRevocationExtraKey]
                as int?;
        if (sawSetCookie && headRevocation == null) {
          headRevocation = SvgImageCookies.recordHeadRevocation(
            response.requestOptions.extra,
            urlString,
          );
        }

        // 304 响应不携带消息体：在调用 onHead(304) 之前先排空响应流并复核发请求后的代次/身份/会话。
        // 若请求经过重定向（已离开产生校验器的入口 URI），绝不接受目标的 304 复用入口旧正文；
        // 若条件请求在途期间已被其他请求撤销、切号或切会话，严禁把 304 交给 BlobImageCache
        // （避免其直接 return cached! 导出已撤销旧图），而是立刻在同一下载槽剥离旧条件头无条件重取。
        final rawRedirectHops =
            response.requestOptions.extra[RedirectInterceptor.hopsKey];
        final wasRedirected =
            rawRedirectHops is List && rawRedirectHops.isNotEmpty;
        Uint8List? preDrained304Bytes;
        if (response.statusCode == 304 &&
            effectiveAcceptNotModified &&
            !wasRedirected) {
          final drainBuilder = BytesBuilder(copy: false);
          final body304 = response.data;
          if (body304 != null) {
            await for (final chunk in body304.stream) {
              drainBuilder.add(chunk);
              receivedBytes += chunk.length;
            }
          }
          final headPrevRevocation =
              response.requestOptions.extra[SvgImageCookies
                      .headPrevRevocationExtraKey]
                  as int?;
          if (AuthSession().generation != requestGeneration) {
            throw StateError('图片请求期间登录身份已变更');
          }
          if (!retriedUnconditionalAfter304 &&
              is304ExternallyInvalidated(
                headRevocation: headRevocation,
                headPrevRevocation: headPrevRevocation,
              )) {
            cancelToken.throwIfCancellationRequested();
            retriedUnconditionalAfter304 = true;
            effectiveHeaders = stripConditionalHeaders(headers);
            effectiveAcceptNotModified = false;
            requestGeneration = AuthSession().generation;
            requestCookieRevision = SvgImageCookies.revision;
            requestUrlRevocation = SvgImageCookies.urlRevocationOf(urlString);
            requestSessionId = SvgImageCookies.processSessionId;
            continue;
          }
          preDrained304Bytes = drainBuilder.takeBytes();
        }

      diagnosticExtra.addAll(response.requestOptions.extra);
      headMs = elapsed.elapsedMilliseconds - queueMs;
      status = response.statusCode;
      protocol =
          response.extra[dio.HttpClientAdapter.extraKeyHttpVersion] as String?;
      final coreConnection = response.extra[netCoreConnectionExtraKey];
      if (coreConnection is Map) {
        connection = {
          for (final key in [
            'connectionId',
            'reused',
            'tlsResumed',
            'echApplied',
            'echAccepted',
            'connectMs',
            'ttfbMs',
          ])
            if (coreConnection.containsKey(key)) key: coreConnection[key],
        };
      }
      if (response.statusCode != 200 &&
          !(isRange && response.statusCode == 206) &&
          !(effectiveAcceptNotModified &&
              !wasRedirected &&
              response.statusCode == 304)) {
        throw HttpStatusException(response.statusCode, url);
      }
      final rawTrace =
          response.extra[SvgImageCookieInterceptor.traceExtraKey];
      final isSvgMime = SvgUtils.isSvgMime(
        response.headers.value('content-type'),
      );
      final redirectHops =
          response.requestOptions.extra[RedirectInterceptor.hopsKey];
      final hopCount = redirectHops is List ? redirectHops.length : 0;
      if (rawTrace is SvgImageCredentialTrace || isSvgMime) {
        SvgImageCookies.markKnownSvgUrl(urlString);
      }
      final isKnownSvgAtHead =
          rawTrace is SvgImageCredentialTrace ||
          isSvgMime ||
          SvgImageCookies.isKnownSvgUrl(urlString);
      // 已知 SVG / 304 响应头若已足以判定必须撤销共享资格，在读正文前即推进撤销代次。
      if (response.statusCode == 304) {
        final safeSingleHopAnonymous304 =
            rawTrace is SvgImageCredentialTrace &&
            !rawTrace.isIncomplete &&
            !rawTrace.hasSetCookie &&
            !sawSetCookie &&
            !rawTrace.anyHopSentCookie &&
            rawTrace.hops.length == 1;
        if (!safeSingleHopAnonymous304) {
          headRevocation ??= SvgImageCookies.recordHeadRevocation(
            response.requestOptions.extra,
            urlString,
          );
          response.headers.set('cache-control', 'no-store');
        }
      } else if (isKnownSvgAtHead) {
        final mustRevokeAtHead = rawTrace is SvgImageCredentialTrace
            ? (rawTrace.hasSetCookie || sawSetCookie || rawTrace.isIncomplete)
            : (svgCookies == null && !isMainDomain)
            ? (sawSetCookie || hopCount > 1)
            : true;
        if (mustRevokeAtHead) {
          headRevocation ??= SvgImageCookies.revokeSharedUrl(urlString);
          response.headers.set('cache-control', 'no-store');
        }
      }

      onHead?.call(response.statusCode!, response.headers);
      final contentLength = int.tryParse(
        response.headers.value('content-length') ?? '',
      );
      final total = (contentLength != null && contentLength > 0)
          ? contentLength
          : null;

      final Uint8List bytes;
      if (preDrained304Bytes != null) {
        bytes = preDrained304Bytes;
      } else {
        final builder = BytesBuilder(copy: false);
        final body = response.data;
        if (body != null) {
          await for (final chunk in body.stream) {
            builder.add(chunk);
            receivedBytes += chunk.length;
            onProgress?.call(builder.length, total);
          }
        }
        bytes = builder.takeBytes();
      }
      bodyMs = elapsed.elapsedMilliseconds - queueMs - headMs;
      completed = true;
      final responseSeq = ++_nextResponseSeq;
      if (response.statusCode == 304) {
        // 304 空体续期无法把新 trace 附着到旧磁盘字节上：
        // 若缺少完整单跳匿名 trace、出现 Set-Cookie、发送过 Cookie 或发生重定向，
        // 必须在写盘回调（及可能阻塞的 pending.completed）之前立刻撤销该 URL 的内存共享资格、
        // 收紧为 no-store 并写入本次 responseSeq，阻断写盘等待窗口内跨帖命中旧 200 共享条目；
        // 若请求在途期间其他桶已推进撤销代次，则沿用发请求时的旧代次并禁止续期落盘。
        final safeSingleHopAnonymous304 =
            rawTrace is SvgImageCredentialTrace &&
            !rawTrace.isIncomplete &&
            !rawTrace.hasSetCookie &&
            !sawSetCookie &&
            !rawTrace.anyHopSentCookie &&
            rawTrace.hops.length == 1;
        if (!safeSingleHopAnonymous304) {
          headRevocation ??= SvgImageCookies.recordHeadRevocation(
            response.requestOptions.extra,
            urlString,
          );
          response.headers.set('cache-control', 'no-store');
        }
        final currentUrlRevocation = SvgImageCookies.urlRevocationOf(
          urlString,
        );
        final canPersistSingleHopAnonymous304 =
            safeSingleHopAnonymous304 &&
            requestUrlRevocation == currentUrlRevocation &&
            SvgImageCookies.processSessionId == requestSessionId;
        if (!canPersistSingleHopAnonymous304) {
          response.headers.set('cache-control', 'no-store');
        }
        final urlRevocation304 = !safeSingleHopAnonymous304
            ? (headRevocation ?? SvgImageCookies.revokeSharedUrl(urlString))
            : requestUrlRevocation;
        // 将本次 304 完整的逐跳凭据链挂在响应头上，由 BlobImageCache 附着到独立的 304 字节副本：
        // 非安全单跳匿名 304 仍保持 isIncomplete=true（防展示层跨帖共享），但完整保留全部重定向跳
        // 的 uri / cacheKey / validUntil，供导出层准确核验目标跳短期 Cookie 到期。
        final SvgImageCredentialTrace trace304 =
            rawTrace is SvgImageCredentialTrace
            ? SvgImageCredentialTrace(
                originUrl: rawTrace.originUrl,
                hops: rawTrace.hops,
                hasSetCookie: rawTrace.hasSetCookie || sawSetCookie,
                generation: rawTrace.generation,
                cookieRevision: rawTrace.cookieRevision,
                isIncomplete: !safeSingleHopAnonymous304,
                responseSeq: responseSeq,
                urlRevocation: urlRevocation304,
              )
            : SvgImageCredentialTrace.incomplete(
                originUrl: urlString,
                hasSetCookie: sawSetCookie,
                generation: requestGeneration,
                cookieRevision: requestCookieRevision,
                responseSeq: responseSeq,
                urlRevocation: urlRevocation304,
              );
        ImageHttpCachePolicy.attachResponseMeta(
          response.headers,
          responseSeq: responseSeq,
          verifiedSingleHopAnonymous: canPersistSingleHopAnonymous304,
          verifiedUrlRevocation: canPersistSingleHopAnonymous304
              ? requestUrlRevocation
              : null,
          verifiedUrl: canPersistSingleHopAnonymous304 ? urlString : null,
          verifiedSessionId: canPersistSingleHopAnonymous304
              ? requestSessionId
              : null,
          responseTrace: trace304,
        );
      } else if (bytes.isNotEmpty) {
        // 严格按正文内容判断是否合法 SVG 文档，不混入 HTTP MIME 标记。
        final hasValidSvgBody = SvgUtils.isSvgContentBytes(bytes);
        if (hasValidSvgBody) {
          SvgImageCookies.markKnownSvgUrl(urlString);
        }
        if (rawTrace is SvgImageCredentialTrace) {
          if (isSvgMime && !hasValidSvgBody) {
            SvgUtils.markSvgMimeResponse(bytes);
          }
          final hash = ImageHttpCachePolicy.contentDigest(bytes);
          final mergedSetCookie = rawTrace.hasSetCookie || sawSetCookie;
          final incomplete = rawTrace.isIncomplete || !hasValidSvgBody;
          // 磁盘元数据 .http.json 只记录入口单跳 cookieKey，无法持久化重定向目标跳；
          // 发生重定向、发送过 Cookie、含 Set-Cookie 或链路/正文不完整的 SVG 一律在写盘前收紧为 no-store。
          // 普通 200 沿用发起请求时的撤销代次；若在途期间已被并发撤销，同样禁落盘并由展示层判死重验。
          final isSingleHopAnonymous =
              hasValidSvgBody &&
              !mergedSetCookie &&
              !rawTrace.anyHopSentCookie &&
              !incomplete &&
              rawTrace.hops.length == 1;
          final currentUrlRevocation = SvgImageCookies.urlRevocationOf(
            urlString,
          );
          final urlRevocation = (mergedSetCookie || incomplete)
              ? (headRevocation ?? SvgImageCookies.revokeSharedUrl(urlString))
              : requestUrlRevocation;
          final canPersistSingleHopAnonymous =
              isSingleHopAnonymous &&
              urlRevocation == currentUrlRevocation &&
              SvgImageCookies.processSessionId == requestSessionId;
          if (!canPersistSingleHopAnonymous) {
            response.headers.set('cache-control', 'no-store');
          }
          ImageHttpCachePolicy.attachResponseMeta(
            response.headers,
            responseSeq: responseSeq,
            verifiedSingleHopAnonymous: canPersistSingleHopAnonymous,
            verifiedUrlRevocation: canPersistSingleHopAnonymous
                ? urlRevocation
                : null,
            verifiedUrl: canPersistSingleHopAnonymous ? urlString : null,
            verifiedSessionId: canPersistSingleHopAnonymous
                ? requestSessionId
                : null,
          );
          SvgImageCookies.attachTraceToBytes(
            bytes,
            SvgImageCredentialTrace(
              originUrl: rawTrace.originUrl,
              hops: rawTrace.hops,
              hasSetCookie: mergedSetCookie,
              generation: rawTrace.generation,
              cookieRevision: rawTrace.cookieRevision,
              contentHash: await hash,
              isIncomplete: incomplete,
              responseSeq: responseSeq,
              urlRevocation: urlRevocation,
            ),
          );
        } else if (hasValidSvgBody || isSvgMime) {
          final hash = ImageHttpCachePolicy.contentDigest(bytes);
          if (isSvgMime && !hasValidSvgBody) {
            // 响应声明 image/svg+xml 但正文非合法 SVG（如异常页/畸形文档）：
            // 对非位图魔数同步打标给 Blob 层走 SVG no-store 策略，禁止当普通位图落盘。
            SvgUtils.markSvgMimeResponse(bytes);
            response.headers.set('cache-control', 'no-store');
            final urlRevocation =
                headRevocation ?? SvgImageCookies.revokeSharedUrl(urlString);
            ImageHttpCachePolicy.attachResponseMeta(
              response.headers,
              responseSeq: responseSeq,
              verifiedSingleHopAnonymous: false,
            );
            SvgImageCookies.attachTraceToBytes(
              bytes,
              SvgImageCredentialTrace.incomplete(
                originUrl: urlString,
                hasSetCookie: sawSetCookie,
                generation: requestGeneration,
                cookieRevision: requestCookieRevision,
                contentHash: await hash,
                responseSeq: responseSeq,
                urlRevocation: urlRevocation,
              ),
            );
          } else if (svgCookies == null && !isMainDomain) {
            // 外部域名首次无后缀走无 Cookie CDN 客户端：不可能发送任何 Cookie；
            // 逐跳累计 Set-Cookie；凡发生重定向或含 Set-Cookie 一律在写盘前收紧为 no-store；
            // 多跳不可还原中间站标记为不完整；普通响应沿用发起请求时的撤销代次。
            final finalUri = response.requestOptions.uri;
            final redirected = hopCount > 0 || finalUri != url;
            final isSingleHopAnonymous = !sawSetCookie && !redirected;
            final currentUrlRevocation = SvgImageCookies.urlRevocationOf(
              urlString,
            );
            final urlRevocation = (sawSetCookie || hopCount > 1)
                ? (headRevocation ?? SvgImageCookies.revokeSharedUrl(urlString))
                : requestUrlRevocation;
            final canPersistSingleHopAnonymous =
                isSingleHopAnonymous &&
                urlRevocation == currentUrlRevocation &&
                SvgImageCookies.processSessionId == requestSessionId;
            if (!canPersistSingleHopAnonymous) {
              response.headers.set('cache-control', 'no-store');
            }
            ImageHttpCachePolicy.attachResponseMeta(
              response.headers,
              responseSeq: responseSeq,
              verifiedSingleHopAnonymous: canPersistSingleHopAnonymous,
              verifiedUrlRevocation: canPersistSingleHopAnonymous
                  ? urlRevocation
                  : null,
              verifiedUrl: canPersistSingleHopAnonymous ? urlString : null,
              verifiedSessionId: canPersistSingleHopAnonymous
                  ? requestSessionId
                  : null,
            );
            if (hopCount <= 1) {
              final validUntil = DateTime.now().add(
                const Duration(seconds: 30),
              );
              final hops = <SvgImageCredentialHop>[
                SvgImageCredentialHop(
                  uri: url,
                  isRedirectHop: false,
                  cacheKey: SvgImageCookieSnapshot.anonymousCacheKey,
                  validUntil: validUntil,
                ),
                if (finalUri != url)
                  SvgImageCredentialHop(
                    uri: finalUri,
                    isRedirectHop: true,
                    cacheKey: SvgImageCookieSnapshot.anonymousCacheKey,
                    validUntil: validUntil,
                  ),
              ];
              SvgImageCookies.attachTraceToBytes(
                bytes,
                SvgImageCredentialTrace(
                  originUrl: urlString,
                  hops: List<SvgImageCredentialHop>.unmodifiable(hops),
                  hasSetCookie: sawSetCookie,
                  generation: requestGeneration,
                  cookieRevision: requestCookieRevision,
                  contentHash: await hash,
                  responseSeq: responseSeq,
                  urlRevocation: urlRevocation,
                ),
              );
            } else {
              SvgImageCookies.attachTraceToBytes(
                bytes,
                SvgImageCredentialTrace.incomplete(
                  originUrl: urlString,
                  hasSetCookie: sawSetCookie,
                  generation: requestGeneration,
                  cookieRevision: requestCookieRevision,
                  contentHash: await hash,
                  responseSeq: responseSeq,
                  urlRevocation: urlRevocation,
                ),
              );
            }
          } else {
            // 主域无后缀或未走 SvgImageCookieInterceptor 的网络 SVG：写盘前收紧为 no-store，
            // 并显式标记为不完整网络响应，防止上层误判为磁盘缓存匿名图。
            response.headers.set('cache-control', 'no-store');
            final urlRevocation =
                headRevocation ?? SvgImageCookies.revokeSharedUrl(urlString);
            ImageHttpCachePolicy.attachResponseMeta(
              response.headers,
              responseSeq: responseSeq,
              verifiedSingleHopAnonymous: false,
            );
            SvgImageCookies.attachTraceToBytes(
              bytes,
              SvgImageCredentialTrace.incomplete(
                originUrl: url.toString(),
                hasSetCookie: sawSetCookie,
                generation: requestGeneration,
                cookieRevision: requestCookieRevision,
                contentHash: await hash,
                responseSeq: responseSeq,
                urlRevocation: urlRevocation,
              ),
            );
          }
        } else {
          // 正文读完时重新实时核对已知 SVG 状态，覆盖“PNG 响应头先到、另一桶 SVG 后到、PNG 正文最后读完”的并发交错窗口。
          final isKnownSvgAtBody =
              isKnownSvgAtHead || SvgImageCookies.isKnownSvgUrl(urlString);
          if (isKnownSvgAtBody &&
              (isMainDomain || sawSetCookie || hopCount > 1)) {
            final urlRevocation =
                headRevocation ?? SvgImageCookies.revokeSharedUrl(urlString);
            final hash = ImageHttpCachePolicy.contentDigest(bytes);
            response.headers.set('cache-control', 'no-store');
            ImageHttpCachePolicy.attachResponseMeta(
              response.headers,
              responseSeq: responseSeq,
              verifiedSingleHopAnonymous: false,
            );
            SvgImageCookies.attachTraceToBytes(
              bytes,
              SvgImageCredentialTrace.incomplete(
                originUrl: urlString,
                hasSetCookie: sawSetCookie,
                generation: requestGeneration,
                cookieRevision: requestCookieRevision,
                contentHash: await hash,
                responseSeq: responseSeq,
                urlRevocation: urlRevocation,
              ),
            );
          }
        }
      }
      // 落盘预算不足时保留下载槽进行背压；预算充足时回调只提交后台任务。
      await onBytesReady?.call(bytes);
      // 304 在 onBytesReady 等待前次后台写盘（pending.completed）期间若发生外部撤销、
      // 切号或切会话，绝不放任上游返回已撤销的旧缓存字节（如 getFile 导出），
      // 而是立刻在同一槽位剥离旧条件头无条件重取，并用新 200 的 onHead 覆盖 notModified 状态。
      final postCallbackHeadPrev =
          response.requestOptions.extra[SvgImageCookies
                  .headPrevRevocationExtraKey]
              as int?;
      if (response.statusCode == 304 &&
          AuthSession().generation != requestGeneration) {
        throw StateError('图片请求期间登录身份已变更');
      }
      if (response.statusCode == 304 &&
          !retriedUnconditionalAfter304 &&
          is304ExternallyInvalidated(
            headRevocation: headRevocation,
            headPrevRevocation: postCallbackHeadPrev,
          )) {
        cancelToken.throwIfCancellationRequested();
        retriedUnconditionalAfter304 = true;
        effectiveHeaders = stripConditionalHeaders(headers);
        effectiveAcceptNotModified = false;
        requestGeneration = AuthSession().generation;
        requestCookieRevision = SvgImageCookies.revision;
        requestUrlRevocation = SvgImageCookies.urlRevocationOf(urlString);
        requestSessionId = SvgImageCookies.processSessionId;
        continue;
      }
      return bytes;
      }
    } on dio.DioException catch (e) {
      diagnosticExtra.addAll(e.requestOptions.extra);
      throw http.ClientException('Dio error: ${e.message}', url);
    } finally {
      // 非 200、进度回调抛错等都可能早于响应 EOF；取消整个请求，
      // 不依赖 Dio 包装流的订阅取消能否继续传递到适配器。
      if (!completed) cancelToken.cancel('Image download abandoned');
      semaphore.release(group: group);
      elapsed.stop();
      final totalMs = elapsed.elapsedMilliseconds;
      // 快速成功不逐图落盘；慢请求/失败才记录阶段耗时，详细日志模式可看全量。
      // 只记域名和数值，不记录图片路径、查询参数、Cookie 或令牌。
      if (!completed || totalMs >= 1500 || AppLogger.verboseNotifier.value) {
        AppLogger.info(
          '图片下载阶段耗时',
          tag: 'ImageDownload',
          fields: {
            'type': 'network',
            'event': 'image_download_timing',
            'traceId': diagnosticExtra['traceId'],
            'attemptId': diagnosticExtra['attemptId'],
            'coreRequestId': diagnosticExtra['coreRequestId'],
            'host': url.host,
            'channel': channel.name,
            'foregroundAtStart': foregroundAtStart,
            'queueMs': queueMs,
            'headMs': headMs,
            'redirectHops': diagnosticExtra[RedirectInterceptor.hopsKey],
            'bodyMs':
                bodyMs ?? (headMs == null ? null : totalMs - queueMs - headMs),
            'consumerMs': bodyMs == null
                ? null
                : totalMs - queueMs - headMs! - bodyMs,
            'totalMs': totalMs,
            'bytes': receivedBytes,
            'status': status,
            'completed': completed,
            'httpVersion': protocol,
            'connection': connection,
          },
        );
      }
    }
  }
}

/// 图片下载并发通道(见 [DioHttpClient._smallSemaphore] 注释)。
enum DownloadChannel {
  /// emoji 小文件。
  small,

  /// 静态头像；与 emoji 共享小图池，单独限制组内并发。
  avatar,

  /// 可能的动图头像（含待嗅探的 WebP）；限制大文件同时下载数量。
  avatarAnimation,

  /// 正文/原图/外部图/贴纸缩略 —— 带宽敏感的混合内容。
  content,

  /// 贴纸原文件 —— 面板预取型、单文件大,独立通道防挤占内容。
  sticker,

  /// 贴纸缩略图源 —— 缩放代理与 Range 首帧,响应小、服务端耗时长。
  stickerThumb,
}
