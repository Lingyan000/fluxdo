import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';

/// 在原顶栏位置进入页内搜索。清除只编辑文字，关闭才离开搜索。
abstract final class InlineSearchBar {
  /// 保留原页面标题时，搜索框和标题共用顶栏背景。
  static PreferredSizeWidget bottom(
    BuildContext context, {
    required TextEditingController controller,
    required String hintText,
    required ValueChanged<String> onChanged,
  }) => PreferredSize(
    preferredSize: const Size.fromHeight(FluxSpacing.touchTarget + 16),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: _field(
        context,
        controller: controller,
        hintText: hintText,
        onChanged: onChanged,
      ),
    ),
  );

  static FluxSearchBar _field(
    BuildContext context, {
    required TextEditingController controller,
    FocusNode? focusNode,
    bool autofocus = false,
    required String hintText,
    ValueChanged<String>? onSubmitted,
    ValueChanged<String>? onChanged,
  }) => FluxSearchBar(
    controller: controller,
    focusNode: focusNode,
    autofocus: autofocus,
    hintText: hintText,
    constraints: const BoxConstraints.tightFor(height: FluxSpacing.touchTarget),
    leading: AppIcon(
      AppIcons.magnifier,
      size: 20,
      color: FluxTheme.of(context).colors.secondary,
    ),
    onSubmitted: onSubmitted,
    onChanged: onChanged,
    trailing: [
      ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, value, _) => value.text.isEmpty
            ? const SizedBox.shrink()
            : TextFieldTapRegion(
                child: FluxIconButton(
                  icon: AppIcon(AppIcons.cancelCircle, size: 20, fill: 1),
                  label: context.l10n.common_clear,
                  onPressed: () {
                    controller.clear();
                    (onChanged ?? onSubmitted!)('');
                    focusNode?.requestFocus();
                  },
                ),
              ),
      ),
    ],
  );

  static FluxPageBar pageBar(
    BuildContext context, {
    required TextEditingController controller,
    FocusNode? focusNode,
    bool autofocus = true,
    required String hintText,
    ValueChanged<String>? onSubmitted,
    required VoidCallback onClose,
    ValueChanged<String>? onChanged,
    List<Widget> actions = const [],
    PreferredSizeWidget? bottom,
    Color? backgroundColor,
    bool scrollResults = false,
  }) {
    assert(onChanged != null || onSubmitted != null);
    return FluxPageBar(
      mode: FluxPageBarMode.search,
      automaticallyImplyLeading: false,
      backgroundMode: scrollResults
          ? FluxBarTheme.of(context).backgroundMode ?? FluxBarBackground.blur
          : FluxBarBackground.solid,
      backgroundColor: backgroundColor,
      bottom: bottom,
      title: _field(
        context,
        controller: controller,
        focusNode: focusNode,
        autofocus: autofocus,
        hintText: hintText,
        onSubmitted: onSubmitted,
        onChanged: onChanged,
      ),
      actions: [
        ...actions,
        FluxIconButton(
          icon: AppIcon(AppIcons.close),
          label: context.l10n.common_close,
          onPressed: onClose,
        ),
      ],
    );
  }
}
