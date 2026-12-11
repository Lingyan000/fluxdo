import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/content_display_style.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show FluxdoTableStyle, FluxdoTableWidthMode;

void main() {
  group('ContentDisplayStyle', () {
    test('默认值为极简横线与自适应列宽', () {
      expect(ContentDisplayStyle.defaults.tableStyle, FluxdoTableStyle.minimal);
      expect(
        ContentDisplayStyle.defaults.tableWidthMode,
        FluxdoTableWidthMode.auto,
      );
      expect(ContentDisplayStyle.defaults.isDefault, isTrue);
    });

    test('JSON 往返序列化保持字段一致', () {
      const style = ContentDisplayStyle(
        tableStyle: FluxdoTableStyle.card,
        tableWidthMode: FluxdoTableWidthMode.fixed,
      );
      final restored = ContentDisplayStyle.fromJsonString(style.toJsonString());
      expect(restored, style);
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
          '{"tableStyle":"future_style","tableWidthMode":"fixed"}',
        ),
        const ContentDisplayStyle(
          tableStyle: FluxdoTableStyle.minimal,
          tableWidthMode: FluxdoTableWidthMode.fixed,
        ),
      );
    });
  });
}
