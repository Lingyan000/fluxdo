import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:common_ui/common_ui.dart' show showInteractionDialog;
import 'package:flutter/services.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart';

import 'composer_image_properties.dart';
import 'composer_object_action.dart';
import 'composer_object_adapter.dart';
import '../../l10n/s.dart';
import '../../services/toast_service.dart';
import '../media_player/live_photo.dart';

/// 一个选择会话服务所有块。类型适配器声明能力，通用操作只实现一次。
class ComposerObjectController extends ValueNotifier<ComposerObjectSelection?> {
  ComposerObjectController({
    required this.context,
    required this.editor,
    required this.contentActions,
    required this.resumeEditing,
    required this.focusEditor,
    required this.viewImage,
    required this.editIsland,
    required this.editContainer,
    required this.openLink,
    required this.requestMenu,
    this.exportObjectMarkdown,
    this.onRemovePreview,
    this.editImageAlt,
  }) : super(null);

  final BuildContext Function() context;
  final EditorState? Function() editor;
  final FluxdoEditorContentActions contentActions;
  final VoidCallback resumeEditing;
  final VoidCallback focusEditor;
  final void Function(ImageRun image, String heroTag) viewImage;
  final ValueChanged<IslandBlock> editIsland;
  final ValueChanged<ContainerFrame> editContainer;
  final ValueChanged<String> openLink;
  final ValueChanged<EditorObjectMenuRequest> requestMenu;

  /// 优先由语义会话从原始语义树精确导出对象 Markdown（P0-07）。
  final String? Function(EditorObjectTarget target)? exportObjectMarkdown;

  /// 移除预览回调（直连语义层 `demoteOneboxToLink(autolink: true)`，返回 true 表示已处理）。
  final bool Function(String blockId, String url, String? title)?
  onRemovePreview;

  /// 原位编辑图片替代文本回调（移动端原地替换底部工具栏，桌面端图片旁浮出输入条）；
  /// 未传入时回退至 [showComposerAltEditor] 对话框。
  final Future<String?> Function(
    EditorObjectTarget target,
    String initialAlt,
    Rect? anchorRect,
  )?
  editImageAlt;
  EditorObjectSelection? _selection;
  bool _transient = false;
  bool _disposed = false;
  int _menuTicket = 0;
  bool menuOpen = false;
  bool get hasObjectSelection => _selection != null;
  Offset? _pointerPosition;
  (EditorObjectTarget, Offset)? _explicitInteraction;
  bool _toolbarSuppressed = false;

  void rememberPointer(Offset position) {
    final hoveredText =
        _explicitInteraction != null &&
        _selection != null &&
        editor()?.textBlockById(_selection!.target.blockId) != null;
    _pointerPosition = position;
    _explicitInteraction = null;
    _toolbarSuppressed = false;
    final selected = _selection;
    if (_disposed || _transient || selected == null || hoveredText) return;
    if (selected.globalRect.inflate(8).contains(position)) {
      value =
          (value ?? presentation(selected.target, rect: selected.globalRect))
              ?.withRect(selected.globalRect, interactionPosition: position);
    }
  }

  void selectObjectAt(
    EditorObjectTarget target,
    Offset position, {
    bool showMenu = false,
  }) {
    if (_disposed) return;
    // The hover handle selects a block without covering its editable contents.
    // Right-clicking that same handle is the direct path to its commands.
    _toolbarSuppressed = true;
    _explicitInteraction = (target, position);
    contentActions.selectObject(target);
    if (showMenu) {
      requestMenu(
        EditorObjectMenuRequest(
          target: target,
          globalPosition: position,
          transient: true,
        ),
      );
    }
  }

  void hideToolbarForScroll() {
    if (_disposed) return;
    _toolbarSuppressed = true;
    value = null;
  }

