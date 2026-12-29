import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../../models/draft.dart';
import '../../../models/topic.dart';
import '../../../services/discourse/discourse_service.dart';
import '../../../services/composer_message_controller.dart';
import '../../../services/draft_controller.dart';
import '../../../services/local_draft_store.dart';
import '../../../services/presence_service.dart';
import '../../../widgets/common/emoji_text_editing_controller.dart';
import '../../../widgets/markdown_editor/uploads/task_controller.dart';

/// 正在写的回复里有内容时，又要回复另一楼的处理选择
enum ReplyTargetSwitch {
  /// 保留已写内容，只把回复对象换成新的楼层
  keepContent,

  /// 已写内容存为原回复对象的草稿，新开一条回复
  saveAndStartNew,
}

/// 原稿到达前已经显示的内容。普通预填保留原始空白，引用和抢先输入与原稿隔一行。
enum _PendingPrefix {
  verbatim,
  paragraph;

  String format(String body) {
    if (this == verbatim || body.endsWith('\n\n')) return body;
    return body.endsWith('\n') ? '$body\n' : '$body\n\n';
  }
}

/// 完整编辑器接手的回复。正文未齐时仍需合并已存草稿。
typedef ReplyEditorHandoff = ({
  Post? target,
  ComposerMessageController? composerMessage,
  String? content,
  bool complete,
  Future<void> released,
});

/// 话题页唯一的回复会话：回复对象、正在写的内容与草稿、引用插入。
///
/// 快捷回复和完整编辑器交接时带上正文与回复对象，草稿保存可以在后台完成。
///
/// 切换回复对象的规则：编辑器为空直接切换；有内容时由 [confirmSwitch]
/// 让用户选择保留内容改回复对象，或存草稿另开新回复。
class TopicReplySession extends ChangeNotifier {
  TopicReplySession({
    required this.topicId,
    required this.localStore,
    required this.confirmSwitch,
  }) {
    uploads.addListener(_onUploadsChanged);
  }

  final int topicId;
  final LocalDraftStore localStore;

  /// 有未发内容时切换回复对象的确认；返回 null 表示取消
  final Future<ReplyTargetSwitch?> Function(Post? from, Post? to) confirmSwitch;

  /// 表情短代码显示成图片（文本值仍是原始短代码）
  final TextEditingController text = EmojiTextEditingController();
  final FocusNode focusNode = FocusNode();

  /// 上传由会话持有，收起面板不打断任务。输入框始终只显示用户输入的文字。
  final uploads = UploadTaskController();
  final _uploaded = <String, String>{};
  String _imageMarkdown = '';
  bool _pendingUploads = false;

  String _withImages(String body) {
    if (_imageMarkdown.isEmpty) return body;
    if (body.trim().isEmpty) return _imageMarkdown;
    return '${_PendingPrefix.paragraph.format(body)}$_imageMarkdown';
  }

  /// 发送、草稿和完整编辑器使用同一份正文，图片按选择顺序附在末尾。
  String get content => _withImages(text.text);
  bool get hasImages => _pendingUploads || _imageMarkdown.isNotEmpty;
  bool get canHandOff => !_submitting && !_handingOff && !_pendingUploads;
  bool get canSend => canHandOff && hasContent;

  String addImage({
    required String path,
    required String name,
    required UploadExecutor execute,
    String Function(UploadResult)? markdown,
    UploadDisposed? onDispose,
  }) {
    final id = uploads.allocateId();
    uploads.enqueue(
      id,
      UploadTaskRequest(
        path: path,
        name: name,
        isImage: true,
        execute: execute,
        onCompleted: (task, result) {
          _uploaded[id] =
              markdown?.call(result) ?? result.toMarkdown(alt: name);
        },
        onDispose: () {
          _uploaded.remove(id);
          return onDispose?.call();
        },
      ),
    );
    return id;
  }

  void _onUploadsChanged() {
    final pending = uploads.hasPending;
    final images = uploads.tasks
        .where((task) => task.phase == UploadTaskPhase.succeeded)
        .map((task) => _uploaded[task.id]!)
        .join('\n\n');
    final changed = pending != _pendingUploads;
    _pendingUploads = pending;
    if (_imageMarkdown == images) {
      // 进度只重绘缩略图，不重建输入框，也不触发草稿保存。
      if (changed) notifyListeners();
      return;
    }
    if (_loadingDraft != null && !hasContent && !_clearedByUser) {
      _pendingPrefix ??= _PendingPrefix.paragraph;
    }
    _imageMarkdown = images;
    _onTextChanged();
  }

