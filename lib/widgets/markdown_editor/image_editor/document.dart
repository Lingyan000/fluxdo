import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../../../services/ocr/image_mask_renderer.dart';
import 'geometry.dart';
import 'layers.dart';
import 'look.dart';

/// 图像像素坐标中的遮挡范围。历史不持有识别文本、纹理或整张位图。
@immutable
final class PhotoMasks {
  const PhotoMasks({
    this.detected = const {},
    this.manual = const [],
    this.style = PrivacyMaskStyle.mosaic,
  });
  final Set<Rect> detected;
  final List<Rect> manual;
  final PrivacyMaskStyle style;

  bool get isEmpty => detected.isEmpty && manual.isEmpty;
  List<Rect> get boxes => [...detected, ...manual];

  PhotoMasks copyWith({
    Set<Rect>? detected,
    List<Rect>? manual,
    PrivacyMaskStyle? style,
  }) => PhotoMasks(
    detected: detected == null ? this.detected : Set.unmodifiable(detected),
    manual: manual == null ? this.manual : List.unmodifiable(manual),
    style: style ?? this.style,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PhotoMasks &&
          style == other.style &&
          setEquals(detected, other.detected) &&
          listEquals(manual, other.manual);
  @override
  int get hashCode => Object.hash(
    style,
    Object.hashAllUnordered(detected),
    Object.hashAll(manual),
  );
}

@immutable
final class PhotoDocument {
  const PhotoDocument(
    this.frame, {
    this.look = const PhotoLook(),
    this.masks = const PhotoMasks(),
    this.layers = const [],
  });
  final PhotoFrame frame;
  final PhotoLook look;
  final PhotoMasks masks;
  final List<PhotoLayer> layers;

  PhotoDocument copyWith({
    PhotoFrame? frame,
    PhotoLook? look,
    PhotoMasks? masks,
    List<PhotoLayer>? layers,
  }) => PhotoDocument(
    frame ?? this.frame,
    look: look ?? this.look,
    masks: masks ?? this.masks,
    layers: layers == null ? this.layers : List.unmodifiable(layers),
  );

  PhotoDocument add(PhotoLayer layer) => copyWith(layers: [...layers, layer]);
  PhotoDocument remove(int index) =>
      copyWith(layers: [...layers]..removeAt(index));
  PhotoDocument replace(int index, PhotoLayer layer) =>
      copyWith(layers: [...layers]..[index] = layer);

  int? hit(Offset framePoint, double tolerance, {bool inkOnly = false}) {
    final p = frame.toSource(framePoint);
    for (var i = layers.length - 1; i >= 0; i--) {
      if (inkOnly && layers[i].graphic is! InkGraphic) continue;
      if (layers[i].hit(p, tolerance / frame.scale)) return i;
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is PhotoDocument &&
      frame == other.frame &&
      look == other.look &&
      masks == other.masks &&
      listEquals(layers, other.layers);
  @override
  int get hashCode => Object.hash(frame, look, masks, Object.hashAll(layers));
}

/// 历史记录只保留不可变图层的引用。每次拖拽或滑杆交互最多产生一个撤销项。
class PhotoHistory extends ChangeNotifier {
  PhotoHistory(Size sourceSize)
    : initial = PhotoDocument(PhotoFrame(sourceSize));
  final PhotoDocument initial;
  late PhotoDocument _current = initial;
  final _undo = <PhotoDocument>[];
  final _redo = <PhotoDocument>[];
  PhotoDocument? _start;

  PhotoDocument get current => _current;
  bool get modified => current != initial;
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  bool get previewing => _start != null;

  void begin() {
    if (previewing) finish();
    _start = current;
  }

  void preview(PhotoDocument value) {
    assert(previewing);
    if (value == current) return;
    _current = value;
    notifyListeners();
  }

  void finish({bool cancel = false}) {
    final previous = _start;
    _start = null;
    if (previous == null || previous == current) return;
    if (cancel) {
      _current = previous;
    } else {
      _push(previous);
    }
    notifyListeners();
  }

  void _push(PhotoDocument previous) {
    if (_undo.length == 80) _undo.removeAt(0);
    _undo.add(previous);
    _redo.clear();
  }

  void commit(PhotoDocument value) {
    if (previewing) finish();
    if (value == current) return;
    _push(current);
    _current = value;
    notifyListeners();
  }

  void undo() {
    if (previewing) finish();
    if (!canUndo) return;
    _redo.add(current);
    _current = _undo.removeLast();
    notifyListeners();
  }

  void redo() {
    if (previewing) finish();
    if (!canRedo) return;
    _undo.add(current);
    _current = _redo.removeLast();
    notifyListeners();
  }
}
