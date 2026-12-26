import 'package:shared_preferences/shared_preferences.dart';

/// 模拟慢写入和更新缓存后才报告的存储错误。
class EdgeSelectTestPreferences implements SharedPreferences {
  EdgeSelectTestPreferences(
    this._inner, {
    this.delay = Duration.zero,
    this.onWrite,
  });

  final SharedPreferences _inner;
  final Duration delay;
  final bool Function(String key)? onWrite;

  @override
  Set<String> getKeys() => _inner.getKeys();

  @override
  Object? get(String key) => _inner.get(key);

  @override
  bool? getBool(String key) => _inner.getBool(key);

  @override
  int? getInt(String key) => _inner.getInt(key);

  @override
  String? getString(String key) => _inner.getString(key);

  Future<bool> _write(String key, Future<bool> result) async {
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    return await result && (onWrite?.call(key) ?? true);
  }

  @override
  Future<bool> setBool(String key, bool value) =>
      _write(key, _inner.setBool(key, value));

  @override
  Future<bool> setInt(String key, int value) =>
      _write(key, _inner.setInt(key, value));

  @override
  Future<bool> setString(String key, String value) =>
      _write(key, _inner.setString(key, value));

  @override
  Future<bool> remove(String key) => _write(key, _inner.remove(key));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
