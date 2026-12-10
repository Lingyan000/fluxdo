import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../network/flux_request_spec.dart';
import 'upload_trace.dart';
import 'upload_progress.dart';

/// 控制请求沿用站点客户端，签名 PUT 使用无站点凭据的独立客户端。
class S3MultipartUpload {
  S3MultipartUpload(
    this.control, {
    Dio? storage,
    UploadTrace? trace,
    int maxConcurrency = defaultMaxConcurrency,
    @visibleForTesting this.partSizeOverride,
  }) : maxConcurrency = maxConcurrency < 1 ? 1 : maxConcurrency,
       trace = trace ?? UploadTrace(),
       storage =
           storage ??
           Dio(BaseOptions(connectTimeout: const Duration(seconds: 30)));

  /// 默认并发分片上传数。
  static const int defaultMaxConcurrency = 3;

  final int maxConcurrency;
  @visibleForTesting
  final int? partSizeOverride;
  final UploadTrace trace;
  final Dio control;
  final Dio storage;

  static int chunkSize(int size) => size >= 500 * 1024 * 1024
      ? 20 * 1024 * 1024
      : size >= 100 * 1024 * 1024
      ? 10 * 1024 * 1024
      : 5 * 1024 * 1024;

  Future<Map<String, dynamic>> _post(
    String action,
    Map<String, dynamic> data, {
    CancelToken? cancelToken,
  }) async {
    checkUploadCancelled(cancelToken);
    final watch = Stopwatch()..start();
    trace.event('multipart_control_start', fields: {'action': action});
    try {
      final response = await control.post<dynamic>(
        '/uploads/$action.json',
        data: data,
        cancelToken: cancelToken,
        options: Options(
          contentType: Headers.jsonContentType,
          receiveTimeout: const Duration(minutes: 2),
          followRedirects: false,
          validateStatus: (status) =>
              status != null && status >= 200 && status < 300,
          extra: {
            '_networkLogFields': {'uploadTraceId': trace.id},
            FluxRequestKeys.noRecovery: true,
            FluxRequestKeys.skipRedirect: true,
          },
        ),
      );
      if (response.data is! Map) throw const FormatException('无效的分片上传响应');
      trace.event(
        'multipart_control_complete',
        fields: {
          'action': action,
          'durationMs': watch.elapsedMilliseconds,
          'statusCode': response.statusCode,
        },
      );
      return Map<String, dynamic>.from(response.data as Map);
    } catch (error) {
      trace.event(
        'multipart_control_failed',
        fields: {'action': action, 'durationMs': watch.elapsedMilliseconds},
        error: error,
      );
      rethrow;
    }
  }

  static String _requiredString(Map<String, dynamic> data, String key) {
    final value = data[key];
    if (value is! String || value.isEmpty) {
      throw FormatException('缺少上传字段: $key');
    }
    return value;
  }

