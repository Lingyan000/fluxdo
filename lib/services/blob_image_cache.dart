import 'request_cancellation.dart';
import '../utils/image_format.dart';
import 'android_avif_decoder.dart';

import 'dart:async';
import 'dart:collection';
import 'dart:convert' show utf8, jsonDecode, jsonEncode;
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart' show md5;
import 'package:dio/dio.dart' show Headers;
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'image_stream_lifecycle.dart';
import 'dio_http_client.dart';
import 'image_cache_write_queue.dart';
import 'image_http_cache_policy.dart';
import 'svg_image_cookies.dart';
import 'auth_session.dart';
import 'app_logger.dart';
import '../utils/svg_utils.dart';

/// 图片的内容寻址文件缓存(Telegram ImageLoader 形态)。
///
/// ## 为什么不用 flutter_cache_manager
///
/// cache_manager 每张图的热路径 = sqlite SELECT(url→相对路径)→
/// File.exists → 读文件,还要 touch 回写维护 LRU。表情面板 200 张同屏
/// = 200 次串行查询,这层索引本身就是延迟来源(为此已被迫做过
/// ThrottledCacheObjectProvider 节流补丁);正文图侧 500 条 LRU 上限
/// 让两三个图密话题就互相挤兑重下。
///
/// Telegram 的收敛形态(源码实证)是**零数据库**:
/// - 寻址:HTTP 图 = `MD5(url).ext` 确定性文件名,给定 URL 纯函数算路径
///   (ImageLoader.getHttpFilePath);FilePathDatabase 只是"文件被移出
///   缓存目录"的例外覆盖表,图片显示热路径不查库;
/// - 淘汰:每 24h 节流扫描 listFiles + stat 时间戳,按保留期删旧
///   (AutoDeleteMediaTask);容量上限 = 按时间戳排序从旧裁剪
///   (cache_limit),无 per-file LRU 记录。
/// **文件系统本身就是索引,时间戳本身就是 LRU。**
///
/// ## 覆盖面(2026-07 起全量,flutter_cache_manager 退役)
///
/// 小图(emoji/头像/贴纸缩略)与大图(正文/原图/贴纸原文件/外部图)
/// 全部走这里,按 bucket 分池:保留期各异 + 大图 bucket 另设字节上限,
/// 查看器原图(多 MB)不再与正文图挤兑。下载进度经 [fetch] 的
/// onProgress 上报(替代 cache_manager 的 DownloadProgress 流)。
class BlobImageCache {
  BlobImageCache._();

  /// 根目录名(Temporary 下),也是数据管理页统计/清理的口径。
  static const String dirName = 'blobImageCache';

  /// bucket → 保留期。沿用被替换的各 cache manager 的 stalePeriod 语义。
  static const Map<String, Duration> buckets = {
    emojiBucket: Duration(days: 90),
    avatarBucket: Duration(days: 30),
    stickerThumbBucket: Duration(days: 90),
    contentBucket: Duration(days: 7),
    originalBucket: Duration(days: 7),
    stickerOriginalBucket: Duration(days: 90),
    externalBucket: Duration(days: 30),
  };

  /// 大图 bucket 的字节上限(TG cache_limit 式:sweep 时按 mtime 从旧
  /// 裁剪到上限内)。小图 bucket 域有界(emoji ~3k×5KB)不设上限。
  static const Map<String, int> bucketByteLimits = {
    contentBucket: 1 << 30, // 1 GB
    originalBucket: 512 << 20, // 512 MB
    stickerOriginalBucket: 1 << 30, // 1 GB
    externalBucket: 256 << 20, // 256 MB
  };

  static const String emojiBucket = 'emoji';
  static const String avatarBucket = 'avatar';
  static const String stickerThumbBucket = 'stickerThumb';

  /// 正文 optimized 图(cooked src / srcset 选档结果)。
  static const String contentBucket = 'content';

  /// 查看器原图(lightbox href)。与 content 分池:多 MB 原图的容量
  /// 压力不波及正文图。
  static const String originalBucket = 'original';

  /// 贴纸原文件(Rust 解码管线的 bytes 来源)。
  static const String stickerOriginalBucket = 'stickerOriginal';

  /// 第三方图(mermaid.ink / GitHub 等,无 Discourse 鉴权语义)。
  static const String externalBucket = 'external';

  static Directory? _root;
  static Future<Directory>? _rootFuture;

