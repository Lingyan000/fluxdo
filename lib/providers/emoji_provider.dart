import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../models/emoji.dart';
import '../services/discourse/discourse_service.dart';
import 'core_providers.dart';

/// 仅测试用：覆盖快照落盘目录，避免依赖宿主平台 path_provider。
@visibleForTesting
Future<Directory> Function()? debugEmojiSnapshotDirectoryResolver;

/// 仅测试用：在快照写入独立临时文件后、进入串行原子提交点前触发钩子（可挂起旧写入验证代次保护）。
@visibleForTesting
Future<void> Function(int generation)? debugBeforeEmojiSnapshotCommit;

/// 仅测试用：计算快照内容的 SHA-256 摘要。
@visibleForTesting
String computeEmojiSnapshotDigestForTest(String content) =>
    _computeEmojiJsonDigest(content);

class _DecodedEmojiSnapshot {
  const _DecodedEmojiSnapshot({required this.groups, required this.digest});

  final Map<String, List<Emoji>> groups;
  final String digest;
}

class _FreshEmojiInput {
  const _FreshEmojiInput({required this.raw, this.previousDigest});

  final Map<String, dynamic> raw;
  final String? previousDigest;
}

class _PreparedFreshEmoji {
  const _PreparedFreshEmoji({
    required this.changed,
    required this.digest,
    this.encodedJson,
    this.groups,
  });

  final bool changed;
  final String digest;
  final String? encodedJson;
  final Map<String, List<Emoji>>? groups;
}

String _computeEmojiJsonDigest(String content) =>
    sha256.convert(utf8.encode(content)).toString();

/// 后台 Isolate 解析快照并计算摘要，主线程无需保留数百 KB 原始 JSON 字符串。
_DecodedEmojiSnapshot _decodeEmojiSnapshot(String snapshotJson) {
  final decoded = jsonDecode(snapshotJson) as Map<String, dynamic>;
  final groups = parseEmojiGroups(decoded);
  final digest = _computeEmojiJsonDigest(snapshotJson);
  return _DecodedEmojiSnapshot(groups: groups, digest: digest);
}

/// 后台 Isolate 编码最新数据并以 SHA-256 摘要判断变化，无变化时跳过模型解析与回传。
_PreparedFreshEmoji _prepareFreshEmojiUpdate(_FreshEmojiInput input) {
  final encoded = jsonEncode(input.raw);
  final digest = _computeEmojiJsonDigest(encoded);
  if (input.previousDigest != null && digest == input.previousDigest) {
    return _PreparedFreshEmoji(changed: false, digest: digest);
  }
  final groups = parseEmojiGroups(input.raw);
  return _PreparedFreshEmoji(
    changed: true,
    digest: digest,
    encodedJson: encoded,
    groups: groups,
  );
}

