import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/shortcut_binding.dart';
import 'package:fluxdo/providers/shortcut_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/keyboard_shortcut_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum _RegistrationKind { searchSurface, detailScope, inactiveDetailScope }

class _ShortcutTextFieldHost extends ConsumerStatefulWidget {
  const _ShortcutTextFieldHost({
    required this.kind,
    required this.onClose,
    this.body,
    this.onNext,
  });

  final _RegistrationKind kind;
  final Widget? body;
  final VoidCallback onClose;
  final VoidCallback? onNext;

  @override
  ConsumerState<_ShortcutTextFieldHost> createState() =>
      _ShortcutTextFieldHostState();
}

class _ShortcutTextFieldHostState
    extends ConsumerState<_ShortcutTextFieldHost> {
  ShortcutSurfaceBinding? _surfaceBinding;
  ShortcutScopeBinding? _scopeBinding;
  bool _registrationScheduled = false;

  @override
  void initState() {
    super.initState();
    switch (widget.kind) {
      case _RegistrationKind.searchSurface:
        _surfaceBinding = ShortcutSurfaceBinding(
          ref: ref,
          id: 'test.search',
          triggerAction: ShortcutAction.openSearch,
          kind: ShortcutSurfaceKind.route,
        );
      case _RegistrationKind.detailScope:
        _scopeBinding = ShortcutScopeBinding(
          ref: ref,
          scope: ShortcutScope.detail,
        );
      case _RegistrationKind.inactiveDetailScope:
        // 模拟 IndexedStack 非活跃 tab 的注册:enabled 恒 false
        _scopeBinding = ShortcutScopeBinding(
          ref: ref,
          scope: ShortcutScope.detail,
          enabled: () => false,
        );
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_registrationScheduled) return;
    _registrationScheduled = true;
    switch (widget.kind) {
      case _RegistrationKind.searchSurface:
        _surfaceBinding!.registerDeferred(context, onClose: widget.onClose);
      case _RegistrationKind.detailScope:
      case _RegistrationKind.inactiveDetailScope:
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          ref.read(activePaneProvider.notifier).state = ActivePane.detail;
          _scopeBinding!.register(context, {
            ShortcutAction.closeOverlay: widget.onClose,
            if (widget.onNext != null) ShortcutAction.nextItem: widget.onNext!,
          });
        });
    }
  }

  @override
  void dispose() {
    _surfaceBinding?.dispose();
    _scopeBinding?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FluxScaffold(
      body: widget.body ?? const FluxTextField(autofocus: true),
    );
  }
}

