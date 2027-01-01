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

  /// 第三方图片（如 GitHub，无 Discourse 鉴权语义）。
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
  static Future<void> Function(File file)? _beforeDeleteForTesting;
  static Future<void> Function(File file)? _beforeReadVerifyForTesting;
  static final _svgPolicies = <String, ImageHttpCachePolicy>{};
  // 独立于 256 项 _svgPolicies LRU：记录磁盘上确有残留的失信 `.http.json` 键（上限 512），
  // 超限淘汰时回退调用 SvgImageCookies.revokeSharedUrl 推进单调撤销下界，既不无界增长也永不复活旧策略。
  static const int _maxUnremovableDiskMetaKeys = 512;
  static final _unremovableDiskMetaKeys = <String>{};
  // 弱引用绑定到具体响应字节对象：标记本次响应（含 >8 MiB 超预算同步写盘及后台快速失败出队）
  // 是否发生磁盘提交失败，使 getFile() 绝不把残留同字节旧文件掩盖成写入成功。
  static final _writeFailedByBytes = Expando<bool>('blobImageWriteFailedByBytes');
  // 弱引用标记本次字节来自网络下载/304 续期而非直接命中已有磁盘文件，
  // 避免普通磁盘命中（如分享大尺寸原图）在 getFile() 重复整文件读盘与逐字节比对。
  static final _downloadedBytes = Expando<bool>('blobImageDownloadedBytes');
  // 弱引用标记本次字节受 no-store 约束（如带凭据或下载层判定不可持久化的 PNG/位图），
  // 供 BlobImageProvider 将其移出 Flutter 全局解码缓存 ImageCache，防止跨挂载复用旧身份图片。
  static final _noStoreBytes = Expando<bool>('blobImageNoStoreBytes');
  // 弱引用记录本次字节实际对应的来源 URL（用于 404 回退到 fallbackUrl 时按真实回退地址核验策略与撤销代次）。
  static final _sourceUrlByBytes = Expando<String>('blobImageSourceUrlByBytes');
  // 按规范 URL 记录最近一次实际收到的响应正文是否为 SVG（有界 512 项），
  // 将“渲染器格式判定”与“HTTP 缓存策略 / 下载层凭据保护”彻底解耦。
  static const int _maxKnownFormats = 512;
  static final _lastFormatIsSvg = <String, bool>{};

  static void _recordUrlFormat(String url, {required bool isSvg}) {
    final key = SvgImageCookies.canonicalUrlKey(url);
    // 普通位图（从未被识别为 SVG）不写入有界映射，避免图密帖子把无后缀 SVG 切换记录挤出 512 槽位。
    if (!isSvg &&
        !_lastFormatIsSvg.containsKey(key) &&
        !SvgImageCookies.isKnownSvgUrl(url)) {
      return;
    }
    _lastFormatIsSvg.remove(key);
    _lastFormatIsSvg[key] = isSvg;
    while (_lastFormatIsSvg.length > _maxKnownFormats) {
      _lastFormatIsSvg.remove(_lastFormatIsSvg.keys.first);
    }
  }

  /// 最近一次实际格式判定（用于正文与查看器选择 SVG 或位图渲染器）：
  /// - `.svg` 扩展名直接返回 true；
  /// - 若已观测到该规范 URL 的最近响应格式，严格以最近实际格式为准（从 SVG 切回 PNG 立即返回 false）；
  /// - 否则回退检查内容桶/原图桶是否存在有效 SVG 策略。
  static bool isKnownSvgUrl(String url) {
    if (ImageDataUri.hasScheme(url)) {
      return ImageDataUri.extension(url) == 'svg';
    }
    if (httpUrlExtension(url, '') == 'svg') return true;
    final recorded = _lastFormatIsSvg[SvgImageCookies.canonicalUrlKey(url)];
    if (recorded != null) return recorded;
    return svgPolicy(contentBucket, url) != null ||
        svgPolicy(originalBucket, url) != null;
  }

  static bool _isNoStoreBytes(Uint8List bytes) => _noStoreBytes[bytes] == true;

  static String? _sourceUrlForBytes(Uint8List bytes) =>
      _sourceUrlByBytes[bytes] ?? SvgImageCookies.traceForBytes(bytes)?.originUrl;

  static bool _hasNoStoreDirective(Headers? headers) {
    final values = headers?['cache-control'];
    if (values == null) return false;
    for (final line in values) {
      for (final part in line.toLowerCase().split(',')) {
        if (part.trim().split('=').first == 'no-store') return true;
      }
    }
    return false;
  }

  static void _markUnremovableDiskMeta(String bucket, String url) {
    final key = '$bucket|$url';
    _unremovableDiskMetaKeys.remove(key);
    _unremovableDiskMetaKeys.add(key);
    while (_unremovableDiskMetaKeys.length > _maxUnremovableDiskMetaKeys) {
      final oldest = _unremovableDiskMetaKeys.first;
      _unremovableDiskMetaKeys.remove(oldest);
      final sep = oldest.indexOf('|');
      if (sep != -1 && sep + 1 < oldest.length) {
        SvgImageCookies.revokeSharedUrl(oldest.substring(sep + 1));
      }
    }
  }

  /// 渲染产物只能在对应网络响应仍新鲜时按 URL 复用；仅返回正文确为 SVG 的策略，
  /// 避免同 URL 切换返回 PNG 等位图时的 no-store 策略被误判为 SVG 格式。
  static ImageHttpCachePolicy? svgPolicy(String bucket, String url) {
    final policy = _svgPolicies[_requestKey(bucket, url)];
    return (policy != null && policy.isSvgContent) ? policy : null;
  }

  // 只在校验过的响应字节上绑定策略。URL 本身不足以证明内容、账号或缓存期限。
  static final _svgPolicyByBytes = Expando<ImageHttpCachePolicy>();
  static final _svgCookiesByPolicy = Expando<SvgImageCookieSnapshot>();

  static void _bindSvgResponse(
    Uint8List bytes,
    ImageHttpCachePolicy? policy,
    SvgImageCookieSnapshot? cookies,
  ) {
    if (policy == null ||
        !policy.isSvgContent ||
        !policy.verifiedSingleHopAnonymous ||
        cookies == null ||
        cookies.header.isNotEmpty ||
        !SvgImageCookieSnapshot.isAnonymousKey(policy.cookieKey)) {
      return;
    }
    _svgPolicyByBytes[bytes] = policy;
    _svgCookiesByPolicy[policy] = cookies;
  }

  /// 仅允许仍在有效期内的公开响应复用静态渲染结果。传入字节时还须属于同一响应。
  static ImageHttpCachePolicy? reusableSvgPolicy(
    String bucket,
    String url, {
    Uint8List? bytes,
  }) {
    final policy = svgPolicy(bucket, url);
    if (policy == null ||
        (bytes != null && !identical(_svgPolicyByBytes[bytes], policy)) ||
        !policy.verifiedSingleHopAnonymous ||
        !policy.isFresh(DateTime.now()) ||
        _svgCookiesByPolicy[policy]?.isValidFor(Uri.parse(url)) != true) {
      return null;
    }
    return policy;
  }

  static ImageHttpCachePolicy? _httpPolicy(String bucket, String url) =>
      _svgPolicies[_requestKey(bucket, url)];

  static void _rememberSvgPolicy(String key, ImageHttpCachePolicy policy) {
    _svgPolicies.remove(key);
    _svgPolicies[key] = policy;
    while (_svgPolicies.length > 256) {
      _svgPolicies.remove(_svgPolicies.keys.first);
    }
  }

  static Future<ImageHttpCachePolicy?> _readSvgPolicyFromDisk(
    String bucket,
    String url,
  ) async {
    if (_unremovableDiskMetaKeys.contains('$bucket|$url')) {
      return null;
    }
    try {
      final file = await _fileFor(bucket, url);
      final json = jsonDecode(
        await File('${file.path}.http.json').readAsString(),
      );
      return ImageHttpCachePolicy.fromJson(json as Map<String, dynamic>);
    } catch (_) {
      // 旧版本只有图片文件；没有响应头就不能认定同 URL 的 SVG 仍有效。
      return null;
    }
  }

  static Future<ImageHttpCachePolicy?> _readSvgPolicy(
    String bucket,
    String url,
  ) async {
    final key = _requestKey(bucket, url);
    final known = _svgPolicies[key];
    if (known != null) return known;
    // 当前键只要已提交写盘申请（排队等槽位或正在落盘），磁盘上仍是旧版本的 `.http.json`，
    // 绝不能把它回读并写回内存，避免旧 HTTP 有效期复活。
    if (_writes.isPending(key)) return null;
    final policy = await _readSvgPolicyFromDisk(bucket, url);
    if (_writes.isPending(key)) return null;
    if (policy != null && key == _requestKey(bucket, url)) {
      _rememberSvgPolicy(key, policy);
    }
    return policy;
  }

  static String _requestKey(String bucket, String url) =>
      '$bucket|$_generation|${_bucketGenerations[bucket] ?? 0}|$url';

  @visibleForTesting
  static Future<void> configureForTesting({
    Directory? root,
    DioHttpClient? client,
    Future<void> Function()? beforeWrite,
    Future<void> Function(File file)? beforeDelete,
    Future<void> Function(File file)? beforeReadVerify,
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
    _beforeDeleteForTesting = beforeDelete;
    _beforeReadVerifyForTesting = beforeReadVerify;
    _touched.clear();
    _missingPrimaries.clear();
    _svgPolicies.clear();
    _unremovableDiskMetaKeys.clear();
    _lastFormatIsSvg.clear();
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
    if (ImageDataUri.hasScheme(url)) {
      return ImageDataUri.extension(url) ?? defaultExt;
    }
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
    // 查看器高清区域只读原图，内嵌图片本身即完整数据源。
    if (ImageDataUri.hasScheme(key)) {
      try {
        return await ImageDataUri.decode(key);
      } on FormatException {
        return null;
      }
    }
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
  /// 半截文件永远不会出现在正式路径上。返回本次正文是否成功提交落盘。
  /// [shouldCommit] 可选提交前/后守卫：若在磁盘写入或 rename 并发窗口期间被判定不可持久化
  /// （例如另一桶刚将该无后缀 URL 识别为 SVG 端点），绝不提交或残留共享磁盘文件。
  static Future<bool> write(
    String bucket,
    String key,
    Uint8List bytes, {
    bool Function()? shouldCommit,
  }) async {
    final elapsed = Stopwatch()..start();
    var completed = false;
    final file = await _fileFor(bucket, key);
    final tmp = File('${file.path}.tmp');
    try {
      await _beforeWriteForTesting?.call();
      if (shouldCommit != null && !shouldCommit()) return false;
      await file.parent.create(recursive: true);
      await tmp.writeAsBytes(bytes, flush: true);
      if (shouldCommit != null && !shouldCommit()) {
        try {
          if (await tmp.exists()) await tmp.delete();
        } on FileSystemException {
          /* 忽略临时文件清理失败 */
        }
        return false;
      }
      await tmp.rename(file.path);
      if (shouldCommit != null && !shouldCommit()) {
        // rename 异步窗口期间刚失去持久化资格：立刻清理刚提交的共享文件。
        try {
          if (await file.exists()) await file.delete();
        } on FileSystemException {
          /* 忽略回滚清理失败 */
        }
        return false;
      }
      completed = true;
    } catch (e) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } on FileSystemException {
        /* 忽略临时文件清理失败 */
      }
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
    return completed;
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
    final fallbackBytes = await _fetchOne(
      bucket,
      fallbackUrl,
      priority,
      onProgress,
      cancellation,
      revalidate,
    );
    _sourceUrlByBytes[fallbackBytes] = fallbackUrl;
    return fallbackBytes;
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
    bool revalidate, {
    bool ignorePreviousPolicy = false,
  }) async {
    cancellation?.throwIfCancellationRequested();
    // 在缓存查找和网络分流前截住所有 data URI，包括损坏或不支持的类型。
    if (ImageDataUri.hasScheme(url)) {
      final bytes = await ImageDataUri.decode(url);
      cancellation?.throwIfCancellationRequested();
      return bytes;
    }
    final cached = await read(bucket, url);
    cancellation?.throwIfCancellationRequested();
    ImageHttpCachePolicy? policy;
    SvgImageCookieSnapshot? cookies;
    if (httpUrlExtension(url, '') == 'svg' ||
        _httpPolicy(bucket, url) != null ||
        SvgImageCookies.isKnownSvgUrl(url) ||
        (cached != null && SvgUtils.isSvgBytes(cached))) {
      cookies = await SvgImageCookies.forRequest(
        Uri.parse(url),
        refresh: revalidate,
      );
      cancellation?.throwIfCancellationRequested();
    }
    if (cached != null) {
      if (!_isSvg(url, cached)) {
        // 若该地址已被识别为动态 SVG 端点，绝不复用识别前遗留的无策略磁盘位图文件。
        if (!SvgImageCookies.isKnownSvgUrl(url)) {
          return cached;
        }
      } else if (!ignorePreviousPolicy) {
        policy = await _readSvgPolicy(bucket, url);
        cancellation?.throwIfCancellationRequested();
        // 图片与响应头分别原子落盘，崩溃或并发更新时可能读到不同版本。
        // 元数据必须与字节匹配，才可复用有效期或发起条件请求。
        if (policy != null && policy.contentHash != null && !policy.noStore) {
          final hash = await ImageHttpCachePolicy.contentDigest(cached);
          cancellation?.throwIfCancellationRequested();
          if (policy.contentHash != hash ||
              !identical(policy, _httpPolicy(bucket, url))) {
            policy = null;
          }
        } else {
          policy = null;
        }
        // 登录、退出或会话轮换后不能沿用另一个身份的 ETag 和正文。
        if (policy?.cookieKey != cookies?.cacheKey) policy = null;
        // 已被并发撤销、跨进程失效或标记 no-store 的策略不得复用，也不得作为条件请求依据。
        if (policy?.noStore == true) policy = null;
        if (cookies?.isValidFor(Uri.parse(url)) != true) policy = null;
        if (!revalidate && policy?.isFresh(DateTime.now()) == true) {
          _bindSvgResponse(cached, policy, cookies);
          return cached;
        }
      }
    }

    final requestKey = _requestKey(bucket, url);
    // 按登录代次隔离在途下载，防止切号后才发起的调用加入旧账号尚未结束的 304 收到旧请求的 StateError。
    final authGeneration = AuthSession().generation;
    final inflightKey =
        '$requestKey|$authGeneration|${cookies?.cacheKey ?? 'unknown'}';
    // read 的异步文件读取期间，另一请求可能刚完成下载并开始落盘。
    final pending = _writes[requestKey];
    if (cached == null &&
        pending != null &&
        !_isSvg(url, pending.bytes) &&
        !SvgImageCookies.isKnownSvgUrl(url)) {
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
            authGeneration: authGeneration,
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
    int? authGeneration,
    Uint8List? cached,
    ImageHttpCachePolicy? previousPolicy,
    SvgImageCookieSnapshot? cookies,
  }) async {
    final boundAuthGeneration = authGeneration ?? AuthSession().generation;
    Headers? responseHeaders;
    DateTime? receivedAt;
    var notModified = false;
    Uint8List? notModifiedBytes;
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
        if (!AuthSession().isValid(boundAuthGeneration)) {
          throw StateError('图片请求期间登录身份已变更');
        }
        if (notModified) {
          // 为 304 分配独立字节副本，避免与 pending.bytes 共享对象并可原子绑定本次 304 的逐跳凭据链。
          bytes = Uint8List.fromList(cached!);
          notModifiedBytes = bytes;
        }
        if (bytes.isEmpty) {
          throw HttpException(
            'BlobImageCache: empty body',
            uri: Uri.parse(url),
          );
        }
        final isSvg = _isSvg(url, bytes);
        // 304 复用本次读盘已核对过的内容摘要。200 使用下载层绑定在本次字节上的摘要。
        final validatedHash = notModified ? previousPolicy?.contentHash : null;
        if (isSvg && notModified && responseHeaders != null) {
          final trace304 = ImageHttpCachePolicy.responseTraceForHeaders(
            responseHeaders!,
          );
          if (trace304 != null) {
            SvgImageCookies.attachTraceToBytes(
              bytes,
              trace304.withContentHash(validatedHash!),
            );
          }
        }
        final uri = Uri.parse(url);
        final isMainDomain = DioHttpClient.isMainDomainUri(uri);
        final responseIsNoStore = _hasNoStoreDirective(responseHeaders);
        final rawAttachedTrace = SvgImageCookies.traceForBytes(bytes);
        final attachedTrace =
            rawAttachedTrace != null &&
                SvgImageCookies.canonicalUrlKey(rawAttachedTrace.originUrl) ==
                    SvgImageCookies.canonicalUrlKey(url)
            ? rawAttachedTrace
            : null;
        // 在正文读完时实时核对已知 SVG 状态，覆盖“PNG 响应头先到、另一桶 SVG 后到、PNG 正文最后读完”的并发交错。
        final isKnownSvgNow = isSvg || SvgImageCookies.isKnownSvgUrl(url);
        if (cookies == null &&
            (isSvg ||
                (isMainDomain && responseIsNoStore) ||
                (isKnownSvgNow &&
                    (isMainDomain ||
                        responseIsNoStore ||
                        attachedTrace != null)))) {
          final snap = await SvgImageCookies.forRequest(
            uri,
            refresh: isMainDomain,
          );
          // 1) 任意域名首次发现无后缀 SVG 且确有可用会话 -> 补一次受控请求；
          // 2) 主域无后缀请求走了默认带 CookieJar 的 mainDio（无论返回 SVG 还是并发已知 SVG 返回 PNG）：
          //    发请求瞬间可能携带了在读完正文前刚好到期的主域 Cookie，事后补读快照无法证明生成该响应时的身份，
          //    一律不交付也不写盘，强制经受控 svgDio 重取并绑定真实逐跳凭据链。
          if (snap.header.isNotEmpty || isMainDomain) {
            retryCookies = snap;
            return;
          }
          cookies = snap;
        }
        _recordUrlFormat(url, isSvg: isSvg);
        // 是否受 HTTP 缓存策略与凭据链约束取决于本次响应的凭据/no-store 与实时已知 SVG 状态，而非仅看正文格式：
        // 例如无后缀 URL 跨桶、并发响应头先到后正文完成、或带 Cookie 重取返回个性化 PNG，
        // 均绝不可跳过 no-store 写入共享磁盘缓存。
        final useHttpPolicy =
            responseIsNoStore ||
            isSvg ||
            cookies != null ||
            attachedTrace != null ||
            isKnownSvgNow;
        if (useHttpPolicy &&
            (cookies?.header.isNotEmpty == true ||
                (!isSvg && isKnownSvgNow))) {
          responseHeaders!.set('cache-control', 'no-store');
        }
        final effectiveCookieKey =
            (attachedTrace != null &&
                !attachedTrace.isIncomplete &&
                attachedTrace.hops.isNotEmpty)
            ? attachedTrace.hops.first.cacheKey
            : cookies?.cacheKey;
        final policy = useHttpPolicy
            ? ImageHttpCachePolicy.fromResponse(
                responseHeaders!,
                receivedAt: receivedAt!,
                previous: notModified ? previousPolicy : null,
                contentHash:
                    validatedHash ??
                    attachedTrace?.contentHash ??
                    await ImageHttpCachePolicy.contentDigest(bytes),
                cookieKey: effectiveCookieKey,
                isSvgContent: isSvg,
              )
            : null;
        if (policy?.noStore == true) {
          _noStoreBytes[bytes] = true;
        }
        // 校验后的内容（及 no-store 清理）不能被上一轮仍在排队或写入的旧内容覆盖。
        await _writes.waitPendingKey(requestKey);
        bool isCurrent() =>
            _clearingAll == 0 &&
            AuthSession().isValid(boundAuthGeneration) &&
            !_clearing.containsKey(bucket) &&
            requestKey == _requestKey(bucket, url);
        if (!isCurrent()) return;
        // 等待前次写盘期间若另一桶刚将该无后缀 URL 识别为 SVG 端点：
        // 放弃普通位图写盘，主域响应强制经受控 svgDio 重取，外部响应标记为 no-store 仅本次交付。
        if (policy == null && SvgImageCookies.isKnownSvgUrl(url)) {
          if (isMainDomain) {
            retryCookies = await SvgImageCookies.forRequest(uri, refresh: true);
            return;
          }
          _noStoreBytes[bytes] = true;
          return;
        }
        if (policy != null) {
          _rememberSvgPolicy(requestKey, policy);
          _bindSvgResponse(bytes, policy, cookies);
        }
        if (policy?.noStore == true) {
          final file = await _fileFor(bucket, url);
          // 删除旧版曾落盘的动态快照；当前响应只交给请求者显示。
          var metadataRemains = false;
          for (final stale in [file, File('${file.path}.http.json')]) {
            try {
              await _beforeDeleteForTesting?.call(stale);
              await stale.delete();
            } on FileSystemException {
              if (stale.path.endsWith('.http.json') && await stale.exists()) {
                metadataRemains = true;
              }
            }
          }
          if (metadataRemains) {
            // 目录只读等导致旧 `.http.json` 删不掉：独立于 256 项内存 LRU
            // 永久屏蔽残留磁盘元数据，不污染本次合法 no-store 响应的撤销代次。
            _markUnremovableDiskMeta(bucket, url);
          } else {
            _unremovableDiskMetaKeys.remove('$bucket|$url');
          }
          return;
        }
        bool isWriteAllowed() =>
            isCurrent() && (policy != null || !SvgImageCookies.isKnownSvgUrl(url));
        final scheduledOk = await _writes.schedule(requestKey, bytes, () async {
          try {
            final bodyCommitted = await write(
              bucket,
              url,
              bytes,
              shouldCommit: isWriteAllowed,
            );
            if (!bodyCommitted) {
              // 正文提交失败或写盘期间因另一桶识别为 SVG 而中止提交：
              // 绝不发布对应新元数据，撤销指向未落盘新正文的内存策略。
              if (policy != null) {
                final file = await _fileFor(bucket, url);
                if (await File('${file.path}.http.json').exists()) {
                  _markUnremovableDiskMeta(bucket, url);
                }
                if (identical(_svgPolicies[requestKey], policy)) {
                  _svgPolicies.remove(requestKey);
                }
              }
              throw FileSystemException('图片缓存正文写入失败', url);
            }
            if (policy != null) {
              final file = await _fileFor(bucket, url);
              final metadata = File('${file.path}.http.json');
              final temporary = File('${metadata.path}.tmp');
              try {
                await temporary.writeAsString(
                  jsonEncode(policy.toJson()),
                  flush: true,
                );
                await temporary.rename(metadata.path);
                _unremovableDiskMetaKeys.remove('$bucket|$url');
                // 落盘成功后同步将最新已提交策略刷入内存（修复排队/写盘期间内存策略被 LRU 淘汰）。
                if (isCurrent()) {
                  _rememberSvgPolicy(requestKey, policy);
                }
              } catch (_) {
                try {
                  if (await temporary.exists()) await temporary.delete();
                } on FileSystemException {
                  /* 忽略临时元数据清理失败 */
                }
                var metadataRemains = false;
                try {
                  if (await metadata.exists()) await metadata.delete();
                } on FileSystemException {
                  metadataRemains = await metadata.exists();
                }
                if (metadataRemains) {
                  _markUnremovableDiskMeta(bucket, url);
                } else {
                  _unremovableDiskMetaKeys.remove('$bucket|$url');
                }
                // 独立于 256 项 _svgPolicies LRU：无条件推进该 URL 的进程内撤销代次
                // （自带单调淘汰下界），确保残留旧 `.http.json` 即使无法删除或原策略
                // 已被 LRU 淘汰，在本进程内也绝无法再次复活旧 HTTP 有效期。
                SvgImageCookies.revokeSharedUrl(url);
                if (identical(_svgPolicies[requestKey], policy)) {
                  _svgPolicies.remove(requestKey);
                }
                rethrow;
              }
            }
          } catch (_) {
            _writeFailedByBytes[bytes] = true;
            rethrow;
          }
        }, isCurrent: isWriteAllowed);
        if (!scheduledOk && isCurrent()) {
          if (policy == null && SvgImageCookies.isKnownSvgUrl(url)) {
            // 等待写盘队列名额期间，另一桶已将该地址识别为 SVG 端点：
            // 放弃普通位图写盘并阻止原未验凭据字节直接交付，主域强制走受控 svgDio 重取。
            if (isMainDomain) {
              retryCookies = await SvgImageCookies.forRequest(
                uri,
                refresh: true,
              );
              return;
            }
            _noStoreBytes[bytes] = true;
            return;
          }
          _writeFailedByBytes[bytes] = true;
        }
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
        authGeneration: boundAuthGeneration,
        cookies: retryCookies,
      );
    }
    if (notModified) {
      final resolved = notModifiedBytes ?? cached!;
      _downloadedBytes[resolved] = true;
      return resolved;
    }
    if (bytes.isEmpty) {
      throw HttpException(
        'BlobImageCache: empty body for $url',
        uri: Uri.parse(url),
      );
    }
    _downloadedBytes[bytes] = true;
    return bytes;
  }

  /// 核验单份响应字节绑定的凭据链或策略键是否仍有效，并在安全续期后返回刷新后的逐跳凭据。
  /// 供 [getFile] 导出复核与 [_ImageFrameGuard] 首帧/多帧派发前复核共用。
  static Future<
    ({
      bool valid,
      List<SvgImageCredentialHop>? refreshedHops,
      DateTime? refreshedPolicyValidUntil,
    })
  >
  _verifyAndRefreshCredentialsForResponse(
    String url, {
    required ImageHttpCachePolicy? policy,
    required List<SvgImageCredentialHop>? hops,
  }) async {
    if (hops != null && hops.isNotEmpty) {
      var currentHops = hops;
      final initialNow = DateTime.now();
      if (currentHops.every(
        (hop) => hop.validUntil != null && initialNow.isBefore(hop.validUntil!),
      )) {
        return (
          valid: true,
          refreshedHops: currentHops,
          refreshedPolicyValidUntil: null,
        );
      }
      for (var round = 0; round < 2; round++) {
        final roundNow = DateTime.now();
        final updatedHops = <SvgImageCredentialHop>[];
        for (final hop in currentHops) {
          if (hop.validUntil != null && roundNow.isBefore(hop.validUntil!)) {
            updatedHops.add(hop);
            continue;
          }
          final snapshot = await SvgImageCookies.forRequest(
            hop.uri,
            refresh: true,
          );
          if (!snapshot.isValidFor(hop.uri) ||
              hop.cacheKeyFrom(snapshot) != hop.cacheKey) {
            return (
              valid: false,
              refreshedHops: null,
              refreshedPolicyValidUntil: null,
            );
          }
          updatedHops.add(hop.withValidUntil(snapshot.validUntil));
        }
        final checkNow = DateTime.now();
        final stillExpired = updatedHops.any(
          (hop) =>
              hop.validUntil == null || !checkNow.isBefore(hop.validUntil!),
        );
        if (!stillExpired) {
          return (
            valid: true,
            refreshedHops: List<SvgImageCredentialHop>.unmodifiable(
              updatedHops,
            ),
            refreshedPolicyValidUntil: null,
          );
        }
        currentHops = updatedHops;
      }
      return (
        valid: false,
        refreshedHops: null,
        refreshedPolicyValidUntil: null,
      );
    }
    final entryKey = policy?.cookieKey;
    if (entryKey != null && !SvgImageCookieSnapshot.isAnonymousKey(entryKey)) {
      final uri = Uri.parse(url);
      final snapshot = await SvgImageCookies.forRequest(uri, refresh: true);
      if (!snapshot.isValidFor(uri) ||
          snapshot.cacheKey != entryKey ||
          !DateTime.now().isBefore(snapshot.validUntil)) {
        return (
          valid: false,
          refreshedHops: null,
          refreshedPolicyValidUntil: null,
        );
      }
      return (
        valid: true,
        refreshedHops: null,
        refreshedPolicyValidUntil: snapshot.validUntil,
      );
    }
    return (
      valid: true,
      refreshedHops: hops,
      refreshedPolicyValidUntil: null,
    );
  }

  /// 核验单份响应字节绑定的凭据链或策略键是否已自然到期且失去对应身份。
  static Future<bool> _hasExpiredCredentialsForResponse(
    String url, {
    required ImageHttpCachePolicy? policy,
    required SvgImageCredentialTrace? trace,
  }) async {
    final res = await _verifyAndRefreshCredentialsForResponse(
      url,
      policy: policy,
      hops: trace?.hops,
    );
    return !res.valid;
  }

  static bool _bytesEqual(Uint8List a, Uint8List b) {
    if (identical(a, b)) return true;
    if (a.lengthInBytes != b.lengthInBytes) return false;
    for (var i = 0; i < a.lengthInBytes; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// 用户重试解码失败的图片时，仅丢弃仍与失败内容相同的普通位图。
  /// 不影响同地址的缩略图、带响应策略的资源或已经被其他请求替换的文件。
  static Future<void> discardFailedBitmap(
    String bucket,
    String url,
    Uint8List bytes,
  ) async {
    if (ImageDataUri.hasScheme(url) || _isSvg(url, bytes)) return;
    final key = _requestKey(bucket, url);
    final file = await _fileFor(bucket, url);
    await _removeObsoleteBitmap(bucket, url, key, file, bytes);
  }

  static Future<void> _removeObsoleteBitmap(
    String bucket,
    String url,
    String key,
    File file,
    Uint8List bytes,
  ) => _writes.cleanWhenIdle(key, () async {
    bool stillUnmanaged() =>
        key == _requestKey(bucket, url) && _httpPolicy(bucket, url) == null;
    try {
      if (stillUnmanaged() &&
          !await File('${file.path}.http.json').exists() &&
          _bytesEqual(await file.readAsBytes(), bytes) &&
          stillUnmanaged()) {
        await file.delete();
      }
    } on FileSystemException {
      // 文件已被清理或无法读取时保留当前路径。
    }
  });

  /// 读缓存,miss 则下载,返回**缓存文件**(需要 File 语义的调用方:
  /// 贴纸 Rust 管线、保存/分享)。必须等原子落盘完成，不能返回不存在或写入失败后残留的旧文件；
  /// 若在等待后台写盘（或导出写盘）期间发生跨桶撤销/切号/Cookie 变更/切会话，绝不交付旧文件，
  /// 而是立即强制重新校验并获取最新内容。
  static Future<File> getFile(
    String bucket,
    String url, {
    void Function(int received, int? total)? onProgress,
  }) async {
    if (ImageDataUri.hasScheme(url)) {
      // 仅文件分享等明确要求 File 的调用才导出，文件名、日志均不含图片数据。
      final bytes = await ImageDataUri.decode(url);
      final digest = await ImageHttpCachePolicy.contentDigest(bytes);
      final key = 'inline-$digest.${httpUrlExtension(url)}';
      final file = await _fileFor(bucket, key);
      // 同内容（包括不同换行或转义）共享一份原图，并发分享串行检查和提交。
      await _writes.cleanWhenIdle(_requestKey(bucket, key), () async {
        if (await file.exists() && await file.length() == bytes.length) {
          _touch(file);
          return;
        }
        if (!await write(bucket, key, bytes)) {
          throw const FileSystemException('内嵌图片导出失败');
        }
      });
      return file;
    }
    var forceUnconditionalRetry = false;
    for (var attempt = 0; attempt < 2; attempt++) {
      final preSessionId = SvgImageCookies.processSessionId;
      final preGeneration = AuthSession().generation;
      final preCookieRevision = SvgImageCookies.revision;
      final Uint8List bytes;
      try {
        bytes = await _fetchOne(
          bucket,
          url,
          DownloadPriority.normal,
          onProgress,
          null,
          attempt > 0,
          ignorePreviousPolicy: forceUnconditionalRetry,
        );
      } on StateError {
        // 请求在途期间切换登录账号时，下载层会以 StateError 终止旧身份请求；
        // 首轮立即切换至新账号上下文无条件重取，绝不复用旧账号缓存策略。
        if (attempt == 0 && AuthSession().generation != preGeneration) {
          forceUnconditionalRetry = true;
          continue;
        }
        rethrow;
      }
      final isSvg = _isSvg(url, bytes);
      final trace = SvgImageCookies.traceForBytes(bytes);
      final policy = _httpPolicy(bucket, url);
      // 涵盖 SVG 及带凭据链路/no-store 返回非 SVG（如无后缀 URL 登录态返回个性化 PNG）的响应。
      final hasPolicyContext =
          isSvg || trace != null || policy != null || _isNoStoreBytes(bytes);
      final bytesHash = hasPolicyContext
          ? await ImageHttpCachePolicy.contentDigest(bytes)
          : null;
      final postFetchRevocation = SvgImageCookies.urlRevocationOf(url);
      // 若字节携带属于本次响应的凭据链（包括 304 在途触发 Cookie 变更后由下载层自动重取的
      // 全新 200），以本次实际响应的 cookieRevision 为准，避免外层重复重取；
      // 对无 trace 或旧 trace 残留的 304 复用路径，仍严格沿用本轮请求前的 preCookieRevision。
      final traceMatchesPolicy =
          trace != null &&
          (policy?.responseSeq == null ||
              trace.responseSeq == policy!.responseSeq);
      final effectiveCookieRevision = traceMatchesPolicy
          ? trace.cookieRevision
          : preCookieRevision;

      /// 判定从请求发起至今是否发生了外部身份/Cookie/撤销/会话或并发策略变更
      /// （该类失效需立即触发重取，与本地磁盘写盘失败严格区分）。
      bool hasExternalSvgInvalidation({required bool requireStoredPolicy}) {
        if (!hasPolicyContext) return false;
        final currentRevocation = SvgImageCookies.urlRevocationOf(url);
        if (SvgImageCookies.processSessionId != preSessionId ||
            AuthSession().generation != preGeneration ||
            SvgImageCookies.revision != effectiveCookieRevision ||
            currentRevocation != postFetchRevocation) {
          return true;
        }
        final latestPolicy = _httpPolicy(bucket, url);
        // 先拦截“原公开缓存已被外部撤销或跨进程失效”的旧字节，绝不能误进 no-store 导出分支。
        if ((policy != null && policy.isRevoked) ||
            (latestPolicy != null && latestPolicy.isRevoked)) {
          return true;
        }
        if (trace != null) {
          if ((policy?.responseSeq != null &&
                  trace.responseSeq != policy!.responseSeq) ||
              (latestPolicy?.responseSeq != null &&
                  trace.responseSeq != latestPolicy!.responseSeq)) {
            return true;
          }
          if (trace.generation != AuthSession().generation ||
              trace.cookieRevision != SvgImageCookies.revision ||
              (trace.urlRevocation != null &&
                  trace.urlRevocation != currentRevocation)) {
            return true;
          }
        }
        if (latestPolicy != null &&
            latestPolicy.contentHash != null &&
            latestPolicy.contentHash != bytesHash) {
          return true;
        }
        if (requireStoredPolicy && latestPolicy != null) {
          if (latestPolicy.noStore ||
              (trace == null && !latestPolicy.verifiedSingleHopAnonymous)) {
            return true;
          }
        }
        return false;
      }

      /// 核验响应凭据链中各跳的 Cookie 是否在写盘/导出等待期间自然到期并失去对应身份。
      /// 与展示层 `svg_view.dart` 和 `BlobImageProvider` 保持一致：未到期零异步开销；
      /// 一旦触发异步刷新，全部刷新结束后以同一个当前时间同步复核整条链。
      Future<bool> hasExpiredSvgCredentials() => hasPolicyContext
          ? _hasExpiredCredentialsForResponse(
              url,
              policy: policy,
              trace: trace,
            )
          : Future<bool>.value(false);

      if (hasPolicyContext && policy?.isRevoked == true) {
        if (attempt == 0) {
          forceUnconditionalRetry = AuthSession().generation != preGeneration;
          continue;
        }
        throw FileSystemException('图片缓存已在返回前撤销失效', url);
      }
      if (policy?.noStore == true || _isNoStoreBytes(bytes)) {
        if (hasExternalSvgInvalidation(requireStoredPolicy: false) ||
            await hasExpiredSvgCredentials() ||
            hasExternalSvgInvalidation(requireStoredPolicy: false)) {
          if (attempt == 0) {
            forceUnconditionalRetry = AuthSession().generation != preGeneration;
            continue;
          }
          throw FileSystemException('图片导出前缓存已撤销失效', url);
        }
        // 用户主动保存/分享需要文件。另存一次性副本，后续展示仍请求原 URL。
        final exportKey = '$url#export-${DateTime.now().microsecondsSinceEpoch}';
        final written = await write(bucket, exportKey, bytes);
        final file = await _fileFor(bucket, exportKey);
        final exists = await file.exists();
        if (hasExternalSvgInvalidation(requireStoredPolicy: false) ||
            await hasExpiredSvgCredentials() ||
            hasExternalSvgInvalidation(requireStoredPolicy: false)) {
          try {
            if (exists) await file.delete();
          } on FileSystemException {
            /* 忽略清理失败 */
          }
          if (attempt == 0) {
            forceUnconditionalRetry = AuthSession().generation != preGeneration;
            continue;
          }
          throw FileSystemException('图片导出期间缓存已撤销或凭据到期失效', file.path);
        }
        if (!written || !exists) {
          throw FileSystemException('图片导出文件未写入', file.path);
        }
        return file;
      }
      final key = _requestKey(bucket, url);
      final pending = _writes[key];
      bool writeSucceeded;
      if (pending != null) {
        writeSucceeded = await pending.completed;
      } else {
        if (_writes.isPending(key)) {
          await _writes.waitPendingKey(key);
        }
        writeSucceeded = _writeFailedByBytes[bytes] != true;
      }
      if (_writeFailedByBytes[bytes] == true) {
        writeSucceeded = false;
      }
      final file = await _fileFor(bucket, url);
      if (!writeSucceeded) {
        // 普通位图在写盘队列等待/提交期间恰被另一桶识别为 SVG 而主动中止写盘：
        // 首轮直接切换受控重取，而非向调用方抛出写入失败。
        if (attempt == 0 && !hasPolicyContext && SvgImageCookies.isKnownSvgUrl(url)) {
          continue;
        }
        throw FileSystemException('图片缓存文件写入失败', file.path);
      }
      final exists = await file.exists();
      if (!hasPolicyContext && SvgImageCookies.isKnownSvgUrl(url)) {
        // 等待写盘期间另一桶已将该地址识别为 SVG 端点：删除无策略普通位图并切换受控重取。
        await _removeObsoleteBitmap(bucket, url, key, file, bytes);
        if (attempt == 0) {
          continue;
        }
        throw FileSystemException('图片已在等待落盘期间转为受控动态资源', file.path);
      }
      if (hasExternalSvgInvalidation(requireStoredPolicy: true) ||
          await hasExpiredSvgCredentials() ||
          hasExternalSvgInvalidation(requireStoredPolicy: true)) {
        if (attempt == 0) {
          forceUnconditionalRetry = AuthSession().generation != preGeneration;
          continue;
        }
        throw FileSystemException('图片缓存已在等待落盘期间撤销失效', file.path);
      }
      if (!exists) {
        throw FileSystemException('图片缓存文件未写入或已被清理', file.path);
      }
      if (isSvg && svgPolicy(bucket, url) == null) {
        // 区分「内存策略 256 LRU 正常淘汰但磁盘元数据已成功提交」与「写盘瞬间失败出队」：
        // 仅当磁盘 `.http.json` 存在、未撤销、非 no-store 且 contentHash 精确匹配本次字节时才放行，
        // 不把不匹配的旧磁盘策略写回内存污染状态。
        final diskPolicy = await _readSvgPolicyFromDisk(bucket, url);
        if (hasExternalSvgInvalidation(requireStoredPolicy: true)) {
          if (attempt == 0) {
            forceUnconditionalRetry = AuthSession().generation != preGeneration;
            continue;
          }
          throw FileSystemException('图片缓存已在核验期间撤销失效', file.path);
        }
        final diskPolicyMatches =
            diskPolicy != null &&
            !diskPolicy.isRevoked &&
            !diskPolicy.noStore &&
            diskPolicy.verifiedSingleHopAnonymous &&
            diskPolicy.contentHash == bytesHash;
        if (!diskPolicyMatches) {
          throw FileSystemException('图片缓存元数据未成功提交', file.path);
        }
      }
      // 仅对实际经历了网络下载/替换写盘或受策略约束的路径执行磁盘字节核验；
      // 普通位图直接命中已有磁盘文件（分享大尺寸原图等场景）直接复用已存在文件，避免二次整文件读盘与双倍内存。
      final needsDiskByteVerify =
          hasPolicyContext ||
          _downloadedBytes[bytes] == true ||
          pending != null;
      if (needsDiskByteVerify) {
        Uint8List? diskBytes;
        try {
          await _beforeReadVerifyForTesting?.call(file);
          diskBytes = await file.readAsBytes();
        } on FileSystemException {
          diskBytes = null;
        }
        // 异步读盘期间若另一桶刚将该无后缀 URL 识别为 SVG 端点，
        // 绝不得复用先前的 hasPolicyContext == false 短路返回旧磁盘位图。
        if (!hasPolicyContext && SvgImageCookies.isKnownSvgUrl(url)) {
          await _removeObsoleteBitmap(bucket, url, key, file, bytes);
          if (attempt == 0) {
            continue;
          }
          throw FileSystemException('图片已在读盘核验期间转为受控动态资源', file.path);
        }
        // 异步读盘返回后先复核外部更新/撤销/Cookie 到期，避免把并发刷新替换为新版正文误报成损坏。
        if (hasExternalSvgInvalidation(requireStoredPolicy: true) ||
            await hasExpiredSvgCredentials() ||
            hasExternalSvgInvalidation(requireStoredPolicy: true)) {
          if (attempt == 0) {
            forceUnconditionalRetry = AuthSession().generation != preGeneration;
            continue;
          }
          throw FileSystemException('图片缓存已在核验期间撤销失效', file.path);
        }
        if (diskBytes == null || !_bytesEqual(diskBytes, bytes)) {
          if (!hasPolicyContext &&
              _writes[_requestKey(bucket, url)] != null &&
              attempt == 0) {
            continue;
          }
          throw FileSystemException('图片缓存文件内容与本次响应不一致', file.path);
        }
      }
      // 返回文件前的最终原子同步复核（此后至 return file 之间零 await）：
      // 兜底覆盖 needsDiskByteVerify == false 及最后一次异步操作期间被另一桶识别为 SVG 的窗口。
      if (!hasPolicyContext && SvgImageCookies.isKnownSvgUrl(url)) {
        await _removeObsoleteBitmap(bucket, url, key, file, bytes);
        if (attempt == 0) {
          continue;
        }
        throw FileSystemException('图片已在返回前转为受控动态资源', file.path);
      }
      return file;
    }
    throw StateError('BlobImageCache.getFile 重试耗尽: $url');
  }

  /// 仅查缓存是否已存在(不下载)。预取跳过判断用。
  static Future<bool> contains(String bucket, String url) async {
    final file = await _fileFor(bucket, url);
    return file.exists();
  }

  /// 预取:已缓存/在途则跳过,否则下载落盘。错误静默(预取尽力而为)。
  static Future<void> precache(
    String bucket,
    String url, {
    CancelToken? cancellation,
  }) async {
    if (ImageDataUri.hasScheme(url)) return;
    try {
      final key = _requestKey(bucket, url);
      if (_inflight.keys.any((flightKey) => flightKey.startsWith('$key|')) ||
          _writes[key] != null) {
        return;
      }
      if (await contains(bucket, url)) return;
      await fetch(bucket, url, cancellation: cancellation);
    } catch (e) {
      if (cancellation?.isCancelled == true) return;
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
        if (!await dir.exists()) {
          _unremovableDiskMetaKeys.removeWhere(
            (key) => key.startsWith('$bucket|'),
          );
        }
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
    _lastFormatIsSvg.clear();
    _missingPrimaries.clear();
    _generation++;
    _clearingAll++;
    try {
      await _writes.finishWhere((_) => true);
      final root = await _ensureRoot();
      try {
        if (await root.exists()) await root.delete(recursive: true);
        if (!await root.exists()) _unremovableDiskMetaKeys.clear();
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
    this.decodeAfter,
    this.fallbackUrl,
    this.avifMaxDimension,
  });

  final String url;
  final String bucket;
  final double scale;

  String get _debugUrl => ImageDataUri.debugLabel(url) ?? url;

  /// [url] 404 时改取的地址(见 [BlobImageCache.fetch])。决定取到哪份
  /// 字节,参与 == / hashCode。
  final String? fallbackUrl;

  /// 无 AVIF 后缀的静图也可能由 Android 原生通道解码。
  final int? avifMaxDimension;

  /// 初始下载优先级(用户主动打开的查看器传 high;正文/面板图默认
  /// normal,靠首帧 paint 的 [BlobImageCache.bump] 动态提级)。
  /// **刻意不参与 == / hashCode**:优先级是调度提示,不是图片身份,
  /// 参与相等性会让同 URL 的 high/normal 各解码一份。
  final DownloadPriority priority;

  /// 只影响新请求的解码时机，与下载优先级一样不参与缓存键。
  final Future<void>? decodeAfter;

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
    _ImageFrameGuard? activeGuard;
    var evictedOnce = false;
    void evictSelfOnce() {
      if (evictedOnce) return;
      evictedOnce = true;
      final evict = completer.evictFromCache ?? completer.evictPending;
      if (evict != null) {
        evict();
      } else {
        PaintingBinding.instance.imageCache.evict(key);
      }
    }

    Future<ui.Codec> load({required bool revalidate}) => _loadAsync(
      key,
      decode,
      chunkEvents,
      cancellation,
      revalidate: revalidate,
      evict: evictSelfOnce,
      onGuardReady: (guard) => activeGuard = guard,
      isCompleterDisposed: () => completer.isDisposed,
    );

    completer = CancelableImageStreamCompleter(
      cancellation: cancellation,
      codec: load(revalidate: false),
      reloadCodec: () => load(revalidate: true),
      verifyFrame: () => activeGuard!.verifyAsync(),
      beforeEmitFrame: () => activeGuard!.isValidSync(),
      onFrameBlocked: evictSelfOnce,
      chunkEvents: chunkEvents.stream,
      scale: key.scale,
      debugLabel: 'BlobImageProvider(${key._debugUrl})',
      informationCollector: () => [
        DiagnosticsProperty<String>('URL', key._debugUrl),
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
    required bool revalidate,
    required VoidCallback evict,
    required void Function(_ImageFrameGuard guard) onGuardReady,
    required bool Function() isCompleterDisposed,
  }) async {
    void checkActive() {
      if (isCompleterDisposed() && !cancellation.isCancelled) {
        cancellation.cancel('Image stream disposed');
      }
      cancellation.throwIfCancellationRequested();
    }

    try {
      for (var attempt = 0; attempt < 2; attempt++) {
        final preSessionId = SvgImageCookies.processSessionId;
        final preGeneration = AuthSession().generation;
        final preCookieRevision = SvgImageCookies.revision;
        final Uint8List bytes;
        try {
          bytes = await BlobImageCache.fetch(
            key.bucket,
            key.url,
            priority: key.priority,
            cancellation: cancellation,
            fallbackUrl: key.fallbackUrl,
            revalidate: revalidate || attempt > 0,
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
        } on StateError {
          // 请求在途期间切号被下载层中止：先移出旧 pending 缓存键，再以新登录态重试一次。
          if (attempt == 0 && AuthSession().generation != preGeneration) {
            evict();
            continue;
          }
          rethrow;
        }
        cancellation.throwIfCancellationRequested();
        // SVG 不交给位图解码器；把本次响应交给嗅探兜底，no-store 也只下载一次。
        if (SvgUtils.isSvgBytes(bytes)) {
          evict();
          throw SvgImageResponse(bytes);
        }
        // 404 回退到 fallbackUrl 时，必须按实际响应来源地址核验策略与撤销代次。
        final effectiveUrl =
            BlobImageCache._sourceUrlForBytes(bytes) ?? key.url;
        final isNoStore = BlobImageCache._isNoStoreBytes(bytes);
        final guard = _ImageFrameGuard(
          bucket: key.bucket,
          effectiveUrl: effectiveUrl,
          bytes: bytes,
          isNoStore: isNoStore,
          preSessionId: preSessionId,
          preGeneration: preGeneration,
          preCookieRevision: preCookieRevision,
        );
        if (isNoStore) {
          // 受凭据/no-store 约束的位图立即退出 Flutter 全局解码缓存，
          // 避免后续重新挂载命中 ImageCache；同时在交付前核验在途期间凭据是否已到期/变更，
          // 防止 pending 期间新加入的消费者收到旧登录态帧。
          evict();
        }
        // 等待期间继续沿用原请求的取消和凭据校验，放行后再验证字节是否仍可用。
        if (key.decodeAfter != null) {
          await key.decodeAfter;
          checkActive();
        }
        final validBeforeDecode = await guard.verifyAsync();
        cancellation.throwIfCancellationRequested();
        if (!validBeforeDecode) {
          evict();
          if (attempt == 0) continue;
          throw StateError('图片加载期间凭据已过期或转为受控资源');
        }
        // 内容其实是 AVIF(后缀不是 .avif 的地址也可能返回 AVIF):Android
        // 上交给原生 libavif,不走会让 UI 线程等 IO 线程的系统解码器。
        ui.Codec? codec;
        if (bytesLookLikeAvif(bytes) && AndroidAvifDecoder.isAvailable) {
          final requested = key.avifMaxDimension;
          codec = await AndroidAvifDecoder.instantiateCodec(
            bytes,
            maxDim: requested == null || avifLooksAnimated(bytes)
                ? AndroidAvifDecoder.maxDisplayDim
                : avifPreviewDimension(bytes, requested),
          );
        }
        if (codec == null) {
          final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
          if (cancellation.isCancelled) {
            buffer.dispose();
            cancellation.throwIfCancellationRequested();
          }
          codec = await decode(buffer);
        }
        try {
          checkActive();
          final validAfterDecode = await guard.verifyAsync();
          checkActive();
          if (validAfterDecode) {
            onGuardReady(guard);
            return codec;
          }
        } catch (_) {
          codec.dispose();
          rethrow;
        }
        codec.dispose();
        evict();
        if (attempt > 0) throw StateError('图片解码期间凭据已过期或转为受控资源');
      }
      throw StateError('BlobImageProvider 重试耗尽: ${key._debugUrl}');
    } catch (e) {
      // 失败结果不能留在 ImageCache,否则同 key 后续 Image 永久裂图
      // (与 cached_image.dart 的 evict 兜底同语义)。
      // 自身主动取消时 CancelableImageStreamCompleter 已同步调用 evictPending，
      // 不再延迟 evict，避免误清同一 key 刚重建的新流。
      if (!(cancellation.isCancelled &&
          identical(e, cancellation.cancelError))) {
        scheduleMicrotask(evict);
      }
      rethrow;
    } finally {
      if (!chunkEvents.isClosed) unawaited(chunkEvents.close());
    }
  }

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) return false;
    return other is BlobImageProvider &&
        other.url == url &&
        other.bucket == bucket &&
        other.scale == scale &&
        other.avifMaxDimension == avifMaxDimension &&
        other.fallbackUrl == fallbackUrl;
  }

  @override
  int get hashCode =>
      Object.hash(url, bucket, scale, fallbackUrl, avifMaxDimension);

  @override
  String toString() => 'BlobImageProvider("$_debugUrl", bucket: $bucket)';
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

/// 绑定到单份已下载位图响应的帧级有效性守卫：
/// - 普通可缓存位图（`isNoStore == false`）：仅做 O(1) 的 `isKnownSvgUrl` 核对，
///   在写盘已获槽但首帧尚未交付期间，若另一桶将同 URL 识别为 SVG，立即拦下旧帧并退出 `ImageCache`；
/// - `no-store` 受控位图（含多帧 GIF/WebP）：同步检查会话/账号/Cookie 代次/撤销代次/策略冲突与各跳 `validUntil`，
///   异步刷新到期跳凭据并就地更新 `_hops` 有效期，阻断解码闸门排队或 Flutter `_nextFrame` 帧间隔等待期间交付旧身份帧。
class _ImageFrameGuard {
  _ImageFrameGuard({
    required this.bucket,
    required this.effectiveUrl,
    required Uint8List bytes,
    required this.isNoStore,
    required this.preSessionId,
    required this.preGeneration,
    required this.preCookieRevision,
  }) : _trace = isNoStore ? SvgImageCookies.traceForBytes(bytes) : null,
       _policy = isNoStore
           ? BlobImageCache._httpPolicy(bucket, effectiveUrl)
           : null,
       _bytesHash =
           (isNoStore && SvgImageCookies.traceForBytes(bytes) == null)
           ? md5.convert(bytes).toString()
           : null {
    _hops = _trace?.hops;
  }

  final String bucket;
  final String effectiveUrl;
  final bool isNoStore;
  final String preSessionId;
  final int preGeneration;
  final int preCookieRevision;
  final SvgImageCredentialTrace? _trace;
  final ImageHttpCachePolicy? _policy;
  final String? _bytesHash;
  List<SvgImageCredentialHop>? _hops;
  DateTime? _policyCookieValidUntil;

  /// 检查除时间自然到期外的同步不变量（会话、登录代次、撤销代次、同桶策略取代与格式切换）。
  bool _hasSyncHardInvalidation() {
    if (!isNoStore) {
      return !ImageDataUri.hasScheme(effectiveUrl) &&
          SvgImageCookies.isKnownSvgUrl(effectiveUrl);
    }
    if (SvgImageCookies.processSessionId != preSessionId ||
        AuthSession().generation != preGeneration) {
      return true;
    }
    final currentRevocation = SvgImageCookies.urlRevocationOf(effectiveUrl);
    final latestPolicy = BlobImageCache._httpPolicy(bucket, effectiveUrl);
    if ((_policy != null && _policy.isRevoked) ||
        (latestPolicy != null && latestPolicy.isRevoked)) {
      return true;
    }
    final trace = _trace;
    if (trace != null) {
      // 同桶已有更新的响应覆盖策略（responseSeq 不一致）：本份旧响应已被取代，必须丢弃重取。
      if ((_policy?.responseSeq != null &&
              trace.responseSeq != _policy!.responseSeq) ||
          (latestPolicy?.responseSeq != null &&
              trace.responseSeq != latestPolicy!.responseSeq)) {
        return true;
      }
      // 无论内存策略是否已被 LRU 淘汰，均始终直接核验绑定在本字节实例上的原始 trace。
      if (trace.generation != AuthSession().generation ||
          trace.cookieRevision != SvgImageCookies.revision ||
          (trace.urlRevocation != null &&
              trace.urlRevocation != currentRevocation)) {
        return true;
      }
    } else {
      if (SvgImageCookies.revision != preCookieRevision) {
        return true;
      }
      if ((_policy?.contentHash != null &&
              _policy!.contentHash != _bytesHash) ||
          (latestPolicy?.contentHash != null &&
              latestPolicy!.contentHash != _bytesHash)) {
        return true;
      }
    }
    return false;
  }

  /// 向监听者真正派发帧前的纯同步门禁（零 await）。
  bool isValidSync() {
    if (_hasSyncHardInvalidation()) return false;
    if (!isNoStore) return true;
    final hops = _hops;
    if (hops != null && hops.isNotEmpty) {
      final now = DateTime.now();
      return hops.every(
        (hop) => hop.validUntil != null && now.isBefore(hop.validUntil!),
      );
    }
    final entryKey = _policy?.cookieKey;
    if (entryKey != null && !SvgImageCookieSnapshot.isAnonymousKey(entryKey)) {
      final until = _policyCookieValidUntil;
      return until != null && DateTime.now().isBefore(until);
    }
    return true;
  }

  /// 完整异步核验：若某跳 Cookie 仅因快照超时而身份未变，就地刷新 `_hops` 的有效期并放行。
  Future<bool> verifyAsync() async {
    if (_hasSyncHardInvalidation()) return false;
    if (!isNoStore) return true;
    final res = await BlobImageCache._verifyAndRefreshCredentialsForResponse(
      effectiveUrl,
      policy: _policy,
      hops: _hops,
    );
    if (!res.valid) return false;
    if (res.refreshedHops != null) {
      _hops = res.refreshedHops;
    }
    if (res.refreshedPolicyValidUntil != null) {
      _policyCookieValidUntil = res.refreshedPolicyValidUntil;
    }
    return isValidSync();
  }
}
