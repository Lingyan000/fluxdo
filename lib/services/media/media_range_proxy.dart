import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

/// 已建立的上游媒体顺序响应流（服务端忽略 Range 返回 200 OK）。
class MediaUpstreamStream {
  const MediaUpstreamStream({
    required this.stream,
    required this.cancel,
  });

  final Stream<Uint8List> stream;
  final void Function() cancel;
}

/// 上游在背压暂停过久或网络抖动断流时，重新建立顺序流用于续接。
typedef MediaUpstreamReconnect = Future<MediaUpstreamStream> Function();

/// HTTP 单区间 `Range` 请求头解析结果（闭区间 `[start, end]`）。
@visibleForTesting
class MediaByteRange {
  const MediaByteRange(this.start, this.end);

  final int start;
  final int end;

  int get length => end - start + 1;

  static MediaByteRange? parse(String? header, int totalBytes) {
    if (totalBytes <= 0) return null;
    if (header == null) return MediaByteRange(0, totalBytes - 1);
    final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header.trim());
    if (match == null || (match[1]!.isEmpty && match[2]!.isEmpty)) {
      return null;
    }
    if (match[1]!.isEmpty) {
      final suffix = int.tryParse(match[2]!);
      if (suffix == null || suffix <= 0) return null;
      return MediaByteRange(max(0, totalBytes - suffix), totalBytes - 1);
    }
    final start = int.tryParse(match[1]!);
    final end =
        match[2]!.isEmpty ? totalBytes - 1 : int.tryParse(match[2]!);
    if (start == null || end == null || start >= totalBytes || end < start) {
      return null;
    }
    return MediaByteRange(start, min(end, totalBytes - 1));
  }
}

/// 面向 AVFoundation 的本机回环流式 Range 代理会话。
///
/// 适用场景：上游服务端忽略 `Range` 头、直接返回 `200 OK` 与 `Content-Length`，
/// 导致 iOS / macOS 的 AVFoundation（`AVPlayer`）在 `Range: bytes=0-1` 探测阶段
/// 直接拒绝播放。
///
/// 工作方式：
/// 1. 复用已打开的 `200 OK` 上游流，顺序写入临时文件，不发第二次首包请求；
/// 2. 在 `127.0.0.1` 随机端口 + 随机 token 路径上向本地播放器合成标准
///    `206 Partial Content` / `Content-Range` 响应，实现边下边播；
/// 3. 借鉴浏览器的滑动前瞻缓冲，按播放器实际消费偏移控制背压：领先超过
///    [readAheadBytes] 时暂停上游流，暂停播放不会无节制拉完大文件；
/// 4. 若因暂停过久被远端踢断连接，播放器继续读取时自动重连并跳过已落盘前缀
///    无缝续接；
/// 5. 完整下载后：不超过 [defaultMaxPersistBytes] 的文件原子落盘复用；更大的
///    文件仅作会话级临时缓冲，关闭会话时删除，不长期占用磁盘。
class MediaRangeProxySession {
  MediaRangeProxySession._({
    required this.totalBytes,
    required this.mimeType,
    required this.extension,
    required File tempFile,
    required this.persistTarget,
    required this.onPersisted,
    required this.reconnect,
    required this.initialBufferBytes,
    required this.readAheadBytes,
    required this.maxReconnects,
  })  : _tempFile = tempFile,
        _readFile = tempFile;

  /// 初始化最小预读量：确保容器头与首帧顺畅到达。
  static const int defaultInitialBufferBytes = 2 << 20; // 2 MiB

  /// 领先播放器实际消费位置的最大前瞻缓冲，超出即对上游流施加背压。
  static const int defaultReadAheadBytes = 4 << 20; // 4 MiB

  /// 完整下载后允许持久保留到缓存目录的单文件上限。
  static const int defaultMaxPersistBytes = 50 << 20; // 50 MiB

  /// 会话级临时缓冲硬上限（超出则不接管，防写爆临时目录）。
  static const int defaultMaxSessionBytes = 512 << 20; // 512 MiB

  /// 每次向本机播放器响应流吐出的块大小：保持低延迟与精确消费背压。
  static const int _serveChunkBytes = 64 << 10; // 64 KiB

  final int totalBytes;
  final String mimeType;
  final String extension;
  final File? persistTarget;
  final void Function(File file)? onPersisted;
  final MediaUpstreamReconnect? reconnect;
  final int initialBufferBytes;
  final int readAheadBytes;
  final int maxReconnects;

