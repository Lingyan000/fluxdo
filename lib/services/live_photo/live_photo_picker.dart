import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'motion_photo.dart';

/// 选图时保留静态资源和配套短片，必须在图片压缩之前提取。
class PickedPhoto {
  const PickedPhoto({
    required this.path,
    required this.name,
    this.motionPath,
    this.ownershipToken,
    this.ownedDirectoryPath,
  });

  final String path;
  final String name;
  final String? motionPath;

  /// iOS 原生 PHPicker 导出的单项所有权令牌（用于原生按项释放与自动清理空批次目录）。
  final String? ownershipToken;

  /// 非 iOS 平台拆分 Motion Photo 时由本组件新建的专属临时目录路径。
  /// 普通图片直接返回原路径时始终为 null，绝不删除用户原文件。
  final String? ownedDirectoryPath;

  bool get hasOwnedTemp =>
      (ownershipToken != null && ownershipToken!.isNotEmpty) ||
      (ownedDirectoryPath != null && ownedDirectoryPath!.isNotEmpty);
}

/// 在选图流程与上传任务间转移临时产物所有权的一次性租约。
///
/// - 选图流程在 `finally` 调用 [LivePhotoPicker.releaseUnclaimed] 释放未入队项；
/// - 任务成功入队后调用 [markClaimed] 接管所有权，并在任务退场时调用 [release]；
/// - 释放严格幂等，多次调用只会触发一次实际清理。
class PickedPhotoLease {
  PickedPhotoLease(this.photo);

  final PickedPhoto photo;
  bool _claimed = false;
  bool _released = false;

  bool get isClaimed => _claimed;
  bool get isReleased => _released;

  /// 标记该项所有权已成功转交给上传任务。
  void markClaimed() {
    _claimed = true;
  }

  /// 供选图流程兜底：若尚未转交给上传任务，立即释放关联临时产物。
  Future<void> releaseIfUnclaimed() {
    if (_claimed) return Future<void>.value();
    return release();
  }

  /// 幂等释放该项持有的临时产物。
  Future<void> release() {
    if (_released) return Future<void>.value();
    _released = true;
    if (!photo.hasOwnedTemp) return Future<void>.value();
    return LivePhotoPicker.release(photo);
  }
}

abstract final class LivePhotoPicker {
  static const channel = MethodChannel('com.fluxdo/live_photo');
  static const _motionExportsFolder = 'live_photo_motion_exports';
  static const _motionDirPrefix = 'motion_photo_';

  /// 本 isolate 中由 [fromPath] 新建的专属 Motion Photo 临时目录登记表。
  /// 释放时仅认登记表内的目录，绝不误删外部目录或用户原文件。
  static final Set<String> _ownedMotionDirs = {};
  static const Duration _defaultLegacyGracePeriod = Duration(seconds: 5);
  static final RegExp _pidFolderPattern = RegExp(r'^motion_photo_p(\d+)_');
  static final String _isolateTag =
      '${identityHashCode(_ownedMotionDirs).toRadixString(16)}_'
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
  static int _nextMotionDirSeq = 0;
  static Future<void>? _staleMotionCleanupFuture;

  @visibleForTesting
  static bool? debugIsIOSOverride;

  @visibleForTesting
  static int Function() debugCurrentPidProvider = () => pid;

  @visibleForTesting
  static DateTime Function() debugNowProvider = DateTime.now;

  @visibleForTesting
  static Duration debugLegacyGracePeriod = _defaultLegacyGracePeriod;

  @visibleForTesting
  static void debugResetForTest() {
    debugIsIOSOverride = null;
    debugCurrentPidProvider = () => pid;
    debugNowProvider = DateTime.now;
    debugLegacyGracePeriod = _defaultLegacyGracePeriod;
    _ownedMotionDirs.clear();
    _staleMotionCleanupFuture = null;
  }

  /// 仅供单测模拟同进程不同 isolate 拥有各自独立的 `_ownedMotionDirs` 登记表。
  @visibleForTesting
  static Set<String> debugSwapOwnedMotionDirsForTest(Set<String> next) {
    final previous = Set<String>.from(_ownedMotionDirs);
    _ownedMotionDirs
      ..clear()
      ..addAll(next);
    _staleMotionCleanupFuture = null;
    return previous;
  }

  @visibleForTesting
  static Future<void> debugRunStaleMotionCleanupForTest() =>
      _runStaleMotionTempCleanup();

  static bool get _isIOS => debugIsIOSOverride ?? Platform.isIOS;

  static int? _parseOwnerPid(String folderName) {
    final match = _pidFolderPattern.firstMatch(folderName);
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }

  static bool _isProtectedMotionDir(String candidatePath) {
    final normalized = p.normalize(candidatePath);
    for (final active in _ownedMotionDirs) {
      if (p.equals(active, normalized)) return true;
    }
    return false;
  }

  /// 冷启清理上个进程遗留的非 iOS Motion Photo 临时目录（严格保护当前活跃租约与同进程其他 isolate）。
  static Future<void> cleanupStaleMotionTempDirs() {
    return _staleMotionCleanupFuture ??= _runStaleMotionTempCleanup();
  }