  Offset? interactionPositionFor(EditorObjectTarget target) {
    if (_explicitInteraction?.$1 == target) return _explicitInteraction!.$2;
    final bounds = contentActions.objectBounds(target);
    if (_pointerPosition != null &&
        bounds?.inflate(8).contains(_pointerPosition!) == true) {
      return _pointerPosition;
    }
    return bounds?.topLeft;
  }

  void update(EditorObjectSelection? selection) {
    if (_disposed) return;
    final previous = _selection;
    _selection = selection;
    // Grid images own their in-place controls; keep the shared action model
    // without replacing the mobile format bar with duplicate image buttons.
    if (selection?.target is EditorGridImageTarget) {
      value = null;
      return;
    }
    if (!_transient &&
        value != null &&
        selection != null &&
        previous?.target == selection.target &&
        previous?.revision == selection.revision) {
      value = value!.withRect(selection.globalRect);
      return;
    }
    value = _transient || _toolbarSuppressed || selection == null
        ? null
        : presentation(selection.target, rect: selection.globalRect);
  }

  ({int ticket, ComposerObjectSelection menu})? beginContextMenu(
    EditorObjectTarget target,
  ) {
    final menu = presentation(
      target,
      rect:
          contentActions.objectBounds(target) ??
          _selection?.globalRect ??
          Rect.zero,
    );
    if (menu == null) return null;
    _transient = true;
    value = null;
    return (ticket: ++_menuTicket, menu: menu);
  }

  void endContextMenu(int ticket) {
    if (!_disposed && ticket == _menuTicket) dismiss();
  }

  void dismiss({bool clearSelection = true}) {
    if (_disposed) return;
    _menuTicket++;
    _transient = false;
    _toolbarSuppressed = false;
    menuOpen = false;
    _selection = null;
    _explicitInteraction = null;
    value = null;
    if (clearSelection) contentActions.clearObjectSelection();
  }

  ResolvedEditorObject? _resolve(EditorObjectTarget target) {
    final state = editor();
    return _disposed || state == null
        ? null
        : resolveEditorObject(state, target);
  }