  /// 同 key 在途下载去重。
  static final Map<String, _ImageFlight> _inflight = {};
  static final _writes = ImageCacheWriteQueue();
  static int _generation = 0;
  static final _bucketGenerations = <String, int>{};
  static final _clearing = <String, int>{};
  static int _clearingAll = 0;
  static DioHttpClient? _testClient;
  static Future<void> Function()? _beforeWriteForTesting;
  static final _svgPolicies = <String, ImageHttpCachePolicy>{};

  /// 渲染产物只能在对应网络响应仍新鲜时按 URL 复用。
  static ImageHttpCachePolicy? svgPolicy(String bucket, String url) =>
      _svgPolicies[_requestKey(bucket, url)];

  static void _rememberSvgPolicy(String key, ImageHttpCachePolicy policy) {
    _svgPolicies.remove(key);
    _svgPolicies[key] = policy;
    while (_svgPolicies.length > 256) {
      _svgPolicies.remove(_svgPolicies.keys.first);
    }
  }

  static Future<ImageHttpCachePolicy?> _readSvgPolicy(
    String bucket,
    String url,
  ) async {
    final key = _requestKey(bucket, url);
    final known = _svgPolicies[key];
    if (known != null) return known;
    try {
      final file = await _fileFor(bucket, url);
      final json = jsonDecode(
        await File('${file.path}.http.json').readAsString(),
      );
      final policy = ImageHttpCachePolicy.fromJson(
        json as Map<String, dynamic>,
      );
      if (key == _requestKey(bucket, url)) _rememberSvgPolicy(key, policy);
      return policy;
    } catch (_) {
      // 旧版本只有图片文件；没有响应头就不能认定同 URL 的 SVG 仍有效。
      return null;
    }
  }

  static String _requestKey(String bucket, String url) =>
      '$bucket|$_generation|${_bucketGenerations[bucket] ?? 0}|$url';

  @visibleForTesting
  static Future<void> configureForTesting({
    Directory? root,
    DioHttpClient? client,
    Future<void> Function()? beforeWrite,
  }) async {
    await Future.wait(
      _inflight.values.map(
        (flight) => flight.future.catchError((_) => Uint8List(0)),
      ),
    );
    await _writes.finishWhere((_) => true);
    _root = root;
    _rootFuture = root == null ? null : Future.value(root);
    _testClient = client;
    _beforeWriteForTesting = beforeWrite;
    _touched.clear();
    _missingPrimaries.clear();
    _svgPolicies.clear();
    _generation++;
  }

  /// 本会话已 touch 过的文件,每 key 只 touch 一次(给淘汰扫描供
  /// 时间戳;mtime 精度要求是"天"级,会话内重复 touch 纯浪费 IO)。
  /// LRU 上限避免长会话无限堆积路径字符串。
  @visibleForTesting
  static const int maxTouchedEntries = 2048;
  static final LinkedHashSet<String> _touched = LinkedHashSet<String>();

  @visibleForTesting
  static int get debugTouchedCount => _touched.length;

  @visibleForTesting
  static bool debugContainsTouchedPath(String path) => _touched.contains(path);

  @visibleForTesting
  static void debugRecordTouchedPath(String path) {
    _rememberTouchedPath(path);
  }

  static bool _rememberTouchedPath(String path) {
    if (_touched.remove(path)) {
      _touched.add(path);
      return false;
    }
    _touched.add(path);
    while (_touched.length > maxTouchedEntries) {
      _touched.remove(_touched.first);
    }
    return true;
  }

  static Future<Directory> _ensureRoot() => _rootFuture ??= (() async {
    final tmp = await getTemporaryDirectory();
    final dir = Directory('${tmp.path}/$dirName');
    await dir.create(recursive: true);
    _root = dir;
    return dir;
  })();

  /// 确定性寻址:bucket 目录 + `md5(key).ext`(Telegram ImageLoader
  /// `getHttpFilePath` 同款,ext 见 [httpUrlExtension])。显示层不依赖
  /// 后缀 —— Flutter codec 按 magic bytes 嗅探格式,SVG 探测也读文件头;
  /// 后缀服务于系统分享/保存这类按扩展名定型的外部消费者:裸 md5 文
  /// 件名会被分享面板当成无后缀通用文件而非图片。
  static Future<File> _fileFor(String bucket, String key) async {
    final root = _root ?? await _ensureRoot();
    final name = '${md5.convert(utf8.encode(key))}.${httpUrlExtension(key)}';
    return File('${root.path}/$bucket/$name');
  }

