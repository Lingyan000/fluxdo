/// 投票构建器对话框(官方 poll-ui-builder 精简对齐版):
/// 投票类型(单选/多选/数字评分/排序)+ 标题 + 选项列表 + 高级选项
/// (结果可见性 / 公开投票人 / 图表类型 / 自动关闭时间)。
///
/// 产出 [PollSpec],由调用方 `toBBCode()` 后插入正文 —— 创建投票
/// 本质是往 raw 里写 `[poll ...]...[/poll]`,发帖接口透明带过去。
///
/// controller 归本 State 所有(pop 后宿主立即 dispose 会撞退场动画,
/// 见 local_date_edit_dialog 同款注释)。
library;

import 'package:app_icons/app_icons.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/time_utils.dart';

/// 投票类型。
const kPollTypeRanked = 'ranked_choice';
const kPollTypeRegular = 'regular';
const kPollTypeMultiple = 'multiple';
const kPollTypeNumber = 'number';

/// 对话框结果:一份可序列化为 BBCode 的投票规格。
class PollSpec {
  const PollSpec({
    required this.type,
    required this.results,
    required this.public,
    required this.chartType,
    required this.title,
    required this.options,
    this.min,
    this.max,
    this.step,
    this.close,
    this.extraAttrs = const {},
  });

  final String type;
  final String results;
  final bool public;
  final String chartType; // 'bar' | 'pie'(number 型不输出)
  final String title; // 空 = 不输出标题行
  final List<String> options; // number 型忽略
  final int? min;
  final int? max;
  final int? step; // 仅 number
  final DateTime? close; // 本地时间,输出转 UTC ISO8601

  /// 表单未建模的属性(name/status/groups/dynamic…):编辑已有投票时
  /// 原样带回,避免表单一轮编辑丢属性。
  final Map<String, String> extraAttrs;

  /// 表单托管的属性键(小写),写回时从 extraAttrs 排除
  static const _managedKeys = {
    'type',
    'results',
    'public',
    'charttype',
    'min',
    'max',
    'step',
    'close',
  };

  /// 从 `[poll ...]...[/poll]` BBCode 反解析(编辑已有投票的表单预填)。
  /// 解析不了(结构异常)返回 null,调用方回退源码编辑。
  static PollSpec? tryParse(String source) {
    final m = RegExp(r'^\s*\[poll([^\]]*)\]([\s\S]*?)\[/poll\]\s*$')
        .firstMatch(source);
    if (m == null) return null;

    final attrs = <String, String>{};
    for (final a in RegExp(
      r'''(\w+)=(?:"([^"]*)"|'([^']*)'|(\S+))''',
    ).allMatches(m.group(1)!)) {
      attrs[a.group(1)!.toLowerCase()] =
          a.group(2) ?? a.group(3) ?? a.group(4)!;
    }

    String title = '';
    final options = <String>[];
    for (final line in m.group(2)!.split('\n')) {
      final t = line.trim();
      if (t.isEmpty) continue;
      if (t.startsWith('# ') && title.isEmpty) {
        title = t.substring(2).trim();
      } else if (t.startsWith('* ') || t.startsWith('- ')) {
        options.add(t.substring(2).trim());
      } else {
        // 体内出现无法归类的行(嵌套块等)→ 表单会丢内容,拒绝解析
        return null;
      }
    }

    final type = attrs['type'] ?? kPollTypeRegular;
    if (type != kPollTypeRegular &&
        type != kPollTypeMultiple &&
        type != kPollTypeRanked &&
        type != kPollTypeNumber) {
      return null;
    }
    return PollSpec(
      type: type,
      results: attrs['results'] ?? 'always',
      public: attrs['public'] == 'true',
      chartType: (attrs['charttype'] ?? 'bar') == 'pie' ? 'pie' : 'bar',
      title: title,
      options: options,
      min: int.tryParse(attrs['min'] ?? ''),
      max: int.tryParse(attrs['max'] ?? ''),
      step: int.tryParse(attrs['step'] ?? ''),
      close: TimeUtils.parseUtcTime(attrs['close']),
      extraAttrs: {
        for (final e in attrs.entries)
          if (!_managedKeys.contains(e.key)) e.key: e.value,
      },
    );
  }

