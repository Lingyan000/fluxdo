import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import 'edge_select_models.dart';

/// 设置页和备份共用同一组持久化字段。运行状态单独保存，不参与配置恢复。
final class EdgeSelectPreferences {
  EdgeSelectPreferences(this._prefs);

  final SharedPreferences _prefs;

  // 备份和设置页可能同时访问同一份偏好。不同存储实例之间无需互相等待。
  static final _queueTails = Expando<Future<void>>();

  /// 空闲时立即执行，后续操作等前一次写入或回滚完成才读取。异常只传给当前调用方。
  Future<T> serialized<T>(FutureOr<T> Function() action) {
    final previous = _queueTails[_prefs];
    final done = Completer<void>();
    final tail = done.future;
    _queueTails[_prefs] = tail;

    Future<T> run() async {
      try {
        return await action();
      } finally {
        if (identical(_queueTails[_prefs], tail)) _queueTails[_prefs] = null;
        done.complete();
      }
    }

    return previous == null ? run() : previous.then((_) => run());
  }

  /// 本机启动和旧备份恢复使用同一套默认值及地址校验规则。
  static EdgeSelectSettings settingsFrom(Object? Function(String) read) {
    return const EdgeSelectSettings().copyWith(
      enabled: read(EdgeSelectConstants.enabledKey) as bool?,
      atlasEnabled: read(EdgeSelectConstants.atlasKey) as bool?,
      communityEnabled: read(EdgeSelectConstants.communityKey) as bool?,
      customAtlasUrl: () => EdgeSelectConstants.normalizeCustomAtlasUrl(
        read(EdgeSelectConstants.atlasUrlKey) as String?,
      ),
    );
  }

  /// 先写地址，再写来源，最后才允许开启优选。
  static Map<String, Object?> valuesOf(EdgeSelectSettings settings) => {
    EdgeSelectConstants.atlasUrlKey: settings.customAtlasUrl,
    EdgeSelectConstants.atlasKey: settings.atlasEnabled,
    EdgeSelectConstants.communityKey: settings.communityEnabled,
    EdgeSelectConstants.enabledKey: settings.enabled,
  };

  Object? read(String key) => _prefs.get(key);

  Future<Map<String, Object?>> snapshot() =>
      serialized(() => valuesOf(settingsFrom(read)));

  Future<bool> write(String key, Object? value) async {
    try {
      if (value == null) return await _prefs.remove(key);
      if (value is bool) return await _prefs.setBool(key, value);
      return await _prefs.setString(key, value as String);
    } catch (_) {
      // 存储异常可能包含自定义地址或访问凭证，不记录异常内容。
      return false;
    }
  }

  /// 备份在重启后生效，不向当前运行的网络核心下发中间配置。
  Future<bool> restore(EdgeSelectSettings settings) =>
      serialized(() => _restore(settings));

  Future<bool> _restore(EdgeSelectSettings settings) async {
    const enabled = EdgeSelectConstants.enabledKey;
    final sources = valuesOf(settings)..remove(enabled);
    final previousEnabled = read(enabled);
    final previous = {for (final key in sources.keys) key: read(key)};
    final attempted = <String>[];

    Future<bool> apply() async {
      // 目标设备可能已开启。即使写到一半退出，重启也不能使用半套来源。
      if (previousEnabled == true && !await write(enabled, false)) return false;
      // 整组重写，避免重试时把上次写入失败后留在缓存中的值当成已落盘。
      for (final key in sources.keys) {
        // SharedPreferences 可能先更新缓存再报错，失败的那一项也要恢复。
        attempted.add(key);
        if (!await write(key, sources[key])) return false;
      }
      return write(enabled, settings.enabled);
    }

    if (await apply()) return true;
    if (attempted.isNotEmpty && read(enabled) == true) {
      await write(enabled, false);
    }
    var restored = true;
    for (final key in attempted.reversed) {
      if (!await write(key, previous[key])) restored = false;
    }
    // 只有原来源全部恢复后才能重新打开总开关。
    if (!restored || !await write(enabled, previousEnabled)) {
      await write(enabled, false);
    }
    return false;
  }
}