  /// 从 URL 提取扩展名(Telegram `ImageLoader.getHttpUrlExtension` 同款):
  /// 取最后一段路径里最后一个 '.' 的后缀;为空、长度 >4 或含非字母数
  /// 字(误吞域名后缀等)时回退 [defaultExt]。显示层解码不读它,它只
  /// 决定缓存文件名(供系统分享/保存定型)。
  static String httpUrlExtension(String url, [String defaultExt = 'jpg']) {
    var haystack = url;
    final segments = Uri.tryParse(url)?.pathSegments;
    if (segments != null && segments.isNotEmpty && segments.last.length > 1) {
      haystack = segments.last;
    }
    final idx = haystack.lastIndexOf('.');
    final ext = idx == -1 ? '' : haystack.substring(idx + 1).toLowerCase();
    final valid =
        ext.isNotEmpty && ext.length <= 4 && _extPattern.hasMatch(ext);
    return valid ? ext : defaultExt;
  }

  static final RegExp _extPattern = RegExp(r'^[a-z0-9]+$');

  /// 只读缓存:命中返回字节,miss 返回 null。不做 exists 预检 ——
  /// 直接读,读失败即 miss(省一次 stat)。
  static Future<Uint8List?> read(String bucket, String key) async {
    if (_clearingAll > 0 || _clearing.containsKey(bucket)) return null;
    final pending = _writes[_requestKey(bucket, key)];
    if (pending != null) return pending.bytes;
    final file = await _fileFor(bucket, key);
    try {
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      _touch(file);
      return bytes;
    } on FileSystemException {
      return null;
    }
  }

  /// 写入缓存:临时文件 + 原子 rename(Telegram `_temp` 同款),
  /// 半截文件永远不会出现在正式路径上。
  static Future<void> write(String bucket, String key, Uint8List bytes) async {
    final elapsed = Stopwatch()..start();
    var completed = false;
    final file = await _fileFor(bucket, key);
    try {
      await _beforeWriteForTesting?.call();
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
      completed = true;
    } catch (e) {
      debugPrint('[BlobImageCache] write 失败 $bucket/$key: $e');
    } finally {
      elapsed.stop();
      if (elapsed.elapsedMilliseconds >= 250 ||
          AppLogger.verboseNotifier.value) {
        AppLogger.info(
          '图片缓存写入耗时',
          tag: 'ImageCache',
          fields: {
            'type': 'performance',
            'event': 'image_cache_write_timing',
            'bucket': bucket,
            'bytes': bytes.lengthInBytes,
            'writeMs': elapsed.elapsedMilliseconds,
            'completed': completed,
          },
        );
      }
    }
  }

  /// 读缓存，miss 则下载。预算充足时先返回字节供解码，再后台原子落盘。
  /// 同 key 的下载和待落盘字节共享；需要文件的调用方使用 [getFile]。
  ///
  /// 下载走 [DioHttpClient](主域带 cookie / CDN 不带的双 dio 语义 +
  /// 分通道并发限制)。写入预算不足时在下载槽内背压。
  ///
  /// [onProgress] 下载字节进度(received, total;total 可能为 null ——
  /// 无 content-length)。缓存命中不回调;同 key 并发时**只有首个调用
  /// 方的回调生效**(共享同一下载,进度语义按首发方)。
  ///
  /// [fallbackUrl]:[url] 返回 404 时改取的地址(emoji 展示表情集缺图回退
  /// 站点表情集)。**只认 404** —— 网络错误也回退会把临时故障固化成另一
  /// 套画风落盘。确认缺图的地址本次运行内记住,后续直接取回退地址。
  ///
  /// SVG 按响应的 HTTP 有效期缓存；[revalidate] 在主动刷新时跳过有效期，
  /// 仍可用 ETag / Last-Modified 校验。普通位图沿用现有文件缓存策略。
  static Future<Uint8List> fetch(
    String bucket,
    String url, {
    DownloadPriority priority = DownloadPriority.normal,
    void Function(int received, int? total)? onProgress,
    CancelToken? cancellation,
    String? fallbackUrl,
    bool revalidate = false,
  }) async {
    if (fallbackUrl == null || fallbackUrl == url) {
      return _fetchOne(
        bucket,
        url,
        priority,
        onProgress,
        cancellation,
        revalidate,
      );
    }
    final missingKey = _requestKey(bucket, url);
    if (!_hasMissingPrimary(missingKey)) {
      try {
        return await _fetchOne(
          bucket,
          url,
          priority,
          onProgress,
          cancellation,
          revalidate,
        );
      } on HttpStatusException catch (e) {
        if (e.statusCode != 404) rethrow;
        _rememberMissingPrimary(missingKey);
      }
    }
    return _fetchOne(
      bucket,
      fallbackUrl,
      priority,
      onProgress,
      cancellation,
      revalidate,
    );
  }

