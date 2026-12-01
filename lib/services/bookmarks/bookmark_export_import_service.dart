import 'dart:convert';
import 'dart:io';

import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';

import '../../models/cloud_bookmark.dart';
import '../../utils/share_utils.dart';

/// 本地收藏导出 / 导入服务（JSON 完整备份 + Markdown 分类清单）。
class BookmarkExportImportService {
  BookmarkExportImportService._();

  static const int currentSchemaVersion = 1;

  /// 将收藏清单编码为格式化 JSON 字符串（供文件导出和 WebDAV 同步共用）。
  static String encodeBookmarksJson(
    List<CloudBookmarkItem> items, {
    bool includeDeleted = false,
  }) {
    final list = includeDeleted
        ? items
        : items.where((i) => !i.isDeleted).toList(growable: false);
    final payload = {
      'version': currentSchemaVersion,
      'exported_at': DateTime.now().toUtc().toIso8601String(),
      'items': list.map((i) => i.toCacheJson()).toList(growable: false),
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  /// 从 JSON 字符串解析收藏条目（兼容纯数组与带 `items` 包装对象的格式）。
  static List<CloudBookmarkItem> decodeBookmarksJson(String raw) {
    final decoded = jsonDecode(raw);
    final List<dynamic> list;
    if (decoded is List) {
      list = decoded;
    } else if (decoded is Map<String, dynamic> && decoded['items'] is List) {
      list = decoded['items'] as List<dynamic>;
    } else {
      throw const FormatException('无法识别的书签备份文件格式');
    }

    final out = <CloudBookmarkItem>[];
    for (final entry in list) {
      if (entry is Map<String, dynamic>) {
        final item = CloudBookmarkItem.fromCacheJson(entry);
        if (item.topicId > 0 || item.url.isNotEmpty) {
          out.add(item);
        }
      }
    }
    return out;
  }

  /// 按用户分类分组生成可读的 Markdown 书签清单。
  static String buildMarkdownCatalog(
    List<CloudBookmarkItem> items, {
    required String documentTitle,
    required String unsetCategoryLabel,
  }) {
    final active = items.where((i) => !i.isDeleted).toList()
      ..sort((a, b) => b.bookmarkedAt.compareTo(a.bookmarkedAt));

    final grouped = <String, List<CloudBookmarkItem>>{};
    for (final item in active) {
      final key = (item.category != null && item.category!.trim().isNotEmpty)
          ? item.category!.trim()
          : unsetCategoryLabel;
      grouped.putIfAbsent(key, () => []).add(item);
    }

    final keys = grouped.keys.toList()
      ..sort((a, b) {
        if (a == unsetCategoryLabel) return 1;
        if (b == unsetCategoryLabel) return -1;
        return a.compareTo(b);
      });

    final buf = StringBuffer()
      ..writeln('# $documentTitle')
      ..writeln()
      ..writeln('> 共 ${active.length} 条收藏')
      ..writeln();

    for (final cat in keys) {
      final list = grouped[cat]!;
      buf.writeln('## $cat (${list.length})');
      buf.writeln();
      for (final item in list) {
        final safeTitle = item.title.replaceAll('[', r'\[').replaceAll(']', r'\]');
        if (item.url.isNotEmpty) {
          buf.write('- [$safeTitle](${item.url})');
        } else {
          buf.write('- $safeTitle');
        }
        final meta = <String>[];
        if (item.author.isNotEmpty) meta.add('@${item.author}');
        if (item.siteCategory != null && item.siteCategory!.isNotEmpty) {
          meta.add(item.siteCategory!);
        }
        if (item.tags.isNotEmpty) {
          meta.add(item.tags.map((t) => '#$t').join(' '));
        }
        if (meta.isNotEmpty) {
          buf.write(' · ${meta.join(' · ')}');
        }
        buf.writeln();
        if (item.note.trim().isNotEmpty) {
          for (final line in item.note.trim().split('\n')) {
            buf.writeln('  > $line');
          }
        }
      }
      buf.writeln();
    }
    return buf.toString();
  }

  /// 导出收藏 JSON 到本机（走统一的跨平台保存逻辑）。
  static Future<ShareOutcome> exportJsonToFile(
    List<CloudBookmarkItem> items,
  ) async {
    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final fileName = 'fluxdo_bookmarks_$stamp.json';
    final file = await ShareUtils.createOutboxFile(fileName);
    await file.writeAsString(encodeBookmarksJson(items));
    return ShareUtils.saveFile(XFile(file.path, name: fileName));
  }

  /// 导出 Markdown 书签清单到本机。
  static Future<ShareOutcome> exportMarkdownToFile(
    List<CloudBookmarkItem> items, {
    required String documentTitle,
    required String unsetCategoryLabel,
  }) async {
    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final fileName = 'fluxdo_bookmarks_$stamp.md';
    final file = await ShareUtils.createOutboxFile(fileName);
    final md = buildMarkdownCatalog(
      items,
      documentTitle: documentTitle,
      unsetCategoryLabel: unsetCategoryLabel,
    );
    await file.writeAsString(md);
    return ShareUtils.saveFile(XFile(file.path, name: fileName));
  }

  /// 导出单篇已保存的离线 Markdown 正文。
  static Future<ShareOutcome> exportArticleMarkdown({
    required String title,
    required String markdown,
  }) async {
    final sanitized = title
        .replaceAll(RegExp(r'[\\/:*?"<>|\r\n]'), '_')
        .trim();
    final shortName = sanitized.isEmpty
        ? 'article'
        : (sanitized.length > 60 ? sanitized.substring(0, 60) : sanitized);
    final fileName = '$shortName.md';
    final file = await ShareUtils.createOutboxFile(fileName);
    await file.writeAsString(markdown);
    return ShareUtils.saveFile(XFile(file.path, name: fileName));
  }

  /// 打开系统文件选择器挑选 JSON 备份并解析为条目列表；用户取消返回 null。
  static Future<List<CloudBookmarkItem>?> pickAndDecodeJsonFile() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['json'],
    );
    if (files.isEmpty) return null;
    final picked = files.first;
    final path = picked.path;
    if (path == null || path.isEmpty) {
      throw const FormatException('无法读取所选文件');
    }
    final content = await File(path).readAsString();
    return decodeBookmarksJson(content);
  }
}
