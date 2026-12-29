/// 上下文工具栏协调器与桌面端 Roving 焦点漫游组件。
///
/// 职责：
/// 1. [ComposerContextToolbarCoordinator]：管理移动端底部主工具栏的上下文原地替换，
///    通过归属锁确保旧来源晚到的清空回调绝不误伤已切换的新上下文工具栏；
///    同时统一维护桌面端上下文浮条的焦点域集合，供 `Tab` 穿梭与失焦保护使用。
/// 2. [ComposerReplacedToolbarBar]：移动端上下文替换条统一外壳，最左侧固定不抢焦点的
///    `<` 返回键，点击退回主工具栏而不收起软键盘。
/// 3. [RovingToolbarFocusScope]：桌面端上下文浮条通用焦点漫游封装，支持 `←` / `→`
///    循环漫游（自动跳过分隔符与禁用按钮）、`Tab` 越界回焦正文与 `Esc` 关闭回焦。
library;

import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/editor.dart'
    show primaryModifierHeld, shiftModifierHeld;
import 'package:flutter/widgets.dart';

import '../../../l10n/s.dart';
import '../composer_tool_style.dart';

/// 底部主工具栏的上下文替换规格。
class ComposerReplacedToolbarSpec {
  const ComposerReplacedToolbarSpec({
    required this.id,
    required this.builder,
    this.showBackButton = true,
    this.backTooltip,
    this.onBack,
  });

  /// 稳定标识，便于状态辨识与自动化测试定位。
  final String id;

  /// 构建替换工具栏内容（当 [showBackButton] 为 true 时位于左侧 `<` 键右侧）。
  final WidgetBuilder builder;

  /// 是否在最左侧统一展示不抢焦点的 `<` 返回按钮。
  final bool showBackButton;

  /// 返回按钮提示文案，留空时默认使用本地化「返回」。
  final String? backTooltip;

  /// 点击左侧 `<` 返回按钮时的前置回调（协调器随后会释放对应归属锁）。
  final VoidCallback? onBack;
}

/// 带归属锁的上下文工具栏协调器。
///
/// - 移动端：维护单个替换槽位 `(owner, spec)`，`clearToolbar(owner: ...)` 仅在当前
///   归属者匹配时生效，避免链接直切对象（图片/卡片）时旧回调晚到误清当前工具栏；
/// - 桌面端：登记当前活跃的上下文浮条焦点域（链接浮条、对象浮条等），统一回答
///   「焦点是否在上下文浮条内」与「裸 `Tab` 应进入哪条浮条」。
class ComposerContextToolbarCoordinator extends ChangeNotifier {
  Object? _owner;
  ComposerReplacedToolbarSpec? _spec;
  int _revision = 0;

  /// 桌面端活跃上下文浮条焦点域（按最近注册顺序排列，尾部优先级最高）。
  final Map<Object, FocusScopeNode> _desktopScopes = <Object, FocusScopeNode>{};

  /// 当前生效的替换工具栏规格；为 null 表示展示默认主工具栏。
  ComposerReplacedToolbarSpec? get activeSpec => _spec;

  /// 当前持有底部替换工具栏的归属者令牌。
  Object? get activeOwner => _owner;

  /// 当前底部主工具栏是否处于被上下文替换状态。
  bool get isReplaced => _spec != null;

  /// 变更版本号，供订阅者在同 owner 内容刷新时触发局部重建。
  int get revision => _revision;

  /// 原地替换底部主工具栏并接管归属权。
  void replaceToolbar(
    ComposerReplacedToolbarSpec spec, {
    required Object owner,
  }) {
    _owner = owner;
    _spec = spec;
    _revision++;
    notifyListeners();
  }

  /// 归属锁校验清空：仅当当前归属者与 [owner] 一致时才退回主工具栏。
  ///
  /// 返回 `true` 表示本次确实执行了清空；返回 `false` 表示归属已易主或本就为空，
  /// 本次晚到的清空被安全忽略。
  bool clearToolbar({required Object owner}) {
    if (_owner == null || _owner != owner) return false;
    _owner = null;
    _spec = null;
    _revision++;
    notifyListeners();
    return true;
  }