  /// [fetch] 回退语义下已确认 404 的主地址(bucket + url)，带 LRU 上限。
  @visibleForTesting
  static const int maxMissingPrimaries = 1024;
  static final LinkedHashSet<String> _missingPrimaries =
      LinkedHashSet<String>();

  @visibleForTesting
  static int get debugMissingPrimariesCount => _missingPrimaries.length;

  @visibleForTesting
  static bool debugHasMissingPrimary(String key) =>
      _missingPrimaries.contains(key);

  @visibleForTesting
  static void debugRememberMissingPrimary(String key) =>
      _rememberMissingPrimary(key);

  static bool _hasMissingPrimary(String key) {
    if (!_missingPrimaries.remove(key)) return false;
    _missingPrimaries.add(key);
    return true;
  }

  static void _rememberMissingPrimary(String key) {
    _missingPrimaries.remove(key);
    _missingPrimaries.add(key);
    while (_missingPrimaries.length > maxMissingPrimaries) {
      _missingPrimaries.remove(_missingPrimaries.first);
    }
  }

  static Future<Uint8List> _fetchOne(
    String bucket,
    String url,
    DownloadPriority priority,
    void Function(int received, int? total)? onProgress,
    CancelToken? cancellation,
    bool revalidate,
  ) async {
    cancellation?.throwIfCancellationRequested();
    final cached = await read(bucket, url);
    cancellation?.throwIfCancellationRequested();
    ImageHttpCachePolicy? policy;
    SvgImageCookieSnapshot? cookies;
    if (httpUrlExtension(url, '') == 'svg' ||
        svgPolicy(bucket, url) != null ||
        (cached != null && SvgUtils.isSvgBytes(cached))) {
      cookies = await SvgImageCookies.forRequest(
        Uri.parse(url),
        refresh: revalidate,
      );
      cancellation?.throwIfCancellationRequested();
    }
    if (cached != null) {
      if (!_isSvg(url, cached)) return cached;
      policy = await _readSvgPolicy(bucket, url);
      cancellation?.throwIfCancellationRequested();
      // 图片与响应头分别原子落盘，崩溃或并发更新时可能读到不同版本。
      // 元数据必须与字节匹配，才可复用有效期或发起条件请求。
      if (policy?.contentHash != md5.convert(cached).toString()) policy = null;
      // 登录、退出或会话轮换后不能沿用另一个身份的 ETag 和正文。
      if (policy?.cookieKey != cookies?.cacheKey) policy = null;
      if (!revalidate && policy?.isFresh(DateTime.now()) == true) return cached;
    }

    final requestKey = _requestKey(bucket, url);
    final inflightKey = '$requestKey|${cookies?.cacheKey ?? 'unknown'}';
    // read 的异步文件读取期间，另一请求可能刚完成下载并开始落盘。
    final pending = _writes[requestKey];
    if (cached == null && pending != null && !_isSvg(url, pending.bytes)) {
      return pending.bytes;
    }
    // 高优请求复用后台下载时仍需提升队列位置，而不是只复用 Future。
    if (priority == DownloadPriority.high) bump(bucket, url);
    var flight = _inflight[inflightKey];
    if (flight == null || flight.cancellation.isCancelled) {
      flight = _ImageFlight();
      final created = flight;
      _inflight[inflightKey] = created;
      created.future =
          _download(
            bucket,
            url,
            requestKey,
            priority,
            (received, total) {
              created.received = received;
              created.total = total;
              for (final callback in List.of(created.progress)) {
                callback(received, total);
              }
            },
            created.cancellation,
            cached: cached,
            previousPolicy: policy,
            cookies: cookies,
          ).whenComplete(() {
            created.completed = true;
            if (identical(_inflight[inflightKey], created)) {
              _inflight.remove(inflightKey);
            }
          });
    }
    return flight.join(cancellation, onProgress);
  }

  /// 按业务 bucket 分流，头像中走原生动图管线的类型另设组内上限。
  /// 所有头像仍用同一缓存 bucket；静态头像最多 6，可能的动图最多 2，
  /// 与 emoji 公平共享 12 槽。正文等 6 槽，贴纸原文件 3 槽。
  /// 优先级与取消使用同一映射，避免请求与视野信号分配到不同队列。
  static DownloadChannel _channelOf(String bucket, String url) =>
      switch (bucket) {
        emojiBucket => DownloadChannel.small,
        avatarBucket =>
          isNativeAnimatedUrl(url)
              ? DownloadChannel.avatarAnimation
              : DownloadChannel.avatar,
        stickerOriginalBucket => DownloadChannel.sticker,
        _ => DownloadChannel.content,
      };

