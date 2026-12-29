import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/discourse_cook_service.dart';

/// 原生解析任务按发送顺序完成。等待队尾任务返回，再让测试时钟处理回调。
Future<void> drainMarkdownWorker(WidgetTester tester) async {
  await tester.runAsync(() => DiscourseCookService().cook('done'));
  await tester.pump();
}
