import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/s.dart';
import '../../../providers/image_ocr_provider.dart';
import '../../../services/app_logger.dart';
import '../../../services/ocr/image_mask_renderer.dart';
import '../../../services/ocr/local_ocr_service.dart';
import '../../../services/ocr/privacy_detector.dart';
import '../../../services/toast_service.dart';
import 'document.dart';
import 'renderer.dart';

enum MaskMode { automatic, manual }

/// 检测建议只属于本次编辑会话，用户选中的区域随文档参与撤销和重做。
class PhotoPrivacy extends ChangeNotifier {
  PhotoPrivacy(this.history, this.source, this._container);

  final PhotoHistory history;
  final PhotoSource source;
  final ProviderContainer _container;
  final _token = CancelToken();
  final _found = <PrivacyRegion>[];
  final _pending = <Rect>{};
  List<Rect> _lines = const [];
  bool _active = false;
  bool _started = false;
  bool _scanning = false;
  bool _downloading = false;
  bool _missing = false;
  double? _progress;
  OcrProgress? _ocr;
  MaskMode _mode = MaskMode.automatic;
  PrivacyMaskStyle _preferred = PrivacyMaskStyle.mosaic;

  bool get scanning => _scanning;
  bool get downloading => _downloading;
  bool get missing => _missing;
  double? get progress => _progress;
  MaskMode get mode => _mode;
  PhotoMasks get masks => history.current.masks;
  PrivacyMaskStyle get style => masks.isEmpty ? _preferred : masks.style;
  Iterable<PrivacyRegion> get found => _found;
  List<Rect> get lines => _lines;
  bool get _disposed => _token.isCancelled;

  String status(AppLocalizations s) {
    final p = _ocr;
    if (p?.stage == OcrStage.detecting) return s.imageViewer_detectingText;
    if (p != null && p.stage == OcrStage.recognizing && p.total > 0) {
      return s.imageViewer_recognizingProgress(p.completed, p.total);
    }
    return s.imageMask_scanning;
  }

  void activate(bool active) {
    _active = active;
    if (!active) return;
    if (!_started) {
      _started = true;
      unawaited(_scan());
    } else {
      _applyPending();
    }
  }

  void selectMode(MaskMode value) {
    _mode = value;
    _applyPending();
    notifyListeners();
  }

  void selectStyle(PrivacyMaskStyle value) {
    _preferred = value;
    if (masks.isEmpty) {
      notifyListeners();
    } else {
      _commit(masks.copyWith(style: value));
    }
  }

  void _commit(PhotoMasks next) {
    if (!_active) return;
    _preferred = next.style;
    history.commit(
      history.current.copyWith(masks: next.isEmpty ? const PhotoMasks() : next),
    );
  }

  void select(Iterable<Rect> boxes, bool enabled) {
    final active = {...masks.detected};
    if (enabled) {
      active.addAll(boxes);
    } else {
      active.removeAll(boxes);
    }
    _commit(masks.copyWith(detected: active, style: style));
  }

  void add(Rect bounds) {
    final box = bounds.intersect(Offset.zero & source.size);
    if (box.isEmpty || masks.manual.contains(box)) return;
    _commit(masks.copyWith(manual: [...masks.manual, box], style: style));
  }

  void clearManual() => _commit(masks.copyWith(manual: const []));

  void tap(Offset point) {
    // 补选文字行和拖出的框都能单独移除，不能取消下层的自动选区。
    for (final rect in masks.manual.reversed) {
      if (rect.contains(point)) {
        _commit(masks.copyWith(manual: [...masks.manual]..remove(rect)));
        return;
      }
    }
    if (mode == MaskMode.manual) return;
    for (final region in _found.reversed) {
      if (region.bounds.contains(point)) {
        select([region.bounds], !masks.detected.contains(region.bounds));
        return;
      }
    }
    for (final line in _lines) {
      if (line.contains(point)) {
        add(line.inflate(math.max(2.0, line.height * .1)));
        return;
      }
    }
  }

