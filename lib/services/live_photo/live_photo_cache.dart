import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../app_logger.dart';
import '../dio_http_client.dart';
import '../download_request_queue.dart';
import '../media_compat_service.dart';
import '../request_cancellation.dart';

/// 完整缓存直接用文件；未下载完时提供只在本机可访问的按需读取地址。
class LivePhotoResource {
  const LivePhotoResource(this.uri);
  final Uri uri;
  bool get isFile => uri.isScheme('file');
}

/// Live 专用的分段缓存。原生播放器的 Range 请求与落盘共用同一次下载，
/// 首次播放无需等待完整文件，且 .xz 等地址不会把错误 MIME 传给播放器。
/// 上游仍经过项目网络客户端，保留主域鉴权、CDN 分流和请求取消。
class LivePhotoCache {
  LivePhotoCache({
    Future<Directory> Function()? directory,
    this.client,
    this.maxBytes = 128 << 20,
    this.maxClipBytes = 32 << 20,
    this.retention = const Duration(days: 7),
  }) : _directory = directory ?? _defaultDirectory;

  static final _shared = LivePhotoCache();
  static LivePhotoCache get instance => debugInstance ?? _shared;
  @visibleForTesting
  static LivePhotoCache? debugInstance;

  static const dirName = 'livePhotoCache';
  final Future<Directory> Function() _directory;
  final DioHttpClient? client;
  final int maxBytes;
  final int maxClipBytes;
  final Duration retention;
  final _sessions = <String, _ClipSession>{};
  final _queue = DownloadRequestQueue(2, reservedHighSlots: 1);
  Future<void>? _sweeping;
  Future<void>? _clearing;

  static Future<Directory> _defaultDirectory() async =>
      Directory('${(await getTemporaryDirectory()).path}/$dirName');
  static String _key(String url) => sha1.convert(utf8.encode(url)).toString();

  void prioritize(String url) {
    _sessions[url]?.foreground = true;
    _queue.bump(url);
    DioHttpClient.bumpPending(DownloadChannel.content, url);
  }

  Future<LivePhotoResource> open(
    String url, {
    required CancelToken cancellation,
    bool prefetch = false,
  }) async {
    final session = await _acquire(url, cancellation, prefetch);
    try {
      final uri = await _cancelWith(session.playbackUri(), cancellation);
      return LivePhotoResource(uri);
    } catch (_) {
      _release(session, cancellation);
      rethrow;
    }
  }

  /// 兼容回退或显式需要完整文件时，补齐缺失分段，不重复下载已有数据。
  Future<File> load(
    String url, {
    required CancelToken cancellation,
    bool prefetch = false,
  }) async {
    final session = await _acquire(url, cancellation, prefetch);
    try {
      return await _cancelWith(session.complete(), cancellation);
    } catch (_) {
      _release(session, cancellation);
      rethrow;
    }
  }

  Future<_ClipSession> _acquire(
    String url,
    CancelToken cancellation,
    bool prefetch,
  ) async {
    cancellation.throwIfCancellationRequested();
    while (_clearing != null) {
      await _cancelWith(_clearing!, cancellation);
    }
    cancellation.throwIfCancellationRequested();
    final previous = _sessions[url];
    // 临时目录可能被系统回收，不能把内存中的路径当作文件仍存在。
    if (previous?._file != null) {
      final stat = await previous!._file!.stat();
      if (stat.type == FileSystemEntityType.notFound ||
          stat.modified.isBefore(DateTime.now().subtract(retention))) {
        await previous.close();
        return _acquire(url, cancellation, prefetch);
      }
      try {
        await previous._file!.setLastModified(DateTime.now());
      } on FileSystemException {
        await previous.close();
        return _acquire(url, cancellation, prefetch);
      }
    }
    if (previous != null && previous.cancel.isCancelled) {
      await previous.close();
      return _acquire(url, cancellation, prefetch);
    }
    if (_clearing != null) return _acquire(url, cancellation, prefetch);
    cancellation.throwIfCancellationRequested();
    final session = _sessions.putIfAbsent(url, () => _ClipSession(this, url));
    if (!prefetch) prioritize(url);
    if (session.users.add(cancellation)) {
      unawaited(
        cancellation.whenCancel.then((_) => _release(session, cancellation)),
      );
    }
    try {
      await _cancelWith(session.ready, cancellation);
      return session;
    } catch (_) {
      _release(session, cancellation);
      rethrow;
    }
  }

  void _release(_ClipSession session, CancelToken user) {
    session.users.remove(user);
    if (session.users.isNotEmpty) return;
    unawaited(
      session.close().then((_) {
        if (_clearing == null) unawaited(trim());
      }),
    );
  }