  ComposerObjectSelection? presentation(
    EditorObjectTarget target, {
    Rect rect = Rect.zero,
  }) {
    final object = _resolve(target);
    final state = editor();
    if (object == null || state == null) return null;
    final adapter = ComposerObjectAdapter.forObject(object);
    final containerGroupId = target is EditorContainerTarget
        ? target.groupId
        : null;
    final canMoveUp = state.canMoveBlockById(
      target.blockId,
      delta: -1,
      containerGroupId: containerGroupId,
    );
    final canMoveDown = state.canMoveBlockById(
      target.blockId,
      delta: 1,
      containerGroupId: containerGroupId,
    );
    final showBlockMove = canMoveUp || canMoveDown;
    void beside(bool after) {
      if (_resolve(target) == null) return;
      dismiss();
      placeCaretBesideEditorObject(editor()!, target, after: after);
      resumeEditing();
    }

    void exitSelection() {
      final currentState = editor();
      final resolved = _resolve(target);
      dismiss(clearSelection: false);
      contentActions.clearObjectSelection(clearEditorSelection: false);
      if (currentState == null || resolved == null) return;
      if (target is EditorImageTarget) {
        // 单图退出选中：就地把光标折叠到原图片原子右侧，不修改文档且立即可打字。
        final rawBlock = currentState.textBlockById(target.blockId);
        if (rawBlock != null) {
          final collapsedOffset = (target.offset + 1).clamp(
            0,
            rawBlock.content.length,
          );
          currentState.updateSelection(
            EditorSelection.collapsed(
              EditorPosition(blockId: rawBlock.id, offset: collapsedOffset),
            ),
          );
          resumeEditing();
          return;
        }
      }
      final parents = resolved.parentFrames;
      final afterIdx = resolved.end + 1;
      if (afterIdx < currentState.blocks.length) {
        final afterBlock = currentState.blocks[afterIdx];
        if (afterBlock is TextBlock &&
            listEquals(afterBlock.containers, parents)) {
          currentState.updateSelection(
            EditorSelection.collapsed(
              EditorPosition(blockId: afterBlock.id, offset: 0),
            ),
          );
          resumeEditing();
          return;
        }
      }
      final beforeIdx = resolved.start - 1;
      if (beforeIdx >= 0) {
        final beforeBlock = currentState.blocks[beforeIdx];
        if (beforeBlock is TextBlock &&
            listEquals(beforeBlock.containers, parents)) {
          currentState.updateSelection(
            EditorSelection.collapsed(
              EditorPosition(
                blockId: beforeBlock.id,
                offset: beforeBlock.selectionLength,
              ),
            ),
          );
          resumeEditing();
          return;
        }
      }
      placeCaretBesideEditorObject(currentState, target, after: true);
      resumeEditing();
    }

    ComposerObjectAction command(ComposerObjectCommand command) {
      final (label, icon) = _commandDescription(command, object);
      final enabled = switch (command) {
        ComposerObjectCommand.imageSize =>
          (object.image?.origWidth ?? object.image?.width) != null &&
              (object.image?.origHeight ?? object.image?.height) != null,
        ComposerObjectCommand.gridMovePrevious =>
          (target as EditorGridImageTarget).index > 0,
        ComposerObjectCommand.gridMoveNext =>
          (target as EditorGridImageTarget).index <
              ((object.block as IslandBlock).node as ImageGridNode)
                      .images
                      .length -
                  1,
        ComposerObjectCommand.moveBlockUp => canMoveUp,
        ComposerObjectCommand.moveBlockDown => canMoveDown,
        _ => true,
      };
      return ComposerObjectAction(
        label,
        icon,
        enabled ? () => _run(command, target) : null,
      );
    }

    final primary = adapter.primary == null ? null : command(adapter.primary!);
    final parents = <(String, EditorObjectTarget)>[
      if (target is EditorImageTarget)
        ('选择所在段落', EditorBlockTarget(target.blockId)),
      if (target is EditorGridImageTarget)
        ('选择图片网格', EditorBlockTarget(target.blockId)),
      for (final frame in object.parentFrames.reversed)
        (
          '选择${composerContainerLabel(frame)}',
          EditorContainerTarget(target.blockId, frame.groupId),
        ),
    ];
    final copyable = object.canCopy;
    return ComposerObjectSelection(
      label: adapter.label,
      contentRects: contentActions.visibleContentRects,
      menuViewport: contentActions.visibleViewportRect,
      interactionPosition: interactionPositionFor(target),
      rect: rect,
      onMenuVisibilityChanged: (visible) => menuOpen = visible,
      onContextMenu: (position) => requestMenu(
        EditorObjectMenuRequest(
          target: target,
          globalPosition: position,
          transient: true,
        ),
      ),
      onMenuRequested: (rect) => requestMenu(
        EditorObjectMenuRequest(
          target: target,
          globalAnchorRect: rect,
          transient: true,
        ),
      ),
      dismiss: exitSelection,
      after: () => beside(true),
      primary: primary,
      actions: [
        ComposerObjectAction(
          '在前面输入',
          Icons.vertical_align_top_rounded,
          () => beside(false),
        ),
        ComposerObjectAction(
          '在后面输入',
          Icons.keyboard_return_rounded,
          () => beside(true),
        ),
        ?primary,
        for (final operation in adapter.commands)
          if (showBlockMove ||
              (operation != ComposerObjectCommand.moveBlockUp &&
                  operation != ComposerObjectCommand.moveBlockDown))
            command(operation),
        for (final parent in parents)
          ComposerObjectAction(
            parent.$1,
            Icons.select_all_rounded,
            () => contentActions.selectObject(parent.$2, showMenu: true),
          ),
        ComposerObjectAction(
          '复制',
          Icons.content_copy_rounded,
          copyable ? () => _copy(target, cut: false) : null,
        ),
        ComposerObjectAction(
          '剪切',
          Icons.content_cut_rounded,
          copyable ? () => _copy(target, cut: true) : null,
        ),
        ComposerObjectAction(
          '删除${object.image == null ? adapter.label : '图片'}',
          Icons.delete_outline_rounded,
          () {
            if (_resolve(target) == null) return;
            dismiss();
            deleteEditorObject(editor()!, target);
          },
          destructive: true,
        ),
      ],
    );
  }

