import 'package:shared_preferences/shared_preferences.dart';

import '../storage/resilient_secure_storage.dart';

/// WebDAV 书签同步配置。
class WebDavConfig {
  const WebDavConfig({
    this.serverUrl = '',
    this.username = '',
    this.password = '',
    this.remotePath = defaultRemotePath,
    this.syncArticles = true,
  });

  static const String defaultRemotePath = '/FluxDO/bookmarks';

  /// WebDAV 服务地址（例如 `https://dav.jianguoyun.com/dav/`）。
  final String serverUrl;

  /// 登录用户名 / 邮箱。
  final String username;

  /// 登录密码或应用专用密码（持久化于安全存储）。
  final String password;

  /// 远程同步目录（默认 `/FluxDO/bookmarks`）。
  final String remotePath;

  /// 是否同时把本地离线正文同步为 `articles/*.md`。
  final bool syncArticles;

  bool get isComplete =>
      serverUrl.trim().isNotEmpty &&
      username.trim().isNotEmpty &&
      password.isNotEmpty;

  /// 规范化后的远程目录路径段列表（不含空段）。
  List<String> get remotePathSegments => remotePath
      .split('/')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList(growable: false);

  WebDavConfig copyWith({
    String? serverUrl,
    String? username,
    String? password,
    String? remotePath,
    bool? syncArticles,
  }) {
    return WebDavConfig(
      serverUrl: serverUrl ?? this.serverUrl,
      username: username ?? this.username,
      password: password ?? this.password,
      remotePath: remotePath ?? this.remotePath,
      syncArticles: syncArticles ?? this.syncArticles,
    );
  }
}

/// WebDAV 配置持久化仓库（按账号隔离，密码存安全存储）。
class WebDavConfigRepository {
  WebDavConfigRepository(
    this._prefs, {
    ResilientSecureStorage? secureStorage,
  }) : _secureStorage = secureStorage ?? ResilientSecureStorage();

  final SharedPreferences _prefs;
  final ResilientSecureStorage _secureStorage;

  static const String _kUrlPrefix = 'webdav_bookmark_url_';
  static const String _kUserPrefix = 'webdav_bookmark_user_';
  static const String _kPathPrefix = 'webdav_bookmark_path_';
  static const String _kArticlesPrefix = 'webdav_bookmark_articles_';
  static const String _kPassPrefix = 'webdav_bookmark_pass_';

  Future<WebDavConfig> read(String accountId) async {
    final key = _sanitize(accountId);
    final url = _prefs.getString('$_kUrlPrefix$key') ?? '';
    final user = _prefs.getString('$_kUserPrefix$key') ?? '';
    final path =
        _prefs.getString('$_kPathPrefix$key') ?? WebDavConfig.defaultRemotePath;
    final syncArticles = _prefs.getBool('$_kArticlesPrefix$key') ?? true;
    final pass = await _secureStorage.read(key: '$_kPassPrefix$key') ?? '';
    return WebDavConfig(
      serverUrl: url,
      username: user,
      password: pass,
      remotePath: path.trim().isEmpty ? WebDavConfig.defaultRemotePath : path,
      syncArticles: syncArticles,
    );
  }

  Future<void> write(String accountId, WebDavConfig config) async {
    final key = _sanitize(accountId);
    final normalizedPath = config.remotePath.trim().isEmpty
        ? WebDavConfig.defaultRemotePath
        : config.remotePath.trim();
    await Future.wait([
      _prefs.setString('$_kUrlPrefix$key', config.serverUrl.trim()),
      _prefs.setString('$_kUserPrefix$key', config.username.trim()),
      _prefs.setString('$_kPathPrefix$key', normalizedPath),
      _prefs.setBool('$_kArticlesPrefix$key', config.syncArticles),
      if (config.password.isEmpty)
        _secureStorage.delete(key: '$_kPassPrefix$key')
      else
        _secureStorage.write(key: '$_kPassPrefix$key', value: config.password),
    ]);
  }

  Future<void> clear(String accountId) async {
    final key = _sanitize(accountId);
    await Future.wait([
      _prefs.remove('$_kUrlPrefix$key'),
      _prefs.remove('$_kUserPrefix$key'),
      _prefs.remove('$_kPathPrefix$key'),
      _prefs.remove('$_kArticlesPrefix$key'),
      _secureStorage.delete(key: '$_kPassPrefix$key'),
    ]);
  }

  static String _sanitize(String accountId) {
    return accountId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  }
}
