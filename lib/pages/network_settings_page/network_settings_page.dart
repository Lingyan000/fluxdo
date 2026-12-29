import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../settings/definitions/network_defs.dart';
import '../../settings/settings_model.dart';
import '../../widgets/settings/settings_group_page.dart';
import '../../widgets/settings/settings_presentation.dart';
import '../../widgets/settings/settings_tiles.dart';
import 'widgets/edge_select_card.dart';
import 'widgets/webview_channel_card.dart';

const _tabs = [NetworkSection.connection, NetworkSection.diagnostics];

/// 设置搜索和诊断建议共用分组定义反查落点，不单独维护设置项到页面的映射。
typedef _Target = ({NetworkSection section, SettingsModel item});

_Target? _target(BuildContext context, String id) {
  for (final section in NetworkSection.values) {
    for (final group in buildNetworkGroups(context, section)) {
      for (final item in group.items) {
        if (item.id == id) return (section: section, item: item);
      }
    }
  }
  return null;
}

class NetworkSettingsPage extends StatelessWidget {
  final String? highlightId;

  const NetworkSettingsPage({super.key, this.highlightId});

  @override
  Widget build(BuildContext context) {
    final id = highlightId;
    final initial = id == null
        ? NetworkSection.connection
        : _target(context, id)?.section ?? NetworkSection.connection;
    if (!_tabs.contains(initial)) {
      return initial.detailPage(context, highlightId: id);
    }
    return FluxDefaultTabController(
      key: ValueKey(id),
      length: _tabs.length,
      initialIndex: _tabs.indexOf(initial),
      child: _NetworkTabs(initial: initial, highlightId: id),
    );
  }
}

class _NetworkTabs extends StatefulWidget {
  const _NetworkTabs({required this.initial, this.highlightId});

  final NetworkSection initial;
  final String? highlightId;

  @override
  State<_NetworkTabs> createState() => _NetworkTabsState();
}

class _NetworkTabsState extends State<_NetworkTabs> {
  late String? _highlight = widget.highlightId;
  late NetworkSection _targetSection = widget.initial;
  int _request = 0;

  void _locate(_Target target) {
    if (!_tabs.contains(target.section)) {
      target.section.open(context, highlightId: target.item.id);
      return;
    }
    setState(() {
      _targetSection = target.section;
      _highlight = target.item.id;
      _request++;
    });
    // 收起建议面板后直接切到相应分段，避免横向翻页和纵向定位互相干扰。
    FluxDefaultTabController.of(context).index = _tabs.indexOf(target.section);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SettingsScaffold(
      title: l.networkSettings_title,
      bottom: FluxTabBar.segmented(
        tabs: [for (final section in _tabs) FluxTab(text: section.title(l))],
      ),
      scrollBody: (topInset) => DirectionalTabBarView(
        children: [
          for (final section in _tabs)
            SettingsGroupPage(
              key: PageStorageKey((
                section,
                _targetSection == section ? _request : 0,
              )),
              title: section.title(l),
              embedded: true,
              topInset: topInset,
              maxContentWidth: SettingsPresentation.maxContentWidth,
              highlightId: _targetSection == section ? _highlight : null,
              groupsBuilder: (context) => [
                networkStatusGroup(
                  context,
                  onLocate: (id) {
                    final target = _target(context, id);
                    if (target != null) _locate(target);
                  },
                ),
                if (section == NetworkSection.diagnostics)
                  SettingsGroup(
                    title: l.networkSettings_troubleshoot,
                    icon: AppIcons.diagnose,
                    wrapInCard: false,
                    items: [
                      CustomModel(
                        id: 'troubleshoot',
                        title: l.networkSettings_troubleshoot,
                        builder: (_, _) => _Troubleshooting(onLocate: _locate),
                      ),
                    ],
                  ),
                ...buildNetworkGroups(context, section),
              ],
            ),
        ],
      ),
    );
  }
}

/// 建议只指向已有工具或设置，选择问题不会自动修改配置或发起联网检测。
class _Troubleshooting extends ConsumerWidget {
  const _Troubleshooting({required this.onLocate});

