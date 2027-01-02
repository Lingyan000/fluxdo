import '../plugin/ui/metaverse_expansion_tile.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:collection/collection.dart';
import 'dart:math';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:fluxdo_plugin_runtime/fluxdo_plugin_runtime.dart';
import 'package:rfw/formats.dart';
import 'package:rfw/rfw.dart';
import 'package:uuid/uuid.dart';

import '../../../l10n/s.dart';
import '../../../pages/image_viewer_page.dart';
import '../../../widgets/common/captcha_panel.dart';
import '../plugin/metaverse_captcha_request.dart';
import '../plugin/ui/metaverse_captcha_sheet.dart';
import '../../../services/toast_service.dart';
import '../../../services/ldc_payment_service.dart';
import '../../../utils/dialog_utils.dart';
import '../../../utils/link_launcher.dart';
import '../../ldc_payment/ldc_payment_sheet.dart';
import '../plugin/ui/metaverse_plugin_dialogs.dart';
import '../plugin/ui/metaverse_confirmation_sheet.dart';
import '../plugin/runtime/flutter_js_script_engine.dart';
import '../plugin/metaverse_plugin_icons.dart';
import '../plugin/ui/metaverse_widget_library.dart';
import '../plugin/ui/metaverse_plugin_page.dart';
import '../plugin/metaverse_component_contract.dart';
import 'metaverse_api_examples.dart';
import 'metaverse_development_page.dart';
import 'metaverse_component_examples.dart';

part 'metaverse_api_playground.dart';