  final File _tempFile;
  File _readFile;
  RandomAccessFile? _raf;
  HttpServer? _server;
  late final Uri uri;
  late final String _path;

  final Set<Future<void>> _activeResponses = {};
  final List<Completer<void>> _waiters = [];

  StreamSubscription<Uint8List>? _subscription;
  void Function()? _cancelUpstream;
  Future<void> _writeChain = Future<void>.value();
  Future<void>? _reconnecting;
  Future<void>? _closing;

  int _downloadedBytes = 0;
  int _demandedOffset = 0;
  int _reconnectCount = 0;
  bool _completed = false;
  bool _persisted = false;
  bool _closed = false;
  bool _pausedByBackpressure = false;
  bool _upstreamActive = false;
  Object? _fatalError;

  @visibleForTesting
  int get downloadedBytes => _downloadedBytes;

  @visibleForTesting
  bool get isPausedByBackpressure => _pausedByBackpressure;

  @visibleForTesting
  bool get isCompleted => _completed;

  @visibleForTesting
  int get reconnectCount => _reconnectCount;

  /// 启动本机流式 Range 代理会话。
  ///
  /// [initialBytes] 为探测阶段已读出的前导字节，会立即写入临时文件并推进水位。
  static Future<MediaRangeProxySession> start({
    required MediaUpstreamStream initialUpstream,
    required Uint8List initialBytes,
    required int totalBytes,
    required String mimeType,
    required String extension,
    required File tempFile,
    File? persistTarget,
    void Function(File file)? onPersisted,
    MediaUpstreamReconnect? reconnect,
    int initialBufferBytes = defaultInitialBufferBytes,
    int readAheadBytes = defaultReadAheadBytes,
    int maxReconnects = 2,
  }) async {
    assert(totalBytes > 0);
    await tempFile.parent.create(recursive: true);
    final session = MediaRangeProxySession._(
      totalBytes: totalBytes,
      mimeType: mimeType,
      extension: extension,
      tempFile: tempFile,
      persistTarget: persistTarget,
      onPersisted: onPersisted,
      reconnect: reconnect,
      initialBufferBytes: initialBufferBytes,
      readAheadBytes: readAheadBytes,
      maxReconnects: maxReconnects,
    );
    try {
      session._raf = await tempFile.open(mode: FileMode.writeOnly);
      if (initialBytes.isNotEmpty) {
        final take = min(initialBytes.length, totalBytes);
        final slice = take == initialBytes.length
            ? initialBytes
            : Uint8List.sublistView(initialBytes, 0, take);
        await session._raf!.writeFrom(slice);
        session._downloadedBytes = take;
      }

      if (session._downloadedBytes >= totalBytes) {
        initialUpstream.cancel();
        await session._finishDownload();
      } else {
        session._attachUpstream(initialUpstream, skipBytes: 0);
      }

      final server = session._server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final random = Random.secure();
      final token = base64Url.encode(
        List<int>.generate(24, (_) => random.nextInt(256)),
      );
      session._path = '/$token/media.$extension';
      session.uri = Uri.parse('http://127.0.0.1:${server.port}${session._path}');

      server.listen((request) {
        final task = session._handleRequest(request);
        session._activeResponses.add(task);
        unawaited(task.whenComplete(() {
          session._activeResponses.remove(task);
          if (session._completed &&
              !session._persisted &&
              session.persistTarget != null &&
              session._activeResponses.isEmpty) {
            unawaited(session._tryPersist());
          }
        }));
      });
      return session;
    } catch (_) {
      initialUpstream.cancel();
      await session.close();
      rethrow;
    }
  }

  bool _shouldPauseUpstream() {
    final target = max(initialBufferBytes, _demandedOffset + readAheadBytes);
    return _downloadedBytes >= target;
  }

  void _demandOffset(int offset) {
    if (offset > _demandedOffset) {
      _demandedOffset = offset;
    }
    if (_closed || _completed) return;
    if (_pausedByBackpressure && !_shouldPauseUpstream()) {
      _pausedByBackpressure = false;
      _subscription?.resume();
    } else if (!_upstreamActive && _fatalError == null) {
      unawaited(_ensureUpstreamForDemand());
    }
  }