  /// 同归属者内部状态变化（如「加载预览」进入转圈态）时请求刷新当前替换条。
  void notifyToolbarChanged({required Object owner}) {
    if (_owner == null || _owner != owner) return;
    _revision++;
    notifyListeners();
  }

  /// 登记桌面端活跃上下文浮条焦点域（重复登记会将其提升为最新优先项）。
  void registerDesktopFocusScope(
    FocusScopeNode scope, {
    required Object owner,
  }) {
    _desktopScopes.remove(owner);
    _desktopScopes[owner] = scope;
  }

  /// 注销桌面端上下文浮条焦点域（仅当登记记录仍属于 [owner] 且匹配时移除）。
  void unregisterDesktopFocusScope({
    required Object owner,
    FocusScopeNode? scope,
  }) {
    final current = _desktopScopes[owner];
    if (current == null) return;
    if (scope != null && !identical(current, scope)) return;
    _desktopScopes.remove(owner);
  }

  /// 当前是否存在已挂载的桌面端上下文浮条。
  bool get hasActiveDesktopToolbar =>
      _desktopScopes.values.any((scope) => scope.context != null);

  /// 焦点是否正停留在任意已登记的桌面端上下文浮条内部。
  bool get hasDesktopToolbarFocus =>
      _desktopScopes.values.any((scope) => scope.hasFocus);

  /// 将键盘焦点送入当前最活跃桌面端上下文浮条的首个可操作按钮。
  bool focusActiveDesktopToolbar() {
    final scopes = _desktopScopes.values.toList(growable: false);
    for (var i = scopes.length - 1; i >= 0; i--) {
      final scope = scopes[i];
      if (scope.context == null) continue;
      if (focusFirstRovingToolbarItem(scope)) return true;
    }
    return false;
  }

  /// 会话重建或销毁时的无条件复位。
  void reset() {
    final changed = _spec != null || _owner != null;
    _owner = null;
    _spec = null;
    _desktopScopes.clear();
    if (changed) {
      _revision++;
      notifyListeners();
    }
  }
}

/// 收集 [scope] 内按阅读顺序排列的可聚焦、未禁用控件节点（自动跳过分隔符与禁用项）。
List<FocusNode> rovingToolbarFocusableNodes(FocusScopeNode scope) {
  final candidates = scope.traversalDescendants
      .where(
        (node) =>
            node.canRequestFocus && !node.skipTraversal && node.context != null,
      )
      .toList(growable: false);
  if (candidates.length <= 1) return candidates;
  return ReadingOrderTraversalPolicy()
      .sortDescendants(candidates, scope)
      .toList(growable: false);
}

/// 将焦点送入 [scope] 内首个可操作按钮；若当前无可用按钮返回 false。
bool focusFirstRovingToolbarItem(FocusScopeNode scope) {
  final nodes = rovingToolbarFocusableNodes(scope);
  if (nodes.isEmpty) return false;
  nodes.first.requestFocus();
  return true;
}

/// 桌面端上下文浮条通用 Roving 键盘漫游焦点域。
///
/// 交互契约：
/// - `→` / `←`：在条内可聚焦按钮间循环漫游，自动跳过分隔符与禁用按钮；
/// - `Tab` / `Shift+Tab`：顺序遍历条内按钮，越过末尾或开头时调用 [onReturnToEditor]
///   将焦点立即还回正文；
/// - `Esc`：调用 [onEscape] 关闭浮条并还回正文焦点。
class RovingToolbarFocusScope extends StatelessWidget {
  const RovingToolbarFocusScope({
    super.key,
    required this.node,
    required this.child,
    this.enabled = true,
    this.onReturnToEditor,
    this.onEscape,
  });

  final FocusScopeNode node;
  final Widget child;
  final bool enabled;
  final VoidCallback? onReturnToEditor;
  final VoidCallback? onEscape;

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (!enabled) return KeyEventResult.ignored;
    final isDown = event is KeyDownEvent;
    final isRepeat = event is KeyRepeatEvent;
    if (!isDown && !isRepeat) return KeyEventResult.ignored;

    final hasAlt = HardwareKeyboard.instance.isAltPressed;
    final hasPrimary = primaryModifierHeld(event);

