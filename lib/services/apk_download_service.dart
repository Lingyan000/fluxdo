import 'package:dio/dio.dart';
import 'package:ota_update/ota_update.dart';

import '../l10n/s.dart';
import 'update_service.dart';

/// APK 下载状态
enum ApkDownloadStatus {
  idle,
  downloading,
  verifying,
  installing,
  completed,
  error,
}

/// APK 下载进度
class ApkDownloadProgress {
  final ApkDownloadStatus status;
  final int progress; // 0-100
  final String? error;

  ApkDownloadProgress({required this.status, this.progress = 0, this.error});
}

/// APK 下载安装服务
class ApkDownloadService {
  static final RegExp _sha256Pattern = RegExp(r'^[a-fA-F0-9]{64}$');

  final Dio _dio;
  bool _cancelled = false;
  OtaUpdate? _activeUpdate;

  ApkDownloadService({Dio? dio}) : _dio = dio ?? Dio();

  /// 下载并安装 APK
  ///
  /// [usePackageInstaller] 为 true 时优先使用 Android 12+ 安装会话（异常或被系统拦截时
  /// 原生侧自动回退系统安装器）；为 false 时直接交由标准系统安装器处理。
  Stream<ApkDownloadProgress> downloadAndInstall(
    ApkAsset asset, {
    bool usePackageInstaller = true,
  }) async* {
    _cancelled = false;

    // 应用用户配置的 GitHub 反代前缀（未配置时保持直连）
    final githubProxy = await UpdateService.getGithubProxy();
    final downloadUrl = UpdateService.applyGithubProxy(
      asset.downloadUrl,
      githubProxy,
    );

    // 阶段 1：优先使用 Release API 自带的 SHA256 digest，缺失时再请求 .sha256 文件
    String? expectedSha256 = _normalizeSha256(asset.sha256);
    if (expectedSha256 == null && asset.sha256Url != null) {
      yield ApkDownloadProgress(
        status: ApkDownloadStatus.verifying,
        progress: 0,
      );

      try {
        expectedSha256 = _normalizeSha256(
          await _fetchSha256Checksum(
            UpdateService.applyGithubProxy(asset.sha256Url!, githubProxy),
          ),
        );
      } catch (e) {
        // SHA256 获取失败不影响下载
      }
    }

    if (_cancelled) return;

    // 阶段 2：使用 ota_update 下载并安装 APK
    yield ApkDownloadProgress(
      status: ApkDownloadStatus.downloading,
      progress: 0,
    );

    final update = OtaUpdate();
    _activeUpdate = update;
    try {
      final otaEvent = update.execute(
        downloadUrl,
        destinationFilename: asset.name,
        sha256checksum: expectedSha256,
        // Android 12+ 尝试免确认自更新；系统要求确认或失败时回退标准安装器。
        usePackageInstaller: usePackageInstaller,
        confirmationNotificationText: S.current.update_notification_ready,
      );

      await for (final event in otaEvent) {
        if (_cancelled) {
          return;
        }

        switch (event.status) {
          case OtaStatus.DOWNLOADING:
            final progress = int.tryParse(event.value ?? '0') ?? 0;
            yield ApkDownloadProgress(
              status: ApkDownloadStatus.downloading,
              progress: progress,
            );
            break;

          case OtaStatus.INSTALLING:
            yield ApkDownloadProgress(
              status: ApkDownloadStatus.installing,
              progress: 100,
            );
            break;

          case OtaStatus.ALREADY_RUNNING_ERROR:
            yield ApkDownloadProgress(
              status: ApkDownloadStatus.error,
              error: S.current.download_alreadyInProgress,
            );
            break;

          case OtaStatus.PERMISSION_NOT_GRANTED_ERROR:
            yield ApkDownloadProgress(
              status: ApkDownloadStatus.error,
              error: S.current.download_noInstallPermission,
            );
            break;

          case OtaStatus.INTERNAL_ERROR:
            yield ApkDownloadProgress(
              status: ApkDownloadStatus.error,
              error: event.value ?? S.current.download_internalError,
            );
            break;

          case OtaStatus.DOWNLOAD_ERROR:
            yield ApkDownloadProgress(
              status: ApkDownloadStatus.error,
              error: S.current.download_failedWithError(
                event.value ?? S.current.error_unknown,
              ),
            );
            break;

          case OtaStatus.CHECKSUM_ERROR:
            yield ApkDownloadProgress(
              status: ApkDownloadStatus.error,
              error: S.current.download_checksumFailed,
            );
            break;

          case OtaStatus.INSTALLATION_DONE:
            yield ApkDownloadProgress(
              status: ApkDownloadStatus.completed,
              progress: 100,
            );
            break;

          case OtaStatus.INSTALLATION_ERROR:
            yield ApkDownloadProgress(
              status: ApkDownloadStatus.error,
              error: S.current.download_installFailed(
                event.value ?? S.current.error_unknown,
              ),
            );
            break;

          case OtaStatus.CANCELED:
            // 用户取消，不需要额外处理
            return;
        }
      }
    } catch (e) {
      yield ApkDownloadProgress(
        status: ApkDownloadStatus.error,
        error: S.current.download_failed('$e'),
      );
    } finally {
      if (identical(_activeUpdate, update)) _activeUpdate = null;
    }
  }

  static String? _normalizeSha256(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (!_sha256Pattern.hasMatch(trimmed)) return null;
    return trimmed.toLowerCase();
  }

  /// 获取 SHA256 校验和
  Future<String?> _fetchSha256Checksum(String url) async {
    try {
      final response = await _dio.get<String>(url);
      if (response.statusCode == 200 && response.data != null) {
        // SHA256 文件格式通常为："hash  filename" 或仅 "hash"
        final content = response.data!.trim();
        final parts = content.split(RegExp(r'\s+'));
        return parts.first;
      }
    } catch (e) {
      // 忽略获取 SHA256 失败
    }
    return null;
  }

  /// 取消下载
  Future<void> cancelDownload() async {
    _cancelled = true;
    await _activeUpdate?.cancel();
  }
}
