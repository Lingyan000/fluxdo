import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('日志落盘就绪后补绑网络核心的日志出口', () {
    // 网络核心在首帧前初始化，那时 LogWriter 还没就绪，NetCoreBindings 不会注册
    // 日志回调；LogWriter.init() 挪到首帧后以来，必须在它之后补绑一次，
    // 否则核心的建连、选址、DNS 日志进不了用户导出的应用日志。
    final source = File('lib/main.dart').readAsStringSync();
    final init = source.indexOf('await LogWriter.init();');
    expect(init, isNonNegative, reason: 'lib/main.dart 里找不到 LogWriter.init()');
    expect(
      source.indexOf('await LogWriter.init();', init + 1),
      -1,
      reason: 'LogWriter.init() 出现了不止一处，这条守卫需要跟着调整',
    );

    const bind = 'NetCoreBindings.instance.ensureLoggingBound();';
    final bound = source.indexOf(bind, init);
    expect(bound, isNonNegative, reason: 'LogWriter.init() 之后没有补绑核心日志出口');
    // 补绑要紧跟在初始化后面，中间不能隔着别的启动任务。
    expect(source.substring(init, bound), isNot(contains('() =>')));
    expect(source.substring(init, bound), isNot(contains('() async')));
  });
}