  /// 组装 `[poll ...]` BBCode。属性输出规则对齐官方 poll-ui-builder:
  /// min/max 仅非 regular;step 仅 number;public 恒输出;
  /// chartType 非 number 才输出;number 型不写选项行。
  String toBBCode({int existingPollCount = 0}) {
    final sb = StringBuffer('[poll');
    // 编辑态保留原 name;新建时同帖多投票 name 唯一(官方 pollN 递增)
    final name = extraAttrs['name'];
    if (name != null && name.isNotEmpty) {
      sb.write(name.contains(' ') ? ' name="$name"' : ' name=$name');
    } else if (existingPollCount > 0) {
      sb.write(' name=poll${existingPollCount + 1}');
    }
    sb.write(' type=$type results=$results');
    if (type != kPollTypeRegular) {
      if (min != null) sb.write(' min=$min');
      if (max != null) sb.write(' max=$max');
    }
    if (type == kPollTypeNumber) sb.write(' step=${step ?? 1}');
    sb.write(' public=$public');
    if (type != kPollTypeNumber) sb.write(' chartType=$chartType');
    if (close != null) {
      sb.write(' close=${close!.toUtc().toIso8601String()}');
    }
    // 未建模属性原样写回(status/groups/dynamic…);name 已单独处理
    for (final e in extraAttrs.entries) {
      if (e.key == 'name') continue;
      sb.write(
        e.value.contains(' ')
            ? ' ${e.key}="${e.value}"'
            : ' ${e.key}=${e.value}',
      );
    }
    sb.writeln(']');
    final t = title.trim();
    if (t.isNotEmpty) sb.writeln('# $t');
    if (type != kPollTypeNumber) {
      for (final opt in options) {
        final o = opt.trim();
        if (o.isNotEmpty) sb.writeln('* $o');
      }
    }
    sb.write('[/poll]');
    return sb.toString();
  }
}

Future<PollSpec?> showPollBuilderDialog(
  BuildContext context, {
  int existingPollCount = 0,
  PollSpec? initial,
}) {
  return showAppDialog<PollSpec>(
    context: context,
    builder: (_) => _PollBuilderDialog(initial: initial),
  );
}

class _PollBuilderDialog extends StatefulWidget {
  const _PollBuilderDialog({this.initial});

  final PollSpec? initial;

  @override
  State<_PollBuilderDialog> createState() => _PollBuilderDialogState();
}

class _PollBuilderDialogState extends State<_PollBuilderDialog> {
  late String _type = widget.initial?.type ?? kPollTypeRegular;
  late String _results = widget.initial?.results ?? 'always';
  late bool _dynamic = widget.initial?.extraAttrs['dynamic'] == 'true';
  late final _groups = TextEditingController(
    text: widget.initial?.extraAttrs['groups'],
  );
  late bool _public = widget.initial?.public ?? true;
  late String _chartType = widget.initial?.chartType ?? 'bar';
  late DateTime? _close = widget.initial?.close;
  // 编辑态默认展开高级区(带了非默认高级属性时用户需要看得见)
  late bool _showAdvanced =
      widget.initial != null &&
      (_dynamic ||
          _groups.text.isNotEmpty ||
          widget.initial!.results != 'always' ||
          !widget.initial!.public ||
          widget.initial!.chartType != 'bar' ||
          widget.initial!.close != null);
  final _firstOptionFocus = FocusNode();
  final _minFocus = FocusNode();
  final _maxFocus = FocusNode();
  final _stepFocus = FocusNode();
  final _groupsFocus = FocusNode();
  // 首次提交后才显示错误。选项数和范围会相互影响，任一编辑都重新检查。
  Map<FocusNode, String>? _errors;

  late final TextEditingController _title = TextEditingController(
    text: widget.initial?.title ?? '',
  );
  late final List<TextEditingController> _options = [
    for (final o in widget.initial?.options ?? const <String>[])
      TextEditingController(text: o),
    if ((widget.initial?.options ?? const []).isEmpty) ...[
      TextEditingController(),
      TextEditingController(),
    ],
  ];
  // multiple: min/max;number: min/max/step
  late final TextEditingController _min = TextEditingController(
    text: '${widget.initial?.min ?? 1}',
  );
  late final TextEditingController _max = TextEditingController(
    text:
        '${widget.initial?.max ?? (widget.initial?.type == kPollTypeNumber ? 10 : 2)}',
  );
  late final TextEditingController _step = TextEditingController(
    text: '${widget.initial?.step ?? 1}',
  );