  void _resetComposer() {
    // 此前已移交正文或完成发送。批量移除不应把空快照写回旧草稿。
    uploads.removeListener(_onUploadsChanged);
    uploads.clearSucceeded();
    uploads.addListener(_onUploadsChanged);
    _imageMarkdown = '';
    _replaceText('');
    _lastText = '';
  }

  Post? _target;
  ComposerMessageController? _composerMessage;
  ComposerMessageController? get composerMessage => _composerMessage;

  /// 快捷回复是否展开（底栏只监听它切换形态，不随每次输入重建）
  final ValueNotifier<bool> activeNotifier = ValueNotifier<bool>(false);

  /// 快捷回复面板是否在屏上（含展开 / 收起动画过程）：底栏的回复入口
  /// 据此隐藏，避免面板从它身上长出来时下面还留着一个
  final ValueNotifier<bool> presentedNotifier = ValueNotifier<bool>(false);
  bool _submitting = false;
  bool _restoring = false;
  bool _disposed = false;
  DraftController? _draft;
  Future<void>? _loadingDraft;
  _PendingPrefix? _pendingPrefix;
  String? _verbatimPrefill;
  bool _awaitingLocal = false;
  // 关闭编辑器后保存或删除可能还在路上。按草稿键等待，切换楼层不丢掉旧任务。
  final _pendingWrites = <String, Future<void>>{};
  PresenceService? _presence;
  AppLifecycleListener? _lifecycle;

  /// 回复对象；null 为回复话题本身
  Post? get target => _target;

  bool get active => activeNotifier.value;
  bool get submitting => _submitting;
  bool get hasContent =>
      _imageMarkdown.isNotEmpty || text.text.trim().isNotEmpty;

  /// 底栏有未发内容时继续原回复，否则新开一条话题回复。
  Post? get resumeTarget => hasContent || _pendingUploads ? _target : null;

  /// 当前回复对象的草稿 key（底栏草稿预览按它读本地快照）
  String get draftKey =>
      Draft.replyKey(topicId, replyToPostNumber: _target?.postNumber);

  Future<void>? pendingWrite(String key) => _pendingWrites[key];

  /// 展开快捷回复（可指定回复对象）。已有内容且对象不同时按规则确认。
  Future<void> open({Post? target, String? initialContent}) async {
    if (!await _selectTarget(target) ||
        _disposed ||
        _submitting ||
        _handingOff) {
      return;
    }
    if (_draft == null) _bindDraft(load: true);
    if (initialContent != null && initialContent.isNotEmpty) {
      if (!hasContent && _loadingDraft != null && !_clearedByUser) {
        _pendingPrefix = _PendingPrefix.verbatim;
      }
      insertText(initialContent);
    }
    _activate();
  }

  Future<bool> _selectTarget(Post? target) async {
    if (_submitting || _handingOff) return false;
    if (target?.id == _target?.id) return true;
    if (_pendingUploads) {
      _activate();
      return false;
    }
    if (hasContent) {
      final previous = _draft;
      final from = _target;
      final choice = await confirmSwitch(from, target);
      if (choice == null ||
          _disposed ||
          previous != _draft ||
          from != _target ||
          !canHandOff) {
        return false;
      }
      if (choice == ReplyTargetSwitch.keepContent) {
        if (_draft == null) _bindDraft(load: true);
        // 若正文还缺原稿，先合并再迁移，不能只带走引用。
        final draft = _draft;
        if (_pendingPrefix != null) await _loadingDraft;
        if (_disposed || draft != _draft || !canHandOff) return false;
        _retargetKeepingContent(target);
        return true;
      }
    }
    if (_draft != null) unawaited(_releaseDraftInBackground());
    _target = target;
    _resetComposer();
    return true;
  }

  /// 只有新回复才以被引用楼层为回复对象，续写时保留原对象（包括回复话题）。
  Post? _targetForQuote(Post? source) {
    if (active || hasContent || _pendingUploads) return _target;
    return source?.postNumber == 1 ? null : source;
  }

  Future<void> insertQuote(String quote, {Post? target}) async {
    if (!active) {
      await open(target: _targetForQuote(target));
      if (_disposed || !active) return;
    }
    final value = withQuoteInserted(text.value, quote);
    if (_loadingDraft != null && !hasContent && !_clearedByUser) {
      // 立即显示引用，但先不写草稿。等原稿返回后再把两者一起保存。
      _pendingPrefix = _PendingPrefix.paragraph;
    }
    text.value = value;
    focusNode.requestFocus();
  }

