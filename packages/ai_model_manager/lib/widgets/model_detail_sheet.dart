import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';

import '../l10n/ai_l10n.dart';
import '../models/ai_provider.dart';
import '../services/toast_delegate.dart';
import '../utils/dialog_utils.dart';
import '../utils/model_capabilities.dart';

/// 编辑已有模型，返回编辑后的 [AiModel]，取消返回 null。
Future<AiModel?> showModelDetailSheet(
  BuildContext context, {
  required AiModel model,
}) =>
    _showModelSheet(context, model: model);

/// 新建模型，返回创建的 [AiModel]，取消返回 null。
Future<AiModel?> showCreateModelSheet(BuildContext context) =>
    _showModelSheet(context);

Future<AiModel?> _showModelSheet(BuildContext context, {AiModel? model}) {
  return showAppBottomSheet<AiModel>(
    context: context,
    useSafeArea: true,
    builder: (_) => _ModelDetailSheet(model: model),
  );
}

class _ModelDetailSheet extends StatefulWidget {
  const _ModelDetailSheet({required this.model});

  final AiModel? model;

  @override
  State<_ModelDetailSheet> createState() => _ModelDetailSheetState();
}

class _ModelDetailSheetState extends State<_ModelDetailSheet> {
  late TextEditingController _idCtrl;
  late TextEditingController _nameCtrl;
  bool _nameEdited = false;
  bool _showAdvanced = false;

  final Set<Modality> _input = {};
  final Set<Modality> _output = {};
  final Set<ModelAbility> _abilities = {};

  bool _userEdited = false;

  @override
  void initState() {
    super.initState();
    final m = widget.model;
    _idCtrl = TextEditingController(text: m?.id ?? '');
    _nameCtrl = TextEditingController(text: m?.name ?? '');
    if (m != null) {
      _input.addAll(m.input);
      _output.addAll(m.output);
      _abilities.addAll(m.abilities);
      _userEdited = m.capabilitiesUserEdited;
      _showAdvanced = true;
    } else {
      _input.add(Modality.text);
      _output.add(Modality.text);
    }
  }