  @override
  void dispose() {
    _firstOptionFocus.dispose();
    _minFocus.dispose();
    _maxFocus.dispose();
    _stepFocus.dispose();
    _groupsFocus.dispose();
    _groups.dispose();
    _title.dispose();
    for (final c in _options) {
      c.dispose();
    }
    _min.dispose();
    _max.dispose();
    _step.dispose();
    super.dispose();
  }

  List<String> get _validOptions => [
    for (final c in _options)
      if (c.text.trim().isNotEmpty) c.text.trim(),
  ];

  /// 切类型时重置数字区默认值(官方 enforceMinMaxValues 同思路)。
  void _onTypeChanged(String type) {
    setState(() {
      _type = type;
      _errors = null;
      if (type == kPollTypeMultiple) {
        _min.text = '1';
        _max.text = '${_validOptions.length.clamp(2, 999)}';
      } else if (type == kPollTypeNumber) {
        _min.text = '1';
        _max.text = '10';
        _step.text = '1';
      }
    });
  }

  Set<String> get _groupNames => _groups.text
      .split(RegExp(r'[,，]'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toSet();

  /// 按控件显示顺序收集问题，提交时只定位到第一个。
  Map<FocusNode, String> _validate() {
    final l = context.l10n;
    final errors = <FocusNode, String>{};
    final min = int.tryParse(_min.text.trim());
    final max = int.tryParse(_max.text.trim());
    final step = int.tryParse(_step.text.trim());
    final count = _validOptions.length;
    if (_type != kPollTypeNumber && count == 0) {
      errors[_firstOptionFocus] = l.editor_pollMissingOption;
    }
    if (_type == kPollTypeMultiple && count > 0) {
      if (min == null || min < 1) {
        errors[_minFocus] = l.editor_pollPositiveNumber;
      } else if (min > count) {
        errors[_minFocus] = l.editor_pollChoiceLimit(count);
      }
      if (max == null || max < 1) {
        errors[_maxFocus] = l.editor_pollPositiveNumber;
      } else if (max > count) {
        errors[_maxFocus] = l.editor_pollChoiceLimit(count);
      } else if (min != null && min <= count && max < min) {
        errors[_maxFocus] = l.editor_pollInvalidRange(min);
      }
    }
    if (_type == kPollTypeNumber) {
      if (min == null || min < 0) {
        errors[_minFocus] = l.editor_pollNonNegativeNumber;
      }
      if (max == null || max < 0) {
        errors[_maxFocus] = l.editor_pollNonNegativeNumber;
      } else if (min != null && min >= 0 && max < min) {
        errors[_maxFocus] = l.editor_pollInvalidRange(min);
      }
      if (step == null || step < 1) {
        errors[_stepFocus] = l.editor_pollPositiveNumber;
      } else if (min != null &&
          max != null &&
          errors.isEmpty &&
          (max - min + 1) / step < 2) {
        errors[_stepFocus] = l.editor_pollInvalidStep;
      }
    }
    if (_groupNames.any((g) => RegExp(r'[\s\[\]="]').hasMatch(g))) {
      errors[_groupsFocus] = l.editor_pollInvalidGroups;
    }
    return errors;
  }

  void _revalidate(String _) {
    if (_errors == null) return;
    final next = _validate();
    if (!mapEquals(_errors, next)) setState(() => _errors = next);
  }

  PollSpec _spec() {
    final min = int.tryParse(_min.text.trim());
    final max = int.tryParse(_max.text.trim());
    final step = int.tryParse(_step.text.trim());
    final groups = _groupNames;
    return PollSpec(
      type: _type,
      results: _results,
      public: _public,
      chartType: _chartType,
      title: _title.text,
      options: _validOptions,
      min: _type == kPollTypeRanked
          ? widget.initial?.min
          : _type == kPollTypeRegular
          ? null
          : min,
      max: _type == kPollTypeRanked
          ? widget.initial?.max
          : _type == kPollTypeRegular
          ? null
          : max,
      step: _type == kPollTypeNumber ? step : null,
      close: _close,
      extraAttrs: {
        for (final entry
            in widget.initial?.extraAttrs.entries ??
                const <MapEntry<String, String>>[])
          if (entry.key != 'groups' && entry.key != 'dynamic')
            entry.key: entry.value,
        if (groups.isNotEmpty) 'groups': groups.join(','),
        if (_dynamic) 'dynamic': 'true',
      },
    );
  }

  void _submit() {
    final errors = _validate();
    if (errors.isNotEmpty) {
      final first = errors.keys.first;
      setState(() {
        _errors = errors;
        if (first == _groupsFocus) _showAdvanced = true;
      });
      if (first.context != null) {
        fluxFocusInvalidField(first);
      } else {
        // 高级区刚刚展开，群组输入框要等到下一帧才挂载。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) fluxFocusInvalidField(first);
        });
      }
      return;
    }
    Navigator.of(context).pop(_spec());
  }

