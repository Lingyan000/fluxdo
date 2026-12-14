import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:math' show Random, min;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:crypto/crypto.dart' show sha1;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:mime/mime.dart';
import 'package:path_provider/path_provider.dart';

import 'media/media_range_proxy.dart';
import 'network/discourse_dio.dart';
import '../utils/webm_opus_to_caf.dart';

/// 无 Range 服务端媒体兼容回退结果。
///
/// [uri] 可能是已落盘的 `file://`，也可能是边下边播的本机回环 `http://127.0.0.1:...`。
/// 调用方在释放播放器或放弃使用时必须调用 [dispose]，以关闭代理端口与在途下载。
class MediaCompatFallback {
  const MediaCompatFallback({
    required this.uri,
    this.onDispose,
  });

  final Uri uri;
  final Future<void> Function()? onDispose;

  bool get isFile => uri.isScheme('file');

  Future<void> dispose() => onDispose?.call() ?? Future<void>.value();
}

/// 「改名上传」媒体兼容服务。
///
/// linux.do 等站点用扩展名白名单限制上传类型,用户常把 mp4/mp3 改后缀
/// (如 `.xz`)绕过 —— 文件内容是合法媒体,但 URL 扩展名与 CDN 返回的
/// Content-Type(application/x-xz + attachment)全是错的。
///
/// 播放器差异:浏览器 `<video>` 与 ExoPlayer(Android)按**内容**嗅探
/// 容器,直接能播;AVFoundation(iOS/macOS)按扩展名/Content-Type 认
/// 容器,直接拒(OSStatus -12847「media format is not supported」)。
///
/// 修法:对「扩展名不是已知 video/audio 类型」的源,Range 抓头部字节
/// → mime 包魔数嗅探 → 确认是媒体后整文件下载到本地、以**正确扩展名**
/// 命名,返回 file:// 给播放器(AVFoundation 对本地文件按扩展名解码,
/// 即恢复正常)。嗅探/下载任何一步失败都原样返回,让播放器自身的错误
/// 链路兜底。
///
/// 触发条件完全由数据派生(URL 扩展名映射不到媒体 mime 才探测),不做
/// 站点/后缀白名单;普通 .mp4/.mp3 源零开销直通。
class MediaCompatService {
  MediaCompatService._();

  static final MediaCompatService instance = MediaCompatService._();

  /// 测试用平台开关:覆盖「是否 AVFoundation 平台」判定。
  @visibleForTesting
  static bool? debugAvPlatformOverride;

  /// 测试用流式客户端覆盖（用于本地 mock HttpServer 集成测试）。
  @visibleForTesting
  static Dio? debugStreamDioOverride;

  /// 测试用缓存目录覆盖。
  @visibleForTesting
  static Future<Directory> Function()? debugCacheDirOverride;

  /// 测试用代理窗口/上限覆盖。
  @visibleForTesting
  static int? debugInitialBufferBytesOverride;
  @visibleForTesting
  static int? debugReadAheadBytesOverride;
  @visibleForTesting
  static int? debugMaxPersistBytesOverride;
  @visibleForTesting
  static int? debugMaxSessionBytesOverride;

  static const _dirName = 'media_compat';

  /// 嗅探读取的头部字节数(魔数表最长 12 字节,留足余量)。
  static const _sniffBytes = 512;

  /// 本地化大小上限:头响应报告超过此值直接放弃(防磁盘/流量失控)。
  static const _maxLocalizeBytes = 1 << 30; // 1 GiB

  /// 懒建 Dio:cookie 开着走 secure-uploads(CDN host 无 cookie 自然不带),
  /// 媒体文件下载不需要 CF 验证/重试/日志。测试只用纯函数,不会触发构建。
  late final Dio _dio = DiscourseDio.create(
    enableCookies: true,
    enableCfChallenge: false,
    enableRetry: false,
    enableNetworkLog: false,
    maxConcurrent: null,
  );

