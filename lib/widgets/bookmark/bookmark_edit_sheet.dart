import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/bookmark.dart';
import '../../pages/bookmarks/bookmarks_models.dart';
import '../../l10n/s.dart';
import '../../services/log/bookmark_edit_trace.dart';
import '../../providers/user_content_providers.dart';
import '../../services/discourse/discourse_service.dart';
import '../../services/toast_service.dart';
import '../../services/app_error_handler.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/time_utils.dart';
import 'bookmark_name_edit_panel.dart';
import 'bookmark_undo_delete.dart';

/// 书签编辑结果
class BookmarkEditResult {
  final String? name;
  final DateTime? reminderAt;
  final bool deleted;

  /// 乐观删除的结果 Future；解析为 true 表示服务端删除成功，
  /// false 表示用户已撤销或删除失败（调用方应据此回滚本地状态）。
  final Future<bool>? deleteCompleted;

  const BookmarkEditResult({
    this.name,
    this.reminderAt,
    this.deleted = false,
    this.deleteCompleted,
  });
}

/// 书签编辑 FluxBottomSheet
class BookmarkEditSheet extends StatefulWidget {
  final int bookmarkId;
  final String? initialName;
  final DateTime? initialReminderAt;
  final List<String> nameSuggestions;
  final Future<List<String>> Function()? nameSuggestionsLoader;
  final String? traceId;
  final String? traceSource;
  final int? topicId;
  final int? postId;

  const BookmarkEditSheet({
    super.key,
    required this.bookmarkId,
    this.initialName,
    this.initialReminderAt,
    this.nameSuggestions = const [],
    this.nameSuggestionsLoader,
    this.traceId,
    this.traceSource,
    this.topicId,
    this.postId,
  });

  /// 显示书签编辑 FluxBottomSheet
  static Future<BookmarkEditResult?> show(
    BuildContext context, {
    required int bookmarkId,
    String? initialName,
    DateTime? initialReminderAt,
    List<String> nameSuggestions = const [],
    Future<List<String>> Function()? nameSuggestionsLoader,
    String? traceId,
    String? traceSource,
    int? topicId,
    int? postId,
  }) {
    return showAppBottomSheet<BookmarkEditResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: FluxSwatches.transparent,
      enableDrag: false, // 表单卡片:禁止下滑误关丢失输入
      builder: (context) => BookmarkEditSheet(
        bookmarkId: bookmarkId,
        initialName: initialName,
        initialReminderAt: initialReminderAt,
        nameSuggestions: nameSuggestions,
        nameSuggestionsLoader: nameSuggestionsLoader,
        traceId: traceId,
        traceSource: traceSource,
        topicId: topicId,
        postId: postId,
      ),
    );
  }

  @override
  State<BookmarkEditSheet> createState() => _BookmarkEditSheetState();
}

class _BookmarkEditSheetState extends State<BookmarkEditSheet> {
  static const double _compactLayoutWidth = 360;

  late final TextEditingController _nameController;
  BookmarkReminderOption? _selectedReminder;
  DateTime? _customReminderAt;
  DateTime? _currentReminderAt;
  bool _isSaving = false;
  bool _isDeleting = false;
  final DiscourseService _service = DiscourseService();

  String get _traceId => widget.traceId ?? 'bookmark-edit-missing-trace';

