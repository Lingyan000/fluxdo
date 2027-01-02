import 'dart:collection';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../l10n/s.dart';
import '../widgets/settings/settings_presentation.dart';

/// 只在打开许可页时建立按包名排序的索引，正文等进入详情时再展开。
class LicensePage extends StatefulWidget {
  const LicensePage({super.key, required this.version});

  final String version;

  @override
  State<LicensePage> createState() => _LicensePageState();
}

class _LicensePageState extends State<LicensePage> {
  late Future<List<MapEntry<String, List<LicenseEntry>>>> _licenses = _load();

  Future<List<MapEntry<String, List<LicenseEntry>>>> _load() async {
    final index = SplayTreeMap<String, List<LicenseEntry>>();
    final timer = Stopwatch()..start();
    await for (final entry in LicenseRegistry.licenses) {
      if (!mounted) break;
      for (final name in entry.packages) {
        (index[name] ??= []).add(entry);
      }
      if (timer.elapsedMilliseconds >= 5) {
        await WidgetsBinding.instance.endOfFrame;
        timer.reset();
      }
    }
    return index.entries.toList(growable: false);
  }

  @override
  Widget build(BuildContext context) => SettingsScaffold(
    title: context.l10n.about_openSourceLicense,
    scrollBody: (topInset) => FutureBuilder(
      future: _licenses,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Padding(
            padding: EdgeInsets.only(top: topInset),
            child: Center(
              child: FluxButton(
                onPressed: () => setState(() => _licenses = _load()),
                child: Text(context.l10n.common_retry),
              ),
            ),
          );
        }
        final entries = snapshot.data;
        if (entries == null) {
          return Padding(
            padding: EdgeInsets.only(top: topInset),
            child: const Center(child: FluxSpinner.standard()),
          );
        }
        final labels = context.l10n;
        return ListView.builder(
          padding: EdgeInsets.only(
            top: topInset,
            bottom: MediaQuery.paddingOf(context).bottom,
          ),
          itemCount: entries.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) {
              return Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    Text(
                      'FluxDO ${widget.version}',
                      style: FluxTheme.of(context).text.title,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      context.l10n.about_legalese,
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              );
            }
            final entry = entries[index - 1];
            return FluxListRow(
              title: Text(entry.key),
              subtitle: Text(
                entry.value.length == 1
                    ? labels.about_oneLicense
                    : labels.about_licenseCount(entry.value.length),
              ),
              onTap: () => Navigator.of(context).push(
                InteractionPageRoute<void>(
                  builder: (context) => _LicenseDetail(entry: entry),
                ),
              ),
            );
          },
        );
      },
    ),
  );
}

class _LicenseDetail extends StatelessWidget {
  const _LicenseDetail({required this.entry});
  final MapEntry<String, List<LicenseEntry>> entry;

  @override
  Widget build(BuildContext context) => SettingsScaffold(
    title: entry.key,
    isSubpage: true,
    scrollBody: (topInset) => Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView.separated(
          padding: EdgeInsets.fromLTRB(20, 20 + topInset, 20, 20),
          itemCount: entry.value.length,
          separatorBuilder: (_, _) => const FluxDivider.list(height: 32),
          itemBuilder: (context, index) {
            final paragraphs = entry.value[index].paragraphs;
            return FluxSelectableText(
              paragraphs
                  .map(
                    (p) => '${'  ' * (p.indent < 0 ? 0 : p.indent)}${p.text}',
                  )
                  .join('\n\n'),
              style: FluxTheme.of(context).text.body,
            );
          },
        ),
      ),
    ),
  );
}
