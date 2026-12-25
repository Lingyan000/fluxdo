import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

const testTheme = FluxThemeData(
  brightness: Brightness.light,
  colors: (
    surface: Color(0xffeeeeee),
    panel: Color(0xffffffff),
    panelHighest: Color(0xffdddddd),
    outline: Color(0xff767676),
    shadow: Color(0xff000000),
    tonal: Color(0xffe2e6ef),
    onTonal: Color(0xff273347),
    foreground: Color(0xff222222),
    secondary: Color(0xff555555),
    border: Color(0xffdddddd),
    accent: Color(0xff111111),
    onAccent: Color(0xffffffff),
    selected: Color(0xff003399),
    onSelected: Color(0xffeeeeee),
    link: Color(0xff0066ff),
    danger: Color(0xffcc0000),
    disabled: Color(0x61222222),
  ),
  text: (
    title: TextStyle(fontSize: 16),
    rowTitle: TextStyle(fontSize: 16),
    body: TextStyle(fontSize: 14),
    label: TextStyle(fontSize: 13),
    detail: TextStyle(fontSize: 12),
  ),
);
