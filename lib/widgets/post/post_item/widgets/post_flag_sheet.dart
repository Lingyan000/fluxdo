import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../../l10n/s.dart';
import '../../../../models/topic.dart';
import '../../../../services/discourse/discourse_service.dart';
import '../../../../services/preloaded_data_service.dart';
import '../../../../services/toast_service.dart';
import '../../../common/flag_reason_list.dart';

/// 举报底部弹窗
class PostFlagSheet extends StatefulWidget {
  final int postId;
  final String postUsername;
  final DiscourseService service;
  final VoidCallback? onSuccess;

  const PostFlagSheet({
    super.key,
    required this.postId,
    required this.postUsername,
    required this.service,
    this.onSuccess,
  });

  @override
  State<PostFlagSheet> createState() => _PostFlagSheetState();
}

class _PostFlagSheetState extends State<PostFlagSheet> {
  FlagType? _selectedType;
  final _messageController = TextEditingController();
  bool _isSubmitting = false;
  List<FlagType> _flagTypes = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadFlagTypes();
  }

  Future<void> _loadFlagTypes() async {
    final preloaded = PreloadedDataService();
    final types = await preloaded.getPostActionTypes();

    if (mounted) {
      setState(() {
        if (types != null && types.isNotEmpty) {
          _flagTypes =
              types
                  .map((t) => FlagType.fromJson(t))
                  .where((f) => f.isFlag && f.enabled && f.appliesToPost)
                  .toList()
                ..sort((a, b) => a.position.compareTo(b.position));
        } else {
          _flagTypes = FlagType.defaultTypes;
        }
        _isLoading = false;
      });
    }
  }

  @override
  void dispose() {
    _messageController.dispose();
    super.dispose();
  }

  Future<void> _submitFlag() async {
    if (_selectedType == null) return;
    if (_isSubmitting) return;

    setState(() => _isSubmitting = true);

    try {
      await widget.service.flagPost(
        widget.postId,
        _selectedType!.id,
        message: _messageController.text.isNotEmpty
            ? _messageController.text
            : null,
      );

      if (mounted) {
        Navigator.pop(context);
        widget.onSuccess?.call();
      }
    } catch (e) {
      if (mounted) {
        final message = e is Exception
            ? e.toString().replaceFirst('Exception: ', '')
            : S.current.post_flagFailed;
        ToastService.showError(message);
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);

    return FluxSheetScaffold(
      style: FluxSheetVariant.card,
      maxHeightFactor: 0.7,
      contentPadding: EdgeInsets.zero,
      titleWidget: Row(
        children: [
          AppIcon(AppIcons.report, color: theme.colorScheme.error),
          const SizedBox(width: 8),
          Text(
            context.l10n.post_flagTitle,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: SizedBox(
          width: double.infinity,
          child: FluxButton(
            onPressed: _selectedType == null || _isSubmitting || _isLoading
                ? null
                : _submitFlag,
            child: _isSubmitting
                ? const FluxSpinner(size: 20)
                : Text(context.l10n.post_submitFlag),
          ),
        ),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 加载状态
            if (_isLoading)
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: FluxCircularProgress(size: 36),
                ),
              )
            else
              FlagReasonList(
                namespace: 'post',
                username: widget.postUsername,
                types: _flagTypes,
                selected: _selectedType,
                onChanged: (type) => setState(() => _selectedType = type),
              ),

            // 补充说明输入框
            if (_selectedType?.requireMessage == true) ...[
              const SizedBox(height: 16),
              FluxTextField(
                controller: _messageController,
                maxLines: 3,
                decoration: FluxInputDecoration(
                  hintText: context.l10n.post_flagDescriptionHint,
                  contentPadding: const EdgeInsets.all(12),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