  @override
  void dispose() {
    _idCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  void _inferFromId() {
    final id = _idCtrl.text.trim();
    if (id.isEmpty) return;
    final inferred = ModelCapabilities.infer(AiModel(id: id));
    setState(() {
      _input
        ..clear()
        ..addAll(inferred.input);
      _output
        ..clear()
        ..addAll(inferred.output);
      _abilities
        ..clear()
        ..addAll(inferred.abilities);
    });
  }

  void _save() {
    final id = _idCtrl.text.trim();
    if (id.isEmpty) {
      AiToastDelegate.showInfo(AiL10n.current.modelDetailIdRequired);
      return;
    }
    final inputList = _input.toList()
      ..sort((a, b) => a.index.compareTo(b.index));
    final outputList = _output.toList()
      ..sort((a, b) => a.index.compareTo(b.index));
    final abilitiesList = _abilities.toList()
      ..sort((a, b) => a.index.compareTo(b.index));

    final name = _nameCtrl.text.trim();
    final result = AiModel(
      id: id,
      name: name.isEmpty ? null : name,
      enabled: widget.model?.enabled ?? true,
      input: inputList,
      output: outputList,
      abilities: abilitiesList,
      capabilitiesUserEdited: _userEdited,
    );
    Navigator.of(context).pop(result);
  }

  void _resetToAuto() {
    final id = _idCtrl.text.trim();
    if (id.isEmpty) return;
    final inferred = ModelCapabilities.infer(AiModel(id: id));
    setState(() {
      _input
        ..clear()
        ..addAll(inferred.input);
      _output
        ..clear()
        ..addAll(inferred.output);
      _abilities
        ..clear()
        ..addAll(inferred.abilities);
      _userEdited = false;
    });
    AiToastDelegate.showInfo(AiL10n.current.capabilityResetSnack);
  }

  void _markEdited() {
    if (!_userEdited) setState(() => _userEdited = true);
  }

  FluxInputDecoration _inputDeco(BuildContext context, String? hint,
      {Widget? suffix}) {
    return FluxInputDecoration(hintText: hint, suffixIcon: suffix);
  }

  @override
  Widget build(BuildContext context) {
    final cs = FluxTheme.of(context).colorScheme;
    final isNew = widget.model == null;

    return FluxResizableSheet.scrollable(
      initialSize: isNew && !_showAdvanced ? 0.45 : 0.7,
      title: Text(
        isNew
            ? AiL10n.current.modelDetailAddTitle
            : AiL10n.current.modelDetailTitle,
      ),
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
        child: FluxButton(
          onPressed: _save,
          icon: AppIcon(isNew ? AppIcons.add : AppIcons.check, size: 20),
          style: FluxButtonStyle.fixed(
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(14),
            ),
          ),
          child: Text(
            isNew
                ? AiL10n.current.modelDetailAddTitle
                : AiL10n.current.modelDetailConfirm,
          ),
        ),
      ),
      builder: (context, scrollController) => ListView(
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
        children: [
          // 模型 ID
          _label(context, AiL10n.current.modelDetailIdLabel),
          const SizedBox(height: 6),
          FluxTextField(
            controller: _idCtrl,
            readOnly: !isNew,
            autofocus: isNew,
            style: TextStyle(
              color: isNew ? null : cs.onSurface.withValues(alpha: 0.6),
            ),
            onChanged: isNew
                ? (v) {
                    if (!_nameEdited) _nameCtrl.text = v;
                    _inferFromId();
                  }
                : null,
            decoration: _inputDeco(
              context,
              AiL10n.current.modelDetailIdHint,
              suffix: isNew
                  ? null
                  : _CopyButton(
                      onTap: () {
                        final text = _idCtrl.text.trim();
                        if (text.isEmpty) return;
                        Clipboard.setData(ClipboardData(text: text));
                        AiToastDelegate.showSuccess(
                          AiL10n.current.modelDetailIdCopied,
                        );
                      },
                    ),
            ),
          ),
          const SizedBox(height: 14),
          // 显示名称
          _label(context, AiL10n.current.modelDetailNameLabel),
          const SizedBox(height: 6),
          FluxTextField(
            controller: _nameCtrl,
            onChanged: (_) {
              if (!_nameEdited) setState(() => _nameEdited = true);
            },
            decoration: _inputDeco(context, null),
          ),
          // 能力标签预览（新建模式折叠时）
          if (isNew && !_showAdvanced) ...[
            const SizedBox(height: 16),
            _CapabilityPreview(
              input: _input,
              output: _output,
              abilities: _abilities,
              onExpand: () => setState(() => _showAdvanced = true),
            ),
          ],
          // 能力编辑区
          if (_showAdvanced) ...[
            const SizedBox(height: 20),
            _label(context, AiL10n.current.modelDetailInputLabel),
            const SizedBox(height: 6),
            _SegmentedMulti(
              options: [
                AiL10n.current.modelDetailTextMode,
                AiL10n.current.modelDetailImageMode,
              ],
              isSelected: [
                _input.contains(Modality.text),
                _input.contains(Modality.image),
              ],
              onChanged: (idx) {
                setState(() {
                  final mod = idx == 0 ? Modality.text : Modality.image;
                  if (_input.contains(mod)) {
                    _input.remove(mod);
                    if (_input.isEmpty) _input.add(Modality.text);
                  } else {
                    _input.add(mod);
                  }
                });
                _markEdited();
              },
            ),
            const SizedBox(height: 12),
            _label(context, AiL10n.current.modelDetailOutputLabel),
            const SizedBox(height: 6),
            _SegmentedMulti(
              options: [
                AiL10n.current.modelDetailTextMode,
                AiL10n.current.modelDetailImageMode,
              ],
              isSelected: [
                _output.contains(Modality.text),
                _output.contains(Modality.image),
              ],
              onChanged: (idx) {
                setState(() {
                  final mod = idx == 0 ? Modality.text : Modality.image;
                  if (_output.contains(mod)) {
                    _output.remove(mod);
                    if (_output.isEmpty) _output.add(Modality.text);
                  } else {
                    _output.add(mod);
                  }
                });
                _markEdited();
              },
            ),
            const SizedBox(height: 12),
            _label(context, AiL10n.current.modelDetailAbilitiesLabel),
            const SizedBox(height: 6),
            _SegmentedMulti(
              options: [
                AiL10n.current.modelDetailToolAbility,
                AiL10n.current.modelDetailReasoningAbility,
              ],
              isSelected: [
                _abilities.contains(ModelAbility.tool),
                _abilities.contains(ModelAbility.reasoning),
              ],
              allowEmpty: true,
              onChanged: (idx) {
                setState(() {
                  final ab = idx == 0
                      ? ModelAbility.tool
                      : ModelAbility.reasoning;
                  if (_abilities.contains(ab)) {
                    _abilities.remove(ab);
                  } else {
                    _abilities.add(ab);
                  }
                });
                _markEdited();
              },
            ),
            if (_userEdited) ...[
              const SizedBox(height: 16),
              Center(
                child: FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: _resetToAuto,
                  icon: AppIcon(AppIcons.reset, size: 18),
                  child: Text(AiL10n.current.modelDetailResetAuto),
                ),
              ),
            ],
          ],
          const SizedBox(height: 12),
        ],
      ),
    );
  }

  Widget _label(BuildContext context, String text) => Text(
        text,
        style: TextStyle(
          fontSize: 13,
          color: FluxTheme.of(context).colorScheme.onSurface.withValues(alpha: 0.8),
        ),
      );
}