/// 表情列表 Provider —— SWR(stale-while-revalidate)快照。
///
/// 旧形态(FutureProvider 直等网络)是表情面板"打开先转一整圈
/// LoadingSpinner"的来源:/emojis.json 两千多条、几百 KB,走主 API
/// dio(并发 3 + 限速)还要和话题请求抢队列。
///
/// 现形态:
/// 1. 有磁盘快照 → 后台 Isolate 反序列化并计算摘要,**立即 emit**(面板 0ms 出结构);
/// 2. 后台拉最新 → 后台 Isolate 编码并以摘要比对,**有变化才落盘 + 再 emit**(面板原地
///    刷新,当场生效;无变化零重建);
/// 3. 无快照(首装)→ 等网络并在后台 Isolate 编解码,单次 emit;网络失败且无
///    快照才进 error 态。
final emojiGroupsProvider =
    StreamProvider<Map<String, List<Emoji>>>((ref) async* {
  final service = ref.watch(discourseServiceProvider);
  final writeGeneration = _EmojiSnapshotStore.beginGeneration();
  var hasEmitted = false;
  ref.onDispose(() {
    // 尚未产值即被释放的加载任务立即作废其写盘代次，阻止迟到写入落盘。
    if (!hasEmitted) {
      _EmojiSnapshotStore.invalidateGeneration(writeGeneration);
    }
  });

  String? snapshotDigest;
  {
    final snapshotJson = await _EmojiSnapshotStore.load();
    if (!ref.mounted) return;
    if (snapshotJson != null) {
      _DecodedEmojiSnapshot? decoded;
      try {
        decoded = await compute(_decodeEmojiSnapshot, snapshotJson);
      } catch (e) {
        debugPrint('[EmojiProvider] 快照解析失败,回退网络: $e');
      }
      if (!ref.mounted) return;
      if (decoded != null && decoded.groups.isNotEmpty) {
        snapshotDigest = decoded.digest;
        hasEmitted = true;
        yield decoded.groups;
      }
    }
  }

  if (snapshotDigest != null) {
    // 后台刷新:失败静默(快照已在展示,不打扰)。
    try {
      final fresh = await service.getEmojisRaw();
      if (!ref.mounted) return;
      final prepared = await compute(
        _prepareFreshEmojiUpdate,
        _FreshEmojiInput(raw: fresh, previousDigest: snapshotDigest),
      );
      if (!ref.mounted) return;
      if (prepared.changed && prepared.groups != null) {
        if (prepared.encodedJson != null) {
          await _EmojiSnapshotStore.save(
            prepared.encodedJson!,
            generation: writeGeneration,
          );
        }
        if (!ref.mounted) return;
        hasEmitted = true;
        yield prepared.groups!;
      }
    } catch (e) {
      debugPrint('[EmojiProvider] 后台刷新失败(快照兜底): $e');
    }
    return;
  }

  // 无快照:等网络(首装唯一一次),成功即落盘。
  final fresh = await service.getEmojisRaw();
  if (!ref.mounted) return;
  final prepared = await compute(
    _prepareFreshEmojiUpdate,
    _FreshEmojiInput(raw: fresh),
  );
  if (!ref.mounted) return;
  hasEmitted = true;
  if (prepared.encodedJson != null) {
    unawaited(
      _EmojiSnapshotStore.save(
        prepared.encodedJson!,
        generation: writeGeneration,
      ),
    );
  }
  yield prepared.groups ?? const {};
});

/// /emojis.json 的磁盘快照(ApplicationSupport 下单文件)。
/// 使用代次 + 独立临时文件 + 串行提交点，防止并发/过期写入互相覆盖或残留临时文件。
class _EmojiSnapshotStore {
  static int _latestGeneration = 0;
  static int _tempFileSeq = 0;
  static Future<void> _commitSerial = Future<void>.value();

  static int beginGeneration() => ++_latestGeneration;

  static void invalidateGeneration(int generation) {
    if (_latestGeneration == generation) {
      _latestGeneration++;
    }
  }

  static Future<File> _file() async {
    final resolver = debugEmojiSnapshotDirectoryResolver;
    final dir = resolver != null
        ? await resolver()
        : await getApplicationSupportDirectory();
    return File('${dir.path}/emoji_groups_snapshot.json');
  }

  static Future<String?> load() async {
    try {
      final file = await _file();
      final content = await file.readAsString();
      return content.isEmpty ? null : content;
    } catch (_) {
      return null; // 不存在/读失败都视为无快照
    }
  }

  static Future<void> _deleteTempQuietly(File tmp) async {
    try {
      if (await tmp.exists()) {
        await tmp.delete();
      }
    } catch (_) {}
  }

  static Future<void> save(String json, {required int generation}) async {
    if (generation != _latestGeneration) return;
    File? tmp;
    var committed = false;
    try {
      final file = await _file();
      if (generation != _latestGeneration) return;
      final seq = ++_tempFileSeq;
      final uniqueTmp = File('${file.path}.g$generation.$seq.tmp');
      tmp = uniqueTmp;
      await uniqueTmp.writeAsString(json, flush: true);

      final beforeCommit = debugBeforeEmojiSnapshotCommit;
      if (beforeCommit != null) {
        await beforeCommit(generation);
      }

      final commitTask = _commitSerial.then((_) async {
        if (generation != _latestGeneration) {
          await _deleteTempQuietly(uniqueTmp);
          return;
        }
        await uniqueTmp.rename(file.path);
        committed = true;
      });
      _commitSerial = commitTask.then<void>((_) {}, onError: (_) {});
      await commitTask;
    } catch (e) {
      debugPrint('[EmojiProvider] 快照落盘失败: $e');
    } finally {
      if (!committed && tmp != null) {
        await _deleteTempQuietly(tmp);
      }
    }
  }
}
