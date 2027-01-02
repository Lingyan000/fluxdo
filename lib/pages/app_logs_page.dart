import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:cross_file/cross_file.dart';
import 'package:path/path.dart' as p;

import '../services/app_error_handler.dart';
import '../utils/share_utils.dart';
import '../services/discourse/discourse_service.dart';
import '../services/log/logger_utils.dart';
import '../services/network/adapters/platform_adapter.dart';
import '../services/toast_service.dart';

import 'package:common_ui/common_ui.dart';

import '../widgets/post/reply_sheet.dart';
import '../l10n/s.dart';
import '../widgets/settings/settings_presentation.dart';
import '../utils/dialog_utils.dart';
import '../utils/time_utils.dart';
import '../theme/app_colors.dart';

/// 日志类型筛选（公开供调试工具等入口预设初始筛选）
enum LogTypeFilter {
  all,
  general,
  request,
  lifecycle,
  cookie,
  network,
  cfChallenge,
  auth;

  /// 条目 type 字段是否匹配该筛选
  bool matches(String type) {
    return switch (this) {
      LogTypeFilter.all => true,
      LogTypeFilter.general => type == 'general',
      LogTypeFilter.request => type == 'request',
      LogTypeFilter.lifecycle => type == 'lifecycle',
      LogTypeFilter.cookie => type == 'cookie_trace' || type == 'cookie_engine',
      LogTypeFilter.network => type == 'network',
      LogTypeFilter.cfChallenge => type == 'cf_challenge',
      LogTypeFilter.auth => type == 'auth',
    };
  }
}

/// 日志级别筛选
enum _LogLevelFilter {
  all,
  error,
  warning,
  info,
  debug;

  bool matches(String level) {
    if (this == _LogLevelFilter.all) return true;
    return level == name;
  }
}

/// 详情对话框中已专门渲染过的字段，剩余字段进「附加字段」区域
const Set<String> _knownEntryKeys = {
  'timestamp',
  'level',
  'type',
  'message',
  'tag',
  'error',
  'errorType',
  'stackTrace',
  'appVersion',
  'customParameters',
  'method',
  'url',
  'statusCode',
  'duration',
  'networkAdapter',
  'event',
  'username',
  'reason',
};

/// 应用日志查看页面
class AppLogsPage extends StatefulWidget {
  const AppLogsPage({
    super.key,
    this.initialType = LogTypeFilter.all,
    this.pluginId,
    this.pluginName,
    this.readEntries = LoggerUtils.readLogEntries,
  });

  final String? pluginId;
  final String? pluginName;
  final Future<List<Map<String, dynamic>>> Function({String? pluginId})
  readEntries;

  /// 初始类型筛选（调试工具入口跳转时预设）
  final LogTypeFilter initialType;

  @override
  State<AppLogsPage> createState() => _AppLogsPageState();
}

class _AppLogsPageState extends State<AppLogsPage> {
  static const _levelWidth = 3.0;
  static const _rowStart = 14.0;
  static const _rowEnd = 16.0;

  List<Map<String, dynamic>> _entries = [];
  List<Map<String, dynamic>> _filtered = [];
  final _localTimes = Map<Map<String, dynamic>, DateTime?>.identity();
  int _loadVersion = 0;
  int _filterVersion = 0;
  bool _loading = true;

  late LogTypeFilter _typeFilter = widget.initialType;
  _LogLevelFilter _levelFilter = _LogLevelFilter.all;
  String _emitterFilter = '';

  bool _searching = false;
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadLogs();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadLogs() async {
    final version = ++_loadVersion;
    if (!_loading && _entries.isEmpty) setState(() => _loading = true);
    final entries = await widget.readEntries(pluginId: widget.pluginId);
    if (!mounted || version != _loadVersion) return;
    _entries = entries;
    _localTimes.clear();
    _loading = false;
    await _applyFilters();
  }

  Future<void> _applyFilters() async {
    final version = ++_filterVersion;
    final query = _searchController.text.trim().toLowerCase();
    final entries = _entries;
    if (query.isEmpty &&
        _levelFilter == _LogLevelFilter.all &&
        _typeFilter == LogTypeFilter.all &&
        _emitterFilter.isEmpty) {
      setState(() => _filtered = entries);
      return;
    }

    // 大量日志分段扫描，输入变化或刷新后放弃旧结果。小列表同步完成。
    final slice = Stopwatch()..start();
    final matches = <Map<String, dynamic>>[];
    for (var i = 0; i < entries.length; i++) {
      if (i % 64 == 0 && slice.elapsedMicroseconds >= 2000) {
        await Future<void>.delayed(Duration.zero);
        if (!mounted || version != _filterVersion) return;
        slice.reset();
      }
      final entry = entries[i];
      if (!_levelFilter.matches(entry['level']?.toString() ?? 'error')) continue;
      if (!_typeFilter.matches(entry['type']?.toString() ?? 'general')) continue;
      if (_emitterFilter.isNotEmpty && entry['emitter'] != _emitterFilter) {
        continue;
      }
      if (query.isNotEmpty && !_matchesQuery(entry, query)) continue;
      matches.add(entry);
    }
    setState(() => _filtered = matches);
  }