  /// 视野优先级信号(Telegram bumpPriority 同款语义):
  /// [bump] = 图片首帧 paint(真进视口)→ 排队中的请求插到高优队列;
  /// [sink] = widget dispose(滚出视口)→ 沉回低优队尾给新视野让路。
  /// 这里只调整排队优先级，在途 HTTP 不动。两者幂等。
  static void bump(String bucket, String url) =>
      DioHttpClient.bumpPending(_channelOf(bucket, url), url);

  static void sink(String bucket, String url) =>
      DioHttpClient.sinkPending(_channelOf(bucket, url), url);

  static void Function() retainForeground(String bucket, String url) =>
      DioHttpClient.retainForeground(_channelOf(bucket, url), url);

  static bool _isSvg(String url, Uint8List bytes) =>
      httpUrlExtension(url, '') == 'svg' || SvgUtils.isSvgBytes(bytes);

  static Future<Uint8List> _download(
    String bucket,
    String url,
    String requestKey,
    DownloadPriority priority,
    void Function(int received, int? total)? onProgress,
    CancelToken cancellation, {
    Uint8List? cached,
    ImageHttpCachePolicy? previousPolicy,
    SvgImageCookieSnapshot? cookies,
  }) async {
    final authGeneration = AuthSession().generation;
    Headers? responseHeaders;
    DateTime? receivedAt;
    var notModified = false;
    SvgImageCookieSnapshot? retryCookies;
    final bytes = await (_testClient ?? DioHttpClient()).fetchBytes(
      Uri.parse(url),
      channel: _channelOf(bucket, url),
      priority: priority,
      onProgress: onProgress,
      cancellation: cancellation,
      headers: {
        ...?previousPolicy?.validationHeaders,
        if (cached != null) 'Cache-Control': 'no-cache',
      },
      acceptNotModified: cached != null && previousPolicy != null,
      svgCookies: cookies,
      onHead: (status, headers) {
        notModified = status == 304;
        responseHeaders = headers;
        receivedAt = DateTime.now();
      },
      onBytesReady: (bytes) async {
        if (!AuthSession().isValid(authGeneration)) {
          throw StateError('图片请求期间登录身份已变更');
        }
        if (notModified) bytes = cached!;
        if (bytes.isEmpty) {
          throw HttpException(
            'BlobImageCache: empty body',
            uri: Uri.parse(url),
          );
        }
        final isSvg = _isSvg(url, bytes);
        if (isSvg && cookies == null) {
          cookies = await SvgImageCookies.forRequest(Uri.parse(url));
          // 无后缀 SVG 仅在首次发现且确有可用会话时补一次身份请求。
          if (cookies!.header.isNotEmpty) {
            retryCookies = cookies;
            return;
          }
        }
        if (isSvg && cookies?.header.isNotEmpty == true) {
          responseHeaders!.set('cache-control', 'no-store');
        }
        final policy = isSvg
            ? ImageHttpCachePolicy.fromResponse(
                responseHeaders!,
                receivedAt: receivedAt!,
                previous: notModified ? previousPolicy : null,
                contentHash: md5.convert(bytes).toString(),
                cookieKey: cookies?.cacheKey,
              )
            : null;
        // 校验后的内容不能被上一轮仍在写入的旧内容覆盖。
        final pending = _writes[requestKey];
        if (pending != null) await pending.completed;
        bool isCurrent() =>
            _clearingAll == 0 &&
            AuthSession().isValid(authGeneration) &&
            !_clearing.containsKey(bucket) &&
            requestKey == _requestKey(bucket, url);
        if (!isCurrent()) return;
        if (policy != null) _rememberSvgPolicy(requestKey, policy);
        if (policy?.noStore == true) {
          final file = await _fileFor(bucket, url);
          // 删除旧版曾落盘的动态快照；当前响应只交给请求者显示。
          for (final stale in [file, File('${file.path}.http.json')]) {
            try {
              await stale.delete();
            } on FileSystemException {
              /* 缓存可不存在。 */
            }
          }
          return;
        }
        await _writes.schedule(requestKey, bytes, () async {
          await write(bucket, url, bytes);
          if (policy != null) {
            final file = await _fileFor(bucket, url);
            final metadata = File('${file.path}.http.json');
            final temporary = File('${metadata.path}.tmp');
            await temporary.writeAsString(
              jsonEncode(policy.toJson()),
              flush: true,
            );
            await temporary.rename(metadata.path);
          }
        }, isCurrent: isCurrent);
      },
    );
    if (retryCookies != null) {
      return _download(
        bucket,
        url,
        requestKey,
        priority,
        onProgress,
        cancellation,
        cookies: retryCookies,
      );
    }
    if (notModified) return cached!;
    if (bytes.isEmpty) {
      throw HttpException(
        'BlobImageCache: empty body for $url',
        uri: Uri.parse(url),
      );
    }
    return bytes;
  }