  /// 在光标处插入引用块，前后各留一个空行避免与正文粘连；光标落在引用之后。
  /// 宽屏停靠编辑器重建正文时也用它，保持两端引用格式一致
  static TextEditingValue withQuoteInserted(
    TextEditingValue value,
    String quote,
  ) {
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final before = value.text.substring(0, selection.start);
    final after = value.text.substring(selection.end);
    final lead = before.isEmpty || before.endsWith('\n\n')
        ? ''
        : (before.endsWith('\n') ? '\n' : '\n\n');
    final insert = '$lead${quote.trimRight()}\n\n';
    return TextEditingValue(
      text: '$before$insert$after',
      selection: TextSelection.collapsed(offset: before.length + insert.length),
    );
  }

  /// 插入表情等短文本到光标处
  void insertText(String snippet) {
    final value = text.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    text.value = value
        .replaced(selection, snippet)
        .copyWith(
          selection: TextSelection.collapsed(
            offset: selection.start + snippet.length,
          ),
        );
  }

  /// 收起快捷回复；未发内容留作草稿
  void close() {
    if (!active) return;
    activeNotifier.value = false;
    focusNode.unfocus();
    _flushDraft();
    _leavePresence();
    notifyListeners();
  }

  /// 正在把内容交给完整编辑器（交接期间快捷回复面板留在原处，被展开的
  /// 编辑器盖住；交接结束后不播收起动画，直接消失）
  bool get handingOff => _handingOff;
  bool _handingOff = false;

  /// 展开时保持输入框焦点，让完整编辑器接过键盘。正文与草稿控制器同时交出，
  /// 以免两步之间恰好恢复了草稿，完整编辑器又把引用拼一次。
  ReplyEditorHandoff prepareHandOff() {
    assert(canHandOff);
    _handingOff = true;
    _leavePresence();
    return _takeDraft();
  }

  /// 直接打开完整编辑器也交接当前正文，避免引用只带着新片段另开一份草稿。
  Future<ReplyEditorHandoff?> releaseForFullEditor({
    required Post? target,
    String? quote,
    String? initialContent,
  }) async {
    assert(quote == null || initialContent == null);
    if (quote != null) target = _targetForQuote(target);
    if (!await _selectTarget(target) || _disposed) return null;
    if (!canHandOff) {
      if (_pendingUploads) _activate();
      return null;
    }
    final handed = _takeDraft(quote: quote, initialContent: initialContent);
    if (active) {
      activeNotifier.value = false;
      focusNode.unfocus();
      _leavePresence();
    }
    _resetComposer();
    notifyListeners();
    return handed;
  }

  ReplyEditorHandoff _takeDraft({String? quote, String? initialContent}) {
    var content = quote ?? initialContent;
    if (hasContent) {
      content = _withImages(
        quote == null
            ? '${initialContent ?? ''}${text.text}'
            : withQuoteInserted(text.value, quote).text,
      );
    }
    if (content != null) content = _pendingPrefix?.format(content) ?? content;
    _verbatimPrefill =
        initialContent != null || _pendingPrefix == _PendingPrefix.verbatim
        ? content
        : null;
    final complete =
        _pendingPrefix == null &&
        (hasContent ||
            (_draft != null && (_clearedByUser || _loadingDraft == null)));
    final message = _composerMessage;
    _composerMessage = null;
    final transfer = active && message?.postId == _target?.id;
    if (!transfer) message?.dispose();
    return (
      target: _target,
      composerMessage: transfer ? message : null,
      content: content,
      complete: complete,
      released: _releaseDraftInBackground(handingOverPrefix: true),
    );
  }

  void _trackWrite(String key, Future<void> write) {
    _pendingWrites[key] = write;
    write.whenComplete(() {
      if (identical(_pendingWrites[key], write)) _pendingWrites.remove(key);
    });
  }

  /// 先交出可见正文，再让接手的控制器等前一份快照落定后读取本地和云端。
  Future<void> _releaseDraftInBackground({bool handingOverPrefix = false}) {
    final draft = _draft;
    if (draft == null) return _pendingWrites[draftKey] ?? Future.value();
    final loading = _loadingDraft;
    final prefix = _pendingPrefix;
    _draft = null;
    _loadingDraft = null;
    _pendingPrefix = null;
    if ((handingOverPrefix && prefix != null) ||
        (!hasContent && !_clearedByUser)) {
      // 尚未合并的前缀由完整编辑器接手，不写回半份正文。
      draft.dispose();
      return _pendingWrites[draftKey] ?? Future.value();
    }
    final saved = _persistNow(
      draft,
      loading: loading,
      prefix: prefix,
    ).whenComplete(draft.dispose);
    _trackWrite(draft.draftKey, saved);
    return saved;
  }

