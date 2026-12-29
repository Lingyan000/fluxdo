import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../models/topic.dart';
import '../../utils/fluxdo_render_callbacks.dart';

/// 私信作者和通知管理人员分开呈现，两组共用一个单选值和键盘焦点入口。
class FlagReasonList extends StatelessWidget {
  const FlagReasonList({
    super.key,
    required this.namespace,
    required this.username,
    required this.types,
    required this.selected,
    required this.onChanged,
    this.showNames = true,
  });

  final String namespace;
  final String username;
  final List<FlagType> types;
  final FlagType? selected;
  final ValueChanged<FlagType> onChanged;
  final bool showNames;

  @override
  Widget build(BuildContext context) {
    final user = <FlagType>[];
    final moderators = <FlagType>[];
    for (final type in types) {
      (type.nameKey == 'notify_user' ? user : moderators).add(type);
    }
    final heading = FluxTheme.of(context).textTheme.titleSmall
        ?.copyWith(fontWeight: FontWeight.w600);
    return RadioGroup<FlagType>(
      groupValue: selected,
      onChanged: (type) {
        if (type != null) onChanged(type);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (user.isNotEmpty) ...[
            Text(context.l10n.post_flagMessageUser(username), style: heading),
            const SizedBox(height: 12),
            FluxListGroup(children: user.map(_option).toList()),
          ],
          if (moderators.isNotEmpty) ...[
            if (user.isNotEmpty) const SizedBox(height: 16),
            Text(context.l10n.post_flagNotifyModerators, style: heading),
            const SizedBox(height: 12),
            FluxListGroup(children: moderators.map(_option).toList()),
          ],
        ],
      ),
    );
  }

  Widget _option(FlagType type) {
    final name = type.name.replaceAll('%{username}', username);
    final hasTitle = (showNames && name.isNotEmpty) || type.description.isEmpty;
    final description = Builder(
      builder: (context) =>
          FluxdoRenderCallbacks.generic(
            heroTagNamespace: '${namespace}_flag_desc_${type.id}',
          ).render(
            cookedHtml: type.description.replaceAll('%{username}', username),
            baseTextStyle: DefaultTextStyle.of(context).style,
            selectionEnabled: false,
          ),
    );
    return FluxRadioRow<FlagType>.choice(
      key: ValueKey('$namespace-flag-option-${type.nameKey}'),
      value: type,
      // 描述中的社区准则等链接需要独立响应点击和读屏。
      mergeSemantics: false,
      title: hasTitle ? Text(name) : description,
      subtitle: hasTitle && type.description.isNotEmpty ? description : null,
    );
  }
}
