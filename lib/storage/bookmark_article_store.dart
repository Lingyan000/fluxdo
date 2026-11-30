import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/cloud_bookmark.dart';

/// 本地离线帖子 Markdown 正文存储（与 Hive 索引分离，避免大文本撑大索引 box）。
///
/// 目录布局：`<appDocuments>/bookmark_articles/<account>/<articleFileName>`，
/// 其中文件名与 WebDAV `articles/` 保持一致（`topic_<id>.md` / `topic_<id>_post_<postId>.md`）。
class BookmarkArticleStore {
  BookmarkArticleStore({this.rootDirProvider});

  final Future<Directory> Function()? rootDirProvider;

  Future<Directory> _accountDir(String accountId) async {
    final root = rootDirProvider != null
        ? await rootDirProvider!()
        : Directory(
            p.join(
              (await getApplicationDocumentsDirectory()).path,
              'bookmark_articles',
            ),
          );
    final sanitized = accountId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final dir = Directory(p.join(root.path, sanitized));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> _articleFile(String accountId, String fileName) async {
    final dir = await _accountDir(accountId);
    return File(p.join(dir.path, p.basename(fileName)));
  }

  /// 写入指定收藏条目的离线 Markdown 正文。
  Future<File> writeArticle(
    String accountId,
    CloudBookmarkItem item,
    String markdown,
  ) async {
    return writeByFileName(accountId, item.localArticleFileName, markdown);
  }

  Future<File> writeByFileName(
    String accountId,
    String fileName,
    String markdown,
  ) async {
    final file = await _articleFile(accountId, fileName);
    await file.writeAsString(markdown);
    return file;
  }

  /// 读取离线 Markdown 正文，不存在时返回 null。
  Future<String?> readArticle(String accountId, CloudBookmarkItem item) {
    return readByFileName(accountId, item.localArticleFileName);
  }

  Future<String?> readByFileName(String accountId, String fileName) async {
    try {
      final file = await _articleFile(accountId, fileName);
      if (!await file.exists()) return null;
      return await file.readAsString();
    } catch (e) {
      debugPrint('[BookmarkArticleStore] read failed ($fileName): $e');
      return null;
    }
  }

  Future<bool> exists(String accountId, String fileName) async {
    final file = await _articleFile(accountId, fileName);
    return file.exists();
  }

  Future<void> deleteArticle(String accountId, CloudBookmarkItem item) async {
    await deleteByFileName(accountId, item.localArticleFileName);
  }

  Future<void> deleteByFileName(String accountId, String fileName) async {
    try {
      final file = await _articleFile(accountId, fileName);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (e) {
      debugPrint('[BookmarkArticleStore] delete failed ($fileName): $e');
    }
  }

  /// 列出该账号当前已保存的全部离线文章文件名。
  Future<Set<String>> listArticleFileNames(String accountId) async {
    final dir = await _accountDir(accountId);
    final names = <String>{};
    await for (final entity in dir.list()) {
      if (entity is File && entity.path.endsWith('.md')) {
        names.add(p.basename(entity.path));
      }
    }
    return names;
  }
}