  static bool _matchesQuery(Map<String, dynamic> entry, String query) {
    for (final key in const [
      'message',
      'tag',
      'url',
      'error',
      'errorType',
      'event',
      'name',
      'pluginId',
      'pluginVersion',
      'runtimeId',
      'surfaceId',
      'traceId',
      'emitter',
    ]) {
      final value = entry[key];
      if (value != null && value.toString().toLowerCase().contains(query)) {
        return true;
      }
    }
    return false;
  }

  Future<void> _copyDeviceInfo() async {
    final text = await LoggerUtils.getDeviceInfoText();
    await Clipboard.setData(ClipboardData(text: text));
    ToastService.showSuccess(S.current.common_copiedToClipboard);
  }

  Future<void> _copyAll() async {
    final content = await LoggerUtils.readLogContent(pluginId: widget.pluginId);
    if (content.trim().isEmpty) {
      ToastService.showInfo(S.current.appLogs_noLogs);
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: content));
      ToastService.showSuccess(S.current.common_copiedToClipboard);
    } on PlatformException {
      // 日志超过 Binder 事务上限(~1MB)无法复制,回退到保存文件
      // (保存五端都可用,分享在 Linux 上不支持文件)
      await _saveLog(fullHistory: true);
    }
  }

  Future<bool?> _selectExportScope() => showAppDialog<bool>(
    context: context,
    builder: (dialogContext) => FluxChoiceDialog(
      title: Text(dialogContext.l10n.appLogs_exportScopeTitle),
      action: FluxButton(
        variant: FluxButtonVariant.tonal,
        onPressed: () => Navigator.of(dialogContext).pop(),
        child: Text(dialogContext.l10n.common_cancel),
      ),
      children: [
        FluxListRow(
          contentPadding: const EdgeInsets.symmetric(horizontal: 24),
          title: Text(dialogContext.l10n.appLogs_exportAll),
          subtitle: Text(dialogContext.l10n.appLogs_exportAllDescription),
          onTap: () => Navigator.of(dialogContext).pop(true),
        ),
        FluxListRow(
          contentPadding: const EdgeInsets.symmetric(horizontal: 24),
          title: Text(dialogContext.l10n.appLogs_exportCurrent),
          subtitle: Text(dialogContext.l10n.appLogs_exportCurrentDescription),
          onTap: () => Navigator.of(dialogContext).pop(false),
        ),
      ],
    ),
  );

  Future<void> _shareLog() async {
    final fullHistory = await _selectExportScope();
    if (fullHistory == null || !mounted) return;
    final path = await LoggerUtils.getShareFilePath(
      fullHistory: fullHistory,
      pluginId: widget.pluginId,
    );
    if (!mounted) return;
    await ShareUtils.shareFile(
      XFile(path),
      subject: S.current.appLogs_shareSubject,
    );
  }

  Future<void> _saveLog({bool? fullHistory}) async {
    fullHistory ??= await _selectExportScope();
    if (fullHistory == null || !mounted) return;
    final String path;
    try {
      path = await LoggerUtils.getShareFilePath(
        fullHistory: fullHistory,
        pluginId: widget.pluginId,
      );
    } catch (_) {
      // 生成阶段的异常由 LoggerUtils 记录，保存面板尚未打开。
      ToastService.showError(S.current.share_saveFailed);
      return;
    }
    if (!mounted) return;
    final outcome = await ShareUtils.saveFile(XFile(path));
    if (outcome.shared) {
      final name = outcome.displayName ?? p.basename(path);
      ToastService.showSuccess(S.current.export_savedAs(name));
    }
  }

  Future<void> _clearLogs() async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => FluxAlertDialog(
        title: Text(context.l10n.appLogs_clearTitle),
        content: Text(widget.pluginId == null
            ? context.l10n.appLogs_clearContent
            : context.l10n.metaverse_clearPluginLogs(widget.pluginName ?? widget.pluginId!)),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.common_cancel),
          ),
          FluxButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.common_delete),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await LoggerUtils.clearLogs(pluginId: widget.pluginId);
      if (!mounted) return;
      await _loadLogs();
      ToastService.showSuccess(S.current.appLogs_logsCleared);
    }
  }

  /// 打开私信界面，预填设备信息、所选范围的日志摘要和附件。
  Future<void> _sendFeedback() async {
    final fullHistory = await _selectExportScope();
    if (fullHistory == null || !mounted) return;
    try {
      // 摘要与附件使用同一份导出，避免选择本次启动后仍夹带历史摘要。
      final logPath = await LoggerUtils.getShareFilePath(
        fullHistory: fullHistory,
        pluginId: widget.pluginId,
      );
      if (!mounted) return;
      final deviceInfoFuture = LoggerUtils.getDeviceInfoText();
      final logContentFuture = File(logPath).readAsString();
      final uploadFuture = _uploadLogFile(logPath);
      final deviceInfo = await deviceInfoFuture;
      final logContent = await logContentFuture;
      final attachmentMarkdown = await uploadFuture;

      if (!mounted) return;

      final buf = StringBuffer()
        ..writeln('## 设备信息')
        ..writeln('```')
        ..writeln(deviceInfo)
        ..writeln('```')
        ..writeln();

      // 所选范围的日志附件
      if (attachmentMarkdown != null) {
        final scopeTitle = fullHistory
            ? S.current.appLogs_exportAll
            : S.current.appLogs_exportCurrent;
        buf
          ..writeln('## $scopeTitle')
          ..writeln(attachmentMarkdown)
          ..writeln();
      }

      // 行内日志摘要（截断避免超长）
      buf.writeln('## 日志摘要');
      buf.writeln('```');
      const maxLogLength = 30000;
      if (logContent.length > maxLogLength) {
        buf.writeln('... (已截断，仅保留最近日志)');
        buf.writeln(logContent.substring(logContent.length - maxLogLength));
      } else {
        buf.writeln(logContent.isEmpty ? '(无日志)' : logContent);
      }
      buf.writeln('```');

      showReplySheet(
        context: context,
        targetUsername: 'pyteng',
        initialTitle: S.current.appLogs_feedbackTitle,
        initialContent: buf.toString(),
      );
    } on DioException catch (_) {
      // 网络错误已由 ErrorInterceptor 处理
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
    }
  }

  /// 上传已生成的日志文件（.txt），返回附件 markdown；失败返回 null。
  Future<String?> _uploadLogFile(String jsonlPath) async {
    try {
      // 复制为 .txt，避免 .jsonl 不在服务器 authorized_extensions 中
      final txtPath = jsonlPath.replaceAll('.jsonl', '.txt');
      await File(jsonlPath).copy(txtPath);
      final result = await DiscourseService().uploadFile(txtPath);
      return result.toAutoMarkdown();
    } catch (e) {
      debugPrint('[AppLogsPage] 上传日志文件失败: $e');
      return null;
    }
  }

  /// 级别色条：只强调 error/warning，普通行透明占位——错误才跳得出来
  Color _levelBarColor(BuildContext context, Map<String, dynamic> entry) {
    final scheme = FluxTheme.of(context).colorScheme;
    final level = entry['level']?.toString() ?? 'error';
    final statusCode = entry['statusCode'];
    if (level == 'error' || (statusCode is int && statusCode >= 400)) {
      return scheme.error;
    }
    if (level == 'warning') return context.appColors.orange;
    return FluxSwatches.transparent;
  }

  /// 获取卡片标题
  String _getTitle(Map<String, dynamic> entry) {
    final type = entry['type']?.toString() ?? 'general';
    if (type == 'request') {
      final method = entry['method']?.toString() ?? '';
      final url = entry['url']?.toString() ?? '';
      // 只显示路径部分
      final uri = Uri.tryParse(url);
      final path = uri?.path ?? url;
      return '$method $path';
    }

    if (type == 'lifecycle') {
      return entry['message']?.toString() ?? S.current.appLogs_lifecycleEvent;
    }

    final tag = entry['tag']?.toString();
    final errorType = entry['errorType']?.toString();
    final message = entry['message']?.toString() ?? S.current.error_unknown;

    if (tag != null && errorType != null) {
      return '[$tag] $errorType';
    }
    if (errorType != null && entry['level'] == 'error') {
      return errorType;
    }
    if (tag != null) {
      return '[$tag] $message';
    }
    return message;
  }

  /// 获取卡片副标题
  String _getSubtitle(Map<String, dynamic> entry) {
    final type = entry['type']?.toString() ?? 'general';
    if (type == 'request') {
      final statusCode = entry['statusCode'];
      final duration = entry['duration'];
      final adapter = _getRequestAdapterLabel(entry);
      final parts = <String>[];
      if (statusCode != null) parts.add('$statusCode');
      if (duration != null) parts.add('${duration}ms');
      if (adapter != null) parts.add(adapter);
      return parts.join(' · ');
    }

    if (type == 'lifecycle') {
      final parts = <String>[];
      final username = entry['username']?.toString();
      final reason = entry['reason']?.toString();
      if (username != null) parts.add('${S.current.appLogs_user}: $username');
      if (reason != null) parts.add(reason);
      return parts.join(' · ');
    }

    final level = entry['level']?.toString() ?? 'error';
    if (level == 'error') {
      return entry['error']?.toString() ?? S.current.error_unknown;
    }
    return entry['message']?.toString() ?? '';
  }

  void _showDetail(Map<String, dynamic> entry) {
    final type = entry['type']?.toString() ?? 'general';
    if (type == 'request') {
      _showRequestDetail(entry);
    } else if (type == 'lifecycle') {
      _showLifecycleDetail(entry);
    } else {
      _showGeneralDetail(entry);
    }
  }

  /// 提取详情对话框中未专门渲染的附加字段
  static Map<String, String> _extraFields(Map<String, dynamic> entry) {
    final extras = <String, String>{};
    for (final e in entry.entries) {
      if (_knownEntryKeys.contains(e.key)) continue;
      final value = e.value;
      if (value == null) continue;
      extras[e.key] = value.toString();
    }
    return extras;
  }

  void _showLifecycleDetail(Map<String, dynamic> entry) {
    final timestamp = entry['timestamp']?.toString() ?? '';
    final event = entry['event']?.toString() ?? '';
    final message = entry['message']?.toString() ?? '';
    final username = entry['username']?.toString();
    final reason = entry['reason']?.toString();
    final appVersion = entry['appVersion']?.toString();

    final eventLabel = switch (event) {
      'app_start' => S.current.appLogs_appStart,
      'login' => S.current.appLogs_userLogin,
      'logout_active' => S.current.appLogs_logoutActive,
      'logout_passive' => S.current.appLogs_logoutPassive,
      _ => event,
    };

    showAppDialog(
      context: context,
      builder: (context) => FluxAlertDialog(
        title: Row(
          children: [
            Expanded(
              child: Text(
                eventLabel,
                style: FluxTheme.of(context).textTheme.titleMedium,
              ),
            ),
            FluxIconButton(
              icon: AppIcon(AppIcons.copy, size: 20),
              onPressed: () {
                final detail = StringBuffer()
                  ..writeln('${S.current.appLogs_time}: $timestamp')
                  ..writeln('${S.current.appLogs_event}: $eventLabel');
                if (appVersion != null) {
                  detail.writeln('${S.current.appLogs_version}: $appVersion');
                }
                detail.writeln('${S.current.appLogs_message}: $message');
                if (username != null) {
                  detail.writeln('${S.current.appLogs_user}: $username');
                }
                if (reason != null) {
                  detail.writeln('${S.current.appLogs_reason}: $reason');
                }
                Clipboard.setData(ClipboardData(text: detail.toString()));
                ToastService.showSuccess(S.current.common_copiedToClipboard);
              },
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildDetailField(context.l10n.appLogs_time, timestamp),
              if (appVersion != null)
                _buildDetailField(context.l10n.appLogs_version, appVersion),
              _buildDetailField(context.l10n.appLogs_event, eventLabel),
              _buildDetailField(context.l10n.appLogs_message, message),
              if (username != null)
                _buildDetailField(context.l10n.appLogs_user, username),
              if (reason != null)
                _buildDetailField(context.l10n.appLogs_reason, reason),
            ],
          ),
        ),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n.common_close),
          ),
        ],
      ),
    );
  }

  void _showGeneralDetail(Map<String, dynamic> entry) {
    final level = entry['level']?.toString() ?? 'error';
    final message = entry['message']?.toString() ?? '';
    final error = entry['error']?.toString();
    final errorType = entry['errorType']?.toString();
    final rawTrace = entry['stackTrace']?.toString();
    final stackTrace = rawTrace != null && rawTrace.trim().isNotEmpty
        ? rawTrace
        : null;
    final timestamp = entry['timestamp']?.toString() ?? '';
    final tag = entry['tag']?.toString();
    final appVersion = entry['appVersion']?.toString();
    final extras = _extraFields(entry);

    showAppDialog(
      context: context,
      builder: (context) => FluxAlertDialog(
        title: Row(
          children: [
            Expanded(
              child: Text(
                tag != null ? '[$tag]' : level.toUpperCase(),
                style: FluxTheme.of(context).textTheme.titleMedium,
              ),
            ),
            FluxIconButton(
              icon: AppIcon(AppIcons.copy, size: 20),
              onPressed: () {
                final detail = StringBuffer()
                  ..writeln('${S.current.appLogs_time}: $timestamp')
                  ..writeln('${S.current.appLogs_level}: $level');
                if (appVersion != null) {
                  detail.writeln('${S.current.appLogs_version}: $appVersion');
                }
                if (tag != null) {
                  detail.writeln('${S.current.appLogs_tag}: $tag');
                }
                detail.writeln('${S.current.appLogs_message}: $message');
                if (error != null && error != message) {
                  detail.writeln('${S.current.appLogs_error}: $error');
                }
                if (errorType != null) {
                  detail.writeln('${S.current.appLogs_type}: $errorType');
                }
                for (final e in extras.entries) {
                  detail.writeln('${e.key}: ${e.value}');
                }
                if (stackTrace != null) {
                  detail
                    ..writeln()
                    ..writeln('${S.current.appLogs_stack}:')
                    ..writeln(stackTrace);
                }
                Clipboard.setData(ClipboardData(text: detail.toString()));
                ToastService.showSuccess(S.current.common_copiedToClipboard);
              },
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildDetailField(context.l10n.appLogs_time, timestamp),
              if (appVersion != null)
                _buildDetailField(context.l10n.appLogs_version, appVersion),
              _buildDetailField(context.l10n.appLogs_message, message),
              if (error != null && error != message)
                _buildDetailField(context.l10n.appLogs_error, error),
              if (errorType != null)
                _buildDetailField(context.l10n.appLogs_errorType, errorType),
              if (extras.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  context.l10n.appLogs_otherFields,
                  style: FluxTheme.of(context).textTheme.labelMedium
                      ?.copyWith(color: FluxTheme.of(context).colorScheme.primary),
                ),
                const SizedBox(height: 4),
                for (final e in extras.entries)
                  _buildDetailField(e.key, e.value),
              ],
              if (stackTrace != null) ...[
                const SizedBox(height: 12),
                Text(
                  context.l10n.appLogs_stackTrace,
                  style: FluxTheme.of(context).textTheme.labelMedium
                      ?.copyWith(color: FluxTheme.of(context).colorScheme.primary),
                ),
                const SizedBox(height: 4),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(8),
                  decoration: ShapeDecoration(
                    color: FluxTheme.of(context)
                        .colorScheme
                        .surfaceContainerHighest,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: context.shapes.borderRadius(8),
                    ),
                  ),
                  child: FluxSelectableText(
                    stackTrace,
                    style: FluxTheme.of(context).textTheme.bodySmall
                        ?.copyWith(fontFamily: 'monospace', fontSize: 11),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n.common_close),
          ),
        ],
      ),
    );
  }

  void _showRequestDetail(Map<String, dynamic> entry) {
    final timestamp = entry['timestamp']?.toString() ?? '';
    final method = entry['method']?.toString() ?? '';
    final url = entry['url']?.toString() ?? '';
    final statusCode = entry['statusCode']?.toString() ?? '';
    final duration = entry['duration'];
    final level = entry['level']?.toString() ?? 'info';
    final adapter = _getRequestAdapterLabel(entry);
    final extras = _extraFields(entry);

    showAppDialog(
      context: context,
      builder: (context) => FluxAlertDialog(
        title: Row(
          children: [
            Expanded(
              child: Text(
                '$method ${context.l10n.appLogs_request}',
                style: FluxTheme.of(context).textTheme.titleMedium,
              ),
            ),
            FluxIconButton(
              icon: AppIcon(AppIcons.copy, size: 20),
              onPressed: () {
                final detail = StringBuffer()
                  ..writeln('${S.current.appLogs_time}: $timestamp')
                  ..writeln('${S.current.appLogs_method}: $method')
                  ..writeln('URL: $url')
                  ..writeln('${S.current.appLogs_statusCode}: $statusCode');
                if (duration != null) {
                  detail.writeln(
                    '${S.current.appLogs_duration}: ${duration}ms',
                  );
                }
                if (adapter != null) {
                  detail.writeln(
                    '${S.current.networkAdapter_adapterType}: $adapter',
                  );
                }
                detail.writeln('${S.current.appLogs_level}: $level');
                for (final e in extras.entries) {
                  detail.writeln('${e.key}: ${e.value}');
                }
                Clipboard.setData(ClipboardData(text: detail.toString()));
                ToastService.showSuccess(S.current.common_copiedToClipboard);
              },
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildDetailField(context.l10n.appLogs_time, timestamp),
              _buildDetailField(context.l10n.appLogs_method, method),
              _buildDetailField('URL', url),
              _buildDetailField(context.l10n.appLogs_statusCode, statusCode),
              if (duration != null)
                _buildDetailField(
                  context.l10n.appLogs_duration,
                  '${duration}ms',
                ),
              if (adapter != null)
                _buildDetailField(
                  context.l10n.networkAdapter_adapterType,
                  adapter,
                ),
              _buildDetailField(
                context.l10n.appLogs_level,
                level == 'warning'
                    ? context.l10n.common_loadFailed
                    : context.l10n.common_done,
              ),
              if (extras.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  context.l10n.appLogs_otherFields,
                  style: FluxTheme.of(context).textTheme.labelMedium
                      ?.copyWith(color: FluxTheme.of(context).colorScheme.primary),
                ),
                const SizedBox(height: 4),
                for (final e in extras.entries)
                  _buildDetailField(e.key, e.value),
              ],
            ],
          ),
        ),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n.common_close),
          ),
        ],
      ),
    );
  }

  Widget _buildDetailField(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: FluxTheme.of(context).textTheme.labelMedium
                ?.copyWith(color: FluxTheme.of(context).colorScheme.primary),
          ),
          const SizedBox(height: 2),
          FluxSelectableText(value, style: FluxTheme.of(context).textTheme.bodyMedium),
        ],
      ),
    );
  }

  String? _getRequestAdapterLabel(Map<String, dynamic> entry) {
    final adapterName = entry['networkAdapter']?.toString();
    final adapterType = tryParseAdapterType(adapterName);
    if (adapterType == null) {
      return adapterName?.isEmpty == true ? null : adapterName;
    }
    return getAdapterDisplayName(adapterType);
  }

  /// 只解析列表实际布局过的记录，时间列和跨天分隔共用结果。
  DateTime? _entryLocalTime(Map<String, dynamic> entry) =>
      _localTimes.putIfAbsent(
        entry,
        () => TimeUtils.parseUtcTime(entry['timestamp']?.toString()),
      );

  static bool _sameDay(DateTime? a, DateTime? b) {
    if (a == null || b == null) return true;
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  String _typeFilterLabel(LogTypeFilter filter) {
    return switch (filter) {
      LogTypeFilter.all => S.current.common_all,
      LogTypeFilter.general => S.current.appLogs_general,
      LogTypeFilter.request => S.current.appLogs_request,
      LogTypeFilter.lifecycle => S.current.appLogs_lifecycle,
      LogTypeFilter.cookie => S.current.appLogs_cookie,
      LogTypeFilter.network => S.current.appLogs_network,
      LogTypeFilter.cfChallenge => S.current.appLogs_cfChallenge,
      LogTypeFilter.auth => S.current.appLogs_auth,
    };
  }

  String _levelFilterLabel(_LogLevelFilter filter) {
    return switch (filter) {
      _LogLevelFilter.all => S.current.common_all,
      _LogLevelFilter.error => S.current.appLogs_error,
      _LogLevelFilter.warning => S.current.appLogs_warning,
      _LogLevelFilter.info => S.current.appLogs_info,
      _LogLevelFilter.debug => S.current.appLogs_debug,
    };
  }

  void _startSearch() {
    setState(() => _searching = true);
  }

  void _stopSearch() {
    setState(() => _searching = false);
    _searchController.clear();
    _applyFilters();
  }

  @override
  Widget build(BuildContext context) {
    final filters = _entries.isEmpty ? null : _buildFilterBar();
    if (_searching) {
      return FluxScaffold(
        appBar: SettingsPresentation.searchBar(
          context,
          controller: _searchController,
          hint: context.l10n.appLogs_search,
          onBack: _stopSearch,
          onChanged: _applyFilters,
          bottom: filters,
        ),
        body: _buildBody(0),
      );
    }

    return SettingsScaffold(
      bottom: filters,
      scrollBody: _buildBody,
      title: widget.pluginId == null
          ? context.l10n.appLogs_title
          : '${widget.pluginName ?? widget.pluginId} · ${context.l10n.appLogs_title}',
      actions: [
        FluxIconButton(
          icon: AppIcon(AppIcons.magnifier),
          label: context.l10n.appLogs_search,
          onPressed: _startSearch,
        ),
        FluxMenuButton<String>(
          onSelected: (value) {
            switch (value) {
              case 'deviceInfo':
                _copyDeviceInfo();
              case 'copy':
                _copyAll();
              case 'save':
                _saveLog();
              case 'share':
                _shareLog();
              case 'feedback':
                _sendFeedback();
              case 'clear':
                _clearLogs();
            }
          },
          itemBuilder: (context) => [
            FluxMenuItem(
              value: 'deviceInfo',
              child: FluxListRow(
                leading: AppIcon(AppIcons.phone),
                title: Text(context.l10n.appLogs_copyDeviceInfo),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
            FluxMenuItem(
              value: 'copy',
              child: FluxListRow(
                leading: AppIcon(AppIcons.copy),
                title: Text(context.l10n.appLogs_copyAll),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
            FluxMenuItem(
              value: 'save',
              child: FluxListRow(
                leading: AppIcon(AppIcons.download),
                title: Text(context.l10n.appLogs_saveLogs),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
            // Linux 上 share_plus 不支持分享文件,隐藏该项
            if (ShareUtils.canShareFiles)
              FluxMenuItem(
                value: 'share',
                child: FluxListRow(
                  leading: AppIcon(AppIcons.share),
                  title: Text(context.l10n.appLogs_shareLogs),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            FluxMenuItem(
              value: 'feedback',
              child: FluxListRow(
                leading: AppIcon(AppIcons.mail),
                title: Text(context.l10n.appLogs_sendFeedback),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
            FluxMenuItem(
              value: 'clear',
              child: FluxListRow(
                leading: AppIcon(AppIcons.trash),
                title: Text(context.l10n.appLogs_clearLogs),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildBody(double topInset) {
    if (_entries.isEmpty && _loading) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: const Center(child: FluxSpinner()),
      );
    }

    // 筛选后的空列表仍保留同一个滚动视口，使顶栏能收到回到顶部的通知。
    return FluxRefreshIndicator(
      onRefresh: _loadLogs,
      edgeOffset: topInset,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: EdgeInsets.only(
              top: topInset,
              bottom: _filtered.isEmpty ? 0 : 8,
            ),
            sliver: _filtered.isEmpty
                ? SliverFillRemaining(
                    hasScrollBody: false,
                    child: _emptyMessage(noLogs: _entries.isEmpty),
                  )
                : SliverList.builder(
                    itemCount: _filtered.length,
                    itemBuilder: (context, index) {
                      final entry = _filtered[index];
                      final time = _entryLocalTime(entry);
                      final row = _buildLogRow(entry, time);
                      if (index == 0) return row;
                      final newDay =
                          time != null &&
                          !_sameDay(
                            _entryLocalTime(_filtered[index - 1]),
                            time,
                          );
                      return Column(
                        children: [
                          if (newDay)
                            _buildDateHeader(time)
                          else
                            const FluxDivider.list(
                              indent: _rowStart,
                              endIndent: _rowEnd,
                            ),
                          row,
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _emptyMessage({required bool noLogs}) => FluxEmptyState(
    icon: AppEmptyIcon(noLogs ? AppIcons.article : AppIcons.searchEmpty),
    title: noLogs
        ? context.l10n.appLogs_noLogs
        : context.l10n.appLogs_noMatchingLogs,
  );

  Widget _buildDateHeader(DateTime local) {
    final theme = FluxTheme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(_rowStart, 6, _rowStart, 4),
      color: theme.colorScheme.surfaceContainerLow.withValues(alpha: 0.6),
      child: Text(
        TimeUtils.formatMonthDay(local),
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.outline,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  /// 紧凑控制台风日志行：左侧级别色条（仅错误/警告）+ 时间戳列 + 标题/副行
  Widget _buildLogRow(Map<String, dynamic> entry, DateTime? local) {
    final theme = FluxTheme.of(context);
    final barColor = _levelBarColor(context, entry);
    final title = _getTitle(entry);
    final subtitle = _getSubtitle(entry);
    final time = TimeUtils.formatClockTimeWithSeconds(local);

    final timeStyle = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.outline,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final titleStyle = theme.textTheme.bodyMedium?.copyWith(fontSize: 13.5);
    final subtitleStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );

    return FluxPressable(
      onTap: () => _showDetail(entry),
      // 色条随内容高度绘制，无需预先测量整行文字。
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: BorderDirectional(
            start: BorderSide(width: _levelWidth, color: barColor),
          ),
        ),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(_rowStart, 8, _rowEnd, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  SizedBox(width: 56, child: Text(time, style: timeStyle)),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: titleStyle,
                    ),
                  ),
                ],
              ),
              if (subtitle.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 56, top: 2),
                  child: _buildSubtitle(entry, subtitle, subtitleStyle),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 副行：请求类条目的状态码单独着色，其余纯文本
  Widget _buildSubtitle(
    Map<String, dynamic> entry,
    String subtitle,
    TextStyle? style,
  ) {
    final type = entry['type']?.toString();
    final statusCode = entry['statusCode'];
    if (type == 'request' && statusCode is int) {
      final scheme = FluxTheme.of(context).colorScheme;
      final statusColor = statusCode >= 400
          ? scheme.error
          : statusCode >= 300
          ? context.appColors.orange
          : context.appColors.green;
      final rest = subtitle.startsWith('$statusCode')
          ? subtitle.substring('$statusCode'.length)
          : ' $subtitle';
      return Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$statusCode',
              style: style?.copyWith(
                color: statusColor,
                fontWeight: FontWeight.w600,
              ),
            ),
            TextSpan(text: rest),
          ],
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    return Text(
      subtitle,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }

  /// 筛选区：级别 chips 平铺（高频、一击直达）+ 类型下拉（低频、收纳）+ 条数
  PreferredSizeWidget _buildFilterBar() {
    final theme = FluxTheme.of(context);

    // 自绘 toggle：尺寸恒定（边框选中时透明占位）、无隐式动画，避免切换时布局抖动
    Widget buildChip({
      required String label,
      required bool selected,
      required VoidCallback onTap,
    }) {
      return FluxSurface(
        color: selected
            ? theme.colorScheme.secondaryContainer
            : FluxSwatches.transparent,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
        ),
        child: FluxPressable(
          shape: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(8),
          ),
          onTap: onTap,
          child: Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            alignment: Alignment.center,
            decoration: ShapeDecoration(
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(8),
                side: BorderSide(
                  color: selected
                      ? FluxSwatches.transparent
                      : theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
                ),
              ),
            ),
            child: Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                color: selected
                    ? theme.colorScheme.onSecondaryContainer
                    : theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      );
    }

    return PreferredSize(
      preferredSize: const Size.fromHeight(48),
      child: Row(
        children: [
          // 筛选控件区：占弹性空间、必要时横向滚动，与右侧条数互不影响
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(left: 12),
              child: Row(
                children: [
                  if (widget.pluginId != null) ...[
                    _buildEmitterDropdown(),
                    const SizedBox(width: 8),
                  ],
                  for (final filter in _LogLevelFilter.values) ...[
                    if (filter != _LogLevelFilter.all) ...[
                      buildChip(
                        label: _levelFilterLabel(filter),
                        selected: _levelFilter == filter,
                        onTap: () {
                          // 再点一次已选级别 = 取消级别筛选
                          _levelFilter = _levelFilter == filter
                              ? _LogLevelFilter.all
                              : filter;
                          _applyFilters();
                        },
                      ),
                      const SizedBox(width: 8),
                    ],
                  ],
                  const SizedBox(width: 4),
                  _buildTypeDropdown(theme),
                ],
              ),
            ),
          ),
          // 条数固定锚定右端：宽度变化不参与左侧布局
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Text(
              S.current.appLogs_entryCount(_filtered.length),
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.outline,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 只在打开菜单时收集插件日志的来源。
  Widget _buildEmitterDropdown() {
    late final emitters = _entries
        .map((entry) => entry['emitter'])
        .whereType<String>()
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    String label(String value) => switch (value) {
      '' => context.l10n.metaverse_logAllEmitters,
      'framework' => context.l10n.metaverse_logFramework,
      'plugin' => context.l10n.metaverse_logPlugin,
      _ => value,
    };
    return FluxMenuButton<String>(
      tooltip: context.l10n.metaverse_logAllEmitters,
      initialValue: _emitterFilter,
      onSelected: (value) {
        _emitterFilter = value;
        _applyFilters();
      },
      itemBuilder: (context) => [
        for (final value in ['', ...emitters])
          FluxCheckedMenuItem(
            value: value,
            checked: _emitterFilter == value,
            child: Text(label(value)),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label(_emitterFilter)),
            AppIcon(AppIcons.unfold),
          ],
        ),
      ),
    );
  }

  Widget _buildTypeDropdown(FluxThemeData theme) {
    final active = _typeFilter != LogTypeFilter.all;
    final fgColor = active
        ? theme.colorScheme.onSecondaryContainer
        : theme.colorScheme.onSurfaceVariant;

    return FluxMenuButton<LogTypeFilter>(
      initialValue: _typeFilter,
      tooltip: S.current.appLogs_type,
      onSelected: (filter) {
        _typeFilter = filter;
        _applyFilters();
      },
      itemBuilder: (context) => [
        for (final filter in LogTypeFilter.values)
          FluxMenuItem(
            value: filter,
            height: 40,
            child: Row(
              children: [
                AppIcon(
                  AppIcons.check,
                  size: 18,
                  color: filter == _typeFilter
                      ? theme.colorScheme.primary
                      : FluxSwatches.transparent,
                ),
                const SizedBox(width: 8),
                Text(_typeFilterLabel(filter)),
              ],
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.only(left: 10, right: 4),
        height: 32,
        decoration: ShapeDecoration(
          color: active ? theme.colorScheme.secondaryContainer : null,
          shape: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(8),
            side: active
                ? BorderSide.none
                : BorderSide(
                    color: theme.colorScheme.outlineVariant.withValues(
                      alpha: 0.4,
                    ),
                  ),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _typeFilterLabel(_typeFilter),
              style: theme.textTheme.labelMedium?.copyWith(color: fgColor),
            ),
            AppIcon(AppIcons.unfold, size: 18, color: fgColor),
          ],
        ),
      ),
    );
  }
}