  void _copy(EditorObjectTarget target, {required bool cut}) {
    final object = _resolve(target);
    if (object == null) return;
    final state = editor();
    if (state == null) return;
    final markdown =
        exportObjectMarkdown?.call(target) ??
        state.exportMarkdown(fragment: object.fragment);
    if (markdown.isEmpty) return;
    Clipboard.setData(ClipboardData(text: markdown));
    if (cut) {
      dismiss();
      deleteEditorObject(state, target);
    }
  }

  AppLocalizations? _tryL10n() {
    try {
      return Translations.of(context());
    } catch (_) {
      return null;
    }
  }

  (String, IconData) _commandDescription(
    ComposerObjectCommand command,
    ResolvedEditorObject object,
  ) {
    final l10n = _tryL10n();
    return switch (command) {
      ComposerObjectCommand.viewImage => ('查看', Icons.open_in_full_rounded),
      ComposerObjectCommand.previewLivePhoto => (
        l10n?.common_preview ?? '预览',
        Icons.play_circle_outline_rounded,
      ),
      ComposerObjectCommand.imageSize => (
        '图片尺寸',
        Icons.photo_size_select_large_rounded,
      ),
      ComposerObjectCommand.imageAlt => (
        l10n?.editor_imageAlt ?? '替代文本',
        Icons.text_fields_rounded,
      ),
      ComposerObjectCommand.joinGrid => ('加入网格', Icons.grid_view_rounded),
      ComposerObjectCommand.moveOutOfGrid => ('移出网格', Icons.grid_off_rounded),
      ComposerObjectCommand.gridMovePrevious => (
        '前移一张',
        Icons.arrow_back_rounded,
      ),
      ComposerObjectCommand.gridMoveNext => (
        '后移一张',
        Icons.arrow_forward_rounded,
      ),
      ComposerObjectCommand.gridLayout => (
        ((object.block as IslandBlock).node as ImageGridNode).mode ==
                ImageGridMode.grid
            ? '切换为轮播'
            : '切换为网格',
        Icons.view_carousel_outlined,
      ),
      ComposerObjectCommand.splitGrid => ('拆分图片网格', Icons.grid_off_rounded),
      ComposerObjectCommand.openLink => ('打开', Icons.open_in_new_rounded),
      ComposerObjectCommand.copyLink => ('复制链接', Icons.link_rounded),
      ComposerObjectCommand.removePreview => (
        '移除预览',
        Icons.close_fullscreen_rounded,
      ),
      ComposerObjectCommand.editSource => ('编辑', Icons.edit_outlined),
      ComposerObjectCommand.editText => ('编辑', Icons.edit_outlined),
      ComposerObjectCommand.editContainer => ('编辑标题', Icons.edit_outlined),
      ComposerObjectCommand.unwrapContainer => (
        '移除外框，保留内容',
        Icons.layers_clear_outlined,
      ),
      ComposerObjectCommand.moveBlockUp => (
        l10n?.editor_moveBlockUp ?? '上移',
        Icons.arrow_upward_rounded,
      ),
      ComposerObjectCommand.moveBlockDown => (
        l10n?.editor_moveBlockDown ?? '下移',
        Icons.arrow_downward_rounded,
      ),
    };
  }