  /// 读缓存,miss 则下载,返回**缓存文件**(需要 File 语义的调用方:
  /// 贴纸 Rust 管线、保存/分享)。必须等原子落盘完成，不能返回不存在的文件。
  static Future<File> getFile(
    String bucket,
    String url, {
    void Function(int received, int? total)? onProgress,
  }) async {
    final bytes = await fetch(bucket, url, onProgress: onProgress);
    if (svgPolicy(bucket, url)?.noStore == true) {
      // 用户主动保存/分享需要文件。另存一次性副本，后续展示仍请求原 URL。
      final exportKey = '$url#export-${DateTime.now().microsecondsSinceEpoch}';
      await write(bucket, exportKey, bytes);
      final file = await _fileFor(bucket, exportKey);
      if (!await file.exists()) {
        throw FileSystemException('图片导出文件未写入', file.path);
      }
      return file;
    }
    final pending = _writes[_requestKey(bucket, url)];
    if (pending != null) await pending.completed;
    final file = await _fileFor(bucket, url);
    if (!await file.exists()) {
      throw FileSystemException('图片缓存文件未写入或已被清理', file.path);
    }
    return file;
  }

  /// 仅查缓存是否已存在(不下载)。预取跳过判断用。
  static Future<bool> contains(String bucket, String url) async {
    final file = await _fileFor(bucket, url);
    return file.exists();
  }

  /// 预取:已缓存/在途则跳过,否则下载落盘。错误静默(预取尽力而为)。
  static Future<void> precache(String bucket, String url) async {
    try {
      final key = _requestKey(bucket, url);
      if (_inflight.keys.any((flightKey) => flightKey.startsWith('$key|')) ||
          _writes[key] != null) {
        return;
      }
      if (await contains(bucket, url)) return;
      await fetch(bucket, url);
    } catch (e) {
      debugPrint('[BlobImageCache] precache 失败 $url: $e');
    }
  }

  /// 节流 touch:更新 mtime 供 [sweep] 判活。fire-and-forget,失败无害
  /// (最坏情况 = 常用文件被当旧文件删掉,下次重新下载)。
  static void _touch(File file) {
    if (!_rememberTouchedPath(file.path)) return;
    unawaited(file.setLastModified(DateTime.now()).catchError((Object _) {}));
  }

  /// 淘汰扫描:按 bucket 保留期删 mtime 过期文件 + 大图 bucket 超出
  /// 字节上限时按 mtime 从旧裁剪(Telegram AutoDeleteMediaTask +
  /// cache_limit 同款)。prefs 时间戳节流每 24h 一次;调用方应在首帧后
  /// 空闲时机触发。扫描/删除整体放 [Isolate.run],主 isolate 零负担。
  static Future<void> sweep(SharedPreferences prefs) async {
    const stampKey = 'blob_image_cache_last_sweep';
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = prefs.getInt(stampKey) ?? 0;
    if (now - last < const Duration(hours: 24).inMilliseconds) return;
    await prefs.setInt(stampKey, now);

    final root = await _ensureRoot();
    final rootPath = root.path;
    // const map 复制成局部量传进 isolate。
    final retention = Map<String, Duration>.of(buckets);
    final byteLimits = Map<String, int>.of(bucketByteLimits);
    try {
      final deleted = await Isolate.run(() async {
        var count = 0;
        final nowTime = DateTime.now();
        for (final entry in retention.entries) {
          final dir = Directory('$rootPath/${entry.key}');
          if (!dir.existsSync()) continue;

          // Pass 1: 按保留期删过期 + 清 .tmp 残骸;顺带收集存活文件。
          final alive = <({String path, DateTime mtime, int size})>[];
          for (final f in dir.listSync()) {
            if (f is! File) continue;
            try {
              final stat = f.statSync();
              final age = nowTime.difference(stat.modified);
              final isTmp = f.path.endsWith('.tmp');
              if (age > entry.value ||
                  (isTmp && age > const Duration(days: 1))) {
                f.deleteSync();
                count++;
              } else if (!isTmp) {
                alive.add((
                  path: f.path,
                  mtime: stat.modified,
                  size: stat.size,
                ));
              }
            } catch (_) {}
          }

          // Pass 2: 字节上限裁剪(从旧到新删,直到落回上限内)。
          final limit = byteLimits[entry.key];
          if (limit == null) continue;
          var total = alive.fold<int>(0, (a, f) => a + f.size);
          if (total <= limit) continue;
          alive.sort((a, b) => a.mtime.compareTo(b.mtime));
          for (final f in alive) {
            if (total <= limit) break;
            try {
              File(f.path).deleteSync();
              total -= f.size;
              count++;
            } catch (_) {}
          }
        }
        return count;
      });
      if (deleted > 0) {
        debugPrint('[BlobImageCache] sweep 删除 $deleted 个过期/超限文件');
      }
    } catch (e) {
      debugPrint('[BlobImageCache] sweep 失败: $e');
    }
  }

