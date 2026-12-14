import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:fluxdo/services/blob_image_cache.dart';
import 'package:fluxdo/services/dio_http_client.dart';
import 'package:fluxdo/services/log/log_writer.dart';
import 'package:fluxdo/services/svg_image_cookies.dart';

/// 经真实的下载及校验流程生成测试响应，避免直接写裸 SVG 文件丢失 HTTP 策略。
class SvgTestServer implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  int status = 200;
  Map<String, List<String>> headers = {};
  Uint8List bytes = Uint8List.fromList(utf8.encode('<svg>旧数据</svg>'));
  Completer<void>? gate;

  late final DioHttpClient client;

  Future<void> install(Directory root) async {
    LogWriter.resetForTesting();
    SvgImageCookies.debugResetRevocationsForTesting();
    SvgImageCookies.configureForTesting((_) async => []);
    final dio = Dio()..httpClientAdapter = this;
    client = DioHttpClient.withClients(dio, dio);
    await BlobImageCache.configureForTesting(root: root, client: client);
  }

  Future<void> uninstall() async {
    if (gate case final gate? when !gate.isCompleted) gate.complete();
    await BlobImageCache.configureForTesting();
    SvgImageCookies.configureForTesting(null);
    SvgImageCookies.debugResetRevocationsForTesting();
    LogWriter.resetForTesting();
  }

  Future<void> seed(String url, Uint8List content) async {
    bytes = content;
    headers = {
      'content-type': ['image/svg+xml'],
      'cache-control': ['public, max-age=600'],
    };
    await BlobImageCache.fetch(BlobImageCache.contentBucket, url);
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    await gate?.future;
    return ResponseBody.fromBytes(
      status == 304 ? [] : bytes,
      status,
      headers: headers,
    );
  }

  @override
  void close({bool force = false}) {}
}