  String get _traceSource => widget.traceSource ?? 'bookmark_sheet';

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(
      text: normalizeBookmarkName(widget.initialName) ?? '',
    );
    _currentReminderAt = widget.initialReminderAt;
    writeBookmarkEditTrace(
      phase: 'sheet_init',
      traceId: _traceId,
      source: _traceSource,
      message: '编辑书签面板已初始化',
      topicId: widget.topicId,
      postId: widget.postId,
      bookmarkId: widget.bookmarkId,
      initialName: widget.initialName,
      hasReminder: widget.initialReminderAt != null,
      cachedSuggestionCount: widget.nameSuggestions.length,
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<List<String>> _defaultNameSuggestionsLoader() async {
    final topics = await loadAllBookmarkTopics(
      loadPage: (page, limit) =>
          _service.getUserBookmarks(page: page, limit: limit),
    );
    return buildBookmarkNameSuggestions(topics);
  }

  Future<void> _save() async {
    if (_isSaving) return;
    setState(() => _isSaving = true);
    writeBookmarkEditTrace(
      phase: 'sheet_save_start',
      traceId: _traceId,
      source: _traceSource,
      message: '编辑书签面板开始保存',
      topicId: widget.topicId,
      postId: widget.postId,
      bookmarkId: widget.bookmarkId,
      bookmarkName: _nameController.text.trim(),
    );

    try {
      // 计算提醒时间
      DateTime? reminderAt = _currentReminderAt;
      if (_selectedReminder != null &&
          _selectedReminder != BookmarkReminderOption.custom) {
        reminderAt = _selectedReminder!.toReminderAt();
      } else if (_selectedReminder == BookmarkReminderOption.custom &&
          _customReminderAt != null) {
        reminderAt = _customReminderAt;
      }

      final name = _nameController.text.trim();

      await _service.updateBookmark(
        widget.bookmarkId,
        name: name,
        reminderAt: reminderAt,
      );

      if (mounted) {
        writeBookmarkEditTrace(
          phase: 'sheet_save_success',
          traceId: _traceId,
          source: _traceSource,
          message: '编辑书签面板保存成功',
          topicId: widget.topicId,
          postId: widget.postId,
          bookmarkId: widget.bookmarkId,
          resultName: name.isNotEmpty ? name : null,
          hasReminder: reminderAt != null,
        );
        // 写穿透:静默拉书签列表第一页——书签页入口的调用方会走
        // updateBookmarkMeta 写穿,但帖子页等入口的书签可能还不在本地
        // 缓存里(applyMetadataChange 对不存在的条目静默跳过),
        // 拉一页兜底让列表缓存拿到最新元数据。
        unawaited(
          refreshBookmarkListCacheSilently(
            ProviderScope.containerOf(context, listen: false),
          ),
        );
        Navigator.pop(
          context,
          BookmarkEditResult(
            name: name.isNotEmpty ? name : null,
            reminderAt: reminderAt,
          ),
        );
        ToastService.showSuccess(S.current.common_bookmarkUpdated);
      }
    } on DioException catch (_) {
      // ErrorInterceptor 默认对 PUT/POST/DELETE/PATCH 弹出错误 toast，这里
      // 故意不二次弹 toast 避免重复；同时保留 sheet 打开让用户修改后重试。
      writeBookmarkEditTrace(
        level: 'error',
        phase: 'sheet_save_dio_error',
        traceId: _traceId,
        source: _traceSource,
        message: '编辑书签面板保存失败',
        topicId: widget.topicId,
        postId: widget.postId,
        bookmarkId: widget.bookmarkId,
      );
    } catch (e, s) {
      writeBookmarkEditTrace(
        level: 'error',
        phase: 'sheet_save_throw',
        traceId: _traceId,
        source: _traceSource,
        message: '编辑书签面板保存时抛出异常',
        topicId: widget.topicId,
        postId: widget.postId,
        bookmarkId: widget.bookmarkId,
        error: e,
        stackTrace: s,
      );
      AppErrorHandler.handleUnexpected(e, s);
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _delete() async {
    if (_isDeleting) return;

    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => FluxAlertDialog(
        title: Text(S.current.common_deleteBookmark),
        content: Text(S.current.bookmark_deleteConfirm),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(S.current.common_cancel),
          ),
          FluxButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FluxButtonStyle.fixed(
              backgroundColor: FluxTheme.of(ctx).colorScheme.error,
            ),
            child: Text(S.current.common_delete),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    _isDeleting = true;
    writeBookmarkEditTrace(
      phase: 'sheet_delete_start',
      traceId: _traceId,
      source: _traceSource,
      message: '编辑书签面板开始删除书签',
      topicId: widget.topicId,
      postId: widget.postId,
      bookmarkId: widget.bookmarkId,
    );

    // 乐观删除：确认后立刻关闭面板并返回结果。撤销窗口内暂不请求服务端，
    // 用户撤销或服务端 DELETE 失败时由调用方根据 deleteCompleted 回滚本地状态。
    final traceId = _traceId;
    final traceSource = _traceSource;
    final service = _service;
    final bookmarkId = widget.bookmarkId;
    final topicId = widget.topicId;
    final postId = widget.postId;
    final deleteCompleted = runUndoableDelete(
      message: S.current.bookmark_removed,
      commit: () => _runDeleteRequest(
        service: service,
        bookmarkId: bookmarkId,
        traceId: traceId,
        traceSource: traceSource,
        topicId: topicId,
        postId: postId,
      ),
    );
    Navigator.pop(
      context,
      BookmarkEditResult(deleted: true, deleteCompleted: deleteCompleted),
    );
  }

  static Future<bool> _runDeleteRequest({
    required DiscourseService service,
    required int bookmarkId,
    required String traceId,
    required String traceSource,
    int? topicId,
    int? postId,
  }) async {
    try {
      await service.deleteBookmark(bookmarkId);
      writeBookmarkEditTrace(
        phase: 'sheet_delete_success',
        traceId: traceId,
        source: traceSource,
        message: '编辑书签面板删除书签成功',
        topicId: topicId,
        postId: postId,
        bookmarkId: bookmarkId,
        deleted: true,
      );
      return true;
    } on DioException catch (_) {
      // ErrorInterceptor 默认对 DELETE 弹出错误 toast，这里不二次弹避免重复。
      writeBookmarkEditTrace(
        level: 'error',
        phase: 'sheet_delete_dio_error',
        traceId: traceId,
        source: traceSource,
        message: '编辑书签面板删除书签失败',
        topicId: topicId,
        postId: postId,
        bookmarkId: bookmarkId,
      );
      return false;
    } catch (e, s) {
      writeBookmarkEditTrace(
        level: 'error',
        phase: 'sheet_delete_throw',
        traceId: traceId,
        source: traceSource,
        message: '编辑书签面板删除书签时抛出异常',
        topicId: topicId,
        postId: postId,
        bookmarkId: bookmarkId,
        error: e,
        stackTrace: s,
      );
      AppErrorHandler.handleUnexpected(e, s);
      return false;
    }
  }

  Future<DateTime?> _pickCustomDateTime() async {
    final now = DateTime.now();
    final initialDate = _customReminderAt ?? now.add(const Duration(hours: 1));

    final date = await showAppDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
    );
    if (date == null || !mounted) return null;

    final time = await showAppTimePicker(
      context: context,
      initialTime: FluxTime.fromDateTime(initialDate),
    );
    if (time == null || !mounted) return null;

    return DateTime(date.year, date.month, date.day, time.hour, time.minute);
  }

  /// 已选 custom 时，再次点击 edit 图标走这个入口：弹 picker 并应用结果。
  /// 不与 [_selectReminder] 走"取消选择"分支冲突。
  Future<void> _pickAndApplyCustomDateTime() async {
    final picked = await _pickCustomDateTime();
    if (!mounted || picked == null) return;
    setState(() {
      _customReminderAt = picked;
      _currentReminderAt = picked;
      _selectedReminder ??= BookmarkReminderOption.custom;
    });
  }

  Future<void> _selectReminder(BookmarkReminderOption option) async {
    if (_selectedReminder == option) {
      // 再次点击同一选项视为取消
      setState(() {
        _selectedReminder = null;
        _currentReminderAt = widget.initialReminderAt;
      });
      return;
    }
    if (option == BookmarkReminderOption.custom) {
      // 先 await picker 拿到结果再 setState，避免出现"已选 custom 但无时间"的闪烁；
      // 用户取消 picker 时不更新选中状态，保持原值。
      final picked = await _pickCustomDateTime();
      if (!mounted || picked == null) {
        return;
      }
      setState(() {
        _selectedReminder = option;
        _customReminderAt = picked;
        _currentReminderAt = picked;
      });
      return;
    }
    setState(() {
      _selectedReminder = option;
      _currentReminderAt = option.toReminderAt();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final compactLayout =
        MediaQuery.of(context).size.width < _compactLayoutWidth;

    final deleteButton = FluxButton(
      variant: FluxButtonVariant.plain,
      onPressed: _isDeleting ? null : _delete,
      icon: _isDeleting
          ? const SizedBox(
              width: 16,
              height: 16,
              child: FluxCircularProgress(size: 36, strokeWidth: 2),
            )
          : AppIcon(AppIcons.trash, color: theme.colorScheme.error),
      child: Text(
        S.current.common_delete,
        style: TextStyle(color: theme.colorScheme.error),
      ),
    );
    final cancelButton = FluxButton(
      variant: FluxButtonVariant.plain,
      onPressed: () => Navigator.pop(context),
      child: Text(S.current.common_cancel),
    );
    final saveButton = FluxButton(
      onPressed: _isSaving ? null : _save,
      child: _isSaving
          ? const SizedBox(
              width: 16,
              height: 16,
              child: FluxCircularProgress(
                size: 36,
                strokeWidth: 2,
                color: FluxSwatches.white,
              ),
            )
          : Text(S.current.common_save),
    );

    return FluxSheetScaffold(
      style: FluxSheetVariant.card,
      titleWidget: Row(
        children: [
          AppIcon(AppIcons.bookmark, color: context.emphasis.selected),
          const SizedBox(width: 8),
          Text(
            S.current.bookmark_editBookmark,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
      contentPadding: EdgeInsets.zero,
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: compactLayout
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(width: double.infinity, child: saveButton),
                  const SizedBox(height: 8),
                  Row(children: [deleteButton, const Spacer(), cancelButton]),
                ],
              )
            : Row(
                children: [
                  deleteButton,
                  const Spacer(),
                  cancelButton,
                  const SizedBox(width: 8),
                  saveButton,
                ],
              ),
      ),
      child: SingleChildScrollView(
        // 允许书签名称候选列表自己处理拖拽，避免外层滚动先收起键盘导致补全浮层失焦。
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 书签名称
            BookmarkNameEditPanel(
              controller: _nameController,
              initialSuggestions: widget.nameSuggestions,
              suggestionsLoader:
                  widget.nameSuggestionsLoader ?? _defaultNameSuggestionsLoader,
            ),
            const SizedBox(height: 16),

            // 提醒时间
            Text(
              S.current.bookmark_setReminder,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 8),

            // 当前提醒时间显示
            if (_currentReminderAt != null && _selectedReminder == null)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                margin: const EdgeInsets.only(bottom: 8),
                decoration: ShapeDecoration(
                  color: _currentReminderAt!.isAfter(DateTime.now())
                      ? theme.colorScheme.primaryContainer
                      : theme.colorScheme.errorContainer,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: context.shapes.borderRadius(8),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppIcon(
                      AppIcons.reminder,
                      size: 16,
                      color: _currentReminderAt!.isAfter(DateTime.now())
                          ? theme.colorScheme.onPrimaryContainer
                          : theme.colorScheme.onErrorContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _currentReminderAt!.isAfter(DateTime.now())
                            ? S.current.bookmark_reminderTime(
                                TimeUtils.formatDetailTime(_currentReminderAt!),
                              )
                            : S.current.bookmark_reminderExpired,
                        style: TextStyle(
                          fontSize: 13,
                          color: _currentReminderAt!.isAfter(DateTime.now())
                              ? theme.colorScheme.onPrimaryContainer
                              : theme.colorScheme.onErrorContainer,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FluxPressable(
                      pressStyle: FluxPressStyle.icon,
                      shape: context.shapes.circle(),
                      semanticLabel: S.current.common_clear,
                      onTap: () {
                        setState(() {
                          _currentReminderAt = null;
                        });
                      },
                      child: AppIcon(
                        AppIcons.close,
                        size: 16,
                        color: _currentReminderAt!.isAfter(DateTime.now())
                            ? theme.colorScheme.onPrimaryContainer
                            : theme.colorScheme.onErrorContainer,
                      ),
                    ),
                  ],
                ),
              ),

            // 快捷提醒选项
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: BookmarkReminderOption.values.map((option) {
                final isSelected = _selectedReminder == option;
                return FluxChoiceChip(
                  label: Text(option.label),
                  selected: isSelected,
                  onSelected: (_) => _selectReminder(option),
                );
              }).toList(),
            ),

            // 自定义时间显示
            if (_selectedReminder == BookmarkReminderOption.custom &&
                _customReminderAt != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: ShapeDecoration(
                    color: theme.colorScheme.primaryContainer,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: context.shapes.borderRadius(8),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppIcon(
                        AppIcons.reminder,
                        size: 16,
                        color: theme.colorScheme.onPrimaryContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          TimeUtils.formatFullDate(_customReminderAt!),
                          style: TextStyle(
                            fontSize: 13,
                            color: theme.colorScheme.onPrimaryContainer,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FluxPressable(
                        pressStyle: FluxPressStyle.icon,
                        shape: context.shapes.circle(),
                        semanticLabel: S.current.bookmark_setReminder,
                        onTap: _pickAndApplyCustomDateTime,
                        child: AppIcon(
                          AppIcons.compose,
                          size: 16,
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }
}