class MetaverseDeveloperPage extends StatelessWidget {
  const MetaverseDeveloperPage({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return FluxDefaultTabController(
      length: 3,
      child: FluxScaffold(
        appBar: FluxPageBar(
          title: Text(l.metaverse_developerCenter),
          actions: [FluxIconButton(label: l.metaverse_devTitle,
            icon: AppIcon(AppIcons.developer),
            onPressed: () => Navigator.of(context).push<void>(InteractionPageRoute(
              builder: (_) => const MetaverseDevelopmentPage())),
          )],
          bottom: FluxTabBar.segmented(
            tabs: [
              FluxTab(text: l.metaverse_developerComponents),
              FluxTab(text: l.metaverse_developerApis),
              FluxTab(text: l.metaverse_developerGuides),
            ],
          ),
        ),
        body: const DirectionalTabBarView(
          children: [_ComponentGallery(), _ApiGallery(), _DeveloperGuides()],
        ),
      ),
    );
  }
}

class _ComponentGallery extends StatefulWidget {
  const _ComponentGallery();
  @override
  State<_ComponentGallery> createState() => _ComponentGalleryState();
}

class _ComponentGalleryState extends State<_ComponentGallery> {
  String _query = '';
  final _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final examples = metaverseComponentExamples(context.l10n)
        .where(
          (e) => '${e.name} ${e.description}'.toLowerCase().contains(
            _query.trim().toLowerCase(),
          ),
        )
        .toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: FluxInputShell(
            child: FluxTextField(
              controller: _searchController,
              textAlignVertical: TextAlignVertical.center,
              style: FluxTheme.of(context).textTheme.bodyLarge,
              decoration: FluxInputDecoration(
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
                hintText: context.l10n.metaverse_developerSearch,
                prefixIcon: AppIcon(AppIcons.magnifier),
                suffixIcon: _query.isEmpty
                    ? null
                    : FluxIconButton(
                        label: context.l10n.common_clear,
                        icon: AppIcon(AppIcons.close),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _query = '');
                        },
                      ),
              ),
              onChanged: (value) => setState(() => _query = value),
            ),
          ),
        ),
        if (examples.isEmpty)
          Expanded(
            child: FluxEmptyState(
              icon: AppEmptyIcon(AppIcons.searchEmpty),
              title: context.l10n.search_noResults,
            ),
          )
        else
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              itemCount: examples.length,
              itemBuilder: (context, index) => FluxListItem(
                index: index,
                count: examples.length,
                gap: FluxListGroup.defaultGap,
                color: PageBackgroundScope.contentColor(
                  context,
                  FluxTheme.of(context).colorScheme.surfaceContainerLow,
                ),
                child: FluxListRow(
                  title: Text(
                    examples[index].name,
                    style: FluxTheme.of(context).textTheme.titleSmall,
                  ),
                  subtitle: Text(
                    examples[index].description,
                    style: FluxTheme.of(context).textTheme.bodyMedium,
                  ),
                  trailing: AppIcon(AppIcons.chevronRight),
                  onTap: () => Navigator.of(context).push(
                    InteractionPageRoute(
                      builder: (_) =>
                          MetaverseComponentPreviewPage(example: examples[index]),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class MetaverseComponentPreviewPage extends StatefulWidget {
  const MetaverseComponentPreviewPage({super.key, required this.example});
  final MetaverseComponentExample example;
  @override
  State<MetaverseComponentPreviewPage> createState() =>
      _ComponentPreviewState();
}

class _ComponentPreviewState extends State<MetaverseComponentPreviewPage> {
  late final Runtime _widgets;
  late final DynamicContent _data;
  late Map<String, Object> _values;
  final _events = <String>[];
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _values = Map.of(widget.example.parameters);
    _data = DynamicContent(_values);
    _widgets = Runtime()
      ..update(
        metaverseWidgetLibraryName,
        createMetaverseWidgetLibrary(
          loadImage: _previewImage,
          icons: _developerPreviewIcons,
        ),
      )
      ..update(
        metaversePluginLibraryName,
        parseLibraryFile(
          'import fluxdo; widget Preview = ${widget.example.source};',
        ),
      );
  }

  Future<Uint8List> _previewImage(Uri _) async {
    // 展示应用自带资源，预览组件无需访问网络。
    final bytes = await rootBundle.load(
      'assets/images/icon_default_preview.png',
    );
    return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
  }

  @override
  void dispose() {
    _widgets.dispose();
    super.dispose();
  }

  void _change(String key, Object value) {
    setState(() => _values[key] = value);
    _data.update(key, value);
  }

  void _event(String name, DynamicMap args) {
    setState(() {
      _events.insert(0, '$name ${jsonEncode(args)}');
      if (_events.length > 50) _events.removeLast();
    });
    if (name == 'change' || name == 'quantity') {
      final value = args['value'];
      if (value != null) _change('value', value);
    }
    if (name == 'select') _change('selected', _values['selected'] != true);
    if (name == 'refresh') {
      _change('loading', true);
      Future<void>.delayed(const Duration(milliseconds: 600), () {
        if (mounted) _change('loading', false);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = FluxTheme.of(context);
    return FluxScaffold(
      appBar: FluxPageBar(
        title: Text(widget.example.name),
        actions: [
          FluxIconButton(
            label: l.metaverse_developerReset,
            icon: AppIcon(AppIcons.reset),
            onPressed: () {
              for (final entry in widget.example.parameters.entries) {
                _data.update(entry.key, entry.value);
              }
              setState(() {
                _values = Map.of(widget.example.parameters);
                _events.clear();
                _revision++;
              });
            },
          ),
        ],
      ),
      scrollBody: (topInset) => ListView(
        padding: EdgeInsets.fromLTRB(16, 16 + topInset, 16, 16),
        children: [
          Text(widget.example.description),
          if (widget.example.name == 'Image') ...[
            const SizedBox(height: 8),
            Text(l.metaverse_developerImagePreview),
          ],
          const SizedBox(height: 16),
          Text(
            l.metaverse_developerPreview,
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          FluxCard(
            elevation: 0,
            color: PageBackgroundScope.contentColor(
              context,
              theme.colorScheme.surfaceContainerLow,
            ),
            child: SizedBox(
              height: widget.example.previewHeight,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: RemoteWidget(
                    key: ValueKey(_revision),
                    runtime: _widgets,
                    widget: const FullyQualifiedWidgetName(
                      metaversePluginLibraryName,
                      'Preview',
                    ),
                    data: _data,
                    onEvent: _event,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 20),
          if (_values.isNotEmpty)
            Text(
              l.metaverse_developerParameters,
              style: theme.textTheme.titleMedium,
            ),
          for (final entry in _values.entries)
            _parameter(entry.key, entry.value),
          const SizedBox(height: 12),
          FluxListGroup(children: [FluxExpansionRow(
              title: Text(l.metaverse_developerAllParameters),
              subtitle: Text(l.metaverse_developerContractHint),
              children: [Padding(padding: const EdgeInsets.all(16),
                child: FluxSelectableText((metaverseComponentContract[widget.example.name]?['parameters'] as List? ?? const <String>[]).join(', ')),
              )],
            )]),
          const SizedBox(height: 20),
          _CodeBlock(
            title: l.metaverse_developerCode,
            code:
                'import fluxdo;\nwidget Preview = ${widget.example.source};\n\n// ctx.setData\n${const JsonEncoder.withIndent('  ').convert(_values)}',
          ),
          const SizedBox(height: 20),
          Text(l.metaverse_developerEvents, style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          for (final event in _events) FluxSelectableText(event),
        ],
      ),
    );
  }

  Widget _parameter(String key, Object value) {
    final options = widget.example.options[key];
    if (options != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(key),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final option in options)
                  FluxChoiceChip(
                    label: Text(option),
                    selected: value == option,
                    onSelected: (_) => _change(key, option),
                  ),
              ],
            ),
          ],
        ),
      );
    }
    if (value is bool) {
      return FluxSwitchRow(
        title: Text(key),
        value: value,
        onChanged: (next) => _change(key, next),
      );
    }
    if (value is num) {
      final (low, high) = widget.example.ranges[key] ?? switch (key) {
        'masterWidth' => (160.0, 500.0),
        'minDetailWidth' => (240.0, 800.0),
        'maxLines' => (1.0, 8.0),
        'columns' => (0.0, 6.0),
        'value' => (0.0, 1.0),
        _ => (0.0, max(160.0, value.toDouble())),
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$key · ${value is int ? value : value.toStringAsFixed(2)}'),
          FluxSlider(
            value: value.toDouble().clamp(low, high),
            min: low,
            max: high,
            divisions: key == 'maxLines' ? 7 : key == 'columns' ? 6 : null,
            onChanged: (next) =>
                _change(key, value is int ? next.round() : next),
          ),
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: FluxInputShell(
        child: FluxTextFormField(
          key: ValueKey('$key-$_revision'),
          initialValue: value.toString(),
          decoration: FluxInputDecoration(
            labelText: key,
            contentPadding: const EdgeInsets.all(16),
          ),
          onChanged: (next) => _change(key, next),
        ),
      ),
    );
  }
}

class _CodeBlock extends StatelessWidget {
  const _CodeBlock({required this.title, required this.code});
  final String title, code;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(title, style: FluxTheme.of(context).textTheme.titleMedium),
          ),
          FluxIconButton(
            label: context.l10n.common_copy,
            icon: AppIcon(AppIcons.copy),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: code));
              ToastService.showSuccess(S.current.common_copiedToClipboard);
            },
          ),
        ],
      ),
      Container(
        padding: const EdgeInsets.all(16),
        decoration: ShapeDecoration(
          color: PageBackgroundScope.contentColor(
            context,
            FluxTheme.of(context).colorScheme.surfaceContainerLow,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: context.shapes.borderRadius(12),
          ),
        ),
        child: FluxSelectableText(
          code,
          style: FluxTheme.of(context).textTheme.bodySmall
              ?.copyWith(fontFamily: 'monospace', height: 1.6),
        ),
      ),
    ],
  );
}