  static Future<T> _cancelWith<T>(Future<T> task, CancelToken token) =>
      Future.any([task, token.whenCancel.then<T>((error) => throw error)]);

  /// 按最近使用时间清理；正在被播放器或下载使用的条目不参与淘汰。
  Future<void> trim() =>
      _sweeping ??= _trim().whenComplete(() => _sweeping = null);

  Future<void> _trim() async {
    try {
      final root = await _directory();
      if (!await root.exists()) return;
      final entries = <({Directory dir, int bytes, DateTime modified})>[];
      await for (final entity in root.list(followLinks: false)) {
        if (entity is! Directory) continue;
        var bytes = 0;
        var modified = DateTime.fromMillisecondsSinceEpoch(0);
        await for (final file in entity.list(followLinks: false)) {
          if (file is! File) continue;
          final stat = await file.stat();
          bytes += stat.size;
          if (stat.modified.isAfter(modified)) modified = stat.modified;
        }
        entries.add((dir: entity, bytes: bytes, modified: modified));
      }
      entries.sort((a, b) => a.modified.compareTo(b.modified));
      var total = entries.fold(0, (sum, entry) => sum + entry.bytes);
      final cutoff = DateTime.now().subtract(retention);
      for (final entry in entries) {
        final key = entry.dir.uri.pathSegments.where((p) => p.isNotEmpty).last;
        if (_sessions.keys.any((url) => _key(url) == key)) continue;
        if (entry.modified.isBefore(cutoff) || total > maxBytes) {
          await entry.dir.delete(recursive: true);
          total -= entry.bytes;
        }
      }
    } catch (error) {
      debugPrint('[LivePhoto] 缓存清理未完成: $error');
    }
  }

  Future<void> clear() =>
      _clearing ??= _clear().whenComplete(() => _clearing = null);

  Future<void> _clear() async {
    final sessions = _sessions.values.toList();
    for (final session in sessions) {
      for (final user in session.users.toList()) {
        user.cancel('清除 Live 图片缓存');
      }
    }
    await Future.wait(sessions.map((session) => session.close()));
    await _sweeping;
    final root = await _directory();
    if (await root.exists()) await root.delete(recursive: true);
  }
}

class _ClipSession {
  _ClipSession(this.cache, this.url) {
    ready = _initialize();
  }

  // 首段只取容器头和开头媒体数据；后续用较大分段减少 HTTP 往返。
  static const _headBytes = 64 << 10;
  static const _chunkBytes = 256 << 10;
  final LivePhotoCache cache;
  final String url;
  final cancel = CancelToken();
  final users = <CancelToken>{};
  final _chunks = <int, Future<File>>{};
  final _responses = <Future<void>>{};
  final _finished = <int>{};
  final _elapsed = Stopwatch()..start();
  late final Future<void> ready;
  Directory? _entry;
  File? _file;
  String? _mime;
  String? _validator;
  int _length = 0;
  bool foreground = false;
  Future<File>? _assembling;
  Future<Uri>? _serving;
  Future<void>? _closing;
  HttpServer? _server;

  int _start(int index) =>
      index == 0 ? 0 : _headBytes + (index - 1) * _chunkBytes;
  int _index(int offset) =>
      offset < _headBytes ? 0 : 1 + (offset - _headBytes) ~/ _chunkBytes;
  int get _count => _index(_length - 1) + 1;
  File _part(int index) => File('${_entry!.path}/chunk-$index.part');

  Future<void> _initialize() async {
    await cache._sweeping;
    cancel.throwIfCancellationRequested();
    final root = await cache._directory();
    final entry = _entry = Directory(
      '${root.path}/${LivePhotoCache._key(url)}',
    );
    if (await entry.exists()) {
      final cutoff = DateTime.now().subtract(cache.retention);
      await for (final entity in entry.list(followLinks: false)) {
        if (entity is! File) continue;
        final stat = await entity.stat();
        if (entity.path.endsWith('.part') ||
            stat.size == 0 ||
            stat.modified.isBefore(cutoff)) {
          await entity.delete();
        } else {
          _file = entity;
          _length = stat.size;
          await entity.setLastModified(DateTime.now());
        }
      }
    }
    cancel.throwIfCancellationRequested();
    if (_file != null) {
      _log(true);
      return;
    }
    await _chunk(0);
    if (_file == null && _count == 1) await _assemble();
    _log(false);
  }

