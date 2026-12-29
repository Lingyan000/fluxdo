import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// 只测量联排按钮的实色背景，排除上层的按压和焦点反馈。
Finder buttonGroupSurfaces(Finder group) => find.descendant(
  of: group,
  matching: find.byWidgetPredicate(
    (widget) =>
        widget is DecoratedBox &&
        widget.position == DecorationPosition.background &&
        widget.decoration is ShapeDecoration &&
        (widget.decoration as ShapeDecoration).shape
            is RoundedSuperellipseBorder,
  ),
);

ShapeDecoration buttonGroupDecoration(WidgetTester tester, Finder surface) =>
    tester.widget<DecoratedBox>(surface).decoration as ShapeDecoration;
