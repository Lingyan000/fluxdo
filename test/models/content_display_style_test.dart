import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/content_display_style.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show FluxdoTableStyle, FluxdoTableWidthMode;

void main() {
  group('ContentDisplayStyle', () {
    test('默认值为卡片网格与固定限宽', () {
      expect(ContentDisplayStyle.defaults.tableStyle, FluxdoTableStyle.card);
      expect(
        ContentDisplayStyle.defaults.tableWidthMode,
        FluxdoTableWidthMode.fixed,
      );
      expect(ContentDisplayStyle.defaults.isDefault, isTrue);
    });

    test('已保存的极简横线与自适应列宽在默认值变更后仍保留', () {
      const style = ContentDisplayStyle(
        tableStyle: FluxdoTableStyle.minimal,
        tableWidthMode: FluxdoTableWidthMode.auto,
      );
      final restored = ContentDisplayStyle.fromJsonString(
        '{"tableStyle":"minimal","tableWidthMode":"auto"}',
      );
      expect(restored, style);
      expect(
        ContentDisplayStyle.fromJsonString(restored.toJsonString()),
        style,
      );
      expect(restored.isDefault, isFalse);
    });

    test('空值、非法 JSON、缺键或未知枚举值均安全回退默认', () {
      expect(
        ContentDisplayStyle.fromJsonString(null),
        ContentDisplayStyle.defaults,
      );
      expect(
        ContentDisplayStyle.fromJsonString(''),
        ContentDisplayStyle.defaults,
      );
      expect(
        ContentDisplayStyle.fromJsonString('{invalid'),
        ContentDisplayStyle.defaults,
      );
      expect(
        ContentDisplayStyle.fromJsonString('{}'),
        ContentDisplayStyle.defaults,
      );
      expect(
        ContentDisplayStyle.fromJsonString(
          '{"tableStyle":"future_style","tableWidthMode":"auto"}',
        ),
        const ContentDisplayStyle(tableWidthMode: FluxdoTableWidthMode.auto),
      );
      expect(
        ContentDisplayStyle.fromJsonString('{"tableStyle":"minimal"}'),
        const ContentDisplayStyle(tableStyle: FluxdoTableStyle.minimal),
      );
    });
  });
}