  void _log(bool hit) => AppLogger.info(
    'Live 短片资源就绪',
    tag: 'LivePhoto',
    fields: {
      'type': 'performance',
      'event': 'live_photo_cache',
      'cacheHit': hit,
      'prefetch': !foreground,
      'progressive': _file == null,
      'totalBytes': _length,
      'totalMs': _elapsed.elapsedMilliseconds,
    },
  );

  Future<File> _chunk(int index) {
    cancel.throwIfCancellationRequested();
    return _chunks.putIfAbsent(index, () {
      late final Future<File> task;
      task = _download(index).catchError((Object error, StackTrace stack) {
        // 网络失败不留负缓存，播放器重试或本地回退可补取该段。
        if (identical(_chunks[index], task)) _chunks.remove(index);
        Error.throwWithStackTrace(error, stack);
      });
      return task;
    });
  }

  Future<File> _download(int index) async {
    DownloadPriority priority() =>
        foreground ? DownloadPriority.high : DownloadPriority.normal;
    await cache._queue.acquire(
      url,
      priority(),
      cancelled: cancel.whenCancel.then((_) {}),
    );
    try {
      cancel.throwIfCancellationRequested();
      final start = _start(index);
      final requestedEnd = start + (index == 0 ? _headBytes : _chunkBytes) - 1;
      final end = _length > 0 ? min(requestedEnd, _length - 1) : requestedEnd;
      var fullResponse = false;
      int? expectedBytes;
      final bytes = await (cache.client ?? DioHttpClient()).fetchBytes(
        Uri.parse(url),
        priority: priority(),
        cancellation: cancel,
        callTimeout: const Duration(seconds: 30),
        headers: {
          'Range': 'bytes=$start-$end',
          'Accept-Encoding': 'identity',
          'If-Range': ?_validator,
        },
        onHead: (status, headers) {
          if (status == 200) {
            // 不支持 Range 的源只在首次请求回退整段；中途变化不能混拼。
            if (index != 0) throw const FormatException('Live 短片在读取期间发生变化');
            fullResponse = true;
            expectedBytes = int.tryParse(headers.value('content-length') ?? '');
            if ((expectedBytes ?? 0) > cache.maxClipBytes) {
              throw StateError('Live 短片超过缓存大小限制');
            }
          } else {
            final range = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
                .firstMatch(headers.value('content-range') ?? '');
            if (range == null) {
              throw const FormatException('Live 短片缺少有效的 Content-Range');
            }
            final from = int.parse(range[1]!);
            final to = int.parse(range[2]!);
            final total = int.parse(range[3]!);
            if (total <= 0 || total > cache.maxClipBytes) {
              throw StateError('Live 短片超过缓存大小限制');
            }
            if (from != start ||
                to != min(end, total - 1) ||
                to < from ||
                (_length > 0 && total != _length)) {
              throw const FormatException('Live 短片分段范围不匹配');
            }
            _length = total;
            expectedBytes = to - from + 1;
          }
          final etag = headers.value('etag');
          final validator = etag != null && !etag.startsWith('W/')
              ? etag
              : headers.value('last-modified');
          if (_validator != null &&
              validator != null &&
              _validator != validator) {
            throw const FormatException('Live 短片在读取期间发生变化');
          }
          _validator ??= validator;
        },
        onProgress: (received, _) {
          if (received > (expectedBytes ?? cache.maxClipBytes)) {
            throw StateError('Live 短片响应超过声明的大小');
          }
        },
      );
      cancel.throwIfCancellationRequested();
      if (bytes.isEmpty ||
          (expectedBytes != null && bytes.length != expectedBytes)) {
        throw const FormatException('Live 短片响应不完整');
      }
      if (index == 0) {
        _mime = MediaCompatService.sniffMime('clip', bytes);
        if (_mime == null || !_mime!.startsWith('video/')) {
          throw const FormatException('Live 短片响应不是视频');
        }
      }
      await _entry!.create(recursive: true);
      final part = _part(index);
      await part.writeAsBytes(bytes, flush: true);
      cancel.throwIfCancellationRequested();
      if (fullResponse) {
        _length = bytes.length;
        _file = await part.rename(_targetPath);
        return _file!;
      }
      _finished.add(index);
      if (_finished.length == _count) await _assemble();
      return part;
    } finally {
      cache._queue.release();
    }
  }

  String get _targetPath =>
      '${_entry!.path}/clip.${MediaCompatService.extensionForMimeType(_mime!)}';

  Future<File> complete() async {
    await ready;
    if (_file != null) return _file!;
    for (var index = 0; index < _count; index++) {
      await _chunk(index);
    }
    return _assemble();
  }