  /// 弹层关闭时接回最终正文。下一次打开可直接续写，云端核对等上次保存落定。
  void resumeFromFullEditor(String content, Future<void>? saved) {
    if (_disposed) return;
    if (handingOff) finishHandOff();
    if (active || _draft != null) return;
    _replaceText(content);
    if (saved == null) {
      // 弹层在加载期间被关闭，原稿仍由会话负责恢复。
      _bindDraft(
        load: true,
        prefix: content == _verbatimPrefill
            ? _PendingPrefix.verbatim
            : _PendingPrefix.paragraph,
      );
    } else {
      _trackWrite(draftKey, saved);
      if (!hasContent) _target = null;
    }
    _verbatimPrefill = null;
    notifyListeners();
  }

  /// 交接第二步：完整编辑器已接手，快捷回复退回空闲
  void finishHandOff() {
    if (!_handingOff) return;
    _resetComposer();
    activeNotifier.value = false;
    _handingOff = false;
    notifyListeners();
  }

  /// 发送；[send] 执行校验与发送（共用 ReplySubmission 流程），返回是否成功
  Future<void> submit(
    Future<bool> Function(String content, Post? target, DraftController? draft)
    send,
  ) async {
    if (!canSend) return;
    final body = content.trim();
    _submitting = true;
    notifyListeners();
    try {
      // 等前一位编辑器的写入落定。等待时若合入了原稿，先让用户确认新的正文。
      final draft = _draft;
      if (_loadingDraft != null) await _loadingDraft;
      if (_disposed ||
          _pendingUploads ||
          draft != _draft ||
          body != content.trim()) {
        return;
      }
      final ok = await send(body, _target, _draft);
      if (_disposed) return;
      if (ok) {
        // 发送成功：草稿已由发送流程删除，回到回复话题的空白状态
        _draft?.dispose();
        _draft = null;
        _target = null;
        _resetComposer();
        activeNotifier.value = false;
        focusNode.unfocus();
        _leavePresence();
      }
    } finally {
      if (!_disposed) {
        _submitting = false;
        notifyListeners();
      }
    }
  }

  /// 清除回复对象，改为回复话题（内容保留，不需要确认）
  Future<void> clearTarget() async {
    if (_target == null || !canHandOff) return;
    if (_pendingPrefix != null) {
      final draft = _draft;
      await _loadingDraft;
      if (_disposed || draft != _draft || !canHandOff) return;
    }
    _retargetKeepingContent(null);
    if (active) _loadComposerMessage();
    notifyListeners();
  }

  /// 内容整体挪到新对象：旧对象的草稿随之作废
  void _retargetKeepingContent(Post? target) {
    final old = _draft;
    if (old != null) {
      final loading = _loadingDraft;
      final deleted = () async {
        if (loading != null) await loading;
        old.disable();
        await old.deleteDraft();
      }();
      _trackWrite(old.draftKey, deleted.whenComplete(old.dispose));
    }
    _draft = null;
    _target = target;
    _bindDraft(load: false);
    _scheduleSave();
  }

  // ===== 内部 =====

  void _loadComposerMessage() {
    _composerMessage?.dispose();
    _composerMessage = ComposerMessageController(
      topicId: topicId,
      postId: _target?.id,
    )..bodyChanged(content, restoring: true);
  }

  void _activate() {
    if (!active || _composerMessage?.postId != _target?.id) {
      _loadComposerMessage();
    }
    if (!active) {
      activeNotifier.value = true;
      _presence ??= PresenceService(DiscourseService())
        ..enterReplyChannel(topicId);
      _lifecycle ??= AppLifecycleListener(
        onInactive: _flushDraft,
        onPause: _flushDraft,
      );
    }
    notifyListeners();
    focusNode.requestFocus();
  }