Future<void> _pumpShortcutHost(
  WidgetTester tester, {
  required _RegistrationKind kind,
  required VoidCallback onClose,
  Widget? body,
  VoidCallback? onNext,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final navigatorKey = GlobalKey<NavigatorState>();

  await tester.pumpWidget(
    ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: KeyboardShortcutHandler(
        navigatorKey: navigatorKey,
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            home: _ShortcutTextFieldHost(
              kind: kind,
              onClose: onClose,
              body: body,
              onNext: onNext,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => PlatformUtils.debugDesktopOverride = true);
  tearDown(() => PlatformUtils.debugDesktopOverride = null);

  testWidgets('快捷键帮助无匹配时仅在输入框保留搜索词，清空后恢复列表', (tester) async {
    await _pumpShortcutHost(
      tester,
      kind: _RegistrationKind.detailScope,
      onClose: () {},
      body: const SizedBox.shrink(),
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.slash);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();

    final search = find.byType(EditableText);
    final l = tester.element(search).l10n;
    expect(find.text(l.shortcuts_navigation), findsOneWidget);
    await tester.enterText(search, '  no-such-shortcut  ');
    await tester.pumpAndSettle();
    final empty = find.widgetWithText(AppEmptyState, l.settings_searchEmpty);
    expect(
      tester.widget<AppEmptyState>(empty).layout,
      FluxEmptyStateLayout.compact,
    );
    expect(find.text('“no-such-shortcut”'), findsNothing);
    expect(
      find.descendant(of: empty, matching: find.byType(AppEmptyIcon)),
      findsNothing,
    );
    expect(
      tester.widget<EditableText>(search).controller.text,
      '  no-such-shortcut  ',
    );
    await tester.tap(
      find.byTooltip(
        ControlLocalizations.of(tester.element(search)).deleteButtonTooltip,
      ),
    );
    await tester.pumpAndSettle();
    expect(empty, findsNothing);
    expect(find.text(l.shortcuts_navigation), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(search, findsNothing);
  });

  testWidgets('原位编辑时 Esc 只退出编辑，不触发外层快捷键', (tester) async {
    var pageCloses = 0;
    var cancels = 0;
    await _pumpShortcutHost(
      tester,
      kind: _RegistrationKind.detailScope,
      onClose: () => pageCloses++,
      body: FluxInlineTextEditor(
        initialValue: '旧名称',
        label: '名称',
        saveLabel: '保存',
        cancelLabel: '取消',
        onSave: (_) async => true,
        onClose: () => cancels++,
      ),
    );
    await tester.enterText(find.byType(EditableText), '未保存');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(cancels, 1);
    expect(pageCloses, 0);
  });

  testWidgets('搜索页文本框聚焦时 Esc 仍关闭搜索页', (tester) async {
    var closeCalls = 0;
    await _pumpShortcutHost(
      tester,
      kind: _RegistrationKind.searchSurface,
      onClose: () => closeCalls++,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    expect(closeCalls, 1);
  });

  testWidgets('IME 组字期间 Esc 不关闭界面，组字结束后恢复关闭语义', (tester) async {
    var closeCalls = 0;
    await _pumpShortcutHost(
      tester,
      kind: _RegistrationKind.searchSurface,
      onClose: () => closeCalls++,
    );

    // 模拟不合规输入法:组字中（composing 区间有效）Esc 被原样放行到框架
    await tester.showKeyboard(find.byType(FluxTextField));
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'nihao',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5),
      ),
    );
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(closeCalls, 0, reason: '组字中 Esc 的语义是取消候选,不能关闭界面');

    // 组字结束（候选上屏/取消,composing 清空）后 Esc 恢复关闭语义
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '你好',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(closeCalls, 1);
  });

  testWidgets('详情文本框只放行 Esc，不抢占可打印字符快捷键', (tester) async {
    var closeCalls = 0;
    var nextCalls = 0;
    await _pumpShortcutHost(
      tester,
      kind: _RegistrationKind.detailScope,
      onClose: () => closeCalls++,
      onNext: () => nextCalls++,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    expect(nextCalls, 0);
    expect(closeCalls, 1);
  });

  testWidgets('活跃面板在 master 时 Esc 回退到 detail 的 closeOverlay', (tester) async {
    var closeCalls = 0;
    var nextCalls = 0;
    await _pumpShortcutHost(
      tester,
      kind: _RegistrationKind.detailScope,
      onClose: () => closeCalls++,
      onNext: () => nextCalls++,
    );

    // 焦点/活跃面板切到左栏列表——master 侧没有注册 closeOverlay,
    // Esc 应回退命中 detail 的关闭回调(关掉右栏);导航动作不回退。
    final element = tester.element(find.byType(FluxTextField));
    final container = ProviderScope.containerOf(element, listen: false);
    container.read(activePaneProvider.notifier).state = ActivePane.master;

    await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    expect(nextCalls, 0, reason: '导航动作严格按活跃面板分发,不回退');
    expect(closeCalls, 1, reason: 'closeOverlay 在 master 未注册时回退 detail');
  });

  testWidgets('enabled=false 的注册不参与分发(非活跃 tab 不截胡按键)', (tester) async {
    var closeCalls = 0;
    await _pumpShortcutHost(
      tester,
      kind: _RegistrationKind.inactiveDetailScope,
      onClose: () => closeCalls++,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    expect(
      closeCalls,
      0,
      reason: 'IndexedStack 非活跃 tab 的注册必须失效,否则截胡活跃 tab 的 ESC',
    );
  });
}
