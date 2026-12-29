import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

/// 一个控件承载多种操作层级，定位时同时校验层级和可见文字。
Finder findFluxButton(FluxButtonVariant variant, [String? text]) {
  final buttons = find.byWidgetPredicate(
    (widget) => widget is FluxButton && widget.variant == variant,
    description: 'FluxButton(${variant.name})',
  );
  return text == null
      ? buttons
      : find.ancestor(of: find.text(text), matching: buttons);
}