  static Future<void> _runStaleMotionTempCleanup() async {
    try {
      final scanStartedAt = debugNowProvider();
      final currentPid = debugCurrentPidProvider();
      final legacyCutoff = scanStartedAt.subtract(debugLegacyGracePeriod);
      final tempRoot = await getTemporaryDirectory();
      final exportsRoot = Directory(p.join(tempRoot.path, _motionExportsFolder));

      // 先完整枚举磁盘候选目录，再逐项复核本 isolate 登记表与同进程 PID 归属，
      // 防止枚举前后并发新建或其他 isolate 活跃目录被误删。
      final candidates = <Directory>[];
      Future<void> collectCandidates(Directory root) async {
        if (!await root.exists()) return;
        await for (final entity in root.list(followLinks: false)) {
          if (entity is! Directory) continue;
          final name = p.basename(entity.path);
          if (!name.startsWith(_motionDirPrefix)) continue;
          candidates.add(entity);
        }
      }

      await collectCandidates(exportsRoot);
      // 兼容清理旧版本直接建在 temporaryDirectory 下的遗留 motion_photo_* 目录。
      await collectCandidates(tempRoot);

      for (final dir in candidates) {
        if (_isProtectedMotionDir(dir.path)) continue;
        final name = p.basename(dir.path);
        final ownerPid = _parseOwnerPid(name);
        if (ownerPid != null) {
          // 当前存活进程内（含不同时间启动的其他引擎 / isolate）创建的目录无条件跳过绝不误删；
          // 仅清理非当前进程 PID 遗留的历史目录。
          if (ownerPid == currentPid) continue;
        } else {
          // 旧版无 PID 前缀的目录：仅当修改时间早于宽限期截止点时才清理。
          final stat = await dir.stat();
          if (stat.type != FileSystemEntityType.directory) continue;
          if (!stat.modified.isBefore(legacyCutoff)) {
            continue;
          }
        }
        if (_isProtectedMotionDir(dir.path)) continue;
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    } catch (_) {
      // 冷启清理失败不影响选图与上传主流程。
    }
  }

  static Future<List<PickedPhoto>> pickImages() async {
    if (_isIOS) {
      final items = await channel.invokeListMethod<dynamic>('pickImages');
      return [
        for (final item in items ?? const <dynamic>[])
          if (item is Map)
            PickedPhoto(
              path: item['path'] as String,
              name: item['name'] as String,
              motionPath: item['motionPath'] as String?,
              ownershipToken: item['token'] as String?,
            ),
      ];
    }
    await cleanupStaleMotionTempDirs();
    final images = await ImagePicker().pickMultiImage();
    final picked = <PickedPhoto>[];
    try {
      for (final image in images) {
        picked.add(await fromPath(image.path, image.name));
      }
      return picked;
    } catch (_) {
      await releaseAll(picked);
      rethrow;
    }
  }

  /// 支持保留了 XMP 和尾部视频的 JPEG Motion Photo；普通图片原样返回。
  static Future<PickedPhoto> fromPath(String path, String name) async {
    final file = File(path);
    final motion = await findMotionPhoto(file);
    if (motion == null) return PickedPhoto(path: path, name: name);
    await cleanupStaleMotionTempDirs();
    final tempRoot = await getTemporaryDirectory();
    final exportsRoot = Directory(p.join(tempRoot.path, _motionExportsFolder));
    await exportsRoot.create(recursive: true);
    final currentPid = debugCurrentPidProvider();
    final seq = ++_nextMotionDirSeq;
    final dir = await exportsRoot.createTemp(
      '${_motionDirPrefix}p${currentPid}_${_isolateTag}_${seq}_',
    );
    _ownedMotionDirs.add(dir.path);
    try {
      final still = File(p.join(dir.path, 'cover.jpg'));
      final video = File(p.join(dir.path, 'motion.mp4'));
      await file.openRead(0, motion.start).pipe(still.openWrite());
      await file.openRead(motion.start, motion.end).pipe(video.openWrite());
      return PickedPhoto(
        path: still.path,
        name: name,
        motionPath: video.path,
        ownedDirectoryPath: dir.path,
      );
    } catch (_) {
      _ownedMotionDirs.remove(dir.path);
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
      rethrow;
    }
  }

  /// 释放单张已选图片持有的专属临时导出产物；普通用户原文件不会被删除。
  static Future<void> release(PickedPhoto photo) => releaseAll([photo]);

  /// 批量释放一组已选图片持有的专属临时导出产物。
  static Future<void> releaseAll(Iterable<PickedPhoto> photos) async {
    final tokens = <String>{};
    final dirs = <String>{};
    for (final photo in photos) {
      final token = photo.ownershipToken;
      if (token != null && token.isNotEmpty) {
        tokens.add(token);
      }
      final dirPath = photo.ownedDirectoryPath;
      if (dirPath != null &&
          dirPath.isNotEmpty &&
          _ownedMotionDirs.remove(dirPath)) {
        dirs.add(dirPath);
      }
    }
    if (tokens.isNotEmpty && _isIOS) {
      try {
        await channel.invokeMethod<void>('releaseItems', tokens.toList());
      } on MissingPluginException {
        // 旧 runner 或测试环境未实现释放通道时静默忽略。
      } on PlatformException {
        // 清理失败不应影响编辑与上传主流程。
      }
    }
    for (final dirPath in dirs) {
      try {
        final dir = Directory(dirPath);
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      } catch (_) {
        // 清理失败不应打断主流程。
      }
    }
  }

  /// 批量释放选图流程中未被任何上传任务认领的临时产物。
  static Future<void> releaseUnclaimed(Iterable<PickedPhotoLease> leases) {
    final toRelease = <PickedPhoto>[];
    for (final lease in leases) {
      if (!lease.isClaimed && !lease.isReleased) {
        lease._released = true;
        if (lease.photo.hasOwnedTemp) {
          toRelease.add(lease.photo);
        }
      }
    }
    if (toRelease.isEmpty) return Future<void>.value();
    return releaseAll(toRelease);
  }
}