class _DeveloperGuides extends StatelessWidget {
  const _DeveloperGuides();
  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final sections = [
      (
        AppIcons.article,
        'plugin.json',
        l.metaverse_developerManifestGuide,
      ),
      (AppIcons.sourceCode, 'src/main.ts → main.js', l.metaverse_developerScriptGuide),
      (AppIcons.storage, l.metaverse_pluginData, l.metaverse_developerStorageGuide),
      (AppIcons.bottomBar, l.metaverse_developerNavigationTitle, l.metaverse_developerNavigationGuide),
      (AppIcons.miniApps, 'ui.rfwtxt', l.metaverse_developerUiGuide),
      (
        AppIcons.shield,
        l.metaverse_marketPermissions,
        l.metaverse_developerPermissionGuide,
      ),
      (
        AppIcons.debug,
        l.metaverse_pluginManage,
        l.metaverse_developerDiagnosticsGuide,
      ),
      (
        AppIcons.upload,
        '.fluxplugin',
        l.metaverse_developerPublishGuide,
      ),
    ];
    return ListView(
      key: const ValueKey('metaverse-developer-guides'),
      padding: const EdgeInsets.all(16),
      children: [
        FluxListGroup(
          color: PageBackgroundScope.contentColor(context, FluxTheme.of(context).colorScheme.surfaceContainerLow),
          children: [FluxListRow(
            leading: AppIcon(AppIcons.developer, color: context.emphasis.accent),
            title: Text(l.metaverse_devTitle),
            subtitle: Text(l.metaverse_developerConnectGuide),
            trailing: AppIcon(AppIcons.chevronRight),
            onTap: () => Navigator.of(context).push<void>(InteractionPageRoute(
              builder: (_) => const MetaverseDevelopmentPage())),
          )],
        ),
        const SizedBox(height: 24),
        Text(
          l.metaverse_developerLanguageTitle,
          style: FluxTheme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 12),
        Text(l.metaverse_developerLanguageGuide),
        const SizedBox(height: 24),
        Text(l.metaverse_developerQuickStart, style: FluxTheme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        FluxListGroup(
          color: PageBackgroundScope.contentColor(context, FluxTheme.of(context).colorScheme.surfaceContainerLow),
          children: [
            for (final step in [
              (AppIcons.newFolder, l.metaverse_developerCreate, l.metaverse_developerCreateGuide),
              (AppIcons.devices, l.metaverse_developerPreviewStep, l.metaverse_developerPreviewGuide),
              (AppIcons.archive, l.metaverse_developerPackage, l.metaverse_developerPackageGuide),
            ]) MetaverseExpansionTile(leading: AppIcon(step.$1), title: Text(step.$2),
              children: [Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: FluxSelectableText(step.$3))]),
          ],
        ),
        const SizedBox(height: 16),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FluxButton(variant: FluxButtonVariant.tonal, icon: AppIcon(AppIcons.miniApps),
            child: Text(l.metaverse_developerComponents),
            onPressed: () => FluxDefaultTabController.of(context).animateTo(0)),
          FluxButton(variant: FluxButtonVariant.tonal, icon: AppIcon(AppIcons.sourceCode),
            child: Text(l.metaverse_developerApis),
            onPressed: () => FluxDefaultTabController.of(context).animateTo(1)),
        ]),
        const SizedBox(height: 24),
        Text(l.metaverse_developerConcepts, style: FluxTheme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        FluxListGroup(
          color: PageBackgroundScope.contentColor(context, FluxTheme.of(context).colorScheme.surfaceContainerLow),
          children: [
            MetaverseExpansionTile(title: const Text('TypeScript / JavaScript'),
              children: [FluxListRow(subtitle: Text(l.metaverse_developerTypeScriptGuide))]),
            MetaverseExpansionTile(title: Text(l.metaverse_developerVersions),
              children: [
                for (final item in [
                  ('version', l.metaverse_developerVersionGuide),
                  ('schema', l.metaverse_developerSchemaGuide),
                  ('apiVersion', l.metaverse_developerApiVersionGuide),
                  ('dataVersion', l.metaverse_developerDataVersionGuide),
                ]) FluxListRow(title: Text(item.$1), subtitle: Text(item.$2)),
              ]),
            MetaverseExpansionTile(title: Text(l.metaverse_developerSurface),
              children: [FluxListRow(subtitle: Text(l.metaverse_developerSurfaceGuide))]),
            MetaverseExpansionTile(title: Text(l.metaverse_developerFeatures),
              children: [FluxListRow(subtitle: Text(l.metaverse_developerFeaturesGuide))]),
          ],
        ),
        const SizedBox(height: 24),
        Text(l.metaverse_pageChromeTitle, style: FluxTheme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Text(l.metaverse_pageChromeGuide),
        const SizedBox(height: 12),
        const SizedBox(height: 240, child: _PageChromePreview()),
        const SizedBox(height: 24),
        FluxListGroup(
          color: PageBackgroundScope.contentColor(
            context,
            FluxTheme.of(context).colorScheme.surfaceContainerLow,
          ),
          children: [
            for (final section in sections)
              MetaverseExpansionTile(
                leading: AppIcon(section.$1, color: context.emphasis.accent),
                title: Text(
                  section.$2,
                  style: FluxTheme.of(context).textTheme.titleSmall,
                ),
                children: [Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Text(
                    section.$3,
                    style: FluxTheme.of(context).textTheme.bodyMedium,
                  ),
                )],
              ),
          ],
        ),
        const SizedBox(height: 24),
        Text(l.metaverse_developerTroubleshooting, style: FluxTheme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        FluxListGroup(
          color: PageBackgroundScope.contentColor(context, FluxTheme.of(context).colorScheme.surfaceContainerLow),
          children: [
            for (final help in [
              (l.metaverse_developerNetworkHelp, l.metaverse_developerNetworkAnswer),
              (l.metaverse_developerLayoutHelp, l.metaverse_developerLayoutAnswer),
              (l.metaverse_developerPairingHelp, l.metaverse_developerPairingAnswer),
            ]) MetaverseExpansionTile(title: Text(help.$1),
              children: [Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), child: Text(help.$2))]),
          ],
        ),
        const SizedBox(height: 24),
        FluxListGroup(
          color: PageBackgroundScope.contentColor(context, FluxTheme.of(context).colorScheme.surfaceContainerLow),
          children: [
            for (final link in [
              (l.metaverse_developerGuideLink, 'docs/plugins', 'https://github.com/Lingyan000/fluxdo/blob/dev/docs/plugins/README.md'),
              (l.metaverse_developerToolsLink, 'Lingyan000/fluxdo-plugin-tools', 'https://github.com/Lingyan000/fluxdo-plugin-tools'),
              (l.metaverse_marketRepository, 'Lingyan000/fluxdo-plugins', 'https://github.com/Lingyan000/fluxdo-plugins'),
              (l.metaverse_developerPublishHelp, 'docs/plugins', 'https://github.com/Lingyan000/fluxdo/blob/dev/docs/plugins/publishing-and-troubleshooting.md'),
            ]) FluxListRow(title: Text(link.$1),
              subtitle: Text(link.$2, maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: AppIcon(AppIcons.openInNew),
              onTap: () => launchExternalLink(context, link.$3)),
          ],
        ),
      ],
    );
  }
}

