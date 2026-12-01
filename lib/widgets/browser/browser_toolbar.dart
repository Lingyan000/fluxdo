import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../services/browser_navigation.dart';
import 'browser_layout.dart';

class BrowserToolbar extends StatelessWidget implements PreferredSizeWidget {
  const BrowserToolbar({
    super.key,
    required this.title,
    required this.url,
    required this.startPage,
    required this.onAddressTap,
    required this.onMinimize,
    required this.onReload,
    required this.onHistory,
    required this.loading,
    required this.progress,
  });
  final String title, url;
  final bool startPage, loading;
  final double progress;
  final VoidCallback onAddressTap, onReload, onHistory;
  final VoidCallback? onMinimize;

  @override
  Size get preferredSize => const Size.fromHeight(66);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final host = browserDisplayHost(url);
    final twoLines =
        host.isNotEmpty &&
        title.isNotEmpty &&
        MediaQuery.textScalerOf(context).scale(13) <= 18;
    return Material(
      color: theme.colorScheme.surface,
      child: TopBarIconScope(
        child: SafeArea(
          bottom: false,
          child: Column(
            children: [
              SizedBox(
                height: 64,
                child: Row(
                  children: [
                    IconButton(
                      key: const ValueKey('browser-leading'),
                      tooltip: l10n.webview_minimize,
                      onPressed: onMinimize,
                      icon: const Icon(Symbols.keyboard_arrow_down_rounded),
                    ),
                    Expanded(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxWidth:
                                browserAddressMaxWidth -
                                browserAddressGutter * 2,
                          ),
                          child: SizedBox(
                            height: 48,
                            width: double.infinity,
                            child: startPage
                                ? Align(
                                    alignment: AlignmentDirectional.centerStart,
                                    child: Text(
                                      l10n.webview_browser,
                                      style: theme.textTheme.titleMedium,
                                    ),
                                  )
                                : InputFieldShell(
                                    key: const ValueKey(
                                      'browser-address-capsule',
                                    ),
                                    radius: 16,
                                    color:
                                        theme.colorScheme.surfaceContainerLow,
                                    child: Semantics(
                                      key: const ValueKey(
                                        'browser-address-display',
                                      ),
                                      button: true,
                                      label: l10n.webview_editAddress,
                                      child: InkWell(
                                        onTap: onAddressTap,
                                        borderRadius: context.shapes
                                            .borderRadius(16),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                          ),
                                          child: Row(
                                            children: [
                                              Icon(
                                                Uri.tryParse(url)?.scheme ==
                                                        'https'
                                                    ? Symbols.lock_rounded
                                                    : Symbols.info_rounded,
                                                size: 16,
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Column(
                                                  mainAxisAlignment:
                                                      MainAxisAlignment.center,
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      twoLines || host.isEmpty
                                                          ? (title.isEmpty
                                                                ? url
                                                                : title)
                                                          : host,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: theme
                                                          .textTheme
                                                          .labelLarge,
                                                    ),
                                                    if (twoLines)
                                                      Text(
                                                        host,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: theme
                                                            .textTheme
                                                            .labelSmall
                                                            ?.copyWith(
                                                              color: theme
                                                                  .colorScheme
                                                                  .onSurfaceVariant,
                                                            ),
                                                      ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: startPage
                          ? l10n.myBrowser_history
                          : loading
                          ? l10n.webview_stopLoading
                          : l10n.common_refresh,
                      onPressed: startPage ? onHistory : onReload,
                      icon: Icon(
                        startPage
                            ? Symbols.history_rounded
                            : loading
                            ? Symbols.close_rounded
                            : Symbols.refresh_rounded,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: 2,
                child: loading && !startPage
                    ? LinearProgressIndicator(
                        value: progress.clamp(0.0, 1.0),
                        minHeight: 2,
                      )
                    : const SizedBox.expand(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class BrowserAddressInput extends StatelessWidget {
  const BrowserAddressInput({
    super.key,
    required this.controller,
    required this.focus,
    required this.onSubmit,
    this.compact = false,
    this.searchIcon = false,
    this.expanded = false,
    this.trailing,
    this.onTap,
  });
  final TextEditingController controller;
  final FocusNode focus;
  final ValueChanged<String> onSubmit;
  final bool compact, searchIcon, expanded;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final height = compact ? 36.0 : 48.0;
    return TextField(
      key: const ValueKey('browser-address-input'),
      controller: controller,
      focusNode: focus,
      maxLines: expanded ? null : 1,
      minLines: expanded ? null : 1,
      expands: expanded,
      // 展开只改变排版，不切换键盘类型或输入连接。
      keyboardType: TextInputType.text,
      textInputAction: TextInputAction.go,
      autocorrect: false,
      enableSuggestions: false,
      textAlignVertical: expanded
          ? TextAlignVertical.top
          : TextAlignVertical.center,
      style: compact
          ? Theme.of(context).textTheme.bodyMedium
          : Theme.of(context).textTheme.bodyLarge,
      decoration: InputDecoration(
        hintText: context.l10n.webview_addressHint,
        isDense: compact,
        contentPadding: expanded
            ? const EdgeInsets.all(16)
            : EdgeInsetsDirectional.only(
                start: searchIcon
                    ? 0
                    : compact
                    ? 12
                    : 16,
              ),
        hintStyle: TextStyle(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        prefixIcon: searchIcon
            ? const Padding(
                padding: EdgeInsetsDirectional.only(start: 16, end: 10),
                child: Icon(Symbols.search_rounded, size: 22),
              )
            : null,
        prefixIconConstraints: searchIcon
            ? const BoxConstraints.tightFor(width: 48)
            : null,
        // 有无清空按钮时保持相同行高，首个字符不会改变光标位置。
        suffixIconConstraints: BoxConstraints(minHeight: height),
        suffixIcon: expanded
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (controller.text.isNotEmpty)
                    IconButton(
                      tooltip: context.l10n.common_clear,
                      constraints: BoxConstraints.tightFor(
                        width: height,
                        height: height,
                      ),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Symbols.close_rounded, size: 18),
                      onPressed: controller.clear,
                    )
                  else
                    SizedBox(width: 0, height: height),
                  ?trailing,
                ],
              ),
      ),
      onTap: onTap,
      onSubmitted: onSubmit,
    );
  }
}

/// 减少动画时直接布局，避免零时长 AnimatedSize 在 layout 中重入。
class BrowserAnimatedSize extends StatelessWidget {
  const BrowserAnimatedSize({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return MediaQuery.disableAnimationsOf(context) ||
            MediaQuery.reduceMotionOf(context)
        ? child
        : AnimatedSize(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            child: child,
          );
  }
}

class BrowserBottomToolbar extends StatelessWidget {
  const BrowserBottomToolbar({
    super.key,
    required this.canGoBack,
    required this.canGoForward,
    required this.startPage,
    required this.tabCount,
    required this.onBack,
    required this.onForward,
    required this.onHome,
    required this.onTabs,
    required this.onMenu,
  });
  final bool canGoBack, canGoForward, startPage;
  final int tabCount;
  final VoidCallback onBack, onForward, onHome, onTabs, onMenu;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final showLabels = MediaQuery.textScalerOf(context).scale(11) <= 15;
    Widget item(
      String label,
      Widget icon,
      VoidCallback? action, {
      Key? key,
      String? tooltip,
      bool selected = false,
    }) => Expanded(
      child: IconButton(
        key: key,
        tooltip: tooltip ?? label,
        onPressed: action,
        color: selected ? context.emphasis.selected : null,
        padding: const EdgeInsets.symmetric(horizontal: 2),
        icon: ExcludeSemantics(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              icon,
              if (showLabels)
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: action == null
                        ? theme.disabledColor
                        : selected
                        ? context.emphasis.selected
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    return Material(
      color: theme.colorScheme.surface,
      child: SafeArea(
        top: false,
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SizedBox(
              height: 56,
              child: Row(
                children: [
                  item(
                    l10n.webview_goBack,
                    const Icon(Symbols.chevron_left_rounded),
                    canGoBack ? onBack : null,
                  ),
                  item(
                    l10n.webview_goForward,
                    const Icon(Symbols.chevron_right_rounded),
                    canGoForward ? onForward : null,
                  ),
                  item(
                    l10n.webview_startPage,
                    const Icon(Symbols.home_rounded),
                    onHome,
                    selected: startPage,
                  ),
                  item(
                    l10n.webview_tabsLabel,
                    const Icon(Symbols.filter_none_rounded),
                    onTabs,
                    key: const ValueKey('browser-tabs-button'),
                    tooltip: l10n.webview_minimizedCount(tabCount),
                  ),
                  item(
                    l10n.webview_menuLabel,
                    const Icon(Symbols.menu_rounded),
                    onMenu,
                    key: const ValueKey('browser-menu'),
                    tooltip: l10n.common_more,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