  /// 清空单个 bucket(数据管理页分类清理)。
  static Future<void> clearBucket(String bucket) async {
    _svgPolicies.removeWhere((key, _) => key.startsWith('$bucket|'));
    _missingPrimaries.removeWhere((key) => key.startsWith('$bucket|'));
    _bucketGenerations.update(bucket, (n) => n + 1, ifAbsent: () => 1);
    _clearing.update(bucket, (n) => n + 1, ifAbsent: () => 1);
    try {
      await _writes.finishWhere((key) => key.startsWith('$bucket|'));
      final root = await _ensureRoot();
      final dir = Directory('${root.path}/$bucket');
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (e) {
        debugPrint('[BlobImageCache] clearBucket $bucket 失败: $e');
      }
      _touched.removeWhere((p) => p.startsWith(dir.path));
    } finally {
      final remaining = _clearing[bucket]! - 1;
      if (remaining == 0) {
        _clearing.remove(bucket);
      } else {
        _clearing[bucket] = remaining;
      }
    }
  }

  /// 清空全部 blob 缓存(清缓存入口)。
  static Future<void> clearAll() async {
    _svgPolicies.clear();
    _missingPrimaries.clear();
    _generation++;
    _clearingAll++;
    try {
      await _writes.finishWhere((_) => true);
      final root = await _ensureRoot();
      try {
        if (await root.exists()) await root.delete(recursive: true);
        await root.create(recursive: true);
      } catch (e) {
        debugPrint('[BlobImageCache] clearAll 失败: $e');
      }
      _touched.clear();
    } finally {
      _clearingAll--;
    }
  }
}

/// [BlobImageCache] 的 ImageProvider 门面。
///
/// 解码走 [PaintingBinding.instantiateImageCodecWithSize] 标准回调 →
/// 自动纳入解码闸门的尺寸分档(小图旁路 / 大图过闸)。
@immutable
class BlobImageProvider extends ImageProvider<BlobImageProvider> {
  const BlobImageProvider(
    this.url, {
    required this.bucket,
    this.scale = 1.0,
    this.priority = DownloadPriority.normal,
    this.fallbackUrl,
  });

  final String url;
  final String bucket;
  final double scale;

  /// [url] 404 时改取的地址(见 [BlobImageCache.fetch])。决定取到哪份
  /// 字节,参与 == / hashCode。
  final String? fallbackUrl;

  /// 初始下载优先级(用户主动打开的查看器传 high;正文/面板图默认
  /// normal,靠首帧 paint 的 [BlobImageCache.bump] 动态提级)。
  /// **刻意不参与 == / hashCode**:优先级是调度提示,不是图片身份,
  /// 参与相等性会让同 URL 的 high/normal 各解码一份。
  final DownloadPriority priority;