    if (isDown && event.logicalKey == LogicalKeyboardKey.escape) {
      if (onEscape != null) {
        onEscape!();
      } else {
        onReturnToEditor?.call();
      }
      return KeyEventResult.handled;
    }

    if (hasAlt || hasPrimary) return KeyEventResult.ignored;

    if (!shiftModifierHeld() &&
        (event.logicalKey == LogicalKeyboardKey.arrowRight ||
            event.logicalKey == LogicalKeyboardKey.arrowLeft)) {
      final nodes = rovingToolbarFocusableNodes(node);
      if (nodes.isEmpty) return KeyEventResult.ignored;
      final current = FocusManager.instance.primaryFocus;
      final index = current == null ? -1 : nodes.indexOf(current);
      final forward = event.logicalKey == LogicalKeyboardKey.arrowRight;
      final nextIndex = switch (index) {
        < 0 => forward ? 0 : nodes.length - 1,
        _ =>
          forward
              ? (index + 1) % nodes.length
              : (index - 1 + nodes.length) % nodes.length,
      };
      nodes[nextIndex].requestFocus();
      return KeyEventResult.handled;
    }

    if (isDown && event.logicalKey == LogicalKeyboardKey.tab) {
      final nodes = rovingToolbarFocusableNodes(node);
      if (nodes.isEmpty) {
        onReturnToEditor?.call();
        return KeyEventResult.handled;
      }
      final current = FocusManager.instance.primaryFocus;
      final index = current == null ? -1 : nodes.indexOf(current);
      if (shiftModifierHeld()) {
        if (index <= 0) {
          onReturnToEditor?.call();
        } else {
          nodes[index - 1].requestFocus();
        }
      } else {
        if (index < 0) {
          nodes.first.requestFocus();
        } else if (index + 1 < nodes.length) {
          nodes[index + 1].requestFocus();
        } else {
          onReturnToEditor?.call();
        }
      }
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return FocusScope(
      node: node,
      onKeyEvent: _handleKeyEvent,
      child: FocusTraversalGroup(
        policy: ReadingOrderTraversalPolicy(),
        child: child,
      ),
    );
  }
}

/// 移动端底部上下文替换工具栏外壳。
///
/// 最左侧固定 `<` 返回按钮，包裹在 [TextFieldTapRegion] 中且禁用自身聚焦，
/// 点击后立即退回主工具栏而不使正文失焦或收起软键盘。
class ComposerReplacedToolbarBar extends StatefulWidget {
  const ComposerReplacedToolbarBar({
    super.key,
    required this.coordinator,
    required this.spec,
    required this.owner,
  });

  final ComposerContextToolbarCoordinator coordinator;
  final ComposerReplacedToolbarSpec spec;
  final Object owner;

  @override
  State<ComposerReplacedToolbarBar> createState() =>
      _ComposerReplacedToolbarBarState();
}

class _ComposerReplacedToolbarBarState
    extends State<ComposerReplacedToolbarBar> {
  final FocusNode _backFocusNode = FocusNode(
    canRequestFocus: false,
    skipTraversal: true,
    debugLabel: 'ComposerContextToolbarBack',
  );

  @override
  void dispose() {
    _backFocusNode.dispose();
    super.dispose();
  }

  void _handleBack() {
    widget.spec.onBack?.call();
    widget.coordinator.clearToolbar(owner: widget.owner);
  }

  @override
  Widget build(BuildContext context) {
    final spec = widget.spec;
    return TextFieldTapRegion(
      child: KeyedSubtree(
        key: ValueKey('composer-replaced-toolbar-${spec.id}'),
        child: spec.showBackButton
            ? Row(
                children: [
                  FluxIconButton(
                    key: const ValueKey('composer-context-toolbar-back'),
                    focusNode: _backFocusNode,
                    label: spec.backTooltip ?? S.current.common_back,
                    onPressed: _handleBack,
                    icon: AppIcon(AppIcons.chevronLeft, size: 22),
                  ),
                  const ComposerToolbarDivider(),
                  Expanded(child: Builder(builder: spec.builder)),
                ],
              )
            : Builder(builder: spec.builder),
      ),
    );
  }
}
