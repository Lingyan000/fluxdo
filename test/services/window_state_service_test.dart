import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/window_state_service.dart';

void main() {
  group('桌面主窗口的尺寸下限与恢复', () {
    const primary = Rect.fromLTWH(0, 24, 1440, 840);
    const current = Rect.fromLTWH(100, 100, 1024, 680);

    test('可见窗口和旧存档同样执行逻辑尺寸下限，保留已足够大的轴', () {
      const narrow = Rect.fromLTWH(120, 70, 450, 720);
      final attached = WindowStateService.resolveLayout(
        current: narrow,
        visibleAreas: const [primary],
      );
      final restored = WindowStateService.resolveLayout(
        current: current,
        saved: narrow,
        visibleAreas: const [primary],
      );
      expect(attached.minimumSize, const Size(800, 600));
      expect(attached.bounds, const Rect.fromLTWH(120, 70, 800, 720));
      expect(restored, attached);
    });

    test('旧窗口紧贴右下角时，放大后仍完整落在工作区', () {
      final layout = WindowStateService.resolveLayout(
        current: current,
        saved: const Rect.fromLTWH(1120, 604, 320, 260),
        visibleAreas: const [primary],
      );
      expect(layout.bounds, const Rect.fromLTWH(640, 264, 800, 600));
    });

    test('跨屏按最大重叠区域选择显示器，保留负坐标并按可用空间缩小下限', () {
      const secondary = Rect.fromLTWH(-720, 40, 720, 540);
      final layout = WindowStateService.resolveLayout(
        current: current,
        saved: const Rect.fromLTWH(-580, 40, 900, 700),
        visibleAreas: const [primary, secondary],
      );
      expect(layout.minimumSize, secondary.size);
      expect(layout.bounds, secondary);
      final movedBack = WindowStateService.resolveLayout(
        current: layout.bounds!.shift(const Offset(820, 0)),
        visibleAreas: const [primary, secondary],
      );
      expect(movedBack.minimumSize, const Size(800, 600));
      expect(movedBack.bounds, const Rect.fromLTWH(100, 40, 800, 600));
    });

    test('首次启动原生默认尺寸过大时只收紧越界的轴', () {
      final layout = WindowStateService.resolveLayout(
        current: const Rect.fromLTWH(10, 0, 1280, 720),
        visibleAreas: const [Rect.fromLTWH(0, 24, 1100, 580)],
      );
      expect(layout.minimumSize, const Size(800, 580));
      expect(layout.bounds, const Rect.fromLTWH(0, 24, 1100, 580));
    });

    test('已断开的副屏、最小化占位和无效尺寸都回退到原生窗口', () {
      for (final saved in const [
        Rect.fromLTWH(-1620, 0, 1200, 760),
        Rect.fromLTWH(-32000, -32000, 160, 39),
        Rect.zero,
      ]) {
        final layout = WindowStateService.resolveLayout(
          current: current,
          saved: saved,
          visibleAreas: const [primary],
        );
        expect(layout.bounds, current);
      }
    });

    test('无显示器信息时仍应用下限，不对负坐标猜测位置', () {
      final layout = WindowStateService.resolveLayout(
        current: current,
        saved: const Rect.fromLTWH(-950, 40, 900, 400),
        visibleAreas: const [],
      );
      expect(layout.minimumSize, const Size(800, 600));
      expect(layout.bounds, const Rect.fromLTWH(-950, 40, 900, 600));
      expect(
        WindowStateService.resolveLayout(
          current: Rect.zero,
          visibleAreas: const [],
        ).bounds,
        isNull,
      );
    });
  });

  group('WindowStateService.isBoundsRestorable', () {
    test('拒绝 Windows 最小化占位坐标', () {
      final bounds = Rect.fromLTWH(-32000, -32000, 160, 39);
      final visibleAreas = [Rect.fromLTWH(0, 0, 1920, 1040)];

      expect(
        WindowStateService.isBoundsRestorable(bounds, visibleAreas),
        isFalse,
      );
      expect(WindowStateService.isBoundsRestorable(bounds, const []), isFalse);
    });

    test('接受可视区域内的窗口坐标', () {
      final bounds = Rect.fromLTWH(120, 80, 1280, 720);
      final visibleAreas = [Rect.fromLTWH(0, 0, 1920, 1040)];

      expect(
        WindowStateService.isBoundsRestorable(bounds, visibleAreas),
        isTrue,
      );
    });

    test('接受负坐标显示器上的窗口坐标', () {
      final bounds = Rect.fromLTWH(-1200, 80, 900, 700);
      final visibleAreas = [
        Rect.fromLTWH(-1280, 0, 1280, 1024),
        Rect.fromLTWH(0, 0, 1920, 1040),
      ];

      expect(
        WindowStateService.isBoundsRestorable(bounds, visibleAreas),
        isTrue,
      );
    });

    test('拒绝无效尺寸', () {
      final visibleAreas = [Rect.fromLTWH(0, 0, 1920, 1040)];

      expect(
        WindowStateService.isBoundsRestorable(Rect.zero, visibleAreas),
        isFalse,
      );
    });

    test('没有显示器信息时保留有限且正尺寸的坐标', () {
      final bounds = Rect.fromLTWH(120, 80, 1280, 720);

      expect(WindowStateService.isBoundsRestorable(bounds, const []), isTrue);
    });
  });
}