  /// 无 Range 流式代理专用 Dio：关闭逻辑总时限（callTimeout=null），
  /// 避免长视频边下边播被 30s 逻辑预算中断；仍保留单次建连与块间超时。
  late final Dio _streamDio = DiscourseDio.create(
    callTimeout: null,
    enableCookies: true,
    enableCfChallenge: false,
    enableRetry: false,
    enableNetworkLog: false,
    maxConcurrent: null,
  );

  Dio get _streamClient => debugStreamDioOverride ?? _streamDio;

  /// url → 播放地址(含负缓存:确认非媒体/无需处理时缓存原 URL,
  /// 避免滚动重建反复发嗅探请求)。仅缓存确定性结果,网络失败不缓存。
  final Map<String, String> _resolved = {};
  final Map<String, Future<String>> _inflight = {};

  /// 无 Range 失败回退已完整落盘的本地 `file://` 缓存（url → file URI）。
  final Map<String, Uri> _persistedFallback = {};

  /// 已确认无法通过无 Range 代理恢复的 URL 负缓存（例如服务端支持 206、
  /// 返回非媒体内容、容器本身不被 AVFoundation 支持或超过上限）。
  final Set<String> _noRangeUnsupported = {};

  Future<Directory>? _dirFuture;
  bool _swept = false;

  /// 当前是否运行在 AVFoundation 平台（iOS / macOS）。
  bool get isAvPlatform =>
      debugAvPlatformOverride ??
      (!kIsWeb && (Platform.isIOS || Platform.isMacOS));

  @visibleForTesting
  void resetForTesting() {
    _resolved.clear();
    _inflight.clear();
    _persistedFallback.clear();
    _noRangeUnsupported.clear();
    _dirFuture = null;
    _swept = false;
  }