  void _attachUpstream(
    MediaUpstreamStream upstream, {
    required int skipBytes,
  }) {
    if (_closed || _completed) {
      upstream.cancel();
      return;
    }
    _upstreamActive = true;
    _pausedByBackpressure = false;
    _cancelUpstream = upstream.cancel;
    var remainingSkip = skipBytes;

    late final StreamSubscription<Uint8List> sub;
    sub = upstream.stream.listen(
      (chunk) {
        if (_closed || _completed) {
          _cancelCurrentUpstream();
          return;
        }
        if (chunk.isEmpty) return;

        Uint8List effective = chunk;
        if (remainingSkip > 0) {
          if (effective.length <= remainingSkip) {
            remainingSkip -= effective.length;
            return;
          }
          effective = Uint8List.sublistView(effective, remainingSkip);
          remainingSkip = 0;
        }

        // 写盘期间先暂停流，保证 RandomAccessFile 严格串行写入且内存零积压。
        sub.pause();
        _writeChain = _writeChain.then((_) async {
          if (_closed || _completed) return;
          final remaining = totalBytes - _downloadedBytes;
          if (remaining <= 0) {
            await _finishDownload();
            return;
          }
          final take = min(effective.length, remaining);
          final toWrite = take == effective.length
              ? effective
              : Uint8List.sublistView(effective, 0, take);
          try {
            await _raf?.writeFrom(toWrite);
          } catch (error) {
            _failUpstream(error);
            return;
          }
          _downloadedBytes += take;
          _notifyWaiters();
          if (_downloadedBytes >= totalBytes) {
            _cancelCurrentUpstream();
            await _finishDownload();
            return;
          }
          if (!_closed && identical(_subscription, sub)) {
            if (_shouldPauseUpstream()) {
              _pausedByBackpressure = true;
            } else {
              sub.resume();
            }
          }
        });
      },
      onError: (Object error, StackTrace _) {
        if (!identical(_subscription, sub)) return;
        _writeChain = _writeChain.then((_) => _handleUpstreamInterrupted(error));
      },
      onDone: () {
        if (!identical(_subscription, sub)) return;
        _writeChain = _writeChain.then((_) async {
          if (_closed || _completed) return;
          if (_downloadedBytes >= totalBytes) {
            await _finishDownload();
          } else {
            await _handleUpstreamInterrupted(
              StateError('上游流提前结束 ($_downloadedBytes/$totalBytes)'),
            );
          }
        });
      },
      cancelOnError: true,
    );
    _subscription = sub;

    // 若初始字节已经满足初始预读窗口，立刻挂起等待播放器消费再恢复。
    if (_shouldPauseUpstream()) {
      _pausedByBackpressure = true;
      sub.pause();
    }
  }

  Future<void> _handleUpstreamInterrupted(Object error) async {
    if (_closed || _completed) return;
    _upstreamActive = false;
    _pausedByBackpressure = false;
    _subscription = null;
    _cancelUpstream = null;

    // 只要还有重连额度且下游仍在等字节，尝试重连续接；否则先静默挂起，
    // 待下游下次请求新偏移时再按需重连。
    if (reconnect != null && _reconnectCount < maxReconnects) {
      if (_waiters.isNotEmpty) {
        await _ensureUpstreamForDemand();
      }
      return;
    }
    _failUpstream(error);
  }

  Future<void> _ensureUpstreamForDemand() {
    if (_closed || _completed || _upstreamActive || _fatalError != null) {
      return Future<void>.value();
    }
    if (reconnect == null || _reconnectCount >= maxReconnects) {
      _failUpstream(StateError('上游流已中断且无法续接'));
      return Future<void>.value();
    }
    return _reconnecting ??= () async {
      try {
        _reconnectCount++;
        final next = await reconnect!();
        if (_closed || _completed) {
          next.cancel();
          return;
        }
        _attachUpstream(next, skipBytes: _downloadedBytes);
      } catch (error) {
        _failUpstream(error);
      } finally {
        _reconnecting = null;
      }
    }();
  }

  void _failUpstream(Object error) {
    if (_fatalError != null || _completed) return;
    _fatalError = error;
    _upstreamActive = false;
    _pausedByBackpressure = false;
    _cancelCurrentUpstream();
    _notifyWaiters();
  }

  void _cancelCurrentUpstream() {
    final sub = _subscription;
    final cancel = _cancelUpstream;
    _subscription = null;
    _cancelUpstream = null;
    _upstreamActive = false;
    _pausedByBackpressure = false;
    void invokeCancel() {
      if (cancel == null) return;
      try {
        cancel();
      } catch (_) {}
    }

    if (sub != null) {
      unawaited(sub.cancel().catchError((_) {}).whenComplete(invokeCancel));
    } else {
      invokeCancel();
    }
  }

