import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../../lib/services/log/log_policy.dart';
import '../../lib/services/native/generated/fluxdo_ffi.g.dart';
import '../../lib/services/native/network_event_port.dart';
import 'benchmark_samples.dart';

/// 独立进程运行，不让额外的内存分配、日志订阅或系统日志干扰 HTTP 基准。
Future<Map<String, Object>> measureBridgeCosts(
  FluxdoFfi ffi,
  int rounds,
) async {
  final config = '{"bind_addr":"127.0.0.1","bind_port":0,"enable_doh":false}'
      .toNativeUtf8()
      .cast<Char>();
  try {
    final port = ffi.fluxdo_net_init(config);
    if (port <= 0) throw StateError('日志基准的回环核心启动失败');
    ffi.fluxdo_net_init_logging();
    return {
      'logs': await _logs(ffi, config, port, rounds),
      'copy': _copies(rounds),
      'logPreparation': _logPreparation(rounds),
    };
  } finally {
    ffi.fluxdo_net_detach_host();
    malloc.free(config);
  }
}

double _micros(Stopwatch timer) => timer.elapsedTicks * 1e6 / timer.frequency;

/// 核心复用成功时产生一条 debug 日志。两个级别执行完全相同的 FFI 调用和配置检查，
/// 只有详细级别进入宿主队列，系统日志按原有过滤规则忽略 debug。
Future<Map<String, Object>> _logs(
  FluxdoFfi ffi,
  Pointer<Char> config,
  int port,
  int rounds,
) async {
  final ready = StreamController<int>(sync: true);
  final host = NetworkLogPort.tryOpen(ffi, ready.add);
  if (host == null) throw StateError('日志基准端口注册失败');
  final notices = StreamIterator(ready.stream);

  double emit(int count, int level) {
    ffi.fluxdo_net_set_log_level(level);
    final timer = Stopwatch()..start();
    for (var i = 0; i < count; i++) {
      if (ffi.fluxdo_net_ensure_init(config) != port) {
        throw StateError('日志基准意外重建了核心');
      }
    }
    timer.stop();
    return _micros(timer) / count;
  }

  // 先连续写满一轮，再由真实消息端口逐批唤醒。计时不包含应用层合并窗口和落盘。
  Future<LogSample> burst(int count) async {
    final enabled = emit(count, 4);
    final take = Stopwatch();
    final decode = Stopwatch();
    var received = 0, dropped = 0, notifications = 0;
    while (received + dropped < count) {
      if (!await notices.moveNext().timeout(const Duration(seconds: 3)) ||
          notices.current != host.id) {
        throw StateError('日志可读通知异常');
      }
      notifications++;
      take.start();
      final ptr = ffi.fluxdo_net_take_log_batch(host.id, 0);
      if (ptr == nullptr) throw StateError('收到日志通知但没有可读批次');
      final String text;
      try {
        text = ptr.cast<Utf8>().toDartString();
      } finally {
        ffi.fluxdo_net_free_string(ptr);
      }
      take.stop();
      decode.start();
      final batch = jsonDecode(text) as Map<String, dynamic>;
      decode.stop();
      final rows = batch['records'] as List;
      final lost = batch['dropped'] as int;
      if (lost < 0 ||
          rows.isEmpty ||
          rows.any(
            (row) => row['level'] != 4 || row['target'] != 'fluxdo_net::ffi',
          )) {
        throw StateError('日志批次为空或包含非基准记录');
      }
      received += rows.length;
      dropped += lost;
    }
    if (received + dropped != count) throw StateError('日志接收和丢弃计数与生产数量不符');
    return (
      enabledUs: enabled,
      takeUs: _micros(take) / received,
      decodeUs: _micros(decode) / received,
      received: received,
      dropped: dropped,
      notifications: notifications,
    );
  }

  try {
    final filtered = <double>[];
    final samples = <LogSample>[];
    for (var i = -3; i < rounds; i++) {
      // 交替采样顺序，前三轮只做预热。
      final first = i.isEven ? emit(logBurst, 3) : null;
      final sample = await burst(logBurst);
      final baseline = first ?? emit(logBurst, 3);
      if (i >= 0) {
        filtered.add(baseline);
        samples.add(sample);
      }
    }
    return summarizeLogs(filtered, samples, await burst(logOverflowBurst));
  } finally {
    host.close();
    await notices.cancel();
    await ready.close();
  }
}

/// 从已解码并补齐请求信息的字段开始计时，单独测量 Dart 脱敏和 JSONL 编码。
Map<String, Object> _logPreparation(int rounds) {
  const count = 32;
  const short = {
    'timestamp': '2026-01-01T00:00:00.000',
    'level': 'info',
    'type': 'network',
    'tag': 'core',
    'module': 'client',
    'coreRequestId': 1000,
    'message': '[Core/client] Network core reused with matching config',
  };
  const structured = {
    ...short,
    'host': 'forum.example',
    'method': 'GET',
    'statusCode': 200,
    'reused': false,
    'peerAddr': '127.0.0.1:8790',
    'url': 'https://forum.example/u/private-user/summary.json?key=private-key',
    'authorization': 'private-token',
    'error': 'Bearer private-secret',
  };

  double measure(Map<String, dynamic> row) {
    final start = LogPolicy.sequence;
    late PreparedLog last;
    final timer = Stopwatch()..start();
    for (var i = 0; i < count; i++) {
      last = LogPolicy.prepare(row);
    }
    timer.stop();
    if (last.entry['seq'] != start + count ||
        last.line.last != 10 ||
        utf8.decode(last.line).contains('private-')) {
      throw StateError('日志准备基准的序号、换行或脱敏结果异常');
    }
    return _micros(timer) / count;
  }

  final shortUs = <double>[], structuredUs = <double>[];
  for (var i = -3; i < rounds; i++) {
    final first = i.isEven ? measure(short) : null;
    final rich = measure(structured);
    final plain = first ?? measure(short);
    if (i >= 0) {
      shortUs.add(plain);
      structuredUs.add(rich);
    }
  }
  return {
    'recordsPerRound': count,
    'shortUs': distribution(shortUs),
    'structuredUs': distribution(structuredUs),
  };
}

/// 每次跨越一个 64 KiB 窗口。只测现有缓冲区之间的复制，不推算虚拟机的投递成本。
Map<String, Object> _copies(int rounds) => using((arena) {
  final native = arena<Uint8>(largeBytes).asTypedList(largeBytes);
  final source = payloadChunk();
  final sink = Uint8List(chunkBytes);
  double copy(bool toNative) {
    final timer = Stopwatch()..start();
    for (var offset = 0; offset < largeBytes; offset += chunkBytes) {
      if (toNative) {
        native.setRange(offset, offset + chunkBytes, source);
      } else {
        sink.setRange(0, chunkBytes, native, offset);
      }
    }
    timer.stop();
    if (!validChunk(toNative ? native : sink, 0)) {
      throw StateError('内存复制的字节不符');
    }
    return _micros(timer) / 1000;
  }

  copy(true);
  copy(false);
  final writes = <double>[], reads = <double>[];
  for (var i = 0; i < rounds; i++) {
    if (i.isEven) writes.add(copy(true));
    reads.add(copy(false));
    if (i.isOdd) writes.add(copy(true));
  }
  return {
    'bytes': largeBytes,
    'chunkBytes': chunkBytes,
    'toNativeMs': distribution(writes),
    'fromNativeMs': distribution(reads),
  };
});