  Future<void> _pickClose() async {
    final now = DateTime.now();
    final firstDate = DateTime(now.year, now.month, now.day);
    final lastDate = DateTime(now.year + 10, 12, 31);
    final rawInitial = _close ?? firstDate.add(const Duration(days: 1));
    final initialDay = DateTime(
      rawInitial.year,
      rawInitial.month,
      rawInitial.day,
    );
    final initialDate = initialDay.isBefore(firstDate)
        ? firstDate
        : (initialDay.isAfter(lastDate) ? lastDate : initialDay);
    final date = await showAppDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: firstDate,
      lastDate: lastDate,
    );
    if (date == null || !mounted) return;
    final time = await showAppTimePicker(
      context: context,
      initialTime: _close != null
          ? FluxTime.fromDateTime(_close!)
          : const FluxTime(hour: 12, minute: 0),
    );
    if (!mounted) return;
    setState(() {
      _close = DateTime(
        date.year,
        date.month,
        date.day,
        time?.hour ?? 12,
        time?.minute ?? 0,
      );
    });
  }

  String get _closeLabel {
    final c = _close;
    if (c == null) return context.l10n.editor_pollNoClose;
    return '${TimeUtils.formatIsoDate(c)} ${TimeUtils.formatClockTime(c)}';
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    FocusNode? focus,
    bool numeric = false,
  }) {
    return FluxTextField(
      controller: controller,
      focusNode: focus,
      keyboardType: numeric ? TextInputType.number : null,
      onChanged: controller == _title ? null : _revalidate,
      decoration: FluxInputDecoration(
        floatingLabelBehavior: FluxLabelBehavior.inside,
        labelText: label,
        isDense: true,
        errorText: _errors?[focus],
        errorMaxLines: 6,
      ),
    );
  }

  Widget _limits(bool isNumber) {
    final l = context.l10n;
    final fields = [
      _field(
        _min,
        isNumber ? l.editor_pollMinimum : l.editor_pollMinChoices,
        focus: _minFocus,
        numeric: true,
      ),
      _field(
        _max,
        isNumber ? l.editor_pollMaximum : l.editor_pollMaxChoices,
        focus: _maxFocus,
        numeric: true,
      ),
      if (isNumber)
        _field(_step, l.editor_pollStep, focus: _stepFocus, numeric: true),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        // 空间不足时整行排列，避免错误文字挤成单字列。
        final width =
            (constraints.maxWidth - 8 * (fields.length - 1)) / fields.length;
        if (width < MediaQuery.textScalerOf(context).scale(14) * 7) {
          return Column(
            spacing: 8,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: fields,
          );
        }
        return Row(
          spacing: 8,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [for (final field in fields) Expanded(child: field)],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = FluxTheme.of(context).colorScheme;
    final l10n = context.l10n;
    final isNumber = _type == kPollTypeNumber;
    return FluxAlertDialog(
      title: Text(
        widget.initial == null ? l10n.editor_pollCreate : l10n.editor_pollEdit,
      ),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FluxDropdownFormField<String>(
                initialValue: _type,
                label: context.l10n.editor_poll,
                isDense: true,
                items: [
                  FluxDropdownItem(
                    value: kPollTypeRegular,
                    label: context.l10n.editor_pollSingle,
                  ),
                  FluxDropdownItem(
                    value: kPollTypeMultiple,
                    label: context.l10n.editor_pollMultiple,
                  ),
                  FluxDropdownItem(
                    value: kPollTypeNumber,
                    label: context.l10n.editor_pollNumber,
                  ),
                  FluxDropdownItem(
                    value: kPollTypeRanked,
                    label: context.l10n.editor_rankedChoice,
                  ),
                ],
                onChanged: (type) {
                  if (type != null) _onTypeChanged(type);
                },
              ),
              const SizedBox(height: 12),
              _field(_title, l10n.editor_pollTitle),
              const SizedBox(height: 12),
              if (!isNumber) ...[
                for (var i = 0; i < _options.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: _field(
                            _options[i],
                            l10n.editor_pollOption(i + 1),
                            focus: i == 0 ? _firstOptionFocus : null,
                          ),
                        ),
                        FluxIconButton(
                          label: l10n.editor_pollDeleteOption,
                          icon: AppIcon(AppIcons.close, size: 16),
                          onPressed: _options.length <= 1
                              ? null
                              : () => setState(() {
                                  _options.removeAt(i).dispose();
                                  if (_errors != null) _errors = _validate();
                                }),
                        ),
                      ],
                    ),
                  ),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FluxButton(
                    variant: FluxButtonVariant.plain,
                    icon: AppIcon(AppIcons.add, size: 16),
                    child: Text(l10n.editor_pollAddOption),
                    onPressed: () =>
                        setState(() => _options.add(TextEditingController())),
                  ),
                ),
              ],
              if (_type == kPollTypeMultiple || isNumber)
                Padding(
                  padding: EdgeInsets.only(top: isNumber ? 0 : 4),
                  child: _limits(isNumber),
                ),
              const SizedBox(height: 4),
              // 高级选项折叠区
              FluxPressable(
                onTap: () => setState(() => _showAdvanced = !_showAdvanced),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      AppIcon(
                        _showAdvanced
                            ? AppIcons.chevronUp
                            : AppIcons.chevronDown,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          l10n.editor_pollAdvanced,
                          style: TextStyle(
                            fontSize: 13,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_showAdvanced) ...[
                FluxCheckboxRow(
                  title: Text(context.l10n.editor_dynamicPoll),
                  value: _dynamic,
                  contentPadding: EdgeInsets.zero,
                  onChanged: (v) => setState(() => _dynamic = v),
                ),
                _field(_groups, l10n.editor_pollGroups, focus: _groupsFocus),
                const SizedBox(height: 12),
                FluxDropdownFormField<String>(
                  initialValue: _results,
                  label: l10n.editor_pollResultVisibility,
                  isDense: true,
                  items: [
                    FluxDropdownItem(
                      value: 'always',
                      label: l10n.editor_pollResultAlways,
                    ),
                    FluxDropdownItem(
                      value: 'on_vote',
                      label: l10n.editor_pollResultOnVote,
                    ),
                    FluxDropdownItem(
                      value: 'on_close',
                      label: l10n.editor_pollResultOnClose,
                    ),
                    FluxDropdownItem(
                      value: 'staff_only',
                      label: l10n.editor_pollResultStaffOnly,
                    ),
                  ],
                  onChanged: (v) => setState(() => _results = v ?? 'always'),
                ),
                FluxSwitchRow(
                  value: _public,
                  onChanged: (v) => setState(() => _public = v),
                  title: Text(
                    l10n.editor_pollPublicVoters,
                    style: const TextStyle(fontSize: 14),
                  ),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                ),
                if (!isNumber)
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      Text(
                        l10n.codeBlock_chart,
                        style: TextStyle(
                          fontSize: 13,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      FluxChoiceChip(
                        label: Text(
                          l10n.editor_pollBarChart,
                          style: const TextStyle(fontSize: 12),
                        ),
                        selected: _chartType == 'bar',
                        density: FluxDensity.compact,
                        onSelected: (_) => setState(() => _chartType = 'bar'),
                      ),
                      FluxChoiceChip(
                        label: Text(
                          l10n.editor_pollPieChart,
                          style: const TextStyle(fontSize: 12),
                        ),
                        selected: _chartType == 'pie',
                        density: FluxDensity.compact,
                        onSelected: (_) => setState(() => _chartType = 'pie'),
                      ),
                    ],
                  ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: FluxButton(
                        variant: FluxButtonVariant.outlined,
                        icon: AppIcon(AppIcons.clock, size: 16),
                        onPressed: _pickClose,
                        child: Text(_closeLabel),
                      ),
                    ),
                    if (_close != null)
                      FluxIconButton(
                        label: l10n.editor_pollClearClose,
                        icon: AppIcon(AppIcons.close, size: 16),
                        onPressed: () => setState(() => _close = null),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        FluxDialogAction.cancel(
          child: FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.common_cancel),
          ),
        ),
        FluxButton(
          onPressed: _submit,
          child: Text(
            widget.initial == null
                ? l10n.composer_toolsInsert
                : l10n.composer_toolsApply,
          ),
        ),
      ],
    );
  }
}
