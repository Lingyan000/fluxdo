import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/composer_message.dart';
import 'discourse/discourse_service.dart';

/// 每次打开编辑器只查一次；切换编辑模式、预览和展开快捷回复沿用同一份提示。
class ComposerMessageController extends ValueNotifier<ComposerMessage?> {
  ComposerMessageController({this.topicId, this.postId}) : super(null) {
    unawaited(_load());
  }

  final int? topicId;
  final int? postId;
  ComposerMessage? _pending;
  String _lastBody = '';
  bool _typed = false;
  bool _disposed = false;

  Future<void> _load() async {
    final ComposerMessage? message;
    try {
      message = await DiscourseService().getComposerMessage(
        topicId: topicId,
        postId: postId,
      );
    } catch (error) {
      // 提示是辅助信息，请求失败不打断写作。
      debugPrint('[ComposerMessage] 获取提示失败：${error.runtimeType}');
      return;
    }
    if (_disposed || message == null) return;
    if (message.waitForTyping && !_typed) {
      _pending = message;
    } else {
      value = message;
    }
  }

  /// 排除光标移动、初始内容和草稿恢复，也记住请求返回前抢先输入的正文。
  void bodyChanged(String text, {bool restoring = false}) {
    if (_disposed || _typed || text == _lastBody) return;
    _lastBody = text;
    if (restoring || text.trim().isEmpty) return;
    _typed = true;
    _lastBody = '';
    if (_pending != null) {
      value = _pending;
      _pending = null;
    }
  }

  void dismiss() => value = null;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
