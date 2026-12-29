import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../layout/constrained_content.dart';

/// 设置表单只有少量字段，滚出视口时也要参与校验并保留错误。
class SettingsConnectionForm extends StatelessWidget {
  const SettingsConnectionForm({
    super.key,
    required this.formKey,
    required this.padding,
    required this.children,
    this.onChanged,
    this.maxWidth,
  });

  final GlobalKey<FormState> formKey;
  final EdgeInsetsGeometry padding;
  final List<Widget> children;
  final VoidCallback? onChanged;
  final double? maxWidth;

  @override
  Widget build(BuildContext context) {
    final form = Form(
      key: formKey,
      onChanged: onChanged,
      autovalidateMode: AutovalidateMode.onUserInteractionIfError,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
    return SingleChildScrollView(
      padding: padding,
      child: maxWidth == null
          ? form
          : ConstrainedContent(maxWidth: maxWidth!, child: form),
    );
  }
}

/// 让错误提示随表单项滚入视口，长表单也能看见首个未通过校验的字段。
bool validateSettingsForm(FormState form) {
  final invalid = form.validateGranularly();
  if (invalid.isEmpty) return true;
  revealSettingsError(invalid.first);
  return false;
}

void revealSettingsError(FormFieldState<dynamic> field) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (field.mounted) Scrollable.ensureVisible(field.context, alignment: .3);
  });
}

/// 连接配置共用的提交操作。文字按三种状态中最宽、最高的尺寸留位。
class SettingsConnectionButton extends StatelessWidget {
  const SettingsConnectionButton({
    super.key,
    required this.onPressed,
    required this.testing,
    required this.saved,
    this.variant = FluxButtonVariant.filled,
  });

  final VoidCallback? onPressed;
  final bool testing;
  final bool saved;
  final FluxButtonVariant variant;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final labels = [
      l.settings_testAndSave,
      l.settings_testing,
      l.settings_saved,
    ];
    final index = testing
        ? 1
        : saved
        ? 2
        : 0;
    return FluxButton(
      variant: variant,
      onPressed: testing ? null : onPressed,
      icon: SizedBox.square(
        dimension: 18,
        child: testing
            ? const FluxSpinner(size: 18)
            : AppIcon(saved ? AppIcons.check : AppIcons.checkCircle, size: 18),
      ),
      child: Semantics(
        liveRegion: true,
        child: IndexedStack(
          alignment: Alignment.center,
          index: index,
          children: [for (final label in labels) Text(label)],
        ),
      ),
    );
  }
}

/// 连接出错时在操作旁保留原因，便于对照原输入修改。
class SettingsConnectionError extends StatelessWidget {
  const SettingsConnectionError(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Semantics(
        liveRegion: true,
        child: Text(
          message,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
      ),
    );
  }
}