  // 只在打码工具中接收选择，避免迟到的识别结果覆盖文字草稿、滑杆预览或撤销。
  void _applyPending() {
    if (!_active || _pending.isEmpty || _mode != MaskMode.automatic) return;
    final boxes = _pending.toList();
    _pending.clear();
    select(boxes, true);
  }

  Future<List<PrivacyRegion>> _scanText(Uint8List bytes) async {
    try {
      final system = await shouldUseSystemOcrEngineIn(_container);
      if (_disposed) return [];
      final store = _container.read(ocrModelStoreProvider);
      final ready = await store.isReady();
      if (_disposed) return [];
      _missing = !ready && !system;
      if (_missing) return [];
      final paths = ready ? await store.paths() : null;
      final paragraph = await store.paragraphModelPathIfReady();
      if (_disposed) return [];
      final result = await _container
          .read(localOcrServiceProvider)
          .recognizeDetailed(
            bytes,
            paths,
            useSystemEngine: system,
            paragraphModelPath: paragraph,
            cancelToken: _token,
            onProgress: (p) {
              if (_disposed) return;
              _ocr = p;
              notifyListeners();
            },
          );
      if (_disposed) return [];
      _lines = [for (final line in result.lines) line.bounds];
      return PrivacyDetector.detectText(result);
    } catch (error, stack) {
      if (!_disposed) {
        AppLogger.error(
          '图片编辑文字识别失败',
          tag: 'PrivacyMask',
          error: error,
          stackTrace: stack,
        );
        if (_active) ToastService.showError(S.current.imageViewer_ocrFailed);
      }
      return [];
    }
  }

  Future<List<PrivacyRegion>> _scanQr(Uint8List bytes) async {
    try {
      return await PrivacyDetector.detectQrCodes(bytes);
    } catch (error) {
      AppLogger.warning('图片编辑二维码识别失败: $error', tag: 'PrivacyMask');
      return [];
    }
  }

  Future<void> _scan({bool textOnly = false}) async {
    _scanning = true;
    _ocr = null;
    try {
      final bytes = await source.normalized;
      if (_disposed) return;
      final results = await Future.wait([
        _scanText(bytes),
        if (!textOnly) _scanQr(bytes),
      ]);
      if (_disposed) return;
      final known = {for (final r in _found) r.bounds};
      for (final region in results.expand((rows) => rows)) {
        final box = region.bounds.intersect(Offset.zero & source.size);
        if (box.isEmpty || !known.add(box)) continue;
        _found.add(
          PrivacyRegion(id: region.id, category: region.category, bounds: box),
        );
        _pending.add(box);
      }
      _applyPending();
    } catch (error, stack) {
      if (!_disposed) {
        AppLogger.error(
          '图片隐私检测失败',
          tag: 'PrivacyMask',
          error: error,
          stackTrace: stack,
        );
        if (_active) ToastService.showError(S.current.imageMask_applyFailed);
      }
    } finally {
      if (!_disposed) {
        _scanning = false;
        notifyListeners();
      }
    }
  }

  Future<void> download() async {
    if (_downloading || _scanning) return;
    _downloading = true;
    _progress = null;
    notifyListeners();
    try {
      await _container
          .read(ocrModelStoreProvider)
          .download(
            cancelToken: _token,
            onProgress: (p) {
              if (_disposed) return;
              _progress = p;
              notifyListeners();
            },
          );
      if (_disposed) return;
      _missing = false;
      _downloading = false;
      final scan = _scan(textOnly: true);
      notifyListeners();
      await scan;
    } catch (error, stack) {
      if (_disposed) return;
      _downloading = false;
      AppLogger.error(
        '下载识字模型失败',
        tag: 'PrivacyMask',
        error: error,
        stackTrace: stack,
      );
      ToastService.showError(S.current.imageViewer_ocrDownloadFailed);
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _token.cancel();
    super.dispose();
  }
}