/// 新建模式的能力预览条：展示自动推断结果 + 展开按钮
class _CapabilityPreview extends StatelessWidget {
  const _CapabilityPreview({
    required this.input,
    required this.output,
    required this.abilities,
    required this.onExpand,
  });

  final Set<Modality> input;
  final Set<Modality> output;
  final Set<ModelAbility> abilities;
  final VoidCallback onExpand;

  @override
  Widget build(BuildContext context) {
    final cs = FluxTheme.of(context).colorScheme;
    final isDark = FluxTheme.of(context).brightness == Brightness.dark;
    final chips = <Widget>[];

    String modName(Modality m) => m == Modality.text
        ? AiL10n.current.modelDetailTextMode
        : AiL10n.current.modelDetailImageMode;

    for (final m in input) {
      if (m == Modality.image) {
        chips.add(_miniChip(
            context,
            '${AiL10n.current.modelDetailInputLabel}: ${modName(m)}',
            cs.tertiary,
            isDark));
      }
    }
    for (final m in output) {
      if (m == Modality.image) {
        chips.add(_miniChip(
            context,
            '${AiL10n.current.modelDetailOutputLabel}: ${modName(m)}',
            cs.secondary,
            isDark));
      }
    }
    for (final a in abilities) {
      final label = a == ModelAbility.tool
          ? AiL10n.current.modelDetailToolAbility
          : AiL10n.current.modelDetailReasoningAbility;
      chips.add(_miniChip(context, label, cs.primary, isDark));
    }

    return FluxPressable(
      shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(12)),
      onTap: onExpand,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: ShapeDecoration(
          color: cs.surfaceContainerHigh,
          shape: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(12),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: chips.isEmpty
                  ? Text(
                      AiL10n.current.modelDetailAbilitiesLabel,
                      style: TextStyle(
                        fontSize: 13,
                        color: cs.onSurface.withValues(alpha: 0.5),
                      ),
                    )
                  : Wrap(spacing: 6, runSpacing: 4, children: chips),
            ),
            AppIcon(AppIcons.tune, size: 18, color: cs.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  Widget _miniChip(
      BuildContext context, String label, Color color, bool isDark) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: ShapeDecoration(
        color: isDark
            ? color.withValues(alpha: 0.2)
            : color.withValues(alpha: 0.12),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(999),
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          color: isDark ? color : color.withValues(alpha: 0.9),
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

/// 参考 Kelivo _SegmentedMulti：多选分段控件
class _SegmentedMulti extends StatelessWidget {
  const _SegmentedMulti({
    required this.options,
    required this.isSelected,
    required this.onChanged,
    this.allowEmpty = false,
  });

  final List<String> options;
  final List<bool> isSelected;
  final ValueChanged<int> onChanged;
  final bool allowEmpty;

  @override
  Widget build(BuildContext context) {
    assert(options.length == isSelected.length);
    final cs = FluxTheme.of(context).colorScheme;
    final isDark = FluxTheme.of(context).brightness == Brightness.dark;
    final bool allSelected =
        isSelected.isNotEmpty && isSelected.every((e) => e);

    final base = cs.surfaceContainerHigh;
    final sel = isDark
        ? cs.primary.withValues(alpha: 0.20)
        : cs.primary.withValues(alpha: 0.14);
    final r = context.shapes.borderRadius(12);

    return DecoratedBox(
      decoration: ShapeDecoration(
        color: base,
        shape: RoundedSuperellipseBorder(
          borderRadius: r,
          side: BorderSide(
            color: cs.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
      ),
      child: ClipRSuperellipse(
        borderRadius: r,
        child: Stack(
          children: [
            if (allSelected)
              Positioned.fill(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  decoration: ShapeDecoration(
                    color: sel,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: r,
                    ),
                  ),
                ),
              ),
            Row(
              children: [
                for (int i = 0; i < options.length; i++)
                  Expanded(
                    child: FluxPressable(
                      pressedColor: FluxSwatches.transparent,
                      onTap: () => onChanged(i),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: ShapeDecoration(
                          color: allSelected
                              ? FluxSwatches.transparent
                              : (isSelected[i] ? sel : FluxSwatches.transparent),
                          shape: RoundedSuperellipseBorder(
                            borderRadius:
                                _borderRadiusFor(context, i, options.length),
                          ),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (isSelected[i])
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: AppIcon(
                                  AppIcons.check,
                                  size: 16,
                                  color: cs.primary,
                                ),
                              ),
                            Text(
                              options[i],
                              style: TextStyle(
                                color: cs.onSurface,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  BorderRadius _borderRadiusFor(BuildContext context, int index, int total) {
    final r = context.shapes.radius(12);
    if (total == 1) return BorderRadius.all(r);
    if (index == 0) {
      return BorderRadius.only(topLeft: r, bottomLeft: r);
    }
    if (index == total - 1) {
      return BorderRadius.only(topRight: r, bottomRight: r);
    }
    return BorderRadius.zero;
  }
}

/// 复制按钮（TextField suffixIcon），带 hover/pressed 动画
class _CopyButton extends StatefulWidget {
  const _CopyButton({required this.onTap});
  final VoidCallback onTap;

  @override
  State<_CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<_CopyButton> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final cs = FluxTheme.of(context).colorScheme;
    final color = cs.onSurface.withValues(alpha: 0.9);
    final bg = _pressed
        ? cs.onSurface.withValues(alpha: 0.12)
        : (_hover ? cs.onSurface.withValues(alpha: 0.08) : FluxSwatches.transparent);

    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            decoration: ShapeDecoration(
              color: bg,
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(10),
              ),
            ),
            padding: const EdgeInsets.all(8),
            child: AppIcon(AppIcons.copy, size: 18, color: color),
          ),
        ),
      ),
    );
  }
}
