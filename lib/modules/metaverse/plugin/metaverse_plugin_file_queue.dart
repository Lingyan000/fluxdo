import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

/// 待安装插件文件条目：保留归一化 URI 与平台交付令牌。
@immutable
class MetaversePluginFileEntry {
  MetaversePluginFileEntry({required Uri uri, this.token})
    : uri = uri.normalizePath();

  final Uri uri;
  final String? token;
}

/// 文件激活先入队，界面就绪后串行确认。重复激活不会叠加安装弹框。
class MetaversePluginFileQueue {
  MetaversePluginFileQueue({
    required this.onError,
    this.onConsumed,
    this.onEntryConsumed,
  });

  final void Function(Object, StackTrace) onError;
  final void Function(Uri)? onConsumed;
  final void Function(MetaversePluginFileEntry)? onEntryConsumed;
  final _pending = Queue<MetaversePluginFileEntry>();
  final _identities = <Uri>{};
  Future<bool> Function(MetaversePluginFileEntry)? _handler;
  bool _running = false;

  int get pendingCount => _pending.length;

  void add(Uri uri, {String? token}) {
    final entry = MetaversePluginFileEntry(uri: uri, token: token);
    if (!_identities.add(entry.uri)) return;
    _pending.add(entry);
    unawaited(_drain());
  }

  void addEntry(MetaversePluginFileEntry entry) =>
      add(entry.uri, token: entry.token);

  /// 返回 false 表示导航已卸载，保留当前文件供下一界面处理。
  void attach(Future<bool> Function(Uri) handler) {
    attachEntries((entry) => handler(entry.uri));
  }

  /// 携带平台交付令牌的处理器入口；返回 false 表示导航已卸载，保留当前条目。
  void attachEntries(Future<bool> Function(MetaversePluginFileEntry) handler) {
    _handler = handler;
    unawaited(_drain());
  }

  void detach() => _handler = null;

  Future<void> _drain() async {
    if (_running) return;
    _running = true;
    try {
      while (_pending.isNotEmpty && _handler != null) {
        final handler = _handler!;
        final entry = _pending.first;
        var completed = true;
        try {
          completed = await handler(entry);
        } catch (error, stack) {
          onError(error, stack);
        }
        if (!completed) {
          if (identical(handler, _handler)) _handler = null;
          continue;
        }
        _pending.removeFirst();
        _identities.remove(entry.uri);
        onEntryConsumed?.call(entry);
        onConsumed?.call(entry.uri);
      }
    } finally {
      _running = false;
    }
  }
}