  static Uri _parsePresignedUri(Object? rawUrl) {
    final uri = rawUrl is String ? Uri.tryParse(rawUrl) : null;
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      throw const FormatException('无效的分片上传地址');
    }
    return uri;
  }

  Future<Map<String, dynamic>> upload(
    File file,
    String filename, {
    String uploadType = 'composer',
    CancelToken? cancelToken,
    UploadProgressCallback? onProgress,
  }) async {
    final watch = Stopwatch()..start();
    String? externalId;
    RandomAccessFile? input;
    try {
      checkUploadCancelled(cancelToken);
      onProgress?.call(const UploadProgress(phase: UploadPhase.preparing));
      input = await file.open();
      final raf = input;
      final size = await raf.length();
      checkUploadCancelled(cancelToken);
      final overrideSize = partSizeOverride;
      final bytesPerPart =
          (overrideSize != null && overrideSize > 0) ? overrideSize : chunkSize(size);
      final count = (size / bytesPerPart).ceil();
      if (count < 1 || count > 10000) {
        throw const FormatException('文件大小不适合分片上传');
      }
      trace.event(
        'multipart_start',
        fields: {
          'fileBytes': size,
          'partBytes': bytesPerPart,
          'partCount': count,
          'concurrency': math.min(maxConcurrency, count),
        },
      );
      final created = await _post('create-multipart', {
        'file_name': filename,
        'file_size': size,
        'upload_type': uploadType,
      }, cancelToken: cancelToken);
      externalId = _requiredString(created, 'external_upload_identifier');
      final identifier = _requiredString(created, 'unique_identifier');

      // 各分片独立记录高水位，并发/重试上报时全局累计进度严格单调不倒退。
      final partHighWater = List<int>.filled(count + 1, 0);
      var totalSentBytes = 0;
      final completedParts = <int, String>{};

      // 整次上传只向外部 CancelToken 注册一次取消转发，指向当前活跃批次的内部 token，
      // 避免大文件每 5 片积累一次 whenCancel 回调闭包。
      CancelToken? activeBatchCancelToken;
      if (cancelToken != null) {
        unawaited(
          cancelToken.whenCancel.then<void>((err) {
            final current = activeBatchCancelToken;
            if (current != null && !current.isCancelled) {
              current.cancel(err.error ?? '上传已取消');
            }
          }, onError: (_) {}),
        );
      }

      // 串行化单句柄定位读取，避免并发 worker 共享 RandomAccessFile 产生 setPosition/read 竞态；
      // 读完分片字节即释放读锁，进入并发网络 PUT。
      Future<void> readSerial = Future<void>.value();
      Future<Uint8List> readPartBytes({
        required int offset,
        required int expected,
        required bool Function() isAborted,
        required CancelToken? effectiveToken,
      }) {
        final task = readSerial.then((_) async {
          checkUploadCancelled(cancelToken);
          checkUploadCancelled(effectiveToken);
          if (isAborted()) {
            throw DioException(
              requestOptions: RequestOptions(),
              type: DioExceptionType.cancel,
              error: '分片上传已中止',
            );
          }
          await raf.setPosition(offset);
          final bytes = await raf.read(expected);
          if (bytes.length != expected) {
            throw const FileSystemException('上传文件已变化');
          }
          return bytes;
        });
        readSerial = task.then<void>((_) {}, onError: (_) {});
        return task;
      }

      for (var start = 1; start <= count; start += 5) {
        checkUploadCancelled(cancelToken);
        final numbers = [
          for (var n = start; n < start + 5 && n <= count; n++) n,
        ];
        final signed = await _post('batch-presign-multipart-parts', {
          'unique_identifier': identifier,
          'part_numbers': numbers,
        }, cancelToken: cancelToken);
        final urls = signed['presigned_urls'];
        if (urls is! Map) throw const FormatException('缺少分片签名');

        final batchTasks = <({int number, Uri uri, int offset, int expected})>[];
        for (final number in numbers) {
          final uri = _parsePresignedUri(urls['$number']);
          final offset = (number - 1) * bytesPerPart;
          final remaining = size - offset;
          final expected = remaining < bytesPerPart ? remaining : bytesPerPart;
          batchTasks.add((
            number: number,
            uri: uri,
            offset: offset,
            expected: expected,
          ));
        }

        final workerCount = math.min(maxConcurrency, batchTasks.length);
        final useBatchCancel = workerCount > 1;
        final batchCancelToken = useBatchCancel ? CancelToken() : null;
        final effectiveToken = batchCancelToken ?? cancelToken;

        if (batchCancelToken != null) {
          activeBatchCancelToken = batchCancelToken;
          if (cancelToken?.isCancelled == true) {
            batchCancelToken.cancel(cancelToken!.cancelError?.error ?? '上传已取消');
          }
        }

        Object? firstError;
        StackTrace? firstStack;
        var nextIndex = 0;

        bool isAborted() =>
            firstError != null ||
            cancelToken?.isCancelled == true ||
            batchCancelToken?.isCancelled == true;

        void updatePartProgress(int partNumber, int sent, int expected) {
          if (isAborted()) return;
          final clamped = sent.clamp(0, expected);
          final prev = partHighWater[partNumber];
          if (clamped > prev) {
            partHighWater[partNumber] = clamped;
            totalSentBytes += clamped - prev;
            onProgress?.call(
              UploadProgress(
                phase: UploadPhase.uploading,
                sentBytes: totalSentBytes,
                totalBytes: size,
              ),
            );
          }
        }

        Future<void> runWorker() async {
          while (true) {
            if (isAborted()) return;
            final index = nextIndex++;
            if (index >= batchTasks.length) return;
            final task = batchTasks[index];
            try {
              final bytes = await readPartBytes(
                offset: task.offset,
                expected: task.expected,
                isAborted: isAborted,
                effectiveToken: effectiveToken,
              );
              if (isAborted()) return;
              final etag = await _put(
                task.uri,
                bytes,
                task.number,
                cancelToken: effectiveToken,
                onSendProgress: (sent, _) {
                  updatePartProgress(task.number, sent, task.expected);
                },
              );
              if (isAborted()) return;
              completedParts[task.number] = etag;
              updatePartProgress(task.number, task.expected, task.expected);
            } catch (error, stackTrace) {
              if (cancelToken?.isCancelled == true) {
                if (batchCancelToken != null && !batchCancelToken.isCancelled) {
                  batchCancelToken.cancel(
                    cancelToken!.cancelError?.error ?? '上传已取消',
                  );
                }
              } else if (firstError == null) {
                firstError = error;
                firstStack = stackTrace;
                if (batchCancelToken != null && !batchCancelToken.isCancelled) {
                  batchCancelToken.cancel('分片上传失败，中止其余在途分片');
                }
              }
              return;
            }
          }
        }

        try {
          await Future.wait([
            for (var w = 0; w < workerCount; w++) runWorker(),
          ]);

          // 确保串行文件读队列完全收尾再继续或退出，避免在读操作在途时关闭句柄。
          await readSerial;
        } finally {
          if (identical(activeBatchCancelToken, batchCancelToken)) {
            activeBatchCancelToken = null;
          }
        }

        checkUploadCancelled(cancelToken);
        if (firstError != null) {
          Error.throwWithStackTrace(firstError!, firstStack!);
        }
      }

      if (completedParts.length != count) {
        throw const FormatException('分片上传结果不完整');
      }
      final parts = <Map<String, dynamic>>[
        for (var number = 1; number <= count; number++)
          {'part_number': number, 'etag': completedParts[number]!},
      ];

      onProgress?.call(
        UploadProgress(
          phase: UploadPhase.processing,
          sentBytes: size,
          totalBytes: size,
        ),
      );
      final result = await _post('complete-multipart', {
        'unique_identifier': identifier,
        'parts': parts,
      }, cancelToken: cancelToken);
      trace.event(
        'multipart_complete',
        fields: {'durationMs': watch.elapsedMilliseconds},
      );
      return result;
    } catch (error) {
      trace.event(
        'multipart_failed',
        fields: {'durationMs': watch.elapsedMilliseconds},
        error: error,
      );
      if (externalId != null) {
        final cleanupToken = CancelToken();
        try {
          await _post('abort-multipart', {
            'external_upload_identifier': externalId,
          }, cancelToken: cleanupToken).timeout(
            const Duration(seconds: 5),
            onTimeout: () {
              cleanupToken.cancel('清理请求超时');
              throw const FileSystemException('清理请求超时');
            },
          );
        } catch (cleanupError) {
          trace.event('multipart_cleanup_failed', error: cleanupError);
          // 清理失败不覆盖原始上传错误，也不自动重新创建上传。
        }
      }
      rethrow;
    } finally {
      await input?.close();
      storage.close(force: true);
    }
  }

  Future<String> _put(
    Uri uri,
    Uint8List bytes,
    int partNumber, {
    CancelToken? cancelToken,
    ProgressCallback? onSendProgress,
  }) async {
    for (var attempt = 0; ; attempt++) {
      checkUploadCancelled(cancelToken);
      final watch = Stopwatch()..start();
      final fields = <String, Object?>{
        'partNumber': partNumber,
        'attempt': attempt + 1,
        'bytes': bytes.length,
      };
      trace.event('multipart_part_start', fields: fields);
      try {
        final response = await storage.putUri<dynamic>(
          uri,
          data: Stream.value(bytes),
          cancelToken: cancelToken,
          onSendProgress: onSendProgress,
          options: Options(
            headers: {Headers.contentLengthHeader: bytes.length},
            contentType: 'application/octet-stream',
            responseType: ResponseType.plain,
            followRedirects: false,
            maxRedirects: 0,
            sendTimeout: const Duration(minutes: 2),
            receiveTimeout: const Duration(minutes: 2),
            validateStatus: (s) => s != null && s >= 200 && s < 300,
          ),
        );
        final etag = response.headers.value('etag');
        if (etag == null || etag.isEmpty) {
          throw const FormatException('分片响应缺少 ETag');
        }
        trace.event(
          'multipart_part_complete',
          fields: {
            ...fields,
            'durationMs': watch.elapsedMilliseconds,
            'statusCode': response.statusCode,
          },
        );
        return etag;
      } catch (error) {
        trace.event(
          'multipart_part_failed',
          fields: {...fields, 'durationMs': watch.elapsedMilliseconds},
          error: error,
        );
        checkUploadCancelled(cancelToken);
        if (error is! DioException || CancelToken.isCancel(error)) rethrow;
        final status = error.response?.statusCode;
        final retryable =
            error.type == DioExceptionType.connectionError ||
            error.type == DioExceptionType.connectionTimeout ||
            error.type == DioExceptionType.sendTimeout ||
            error.type == DioExceptionType.receiveTimeout ||
            status == 429 ||
            (status != null && status >= 500);
        if (!retryable || attempt >= 2) rethrow;
        trace.event(
          'multipart_part_retry',
          fields: {...fields, 'delayMs': (attempt + 1) * 1000},
        );
        await waitForUpload(
          Future<void>.delayed(Duration(seconds: attempt + 1)),
          cancelToken,
        );
      }
    }
  }
}