  void _run(ComposerObjectCommand command, EditorObjectTarget target) {
    final object = _resolve(target);
    final state = editor();
    if (object == null || state == null) return;
    switch (command) {
      case ComposerObjectCommand.previewLivePhoto:
        final node = (object.block as IslandBlock).node as VideoNode;
        if (node.poster != null) {
          LivePhoto.openViewer(
            context(),
            poster: node.poster!,
            motion: node.src,
          );
        }
      case ComposerObjectCommand.viewImage:
        final suffix = switch (target) {
          EditorImageTarget(:final offset) => 'img_${target.blockId}_$offset',
          EditorGridImageTarget(:final index) =>
            'grid_${target.blockId}_$index',
          _ => target.blockId,
        };
        viewImage(object.image!, 'rich_composer_$suffix');
      case ComposerObjectCommand.imageSize:
        _editSize(target);
      case ComposerObjectCommand.imageAlt:
        _editAlt(target);
      case ComposerObjectCommand.joinGrid:
        addImageAtomToGrid(
          state,
          target.blockId,
          (target as EditorImageTarget).offset,
        );
      case ComposerObjectCommand.moveOutOfGrid:
        dismiss();
        moveImageOutsideGrid(
          state,
          target.blockId,
          (target as EditorGridImageTarget).index,
        );
      case ComposerObjectCommand.gridMovePrevious:
      case ComposerObjectCommand.gridMoveNext:
        final imageTarget = target as EditorGridImageTarget;
        final next =
            imageTarget.index +
            (command == ComposerObjectCommand.gridMovePrevious ? -1 : 1);
        if (reorderImageInGrid(
          state,
          target.blockId,
          imageTarget.index,
          next,
        )) {
          contentActions.selectObject(
            EditorGridImageTarget(target.blockId, next, imageTarget.src),
          );
        }
      case ComposerObjectCommand.gridLayout:
        final grid = (object.block as IslandBlock).node as ImageGridNode;
        setImageGridMode(
          state,
          target.blockId,
          grid.mode == ImageGridMode.grid
              ? ImageGridMode.carousel
              : ImageGridMode.grid,
        );
      case ComposerObjectCommand.splitGrid:
        removeImageGrid(state, target.blockId);
      case ComposerObjectCommand.openLink:
        final url = composerObjectLink((object.block as IslandBlock).node);
        if (url != null) openLink(url);
      case ComposerObjectCommand.copyLink:
        final url = composerObjectLink((object.block as IslandBlock).node);
        if (url != null) {
          Clipboard.setData(ClipboardData(text: url));
          ToastService.showSuccess(S.current.common_copiedToClipboard);
        }
      case ComposerObjectCommand.removePreview:
        final node = (object.block as IslandBlock).node;
        final rawUrl = composerObjectLink(node);
        if (rawUrl == null) return;
        final normalizedUrl = _normalizePreviewLinkUrl(rawUrl);
        final title = switch (node) {
          OneboxNode(:final title) => title,
          QuoteCardNode(:final titleText) => titleText,
          LazyVideoNode(:final title) => title.isEmpty ? null : title,
          _ => null,
        };
        if (onRemovePreview?.call(target.blockId, normalizedUrl, title) ==
            true) {
          dismiss();
          return;
        }
        dismiss();
        final containers = object.block.containers;
        final replacement = state.documentBinding == null
            ? TextBlock(
                id: state.nextBlockId(),
                containers: containers,
                content: EditableTextContent.fromInlines([
                  LinkRun(
                    href: normalizedUrl,
                    children: [TextRun(normalizedUrl)],
                    editorAngleLink: true,
                    editorLinkSource: const (isAutoLink: false),
                  ),
                ]),
              )
            : TextBlock(
                id: state.nextBlockId(),
                containers: containers,
                content: EditableTextContent(
                  text: normalizedUrl,
                  marks: [
                    MarkSpan(
                      start: 0,
                      end: normalizedUrl.length,
                      kind: MarkKind.link,
                      attr: normalizedUrl,
                      isAutoLink: false,
                    ),
                  ],
                ),
              );
        state.replaceIsland(target.blockId, [replacement]);
      case ComposerObjectCommand.editSource:
        editIsland(object.block as IslandBlock);
      case ComposerObjectCommand.editText:
        dismiss();
        state.updateSelection(
          EditorSelection.collapsed(
            EditorPosition(blockId: target.blockId, offset: 0),
          ),
        );
        resumeEditing();
      case ComposerObjectCommand.editContainer:
        editContainer(object.frame!);
      case ComposerObjectCommand.unwrapContainer:
        dismiss();
        unwrapEditorContainer(state, target as EditorContainerTarget);
      case ComposerObjectCommand.moveBlockUp:
      case ComposerObjectCommand.moveBlockDown:
        final delta = command == ComposerObjectCommand.moveBlockUp ? -1 : 1;
        final containerGroupId = target is EditorContainerTarget
            ? target.groupId
            : null;
        if (state.moveBlockById(
          target.blockId,
          delta: delta,
          containerGroupId: containerGroupId,
        )) {
          focusEditor();
        }
    }
  }