final _developerPreviewIcons = MetaversePluginIconSet.fromMap({
  'bookmark': MetaversePluginIconAsset.fromSvg(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
    '<path fill="currentColor" d="M6 19.5V5.616q0-.691.463-1.153T7.616 4h8.769q.69 0 1.152.463T18 5.616V19.5l-6-2.577zm1-1.55l5-2.15l5 2.15V5.616q0-.231-.192-.424T16.384 5H7.616q-.231 0-.424.192T7 5.616z"/>'
    '</svg>',
  ),
  'cloud': MetaversePluginIconAsset.fromSvg(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
    '<path fill="currentColor" d="M6.5 19q-1.871 0-3.185-1.306Q2 16.39 2 14.517q0-1.719 1.175-3.051t2.921-1.431q.337-2.185 2.01-3.61T12 5q2.502 0 4.251 1.749T18 11v1h.616q1.436.046 2.41 1.055T22 15.5q0 1.471-1.014 2.486Q19.97 19 18.5 19zm0-1h12q1.05 0 1.775-.725T21 15.5t-.725-1.775T18.5 13H17v-2q0-2.075-1.463-3.538T12 6T8.463 7.463T7 11h-.5q-1.45 0-2.475 1.025T3 14.5t1.025 2.475T6.5 18"/>'
    '</svg>',
  ),
  'check': MetaversePluginIconAsset.fromSvg(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
    '<path fill="currentColor" d="m9.55 17.654l-5.3-5.3l.714-.714l4.586 4.586l9.486-9.486l.714.714z"/>'
    '</svg>',
  ),
  'favorite': MetaversePluginIconAsset.fromSvg(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
    '<path fill="currentColor" d="m12 20.325l-1.15-1.05q-2.85-2.6-4.7-4.55t-2.925-3.488T1.8 8.375t-.425-2.55q0-2.025 1.388-3.413T6.175 1.025q1.325 0 2.513.575T10.8 3.25q.925-1.075 2.113-1.65t2.512-.575q2.025 0 3.413 1.388T20.225 5.825q0 1.25-.425 2.55t-1.425 2.863t-2.925 3.487t-4.7 4.55zm0-1.35q2.65-2.425 4.4-4.275t2.75-3.275t1.338-2.575t.337-2.025q0-1.575-1.063-2.638T17.125 3.125q-1.075 0-2.063.563T13.45 5.25h-.9q-.625-1-.613-1t-1.6-.962T8.275 3.125q-1.575 0-2.637 1.063T4.575 6.825q0 .925.338 2.025T6.25 11.425t2.75 3.275T12 18.975"/>'
    '</svg>',
    filledSvg:
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
        '<path fill="currentColor" d="m12 20.325l-1.15-1.05q-2.85-2.6-4.7-4.55t-2.925-3.488T1.8 8.375t-.425-2.55q0-2.025 1.388-3.413T6.175 1.025q1.325 0 2.513.575T10.8 3.25q.925-1.075 2.113-1.65t2.512-.575q2.025 0 3.413 1.388T20.225 5.825q0 1.25-.425 2.55t-1.425 2.863t-2.925 3.487t-4.7 4.55z"/>'
        '</svg>',
  ),
  'extension': MetaversePluginIconAsset.fromSvg(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
    '<path fill="currentColor" d="M8.5 21H5q-.825 0-1.412-.587T3 19v-3.5q1.05 0 1.775-.725T5.5 13t-.725-1.775T3 10.5V7q0-.825.588-1.412T5 5h3.5q0-1.05.725-1.775T11 2.5t1.775.725T13.5 5H17q.825 0 1.413.588T19 7v3.5q1.05 0 1.775.725T21.5 13t-.725 1.775T19 15.5V19q0 .825-.587 1.413T17 21h-3.5q0-1.05-.725-1.775T11 18.5t-1.775.725T8.5 21"/>'
    '</svg>',
  ),
  'chevron_right': MetaversePluginIconAsset.fromSvg(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
    '<path fill="currentColor" d="M12.6 12L8.7 8.1q-.275-.275-.275-.7t.275-.7t.7-.275t.7.275l4.6 4.6q.15.15.213.325t.062.375t-.062.375t-.213.325l-4.6 4.6q-.275.275-.7.275t-.7-.275t-.275-.7t.275-.7z"/>'
    '</svg>',
  ),
});

class _PageChromePreview extends StatefulWidget {
  const _PageChromePreview();
  @override
  State<_PageChromePreview> createState() => _PageChromePreviewState();
}

class _PageChromePreviewState extends State<_PageChromePreview> {
  bool _selected = false;
  @override
  Widget build(BuildContext context) => MetaversePluginPageFrame(
    title: context.l10n.metaverse_pageChromeTitle,
    workspace: true,
    actions: FluxIconButton(
      label: context.l10n.common_confirm,
      selected: _selected,
      icon: AppIcon(AppIcons.bookmark),
      selectedIcon: AppIcon(AppIcons.bookmark, fill: 1),
      onPressed: () => setState(() => _selected = !_selected),
    ),
    child: Center(child: AppIcon(AppIcons.bookmark, size: 48, fill: _selected ? 1 : 0)),
  );
}
