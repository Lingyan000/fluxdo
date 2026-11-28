import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/network/core/net_core_transport_error.dart';
import 'package:fluxdo/services/network/core/network_health_monitor.dart';

void main() {
  final options = RequestOptions(path: 'https://example.test/poll');

  test('远端 RST_STREAM CANCEL 保留原因且不能伪装成宿主取消', () {
    final details = NetCoreTransportError.fromJson({
      'kind': 'h2_reset',
      'message': 'stream reset',
      'transport': {
        'connection_id': 17,
        'http_version': '2.0',
        'reused': true,
        'connection_evicted': false,
        'http2': {
          'kind': 'rst_stream',
          'reason_code': 8,
          'reason': 'CANCEL',
          'initiator': 'remote',
          'stream_id': 5,
        },
      },
    });
    final error = details.toDioException(options);
    expect(error.type, DioExceptionType.connectionError);
    expect(error.error, same(details));
    expect(details.http2ReasonCode, 8);
    expect(details.http2Initiator, 'remote');
    expect(details.http2StreamId, 5);
    expect(details.connectionEvicted, isFalse);
    expect(details.toString(), 'stream reset');

    final cancelled = NetCoreTransportError.fromJson({
      'kind': 'cancelled',
      'message': 'host cancelled',
    });
    expect(cancelled.toDioException(options).type, DioExceptionType.cancel);
  });

  test('响应头前 GOAWAY 的连接信息和淘汰结果进入故障日志', () {
    final events = <Map<String, dynamic>>[];
    final monitor = NetworkHealthMonitor(write: events.add);
    addTearDown(monitor.dispose);
    final details = NetCoreTransportError.fromJson({
      'kind': 'h2_goaway',
      'message': 'connection draining',
      'transport': {
        'connection_id': 21,
        'http_version': '2.0',
        'reused': false,
        'connection_evicted': true,
        'http2': {
          'kind': 'goaway',
          'reason_code': 0,
          'reason': 'NO_ERROR',
          'initiator': 'remote',
          'last_stream_id': 3,
        },
      },
    });
    final observation = monitor.begin(options.uri)..transportError = details;
    monitor.failed(
      observation,
      kind: 'connectionError',
      coreErrorKind: details.kind,
    );
    expect(events.single, containsPair('failurePhase', 'before_response'));
    expect(events.single, containsPair('connectionId', 21));
    expect(events.single, containsPair('httpVersion', '2.0'));
    expect(events.single, containsPair('connReused', false));
    expect(events.single, containsPair('h2ErrorKind', 'goaway'));
    expect(events.single, containsPair('h2ReasonCode', 0));
    expect(events.single, containsPair('h2Reason', 'NO_ERROR'));
    expect(events.single, containsPair('h2LastStreamId', 3));
    expect(events.single, containsPair('connectionEvicted', true));
    expect(monitor.problem, isNotNull, reason: '淘汰不是请求成功，不能伪报恢复');
  });

  test('旧核心载荷、未知原因码以及缺失字段保持兼容', () {
    for (final kind in ['io', 'proxy', 'h2_io', 'future_error']) {
      final details = NetCoreTransportError.fromJson({
        'kind': kind,
        'message': 'original',
      });
      expect(
        details.toDioException(options).type,
        DioExceptionType.connectionError,
      );
      expect(details.logFields, isEmpty);
      expect(details.toString(), 'original');
    }
    final futureReason = NetCoreTransportError.fromJson({
      'kind': 'h2_reset',
      'transport': {
        'http2': {'kind': 'rst_stream', 'reason_code': 12345},
      },
    });
    expect(futureReason.http2ReasonCode, 12345);
    expect(futureReason.http2Reason, isNull);
    final malformed = NetCoreTransportError.fromJson({
      'transport': {'connection_id': 'invalid', 'http2': false},
    });
    expect(malformed.kind, 'unknown');
    expect(malformed.logFields, isEmpty);
  });

  test('原有超时和证书分类继续按 Dio 类型映射', () {
    for (final entry in {
      'timeout': DioExceptionType.connectionTimeout,
      'send_timeout': DioExceptionType.sendTimeout,
      'receive_timeout': DioExceptionType.receiveTimeout,
      'certificate': DioExceptionType.badCertificate,
    }.entries) {
      final details = NetCoreTransportError(kind: entry.key, message: 'detail');
      expect(details.toDioException(options).type, entry.value);
    }
  });
}
