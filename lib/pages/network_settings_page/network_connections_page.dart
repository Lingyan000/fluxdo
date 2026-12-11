import 'dart:async';
import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../services/network/core/net_core_service.dart';
import '../../services/network/core/network_health_monitor.dart';
import '../../services/network/doh/network_settings_service.dart';
import '../../services/toast_service.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/time_utils.dart';
import 'widgets/network_surface_widgets.dart';

enum _RequestFilter { all, active, failed }

/// 独立全屏连接与请求监控页：
/// 顶部 Tab 切换「请求与连接」与「DNS 缓存」，支持 AppBar 原生搜索、暂停捕获、
/// 实时连接池统计与单条请求耗时/连接详情检视。
class NetworkConnectionsPage extends StatefulWidget {
  const NetworkConnectionsPage({super.key});

  @override
  State<NetworkConnectionsPage> createState() => _NetworkConnectionsPageState();
}

class _NetworkConnectionsPageState extends State<NetworkConnectionsPage>
    with SingleTickerProviderStateMixin {
  static const double _maxContentWidth = 880;

  late final TabController _tabController =
      TabController(length: 2, vsync: this)..addListener(_onTabChanged);
  final TextEditingController _searchController = TextEditingController();

  int _tabIndex = 0;
  bool _searching = false;
  _RequestFilter _filter = _RequestFilter.all;
  bool _paused = false;
  List<NetworkRequestRecord> _pausedActive = const [];
  List<NetworkRequestRecord> _pausedRecent = const [];
  List<NetCoreDnsRecord> _dnsRecords = const [];
  bool _loadingDns = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refreshAll());
    });
  }

  @override
  void dispose() {
    _tabController
      ..removeListener(_onTabChanged)
      ..dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    if (_tabIndex == _tabController.index) return;
    setState(() => _tabIndex = _tabController.index);
  }

  void _startSearch() {
    setState(() => _searching = true);
  }

  void _stopSearch() {
    setState(() {
      _searching = false;
      _searchController.clear();
    });
  }

  Future<void> _refreshAll() async {
    NetCoreService.instance.refreshStatus();
    if (mounted) setState(() => _loadingDns = true);
    try {
      await NetworkSettingsService.instance.refreshDnsCacheStats();
      final records = await NetworkSettingsService.instance.dnsCacheRecords();
      if (mounted) {
        setState(() {
          _dnsRecords = records;
          _loadingDns = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingDns = false);
    }
  }

  void _togglePause() {
    final monitor = NetworkHealthMonitor.instance;
    setState(() {
      _paused = !_paused;
      if (_paused) {
        _pausedActive = monitor.activeRequests;
        _pausedRecent = monitor.recentRequests;
      }
    });
  }

  void _clearHistory() {
    NetworkHealthMonitor.instance.clearRecentRequests();
    if (_paused) {
      setState(() => _pausedRecent = const []);
    }
  }

  Future<void> _resetPool() async {
    NetCoreService.instance.resetConnections(
      reason: '连接监控页手动重置',
      clearRouteHistory: true,
    );
    await _refreshAll();
    ToastService.showSuccess(S.current.networkHub_connectionsResetDone);
  }

  Future<void> _clearDns() async {
    await NetworkSettingsService.instance.clearDnsCache();
    await _refreshAll();
    ToastService.showSuccess(S.current.dohDetail_dnsCacheCleared);
  }

  static String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  Color _methodColor(ColorScheme colors, String method, bool isErr) {
    if (isErr) return colors.error;
    return switch (method.toUpperCase()) {
      'GET' || 'HEAD' => colors.primary,
      'POST' || 'PUT' || 'PATCH' => colors.tertiary,
      'DELETE' => colors.error,
      _ => colors.onSurfaceVariant,
    };
  }

  Future<void> _showRequestDetail(NetworkRequestRecord record) async {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final reuseText = switch (record.reused) {
      true => '复用连接',
      false => '新建连接',
      null => '—',
    };
    final fields = <(String, String)>[
      ('URL', record.url),
      ('Method', record.method),
      (
        '状态',
        record.inFlight
            ? '进行中'
            : (record.statusCode?.toString() ?? record.errorKind ?? 'ERR'),
      ),
      if (record.protocol != null) ('协议', record.protocol!),
      if (record.remoteDisplay != null) ('远端地址', record.remoteDisplay!),
      if (record.connectionId != null) ('连接 ID', '#${record.connectionId}'),
      ('连接复用', reuseText),
      if (record.connectMs != null) ('建连耗时', '${record.connectMs} ms'),
      if (record.ttfbMs != null) ('首字节 (TTFB)', '${record.ttfbMs} ms'),
      ('总耗时', '${record.durationMs} ms'),
      ('接收字节', _formatBytes(record.receivedBytes)),
      if (record.requestTag != null) ('标签', record.requestTag!),
      ('时间', TimeUtils.formatTooltipTime(record.recordedAt)),
      if (record.error != null && record.error!.isNotEmpty)
        ('错误', record.error!),
    ];

    void copyDetail() {
      final buf = StringBuffer();
      for (final (k, v) in fields) {
        buf.writeln('$k: $v');
      }
      Clipboard.setData(ClipboardData(text: buf.toString().trim()));
      ToastService.showSuccess(S.current.common_copiedToClipboard);
    }

    await showAppDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Row(
          children: [
            Expanded(
              child: Text(
                '${record.method} ${record.host}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium,
              ),
            ),
            IconButton(
              tooltip: l10n.common_copy,
              onPressed: copyDetail,
              icon: const Icon(Symbols.content_copy_rounded, size: 18),
            ),
          ],
        ),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (k, v) in fields)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          k,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        SelectableText(
                          v,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontFamily: 'monospace',
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.common_close),
          ),
        ],
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(BuildContext context, bool coreRunning) {
    final l10n = context.l10n;
    final tabBar = TabBar(
      controller: _tabController,
      tabs: [
        const Tab(text: '请求与连接'),
        Tab(text: '${l10n.networkService_dnsCache} (${_dnsRecords.length})'),
      ],
    );

    if (_searching) {
      return AppBar(
        leading: IconButton(
          icon: const Icon(Symbols.arrow_back_rounded),
          onPressed: _stopSearch,
        ),
        title: TextField(
          controller: _searchController,
          autofocus: true,
          decoration: InputDecoration(
            hintText: l10n.networkCenter_connSearchHint,
          ).withoutBorder(),
          textInputAction: TextInputAction.search,
          onChanged: (_) => setState(() {}),
        ),
        actions: [
          if (_searchController.text.isNotEmpty)
            IconButton(
              icon: const Icon(Symbols.clear_rounded),
              onPressed: () {
                _searchController.clear();
                setState(() {});
              },
            ),
        ],
        bottom: tabBar,
      );
    }

    return AppBar(
      title: Text(l10n.networkCenter_tabConnections),
      actions: [
        IconButton(
          tooltip: l10n.networkCenter_connSearchHint,
          onPressed: _startSearch,
          icon: const Icon(Symbols.search_rounded),
        ),
        if (_tabIndex == 0)
          IconButton(
            tooltip: _paused ? '继续刷新' : '暂停刷新',
            onPressed: _togglePause,
            icon: Icon(
              _paused ? Symbols.play_arrow_rounded : Symbols.pause_rounded,
              color: _paused ? context.emphasis.selected : null,
            ),
          )
        else
          IconButton(
            tooltip: l10n.common_refresh,
            onPressed: _refreshAll,
            icon: const Icon(Symbols.refresh_rounded),
          ),
        SwipeDismissiblePopupMenuButton<String>(
          onSelected: (value) {
            switch (value) {
              case 'refresh':
                unawaited(_refreshAll());
              case 'clearHistory':
                _clearHistory();
              case 'resetPool':
                if (coreRunning) unawaited(_resetPool());
              case 'clearDns':
                unawaited(_clearDns());
            }
          },
          itemBuilder: (context) => [
            PopupMenuItem(
              value: 'refresh',
              child: ListTile(
                leading: const Icon(Symbols.refresh_rounded),
                title: Text(l10n.common_refresh),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
            PopupMenuItem(
              value: 'clearHistory',
              child: const ListTile(
                leading: Icon(Symbols.delete_sweep_rounded),
                title: Text('清空请求记录'),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
            PopupMenuItem(
              value: 'resetPool',
              enabled: coreRunning,
              child: ListTile(
                leading: const Icon(Symbols.link_off_rounded),
                title: Text(l10n.networkHub_quickResetConnections),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
            PopupMenuItem(
              value: 'clearDns',
              child: ListTile(
                leading: const Icon(Symbols.cleaning_services_rounded),
                title: Text(l10n.networkService_clearDnsCache),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
          ],
        ),
      ],
      bottom: tabBar,
    );
  }

  @override
  Widget build(BuildContext context) {
    final core = NetCoreService.instance;
    final settings = NetworkSettingsService.instance;
    final monitor = NetworkHealthMonitor.instance;

    return AnimatedBuilder(
      animation: Listenable.merge([
        core.statusNotifier,
        settings.dnsCacheStatsNotifier,
        monitor.recentRequestsVersion,
      ]),
      builder: (context, _) {
        final status = core.status;
        final active = _paused ? _pausedActive : monitor.activeRequests;
        final recent = _paused ? _pausedRecent : monitor.recentRequests;
        final query = _searchController.text.trim().toLowerCase();

        final combined = <NetworkRequestRecord>[
          if (_filter == _RequestFilter.all ||
              _filter == _RequestFilter.active)
            ...active,
          if (_filter != _RequestFilter.active) ...recent,
        ].where((r) {
          if (_filter == _RequestFilter.failed) {
            final isErr = r.failed || (r.statusCode ?? 200) >= 400;
            if (!isErr) return false;
          }
          if (query.isEmpty) return true;
          final searchable = [
            '${r.method} ${r.host}${r.path}',
            ?r.remoteAddr,
            ?r.proxyAddr,
            ?r.addressFamilyLabel,
            if (r.viaProxy) 'proxy',
          ].join(' ').toLowerCase();
          return searchable.contains(query);
        }).toList();

        final filteredDns = _dnsRecords.where((r) {
          if (query.isEmpty) return true;
          return '${r.host} ${r.kind} ${r.values.join(' ')}'
              .toLowerCase()
              .contains(query);
        }).toList();

        return Scaffold(
          appBar: _buildAppBar(context, status.running),
          body: SafeArea(
            top: false,
            child: DirectionalTabBarView(
              controller: _tabController,
              children: [
                _buildRequestsTab(
                  context,
                  status: status,
                  activeCount: active.length,
                  totalReceivedBytes: monitor.totalReceivedBytes,
                  records: combined,
                  hasQuery: query.isNotEmpty,
                ),
                _buildDnsTab(
                  context,
                  records: filteredDns,
                  hasQuery: query.isNotEmpty,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildRequestsTab(
    BuildContext context, {
    required NetCoreStatus status,
    required int activeCount,
    required int totalReceivedBytes,
    required List<NetworkRequestRecord> records,
    required bool hasQuery,
  }) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    final metrics = <({String label, String value, bool highlight})>[
      (label: '进行中', value: '$activeCount', highlight: activeCount > 0),
      (
        label: l10n.networkService_poolHttp2,
        value: '${status.pooledHttp2}',
        highlight: false,
      ),
      (
        label: l10n.networkService_poolHttp3,
        value: '${status.pooledHttp3}',
        highlight: false,
      ),
      (
        label: l10n.networkService_webviewTunnels,
        value: '${status.activeWebViewTunnels}',
        highlight: false,
      ),
      (
        label: '已接收',
        value: _formatBytes(totalReceivedBytes),
        highlight: false,
      ),
    ];

    return Column(
      children: [
        // 顶部实时指标带：全宽柔和底色 + 居中限宽，不额外堆叠大卡片
        Container(
          width: double.infinity,
          decoration: BoxDecoration(
            color: colors.surfaceContainerLow.withValues(alpha: 0.6),
            border: Border(
              bottom: BorderSide(
                color: colors.outlineVariant.withValues(alpha: 0.2),
              ),
            ),
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _maxContentWidth),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxWidth >= 460) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          for (var i = 0; i < metrics.length; i++) ...[
                            if (i > 0)
                              Container(
                                width: 1,
                                height: 22,
                                color: colors.outlineVariant.withValues(
                                  alpha: 0.24,
                                ),
                              ),
                            Expanded(
                              child: _MetricCell(
                                label: metrics[i].label,
                                value: metrics[i].value,
                                highlight: metrics[i].highlight,
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  }
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        for (var i = 0; i < metrics.length; i++) ...[
                          if (i > 0) const SizedBox(width: 20),
                          _MetricCell(
                            label: metrics[i].label,
                            value: metrics[i].value,
                            highlight: metrics[i].highlight,
                            compact: true,
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
        // 筛选栏：固定单行高度
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _maxContentWidth),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          NetworkFilterPill(
                            label: l10n.networkLogs_filterAll,
                            selected: _filter == _RequestFilter.all,
                            onTap: () =>
                                setState(() => _filter = _RequestFilter.all),
                          ),
                          const SizedBox(width: 6),
                          NetworkFilterPill(
                            label: '进行中 ($activeCount)',
                            selected: _filter == _RequestFilter.active,
                            onTap: () =>
                                setState(() => _filter = _RequestFilter.active),
                          ),
                          const SizedBox(width: 6),
                          NetworkFilterPill(
                            label: l10n.networkLogs_filterError,
                            selected: _filter == _RequestFilter.failed,
                            onTap: () =>
                                setState(() => _filter = _RequestFilter.failed),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (_paused) ...[
                    const NetworkStatusPill(
                      label: '已暂停',
                      tone: NetworkTone.warning,
                      showDot: false,
                    ),
                    const SizedBox(width: 8),
                  ],
                  Text(
                    '${records.length}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.outline,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Divider(
          height: 1,
          color: colors.outlineVariant.withValues(alpha: 0.24),
        ),
        // 全出血列表区
        Expanded(
          child: M3eRefreshIndicator(
            onRefresh: _refreshAll,
            child: records.isEmpty
                ? CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: AppEmptyState(
                          icon: Icon(
                            Symbols.hub_rounded,
                            size: 48,
                            color: colors.outline,
                          ),
                          title: hasQuery
                              ? '没有匹配的请求记录'
                              : l10n.networkCenter_connEmpty,
                          message: hasQuery ? '请尝试更换筛选关键词或切换状态过滤' : null,
                        ),
                      ),
                    ],
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final hInset = math.max(
                        0.0,
                        (constraints.maxWidth - _maxContentWidth) / 2,
                      );
                      return ListView.separated(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: EdgeInsets.fromLTRB(hInset, 4, hInset, 16),
                        itemCount: records.length,
                        separatorBuilder: (_, _) => Divider(
                          height: 1,
                          indent: 16,
                          endIndent: 16,
                          color: colors.outlineVariant.withValues(alpha: 0.16),
                        ),
                        itemBuilder: (context, index) =>
                            _buildRequestRow(context, records[index]),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildRequestRow(BuildContext context, NetworkRequestRecord r) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isErr = r.failed || (r.statusCode ?? 200) >= 400;
    final barColor = r.inFlight
        ? colors.primary
        : isErr
        ? colors.error
        : Colors.transparent;
    final statusText = r.inFlight
        ? '进行中'
        : (r.statusCode?.toString() ?? r.errorKind ?? 'ERR');
    final statusTone = r.inFlight
        ? NetworkTone.primary
        : isErr
        ? NetworkTone.error
        : NetworkTone.success;
    final leftMeta = <String>[
      r.host,
      if (r.protocol != null) r.protocol!,
      if (r.addressFamilyLabel != null) r.addressFamilyLabel!,
      if (r.reused == true) '复用' else if (r.reused == false) '新建',
      if (r.receivedBytes > 0) _formatBytes(r.receivedBytes),
    ];
    final rightMeta =
        '${r.durationMs}ms · ${TimeUtils.formatClockTime(r.recordedAt)}';

    return InkWell(
      onTap: () => _showRequestDetail(r),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(width: 3, color: barColor),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(13, 10, 16, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          r.method,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.w700,
                            color: _methodColor(colors, r.method, isErr),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            r.path,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        NetworkStatusPill(
                          label: statusText,
                          tone: statusTone,
                          showDot: false,
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            leftMeta.join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colors.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          rightMeta,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.outline,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDnsTab(
    BuildContext context, {
    required List<NetCoreDnsRecord> records,
    required bool hasQuery,
  }) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    if (_loadingDns && _dnsRecords.isEmpty) {
      return const Center(child: LoadingSpinner());
    }

    return Column(
      children: [
        if (_dnsRecords.isNotEmpty) ...[
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _maxContentWidth),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    Text(
                      hasQuery
                          ? '${records.length} / ${_dnsRecords.length}'
                          : '共 ${_dnsRecords.length} 条缓存',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: _clearDns,
                      icon: const Icon(
                        Symbols.cleaning_services_rounded,
                        size: 16,
                      ),
                      label: Text(l10n.networkService_clearDnsCache),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Divider(
            height: 1,
            color: colors.outlineVariant.withValues(alpha: 0.24),
          ),
        ],
        Expanded(
          child: M3eRefreshIndicator(
            onRefresh: _refreshAll,
            child: records.isEmpty
                ? CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: AppEmptyState(
                          icon: Icon(
                            Symbols.dns_rounded,
                            size: 48,
                            color: colors.outline,
                          ),
                          title: hasQuery
                              ? '没有匹配的 DNS 缓存'
                              : l10n.networkCenter_dnsDrawerEmpty,
                          message: hasQuery ? '请尝试更换筛选域名或 IP' : null,
                        ),
                      ),
                    ],
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final hInset = math.max(
                        0.0,
                        (constraints.maxWidth - _maxContentWidth) / 2,
                      );
                      return ListView.separated(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: EdgeInsets.fromLTRB(hInset, 4, hInset, 16),
                        itemCount: records.length,
                        separatorBuilder: (_, _) => Divider(
                          height: 1,
                          indent: 16,
                          endIndent: 16,
                          color: colors.outlineVariant.withValues(alpha: 0.16),
                        ),
                        itemBuilder: (context, index) {
                          final r = records[index];
                          return InkWell(
                            onTap: () {
                              Clipboard.setData(
                                ClipboardData(
                                  text:
                                      '${r.host} (${r.kind}): ${r.values.join(', ')}',
                                ),
                              );
                              ToastService.showSuccess(
                                S.current.common_copiedToClipboard,
                              );
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 11,
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          r.host,
                                          style: theme.textTheme.bodyMedium
                                              ?.copyWith(
                                                fontFamily: 'monospace',
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          r.values.join(', '),
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                fontFamily: 'monospace',
                                                color: colors.onSurfaceVariant,
                                              ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  NetworkStatusPill(
                                    label: '${r.kind} · ${r.ttl.inSeconds}s',
                                    tone: NetworkTone.neutral,
                                    showDot: false,
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}

class _MetricCell extends StatelessWidget {
  const _MetricCell({
    required this.label,
    required this.value,
    this.highlight = false,
    this.compact = false,
  });

  final String label;
  final String value;
  final bool highlight;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: compact
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: highlight ? colors.primary : null,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelSmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