  Future<File> _assemble() => _assembling ??= () async {
    cancel.throwIfCancellationRequested();
    final part = File('${_entry!.path}/clip.part');
    final sink = part.openWrite();
    try {
      for (var index = 0; index < _count; index++) {
        cancel.throwIfCancellationRequested();
        await sink.addStream(_part(index).openRead());
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    cancel.throwIfCancellationRequested();
    return _file = await part.rename(_targetPath);
  }();

  Future<Uri> playbackUri() async {
    await ready;
    if (_file != null) return _file!.absolute.uri;
    return _serving ??= _serve();
  }

  Future<Uri> _serve() async {
    final server = _server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    cancel.throwIfCancellationRequested();
    final random = Random.secure();
    final secret = base64Url.encode(
      List.generate(24, (_) => random.nextInt(256)),
    );
    final path =
        '/$secret/clip.${MediaCompatService.extensionForMimeType(_mime!)}';
    // 地址仅映射这个会话，不能传入上游 URL 或访问其他本地文件。
    server.listen((request) {
      final task = _respond(request, path);
      _responses.add(task);
      unawaited(task.whenComplete(() => _responses.remove(task)));
    });
    return Uri.parse('http://127.0.0.1:${server.port}$path');
  }

  Future<void> _respond(HttpRequest request, String path) async {
    final response = request.response;
    try {
      if (request.uri.path != path || cancel.isCancelled) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        return;
      }
      response.headers
        ..set(HttpHeaders.contentTypeHeader, _mime!)
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..set(HttpHeaders.cacheControlHeader, 'no-store');
      final range = _ByteRange.parse(
        request.headers.value(HttpHeaders.rangeHeader),
        _length,
      );
      if (range == null) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */$_length',
        );
        return;
      }
      if (request.headers.value(HttpHeaders.rangeHeader) != null) {
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes ${range.start}-${range.end}/$_length',
        );
      }
      response.contentLength = range.end - range.start + 1;
      if (request.method == 'HEAD') return;
      var offset = range.start;
      while (offset <= range.end) {
        cancel.throwIfCancellationRequested();
        final index = _index(offset);
        final file = await _chunk(index);
        final end = min(range.end + 1, min(_start(index + 1), _length));
        await response.addStream(
          file.openRead(offset - _start(index), end - _start(index)),
        );
        // 每段到达即交给播放器，不让响应缓冲把渐进加载退化成整段等待。
        await response.flush();
        offset = end;
      }
      if (_finished.length == _count) await _assemble();
    } catch (error) {
      if (!cancel.isCancelled &&
          error is! SocketException &&
          error is! HttpException) {
        AppLogger.error(
          'Live 短片分段读取失败',
          tag: 'LivePhoto',
          error: error,
          fields: {'type': 'media', 'event': 'live_photo_range_failed'},
        );
      }
      // 读取失败必须断流，不能把截断的数据当成一个完整的成功响应。
      try {
        final socket = await response.detachSocket(writeHeaders: false);
        socket.destroy();
      } catch (_) {}
    } finally {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    cancel.cancel('Live 图片资源已释放');
    try {
      await ready;
    } catch (_) {}
    try {
      await _serving;
    } catch (_) {}
    await _server?.close(force: true);
    await Future.wait(_responses.toList());
    for (final chunk in _chunks.values.toList()) {
      try {
        await chunk;
      } catch (_) {}
    }
    try {
      await _assembling;
    } catch (_) {}
    try {
      final entry = _entry;
      if (entry != null && await entry.exists()) {
        await for (final entity in entry.list(followLinks: false)) {
          if (entity is File && entity.path.endsWith('.part')) {
            await entity.delete();
          }
        }
      }
    } on FileSystemException {
      // 系统回收或播放器刚结束读取时，下次清理继续处理。
    }
    if (identical(cache._sessions[url], this)) cache._sessions.remove(url);
  }
}

class _ByteRange {
  const _ByteRange(this.start, this.end);
  final int start;
  final int end;

  static _ByteRange? parse(String? value, int length) {
    if (value == null) return _ByteRange(0, length - 1);
    final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(value);
    if (match == null || (match[1]!.isEmpty && match[2]!.isEmpty)) return null;
    if (match[1]!.isEmpty) {
      final suffix = int.tryParse(match[2]!);
      if (suffix == null || suffix <= 0) return null;
      return _ByteRange(max(0, length - suffix), length - 1);
    }
    final start = int.tryParse(match[1]!);
    final end = match[2]!.isEmpty ? length - 1 : int.tryParse(match[2]!);
    if (start == null || end == null || start >= length || end < start) {
      return null;
    }
    return _ByteRange(start, min(end, length - 1));
  }
}