  void _bindDraft({required bool load, _PendingPrefix? prefix}) {
    final key = draftKey;
    final controller = DraftController(draftKey: key, localStore: localStore);
    _draft = controller;
    _clearedByUser = false;
    _pendingPrefix = prefix;
    _lastText = content;
    text.removeListener(_onTextChanged);
    text.addListener(_onTextChanged);
    final saved = _pendingWrites[key];
    _loadingDraft = null;
    _awaitingLocal = load || saved != null;
    if (!_awaitingLocal) return;
    final initialText = text.text;
    final previousAttempt = load && prefix == null && hasContent
        ? _draftData()
        : null;
    _loadingDraft = () async {
      try {
        if (saved != null) await saved;
        final draft = await controller.loadDraft(
          previousAttempt: previousAttempt,
          onLocalReady: () {
            if (_disposed || _draft != controller) return;
            _awaitingLocal = false;
            if (!load || text.text != initialText || _clearedByUser) {
              _scheduleSave();
            }
          },
        );
        if (_disposed || _draft != controller) return;
        final reply = draft?.data.reply;
        final prefix = _pendingPrefix;
        if (prefix != null) {
          _pendingPrefix = null;
          if (reply != null && reply.trim().isNotEmpty) {
            _replaceText(
              text.text.isEmpty ? reply : '${prefix.format(text.text)}$reply',
            );
            notifyListeners();
          }
          _scheduleSave();
        } else if (load &&
            reply != null &&
            reply.trim().isNotEmpty &&
            !hasContent &&
            !_clearedByUser) {
          // 加载期间用户已开始输入或主动清空则不覆盖
          _replaceText(reply);
          notifyListeners();
        }
      } catch (e) {
        debugPrint('[TopicReplySession] 加载草稿失败: $e');
      } finally {
        if (!_disposed && _draft == controller) {
          _loadingDraft = null;
          _awaitingLocal = false;
          if (!active) _flushDraft();
        }
      }
    }();
  }

  /// 用户在本次编辑中把已有内容删光了：草稿应随之删除。只认「有内容 →
  /// 变空」的编辑——打开时点一下输入框（只动了光标）、草稿仍在加载时的
  /// 空白都不算，免得误删服务端上的草稿
  bool _clearedByUser = false;

  /// 上次看到的正文：控制器在只移动光标 / 选区时也会通知，那不是编辑
  String _lastText = '';

  void _onTextChanged() {
    final current = content;
    if (current == _lastText) return;
    final hadContent = _lastText.trim().isNotEmpty;
    _lastText = current;
    _composerMessage?.bodyChanged(current, restoring: _restoring);
    if (_restoring) return;
    if (hasContent) {
      _clearedByUser = false;
    } else if (hadContent) {
      _pendingPrefix = null;
      _clearedByUser = true;
    }
    _scheduleSave();
    notifyListeners();
  }

  /// 内容变化（含清空）一律交给草稿控制器：清空时它会把草稿记为待删除，
  /// 本地快照随之变空，底栏不会留着清空前的旧内容
  void _scheduleSave() {
    if (_awaitingLocal || _pendingPrefix != null) return;
    _draft?.scheduleSave(_draftData());
  }

  /// 收起 / 切到后台时立即落盘：有内容保存，被用户清空则删除
  void _flushDraft() {
    final draft = _draft;
    if (draft != null && _loadingDraft == null) unawaited(_persistNow(draft));
  }

  Future<void> _persistNow(
    DraftController draft, {
    Future<void>? loading,
    _PendingPrefix? prefix,
  }) async {
    var data = _draftData();
    final cleared = _clearedByUser;
    if (loading != null) await loading;
    if (prefix != null) {
      final reply = draft.currentDraft?.data.reply;
      if (reply != null && reply.trim().isNotEmpty) {
        data = data.copyWith(reply: '${prefix.format(data.reply!)}$reply');
      }
    }
    if (data.hasContent) {
      await draft.saveNow(data);
    } else if (cleared) {
      await draft.deleteDraft();
    }
  }

  DraftData _draftData() => DraftData(
    reply: content,
    action: 'reply',
    replyToPostNumber: _target?.postNumber,
    archetypeId: 'regular',
  );

  void _replaceText(String value) {
    _restoring = true;
    try {
      text.value = TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: value.length),
      );
    } finally {
      _restoring = false;
    }
  }

  void _leavePresence() {
    _presence?.dispose();
    _presence = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _composerMessage?.dispose();
    if (_draft != null) unawaited(_releaseDraftInBackground());
    _leavePresence();
    _lifecycle?.dispose();
    uploads.dispose();
    text.dispose();
    focusNode.dispose();
    activeNotifier.dispose();
    presentedNotifier.dispose();
    super.dispose();
  }
}