  final ValueChanged<_Target> onLocate;

  Future<void> _show(
    BuildContext context,
    WidgetRef ref,
    String title,
    String help,
    List<String> ids,
  ) async {
    final targets = [for (final id in ids) ?_target(context, id)];
    final choice = await SettingsPresentation.showPanel<_Target>(
      context: context,
      title: title,
      scrollBuilder: (panel, topInset) => SingleChildScrollView(
        padding: EdgeInsets.only(top: topInset),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(help, style: FluxTheme.of(panel).textTheme.bodyLarge),
              const SizedBox(height: 16),
              FluxListGroup(
                children: [
                  for (final target in targets)
                    SettingsActionTile(
                      title: target.item.title,
                      onTap: () => Navigator.of(panel).pop(target),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (!context.mounted || choice == null) return;
    if (choice.item case final ActionModel action) {
      action.onTap(context, ref);
    } else {
      onLocate(choice);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final issues = [
      (
        AppIcons.wifiOff,
        l.networkSettings_unreachable,
        l.networkSettings_unreachableHelp,
        ['networkDiagnostics', 'doh', 'httpProxy'],
      ),
      (
        AppIcons.sync,
        l.networkSettings_repeatedCheck,
        l.networkSettings_repeatedCheckHelp,
        [WebViewCompatibilityTile.settingId, 'cfVerify', 'networkDiagnostics'],
      ),
      (
        AppIcons.speed,
        l.networkSettings_slowLoading,
        l.networkSettings_slowLoadingHelp,
        [EdgeSelectCard.settingId, 'rateLimit'],
      ),
      (
        AppIcons.cloudUpload,
        l.networkSettings_uploadFailed,
        l.networkSettings_uploadFailedHelp,
        ['forceDisableMultipartUpload'],
      ),
    ];
    final theme = FluxTheme.of(context);
    final rows = [
      for (final (icon, title, help, targets) in issues)
        FluxListRow(
          leading: AppIcon(icon, size: 20, color: context.emphasis.accent),
          title: Text(title, style: theme.textTheme.bodyMedium),
          minHeight: 64,
          gap: 10,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: FluxSpacing.medium,
          ),
          onTap: () => _show(context, ref, title, help, targets),
        ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth <
                20 * MediaQuery.textScalerOf(context).scale(15) ||
            FluxListGroupStyle.of(context).mode != FluxListMode.segmented) {
          return FluxListGroup(children: rows);
        }
        // 两列仍然沿用分段列表的按压、聚焦和悬停轮廓，只有最外侧的角取大圆角。
        final inner = theme.shapes.radius(
          FluxListItemShapes.defaultInnerRadius,
        );
        Widget cell(int index) {
          final left = index.isEven;
          final shape = FluxListItemShapes.segmented(
            theme.shapes,
            index: index ~/ 2,
            count: (rows.length + 1) ~/ 2,
          );
          final rest = BorderRadiusDirectional.only(
            topStart: left ? shape.rest.topLeft : inner,
            bottomStart: left ? shape.rest.bottomLeft : inner,
            topEnd: left ? inner : shape.rest.topRight,
            bottomEnd: left ? inner : shape.rest.bottomRight,
          ).resolve(Directionality.of(context));
          return Padding(
            padding: EdgeInsetsDirectional.only(
              start: left ? 0 : 2,
              top: index < 2 ? 0 : 2,
            ),
            child: FluxListItemSurface(
              shapes: FluxListItemShapes(
                rest: rest,
                hovered: shape.hovered,
                active: shape.active,
              ),
              child: FluxSurface(
                color:
                    theme.cardTheme.color ??
                    theme.colorScheme.surfaceContainerLow,
                child: rows[index],
              ),
            ),
          );
        }

        return Table(
          defaultVerticalAlignment: TableCellVerticalAlignment.intrinsicHeight,
          children: [
            for (var i = 0; i < rows.length; i += 2)
              TableRow(
                children: [
                  cell(i),
                  i + 1 < rows.length ? cell(i + 1) : const SizedBox.shrink(),
                ],
              ),
          ],
        );
      },
    );
  }
}