  /// 是否需要探测:仅 AVFoundation 平台(iOS/macOS)+ http(s) URL +
  /// 扩展名映射不到 video/audio mime 时为 true。
  ///
  /// Android(ExoPlayer)/web(浏览器)按内容嗅探无需处理;
  /// Windows/Linux 走 libmpv 按内容探测。
  bool needsProbe(String url) {
    if (!isAvPlatform) return false;
    final uri = Uri.tryParse(url);
    if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
      return false;
    }
    return !_isMediaMime(lookupMimeType(uri.path));
  }

  /// 是否满足「初始化失败后尝试无 Range 代理回退」的前置条件。
  bool canFallbackNoRange(String url) {
    if (!isAvPlatform) return false;
    if (_noRangeUnsupported.contains(url)) return false;
    final uri = Uri.tryParse(url);
    if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
      return false;
    }
    final host = uri.host.toLowerCase();
    if (host == '127.0.0.1' || host == 'localhost' || host == '::1') {
      return false;
    }
    return true;
  }

  /// 同步命中本次会话已完整落盘的回退 `file://`（并确认磁盘文件仍在）。
  Uri? cachedFallbackFileUri(String url) {
    final uri = _persistedFallback[url];
    if (uri == null) return null;
    try {
      final file = File.fromUri(uri);
      if (file.existsSync() && file.lengthSync() > 0) return uri;
    } catch (_) {}
    _persistedFallback.remove(url);
    return null;
  }

  /// 已完成的解析结果(含负缓存),build 里同步短路用。
  String? cachedPlayableUrl(String url) => _resolved[url];

  /// 把可能改过扩展名的媒体 URL 解析成可播放地址。
  ///
  /// [needsProbe] 为 false 时原样返回;否则嗅探 + 本地化,返回 file://。
  /// 全链路不抛异常,失败一律回退原 URL。
  Future<String> resolvePlayableUrl(String url) {
    if (!needsProbe(url)) return Future.value(url);
    final cached = _resolved[url];
    if (cached != null) return Future.value(cached);
    return _inflight[url] ??= _resolve(url).whenComplete(() {
      _inflight.remove(url);
    });
  }

  Future<String> _resolve(String url) async {
    try {
      final head = await _fetchHead(url);
      if (head == null) return url; // 头都拿不到/过大:不缓存,下次再试
      final mime = sniffMime(url, head);
      if (!_isMediaMime(mime)) {
        // 确定性结论:内容确实不是媒体,负缓存防滚动重建反复嗅探
        return _resolved[url] = url;
      }
      // EBML(webm/mkv)容器:AVFoundation 不认,改扩展名也没用。纯 Opus
      // 音轨(Discourse 录音消息的标准形态)可无损重封装成 CAF ——
      // CoreAudio 认 CAF 内 Opus,afplay 已实证;webm 视频 / vorbis 无解,
      // 负缓存原 URL 走播放器错误链兜底。
      if (mime == 'audio/weba') {
        final caf = await _remuxWebmOpusToCaf(url);
        return _resolved[url] =
            caf != null ? Uri.file(caf.path).toString() : url;
      }
      final file = await _localize(url, extensionForMimeType(mime!));
      return _resolved[url] = Uri.file(file.path).toString();
    } catch (e) {
      debugPrint('[MediaCompat] 兼容处理失败,回退原 URL: $url, error=$e');
      return url;
    }
  }

  static bool _isMediaMime(String? mime) =>
      mime != null && (mime.startsWith('video/') || mime.startsWith('audio/'));

  /// 魔数嗅探真实 mime。
  ///
  /// mime 包 magic 表覆盖 mp4 主流 brand(isom/iso2/avc1/mp41/mp42)与
  /// mp3(ID3/0xFFFB)/aac/wav/flac/ogg/webm 等;ISO-BMFF 其余 brand
  /// (qt/M4A/3gp 系)不在表内,按 `....ftyp` 容器结构补判。
  static String? sniffMime(String url, Uint8List head) {
    final path = Uri.tryParse(url)?.path ?? url;
    final byMagic = lookupMimeType(path, headerBytes: head);
    if (_isMediaMime(byMagic)) return byMagic;
    // ISO-BMFF:bytes[4..8) == 'ftyp',major brand 在 [8..12)
    if (head.length >= 12 &&
        head[4] == 0x66 &&
        head[5] == 0x74 &&
        head[6] == 0x79 &&
        head[7] == 0x70) {
      final brand = String.fromCharCodes(head.sublist(8, 12));
      if (brand.startsWith('qt')) return 'video/quicktime';
      if (brand.startsWith('M4A')) return 'audio/mp4';
      if (brand.startsWith('3g')) return 'video/3gpp';
      return 'video/mp4'; // 其余 brand 一律按 mp4 容器
    }
    return byMagic;
  }

  /// mime → 播放器友好的扩展名。extensionFromMime 个别结果 AVFoundation
  /// 不认(audio/mpeg → mpga),覆盖为通行形态。
  static String extensionForMimeType(String mime) {
    switch (mime.toLowerCase()) {
      case 'audio/mpeg':
        return 'mp3';
      case 'audio/mp4':
      case 'audio/x-m4a':
        return 'm4a';
      case 'audio/aac':
        return 'aac';
      case 'audio/wav':
      case 'audio/x-wav':
        return 'wav';
      case 'audio/flac':
      case 'audio/x-flac':
        return 'flac';
      case 'video/quicktime':
        return 'mov';
      case 'video/mp4':
        return 'mp4';
    }
    return extensionFromMime(mime) ?? 'bin';
  }

  /// AVFoundation 初始化失败后的按需兼容回退。
  ///
  /// 仅当服务端对 `Range: bytes=0-1` 返回 `200 OK`（不支持 Range）且内容确认为
  /// AVFoundation 可播放媒体时介入：
  /// - 命中本地完整缓存：直接返回 `file://`；
  /// - 已知 `Content-Length`（≤ 512 MiB）：复用当前上游流启动本机回环 Range 代理，
  ///   边下边播并在 ≤ 50 MiB 下完后自动落盘复用；
  /// - 无 `Content-Length`（chunked）：顺序下载落盘（≤ 50 MiB）后返回 `file://`。
  ///
  /// 失败或判定不适用一律返回 `null`，不向外抛异常。
  Future<MediaCompatFallback?> resolveNoRangeFallback(
    String url, {
    Map<String, String> httpHeaders = const {},
    CancelToken? cancelToken,
  }) async {
    if (!canFallbackNoRange(url)) return null;
    if (cancelToken?.isCancelled ?? false) return null;

    final memCached = cachedFallbackFileUri(url);
    if (memCached != null) {
      return MediaCompatFallback(uri: memCached);
    }

    final dir = await _cacheDir();
    if (cancelToken?.isCancelled ?? false) return null;

    final hash = sha1.convert(utf8.encode(url)).toString();
    final diskCached = await _findPersistedFile(dir, hash);
    if (diskCached != null) {
      final uri = diskCached.absolute.uri;
      _persistedFallback[url] = uri;
      return MediaCompatFallback(uri: uri);
    }

    final requestCancel = CancelToken();
    var handedOffToProxy = false;
    if (cancelToken != null) {
      unawaited(
        cancelToken.whenCancel.then((_) {
          if (!handedOffToProxy && !requestCancel.isCancelled) {
            _safeCancel(requestCancel);
          }
        }),
      );
    }

    StreamIterator<Uint8List>? iterator;
    try {
      final resp = await _streamClient.get<ResponseBody>(
        url,
        cancelToken: requestCancel,
        options: Options(
          responseType: ResponseType.stream,
          headers: {
            ...httpHeaders,
            'Range': 'bytes=0-1',
            'Accept-Encoding': 'identity',
          },
        ),
      );
      final status = resp.statusCode;
      final rawStream = resp.data?.stream;
      if (status == HttpStatus.partialContent) {
        // 服务端支持 Range，原初始化失败与 Range 无关，负缓存避免重复探测。
        _abandonResponseStream(rawStream, requestCancel);
        _noRangeUnsupported.add(url);
        return null;
      }
      if (status != HttpStatus.ok || rawStream == null) {
        _abandonResponseStream(rawStream, requestCancel);
        return null;
      }

      final totalBytes = int.tryParse(resp.headers.value('content-length') ?? '');
      final maxSessionBytes = debugMaxSessionBytesOverride ??
          MediaRangeProxySession.defaultMaxSessionBytes;
      final maxPersistBytes = debugMaxPersistBytesOverride ??
          MediaRangeProxySession.defaultMaxPersistBytes;
      if (totalBytes != null && totalBytes > maxSessionBytes) {
        _abandonResponseStream(rawStream, requestCancel);
        _noRangeUnsupported.add(url);
        return null;
      }

      iterator = StreamIterator<Uint8List>(rawStream);
      final headBuf = BytesBuilder(copy: false);
      var reachedEof = false;
      while (headBuf.length < _sniffBytes) {
        if (cancelToken?.isCancelled ?? false) {
          await iterator.cancel();
          _safeCancel(requestCancel);
          return null;
        }
        if (await iterator.moveNext()) {
          headBuf.add(iterator.current);
        } else {
          reachedEof = true;
          break;
        }
      }
      final headBytes = headBuf.takeBytes();
      if (headBytes.isEmpty) {
        await iterator.cancel();
        _safeCancel(requestCancel);
        return null;
      }

      final mime = _detectNoRangeMediaMime(
        headBytes,
        resp.headers.value(HttpHeaders.contentTypeHeader),
      );
      if (mime == null) {
        await iterator.cancel();
        _safeCancel(requestCancel);
        _noRangeUnsupported.add(url);
        return null;
      }

      // 纯 WebM Opus 音频沿用无损转 CAF 兼容路径。
      if (mime == 'audio/weba') {
        await iterator.cancel();
        _safeCancel(requestCancel);
        final caf = await _remuxWebmOpusToCaf(url);
        if (caf == null) {
          _noRangeUnsupported.add(url);
          return null;
        }
        final uri = caf.absolute.uri;
        _persistedFallback[url] = uri;
        return MediaCompatFallback(uri: uri);
      }

      final ext = extensionForMimeType(mime);
      final persistFile = File('${dir.path}/$hash.$ext');
      final partSuffix = Random.secure().nextInt(1 << 30).toRadixString(36);
      final tempFile = File('${dir.path}/$hash.$partSuffix.part');

      // 无 Content-Length（chunked）或首包已读完整文件：直接落盘返 file://。
      final isUnknownLength = totalBytes == null || totalBytes <= 0;
      if (isUnknownLength || reachedEof || headBytes.length >= totalBytes) {
        final limit = isUnknownLength ? maxPersistBytes : maxSessionBytes;
        final persist = isUnknownLength || totalBytes <= maxPersistBytes;
        final file = await _consumeToFile(
          headBytes: headBytes,
          iterator: reachedEof ? null : iterator,
          tempFile: tempFile,
          persistTarget: persist ? persistFile : null,
          maxBytes: limit,
          expectedBytes: isUnknownLength ? null : totalBytes,
          cancelToken: cancelToken,
          onCancelUpstream: () => _safeCancel(requestCancel),
        );
        iterator = null;
        _safeCancel(requestCancel);
        if (file == null) return null;
        final uri = file.absolute.uri;
        if (persist) {
          _persistedFallback[url] = uri;
          return MediaCompatFallback(uri: uri);
        }
        return MediaCompatFallback(
          uri: uri,
          onDispose: () async {
            try {
              if (await file.exists()) await file.delete();
            } catch (_) {}
          },
        );
      }

      // 已知总长度且仍有剩余流：复用当前上游流启动本机回环流式 Range 代理。
      final etag = resp.headers.value(HttpHeaders.etagHeader);
      final strongEtag =
          (etag != null && !etag.startsWith('W/')) ? etag : null;
      final remainingIterator = iterator;
      iterator = null;

      Stream<Uint8List> tailStream() async* {
        try {
          while (await remainingIterator.moveNext()) {
            yield remainingIterator.current;
          }
        } catch (_) {
          if (requestCancel.isCancelled) return;
          rethrow;
        } finally {
          try {
            await remainingIterator.cancel();
          } catch (_) {}
        }
      }

      final upstream = MediaUpstreamStream(
        stream: tailStream(),
        cancel: () => _safeCancel(requestCancel),
      );
      handedOffToProxy = true;

      final proxy = await MediaRangeProxySession.start(
        initialUpstream: upstream,
        initialBytes: headBytes,
        totalBytes: totalBytes,
        mimeType: mime,
        extension: ext,
        tempFile: tempFile,
        persistTarget: totalBytes <= maxPersistBytes ? persistFile : null,
        onPersisted: (file) {
          _persistedFallback[url] = file.absolute.uri;
        },
        reconnect: () => _openReconnectStream(
          url,
          httpHeaders: httpHeaders,
          expectedLength: totalBytes,
          strongEtag: strongEtag,
        ),
        initialBufferBytes: debugInitialBufferBytesOverride ??
            MediaRangeProxySession.defaultInitialBufferBytes,
        readAheadBytes: debugReadAheadBytesOverride ??
            MediaRangeProxySession.defaultReadAheadBytes,
      );

      if (cancelToken?.isCancelled ?? false) {
        await proxy.close();
        return null;
      }
      return MediaCompatFallback(uri: proxy.uri, onDispose: proxy.close);
    } catch (e) {
      if (iterator != null) {
        try {
          await iterator.cancel();
        } catch (_) {}
      }
      if (!handedOffToProxy) {
        _safeCancel(requestCancel);
      }
      debugPrint('[MediaCompat] 无 Range 回退失败: $url, error=$e');
      return null;
    }
  }

  Future<MediaUpstreamStream> _openReconnectStream(
    String url, {
    required Map<String, String> httpHeaders,
    required int expectedLength,
    required String? strongEtag,
  }) async {
    final cancel = CancelToken();
    try {
      final resp = await _streamClient.get<ResponseBody>(
        url,
        cancelToken: cancel,
        options: Options(
          responseType: ResponseType.stream,
          headers: {...httpHeaders, 'Accept-Encoding': 'identity'},
        ),
      );
      if (resp.statusCode != HttpStatus.ok || resp.data?.stream == null) {
        _safeCancel(cancel);
        throw StateError('续接请求状态异常: ${resp.statusCode}');
      }
      final length = int.tryParse(resp.headers.value('content-length') ?? '');
      if (length != null && length != expectedLength) {
        _safeCancel(cancel);
        throw const FormatException('媒体内容长度在播放期间发生变化');
      }
      final etag = resp.headers.value(HttpHeaders.etagHeader);
      if (strongEtag != null &&
          etag != null &&
          !etag.startsWith('W/') &&
          etag != strongEtag) {
        _safeCancel(cancel);
        throw const FormatException('媒体 ETag 在播放期间发生变化');
      }
      return MediaUpstreamStream(
        stream: resp.data!.stream,
        cancel: () => _safeCancel(cancel),
      );
    } catch (_) {
      _safeCancel(cancel);
      rethrow;
    }
  }

  /// 仅基于头部魔数与响应 Content-Type 判定是否为 AVFoundation 可播媒体。
  ///
  /// 刻意不把 URL 扩展名传给 `lookupMimeType`，防止服务端对 `.mp4` 路径返回
  /// `200 OK` HTML 错误页时被扩展名误判成视频。
  @visibleForTesting
  static String? detectNoRangeMediaMime(
    Uint8List head,
    String? contentTypeHeader,
  ) =>
      _detectNoRangeMediaMime(head, contentTypeHeader);

  static String? _detectNoRangeMediaMime(
    Uint8List head,
    String? contentTypeHeader,
  ) {
    final sniffed = sniffMime('', head);
    final rawCt = contentTypeHeader?.split(';').first.trim().toLowerCase();
    // EBML(1A 45 DF A3) 同时对应 WebM 视频/MKV 与纯 Opus 语音；若响应头明确声明为
    // 视频容器，不能当作 audio/weba 语音去重封装。
    if (sniffed == 'audio/weba' &&
        (rawCt == 'video/webm' || rawCt == 'video/x-matroska')) {
      return null;
    }
    String? candidate = _isMediaMime(sniffed) ? sniffed : null;
    if (candidate == null && _isMediaMime(rawCt) && !_looksLikeMarkup(head)) {
      candidate = rawCt;
    }
    if (candidate == null) return null;
    // 排除 AVFoundation 原生无法解码的容器（audio/weba 另走 CAF 重封装）。
    if (candidate == 'video/webm' ||
        candidate == 'video/x-matroska' ||
        candidate == 'audio/ogg' ||
        candidate == 'video/ogg') {
      return null;
    }
    return candidate;
  }

  static bool _looksLikeMarkup(Uint8List head) {
    for (final byte in head) {
      if (byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D) {
        continue;
      }
      return byte == 0x3C || byte == 0x7B || byte == 0x5B; // '<' '{' '['
    }
    return false;
  }

  Future<File?> _findPersistedFile(Directory dir, String hash) async {
    try {
      final prefix = '$hash.';
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        if (!name.startsWith(prefix) || name.endsWith('.part')) continue;
        if (await entity.length() > 0) return entity;
      }
    } catch (_) {}
    return null;
  }

  Future<File?> _consumeToFile({
    required Uint8List headBytes,
    required StreamIterator<Uint8List>? iterator,
    required File tempFile,
    required File? persistTarget,
    required int maxBytes,
    required int? expectedBytes,
    required CancelToken? cancelToken,
    required void Function() onCancelUpstream,
  }) async {
    RandomAccessFile? raf;
    var written = 0;
    var keepTempFile = false;
    try {
      raf = await tempFile.open(mode: FileMode.writeOnly);
      final firstLen =
          expectedBytes != null ? min(headBytes.length, expectedBytes) : headBytes.length;
      if (firstLen > maxBytes) return null;
      await raf.writeFrom(
        firstLen == headBytes.length
            ? headBytes
            : Uint8List.sublistView(headBytes, 0, firstLen),
      );
      written += firstLen;

      if (iterator != null) {
        while (expectedBytes == null || written < expectedBytes) {
          if (cancelToken?.isCancelled ?? false) {
            onCancelUpstream();
            return null;
          }
          if (!await iterator.moveNext()) break;
          final chunk = iterator.current;
          if (chunk.isEmpty) continue;
          final remaining = expectedBytes != null
              ? expectedBytes - written
              : maxBytes - written;
          if (expectedBytes == null && chunk.length > remaining) {
            onCancelUpstream();
            return null;
          }
          final take = min(chunk.length, remaining);
          if (written + take > maxBytes) {
            onCancelUpstream();
            return null;
          }
          await raf.writeFrom(
            take == chunk.length ? chunk : Uint8List.sublistView(chunk, 0, take),
          );
          written += take;
        }
      }
      await raf.close();
      raf = null;

      if (written <= 0 || (expectedBytes != null && written < expectedBytes)) {
        return null;
      }
      if (persistTarget == null) {
        keepTempFile = true;
        return tempFile;
      }
      if (await persistTarget.exists() && await persistTarget.length() > 0) {
        try {
          await tempFile.delete();
        } catch (_) {}
        return persistTarget;
      }
      return await tempFile.rename(persistTarget.path);
    } catch (_) {
      return null;
    } finally {
      if (iterator != null) {
        try {
          await iterator.cancel();
        } catch (_) {}
      }
      if (raf != null) {
        try {
          await raf.close();
        } catch (_) {}
      }
      if (!keepTempFile && await tempFile.exists()) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }
    }
  }

  /// Range 抓头部字节(流式 + 提前断流,防服务端无视 Range 整文件回灌);
  /// 头响应报告总大小超过 [_maxLocalizeBytes] 时返回 null 放弃。
  Future<Uint8List?> _fetchHead(String url) async {
    final cancel = CancelToken();
    final resp = await _dio.get<ResponseBody>(
      url,
      cancelToken: cancel,
      options: Options(
        responseType: ResponseType.stream,
        headers: {'Range': 'bytes=0-${_sniffBytes - 1}'},
        followRedirects: true,
        maxRedirects: 3,
        validateStatus: (s) => s == 200 || s == 206,
      ),
    );
    final stream = resp.data?.stream;
    if (stream == null) return null;

    final total = _totalSizeOf(resp);
    if (total != null && total > _maxLocalizeBytes) {
      _safeCancel(cancel);
      return null;
    }

    final buf = BytesBuilder(copy: false);
    try {
      await for (final chunk in stream) {
        buf.add(chunk);
        if (buf.length >= _sniffBytes) break;
      }
    } finally {
      _safeCancel(cancel); // 已拿够字节,断开连接
    }
    return buf.isEmpty ? null : buf.takeBytes();
  }

  static void _safeCancel(CancelToken token) {
    try {
      if (!token.isCancelled) {
        token.cancel('sniff-done');
      }
    } catch (_) {}
  }

  /// 提前放弃尚未消费的响应流：先订阅并取消流以触发适配器关闭，再取消 token，
  /// 避免流式控制器向无人监听的 stream 投递未捕获的取消异常。
  static void _abandonResponseStream(
    Stream<Uint8List>? stream,
    CancelToken token,
  ) {
    if (stream != null) {
      unawaited(
        stream
            .listen((_) {}, onError: (_) {}, cancelOnError: true)
            .cancel()
            .catchError((_) {})
            .whenComplete(() => _safeCancel(token)),
      );
      return;
    }
    _safeCancel(token);
  }

  /// 从 Content-Range(206)或 Content-Length(200)取文件总大小。
  static int? _totalSizeOf(Response<ResponseBody> resp) {
    final range = resp.headers.value('content-range'); // bytes 0-511/893051
    final slash = range?.lastIndexOf('/') ?? -1;
    if (range != null && slash != -1) {
      return int.tryParse(range.substring(slash + 1));
    }
    if (resp.statusCode == 200) {
      return int.tryParse(resp.headers.value('content-length') ?? '');
    }
    return null;
  }

  /// 整文件下载到本地缓存,以正确扩展名命名(sha1(url) 确定性文件名,
  /// 重启后磁盘副本直接复用)。
  Future<File> _localize(String url, String ext) async {
    final dir = await _cacheDir();
    final name = sha1.convert(utf8.encode(url)).toString();
    final file = File('${dir.path}/$name.$ext');
    if (await file.exists() && await file.length() > 0) return file;
    final tmp = '${file.path}.part';
    await _dio.download(
      url,
      tmp,
      options: Options(followRedirects: true, maxRedirects: 3),
    );
    await File(tmp).rename(file.path);
    return file;
  }

  /// webm/opus 重封装大小上限:语音消息都是 KB 级,超限的多半是
  /// webm 视频(反正也接管不了),不值得整读进内存。
  static const _maxRemuxBytes = 64 << 20;

  /// 下载 webm 并把 Opus 音轨无损重封装为 CAF(webm_opus_to_caf.dart)。
  /// 解析/封装在 isolate 里跑,防大文件卡主线程;不可接管返回 null。
  Future<File?> _remuxWebmOpusToCaf(String url) async {
    final dir = await _cacheDir();
    final name = sha1.convert(utf8.encode(url)).toString();
    final target = File('${dir.path}/$name.caf');
    if (await target.exists() && await target.length() > 0) return target;
    final part = File('${target.path}.part');
    await _dio.download(
      url,
      part.path,
      options: Options(followRedirects: true, maxRedirects: 3),
    );
    try {
      if (await part.length() > _maxRemuxBytes) return null;
      final caf = await compute(webmOpusToCaf, await part.readAsBytes());
      if (caf == null) return null;
      await target.writeAsBytes(caf);
      return target;
    } finally {
      if (await part.exists()) await part.delete();
    }
  }

  Future<Directory> _cacheDir() => _dirFuture ??= () async {
        final override = debugCacheDirOverride;
        if (override != null) {
          final dir = await override();
          await dir.create(recursive: true);
          return dir;
        }
        final base = await getTemporaryDirectory();
        final dir = Directory('${base.path}/$_dirName');
        await dir.create(recursive: true);
        _sweepStale(dir);
        return dir;
      }();

  /// 惰性清理:30 天前的本地副本(含中断残留的 .part)删除,
  /// 防磁盘无界增长;目录本身在 Temporary 下,系统清缓存也能回收。
  void _sweepStale(Directory dir) {
    if (_swept) return;
    _swept = true;
    unawaited(Future(() async {
      try {
        final cutoff = DateTime.now().subtract(const Duration(days: 30));
        await for (final e in dir.list()) {
          if (e is! File) continue;
          if ((await e.stat()).modified.isBefore(cutoff)) {
            await e.delete();
          }
        }
      } catch (_) {
        // 清理失败无碍,下次会话再试
      }
    }));
  }
}