  @override
  Future<BlobImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<BlobImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    BlobImageProvider key,
    ImageDecoderCallback decode,
  ) {
    // chunkEvents 驱动 Image.loadingBuilder / LazyImage 的确定值进度环
    // (与 CachedNetworkImageProvider 的 DownloadProgress 流同语义)。
    final chunkEvents = StreamController<ImageChunkEvent>();
    final cancellation = CancelToken();
    late final CancelableImageStreamCompleter completer;
    completer = CancelableImageStreamCompleter(
      cancellation: cancellation,
      codec: _loadAsync(
        key,
        decode,
        chunkEvents,
        cancellation,
        onErrorEvict: () {
          final evict = completer.evictPending;
          if (evict != null) {
            evict();
          } else {
            PaintingBinding.instance.imageCache.evict(key);
          }
        },
      ),
      chunkEvents: chunkEvents.stream,
      scale: key.scale,
      debugLabel: 'BlobImageProvider(${key.url})',
      informationCollector: () => [
        DiagnosticsProperty<String>('URL', key.url),
        DiagnosticsProperty<String>('Bucket', key.bucket),
      ],
    );
    return completer;
  }

  Future<ui.Codec> _loadAsync(
    BlobImageProvider key,
    ImageDecoderCallback decode,
    StreamController<ImageChunkEvent> chunkEvents,
    CancelToken cancellation, {
    required VoidCallback onErrorEvict,
  }) async {
    try {
      final bytes = await BlobImageCache.fetch(
        key.bucket,
        key.url,
        priority: key.priority,
        cancellation: cancellation,
        fallbackUrl: key.fallbackUrl,
        onProgress: (received, total) {
          if (chunkEvents.isClosed) return;
          chunkEvents.add(
            ImageChunkEvent(
              cumulativeBytesLoaded: received,
              expectedTotalBytes: total,
            ),
          );
        },
      );
      cancellation.throwIfCancellationRequested();
      // SVG 不交给位图解码器；把本次响应交给嗅探兜底，no-store 也只下载一次。
      if (SvgUtils.isSvgBytes(bytes)) throw SvgImageResponse(bytes);
      // 内容其实是 AVIF(后缀不是 .avif 的地址也可能返回 AVIF):Android
      // 上交给原生 libavif,不走会让 UI 线程等 IO 线程的系统解码器。
      if (bytesLookLikeAvif(bytes) && AndroidAvifDecoder.isAvailable) {
        final codec = await AndroidAvifDecoder.instantiateCodec(
          bytes,
          maxDim: AndroidAvifDecoder.maxDisplayDim,
        );
        if (codec != null) return codec;
      }
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      if (cancellation.isCancelled) {
        buffer.dispose();
        cancellation.throwIfCancellationRequested();
      }
      return await decode(buffer);
    } catch (e) {
      // 失败结果不能留在 ImageCache,否则同 key 后续 Image 永久裂图
      // (与 cached_image.dart 的 evict 兜底同语义)。
      // 自身主动取消时 CancelableImageStreamCompleter 已同步调用 evictPending，
      // 不再延迟 evict，避免误清同一 key 刚重建的新流。
      if (!(cancellation.isCancelled &&
          identical(e, cancellation.cancelError))) {
        scheduleMicrotask(onErrorEvict);
      }
      rethrow;
    } finally {
      unawaited(chunkEvents.close());
    }
  }

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) return false;
    return other is BlobImageProvider &&
        other.url == url &&
        other.bucket == bucket &&
        other.scale == scale &&
        other.fallbackUrl == fallbackUrl;
  }

  @override
  int get hashCode => Object.hash(url, bucket, scale, fallbackUrl);

  @override
  String toString() => 'BlobImageProvider("$url", bucket: $bucket)';
}

/// 位图入口收到 SVG 时携带原始响应，供统一 SVG 渲染入口接管。
class SvgImageResponse implements Exception {
  const SvgImageResponse(this.bytes);
  final Uint8List bytes;

  @override
  String toString() => '图片响应为 SVG，需要矢量渲染';
}

/// 每个调用者持有一个租约，取消一个调用者不影响其他视图/保存任务。
class _ImageFlight {
  final cancellation = CancelToken();
  late Future<Uint8List> future;
  final progress = <void Function(int, int?)>[];
  int users = 0;
  int received = 0;
  int? total;
  bool completed = false;

  Future<Uint8List> join(
    CancelToken? token,
    void Function(int, int?)? callback,
  ) async {
    users++;
    if (callback != null) progress.add(callback);
    try {
      if (token == null) return await future;
      token.throwIfCancellationRequested();
      return await Future.any([
        future,
        token.whenCancel.then<Uint8List>((error) => throw error),
      ]);
    } finally {
      users--;
      if (callback != null) progress.remove(callback);
      final remaining = total == null ? null : total! - received;
      // 接近 EOF 的小尾巴允许写入缓存，减少滚回重新下载；解码仍由消费者取消。
      final nearlyDone =
          remaining != null &&
          remaining >= 0 &&
          remaining <= 64 * 1024 &&
          received > 0;
      if (users == 0 && !completed && !nearlyDone) {
        cancellation.cancel('No download consumers');
      }
    }
  }
}
