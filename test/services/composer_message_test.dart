import 'dart:async';

import 'package:dio/dio.dart';
import 'package:fluxdo/models/composer_message.dart';
import 'package:fluxdo/services/composer_message_controller.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/network/flux_request_spec.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  void intercept(InterceptorSendCallback onRequest) {
    FlutterSecureStorage.setMockInitialValues({});
    final dio = DiscourseService().dio;
    final mock = InterceptorsWrapper(onRequest: onRequest);
    dio.interceptors.insert(0, mock);
    addTearDown(() => dio.interceptors.remove(mock));
  }

  test('话题、楼层和新话题使用各自的查询参数；不把链接查重数据当作提示', () async {
    final requests = <RequestOptions>[];
    intercept((options, handler) {
      requests.add(options);
      handler.resolve(
        Response(
          requestOptions: options,
          data: {
            'composer_messages': [],
            'extras': {
              'duplicate_lookup': {'url': 1},
            },
          },
        ),
      );
    });
    final service = DiscourseService();
    expect(await service.getComposerMessage(topicId: 13), isNull);
    expect(await service.getComposerMessage(topicId: 13, postId: 81), isNull);
    expect(await service.getComposerMessage(), isNull);
    expect(requests.map((e) => e.queryParameters), [
      {'composer_action': 'reply', 'topic_id': 13},
      {'composer_action': 'reply', 'topic_id': 13, 'post_id': 81},
      {'composer_action': 'createTopic'},
    ]);
    for (final request in requests) {
      expect(request.method, 'GET');
      expect(request.path, '/composer_messages.json');
      expect(request.spec.isSilent, isTrue);
    }
  });

  test('从完整类名识别警告，忽略空项和无效响应，保留插件 HTML', () {
    for (final invalid in [
      null,
      '登录页',
      {},
      {'composer_messages': false},
    ]) {
      expect(ComposerMessage.fromResponse(invalid), isNull);
    }
    const body = '<p>查看 <a href="/guidelines">Q &amp; A</a></p>';
    final message = ComposerMessage.fromResponse({
      'composer_messages': [
        null,
        {'body': '<p> </p>'},
        {'id': 'plugin', 'body': body, 'extraClass': 'education urgent extra'},
      ],
    });
    expect(message?.id, 'plugin');
    expect(message?.urgent, isTrue);
    expect(message?.body, body);
    expect(message?.preview, '查看 Q & A');
    expect(message?.waitForTyping, isFalse);
  });

  for (final early in [true, false]) {
    testWidgets('仅正文输入触发延迟提示，关闭后不重复显示，抢先输入=$early', (tester) async {
      final gate = Completer<void>();
      intercept((request, handler) async {
        await gate.future;
        handler.resolve(
          Response(
            requestOptions: request,
            data: {
              'composer_messages': [
                {
                  'id': 'get_a_room',
                  'templateName': 'get-a-room',
                  'wait_for_typing': true,
                  'reply_username': 'alice',
                  'extraClass': 'not-urgent',
                  'body': '<p>私信建议</p>',
                },
              ],
            },
          ),
        );
      });
      final controller = ComposerMessageController(topicId: 1, postId: 23);
      addTearDown(controller.dispose);
      controller.bodyChanged('草稿', restoring: true);
      if (early) controller.bodyChanged('草稿正文');
      expect(controller.value, isNull);
      gate.complete();
      await tester.pump(const Duration(milliseconds: 10));
      if (!early) {
        controller.bodyChanged('草稿');
        expect(controller.value, isNull);
        controller.bodyChanged('草稿正文');
      }
      expect(controller.value?.replyUsername, 'alice');
      expect(controller.value?.urgent, isFalse);
      controller.dismiss();
      controller.bodyChanged('再次输入');
      expect(controller.value, isNull);
    });
  }

  testWidgets('网络失败和关闭后到达的提示不打断编辑', (tester) async {
    intercept((request, handler) {
      if (request.queryParameters['post_id'] == null) {
        handler.reject(DioException(requestOptions: request));
        return;
      }
      handler.resolve(
        Response(
          requestOptions: request,
          data: {
            'composer_messages': [
              {'id': 'too_many_replies', 'body': '<p>回复限制</p>'},
            ],
          },
        ),
      );
    });
    final controller = ComposerMessageController(topicId: 1);
    addTearDown(controller.dispose);
    ComposerMessageController(topicId: 1, postId: 13).dispose();
    await tester.pump(const Duration(milliseconds: 10));
    expect(controller.value, isNull);
    expect(tester.takeException(), isNull);
  });
}
