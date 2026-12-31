import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_riverpod/legacy.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/download_item.dart';
import '../pages/download_list_page.dart';
import '../services/download_diagnostics.dart';
import '../services/download_service.dart';
import '../services/toast_service.dart';
import '../l10n/s.dart';
import 'theme_provider.dart'; // sharedPreferencesProvider

/// 下载记录状态管理
class DownloadNotifier extends StateNotifier<List<DownloadItem>> {
  static const String _storageKey = 'download_items';

  final SharedPreferences _prefs;
  final DownloadService _downloadService;

  /// 正在进行中的下载 CancelToken，key = item.id
  final Map<String, CancelToken> _cancelTokens = {};
  final Set<String> _retrying = {};

  /// Dio 的下载进度回调可能按网络分片高频触发。若每次都发布 Riverpod 状态，
  /// 下载页会反复重建整份列表，进度 Toast 也会在同一帧收到多次通知。
  final Map<String, int> _lastProgressPublishMicros = {};
  static const int _progressPublishIntervalMicros = 100000;

  DownloadNotifier(this._prefs, {DownloadService? downloadService})
    : _downloadService = downloadService ?? DownloadService.instance,
      super(_load(_prefs));

  /// 从 SharedPreferences 加载列表
  static List<DownloadItem> _load(SharedPreferences prefs) {
    final jsonStr = prefs.getString(_storageKey);
    if (jsonStr == null) return [];
    try {
      final list = jsonDecode(jsonStr) as List;
      return list
          .map((e) => DownloadItem.fromJson(e as Map<String, dynamic>))
          // 下载任务仅在当前进程运行。上次中断的文件可从下载列表重试。
          .map(
            (item) => item.status == DownloadItemStatus.downloading
                ? item.copyWith(status: DownloadItemStatus.failed)
                : item,
          )
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// 发起下载
  Future<void> startDownload({
    required String url,
    String? suggestedFilename,
    String? mimeType,
    int? contentLength,
  }) => _startDownload(
    url: url,
    suggestedFilename: suggestedFilename,
    mimeType: mimeType,
    contentLength: contentLength,
  );

  Future<void> _startDownload({
    required String url,
    String? suggestedFilename,
    String? mimeType,
    int? contentLength,
    String? replacingId,
  }) async {
    final diagnostics = DownloadDiagnostics(url);
    diagnostics.enter('start');
    // 快速解析初始文件名（不等待网络），立即反馈用户
    final initialFileName = DownloadService.resolveFileName(
      url,
      suggestedFilename: suggestedFilename,
    );

    // 获取下载目录，处理重名
    final Directory dir;
    DownloadReservation reservation;
    try {
      dir = await DownloadService.resolveDownloadDirectory(
        diagnostics: diagnostics,
      );
      // 等待目录期间用户可能已移除旧记录，不能重新创建任务。
      if (replacingId != null && !state.any((e) => e.id == replacingId)) return;
      diagnostics.enter('reserveFile');
      reservation = DownloadService.reserveAvailableDownload(
        directory: dir,
        fileName: initialFileName,
      );
    } catch (e, stackTrace) {
      diagnostics.failure(e, stackTrace);
      ToastService.showError(S.current.myBrowser_downloadFailed);
      return;
    }
    var savePath = reservation.savePath;
    // 实际文件名可能带编号（如 "file (1).pdf"）
    var actualFileName = p.basename(savePath);
    void updateDiagnosticPaths() {
      diagnostics.savePath = reservation.savePath;
      diagnostics.temporaryPath = reservation.temporaryPath;
    }

    updateDiagnosticPaths();

    var stamp = DateTime.now().microsecondsSinceEpoch;
    while (state.any((item) => item.id == stamp.toString())) {
      stamp++;
    }
    final id = stamp.toString();
    final item = DownloadItem(
      id: id,
      url: url,
      fileName: actualFileName,
      savePath: savePath,
      fileSize: contentLength ?? 0,
      createdAt: DateTime.now(),
      mimeType: mimeType,
    );

    // 列表一出现就允许取消，包括还在查文件名时。
    final cancelToken = CancelToken();
    _cancelTokens[id] = cancelToken;
    // 目录或预留文件失败时保留可重试的原记录。
    state = [
      item,
      for (final e in state)
        if (e.id != replacingId) e,
    ];
    _save();

    // 立即显示下载进度 Toast（不等待 HEAD 请求）
    final toastHandle = ToastService.showDownload(actualFileName);

    // 从文件名改进到实际下载均由同一个异常处理覆盖，避免中途失败遗留预留文件。
    try {
      // 没有建议文件名时，通过 HEAD 请求获取更准确的文件名（作为下载 loading 的一部分）
      if (suggestedFilename == null || suggestedFilename.isEmpty) {
        diagnostics.enter('fetchHeaders');
        final headerName = await _downloadService.fetchFileNameFromHeader(
          url,
          cancelToken: cancelToken,
          diagnostics: diagnostics,
        );
        if (cancelToken.cancelError case final error?) throw error;
        if (headerName != null && headerName.isNotEmpty) {
          final safeHeaderName = DownloadService.sanitizeFileName(headerName);
          if (safeHeaderName != null &&
              safeHeaderName != reservation.requestedFileName) {
            diagnostics.enter('reserveHeaderFile');
            final betterReservation = DownloadService.reserveAvailableDownload(
              directory: dir,
              fileName: safeHeaderName,
            );
            try {
              await reservation.release();
            } catch (_) {
              await betterReservation.release();
              rethrow;
            }
            reservation = betterReservation;
            if (cancelToken.cancelError case final error?) throw error;
            updateDiagnosticPaths();
            savePath = betterReservation.savePath;
            actualFileName = p.basename(savePath);
            _updateItem(id, fileName: actualFileName, savePath: savePath);
            toastHandle.updateFileName(actualFileName);
          }
        }
      }

      await _downloadService.download(
        url: url,
        reservation: reservation,
        cancelToken: cancelToken,
        onCommitting: () => _cancelTokens.remove(id),
        diagnostics: diagnostics,
        onProgress: (received, total) {
          if (cancelToken.isCancelled) return;
          diagnostics.receivedBytes = received;
          diagnostics.totalBytes = total;
          final progress = total > 0 ? received / total : -1.0;
          final now = DateTime.now().microsecondsSinceEpoch;
          final last = _lastProgressPublishMicros[id];
          if (last != null &&
              now - last < _progressPublishIntervalMicros &&
              progress < 1.0) {
            return;
          }
          _lastProgressPublishMicros[id] = now;
          toastHandle.updateProgress(progress);
          _updateItem(
            id,
            progress: total > 0 ? received / total : 0.0,
            fileSize: total > 0 ? total : null,
          );
        },
      );
      diagnostics.enter('completed');
      _updateItem(id, status: DownloadItemStatus.completed, progress: 1.0);
      // 进度 Toast 原位变成完成提示，带"查看"按钮跳转下载列表
      toastHandle.complete(
        S.current.myBrowser_downloadComplete,
        duration: const Duration(seconds: 5),
        actionLabel: S.current.myBrowser_viewDownload,
        onAction: () => DownloadListPage.navigateTo(highlightItemId: id),
      );
    } catch (e, stackTrace) {
      await _releaseQuietly(reservation, diagnostics);
      if (cancelToken.isCancelled) {
        // 取消和移除已即时更新列表，不能把已经重试或移除的任务写回。
        toastHandle.dismiss();
        diagnostics.enter('cancelled');
      } else {
        diagnostics.failure(e, stackTrace);
        _updateItem(id, status: DownloadItemStatus.failed);
        // 原位变色，避免退场动画期间又插入一条导致同屏两条
        toastHandle.complete(
          S.current.myBrowser_downloadFailed,
          type: ToastType.error,
        );
      }
    } finally {
      _cancelTokens.remove(id);
      _lastProgressPublishMicros.remove(id);
    }
  }

  Future<void> _releaseQuietly(
    DownloadReservation reservation,
    DownloadDiagnostics diagnostics,
  ) async {
    try {
      await reservation.release();
    } catch (e, stackTrace) {
      diagnostics.failure(e, stackTrace, fatal: false, atStage: 'cleanup');
    }
  }

  /// 重试下载
  Future<void> retry(DownloadItem item) async {
    if (!state.any(
      (e) =>
          e.id == item.id &&
          (e.status == DownloadItemStatus.failed ||
              e.status == DownloadItemStatus.cancelled),
    )) {
      return;
    }
    if (!_retrying.add(item.id)) return;
    try {
      await _startDownload(
        url: item.url,
        suggestedFilename: item.fileName,
        mimeType: item.mimeType,
        replacingId: item.id,
      );
    } finally {
      _retrying.remove(item.id);
    }
  }

  /// 取消下载
  void cancel(String id) {
    final token = _cancelTokens.remove(id);
    if (token == null) return;
    token.cancel();
    _updateItem(id, status: DownloadItemStatus.cancelled);
  }

  /// 删除记录（同时删除本地文件）
  void removeById(String id) {
    final item = state.where((e) => e.id == id).singleOrNull;
    if (item == null) return;
    // 失败任务的预留路径可能已被新下载复用。临时文件交给下载任务清理。
    if (item.status == DownloadItemStatus.completed &&
        !_deleteSavedFile(item)) {
      ToastService.showError(S.current.myBrowser_downloadDeleteFailed);
      return;
    }
    _cancelTokens[id]?.cancel();
    _cancelTokens.remove(id);
    state = state.where((e) => e.id != id).toList();
    _save();
  }

  /// 删除记录对应的下载文件（下载始终落在应用目录里，是真实路径）。
  bool _deleteSavedFile(DownloadItem item) {
    try {
      File(item.savePath).deleteSync();
      return true;
    } on PathNotFoundException {
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// 只删除用户确认过的文件。确认框打开后完成的任务保留。
  void clearCompleted(Set<String> confirmedIds) {
    final removed = <DownloadItem>{};
    var failed = false;
    for (final item in state) {
      if (item.status == DownloadItemStatus.completed &&
          confirmedIds.contains(item.id)) {
        if (_deleteSavedFile(item)) {
          removed.add(item);
        } else {
          failed = true;
        }
      }
    }
    if (failed) {
      ToastService.showError(S.current.myBrowser_downloadDeleteFailed);
    }
    if (removed.isEmpty) return;
    state = state.where((e) => !removed.contains(e)).toList();
    _save();
  }

  void _updateItem(
    String id, {
    String? fileName,
    String? savePath,
    DownloadItemStatus? status,
    double? progress,
    int? fileSize,
  }) {
    state = [
      for (final item in state)
        if (item.id == id)
          item.copyWith(
            fileName: fileName,
            savePath: savePath,
            status: status,
            progress: progress,
            fileSize: fileSize,
          )
        else
          item,
    ];
    // 只在状态变更或文件名更新时持久化，避免进度更新频繁写入
    if (status != null || fileName != null) _save();
  }

  /// 持久化到 SharedPreferences
  void _save() {
    final jsonStr = jsonEncode(state.map((e) => e.toJson()).toList());
    _prefs.setString(_storageKey, jsonStr);
  }
}

final downloadProvider =
    StateNotifierProvider<DownloadNotifier, List<DownloadItem>>((ref) {
      final prefs = ref.watch(sharedPreferencesProvider);
      return DownloadNotifier(prefs);
    });