  Future<void> _editAlt(EditorObjectTarget target) async {
    final before = _resolve(target);
    final state = editor();
    if (before?.image == null || state == null) return;
    final anchorRect =
        contentActions.objectBounds(target) ?? _selection?.globalRect;
    final text = editImageAlt != null
        ? await editImageAlt!(target, before!.image!.alt, anchorRect)
        : await showComposerAltEditor(context(), before!.image!.alt);
    if (_disposed || text == null || !identical(state, editor())) return;
    final current = _resolve(target);
    if (current?.image == null) return;
    _replaceImage(state, target, current!.image!.copyWith(alt: text));
    focusEditor();
  }

  Future<void> _editSize(EditorObjectTarget target) async {
    final before = _resolve(target);
    final state = editor();
    if (before?.image == null || state == null) return;
    final size = await showInteractionDialog<int>(
      context: context(),
      builder: (context) => SimpleDialog(
        title: const Text('图片尺寸'),
        children: [
          for (final size in [25, 50, 75, 100])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, size),
              child: SizedBox(
                height: 40,
                child: Row(
                  children: [
                    Expanded(child: Text('$size%')),
                    if ((before!.image!.scale ?? 100).round() == size)
                      const Icon(Icons.check_rounded),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    if (_disposed || size == null || !identical(state, editor())) return;
    final image = _resolve(target)?.image;
    if (image == null) return;
    final width = image.origWidth ?? image.width;
    final height = image.origHeight ?? image.height;
    if (width == null || height == null) return;
    _replaceImage(
      state,
      target,
      image.copyWith(
        scale: size.toDouble(),
        origWidth: width,
        origHeight: height,
        width: math.max(1.0, (width * size / 100).floorToDouble()),
        height: math.max(1.0, (height * size / 100).floorToDouble()),
      ),
    );
    focusEditor();
  }

  void _replaceImage(
    EditorState state,
    EditorObjectTarget target,
    ImageRun image,
  ) {
    switch (target) {
      case EditorImageTarget(:final offset):
        state.replaceAtomAt(target.blockId, offset, image, reselect: true);
      case EditorGridImageTarget(:final index):
        final object = _resolve(target);
        if (object == null) return;
        final node = (object.block as IslandBlock).node as ImageGridNode;
        final images = [...node.images];
        images[index] = image;
        state.updateIslandNode(
          target.blockId,
          ImageGridNode(
            id: node.id,
            images: images,
            columns: node.columns,
            mode: node.mode,
          ),
        );
      default:
        return;
    }
  }

  static final _previewSchemeRe = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:');

  static String _normalizePreviewLinkUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty ||
        trimmed.startsWith('/') ||
        _previewSchemeRe.hasMatch(trimmed)) {
      return trimmed;
    }
    return 'https://$trimmed';
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