  Future<void> _finishDownload() async {
    if (_completed) return;
    _completed = true;
    _upstreamActive = false;
    _pausedByBackpressure = false;
    _subscription = null;
    _cancelUpstream = null;
    final raf = _raf;
    _raf = null;
    if (raf != null) {
      try {
        await raf.close();
      } catch (_) {}
    }
    await _tryPersist();
    _notifyWaiters();
  }

  Future<void> _tryPersist() async {
    if (_persisted || !_completed) return;
    final target = persistTarget;
    if (target == null) return;
    try {
      if (await target.exists() && await target.length() == totalBytes) {
        _readFile = target;
        _persisted = true;
        onPersisted?.call(target);
        if (_activeResponses.isEmpty && await _tempFile.exists()) {
          try {
            await _tempFile.delete();
          } catch (_) {}
        }
        return;
      }
      if (!await _tempFile.exists()) return;
      await _tempFile.rename(target.path);
      _readFile = target;
      _persisted = true;
      onPersisted?.call(target);
    } on FileSystemException {
      // Windows 上若此时仍有活跃读请求占用 .part，等读请求结束或 close 时再迁移。
    }
  }

  void _notifyWaiters() {
    if (_waiters.isEmpty) return;
    final pending = List<Completer<void>>.of(_waiters);
    _waiters.clear();
    for (final c in pending) {
      if (!c.isCompleted) c.complete();
    }
  }

  Future<void> _waitForBytes(int neededBytes) async {
    while (_downloadedBytes < neededBytes) {
      if (_closed) throw StateError('代理会话已关闭');
      if (_fatalError != null) throw _fatalError!;
      if (_completed) {
        throw StateError('响应字节不足 ($_downloadedBytes/$neededBytes)');
      }
      _demandOffset(neededBytes);
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future;
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response;
    var headersSent = false;
    try {
      if (_closed || request.uri.path != _path) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        return;
      }

      response.bufferOutput = false;
      response.headers
        ..set(HttpHeaders.contentTypeHeader, mimeType)
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..set(HttpHeaders.cacheControlHeader, 'no-store');

      final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      final range = MediaByteRange.parse(rangeHeader, totalBytes);
      if (range == null) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */$totalBytes',
        );
        return;
      }

      if (rangeHeader != null) {
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes ${range.start}-${range.end}/$totalBytes',
        );
      } else {
        response.statusCode = HttpStatus.ok;
      }
      response.contentLength = range.length;
      if (request.method == 'HEAD') return;

      // 先确保区间起始字节可读，再逐块刷出，同时把实际消费进度反馈给前瞻背压。
      var offset = range.start;
      final endExclusive = range.end + 1;
      _demandOffset(offset + 1);
      while (offset < endExclusive) {
        if (_closed) return;
        if (_downloadedBytes <= offset) {
          await _waitForBytes(offset + 1);
        }
        final availableEnd = min(endExclusive, _downloadedBytes);
        final chunkEnd = min(availableEnd, offset + _serveChunkBytes);
        headersSent = true;
        await response.addStream(_readFile.openRead(offset, chunkEnd));
        await response.flush();
        offset = chunkEnd;
        _demandOffset(offset);
      }
    } on SocketException {
      // 播放器探测完或 seek 时主动断开连接属于常态，不影响上游会话。
    } on HttpException {
      // 同上，本机客户端连接中止时静默退出。
    } catch (_) {
      if (headersSent) {
        // 已发送部分响应体时必须强制断流，避免播放器把截断数据当完整响应。
        try {
          final socket = await response.detachSocket(writeHeaders: false);
          socket.destroy();
        } catch (_) {}
        return;
      }
      if (!_closed) {
        try {
          response.statusCode = HttpStatus.badGateway;
        } catch (_) {}
      }
    } finally {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  /// 关闭本机代理并释放上游连接与未持久化的临时文件。
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    _cancelCurrentUpstream();
    _notifyWaiters();
    try {
      await _server?.close(force: true);
    } catch (_) {}
    await Future.wait(_activeResponses.toList());
    try {
      await _reconnecting;
    } catch (_) {}
    try {
      await _writeChain;
    } catch (_) {}
    final raf = _raf;
    _raf = null;
    if (raf != null) {
      try {
        await raf.close();
      } catch (_) {}
    }
    if (_completed && !_persisted && persistTarget != null) {
      await _tryPersist();
    }
    if (!_persisted) {
      try {
        if (await _tempFile.exists()) {
          await _tempFile.delete();
        }
      } catch (_) {}
    }
  }
}
